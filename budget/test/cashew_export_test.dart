import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/cashewExport.dart';
import 'package:budget/struct/external/externalExport.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/widgets/exportToCashew.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'helpers/schema_helpers.dart';
import 'helpers/throwaway_database.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;
  setUp(
    () => folder = Directory.systemTemp.createTempSync('cashcaval-cashew-export'),
  );
  tearDown(() => folder.deleteSync(recursive: true));

  List<String> localIndexNames = [];

  // A Cashcaval database with a Cashcaval-only table, a Cashcaval-only column on transactions and a delete log of a
  // Cashcaval-only type, as later features add them.
  Future<File> cashcavalDatabase() async {
    File file = File('${folder.path}/cashcaval.sqlite');
    FinanceDatabase db = FinanceDatabase(throwawayDatabase(file));
    DateTime time = DateTime(2026, 3, 4, 5, 6, 7);
    await db
        .into(db.transactions)
        .insert(
          TransactionsCompanion.insert(
            transactionPk: Value("t1"),
            name: "Lunch",
            amount: -23.45,
            note: "a note",
            categoryFk: "0",
            dateCreated: Value(time),
            dateTimeModified: Value(time),
          ),
        );
    await db
        .into(db.appSettings)
        .insert(
          AppSettingsCompanion.insert(
            settingsPk: Value(0),
            settingsJSON: jsonEncode({"theme": "dark"}),
          ),
        );
    await db.customStatement(
      'CREATE TABLE cashcaval_items (item_pk TEXT PRIMARY KEY, name TEXT NOT NULL)',
    );
    await db.customStatement("INSERT INTO cashcaval_items VALUES ('i1', 'Milk')");
    await db.customStatement(
      'ALTER TABLE transactions ADD COLUMN cashcaval_quantity REAL NULL',
    );
    await db.customStatement("UPDATE transactions SET cashcaval_quantity = 2");
    await db.customStatement(
      "INSERT INTO delete_logs (delete_log_pk, entry_pk, type, date_time_modified) "
      "VALUES ('l1', 'x', ${newestCashewDeleteLogType + 1}, 0), "
      "('l2', 'y', ${DeleteLogType.Tag.index}, 0)",
    );
    await db.customStatement('PRAGMA application_id = $cashcavalApplicationId');
    File snapshot = File('${folder.path}/snapshot.sqlite');
    await db.customStatement('VACUUM INTO ?', [snapshot.path]);
    localIndexNames = db.localIndexes.map((index) => index.entityName).toList();
    await db.close();
    return snapshot;
  }

  test('the export has exactly Cashew\'s v49 schema and keeps the rows Cashew can hold', () async {
    File snapshot = await cashcavalDatabase();
    prepareExportSnapshot(
      sqlite3.open(snapshot.path),
      localIndexNames,
      transform: (db) => prepareCashewExport(db, steps: []),
    );

    Database exported = sqlite3.open(snapshot.path);
    Database cashew = cashewSchema(
      'cashew_schema_v49.sql',
      49,
      frozenTimestamp: '1767225600',
    );
    expect(
      await describeSchema(rawQuery(exported)),
      await describeSchema(rawQuery(cashew)),
    );
    expect(exported.select('PRAGMA user_version').first.values.first, 49);
    expect(exported.select('PRAGMA application_id').first.values.first, 0);
    Row transaction = exported.select('SELECT * FROM transactions').single;
    expect(transaction['name'], "Lunch");
    expect(transaction['amount'], -23.45);
    expect(transaction['note'], "a note");
    expect(
      exported.select('SELECT type FROM delete_logs').map((row) => row['type']),
      [DeleteLogType.Tag.index],
    );
    expect(databaseFileProblem(snapshot.readAsBytesSync()), isNull);
    exported.dispose();
    cashew.dispose();
  });

  test('a repeat on the last day of the month exports as a plain monthly repeat', () async {
    File file = File('${folder.path}/repeat.sqlite');
    FinanceDatabase db = FinanceDatabase(throwawayDatabase(file));
    DateTime date = DateTime(2027, 2, 28, 9);
    await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value("rent"),
          name: "Rent",
          amount: -900,
          note: "",
          categoryFk: "0",
          dateCreated: Value(date),
          type: Value(TransactionSpecialType.repetitive),
          reoccurrence: Value(BudgetReoccurence.monthly),
          periodLength: Value(1),
          repeatDay: Value(31),
        ));
    File snapshot = File('${folder.path}/repeat_snapshot.sqlite');
    await db.customStatement('VACUUM INTO ?', [snapshot.path]);
    List<String> indexNames = db.localIndexes.map((index) => index.entityName).toList();
    await db.close();
    prepareExportSnapshot(
      sqlite3.open(snapshot.path),
      indexNames,
      transform: (db) => prepareCashewExport(db, steps: []),
    );
    Database exported = sqlite3.open(snapshot.path);
    Row rent = exported.select('SELECT * FROM transactions').single;
    expect(rent.keys, isNot(contains('repeat_day')));
    expect(rent['date_created'], date.millisecondsSinceEpoch ~/ 1000);
    expect([rent['reoccurrence'], rent['period_length']], [BudgetReoccurence.monthly.index, 1]);
    expect(exported.select('PRAGMA user_version').first.values.first, 49);
    exported.dispose();
    expect(databaseFileProblem(snapshot.readAsBytesSync()), isNull);
  });

  test('feature steps run before Cashcaval\'s tables and columns go', () async {
    File snapshot = await cashcavalDatabase();
    List<String> seen = [];
    CashewExportStep step = CashewExportStep(
      apply: (db) {
        seen.addAll(
          db
              .select('SELECT name FROM cashcaval_items')
              .map((row) => row['name'] as String),
        );
        db.execute(
          "UPDATE transactions SET note = note || ' ×' || cashcaval_quantity",
        );
      },
    );
    prepareExportSnapshot(
      sqlite3.open(snapshot.path),
      [],
      transform: (db) => prepareCashewExport(db, steps: [step]),
    );

    Database exported = sqlite3.open(snapshot.path);
    expect(seen, ["Milk"]);
    expect(
      exported.select('SELECT note FROM transactions').single['note'],
      "a note ×2.0",
    );
    exported.dispose();
  });

  test('external accounts and rename rules stay out, and scanner templates go back as imported',
      () async {
    File file = File('${folder.path}/external.sqlite');
    FinanceDatabase db = FinanceDatabase(throwawayDatabase(file));
    String scannerInsert =
        "INSERT INTO scanner_templates (scanner_template_pk, date_created, date_time_modified, "
        "template_name, contains, title_transaction_before, title_transaction_after, "
        "amount_transaction_before, amount_transaction_after, default_category_fk, wallet_fk, "
        "\"ignore\") VALUES ('s1', 0, 0, 'Northbank card', 'Northbank', 'at ', '.', "
        "'paid ', ' RON', '0', '0', 0)";
    await db.customStatement(scannerInsert);
    List<Map<String, Object?>> imported = [
      for (QueryRow row in await db.customSelect('SELECT * FROM scanner_templates').get())
        row.data,
    ];
    await db.externalAccountsDao.convertCashewScannerTemplates();
    // The user edits the converted template; Cashew's row stays as imported.
    await db.customStatement(
        "UPDATE external_parse_templates SET name = 'Edited', definition = '{}'");
    ExternalAccount account = await db.externalAccountsDao.createAccount(
      walletPk: "0",
      currency: "ron",
      name: "Northbank card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10, 1),
    );
    ExternalSource source = await db.externalAccountsDao.sourceOfKind(
        account.externalAccountPk, ExternalSourceKind.statement,
        label: "Statements");
    await db.into(db.externalSourceRows).insert(ExternalSourceRowsCompanion.insert(
          externalSourceFk: source.externalSourcePk,
          externalAccountFk: account.externalAccountPk,
          sourceRef: "s:1",
          status: ExternalRowStatus.booked,
          eventDate: DateTime(2026, 11, 3),
          amount: Value(-23.4),
        ));
    await ExternalImporter(db).insertTyped(account.externalAccountPk,
        ParsedRow(eventDate: DateTime(2026, 11, 4), amount: -25, counterparty: "Phone credit"));
    await db.externalAccountsDao.saveRule(MerchantRenameRulesCompanion.insert(
      pattern: "ZIPRIDE*",
      displayName: "ZipRide",
      origin: RenameRuleOrigin.manual,
    ));
    File snapshot = File('${folder.path}/external-snapshot.sqlite');
    await db.customStatement('VACUUM INTO ?', [snapshot.path]);
    await db.close();

    prepareExportSnapshot(
      sqlite3.open(snapshot.path),
      [],
      transform: (db) => prepareCashewExport(db, steps: [externalAccountsExportStep]),
    );
    Database exported = sqlite3.open(snapshot.path);
    List<String> tables = [
      for (Row row in exported.select("SELECT name FROM sqlite_master WHERE type = 'table'"))
        row['name'] as String,
    ];
    expect(tables.where((t) => t.startsWith("external_") || t == "merchant_rename_rules"),
        isEmpty);
    expect(
      [for (Row row in exported.select('SELECT * FROM scanner_templates')) Map.of(row)],
      imported,
    );
    exported.dispose();
  });

  test('a link at the end of a note gets the space that Cashew needs', () async {
    const String file = "https://drive.google.com/file/d/abcdefghij12/view?usp=drivesdk";
    const String page = "https://example.com/menu";
    String longest = "https://example.com/".padRight(NOTE_LIMIT, "a");
    File database = File('${folder.path}/links.sqlite');
    FinanceDatabase db = FinanceDatabase(throwawayDatabase(database));
    Future<void> insert(String pk, String note, {String? composite}) => db.into(db.transactions).insert(
          TransactionsCompanion.insert(
            transactionPk: Value(pk),
            name: "Lunch",
            amount: -25,
            note: note,
            categoryFk: "0",
            compositeFk: Value(composite),
            compositeOrder: Value(composite == null ? null : 0),
          ),
        );
    await db.into(db.compositeTransactions).insert(
        CompositeTransactionsCompanion.insert(compositePk: Value("shop"), name: "Shop", note: Value(file)));
    await insert("attachment", "Lunch\n$file");
    await insert("page", page);
    await insert("middle", "$page with Ana");
    await insert("plain", "With Ana");
    await insert("longest", longest);
    // The first item takes the receipt's note.
    await insert("item", "", composite: "shop");
    File snapshot = File('${folder.path}/links-snapshot.sqlite');
    await db.customStatement('VACUUM INTO ?', [snapshot.path]);
    expect((await db.getTransactionFromPk("attachment")).note, "Lunch\n$file");
    await db.close();

    prepareExportSnapshot(sqlite3.open(snapshot.path), [], transform: prepareCashewExport);
    Database exported = sqlite3.open(snapshot.path);
    expect({
      for (Row row in exported.select('SELECT transaction_pk, note FROM transactions'))
        row['transaction_pk']: row['note'],
    }, {
      "attachment": "Lunch\n$file ",
      "page": "$page ",
      "middle": "$page with Ana",
      "plain": "With Ana",
      "longest": longest,
      "item": "$file ",
    });
    exported.close();
  });

  test('people and hidden hashtags stay out, while tags, tag links and the notes stay', () async {
    File file = File('${folder.path}/people.sqlite');
    FinanceDatabase db = FinanceDatabase(throwawayDatabase(file));
    DateTime time = DateTime(2026, 3, 4, 5, 6, 7);
    await db.into(db.transactions).insert(
          TransactionsCompanion.insert(
            transactionPk: Value("t1"),
            name: "Dinner",
            amount: -40,
            note: "with @ana #trip",
            categoryFk: "0",
            dateCreated: Value(time),
            dateTimeModified: Value(time),
          ),
        );
    await db.into(db.tags).insert(TagsCompanion.insert(
        tagPk: Value("g1"), name: "trip", order: 0, dateTimeModified: Value(time)));
    await db.into(db.people).insert(PeopleCompanion.insert(
        personPk: Value("p1"), name: "Ana", order: 0, dateTimeModified: Value(time)));
    await db.setTransactionTags("t1", ["g1"]);
    await db.setTransactionPeople("t1", ["p1"]);
    await db.setDismissedHashtags("t1", HashtagKind.tag, ["later"]);
    await db.customStatement(
      "INSERT INTO delete_logs (delete_log_pk, entry_pk, type, date_time_modified) "
      "VALUES ('l1', 'p9', ${DeleteLogType.Person.index}, 0)",
    );
    File snapshot = File('${folder.path}/people-snapshot.sqlite');
    await db.customStatement('VACUUM INTO ?', [snapshot.path]);
    await db.close();

    prepareExportSnapshot(
      sqlite3.open(snapshot.path),
      [],
      transform: (db) => prepareCashewExport(db, steps: [labelsExportStep]),
    );
    Database exported = sqlite3.open(snapshot.path);
    List<String> tables = [
      for (Row row in exported.select("SELECT name FROM sqlite_master WHERE type = 'table'"))
        row['name'] as String,
    ];
    expect(tables, isNot(contains("people")));
    expect(tables, isNot(contains("transaction_to_person_links")));
    expect(tables, isNot(contains("transaction_dismissed_hashtags")));
    expect(exported.select('SELECT name FROM tags').single['name'], "trip");
    expect(exported.select('SELECT tag_pk FROM transaction_to_tag_links').single['tag_pk'], "g1");
    expect(exported.select('SELECT note FROM transactions').single['note'], "with @ana #trip");
    expect(exported.select('SELECT type FROM delete_logs'), isEmpty);
    exported.dispose();
  });

  test('a budget exports with its last values, and the ones of past periods stay out', () async {
    File file = File('${folder.path}/budgets.sqlite');
    FinanceDatabase db = FinanceDatabase(throwawayDatabase(file));
    await db.into(db.budgets).insert(BudgetsCompanion.insert(
          budgetPk: Value("household"),
          name: "Household",
          amount: 1200,
          startDate: DateTime(2026, 3, 1),
          endDate: DateTime(2026, 3, 1),
          periodLength: 1,
          reoccurrence: Value(BudgetReoccurence.monthly),
          order: 0,
        ));
    await db.into(db.categoryBudgetLimits).insert(CategoryBudgetLimitsCompanion.insert(
        categoryFk: "food", budgetFk: "household", amount: 500));
    await db.into(db.budgetSpans).insert(BudgetSpansCompanion.insert(
          budgetSpanPk: "household:2026-12-01",
          budgetFk: "household",
          untilDay: "2026-12-01",
          amount: 1000,
          walletFk: "0",
          income: false,
          startDate: DateTime(2026, 3, 1),
          periodLength: 1,
          reoccurrence: Value(BudgetReoccurence.monthly),
          isAbsoluteSpendingLimit: true,
          categoryLimits: [SpanCategoryLimit(categoryFk: "food", amount: 400, walletFk: "0")],
        ));
    await db.customStatement(
      "INSERT INTO delete_logs (delete_log_pk, entry_pk, type, date_time_modified) "
      "VALUES ('l1', 'household:2026-09-01', ${DeleteLogType.BudgetSpan.index}, 0)",
    );
    File snapshot = File('${folder.path}/budgets-snapshot.sqlite');
    await db.customStatement('VACUUM INTO ?', [snapshot.path]);
    await db.close();

    prepareExportSnapshot(
      sqlite3.open(snapshot.path),
      [],
      transform: (db) => prepareCashewExport(db, steps: [budgetHistoryExportStep]),
    );
    Database exported = sqlite3.open(snapshot.path);
    expect(exported.select("SELECT name FROM sqlite_master WHERE name = 'budget_spans'"), isEmpty);
    expect(exported.select('SELECT amount FROM budgets').single['amount'], 1200);
    expect(exported.select('SELECT amount FROM category_budget_limits').single['amount'], 500);
    expect(exported.select('SELECT type FROM delete_logs'), isEmpty);
    exported.dispose();
  });

  test('attachments in Google Drive export with their link there, and others keep theirs', () async {
    File file = File('${folder.path}/files.sqlite');
    FinanceDatabase db = FinanceDatabase(throwawayDatabase(file));
    String inDrive = fileKeyOf(utf8.encode("one")), elsewhere = fileKeyOf(utf8.encode("two"));
    for ((String, String?) f in [(inDrive, "invented-drive-id"), (elsewhere, null)]) {
      await db.into(db.namedFiles).insert(NamedFilesCompanion.insert(
          filePk: f.$1, provider: "cloud.example.org / Cashcaval", path: "${f.$1}.pdf", size: 3, driveFileId: Value(f.$2)));
    }
    await db.into(db.transactions).insert(TransactionsCompanion.insert(
        name: "Shop", amount: -1, note: "Lunch ${fileLinkOf(elsewhere)}\n${fileLinkOf(inDrive)}", categoryFk: "c1"));
    await db.customStatement(
      "INSERT INTO delete_logs (delete_log_pk, entry_pk, type, date_time_modified) "
      "VALUES ('l1', 'x', ${DeleteLogType.NamedFile.index}, 0)",
    );
    File snapshot = File('${folder.path}/files-snapshot.sqlite');
    await db.customStatement('VACUUM INTO ?', [snapshot.path]);
    await db.close();

    prepareExportSnapshot(sqlite3.open(snapshot.path), [], transform: prepareCashewExport);
    Database exported = sqlite3.open(snapshot.path);
    expect(exported.select("SELECT name FROM sqlite_master WHERE name = 'named_files'"), isEmpty);
    expect(exported.select('SELECT type FROM delete_logs'), isEmpty);
    expect(
      exported.select('SELECT note FROM transactions').single['note'],
      // Cashew lists a link once a space follows it.
      "Lunch ${fileLinkOf(elsewhere)}\nhttps://drive.google.com/file/d/invented-drive-id/view?usp=drivesdk ",
    );
    exported.close();
  });

  test('the popup says that attachments outside Google Drive stay out', () {
    expect(exportToCashewDescription(cashewExportSteps), contains("export-to-cashew-lost-files"));
  });

  test('the popup says that past values of budgets stay out', () {
    expect(exportToCashewDescription(cashewExportSteps),
        contains("export-to-cashew-lost-budget-history"));
  });

  test('the popup names what people leave out', () {
    expect(exportToCashewDescription([labelsExportStep]),
        contains("export-to-cashew-lost-people"));
  });

  test('the popup says that a repeat loses its last day of the month', () {
    expect(exportToCashewDescription(cashewExportSteps),
        contains("export-to-cashew-lost-repeat-day"));
  });

  test('the popup says that tags are exported and what stays out', () {
    Map<String, dynamic> english = json.decode(
      File('assets/translations/generated/en.json').readAsStringSync(),
    );
    String text = english["export-to-cashew-lost-people"] as String;
    expect(text, contains("Tags are exported"));
    expect(text, contains("People"));
    expect(text, contains("dismissed"));
  });

  test('the popup lists what each step leaves out', () {
    String plain = exportToCashewDescription([CashewExportStep(apply: (_) {})]);
    expect(plain, "export-to-cashew-description");
    String withLosses = exportToCashewDescription([
      CashewExportStep(apply: (_) {}, lostKey: "a-lost-thing"),
    ]);
    expect(withLosses, contains("export-to-cashew-lost"));
    expect(withLosses, contains("• a-lost-thing"));
  });
}

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/cashewExport.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'helpers/throwaway_database.dart';

// Opens a Cashew v49 file without migrating it to Cashcaval's schema, so tests can fill it through drift.
class CashewV49Database extends FinanceDatabase {
  CashewV49Database(super.e);

  @override
  int get schemaVersion => newestCashewSchemaVersion;
}

// Creates a v49 database from Cashew's own DDL (test/fixtures/cashew_schema_v49.sql) and fills every
// table, including the columns Cashew 6.x added.
Future<Uint8List> cashewV49Backup(Directory folder) async {
  File file = File('${folder.path}/cashew.sqlite');
  Database raw = sqlite3.open(file.path);
  String ddl = File('test/fixtures/cashew_schema_v49.sql')
      .readAsStringSync()
      .replaceAll('<frozen-ts>', '0');
  for (String statement in ddl.split(';')) {
    if (statement.trim().isEmpty || statement.contains('sqlite_')) continue;
    raw.execute(statement);
  }
  raw.execute('PRAGMA user_version = 49');
  raw.dispose();

  FinanceDatabase db = CashewV49Database(throwawayDatabase(file));
  DateTime time = DateTime(2026, 3, 4, 5, 6, 7);
  await db.batch((batch) {
    batch.insertAll(db.wallets, [
      WalletsCompanion.insert(
          walletPk: Value("0"), name: "Cash", order: 0, dateCreated: Value(time)),
      WalletsCompanion.insert(
        walletPk: Value("w2"),
        name: "Old card",
        order: 1,
        currency: Value("ron"),
        decimals: Value(3),
        archived: Value(true),
        emojiIconName: Value("💳"),
        dateCreated: Value(time),
        dateTimeModified: Value(time),
        homePageWidgetDisplay: Value([
          HomePageWidgetDisplay.WalletList,
          HomePageWidgetDisplay.LineGraph
        ]),
      ),
    ]);
    batch.insertAll(db.categories, [
      CategoriesCompanion.insert(
          categoryPk: Value("0"), name: "Balance", order: 0, dateCreated: Value(time)),
      CategoriesCompanion.insert(
        categoryPk: Value("c1"),
        name: "Food",
        order: 1,
        colour: Value("0xff4caf50"),
        iconName: Value("groceries.png"),
        archived: Value(true),
        dateCreated: Value(time),
      ),
      CategoriesCompanion.insert(
        categoryPk: Value("c2"),
        name: "Snacks",
        order: 2,
        mainCategoryPk: Value("c1"),
        emojiIconName: Value("🍫"),
        dateCreated: Value(time),
      ),
    ]);
    batch.insertAll(db.transactions, [
      TransactionsCompanion.insert(
        transactionPk: Value("t1"),
        name: "Lunch",
        amount: -23.45,
        // Longer than the room that Cashcaval's own note boxes give.
        note: "with a note " + "x" * (2 * NOTE_LIMIT),
        categoryFk: "c1",
        subCategoryFk: Value("c2"),
        walletFk: Value("w2"),
        dateCreated: Value(time),
        dateTimeModified: Value(time),
        income: Value(false),
        paid: Value(true),
        type: Value(TransactionSpecialType.subscription),
        budgetFksExclude: Value(["b1"]),
        methodAdded: Value(MethodAdded.csv),
      ),
      TransactionsCompanion.insert(
        transactionPk: Value("t2"),
        name: "Salary",
        amount: 1000,
        note: "",
        categoryFk: "0",
        income: Value(true),
        dateCreated: Value(time),
      ),
    ]);
    batch.insertAll(db.budgets, [
      BudgetsCompanion.insert(
        budgetPk: Value("b1"),
        name: "Monthly",
        amount: 500,
        startDate: time,
        endDate: time.add(Duration(days: 30)),
        periodLength: 1,
        order: 0,
        categoryFks: Value(["c1"]),
        walletFks: Value(["0", "w2"]),
        budgetTransactionFilters: Value([BudgetTransactionFilters.includeIncome]),
        archived: Value(true),
      ),
    ]);
    batch.insert(
        db.categoryBudgetLimits,
        CategoryBudgetLimitsCompanion.insert(
            categoryFk: "c1", budgetFk: "b1", amount: 120));
    batch.insert(
        db.objectives,
        ObjectivesCompanion.insert(
          objectivePk: Value("o1"),
          name: "Holiday",
          amount: 2000,
          order: 0,
          type: Value(ObjectiveType.loan),
          archived: Value(true),
        ));
    batch.insert(
        db.associatedTitles,
        AssociatedTitlesCompanion.insert(
          categoryFk: "c1",
          title: "Lunch",
          order: 0,
          isExactMatch: Value(true),
          archived: Value(true),
        ));
    batch.insert(
        db.scannerTemplates,
        ScannerTemplatesCompanion.insert(
          templateName: "Bank",
          contains: "Payment",
          titleTransactionBefore: "at ",
          titleTransactionAfter: ".",
          amountTransactionBefore: "RON ",
          amountTransactionAfter: " ",
          defaultCategoryFk: "c1",
          defaultTitle: Value("Card payment"),
        ));
    batch.insertAll(db.tags, [
      TagsCompanion.insert(
          tagPk: Value("g1"),
          name: "trip",
          order: 0,
          colour: Value("0xff2196f3"),
          dateTimeModified: Value(time)),
      TagsCompanion.insert(
          tagPk: Value("g2"), name: "work", order: 1, archived: Value(true)),
    ]);
    batch.insertAll(db.transactionToTagLinks, [
      TransactionToTagLinksCompanion.insert(
          transactionPk: Value("t1"), tagPk: Value("g1")),
      TransactionToTagLinksCompanion.insert(
          transactionPk: Value("t1"), tagPk: Value("g2")),
    ]);
    batch.insertAll(db.deleteLogs, [
      DeleteLogsCompanion.insert(
          entryPk: "x", type: DeleteLogType.Tag, dateTimeModified: Value(time)),
      DeleteLogsCompanion.insert(
          entryPk: "y",
          type: DeleteLogType.Objective,
          dateTimeModified: Value(time)),
    ]);
    batch.insert(
        db.appSettings,
        AppSettingsCompanion.insert(
          settingsPk: Value(0),
          settingsJSON: jsonEncode({
            "apiKey": "not-a-real-key",
            "aSettingFromANewerCashew": [1, 2],
            "selectedWalletPk": "0",
          }),
          dateUpdated: Value(time),
        ));
  });
  // Cashew's exports leave out the indexes and the application id, which the open above set.
  for (Index index in db.localIndexes) {
    await db.customStatement('DROP INDEX IF EXISTS "${index.entityName}"');
  }
  await db.customStatement('PRAGMA application_id = 0');
  await db.close();
  return file.readAsBytesSync();
}

// Imports the backup the way Cashcaval does, reads and rewrites every row through drift's data classes,
// and returns the file that Export to Cashew writes.
Future<Uint8List> roundTripThroughCashcaval(Uint8List backup, Directory folder) async {
  expect(databaseFileProblem(backup), isNull);
  File cashcavalFile = File('${folder.path}/cashcaval.sqlite')..writeAsBytesSync(backup);
  FinanceDatabase db = FinanceDatabase(throwawayDatabase(cashcavalFile));
  for (TableInfo<Table, dynamic> table in db.allTables) {
    List<dynamic> rows = await db.select(table).get();
    await db.batch((batch) {
      batch.insertAll(table, rows.cast<Insertable<dynamic>>(),
          mode: InsertMode.insertOrReplace);
    });
  }
  File snapshot = File('${folder.path}/export.sqlite');
  await db.customStatement('VACUUM INTO ?', [snapshot.path]);
  List<String> indexNames =
      db.localIndexes.map((index) => index.entityName).toList();
  await db.close();
  prepareExportSnapshot(sqlite3.open(snapshot.path), indexNames,
      transform: prepareCashewExport);
  return snapshot.readAsBytesSync();
}

// Every row of every table, as sorted JSON strings, plus the schema version, the application id and
// the index names.
Map<String, Object?> contents(Uint8List bytes, Directory folder, String name) {
  File file = File('${folder.path}/$name.sqlite')..writeAsBytesSync(bytes);
  Database database = sqlite3.open(file.path);
  Map<String, Object?> result = {
    'user_version': database.select('PRAGMA user_version').first.values.first,
    'application_id':
        database.select('PRAGMA application_id').first.values.first,
    'indexes': [
      for (Row row in database.select(
          "SELECT name FROM sqlite_master WHERE type = 'index' AND sql IS NOT NULL"))
        row['name']
    ],
  };
  for (Row table in database.select("SELECT name FROM sqlite_master "
      "WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name")) {
    result[table['name'] as String] = [
      for (Row row in database.select('SELECT * FROM "${table['name']}"'))
        jsonEncode(row.map((key, value) =>
            MapEntry(key, value is Uint8List ? base64Encode(value) : value)))
    ]..sort();
  }
  database.dispose();
  return result;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('cashcaval-round-trip'));
  tearDown(() => folder.deleteSync(recursive: true));

  test('a Cashew v49 backup survives a Cashcaval import and Export to Cashew unchanged',
      () async {
    Uint8List backup = await cashewV49Backup(folder);
    Uint8List exported = await roundTripThroughCashcaval(backup, folder);
    Map<String, Object?> before = contents(backup, folder, 'before');
    Map<String, Object?> after = contents(exported, folder, 'after');
    expect(before['indexes'], isEmpty);
    expect(after, before);
    expect((before['tags'] as List), hasLength(2));
  });

  test('a transfer of an old Cashew backup gets its link, and Export to Cashew keeps it', () async {
    File file = File('${folder.path}/transfer.sqlite')
      ..writeAsBytesSync(await cashewV49Backup(folder));
    Database cashew = sqlite3.open(file.path);
    cashew.execute("UPDATE wallets SET currency = 'usd' WHERE wallet_pk = '0'");
    int date = DateTime(2023, 5, 6, 7, 8, 30).millisecondsSinceEpoch ~/ 1000;
    for ((String, double, String, int) side in [
      ("out", -250, "0", date),
      ("in", 1240, "w2", date + 1),
    ]) {
      cashew.execute(
        "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, wallet_fk, income, paid, "
        "date_created) VALUES (?, 'Savings', ?, 'Transferred Balance: Cash to Old card', '0', ?, ?, 1, ?)",
        [side.$1, side.$2, side.$3, side.$2 > 0 ? 1 : 0, side.$4],
      );
    }
    cashew.close();
    Uint8List exported =
        await roundTripThroughCashcaval(file.readAsBytesSync(), folder);
    Database after =
        sqlite3.open((File('${folder.path}/after.sqlite')..writeAsBytesSync(exported)).path);
    expect([
      for (Row row in after.select(
          "SELECT transaction_pk, paired_transaction_fk, date_created FROM transactions "
          "WHERE name = 'Savings' ORDER BY date_created"))
        (row[0], row[1], row[2]),
    ], [
      ("out", "in", date),
      ("in", null, date + 1),
    ]);
    after.close();
  });

  // Runs the same round trip on real backups named in CASHCAVAL_ROUND_TRIP_FILES (separated by ';'). It
  // compares rows without printing them, so personal backups can be checked locally.
  String? files = Platform.environment['CASHCAVAL_ROUND_TRIP_FILES'];
  for (String path in (files ?? '').split(';').where((p) => p.isNotEmpty)) {
    test('round trip of ${path.split(RegExp(r'[\\/]')).last}', () async {
      Uint8List backup = File(path).readAsBytesSync();
      int version = ByteData.sublistView(backup, 60, 64).getUint32(0);
      if (version != newestCashewSchemaVersion) {
        markTestSkipped('needs a v$newestCashewSchemaVersion backup, got v$version');
        return;
      }
      Uint8List exported = await roundTripThroughCashcaval(backup, folder);
      Map<String, Object?> before = contents(backup, folder, 'before');
      Map<String, Object?> after = contents(exported, folder, 'after');
      // The import links old transfers. That is no difference here.
      Set<Object?> unlinked = {
        for (String row in before['transactions'] as List)
          if ((jsonDecode(row) as Map)['paired_transaction_fk'] == null)
            (jsonDecode(row) as Map)['transaction_pk'],
      };
      after['transactions'] = [
        for (String row in after['transactions'] as List)
          jsonEncode((jsonDecode(row) as Map).map((column, value) => MapEntry(
              column,
              column == 'paired_transaction_fk' &&
                      unlinked.contains((jsonDecode(row) as Map)['transaction_pk'])
                  ? null
                  : value))),
      ]..sort();
      for (String key in before.keys) {
        expect(after[key] == null ? null : jsonEncode(after[key]),
            jsonEncode(before[key]),
            reason: 'contents of $key differ');
      }
      expect(after.keys.toSet(), before.keys.toSet());
    });
  }
}

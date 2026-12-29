import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/cashewExport.dart';
import 'package:budget/struct/compositeExport.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/transactionLinks.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'helpers/scheduled_rows.dart';
import 'helpers/schema_helpers.dart';
import 'helpers/throwaway_database.dart';
import 'helpers/widget_harness.dart';

// A due bill with a fee and a cashback in Cashcaval's CSV and in Export to Cashew. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });
  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    folder = Directory.systemTemp.createTempSync('cashcaval-linked-export');
  });
  tearDown(() => folder.deleteSync(recursive: true));

  Future<FinanceDatabase> seeded(String name) async {
    FinanceDatabase db = FinanceDatabase(throwawayDatabase(File('${folder.path}/$name.sqlite')));
    global.database = db;
    await db.into(db.wallets).insert(
        WalletsCompanion.insert(walletPk: Value("card"), name: "Card", order: 0, currency: Value("ron")));
    int order = 0;
    for (String c in ["0", "phone", "tv", "fees", "games"]) {
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value(c), name: c, order: order++));
    }
    return db;
  }

  // Adds a due bill with a fee for the whole one and a cashback for its last item.
  Future<String> addLinkedBill(FinanceDatabase db) async {
    String bill = await addBill(db);
    await addRow(db, "fee", -0.51, category: "fees", to: wholeCompositeKey(bill));
    await addRow(db, "cashback", 1, to: (await itemsOf(db, bill)).last.transactionPk, type: TransactionLinkType.cashback);
    await addRow(db, "savings", -500, category: "0");
    await addRow(db, "points", 3, category: "fees", to: "savings", type: TransactionLinkType.cashback);
    return bill;
  }

  test('Cashcaval CSV rows bring back links to a whole bill and to an item', () async {
    FinanceDatabase source = await seeded("source");
    await addLinkedBill(source);
    AllComposites composites = await loadAllComposites(source);
    List<Transaction> all = await source.select(source.transactions).get();
    Map<String, String> cellsOf(Transaction t) => {...compositeCsvValues(t, composites), ...linkCsvValues(t)};
    List<String> headers = cellsOf(all.first).keys.toList();
    List<(Transaction, List<String>)> file = [for (Transaction t in all) (t, cellsOf(t).values.toList())];
    await source.close();

    FinanceDatabase target = await seeded("target");
    List<(String, CompositeCsvCells)> items = [];
    List<(String, LinkCsvCells)> links = [];
    for (int i = 0; i < file.length; i++) {
      await target.into(target.transactions).insert(withLink(file[i].$1, null, null).copyWith(
            transactionPk: "imported-$i",
            compositeFk: const Value(null),
            compositeOrder: const Value(null),
          ));
      CompositeCsvCells? cells = compositeFromCsv(headers, file[i].$2);
      if (cells != null) items.add(("imported-$i", cells));
      links.add(("imported-$i", linkFromCsv(headers, file[i].$2)!));
    }
    await rebuildCompositesFromCsv(target, items);
    await restoreLinksFromCsv(target, links, composites: await importedComposites(target, items));

    String bill = (await target.select(target.compositeTransactions).getSingle()).compositePk;
    Map<String, Transaction> byName = {
      for (Transaction t in await target.select(target.transactions).get()) t.name: t
    };
    expect((mainKeyOf(byName["fee"]!), byName["fee"]!.linkType), (wholeCompositeKey(bill), TransactionLinkType.fee));
    expect((mainKeyOf(byName["cashback"]!), byName["cashback"]!.linkType),
        (byName["TV"]!.transactionPk, TransactionLinkType.cashback));
    expect((mainKeyOf(byName["points"]!), byName["points"]!.linkType),
        (byName["savings"]!.transactionPk, TransactionLinkType.cashback));
    for (Transaction t in byName.values) {
      expect((t.type, t.paid), (TransactionSpecialType.repetitive, false), reason: t.name);
    }
    expect(await repairLinks(target), isFalse);
    await target.close();
  });

  test('Export to Cashew names what a fee belongs to, and keeps the schedule of every row', () async {
    FinanceDatabase db = await seeded("cashcaval");
    await addLinkedBill(db);
    // A link that was taken off leaves its marker in the column.
    await addRow(db, "loose", -2, category: "fees", to: "cashback");
    await db.customStatement("UPDATE transactions SET linked_transaction_fk = NULL, link_type = NULL, "
        "linked_composite_fk = '$linkTakenOff' WHERE transaction_pk = 'loose'");
    File file = File('${folder.path}/snapshot.sqlite');
    await db.customStatement('VACUUM INTO ?', [file.path]);
    await db.close();

    sqlite.Database snapshot = sqlite.sqlite3.open(file.path);
    prepareCashewExport(snapshot, steps: [
      linksExportStep(line: (type, target, date) => "${type.name} of $target, ${date.month}/${date.day}"),
      compositesExportStep,
    ]);
    Map<String, sqlite.Row> rows = {
      for (sqlite.Row row in snapshot.select("SELECT * FROM transactions")) row["name"] as String: row
    };
    expect(rows.keys.toSet(), {"Phone bill: Plan", "Phone bill: TV", "fee", "cashback", "loose", "savings", "points"});
    expect(rows["fee"]!["note"], "fee of Phone bill, 1/28");
    expect(rows["cashback"]!["note"], "cashback of TV, 1/28");
    expect(rows["points"]!["note"], "cashback of savings, 1/28");
    expect(rows["loose"]!["note"], "");
    for (MapEntry<String, sqlite.Row> row in rows.entries) {
      expect(
          [for (String column in ["type", "reoccurrence", "period_length", "paid"]) row.value[column]],
          [TransactionSpecialType.repetitive.index, BudgetReoccurence.monthly.index, 1, 0],
          reason: row.key);
    }
    expect(
        await describeSchema(rawQuery(snapshot)),
        await describeSchema(
            rawQuery(cashewSchema('cashew_schema_v49.sql', 49, frozenTimestamp: '1767225600'))));
    snapshot.dispose();
  });
}

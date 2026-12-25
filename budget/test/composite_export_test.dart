import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/cashewExport.dart';
import 'package:budget/struct/compositeExport.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'helpers/schema_helpers.dart';
import 'helpers/throwaway_database.dart';
import 'helpers/widget_harness.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final DateTime march3 = DateTime(2026, 3, 3, 18, 20);
  late Directory folder;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    folder = Directory.systemTemp.createTempSync('cashcaval-composite-export');
  });
  tearDown(() => folder.deleteSync(recursive: true));

  Future<FinanceDatabase> seeded(String path) async {
    FinanceDatabase db = FinanceDatabase(throwawayDatabase(File(path)));
    global.database = db;
    for (String w in ["card", "pending"]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(w), name: w, order: 0, currency: Value("ron")));
    }
    int order = 0;
    for (String c in ["0", "food", "home"]) {
      await db.into(db.categories).insert(CategoriesCompanion.insert(
          categoryPk: Value(c), name: c, order: order++));
    }
    return db;
  }

  // A market receipt with quantities, a note and a category that none of its items has, and a dinner
  // with a transfer item.
  Future<void> addComposites(FinanceDatabase db) async {
    await db.into(db.categories).insert(CategoriesCompanion.insert(
        categoryPk: Value("travel"), name: "Travel", order: 3));
    await saveComposite(
        db,
        CompositeDraft(
          name: "Market",
          note: "weekly shop",
          walletPk: "card",
          date: march3,
          total: -30,
          categoryPk: "travel",
          items: [
            CompositeItemDraft(
                name: "Milk",
                amount: -6.4,
                kind: CompositeItemKind.expense,
                categoryPk: "food",
                quantity: 2,
                unitPrice: 3.2),
            CompositeItemDraft(
                name: "Soap", amount: -5, kind: CompositeItemKind.expense, categoryPk: "home"),
            CompositeItemDraft(
                amount: -18.6, kind: CompositeItemKind.expense, categoryPk: "food"),
          ],
        ));
    await saveComposite(
        db,
        CompositeDraft(
          name: "Bistro",
          walletPk: "card",
          date: march3.add(const Duration(days: 2)),
          items: [
            CompositeItemDraft(
                name: "My share", amount: -45, kind: CompositeItemKind.expense, categoryPk: "food"),
            CompositeItemDraft(
              name: "Friends' share",
              amount: -135,
              kind: CompositeItemKind.transfer,
              transferWalletPk: "pending",
            ),
          ],
        ));
  }

  test('Cashcaval CSV rows rebuild the same composites, items, quantities and pairs', () async {
    FinanceDatabase source = await seeded('${folder.path}/source.sqlite');
    await addComposites(source);
    AllComposites composites = await loadAllComposites(source);
    List<Transaction> all = await source.select(source.transactions).get();
    Map<String, String> categoryNames = {
      for (TransactionCategory c in await source.select(source.categories).get())
        c.categoryPk: c.name,
    };
    List<String> headers = compositeCsvValues(all.first, composites).keys.toList();
    List<(Transaction, List<String>)> csvRows = [
      for (Transaction t in all)
        (
          t,
          compositeCsvValues(t, composites, categoryNames: categoryNames)
              .values
              .toList()
        ),
    ];
    expect(csvRows.where((r) => r.$2[headers.indexOf(csvCompositeRole)] == "leg"),
        hasLength(1));
    await source.close();

    // Imports the rows into an empty database with new keys, as the CSV import does.
    FinanceDatabase target = await seeded('${folder.path}/target.sqlite');
    List<(String, CompositeCsvCells)> rebuilt = [];
    int n = 0;
    for ((Transaction, List<String>) row in csvRows) {
      String pk = "imported-${n++}";
      await target.into(target.transactions).insert(row.$1
          .copyWith(
            transactionPk: pk,
            compositeFk: const Value(null),
            compositeOrder: const Value(null),
            quantity: const Value(null),
            quantityUnit: const Value(null),
            unitPrice: const Value(null),
            pairedTransactionFk: const Value(null),
          )
          .toCompanion(true));
      CompositeCsvCells? cells = compositeFromCsv(headers, row.$2);
      if (cells != null) rebuilt.add((pk, cells));
    }
    // The target has no Travel category, which only the receipt itself has.
    await rebuildCompositesFromCsv(target, rebuilt);

    List<CompositeTransaction> headersAfter =
        await target.select(target.compositeTransactions).get();
    expect(headersAfter.map((h) => h.name).toSet(), {"Market", "Bistro"});
    CompositeTransaction market = headersAfter.firstWhere((h) => h.name == "Market");
    expect(market.note, "weekly shop");
    expect(market.total, -30);
    TransactionCategory travel = (await target.select(target.categories).get())
        .singleWhere((c) => c.categoryPk == market.categoryFk);
    expect([travel.name, travel.income, travel.mainCategoryPk], ["Travel", false, null]);
    List<Transaction> marketItems = await itemsOf(target, market.compositePk);
    expect(marketItems.map((t) => t.name).toList(), ["Milk", "Soap", ""]);
    expect(marketItems.first.quantity, 2);
    expect(marketItems.first.unitPrice, 3.2);
    CompositeTransaction bistro = headersAfter.firstWhere((h) => h.name == "Bistro");
    expect(bistro.categoryFk, isNull, reason: "it follows its items");
    Transaction share = (await itemsOf(target, bistro.compositePk))
        .firstWhere((t) => t.name == "Friends' share");
    Transaction leg = (await target.tryGetTransactionFromPk(share.pairedTransactionFk!))!;
    expect(leg.walletFk, "pending");
    expect(leg.amount, 135);
    await target.close();
  });

  test('a Cashew CSV row has no composite columns', () {
    expect(compositeFromCsv(["date", "amount", "title"], ["2026-03-03", "-4", "Bread"]),
        isNull);
  });

  test('Export to Cashew names items after their receipt and keeps transfer pairs', () async {
    FinanceDatabase db = await seeded('${folder.path}/cashcaval.sqlite');
    await addComposites(db);
    Map<String, double> totalsBefore = {};
    for (Transaction t in await db.select(db.transactions).get()) {
      totalsBefore[t.categoryFk] = (totalsBefore[t.categoryFk] ?? 0) + t.amount;
    }
    File snapshotFile = File('${folder.path}/snapshot.sqlite');
    await db.customStatement('VACUUM INTO ?', [snapshotFile.path]);
    await db.close();

    sqlite.Database snapshot = sqlite.sqlite3.open(snapshotFile.path);
    prepareCashewExport(snapshot, steps: [compositesExportStep]);
    Map<String, sqlite.Row> byName = {
      for (sqlite.Row row in snapshot.select("SELECT * FROM transactions"))
        if (row["wallet_fk"] == "card") row["name"] as String: row,
    };
    expect(byName.keys.toSet(), {
      "Market: Milk 2 × 3.20",
      "Market: Soap",
      "Market",
      "Bistro: My share",
      "Bistro: Friends' share",
    });
    expect(byName["Market: Milk 2 × 3.20"]!["note"], "weekly shop");
    expect(byName["Market: Soap"]!["note"], "");
    expect(byName["Bistro: Friends' share"]!["paired_transaction_fk"], isNotNull);
    Map<String, double> totalsAfter = {};
    for (sqlite.Row row in snapshot.select("SELECT category_fk, amount FROM transactions")) {
      String category = row["category_fk"] as String;
      totalsAfter[category] = (totalsAfter[category] ?? 0) + (row["amount"] as num).toDouble();
    }
    expect(totalsAfter, totalsBefore);
    expect(snapshot.select("SELECT name FROM sqlite_master WHERE name = 'composite_transactions'"),
        isEmpty);
    expect(
        await describeSchema(rawQuery(snapshot)),
        await describeSchema(rawQuery(
            cashewSchema('cashew_schema_v49.sql', 49, frozenTimestamp: '1767225600'))));
    snapshot.dispose();
  });
}

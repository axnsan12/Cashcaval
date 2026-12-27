import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

// The totals of an account's page ask the database about that account alone, however many accounts there are. A total
// of several accounts runs one query for each currency.
class _Selects extends QueryInterceptor {
  int count = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
      QueryExecutor executor, String statement, List<Object?> args) {
    count++;
    return executor.runSelect(statement, args);
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late AllWallets allWallets;
  final _Selects selects = _Selects();

  setUp(() async {
    await loadTestSettings({
      "selectedWalletPk": "0",
      "cachedCurrencyExchange": {"eur": 0.9, "ron": 4.5},
    });
    db = FinanceDatabase(
        NativeDatabase.memory(setup: registerSearchFunctions).interceptWith(selects));
    global.database = db;
    await db.into(db.categories).insert(
        CategoriesCompanion.insert(categoryPk: Value("food"), name: "Food", order: 0));
    for (int i = 0; i < 6; i++) {
      String pk = i.toString();
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(pk), name: "Account " + pk, order: i, currency: Value(i.isOdd ? "eur" : "ron")));
      for (double amount in [100.0 + i, -10.0 - i]) {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              name: "Row",
              amount: amount,
              note: "",
              categoryFk: "food",
              walletFk: Value(pk),
              dateCreated: Value(DateTime(2026, 3, 1 + i)),
              income: Value(amount > 0),
              paid: Value(true),
            ));
      }
    }
    List<TransactionWallet> wallets = await db.select(db.wallets).get();
    allWallets = AllWallets(
        list: wallets, indexedByPk: {for (TransactionWallet w in wallets) w.walletPk: w});
    selects.count = 0;
  });
  tearDown(() => db.close());

  Future<TotalWithCount> balance(List<String> walletPks) async => (await db
      .watchTotalWithCountOfWallet(
        isIncome: null,
        asBalance: true,
        allWallets: allWallets,
        searchFilters: SearchFilters(walletPks: walletPks),
      )
      .first)!;

  test("a total of one account runs one query", () async {
    TotalWithCount total = await balance(["2"]);
    expect(total.total, closeTo(90, 0.001));
    expect(total.count, 2);
    expect(selects.count, 1);
  });

  test("a total of some accounts, or of all of them, adds up their totals", () async {
    double some = (await balance(["0", "1", "4"])).total;
    expect(selects.count, 2);
    double each = 0;
    for (String pk in ["0", "1", "4"]) each += (await balance([pk])).total;
    expect(some, closeTo(each, 0.001));

    selects.count = 0;
    TotalWithCount all = await balance([]);
    expect(all.count, 12);
    expect(selects.count, 2);
  });

  test("the totals of a budget run one query for each currency", () async {
    Future<double> total({List<String>? walletPks}) async => (await db
        .watchTotalOfBudget(
          allWallets: allWallets,
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31),
          categoryFks: null,
          categoryFksExclude: null,
          budgetTransactionFilters: null,
          memberTransactionFilters: null,
          isIncome: false,
          walletPks: walletPks,
        )
        .first)!;
    double all = await total();
    expect(selects.count, 2);
    // Accounts 0, 2 and 4 hold lei and 1, 3 and 5 hold euros, at 5 lei for one euro.
    expect(all, closeTo(-(10 + 12 + 14) - 5 * (11 + 13 + 15), 0.001));
    selects.count = 0;
    expect(await total(walletPks: ["1", "4"]), closeTo(-14 - 5 * 11, 0.001));
    expect(selects.count, 2);

    selects.count = 0;
    List<CategoryWithTotal> categories = await db
        .watchTotalSpentInEachCategoryInTimeRangeFromCategories(
          allWallets: allWallets,
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31),
          categoryFks: null,
          categoryFksExclude: null,
          budgetTransactionFilters: null,
          memberTransactionFilters: null,
          isIncome: false,
        )
        .first;
    expect(selects.count, 2);
    expect(categories.single.total, closeTo(all, 0.001));
    expect(categories.single.transactionCount, 6);
  });

  test("a filter on an account that is gone still gives a total", () async {
    TotalWithCount total = await balance(["deleted"]);
    expect([total.total, total.count], [0, 0]);
  });

  test("the balance before a day keeps the account's own currency", () async {
    Map<String, double> before = await db
        .watchBalancesBeforeDateByCurrency(
          DateTime(2026, 4, 1), const [], true, true, null, null, null,
          walletPks: ["3"],
          allWallets: allWallets,
        )
        .first;
    expect(before["eur"], closeTo(90, 0.001));
    expect(before["ron"] ?? 0, 0);
    expect(selects.count, 1);
  });
}

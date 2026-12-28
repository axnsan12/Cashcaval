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

  group("the totals of a goal or a loan", () {
    // A payment of 20 in each of the six accounts: lei in 0, 2 and 4, euros in 1, 3 and 5.
    Future<Objective> objective(ObjectiveType type, {bool income = false}) async {
      Objective stored = await db.into(db.objectives).insertReturning(ObjectivesCompanion.insert(
            name: "Bicycle",
            amount: 1000,
            order: 0,
            type: Value(type),
            income: Value(income),
            walletFk: Value("0"),
          ));
      for (int i = 0; i < 6; i++) {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              name: "Payment",
              amount: 20,
              note: "",
              categoryFk: "food",
              walletFk: Value(i.toString()),
              income: Value(true),
              paid: Value(true),
              objectiveFk: Value(type == ObjectiveType.goal ? stored.objectivePk : null),
              objectiveLoanFk: Value(type == ObjectiveType.loan ? stored.objectivePk : null),
            ));
      }
      selects.count = 0;
      return stored;
    }

    // At 5 lei for one euro.
    const double paid = 3 * 20 + 3 * 20 * 5;

    test("run one query for each currency", () async {
      for (ObjectiveType type in ObjectiveType.values) {
        Objective stored = await objective(type);
        expect(await db.watchTotalTowardsObjective(allWallets, stored).first, closeTo(paid, 0.001));
        expect(selects.count, 2);
        selects.count = 0;
        expect(await db.getTotalTowardsObjective(allWallets, stored.objectivePk, type),
            closeTo(paid, 0.001));
        expect(selects.count, 2);
      }
    });

    test("of what was paid back run one query for each currency", () async {
      Objective stored = await objective(ObjectiveType.loan);
      expect(await db.watchTotalAmountObjectiveLoan(allWallets, stored).first, closeTo(paid, 0.001));
      expect(selects.count, 2);
    });
  });

  test("lent and borrowed loans in one currency count against each other", () async {
    // The accounts 0 and 2 hold lei, and 1 holds euros, at 5 lei for one euro.
    for ((String, String, double, bool) loan in [
      ("lent", "0", 300, true),
      ("borrowed", "0", 100, false),
      ("borrowed as well", "2", 50, false),
      ("borrowed in euros", "1", 10, false),
    ]) {
      await db.into(db.objectives).insert(ObjectivesCompanion.insert(
            name: loan.$1,
            walletFk: Value(loan.$2),
            amount: loan.$3,
            income: Value(loan.$4),
            order: 0,
            type: Value(ObjectiveType.loan),
          ));
    }
    Future<double> offset(bool? isCredit) async => (await db
            .watchTotalWithCountOfCreditDebtLongTermLoansOffset(
              allWallets: allWallets,
              isCredit: isCredit,
              selectedTab: null,
            )
            .first)!
        .total;
    selects.count = 0;
    expect(await offset(null), closeTo(-300 + 100 + 50 + 10 * 5, 0.001));
    expect(selects.count, 2);
    expect(await offset(true), closeTo(-300, 0.001));
    expect(await offset(false), closeTo(200, 0.001));
  });

  test("the limits of a budget add up with one query for each currency", () async {
    await db.into(db.categories).insert(CategoriesCompanion.insert(
        categoryPk: Value("fruit"), name: "Fruit", order: 1, mainCategoryPk: Value("food")));
    await db.into(db.budgets).insert(BudgetsCompanion.insert(
        budgetPk: Value("budget"),
        name: "Month",
        amount: 100,
        startDate: DateTime(2026, 3, 1),
        endDate: DateTime(2026, 4, 1),
        periodLength: 1,
        order: 0));
    for ((String, String, double) limit in [("food", "0", 40), ("food", "1", 6), ("fruit", "3", 2), ("fruit", "2", 7)]) {
      await db.into(db.categoryBudgetLimits).insert(CategoryBudgetLimitsCompanion.insert(
          categoryFk: limit.$1, budgetFk: "budget", walletFk: Value(limit.$2), amount: limit.$3));
    }
    selects.count = 0;
    double? main = await db
        .watchTotalOfCategoryLimitsInBudgetWithCategories(
          allWallets: allWallets,
          budgetPk: "budget",
          categoryPks: null,
          categoryPksExclude: null,
          isAbsoluteSpendingLimit: true,
        )
        .first;
    expect(main, closeTo(40 + 6 * 5, 0.001));
    expect(selects.count, 2);
    selects.count = 0;
    double? sub = await db
        .watchTotalOfCategoryLimitsInBudgetWithSubCategories(
          allWallets: allWallets,
          mainCategoryPk: "food",
          budgetPk: "budget",
          categoryPks: null,
          categoryPksExclude: null,
          isAbsoluteSpendingLimit: true,
        )
        .first;
    expect(sub, closeTo(7 + 2 * 5, 0.001));
    expect(selects.count, 2);
  });

  test("the total of the past days and the balance before a day run one query for each currency", () async {
    double? spent = await db
        .watchTotalSpentInTimeRangeFromCategories(
          allWallets: allWallets,
          start: DateTime(2026, 3, 1),
          end: DateTime(2026, 3, 31),
          categoryFks: null,
          categoryFksExclude: null,
          budgetTransactionFilters: null,
          memberTransactionFilters: null,
        )
        .first;
    // Each account has 100 + i coming in and 10 + i going out, so 90 is left.
    expect(spent, closeTo(3 * 90 + 3 * 90 * 5, 0.001));
    expect(selects.count, 2);

    selects.count = 0;
    Map<String, double> before = await db
        .watchBalancesBeforeDateByCurrency(
          DateTime(2026, 4, 1), const [], true, true, null, null, null,
          allWallets: allWallets,
        )
        .first;
    expect(before, {"ron": closeTo(270, 0.001), "eur": closeTo(270, 0.001)});
    expect(selects.count, 2);
  });

  test("the total of the selected transactions runs one query for each currency, and none without a selection", () async {
    List<String> pks = [for (Transaction t in await db.select(db.transactions).get()) t.transactionPk];
    selects.count = 0;
    expect(await db.watchTotalSpentGivenList(allWallets, pks).first, closeTo(3 * 90 + 3 * 90 * 5, 0.001));
    expect(selects.count, 2);
    selects.count = 0;
    expect(await db.watchTotalSpentGivenList(allWallets, []).first, 0);
    expect(selects.count, 0);
  });

  test("a caller who only watches a category runs one query", () async {
    expect((await db.getCategory("food").$1.first).name, "Food");
    expect(selects.count, 1);
    selects.count = 0;
    expect((await db.getCategory("food").$2).name, "Food");
    expect(selects.count, 1);
  });
}

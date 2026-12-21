import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/addBudgetPage.dart';
import 'package:budget/pages/editBudgetLimitsPage.dart';
import 'package:budget/struct/budgetTransactionTypes.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionSort.dart';
import 'package:budget/widgets/budgetTransactionTypes.dart';
import 'package:budget/widgets/categoryEntry.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/incomeExpenseTabSelector.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

const BudgetTransactionFilters defaultFilter =
    BudgetTransactionFilters.defaultBudgetTransactionFilters;

TransactionWallet wallet(String pk) {
  return TransactionWallet(
    walletPk: pk,
    name: "Account " + pk,
    colour: "#ff0000",
    dateCreated: DateTime(2026),
    order: 0,
    currency: "usd",
    decimals: 2,
    archived: false,
  );
}

AllWallets allWalletsOf(List<TransactionWallet> wallets) {
  return AllWallets(
    list: wallets,
    indexedByPk: {for (TransactionWallet w in wallets) w.walletPk: w},
  );
}

Budget budget({
  String pk = "b",
  bool manual = false,
  bool savings = false,
  List<BudgetTransactionFilters>? filters = const [defaultFilter],
  List<String>? walletFks,
}) {
  return Budget(
    budgetPk: pk,
    name: "Budget " + pk,
    amount: 100,
    startDate: DateTime(2026, 1, 1),
    endDate: DateTime(2026, 1, 31),
    walletFks: walletFks,
    income: savings,
    archived: false,
    addedTransactionsOnly: manual,
    periodLength: 1,
    reoccurrence: BudgetReoccurence.monthly,
    dateCreated: DateTime(2026),
    pinned: true,
    order: 0,
    walletFk: "0",
    budgetTransactionFilters: filters,
    isAbsoluteSpendingLimit: false,
  );
}

Future<void> insertTransaction(
  FinanceDatabase db,
  String pk, {
  required double amount,
  String categoryFk = "1",
  String walletFk = "0",
  TransactionSpecialType? type,
  String? addedToBudgetPk,
  String? goalPk,
  String? loanPk,
}) async {
  await db.into(db.transactions).insert(TransactionsCompanion.insert(
        transactionPk: Value(pk),
        name: pk,
        amount: amount,
        note: "",
        categoryFk: categoryFk,
        walletFk: Value(walletFk),
        income: Value(amount > 0),
        paid: Value(true),
        type: Value(type),
        sharedReferenceBudgetPk: Value(addedToBudgetPk),
        objectiveFk: Value(goalPk),
        objectiveLoanFk: Value(loanPk),
        dateCreated: Value(DateTime(2026, 1, 15)),
        dateTimeModified: Value(DateTime(2026, 1, 15)),
      ));
}

Future<void> insertCategories(FinanceDatabase db) async {
  await db.into(db.categories).insert(CategoriesCompanion.insert(
      categoryPk: Value("0"), name: "Balance Correction", order: 0));
  await db.into(db.categories).insert(CategoriesCompanion.insert(
      categoryPk: Value("1"), name: "Food", order: 1));
}

// One transaction of each kind a budget can include or leave out.
Future<void> insertFixture(FinanceDatabase db) async {
  await insertCategories(db);
  await insertTransaction(db, "expense", amount: -10);
  await insertTransaction(db, "income", amount: 20);
  await insertTransaction(db, "lent",
      amount: -5, type: TransactionSpecialType.credit);
  await insertTransaction(db, "borrowed",
      amount: 5, type: TransactionSpecialType.debt);
  await insertTransaction(db, "loanPayment", amount: -3, loanPk: "loan");
  await insertTransaction(db, "correction", amount: -7, categoryFk: "0");
  await insertTransaction(db, "inManual", amount: -4, addedToBudgetPk: "m");
  await insertTransaction(db, "inGoal", amount: -6, goalPk: "goal");
  await insertTransaction(db, "otherAccount", amount: -8, walletFk: "w2");
}

// Lists the transactions of [budget] the way the budget page queries them.
Future<List<String>> includedIn(FinanceDatabase db, Budget budget) async {
  List<TransactionWithCategory> rows = await db
      .getTransactionCategoryWithDay(
        budget.startDate,
        budget.endDate,
        categoryFks: budget.categoryFks,
        categoryFksExclude: budget.categoryFksExclude,
        walletFks: budget.walletFks ?? [],
        budgetTransactionFilters: budget.budgetTransactionFilters,
        memberTransactionFilters: budget.memberTransactionFilters,
        onlyShowTransactionsBelongingToBudgetPk:
            budget.addedTransactionsOnly ? budget.budgetPk : null,
        budget: budget,
      )
      .first;
  return rows.map((row) => row.transaction.transactionPk).toList()..sort();
}

Future<void> pumpFrames(WidgetTester tester, [int count = 10]) async {
  for (int i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  group('toggleBudgetTransactionFilter', () {
    test('Default turns on transactions added to budgets, shared and goals',
        () {
      expect(defaultOnBudgetTransactionFilters, [
        BudgetTransactionFilters.addedToOtherBudget,
        BudgetTransactionFilters.sharedToOtherBudget,
        BudgetTransactionFilters.addedToObjective,
      ]);
    });

    test('leaving Default keeps what Default included', () {
      expect(
          toggleBudgetTransactionFilter(
              [defaultFilter], BudgetTransactionFilters.includeIncome),
          [
            BudgetTransactionFilters.addedToOtherBudget,
            BudgetTransactionFilters.sharedToOtherBudget,
            BudgetTransactionFilters.includeIncome,
            BudgetTransactionFilters.addedToObjective,
          ]);
      expect(
          toggleBudgetTransactionFilter(
              [defaultFilter], BudgetTransactionFilters.addedToObjective),
          [
            BudgetTransactionFilters.addedToOtherBudget,
            BudgetTransactionFilters.sharedToOtherBudget,
          ]);
    });

    test('a list equal to Default becomes Default again', () {
      List<BudgetTransactionFilters> withIncome = toggleBudgetTransactionFilter(
          [defaultFilter], BudgetTransactionFilters.includeIncome);
      expect(
          toggleBudgetTransactionFilter(
              withIncome, BudgetTransactionFilters.includeIncome),
          [defaultFilter]);
    });

    test('a tap on Default selects Default, also when it is selected', () {
      expect(
          toggleBudgetTransactionFilter(
              [BudgetTransactionFilters.includeIncome], defaultFilter),
          [defaultFilter]);
      expect(toggleBudgetTransactionFilter([defaultFilter], defaultFilter),
          [defaultFilter]);
    });

    test('null filters stand for every type', () {
      expect(explicitBudgetTransactionFilters(null),
          BudgetTransactionFilters.values.toSet()..remove(defaultFilter));
      expect(
          toggleBudgetTransactionFilter(
                  null, BudgetTransactionFilters.includeDebtAndCredit)
              .contains(BudgetTransactionFilters.includeDebtAndCredit),
          isFalse);
      expect(
          isBudgetTransactionFilterShownSelected(
              null, BudgetTransactionFilters.includeIncome),
          isTrue);
      expect(isBudgetTransactionFilterShownSelected(null, defaultFilter),
          isFalse);
    });
  });

  group('budgetTransactionFiltersToSave', () {
    test('a new manual budget stores no filters', () {
      expect(
          budgetTransactionFiltersToSave(
              addedTransactionsOnly: true,
              shared: false,
              selected: [defaultFilter]),
          isNull);
    });

    test('an existing manual budget keeps its stored filters', () {
      Budget existing = budget(
          manual: true, filters: [BudgetTransactionFilters.includeIncome]);
      expect(
          budgetTransactionFiltersToSave(
              addedTransactionsOnly: true,
              shared: false,
              selected: [defaultFilter],
              existing: existing),
          [BudgetTransactionFilters.includeIncome]);
    });

    test('an automatic budget stores the selection, shared ones nothing', () {
      expect(
          budgetTransactionFiltersToSave(
              addedTransactionsOnly: false,
              shared: false,
              selected: [defaultFilter]),
          [defaultFilter]);
      expect(
          budgetTransactionFiltersToSave(
              addedTransactionsOnly: false,
              shared: true,
              selected: [defaultFilter]),
          isNull);
    });
  });

  group('transactions a budget includes', () {
    late FinanceDatabase db;
    setUp(() async {
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      await insertFixture(db);
    });
    tearDown(() => db.close());

    test('an automatic expense budget on Default', () async {
      expect(await includedIn(db, budget()),
          ["expense", "inGoal", "inManual", "otherAccount"]);
    });

    test('Income adds income and keeps what Default included', () async {
      List<BudgetTransactionFilters> filters = toggleBudgetTransactionFilter(
          [defaultFilter], BudgetTransactionFilters.includeIncome);
      expect(await includedIn(db, budget(filters: filters)),
          ["expense", "inGoal", "inManual", "income", "otherAccount"]);
    });

    test('Lent and Borrowed adds loans of the budget\'s direction', () async {
      List<BudgetTransactionFilters> filters = toggleBudgetTransactionFilter(
          [defaultFilter], BudgetTransactionFilters.includeDebtAndCredit);
      expect(await includedIn(db, budget(filters: filters)), [
        "expense",
        "inGoal",
        "inManual",
        "lent",
        "loanPayment",
        "otherAccount"
      ]);
      filters = toggleBudgetTransactionFilter(
          filters, BudgetTransactionFilters.includeIncome);
      expect(await includedIn(db, budget(filters: filters)),
          containsAll(["lent", "borrowed", "loanPayment", "income"]));
    });

    test('dropping Added to Manual Budgets and Added to Goal', () async {
      List<BudgetTransactionFilters> filters = toggleBudgetTransactionFilter(
          [defaultFilter], BudgetTransactionFilters.addedToOtherBudget);
      filters = toggleBudgetTransactionFilter(
          filters, BudgetTransactionFilters.addedToObjective);
      expect(await includedIn(db, budget(filters: filters)),
          ["expense", "otherAccount"]);
    });

    test('Balance Correction adds the correction category', () async {
      List<BudgetTransactionFilters> filters = toggleBudgetTransactionFilter(
          [defaultFilter], BudgetTransactionFilters.includeBalanceCorrection);
      expect(await includedIn(db, budget(filters: filters)),
          contains("correction"));
    });

    test('a savings budget counts income, and expenses on request', () async {
      expect(await includedIn(db, budget(savings: true)), ["income"]);
      List<BudgetTransactionFilters> filters = toggleBudgetTransactionFilter(
          [defaultFilter], BudgetTransactionFilters.includeIncome);
      expect(await includedIn(db, budget(savings: true, filters: filters)),
          ["expense", "inGoal", "inManual", "income", "otherAccount"]);
    });

    test('null filters on an automatic budget include every type', () async {
      expect(await includedIn(db, budget(filters: null)), [
        "borrowed",
        "correction",
        "expense",
        "inGoal",
        "inManual",
        "income",
        "lent",
        "loanPayment",
        "otherAccount"
      ]);
    });

    test('included accounts limit the budget', () async {
      expect(await includedIn(db, budget(walletFks: ["0"])),
          ["expense", "inGoal", "inManual"]);
    });

    test('a manual budget counts only the transactions added to it',
        () async {
      expect(await includedIn(db, budget(pk: "m", manual: true, filters: null)),
          ["inManual"]);
    });
  });

  group('type sheets', () {
    // Each tap closes the sheet, so every pick starts from a fresh sheet.
    Future<List<bool>> pickFirstSheet(WidgetTester tester, String text) async {
      List<bool> picked = [];
      await tester.pumpWidget(cashcavalTestApp(
          SelectBudgetTypePopup(onSelected: (manual) => picked.add(manual))));
      await tester.tap(find.text(text));
      await tester.pumpWidget(Container());
      return picked;
    }

    Future<List<bool>> pickSecondSheet(
        WidgetTester tester, String text) async {
      List<bool> picked = [];
      await tester.pumpWidget(cashcavalTestApp(SelectBudgetIncomeTypePopup(
          setBudgetIncome: (income) => picked.add(income))));
      await tester.tap(find.text(text));
      await tester.pumpWidget(Container());
      return picked;
    }

    testWidgets('the first sheet offers Automatic, then Manual',
        (tester) async {
      await loadTestSettings();
      await tester.pumpWidget(
          cashcavalTestApp(SelectBudgetTypePopup(onSelected: (_) {})));
      expect(find.text("automatic-budget-description"), findsOneWidget);
      expect(find.text("automatic-budget-examples"), findsOneWidget);
      expect(find.text("manual-budget-examples"), findsOneWidget);
      expect(
          tester.getTopLeft(find.text("automatic-budget")).dy,
          lessThan(tester.getTopLeft(find.text("manual-budget")).dy));
      expect(await pickFirstSheet(tester, "manual-budget-description"),
          [true]);
      expect(await pickFirstSheet(tester, "automatic-budget-description"),
          [false]);
    });

    testWidgets('the second sheet offers Expense, then Savings',
        (tester) async {
      await loadTestSettings();
      await tester.pumpWidget(cashcavalTestApp(
          SelectBudgetIncomeTypePopup(setBudgetIncome: (_) {})));
      expect(
          tester.getTopLeft(find.text("expense-budget")).dy,
          lessThan(tester.getTopLeft(find.text("savings-budget")).dy));
      expect(await pickSecondSheet(tester, "savings-budget-description-1"),
          [true]);
      expect(await pickSecondSheet(tester, "expense-budget-description-1"),
          [false]);
    });
  });

  group('included transaction types', () {
    testWidgets('the chips are Default, Income and Lent and Borrowed',
        (tester) async {
      await loadTestSettings();
      List<BudgetTransactionFilters>? filters = [defaultFilter];
      int infoTaps = 0;
      await tester.pumpWidget(cashcavalTestApp(StatefulBuilder(
        builder: (context, setState) => IncludedTransactionTypeChips(
          isIncomeBudget: false,
          filters: filters,
          onChanged: (value) => setState(() => filters = value),
          onInfo: () => infoTaps++,
        ),
      )));
      // The chip row takes its height from a measured chip on the next frame.
      await tester.pump();
      // SelectChips also lays out a hidden copy of each label to measure it.
      expect(find.text("default").hitTestable(), findsOneWidget);
      expect(find.text("include-income").hitTestable(), findsOneWidget);
      expect(
          find.text("include-debt-and-credit").hitTestable(), findsOneWidget);
      expect(find.text("added-to-other-budgets"), findsNothing);
      await tester.tap(find.text("include-income").hitTestable());
      await tester.pump();
      expect(filters, contains(BudgetTransactionFilters.includeIncome));
      expect(filters, contains(BudgetTransactionFilters.addedToOtherBudget));
      expect(filters, isNot(contains(defaultFilter)));
      await tester.tap(find.text("default").hitTestable());
      await tester.pump();
      expect(filters, [defaultFilter]);
      await tester.tap(find.byTooltip("info"));
      expect(infoTaps, 1);
      // Lets the chips' start-up animation timer finish.
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('a savings budget\'s chip reads Expense', (tester) async {
      await loadTestSettings();
      await tester.pumpWidget(cashcavalTestApp(IncludedTransactionTypeChips(
        isIncomeBudget: true,
        filters: [defaultFilter],
        onChanged: (_) {},
        onInfo: () {},
      )));
      await tester.pump();
      expect(find.text("include-expense").hitTestable(), findsOneWidget);
      expect(find.text("include-income"), findsNothing);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('the sheet fixes Expense on an expense budget',
        (tester) async {
      await loadTestSettings();
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      List<List<BudgetTransactionFilters>> changes = [];
      await tester.pumpWidget(cashcavalTestApp(IncludedTransactionTypesSheet(
        isIncomeBudget: false,
        filters: [defaultFilter],
        onChanged: changes.add,
      )));
      expect(find.text("included-transaction-types-expense"), findsOneWidget);
      expect(find.text("expense"), findsOneWidget);
      expect(find.text("expense-always-included"), findsOneWidget);
      expect(find.text("income-offsets-expenses"), findsOneWidget);
      expect(find.text("include-loans-description"), findsOneWidget);
      expect(find.text("added-to-other-budgets"), findsOneWidget);
      expect(find.text("added-to-goal"), findsOneWidget);
      expect(find.text("balance-correction"), findsNothing);
      // The fixed row ignores taps.
      await tester.tap(find.text("expense-always-included"));
      expect(changes, isEmpty);
      await tester.tap(find.text("include-loans-description"));
      await tester.pump();
      expect(changes.single,
          contains(BudgetTransactionFilters.includeDebtAndCredit));
    });

    testWidgets('the sheet fixes Income on a savings budget', (tester) async {
      await loadTestSettings();
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(cashcavalTestApp(IncludedTransactionTypesSheet(
        isIncomeBudget: true,
        filters: [defaultFilter],
        onChanged: (_) {},
        showBalanceCorrection: true,
      )));
      expect(find.text("included-transaction-types-savings"), findsOneWidget);
      expect(find.text("income"), findsOneWidget);
      expect(find.text("income-always-included"), findsOneWidget);
      expect(find.text("include-expense"), findsOneWidget);
      expect(find.text("expenses-offset-savings"), findsOneWidget);
      expect(find.text("balance-correction"), findsOneWidget);
    });
  });

  group('Add Budget page', () {
    Future<FinanceDatabase> pumpPage(WidgetTester tester, Widget page,
        {List<Budget> budgets = const []}) async {
      FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      await tester.runAsync(() async {
        await insertCategories(db);
        for (Budget budget in budgets) {
          await db.into(db.budgets).insert(budget);
        }
        await db.into(db.wallets).insert(WalletsCompanion.insert(
            walletPk: Value("0"),
            name: "Account 0",
            order: 0,
            dateCreated: Value(DateTime(2026))));
      });
      await loadTestSettings();
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(Provider<AllWallets>.value(
        value: allWalletsOf([wallet("0")]),
        child: MaterialApp(
          theme: getLightTheme(),
          builder: (context, child) => Stack(
            children: [child!, GlobalSnackbar(key: snackbarKey)],
          ),
          home: page,
        ),
      ));
      await pumpFrames(tester);
      return db;
    }

    Future<void> closePage(WidgetTester tester, FinanceDatabase db) async {
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 2));
      db.close();
      await tester.pump(const Duration(seconds: 1));
    }

    IncomeExpenseTabSelector typeTabs(WidgetTester tester) =>
        tester.widget<IncomeExpenseTabSelector>(
            find.byType(IncomeExpenseTabSelector).at(1));
    IncomeExpenseTabSelector kindTabs(WidgetTester tester) =>
        tester.widget<IncomeExpenseTabSelector>(
            find.byType(IncomeExpenseTabSelector).at(0));

    testWidgets('a new budget runs both sheets and sets both tab bars',
        (tester) async {
      FinanceDatabase db = await pumpPage(
          tester,
          AddBudgetPage(
              routesToPopAfterDelete: RoutesToPopAfterDelete.None));
      expect(find.text("automatic-budget-description"), findsOneWidget);
      await tester.tap(find.text("manual-budget-description"));
      await pumpFrames(tester);
      expect(find.text("savings-budget-description-1"), findsOneWidget);
      await tester.tap(find.text("savings-budget-description-1"));
      await pumpFrames(tester);

      expect(kindTabs(tester).initialTabIsIncome, isTrue);
      expect(typeTabs(tester).initialTabIsIncome, isTrue);
      expect(find.text("manual-budget-box-description"), findsOneWidget);
      expect(find.text("added-only-description-1"), findsOneWidget);

      // The Automatic tab shows the sections; the chip reads Expense on a
      // savings budget.
      await tester.tap(find.text("automatic-budget").last);
      await pumpFrames(tester);
      expect(typeTabs(tester).initialTabIsIncome, isFalse);
      expect(find.text("included-transaction-types"), findsOneWidget);
      expect(find.text("included-accounts"), findsOneWidget);
      expect(find.text("included-categories"), findsOneWidget);
      expect(find.text("excluded-categories"), findsOneWidget);
      expect(find.text("none-excluded"), findsOneWidget);
      expect(find.text("include-expense"), findsOneWidget);

      // A change after the sheets asks before leaving.
      await tester.binding.handlePopRoute();
      await pumpFrames(tester);
      expect(find.text("discard-changes"), findsOneWidget);
      expect(tester.takeException(), isNull);
      await closePage(tester, db);
    });

    testWidgets('leaving untouched after the sheets asks nothing',
        (tester) async {
      FinanceDatabase db = await pumpPage(
          tester,
          AddBudgetPage(
              routesToPopAfterDelete: RoutesToPopAfterDelete.None));
      await tester.tap(find.text("automatic-budget-description"));
      await pumpFrames(tester);
      await tester.tap(find.text("savings-budget-description-1"));
      await pumpFrames(tester);
      await tester.binding.handlePopRoute();
      await pumpFrames(tester);
      expect(find.text("discard-changes"), findsNothing);
      await closePage(tester, db);
    });

    testWidgets('the app bar info opens the Budgets popup', (tester) async {
      FinanceDatabase db = await pumpPage(
          tester,
          AddBudgetPage(
              isAddedOnlyBudget: true,
              routesToPopAfterDelete: RoutesToPopAfterDelete.None));
      expect(typeTabs(tester).initialTabIsIncome, isTrue);
      await tester.tap(find.byTooltip("info").first);
      await pumpFrames(tester);
      expect(find.text("budgets-info"), findsOneWidget);
      await closePage(tester, db);
    });

    testWidgets('an existing budget keeps its type', (tester) async {
      Budget existing = budget(pk: "e");
      FinanceDatabase db = await pumpPage(
          tester,
          AddBudgetPage(
              budget: existing,
              routesToPopAfterDelete: RoutesToPopAfterDelete.None),
          budgets: [existing]);
      expect(find.text("automatic-budget-description"), findsNothing);
      expect(typeTabs(tester).initialTabIsIncome, isFalse);
      await tester.tap(find.text("manual-budget").last);
      await pumpFrames(tester);
      expect(typeTabs(tester).initialTabIsIncome, isFalse);
      expect(find.text("budget-type-locked"), findsOneWidget);
      expect(find.text("manual-budget-box-description"), findsNothing);
      // Nothing changed, so back leaves without asking.
      await tester.binding.handlePopRoute();
      await pumpFrames(tester);
      expect(find.text("discard-changes"), findsNothing);
      // Lets the snackbar leave before the page goes.
      await pumpFrames(tester, 80);
      await closePage(tester, db);
    });

    testWidgets('an existing manual budget shows the Manual box',
        (tester) async {
      Budget existing = budget(pk: "m", manual: true, filters: null);
      FinanceDatabase db = await pumpPage(
          tester,
          AddBudgetPage(
              budget: existing,
              routesToPopAfterDelete: RoutesToPopAfterDelete.None));
      expect(typeTabs(tester).initialTabIsIncome, isTrue);
      expect(find.text("manual-budget-box-description"), findsOneWidget);
      expect(find.text("included-accounts"), findsNothing);
      await closePage(tester, db);
    });
  });

  group('category limits', () {
    testWidgets('Limit Total Type switches spent and remaining',
        (tester) async {
      await loadTestSettings();
      await tester.pumpWidget(cashcavalTestApp(
          CategoryLimitTotalTypeSetting(isIncomeBudget: true)));
      expect(find.text("limit-total-type"), findsOneWidget);
      expect(find.text("limit-total-saved"), findsOneWidget);
      await tester.tap(find.text("limit-total-type"));
      await pumpFrames(tester);
      expect(find.text("total-saved-example"), findsOneWidget);
      expect(find.text("total-remaining-example"), findsOneWidget);
      await tester.tap(find.text("limit-total-remaining"));
      await pumpFrames(tester);
      expect(appStateSettings["showTotalSpentForCategoryLimits"], isFalse);
      expect(find.text("limit-total-remaining"), findsOneWidget);
    });

    testWidgets('a row with a limit shows what is left in Remaining mode',
        (tester) async {
      await loadTestSettings({"showTotalSpentForCategoryLimits": false});
      TransactionCategory category = TransactionCategory(
        categoryPk: "1",
        name: "Food",
        dateCreated: DateTime(2026),
        order: 0,
        income: false,
        archived: false,
      );
      Widget entry(double spent) => Provider<AllWallets>.value(
            value: allWalletsOf([wallet("0")]),
            child: cashcavalTestApp(CategoryEntry(
              category: category,
              transactionCount: 1,
              categorySpent: spent,
              totalSpent: spent,
              onTap: (_, __) {},
              selected: false,
              allSelected: true,
              isAbsoluteSpendingLimit: true,
              budgetLimit: 100,
              categoryBudgetLimit: CategoryBudgetLimit(
                categoryLimitPk: "l",
                categoryFk: "1",
                budgetFk: "b",
                amount: 40,
                walletFk: "0",
              ),
            )),
          );
      String limitText(WidgetTester tester) => tester
          .widgetList<TextFont>(find.byType(TextFont))
          .map((text) => text.text)
          .firstWhere((text) => text.contains("amount-of"));
      await tester.pumpWidget(entry(-10));
      expect(limitText(tester), startsWith(" remaining-amount-of "));
      await tester.pumpWidget(entry(-50));
      expect(limitText(tester), startsWith(" overspent-amount-of "));
    });
  });

  test('the budget pages keep their own sort', () {
    expect(TransactionSort.ofBudgetPages({}), TransactionSort.defaultSort);
    expect(
        TransactionSort.ofBudgetPages(
            {TransactionSort.budgetPagesSettingsKey: "amount:asc"}),
        TransactionSort(TransactionSortField.amount, descending: false));
  });
}

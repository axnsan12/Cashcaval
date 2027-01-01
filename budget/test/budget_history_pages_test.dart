import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/addBudgetPage.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/pages/budgetPage.dart';
import 'package:budget/pages/editBudgetLimitsPage.dart';
import 'package:budget/pages/pastBudgetsPage.dart';
import 'package:budget/struct/budgetHistory.dart';
import 'package:budget/struct/budgetHistoryStorage.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settingsTables.dart' show dayOf;
import 'package:budget/widgets/budgetContainer.dart' show BudgetTimeline;
import 'package:budget/widgets/budgetHistory/budgetAppliesTo.dart';
import 'package:budget/widgets/budgetHistory/budgetChange.dart';
import 'package:budget/widgets/budgetHistoryLineGraph.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/day_text.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// The screens of docs/features/budget-history.md §10 on a 360 dp wide phone. "Household" is an invented
// budget of 1,200 a month. It had 1,000 a month until the current month began.

const Size phone = Size(360, 800);

final TransactionWallet card = TransactionWallet(
  walletPk: "0",
  name: "Card",
  dateCreated: DateTime(2026),
  order: 0,
  currency: "usd",
  decimals: 2,
  archived: false,
);

DateTime month(int offset) => DateTime(DateTime.now().year, DateTime.now().month + offset);
DateTime lastDay(int offset) => DateTime(month(offset).year, month(offset).month + 1, 0);
String short(DateTime day) => DateFormat.MMMd("en").format(day);
String shortYear(DateTime day) => DateFormat.yMMMd("en").format(day);
String nameOf(int offset) => DateFormat.yMMMM("en").format(month(offset));

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
    await loadCurrencyJSON();
    await loadAppFonts();
  });

  Budget household({double amount = 1200}) => Budget(
    budgetPk: "household",
    name: "Household",
    amount: amount,
    startDate: month(-12),
    endDate: month(-12),
    income: false,
    archived: false,
    addedTransactionsOnly: false,
    periodLength: 1,
    reoccurrence: BudgetReoccurence.monthly,
    dateCreated: month(-12),
    pinned: true,
    order: 0,
    walletFk: "0",
    budgetTransactionFilters: const [BudgetTransactionFilters.defaultBudgetTransactionFilters],
    isAbsoluteSpendingLimit: true,
  );

  Future<void> seed(WidgetTester tester, {bool changed = true}) async {
    await loadTestSettings({"selectedWalletPk": "0"});
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    await tester.runAsync(() async {
      await db.into(db.wallets).insert(card);
      for ((String, String) category in [("food", "Groceries"), ("fun", "Eating Out")]) {
        await db
            .into(db.categories)
            .insert(
              CategoriesCompanion.insert(
                categoryPk: Value(category.$1),
                name: category.$2,
                order: 0,
                iconName: const Value("groceries.png"),
              ),
            );
      }
      await db.into(db.budgets).insert(household(amount: changed ? 1200 : 1000));
      await db
          .into(db.categoryBudgetLimits)
          .insert(
            CategoryBudgetLimitsCompanion.insert(
              categoryLimitPk: const Value("l"),
              categoryFk: "food",
              budgetFk: "household",
              amount: changed ? 500 : 400,
            ),
          );
      if (changed) {
        await db
            .into(db.budgetSpans)
            .insert(
              BudgetSpansCompanion.insert(
                budgetSpanPk: "household:" + dayOf(month(0)),
                budgetFk: "household",
                untilDay: dayOf(month(0)),
                amount: 1000,
                walletFk: "0",
                income: false,
                startDate: month(-12),
                periodLength: 1,
                reoccurrence: const Value(BudgetReoccurence.monthly),
                budgetTransactionFilters: const Value([
                  BudgetTransactionFilters.defaultBudgetTransactionFilters,
                ]),
                isAbsoluteSpendingLimit: true,
                categoryLimits: const [
                  SpanCategoryLimit(categoryFk: "food", amount: 400, walletFk: "0"),
                ],
              ),
            );
      }
      for ((int, double) spent in [(0, 655), (-1, 940), (-2, 1010)]) {
        await db
            .into(db.transactions)
            .insert(
              TransactionsCompanion.insert(
                transactionPk: Value("t${spent.$1}"),
                name: "Greenmarket",
                amount: -spent.$2,
                note: "",
                categoryFk: "food",
                walletFk: const Value("0"),
                dateCreated: Value(month(spent.$1)),
                paid: const Value(true),
              ),
            );
      }
      currentBudgetHistories = await loadBudgetHistories(db);
    });
    tester.view.physicalSize = phone;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Future<void> pumpPage(WidgetTester tester, Widget page, {double textScale = 1}) async {
    AllWallets allWallets = AllWallets(list: [card], indexedByPk: {"0": card});
    await tester.pumpWidget(
      EasyLocalization(
        supportedLocales: const [Locale("en")],
        startLocale: const Locale("en"),
        fallbackLocale: const Locale("en"),
        saveLocale: false,
        path: "unused",
        assetLoader: const EnglishTranslations(),
        child: MultiProvider(
          providers: [
            Provider<AllWallets>.value(value: allWallets),
            Provider<AllTags>.value(
              value: AllTags(list: [], byTransactionPk: {}),
            ),
            Provider<AllPeople>.value(
              value: AllPeople(list: [], byTransactionPk: {}),
            ),
            ChangeNotifierProvider<SelectedWalletPk>.value(
              value: SelectedWalletPk(selectedWalletPk: "0"),
            ),
          ],
          child: Builder(
            builder: (context) => MaterialApp(
              navigatorKey: navigatorKey,
              theme: getLightTheme(),
              localizationsDelegates: context.localizationDelegates,
              supportedLocales: context.supportedLocales,
              locale: context.locale,
              builder: (context, child) => WatchBudgetHistories(
                child: MediaQuery(
                  data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
                  child: Stack(
                    children: [
                      child!,
                      GlobalSnackbar(key: snackbarKey),
                    ],
                  ),
                ),
              ),
              home: const Scaffold(),
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => page));
    await settle(tester, rounds: 12);
  }

  Future<void> closePage(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
    await tester.pumpWidget(Container());
    await tester.pump(const Duration(seconds: 1));
    db.close();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> tapText(WidgetTester tester, String text) async {
    if (find.text(text).hitTestable().evaluate().isEmpty) {
      await tester.ensureVisible(find.text(text).last);
      await tester.pump();
    }
    await tester.tap(find.text(text).hitTestable().last);
    await settle(tester, rounds: 8);
  }

  Finder shows(String text) => find.textContaining(text, findRichText: true);

  Future<List<String>> stored(WidgetTester tester) async => (await tester.runAsync(
    () async => [
      for (BudgetSpan span in await (db.select(
        db.budgetSpans,
      )..orderBy([(s) => OrderingTerm.asc(s.untilDay)])).get())
        "${span.untilDay}: ${span.amount.toInt()} ${span.income ? "savings" : "expense"}",
      for (Budget budget in await db.select(db.budgets).get())
        "row: ${budget.amount.toInt()} ${budget.income ? "savings" : "expense"}",
    ],
  ))!;

  AddBudgetPage editPage({DateTime? pastPeriodDay, double amount = 1200}) => AddBudgetPage(
    budget: household(amount: amount),
    pastPeriodDay: pastPeriodDay,
    routesToPopAfterDelete: RoutesToPopAfterDelete.None,
  );

  for (double textScale in [1.0, 1.5]) {
    group("at text scale $textScale", () {
      testWidgets("BH-01: a change counts from the current period on", (tester) async {
        await seed(tester, changed: false);
        await pumpPage(tester, editPage(amount: 1000), textScale: textScale);
        expect(find.text("Applies To"), findsOneWidget);
        expect(find.text("From " + short(month(0))), findsOneWidget);
        RenderParagraph title = tester.renderObject(
          find.descendant(of: find.text("Applies To"), matching: find.byType(RichText)),
        );
        expect(title.didExceedMaxLines, false);
        await tapText(tester, "Savings Budget");
        await tapText(tester, "Save Changes");
        expect(await stored(tester), [dayOf(month(0)) + ": 1000 expense", "row: 1000 savings"]);
        await closePage(tester);
      });

      testWidgets("BH-02 and BH-03: the choices and the two lists", (tester) async {
        await seed(tester);
        await pumpPage(tester, editPage(), textScale: textScale);
        await tapText(tester, "Applies To");
        expect(find.text(shortYear(month(0)) + " and later"), findsOneWidget);
        expect(find.text(short(month(0)) + " – " + shortYear(lastDay(0))), findsOneWidget);
        expect(find.text("Past periods change too"), findsOneWidget);
        await tapText(tester, "Choose Periods");
        expect(find.text(nameOf(0)), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey("budget-applies-first")));
        await settle(tester, rounds: 8);
        Finder current = find.text("Current Period");
        Finder row = find.ancestor(of: current, matching: find.byType(Tappable)).first;
        expect(tester.getRect(row).right - tester.getRect(current).right, closeTo(16, 0.5));
        Finder name = find.descendant(of: row, matching: find.text(nameOf(0)));
        expect(tester.getSize(current).height, lessThan(tester.getSize(name).height));
        await tapText(tester, "First period");
        await tester.tap(find.byKey(const ValueKey("budget-applies-last")));
        await settle(tester, rounds: 8);
        await tapText(tester, nameOf(-3));
        expect(tester.takeException(), isNull);
        await tapText(tester, "Done");
        expect(shows("Until " + short(lastDay(-3))), findsOneWidget);
        await tapText(tester, "Savings Budget");
        await tapText(tester, "Save Changes");
        expect(await stored(tester), [
          dayOf(month(-2)) + ": 1000 savings",
          dayOf(month(0)) + ": 1000 expense",
          "row: 1200 expense",
        ]);
        await closePage(tester);
      });

      testWidgets("BH-04: the limits of a past period", (tester) async {
        await seed(tester);
        await pumpPage(
          tester,
          EditBudgetLimitsPage(budget: household(), periodDay: month(-1)),
          textScale: textScale,
        );
        expect(find.text(nameOf(-1)), findsOneWidget);
        expect(shows(r"$400"), findsWidgets);
        expect(shows(r"$500"), findsNothing);
        await tapText(tester, "Groceries");
        expect(find.text("Groceries · " + nameOf(-1)), findsOneWidget);
        await closePage(tester);
      });

      testWidgets("BH-05 and BH-06: history, and a change applied to the past", (tester) async {
        await seed(tester);
        await pumpPage(tester, const PastBudgetsPage(budgetPk: "household"), textScale: textScale);
        BudgetHistoryLineGraph graph = tester.widget(find.byType(BudgetHistoryLineGraph));
        expect(graph.limits!.take(3), [1200, 1000, 1000]);
        // The month names under the graph have the height of their line, with the descenders.
        RenderParagraph months = tester.renderObject(find.descendant(
          of: find.descendant(
            of: find.byType(BudgetHistoryLineGraph),
            matching: find.text(DateFormat("MMM", "en").format(month(-1))),
          ),
          matching: find.byType(RichText),
        ));
        expect(months.size.height,
            greaterThanOrEqualTo(months.getMaxIntrinsicHeight(double.infinity)));
        String line = short(month(0)) + r" · Limit $1,000 → $1,200 · + 1 more";
        expect(find.text(line), findsOneWidget);
        expect(find.byType(BudgetChangeLine), findsOneWidget);
        await tapText(tester, line);
        expect(find.text("Groceries limit"), findsOneWidget);
        expect(shows("in all periods up to " + shortYear(lastDay(-1))), findsOneWidget);
        await tapText(tester, "Apply to Earlier Periods");
        expect(await stored(tester), ["row: 1200 expense"]);
        await settle(tester);
        expect(find.byType(BudgetChangeLine), findsNothing);
        await closePage(tester);
      });

      testWidgets("BH-07: a past period has its own limits and Edit Period", (tester) async {
        await seed(tester);
        await pumpPage(
          tester,
          BudgetPage(budgetPk: "household", dateForRange: month(-1), openedFromHistory: true),
          textScale: textScale,
        );
        expect(shows(r"$60"), findsWidgets);
        expect(shows(r"left of $1,000"), findsOneWidget);
        expect(shows(r"/ $400"), findsOneWidget);
        await tester.tap(find.byTooltip("Show menu").first);
        await settle(tester);
        expect(find.text("Edit Period"), findsOneWidget);
        expect(find.text("Edit Budget"), findsNothing);
        await closePage(tester);
      });

      testWidgets("BH-08: Edit Period changes one period", (tester) async {
        await seed(tester);
        await pumpPage(tester, editPage(pastPeriodDay: month(-1)), textScale: textScale);
        expect(find.text("Edit Period"), findsWidgets);
        expect(
          find.text(
            "Household · " +
                short(month(-1)) +
                (month(-1).year == lastDay(-1).year ? "" : ", ${month(-1).year}") +
                " – " +
                shortYear(lastDay(-1)),
          ),
          findsWidgets,
        );
        expect(find.byType(TextInput), findsNothing);
        expect(shows("Current Period"), findsNothing);
        expect(shows(r"$1,000"), findsOneWidget);
        expect(find.text("Automatic"), findsNothing);
        expect(find.text(nameOf(-1)), findsOneWidget);
        await tapText(tester, "Savings Budget");
        await tapText(tester, "Save Changes");
        expect(await stored(tester), [
          dayOf(month(-1)) + ": 1000 expense",
          dayOf(month(0)) + ": 1000 savings",
          "row: 1200 expense",
        ]);
        await closePage(tester);
      });

      testWidgets("BH-10: a long press on a category names the periods of its limit", (
        tester,
      ) async {
        await seed(tester);
        await pumpPage(tester, const BudgetPage(budgetPk: "household"), textScale: textScale);
        await tester.ensureVisible(find.text("Groceries").first);
        await tester.pump();
        await tester.longPress(find.text("Groceries").first);
        await settle(tester, rounds: 8);
        expect(find.byType(SelectAmount), findsOneWidget);
        expect(find.text("Groceries · From " + short(month(0))), findsOneWidget);
        await closePage(tester);
      });
    });
  }

  testWidgets("new periods can't count for some periods only", (tester) async {
    await seed(tester);
    BudgetHistory history = currentBudgetHistories.of(household());
    BudgetAppliesToChoice choice = BudgetAppliesToChoice(
      BudgetAppliesTo.fromThisPeriod,
      history.current(),
    );
    List<BudgetAppliesTo> picked = [];
    await pumpPage(
      tester,
      Scaffold(
        body: BudgetAppliesToChoices(
          history: history,
          choice: choice,
          scheduleChanged: true,
          onChanged: (choice) => picked.add(choice.appliesTo),
        ),
      ),
    );
    await tester.tap(find.text("This Period Only"), warnIfMissed: false);
    await tester.tap(find.text("Choose Periods"), warnIfMissed: false);
    await settle(tester);
    expect(picked, isEmpty);
    await tapText(tester, "All Periods");
    expect(picked, [BudgetAppliesTo.allPeriods]);
    await closePage(tester);
  });

  testWidgets("a past period takes nothing from the budget's row", (tester) async {
    await seed(tester);
    // The row is a savings budget for another category, account and types. The past period is an expense budget
    // that also counts income, 940 spent of 1,000 with 100 of income to come.
    await tester.runAsync(() async {
      await db.update(db.budgets).write(
        const BudgetsCompanion(
          income: Value(true),
          categoryFks: Value(["fun"]),
          walletFks: Value(["other"]),
          budgetTransactionFilters: Value([
            BudgetTransactionFilters.defaultBudgetTransactionFilters,
          ]),
        ),
      );
      await db.update(db.budgetSpans).write(
        const BudgetSpansCompanion(
          categoryFks: Value(["food"]),
          budgetTransactionFilters: Value([BudgetTransactionFilters.includeIncome]),
        ),
      );
      await db.into(db.transactions).insert(
        TransactionsCompanion.insert(
          transactionPk: const Value("refund"),
          name: "Voucher",
          amount: 100,
          note: "",
          categoryFk: "food",
          walletFk: const Value("0"),
          dateCreated: Value(month(-1)),
          income: const Value(true),
          paid: const Value(false),
          type: const Value(TransactionSpecialType.upcoming),
        ),
      );
      currentBudgetHistories = await loadBudgetHistories(db);
    });
    await pumpPage(
      tester,
      BudgetPage(budgetPk: "household", dateForRange: month(-1), openedFromHistory: true),
    );
    expect(shows(r"left of $1,000"), findsOneWidget);
    BudgetTimeline timeline = tester.widget(find.byType(BudgetTimeline));
    expect(timeline.percent, closeTo(94, 0.001));
    expect(timeline.ghostPercent, closeTo(-10, 0.001));
    await closePage(tester);
  });

  testWidgets("a copy of a custom budget has the limit type that is stored", (tester) async {
    await seed(tester, changed: false);
    Budget custom = household(
      amount: 1000,
    ).copyWith(reoccurrence: const Value(BudgetReoccurence.custom));
    await tester.runAsync(() => db.createOrUpdateBudget(custom));
    await pumpPage(
      tester,
      AddBudgetPage(budget: custom, routesToPopAfterDelete: RoutesToPopAfterDelete.None),
    );
    await tester.runAsync(
      () => saveCategoryLimitType(
        db,
        budgetPk: "household",
        absolute: false,
        allWallets: AllWallets(list: [card], indexedByPk: {"0": card}),
        range: BudgetChangeRange.all,
      ),
    );
    await tapText(tester, "Savings Budget");
    await tester.tap(find.byTooltip("Duplicate Budget").first);
    await settle(tester, rounds: 8);
    await tapText(tester, "Duplicate");
    await settle(tester, rounds: 12);
    List<Budget> budgets = (await tester.runAsync(() => db.select(db.budgets).get()))!;
    expect(budgets.length, 2);
    expect([for (Budget budget in budgets) budget.isAbsoluteSpendingLimit], [false, false]);
    await closePage(tester);
  });

  testWidgets("History stays open while the budget gets a custom period", (tester) async {
    await seed(tester);
    await pumpPage(tester, const PastBudgetsPage(budgetPk: "household"));
    await tester.runAsync(
      () => db.createOrUpdateBudget(
        household().copyWith(reoccurrence: const Value(BudgetReoccurence.custom)),
      ),
    );
    await settle(tester, rounds: 12);
    expect(find.byType(BudgetChangeLine), findsNothing);
    await closePage(tester);
  });

  testWidgets("BH-09: a shorter period names both of its days", (tester) async {
    await seed(tester, changed: false);
    // Ten days ago, the budget got periods of ten days.
    DateTime now = DateTime.now();
    DateTime start = DateTime(now.year, now.month, now.day - 10);
    await tester.runAsync(() async {
      BudgetHistory history = await loadBudgetHistory(db, "household");
      Budget values = history.current().values;
      await saveBudgetChange(
        db,
        opened: values,
        edited: values.copyWith(
          startDate: start,
          periodLength: 15,
          reoccurrence: const Value(BudgetReoccurence.daily),
        ),
        range: BudgetChangeRange.periods(history.current(), null),
      );
      currentBudgetHistories = await loadBudgetHistories(db);
    });
    BudgetHistory history = currentBudgetHistories.of(
      (await tester.runAsync(() => db.getBudgetInstance("household")))!,
    );
    BudgetPeriod cut = history.periodsAgo(1);
    await pumpPage(tester, const PastBudgetsPage(budgetPk: "household"));
    if (cut.isCut) {
      expect(find.text(short(cut.range.start) + " – " + short(cut.range.end)), findsOneWidget);
    }
    expect(shows(dayText(start) + " · Period month → 15 days"), findsOneWidget);
    await closePage(tester);
  });
}

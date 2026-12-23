import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/editHomePage.dart';
import 'package:budget/pages/homePage/homePageLineGraph.dart';
import 'package:budget/pages/homePage/homePageUpcomingTransactions.dart';
import 'package:budget/pages/homePage/homePageWalletList.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/periodCyclePicker.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

TransactionWallet wallet(String pk,
    {String? colour, String currency = "usd"}) {
  return TransactionWallet(
    walletPk: pk,
    name: "Account " + pk,
    colour: colour,
    dateCreated: DateTime(2026),
    order: 0,
    currency: currency,
    decimals: 2,
    archived: false,
  );
}

AllWallets allWalletsOf(List<TransactionWallet> wallets) => AllWallets(
    list: wallets,
    indexedByPk: {for (TransactionWallet w in wallets) w.walletPk: w});

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  group('splitHomePageOrder', () {
    test('keeps each list in stored order and the panel markers enabled', () {
      var sections = splitHomePageOrder(
        ["wallets", "ORDER:LEFT", "budgets", "heatMap", "ORDER:RIGHT", "x"],
        (key) => key != "heatMap" && key != "wallets",
      );
      expect(sections.enabled, ["ORDER:LEFT", "budgets", "ORDER:RIGHT", "x"]);
      expect(sections.disabled, ["wallets", "heatMap"]);
    });
  });

  group('mergeHomePageOrder', () {
    test('keeps a disabled key after the key that preceded it', () {
      expect(
        mergeHomePageOrder(
          ["a", "b", "x", "c"],
          ["c", "a", "b"],
        ),
        ["c", "a", "b", "x"],
      );
    });
    test('keeps a leading disabled key first, and runs of disabled keys', () {
      expect(
        mergeHomePageOrder(
          ["x", "a", "y", "z", "b"],
          ["b", "a"],
        ),
        ["x", "b", "a", "y", "z"],
      );
    });
    test('keeps the panel markers where the enabled order puts them', () {
      expect(
        mergeHomePageOrder(
          ["a", "ORDER:LEFT", "b", "x", "ORDER:RIGHT", "c"],
          ["a", "ORDER:LEFT", "c", "ORDER:RIGHT", "b"],
        ),
        ["a", "ORDER:LEFT", "c", "ORDER:RIGHT", "b", "x"],
      );
    });
    test('a removed section comes back after the same section', () {
      List<String> stored = ["pieChart", "heatMap", "walletsList"];
      var removed = splitHomePageOrder(stored, (key) => key != "heatMap");
      expect(removed.enabled, ["pieChart", "walletsList"]);
      // Accounts List moves above Pie Chart while Heatmap is removed.
      List<String> merged =
          mergeHomePageOrder(stored, ["walletsList", "pieChart"]);
      expect(splitHomePageOrder(merged, (_) => true).enabled,
          ["walletsList", "pieChart", "heatMap"]);
    });
  });

  group('migrateLineGraphPreferences', () {
    test('Default (30 days) becomes Past Days 30', () {
      Map<String, dynamic> settings = migrateLineGraphPreferences(
          {"lineGraphDisplayType": LineGraphDisplay.Default30Days.index});
      expect(settings["selectedPeriodCycleTypeLineGraph"],
          CycleType.pastDays.index);
      expect(settings["customPeriodPastDaysLineGraph"], 30);
    });
    test('settings without a display type count as Default (30 days)', () {
      expect(
          migrateLineGraphPreferences({})["selectedPeriodCycleTypeLineGraph"],
          CycleType.pastDays.index);
    });
    test('All Time stays all time', () {
      expect(
          migrateLineGraphPreferences({
            "lineGraphDisplayType": LineGraphDisplay.AllTime.index
          })["selectedPeriodCycleTypeLineGraph"],
          CycleType.allTime.index);
    });
    test('Custom Start Date becomes a Date Range from that date', () {
      Map<String, dynamic> settings = migrateLineGraphPreferences({
        "lineGraphDisplayType": LineGraphDisplay.CustomStartDate.index,
        "lineGraphStartDate": "2026-03-04 00:00:00.000",
      });
      expect(settings["selectedPeriodCycleTypeLineGraph"],
          CycleType.dateRange.index);
      expect(settings["customPeriodStartDateLineGraph"],
          "2026-03-04 00:00:00.000");
      expect(settings["customPeriodEndDateLineGraph"], isNull);
    });
    test('Budget keeps the budget and gets an all-time period', () {
      Map<String, dynamic> settings = migrateLineGraphPreferences({
        "lineGraphDisplayType": LineGraphDisplay.Budget.index,
        "lineGraphReferenceBudgetPk": "7",
      });
      expect(settings["selectedPeriodCycleTypeLineGraph"],
          CycleType.allTime.index);
      expect(settings["lineGraphDisplayType"], LineGraphDisplay.Budget.index);
      expect(lineGraphShowsBudget(settings), isTrue);
    });
    test('settings that hold the period keys come back unchanged', () {
      Map<String, dynamic> cashew = {
        "lineGraphDisplayType": 0,
        "selectedPeriodCycleTypeLineGraph": CycleType.allTime.index,
      };
      expect(migrateLineGraphPreferences({...cashew}), cashew);
      expect(lineGraphShowsBudget(cashew), isFalse);
    });
  });

  group('future days', () {
    test('futureDaysRange covers today through N days ahead', () {
      DateTimeRange range =
          futureDaysRange(7, now: DateTime(2026, 12, 30, 15, 20));
      expect(range.start, DateTime(2026, 12, 30));
      expect(range.end, DateTime(2027, 1, 6));
    });
    test('Overdue & Upcoming reads Future Days from its own key', () async {
      await loadTestSettings({
        "selectedPeriodCycleTypeOverdueUpcoming": CycleType.pastDays.index,
        "customPeriodNextDaysOverdueUpcoming": 5,
        "customPeriodPastDaysOverdueUpcoming": 40,
      });
      DateTime today = DateTime.now().justDay();
      expect(getStartDateOfSelectedCustomPeriod("OverdueUpcoming"), today);
      expect(getEndDateOfSelectedCustomPeriod("OverdueUpcoming"),
          today.justDay(dayOffset: 5));
      expect(getLabelOfSelectedCustomPeriod("OverdueUpcoming"),
          startsWith("next 5 "));
      // Other extensions keep Past Days.
      expect(cycleUsesFutureDays("CreditDebts"), isFalse);
      expect(customPeriodDaysSettingsKey("CreditDebts"),
          "customPeriodPastDaysCreditDebts");
    });
  });

  group('Group by Color', () {
    WalletWithDetails details(String pk, String? colour, double total,
            {String currency = "usd"}) =>
        WalletWithDetails(
            wallet: wallet(pk, colour: colour, currency: currency),
            totalSpent: total);

    test('groups accounts by colour in order of first appearance', () {
      List<List<WalletWithDetails>> groups = groupWalletsByColor([
        details("1", "0xffff0000", 1),
        details("2", null, 2),
        details("3", "0xFFFF0000", 3),
        details("4", null, 4),
        details("5", "0xff00ff00", 5),
      ]);
      expect(
          groups
              .map((group) => group.map((d) => d.wallet.walletPk).toList())
              .toList(),
          [
            ["1", "3"],
            ["2", "4"],
            ["5"],
          ]);
    });
    test('sums the totals in the primary currency', () {
      double total = walletsTotalInPrimaryCurrency(
        [
          details("1", null, 10),
          details("2", null, -4, currency: "eur"),
        ],
        (wallet) => wallet.currency == "eur" ? 2 : 1,
      );
      expect(total, 2);
    });
  });

  group('Overdue & Upcoming totals', () {
    late FinanceDatabase db;
    setUp(() async {
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      await db.into(db.categories).insert(CategoriesCompanion.insert(
          categoryPk: Value("1"), name: "Bills", order: 0));
      Future<void> scheduled(String pk, int daysFromNow) =>
          db.into(db.transactions).insert(TransactionsCompanion.insert(
                transactionPk: Value(pk),
                name: pk,
                amount: -10,
                note: "",
                categoryFk: "1",
                dateCreated: Value(DateTime.now()
                    .add(Duration(days: daysFromNow, hours: 1))),
                type: Value(TransactionSpecialType.upcoming),
              ));
      await scheduled("overdue-long-ago", -60);
      await scheduled("overdue-recent", -3);
      await scheduled("upcoming-soon", 2);
      await scheduled("upcoming-later", 20);
    });
    tearDown(() => db.close());

    test('count every overdue item and the upcoming ones inside Future Days',
        () async {
      await loadTestSettings({
        "selectedPeriodCycleTypeOverdueUpcoming": CycleType.pastDays.index,
        "customPeriodNextDaysOverdueUpcoming": 7,
      });
      AllWallets wallets = allWalletsOf([wallet("0")]);
      TotalWithCount? upcoming = await watchHomeUpcomingTotal(wallets).first;
      TotalWithCount? overdue = await watchHomeOverdueTotal(wallets).first;
      expect(upcoming?.count, 1);
      expect(upcoming?.total, -10);
      expect(overdue?.count, 2);
    });

    test('All Time counts every upcoming item', () async {
      await loadTestSettings();
      AllWallets wallets = allWalletsOf([wallet("0")]);
      expect((await watchHomeUpcomingTotal(wallets).first)?.count, 2);
    });
  });

  group('Edit Home', () {
    Future<void> pumpEditHome(WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<AllWallets>.value(value: allWalletsOf([wallet("0")])),
          Provider<AllTags>.value(
              value: AllTags(list: [], byTransactionPk: {})),
          Provider<AllPeople>.value(
            value: AllPeople(list: [], byTransactionPk: {}),
          ),
        ],
        child: MaterialApp(theme: getLightTheme(), home: EditHomePage()),
      ));
      for (int i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    double top(WidgetTester tester, String text) =>
        tester.getTopLeft(find.text(text)).dy;

    testWidgets('lists removed sections below the others and adds them back',
        (tester) async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      await loadTestSettings({
        for (String key in defaults.keys)
          if (key.startsWith("show") &&
              key.endsWith("FullScreen") == false &&
              defaults[key] is bool)
            key: true,
        "showHeatMap": false,
      });
      await pumpEditHome(tester);

      expect(find.text("homepage-banner"), findsOneWidget);
      expect(find.byTooltip("show-on-home"), findsOneWidget);
      // Every enabled section has a remove button; the banner has none.
      expect(find.byTooltip("hide-from-home"), findsNWidgets(16));
      // The default order ends with Heatmap, then Transactions List, so the
      // removed Heatmap moving below means it sits in the second list.
      double transactionsListTop = top(tester, "transactions-list");
      expect(top(tester, "heat-map"), greaterThan(transactionsListTop));
      expect(top(tester, "homepage-banner"), lessThan(top(tester, "accounts")));

      await tester.tap(find.byTooltip("show-on-home"));
      await tester.pump(const Duration(milliseconds: 500));
      expect(appStateSettings["showHeatMap"], isTrue);
      expect(find.byTooltip("show-on-home"), findsNothing);
      expect(top(tester, "heat-map"),
          lessThan(top(tester, "transactions-list")));
      expect(top(tester, "heat-map"), greaterThan(top(tester, "pie-chart")));

      await tester.tap(find.descendant(
          of: find.ancestor(
              of: find.text("pie-chart"),
              matching: find.byType(HomePageEditRowEntry)),
          matching: find.byTooltip("hide-from-home")));
      await tester.pump(const Duration(milliseconds: 500));
      expect(appStateSettings["showPieChart"], isFalse);
      expect(top(tester, "pie-chart"),
          greaterThan(top(tester, "transactions-list")));
      // Adding and removing leave the stored order alone.
      expect(List<String>.from(appStateSettings["homePageOrder"]),
          defaults["homePageOrder"]);
      expect(tester.takeException(), isNull);
    });
  });

  group('sheets', () {
    testWidgets('Extra Top Space writes showUsernameWelcomeBanner',
        (tester) async {
      await loadTestSettings({"showUsernameWelcomeBanner": false});
      await tester.pumpWidget(cashcavalTestApp(HomePageBannerSettings()));
      expect(find.text("greeting-message"), findsOneWidget);
      expect(find.text("overdue-banner-setting"), findsOneWidget);
      await tester.tap(find.text("extra-top-space"));
      await tester.pumpAndSettle();
      expect(appStateSettings["showUsernameWelcomeBanner"], isTrue);
    });

    testWidgets('the Overdue & Upcoming picker offers Future Days',
        (tester) async {
      await loadTestSettings({"customPeriodNextDaysOverdueUpcoming": 12});
      // The cycle entry reads the current period through the database.
      FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      await tester.pumpWidget(cashcavalTestApp(
          PeriodCyclePicker(cycleSettingsExtension: "OverdueUpcoming")));
      expect(find.text("future-days"), findsOneWidget);
      expect(find.text("past-days"), findsNothing);
      expect(find.text("next"), findsOneWidget);
      expect(find.text("12"), findsOneWidget);
      await tester.pumpWidget(Container());
      db.close();
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('the line graph sheet switches to a budget', (tester) async {
      await loadTestSettings();
      FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      Budget budget = Budget(
        budgetPk: "b1",
        name: "Groceries",
        amount: 100,
        startDate: DateTime(2026, 12, 1),
        endDate: DateTime(2026, 12, 31),
        addedTransactionsOnly: false,
        periodLength: 1,
        dateCreated: DateTime(2026),
        pinned: false,
        order: 0,
        walletFk: "0",
        isAbsoluteSpendingLimit: false,
        income: false,
        archived: false,
      );
      await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<AllWallets>.value(
              value: allWalletsOf([wallet("0"), wallet("1")])),
        ],
        child: MaterialApp(
          theme: getLightTheme(),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => Scaffold(
                  body: SingleChildScrollView(
                    child: HomePageLineGraphSettings(allBudgets: [budget]),
                  ),
                ),
              )),
              child: Text("open"),
            ),
          ),
        ),
      ));
      await tester.tap(find.text("open"));
      await tester.pumpAndSettle();
      // All Transactions shows the accounts choice and the period picker.
      expect(find.text("all-accounts"), findsOneWidget);
      expect(find.text("all-time"), findsOneWidget);
      expect(find.text("Groceries"), findsNothing);

      await tester.tap(find.text("budget"));
      await tester.pumpAndSettle();
      expect(find.text("Groceries"), findsOneWidget);
      // No budget is picked yet, so the graph still shows all transactions.
      expect(lineGraphShowsBudget(appStateSettings), isFalse);

      await tester.tap(find.text("Groceries"));
      await tester.pumpAndSettle();
      expect(lineGraphShowsBudget(appStateSettings), isTrue);
      expect(appStateSettings["lineGraphReferenceBudgetPk"], "b1");
      // Picking a budget closes the sheet.
      expect(find.text("open"), findsOneWidget);
      // Unmounts the streams and closes the database inside the fake clock, so
      // drift's cleanup timers run before the test ends.
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 1));
      db.close();
      await tester.pump(const Duration(seconds: 1));
    });
  });
}

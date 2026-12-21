import 'dart:async';
import 'dart:convert';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/homeScreenWidgets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/homeScreenWidgetSettings.dart';
import 'package:budget/widgets/periodCyclePicker.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

TransactionWallet wallet(
  String pk, {
  String currency = "usd",
  String? colour,
  List<HomePageWidgetDisplay>? display,
}) {
  return TransactionWallet(
    walletPk: pk,
    name: "Account " + pk,
    colour: colour,
    dateCreated: DateTime(2026),
    order: int.tryParse(pk) ?? 0,
    currency: currency,
    decimals: 2,
    homePageWidgetDisplay: display,
    archived: false,
  );
}

AllWallets allWalletsOf(List<TransactionWallet> wallets) => AllWallets(
  list: wallets,
  indexedByPk: {for (TransactionWallet w in wallets) w.walletPk: w},
);

Budget budget({
  String pk = "b1",
  String name = "Groceries",
  double amount = 500,
  bool income = false,
  String? colour,
  required DateTime start,
  required DateTime end,
  BudgetReoccurence reoccurrence = BudgetReoccurence.custom,
}) {
  return Budget(
    budgetPk: pk,
    name: name,
    amount: amount,
    colour: colour,
    startDate: start,
    endDate: end,
    addedTransactionsOnly: false,
    periodLength: 1,
    reoccurrence: reoccurrence,
    dateCreated: DateTime(2026),
    pinned: false,
    order: 0,
    walletFk: "0",
    isAbsoluteSpendingLimit: false,
    income: income,
    archived: false,
  );
}

// Formats amounts as 1,234.56 whatever the machine's locale is.
const Map<String, dynamic> numberFormat = {
  "customNumberFormat": true,
  "numberFormatDelimiter": ",",
  "numberFormatDecimal": ".",
};

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  group('widget theme', () {
    test('Light and Dark force the brightness; App follows the app', () {
      expect(widgetBrightness("light", Brightness.dark), Brightness.light);
      expect(widgetBrightness("dark", Brightness.light), Brightness.dark);
      expect(widgetBrightness("system", Brightness.dark), Brightness.dark);
      expect(widgetBrightness(null, Brightness.light), Brightness.light);
    });

    test('colours come from the scheme and the opacity sets the alpha', () {
      ColorScheme scheme = ColorScheme.fromSeed(
        seedColor: Colors.teal,
        brightness: Brightness.light,
      );
      WidgetColors colors = widgetColorsFor(scheme, opacity: 0.5);
      expect(colors.alpha, 128);
      expect(colors.background, scheme.secondaryContainer);
      expect(colors.text, scheme.onSecondaryContainer);
      expect(colors.primary, scheme.primary);
      expect(widgetColorsFor(scheme, opacity: 0).alpha, 0);
      expect(widgetColorsFor(scheme, opacity: 1.4).alpha, 255);
    });

    test('income and expense use the app colours of each brightness', () {
      WidgetColors light = widgetColorsFor(
        ColorScheme.fromSeed(seedColor: Colors.teal),
        opacity: 1,
      );
      WidgetColors dark = widgetColorsFor(
        ColorScheme.fromSeed(
          seedColor: Colors.teal,
          brightness: Brightness.dark,
        ),
        opacity: 1,
      );
      expect(light.income, const Color(0xFF59A849));
      expect(light.expense, const Color(0xFFCA5A5A));
      expect(dark.income, const Color(0xFF62CA77));
      expect(dark.expense, const Color(0xFFDA7272));
    });

    test('the widgets follow the app accent unless App Color is off', () async {
      await loadTestSettings();
      expect(widgetAccentOverride(), isNull);
      expect(
        widgetColorScheme(Brightness.light).primary,
        getColorScheme(Brightness.light).primary,
      );

      await loadTestSettings({
        "widgetAppColor": false,
        "widgetAccentColor": "0xffef5350",
      });
      expect(widgetAccentOverride(), const Color(0xffef5350));
      expect(
        widgetColorScheme(Brightness.dark).primary,
        ColorScheme.fromSeed(
          seedColor: const Color(0xffef5350),
          brightness: Brightness.dark,
        ).primary,
      );

      // Without a stored colour the app accent stays.
      await loadTestSettings({"widgetAppColor": false});
      expect(widgetAccentOverride(), isNull);
    });

    test('the theme data holds Android colour strings and the alpha', () async {
      await loadTestSettings({"widgetTheme": "dark", "widgetOpacity": 0.25});
      Map<String, String> data = widgetThemeData(
        currentWidgetColors(Brightness.light),
      );
      expect(data["widgetAlpha"], "64");
      expect(data["widgetColorBackground"], matches(r"^#[0-9a-f]{6}$"));
      expect(data["widgetColorTrack"], matches(r"^#1f[0-9a-f]{6}$"));
      expect(data["widgetColorIncome"], "#62ca77");
      expect(widgetArgbHex(const Color(0x80112233)), "#80112233");
      expect(widgetRgbHex(const Color(0x80112233)), "#112233");
    });

    test(
      'setWidgetAccentColor stores a colour or returns to the app colour',
      () async {
        await loadTestSettings();
        await setWidgetAccentColor(const Color(0xff26a69a));
        expect(appStateSettings["widgetAppColor"], isFalse);
        expect(appStateSettings["widgetAccentColor"], "0xff26a69a");
        await setWidgetAccentColor(null);
        expect(appStateSettings["widgetAppColor"], isTrue);
        expect(widgetAccentOverride(), isNull);
      },
    );
  });

  group('budget entry', () {
    AllWallets wallets = allWalletsOf([wallet("0")]);
    DateTimeRange december = DateTimeRange(
      start: DateTime(2026, 12, 1),
      end: DateTime(2026, 12, 31),
    );

    Map<String, Object> entry(
      double spent, {
      DateTime? now,
      Budget? of,
      DateTimeRange? range,
    }) => budgetWidgetEntry(
      budget: of ?? budget(start: december.start, end: december.end),
      totalSpent: spent,
      allWallets: wallets,
      range: range ?? december,
      now: now ?? DateTime(2026, 12, 20, 12),
      accent: const Color(0xff123456),
    );

    test(
      'shows the amount left, the progress and the daily allowance',
      () async {
        await loadTestSettings(numberFormat);
        Map<String, Object> data = entry(360.14);
        expect(data["pk"], "b1");
        expect(data["name"], "Groceries");
        expect(data["amount"], contains("139.86"));
        expect(data["suffix"], startsWith("remaining-amount-of "));
        expect(data["suffix"], contains("500"));
        expect(data["percent"] as double, closeTo(72.03, 0.01));
        expect(data["percentText"], "72%");
        expect(data["startLabel"], "Dec 1");
        expect(data["endLabel"], "Dec 31");
        expect(
          data["periodStart"],
          DateTime(2026, 12, 1).millisecondsSinceEpoch,
        );
        // The period ends after its last day.
        expect(data["periodEnd"], DateTime(2027, 1, 1).millisecondsSinceEpoch);
        // December 20 to 31 leaves twelve days, the 20th included.
        expect(data["perDay"], startsWith("spending-tracking "));
        expect(data["perDay"], contains("11.6"));
        expect(data["perDay"], endsWith("for 12 more-days"));
        // A budget without a colour uses the accent.
        expect(data["fill"], "#123456");
      },
    );

    test('shows the amount over the budget once it is overspent', () async {
      await loadTestSettings(numberFormat);
      Map<String, Object> data = entry(650);
      expect(data["amount"], contains("150"));
      expect(data["suffix"], startsWith("overspent-amount-of "));
      expect(data["percent"], 130);
      expect(data["percentText"], "130%");
      expect(data["perDay"], contains(" / "));
    });

    test('shows the total spent when the budget total type is spent', () async {
      await loadTestSettings({
        ...numberFormat,
        "showTotalSpentForBudget": true,
      });
      Map<String, Object> data = entry(360.14);
      expect(data["amount"], contains("360.14"));
      expect(data["suffix"], startsWith("spent-amount-of "));
    });

    test('leaves out the daily allowance outside the period', () async {
      await loadTestSettings(numberFormat);
      expect(entry(100, now: DateTime(2027, 1, 5))["perDay"], "");
    });

    test('a budget colour fills the bar', () async {
      await loadTestSettings(numberFormat);
      Map<String, Object> data = entry(
        10,
        of: budget(
          colour: "0xff66bb6a",
          start: december.start,
          end: december.end,
        ),
      );
      expect(data["fill"], "#66bb6a");
    });

    test('budget data names the default budget', () async {
      await loadTestSettings({"widgetBudgetPk": "b2"});
      Budget groceries = budget(start: december.start, end: december.end);
      Map<String, String> data = budgetWidgetData([
        budgetWidgetNameEntry(groceries),
      ]);
      expect(jsonDecode(data["budgetWidgetBudgets"]!), [
        {"pk": "b1", "name": "Groceries"},
      ]);
      expect(data["widgetDefaultBudgetPk"], "b2");
    });
  });

  group('net total, income and expense data', () {
    test('formats the amount, the count and the period', () async {
      await loadTestSettings(numberFormat);
      Map<String, String> data = netTotalWidgetData(
        allWalletsOf([wallet("0")]),
        TotalWithCount(total: -370.35, count: 18),
        periodLabel: "all-time",
      );
      expect(data["netWorthTitle"], "net-worth");
      expect(data["netWorthAmount"], contains("370.35"));
      expect(data["netWorthAmount"], startsWith("-"));
      expect(data["netWorthTransactionsNumber"], "18 transactions");
      expect(data["netWorthPeriod"], "all-time");
      expect(widgetTransactionCount(1), "1 transaction");
    });

    test('shows expense and income as positive amounts with counts', () async {
      await loadTestSettings(numberFormat);
      Map<String, dynamic> data = jsonDecode(
        incomeExpenseWidgetData(
          allWalletsOf([wallet("0")]),
          expense: TotalWithCount(total: -6694.08, count: 236),
          income: TotalWithCount(total: 6209.63, count: 13),
          periodLabel: "all-time",
        )["incomeExpenseData"]!,
      );
      expect(data["expenseTitle"], "expense");
      expect(data["expenseAmount"], contains("6,694.08"));
      expect(data["expenseAmount"], isNot(startsWith("-")));
      expect(data["expenseCount"], "×236");
      expect(data["incomeAmount"], contains("6,209.63"));
      expect(data["incomeCount"], "×13");
      expect(data["period"], "all-time");
    });
  });

  group('accounts data', () {
    WalletWithDetails details(TransactionWallet wallet, double total) =>
        WalletWithDetails(wallet: wallet, totalSpent: total);

    test('shows the Accounts List accounts, at most three', () {
      List<WalletWithDetails> wallets = [
        details(wallet("1", display: [HomePageWidgetDisplay.WalletList]), 1),
        details(wallet("2", display: [HomePageWidgetDisplay.NetWorth]), 2),
        details(wallet("3", display: [HomePageWidgetDisplay.WalletList]), 3),
        details(wallet("4", display: [HomePageWidgetDisplay.WalletList]), 4),
        details(wallet("5", display: [HomePageWidgetDisplay.WalletList]), 5),
      ];
      expect(accountsForWidget(wallets).map((d) => d.wallet.walletPk), [
        "1",
        "3",
        "4",
      ]);
    });

    test('shows every account when none is picked for Accounts List', () {
      List<WalletWithDetails> wallets = [
        details(wallet("1"), 1),
        details(wallet("2", display: [HomePageWidgetDisplay.NetWorth]), 2),
      ];
      expect(accountsForWidget(wallets).map((d) => d.wallet.walletPk), [
        "1",
        "2",
      ]);
    });

    test(
      'writes names, colours and balances with currency codes when mixed',
      () async {
        await loadTestSettings(numberFormat);
        TransactionWallet usd = wallet(
          "0",
          colour: "0xff7986cb",
          display: [HomePageWidgetDisplay.WalletList],
        );
        TransactionWallet eur = wallet(
          "1",
          currency: "eur",
          display: [HomePageWidgetDisplay.WalletList],
        );
        WidgetColors colors = widgetColorsFor(
          ColorScheme.fromSeed(seedColor: Colors.teal),
          opacity: 1,
        );
        List<dynamic> data = jsonDecode(
          accountsWidgetData(allWalletsOf([usd, eur]), [
            details(usd, -682.45),
            details(eur, 103),
          ], colors)["accountsListData"]!,
        );
        expect(data.length, 2);
        expect(data[0]["pk"], "0");
        expect(data[0]["name"], "Account 0");
        expect(data[0]["color"], "#7986cb");
        expect(data[0]["card"], startsWith("#2e"));
        expect(data[0]["amount"], contains("682.45"));
        expect(data[0]["amount"], contains("USD"));
        expect(data[1]["amount"], contains("EUR"));
        // An account without a colour uses the accent.
        expect(data[1]["color"], widgetRgbHex(colors.primary));
      },
    );
  });

  group('launch URIs', () {
    test('parse the action and its parameters', () {
      HomeWidgetLaunch? budgetLaunch = homeWidgetLaunchAction(
        Uri.parse("budgetWidget?budgetPk=a%20b"),
      );
      expect(budgetLaunch?.action, HomeWidgetActions.budget);
      expect(budgetLaunch?.parameters["budgetPk"], "a b");
      expect(
        homeWidgetLaunchAction(Uri.parse("addTransactionWidget"))?.action,
        HomeWidgetActions.addTransaction,
      );
      expect(
        homeWidgetLaunchAction(Uri.parse("incomeExpenseWidget?type=income"))
            ?.parameters["type"],
        "income",
      );
      expect(homeWidgetLaunchAction(null), isNull);
    });
  });

  group('stream helpers', () {
    test(
      'combineLatestStreams waits for every stream, then follows each',
      () async {
        StreamController<int> a = StreamController();
        StreamController<int> b = StreamController();
        List<List<int>> seen = [];
        StreamSubscription subscription = combineLatestStreams([
          a.stream,
          b.stream,
        ]).listen(seen.add);
        a.add(1);
        await pumpEventQueue();
        expect(seen, isEmpty);
        b.add(2);
        a.add(3);
        await pumpEventQueue();
        expect(seen, [
          [1, 2],
          [3, 2],
        ]);
        await subscription.cancel();
        expect(await combineLatestStreams(<Stream<int>>[]).first, isEmpty);
      },
    );

    test('switchMapStream drops the previous inner stream', () async {
      StreamController<String> outer = StreamController();
      Map<String, StreamController<int>> inner = {
        "x": StreamController.broadcast(),
        "y": StreamController.broadcast(),
      };
      List<int> seen = [];
      StreamSubscription subscription = switchMapStream(
        outer.stream,
        (String key) => inner[key]!.stream,
      ).listen(seen.add);
      outer.add("x");
      await pumpEventQueue();
      inner["x"]!.add(1);
      outer.add("y");
      await pumpEventQueue();
      inner["x"]!.add(2);
      inner["y"]!.add(3);
      await pumpEventQueue();
      expect(seen, [1, 3]);
      await subscription.cancel();
    });
  });

  group('database streams', () {
    late FinanceDatabase db;
    DateTime now = DateTime.now();

    Future<void> addWallet(String pk, List<HomePageWidgetDisplay> display) => db
        .into(db.wallets)
        .insert(
          WalletsCompanion.insert(
            walletPk: Value(pk),
            name: "Account " + pk,
            order: int.parse(pk),
            currency: Value("usd"),
            homePageWidgetDisplay: Value(display),
          ),
        );

    Future<void> addTransaction(
      String pk,
      double amount, {
      String walletPk = "0",
      int daysAgo = 1,
    }) => db
        .into(db.transactions)
        .insert(
          TransactionsCompanion.insert(
            transactionPk: Value(pk),
            name: pk,
            amount: amount,
            note: "",
            categoryFk: "1",
            walletFk: Value(walletPk),
            income: Value(amount > 0),
            paid: Value(true),
            dateCreated: Value(now.subtract(Duration(days: daysAgo))),
          ),
        );

    setUp(() async {
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      await db
          .into(db.categories)
          .insert(
            CategoriesCompanion.insert(
              categoryPk: Value("1"),
              name: "Groceries",
              order: 0,
            ),
          );
      await addWallet("0", [HomePageWidgetDisplay.NetWorth]);
      await addWallet("1", []);
      await addTransaction("salary", 100, daysAgo: 40);
      await addTransaction("shop", -10, daysAgo: 2);
      await addTransaction("cafe", -5, walletPk: "1");
    });
    tearDown(() => db.close());

    AllWallets wallets() => allWalletsOf([wallet("0"), wallet("1")]);

    test('the net total follows the Net Worth accounts and period', () async {
      await loadTestSettings({"netWorthAllWallets": true});
      TotalWithCount? all = await watchNetTotalForWidget(wallets()).first;
      expect(all?.total, 85);
      expect(all?.count, 3);

      await loadTestSettings({"netWorthAllWallets": false});
      TotalWithCount? pinned = await watchNetTotalForWidget(wallets()).first;
      expect(pinned?.total, 90);
      expect(pinned?.count, 2);

      await loadTestSettings({
        "netWorthAllWallets": true,
        "selectedPeriodCycleTypeNetWorth": CycleType.pastDays.index,
        "customPeriodPastDaysNetWorth": 30,
      });
      TotalWithCount? recent = await watchNetTotalForWidget(wallets()).first;
      expect(recent?.total, -15);
      expect(recent?.count, 2);
    });

    test('income and expense follow the Income & Expenses period', () async {
      await loadTestSettings({
        "allSpendingSummaryAllWallets": true,
        "selectedPeriodCycleTypeAllSpendingSummary": CycleType.pastDays.index,
        "customPeriodPastDaysAllSpendingSummary": 30,
      });
      List<TotalWithCount?> recent = await watchIncomeExpenseForWidget(
        wallets(),
      ).first;
      expect(recent[0]?.total, -15);
      expect(recent[0]?.count, 2);
      expect(recent[1]?.total ?? 0, 0);

      await loadTestSettings({"allSpendingSummaryAllWallets": true});
      List<TotalWithCount?> allTime = await watchIncomeExpenseForWidget(
        wallets(),
      ).first;
      expect(allTime[1]?.total, 100);
      expect(allTime[1]?.count, 1);
    });

    test('budget entries hold what each budget counts in its period', () async {
      await loadTestSettings(numberFormat);
      await db
          .into(db.budgets)
          .insert(
            BudgetsCompanion.insert(
              budgetPk: Value("b1"),
              name: "Groceries",
              amount: 100,
              startDate: now.subtract(Duration(days: 5)),
              endDate: now.add(Duration(days: 5)),
              periodLength: 1,
              reoccurrence: Value(BudgetReoccurence.custom),
              order: 0,
              walletFk: Value("0"),
            ),
          );
      List<Map<String, Object>> entries = await watchBudgetsForWidget(
        wallets(),
        withTotals: true,
        accent: Colors.teal,
      ).first;
      expect(entries.length, 1);
      expect(entries[0]["name"], "Groceries");
      // Only the two expenses fall inside the period.
      expect(entries[0]["percent"], 15);
      expect(entries[0]["amount"], contains("85"));

      List<Map<String, Object>> names = await watchBudgetsForWidget(
        wallets(),
        withTotals: false,
        accent: Colors.teal,
      ).first;
      expect(names, [
        {"pk": "b1", "name": "Groceries"},
      ]);
    });
  });

  group('settings sheets', () {
    testWidgets('Widget Theme writes the theme and shows the app colour', (
      tester,
    ) async {
      await loadTestSettings({"widgetTheme": "system"});
      await tester.pumpWidget(cashcavalTestApp(WidgetThemeSettings()));
      expect(find.text("theme"), findsOneWidget);
      expect(find.text("accent-color"), findsOneWidget);
      expect(find.text("app-color"), findsOneWidget);
      expect(find.text("widget-background-opacity"), findsOneWidget);
      expect(find.byType(WidgetAccentColorCircle), findsOneWidget);

      await tester.tap(find.text("app"));
      await tester.pumpAndSettle();
      await tester.tap(find.text("dark").last);
      await tester.pumpAndSettle();
      expect(appStateSettings["widgetTheme"], "dark");
    });

    testWidgets('Budget Widget shows the configure hint and the preview', (
      tester,
    ) async {
      await loadTestSettings();
      await tester.pumpWidget(cashcavalTestApp(BudgetWidgetSettings()));
      expect(find.text("configure-budget-widget"), findsOneWidget);
      expect(find.text("configure-budget-widget-description"), findsOneWidget);
      expect(find.text("default-budget"), findsOneWidget);
      expect(
        find.byKey(const ValueKey("budget-widget-preview")),
        findsOneWidget,
      );
      expect(find.text("budget-widget"), findsOneWidget);
    });

    testWidgets('the default budget picker stores the budget and closes', (
      tester,
    ) async {
      await loadTestSettings();
      FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      for (String name in ["Groceries", "Travel"]) {
        await db
            .into(db.budgets)
            .insert(
              BudgetsCompanion.insert(
                budgetPk: Value(name),
                name: name,
                amount: 100,
                startDate: DateTime(2026, 12, 1),
                endDate: DateTime(2026, 12, 31),
                periodLength: 1,
                order: name == "Groceries" ? 0 : 1,
              ),
            );
      }
      await tester.pumpWidget(
        MaterialApp(
          theme: getLightTheme(),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => Scaffold(body: DefaultBudgetPicker()),
                ),
              ),
              child: Text("open"),
            ),
          ),
        ),
      );
      await tester.tap(find.text("open"));
      await tester.pumpAndSettle();
      expect(find.text("Groceries"), findsOneWidget);
      await tester.tap(find.text("Travel"));
      await tester.pumpAndSettle();
      expect(appStateSettings["widgetBudgetPk"], "Travel");
      expect(find.text("open"), findsOneWidget);
      // Unmounts the stream and closes the database inside the fake clock, so drift's cleanup
      // timers run before the test ends.
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 1));
      db.close();
    });

    testWidgets('the Net Worth and Income/Expense rows name what they set', (
      tester,
    ) async {
      await loadTestSettings();
      await tester.pumpWidget(
        cashcavalTestApp(
          Column(
            children: [
              WidgetThemeSetting(),
              BudgetWidgetSetting(),
              NetTotalWidgetSetting(),
              IncomeExpenseWidgetSetting(),
            ],
          ),
        ),
      );
      expect(find.text("widget-theme"), findsOneWidget);
      expect(find.text("budget-widget"), findsOneWidget);
      expect(find.text("net-worth"), findsOneWidget);
      expect(find.text("income-expense-widget"), findsOneWidget);
      expect(find.text("select-accounts-and-time-period"), findsNWidgets(2));
    });
  });
}

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/pages/walletDetailsPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/periodHistory.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/periodHistoryCard.dart';
import 'package:budget/widgets/pieChart.dart';
import 'package:budget/widgets/stackedBarGraph.dart';
import 'package:drift/drift.dart' hide Column, isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart'
    show dbRun, openTestDatabase, phoneScreen, pumpExternalApp;
import 'helpers/settle_io.dart' show appears, settle, settleIo;
import 'helpers/widget_harness.dart';

TransactionWallet wallet(String pk) {
  return TransactionWallet(
    walletPk: pk,
    name: "Account " + pk,
    colour: null,
    dateCreated: DateTime(2026),
    order: 0,
    currency: "usd",
    decimals: 2,
    archived: false,
  );
}

AllWallets allWalletsOf(List<TransactionWallet> wallets) => AllWallets(
  list: wallets,
  indexedByPk: {for (TransactionWallet w in wallets) w.walletPk: w},
);

DateTimeRange days(DateTime start, DateTime end) =>
    DateTimeRange(start: start, end: end);

StackedBarSegment segment(String key, double value, {String? label}) =>
    StackedBarSegment(
      key: key,
      value: value,
      color: Colors.teal,
      label: label ?? key,
    );

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  group('computePeriodHistoryStats', () {
    // Five monthly periods, newest first; the newest one is still running.
    DateTime now = DateTime(2026, 12, 14, 9);
    List<DateTimeRange> periods = [
      days(DateTime(2026, 12, 1), DateTime(2026, 12, 31)),
      days(DateTime(2026, 11, 1), DateTime(2026, 11, 30)),
      days(DateTime(2026, 10, 1), DateTime(2026, 10, 31)),
      days(DateTime(2026, 9, 1), DateTime(2026, 9, 30)),
      days(DateTime(2026, 8, 1), DateTime(2026, 8, 31)),
    ];

    test('totals every period and averages the completed ones', () {
      PeriodHistoryStats stats = computePeriodHistoryStats(
        periods: periods,
        netTotals: [500, 100, 200, 300, 400],
        now: now,
      );
      expect(stats.total, 1500);
      expect(stats.average, 250);
      expect(stats.averagedPeriods, 4);
    });

    test('skips completed periods whose net total is zero', () {
      PeriodHistoryStats stats = computePeriodHistoryStats(
        periods: periods,
        netTotals: [500, 100, 0, -40, 0],
        now: now,
      );
      expect(stats.total, 560);
      expect(stats.average, 30);
      expect(stats.averagedPeriods, 2);
    });

    test('averages to zero when no completed period counts', () {
      PeriodHistoryStats stats = computePeriodHistoryStats(
        periods: periods.take(2).toList(),
        netTotals: [75, 0],
        now: now,
      );
      expect(stats.total, 75);
      expect(stats.average, 0);
      expect(stats.averagedPeriods, 0);
    });

    test('a period counts as completed from the day after its last day', () {
      DateTimeRange november = periods[1];
      expect(
        periodIsCompleted(november, DateTime(2026, 11, 30, 23, 59)),
        isFalse,
      );
      expect(periodIsCompleted(november, DateTime(2026, 12, 1)), isTrue);
      expect(periodIsCompleted(periods[0], now), isFalse);
    });

    test('treats float noise as a zero net total', () {
      expect(periodNetTotalIsZero(0.1 + 0.2 - 0.3), isTrue);
      expect(periodNetTotalIsZero(0.01), isFalse);
    });
  });

  group('cumulativePeriodTotals', () {
    test('adds each period to the ones before it, newest first', () {
      expect(cumulativePeriodTotals([5, -2, 10], 100), [113, 108, 110]);
    });

    test('returns the per period totals plus nothing for an empty start', () {
      expect(cumulativePeriodTotals([1, 2, 3], 0), [6, 5, 3]);
      expect(cumulativePeriodTotals([], 50), isEmpty);
    });
  });

  group('history period ranges', () {
    late FinanceDatabase db;

    setUp(() async {
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      await loadTestSettings({
        "cyclePeriodLength": 1,
        "cycleReoccurrence": BudgetReoccurence.monthly.index,
        "cycleStartDate": DateTime(2026, 1, 1).toString(),
      });
    });

    tearDown(() async {
      await db.close();
    });

    test('lists consecutive months, newest first, from the current one', () {
      List<DateTimeRange> ranges = historyPeriodRanges(5);
      DateTime today = DateTime.now();
      expect(ranges, hasLength(5));
      expect(ranges.first.start, DateTime(today.year, today.month, 1));
      for (int i = 1; i < ranges.length; i++) {
        expect(
          ranges[i].end.add(Duration(days: 1)).justDay(),
          ranges[i - 1].start.justDay(),
        );
      }
      expect(ranges.last.start, DateTime(today.year, today.month - 4, 1));
    });

    test('spans from the oldest start to the newest end', () {
      List<DateTimeRange> ranges = historyPeriodRanges(3);
      DateTimeRange span = loadedPeriodsRange(ranges)!;
      expect(span.start, ranges.last.start);
      expect(span.end, ranges.first.end);
      expect(loadedPeriodsRange([]), isNull);
    });

    test('starts with every period after the one of the first transaction', () {
      DateTime today = DateTime.now();
      DateTime monthsAgo(int months, int day) =>
          DateTime(today.year, today.month - months, day, 12);
      expect(defaultHistoryPeriods(monthsAgo(13, 25)), 13);
      expect(defaultHistoryPeriods(DateTime(today.year, today.month - 13)), 13);
      expect(defaultHistoryPeriods(monthsAgo(24, 1)), 24);
      expect(defaultHistoryPeriods(monthsAgo(60, 1)), maxDefaultHistoryPeriods);
    });

    test('starts with the fewest periods for a short history', () {
      DateTime today = DateTime.now();
      for (DateTime? first in [
        null,
        today,
        DateTime(today.year, today.month - 1, 3),
        DateTime(today.year, today.month + 2, 3),
      ])
        expect(defaultHistoryPeriods(first), minHistoryPeriodsLoaded);
    });

    test('counts periods of the chosen cycle', () {
      appStateSettings["cyclePeriodLength"] = 3;
      DateTime oldest = historyPeriodRanges(5).last.start;
      expect(defaultHistoryPeriods(oldest), 4);
      expect(defaultHistoryPeriods(oldest.subtract(Duration(days: 1))), 5);
    });

    test('labels the span with short dates', () {
      int year = DateTime.now().year;
      expect(
        periodHistoryRangeLabel(
          days(DateTime(year, 8, 1), DateTime(year, 12, 31)),
        ),
        "Aug 1 – Dec 31",
      );
      expect(
        periodHistoryRangeLabel(
          days(DateTime(year - 1, 11, 1), DateTime(year, 1, 31)),
        ),
        "Nov 1, " + (year - 1).toString() + " – Jan 31",
      );
    });
  });

  group('period counts', () {
    test('never drops below two periods', () {
      expect(clampHistoryPeriodsLoaded(0), minHistoryPeriodsLoaded);
      expect(clampHistoryPeriodsLoaded(1), 2);
      expect(clampHistoryPeriodsLoaded(9), 9);
    });

    test('load more adds three periods, or five on a wide screen', () {
      expect(historyPeriodsLoadStep(fullScreen: false), 3);
      expect(historyPeriodsLoadStep(fullScreen: true), 5);
    });
  });

  group('stacked bar helpers', () {
    test('labels zero and each quarter below the maximum', () {
      expect(stackedBarAxisValues(800), [0, 200, 400, 600]);
      expect(stackedBarAxisValues(0), [0]);
    });

    test('measures a segment against its row', () {
      expect(stackedBarPercent(25, 200), 12.5);
      expect(stackedBarPercent(-25, 200), 12.5);
      expect(stackedBarPercent(5, 0), 0);
      expect(
        StackedBarRow(
          key: "r",
          segments: [segment("a", 3), segment("b", 7)],
        ).total,
        10,
      );
    });

    test('selects the category itself, or its main category', () {
      TransactionCategory sub = TransactionCategory(
        categoryPk: "sub",
        name: "Sub",
        dateCreated: DateTime(2026),
        order: 0,
        income: false,
        archived: false,
        mainCategoryPk: "main",
      );
      expect(stackedBarSelectionKey(null, ["main"]), isNull);
      expect(stackedBarSelectionKey(sub, ["main", "sub"]), "sub");
      expect(stackedBarSelectionKey(sub, ["main"]), "main");
    });
  });

  group('StackedBarGraph', () {
    Future<List<String>> pumpGraph(
      WidgetTester tester, {
      required List<StackedBarRow> rows,
      String? selectedRowKey,
      String? selectedSegmentKey,
    }) async {
      await loadTestSettings();
      List<String> taps = [];
      await tester.pumpWidget(
        cashcavalTestApp(
          Padding(
            padding: const EdgeInsets.only(top: 60),
            child: StackedBarGraph(
              rows: rows,
              axisLabel: (double value) => "axis " + value.round().toString(),
              selectedRowKey: selectedRowKey,
              selectedSegmentKey: selectedSegmentKey,
              onSegmentTap: (row, segment) =>
                  taps.add(row.key + "/" + segment.key),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return taps;
    }

    testWidgets('draws one tappable segment per entry on a shared axis', (
      tester,
    ) async {
      List<String> taps = await pumpGraph(
        tester,
        rows: [
          StackedBarRow(
            key: "out",
            segments: [segment("a", 30), segment("b", 10)],
          ),
          StackedBarRow(key: "in", segments: [segment("c", 80)]),
        ],
      );
      expect(find.byKey(stackedBarSegmentKey("out", "a")), findsOneWidget);
      expect(find.byKey(stackedBarSegmentKey("out", "b")), findsOneWidget);
      expect(find.byKey(stackedBarSegmentKey("in", "c")), findsOneWidget);
      for (String label in ["axis 0", "axis 20", "axis 40", "axis 60"])
        expect(find.text(label), findsOneWidget);

      // The longest row spans the track; the others scale to it.
      double widthOf(String row, String key) =>
          tester.getSize(find.byKey(stackedBarSegmentKey(row, key))).width;
      expect(widthOf("out", "a") / widthOf("in", "c"), closeTo(30 / 80, 0.01));
      expect(widthOf("out", "a") / widthOf("out", "b"), closeTo(3, 0.01));

      await tester.tap(find.byKey(stackedBarSegmentKey("out", "b")));
      await tester.tap(find.byKey(stackedBarSegmentKey("in", "c")));
      expect(taps, ["out/b", "in/c"]);
    });

    testWidgets('labels the selected segment with its name and share', (
      tester,
    ) async {
      await pumpGraph(
        tester,
        rows: [
          StackedBarRow(
            key: "out",
            segments: [
              segment("a", 30, label: "Food"),
              segment("b", 10, label: "Bills"),
            ],
          ),
        ],
        selectedRowKey: "out",
        selectedSegmentKey: "b",
      );
      expect(find.text("Bills"), findsOneWidget);
      expect(find.text("25%"), findsOneWidget);
      expect(find.text("Food"), findsNothing);
      // The label sits above the bar it names.
      expect(
        tester.getBottomLeft(find.text("25%")).dy,
        lessThan(
          tester.getTopLeft(find.byKey(stackedBarSegmentKey("out", "b"))).dy,
        ),
      );
    });

    testWidgets('leaves out empty rows and takes no space when all are empty', (
      tester,
    ) async {
      await pumpGraph(
        tester,
        rows: [
          StackedBarRow(key: "out", segments: [segment("a", 30)]),
          StackedBarRow(key: "in", segments: []),
        ],
      );
      expect(find.byKey(stackedBarSegmentKey("out", "a")), findsOneWidget);
      expect(find.byKey(stackedBarSegmentKey("in", "c")), findsNothing);

      await pumpGraph(
        tester,
        rows: [
          StackedBarRow(key: "out", segments: [segment("a", 0)]),
        ],
      );
      expect(find.byKey(stackedBarSegmentKey("out", "a")), findsNothing);
      expect(tester.getSize(find.byType(StackedBarGraph)).height, 0);
    });
  });

  group('History tab widgets', () {
    Widget withWallets(Widget child) => Provider<AllWallets>.value(
      value: allWalletsOf([wallet("0")]),
      child: cashcavalTestApp(child),
    );

    testWidgets('the stepper raises the count and stops at the minimum', (
      tester,
    ) async {
      await loadTestSettings();
      List<int> changes = [];
      await tester.pumpWidget(
        cashcavalTestApp(PeriodCountStepper(count: 3, onChanged: changes.add)),
      );
      expect(find.text("3"), findsOneWidget);
      expect(find.text("period-count-plural"), findsOneWidget);
      await tester.tap(find.byKey(ValueKey("period-stepper-plus")));
      await tester.tap(find.byKey(ValueKey("period-stepper-minus")));
      expect(changes, [4, 2]);

      await tester.pumpWidget(
        cashcavalTestApp(
          PeriodCountStepper(
            count: minHistoryPeriodsLoaded,
            onChanged: changes.add,
          ),
        ),
      );
      await tester.tap(
        find.byKey(ValueKey("period-stepper-minus")),
        warnIfMissed: false,
      );
      expect(changes, [4, 2]);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('the card shows the span, the totals and the average popup', (
      tester,
    ) async {
      await loadTestSettings();
      int year = DateTime.now().year;
      List<int> changes = [];
      await tester.pumpWidget(
        withWallets(
          PeriodHistoryStatsCard(
            range: days(DateTime(year, 8, 1), DateTime(year, 12, 31)),
            periodsLoaded: 5,
            onPeriodsLoadedChanged: changes.add,
            stats: PeriodHistoryStats(
              total: 1500,
              average: 250,
              averagedPeriods: 4,
            ),
            showStats: true,
          ),
        ),
      );
      expect(find.text("Aug 1 – Dec 31"), findsOneWidget);
      expect(find.text("5"), findsOneWidget);
      expect(find.text("total"), findsOneWidget);
      expect(find.text("history-average"), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(ValueKey("period-history-total")),
          matching: find.textContaining("1,500"),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(ValueKey("period-history-average")),
          matching: find.textContaining("250"),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(ValueKey("period-stepper-plus")));
      expect(changes, [6]);

      await tester.tap(find.byKey(ValueKey("average-info-button")));
      await tester.pumpAndSettle();
      expect(find.text("average-info-title"), findsOneWidget);
      expect(find.text("average-info-description"), findsOneWidget);
      await tester.tap(find.text("ok"));
      await tester.pumpAndSettle();
      expect(find.text("average-info-title"), findsNothing);
    });

    testWidgets('the card hides Total and Average while the switch is off', (
      tester,
    ) async {
      await loadTestSettings();
      await tester.pumpWidget(
        withWallets(
          PeriodHistoryStatsCard(
            range: null,
            periodsLoaded: 5,
            onPeriodsLoadedChanged: (_) {},
            stats: PeriodHistoryStats(total: 1, average: 1, averagedPeriods: 1),
            showStats: false,
          ),
        ),
      );
      expect(find.byKey(ValueKey("period-stepper-plus")), findsOneWidget);
      expect(find.text("total"), findsNothing);
      expect(find.text("history-average"), findsNothing);
    });

    testWidgets('the settings sheet reports each change', (tester) async {
      await loadTestSettings();
      List<bool> stats = [];
      List<int> periods = [];
      await tester.pumpWidget(
        cashcavalTestApp(
          PeriodHistorySettings(
            cumulative: false,
            onCumulativeChanged: (_) {},
            showStats: true,
            onShowStatsChanged: stats.add,
            periodsLoaded: 5,
            onPeriodsLoadedChanged: periods.add,
          ),
        ),
      );
      expect(find.text("spending-totals"), findsOneWidget);
      expect(find.text("periods-shown"), findsOneWidget);

      await tester.tap(find.text("total-and-average"));
      await tester.pumpAndSettle();
      expect(stats, [false]);

      await tester.tap(find.byKey(ValueKey("period-stepper-plus")));
      await tester.pump();
      await tester.tap(find.byKey(ValueKey("period-stepper-plus")));
      await tester.pump();
      expect(periods, [6, 7]);
      expect(find.text("7"), findsOneWidget);
    });
  });

  group('Summary stacked bar', () {
    testWidgets('a tapped segment selects its category in the pie', (
      tester,
    ) async {
      FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      DateTime now = DateTime.now();
      await tester.runAsync(() async {
        await db
            .into(db.categories)
            .insert(
              CategoriesCompanion.insert(
                categoryPk: Value("1"),
                name: "Food",
                emojiIconName: Value("🍎"),
                colour: Value("#ff4caf50"),
                order: 1,
              ),
            );
        await db
            .into(db.categories)
            .insert(
              CategoriesCompanion.insert(
                categoryPk: Value("2"),
                name: "Bills",
                emojiIconName: Value("🧾"),
                colour: Value("#ff2196f3"),
                order: 2,
              ),
            );
        await db
            .into(db.categories)
            .insert(
              CategoriesCompanion.insert(
                categoryPk: Value("3"),
                name: "Salary",
                emojiIconName: Value("💼"),
                colour: Value("#ff9c27b0"),
                income: Value(true),
                order: 3,
              ),
            );
        await insertTransaction(
          db,
          "t1",
          categoryFk: "1",
          amount: -30,
          date: now,
        );
        await insertTransaction(
          db,
          "t2",
          categoryFk: "2",
          amount: -10,
          date: now,
        );
        await insertTransaction(
          db,
          "t3",
          categoryFk: "3",
          amount: 100,
          date: now,
        );
      });
      await loadTestSettings();
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      List<String?> selected = [];
      List<bool> sides = [];
      await tester.pumpWidget(
        Provider<AllWallets>.value(
          value: allWalletsOf([wallet("0")]),
          child: cashcavalTestApp(
            WalletCategoryPieChart(
              walletPks: null,
              onSelectedCategory: (category) =>
                  selected.add(category?.categoryPk),
              onSelectedIncome: sides.add,
              cycleSettingsExtension: "",
              isAllSpending: true,
              searchFilters: SearchFilters(),
            ),
          ),
        ),
      );
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      Finder bills = find.byKey(stackedBarSegmentKey("outgoing", "2"));
      Finder salary = find.byKey(stackedBarSegmentKey("incoming", "3"));
      expect(find.byKey(stackedBarSegmentKey("outgoing", "1")), findsOneWidget);
      expect(bills, findsOneWidget);
      expect(salary, findsOneWidget);

      String? pieSelection() {
        PieChartDisplayState pie = tester.state(find.byType(PieChartDisplay));
        if (pie.touchedIndex < 0) return null;
        return pie.widget.data[pie.touchedIndex].category.categoryPk;
      }

      await tester.tap(bills);
      await tester.pump(const Duration(milliseconds: 300));
      expect(selected, ["2"]);
      expect(pieSelection(), "2");
      expect(find.text("25%"), findsWidgets);

      // An incoming segment turns the pie to the incoming side first.
      await tester.tap(salary);
      await tester.pump(const Duration(milliseconds: 300));
      expect(selected, ["2", "3"]);
      expect(sides, [true]);
      expect(pieSelection(), "3");
      expect(find.text("100%"), findsWidgets);

      await tester.tap(salary);
      await tester.pump(const Duration(milliseconds: 300));
      expect(selected, ["2", "3", null]);
      expect(pieSelection(), isNull);

      // Lets the pie finish its label animation before the tree goes away.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 1));
      await db.close();
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('Summary History tab', () {
    testWidgets('opens with the periods since the first transaction', (
      tester,
    ) async {
      await loadTestSettings({
        "selectedWalletPk": "card",
        "allSpendingLastPage": 1,
        "cyclePeriodLength": 1,
        "cycleReoccurrence": BudgetReoccurence.monthly.index,
        "cycleStartDate": DateTime(2026, 1, 1).toString(),
      });
      phoneScreen(tester, height: 1200);
      FinanceDatabase db = await openTestDatabase(tester);
      DateTime now = DateTime.now();
      Future<void> add(String pk, int monthsAgo, {bool paid = true}) => dbRun(
        tester,
        () => insertTransaction(
          db,
          pk,
          categoryFk: "food",
          walletFk: "card",
          amount: -10,
          date: DateTime(now.year, now.month - monthsAgo, 1, 12),
          paid: paid,
        ),
      );
      await add("now", 0);
      await add("first", 13);
      // The totals leave out what isn't paid.
      await add("unpaid", 20, paid: false);
      await pumpExternalApp(tester, WalletDetailsPage(wallet: null));
      Finder count(int periods) => find.descendant(
        of: find.byType(PeriodHistoryStatsCard),
        matching: find.text(periods.toString()),
      );
      await settleIo(tester, until: appears(count(13)));

      // An older transaction raises the number until the user picks one.
      await add("older", 15);
      await settleIo(tester, until: appears(count(15)));
      await tester.tap(find.byKey(ValueKey("period-stepper-minus")));
      await settleIo(tester, until: appears(count(14)));
      await add("oldest", 17);
      await settle(tester);
      expect(count(14), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('totals the loaded periods and loads more on request', (
      tester,
    ) async {
      FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      DateTime now = DateTime.now();
      DateTime monthsAgo(int months) =>
          DateTime(now.year, now.month - months, 10, 12);
      await tester.runAsync(() async {
        await db
            .into(db.categories)
            .insert(
              CategoriesCompanion.insert(
                categoryPk: Value("1"),
                name: "Food",
                order: 1,
              ),
            );
        // The running month, then net totals of -30, 0 and +50 in the three
        // months before it.
        await insertTransaction(db, "now", amount: 100, date: monthsAgo(0));
        await insertTransaction(db, "m1", amount: -30, date: monthsAgo(1));
        await insertTransaction(db, "m3", amount: 50, date: monthsAgo(3));
      });
      await loadTestSettings({
        "cyclePeriodLength": 1,
        "cycleReoccurrence": BudgetReoccurence.monthly.index,
        "cycleStartDate": DateTime(2026, 1, 1).toString(),
      });
      tester.view.physicalSize = const Size(420, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      int periodsLoaded = 5;
      await tester.runAsync(() => EasyLocalization.ensureInitialized());
      await tester.runAsync(() => initializeDateFormatting("en"));
      // The chart reads the app locale for its month labels.
      await tester.pumpWidget(
        EasyLocalization(
          supportedLocales: [Locale("en")],
          startLocale: Locale("en"),
          fallbackLocale: Locale("en"),
          saveLocale: false,
          path: "unused",
          assetLoader: const NoTranslations(),
          child: Provider<AllWallets>.value(
            value: allWalletsOf([wallet("0")]),
            child: MaterialApp(
              home: Scaffold(
                body: StatefulBuilder(
                  builder: (context, setState) => CustomScrollView(
                    slivers: [
                      AllSpendingPastSpendingGraph(
                        searchFilters: SearchFilters(),
                        onEntryTapped: (_, __) {},
                        selectedDateTimeRange: null,
                        appStateSettingsNetAllSpendingTotal: false,
                        periodsLoaded: periodsLoaded,
                        onPeriodsLoadedChanged: (int value) => setState(() {
                          periodsLoaded = clampHistoryPeriodsLoaded(value);
                        }),
                        showAverageStats: true,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      Finder amountIn(String rowKey, String text) => find.descendant(
        of: find.byKey(ValueKey(rowKey)),
        matching: find.textContaining(text),
      );
      // Total: 100 - 30 + 50. Average: the two completed non-zero months.
      expect(amountIn("period-history-total", "120 "), findsOneWidget);
      expect(amountIn("period-history-average", "10 "), findsOneWidget);
      expect(find.byKey(ValueKey("period-stepper-count")), findsOneWidget);
      expect(find.text("5"), findsOneWidget);

      await tester.tap(find.byKey(ValueKey("period-stepper-plus")));
      await tester.pump(const Duration(milliseconds: 300));
      expect(periodsLoaded, 6);
      expect(find.text("6"), findsOneWidget);

      await tester.tap(find.byKey(ValueKey("history-load-more")));
      await tester.pump(const Duration(milliseconds: 300));
      expect(periodsLoaded, 9);

      // Dropping to two periods leaves only last month among the completed
      // ones.
      for (int i = 0; i < 7; i++) {
        await tester.tap(find.byKey(ValueKey("period-stepper-minus")));
        await tester.pump(const Duration(milliseconds: 100));
      }
      for (int i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(periodsLoaded, minHistoryPeriodsLoaded);
      expect(amountIn("period-history-total", "70 "), findsOneWidget);
      expect(amountIn("period-history-average", "-30 "), findsOneWidget);

      await tester.pump(const Duration(seconds: 2));
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 1));
      await db.close();
      await tester.pump(const Duration(seconds: 1));
    });
  });

  // Last, because the translations stay loaded for the tests after it.
  group('Total and Average rows', () {
    for (String language in ["en", "ro"])
      for (double textScale in [1.0, 1.5])
        for (double average in [-7.5, -1234567.89])
          testWidgets(
            'both amounts of the card end at its padding '
            '($language, text scale $textScale, average $average)',
            (tester) async {
              await tester.runAsync(loadAppFonts);
              await loadTestSettings({"selectedWalletPk": "card"});
              phoneScreen(tester, width: 360, height: 800);
              await pumpExternalApp(
                tester,
                Scaffold(
                  body: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 13),
                    child: Column(
                      children: [
                        PeriodHistoryStatsCard(
                          range: null,
                          periodsLoaded: 5,
                          onPeriodsLoadedChanged: (_) {},
                          stats: PeriodHistoryStats(
                            total: 50,
                            average: average,
                            averagedPeriods: 4,
                          ),
                          showStats: true,
                        ),
                      ],
                    ),
                  ),
                ),
                textScale: textScale,
                locale: Locale(language),
              );
              expect(tester.takeException(), isNull);

              Rect card = tester.getRect(find.byType(PeriodHistoryStatsCard));
              void expectRow(String key, String label, {Finder? afterLabel}) {
                Finder inRow(Finder finder) => find.descendant(
                  of: find.byKey(ValueKey(key)),
                  matching: finder,
                );
                Rect amount = tester.getRect(
                  inRow(find.textContaining(RegExp(r"\d"))),
                );
                Rect line = tester.getRect(inRow(find.byType(ColoredBox)));
                Rect beforeLine = tester.getRect(
                  inRow(afterLabel ?? find.text(label)),
                );
                expect(
                  tester.getRect(inRow(find.text(label))).left,
                  closeTo(card.left + 20, 0.01),
                );
                expect(amount.right, closeTo(card.right - 20, 0.01));
                expect(line.left, closeTo(beforeLine.right + 10, 0.01));
                expect(line.right, closeTo(amount.left - 10, 0.01));
              }

              expectRow("period-history-total", "Total");
              expectRow(
                "period-history-average",
                language == "ro" ? "Medie" : "Average",
                afterLabel: find.byKey(ValueKey("average-info-button")),
              );
            },
          );
  });
}

/// Loads no translations, so `.tr()` keeps returning each key.
class NoTranslations extends AssetLoader {
  const NoTranslations();

  @override
  Future<Map<String, dynamic>?> load(String path, Locale locale) async => {};
}

Future<void> insertTransaction(
  FinanceDatabase db,
  String pk, {
  String categoryFk = "1",
  required double amount,
  required DateTime date,
  String walletFk = "0",
  bool paid = true,
}) async {
  await db
      .into(db.transactions)
      .insert(
        TransactionsCompanion.insert(
          transactionPk: Value(pk),
          name: "",
          amount: amount,
          note: "",
          categoryFk: categoryFk,
          walletFk: Value(walletFk),
          income: Value(amount > 0),
          paid: Value(paid),
          dateCreated: Value(date),
          dateTimeModified: Value(date),
        ),
      );
}

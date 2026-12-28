import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/budgetHistoryLineGraph.dart';
import 'package:budget/widgets/lineGraph.dart';
import 'package:budget/widgets/pieChart.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// A chart is the most expensive part of a page to paint. It paints for its own animation, and not for every number
// that counts up beside it.

TransactionCategory _category(int i) => TransactionCategory(
      categoryPk: "c$i",
      name: "Category $i",
      dateCreated: DateTime(2026),
      order: i,
      income: false,
      archived: false,
      iconName: "groceries.png",
      colour: "0xff66bb6a",
    );

CategoryWithTotal _slice(int i) => CategoryWithTotal(
      category: _category(i),
      total: -10.0 * (i + 1),
      transactionCount: 1,
    );

Widget _pie({int slices = 4}) => PieChartDisplay(
      data: [for (int i = 0; i < slices; i++) _slice(i)],
      totalSpent: -100,
      setSelectedCategory: (_, _) {},
    );

/// How often the render objects of the charts paint during [action].
Future<int> _paintsOfCharts(Future<void> Function() action) async {
  int paints = 0;
  ProfilePaintCallback? previous = debugOnProfilePaint;
  debugOnProfilePaint = (object) {
    if (RegExp("^Render(Pie|Line|Bar)Chart").hasMatch(object.runtimeType.toString())) paints++;
  };
  try {
    await action();
  } finally {
    debugOnProfilePaint = previous;
  }
  return paints;
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });
  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  for ((String, Widget) chart in [
    ("pie", _pie()),
    (
      "line graph",
      LineChartWrapper(
        points: [
          [for (int i = 0; i < 8; i++) Pair(i.toDouble(), i * i.toDouble(), dateTime: DateTime(2026, 3, i + 1))],
        ],
        isCurved: true,
        endDate: DateTime(2026, 3, 8),
      )
    ),
    (
      "graph of a budget's history",
      BudgetHistoryLineGraph(
        budget: Budget(
          budgetPk: "b",
          name: "Food",
          amount: 100,
          startDate: DateTime(2026),
          endDate: DateTime(2026, 2),
          pinned: true,
          order: 0,
          walletFk: "card",
          periodLength: 1,
          reoccurrence: BudgetReoccurence.monthly,
          dateCreated: DateTime(2026),
          income: false,
          archived: false,
          addedTransactionsOnly: false,
          isAbsoluteSpendingLimit: false,
        ),
        color: Colors.green,
        dateRanges: [
          for (int i = 1; i <= 6; i++) DateTimeRange(start: DateTime(2026, i), end: DateTime(2026, i + 1, 0)),
        ],
        spots: [
          [for (int i = 0; i < 6; i++) FlSpot(i.toDouble(), 20.0 * (i % 3 + 1))],
        ],
        horizontalLineAt: 100,
        extraCategorySpots: const {},
        categoriesMapped: const {},
        loadAllEvenIfZero: true,
        setNoPastRegionsAreZero: (_) {},
      )
    ),
  ]) {
    testWidgets("the ${chart.$1} paints for itself, and not for what moves beside it", (tester) async {
      phoneScreen(tester, height: 800);
      await openTestDatabase(tester);
      ValueNotifier<int> number = ValueNotifier(0);
      addTearDown(number.dispose);
      await pumpExternalApp(
        tester,
        Scaffold(
          body: Column(
            children: [
              ValueListenableBuilder(valueListenable: number, builder: (_, n, _) => Text("Counts up: $n")),
              SizedBox(height: 250, child: chart.$2),
            ],
          ),
        ),
      );
      expect(await _paintsOfCharts(() => tester.pump(const Duration(milliseconds: 100))), greaterThan(0));
      // The chart comes to rest.
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 5));
      int paints = await _paintsOfCharts(() async {
        for (int i = 0; i < 10; i++) {
          number.value++;
          await tester.pump(const Duration(milliseconds: 16));
        }
      });
      expect(find.text("Counts up: 10"), findsOneWidget);
      expect(paints, 0);
    });
  }

  testWidgets("the pie has no titles to lay out", (tester) async {
    await openTestDatabase(tester);
    await pumpExternalApp(tester, Scaffold(body: SizedBox(height: 250, child: _pie())));
    PieChart pie = tester.widget(find.byType(PieChart));
    expect(pie.data.sections, hasLength(4));
    expect(pie.data.sections.where((section) => section.showTitle), isEmpty);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets("the pie comes to rest once its icons show, however many categories there are", (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () => db.batch((b) => b.insertAll(db.categories, [for (int i = 0; i < 60; i++) _category(i)])));
    await pumpExternalApp(tester, Scaffold(body: SizedBox(height: 250, child: _pie())));
    // Half a second, the four icons, and the animation of the chart.
    for (int i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.hasRunningAnimations, false);
    // Lets all steps of a pie that goes on pass.
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpWidget(Container());
    await tester.pump(const Duration(seconds: 10));
  });
}

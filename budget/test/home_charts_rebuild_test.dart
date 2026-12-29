import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show getWordedDate;
import 'package:budget/pages/homePage/homePageHeatmap.dart';
import 'package:budget/pages/homePage/homePagePieChart.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/pieChart.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// A change builds only those parts of Home's heatmap and pie chart again that look different after it.

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
  });

  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  DateTime daysAgo(int days) {
    DateTime now = DateTime.now();
    return DateTime(now.year, now.month, now.day - days, 12);
  }

  Future<void> add(FinanceDatabase db, String pk, double amount, {int day = 1, String category = "food"}) => db
      .into(db.transactions)
      .insert(
        TransactionsCompanion.insert(
          transactionPk: Value(pk),
          name: pk,
          amount: amount,
          note: "",
          categoryFk: category,
          walletFk: const Value("card"),
          dateCreated: Value(daysAgo(day)),
          income: Value(amount > 0),
          paid: const Value(true),
        ),
      );

  Future<void> change(FinanceDatabase db, String pk, TransactionsCompanion to) =>
      (db.update(db.transactions)..where((t) => t.transactionPk.equals(pk))).write(to);

  // How many widgets of the type T inside an A are built during `action`. The heatmap's button for more months isn't a
  // day.
  Future<int> builds<T extends Widget, A extends Widget>(Future<void> Function() action) async {
    int count = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is T &&
          element.findAncestorWidgetOfExactType<A>() != null &&
          element.findAncestorWidgetOfExactType<ButtonIcon>() == null) {
        count++;
      }
    };
    try {
      await action();
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    return count;
  }

  testWidgets("a change builds only the day of the heatmap again whose color changes", (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      await add(db, "rent", -50, day: 5);
      await add(db, "bread", -10, day: 3);
      await add(db, "shoes", -33, day: 8);
    });
    await pumpExternalApp(tester, Scaffold(body: ListView(children: const [HomePageHeatMap()])));
    Finder day(int days) => find.byTooltip(getWordedDate(daysAgo(days), includeMonthDate: true) as String);
    Color? colorOf(int days) =>
        tester.widget<Tappable>(find.descendant(of: day(days), matching: find.byType(Tappable))).color;
    Future<int> daysBuilt(Future<void> Function() write) => builds<Tappable, HeatMap>(() async {
      await dbRun(tester, write);
      await settle(tester);
    });

    Color? empty = colorOf(12);
    expect(colorOf(8), isNot(empty));
    expect(await daysBuilt(() => change(db, "shoes", const TransactionsCompanion(amount: Value(-34)))), 0);
    expect(await daysBuilt(() => add(db, "refund", 20, day: 12)), 1);
    expect(colorOf(12), isNot(empty));

    // The days that stayed open their transactions as they are now.
    await tester.tap(day(8));
    await settle(tester);
    expect(find.text("shoes"), findsOneWidget);
    expect(find.textContaining("34"), findsWidgets);
  });

  testWidgets("the pie chart builds only the icons of the slices again that change", (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      for (var (int i, double total) in const [(0, 40.0), (1, 30.0), (2, 20.0), (3, 10.0)]) {
        await db
            .into(db.categories)
            .insert(
              CategoriesCompanion.insert(
                categoryPk: Value("c$i"),
                name: "Category $i",
                order: i + 1,
                iconName: const Value("groceries.png"),
              ),
            );
        await add(db, "t$i", -total, category: "c$i");
      }
    });
    Future<int> iconsBuilt(Future<void> Function() action) => builds<CacheCategoryIcon, PieChartDisplay>(() async {
      await action();
      await settle(tester, rounds: 12);
    });

    // Each icon is built once with the chart, and once more when it shows.
    expect(
      await iconsBuilt(
        () => pumpExternalApp(tester, Scaffold(body: ListView(children: const [HomePagePieChart()]))),
      ),
      8,
    );
    expect(
      await iconsBuilt(() => dbRun(tester, () => change(db, "t0", const TransactionsCompanion(note: Value("x"))))),
      0,
    );
    expect(
      await iconsBuilt(
        () => dbRun(
          tester,
          () => db.transaction(() async {
            await change(db, "t2", const TransactionsCompanion(amount: Value(-18)));
            await change(db, "t3", const TransactionsCompanion(amount: Value(-12)));
          }),
        ),
      ),
      2,
    );
    expect(find.text("12%"), findsOneWidget);
  });

  testWidgets("the pie chart shows the slice of a category without an icon", (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      await db
          .into(db.categories)
          .insert(CategoriesCompanion.insert(categoryPk: const Value("plain"), name: "Plain", order: 9));
      await add(db, "rent", -50, category: "plain");
    });
    await pumpExternalApp(tester, Scaffold(body: ListView(children: const [HomePagePieChart()])));
    await settle(tester, rounds: 12);
    expect(find.text("100%"), findsOneWidget);
    expect(find.descendant(of: find.byType(PieChartDisplay), matching: find.byType(CacheCategoryIcon)), findsNothing);
  });
}

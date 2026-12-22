import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/calendarPage.dart';
import 'package:budget/pages/morePageTiles.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/struct/calendarGrid.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/colors.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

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

final AllWallets testWallets = allWalletsOf([wallet("0"), wallet("w2")]);

Future<void> insertCategories(FinanceDatabase db) async {
  await db.into(db.categories).insert(CategoriesCompanion.insert(
      categoryPk: Value("0"), name: "Balance Correction", order: 0));
  await db.into(db.categories).insert(CategoriesCompanion.insert(
      categoryPk: Value("1"), name: "Food", order: 1));
  await db.into(db.categories).insert(CategoriesCompanion.insert(
      categoryPk: Value("2"), name: "Bills", order: 2));
}

Future<void> insertTransaction(
  FinanceDatabase db,
  String pk, {
  required double amount,
  required DateTime date,
  String name = "",
  String categoryFk = "1",
  String walletFk = "0",
  bool paid = true,
}) async {
  await db.into(db.transactions).insert(TransactionsCompanion.insert(
        transactionPk: Value(pk),
        name: name,
        amount: amount,
        note: "",
        categoryFk: categoryFk,
        walletFk: Value(walletFk),
        income: Value(amount > 0),
        paid: Value(paid),
        dateCreated: Value(date),
        dateTimeModified: Value(date),
      ));
}

CalendarTransactionRow row(
  DateTime date,
  double amount, {
  String walletFk = "0",
  String categoryFk = "1",
  bool paid = true,
}) {
  return CalendarTransactionRow(
    date: date,
    amount: amount,
    walletFk: walletFk,
    categoryFk: categoryFk,
    paid: paid,
  );
}

Widget withProviders(Widget child) {
  return MultiProvider(
    providers: [
      Provider<AllWallets>.value(value: testWallets),
      Provider<AllTags>.value(value: AllTags(list: [], byTransactionPk: {})),
      Provider<AllPeople>.value(
        value: AllPeople(list: [], byTransactionPk: {}),
      ),
    ],
    child: child,
  );
}

String money(double amount) => convertToMoney(testWallets, amount, decimals: 0);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  group('grid math', () {
    test('the first weekday follows the setting or the locale', () {
      expect(calendarFirstWeekday(-1, 1), 1);
      expect(calendarFirstWeekday(-1, 0), 0);
      expect(calendarFirstWeekday(0, 1), 0);
      expect(calendarFirstWeekday(1, 0), 1);
      expect(calendarFirstWeekday(6, 1), 6);
      expect(calendarFirstWeekday("1", 0), 1);
      expect(calendarFirstWeekday(7, 1), 1);
      expect(calendarFirstWeekday(null, 0), 0);
    });

    test('columns start at the first weekday and wrap around', () {
      expect(calendarWeekdayColumns(0), [0, 1, 2, 3, 4, 5, 6]);
      expect(calendarWeekdayColumns(1), [1, 2, 3, 4, 5, 6, 0]);
      expect(calendarWeekdayColumns(6), [6, 0, 1, 2, 3, 4, 5]);
    });

    test('leading blanks depend on the weekday of the 1st', () {
      // December 1, 2026 is a Tuesday.
      DateTime december = DateTime(2026, 12, 14);
      expect(leadingBlankDays(december, 1), 1);
      expect(leadingBlankDays(december, 0), 2);
      expect(leadingBlankDays(december, 2), 0);
      expect(leadingBlankDays(december, 3), 6);
      expect(leadingBlankDays(december, 6), 3);
      // February 1, 2027 is a Monday.
      expect(leadingBlankDays(DateTime(2027, 2), 1), 0);
      expect(leadingBlankDays(DateTime(2027, 2), 0), 1);
    });

    test('cells fill whole rows of seven', () {
      List<DateTime?> december = calendarMonthCells(DateTime(2026, 12), 1);
      expect(december.length, 35);
      expect(december[0], isNull);
      expect(december[1], DateTime(2026, 12, 1));
      expect(december[14], DateTime(2026, 12, 14));
      expect(december[31], DateTime(2026, 12, 31));
      expect(december.sublist(32), [null, null, null]);

      // August 1, 2026 is a Saturday: six rows from Monday.
      List<DateTime?> august = calendarMonthCells(DateTime(2026, 8), 1);
      expect(august.length, 42);
      expect(august.where((cell) => cell != null).length, 31);
      expect(august[5], DateTime(2026, 8, 1));

      // February 2027 starts on a Monday and fills four rows exactly.
      List<DateTime?> february = calendarMonthCells(DateTime(2027, 2), 1);
      expect(february.length, 28);
      expect(february.first, DateTime(2027, 2, 1));
      expect(february.last, DateTime(2027, 2, 28));

      // February 2028 has 29 days.
      expect(
          calendarMonthCells(DateTime(2028, 2), 0).whereType<DateTime>().last,
          DateTime(2028, 2, 29));
    });

    test('the settings read with defaults for unknown values', () {
      expect(calendarDayTotalTypeOf({}), CalendarDayTotalType.dayTotal);
      expect(calendarDayTotalTypeOf({"calendarDayTotalType": 0}),
          CalendarDayTotalType.hide);
      expect(calendarDayTotalTypeOf({"calendarDayTotalType": 2}),
          CalendarDayTotalType.incomeAndExpenses);
      expect(calendarDayTotalTypeOf({"calendarDayTotalType": "3"}),
          CalendarDayTotalType.netTotal);
      expect(calendarDayTotalTypeOf({"calendarDayTotalType": 9}),
          CalendarDayTotalType.dayTotal);
      expect(showCalendarMonthlySummary({}), isTrue);
      expect(showCalendarMonthlySummary({"calendarMonthlySpendingSummary": 2}),
          isTrue);
      expect(showCalendarMonthlySummary({"calendarMonthlySpendingSummary": 1}),
          isTrue);
      expect(showCalendarMonthlySummary({"calendarMonthlySpendingSummary": 0}),
          isFalse);
    });
  });

  group('day totals', () {
    test('group by local day and split income, expenses and corrections', () {
      Map<DateTime, CalendarDayTotal> days = groupCalendarDayTotals(
        [
          row(DateTime(2026, 12, 12, 0, 0), -10),
          row(DateTime(2026, 12, 12, 23, 59), -5, paid: false),
          row(DateTime(2026, 12, 12, 13), 20, walletFk: "eur"),
          row(DateTime(2026, 12, 12, 9), -100, categoryFk: "0"),
          row(DateTime(2026, 12, 13, 0, 0), -1),
        ],
        (String walletFk) => walletFk == "eur" ? 2 : 1,
      );
      expect(days.keys, [DateTime(2026, 12, 12), DateTime(2026, 12, 13)]);
      CalendarDayTotal day = days[DateTime(2026, 12, 12)]!;
      expect(day.count, 4);
      expect(day.income, 40);
      expect(day.expense, -10);
      expect(day.correction, -100);
      expect(day.total, 30);
      expect(day.net, -70);
      expect(day.spent, 10);
      expect(days[DateTime(2026, 12, 13)]!.count, 1);
    });

    test('month totals add income and expenses only', () {
      CalendarMonthTotals totals = calendarMonthTotals([
        CalendarDayTotal(income: 50, expense: -20, correction: 7),
        CalendarDayTotal(expense: -5.5),
      ]);
      expect(totals.income, 50);
      expect(totals.expense, -25.5);
      expect(totals.net, 24.5);
    });

    test('the running net starts before the 1st and carries over', () {
      Map<DateTime, double> running = calendarRunningNet(
        DateTime(2027, 2),
        {
          DateTime(2027, 2, 2): CalendarDayTotal(expense: -30),
          DateTime(2027, 2, 5): CalendarDayTotal(income: 10, correction: -20),
        },
        100,
      );
      expect(running.length, 28);
      expect(running[DateTime(2027, 2, 1)], 100);
      expect(running[DateTime(2027, 2, 2)], 70);
      expect(running[DateTime(2027, 2, 4)], 70);
      expect(running[DateTime(2027, 2, 5)], 60);
      expect(running[DateTime(2027, 2, 28)], 60);
    });

    test('cell amounts follow the Day Total mode', () {
      CalendarDayTotal day = CalendarDayTotal(income: 12, expense: -40);
      expect(calendarCellAmounts(CalendarDayTotalType.hide, day, 5), isEmpty);
      expect(calendarCellAmounts(CalendarDayTotalType.dayTotal, day, 5),
          [CalendarAmountLine(-28)]);
      expect(calendarCellAmounts(CalendarDayTotalType.dayTotal, null, 5),
          [CalendarAmountLine(0)]);
      expect(
          calendarCellAmounts(CalendarDayTotalType.incomeAndExpenses, day, 5),
          [CalendarAmountLine(12), CalendarAmountLine(-40)]);
      expect(
          calendarCellAmounts(CalendarDayTotalType.incomeAndExpenses,
              CalendarDayTotal(expense: -3), 5),
          [CalendarAmountLine(-3)]);
      expect(
          calendarCellAmounts(CalendarDayTotalType.incomeAndExpenses, null, 5),
          [CalendarAmountLine(0)]);
      expect(calendarCellAmounts(CalendarDayTotalType.netTotal, day, -5),
          [CalendarAmountLine(-5, signed: true)]);
    });

    test('the tint grows with spending between 10 and 25 percent', () {
      expect(calendarTintOpacity(0, 150), 0);
      expect(calendarTintOpacity(10, 0), 0);
      expect(calendarTintOpacity(150, 150), 0.25);
      expect(calendarTintOpacity(41, 150), 0.1);
      expect(calendarTintOpacity(90, 150), closeTo(0.15, 1e-9));
      expect(calendarTintOpacity(300, 150), 0.25);
      expect(
          calendarMaxSpent([
            CalendarDayTotal(expense: -41),
            CalendarDayTotal(income: 500),
            CalendarDayTotal(expense: -150),
          ]),
          150);
      expect(calendarMaxSpent([]), 0);
    });
  });

  group('watchCalendarDayTotals', () {
    late FinanceDatabase db;

    setUp(() async {
      await loadTestSettings();
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      await insertCategories(db);
      await insertTransaction(db, "nov30",
          amount: -9, date: DateTime(2026, 11, 30, 23, 59));
      await insertTransaction(db, "dec1",
          amount: -10, date: DateTime(2026, 12, 1, 0, 0));
      await insertTransaction(db, "dec12a",
          amount: -25, date: DateTime(2026, 12, 12, 13, 7));
      await insertTransaction(db, "dec12b",
          amount: -18.9, date: DateTime(2026, 12, 12, 14, 7), categoryFk: "2");
      await insertTransaction(db, "dec12c",
          amount: 100, date: DateTime(2026, 12, 12, 19, 19));
      await insertTransaction(db, "dec12unpaid",
          amount: -50, date: DateTime(2026, 12, 12, 20), paid: false);
      await insertTransaction(db, "dec12correction",
          amount: 5, date: DateTime(2026, 12, 12, 8), categoryFk: "0");
      // A transaction whose category is missing appears in no list.
      await insertTransaction(db, "dec12orphan",
          amount: -1000, date: DateTime(2026, 12, 12, 9), categoryFk: "99");
      await insertTransaction(db, "dec31",
          amount: -7, date: DateTime(2026, 12, 31, 23, 30), walletFk: "w2");
      await insertTransaction(db, "jan1",
          amount: -3, date: DateTime(2027, 1, 1, 0, 0));
    });
    tearDown(() => db.close());

    Future<Map<DateTime, CalendarDayTotal>> december([SearchFilters? filters]) {
      return db
          .watchCalendarDayTotals(
            allWallets: testWallets,
            start: DateTime(2026, 12, 1),
            end: DateTime(2026, 12, 31),
            searchFilters: filters,
          )
          .first;
    }

    test('totals each day of the month and nothing outside it', () async {
      Map<DateTime, CalendarDayTotal> days = await december();
      expect(days.keys.toSet(), {
        DateTime(2026, 12, 1),
        DateTime(2026, 12, 12),
        DateTime(2026, 12, 31),
      });
      expect(days[DateTime(2026, 12, 1)]!.expense, -10);
      CalendarDayTotal twelfth = days[DateTime(2026, 12, 12)]!;
      expect(twelfth.count, 5);
      expect(twelfth.expense, closeTo(-43.9, 1e-9));
      expect(twelfth.income, 100);
      expect(twelfth.correction, 5);
      expect(days[DateTime(2026, 12, 31)]!.expense, -7);
    });

    test('applies the page filters', () async {
      Map<DateTime, CalendarDayTotal> bills =
          await december(SearchFilters(categoryPks: ["2"]));
      expect(bills.keys, [DateTime(2026, 12, 12)]);
      expect(bills[DateTime(2026, 12, 12)]!.count, 1);
      expect(bills[DateTime(2026, 12, 12)]!.expense, closeTo(-18.9, 1e-9));

      Map<DateTime, CalendarDayTotal> secondAccount =
          await december(SearchFilters(walletPks: ["w2"]));
      expect(secondAccount.keys, [DateTime(2026, 12, 31)]);
    });
  });

  group('CalendarGrid', () {
    Future<List<String>> pumpGrid(
      WidgetTester tester, {
      int firstWeekday = 1,
      Map<DateTime, CalendarDayTotal> days = const {},
      Map<String, dynamic> settings = const {},
      CalendarDayTotalType type = CalendarDayTotalType.dayTotal,
      Map<DateTime, double>? runningNet,
      DateTime? selectedDay,
    }) async {
      await loadTestSettings(settings);
      List<String> events = [];
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(withProviders(cashcavalTestApp(Column(
        children: [
          CalendarWeekdayHeader(firstWeekday: firstWeekday),
          CalendarGrid(
            month: DateTime(2026, 12),
            firstWeekday: firstWeekday,
            days: days,
            runningNet: runningNet,
            dayTotalType: type,
            today: DateTime(2026, 12, 14),
            selectedDay: selectedDay,
            onSelectDay: (DateTime day) => events.add("select ${day.day}"),
            onAddOnDay: (DateTime day) => events.add("add ${day.day}"),
          ),
        ],
      ))));
      await tester.pump();
      return events;
    }

    Finder cell(int day) => find.byKey(ValueKey(DateTime(2026, 12, day)));

    double left(WidgetTester tester, Finder finder) =>
        tester.getTopLeft(finder).dx;

    testWidgets('lays the days out under the weekday header', (tester) async {
      await pumpGrid(tester);
      List<String> names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];
      for (int i = 1; i < names.length; i++) {
        expect(left(tester, find.text(names[i - 1])),
            lessThan(left(tester, find.text(names[i]))));
      }
      // December 7 and 14, 2026 are Mondays; the 1st is a Tuesday.
      expect(left(tester, cell(7)), left(tester, cell(14)));
      expect(left(tester, cell(1)), left(tester, cell(8)));
      expect(left(tester, cell(7)), lessThan(left(tester, cell(1))));
      expect(find.byType(CalendarDayCell), findsNWidgets(31));
    });

    testWidgets('a Sunday start moves the columns', (tester) async {
      await pumpGrid(tester, firstWeekday: 0);
      expect(left(tester, find.text("Sun")),
          lessThan(left(tester, find.text("Mon"))));
      // December 6, 2026 is a Sunday.
      expect(left(tester, cell(6)), lessThan(left(tester, cell(7))));
      expect(left(tester, cell(6)), left(tester, cell(13)));
    });

    testWidgets('days show dots, rounded totals and a tint by spending',
        (tester) async {
      await pumpGrid(tester, days: {
        DateTime(2026, 12, 5): CalendarDayTotal(expense: -150, count: 2),
        DateTime(2026, 12, 12): CalendarDayTotal(expense: -76.9, count: 3),
        DateTime(2026, 12, 20): CalendarDayTotal(income: 40, count: 1),
        DateTime(2026, 12, 21): CalendarDayTotal(count: 1),
      });
      expect(find.text(money(150)), findsOneWidget);
      expect(find.text(money(77)), findsOneWidget);
      expect(find.text(money(40)), findsOneWidget);
      expect(find.text(money(0)), findsNWidgets(28));
      CalendarDayCell busiest = tester.widget(cell(5));
      CalendarDayCell smaller = tester.widget(cell(12));
      CalendarDayCell income = tester.widget(cell(20));
      expect(busiest.tintOpacity, 0.25);
      expect(smaller.tintOpacity, closeTo(0.25 * 76.9 / 150, 1e-9));
      expect(income.tintOpacity, 0);
      TextFont amount = tester.widget(find.ancestor(
          of: find.text(money(77)), matching: find.byType(TextFont)));
      expect(amount.textColor,
          getColor(tester.element(cell(12)), "expenseAmount"));
      expect(find.byKey(const ValueKey("calendar-day-dot")), findsNWidgets(4));
    });

    testWidgets('Hide drops the amounts and Net Total signs them',
        (tester) async {
      await pumpGrid(tester, type: CalendarDayTotalType.hide, days: {
        DateTime(2026, 12, 5): CalendarDayTotal(expense: -9, count: 1)
      });
      expect(find.text(money(0)), findsNothing);
      expect(find.text(money(9)), findsNothing);
      expect(find.byKey(const ValueKey("calendar-day-dot")), findsOneWidget);

      await pumpGrid(tester, type: CalendarDayTotalType.netTotal, runningNet: {
        for (int day = 1; day <= 31; day++)
          DateTime(2026, 12, day): day < 10 ? 25 : -12
      });
      expect(find.text(money(25)), findsNWidgets(9));
      expect(find.text(money(-12)), findsNWidgets(22));
    });

    testWidgets('marks today and outlines the selected day', (tester) async {
      await pumpGrid(tester, selectedDay: DateTime(2026, 12, 14));
      expect(
          find.byWidgetPredicate((widget) =>
              widget is TextFont &&
              widget.text == "14" &&
              widget.fontWeight == FontWeight.bold),
          findsOneWidget);
      expect(find.byKey(const ValueKey("calendar-selection")), findsOneWidget);
      // Today gets no badge.
      expect(find.byType(CalendarAddBadge), findsNothing);
      expect(
          tester
              .getRect(find.byKey(const ValueKey("calendar-selection")))
              .contains(tester.getCenter(cell(14))),
          isTrue);

      await pumpGrid(tester);
      expect(find.byKey(const ValueKey("calendar-selection")), findsNothing);
    });

    testWidgets('a tap selects a day and the badge adds on it', (tester) async {
      List<String> events =
          await pumpGrid(tester, selectedDay: DateTime(2026, 12, 1));
      expect(find.byType(CalendarAddBadge), findsOneWidget);
      // The badge sits on the outline's top end corner, above the next cell.
      Rect selection =
          tester.getRect(find.byKey(const ValueKey("calendar-selection")));
      expect(selection.contains(tester.getCenter(cell(1))), isTrue);
      expect(
          (tester.getCenter(find.byType(CalendarAddBadge)) - selection.topRight)
              .distance,
          lessThan(0.01));
      await tester.tap(find.byType(CalendarAddBadge));
      await tester.tap(cell(20));
      await tester.pump(const Duration(seconds: 1));
      expect(events, ["add 1", "select 20"]);
    });
  });

  group('CalendarSettingsSheet', () {
    testWidgets('writes the Day Total mode and the banner setting',
        (tester) async {
      await loadTestSettings();
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(cashcavalTestApp(CalendarSettingsSheet()));
      await tester.pump();
      expect(find.text("first-weekday"), findsOneWidget);
      expect(find.text("calendar-day-amount"), findsOneWidget);
      expect(find.text("monthly-totals"), findsOneWidget);
      expect(find.text("day-total"), findsOneWidget);
      expect(find.text("cash-flow"), findsOneWidget);

      await tester.tap(find.text("day-total"));
      await tester.pumpAndSettle();
      await tester.tap(find.text("net-total").last);
      await tester.pumpAndSettle();
      expect(appStateSettings["calendarDayTotalType"], 3);

      await tester.tap(find.text("cash-flow"));
      await tester.pumpAndSettle();
      await tester.tap(find.text("hide").last);
      await tester.pumpAndSettle();
      expect(appStateSettings["calendarMonthlySpendingSummary"], 0);
    });
  });

  group('CalendarMonth', () {
    testWidgets('Net Total adds the days to the total before the month',
        (tester) async {
      FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      await tester.runAsync(() async {
        await insertCategories(db);
        await insertTransaction(db, "before",
            amount: 100, date: DateTime(2026, 11, 15));
        await insertTransaction(db, "spend",
            amount: -30, date: DateTime(2026, 12, 2, 10));
        await insertTransaction(db, "correction",
            amount: -20, date: DateTime(2026, 12, 5, 10), categoryFk: "0");
      });
      await loadTestSettings({"calendarDayTotalType": 3});
      tester.view.physicalSize = const Size(420, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(withProviders(cashcavalTestApp(CalendarMonth(
        month: DateTime(2026, 12),
        searchFilters: SearchFilters(),
        selectedDay: null,
        onSelectDay: (_) {},
        onAddOnDay: (_) {},
      ))));
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text(money(100)), findsOneWidget);
      expect(find.text(money(70)), findsNWidgets(3));
      expect(find.text(money(50)), findsNWidgets(27));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 1));
      db.close();
      await tester.pump(const Duration(seconds: 1));
    });
  });

  testWidgets('the page opens on today and lists the selected day',
      (tester) async {
    FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    DateTime today = DateTime.now().justDay();
    DateTime otherDay =
        DateTime(today.year, today.month, today.day == 1 ? 2 : 1);
    await tester.runAsync(() async {
      await insertCategories(db);
      await insertTransaction(db, "today",
          name: "Lunch", amount: -12, date: today.add(Duration(hours: 12)));
      await insertTransaction(db, "other",
          name: "Rent", amount: -400, date: otherDay.add(Duration(hours: 9)));
    });
    await loadTestSettings();
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(withProviders(MaterialApp(
      theme: getLightTheme(),
      home: CalendarPage(),
    )));
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text("Lunch"), findsOneWidget);
    expect(find.text("Rent"), findsNothing);
    expect(find.byType(CalendarAddBadge), findsNothing);

    await tester.tap(find.byKey(ValueKey(otherDay)));
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text("Rent"), findsOneWidget);
    expect(find.text("Lunch"), findsNothing);
    expect(find.byType(CalendarAddBadge), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(Container());
    await tester.pump(const Duration(seconds: 2));
    db.close();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('the More page offers the Calendar', (tester) async {
    await loadTestSettings();
    await tester.pumpWidget(cashcavalTestApp(Builder(builder: (context) {
      expect(isMorePageEntryAvailable(context, "morePageCalendar"), isTrue);
      return SizedBox();
    })));
    expect(morePageEntryPage("morePageCalendar"), isA<CalendarPage>());
  });
}

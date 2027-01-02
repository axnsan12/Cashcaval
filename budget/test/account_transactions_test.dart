import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/walletDetailsPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/categoryEntry.dart';
import 'package:budget/widgets/collapsibleBar.dart';
import 'package:budget/widgets/framework/scrollButtons.dart';
import 'package:budget/widgets/periodCyclePicker.dart';
import 'package:budget/widgets/selectedTransactionsAppBar.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionsAmountBox.dart';
import 'package:budget/widgets/transactionsDateRange.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:budget/widgets/viewAllTransactionsButton.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The transactions on an account's page: the categories above them under a bar, and the dates below them, which change
// the whole page. Data is invented.

DateTime noon(int daysFromToday) {
  DateTime now = DateTime.now();
  return DateTime(now.year, now.month, now.day + daysFromToday, 12);
}

TransactionsCompanion row(
  String name,
  int daysFromToday,
  double amount, {
  String category = "food",
  String wallet = "card",
}) =>
    TransactionsCompanion.insert(
      transactionPk: Value(name),
      name: name,
      amount: amount,
      note: "",
      categoryFk: category,
      walletFk: Value(wallet),
      income: Value(amount > 0),
      paid: const Value(true),
      dateCreated: Value(noon(daysFromToday)),
    );

const String longCategory = "Entertainment, streaming and concert tickets";

Set<String> shownRows(WidgetTester tester) => {
      for (Element e in find.byType(TransactionEntryBox).evaluate())
        if ((e.renderObject as RenderBox).size.height > 1) (e.widget as TransactionEntryBox).transactionKey,
    };

final Finder categoriesBar =
    find.ancestor(of: find.text("Categories"), matching: find.byType(CollapsibleBar));
final Finder pie = find.byType(WalletCategoryPieChart);

// The line below the list, with this text in it.
Finder totals(String text) => find.byWidgetPredicate(
    (w) => w is Text && (w.data ?? "").startsWith("Total cash flow") && w.data!.contains(text));

Finder accountTotal(String text) =>
    find.descendant(of: find.byType(TransactionsAmountBox), matching: find.textContaining(text));

// The amount of a row of the card with the numbers, such as Expense.
String? amountOf(WidgetTester tester, String label) {
  Finder texts = find.descendant(
    of: find.byWidgetPredicate((w) => w is AmountSpentEntryRow && w.label == label),
    matching: find.textContaining("RON"),
  );
  return texts.evaluate().isEmpty ? null : tester.widget<Text>(texts.first).data;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  // The period of the settings: twenty days to both sides of today.
  setUp(() async {
    await loadTestSettings({
      "selectedWalletPk": "card",
      "selectedPeriodCycleType": CycleType.dateRange.index,
      "customPeriodStartDate": noon(-20).toString(),
      "customPeriodEndDate": noon(20).toString(),
    });
    globalSelectedID.value = {};
    globalCollapsedFutureID.value = {};
    recentlyAddedTransactionInfo.value = RecentlyAddedTransactionInfo(null, false);
  });

  Future<void> openAccount(
    WidgetTester tester, {
    List<TransactionsCompanion>? rows,
    double width = 400,
    double height = 2600,
    double textScale = 1,
  }) async {
    phoneScreen(tester, width: width, height: height);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      await db.into(db.categories).insert(CategoriesCompanion.insert(
          categoryPk: const Value("fun"), name: longCategory, order: 1));
      await db.batch((b) => b.insertAll(
          db.transactions,
          rows ??
              [
                row("Later", 3, -7),
                for (int i = 0; i < 12; i++) row("Meal $i", -i, -10),
                row("Concert", -4, -50, category: "fun"),
                row("Salary", -5, 500),
                row("Old meal", -60, -30),
                row("Cash meal", -1, -5, wallet: "cash"),
              ]));
    });
    await pumpAndOpen(
      tester,
      (context) => pushRoute(context, WalletDetailsPage(wallet: testWallets.first)),
      textScale: textScale,
    );
    await settle(tester, rounds: 12);
  }

  WalletDetailsPageState page(WidgetTester tester) => tester.state(find.byType(WalletDetailsPage));

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    await settle(tester, rounds: 10);
  }

  Finder dates(String text) =>
      find.descendant(of: find.byType(TransactionsDateRange), matching: find.textContaining(text));
  final Finder cross = find.descendant(of: find.byType(TransactionsDateRange), matching: find.byTooltip("Clear"));

  Future<void> pickAllTime(WidgetTester tester) async {
    await tap(tester, find.descendant(of: find.byType(TransactionsDateRange), matching: find.textContaining("–")));
    expect(find.byType(DateRangePickerPopup), findsOneWidget);
    await tester.tap(find.descendant(of: find.byType(DateRangePickerPopup), matching: find.text("All Time")));
    await settle(tester, rounds: 12);
  }

  testWidgets("opens with the categories collapsed above the transactions of its period", (tester) async {
    await openAccount(tester);
    expect(pie, findsNothing);
    expect(find.byType(ViewAllTransactionsButton), findsNothing);
    expect(shownRows(tester), {for (int i = 0; i < 12; i++) "Meal $i", "Concert", "Salary"});
    expect(find.textContaining("×1 hidden"), findsOneWidget);
    // The collapsed future row counts.
    expect(totals("15 transactions"), findsOneWidget);
    expect(totals("Total cash flow: 323 RON"), findsOneWidget);
    expect(dates("–"), findsOneWidget);
    expect(cross, findsNothing);
    expect(tester.getTopLeft(find.text("Future Transactions")).dy,
        greaterThan(tester.getBottomLeft(categoriesBar).dy));
  });

  testWidgets("a category filters all rows below, and the collapsed bar names it", (tester) async {
    await openAccount(tester);
    await tap(tester, categoriesBar);
    expect(pie, findsOneWidget);
    await tap(tester, find.descendant(of: find.byType(CategoryEntry), matching: find.text("Food")));
    // More than the ten rows that Summary lists.
    expect(shownRows(tester), {for (int i = 0; i < 12; i++) "Meal $i"});
    expect(totals("13 transactions"), findsOneWidget);
    await tap(tester, categoriesBar);
    expect(find.descendant(of: categoriesBar, matching: find.text("Food")), findsOneWidget);
    expect(shownRows(tester), hasLength(12));
    // Opens with the category still chosen, and a second tap on it clears it.
    await tap(tester, categoriesBar);
    await tap(tester, find.descendant(of: find.byType(CategoryEntry), matching: find.text("Food")));
    expect(shownRows(tester), hasLength(14));
  });

  testWidgets("all time picked below the list changes the whole page, and a cross goes back", (tester) async {
    await openAccount(tester);
    String? expense = amountOf(tester, "Expense");
    expect(expense, "177 RON");
    Finder netTotal = find.byWidgetPredicate((w) => w is AmountSpentEntryRow && w.label == "Net Total");
    expect(tester.getSize(netTotal).height, greaterThan(20));

    await pickAllTime(tester);
    expect(shownRows(tester), contains("Old meal"));
    expect(totals("16 transactions"), findsOneWidget);
    expect(amountOf(tester, "Expense"), "207 RON");
    // It would repeat the account's total.
    expect(tester.getSize(netTotal).height, 0);
    expect(dates("All Time"), findsOneWidget);
    expect(find.descendant(of: find.byType(SelectedPeriodHeaderLabel), matching: find.text("All Time")),
        findsOneWidget);
    await tap(tester, categoriesBar);
    expect(find.descendant(of: find.byType(CategoryEntry), matching: find.textContaining("157")), findsOneWidget);
    await tap(tester, categoriesBar);

    await tap(tester, cross);
    expect(shownRows(tester), isNot(contains("Old meal")));
    expect(amountOf(tester, "Expense"), expense);
    expect(cross, findsNothing);
    expect(find.byType(SelectedPeriodHeaderLabel), findsOneWidget);
  });

  testWidgets("the cross beside the period at the top goes back too", (tester) async {
    await openAccount(tester);
    await pickAllTime(tester);
    await tap(tester, find.byIcon(Icons.close_rounded).first);
    expect(page(tester).hasSelectedPeriod, isFalse);
    expect(shownRows(tester), isNot(contains("Old meal")));
  });

  testWidgets("leaving the picker as it is keeps the period", (tester) async {
    await openAccount(tester);
    await tap(tester, find.byType(TransactionsDateRange));
    Navigator.of(tester.element(find.byType(DateRangePickerPopup))).pop();
    await settle(tester);
    expect(page(tester).hasSelectedPeriod, isFalse);
  });

  testWidgets("a picked range counts for the numbers and the list, and no longer once the page closes", (tester) async {
    await openAccount(tester);
    expect(accountTotal("293 RON"), findsOneWidget);
    page(tester).selectedDateTimeRange = DateTimeRange(start: noon(-70), end: noon(-50));
    page(tester).refreshState();
    await settle(tester, rounds: 12);
    expect(shownRows(tester), {"Old meal"});
    expect(amountOf(tester, "Expense"), "30 RON");
    // The account's total stays its balance, over all time.
    expect(accountTotal("293 RON"), findsOneWidget);
    expect(cross, findsOneWidget);
    Navigator.of(tester.element(find.byType(WalletDetailsPage))).pop();
    await settle(tester);
    await tester.tap(find.text("open"));
    await settle(tester, rounds: 12);
    expect(shownRows(tester), isNot(contains("Old meal")));
    expect(appStateSettings["selectedPeriodCycleType"], CycleType.dateRange.index);
  });

  testWidgets("rows can be selected, also the collapsed ones", (tester) async {
    await openAccount(tester);
    await tester.longPress(find.text("Concert"));
    await settle(tester);
    String listID = page(tester).listID;
    expect(globalSelectedID.value[listID], ["Concert"]);
    expect(find.descendant(of: find.byType(SelectedTransactionsAppBar), matching: find.textContaining("50 RON")),
        findsOneWidget);
    setSelectedTransactions(listID, List.of(globalTransactionsListedOnPageID[listID]!));
    await settle(tester);
    expect(globalSelectedID.value[listID], hasLength(15));
    expect(find.textContaining("×1 selected"), findsOneWidget);
  });

  testWidgets("a period without transactions keeps the dates to pick others", (tester) async {
    await openAccount(tester, rows: [row("Old meal", -60, -30)]);
    expect(shownRows(tester), isEmpty);
    await pickAllTime(tester);
    expect(shownRows(tester), {"Old meal"});
  });

  testWidgets("a period without an end has no end date", (tester) async {
    appStateSettings["customPeriodEndDate"] = null;
    await openAccount(tester);
    expect(dates("onwards"), findsOneWidget);
  });

  testWidgets("builds only the rows near the screen for all time", (tester) async {
    await openAccount(
      tester,
      height: 800,
      rows: [for (int i = 0; i < 2000; i++) row("Row $i", -(i ~/ 2), -10)],
    );
    page(tester).selectedAllTime = true;
    page(tester).refreshState();
    await settle(tester, rounds: 12);
    expect(globalTransactionsListedOnPageID[page(tester).listID], hasLength(1000));
    expect(find.byType(TransactionEntry, skipOffstage: false).evaluate().length, lessThan(60));
  });

  testWidgets("the arrows scroll to the last transaction of all time and back to the top", (tester) async {
    await openAccount(
      tester,
      height: 800,
      rows: [for (int i = 0; i < 2000; i++) row("Row $i", -(i ~/ 2), -10)],
    );
    page(tester).selectedAllTime = true;
    page(tester).refreshState();
    await settle(tester, rounds: 12);
    Finder arrow(int place) => find.descendant(of: find.byType(ScrollToEdgesButton), matching: find.byType(Icon)).at(place);
    Future<void> fly(int place) async {
      await tester.tap(arrow(place));
      for (int i = 0; i < 300; i++) await tester.pump(const Duration(milliseconds: 16));
      await settle(tester, rounds: 12);
    }

    ScrollPosition position = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
    for (int i = 0; i < 2; i++) {
      await tester.dragFrom(const Offset(200, 600), const Offset(0, -400));
      await settle(tester, rounds: 12);
    }
    expect(position.pixels, greaterThan(400));

    await fly(1);
    expect(position.extentAfter, lessThan(1));
    expect(shownRows(tester), contains("Row 1999"));
    expect(totals("2000 transactions").hitTestable(), findsOneWidget);

    await fly(0);
    expect(position.pixels, 0);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets("fits a narrow screen at text scale $scale", (tester) async {
      await openAccount(tester, width: 360, height: 4000, textScale: scale);
      await tap(tester, categoriesBar);
      await tap(tester, find.descendant(of: find.byType(CategoryEntry), matching: find.text(longCategory)));
      await tap(tester, categoriesBar);
      page(tester).selectedDateTimeRange =
          DateTimeRange(start: DateTime(2026, 9, 1), end: DateTime.now().add(const Duration(days: 300)));
      page(tester).refreshState();
      await settle(tester, rounds: 12);
      expect(tester.takeException(), isNull);

      Rect title = tester.getRect(find.text("Categories"));
      Rect name = tester.getRect(find.descendant(of: categoriesBar, matching: find.text(longCategory)));
      expect(name.left, greaterThanOrEqualTo(title.right));
      expect(name.right, lessThan(320));
      // The bar stays one line high.
      expect(tester.getSize(categoriesBar).height, lessThan(50));

      Rect range = tester.getRect(dates("–"));
      Rect close = tester.getRect(cross);
      expect(range.left, greaterThanOrEqualTo(0));
      expect(close.left, greaterThanOrEqualTo(range.right));
      expect(close.right, lessThanOrEqualTo(360));
      // The dates stay centred below the totals, with the cross right after them and on their line.
      Rect icon = tester.getRect(find.descendant(of: cross, matching: find.byType(Icon)));
      expect(range.center.dx, moreOrLessEquals(tester.getCenter(totals("1 transaction")).dx, epsilon: 1));
      expect(icon.left - range.right, inInclusiveRange(3, 6));
      expect(icon.center.dy, moreOrLessEquals(range.center.dy, epsilon: 1));
      // The row of the period at the top keeps its cross beside it.
      Rect period = tester.getRect(find.byType(SelectedPeriodHeaderLabel).last);
      Rect clear = tester.getRect(find.byIcon(Icons.close_rounded).first);
      expect(clear.left, greaterThan(period.right));
      expect(clear.right, lessThan(360));
    });
  }
}

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/repeatDay.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/repeatDayEntry.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The day of the month in the repeat settings of the add page. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() => loadTestSettings({
        "selectedWalletPk": "card",
        "canShowTransactionActionButtonTip": false,
        "notificationsUpcomingTransactions": false,
      }));

  Future<Transaction> seed(
    WidgetTester tester,
    FinanceDatabase db,
    DateTime date, {
    int? repeatDay,
    BudgetReoccurence reoccurrence = BudgetReoccurence.monthly,
    bool continued = false,
    DateTime? endDate,
  }) =>
      dbRun(tester, () async {
        await db.into(db.transactions).insert(
              TransactionsCompanion.insert(
                transactionPk: Value("rent"),
                name: "Rent",
                amount: -900,
                note: "",
                categoryFk: "food",
                walletFk: Value("card"),
                type: Value(TransactionSpecialType.repetitive),
                reoccurrence: Value(reoccurrence),
                periodLength: Value(1),
                repeatDay: Value(repeatDay),
                endDate: Value(endDate),
                paid: Value(continued),
                createdAnotherFutureTransaction: Value(continued),
                dateCreated: Value(date),
              ),
            );
        return db.getTransactionFromPk("rent");
      });

  Future<void> openNew(WidgetTester tester, FinanceDatabase db, DateTime date,
      {double textScale = 1}) async {
    TransactionCategory food =
        await dbRun(tester, () => db.getCategoryInstance("food"));
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        AddTransactionPage(
          selectedType: TransactionSpecialType.repetitive,
          selectedDate: date,
          selectedTitle: "Rent",
          selectedAmount: -900,
          selectedCategory: food,
          startInitialAddTransactionSequence: false,
          routesToPopAfterDelete: RoutesToPopAfterDelete.None,
        ),
      ),
      textScale: textScale,
    );
  }

  Future<void> openEdit(WidgetTester tester, Transaction transaction) => pumpAndOpen(
        tester,
        (context) => pushRoute(
          context,
          AddTransactionPage(
            transaction: transaction,
            routesToPopAfterDelete: RoutesToPopAfterDelete.One,
          ),
        ),
      );

  Future<void> tapAndSettle(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await settle(tester);
  }

  // Changes the date like the date picker does.
  Future<void> pickDate(WidgetTester tester, DateTime date) async {
    tester.widget<DateButton>(find.byType(DateButton).last).setSelectedDate(date);
    await settle(tester);
  }

  Future<Transaction> save(WidgetTester tester, FinanceDatabase db, String button) async {
    await tapAndSettle(tester, find.text(button).last);
    await settle(tester);
    expect(find.byType(AddTransactionPage), findsNothing);
    Transaction saved = await dbRun(
        tester, () => (db.select(db.transactions)..where((t) => t.name.equals("Rent"))).getSingle());
    await dismissSnackbars(tester);
    return saved;
  }

  testWidgets('choosing the last day moves the date to it and saves it', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await openNew(tester, db, DateTime(2027, 4, 15, 9));
    await tapAndSettle(tester, find.text("on day 15"));
    expect(find.text("Shorter months use their last day"), findsOneWidget);
    expect(find.text("Day 15"), findsOneWidget);
    await tapAndSettle(tester, find.text("Last Day of the Month"));
    expect(find.text("on the last day"), findsOneWidget);
    Transaction saved = await save(tester, db, "Add Transaction");
    expect((saved.dateCreated, saved.repeatDay), (DateTime(2027, 4, 30, 9), 31));
  });

  testWidgets('the earlier day can be chosen again', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await openNew(tester, db, DateTime(2027, 4, 15, 9));
    await tapAndSettle(tester, find.text("on day 15"));
    await tapAndSettle(tester, find.text("Last Day of the Month"));
    await tapAndSettle(tester, find.text("on the last day"));
    expect(find.text("Day 30"), findsOneWidget);
    await tapAndSettle(tester, find.text("Day 15"));
    expect(find.text("on day 15"), findsOneWidget);
    Transaction saved = await save(tester, db, "Add Transaction");
    expect((saved.dateCreated, saved.repeatDay), (DateTime(2027, 4, 15, 9), followsDate));
  });

  testWidgets('the 31st is the last day, and April 30 stays the 30th', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await openNew(tester, db, DateTime(2027, 4, 30, 9));
    expect(find.text("on day 30"), findsOneWidget);
    await pickDate(tester, DateTime(2027, 5, 31, 9));
    expect(find.text("on the last day"), findsOneWidget);
    // A new transaction follows its date until the user chooses the last day.
    await pickDate(tester, DateTime(2027, 5, 25, 9));
    expect(find.text("on day 25"), findsOneWidget);
    await pickDate(tester, DateTime(2027, 5, 31, 9));
    Transaction saved = await save(tester, db, "Add Transaction");
    expect((saved.dateCreated, saved.repeatDay), (DateTime(2027, 5, 31, 9), 31));
  });

  testWidgets('a new date moves the series to its day', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    Transaction rent = await seed(tester, db, DateTime(2027, 2, 28, 9), repeatDay: 31);
    await openEdit(tester, rent);
    expect(find.text("on the last day"), findsOneWidget);
    await pickDate(tester, DateTime(2027, 2, 26, 9));
    expect(find.text("on day 26"), findsOneWidget);
    // The last day is one tap away again.
    await tapAndSettle(tester, find.text("on day 26"));
    expect(find.text("Last Day of the Month"), findsOneWidget);
    await tapAndSettle(tester, find.text("Day 26"));
    Transaction saved = await save(tester, db, "Save Changes");
    expect((saved.dateCreated, saved.repeatDay), (DateTime(2027, 2, 26, 9), followsDate));
  });

  testWidgets('the last day of another month keeps the last day', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    Transaction rent = await seed(tester, db, DateTime(2027, 2, 28, 9), repeatDay: 31);
    await openEdit(tester, rent);
    await pickDate(tester, DateTime(2027, 4, 30, 9));
    expect(find.text("on the last day"), findsOneWidget);
    // Any other day drops it, also when the date comes back later.
    await pickDate(tester, DateTime(2027, 4, 15, 9));
    expect(find.text("on day 15"), findsOneWidget);
    await pickDate(tester, DateTime(2027, 4, 30, 9));
    expect(find.text("on day 30"), findsOneWidget);
  });

  testWidgets('a series on the 30th shows it in February and can move to the 28th', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    Transaction rent = await seed(tester, db, DateTime(2027, 2, 28, 9), repeatDay: 30);
    await openEdit(tester, rent);
    await tapAndSettle(tester, find.text("on day 30"));
    await tapAndSettle(tester, find.text("Day 28"));
    expect(find.text("on day 28"), findsOneWidget);
    Transaction saved = await save(tester, db, "Save Changes");
    expect((saved.dateCreated, saved.repeatDay), (DateTime(2027, 2, 28, 9), followsDate));
  });

  testWidgets('a daily, weekly or yearly repeat has no day of the month', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    Transaction rent = await seed(tester, db, DateTime(2027, 5, 31, 9),
        reoccurrence: BudgetReoccurence.weekly);
    await openEdit(tester, rent);
    expect(find.textContaining("on the last day"), findsNothing);
    expect(find.textContaining("on day"), findsNothing);
    Transaction saved = await save(tester, db, "Save Changes");
    expect(saved.repeatDay, isNull);
  });

  testWidgets('a yearly repeat at the end of February has one', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    Transaction rent = await seed(tester, db, DateTime(2027, 2, 28, 9),
        reoccurrence: BudgetReoccurence.yearly);
    await openEdit(tester, rent);
    await tapAndSettle(tester, find.text("on day 28"));
    await tapAndSettle(tester, find.text("Last Day of the Month"));
    Transaction saved = await save(tester, db, "Save Changes");
    expect((saved.dateCreated, saved.repeatDay), (DateTime(2027, 2, 28, 9), 31));
  });

  // Goes back the way the system's back button does, and expects the page to ask first or to close.
  Future<void> expectLeaving(WidgetTester tester, {required bool asks}) async {
    await tester.runAsync(() => tester.binding.handlePopRoute());
    await settle(tester);
    expect(find.text("Discard Changes?"), asks ? findsOneWidget : findsNothing);
    expect(find.byType(AddTransactionPage), asks ? findsOneWidget : findsNothing);
  }

  // The last two cases are transactions that a version without the column saved.
  for (final (DateTime date, int? repeatDay) in [
    (DateTime(2027, 3, 15, 9), followsDate),
    (DateTime(2027, 2, 28, 9), 31),
    (DateTime(2027, 2, 28, 9), 30),
    (DateTime(2027, 2, 26, 9), 31),
    (DateTime(2027, 3, 15, 9), null),
    (DateTime(2027, 3, 31, 9), null),
  ]) {
    testWidgets('leaving without a change does not ask: $date on day $repeatDay', (tester) async {
      phoneScreen(tester);
      FinanceDatabase db = await openTestDatabase(tester);
      await openEdit(tester, await seed(tester, db, date, repeatDay: repeatDay));
      await expectLeaving(tester, asks: false);
    });
  }

  testWidgets('leaving after changing only the day asks', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await openEdit(tester, await seed(tester, db, DateTime(2027, 2, 28, 9), repeatDay: 31));
    await tapAndSettle(tester, find.text("on the last day"));
    await tapAndSettle(tester, find.text("Day 28"));
    await expectLeaving(tester, asks: true);
  });

  testWidgets('an occurrence that already created the next one hides the day', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    Transaction rent =
        await seed(tester, db, DateTime(2027, 3, 3, 9), repeatDay: 31, continued: true);
    await openEdit(tester, rent);
    expect(find.byType(RepeatDayEntry), findsNothing);
    Transaction saved = await save(tester, db, "Save Changes");
    expect(saved.dateCreated, DateTime(2027, 3, 3, 9));
  });

  testWidgets('the number of repeats counts the last days', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    // February 28, March 31 and April 30. On day 28 it would be 4: April 28 and May 28 count too.
    Transaction rent = await seed(tester, db, DateTime(2027, 2, 28, 9),
        repeatDay: 31, endDate: DateTime(2027, 5, 30));
    await openEdit(tester, rent);
    expect(find.text("×3"), findsOneWidget);
    await tapAndSettle(tester, find.text("on the last day"));
    await tapAndSettle(tester, find.text("Day 28"));
    expect(find.text("×4"), findsOneWidget);
  });

  for (double width in [360, 392, 412]) {
    testWidgets('a short day keeps a margin at the edges of a $width dp screen', (tester) async {
      phoneScreen(tester, width: width);
      FinanceDatabase db = await openTestDatabase(tester);
      await openNew(tester, db, DateTime(2027, 3, 3, 9));
      for (String words in ["Repeat every", "month", "on day 3"]) {
        Rect rect = tester.getRect(find.text(words));
        expect(rect.left, greaterThanOrEqualTo(20), reason: words);
        expect(rect.right, lessThanOrEqualTo(width - 20), reason: words);
      }
    });
  }

  for (double textScale in [1.0, 1.5]) {
    testWidgets('the day fits a 360 dp screen at text scale $textScale', (tester) async {
      phoneScreen(tester, width: 360, height: 2400);
      FinanceDatabase db = await openTestDatabase(tester);
      await openNew(tester, db, DateTime(2027, 4, 30, 9), textScale: textScale);
      await tapAndSettle(tester, find.text("on day 30"));
      Rect option = tester.getRect(find.text("Last Day of the Month"));
      expect(option.left, greaterThanOrEqualTo(0));
      expect(option.right, lessThanOrEqualTo(360));
      expect(option.top, greaterThan(tester.getRect(find.text("Day 30")).bottom));
      await tapAndSettle(tester, find.text("Last Day of the Month"));

      Rect every = tester.getRect(find.text("Repeat every"));
      Rect month = tester.getRect(find.text("month"));
      Rect day = tester.getRect(find.text("on the last day"));
      Rect until = tester.getRect(find.text("Until Forever"));
      expect(day.left, greaterThanOrEqualTo(0));
      expect(day.right, lessThanOrEqualTo(360));
      expect(day.overlaps(every), isFalse);
      expect(day.overlaps(month), isFalse);
      expect(until.top, greaterThanOrEqualTo(day.bottom));
      // The words stay on one line.
      expect(day.height, lessThan(every.height * 1.5));
      expect(tester.takeException(), isNull);
    });
  }
}

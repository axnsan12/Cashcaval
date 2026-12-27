import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/unusualDate.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// Days that stand out on a new transaction: far in the past, or in the future. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });
  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  group('unusualDate', () {
    void check(DateTime now, Map<DateTime, UnusualDate?> days) {
      for (MapEntry<DateTime, UnusualDate?> day in days.entries) {
        expect(unusualDate(day.key, now: now), day.value, reason: "${day.key}");
      }
    }

    test('counts one month back and no day ahead', () {
      check(DateTime(2026, 12, 24, 10), {
        DateTime(2020, 12, 28, 18): UnusualDate.past,
        DateTime(2026, 11, 23, 23, 59): UnusualDate.past,
        DateTime(2026, 11, 24): null,
        DateTime(2026, 12, 24, 23, 59): null,
        DateTime(2026, 12, 25): UnusualDate.future,
      });
    });

    test('takes the last day of a month that is too short', () {
      check(DateTime(2026, 3, 31), {
        DateTime(2026, 2, 27): UnusualDate.past,
        DateTime(2026, 2, 28): null,
      });
      check(DateTime(2026, 1, 15), {
        DateTime(2025, 12, 14): UnusualDate.past,
        DateTime(2025, 12, 15): null,
      });
    });
  });

  // Opens the add page on `date` with everything else filled in.
  Future<FinanceDatabase> openAdd(WidgetTester tester, DateTime date,
      {bool fromLink = false, TransactionSpecialType? type}) async {
    FinanceDatabase db = await openTestDatabase(tester);
    TransactionCategory food =
        await dbRun(tester, () => db.getCategoryInstance("food"));
    phoneScreen(tester, height: 2600);
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        AddTransactionPage(
          selectedAmount: 12.5,
          selectedTitle: "Lunch",
          selectedCategory: food,
          selectedDate: date,
          selectedType: type,
          dateFromLink: fromLink,
          startInitialAddTransactionSequence: false,
          routesToPopAfterDelete: RoutesToPopAfterDelete.None,
        ),
      ),
    );
    return db;
  }

  bool marked(WidgetTester tester) {
    Finder calendar = find.descendant(
        of: find.byType(DateButton), matching: find.byType(ButtonIcon));
    return tester.widget<ButtonIcon>(calendar.first).color ==
        getColor(tester.element(calendar.first), "warningOrange");
  }

  Future<void> save(WidgetTester tester) async {
    // The page's title says the same.
    await tester.tap(find.text("Add Transaction").last);
    await settle(tester);
  }

  Future<List<Transaction>> rows(WidgetTester tester, FinanceDatabase db) =>
      dbRun(tester, () => db.select(db.transactions).get());

  late DateTime now, tomorrow;
  setUp(() {
    now = DateTime.now();
    tomorrow = DateTime(now.year, now.month, now.day + 1, 12);
  });

  testWidgets('the calendar of a day that stands out is orange', (tester) async {
    await openAdd(tester, DateTime(2020, 12, 28, 18));
    expect(marked(tester), isTrue);
    tester.widget<DateButton>(find.byType(DateButton)).setSelectedDate(now);
    await settle(tester);
    expect(marked(tester), isFalse);
    tester.widget<DateButton>(find.byType(DateButton)).setSelectedDate(tomorrow);
    await settle(tester);
    expect(marked(tester), isTrue);
  });

  testWidgets('an upcoming transaction has its day in the future', (tester) async {
    await openAdd(tester, tomorrow, type: TransactionSpecialType.upcoming);
    expect(marked(tester), isFalse);
  });

  testWidgets('a day the user chose is saved without a question, and a message names it',
      (tester) async {
    FinanceDatabase db = await openAdd(tester, DateTime(2020, 12, 28, 18));
    await save(tester);
    expect(find.text("Check the Date"), findsNothing);
    expect(await rows(tester, db), hasLength(1));
    expect(find.text("Added on Dec 28, 2020"), findsOneWidget);
    await dismissSnackbars(tester);
  });

  testWidgets('a transaction of today is added without a message', (tester) async {
    FinanceDatabase db = await openAdd(tester, now);
    await save(tester);
    expect(await rows(tester, db), hasLength(1));
    expect(find.textContaining("Added"), findsNothing);
  });

  testWidgets('a day from an app link asks before the save', (tester) async {
    FinanceDatabase db =
        await openAdd(tester, DateTime(2020, 12, 28, 18), fromLink: true);
    await save(tester);
    expect(find.text("Check the Date"), findsOneWidget);
    expect(await rows(tester, db), isEmpty);
    await tester.tap(find.text("Save"));
    await settle(tester);
    expect((await rows(tester, db)).single.dateCreated, DateTime(2020, 12, 28, 18));
    await dismissSnackbars(tester);
  });
}

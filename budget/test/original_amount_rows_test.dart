import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/textWidgets.dart' show TextFont;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/widget_harness.dart';

// Bank rows whose amount in the account's currency isn't known yet
// (docs/features/external-accounts.md §5.6): they show the amount that their source stated. Data is
// invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  ParsedRow euros(DateTime day, double amount, String name) =>
      MatchingFixture.row(day, null, name, originalAmount: amount, originalCurrency: "EUR");

  // Opens the fixture with one payment in euros, two days ago, and one in lei, yesterday.
  Future<(MatchingFixture, String, String)> open(WidgetTester tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    appStateSettings["cachedCurrencyExchange"] = {"eur": 1.0, "ron": 5.0};
    return dbWork(tester, () async {
      await f.notify([
        euros(daysAgo(2), -12, "BOOKNOOK LISBOA"),
        MatchingFixture.row(daysAgo(1), -30, "PAYPOINT"),
      ]);
      await f.run();
      return (
        f,
        (await f.external("BOOKNOOK")).externalTransactionPk,
        (await f.external("PAYPOINT")).externalTransactionPk,
      );
    });
  }

  String textOf(WidgetTester tester, String key) =>
      tester.widget<TextFont>(find.byKey(ValueKey(key))).text;
  Finder inBar(String text) => find.descendant(
      of: find.byKey(const ValueKey("review-selection-bar")), matching: find.text(text));

  for (double scale in [1.0, 1.5]) {
    testWidgets("Unmatched and its selection show the original amount at text scale $scale",
        (tester) async {
      await loadAppFonts();
      (MatchingFixture, String, String) o = await open(tester);
      var (f, eur, ron) = o;
      await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk),
          textScale: scale, size: const Size(360, 1600));
      expect(textOf(tester, "review-row-amount-" + eur), "−12.00 EUR");
      expect(textOf(tester, "review-row-amount-" + ron), contains("−30.00"));
      expect(tester.takeException(), isNull);

      await tester.longPress(find.byKey(ValueKey("review-unmatched-" + eur)));
      await settleLong(tester);
      expect(inBar("−12.00 EUR"), findsOneWidget);
      // Two currencies add up in the primary one: 12 euros are 60 lei.
      await tapKey(tester, "review-unmatched-" + ron);
      expect(find.descendant(
          of: find.byKey(const ValueKey("review-selection-bar")),
          matching: find.textContaining("90")), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets("the list of an account adds a selection up the same way", (tester) async {
    var (f, _, _) = await open(tester);
    await pumpAndPush(tester, ExternalTransactionsPage(account: f.account));
    await tester.longPress(find.text("−12.00 EUR"));
    await settleLong(tester);
    expect(inBar("−12.00 EUR"), findsOneWidget);
  });

  // Opens the actions of a row.
  Future<void> openActions(WidgetTester tester, MatchingFixture f, String pk) async {
    ExternalTransaction x = await dbWork(
        tester, () async => (await f.db.externalAccountsDao.getTransaction(pk))!);
    await pumpAndRun(tester, (context) => openReviewRowActions(context, x, f.account));
  }

  testWidgets("the row's sheet names its original amount", (tester) async {
    var (f, eur, _) = await open(tester);
    await openActions(tester, f, eur);
    expect(find.textContaining("−12.00 EUR"), findsOneWidget);
  });

  testWidgets("Link to Existing says that it sorts such a row's list by date", (tester) async {
    var (f, eur, _) = await open(tester);
    await dbWork(tester, () async {
      await f.cashcaval("near", "Bookshop", -900, daysAgo(2));
      await f.cashcaval("far", "Coffee", -1, daysAgo(12));
    });
    await openActions(tester, f, eur);
    expect(find.text("Card, within 30 days, nearest date first"), findsOneWidget);
    await tapKey(tester, "review-action-link");
    expect(find.textContaining("Card, within 30 days, nearest date first"), findsOneWidget);
    expect(tester.getTopLeft(find.byKey(const ValueKey("review-entry-t:near"))).dy,
        lessThan(tester.getTopLeft(find.byKey(const ValueKey("review-entry-t:far"))).dy));
  });

  testWidgets("Link to Existing says that it sorts the list of other rows by amount", (tester) async {
    var (f, _, ron) = await open(tester);
    await openActions(tester, f, ron);
    expect(find.text("Card, within 30 days, closest amount first"), findsOneWidget);
  });
  test("a group with an unknown amount is no conflict", () async {
    MatchingFixture f = MatchingFixture();
    await f.setUp(matchFrom: daysAgo(60));
    addTearDown(f.tearDown);
    await f.cashcaval("order", "Bookshop", -90, daysAgo(1));
    await f.notify([
      euros(daysAgo(2), -12, "BOOKNOOK LISBOA"),
      MatchingFixture.row(daysAgo(1), -30, "PAYPOINT"),
    ]);
    List<String> pks = [
      (await f.external("BOOKNOOK")).externalTransactionPk,
      (await f.external("PAYPOINT")).externalTransactionPk,
    ];
    await linkGroup(f.db, pks, const CashcavalEntryRef(transactionPk: "order"));
    expect((await loadReviewQueue(f.db, f.account)).conflicts, isEmpty);
  });

  test("Merge with compares original amounts when an amount is missing", () async {
    MatchingFixture f = MatchingFixture();
    await f.setUp(matchFrom: daysAgo(60));
    addTearDown(f.tearDown);
    await f.notify([
      euros(daysAgo(2), -12, "BOOKNOOK LISBOA"),
      MatchingFixture.row(daysAgo(2), -1, "PAYPOINT"),
      MatchingFixture.row(daysAgo(1), -61, "GROCER", originalAmount: -12.5, originalCurrency: "EUR"),
    ]);
    ExternalTransaction x = await f.external("BOOKNOOK");
    expect(amountGap(await f.external("GROCER"), x), closeTo(0.5, 1e-9));
    expect(amountGap(await f.external("PAYPOINT"), x), isNull);
    expect(amountGap(await f.external("PAYPOINT"), await f.external("GROCER")), closeTo(60, 1e-9));
  });
}

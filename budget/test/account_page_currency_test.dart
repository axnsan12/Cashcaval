import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/walletDetailsPage.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/settingsTables.dart' show dayOf;
import 'package:budget/widgets/categoryEntry.dart';
import 'package:budget/widgets/periodCyclePicker.dart';
import 'package:budget/widgets/selectedTransactionsAppBar.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionsAmountBox.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// The page of an account counts in the account's own currency, whatever account is selected. A euro costs 5 lei
// today and cost 5.50 lei ten days ago.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    currenciesJSON = jsonDecode(File("assets/static/generated/currencies.json").readAsStringSync());
  });
  tearDownAll(() => currenciesJSON = {});

  Future<void> openAccount(
    WidgetTester tester,
    String? walletPk, {
    String selected = "card",
    double textScale = 1,
    Size size = const Size(400, 2600),
    int? decimals,
    Map<String, double> rates = const {"eur": 0.9, "ron": 4.5},
  }) async {
    MatchingFixture f = await openReviewFixture(tester);
    appStateSettings.addAll({
      "selectedWalletPk": selected,
      "customNumberFormat": true,
      "cachedCurrencyExchange": rates,
      "selectedPeriodCycleType": CycleType.pastDays.index,
      "customPeriodPastDays": 60,
    });
    await dbWork(tester, () async {
      await f.db.update(f.db.categories).write(const CategoriesCompanion(iconName: Value("image.png")));
      await storeSnapshot(f.db, dayOf(daysAgo(100)), {"eur": 0.9, "ron": 4.5}, {"eur", "ron"});
      await storeSnapshot(f.db, dayOf(daysAgo(10)), {"eur": 0.9, "ron": 4.95}, {"eur", "ron"});
      await f.cashcaval("before", "Before", 40, daysAgo(90), wallet: "euro");
      await f.cashcaval("salary", "Salary", 100, daysAgo(40), wallet: "euro");
      await f.cashcaval("dinner", "Dinner", -20, daysAgo(10), wallet: "euro");
      await f.cashcaval("lunch", "Lunch", -10, daysAgo(10), wallet: "euro");
      await f.cashcaval("taxi", "Taxi", -12.5, daysAgo(10), wallet: "euro", category: "transport");
      await f.cashcaval("correction", "Correction", 2.5, daysAgo(5), wallet: "euro", category: "0");
      await f.cashcaval("lent", "Lent to Ana", -20, daysAgo(5),
          wallet: "euro", category: "fees", type: TransactionSpecialType.credit);
      await f.cashcaval("overdue", "Phone", -7.5, daysAgo(2),
          wallet: "euro", type: TransactionSpecialType.upcoming, paid: false);
      await f.cashcaval("groceries", "Groceries", -33, daysAgo(10));
    });
    TransactionWallet? wallet = reviewWallets.indexedByPk[walletPk];
    await pumpAndPush(
      tester,
      WalletDetailsPage(
          wallet: decimals == null ? wallet : wallet?.copyWith(decimals: decimals)),
      textScale: textScale,
      size: size,
    );
    if (wallet != null) {
      await settleIo(tester, until: appears(find.text("Categories")));
      await tester.tap(find.text("Categories"));
    }
    await settleIo(tester, until: appears(find.byType(CategoryEntry)));
    await tester.pump(const Duration(seconds: 3));
  }

  // The amount of a row of the card below the total.
  Finder amountOf(String label, String amount) => find.descendant(
      of: find.byWidgetPredicate((w) => w is AmountSpentEntryRow && w.label == label),
      matching: find.text(amount));

  Finder inTotal(String text) =>
      find.descendant(of: find.byType(TransactionsAmountBox), matching: find.text(text));

  testWidgets("every amount is in the account's currency, and adds up", (tester) async {
    await openAccount(tester, "euro");
    expect(inTotal("€80 EUR"), findsOneWidget);
    expect(inTotal("lei400"), findsOneWidget);
    expect(amountOf("Net Total", "€40"), findsOneWidget);
    expect(amountOf("Income", "€100"), findsOneWidget);
    expect(amountOf("Expense", "€42.50"), findsOneWidget);
    expect(amountOf("Balance Correction", "€2.50"), findsOneWidget);
    expect(amountOf("Lent", "€20"), findsOneWidget);
    expect(find.descendant(of: find.byType(AmountSpentEntryRow), matching: find.textContaining("7.50")),
        findsOneWidget);
    expect(find.descendant(of: find.byType(CategoryEntry), matching: find.text("€30")), findsOneWidget);
    expect(find.descendant(of: find.byType(CategoryEntry), matching: find.text("€12.50")), findsOneWidget);
    // The line under the total is the only amount in the main currency.
    expect(find.textContaining("lei", findRichText: true), findsOneWidget);

    // The rows of a category, and the bar of the selected ones.
    await tester.tap(find.descendant(of: find.byType(CategoryEntry), matching: find.text("Food")));
    await settleIo(tester, until: appears(find.byType(TransactionEntry)));
    expect(find.text("-€30"), findsOneWidget);
    await tester.longPress(find.text("Dinner"));
    await settle(tester);
    await tester.tap(find.text("Lunch"));
    await settle(tester);
    expect(
        find.descendant(of: find.byType(SelectedTransactionsAppBar), matching: find.text("-€30")),
        findsOneWidget);
    expect(find.textContaining("lei", findRichText: true), findsOneWidget);
  });

  testWidgets("another selected account changes only the line under the total", (tester) async {
    await openAccount(tester, "card", selected: "euro");
    expect(inTotal("-lei33 RON"), findsOneWidget);
    expect(inTotal("-€6.60"), findsOneWidget);
    expect(amountOf("Expense", "lei33"), findsOneWidget);
    expect(find.textContaining("€", findRichText: true), findsOneWidget);
  });

  testWidgets("an account in the main currency has no second line", (tester) async {
    await openAccount(tester, "card");
    expect(inTotal("-lei33 RON"), findsOneWidget);
    expect(inTotal("-lei33"), findsNothing);
    expect(find.textContaining("€", findRichText: true), findsNothing);
  });

  testWidgets("the total has no second line while a rate is unknown", (tester) async {
    await openAccount(tester, "euro", rates: const {"ron": 4.5});
    expect(inTotal("€80 EUR"), findsOneWidget);
    expect(find.textContaining("lei", findRichText: true), findsNothing);
  });

  testWidgets("amounts have the decimals of the account", (tester) async {
    await openAccount(tester, "euro", decimals: 0);
    // 42.50 without decimals.
    expect(amountOf("Expense", "€43"), findsOneWidget);
    expect(inTotal("lei400"), findsOneWidget);
  });

  testWidgets("the Summary keeps the main currency and the rates of the days", (tester) async {
    await openAccount(tester, null);
    // Salary 100 at 5, and 42.50 of spending at 5.50 beside 33 lei.
    expect(amountOf("Income", "lei500"), findsOneWidget);
    expect(amountOf("Expense", "lei266.75"), findsOneWidget);
    expect(find.textContaining("€", findRichText: true), findsNothing);
  });

  for (double textScale in [1.0, 1.5]) {
    testWidgets("the converted line fits below the total at text scale $textScale", (tester) async {
      await loadAppFonts();
      await openAccount(tester, "euro", textScale: textScale, size: const Size(360, 2600));
      expect(tester.takeException(), isNull);
      Rect total = tester.getRect(inTotal("€80 EUR"));
      Rect converted = tester.getRect(inTotal("lei400"));
      expect(converted.top, greaterThanOrEqualTo(total.bottom));
      expect(converted.height, lessThan(total.height));
      expect(converted.center.dx, moreOrLessEquals(total.center.dx, epsilon: 1));
    });
  }
}

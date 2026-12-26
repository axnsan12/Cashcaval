import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/compositeCurrency.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/widgets/totalConversionSheet.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryAmount.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// The rates of the worked examples in docs/features/transaction-currency.md §6, in units per US dollar: 1 EUR is
// 4.9600 RON on Nov 11 and 4.9700 on Nov 12, and 1 USD is 4.5000 RON.
final DatedRates rates = DatedRates.fromRows(
  snapshotRows: [
    for ((String, double) day in [("2026-11-11", 4.96), ("2026-11-12", 4.97)]) ...[
      ("ron", day.$1, 4.5),
      ("eur", day.$1, 4.5 / day.$2),
    ],
  ],
  customRows: const [],
  todaysRates: const {"ron": 4.5, "eur": 4.5 / 4.97, "usd": 1.0},
);

TransactionWallet wallet(String pk, String currency, {int decimals = 2}) => TransactionWallet(
      walletPk: pk,
      name: pk,
      dateCreated: DateTime(2026),
      order: 0,
      currency: currency,
      decimals: decimals,
      archived: false,
    );

final List<TransactionWallet> wallets = [wallet("0", "ron"), wallet("1", "eur"), wallet("2", "usd")];
final AllWallets allWallets =
    AllWallets(list: wallets, indexedByPk: {for (TransactionWallet w in wallets) w.walletPk: w});

final DateTime nov12 = DateTime(2026, 11, 12, 19, 5);

Transaction plain({String pk = "t", String walletFk = "0", double amount = -10, DateTime? date}) =>
    Transaction(
      transactionPk: pk,
      name: "Dinner",
      amount: amount,
      note: "",
      categoryFk: "0",
      walletFk: walletFk,
      dateCreated: date ?? nov12,
      dateTimeModified: DateTime(2026, 11, 12),
      income: amount > 0,
      paid: true,
      skipPaid: false,
    );

double dayRate(DateTime date, {String currency = "eur"}) =>
    accountRateOn(date, currency: currency, accountCurrency: "ron", rates: rates)!;

// The dinner of example 1.
TransactionCurrency dinner({double amount = -12}) => TransactionCurrency.atRate(
      originalAmount: amount,
      originalCurrency: "EUR",
      rate: dayRate(nov12),
    );

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });
  setUp(() => loadTestSettings({
        "selectedWalletPk": "0",
        "exchangeRatesByDate": true,
        "cachedCurrencyExchange": {"eur": 4.5 / 4.97, "ron": 4.5, "usd": 1.0},
      }));

  test("amounts round half away from zero", () {
    expect([roundAmount(1.005, 2), roundAmount(-1.005, 2)], [1.01, -1.01]);
    expect([roundAmount(59.64, 2), roundAmount(2.4, 0), roundAmount(-2.5, 0)], [59.64, 2, -3]);
    expect(roundAmount(0.123456785, 8), 0.12345679);
  });

  test("the sources that are estimates", () {
    expect({for (AccountAmountSource s in AccountAmountSource.values) s.name: isEstimateSource(s)},
        {"dayRate": true, "userRate": true, "userAmount": false, "bankPending": true, "bankBooked": false});
    expect(isEstimateSource(null), isFalse);
  });

  group("the edits of example 1", () {
    void check(TransactionCurrency c, double original, double account, double rate,
        AccountAmountSource source) {
      expect([c.originalAmount, c.accountAmount, c.source], [original, account, source]);
      expect(c.rate, closeTo(rate, 0.00005));
    }

    test("the rate of the day", () {
      check(dinner(), -12, -59.64, 4.97, AccountAmountSource.dayRate);
      expect(dinner().fixedRate, closeTo(12 / 59.64, 1e-9));
      expect(dinner().originalCurrency, "eur");
    });

    test("another date moves an amount at the rate of its day, and no other", () {
      double nov11 = dayRate(DateTime(2026, 11, 11));
      check(dinner().onDayWithRate(nov11), -12, -59.52, 4.96, AccountAmountSource.dayRate);
      for (TransactionCurrency c in [
        dinner().withTypedRate(5.1),
        dinner().withAccountAmount(61.18),
        dinner().withAccountAmount(60.95, source: AccountAmountSource.bankPending),
      ]) {
        expect(c.onDayWithRate(nov11), c);
      }
    });

    test("another original amount moves an estimate at its rate, and leaves a final amount", () {
      check(dinner().withOriginalAmount(-15), -15, -74.55, 4.97, AccountAmountSource.dayRate);
      TransactionCurrency typed = dinner().withTypedRate(5.1);
      check(typed, -12, -61.2, 5.1, AccountAmountSource.userRate);
      check(typed.withOriginalAmount(-15), -15, -76.5, 5.1, AccountAmountSource.userRate);
      check(dinner().withAccountAmount(61.18).withOriginalAmount(-15), -15, -61.18, 4.0787,
          AccountAmountSource.userAmount);
    });

    test("the amount charged gives the rate, with the sign of the payment", () {
      check(dinner().withAccountAmount(61.18), -12, -61.18, 5.0983, AccountAmountSource.userAmount);
      check(dinner(amount: 12).withAccountAmount(-60.31), 12, 60.31, 5.0258,
          AccountAmountSource.userAmount);
    });

    test("another currency starts at its day's rate, unless the amount is final", () {
      double dollars = dayRate(nov12, currency: "usd");
      check(dinner().withCurrency("USD", dollars), -12, -54, 4.5, AccountAmountSource.dayRate);
      TransactionCurrency charged = dinner().withAccountAmount(61.18).withCurrency("usd", dollars);
      check(charged, -12, -61.18, 5.0983, AccountAmountSource.userAmount);
      expect(charged.originalCurrency, "usd");
    });

    test("an expense that becomes income changes both signs and nothing else", () {
      TransactionCurrency c = dinner().withTypedRate(5.1).negated;
      check(c, 12, 61.2, 5.1, AccountAmountSource.userRate);
      expect(c.negated, dinner().withTypedRate(5.1));
    });

    test("an amount of zero has no rate to store", () {
      expect(dinner(amount: 0).fixedRate, closeTo(1 / 4.97, 1e-9));
      expect(dinner().withAccountAmount(0).fixedRate, isNull);
      expect(dinner(amount: 0).withOriginalAmount(-12).accountAmount, -59.64);
    });
  });

  group("the rate of a day", () {
    test("is null without a rate, never 1", () {
      expect(accountRateOn(nov12, currency: "xks", accountCurrency: "ron", rates: rates), isNull);
      expect(accountRateOn(nov12, currency: "eur", accountCurrency: "xks", rates: rates), isNull);
      expect(accountRateOn(nov12, currency: "eur", accountCurrency: "ron", rates: DatedRates.empty()),
          isNull);
    });

    test("takes a custom rate in force", () {
      DatedRates custom = DatedRates.fromRows(
        snapshotRows: const [("ron", "2026-11-12", 4.5)],
        customRows: const [("xks", "2026-11-01", 2.0)],
      );
      expect(accountRateOn(nov12, currency: "xks", accountCurrency: "ron", rates: custom), 2.25);
    });
  });

  group("a transaction", () {
    test("holds the two amounts and the rate that follows from them", () {
      Transaction t = withTransactionCurrency(plain(), dinner().withAccountAmount(61.18));
      expect([t.amount, t.originalAmount, t.originalCurrency, t.amountSource, t.income],
          [-61.18, -12, "eur", AccountAmountSource.userAmount, false]);
      expect([t.exchangeRateCurrency, t.exchangeRateOrigin], ["eur", FixedRateOrigin.user]);
      expect(t.exchangeRate, closeTo(12 / 61.18, 1e-12));
      expect(currencyOfTransaction(t)!.accountAmount, -61.18);
      expect(hasEstimatedAmount(t), isFalse);
      expect(hasEstimatedAmount(withTransactionCurrency(plain(), dinner())), isTrue);
    });

    test("goes back to its account's currency without a rate", () {
      Transaction t = withoutTransactionCurrency(withTransactionCurrency(plain(), dinner()), amount: -12);
      expect(t, plain(amount: -12));
      // The rate that the user fixed on an ordinary transaction isn't this file's.
      Transaction fixed = plain(walletFk: "1").copyWith(
          exchangeRate: const Value(5.0),
          exchangeRateCurrency: const Value("ron"),
          exchangeRateOrigin: const Value(FixedRateOrigin.user));
      expect(withoutTransactionCurrency(fixed), fixed);
    });

    test("moves to an account in another currency by the rules of §5.1", () {
      Transaction t = withTransactionCurrency(plain(), dinner().withAccountAmount(61.18));
      Transaction inEuros =
          movedToAccountCurrency(t, accountCurrency: "eur", decimals: 2, rates: rates)!;
      expect([inEuros.amount, inEuros.originalAmount, inEuros.exchangeRate], [-12, null, null]);
      Transaction inDollars =
          movedToAccountCurrency(t, accountCurrency: "usd", decimals: 2, rates: rates)!;
      expect([inDollars.amount, inDollars.originalAmount, inDollars.amountSource],
          [-13.25, -12, AccountAmountSource.dayRate]);
      expect(movedToAccountCurrency(t, accountCurrency: "xks", decimals: 2, rates: rates), isNull);
      expect(movedToAccountCurrency(plain(), accountCurrency: "usd", decimals: 2, rates: rates), plain());
    });

    test("shows what was paid, from a statement's rate too", () {
      expect(shownOriginalAmount(withTransactionCurrency(plain(), dinner()), accountCurrency: "ron"),
          (amount: -12.0, currency: "eur"));
      Transaction boat = plain(amount: -101.8).copyWith(
          exchangeRate: const Value(20 / 101.8),
          exchangeRateCurrency: const Value("eur"),
          exchangeRateOrigin: const Value(FixedRateOrigin.statement));
      expect(shownOriginalAmount(boat, accountCurrency: "ron"), (amount: -20.0, currency: "eur"));
      expect(shownOriginalAmount(plain(), accountCurrency: "ron"), isNull);
      expect(
          shownOriginalAmount(boat.copyWith(exchangeRateOrigin: const Value(FixedRateOrigin.user)),
              accountCurrency: "ron"),
          isNull);
    });
  });

  group("totals", () {
    double inCurrency(Transaction t, String to, {Map<String, dynamic>? settings}) =>
        transactionAmountIn(t,
            accountCurrency: "ron", to: to, rates: rates, appStateSettingsPassed: settings);

    test("count what was paid in its currency, and the account's amount in the account's", () {
      for (TransactionCurrency c in [dinner(), dinner().withTypedRate(5.1), dinner().withAccountAmount(61.18)]) {
        Transaction t = withTransactionCurrency(plain(), c);
        expect(inCurrency(t, "eur"), -12);
        expect(inCurrency(t, "ron"), c.accountAmount);
      }
    });

    test("in a third currency convert what was paid at the day's rate", () {
      Transaction t = withTransactionCurrency(plain(), dinner().withAccountAmount(61.18));
      expect(inCurrency(t, "usd"), closeTo(-12 * 4.97 / 4.5, 1e-9));
    });

    test("with rates by date off convert the account's amount at today's rate", () {
      Transaction t = withTransactionCurrency(plain(), dinner().withAccountAmount(61.18));
      expect(
          inCurrency(t, "eur", settings: {
            "exchangeRatesByDate": false,
            "cachedCurrencyExchange": {"eur": 0.9, "ron": 4.5},
          }),
          closeTo(-61.18 * 0.9 / 4.5, 1e-9));
    });

    test("the breakdown counts estimates, and what counts as paid", () {
      Transaction estimate = withTransactionCurrency(plain(), dinner());
      Transaction settled = withTransactionCurrency(plain(), dinner().withAccountAmount(61.18));
      TotalBreakdown lei =
          totalBreakdown([estimate, settled, plain()], allWallets: allWallets, to: "ron", rates: rates);
      expect([lei.estimateCount, lei.estimates], [1, -59.64]);
      expect([lei.hasConversions, lei.hasDetails], [false, true]);
      TotalBreakdown euros =
          totalBreakdown([estimate, settled], allWallets: allWallets, to: "eur", rates: rates);
      expect([euros.total, euros.estimateCount, euros.currencies["ron"]!.asPaidCount], [-24, 0, 2]);
      TotalBreakdown dollars = totalBreakdown([estimate], allWallets: allWallets, to: "usd", rates: rates);
      expect([dollars.estimateCount, dollars.currencies["ron"]!.fromOriginalCount], [1, 1]);
      expect(totalBreakdown([settled], allWallets: allWallets, to: "ron", rates: rates).hasDetails, isFalse);
    });
  });

  group("the repair", () {
    Transaction repaired(Transaction t, {String accountCurrency = "ron"}) =>
        repairedTransactionCurrency(t, accountCurrency: accountCurrency, decimals: 2);

    test("leaves rows alone whose columns agree", () {
      for (TransactionCurrency c in [
        dinner(),
        dinner(amount: -0.07),
        dinner().withTypedRate(5.0983),
        dinner().withAccountAmount(61.18),
        dinner(amount: 12).withAccountAmount(60.31, source: AccountAmountSource.bankBooked),
      ]) {
        Transaction t = withTransactionCurrency(plain(), c);
        expect(repaired(t), t, reason: c.toString());
      }
      expect(repaired(plain()), plain());
    });

    test("leaves an estimate alone when its account gets other decimals", () {
      for ((int, int) change in [(0, 2), (1, 2), (0, 3), (2, 0), (2, 3)]) {
        Transaction t = withTransactionCurrency(
            plain(),
            TransactionCurrency.atRate(
                originalAmount: -12, originalCurrency: "eur", rate: dayRate(nov12), decimals: change.$1));
        expect(repairedTransactionCurrency(t, accountCurrency: "ron", decimals: change.$2), t,
            reason: "${change.$1} to ${change.$2} decimals");
      }
      // A whole amount that no rounding explains is still one that somebody typed.
      expect(repaired(withTransactionCurrency(plain(), dinner()).copyWith(amount: -61)).amountSource,
          AccountAmountSource.userAmount);
    });

    test("keeps an amount that another version changed, as typed by the user", () {
      Transaction t = repaired(withTransactionCurrency(plain(), dinner()).copyWith(amount: -61.18));
      expect([t.amount, t.originalAmount, t.amountSource], [-61.18, -12, AccountAmountSource.userAmount]);
      expect(t.exchangeRate, closeTo(12 / 61.18, 1e-12));
    });

    test("gives the original amount the sign of the account's", () {
      Transaction t =
          repaired(withTransactionCurrency(plain(), dinner()).copyWith(amount: 59.64, income: true));
      expect([t.amount, t.originalAmount, t.amountSource], [59.64, 12, AccountAmountSource.dayRate]);
    });

    test("takes the columns off when they are incomplete or name the account's currency", () {
      Transaction t = withTransactionCurrency(plain(), dinner());
      expect(repaired(t.copyWith(amountSource: const Value(null))), plain(amount: -59.64));
      expect(repaired(t, accountCurrency: "eur"), plain(amount: -59.64));
      // A rate that another version fixed in a third currency stays.
      Transaction other = repaired(
          t.copyWith(exchangeRate: const Value(0.2), exchangeRateCurrency: const Value("usd")));
      expect([other.originalAmount, other.exchangeRate, other.exchangeRateCurrency], [null, 0.2, "usd"]);
    });

    test("allows the items of a composite one cent each", () {
      // Two items of 12.50 at 4.97 are 62.125 each, and 124.25 together.
      Transaction item(String pk, double amount) => withTransactionCurrency(
              plain(pk: pk), TransactionCurrency.atRate(originalAmount: -12.5, originalCurrency: "eur", rate: 4.97))
          .copyWith(compositeFk: const Value("c"), amount: amount);
      List<Transaction> repair(List<Transaction> items) =>
          repairedItemsCurrency(items, accountCurrency: "ron", decimals: 2);
      List<Transaction> good = [item("a", -62.13), item("b", -62.12)];
      expect(repair(good), good);
      // A cent too much in all is split again, and an amount further off counts as typed.
      expect(repair([item("a", -62.13), item("b", -62.13)]).map((t) => (t.amount, t.amountSource)),
          [(-62.13, AccountAmountSource.dayRate), (-62.12, AccountAmountSource.dayRate)]);
      expect(repair([item("a", -70), item("b", -62.12)]).map((t) => (t.amount, t.amountSource)),
          [(-66.06, AccountAmountSource.userAmount), (-66.06, AccountAmountSource.userAmount)]);
    });

    test("gives the items of a composite one source, that of the last change", () {
      // One device renamed an item of an estimate while another one settled the receipt of 12 EUR with 61.18 RON.
      Transaction item(String pk, double euros, TransactionCurrency whole, {required int minute}) =>
          withShareOf(plain(pk: pk), whole,
                  originalAmount: euros, accountAmount: roundAmount(euros * whole.rate, 2))
              .copyWith(compositeFk: const Value("c"), dateTimeModified: Value(DateTime(2026, 11, 14, 9, minute)));
      TransactionCurrency estimate =
          TransactionCurrency.atRate(originalAmount: -12, originalCurrency: "eur", rate: 4.97);
      TransactionCurrency booked =
          estimate.withAccountAmount(-61.18, source: AccountAmountSource.bankBooked);
      List<(double, AccountAmountSource?)> repair(int estimated, int settled) => [
            for (Transaction t in repairedItemsCurrency(
                [item("a", -9, estimate, minute: estimated), item("b", -3, booked, minute: settled)],
                accountCurrency: "ron",
                decimals: 2))
              (t.amount, t.amountSource),
          ];
      expect(repair(2, 1), [(-44.73, AccountAmountSource.dayRate), (-14.91, AccountAmountSource.dayRate)]);
      expect(repair(1, 2), [(-45.89, AccountAmountSource.bankBooked), (-15.29, AccountAmountSource.bankBooked)]);
    });

    test("writes only the rows that it changes", () async {
      FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      for (TransactionWallet w in wallets) {
        await db.into(db.wallets).insert(w);
      }
      Transaction good = withTransactionCurrency(plain(pk: "good"), dinner());
      Transaction bad = withTransactionCurrency(plain(pk: "bad"), dinner()).copyWith(amount: -61.18);
      for (Transaction t in [good, bad, plain(pk: "plain")]) {
        await db.into(db.transactions).insert(t);
      }
      Transaction stored = await db.getTransactionFromPk("good");
      expect(await repairTransactionCurrencies(db), isTrue);
      expect(await db.getTransactionFromPk("good"), stored);
      expect((await db.getTransactionFromPk("bad")).amountSource, AccountAmountSource.userAmount);
      expect(await repairTransactionCurrencies(db), isFalse);
    });
  });

  group("CSV", () {
    ({double? amount, String? currency, AccountAmountSource? source}) roundTrip(Transaction t) {
      Map<String, String> values = transactionCurrencyCsvValues(t);
      return transactionCurrencyFromCsv(["title", ...values.keys], ["Dinner", ...values.values]);
    }

    test("carries the columns there and back", () {
      expect(transactionCurrencyCsvValues(withTransactionCurrency(plain(), dinner())),
          {"original amount": "-12.0", "original currency": "EUR", "amount source": "dayRate"});
      for (AccountAmountSource source in AccountAmountSource.values) {
        expect(roundTrip(withTransactionCurrency(plain(), dinner().withAccountAmount(61, source: source))),
            (amount: -12.0, currency: "eur", source: source));
      }
      expect(roundTrip(plain()), (amount: null, currency: null, source: null));
    });

    test("reads nothing from a file without them, or with a source that it doesn't know", () {
      expect(transactionCurrencyFromCsv(["title"], ["Dinner"]).amount, isNull);
      expect(
          transactionCurrencyFromCsv(
              ["original amount", "original currency", "amount source"], ["-12", "EUR", "guess"]).amount,
          isNull);
    });
  });

  group("a row's amount", () {
    Future<void> pump(WidgetTester tester, Transaction t,
            {bool other = false, bool original = true, double textScale = 1}) =>
        tester.pumpWidget(MultiProvider(
          providers: [
            Provider<AllWallets>.value(value: allWallets),
            Provider<DatedRates>.value(value: rates),
          ],
          child: MaterialApp(
            theme: getLightTheme(),
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
              child: Scaffold(
                body: Align(
                  alignment: Alignment.topRight,
                  child: TransactionEntryAmount(
                    transaction: t,
                    showOtherCurrency: other,
                    showOriginalAmount: original,
                    unsetCustomCurrency: false,
                  ),
                ),
              ),
            ),
          ),
        ));

    for (double textScale in [1.0, 1.5]) {
      testWidgets("marks an estimate, with what was paid below it (text scale $textScale)", (tester) async {
        await pump(tester, withTransactionCurrency(plain(), dinner()), textScale: textScale);
        Finder large = find.text("≈ 59.64 RON");
        Finder small = find.text("12 EUR");
        expect(large, findsOneWidget);
        expect(small, findsOneWidget);
        expect(tester.getTopLeft(large).dy, lessThan(tester.getTopLeft(small).dy));
        expect(tester.getSize(large).height, greaterThan(tester.getSize(small).height));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets("has no mark once it is final", (tester) async {
      await pump(tester, withTransactionCurrency(plain(), dinner().withAccountAmount(61.18)));
      expect(find.text("61.18 RON"), findsOneWidget);
      expect(find.text("12 EUR"), findsOneWidget);
    });

    testWidgets("shows what was paid in place of the converted amount", (tester) async {
      Transaction t = withTransactionCurrency(plain(walletFk: "2"), dinner().withAccountAmount(13.25));
      await pump(tester, t, other: true);
      expect(find.text("13.25 USD"), findsOneWidget);
      expect(find.text("12 EUR"), findsOneWidget);
      expect(find.textContaining("RON"), findsNothing);
    });

    testWidgets("of a transfer leg stays on one line", (tester) async {
      await pump(tester, withTransactionCurrency(plain(), dinner()), original: false);
      expect(find.text("≈ 59.64 RON"), findsOneWidget);
      expect(find.text("12 EUR"), findsNothing);
    });
  });
}

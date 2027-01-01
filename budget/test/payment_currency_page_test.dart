import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/paymentRateSheet.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/selectCurrencySheet.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// Entering a payment in another currency (TC-01 to TC-05). The rates are the ones of the worked examples in
// docs/features/transaction-currency.md §6. The currencies have no symbols here, so amounts show their codes.
final DateTime nov12 = DateTime(2026, 11, 12, 19, 5);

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

final TransactionWallet euroCash =
    testWallet("euro", "Cash EUR", 2).copyWith(currency: const Value("eur"));
final AllWallets threeWallets = AllWallets(
  list: [...testWallets, euroCash],
  indexedByPk: {...testAllWallets.indexedByPk, "euro": euroCash},
);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() async {
    await loadTestSettings({
      "selectedWalletPk": "card",
      "customNumberFormat": true,
      "canShowTransactionActionButtonTip": false,
      "notificationsUpcomingTransactions": false,
    });
    currentDatedRates = rates;
  });
  tearDown(() => currentDatedRates = DatedRates.empty());

  Future<FinanceDatabase> openDatabase(WidgetTester tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(
        tester,
        () => db.into(db.wallets).insert(WalletsCompanion.insert(
            walletPk: const Value("euro"), name: "Cash EUR", order: 2, currency: const Value("eur"))));
    return db;
  }

  Future<void> openPage(
    WidgetTester tester,
    FinanceDatabase db, {
    Transaction? transaction,
    Transaction? template,
    double amount = -12,
    String? currency = "eur",
    double textScale = 1,
  }) async {
    TransactionCategory food = await dbRun(tester, () => db.getCategoryInstance("food"));
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        transaction != null || template != null
            ? AddTransactionPage(
                transaction: transaction,
                templateTransaction: template,
                selectedDate: template == null ? null : nov12,
                routesToPopAfterDelete: RoutesToPopAfterDelete.One,
              )
            : AddTransactionPage(
                selectedDate: nov12,
                selectedTitle: "Dinner",
                selectedAmount: amount,
                selectedOriginalCurrency: currency,
                selectedCategory: food,
                startInitialAddTransactionSequence: false,
                routesToPopAfterDelete: RoutesToPopAfterDelete.None,
              ),
      ),
      textScale: textScale,
      allWallets: threeWallets,
    );
  }

  Future<void> tapAndSettle(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await settle(tester);
  }

  Future<Transaction> save(WidgetTester tester, FinanceDatabase db, {String button = "Add Transaction"}) async {
    await tapAndSettle(tester, find.text(button).last);
    await settle(tester);
    expect(find.byType(AddTransactionPage), findsNothing);
    Transaction saved = await dbRun(tester, () => db.select(db.transactions).getSingle());
    await dismissSnackbars(tester);
    return saved;
  }

  Finder rateField() => find.descendant(
      of: find.byKey(const ValueKey("payment-rate-input")), matching: find.byType(EditableText));
  Finder amountField() => find.descendant(
      of: find.byKey(const ValueKey("payment-amount-input")), matching: find.byType(EditableText));
  String textIn(WidgetTester tester, Finder field) =>
      tester.widget<EditableText>(field).controller.text;

  Future<void> openRates(WidgetTester tester) =>
      tapAndSettle(tester, find.byKey(const ValueKey("payment-rate-line")));

  Future<Transaction> store(WidgetTester tester, FinanceDatabase db, TransactionCurrency currency,
          {String walletFk = "card"}) =>
      dbRun(tester, () async {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: const Value("dinner"),
              name: "Dinner",
              amount: -1,
              note: "",
              categoryFk: "food",
              walletFk: Value(walletFk),
              dateCreated: Value(nov12),
            ));
        await setTransactionCurrency(db, await db.getTransactionFromPk("dinner"), currency);
        return db.getTransactionFromPk("dinner");
      });

  TransactionCurrency dinner() => TransactionCurrency.atRate(
      originalAmount: -12, originalCurrency: "eur", rate: accountRateOn(nov12, currency: "eur", accountCurrency: "ron", rates: rates)!);

  for (double textScale in [1.0, 1.5]) {
    testWidgets("the page shows both amounts and the rate, and saves them (text scale $textScale)",
        (tester) async {
      phoneScreen(tester, width: 360);
      FinanceDatabase db = await openDatabase(tester);
      await openPage(tester, db, textScale: textScale);
      expect(find.text("12 EUR"), findsOneWidget);
      expect(find.text("≈ 59.64 RON"), findsOneWidget);
      expect(find.textContaining("1 EUR = 4.9700 RON on"), findsOneWidget);
      expect(tester.takeException(), isNull);
      Transaction saved = await save(tester, db);
      expect([saved.amount, saved.originalAmount, saved.originalCurrency, saved.amountSource, saved.income],
          [-59.64, -12, "eur", AccountAmountSource.dayRate, false]);
      expect(saved.exchangeRate, closeTo(12 / 59.64, 1e-6));
    });

    testWidgets("the rate sheet moves the other field with the typed one (text scale $textScale)",
        (tester) async {
      phoneScreen(tester, width: 360, height: 2600);
      FinanceDatabase db = await openDatabase(tester);
      await openPage(tester, db, textScale: textScale);
      await openRates(tester);
      expect(find.text("Booked by the bank"), findsNothing);
      expect(find.text("Counts in totals as -59.64 RON"), findsOneWidget);
      expect(find.text("In EUR budgets -12 EUR"), findsOneWidget);

      await tester.enterText(rateField(), "5.1");
      await settle(tester);
      expect(textIn(tester, amountField()), "61.2");
      expect(find.text("Counts in totals as -61.20 RON"), findsOneWidget);

      await tester.enterText(amountField(), "61.18");
      await settle(tester);
      expect(textIn(tester, rateField()), "5.0983");
      expect(tester.takeException(), isNull);
      await tapAndSettle(tester, find.text("Set"));

      // An amount that the account was charged has no "≈" and no source beside its rate.
      expect(find.text("61.18 RON"), findsOneWidget);
      expect(find.text("1 EUR = 5.0983 RON"), findsOneWidget);
      Transaction saved = await save(tester, db);
      expect([saved.amount, saved.originalAmount, saved.amountSource],
          [-61.18, -12, AccountAmountSource.userAmount]);
    });
  }

  testWidgets("a typed rate stays an estimate, and the rate of the day comes back", (tester) async {
    phoneScreen(tester, height: 2600);
    FinanceDatabase db = await openDatabase(tester);
    await openPage(tester, db);
    await openRates(tester);
    await tester.enterText(rateField(), "5,1");
    await settle(tester);
    await tapAndSettle(tester, find.text("Set"));
    expect(find.text("≈ 61.20 RON"), findsOneWidget);
    expect(find.text("1 EUR = 5.1000 RON · your rate"), findsOneWidget);
    await openRates(tester);
    await tapAndSettle(tester, find.text("Use Rate of the Day"));
    expect(find.text("≈ 59.64 RON"), findsOneWidget);
  });

  testWidgets("another date moves an estimate at the rate of its day", (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openDatabase(tester);
    await openPage(tester, db);
    tester
        .widget<DateButton>(find.byType(DateButton).last)
        .setSelectedDate(DateTime(2026, 11, 11, 19, 5));
    await settle(tester);
    expect(find.text("≈ 59.52 RON"), findsOneWidget);
    Transaction saved = await save(tester, db);
    expect([saved.amount, saved.originalAmount], [-59.52, -12]);
  });

  testWidgets("another account pays by the rules of its currency", (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openDatabase(tester);
    await openPage(tester, db);
    await tapAndSettle(tester, find.text("Cash").first);
    expect(find.text("≈ 59.64 RON"), findsOneWidget);
    await tapAndSettle(tester, find.text("Cash EUR").first);
    expect(find.byKey(const ValueKey("payment-rate-line")), findsNothing);
    Transaction saved = await save(tester, db);
    expect([saved.walletFk, saved.amount, saved.originalAmount, saved.exchangeRate], ["euro", -12, null, null]);
  });

  testWidgets("a payment booked by the bank opens as it is stored, and offers only the amount", (tester) async {
    phoneScreen(tester, height: 2600);
    FinanceDatabase db = await openDatabase(tester);
    Transaction stored = await store(
        tester, db, dinner().withAccountAmount(61.18, source: AccountAmountSource.bankBooked));
    await openPage(tester, db, transaction: stored);
    expect(find.text("12 EUR"), findsOneWidget);
    expect(find.text("61.18 RON"), findsOneWidget);
    expect(find.text("1 EUR = 5.0983 RON · bank's rate"), findsOneWidget);
    await openRates(tester);
    expect(find.text("Booked by the bank"), findsOneWidget);
    expect(rateField(), findsNothing);
    expect(find.text("My rate"), findsNothing);
    expect(find.text("Use Rate of the Day"), findsNothing);
    await tester.enterText(amountField(), "60");
    await settle(tester);
    await tapAndSettle(tester, find.text("Set"));
    Transaction saved = await save(tester, db, button: "Save Changes");
    expect([saved.amount, saved.originalAmount, saved.amountSource], [-60, -12, AccountAmountSource.userAmount]);
  });

  for (bool takenOff in [false, true]) {
    testWidgets("an older payment with a statement's rate opens in its currency${takenOff ? ", which goes for good" : ""}",
        (tester) async {
      phoneScreen(tester, height: 2600);
      FinanceDatabase db = await openDatabase(tester);
      Transaction stored = await dbRun(tester, () async {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: const Value("dinner"),
              name: "Dinner",
              amount: -61.18,
              note: "",
              categoryFk: "food",
              walletFk: const Value("card"),
              dateCreated: Value(nov12),
              exchangeRate: const Value(12 / 61.18),
              exchangeRateCurrency: const Value("eur"),
              exchangeRateOrigin: const Value(FixedRateOrigin.statement),
            ));
        await convertStatementRates(db);
        return db.getTransactionFromPk("dinner");
      });
      await openPage(tester, db, transaction: stored);
      expect(find.text("12 EUR"), findsOneWidget);
      expect(find.text("61.18 RON"), findsOneWidget);
      expect(find.text("1 EUR = 5.0983 RON · bank's rate"), findsOneWidget);
      if (takenOff) {
        await tapAndSettle(tester, find.text("12 EUR"));
        await tapAndSettle(tester, find.byKey(const ValueKey("amount-currency")));
        Navigator.of(tester.element(find.byType(SelectCurrencySheet))).pop("ron");
        await settle(tester);
        await tapAndSettle(tester, find.text("Set Amount"));
      }
      Transaction saved = await save(tester, db, button: "Save Changes");
      expect([saved.amount, saved.originalAmount, saved.exchangeRate, saved.exchangeRateOrigin],
          takenOff
              ? [-12, null, null, FixedRateOrigin.user]
              : [-61.18, -12, stored.exchangeRate, FixedRateOrigin.statement]);
    });
  }

  testWidgets("saving without a change keeps every value", (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openDatabase(tester);
    Transaction stored = await store(tester, db, dinner().withTypedRate(5.0123));
    await openPage(tester, db, transaction: stored);
    Transaction saved = await save(tester, db, button: "Save Changes");
    expect([saved.amount, saved.originalAmount, saved.exchangeRate, saved.amountSource],
        [stored.amount, stored.originalAmount, stored.exchangeRate, stored.amountSource]);
  });

  testWidgets("a copy starts at the rate of its own day", (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openDatabase(tester);
    Transaction stored = await store(tester, db, dinner().withAccountAmount(61.18));
    await openPage(tester, db, template: stored);
    expect(find.text("12 EUR"), findsOneWidget);
    expect(find.text("≈ 59.64 RON"), findsOneWidget);
  });

  testWidgets("without a rate, saving asks for one and never takes 1:1", (tester) async {
    phoneScreen(tester, height: 2600);
    FinanceDatabase db = await openDatabase(tester);
    await openPage(tester, db, currency: "xks");
    expect(find.text("No rate for XKS"), findsOneWidget);
    await tapAndSettle(tester, find.text("Add Transaction").last);
    expect(find.byType(PaymentRateSheet), findsOneWidget);
    expect(find.text("Rate of the day"), findsNothing);
    expect(await dbRun(tester, () => db.select(db.transactions).get()), isEmpty);
    await tester.enterText(rateField(), "2");
    await settle(tester);
    await tapAndSettle(tester, find.text("Set"));
    await settle(tester);
    Transaction saved = await dbRun(tester, () => db.select(db.transactions).getSingle());
    expect([saved.amount, saved.originalAmount, saved.originalCurrency, saved.amountSource],
        [-24, -12, "xks", AccountAmountSource.userRate]);
    await dismissSnackbars(tester);
  });

  for (double textScale in [1.0, 1.5]) {
    testWidgets("the number pad picks the currency on the amount's row (text scale $textScale)", (tester) async {
      phoneScreen(tester, width: 360, height: 2600);
      FinanceDatabase db = await openDatabase(tester);
      await openPage(tester, db, currency: null, textScale: textScale);
      await tapAndSettle(tester, find.text("12 RON"));
      Finder button = find.byKey(const ValueKey("amount-currency"));
      expect(find.descendant(of: button, matching: find.text("RON")), findsOneWidget);
      expect(find.byKey(const ValueKey("amount-in-account")), findsNothing);

      await tapAndSettle(tester, button);
      SelectCurrencySheet sheet = tester.widget(find.byType(SelectCurrencySheet));
      expect([sheet.selected, sheet.firstCurrencies], ["ron", ["ron", "eur"]]);
      Navigator.of(tester.element(find.byType(SelectCurrencySheet))).pop("eur");
      await settle(tester);
      expect(find.descendant(of: button, matching: find.text("EUR")), findsOneWidget);
      Finder line = find.byKey(const ValueKey("amount-in-account"));
      expect(find.descendant(of: line, matching: find.text("≈ 59.64 RON")), findsOneWidget);
      // It ends under the button, which stands in the middle of the amount.
      expect(tester.getRect(line).right, closeTo(tester.getRect(button).right, 0.5));
      Finder amount = find.descendant(of: find.byType(SelectAmount), matching: find.text("12 EUR"));
      expect(tester.getCenter(button).dy, closeTo(tester.getCenter(amount).dy, 1.5));

      // The account's amount follows each typed digit.
      await tapAndSettle(tester, find.text("5").last);
      expect(find.descendant(of: line, matching: find.text("≈ 621.25 RON")), findsOneWidget);
      // So does a physical keyboard, which has the focus again after the list of currencies.
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await settle(tester);
      expect(find.descendant(of: line, matching: find.text("≈ 59.64 RON")), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets("the account's own currency ends the payment in another one", (tester) async {
    phoneScreen(tester, height: 2600);
    FinanceDatabase db = await openDatabase(tester);
    await openPage(tester, db);
    await tapAndSettle(tester, find.text("12 EUR"));
    await tapAndSettle(tester, find.byKey(const ValueKey("amount-currency")));
    Navigator.of(tester.element(find.byType(SelectCurrencySheet))).pop("ron");
    await settle(tester);
    await tapAndSettle(tester, find.text("Set Amount"));
    Transaction saved = await save(tester, db);
    expect([saved.amount, saved.originalAmount, saved.exchangeRate, saved.exchangeRateOrigin],
        [-12, null, null, null]);
  });

  testWidgets("a subscription repeats what was paid, at each day's rate", (tester) async {
    FinanceDatabase db = await openDatabase(tester);
    await pumpExternalApp(tester, const Scaffold(), allWallets: threeWallets);
    await dbRun(tester, () async {
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: const Value("stream"),
            name: "StreamBox",
            amount: -1,
            note: "",
            categoryFk: "food",
            walletFk: const Value("card"),
            type: const Value(TransactionSpecialType.subscription),
            reoccurrence: const Value(BudgetReoccurence.monthly),
            periodLength: const Value(1),
            paid: const Value(false),
            createdAnotherFutureTransaction: const Value(false),
            dateCreated: Value(DateTime(2026, 11, 11, 8)),
          ));
      await setTransactionCurrency(
          db,
          await db.getTransactionFromPk("stream"),
          TransactionCurrency.atRate(originalAmount: -10, originalCurrency: "eur", rate: 4.96)
              .withTypedRate(5.5));
      List<Object?> amounts(Transaction t) => [t.amount, t.originalAmount, t.amountSource];
      Future<Transaction> next() => (db.select(db.transactions)
            ..where((t) => t.paid.equals(false)))
          .getSingle();

      // The amount that the user typed as paid is final, and the next occurrence starts at its own day's rate.
      Transaction due = await next();
      expect(amounts(due), [-55, -10, AccountAmountSource.userRate]);
      OccurrencePayment payment =
          await markAsPaid(transaction: due, paidAmount: -51, paidDate: nov12, showMessage: false);
      expect(amounts(await db.getTransactionFromPk("stream")), [-51, -10, AccountAmountSource.userAmount]);
      expect(amounts(await next()), [-49.7, -10, AccountAmountSource.dayRate]);

      // Undo brings the estimate back.
      await undoPayment(payment);
      Transaction again = await next();
      expect([again.transactionPk, ...amounts(again), again.exchangeRate],
          ["stream", -55, -10, AccountAmountSource.userRate, due.exchangeRate]);

      // Paid as scheduled, a payment at the rate of its day moves to the day that it is paid.
      await setTransactionCurrency(db, again,
          TransactionCurrency.atRate(originalAmount: -10, originalCurrency: "eur", rate: 4.96));
      await markAsPaid(transaction: await next(), paidDate: nov12, showMessage: false);
      expect(amounts(await db.getTransactionFromPk("stream")), [-49.7, -10, AccountAmountSource.dayRate]);
      expect(await repairTransactionCurrencies(db), isFalse);
    });
    await dismissSnackbars(tester);
  });

  test("the currencies to offer: the account's, the recent ones, the other accounts'", () {
    expect(
        currenciesToOffer(accountCurrency: "ron", recent: ["usd", "eur"], allWallets: threeWallets),
        ["ron", "usd", "eur"]);
  });
}

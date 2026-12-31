import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/transferBalancePage.dart';
import 'package:budget/struct/balanceTransfer.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadDatedRates;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/textWidgets.dart' show TextFont;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/widget_harness.dart';

// Transfers between accounts in two currencies (docs/features/transaction-currency.md §5.6, and worked example 8). One
// euro is 4.97 lei on every day. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });
  tearDown(() => currentDatedRates = DatedRates.empty());

  Transaction plain(String pk, double amount, String wallet) => Transaction(
        transactionPk: pk,
        name: pk,
        amount: amount,
        note: "",
        categoryFk: "0",
        walletFk: wallet,
        dateCreated: DateTime(2026, 11, 12, 9),
        income: amount > 0,
        paid: true,
        skipPaid: false,
      );
  final TransactionWallet current = testWallet("current", "Current", 0).copyWith(currency: const Value("ron"));
  final TransactionWallet cash = testWallet("cash", "Cash EUR", 1).copyWith(currency: const Value("eur"));

  group("what the user typed", () {
    test("one side gives the other at the known rate or at a typed one", () {
      TransferAmounts amounts = const TransferAmounts().withDestination(500);
      // 500 lei into the receiving account stay 500.
      expect(amounts.destinationAmount(4.97, 2), 500);
      expect(amounts.sourceAmount(4.97, 2), 100.6);
      expect((amounts.sourceFollows, amounts.destinationFollows), (true, false));
      amounts = amounts.withRate(5);
      expect((amounts.sourceAmount(4.97, 2), amounts.destinationAmount(4.97, 2)), (100, 500));
      amounts = const TransferAmounts().withSource(100).withRate(5);
      expect((amounts.sourceAmount(4.97, 2), amounts.destinationAmount(4.97, 2)), (100, 500));
      expect(amounts.withoutRate().destinationAmount(4.97, 2), 497);
    });

    test("two typed sides set the rate, and a new source amount keeps it", () {
      TransferAmounts amounts = const TransferAmounts().withSource(100).withDestination(501.2);
      expect(amounts.rate(4.97), 5.012);
      expect((amounts.sourceFollows, amounts.destinationFollows), (false, false));
      amounts = amounts.withSource(200);
      expect(amounts.destinationAmount(4.97, 2), 1002.4);
      expect(amounts.destinationFollows, isTrue);
      amounts = const TransferAmounts().withDestination(500).withSource(100);
      expect(amounts.rate(4.97), 5);
    });

    test("the side that follows has the typed one as its original amount", () {
      TransactionCurrency? of(TransferAmounts amounts, {required bool ofSource, bool sourceReceives = false}) =>
          amounts.currencyOf(
              ofSource: ofSource, knownRate: 1 / 4.97, from: current, to: cash, sourceReceives: sourceReceives);
      TransferAmounts typed = const TransferAmounts().withDestination(100);
      TransactionCurrency side = of(typed, ofSource: true)!;
      expect((side.originalAmount, side.originalCurrency, side.accountAmount, side.source),
          (-100, "eur", -497, AccountAmountSource.dayRate));
      expect(of(typed, ofSource: false), isNull);
      expect(of(typed, ofSource: true, sourceReceives: true)!.accountAmount, 497);
      expect(of(typed.withRate(0.2), ofSource: true)!.source, AccountAmountSource.userRate);
      expect(of(typed.withSource(501.2), ofSource: true), isNull);
      expect(
          typed.currencyOf(ofSource: true, knownRate: 1, from: current, to: current, sourceReceives: false), isNull);
    });
  });

  group("editing one side", () {
    Transaction lei = withTransactionCurrency(
        plain("lei", -497, "current"), TransactionCurrency.atRate(originalAmount: -100, originalCurrency: "eur", rate: 4.97));
    Transaction euros = plain("euros", 100, "cash");
    Transaction follow(Transaction edited, Transaction before, Transaction other) => followingLeg(
        edited: edited,
        before: before,
        other: other,
        editedCurrency: before.walletFk == "cash" ? "eur" : "ron",
        otherAccount: other.walletFk == "cash" ? cash : current,
        ratio: () => fail("no ratio is needed"));

    test("works an estimate on the other side out again, and scales a final amount", () {
      Transaction edited = euros.copyWith(amount: 120);
      Transaction moved = follow(edited, euros, lei);
      expect((moved.transactionPk, moved.amount, moved.originalAmount, moved.amountSource),
          ("lei", -596.4, -120, AccountAmountSource.dayRate));
      Transaction booked = withTransactionCurrency(
          lei, currencyOfTransaction(lei)!.withAccountAmount(501.2, source: AccountAmountSource.bankBooked));
      moved = follow(edited, euros, booked);
      expect((moved.amount, moved.originalAmount, moved.amountSource),
          (-601.44, -120, AccountAmountSource.bankBooked));
    });

    test("leaves the euros alone while only the lei change", () {
      Transaction charged =
          withTransactionCurrency(lei, currencyOfTransaction(lei)!.withAccountAmount(501.2));
      Transaction moved = follow(charged, lei, euros);
      expect((moved.amount, moved.originalAmount, moved.exchangeRate), (100, null, null));
      moved = follow(withTransactionCurrency(lei, currencyOfTransaction(lei)!.withOriginalAmount(-120)), lei, euros);
      expect(moved.amount, 120);
    });

    test("scales two typed sides as before", () {
      Transaction a = plain("a", -500, "current"), b = plain("b", 100, "cash");
      expect(follow(a.copyWith(amount: -600), a, b).amount, 120);
    });
  });

  group("the bank", () {
    MatchingFixture f = MatchingFixture();
    setUp(() async {
      await f.setUp();
      appStateSettings["cachedCurrencyExchange"] = {"eur": 1.0, "ron": 4.97};
      currentDatedRates = await loadDatedRates(f.db);
      List<TransactionWallet> wallets = await f.db.getAllWallets();
      TransactionWallet wallet(String pk) => wallets.firstWhere((w) => w.walletPk == pk);
      const TransferAmounts typed = TransferAmounts(destination: 100);
      await saveBalanceTransfer(
        legs: const BalanceTransferLegs(sourceAmount: -497, destinationAmount: 100),
        source: wallet("card"),
        destination: wallet("euro"),
        dateTime: DateTime(2026, 11, 12, 11, 20),
        note: "",
        sourceTitle: "Cash machine",
        destinationTitle: "Cash machine",
        sourceCurrency: typed.currencyOf(
            ofSource: true,
            knownRate: 1 / 4.97,
            from: wallet("card"),
            to: wallet("euro"),
            sourceReceives: false),
      );
    });
    tearDown(() => f.tearDown());

    Future<Transaction> leg(String wallet) => (f.db.select(f.db.transactions)
          ..where((t) => t.walletFk.equals(wallet)))
        .getSingle();
    Future<void> book(double amount, {double? euros, String currency = "EUR"}) async {
      await f.statement([
        MatchingFixture.row(DateTime(2026, 11, 12), amount, "CASH MACHINE LISBOA",
            originalAmount: euros, originalCurrency: euros == null ? null : currency),
      ], DateTime(2026, 11, 1), DateTime(2026, 11, 30));
      await f.run();
    }

    test("example 8: settles the lei, and the cash account keeps its euros", () async {
      expect((await leg("card")).amount, -497);
      expect((await leg("card")).amountSource, AccountAmountSource.dayRate);
      await book(-501.2, euros: -100);
      Transaction lei = await leg("card");
      expect((lei.amount, lei.originalAmount, lei.amountSource),
          (-501.2, -100, AccountAmountSource.bankBooked));
      expect(((await leg("euro")).amount, (await leg("euro")).originalAmount), (100, null));
    });

    test("Use Bank Amount gives the cash account what the bank says was paid out", () async {
      await book(-601.44, euros: -120);
      String pk = (await f.external("CASH MACHINE")).externalTransactionPk;
      await linkRowsToLeg(f, pk, (await leg("card")).transactionPk);
      expect(await useBankAmount(f.db, [pk]), isTrue);
      expect(((await leg("card")).amount, (await leg("card")).originalAmount), (-601.44, -120));
      expect((await leg("euro")).amount, 120);
    });

    // An app that is scanned can show an amount in a third currency, or the account's own amount a second time.
    for ((double, String) named in [(-120, "USD"), (-601.44, "RON")]) {
      test("Use Bank Amount leaves the euros alone when the bank names ${named.$2}", () async {
        await book(-601.44, euros: named.$1, currency: named.$2);
        String pk = (await f.external("CASH MACHINE")).externalTransactionPk;
        await linkRowsToLeg(f, pk, (await leg("card")).transactionPk);
        expect(await useBankAmount(f.db, [pk]), isTrue);
        Transaction lei = await leg("card");
        expect((lei.amount, lei.originalAmount, lei.originalCurrency), (-601.44, -100, "eur"));
        expect((await leg("euro")).amount, 100);
      });
    }
  });

  test("a bank row becomes a transfer to an account in its original currency", () async {
    MatchingFixture f = MatchingFixture();
    await f.setUp();
    addTearDown(f.tearDown);
    appStateSettings["cachedCurrencyExchange"] = {"eur": 1.0, "ron": 4.97};
    currentDatedRates = await loadDatedRates(f.db);
    await f.notify([
      MatchingFixture.row(DateTime(2026, 11, 12), null, "CASH MACHINE",
          originalAmount: -100, originalCurrency: "EUR"),
    ]);
    String here = (await transferWithWallet(
        f.db, (await f.external("CASH")).externalTransactionPk, otherWalletPk: "euro"))!;
    Transaction lei = await f.db.getTransactionFromPk(here);
    expect((lei.amount, lei.originalAmount, lei.amountSource), (-497, -100, AccountAmountSource.dayRate));
    Transaction euros = await (f.db.select(f.db.transactions)..where((t) => t.walletFk.equals("euro"))).getSingle();
    expect((euros.amount, euros.originalAmount), (100, null));
  });

  for (double textScale in [1.0, 1.5]) {
    testWidgets("the page marks the side that it worked out (text scale $textScale)", (tester) async {
      phoneScreen(tester, width: 360);
      await loadTestSettings({"selectedWalletPk": "card", "customNumberFormat": true});
      appStateSettings["cachedCurrencyExchange"] = {"eur": 1.0, "ron": 4.97};
      FinanceDatabase db = await openTestDatabase(tester);
      TransactionWallet euro = testWallet("euro", "Cash EUR", 2).copyWith(currency: const Value("eur"));
      await dbRun(tester, () async {
        await db.into(db.wallets).insert(euro);
        currentDatedRates = await loadDatedRates(db);
      });
      AllWallets wallets = AllWallets(
          list: [...testWallets, euro], indexedByPk: {...testAllWallets.indexedByPk, "euro": euro});
      await pumpAndOpen(
        tester,
        (context) => pushRoute(
            context,
            TransferBalancePage(
                walletFrom: wallets.indexedByPk["card"]!,
                initialWalletTo: euro,
                initialAmount: 1)),
        textScale: textScale,
        allWallets: wallets,
      );
      Finder amountOf(String wallet) => find.descendant(
          of: find.ancestor(of: find.textContaining("$wallet •"), matching: find.byType(TransferAccountCard)),
          matching: find.byWidgetPredicate((w) => w is TextFont && w.fontSize == 24));
      String shown(String wallet) => tester.widget<TextFont>(amountOf(wallet)).text;
      expect(shown("Cash EUR"), "≈ 0.20 EUR");

      // Clears the source and types 100 on the euro side.
      await tester.tap(find.byIcon(Icons.close_rounded).first);
      await settle(tester);
      await tester.tap(amountOf("Cash EUR"));
      await settle(tester);
      for (String key in ["1", "0", "0"]) {
        await tester.tap(find.descendant(of: find.byType(CalculatorButton), matching: find.text(key)));
        await tester.pump();
      }
      await tester.tap(find.text("Set Amount").last);
      await settle(tester);
      expect((shown("Card"), shown("Cash EUR")), ("≈ 497 RON", "100 EUR"));
      expect(tester.takeException(), isNull);
      await tester.tap(find.text("Transfer Amount"));
      await settle(tester);
      List<Transaction> legs = await dbRun(
          tester,
          () => (db.select(db.transactions)..orderBy([(t) => OrderingTerm.asc(t.amount)])).get());
      expect(legs.map((t) => (t.amount, t.originalAmount)), [(-497, -100), (100, null)]);
      await dismissSnackbars(tester);
    });
  }
}

Future<void> linkRowsToLeg(MatchingFixture f, String externalPk, String legPk) =>
    linkExternal(f.db, externalPk, CashcavalEntryRef(transactionPk: legPk));

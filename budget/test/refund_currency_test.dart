import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadDatedRates;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/loansPage.dart';
import 'package:budget/struct/objectiveProgress.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/textWidgets.dart' show TextFont;
import 'package:budget/widgets/transactionLinksSection.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/widget_harness.dart';

// Refunds, goals and loans of payments in another currency (docs/features/transaction-currency.md §5.2, §5.6, TC-14 and
// worked example 10). One euro is 4.97 lei on every day, and one dollar 4.50. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  MatchingFixture f = MatchingFixture();

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });
  tearDown(() => currentDatedRates = DatedRates.empty());

  Future<void> open() async {
    await f.setUp();
    appStateSettings["cachedCurrencyExchange"] = {"eur": 4.5 / 4.97, "ron": 4.5, "usd": 1.0};
    currentDatedRates = await loadDatedRates(f.db);
  }

  Future<Transaction> row(String pk) => f.db.getTransactionFromPk(pk);

  // Adds a payment of `euros` for which the account paid `lei`, or an estimate.
  Future<Transaction> paid(String pk, double euros, {double? lei, String? currency}) async {
    TransactionCurrency payment = TransactionCurrency.atRate(
        originalAmount: euros, originalCurrency: currency ?? "eur", rate: currency == "usd" ? 4.5 : 4.97);
    await f.cashcaval(pk, "Market Shirt", euros, DateTime(2026, 11, 10, 14));
    await setTransactionCurrency(
        f.db,
        await row(pk),
        lei == null ? payment : payment.withAccountAmount(lei, source: AccountAmountSource.bankBooked));
    return row(pk);
  }

  group("a refund", () {
    setUp(open);
    tearDown(() => f.tearDown());

    test("example 10: starts with what is left in the currency of the purchase", () async {
      Transaction shirt = await paid("shirt", -12, lei: -61.18);
      Transaction draft = await refundDraft(f.db, shirt);
      expect((draft.originalAmount, draft.amount, draft.amountSource, draft.income),
          (12, 59.64, AccountAmountSource.dayRate, true));
      await linkTransaction(f.db, await paid("back", 5, lei: 25), shirt, TransactionLinkType.refund);
      expect((await refundDraft(f.db, shirt)).originalAmount, 7);
      MoneyBack back = (await loadAllLinks(f.db)).backByTarget["shirt"]!;
      expect((back.amount, back.currency, back.account), (5, "eur", 25));
      // An account in euros gets the euros as they are.
      Transaction cash = await refundDraft(f.db, shirt, walletPk: "euro");
      expect((cash.amount, cash.originalAmount), (7, null));
    });

    test("counts in the account's currency once one came back without euros", () async {
      Transaction shirt = await paid("shirt", -12, lei: -61.18);
      await linkTransaction(f.db, await paid("euros", 5, lei: 25), shirt, TransactionLinkType.refund);
      await f.cashcaval("lei", "Market Shirt", 10, DateTime(2026, 11, 12));
      await linkTransaction(f.db, await row("lei"), shirt, TransactionLinkType.refund);
      MoneyBack back = (await loadAllLinks(f.db)).backByTarget["shirt"]!;
      expect((back.amount, back.currency), (35, null));
      // Each part counts in the currency that its own rows have.
      AllLinks links = await loadAllLinks(f.db);
      MoneyBack euros = links.backWithout("shirt", ["lei"])!, lei = links.backWithout("shirt", ["euros"])!;
      expect((euros.amount, euros.currency), (5, "eur"));
      expect((lei.amount, lei.currency), (10, null));
      expect(links.backWithout("shirt", ["euros", "lei"]), null);
      Transaction draft = await refundDraft(f.db, shirt);
      expect((draft.amount, draft.originalAmount), (26.18, null));
    });

    test("candidates compare the euros", () async {
      await paid("shirt", -12, lei: -61.18);
      await paid("shoes", -13, lei: -59);
      await f.cashcaval("lei", "Market", -59.64, DateTime(2026, 11, 9));
      List<LinkCandidate> found = await linkCandidates(
          f.db, (await paid("back", 12)).copyWith(dateCreated: DateTime(2026, 11, 20)));
      expect(found.first.transaction.transactionPk, "shirt");
      expect(found.map((c) => (c.transaction.transactionPk, c.sameAmount)).toSet(),
          {("shirt", true), ("shoes", false), ("lei", true)});
      expect((await linkCandidates(f.db, (await row("back")).copyWith(dateCreated: DateTime(2026, 11, 20)),
              search: "13.00"))
          .map((c) => c.transaction.transactionPk), ["shoes"]);
    });

    test("a bank row brings both amounts, and matches the purchase by its euros", () async {
      await f.statement([
        MatchingFixture.row(DateTime(2026, 11, 10), -61.18, "MARKET SHIRT CO",
            originalAmount: -12, originalCurrency: "EUR"),
        MatchingFixture.row(DateTime(2026, 11, 20), 62.4, "MARKET SHIRT CO",
            originalAmount: 12, originalCurrency: "EUR"),
      ], DateTime(2026, 11, 1), DateTime(2026, 11, 30));
      List<ExternalTransaction> rows = await (f.db.select(f.db.externalTransactions)
            ..orderBy([(x) => OrderingTerm.asc(x.eventDate)]))
          .get();
      String shirt = (await quickAddExternal(f.db, rows.first.externalTransactionPk, categoryPk: "food"))!;
      ExternalMatch match = await (f.db.select(f.db.externalMatches)
            ..where((m) => m.externalTransactionFk.equals(rows.last.externalTransactionPk)))
          .getSingle();
      // The credit is larger than the debit in lei.
      expect((match.kind, match.entryRef!.transactionPk), (ExternalMatchKind.refundSuggested, shirt));
      Transaction back = await row((await addRefundAndLink(f.db, rows.last.externalTransactionPk, shirt))!);
      expect((back.originalAmount, back.amount, back.amountSource, back.linkedTransactionFk),
          (12, 62.4, AccountAmountSource.bankBooked, shirt));
    });

    test("several items of a receipt in euros come back in euros", () async {
      String receipt = (await saveComposite(
          f.db,
          CompositeDraft(
            walletPk: "card",
            date: DateTime(2026, 11, 10),
            currency: TransactionCurrency.atRate(originalAmount: -30, originalCurrency: "eur", rate: 4.97),
            items: [
              for ((String, double) i in [("Shirt", -12), ("Socks", -8), ("Belt", -10)])
                CompositeItemDraft(name: i.$1, amount: i.$2, kind: CompositeItemKind.expense, categoryPk: "food"),
            ],
          )))!;
      List<Transaction> items = await itemsOf(f.db, receipt);
      CompositeDraft draft = await refundItemsDraft(f.db, items.take(2).toList());
      expect(draft.currency!.originalCurrency, "eur");
      expect(draft.items.map((i) => i.amount), [12, 8]);
      expect(draft.payment!.accountAmount, 99.4);
    });
  });

  for (double textScale in [1.0, 1.5]) {
    testWidgets("the card counts in euros and names the exchange difference (text scale $textScale)",
        (tester) async {
      phoneScreen(tester, width: 360);
      await tester.runAsync(open);
      addTearDown(() => tester.runAsync(() => f.tearDown()));
      List<Transaction> rows = (await tester.runAsync(() async => [
            await paid("shirt", -12, lei: -61.18),
            await paid("back", 12, lei: 60.31),
          ]))!;
      await pumpExternalApp(
        tester,
        Scaffold(body: LinkedCard(target: rows.first, linked: [rows.last], onOpen: (_) {})),
        textScale: textScale,
      );
      await settle(tester);
      List<String> shown = [
        for (Element e in find.byType(TextFont).evaluate()) (e.widget as TextFont).text,
      ];
      expect(shown, containsAll(["Paid 12 EUR · back 12 EUR · net 0 EUR", "Exchange difference −0.87 RON"]));
      expect(shown, containsAll(["+60.31 RON", "+12 EUR"]));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(Container());
      // The database ends its streams with a timer.
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets("a fee in lei makes the card count in lei (text scale $textScale)", (tester) async {
      phoneScreen(tester, width: 360);
      await tester.runAsync(open);
      addTearDown(() => tester.runAsync(() => f.tearDown()));
      List<Transaction> rows = (await tester.runAsync(() async {
        Transaction shirt = await paid("shirt", -12, lei: -61.18);
        await f.cashcaval("fee", "", -1.5, DateTime(2026, 11, 10, 14));
        await linkTransaction(f.db, await row("fee"), shirt, TransactionLinkType.fee);
        // Everything came back in euros, at a rate that gives more lei than were paid.
        return [shirt, await row("fee"), await paid("back", 12, lei: 63)];
      }))!;
      await pumpExternalApp(
        tester,
        Scaffold(body: LinkedCard(target: rows.first, linked: rows.skip(1).toList(), onOpen: (_) {})),
        textScale: textScale,
      );
      await settle(tester);
      List<String> shown = [
        for (Element e in find.byType(TextFont).evaluate()) (e.widget as TextFont).text,
      ];
      expect(shown, containsAll([
        "Paid 61.18 RON · fees 1.50 RON · back 63 RON · net -0.32 RON",
        "Exchange difference +1.82 RON",
      ]));
      expect(shown, isNot(contains("More came back than was paid")));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(Container());
      // The database ends its streams with a timer.
      await tester.pump(const Duration(seconds: 1));
    });
  }

  group("goals and loans", () {
    setUp(open);
    tearDown(() => f.tearDown());

    late AllWallets wallets;
    // Adds a loan of 100 dollars that the user borrowed, or a savings goal of 100 dollars.
    Future<Objective> objective({required bool isLoan}) async {
      await f.db.into(f.db.wallets).insert(WalletsCompanion.insert(
          walletPk: const Value("dollars"), name: "Dollars", order: 9, currency: const Value("usd")));
      List<TransactionWallet> list = await f.db.getAllWallets();
      wallets = AllWallets(list: list, indexedByPk: {for (TransactionWallet w in list) w.walletPk: w});
      await f.db.into(f.db.objectives).insert(ObjectivesCompanion.insert(
            objectivePk: const Value("o"),
            name: "Trip",
            amount: 100,
            order: 0,
            walletFk: const Value("dollars"),
            type: Value(isLoan ? ObjectiveType.loan : ObjectiveType.goal),
            income: const Value(false),
          ));
      return f.db.getObjectiveInstance("o");
    }

    Future<void> assign(String pk, {required bool isLoan}) async => f.db.into(f.db.transactions).insertOnConflictUpdate(
        (await row(pk)).copyWith(
            objectiveFk: Value(isLoan ? null : "o"), objectiveLoanFk: Value(isLoan ? "o" : null)));

    for (bool isLoan in [false, true]) {
      test("a ${isLoan ? "loan" : "goal"} of 100 dollars is reached with 100 dollars, whatever they cost", () async {
        Objective o = await objective(isLoan: isLoan);
        // The bank took 430 lei for 100 dollars, which are worth 450 today.
        await paid("payment", -100, lei: -430, currency: "usd");
        await assign("payment", isLoan: isLoan);
        expect(await isObjectiveReached(wallets, o), isTrue);
        expect(await f.db.watchTotalTowardsObjective(wallets, o).first, closeTo(-450, 1e-6));
        await setTransactionCurrency(
            f.db, await row("payment"), currencyOfTransaction(await row("payment"))!.withOriginalAmount(-99));
        expect(await isObjectiveReached(wallets, o), isFalse);
        // A payment that is still due counts the same way.
        Transaction due = (await paid("due", -1, lei: -4, currency: "usd"))
            .copyWith(paid: false, objectiveFk: Value(isLoan ? null : "o"), objectiveLoanFk: Value(isLoan ? "o" : null));
        expect(await isObjectiveReached(wallets, o, stillDue: due), isTrue);
      });
    }

    test("the total of the Loans page comes to nothing with it", () async {
      await objective(isLoan: true);
      await paid("payment", -100, lei: -430, currency: "usd");
      await assign("payment", isLoan: true);
      TotalWithCount total = await f.db.watchLoansPageTotal(allWallets: wallets).first;
      expect(total.total, closeTo(0, 1e-6));
      expect(total.count, 1);
    });
  });
}

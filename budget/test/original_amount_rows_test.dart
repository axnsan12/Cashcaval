import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/compositeTransactionPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadDatedRates;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart' show snackbarKey;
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

  tearDown(() => currentDatedRates = DatedRates.empty());

  // One euro is five lei, on every day.
  Future<void> setRates(FinanceDatabase db) async {
    appStateSettings["cachedCurrencyExchange"] = {"eur": 1.0, "ron": 5.0};
    currentDatedRates = await loadDatedRates(db);
  }

  // Opens the fixture with one payment in euros, two days ago, and one in lei, yesterday.
  Future<(MatchingFixture, String, String)> open(WidgetTester tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    return dbWork(tester, () async {
      await setRates(f.db);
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
  testWidgets("Add opens with the amount at the rate of the day", (tester) async {
    var (f, eur, _) = await open(tester);
    ExternalTransaction x = await dbWork(
        tester, () async => (await f.db.externalAccountsDao.getTransaction(eur))!);
    await pumpAndRun(tester,
        (context) => runReviewRowAction(context, ReviewRowAction.add, x, f.account));
    expect(find.byType(AddTransactionPage), findsOneWidget);
    Transaction draft = tester
        .widget<AddTransactionPage>(find.byType(AddTransactionPage))
        .fromExternalTransaction!
        .template;
    expect([draft.amount, draft.income], [-60, false]);
    // The banner gives what the bank said, and that the rest is an estimate, in the app's text color.
    RichText line = tester.widget<RichText>(find.descendant(
      of: find.byKey(const ValueKey("external-add-banner")),
      matching: find.byWidgetPredicate((w) =>
          w is RichText && RegExp("−12.00 EUR · ≈.−.*60.00").hasMatch(w.text.toPlainText())),
    ));
    TextSpan styled = (line.text as TextSpan).children!.single as TextSpan;
    expect(styled.style!.color,
        getColor(tester.element(find.byKey(const ValueKey("external-add-banner"))), "black"));
  });

  testWidgets("Add says so when there is no exchange rate", (tester) async {
    var (f, eur, _) = await open(tester);
    appStateSettings["cachedCurrencyExchange"] = {"ron": 5.0};
    ExternalTransaction x = await dbWork(
        tester, () async => (await f.db.externalAccountsDao.getTransaction(eur))!);
    await pumpAndRun(tester,
        (context) => runReviewRowAction(context, ReviewRowAction.add, x, f.account));
    expect(find.byType(AddTransactionPage), findsNothing);
    expect(find.text("No exchange rate for EUR"), findsOneWidget);
    await dismissSnackbars(tester);
  });

  test("a selection, a transfer and a refund use the amount at the rate of the day", () async {
    MatchingFixture f = MatchingFixture();
    await f.setUp(matchFrom: daysAgo(60));
    addTearDown(f.tearDown);
    await setRates(f.db);
    await f.cashcaval("book", "Bookshop", -100, daysAgo(9));
    await f.notify([
      euros(daysAgo(2), -12, "BOOKNOOK LISBOA"),
      euros(daysAgo(3), -6.8, "METRO LISBOA"),
      euros(daysAgo(1), 4, "BOOKNOOK REFUND"),
    ]);
    Future<String> pk(String text) async => (await f.external(text)).externalTransactionPk;
    Future<double> amountOf(String? transaction) async =>
        (await f.db.tryGetTransactionFromPk(transaction!))!.amount;
    expect(await amountOf(await quickAddExternal(f.db, await pk("BOOKNOOK LISBOA"), categoryPk: "food")), -60);
    expect(await amountOf(await transferWithWallet(f.db, await pk("METRO"), otherWalletPk: "cash")), -34);
    expect(await amountOf(await addRefundAndLink(f.db, await pk("REFUND"), "book")), 20);
  });

  testWidgets("a refund for several items has what the payment is worth as its total", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    CompositeItemDraft bought(String name, double amount) => CompositeItemDraft(
        name: name, amount: amount, kind: CompositeItemKind.expense, categoryPk: "food");
    var (String order, ExternalTransaction x) = await dbWork(tester, () async {
      await setRates(f.db);
      String order = (await saveComposite(
        f.db,
        CompositeDraft(
          name: "Online order",
          walletPk: "card",
          date: daysAgo(9),
          items: [bought("Shirt", -100), bought("Jeans", -50)],
        ),
      ))!;
      await f.notify([euros(daysAgo(1), 8, "SHOP REFUND")]);
      return (order, await f.external("REFUND"));
    });
    await pumpAndRun(
      tester,
      (context) => reviewRefundOf(
          context, x, f.account, CashcavalEntryRef(compositePk: order), TransactionLinkType.refund),
    );
    for (String item in ["Shirt", "Jeans"]) {
      await tester.tap(find.text(item).last);
      await settleLong(tester);
    }
    await tapKey(tester, "refund-items-confirm");
    CompositeDraft draft = tester
        .widget<CompositeTransactionPage>(find.byType(CompositeTransactionPage))
        .draft;
    expect([draft.total, draft.ownTotal], [40, 40]);
  });

  testWidgets("Add on a selection says which currencies have no exchange rate", (tester) async {
    var (f, eur, ron) = await open(tester);
    appStateSettings["cachedCurrencyExchange"] = {"ron": 5.0};
    currentDatedRates = DatedRates.empty();
    await dbWork(tester, () => f.db.into(f.db.associatedTitles).insert(AssociatedTitlesCompanion.insert(
        title: "Paypoint", categoryFk: "food", order: 0, isExactMatch: const Value(false))));
    List<(ExternalTransaction, ExternalAccount)> rows = await dbWork(tester, () async => [
          for (String pk in [eur, ron])
            ((await f.db.externalAccountsDao.getTransaction(pk))!, f.account),
        ]);
    await pumpAndRun(tester, (context) => reviewAddSeveral(context, rows));
    expect([for (SnackbarMessage m in snackbarKey.currentState!.currentQueue) m.title],
        ["Added 1 transaction", "No exchange rate for EUR"]);
    await dismissSnackbars(tester);
  });

  group("once the bank gives the amount,", () {
    late MatchingFixture f;
    setUp(() async {
      f = MatchingFixture();
      await f.setUp(matchFrom: daysAgo(60));
      await setRates(f.db);
    });
    tearDown(() => f.tearDown());

    Future<List<(String, double)>> legs() async => [
          for (Transaction t in await f.db.select(f.db.transactions).get()) (t.walletFk, t.amount),
        ]..sort((a, b) => a.$1.compareTo(b.$1));

    // Records a withdrawal in euros as a transfer to `wallet`, and imports its statement.
    Future<String> withdraw(String wallet, {double? otherAmount}) async {
      await f.notify([euros(daysAgo(3), -12, "ATM LISBOA")]);
      String pk = (await f.external("ATM")).externalTransactionPk;
      await transferWithWallet(f.db, pk, otherWalletPk: wallet, otherAmount: otherAmount);
      await f.statement([
        MatchingFixture.row(daysAgo(3), -60.48, "ATM LISBOA",
            originalAmount: -12, originalCurrency: "EUR"),
      ], daysAgo(10), daysAgo(1));
      expect((await loadReviewQueue(f.db, f.account)).conflicts.single.kind, ExternalConflict.amountsDiffer);
      return pk;
    }

    test("a transaction added at the estimate takes the bank's amount, up to 5 % off", () async {
      await f.notify([euros(daysAgo(3), -12, "BOOKNOOK LISBOA")]);
      String pk = (await f.external("BOOKNOOK")).externalTransactionPk;
      await quickAddExternal(f.db, pk, categoryPk: "food");
      expect(await legs(), [("card", -60)]);
      // The bank says nothing about euros.
      await f.statement([MatchingFixture.row(daysAgo(3), -62.70, "BOOKNOOK LISBOA")], daysAgo(10), daysAgo(1));
      ReviewQueue queue = await loadReviewQueue(f.db, f.account);
      expect(queue.unmatched, isEmpty);
      expect(queue.conflicts.single.kind, ExternalConflict.amountsDiffer);
      await useBankAmount(f.db, pk);
      expect(await legs(), [("card", -62.70)]);
    });

    test("Use Bank Amount takes both legs of a transfer along", () async {
      String pk = await withdraw("cash");
      expect(await legs(), [("card", -60), ("cash", 60)]);
      await useBankAmount(f.db, pk);
      expect(await legs(), [("card", -60.48), ("cash", 60.48)]);
      expect((await loadReviewQueue(f.db, f.account)).conflicts, isEmpty);
    });

    test("a leg in another currency, or with a bank row of its own, keeps its amount", () async {
      await useBankAmount(f.db, await withdraw("euro", otherAmount: 12));
      expect(await legs(), [("card", -60.48), ("euro", 12)]);

      await f.tearDown();
      f = MatchingFixture();
      await f.setUp(matchFrom: daysAgo(60));
      await setRates(f.db);
      ExternalAccount cash = await f.db.externalAccountsDao.createAccount(
          walletPk: "cash",
          currency: "ron",
          name: "Cash box",
          kind: ExternalAccountKind.other,
          matchFrom: daysAgo(60));
      ExternalSource source = await f.db.externalAccountsDao
          .sourceOfKind(cash.externalAccountPk, ExternalSourceKind.manual, label: "Manual");
      String pk = await withdraw("cash");
      Transaction leg = (await f.db.select(f.db.transactions).get())
          .singleWhere((t) => t.walletFk == "cash");
      await ExternalImporter(f.db).apply(ExternalImportRequest(
        accountPk: cash.externalAccountPk,
        sourcePk: source.externalSourcePk,
        rows: [MatchingFixture.row(daysAgo(3), 60, "DEPOSIT")],
      ));
      ExternalTransaction deposit = (await f.db.select(f.db.externalTransactions).get())
          .singleWhere((x) => x.externalAccountFk == cash.externalAccountPk);
      await linkExternal(f.db, deposit.externalTransactionPk,
          CashcavalEntryRef(transactionPk: leg.transactionPk));
      await useBankAmount(f.db, pk);
      expect(await legs(), [("card", -60.48), ("cash", 60)]);
    });
  });

  test("the balance check counts a transaction added at an estimate as the bank's", () async {
    MatchingFixture f = MatchingFixture();
    await f.setUp(matchFrom: daysAgo(60));
    addTearDown(f.tearDown);
    await setRates(f.db);
    await f.db.externalAccountsDao
        .updateAccount(f.account.copyWith(shownBalanceMode: ExternalShownBalanceMode.balance));
    f.account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
    Future<void> balance(double amount, DateTime at) => f.db.into(f.db.externalBalances).insert(
          ExternalBalancesCompanion.insert(
            externalAccountFk: f.accountPk,
            type: ExternalBalanceType.reading,
            amount: amount,
            referenceDate: at,
            enteredByUser: const Value(true),
          ),
        );
    await f.cashcaval("opening", "Opening", 500, daysAgo(20));
    await f.db.externalAccountsDao.saveSlate(
        accountPk: f.accountPk,
        type: ExternalBalanceType.reading,
        amount: 500,
        referenceDate: daysAgo(15));
    await f.notify([euros(daysAgo(5), -12, "BOOKNOOK LISBOA")]);
    await quickAddExternal(f.db, (await f.external("BOOKNOOK")).externalTransactionPk,
        categoryPk: "food");
    // Typed by mistake, for the same amount and two days earlier.
    await f.cashcaval("wrong", "Typed by mistake", -60, daysAgo(7));
    await balance(440, daysAgo(1));
    BalanceCheck check = (await loadBalanceCheck(f.db, f.account)).check;
    expect(check.difference, closeTo(60, 1e-9));
    expect([for (BalanceCandidate c in check.explanations.single) (c.kind, c.entryKey)],
        [(BalanceCandidateKind.notAtBank, "t:wrong")]);
    // Both sides agreed until the day before it. The way there leads across the estimated payment.
    expect(dayOfTime(check.anchor!), daysAgo(8));
  });

  test("a payment that waits for the next statement waits without an amount too", () async {
    MatchingFixture f = MatchingFixture();
    await f.setUp(matchFrom: daysAgo(60));
    addTearDown(f.tearDown);
    await setRates(f.db);
    await f.db.externalAccountsDao
        .updateAccount(f.account.copyWith(shownBalanceMode: ExternalShownBalanceMode.balance));
    f.account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
    await f.cashcaval("opening", "Opening", 100, daysAgo(20));
    await f.cashcaval("shop", "Paypoint", -30, daysAgo(10));
    await f.notify([euros(daysAgo(6), -12, "BOOKNOOK LISBOA")]);
    ExternalTransaction x = await f.external("BOOKNOOK");
    await quickAddExternal(f.db, x.externalTransactionPk, categoryPk: "food");
    await ExternalImporter(f.db).apply(ExternalImportRequest(
      accountPk: f.accountPk,
      sourcePk: f.statements.externalSourcePk,
      rows: [MatchingFixture.row(daysAgo(10), -30, "PAYPOINT", booked: daysAgo(9))],
      periodStart: daysAgo(30),
      periodEnd: daysAgo(5),
      complete: true,
      totals: const ImportTotals(openingBalance: 100, closingBalance: 70),
    ));
    StatementCheckpoint checkpoint = (await loadBalanceCheck(f.db, f.account)).checkpoints.single;
    expect([checkpoint.point.waiting, checkpoint.agrees], [[x.externalTransactionPk], true]);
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

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/external/balanceForm.dart';
import 'package:budget/pages/external/balanceHistoryPage.dart';
import 'package:budget/pages/external/balanceLineRow.dart';
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/typedTransactionSheet.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/decisions.dart' show linkExternal, rejectCandidate;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/scannedDays.dart';
import 'package:budget/struct/external/slateHints.dart';
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/balanceCheckCard.dart';
import 'package:budget/widgets/balanceNumbersCard.dart' show AccountColorDot;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart' show settleIo, appears;
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart' show loadAppFonts;

// Balances that Cashcaval's transactions check, from the database to the screens (docs/features/balance-checks.md §2, §5
// and BC-03). Data is invented.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  // An account of the wallet "savings", kept by hand: 500.00 in, then nine purchases, and one more after the balance.
  Future<ExternalAccount> wallet(MatchingFixture f, {double? balance, int daysBefore = 20}) async {
    ExternalAccount account = await f.db.externalAccountsDao.createAccount(
      walletPk: "savings",
      currency: "ron",
      name: "Wallet",
      kind: ExternalAccountKind.other,
    );
    await f.cashcaval("machine", "Cash machine", 500, daysAgo(60).add(const Duration(hours: 10)),
        wallet: "savings");
    for (int i = 0; i < 9; i++) {
      await f.cashcaval("c$i", i.isEven ? "Corner Bakery" : "Farmers market", i.isEven ? -11.5 : -34,
          daysAgo(57 - i * 3).add(const Duration(hours: 9)),
          wallet: "savings");
    }
    await f.cashcaval("late", "Farmers market", -42, daysAgo(10).add(const Duration(hours: 10)), wallet: "savings");
    if (balance != null) {
      await f.db.externalAccountsDao.saveReading(
        accountPk: account.externalAccountPk,
        amount: balance,
        referenceDate: daysAgo(daysBefore).add(const Duration(hours: 19, minutes: 30)),
      );
    }
    return account;
  }

  Finder byKey(String key) => find.byKey(ValueKey(key));
  Finder inKey(String key, String text) => find.descendant(
        of: byKey(key),
        matching: find.textContaining(text, findRichText: true),
      );

  group("a payment that waits for review", () {
    late MatchingFixture f;
    DateTime at(int days) => daysAgo(days).add(const Duration(hours: 12));
    setUp(() async {
      f = MatchingFixture();
      await f.setUp(matchFrom: daysAgo(60), autoLink: false);
      await f.cashcaval("start", "Salary", 1000, at(12));
      await f.db.externalAccountsDao.saveReading(accountPk: f.accountPk, amount: 1000, referenceDate: at(10));
    });
    tearDown(() => f.tearDown());

    Future<BalanceCheckData> load() async =>
        loadBalanceCheck(f.db, (await f.db.externalAccountsDao.getAccount(f.accountPk))!);
    Future<(BalanceCheckKind, double?)> card() async {
      BalanceCheck check = (await load()).check;
      return (check.kind, check.lines!.expected);
    }

    test("counts once, before and after the user confirms it", () async {
      await f.cashcaval("lunch", "Lunch", -50, at(3));
      await f.cashcaval("taxi", "Taxi", -20, at(2));
      await f.notify([MatchingFixture.row(at(3), -50, "Bistro")]);
      await f.run();
      expect((await f.matchOf("Bistro"))!.kind, ExternalMatchKind.suggested);
      expect(await card(), (BalanceCheckKind.ok, 930));
      await linkExternal(
          f.db, (await f.external("Bistro")).externalTransactionPk, CashcavalEntryRef(transactionPk: "lunch"));
      await f.run();
      expect(await card(), (BalanceCheckKind.ok, 930));
    });

    test("counts once on a balance that the user types meanwhile", () async {
      await f.cashcaval("lunch", "Lunch", -50, at(3));
      await f.cashcaval("taxi", "Taxi", -20, at(3));
      await f.notify([MatchingFixture.row(at(3), -50, "Bistro")]);
      await f.run();
      await f.db.externalAccountsDao.saveReading(accountPk: f.accountPk, amount: 930, referenceDate: at(1));
      BalanceLine line = (await load()).reconciler.lines.lines.last;
      expect((line.status, line.byCashcaval, line.entries.length), (BalanceLineStatus.matches, true, 2));
      expect(await card(), (BalanceCheckKind.ok, 930));
    });

    test("counts once together with its fee, on the card and on a later balance", () async {
      await f.cashcaval("in", "To savings", 200, at(3), wallet: "savings", category: "0");
      await f.cashcaval("out", "To savings", -200, at(3), category: "0", paired: "in");
      await f.cashcaval("fee", "Transfer fee", -1.5, at(3), category: "fees");
      await (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals("fee"))).write(
          TransactionsCompanion(linkedTransactionFk: Value("out"), linkType: Value(TransactionLinkType.fee)));
      await f.cashcaval("taxi", "Taxi", -20, at(3));
      await f.notify([MatchingFixture.row(at(3), -201.5, "EASYPAY TRANSFER")]);
      await linkExternal(
          f.db, (await f.external("EASYPAY")).externalTransactionPk, CashcavalEntryRef(transactionPk: "out"));
      await f.run();
      expect(await card(), (BalanceCheckKind.ok, 778.5));
      await f.db.externalAccountsDao.saveReading(accountPk: f.accountPk, amount: 778.5, referenceDate: at(1));
      BalanceLine line = (await load()).reconciler.lines.lines.last;
      expect((line.status, line.byCashcaval, line.entries.length), (BalanceLineStatus.matches, true, 3));
      expect(await card(), (BalanceCheckKind.ok, 778.5));
    });

    test("counts by itself once the user rejects the suggestion", () async {
      await f.cashcaval("lunch", "Lunch", -50, at(3));
      await f.cashcaval("taxi", "Taxi", -20, at(2));
      await f.notify([MatchingFixture.row(at(3), -50, "Bistro")]);
      await f.run();
      await rejectCandidate(
          f.db, (await f.external("Bistro")).externalTransactionPk, CashcavalEntryRef(transactionPk: "lunch"));
      // Also before the next match run replaces the suggestion.
      expect(await card(), (BalanceCheckKind.difference, 880));
      await f.run();
      expect(await card(), (BalanceCheckKind.difference, 880));
    });

    test("counts once when the matching combines entries or bank transactions", () async {
      await f.cashcaval("soup", "Soup", -31, at(3));
      await f.cashcaval("cake", "Cake", -19.5, at(3));
      await f.cashcaval("trip", "Trip", -77, at(4));
      await f.cashcaval("taxi", "Taxi", -20, at(2));
      await f.notify([
        MatchingFixture.row(at(3), -50.5, "Bistro"),
        MatchingFixture.row(at(4), -44, "Railway"),
        MatchingFixture.row(at(4), -33, "Hostel"),
      ]);
      await f.run();
      expect((await f.matchOf("Bistro"))!.kind, ExternalMatchKind.splitSuggested);
      expect((await f.matchOf("Railway"))!.kind, ExternalMatchKind.groupSuggested);
      expect(await card(), (BalanceCheckKind.ok, 852.5));
    });
  });

  group("what the sources cover", () {
    late MatchingFixture f;
    late DateTime start;
    setUp(() async {
      f = MatchingFixture();
      await f.setUp();
      start = DateTime(2026, 12, 1);
      ExternalAccountsDao dao = f.db.externalAccountsDao;
      await dao.deleteSlate(firstSlateKey(f.accountPk));
      await dao.updateAccount(f.account.copyWith(shownBalanceMode: ExternalShownBalanceMode.balance));
      f.account = (await dao.getAccount(f.accountPk))!;
      await f.cashcaval("open", "Opening", 1000, DateTime(2026, 11, 1));
      await f.cashcaval("lunch", "Lunch", -40, DateTime(2026, 12, 5, 13));
      await dao.saveReading(accountPk: f.accountPk, amount: 1000, referenceDate: slateEndOf(DateTime(2026, 11, 30)));
      await dao.saveReading(accountPk: f.accountPk, amount: 960, referenceDate: DateTime(2026, 12, 10, 18));
    });
    tearDown(() => f.tearDown());

    // Whether Cashcaval's transactions decide the line of Dec 10. They explain it, and no source has the lunch.
    Future<(BalanceLineStatus, bool)> last() async {
      BalanceCheckData data = await loadBalanceCheck(f.db, f.account, now: DateTime(2026, 12, 12, 12));
      BalanceLine line = data.reconciler.lines.lines.last;
      return (line.status, line.byCashcaval);
    }

    const (BalanceLineStatus, bool) byCashcaval = (BalanceLineStatus.matches, true);
    const (BalanceLineStatus, bool) byBank = (BalanceLineStatus.differs, false);

    test("nothing, without a source", () async {
      expect(await last(), byCashcaval);
    });

    test("nothing, with notifications", () async {
      await f.notify([MatchingFixture.row(DateTime(2026, 12, 6), -12, "OTHER")]);
      expect(await last(), byCashcaval);
    });

    test("the days of a statement", () async {
      await f.statement([MatchingFixture.row(DateTime(2026, 12, 6), -12, "OTHER")], start, DateTime(2026, 12, 9));
      expect(await last(), byCashcaval);
      await f.statement(
          [MatchingFixture.row(DateTime(2026, 12, 20), -8, "MORE")], DateTime(2026, 12, 10), DateTime(2026, 12, 31));
      expect(await last(), byBank);
    });

    test("a statement that isn't marked as complete doesn't count", () async {
      await ExternalImporter(f.db).apply(ExternalImportRequest(
        accountPk: f.accountPk,
        sourcePk: f.statements.externalSourcePk,
        rows: [MatchingFixture.row(DateTime(2026, 12, 6), -12, "OTHER")],
        periodStart: start,
        periodEnd: DateTime(2026, 12, 31),
      ));
      expect(await last(), byCashcaval);
    });

    test("the days that the bank connection fetched, and two more", () async {
      ExternalSource bank =
          await f.db.externalAccountsDao.sourceOfKind(f.accountPk, ExternalSourceKind.psd2, label: "Bank");
      Future<void> fetch(DateTime until) => ExternalImporter(f.db).apply(ExternalImportRequest(
            accountPk: f.accountPk,
            sourcePk: bank.externalSourcePk,
            rows: [MatchingFixture.row(DateTime(2026, 12, 6), -12, "OTHER")],
            periodStart: start,
            periodEnd: until,
          ));
      await fetch(DateTime(2026, 12, 7, 14));
      expect(await last(), byCashcaval);
      // The next update finds nothing new, so it stores no import.
      await f.db.externalAccountsDao.recordSourceRun(bank.externalSourcePk,
          status: ExternalSourceStatus.active, at: DateTime(2026, 12, 8, 14));
      expect(await last(), byBank);
      // One that failed read nothing.
      await f.db.externalAccountsDao.saveReading(
          accountPk: f.accountPk, amount: 960, referenceDate: DateTime(2026, 12, 11, 18));
      await f.db.externalAccountsDao.recordSourceRun(bank.externalSourcePk,
          status: ExternalSourceStatus.needsAttention, errorCode: "HTTP_500", at: DateTime(2026, 12, 11, 14));
      expect((await last()).$2, isTrue);
    });

    test("the days that an app scan read in full", () async {
      ExternalAccountsDao dao = f.db.externalAccountsDao;
      ExternalSource scan = await dao.sourceOfKind(f.accountPk, ExternalSourceKind.scan, label: "App scan");
      Future<void> read(DateTime from, DateTime to, {DateTime? until}) => dao.setSourceConfig(
          scan.externalSourcePk,
          scannedDaysKey,
          ScannedDays.none.including([
            for (DateTime d = from; !d.isAfter(to); d = addDays(d, 1)) d,
          ], until: until).toConfig());
      await read(start, DateTime(2026, 12, 9));
      expect(await last(), byCashcaval);
      await read(start, DateTime(2026, 12, 9), until: DateTime(2026, 12, 10, 20));
      expect(await last(), byBank);
      await read(start, DateTime(2026, 12, 10));
      expect(await last(), byBank);
    });
  });

  for (double scale in [1.0, 1.3]) {
    testWidgets("the first balance has its calculation and what can settle it, at text scale $scale", (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      appStateSettings[slateIntroSeenSetting] = true;
      ExternalAccount account = await dbWork(tester, () => wallet(f, balance: 295));
      String pk = (await dbWork(tester, () => f.db.select(f.db.externalBalances).get()))
          .firstWhere((b) => b.externalAccountFk == account.externalAccountPk)
          .externalBalancePk;
      await pumpAndPush(tester, BalanceHistoryPage(externalAccountPk: account.externalAccountPk),
          textScale: scale, size: const Size(360, 1000));
      await settleIo(tester, until: appears(byKey("balance-history-" + pk)));
      // The history shows the line itself, with its day.
      expect(find.byType(BalanceLineRow), findsOneWidget);
      expect(inKey("balance-history-" + pk, "+11.50 • 10 transactions • since ${balanceDayText(daysAgo(60))}"),
          findsOneWidget);
      expect(inKey("balance-history-" + pk, balanceDayText(daysAgo(20))), findsOneWidget);

      await tapKey(tester, "balance-history-" + pk);
      expect(find.byType(BalanceLineSheet), findsOneWidget);
      expect(tester.takeException(), isNull);
      Finder sheet = find.byType(BalanceLineSheet);
      Finder shows(String text) =>
          find.descendant(of: sheet, matching: find.textContaining(text, findRichText: true));
      expect(shows("Before ${balanceDayText(daysAgo(60))}"), findsOneWidget);
      expect(shows("2 earlier transactions"), findsOneWidget);
      expect(shows("Farmers market, "), findsNWidgets(4));
      expect(shows("306.50"), findsOneWidget);
      expect(shows("295.00"), findsOneWidget);
      expect(inKey("balance-line-difference", "11.50"), findsOneWidget);
      expect(inKey("balance-line-correct", "Correct "), findsOneWidget);
      expect(inKey("balance-line-correct", "11.50"), findsOneWidget);
      expect(find.descendant(of: byKey("balance-line-correct"), matching: find.byType(AccountColorDot)),
          findsOneWidget);
      // The offers of a line that the bank's transactions decide aren't there.
      expect(byKey("balance-line-insert"), findsNothing);
      expect(byKey("balance-line-slate"), findsNothing);
      List<String> order = ["balance-line-correct", "balance-line-add", "balance-line-change", "balance-line-delete"];
      List<double> places = [for (String key in order) tester.getTopLeft(byKey(key)).dy];
      expect(places, [...places]..sort());

      await tapKey(tester, "balance-line-correct");
      expect(find.byType(CleanSlateSheet), findsOneWidget);
      expect((tester.state(find.byType(CleanSlateSheet)) as BalanceFormState).amount.text, "295.00");
      expect(inKey("slate-effect-correction", "11.50"), findsOneWidget);
      await tapKey(tester, "slate-save");
      // The clean slate is the first balance now, and says how much lies before it.
      BalanceCheckData data = await dbWork(tester, () => loadBalanceCheck(f.db, account));
      expect(data.check.allMatch, isTrue);
      expect(find.textContaining("Correction −11.50 • 10 transactions before"), findsOneWidget);
    });
  }

  testWidgets("Add a Missing Transaction opens the add page with what is missing", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    ExternalAccount account = await dbWork(tester, () => wallet(f, balance: 295));
    await pumpAndPush(tester, BalanceHistoryPage(externalAccountPk: account.externalAccountPk),
        size: const Size(360, 1000));
    await settleIo(tester, until: appears(find.byType(BalanceLineRow)));
    await tester.tap(find.byType(BalanceLineRow));
    await settleLong(tester);
    await tester.tap(byKey("balance-line-add"));
    await settleIo(tester, until: appears(find.byType(AddTransactionPage)));
    AddTransactionPage page = tester.widget(find.byType(AddTransactionPage));
    expect((page.selectedAmount, page.selectedWallet!.walletPk), (-11.5, "savings"));
    // The last whole day before the balance.
    expect(page.selectedDate, daysAgo(21).add(const Duration(hours: 12)));
  });

  testWidgets("with a source, the sheet also offers to insert what the next statement will list", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    ExternalAccount account = await dbWork(tester, () async {
      ExternalAccount account = await wallet(f, balance: 295);
      await f.db.externalAccountsDao
          .sourceOfKind(account.externalAccountPk, ExternalSourceKind.notification, label: "Notifications");
      return account;
    });
    await pumpAndPush(tester, BalanceHistoryPage(externalAccountPk: account.externalAccountPk),
        textScale: 1.3, size: const Size(360, 1200));
    await settleIo(tester, until: appears(find.byType(BalanceLineRow)));
    await tester.tap(find.byType(BalanceLineRow));
    await settleLong(tester);
    expect(tester.takeException(), isNull);
    expect(inKey("balance-line-insert", "Insert a Bank Transaction"), findsOneWidget);
    await tapKey(tester, "balance-line-insert");
    expect(find.byType(TypedTransactionSheet), findsOneWidget);
    expect(find.text("11.50"), findsOneWidget);
  });

  testWidgets("the card, the history and the list of bank transactions agree", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    ExternalAccount account = await dbWork(tester, () async {
      ExternalAccount account = await wallet(f, balance: 306.5);
      // A second balance that Cashcaval's transactions explain as well.
      await f.db.externalAccountsDao.saveReading(
        accountPk: account.externalAccountPk,
        amount: 264.5,
        referenceDate: daysAgo(5).add(const Duration(hours: 12)),
      );
      return account;
    });
    for (Widget page in [
      BalanceHistoryPage(externalAccountPk: account.externalAccountPk),
      ExternalTransactionsPage(account: account),
      Scaffold(body: SingleChildScrollView(child: BalanceCheckCard(account: account))),
    ]) {
      await pumpAndRun(tester, (context) async => pushRoute(context, page), size: const Size(360, 1200));
      await settleIo(tester);
      expect(tester.takeException(), isNull);
      if (page is Scaffold) {
        expect(find.text("Balance matches"), findsOneWidget);
        expect(byKey("balance-card-transactions"), findsNothing);
        expect(byKey("balance-lines-off"), findsNothing);
      } else {
        expect(find.textContaining("Matches • 1 transaction • since "), findsOneWidget);
        expect(find.textContaining("Matches • 10 transactions • since "), findsOneWidget);
      }
      await tester.pumpWidget(Container());
      await settleLong(tester, rounds: 4);
    }
  });
}

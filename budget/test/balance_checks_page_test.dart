import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/external/balanceChecksPage.dart';
import 'package:budget/pages/external/recordBalanceSheet.dart';
import 'package:budget/struct/external/balanceDue.dart';
import 'package:budget/struct/external/completeDays.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/slateHints.dart';
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/balanceCheckCard.dart' show balanceDayText;
import 'package:budget/widgets/balanceDueMark.dart' show balanceDueDayText;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/check_input.dart' show checkDataOf;
import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart' show appears, disappears, settleIo;
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart' show loadAppFonts;

// The Balance Checks page (docs/features/balance-checks.md, BC-07 and BC-08). Data is invented.

void main() {
  // The bank reported a purchase of 50.00 that Cashcaval lacks. A tram ticket is too new for the bank's last balance.
  test("Add Transaction takes the difference that the card shows", () {
    BalanceCheckData data = checkDataOf(
      BalanceCheckInput(
        shown: ShownBalance(
            mode: ExternalShownBalanceMode.balance, appliesTo: 0, includesPendingSetting: true),
        balances: [
          BalanceRowInput(
              key: "b", type: ExternalBalanceType.reading, amount: 950, referenceDate: DateTime(2026, 12, 10, 9), enteredByUser: true),
        ],
        cashcaval: [
          CashcavalRowInput(key: "salary", entryKey: "t:salary", amount: 1000, date: DateTime(2026, 12, 1, 9)),
          CashcavalRowInput(key: "tram", entryKey: "t:tram", amount: -5, date: DateTime(2026, 12, 11, 9)),
        ],
        complete: CompleteDays.always,
        hasSource: true,
      ),
      now: DateTime(2026, 12, 12, 9),
    );
    expect((data.check.difference, data.check.differenceToExplain), (-45, -50));
    expect(missingForDifference(data).amount, -50);
  });

  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  Finder byKey(String key) => find.byKey(ValueKey(key));
  Finder inKey(String key, String text) => find.descendant(
        of: byKey(key),
        matching: find.textContaining(text, findRichText: true),
      );
  DateTime at(int days, [int hour = 9]) => daysAgo(days).add(Duration(hours: hour));

  Future<ExternalAccount> link(MatchingFixture f, String walletPk, String name) => f.db.externalAccountsDao
      .createAccount(walletPk: walletPk, currency: "ron", name: name, kind: ExternalAccountKind.other);
  Future<void> read(MatchingFixture f, String accountPk, double amount, int days) =>
      f.db.externalAccountsDao.saveReading(accountPk: accountPk, amount: amount, referenceDate: at(days));

  // Card shows available credit with a limit of 5,000.00 and is due in 11 days. Savings has been due for 31 days, and
  // matches. Cash has been due for 13 days, and is 11.50 off. Pending reimbursements has no balance.
  Future<void> fill(MatchingFixture f) async {
    ExternalAccountsDao dao = f.db.externalAccountsDao;
    for (ExternalSource source in [f.notifications, f.statements]) {
      await dao.removeSource(source.externalSourcePk);
    }
    await dao.updateAccount(
        (await dao.getAccount(f.accountPk))!.copyWith(shownBalanceMode: ExternalShownBalanceMode.availableCredit));
    await dao.saveOffset(accountPk: f.accountPk, effectiveFrom: daysAgo(100), amount: 5000);
    await f.cashcaval("shoes", "Shoes", -1000, at(40));
    await f.cashcaval("fuel", "Fuel", -229.80, at(1));
    await read(f, f.accountPk, 4000, 3);

    ExternalAccount meridian = await link(f, "savings", "Meridian");
    await dao.updateAccount(meridian.copyWith(institution: const Value("Meridian Bank")));
    await f.cashcaval("fund", "Fund", 8240.15, at(60), wallet: "savings");
    await read(f, meridian.externalAccountPk, 8240.15, 45);

    ExternalAccount wallet = await link(f, "cash", "Wallet");
    await f.cashcaval("cash", "Withdrawal", 306.50, at(50), wallet: "cash");
    await f.cashcaval("market", "Market", -42, at(2), wallet: "cash");
    await read(f, wallet.externalAccountPk, 295, 27);

    await link(f, "pending", "Pocket");
    await f.cashcaval("pocket", "Pocket money", 75, at(20), wallet: "pending");
    for (ExternalAccount a in await dao.getAccounts()) {
      await runMatchingForAccount(f.db, a.externalAccountPk);
    }
  }

  Future<Map<String, String>> keys(MatchingFixture f) async =>
      {
        for (ExternalAccount a in await f.db.externalAccountsDao.getAccounts())
          reviewWallets.indexedByPk[a.walletFk]!.name: a.externalAccountPk,
      };

  Future<Map<String, String>> open(WidgetTester tester, MatchingFixture f, {double textScale = 1}) async {
    await dbWork(tester, () => fill(f));
    Map<String, String> pks = await dbWork(tester, () => keys(f));
    await pumpAndPush(tester, const BalanceChecksPage(), textScale: textScale, size: const Size(360, 1800));
    await settleIo(tester, until: appears(byKey("balance-check-due-" + pks["Pending reimbursements"]!)));
    return pks;
  }

  Future<List<ExternalBalance>> balances(WidgetTester tester, MatchingFixture f, String pk) =>
      dbWorkBehind(
          tester,
          () => (f.db.select(f.db.externalBalances)..where((b) => b.externalAccountFk.equals(pk))).get());

  for (double scale in [1.0, 1.3]) {
    testWidgets("lists the due accounts first, with what the bank should show, at text scale $scale", (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      Map<String, String> pks = await open(tester, f, textScale: scale);
      expect(tester.takeException(), isNull);
      expect(find.text("3 due"), findsOneWidget);
      List<double> places = [
        for (String key in [
          "balance-check-due-" + pks["Savings"]!,
          "balance-check-due-" + pks["Cash"]!,
          "balance-check-due-" + pks["Pending reimbursements"]!,
          "balance-check-later-" + pks["Card"]!,
        ])
          tester.getTopLeft(byKey(key)).dy,
      ];
      expect(places, [...places]..sort());
      void shows(String name, bool due, List<String> texts) {
        for (String text in texts) {
          expect(inKey("balance-check-${due ? "due" : "later"}-" + pks[name]!, text), findsOneWidget, reason: text);
        }
      }

      shows("Savings", true, ["Meridian Bank", "Balance of ${balanceDayText(daysAgo(45))}", "8,240.15"]);
      shows("Cash", true, [
        "Balance of ${balanceDayText(daysAgo(27))} + 1 transaction",
        "253.00",
        "Differs by",
      ]);
      expect(inKey("balance-check-due-" + pks["Cash"]!, "11.50"), findsOneWidget);
      shows("Pending reimbursements", true, ["No balance yet", "75.00"]);
      shows("Card", false, ["in bank app", "3,770.20"]);
      // The amounts and the clocks end where the texts of a card end, and the two buttons are equally wide.
      Rect card = tester.getRect(byKey("balance-check-due-" + pks["Savings"]!));
      expect(tester.getRect(byKey("balance-check-amount-" + pks["Savings"]!)).right,
          moreOrLessEquals(card.right - 13 - 16, epsilon: 0.6));
      Rect clock = tester.getRect(byKey("balance-check-clock-" + pks["Savings"]!));
      expect(clock.right, moreOrLessEquals(card.right - 13 - 16, epsilon: 0.6));
      expect(find.byTooltip("Last checked ${balanceDueDayText(daysAgo(45))}"), findsOneWidget);
      expect(clock.center.dy, moreOrLessEquals(tester.getRect(find.text("Meridian Bank")).center.dy, epsilon: 3 * scale));
      Rect confirm = tester.getRect(byKey("balance-check-confirm-" + pks["Savings"]!));
      Rect other = tester.getRect(byKey("balance-check-other-" + pks["Savings"]!));
      expect(confirm.width, moreOrLessEquals(other.width, epsilon: 0.5));
      expect(confirm.height, moreOrLessEquals(other.height, epsilon: 0.5));
    });

    testWidgets("an answered account stays in its place, at text scale $scale", (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      appStateSettings[slateIntroSeenSetting] = true;
      Map<String, String> pks = await open(tester, f, textScale: scale);
      String meridian = pks["Savings"]!, wallet = pks["Cash"]!;
      double top = tester.getTopLeft(byKey("balance-check-due-$meridian")).dy;

      await tapKey(tester, "balance-check-confirm-$meridian");
      await settleIo(tester, until: appears(byKey("balance-check-answered-$meridian")));
      expect(tester.getTopLeft(byKey("balance-check-answered-$meridian")).dy, top);
      expect(inKey("balance-check-answered-$meridian", "Recorded at"), findsOneWidget);
      expect(find.text("2 due"), findsOneWidget);
      List<ExternalBalance> stored = await balances(tester, f, meridian);
      expect(stored.where((b) => b.type == ExternalBalanceType.reading).map((b) => b.amount), [8240.15, 8240.15]);

      // One that differed keeps saying so.
      await tapKey(tester, "balance-check-confirm-$wallet");
      await settleIo(tester, until: appears(byKey("balance-check-correct-$wallet")));
      expect(inKey("balance-check-answered-$wallet", "Differs by"), findsOneWidget);
      expect(inKey("balance-check-answered-$wallet", "11.50"), findsOneWidget);
      expect(find.text("1 due"), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Undo puts both back where they were.
      await tapKey(tester, "balance-check-undo-$wallet");
      await settleIo(tester, until: appears(byKey("balance-check-due-$wallet")));
      await tapKey(tester, "balance-check-undo-$meridian");
      await settleIo(tester, until: appears(byKey("balance-check-due-$meridian")));
      expect(tester.getTopLeft(byKey("balance-check-due-$meridian")).dy, top);
      expect(find.text("3 due"), findsOneWidget);
      expect((await balances(tester, f, meridian)).where((b) => b.type == ExternalBalanceType.reading), hasLength(1));
    });
  }

  testWidgets("the amount of a card is stored as the bank's app shows it", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    Map<String, String> pks = await open(tester, f);
    String card = pks["Card"]!;
    await tapKey(tester, "balance-check-confirm-$card");
    await settleIo(tester, until: appears(byKey("balance-check-answered-$card")));
    // It stays under Later.
    expect(tester.getTopLeft(byKey("balance-check-answered-$card")).dy, greaterThan(tester.getTopLeft(find.text("Later")).dy));
    ExternalBalance stored = (await balances(tester, f, card))
        .where((b) => b.type == ExternalBalanceType.reading)
        .reduce((a, b) => a.referenceDate.isAfter(b.referenceDate) ? a : b);
    expect(stored.amount, 3770.20);
    BalanceCheckData data = await dbWorkBehind(
        tester, () async => loadBalanceCheck(f.db, (await f.db.externalAccountsDao.getAccount(card))!));
    expect(data.check.kind, BalanceCheckKind.ok);
  });

  testWidgets("another amount can be corrected, and each step taken back", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    appStateSettings[slateIntroSeenSetting] = true;
    Map<String, String> pks = await open(tester, f);
    String meridian = pks["Savings"]!;
    await tapKey(tester, "balance-check-other-$meridian");
    expect(find.byType(RecordBalanceSheet), findsOneWidget);
    await tester.enterText(
        find.descendant(of: byKey("balance-reading-value"), matching: find.byType(EditableText)), "8200");
    await settleLong(tester);
    await tapKey(tester, "balance-reading-save");
    await settleIo(tester, until: appears(byKey("balance-check-answered-$meridian")));
    expect(inKey("balance-check-answered-$meridian", "8,200.00"), findsOneWidget);
    expect(inKey("balance-check-answered-$meridian", "40.15"), findsOneWidget);

    await tapKey(tester, "balance-check-correct-$meridian");
    await tapKey(tester, "slate-save");
    await settleIo(tester, until: appears(find.textContaining("Corrected by")));
    expect(inKey("balance-check-answered-$meridian", "−40.15"), findsOneWidget);
    expect(byKey("balance-check-correct-$meridian"), findsNothing);
    ExternalBalance slate = (await balances(tester, f, meridian)).singleWhere((b) => b.cleanSlate && b.type == ExternalBalanceType.reading);
    expect((await dbWorkBehind(tester, () => f.db.tryGetTransactionFromPk(correctionKey(slate.externalBalancePk))))!.amount,
        closeTo(-40.15, 1e-9));

    // The correction goes first, and then the balance.
    await tapKey(tester, "balance-check-undo-$meridian");
    await settleIo(tester, until: appears(byKey("balance-check-correct-$meridian")));
    expect(await dbWorkBehind(tester, () => f.db.tryGetTransactionFromPk(correctionKey(slate.externalBalancePk))), isNull);
    expect(inKey("balance-check-answered-$meridian", "Differs by"), findsOneWidget);
    await tapKey(tester, "balance-check-undo-$meridian");
    await settleIo(tester, until: appears(byKey("balance-check-due-$meridian")));
    expect((await balances(tester, f, meridian)).where((b) => b.type == ExternalBalanceType.reading), hasLength(1));
  });

  testWidgets("a balance that corrects the account at once is taken back at once", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    appStateSettings[slateIntroSeenSetting] = true;
    Map<String, String> pks = await open(tester, f);
    String wallet = pks["Cash"]!;
    await tapKey(tester, "balance-check-other-$wallet");
    await tester.enterText(
        find.descendant(of: byKey("balance-reading-value"), matching: find.byType(EditableText)), "253");
    await settleLong(tester);
    await tapKey(tester, "balance-reading-correct");
    await tapKey(tester, "slate-save");
    await settleIo(tester, until: appears(find.textContaining("Corrected by")));
    expect(inKey("balance-check-answered-$wallet", "−11.50"), findsOneWidget);
    await tapKey(tester, "balance-check-undo-$wallet");
    await settleIo(tester, until: appears(byKey("balance-check-due-$wallet")));
    expect((await balances(tester, f, wallet)).where((b) => b.type == ExternalBalanceType.reading), hasLength(1));
    expect((await dbWorkBehind(tester, () => loadBalanceCheck(f.db, f.account.copyWith(externalAccountPk: wallet, walletFk: "cash"))))
        .corrections, isEmpty);
  });

  testWidgets("Add Transaction has what is missing", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    Map<String, String> pks = await open(tester, f);
    String wallet = pks["Cash"]!;
    await tapKey(tester, "balance-check-confirm-$wallet");
    await settleIo(tester, until: appears(byKey("balance-check-add-$wallet")));
    await tester.tap(byKey("balance-check-add-$wallet"));
    await settleIo(tester, until: appears(find.byType(AddTransactionPage)));
    AddTransactionPage page = tester.widget(find.byType(AddTransactionPage));
    expect(page.selectedAmount, closeTo(-11.50, 1e-9));
    expect(page.selectedWallet!.walletPk, "cash");
    // On a day before the balance that first showed it.
    expect(page.selectedDate!.isBefore(at(27)), true);
  });

  testWidgets("an older balance leaves the account due", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    Map<String, String> pks = await open(tester, f);
    String wallet = pks["Cash"]!;
    await tapKey(tester, "balance-check-other-$wallet");
    RecordBalanceSheet sheet = tester.widget(find.byType(RecordBalanceSheet));
    expect(sheet.reading, isNull);
    await tester.enterText(
        find.descendant(of: byKey("balance-reading-value"), matching: find.byType(EditableText)), "290");
    dynamic form = tester.state(find.byType(RecordBalanceSheet));
    form.setTime(at(20));
    await settleLong(tester);
    await tapKey(tester, "balance-reading-save");
    await settleIo(tester,
        until: () async => inKey("balance-check-due-$wallet", "Balance of ${balanceDayText(daysAgo(20))}").evaluate().isNotEmpty);
    expect(byKey("balance-check-answered-$wallet"), findsNothing);
    expect(find.text("3 due"), findsOneWidget);
  });

  testWidgets("leaves out archived accounts, and shows those without checks last", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    Map<String, String> pks = await dbWork(tester, () async {
      await fill(f);
      Map<String, String> pks = await keys(f);
      await f.db.externalAccountsDao.setCheckDays(pks["Savings"]!, 0);
      await (f.db.update(f.db.wallets)..where((w) => w.walletPk.equals("pending")))
          .write(const WalletsCompanion(archived: Value(true)));
      return pks;
    });
    await pumpAndPush(tester, const BalanceChecksPage(), size: const Size(360, 1800));
    await settleIo(tester, until: appears(byKey("balance-check-due-" + pks["Cash"]!)));
    expect(byKey("balance-check-due-" + pks["Pending reimbursements"]!), findsNothing);
    expect(find.text("1 due"), findsOneWidget);
    expect(tester.getTopLeft(byKey("balance-check-later-" + pks["Savings"]!)).dy,
        greaterThan(tester.getTopLeft(byKey("balance-check-later-" + pks["Card"]!)).dy));
    expect(inKey("balance-check-later-" + pks["Savings"]!, "Balance of"), findsOneWidget);
    expect((await dbWorkBehind(tester, () => loadBalanceDues(f.db))).where((d) => d.isDue(DateTime.now())), hasLength(1));
  });

  testWidgets("a balance from elsewhere moves the account to Later", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    Map<String, String> pks = await open(tester, f);
    await dbWorkBehind(tester, () => read(f, pks["Savings"]!, 8240.15, 0));
    await settleIo(tester, until: appears(byKey("balance-check-later-" + pks["Savings"]!)));
    await settleIo(tester, until: disappears(byKey("balance-check-due-" + pks["Savings"]!)));
  });
}

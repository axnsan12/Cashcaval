import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/external/balanceLineRow.dart';
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/pages/external/slateIntroSheet.dart';
import 'package:budget/pages/external/slateReview.dart';
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/cleanSlates.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/deletion.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/struct/external/slateHints.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/balanceCheckCard.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/account_text.dart';
import 'helpers/settle_io.dart' hide settle;
import 'helpers/slate_fixture.dart';
import 'helpers/statement_harness.dart';
import 'helpers/widget_harness.dart' show dismissSnackbars, loadAppFonts;

// The introduction to clean slates and the card that suggests one (EA-62, EA-63), and the review of what lies
// between two clean slates (EA-64 to EA-67). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late ExternalAccount account;
  late String newest;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  // One day for a whole test, also when midnight passes while it runs.
  late DateTime today;
  setUp(() => today = DateTime.now());

  DateTime daysAgo(int days, [int hour = 0, int minute = 0]) =>
      DateTime(today.year, today.month, today.day - days, hour, minute);

  String day(int days) => balanceDayText(daysAgo(days));
  Finder byKey(String key) => find.byKey(ValueKey(key));
  Finder inKey(String key, String text) =>
      find.descendant(of: byKey(key), matching: find.textContaining(text));

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.ensureVisible(byKey(key).first);
    await settle(tester);
    await tester.tap(byKey(key).first);
    await settle(tester, rounds: 12);
  }

  Future<void> import(List<(String, double, DateTime)> rows) async {
    ExternalSource bank = await db.externalAccountsDao
        .sourceOfKind(account.externalAccountPk, ExternalSourceKind.psd2, label: "Bank");
    await ExternalImporter(db).apply(ExternalImportRequest(
      accountPk: account.externalAccountPk,
      sourcePk: bank.externalSourcePk,
      // An update reads up to now.
      periodStart: daysAgo(60),
      periodEnd: DateTime.now(),
      rows: [
        for ((String, double, DateTime) r in rows)
          ParsedRow(
            eventDate: r.$3,
            eventTimeKnown: true,
            amount: r.$2,
            counterparty: r.$1,
            sourceId: "${r.$1}${r.$3}",
          ),
      ],
    ));
  }

  // Clean slates 15 days ago and yesterday. Between them, Cashcaval lacks a fee, and a payment is there twice
  // among the external transactions. One more payment came after them.
  Future<void> seed(WidgetTester tester) async {
    (db, account) = await openStatementDatabase(tester);
    appStateSettings[slateIntroSeenSetting] = true;
    await run(tester, () async {
      ExternalAccountsDao dao = db.externalAccountsDao;
      await dao.updateAccount(account.copyWith(shownBalanceMode: ExternalShownBalanceMode.balance));
      account = (await dao.getAccount(account.externalAccountPk))!;
      for (String pk in ["0", "food"]) {
        await db.into(db.categories).insert(
            CategoriesCompanion.insert(categoryPk: Value(pk), name: pk, order: 0));
      }
      await startAccountOn(db, account.externalAccountPk, daysAgo(30));
      Future<void> entry(String pk, double amount, DateTime at) =>
          db.into(db.transactions).insert(TransactionsCompanion.insert(
                transactionPk: Value(pk),
                name: pk,
                amount: amount,
                note: "",
                categoryFk: "food",
                walletFk: const Value("card"),
                dateCreated: Value(at),
                paid: const Value(true),
              ));
      await entry("Opening", -1096.40, daysAgo(40));
      List<(String, double, DateTime)> rows = [
        ("Petro Plus", -12.50, daysAgo(14, 9)),
        ("Phone bill", -38.81, daysAgo(12, 9)),
        ("FreshMart", -140, daysAgo(3, 9)),
        ("Cafe Luna", -9.50, daysAgo(1, 8, 12)),
        ("Cafe Luna", -9.50, daysAgo(1, 8, 13)),
        ("ZipRide", -23.40, daysAgo(1, 19)),
      ];
      await import(rows);
      for (int i in [1, 2, 3, 5]) {
        await entry(rows[i].$1, rows[i].$2, rows[i].$3);
      }
      await runMatchingForAccount(db, account.externalAccountPk);
      Future<String> slate(double amount, DateTime at) => dao.saveSlate(
          accountPk: account.externalAccountPk,
          type: ExternalBalanceType.reading,
          amount: amount,
          referenceDate: at);
      String older = await slate(-1096.40, daysAgo(15, 20));
      newest = await slate(-1297.21, daysAgo(1, 9, 30));
      await runMatchingForAccount(db, account.externalAccountPk, correcting: {older, newest});
    });
  }

  Future<void> openPage(WidgetTester tester, Widget page, {double textScale = 1}) async {
    await tester.pumpWidget(Container());
    await pumpAndOpen(tester, (context) => pushRoute(context, page), textScale: textScale);
    await settle(tester, rounds: 12);
  }

  Future<void> openStretch(WidgetTester tester, {double textScale = 1}) => openPage(
        tester,
        ReviewQueuePage(externalAccountPk: account.externalAccountPk, beforeSlate: newest),
        textScale: textScale,
      );
  Future<List<ExternalTransaction>> rowsOf(WidgetTester tester, String name) =>
      run(tester, () async => (await db.select(db.externalTransactions).get())
          .where((x) => x.counterparty == name)
          .toList()
        ..sort((a, b) => a.eventDate.compareTo(b.eventDate)));

  // A page shows only the first word of a longer title.
  testWidgets("the title of a stretch of another year has at most 20 characters", (tester) async {
    await openStatementDatabase(tester);
    await openPage(tester, const SizedBox());
    DateTime end = DateTime(2020, 12, 14, 21, 15);
    expect(titleOfStretch(DateTime(2020, 11, 30), end), "Nov 30 – Dec 14");
    expect(titleOfStretch(null, end), "Before Dec 14");
    String times = titleOfStretch(DateTime(2020, 12, 14, 9, 30), end);
    expect(times, allOf(contains("9:30"), contains(" – "), contains("9:15")));
    expect(times.length, lessThanOrEqualTo(20));
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets("the account page opens the review between two clean slates at text scale $scale",
        (tester) async {
      phoneScreen(tester, width: 360, height: 3200);
      await seed(tester);
      await openPage(tester, ExternalAccountPage(externalAccountPk: account.externalAccountPk),
          textScale: scale);
      // Everything after the newest clean slate matches, and the row says what is left before it.
      expect(find.text("Balance matches"), findsOneWidget);
      expect(find.text("Before ${day(1)}"), findsOneWidget);
      expect(
        inKey("slate-before-facts",
            "2 to review • 1 balance doesn't match • correction\u00a0−12.50\u00a0RON"),
        findsOneWidget,
      );
      expect(find.text("2 to review"), findsNothing);
      await tapKey(tester, "slate-before-$newest");
      expect(tester.takeException(), isNull);
      expect(find.text(titleOfStretch(daysAgo(15), daysAgo(1))), findsWidgets);
      // The card compares the three numbers as of the clean slate.
      expect(inKey("balance-card-account", "≠ −1,284.71"), findsOneWidget);
      expect(inKey("balance-card-expected", "−1,297.21"), findsOneWidget);
      expect(inKey("balance-card-transactions", "≠ −1,306.71"), findsOneWidget);
      expect(find.text("Correction"), findsOneWidget);
      expect(inKey("balance-card-difference", "−12.50"), findsOneWidget);
      expect(byKey("slate-review-note"), findsOneWidget);
      expect(find.text("1 balance doesn't match"), findsOneWidget);
      expect(inKey("review-count-unmatched", "2"), findsOneWidget);
      expect(find.text("Petro Plus"), findsOneWidget);
      expect(find.text("ZipRide"), findsNothing);
      expect(byKey("slate-remove"), findsNothing);
    });
  }

  testWidgets("the correction shrinks to nothing, and the clean slate can go", (tester) async {
    phoneScreen(tester, height: 2400);
    await seed(tester);
    await openStretch(tester);
    ExternalTransaction fee = (await rowsOf(tester, "Petro Plus")).single;
    await run(tester,
        () => quickAddExternal(db, fee.externalTransactionPk, categoryPk: "food"));
    await settle(tester, rounds: 12);
    // The payment that is there twice is left.
    expect(inKey("balance-card-difference", "0.00"), findsOneWidget);
    expect(find.text("Correction"), findsOneWidget);
    expect(inKey("review-count-unmatched", "1"), findsOneWidget);

    ExternalTransaction twice = (await rowsOf(tester, "Cafe Luna")).last;
    await run(tester, () async {
      await deleteExternals(db, await planExternalDelete(db, [twice.externalTransactionPk]));
    });
    await settle(tester, rounds: 12);
    expect(find.text("Nothing left to correct"), findsOneWidget);
    expect(byKey("slate-review-note"), findsNothing);
    await tapKey(tester, "slate-remove");
    expect(find.byType(DeleteCleanSlateSheet), findsOneWidget);
    expect(find.text("Clean slate of ${day(15)} applies again"), findsOneWidget);
    expect(byKey("slate-delete-correction"), findsNothing);
    await tapKey(tester, "slate-delete-confirm");
    // The page closes with its clean slate, and the older one applies.
    expect(find.byType(ReviewQueuePage), findsNothing);
    expect((await run(tester, () => slateOf(db, account.externalAccountPk)))!.time, daysAgo(15, 20));
    await dismissSnackbars(tester);
  });

  // A new account, linked from before its opening balance, with a clean slate that agrees with it. The bank lists
  // none of its transactions.
  testWidgets("with nothing to correct after a start without a balance, the clean slate can go", (tester) async {
    phoneScreen(tester, height: 2400);
    (db, account) = await openStatementDatabase(tester);
    appStateSettings[slateIntroSeenSetting] = true;
    await run(tester, () async {
      ExternalAccountsDao dao = db.externalAccountsDao;
      await dao.updateAccount(account.copyWith(shownBalanceMode: ExternalShownBalanceMode.balance));
      account = (await dao.getAccount(account.externalAccountPk))!;
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: const Value("food"), name: "food", order: 0));
      for ((String, double, DateTime) t in [
        ("Opening", 3000, daysAgo(50)),
        ("FreshMart", -120, daysAgo(40)),
        ("Petro Plus", -45, daysAgo(30)),
      ]) {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              name: t.$1,
              amount: t.$2,
              note: "",
              categoryFk: "food",
              walletFk: const Value("card"),
              dateCreated: Value(t.$3),
              paid: const Value(true),
            ));
      }
      await startAccountOn(db, account.externalAccountPk, daysAgo(60));
      newest = await dao.saveSlate(
          accountPk: account.externalAccountPk,
          type: ExternalBalanceType.reading,
          amount: 2835,
          referenceDate: daysAgo(15, 20));
      await runMatchingForAccount(db, account.externalAccountPk);
    });
    await openPage(tester, ExternalAccountPage(externalAccountPk: account.externalAccountPk));
    expect(find.text("Balance matches"), findsOneWidget);
    expect(byKey("slate-before-$newest"), findsNothing);

    await openStretch(tester);
    expect(find.text("Nothing left to correct"), findsOneWidget);
    expect(byKey("balance-card-before-start"), findsNothing);
    expect(byKey("slate-review-insert"), findsNothing);
    expect(byKey("slate-remove"), findsOneWidget);
  });

  testWidgets("an older clean slate goes without another one applying", (tester) async {
    phoneScreen(tester, height: 2400);
    await seed(tester);
    String older = await run(tester, () async => (await db.select(db.externalBalances).get())
        .where((b) => b.cleanSlate && b.amount == -1096.40)
        .single
        .externalBalancePk);
    await openPage(
        tester, ReviewQueuePage(externalAccountPk: account.externalAccountPk, beforeSlate: older));
    await tapKey(tester, "slate-remove");
    expect(find.text("Its balance stays in the list"), findsOneWidget);
    expect(find.textContaining("applies again"), findsNothing);
  });

  testWidgets("removing a clean slate leaves its balance, so today's stays", (tester) async {
    phoneScreen(tester, height: 2400);
    await seed(tester);
    await run(tester, () async {
      ExternalAccountsDao dao = db.externalAccountsDao;
      for (ExternalTransaction x in await db.select(db.externalTransactions).get()) {
        await deleteExternals(db, await planExternalDelete(db, [x.externalTransactionPk]));
      }
      await (db.delete(db.transactions)..where((t) => t.transactionPk.equals("Opening").not())).go();
      for (ExternalBalance b in await db.select(db.externalBalances).get()) {
        if (b.cleanSlate) await dao.deleteSlate(b.externalBalancePk);
      }
      // The bank gives the taxi's day alone, and only the later balance tells that it came after the first.
      ExternalSource bank =
          await dao.sourceOfKind(account.externalAccountPk, ExternalSourceKind.psd2, label: "Bank");
      await ExternalImporter(db).apply(ExternalImportRequest(
        accountPk: account.externalAccountPk,
        sourcePk: bank.externalSourcePk,
        rows: [
          ParsedRow(eventDate: daysAgo(15), amount: -20, counterparty: "Taxi", sourceId: "taxi"),
        ],
      ));
      for ((double, DateTime) s in [(-1096.40, daysAgo(15, 10)), (-1116.40, daysAgo(1, 9))]) {
        newest = await dao.saveSlate(
            accountPk: account.externalAccountPk,
            type: ExternalBalanceType.reading,
            amount: s.$1,
            referenceDate: s.$2);
      }
      ExternalTransaction taxi = (await dao.listedTransactions(account.externalAccountPk)).single;
      await quickAddExternal(db, taxi.externalTransactionPk, categoryPk: "food");
      await runMatchingForAccount(db, account.externalAccountPk);
    });
    await openStretch(tester);
    await tapKey(tester, "slate-remove");
    expect(find.text("Remove This Clean Slate?"), findsOneWidget);
    expect(find.text("Its balance stays in the list"), findsOneWidget);
    expect(byKey("slate-delete-correction"), findsNothing);
    await tapKey(tester, "slate-delete-confirm");
    await dismissSnackbars(tester);
    // The balance goes on telling that the taxi came after the older clean slate.
    BalanceCheckData after = await run(tester, () => loadBalanceCheck(db, account));
    expect(after.reconciler.lines.slate!.time, daysAgo(15, 10));
    expect(after.reconciler.lines.beforeSlate, isEmpty);
    expect([after.check.cashcaval, after.check.kind], [closeTo(-1116.40, 1e-6), BalanceCheckKind.ok]);
    BalanceLine kept = after.reconciler.lines.last!;
    expect([kept.row.key, kept.row.type, kept.row.enteredByUser, kept.row.cleanSlate, kept.status],
        [newest, ExternalBalanceType.reading, true, false, BalanceLineStatus.matches]);
  });

  testWidgets("the account page under the review follows the correction", (tester) async {
    phoneScreen(tester, height: 2400);
    await seed(tester);
    await openPage(tester, ExternalAccountPage(externalAccountPk: account.externalAccountPk));
    expect(inKey("balance-card-account", "−1,320.61"), findsOneWidget);
    await tapKey(tester, "slate-before-$newest");
    expect(find.byType(StretchHeader), findsOneWidget);
    ExternalTransaction fee = (await rowsOf(tester, "Petro Plus")).single;
    // The page's own queries need frames while the transaction is added.
    String? added;
    quickAddExternal(db, fee.externalTransactionPk, categoryPk: "food").then((pk) => added = pk);
    await settleIo(tester, until: () async => added != null);
    await settle(tester, rounds: 20);
    expect(inKey("balance-card-difference", "0.00"), findsOneWidget);
    Navigator.of(tester.element(find.byType(StretchHeader))).pop();
    await settle(tester, rounds: 20);
    expect(find.byType(StretchHeader), findsNothing);
    // The correction went with the transaction that explains it, so the balance is what it was.
    expect(inKey("balance-card-account", "−1,320.61"), findsOneWidget);
    expect(find.text("Balance matches"), findsOneWidget);
  });

  testWidgets("with nothing left to review, it says how to go on", (tester) async {
    phoneScreen(tester, height: 2400);
    await seed(tester);
    await run(tester, () async {
      for (ExternalTransaction x in await db.select(db.externalTransactions).get()) {
        if (x.counterparty == "Petro Plus" || x.eventDate == daysAgo(1, 8, 13)) {
          await ignoreExternal(db, x.externalTransactionPk);
        }
      }
    });
    await openStretch(tester);
    expect(inKey("balance-card-difference", "−12.50"), findsOneWidget);
    expect(byKey("slate-remove"), findsNothing);
    expect(byKey("slate-review-insert"), findsOneWidget);
    await tapKey(tester, "slate-review-list");
    expect(find.byType(ExternalTransactionsPage), findsOneWidget);
  });

  testWidgets("its balance card opens the external transactions at the clean slate", (tester) async {
    phoneScreen(tester, height: 1000);
    await seed(tester);
    await openStretch(tester);
    await tapKey(tester, "balance-check-card");
    await settle(tester, rounds: 40);
    ExternalTransactionsPage page = tester.widget(find.byType(ExternalTransactionsPage));
    expect((page.beforeSlate, page.scrollToBalance?.key), (null, newest));
    expect(byKey("external-balance-$newest"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets("the user can ignore it, and take that back in the clean slate's sheet", (tester) async {
    phoneScreen(tester, height: 2000);
    await seed(tester);
    ReviewStore store = ReviewStore.of(db);
    String accountPk = account.externalAccountPk;
    Future<bool> ignored() => run(tester, () async => (await slateOf(db, accountPk))!.ignoresBefore);
    await openPage(tester, ExternalAccountPage(externalAccountPk: accountPk));
    Finder row = byKey("slate-before-$newest");
    expect(row, findsOneWidget);
    await tapKey(tester, "slate-before-ignore");
    expect(await ignored(), isTrue);
    expect(row, findsNothing);
    // A tap on the message takes it back.
    await tester.tap(find.textContaining("Tap to undo"));
    await settle(tester, rounds: 12);
    expect(await ignored(), isFalse);
    expect(row, findsOneWidget);
    await tapKey(tester, "slate-before-ignore");
    await dismissSnackbars(tester);
    expect(row, findsNothing);
    // Nothing works it out for the page or ahead of time.
    expect(stretchSlateOf(store.last(accountPk: accountPk)!.queues.single), isNull);

    await openPage(tester, ExternalTransactionsPage(account: account));
    await tapKey(tester, "external-balance-$newest");
    expect(find.descendant(of: row, matching: find.text("Ignored")), findsOneWidget);
    await tapKey(tester, "slate-before-ignore");
    expect(await ignored(), isFalse);
    expect(find.descendant(of: row, matching: find.text("Ignored")), findsNothing);
    expect(find.descendant(of: row, matching: find.textContaining("to review")), findsOneWidget);
    // It stays with the clean slate when that changes, and goes with it.
    await tapKey(tester, "slate-before-ignore");
    expect(await ignored(), isTrue);
    // An open page would hold up the writes below, because its own queries need frames.
    await tester.pumpWidget(Container());
    await settle(tester, rounds: 12);
    await run(tester, () async {
      ExternalBalance slate = (await db.externalAccountsDao.getBalance(newest))!;
      await db.externalAccountsDao.saveSlate(
        balancePk: newest,
        accountPk: accountPk,
        type: slate.type,
        amount: slate.amount + 1,
        referenceDate: slate.referenceDate,
      );
    });
    expect(await ignored(), isTrue);
    await run(tester, () => db.externalAccountsDao.slateToBalance(newest));
    expect((await run(tester, () => db.externalAccountsDao.getBalance(newest)))!.note, isNull);
  });

  testWidgets("the list of a stretch checks its balances, the clean slate's included", (tester) async {
    phoneScreen(tester, height: 2400);
    await seed(tester);
    await openStretch(tester);
    await tapKey(tester, "balance-lines-off");
    Finder page = find.byType(ExternalTransactionsPage);
    expect(page, findsOneWidget);
    // The rows between the two clean slates, and not the one after them.
    expect(find.descendant(of: page, matching: find.byType(ExternalTransactionRow)), findsNWidgets(5));
    expect(find.descendant(of: page, matching: find.byType(BalanceLineRow)), findsNWidgets(2));
    expect(inKey("external-balance-$newest", "−9.50 • 5 transactions • since ${day(15)}"),
        findsOneWidget);
    await tapKey(tester, "external-balance-$newest");
    expect(find.text("Cafe Luna −9.50 RON • twice on ${day(1)}"), findsOneWidget);
    // The line is a clean slate already, and changes in its own form.
    expect(byKey("balance-line-slate"), findsNothing);
    await tapKey(tester, "balance-line-change");
    expect(find.byType(CleanSlateSheet), findsOneWidget);
  });

  testWidgets("the clean slate's form opens the review of what lies before it", (tester) async {
    phoneScreen(tester, height: 2000);
    await seed(tester);
    await openPage(tester, ExternalTransactionsPage(account: account));
    await tapKey(tester, "external-balance-$newest");
    expect(find.descendant(of: find.byType(CleanSlateSheet), matching: byKey("slate-before-facts")),
        findsOneWidget);
    await tapKey(tester, "slate-before-$newest");
    expect(find.byType(CleanSlateSheet), findsNothing);
    expect(find.byType(StretchHeader), findsOneWidget);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets("the introduction comes before the first clean slate at text scale $scale",
        (tester) async {
      phoneScreen(tester, width: 360, height: 800);
      (db, account) = await openStatementDatabase(tester);
      late BuildContext page;
      await openPage(
        tester,
        Scaffold(body: Builder(builder: (context) {
          page = context;
          return const SizedBox.expand();
        })),
        textScale: scale,
      );
      Future<void> open() async {
        openCleanSlateSheet(page, account);
        await settle(tester, rounds: 12);
        expect(tester.takeException(), isNull);
      }

      await open();
      expect(find.byType(SlateIntroSheet), findsOneWidget);
      expect(find.text("Start again from a balance you trust"), findsOneWidget);
      await tapKey(tester, "slate-intro-later");
      expect(find.byType(CleanSlateSheet), findsNothing);
      expect(appStateSettings[slateIntroSeenSetting], false);

      // It comes again until the user goes on from it.
      await open();
      await tapKey(tester, "slate-intro-continue");
      expect(find.byType(CleanSlateSheet), findsOneWidget);
      expect(appStateSettings[slateIntroSeenSetting], true);
      await tapKey(tester, "slate-cancel");

      await open();
      expect(find.byType(SlateIntroSheet), findsNothing);
      await tapKey(tester, "slate-info");
      expect(find.byType(SlateIntroSheet), findsOneWidget);
      expect(byKey("slate-intro-continue"), findsNothing);
      await tapKey(tester, "slate-intro-ok");
      expect(find.byType(SlateIntroSheet), findsNothing);
      expect(find.byType(CleanSlateSheet), findsOneWidget);
    });
  }

  group("a long queue", () {
    Future<void> fill(WidgetTester tester, {required int rows, required int oldest}) async {
      (db, account) = await openStatementDatabase(tester);
      await run(tester, () async {
        await startAccountOn(db, account.externalAccountPk, daysAgo(oldest + 1));
        await import([
          for (int i = 0; i < rows; i++) ("Shop $i", -10.0 - i, daysAgo(oldest - i % oldest, 9)),
        ]);
        await runMatchingForAccount(db, account.externalAccountPk);
      });
    }

    for (double scale in [1.0, 1.5]) {
      testWidgets("suggests a clean slate until the user hides it, at text scale $scale",
          (tester) async {
        phoneScreen(tester, width: 360, height: 900);
        await fill(tester, rows: 31, oldest: 40);
        await openPage(tester, ReviewQueuePage(externalAccountPk: account.externalAccountPk),
            textScale: scale);
        expect(tester.takeException(), isNull);
        expect(inKey("slate-hint", "31 to review • since ${day(40)}"), findsOneWidget);
        await tapKey(tester, "slate-hint-set");
        expect(find.byType(SlateIntroSheet), findsOneWidget);
        await tapKey(tester, "slate-intro-later");
        await tapKey(tester, "slate-hint-hide");
        expect(byKey("slate-hint"), findsNothing);
        await openPage(tester, ReviewQueuePage(externalAccountPk: account.externalAccountPk));
        expect(byKey("slate-hint"), findsNothing);
      });
    }

    testWidgets("names the account among several", (tester) async {
      phoneScreen(tester, height: 1200);
      await fill(tester, rows: 30, oldest: 31);
      await openPage(tester, ReviewQueuePage());
      expect(
        find.descendant(of: byKey("slate-hint"), matching: findAccountText("● Card • 30 to review • since ${day(31)}")),
        findsOneWidget,
      );
    });

    testWidgets("that is short or recent suggests nothing", (tester) async {
      phoneScreen(tester, height: 1200);
      for ((int, int) q in [(29, 60), (40, 20)]) {
        await fill(tester, rows: q.$1, oldest: q.$2);
        await openPage(tester, ReviewQueuePage(externalAccountPk: account.externalAccountPk));
        expect(inKey("review-count-unmatched", "${q.$1}"), findsOneWidget);
        expect(byKey("slate-hint"), findsNothing, reason: "$q");
      }
    });
  });
}

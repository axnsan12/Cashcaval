import 'package:budget/colors.dart' show getLightTheme;
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/openTransaction.dart' show openStoredTransaction;
import 'package:budget/pages/external/balanceHistoryPage.dart';
import 'package:budget/pages/external/balanceLineRow.dart';
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show ExternalFact;
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/transactionsSearchPage.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/struct/external/cleanSlates.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/slateActions.dart' show removeSlateOf;
import 'package:budget/struct/external/slateHints.dart';
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/balanceCheckCard.dart' show balanceDayText, openBalanceCheckPage;
import 'package:budget/widgets/balanceNumbersCard.dart' show AccountColorDot;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/slate_fixture.dart';
import 'helpers/statement_harness.dart';
import 'helpers/text_baseline.dart';
import 'helpers/widget_harness.dart' show dismissSnackbars, loadAppFonts, loadTestSettings;

// Setting, changing and deleting a clean slate (EA-51, EA-54, EA-57 and EA-61), from every place that offers
// it, with the account of the worked example 10. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late ExternalAccount account;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  DateTime daysAgo(int days, [int hour = 0, int minute = 0]) {
    DateTime now = DateTime.now();
    return DateTime(now.year, now.month, now.day - days, hour, minute);
  }

  String day(int days) => balanceDayText(daysAgo(days));
  Finder byKey(String key) => find.byKey(ValueKey(key));
  Finder inKey(String key, String text) =>
      find.descendant(of: byKey(key), matching: find.textContaining(text));

  // A card with a limit of 5,000.00: a fee that Cashcaval lacks, and a payment that is there twice.
  Future<void> seed(WidgetTester tester) async {
    (db, account) = await openStatementDatabase(tester);
    appStateSettings[slateIntroSeenSetting] = true;
    await run(tester, () async {
      ExternalAccountsDao dao = db.externalAccountsDao;
      for (String pk in ["0", "food"]) {
        await db.into(db.categories).insert(
            CategoriesCompanion.insert(categoryPk: Value(pk), name: pk, order: 0));
      }
      await startAccountOn(db, account.externalAccountPk, daysAgo(30));
      await dao.saveOffset(
          accountPk: account.externalAccountPk, effectiveFrom: DateTime(2026, 1, 1), amount: 5000);
      ExternalSource bank =
          await dao.sourceOfKind(account.externalAccountPk, ExternalSourceKind.psd2, label: "Bank");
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
      List<ParsedRow> rows = [];
      for ((String, double, DateTime, bool) t in [
        ("Card fee", -12.50, daysAgo(14, 9), false),
        ("Phone bill", -38.81, daysAgo(12, 9), true),
        ("FreshMart", -140, daysAgo(3, 9), true),
        ("Cafe Luna", -9.50, daysAgo(1, 8, 12), true),
        ("Cafe Luna", -9.50, daysAgo(1, 8, 13), false),
      ]) {
        rows.add(ParsedRow(
          eventDate: t.$3,
          eventTimeKnown: true,
          amount: t.$2,
          counterparty: t.$1,
          sourceId: "${t.$1}${t.$3}",
        ));
        if (t.$4) await entry(t.$1, t.$2, t.$3);
      }
      await ExternalImporter(db).apply(ExternalImportRequest(
        accountPk: account.externalAccountPk,
        sourcePk: bank.externalSourcePk,
        rows: rows,
      ));
      for ((String, double, DateTime) r in [
        ("r1", 3903.60, daysAgo(15, 20)),
        ("r2", 3702.79, daysAgo(1, 9, 30)),
      ]) {
        await dao.saveReading(
          balancePk: r.$1,
          accountPk: account.externalAccountPk,
          amount: r.$2,
          referenceDate: r.$3,
        );
      }
      await runMatchingForAccount(db, account.externalAccountPk);
      account = (await dao.getAccount(account.externalAccountPk))!;
    });
  }

  Future<BalanceCheckData> check(WidgetTester tester) =>
      run(tester, () => loadBalanceCheck(db, account));
  Future<Transaction?> correctionOf(WidgetTester tester, String slate) =>
      run(tester, () => db.tryGetTransactionFromPk(correctionKey(slate)));
  Future<BalanceRowInput> newestSlate(WidgetTester tester) async =>
      await run(tester, () async => (await slateOf(db, account.externalAccountPk))!);

  Future<void> openList(WidgetTester tester, {double textScale = 1}) => pumpAndOpen(
        tester,
        (context) => pushRoute(context, ExternalTransactionsPage(account: account)),
        textScale: textScale,
      );

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.tap(byKey(key));
    await settle(tester, rounds: 12);
  }

  Future<void> enterAmount(WidgetTester tester, String text) async {
    await tester.enterText(
        find.descendant(of: byKey("slate-amount"), matching: find.byType(EditableText)), text);
    await settle(tester);
  }

  for (double scale in [1.0, 1.5]) {
    testWidgets("setting one for now says what follows, and makes the numbers agree, at text scale $scale",
        (tester) async {
      phoneScreen(tester, width: 360, height: 1900);
      await seed(tester);
      await openList(tester, textScale: scale);
      await tapKey(tester, "external-transactions-add");
      await tapKey(tester, "external-add-slate");
      expect(tester.widget<Button>(byKey("slate-save")).disabled, isTrue);
      expect(byKey("slate-as-in-cashcaval"), findsNothing);
      // What the app shows, less the limit: −1,297.21, while Cashcaval has −1,284.71.
      await enterAmount(tester, "3702.79");
      expect(inKey("slate-effects", "1,297.21"), findsWidgets);
      expect(inKey("slate-effect-correction", "Balance Correction"), findsOneWidget);
      expect(inKey("slate-effect-correction", "12.50"), findsOneWidget);
      expect(inKey("slate-effect-account", "1,284.71"), findsOneWidget);
      expect(find.descendant(of: byKey("slate-effect-account"), matching: find.byType(AccountColorDot)),
          findsOneWidget);
      expect(inKey("slate-effect-left", "Left alone • 2 to review • 1 balance doesn't match"),
          findsOneWidget);
      expect(byKey("slate-effect-checked"), findsNothing);
      expect(tester.takeException(), isNull);
      await tapKey(tester, "slate-save");

      BalanceRowInput slate = await newestSlate(tester);
      expect([slate.type, slate.amount], [ExternalBalanceType.reading, 3702.79]);
      expect((await correctionOf(tester, slate.key))!.amount, closeTo(-12.50, 1e-9));
      BalanceCheck result = (await check(tester)).check;
      expect(result.allMatch, isTrue);
      expect(result.cashcaval, closeTo(-1297.21, 1e-9));
      expect(inKey("external-balance-" + slate.key, "Correction −12.50"), findsOneWidget);
      expect(inKey("external-balance-r2", "Before the clean slate"), findsOneWidget);
      ExternalTransactionRow old = tester.widget(find.byType(ExternalTransactionRow).first);
      expect(old.beforeSlate, isTrue);
      // Nothing waits before it, so a row there is linked or ignored.
      Finder stateOf(String name) => find.descendant(
            of: find.ancestor(of: find.text(name), matching: find.byType(ExternalTransactionRow)),
            matching: find.byKey(const ValueKey("external-row-state")),
          );
      expect(find.descendant(of: stateOf("Phone bill"), matching: find.text("✓ Linked")), findsOneWidget);
      expect(find.descendant(of: stateOf("Card fee"), matching: find.text("– Ignored")), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets("removing it says what comes back, and leaves its balance, at text scale $scale", (tester) async {
      phoneScreen(tester, width: 360, height: 1900);
      await seed(tester);
      String slate = await run(tester, () async {
        String pk = await db.externalAccountsDao.saveSlate(
          accountPk: account.externalAccountPk,
          type: ExternalBalanceType.reading,
          amount: 3702.79,
          referenceDate: daysAgo(0),
        );
        await runMatchingForAccount(db, account.externalAccountPk, correcting: {pk});
        return pk;
      });
      await openList(tester, textScale: scale);
      await tapKey(tester, "external-balance-" + slate);
      expect(find.byType(CleanSlateSheet), findsOneWidget);
      expect(inKey("slate-effect-correction", "12.50"), findsOneWidget);
      expect(find.descendant(of: byKey("slate-delete"), matching: find.text("Remove")), findsOneWidget);
      await tapKey(tester, "slate-delete");
      expect(find.text("Its balance stays in the list"), findsOneWidget);
      expect(inKey("slate-delete-correction", "Correction of "), findsOneWidget);
      expect(
        find.descendant(
            of: byKey("slate-delete-account"), matching: find.textContaining("1,284.71", findRichText: true)),
        findsOneWidget,
      );
      expect(find.descendant(of: byKey("slate-delete-account"), matching: find.byType(AccountColorDot)),
          findsOneWidget);
      // An icon is centred on its text, however many lines that has.
      for (Element fact in find.byType(ExternalFact).evaluate()) {
        Finder within(Type type) => find.descendant(of: find.byWidget(fact.widget), matching: find.byType(type));
        expect(tester.getCenter(within(Icon)).dy, closeTo(tester.getCenter(within(TextFont)).dy, 0.5));
      }
      expect(find.text("Clean slate of ${day(30)} applies again"), findsOneWidget);
      expect(find.text("Back in the review • 2 to review • 1 balance doesn't match"), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tapKey(tester, "slate-delete-confirm");
      await dismissSnackbars(tester);
      expect(await correctionOf(tester, slate), isNull);
      ExternalBalance left = (await run(tester, () => db.externalAccountsDao.getBalance(slate)))!;
      expect((left.cleanSlate, left.type, left.amount), (false, ExternalBalanceType.reading, 3702.79));
      expect((await newestSlate(tester)).key, firstSlateKey(account.externalAccountPk));
      expect((await check(tester)).check.cashcaval, closeTo(-1284.71, 1e-9));
    });
  }

  testWidgets("it opens with the line for what lies before it, at its final height", (tester) async {
    phoneScreen(tester, width: 360, height: 1900);
    await seed(tester);
    String slate = await run(tester, () async {
      String pk = await db.externalAccountsDao.saveSlate(
        accountPk: account.externalAccountPk,
        type: ExternalBalanceType.reading,
        amount: 3702.79,
        referenceDate: daysAgo(0),
      );
      await runMatchingForAccount(db, account.externalAccountPk, correcting: {pk});
      return pk;
    });
    late BuildContext page;
    await pumpAndOpen(tester, (context) async => page = context);
    openCleanSlateSheet(page, account, editing: slate);
    while (find.byType(CleanSlateSheet).evaluate().isEmpty) {
      await tester.runAsync(pumpEventQueue);
      // Takes no time, so the wait for the line doesn't run out on a slow machine.
      await tester.pump();
    }
    // The first frame of the sheet already holds the line.
    expect(byKey("slate-before-" + slate), findsOneWidget);
    double height = tester.getSize(find.byType(CleanSlateSheet)).height;
    await settle(tester, rounds: 12);
    expect(byKey("slate-before-" + slate), findsOneWidget);
    expect(tester.getSize(find.byType(CleanSlateSheet)).height, height);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets("the note beside the balance stands on its baseline at text scale $scale",
        (tester) async {
      phoneScreen(tester, width: 360, height: 1900);
      await loadTestSettings();
      await tester.pumpWidget(MaterialApp(
        theme: getLightTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: SlateChoice(
            selected: true,
            text: "−1,284.71 RON",
            detail: "As in app",
            onTap: () {},
          ),
        ),
      ));
      Finder balance = find.text("−1,284.71 RON");
      Finder note = find.text("As in app");
      expect(tester.getTopLeft(note).dx, greaterThan(tester.getTopRight(balance).dx));
      expectSameBaseline(tester, balance, note);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets("for an earlier day it offers what Cashcaval had then", (tester) async {
    phoneScreen(tester, height: 1900);
    await seed(tester);
    await openList(tester);
    // The balance of the older reading, 15 days ago, agreed with Cashcaval.
    await tapKey(tester, "external-balance-r1");
    expect(find.byType(BalanceLineSheet), findsOneWidget);
    await tapKey(tester, "balance-line-slate");
    expect(find.text("No correction"), findsNothing);
    expect(inKey("slate-effect-checked", "Checked from here • 1 balance • 5 transactions"),
        findsOneWidget);
    await tapKey(tester, "slate-save");
    BalanceRowInput slate = await newestSlate(tester);
    expect([slate.type, slate.amount, slate.time],
        [ExternalBalanceType.reading, 3903.60, daysAgo(15, 20)]);
    expect(await correctionOf(tester, slate.key), isNull);
    expect(inKey("external-balance-" + slate.key, "No correction"), findsOneWidget);
    // The reading of that moment gave its line to the clean slate, and the next one is checked against it.
    expect(byKey("external-balance-r1"), findsNothing);
    expect(inKey("external-balance-r2", "since ${day(15)}"), findsOneWidget);
  });

  testWidgets("the balance as in Cashcaval can be moved when the next one shows that it was off",
      (tester) async {
    phoneScreen(tester, height: 1900);
    await seed(tester);
    String pk = await run(tester, () async {
      // Cashcaval's own balance of 15 days ago. The bank had 0.70 less than that.
      String pk = await db.externalAccountsDao.saveSlate(
        accountPk: account.externalAccountPk,
        type: ExternalBalanceType.cashcaval,
        amount: -1096.40,
        referenceDate: slateEndOf(daysAgo(15)),
      );
      await db.externalAccountsDao.deleteReading("r1");
      await db.externalAccountsDao.saveReading(
        balancePk: "r2",
        accountPk: account.externalAccountPk,
        amount: 3692.59,
        referenceDate: daysAgo(1, 9, 30),
      );
      return pk;
    });
    await openList(tester);
    await tapKey(tester, "external-balance-r2");
    expect(inKey("balance-line-cause", "Cashcaval off by "), findsOneWidget);
    await tapKey(tester, "balance-line-cause-action");
    BalanceRowInput slate = await newestSlate(tester);
    expect(slate.key, pk);
    expect(slate.amount, closeTo(-1097.10, 1e-9));
    expect((await correctionOf(tester, pk))!.amount, closeTo(-0.70, 1e-9));
    expect(inKey("external-balance-" + pk, "As in Cashcaval • Correction −0.70"), findsOneWidget);
    expect(inKey("external-balance-r2", "Matches"), findsOneWidget);
  });

  testWidgets("the account's page asks for one until it is set, and its setting opens it",
      (tester) async {
    phoneScreen(tester, height: 2600);
    await seed(tester);
    await pumpAndOpen(
      tester,
      (context) =>
          pushRoute(context, ExternalAccountPage(externalAccountPk: account.externalAccountPk)),
    );
    expect(byKey("balance-set-slate"), findsOneWidget);
    expect(inKey("external-account-clean-slate", "No balance"), findsOneWidget);
    await tapKey(tester, "balance-set-slate");
    await enterAmount(tester, "3702.79");
    await tapKey(tester, "slate-save");
    expect(byKey("balance-set-slate"), findsNothing);
    expect(inKey("external-account-clean-slate", "1,297.21"), findsOneWidget);
    expect(find.text("Balance matches"), findsOneWidget);
    await tapKey(tester, "external-account-clean-slate");
    expect(byKey("slate-delete"), findsOneWidget);
  });

  testWidgets("a tap on the balance correction opens its clean slate", (tester) async {
    phoneScreen(tester, height: 1900);
    await seed(tester);
    Transaction correction = await run(tester, () async {
      String pk = await db.externalAccountsDao.saveSlate(
        accountPk: account.externalAccountPk,
        type: ExternalBalanceType.reading,
        amount: 3702.79,
        referenceDate: daysAgo(0),
      );
      await runMatchingForAccount(db, account.externalAccountPk, correcting: {pk});
      return (await db.tryGetTransactionFromPk(correctionKey(pk)))!;
    });
    await pumpAndOpen(tester, (context) => openStoredTransaction(context, correction));
    expect(find.byType(CleanSlateSheet), findsOneWidget);
    expect(byKey("slate-delete"), findsOneWidget);
    // The user is at the correction already, so the box leads nowhere.
    expect(tester.widget<ExternalCardFill>(byKey("slate-effects")).onTap, isNull);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets("its line leads to the balance correction, at text scale $scale", (tester) async {
      phoneScreen(tester, width: 360, height: 1900);
      await seed(tester);
      String slate = await run(tester, () async {
        String pk = await db.externalAccountsDao.saveSlate(
          accountPk: account.externalAccountPk,
          type: ExternalBalanceType.reading,
          amount: 3702.79,
          referenceDate: daysAgo(0),
        );
        await runMatchingForAccount(db, account.externalAccountPk, correcting: {pk});
        return pk;
      });
      await openList(tester, textScale: scale);
      await tapKey(tester, "external-balance-" + slate);
      expect(tester.takeException(), isNull);
      // Another amount has no correction yet.
      await enterAmount(tester, "3700");
      expect(tester.widget<ExternalCardFill>(byKey("slate-effects")).onTap, isNull);
      await enterAmount(tester, "3702.79");
      await tapKey(tester, "slate-effects");
      await settle(tester, rounds: 12);
      expect(find.byType(CleanSlateSheet), findsNothing);
      TransactionsSearchPage page = tester.widget(find.byType(TransactionsSearchPage));
      expect(page.scrollTo!.transactionPks, [correctionKey(slate)]);
      expect(
        find.byWidgetPredicate(
            (w) => w is TransactionEntry && w.transaction.transactionPk == correctionKey(slate)),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets("the balance history lists it with its correction", (tester) async {
    phoneScreen(tester, height: 1900);
    await seed(tester);
    String slate = await run(tester, () async {
      String pk = await db.externalAccountsDao.saveSlate(
        accountPk: account.externalAccountPk,
        type: ExternalBalanceType.reading,
        amount: 3702.79,
        referenceDate: daysAgo(0),
      );
      await runMatchingForAccount(db, account.externalAccountPk, correcting: {pk});
      return pk;
    });
    await pumpAndOpen(
      tester,
      (context) =>
          pushRoute(context, BalanceHistoryPage(externalAccountPk: account.externalAccountPk)),
    );
    expect(inKey("balance-history-" + slate, "Correction −12.50"), findsOneWidget);
    await tapKey(tester, "balance-history-" + slate);
    expect(find.byType(CleanSlateSheet), findsOneWidget);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets("an edit before it makes no correction: its line tells, and Correct It adds one, at text scale $scale",
        (tester) async {
      phoneScreen(tester, width: 360, height: 1900);
      await seed(tester);
      // What Cashcaval has, less the limit: −1,284.71. The user agrees with it, and later adds a fee that is older.
      String slate = await run(tester, () async {
        String pk = await db.externalAccountsDao.saveSlate(
          accountPk: account.externalAccountPk,
          type: ExternalBalanceType.reading,
          amount: 3715.29,
          referenceDate: daysAgo(0),
        );
        await runMatchingForAccount(db, account.externalAccountPk, correcting: {pk});
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: const Value("old-fee"),
              name: "Old fee",
              amount: -2,
              note: "",
              categoryFk: "food",
              walletFk: const Value("card"),
              dateCreated: Value(daysAgo(20, 9)),
              paid: const Value(true),
            ));
        await runMatchingForAccount(db, account.externalAccountPk);
        return pk;
      });
      expect(await correctionOf(tester, slate), isNull);

      await openList(tester, textScale: scale);
      expect(inKey("external-balance-" + slate, "Differs by 2.00"), findsOneWidget);
      await tapKey(tester, "external-balance-" + slate);
      expect(byKey("slate-effect-correction"), findsNothing);
      expect(inKey("slate-difference", "2.00"), findsOneWidget);
      expect(tester.takeException(), isNull);
      // Save changes nothing while the form is as it was.
      await tapKey(tester, "slate-save");
      expect(await correctionOf(tester, slate), isNull);

      await tapKey(tester, "external-balance-" + slate);
      await tapKey(tester, "slate-correct");
      expect((await correctionOf(tester, slate))!.amount, closeTo(2, 1e-9));
      await settle(tester, rounds: 12);
      expect(inKey("external-balance-" + slate, "Correction +2.00"), findsOneWidget);
      expect((await check(tester)).check.kind, BalanceCheckKind.ok);

      // The user can take it back, and the clean slate stays.
      await tapKey(tester, "external-balance-" + slate);
      expect(byKey("slate-correct"), findsNothing);
      expect(tester.takeException(), isNull);
      await tapKey(tester, "slate-remove-correction");
      expect(await correctionOf(tester, slate), isNull);
      await settle(tester, rounds: 12);
      expect(inKey("external-balance-" + slate, "Differs by 2.00"), findsOneWidget);
    });

    testWidgets("the balance check offers to correct the account to it, at text scale $scale", (tester) async {
      phoneScreen(tester, width: 360, height: 1900);
      await seed(tester);
      String slate = await run(tester, () => db.externalAccountsDao.saveSlate(
            accountPk: account.externalAccountPk,
            type: ExternalBalanceType.reading,
            amount: 3702.79,
            referenceDate: daysAgo(0),
          ));
      await pumpAndOpen(tester, (context) => openBalanceCheckPage(context, account), textScale: scale);
      expect(inKey("balance-earlier", "Before ${day(0)}"), findsOneWidget);
      expect(inKey("balance-earlier", "Changed in Cashcaval since"), findsOneWidget);
      expect(inKey("balance-earlier", "12.50"), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tapKey(tester, "balance-earlier-correct");
      expect((await correctionOf(tester, slate))!.amount, closeTo(-12.50, 1e-9));
      expect(byKey("balance-earlier"), findsNothing);
    });
  }

  testWidgets("the sheet shows the stored one in Cashcaval's balance, and Save without a change keeps it",
      (tester) async {
    phoneScreen(tester, height: 1900);
    await seed(tester);
    String slate = await run(tester, () async {
      String pk = await db.externalAccountsDao.saveSlate(
        accountPk: account.externalAccountPk,
        type: ExternalBalanceType.cashcaval,
        amount: -1284.71,
        referenceDate: daysAgo(0),
      );
      // A correction that nothing needs, which the match run hasn't deleted yet.
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value(correctionKey(pk)),
            name: "Clean slate",
            amount: 1,
            note: "",
            categoryFk: "0",
            walletFk: const Value("card"),
            dateCreated: Value(daysAgo(0)),
            paid: const Value(true),
          ));
      return pk;
    });
    await openList(tester);
    await tapKey(tester, "external-balance-" + slate);
    expect(inKey("slate-corrected", "1,284.71"), findsOneWidget);
    expect(inKey("slate-as-in-cashcaval", "1,284.71"), findsOneWidget);
    expect(byKey("slate-effect-correction"), findsNothing);
    await tapKey(tester, "slate-save");
    expect((await run(tester, () => db.externalAccountsDao.getBalance(slate)))!.amount, -1284.71);
    // The box leads to the correction that is there.
    await tapKey(tester, "external-balance-" + slate);
    await tapKey(tester, "slate-effects");
    await settle(tester, rounds: 12);
    expect(find.byType(TransactionsSearchPage), findsOneWidget);
    // The next match run takes it away. An open page would hold up its writes, because its own queries need frames.
    await tester.pumpWidget(Container());
    await settle(tester, rounds: 12);
    await run(tester, () => runMatchingForAccount(db, account.externalAccountPk));
    expect(await correctionOf(tester, slate), isNull);
  });

  for (ExternalBalanceType type in [ExternalBalanceType.expected, ExternalBalanceType.closingBooked]) {
    testWidgets("one from the bank's ${type.name} balance takes the balance that its line shows", (tester) async {
      phoneScreen(tester, height: 1900);
      await seed(tester);
      // The app and the bank show 5,000.00 more than the balance, −1,287.71.
      String reported = await run(tester, () async {
        ExternalAccountsDao dao = db.externalAccountsDao;
        await dao.updateAccount(account.copyWith(shownBalanceMode: ExternalShownBalanceMode.balancePlusAmount));
        account = (await dao.getAccount(account.externalAccountPk))!;
        ExternalSource bank =
            await dao.sourceOfKind(account.externalAccountPk, ExternalSourceKind.psd2, label: "Bank");
        await dao.saveSourceBalance(
          accountPk: account.externalAccountPk,
          sourcePk: bank.externalSourcePk,
          type: type,
          amount: 3712.29,
          referenceDate: daysAgo(2),
        );
        return (await dao.watchBalances(account.externalAccountPk).first)
            .firstWhere((b) => b.type == type)
            .externalBalancePk;
      });
      await openList(tester);
      expect(inKey("external-balance-" + reported, "1,287.71"), findsOneWidget);
      await tapKey(tester, "external-balance-" + reported);
      await tapKey(tester, "balance-line-slate");
      expect(inKey("slate-effect-correction", "12.50"), findsOneWidget);
      await tapKey(tester, "slate-save");
      BalanceRowInput slate = await newestSlate(tester);
      expect([slate.type, slate.amount], [type, closeTo(-1287.71, 1e-9)]);
      expect(inKey("external-balance-" + slate.key, "1,287.71"), findsOneWidget);
      expect((await correctionOf(tester, slate.key))!.amount, closeTo(-12.50, 1e-9));

      // Removed, it leaves the bank's own balance, and no copy of it. An open page would hold up the writes.
      await tester.pumpWidget(Container());
      await settle(tester, rounds: 12);
      await run(tester, () async => removeSlateOf(db, await loadBalanceCheck(db, account), slate.key));
      expect(await run(tester, () => db.externalAccountsDao.getBalance(slate.key)), isNull);
      expect(await run(tester, () => db.externalAccountsDao.getBalance(reported)), isNotNull);
    });
  }

  testWidgets("a corrected one in Cashcaval's balance can take that balance again", (tester) async {
    phoneScreen(tester, height: 1900);
    await seed(tester);
    String slate = await run(tester, () async {
      String pk = await db.externalAccountsDao.saveSlate(
        accountPk: account.externalAccountPk,
        type: ExternalBalanceType.cashcaval,
        amount: -1290,
        referenceDate: daysAgo(0),
      );
      await runMatchingForAccount(db, account.externalAccountPk, correcting: {pk});
      return pk;
    });
    await openList(tester);
    await tapKey(tester, "external-balance-" + slate);
    expect(inKey("slate-corrected", "1,290.00"), findsOneWidget);
    expect(inKey("slate-effect-correction", "5.29"), findsOneWidget);
    await tapKey(tester, "slate-as-in-cashcaval");
    expect(byKey("slate-effect-correction"), findsNothing);
    expect(inKey("slate-effect-account", "1,284.71"), findsOneWidget);
    await tapKey(tester, "slate-save");
    expect(await correctionOf(tester, slate), isNull);
    expect(inKey("external-balance-" + slate, "As in Cashcaval"), findsOneWidget);
    expect(inKey("external-balance-" + slate, "1,284.71"), findsOneWidget);
  });
}

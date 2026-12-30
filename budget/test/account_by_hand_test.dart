import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/external/balanceForm.dart';
import 'package:budget/pages/external/balanceHistoryPage.dart';
import 'package:budget/pages/external/balanceLineRow.dart';
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/external/linkExternalAccountSheet.dart';
import 'package:budget/pages/external/recordBalanceSheet.dart';
import 'package:budget/pages/external/slateReview.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/slateHints.dart';
import 'package:budget/struct/external/typedRows.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/balanceCheckCard.dart' show balanceDayText;
import 'package:budget/widgets/fab.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart' show appears, disappears, settleIo;
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart' show loadAppFonts;

// The page of a shadow account that is kept by hand, and working back before its clean slate (docs/features/
// balance-checks.md, BC-01, BC-02, BC-14 and BC-16). Data is invented.

void main() {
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
  DateTime at(int days, [int hour = 12]) => daysAgo(days).add(Duration(hours: hour));

  // An account of "savings" without a source. Cashcaval has 700.00 forty days ago, and lacks 48.00 that went out between
  // the last two balances. With `slate`, a clean slate thirty days ago corrects it by −200.00.
  Future<ExternalAccount> byHand(MatchingFixture f, {bool balances = true}) async {
    ExternalAccountsDao dao = f.db.externalAccountsDao;
    ExternalAccount account = await dao.createAccount(
      walletPk: "savings",
      currency: "ron",
      name: "Meridian",
      kind: ExternalAccountKind.other,
    );
    await f.cashcaval("open", "Opening", 700, at(40), wallet: "savings");
    await f.cashcaval("old", "Books", -20, at(35), wallet: "savings");
    await f.cashcaval("lunch", "Lunch", -30, at(25), wallet: "savings");
    await f.cashcaval("tram", "Tram", -5, at(10), wallet: "savings");
    await f.cashcaval("bread", "Bread", -10, at(1), wallet: "savings");
    if (!balances) return account;
    String slate = await dao.saveSlate(
      accountPk: account.externalAccountPk,
      type: ExternalBalanceType.reading,
      amount: 480,
      referenceDate: at(30),
    );
    for ((int, double) r in [(20, 450.0), (5, 397.0)]) {
      await dao.saveReading(accountPk: account.externalAccountPk, amount: r.$2, referenceDate: at(r.$1));
    }
    await runMatchingForAccount(f.db, account.externalAccountPk, correcting: {slate});
    return account;
  }

  // A write while a page with streams is open. Frames go on until it is through, since the page's reads share the queue of
  // the database.
  Future<T> writeBehind<T>(WidgetTester tester, Future<T> Function() write) async {
    late T result;
    bool written = false;
    write().then((value) {
      result = value;
      written = true;
    });
    await settleIo(tester, until: () async => written);
    return result;
  }

  Future<void> openPage(WidgetTester tester, ExternalAccount account,
      {double textScale = 1, double height = 2600}) async {
    await pumpAndPush(
      tester,
      ExternalAccountPage(externalAccountPk: account.externalAccountPk, initialAccount: account),
      textScale: textScale,
      size: Size(360, height),
    );
    await settleIo(tester, until: appears(byKey("external-account-unlink")));
  }

  // The sections that only bank transactions or a source bring.
  const List<String> ofReview = ["external-account-review", "external-account-transactions"];
  const List<String> ofSources = [
    "external-account-add-source",
    "external-account-upload-statement",
    "balance-open-check",
    "external-account-posting-delay",
    "balance-history-settings-row",
  ];
  void expectShown(List<String> keys, bool shown) {
    for (String key in keys) {
      expect(byKey(key), shown ? findsOneWidget : findsNothing, reason: key);
    }
  }

  for (double scale in [1.0, 1.3]) {
    testWidgets("it has the balances and nothing about bank transactions, at text scale $scale", (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      ExternalAccount account = await dbWork(tester, () => byHand(f));
      await openPage(tester, account, textScale: scale);
      expect(tester.takeException(), isNull);
      expectShown(ofReview, false);
      expectShown(ofSources, false);
      expectShown(["balance-set-slate", "balance-finding", "balance-card-transactions"], false);
      expect(inKey("balance-card-expected", "387.00"), findsOneWidget);
      expect(inKey("balance-card-difference", "48.00"), findsOneWidget);
      expect(find.byType(BalanceLineRow), findsNWidgets(3));
      expect(find.textContaining("+48.00 • 1 transaction • since ${balanceDayText(daysAgo(20))}"), findsOneWidget);
      expect(find.textContaining("Matches • 1 transaction • since ${balanceDayText(daysAgo(30))}"), findsOneWidget);
      expect(find.textContaining("Correction −200.00 • 2 transactions before"), findsOneWidget);
      // From top to bottom.
      List<double> places = [
        for (Finder part in [
          byKey("balance-check-card"),
          find.textContaining("Before ${balanceDayText(daysAgo(30))}"),
          byKey("balance-record"),
          byKey("external-account-balances"),
          byKey("external-account-name"),
          byKey("external-account-institution"),
          byKey("external-account-clean-slate"),
          byKey("balance-shown-row"),
          byKey("external-account-add-source-row"),
          byKey("external-account-unlink"),
        ])
          tester.getTopLeft(part).dy,
      ];
      expect(places, [...places]..sort());
      // The two buttons share a row, or stand below each other at a large size.
      expect(byKey("balance-correct"), findsOneWidget);
      // "All" stands beside the header, and the last row clears the add button.
      Rect all = tester.getRect(find.text("All"));
      Rect header = tester.getRect(find.text("Balance History"));
      expect(all.center.dy, moreOrLessEquals(header.center.dy, epsilon: 1.5));
      expect(all.right, moreOrLessEquals(360 - 18, epsilon: 0.5));
    });
  }

  testWidgets("the last row can scroll clear of the add button", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    ExternalAccount account = await dbWork(tester, () => byHand(f));
    await openPage(tester, account, height: 700);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -4000));
    await settleLong(tester);
    expect(tester.getRect(byKey("external-account-unlink")).bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(AddFAB)).top));
  });

  testWidgets("All opens the history, and Correct It fills the last balance in", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    appStateSettings[slateIntroSeenSetting] = true;
    ExternalAccount account = await dbWork(tester, () => byHand(f));
    await openPage(tester, account);
    await tapKey(tester, "external-account-balances-all");
    expect(find.byType(BalanceHistoryPage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settleLong(tester);
    await tapKey(tester, "balance-correct");
    expect((tester.state(find.byType(CleanSlateSheet)) as BalanceFormState).amount.text, "397.00");
    expect(inKey("slate-effect-correction", "48.00"), findsOneWidget);
    await tapKey(tester, "slate-save");
    await settleIo(tester, until: disappears(byKey("balance-correct")));
    expect(inKey("balance-card-account", "387.00"), findsOneWidget);
    expect(find.text("Balance matches"), findsOneWidget);
  });

  testWidgets("a transaction inserted by hand adds its own rows and no more", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    ExternalAccount account = await dbWork(tester, () => byHand(f));
    await openPage(tester, account);
    String pk = await writeBehind(
        tester,
        () => insertTypedTransaction(
            f.db, account, TypedTransaction(amount: -8, date: at(2), timeKnown: true, name: "Parking")));
    await settleIo(tester, until: appears(byKey("external-account-review")));
    expectShown(ofReview, true);
    expectShown(ofSources, false);
    expect(inKey("external-account-review", "1 to review"), findsOneWidget);
    expect(inKey("external-account-transactions", "1 transaction"), findsOneWidget);
    expect(find.byType(BalanceLineRow), findsNWidgets(3));
    // It counts in the expected balance, and Cashcaval lacks it.
    expect(inKey("balance-card-expected", "379.00"), findsOneWidget);
    expect(inKey("balance-card-difference", "56.00"), findsOneWidget);
    expect(tester.getTopLeft(byKey("external-account-transactions")).dy,
        lessThan(tester.getTopLeft(byKey("external-account-balances")).dy));

    await writeBehind(tester, () => f.db.externalAccountsDao.deleteTransactions([pk]));
    await settleIo(tester, until: disappears(byKey("external-account-transactions")));
    await settleIo(tester, until: disappears(byKey("external-account-review")));
    expect(inKey("balance-card-difference", "48.00"), findsOneWidget);
  });

  testWidgets("a source brings its sections, and removing it takes them away", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    ExternalAccount account = await dbWork(tester, () => byHand(f));
    await openPage(tester, account);
    ExternalSource source = await writeBehind(
        tester,
        () => f.db.externalAccountsDao
            .sourceOfKind(account.externalAccountPk, ExternalSourceKind.statement, label: "Statements"));
    await settleIo(tester, until: appears(byKey("external-account-add-source")));
    expectShown(ofReview, true);
    expectShown(ofSources, true);
    expectShown(["external-account-balances", "external-account-add-source-row", "balance-correct"], false);
    expect(byKey("external-source-row-statement"), findsOneWidget);
    await writeBehind(tester, () => f.db.externalAccountsDao.removeSource(source.externalSourcePk));
    await settleIo(tester, until: appears(byKey("external-account-add-source-row")));
    expectShown(ofSources, false);
    expect(byKey("external-account-balances"), findsOneWidget);
  });

  testWidgets("the add button has the menu of the bank transactions", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    ExternalAccount account = await dbWork(tester, () => byHand(f));
    await openPage(tester, account, height: 900);
    await tapKey(tester, "external-account-add");
    for (String key in ["external-add-transaction", "external-add-balance", "external-add-slate"]) {
      expect(byKey(key), findsOneWidget);
    }
    await tapKey(tester, "external-add-balance");
    expect(find.byType(RecordBalanceSheet), findsOneWidget);
  });

  for (double scale in [1.0, 1.3]) {
    testWidgets("a new account filled by hand asks for its balance at once, at text scale $scale", (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      appStateSettings[slateIntroSeenSetting] = true;
      await dbWork(tester, () => f.cashcaval("open", "Opening", 700, at(40), wallet: "savings"));
      await pumpAndRun(
        tester,
        (context) => openLinkExternalAccountSheet(context, reviewWallets.indexedByPk["savings"]!),
        textScale: scale,
        size: const Size(360, 1500),
      );
      await tapKey(tester, "external-source-option-manual");
      await settleIo(tester, until: appears(find.byType(RecordBalanceSheet)));
      expect(tester.takeException(), isNull);
      // The account is set to today's balance in this one sheet.
      await tester.enterText(
          find.descendant(of: byKey("balance-reading-value"), matching: find.byType(EditableText)), "480");
      await settleLong(tester);
      await tapKey(tester, "balance-reading-correct");
      await tapKey(tester, "slate-save");
      await settleIo(tester, until: appears(find.text("Balance matches")));
      expect(find.textContaining("Correction −220.00 • 1 transaction before"), findsOneWidget);
      expect(byKey("balance-correct"), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets("without a balance, the page has one button", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    ExternalAccount account = await dbWork(tester, () => byHand(f, balances: false));
    await openPage(tester, account);
    expect(find.text("No balance yet"), findsOneWidget);
    Rect record = tester.getRect(byKey("balance-record"));
    expect(record.width, moreOrLessEquals(360 - 2 * 13, epsilon: 0.5));
    expectShown(["balance-upload-statement", "balance-correct", "external-account-balances"], false);
  });

  group("working back", () {
    Future<void> openBack(WidgetTester tester, ExternalAccount account, {double textScale = 1}) async {
      await openPage(tester, account, textScale: textScale);
      await tester.tap(find.textContaining("Before ${balanceDayText(daysAgo(30))}"));
      await settleIo(tester, until: appears(find.byType(StretchBalances)));
    }

    for (double scale in [1.0, 1.3]) {
      testWidgets("shows the balances in place of the four lists, at text scale $scale", (tester) async {
        MatchingFixture f = await openReviewFixture(tester);
        ExternalAccount account = await dbWork(tester, () => byHand(f));
        await openBack(tester, account, textScale: scale);
        expect(tester.takeException(), isNull);
        expect(find.text("Unmatched"), findsNothing);
        expect(byKey("balance-card-transactions"), findsNothing);
        expect(byKey("slate-review-note"), findsOneWidget);
        Finder lines = find.descendant(of: find.byType(StretchBalances), matching: find.byType(BalanceLineRow));
        expect(lines, findsOneWidget);
        // The clean slate looks like one, with what its own check says.
        expect(find.descendant(of: lines, matching: find.text("Clean Slate")), findsOneWidget);
        expect(find.textContaining("+200.00 • 2 transactions • since ${balanceDayText(daysAgo(40))}"), findsOneWidget);

        // Record Balance starts with the end of the month before.
        await tapKey(tester, "slate-review-record");
        BalanceFormState form = tester.state(find.byType(RecordBalanceSheet)) as BalanceFormState;
        DateTime slate = at(30);
        expect(form.time, slateEndOf(DateTime(slate.year, slate.month, 0)));
        // A balance of 38 days ago splits the correction: 150.00 was missing by then.
        form.setTime(slateEndOf(daysAgo(38)));
        await tester.enterText(
            find.descendant(of: byKey("balance-reading-value"), matching: find.byType(EditableText)), "550");
        await settleLong(tester);
        await tapKey(tester, "balance-reading-save");
        await settleIo(tester, until: () async => lines.evaluate().length == 2);
        expect(find.textContaining("+150.00 • 1 transaction • since ${balanceDayText(daysAgo(40))}"), findsOneWidget);
        expect(find.textContaining("+50.00 • 1 transaction • since ${balanceDayText(daysAgo(38))}"), findsOneWidget);
        expect(tester.takeException(), isNull);
        // The correction stays, and so does the balance of today.
        BalanceCheckData data = await writeBehind(tester, () => loadBalanceCheck(f.db, account));
        expect(data.corrections.values.single, closeTo(-200, 1e-9));
        expect(data.check.cashcaval, closeTo(435, 1e-9));
      });
    }

    testWidgets("Add Transaction opens on a day where something is missing", (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      ExternalAccount account = await dbWork(tester, () => byHand(f));
      await openBack(tester, account);
      await tester.tap(byKey("slate-review-add"));
      await settleIo(tester, until: appears(find.byType(AddTransactionPage)));
      AddTransactionPage page = tester.widget(find.byType(AddTransactionPage));
      expect(page.selectedWallet!.walletPk, "savings");
      expect(page.selectedDate, at(31));
      expect(page.selectedAmount, isNull);
    });

    testWidgets("a stretch with a bank transaction keeps the four lists", (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      ExternalAccount account = await dbWork(tester, () async {
        ExternalAccount account = await byHand(f);
        await insertTypedTransaction(
            f.db, account, TypedTransaction(amount: -8, date: at(33), timeKnown: true, name: "Parking"));
        return account;
      });
      await openPage(tester, account);
      await tester.tap(find.textContaining("Before ${balanceDayText(daysAgo(30))}"));
      await settleIo(tester, until: appears(find.text("Unmatched")));
      expect(find.byType(StretchBalances), findsNothing);
      expect(byKey("slate-review-record"), findsNothing);
    });

    testWidgets("once nothing is left to correct, the clean slate can go", (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      ExternalAccount account = await dbWork(tester, () => byHand(f));
      await openBack(tester, account);
      await writeBehind(tester, () async {
        await f.cashcaval("found", "Rent share", -200, at(33), wallet: "savings");
        await runMatchingForAccount(f.db, account.externalAccountPk);
      });
      await settleIo(tester, until: appears(byKey("slate-remove")));
      expect(find.text("Nothing left to correct"), findsOneWidget);
      expect(byKey("slate-review-record"), findsNothing);
      expect(byKey("slate-review-note"), findsNothing);
    });
  });

  test("the settings search knows which accounts have a source", () async {
    MatchingFixture f = MatchingFixture();
    await f.setUp();
    addTearDown(f.tearDown);
    ExternalAccount account = await byHand(f);
    await insertTypedTransaction(f.db, account, TypedTransaction(amount: -8, date: at(2), name: "Parking"));
    var (List<ExternalAccount> all, Set<String> withSource) =
        await f.db.externalAccountsDao.watchAccountsWithSources().first;
    expect([for (ExternalAccount a in all) a.name], ["Northbank card", "Meridian"]);
    expect(withSource, {f.accountPk});
  });

  // Keeps the header of a section in line with the settings rows below it.
  testWidgets("the headers line up", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    ExternalAccount account = await dbWork(tester, () => byHand(f));
    await openPage(tester, account);
    List<double> starts = [
      for (Element header in find.byType(SettingsHeader).evaluate())
        tester.getTopLeft(find.descendant(of: find.byWidget(header.widget), matching: find.byType(RichText)).first).dx,
    ];
    expect(starts, hasLength(2));
    expect(starts.first, starts.last);
  });
}

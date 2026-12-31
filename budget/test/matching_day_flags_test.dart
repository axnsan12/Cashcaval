import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/external/balanceLineRow.dart' show slateBlue;
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/matchingDay.dart';
import 'package:budget/struct/external/cleanSlates.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/slateHints.dart';
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/struct/privateMode.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/balanceCheckCard.dart' show balanceDayText;
import 'package:budget/widgets/dateDivider.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/filter_chips.dart';
import 'helpers/slate_fixture.dart';
import 'helpers/statement_harness.dart';
import 'helpers/widget_harness.dart' show loadAppFonts;

// The flags beside the dates in the list of external transactions, and the sheet that one opens (EA-73). Data is invented.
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

  Finder byKey(String key) => find.byKey(ValueKey(key));
  Finder lineOf(int days) => byKey("external-day-${daysAgo(days).toIso8601String()}");
  Finder flagOf(int days) =>
      find.descendant(of: lineOf(days), matching: byKey("external-day-flag"));

  // The days with a flag, among those of the list.
  List<int> flagged(WidgetTester tester) => [
        for (int days in [20, 14, 12, 9, 6, 5, 3, 1, 0])
          if (flagOf(days).evaluate().isNotEmpty) days,
      ];

  // An account whose bank lists everything, without a clean slate. Cashcaval lacks the refund of 9 days ago, and has two
  // others since 5 days ago that the bank never had and that make up for it. `slate` sets a clean slate that many days ago.
  Future<void> seed(WidgetTester tester, {int? slate, bool balance = true}) async {
    (db, account) = await openStatementDatabase(tester);
    appStateSettings[slateIntroSeenSetting] = true;
    await run(tester, () async {
      ExternalAccountsDao dao = db.externalAccountsDao;
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: const Value("food"), name: "food", order: 0));
      await dao.deleteSlate(firstSlateKey(account.externalAccountPk));
      await bankListsSince(db, account.externalAccountPk, daysAgo(60));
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
      List<ParsedRow> rows = [];
      for (var (String name, double amount, DateTime at, bool inCashcaval) in [
        ("Salary", 1000.0, daysAgo(20, 9), true),
        ("FreshMart", -140.0, daysAgo(14, 9), true),
        ("Phone bill", -38.8, daysAgo(12, 9), true),
        ("Refund", 12.5, daysAgo(9, 9), false),
        ("Books", -61.2, daysAgo(6, 9), true),
        ("Cafe Luna", -9.5, daysAgo(3, 9), true),
        ("Bakery", -4.25, daysAgo(1, 9), true),
        ("Parking", -2.5, daysAgo(0), true),
      ]) {
        rows.add(ParsedRow(
          eventDate: at,
          eventTimeKnown: true,
          amount: amount,
          counterparty: name,
          sourceId: name,
        ));
        if (inCashcaval) await entry(name, amount, at);
      }
      await entry("Bottles", 4.1, daysAgo(5, 20));
      await entry("Found", 8.4, daysAgo(5, 21));
      await ExternalImporter(db).apply(ExternalImportRequest(
        accountPk: account.externalAccountPk,
        sourcePk: bank.externalSourcePk,
        rows: rows,
      ));
      if (balance) {
        await dao.saveReading(
          balancePk: "read",
          accountPk: account.externalAccountPk,
          amount: 763,
          referenceDate: daysAgo(3, 12),
        );
      }
      if (slate != null) {
        await dao.saveSlate(
          accountPk: account.externalAccountPk,
          type: ExternalBalanceType.cashcaval,
          amount: 0,
          referenceDate: slateEndOf(daysAgo(slate)),
        );
      }
      await runMatchingForAccount(db, account.externalAccountPk);
      account = (await dao.getAccount(account.externalAccountPk))!;
    });
  }

  Future<void> openList(WidgetTester tester, {double textScale = 1, String? beforeSlate}) => pumpAndOpen(
        tester,
        (context) =>
            pushRoute(context, ExternalTransactionsPage(account: account, beforeSlate: beforeSlate)),
        textScale: textScale,
      );

  Future<void> tapOn(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await settle(tester, rounds: 12);
  }

  testWidgets("without a clean slate, each day that matches has a flag, but not today", (tester) async {
    phoneScreen(tester, height: 1900);
    await seed(tester);
    await openList(tester);
    // The refund is missing from 9 days ago on, until the two others make up for it.
    expect(flagged(tester), [20, 14, 12, 3, 1]);
    expect(lineOf(9), findsOneWidget);
    expect(lineOf(0), findsOneWidget);
    Icon flag = tester.widget(flagOf(12));
    expect(flag.color, slateBlue(tester.element(flagOf(12))));
  });

  testWidgets("after a clean slate, only the days since then have one", (tester) async {
    phoneScreen(tester, height: 1900);
    await seed(tester, slate: 14);
    await openList(tester);
    expect(flagged(tester), [12, 3, 1]);
    expect(lineOf(20), findsOneWidget);
  });

  testWidgets("without a balance there is nothing to match", (tester) async {
    phoneScreen(tester, height: 1900);
    await seed(tester, balance: false);
    await openList(tester);
    expect(lineOf(12), findsOneWidget);
    expect(flagged(tester), isEmpty);
  });

  testWidgets("the flags come and go with the balance lines", (tester) async {
    phoneScreen(tester, height: 1900);
    await seed(tester);
    await openList(tester);
    await tester.enterText(
        find.descendant(of: find.byType(TextInput), matching: find.byType(EditableText)), "FreshMart");
    await settle(tester);
    expect(lineOf(14), findsOneWidget);
    expect(byKey("external-balance-read"), findsNothing);
    expect(flagged(tester), isEmpty);
    await tester.enterText(
        find.descendant(of: find.byType(TextInput), matching: find.byType(EditableText)), "");
    await settle(tester);
    expect(flagged(tester), [20, 14, 12, 3, 1]);
    // The chip of a source hides the lines, unless Balances is chosen too.
    await tapChipIn(tester, "external-transactions-filters", externalSourceKindName(ExternalSourceKind.psd2));
    expect(flagged(tester), isEmpty);
    await tapChipIn(tester, "external-transactions-filters", "Balances");
    expect(byKey("external-balance-read"), findsOneWidget);
    expect(flagged(tester), [20, 14, 12, 3, 1]);
  });

  testWidgets("the page for what lies before a clean slate has none", (tester) async {
    phoneScreen(tester, height: 1900);
    await seed(tester, slate: 1);
    String slate = (await run(tester, () => slateOf(db, account.externalAccountPk)))!.key;
    await openList(tester, beforeSlate: slate);
    expect(lineOf(12), findsOneWidget);
    expect(flagged(tester), isEmpty);
  });

  testWidgets("a tap leads over the sheet to a clean slate, which only Save creates", (tester) async {
    phoneScreen(tester, height: 1900);
    await seed(tester);
    await openList(tester);
    // Anywhere on the line.
    await tapOn(tester, find.descendant(of: lineOf(12), matching: find.byType(DateDivider)));
    expect(find.byType(MatchingDaySheet), findsOneWidget);
    expect(find.text("Balance Matches Cashcaval"), findsOneWidget);
    expect(find.text("${balanceDayText(daysAgo(12))} • end of day"), findsOneWidget);
    expect(find.descendant(of: byKey("matching-day-balance"), matching: find.textContaining("821.20")),
        findsOneWidget);
    expect(await run(tester, () => slateOf(db, account.externalAccountPk)), isNull);

    await tapOn(tester, byKey("matching-day-slate"));
    expect(find.byType(MatchingDaySheet), findsNothing);
    CleanSlateSheet sheet = tester.widget(find.byType(CleanSlateSheet));
    expect((sheet.editing, sheet.from, sheet.startOf), (null, null, null));
    EditableText amount = tester.widget(
        find.descendant(of: byKey("slate-amount"), matching: find.byType(EditableText)));
    expect(amount.controller.text, "821.20");
    expect(find.descendant(of: byKey("slate-effect-none"), matching: find.textContaining("No correction")),
        findsOneWidget);
    expect(await run(tester, () => slateOf(db, account.externalAccountPk)), isNull);

    await tapOn(tester, byKey("slate-save"));
    BalanceRowInput slate = (await run(tester, () => slateOf(db, account.externalAccountPk)))!;
    expect((slate.type, slate.time), (ExternalBalanceType.cashcaval, slateEndOf(daysAgo(12))));
    expect(await run(tester, () => db.tryGetTransactionFromPk(correctionKey(slate.key))), isNull);
    // The list starts again from it.
    expect(flagged(tester), [3, 1]);
  });

  testWidgets("the introduction to clean slates still comes first", (tester) async {
    phoneScreen(tester, height: 1900);
    await seed(tester);
    appStateSettings[slateIntroSeenSetting] = false;
    addTearDown(() => appStateSettings[slateIntroSeenSetting] = true);
    await openList(tester);
    await tapOn(tester, flagOf(12));
    await tapOn(tester, byKey("matching-day-slate"));
    expect(find.text("Start again from a balance you trust"), findsOneWidget);
    expect(find.byType(CleanSlateSheet), findsNothing);
  });

  testWidgets("private mode hides the balance in the sheet", (tester) async {
    phoneScreen(tester, height: 1900);
    await seed(tester);
    privateMode.value = const PrivateMode(hides: HiddenAmounts.all);
    addTearDown(() => privateMode.value = const PrivateMode());
    await openList(tester);
    expect(flagOf(12), findsOneWidget);
    await tapOn(tester, flagOf(12));
    expect(byKey("matching-day-balance"), findsOneWidget);
    expect(find.descendant(of: byKey("matching-day-balance"), matching: find.textContaining("821")), findsNothing);
  });

  testWidgets("a screen reader gets the date and the flag as one button", (tester) async {
    SemanticsHandle semantics = tester.ensureSemantics();
    phoneScreen(tester, height: 1900);
    await seed(tester);
    await openList(tester);
    expect(
      tester.getSemantics(lineOf(12)),
      isSemantics(isButton: true, isHeader: true, hasTapAction: true),
    );
    expect(tester.getSemantics(lineOf(12)).getSemanticsData().label, contains("Balance Matches Cashcaval"));
    semantics.dispose();
  });

  for (double scale in [1.0, 1.3, 2.0]) {
    testWidgets("the line keeps its date whole and is high enough to tap, at text scale $scale", (tester) async {
      phoneScreen(tester, width: 360, height: 2600);
      await seed(tester);
      await openList(tester, textScale: scale);
      Rect line = tester.getRect(lineOf(12));
      Rect flag = tester.getRect(flagOf(12));
      expect(line.height, greaterThanOrEqualTo(36));
      expect(line.width, 360);
      expect(flag.right, lessThanOrEqualTo(line.right - 12));
      expect(flag.center.dy, closeTo(line.center.dy, 0.5));
      // The text of the date starts where that of a day without a flag does, and is centred on the flag.
      Rect date(int days) =>
          tester.getRect(find.descendant(of: lineOf(days), matching: find.byType(RichText)).first);
      expect(date(12).left, date(9).left);
      expect(date(12).center.dy, closeTo(flag.center.dy, 1));
      expect(date(12).right, lessThanOrEqualTo(flag.left));
      await tapOn(tester, flagOf(12));
      expect(byKey("matching-day-slate"), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}

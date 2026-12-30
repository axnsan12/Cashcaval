import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/external/balanceLineRow.dart' show BalanceLineSheet;
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/balanceHistoryPage.dart';
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/external/externalAccountsPage.dart';
import 'package:budget/pages/external/recordBalanceSheet.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/slateHints.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/slate_fixture.dart';
import 'helpers/statement_harness.dart';

// Recording a balance (EA-39), the balance history (EA-40) and the balance check (EA-31) of the card
// "Meridian Card", whose app shows the available credit on a 5,000.00 limit. Cashcaval's balance is
// −1,272.10; the bank also has a card fee of −12.50 that Cashcaval lacks. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late ExternalAccount account;

  setUpAll(setUpStatementTests);

  DateTime daysAgo(int days) {
    DateTime now = DateTime.now();
    return DateTime(now.year, now.month, now.day - days, 12);
  }

  Future<void> seed(WidgetTester tester) async {
    (db, account) = await openStatementDatabase(tester);
    await run(tester, () async {
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value("food"), name: "Food", order: 0));
      for ((String, String, double, int) t in [
        ("t0", "Groceries", -1000.0, 10),
        ("t1", "Fuel", -272.10, 5),
      ]) {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: Value(t.$1),
              name: t.$2,
              amount: t.$3,
              note: "",
              categoryFk: "food",
              walletFk: Value("card"),
              dateCreated: Value(daysAgo(t.$4)),
              paid: Value(true),
            ));
      }
      DateTime feeDay = daysAgo(3);
      await db.into(db.externalTransactions).insert(ExternalTransactionsCompanion.insert(
            externalTransactionPk: "e-fee",
            externalAccountFk: account.externalAccountPk,
            status: ExternalRowStatus.booked,
            eventDate: DateTime(feeDay.year, feeDay.month, feeDay.day),
            amount: Value(-12.5),
            displayName: Value("Card fee"),
            sourceKinds: 1 << ExternalSourceKind.statement.index,
            primaryRowFk: "row-fee",
            dateCreated: feeDay,
          ));
      await db.externalAccountsDao.saveOffset(
        accountPk: account.externalAccountPk,
        effectiveFrom: DateTime(2026, 1, 1),
        amount: 5000,
      );
    });
  }

  Future<List<ExternalBalance>> readings() =>
      balancesWithoutSlates(db);

  Finder valueField() => find.byKey(const ValueKey("balance-reading-value"));

  // Taps a button of the sheet after scrolling it into view.
  Future<void> tapInSheet(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    await settle(tester);
  }

  testWidgets('the sheet converts the typed credit and compares it with Cashcaval before saving',
      (tester) async {
    phoneScreen(tester);
    await seed(tester);
    await pumpAndOpen(tester, (context) => openRecordBalanceSheet(context, account));

    expect(find.text("Record Balance"), findsOneWidget);
    expect(find.text("Available credit in the app"), findsOneWidget);
    await tester.enterText(valueField(), "3,715.40");
    await settle(tester);

    Finder comparison = find.byKey(const ValueKey("balance-reading-comparison"));
    Finder inComparison(String text) =>
        find.descendant(of: comparison, matching: find.textContaining(text));
    expect(inComparison("3,715.40"), findsOneWidget);
    expect(inComparison("limit "), findsOneWidget);
    expect(inComparison("1,284.60"), findsOneWidget);
    expect(inComparison("1,272.10"), findsOneWidget);
    expect(inComparison("Difference"), findsOneWidget);
    expect(inComparison("12.50"), findsWidgets);
    expect(inComparison("Most likely: Card fee"), findsOneWidget);

    await tapInSheet(tester, find.byKey(const ValueKey("balance-reading-save")));
    List<ExternalBalance> saved = await run(tester, readings);
    expect(saved, hasLength(1));
    expect(saved.single.type, ExternalBalanceType.reading);
    expect(saved.single.amount, closeTo(3715.40, 1e-9));
    expect(saved.single.enteredByUser, isTrue);
    expect(saved.single.externalSourceFk, isNull);
    expect(saved.single.dateTimeModified, isNotNull);
    expect(find.text("Record Balance"), findsNothing);
  });

  testWidgets('a value with the wrong sign asks whether the app showed available credit',
      (tester) async {
    phoneScreen(tester);
    await seed(tester);
    await pumpAndOpen(tester, (context) => openRecordBalanceSheet(context, account));
    await tester.enterText(valueField(), "-1284.60");
    await settle(tester);
    // Read as available credit, −1,284.60 stands for a balance of −6,284.60.
    expect(find.textContaining("6,284.60"), findsOneWidget);

    await tapInSheet(tester, find.byKey(const ValueKey("balance-reading-save")));
    expect(find.text("Did the app show available credit?"), findsOneWidget);
    expect(await run(tester, readings), isEmpty);

    // The app showed the balance: the reading keeps what the app would show as credit.
    await tapInSheet(tester, find.byKey(const ValueKey("balance-ask-no")));
    List<ExternalBalance> saved = await run(tester, readings);
    expect(saved, hasLength(1));
    expect(saved.single.amount, closeTo(3715.40, 1e-9));
  });

  testWidgets('a reading of the history can be changed and deleted; a statement\'s closing can\'t',
      (tester) async {
    phoneScreen(tester);
    await seed(tester);
    late String readingPk;
    await run(tester, () async {
      readingPk = await db.externalAccountsDao.saveReading(
        accountPk: account.externalAccountPk,
        amount: 3715.40,
        referenceDate: DateTime.now().subtract(const Duration(hours: 1)),
      );
      ExternalSource source = await db.externalAccountsDao.sourceOfKind(
        account.externalAccountPk,
        ExternalSourceKind.statement,
        label: "Statements",
      );
      DateTime end = daysAgo(7);
      await db.into(db.externalImports).insert(ExternalImportsCompanion.insert(
            externalImportPk: Value("imp"),
            externalSourceFk: source.externalSourcePk,
            externalAccountFk: account.externalAccountPk,
            // From before the account's start and its first transaction, so the statement decides.
            periodStart: DateTime(end.year, end.month - 3, end.day),
            periodEnd: DateTime(end.year, end.month, end.day),
            complete: true,
            status: ExternalImportStatus.applied,
            closingBalance: Value(-1000),
            totalsCheck: ExternalTotalsCheck.passed,
            fileName: Value("meridian.csv"),
            rowCount: 0,
          ));
    });
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        BalanceHistoryPage(externalAccountPk: account.externalAccountPk),
      ),
    );

    Finder readingRow = find.byKey(ValueKey("balance-history-" + readingPk));
    Finder statementRow = find.byKey(const ValueKey("balance-history-import:imp"));
    expect(readingRow, findsOneWidget);
    expect(statementRow, findsOneWidget);
    expect(find.descendant(of: readingRow, matching: find.text("You")), findsOneWidget);
    expect(find.descendant(of: readingRow, matching: find.text("+12.50 RON")), findsOneWidget);
    expect(find.descendant(of: statementRow, matching: find.text("✓")), findsOneWidget);

    // The reading is the starting point: the summary gives its time, the change since and the
    // balance expected now.
    Finder summary = find.byKey(const ValueKey("balance-history-summary"));
    expect(summary, findsOneWidget);
    expect(find.descendant(of: summary, matching: find.textContaining("As of ")), findsOneWidget);
    expect(
      find.descendant(of: summary, matching: find.text("Change since last known balance")),
      findsOneWidget,
    );
    expect(find.descendant(of: summary, matching: find.text("Expected now")), findsOneWidget);

    // A statement's closing is read-only.
    await tester.tap(statementRow);
    await settle(tester);
    expect(find.byType(BalanceLineSheet), findsOneWidget);
    expect(find.byKey(const ValueKey("balance-line-change")), findsNothing);
    expect(find.byKey(const ValueKey("balance-line-delete")), findsNothing);
    await tester.binding.handlePopRoute();
    await settle(tester);

    // A tap opens the sheet of the balance's line, which offers to change it.
    Future<void> openReading() async {
      await tester.tap(readingRow);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey("balance-line-change")));
      await settle(tester);
    }

    await openReading();
    expect(find.text("Edit Reading"), findsOneWidget);
    await tester.enterText(valueField(), "3727.90");
    await settle(tester);
    expect(find.text("Matches Cashcaval"), findsOneWidget);
    await tapInSheet(tester, find.byKey(const ValueKey("balance-reading-save")));
    List<ExternalBalance> saved = await run(tester, readings);
    expect(saved.single.externalBalancePk, readingPk);
    expect(saved.single.amount, closeTo(3727.90, 1e-9));
    expect(find.descendant(of: readingRow, matching: find.text("✓")), findsOneWidget);

    // The sheet of the change can delete it too, and Cancel leaves it.
    await openReading();
    await tapInSheet(tester, find.byKey(const ValueKey("balance-reading-delete")));
    expect(find.text("Delete this reading?"), findsOneWidget);
    await tester.tap(find.text("Cancel").last);
    await settle(tester);
    expect(await run(tester, readings), hasLength(1));
    await tester.binding.handlePopRoute();
    await settle(tester);

    await tester.tap(readingRow);
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("balance-line-delete")));
    await settle(tester);
    expect(find.text("Delete this reading?"), findsOneWidget);
    await tester.tap(find.text("Delete"));
    await settle(tester);
    expect(find.byType(BalanceLineSheet), findsNothing);
    expect(await run(tester, readings), isEmpty);
    List<DeleteLog> logs = await run(tester, () => db.select(db.deleteLogs).get());
    expect(logs.map((l) => (l.type, l.entryPk)), [(DeleteLogType.ExternalBalance, readingPk)]);
    expect(readingRow, findsNothing);
  });

  // One that was a clean slate for an earlier day. The bank's amount has no limit in it, although the app shows
  // the available credit.
  testWidgets('a balance for the end of a day keeps its kind when it is changed', (tester) async {
    phoneScreen(tester, width: 360, height: 2400);
    await seed(tester);
    late String pk;
    DateTime end = slateTimeOn(daysAgo(7));
    await run(tester, () async {
      pk = await db.externalAccountsDao.saveReading(
        accountPk: account.externalAccountPk,
        amount: -1000,
        referenceDate: end,
        type: ExternalBalanceType.closingBooked,
      );
    });
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        BalanceHistoryPage(externalAccountPk: account.externalAccountPk),
      ),
      textScale: 1.3,
    );
    Finder row = find.byKey(ValueKey("balance-history-" + pk));
    expect(find.descendant(of: row, matching: find.text("You")), findsOneWidget);
    expect(find.descendant(of: row, matching: find.textContaining("1,000.00")), findsWidgets);
    await tester.tap(row);
    await settle(tester);
    expect(find.text("Booked balance"), findsWidgets);
    expect(find.text("Your reading"), findsNothing);

    await tester.tap(find.byKey(const ValueKey("balance-line-change")));
    await settle(tester);
    expect(find.text("Available credit in the app"), findsNothing);
    expect(find.byKey(const ValueKey("balance-reading-shown-as")), findsNothing);
    expect(find.descendant(of: valueField(), matching: find.textContaining("1000")), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.enterText(valueField(), "-990");
    await settle(tester);
    await tapInSheet(tester, find.byKey(const ValueKey("balance-reading-save")));
    ExternalBalance saved = (await run(tester, readings)).single;
    expect(
      [saved.externalBalancePk, saved.type, saved.amount, saved.referenceDate, saved.cleanSlate],
      [pk, ExternalBalanceType.closingBooked, -990.0, end, false],
    );
  });

  Future<void> openAccountPage(WidgetTester tester, {double textScale = 1}) async {
    await run(tester, () async {
      await db.externalAccountsDao
          .sourceOfKind(account.externalAccountPk, ExternalSourceKind.statement, label: "Statements");
      await db.externalAccountsDao.saveReading(
        accountPk: account.externalAccountPk,
        amount: 3715.40,
        referenceDate: DateTime.now().subtract(const Duration(minutes: 5)),
      );
    });
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        ExternalAccountPage(externalAccountPk: account.externalAccountPk),
      ),
      textScale: textScale,
    );
  }

  testWidgets('the balance card, the check page and the sheet hold at text scale 1.3',
      (tester) async {
    phoneScreen(tester, width: 360, height: 2400);
    await seed(tester);
    await openAccountPage(tester, textScale: 1.3);
    expect(find.byKey(const ValueKey("balance-check-card")), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("balance-open-check")));
    await settle(tester);
    expect(find.text("Most Likely"), findsOneWidget);
    await scrollAndTap(tester, find.byKey(const ValueKey("balance-page-record")));
    await tester.enterText(valueField(), "3715.40");
    await settle(tester);
    expect(find.byKey(const ValueKey("balance-reading-comparison")), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the check names the card fee and offers a clean slate', (tester) async {
    phoneScreen(tester, height: 2400);
    await seed(tester);
    appStateSettings[slateIntroSeenSetting] = true;
    await openAccountPage(tester);
    Finder card = find.byKey(const ValueKey("balance-check-card"));
    expect(find.descendant(of: card, matching: find.text("Difference")), findsOneWidget);
    expect(find.textContaining("Last match "), findsOneWidget);
    expect(find.text("Balance in the Bank App"), findsOneWidget);
    expect(find.byKey(const ValueKey("balance-set-slate")), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey("balance-open-check")));
    await settle(tester);
    expect(find.byKey(const ValueKey("balance-set-slate")), findsNothing);
    expect(find.text("Most Likely"), findsOneWidget);
    expect(find.text("Card fee"), findsOneWidget);
    expect(find.textContaining("bank transaction not in Cashcaval"), findsOneWidget);
    expect(find.byKey(const ValueKey("balance-candidate-action-e-fee")), findsOneWidget);
    expect(tester.takeException(), isNull);

    await scrollAndTap(tester, find.byKey(const ValueKey("balance-clean-slate")));
    expect(find.byType(CleanSlateSheet), findsOneWidget);
  });

  testWidgets('the account page and the account list show that the balance matches',
      (tester) async {
    phoneScreen(tester);
    await seed(tester);
    await run(
      tester,
      () => db.externalAccountsDao.saveReading(
        accountPk: account.externalAccountPk,
        amount: 3727.90,
        referenceDate: DateTime.now().subtract(const Duration(minutes: 5)),
      ),
    );
    BalanceCheckData data = await run(
      tester,
      () async => loadBalanceCheck(db, (await db.externalAccountsDao.getAccount(
        account.externalAccountPk,
      ))!),
    );
    expect(data.check.kind, BalanceCheckKind.ok);
    await pumpAndOpen(tester, (context) => pushRoute(context, const ExternalAccountsPage()));
    expect(find.byKey(const ValueKey("balance-check-line")), findsOneWidget);
    expect(find.text("✓ Balance matches"), findsOneWidget);

    await tester.tap(find.byKey(ValueKey("external-account-card-" + account.externalAccountPk)));
    await settle(tester);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey("balance-check-card")),
        matching: find.text("Balance matches"),
      ),
      findsOneWidget,
    );
  });
}

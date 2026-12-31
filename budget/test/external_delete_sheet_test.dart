import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/external/balanceLineRow.dart';
import 'package:budget/pages/external/deleteExternalSheet.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/reviewActions.dart' show openReviewRowActions;
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/deletedRows.dart' show deletedDecisionNote;
import 'package:budget/struct/settings.dart' show appStateSettings;
import 'package:budget/widgets/balanceCheckCard.dart' show balanceDayText;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/slate_fixture.dart';
import 'helpers/statement_harness.dart';
import 'helpers/widget_harness.dart' show dismissSnackbars, loadAppFonts;

// Deleting external transactions (EA-53): the selection in the list, the sheet that asks first with its
// checkbox, and every other place that offers Delete. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late ExternalAccount account;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  // One day for a whole test, also when midnight passes while it runs.
  late DateTime today;
  setUp(() => today = DateTime.now());

  DateTime daysAgo(int days, [int hour = 0, int minute = 0]) =>
      DateTime(today.year, today.month, today.day - days, hour, minute);

  Finder byKey(String key) => find.byKey(ValueKey(key));
  Finder inSheet(String text) => find.descendant(
      of: find.byType(DeleteExternalSheet), matching: find.textContaining(text));

  // A card with a payment that its notification reported twice, between two readings.
  Future<void> seed(WidgetTester tester) async {
    (db, account) = await openStatementDatabase(tester);
    await run(tester, () async {
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value("food"), name: "Food", order: 0));
      await startAccountOn(db, account.externalAccountPk, daysAgo(30));
      await bankListsSince(db, account.externalAccountPk, daysAgo(60));
      for ((String, double, DateTime) r in [
        ("r1", -100, daysAgo(10, 9)),
        ("r2", -173.50, daysAgo(2, 21)),
      ]) {
        await db.externalAccountsDao.saveReading(
          balancePk: r.$1,
          accountPk: account.externalAccountPk,
          amount: r.$2,
          referenceDate: r.$3,
        );
      }
      int notified = 1 << ExternalSourceKind.notification.index;
      for ((String, String, double, DateTime) t in [
        ("market", "FreshMart", -64, daysAgo(4, 12)),
        ("luna1", "Café Luna", -9.50, daysAgo(3, 8, 12)),
        ("luna2", "Café Luna", -9.50, daysAgo(3, 8, 13)),
      ]) {
        await db.into(db.externalTransactions).insert(ExternalTransactionsCompanion.insert(
              externalTransactionPk: t.$1,
              externalAccountFk: account.externalAccountPk,
              status: ExternalRowStatus.pending,
              eventDate: t.$4,
              eventTimeKnown: Value(true),
              amount: Value(t.$3),
              displayName: Value(t.$2),
              sourceKinds: notified,
              primaryRowFk: t.$1 + "-row",
              dateCreated: t.$4,
            ));
      }
      for ((String, String, double, DateTime) t in [
        ("t-market", "FreshMart", -64, daysAgo(4, 12)),
        ("t-luna", "Café Luna", -9.50, daysAgo(3, 8, 12)),
      ]) {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: Value(t.$1),
              name: t.$2,
              amount: t.$3,
              note: "",
              categoryFk: "food",
              walletFk: Value("card"),
              dateCreated: Value(t.$4),
              paid: Value(true),
            ));
      }
      for ((String, String, ExternalDecisionKind) link in [
        ("market", "t-market", ExternalDecisionKind.confirmed),
        ("luna1", "t-luna", ExternalDecisionKind.created),
      ]) {
        await db.into(db.externalMatchDecisions).insert(ExternalMatchDecisionsCompanion.insert(
              externalTransactionFk: link.$1,
              externalAccountFk: account.externalAccountPk,
              kind: link.$3,
              entryRef: Value(CashcavalEntryRef(transactionPk: link.$2)),
            ));
      }
    });
  }

  // The rows that the list shows.
  Future<List<String>> rows() async => [
        for (ExternalTransaction x
            in await db.externalAccountsDao.listedTransactions(account.externalAccountPk))
          x.externalTransactionPk,
      ]..sort();
  Future<List<String>> entries() async => [
        for (Transaction t in await db.select(db.transactions).get()) t.transactionPk,
      ]..sort();

  Future<void> openList(WidgetTester tester, {double textScale = 1}) => pumpAndOpen(
        tester,
        (context) => pushRoute(context, ExternalTransactionsPage(account: account)),
        textScale: textScale,
      );

  Future<void> confirm(WidgetTester tester) async {
    await tester.tap(byKey("external-delete-confirm"));
    // The deletion runs the matching before the page closes.
    await settle(tester, rounds: 12);
    await dismissSnackbars(tester);
  }

  for (double scale in [1.0, 1.5]) {
    testWidgets("a long press selects, and the sheet says what goes at text scale $scale",
        (tester) async {
      phoneScreen(tester, width: 360, height: 1800);
      await seed(tester);
      await openList(tester, textScale: scale);
      await tester.longPress(byKey("external-row-luna2"));
      await settle(tester);
      Finder bar = byKey("review-selection-bar");
      expect(find.descendant(of: bar, matching: find.text("1 selected")), findsOneWidget);
      // While a row is selected, a tap adds the next one instead of opening it.
      await tester.tap(byKey("external-row-market"));
      await settle(tester);
      expect(find.byType(ExternalTransactionPage), findsNothing);
      expect(find.descendant(of: bar, matching: find.text("2 selected")), findsOneWidget);
      expect(find.descendant(of: bar, matching: find.textContaining("73.50")), findsOneWidget);
      await tester.tap(byKey("external-row-market"));
      await settle(tester);

      await tester.tap(find.descendant(of: bar, matching: find.byIcon(Icons.delete_rounded)));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(inSheet("Delete This Transaction?"), findsOneWidget);
      expect(inSheet("Café Luna · −9.50"), findsOneWidget);
      expect(inSheet("Balance ${balanceDayText(daysAgo(2))} • matches afterwards"), findsOneWidget);
      // Nothing in Cashcaval is linked to the second row.
      expect(byKey("external-delete-entries"), findsNothing);
      expect(inSheet("Counts in no balance, even if the bank reports it again"), findsOneWidget);
      await confirm(tester);
      expect(await run(tester, rows), ["luna1", "market"]);
      expect(await run(tester, entries), ["t-luna", "t-market"]);
      expect(find.descendant(of: bar, matching: find.textContaining("selected")), findsWidgets);
      BalanceLineRow line = tester.widget(byKey("external-balance-r2"));
      expect(line.line.gap, 0);
    });
  }

  testWidgets("the checkbox starts unticked, and only a tick deletes the Cashcaval transaction",
      (tester) async {
    phoneScreen(tester, height: 1800);
    await seed(tester);
    await openList(tester);
    Future<void> openFor(String pk) async {
      await tester.tap(byKey("external-row-" + pk));
      await settle(tester);
      await tester.tap(find.byIcon(Icons.more_vert_rounded).last);
      await settle(tester);
      await tester.tap(find.text("Delete"));
      await settle(tester);
    }

    // One that Cashcaval added from the row shows the box unticked too.
    await openFor("luna1");
    Checkbox box = tester.widget(
        find.descendant(of: byKey("external-delete-entries"), matching: find.byType(Checkbox)));
    expect(box.value, isFalse);
    expect(inSheet("Delete from Cashcaval Too"), findsOneWidget);
    expect(find.textContaining("• added by Cashcaval"), findsOneWidget);
    await confirm(tester);
    // The detail closes with its transaction.
    expect(find.byType(ExternalTransactionPage), findsNothing);
    expect(await run(tester, rows), ["luna2", "market"]);
    expect(await run(tester, entries), ["t-luna", "t-market"]);

    await openFor("market");
    expect(inSheet("Balance ${balanceDayText(daysAgo(2))} • +64.00 afterwards"), findsOneWidget);
    expect(find.textContaining("• entered by you"), findsOneWidget);
    await tester.tap(byKey("external-delete-entries"));
    await settle(tester);
    await confirm(tester);
    expect(await run(tester, rows), ["luna2"]);
    expect(await run(tester, entries), ["t-luna"]);
  });

  testWidgets("the actions of the transaction's page leave room for a small header's title",
      (tester) async {
    phoneScreen(tester, width: 360, height: 800);
    await seed(tester);
    appStateSettings["forceSmallHeader"] = true;
    addTearDown(() => appStateSettings.remove("forceSmallHeader"));
    await pumpAndOpen(
      tester,
      (context) => pushRoute(context, ExternalTransactionPage(externalTransactionPk: "market")),
    );
    Rect title = tester.getRect(find.text("Bank Transaction").last);
    expect(title.right, lessThan(tester.getRect(find.byIcon(Icons.more_vert_rounded).last).left));
  });

  testWidgets("Cancel deletes nothing and keeps the selection", (tester) async {
    phoneScreen(tester, height: 1800);
    await seed(tester);
    await openList(tester);
    await tester.longPress(byKey("external-row-luna2"));
    await settle(tester);
    await tester.tap(find.byIcon(Icons.delete_rounded).last);
    await settle(tester);
    await tester.tap(byKey("external-delete-cancel"));
    await settle(tester);
    expect(await run(tester, rows), ["luna1", "luna2", "market"]);
    expect(find.text("1 selected"), findsOneWidget);
    // Back clears the selection and stays on the page.
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(ExternalTransactionsPage), findsOneWidget);
    ExternalTransactionRow row = tester.widget(byKey("external-row-luna2"));
    expect(row.selected, isFalse);
  });

  testWidgets("the sheet of a balance line deletes the row that is there twice", (tester) async {
    phoneScreen(tester, height: 1800);
    await seed(tester);
    await openList(tester);
    await tester.tap(byKey("external-balance-r2"));
    await settle(tester);
    expect(find.descendant(of: byKey("balance-line-cause-action"), matching: find.text("Delete")),
        findsOneWidget);
    await tester.tap(byKey("balance-line-cause-action"));
    await settle(tester);
    expect(inSheet("matches afterwards"), findsOneWidget);
    await confirm(tester);
    expect(await run(tester, rows), hasLength(2));
  });

  testWidgets("the review queue offers it for one row and for several", (tester) async {
    phoneScreen(tester, height: 1800);
    await seed(tester);
    await run(tester, () async {
      await db.delete(db.externalMatchDecisions).go();
      await db.delete(db.transactions).go();
    });
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        ReviewQueuePage(externalAccountPk: account.externalAccountPk),
      ),
    );
    await tester.tap(byKey("review-unmatched-market"));
    await settle(tester);
    await tester.ensureVisible(byKey("review-action-delete"));
    await settle(tester);
    await tester.tap(byKey("review-action-delete"));
    await settle(tester);
    await confirm(tester);
    expect(await run(tester, rows), ["luna1", "luna2"]);

    await tester.longPress(byKey("review-unmatched-luna1"));
    await settle(tester);
    await tester.tap(byKey("review-unmatched-luna2"));
    await settle(tester);
    await tester.tap(find.descendant(
        of: byKey("review-selection-bar"), matching: find.byIcon(Icons.more_vert_rounded)));
    await settle(tester);
    await tester.tap(find.text("Delete").last);
    await settle(tester);
    expect(inSheet("Delete 2 Transactions?"), findsOneWidget);
    await confirm(tester);
    expect(await run(tester, rows), isEmpty);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets("the Deleted chip shows the deleted rows, with Restore, at text scale $scale", (tester) async {
      phoneScreen(tester, width: 360, height: 1800);
      await seed(tester);
      // One that Cashcaval up to 7.1.1 marked void is one of them.
      await run(tester, () => ignoreExternal(db, "luna2", note: deletedDecisionNote));
      await openList(tester, textScale: scale);
      expect(byKey("external-row-luna2"), findsNothing);
      expect((tester.widget(byKey("external-balance-r2")) as BalanceLineRow).line.gap, 0);
      Finder chip = find.descendant(of: byKey("external-transactions-states"), matching: find.text("Deleted"));
      await tester.tap(chip);
      await settle(tester);
      expect(byKey("external-row-luna1"), findsNothing);
      expect(find.descendant(of: byKey("external-row-luna2"), matching: find.text("– Deleted")), findsOneWidget);
      expect(
        tester
            .widgetList<ExternalStruckText>(find.descendant(
                of: byKey("external-row-luna2"), matching: find.byType(ExternalStruckText)))
            .every((t) => t.struck),
        isTrue,
      );
      await tester.longPress(byKey("external-row-luna2"));
      await settle(tester);
      Finder bar = byKey("review-selection-bar");
      expect(find.descendant(of: bar, matching: find.byIcon(Icons.delete_rounded)), findsNothing);
      await tester.tap(find.descendant(of: bar, matching: find.byIcon(Icons.restore_page_rounded)));
      await settle(tester, rounds: 12);
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
      expect(await run(tester, rows), ["luna1", "luna2", "market"]);
      // Without a deleted row, its chip goes and the list shows every row again.
      expect(chip, findsNothing);
      expect(byKey("external-row-luna1"), findsOneWidget);
      expect((tester.widget(byKey("external-balance-r2")) as BalanceLineRow).line.gap, isNot(0));
    });

    testWidgets("a deleted row's page has no menu, and Restore, at text scale $scale", (tester) async {
      phoneScreen(tester, width: 360, height: 1200);
      await seed(tester);
      ExternalTransaction luna = (await run(tester, () async {
        await markDeleted(db, ["luna2"]);
        return db.externalAccountsDao.getTransaction("luna2");
      }))!;
      // The list opens at the row, which it hides otherwise.
      await pumpAndOpen(
        tester,
        (context) => pushRoute(context, ExternalTransactionsPage(account: account, scrollTo: luna)),
        textScale: scale,
      );
      await settle(tester, rounds: 12);
      await tester.tap(byKey("external-row-luna2"));
      await settle(tester);
      Finder page = find.byType(ExternalTransactionPage);
      expect(find.descendant(of: page, matching: find.byIcon(Icons.more_vert_rounded)), findsNothing);
      expect(find.textContaining("It counts in no balance."), findsOneWidget);
      await tester.tap(byKey("external-in-cashcaval-restore"));
      await settle(tester, rounds: 12);
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
      expect(await run(tester, rows), ["luna1", "luna2", "market"]);
      expect(find.descendant(of: page, matching: find.byIcon(Icons.more_vert_rounded)), findsOneWidget);
    });

    testWidgets("the sheets say whether a row still counts, at text scale $scale", (tester) async {
      phoneScreen(tester, width: 360, height: 1800);
      await seed(tester);
      ExternalTransaction luna = (await run(tester, () => db.externalAccountsDao.getTransaction("luna2")))!;
      await pumpAndOpen(
        tester,
        (context) => openReviewRowActions(context, luna, account),
        textScale: scale,
      );
      Finder option(String key, String text) => find.descendant(of: byKey(key), matching: find.text(text));
      expect(option("review-action-delete", "Counts in no balance"), findsOneWidget);
      expect(option("review-action-ignore", "Still counts in the balances"), findsOneWidget);
      await tester.tap(byKey("review-action-ignore"));
      await settle(tester);
      expect(byKey("review-ignore-counts"), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets("a tap on the snackbar undoes a deletion, also of the Cashcaval transaction", (tester) async {
    phoneScreen(tester, height: 1800);
    await seed(tester);
    await openList(tester);
    await tester.longPress(byKey("external-row-luna1"));
    await settle(tester);
    await tester.tap(find.byIcon(Icons.delete_rounded).last);
    await settle(tester);
    await tester.tap(byKey("external-delete-entries"));
    await settle(tester);
    await tester.tap(byKey("external-delete-confirm"));
    await settle(tester, rounds: 12);
    expect(await run(tester, rows), ["luna2", "market"]);
    expect(await run(tester, entries), ["t-market"]);
    await tester.tap(find.textContaining("Tap to undo"));
    await settle(tester, rounds: 12);
    await dismissSnackbars(tester);
    expect(await run(tester, rows), ["luna1", "luna2", "market"]);
    expect(await run(tester, entries), ["t-luna", "t-market"]);
  });
}

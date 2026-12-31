import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/struct/external/cancelledPairs.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/notificationRuntime.dart' show newRowNotifier;
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/widgets/balanceNumbersCard.dart' show AccountColorDot;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/account_text.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart' show dismissSnackbars;

// The screens of a payment and the refund that cancels it out (docs/features/cancelled-pairs.md, CP-01 to
// CP-06). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(setUpStatementTests);
  setUp(() => newRowNotifier = SilentNewRowNotifier());

  DateTime at(int days, int hour, int minute) =>
      daysAgo(days).add(Duration(hours: hour, minutes: minute));
  ParsedRow row(DateTime time, double amount, String merchant) => ParsedRow(
        eventDate: time,
        eventTimeKnown: true,
        amount: amount,
        counterparty: merchant,
        status: ExternalRowStatus.pending,
        sourceId: "$merchant:$time:$amount",
      );
  final ParsedRow payment = row(at(5, 18, 2), -14.12, "ZIPRIDE TRIP");
  final ParsedRow refund = row(at(5, 18, 31), 14.12, "ZIPRIDE TRIP");
  final ParsedRow fare = row(at(5, 18, 31), -14.99, "ZIPRIDE TRIP");

  Future<ExternalTransaction> rowOf(WidgetTester tester, MatchingFixture f, double amount) => dbWork(
      tester,
      () async => (await f.db.select(f.db.externalTransactions).get())
          .firstWhere((x) => x.amount == amount));
  Finder key(String value) => find.byKey(ValueKey(value));
  Finder within(Finder parent, Finder child) => find.descendant(of: parent, matching: child);

  testWidgets("Link Both on the card settles the two rows, and Undo puts them back (CP-01)",
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([payment, refund, fare]);
      await f.run();
    });
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk));
    ExternalTransaction paid = await rowOf(tester, f, -14.12);
    Finder card = key("review-suggestion-" + paid.externalTransactionPk);
    expect(within(card, findAccountText("● Card · looks cancelled")), findsOneWidget);
    expect(within(card, find.text("Same amount · same day · names agree")), findsOneWidget);
    expect(within(card, find.text("Not a Pair")), findsOneWidget);
    // Only the header names an account.
    expect(within(card, find.byType(AccountColorDot)), findsOneWidget);

    await tester.tap(within(card, find.text("Link Both")));
    await settleLong(tester);
    expect(card, findsNothing);
    expect((await dbWork(tester, () => counterpartOf(f.db, paid.externalTransactionPk)))?.amount, 14.12);
    expect(find.text("The refund cancels the payment out · Tap to undo"), findsOneWidget);

    await tester.tap(find.text("The refund cancels the payment out · Tap to undo"));
    await settleLong(tester);
    expect(card, findsOneWidget);
    expect(await dbWork(tester, () => counterpartOf(f.db, paid.externalTransactionPk)), isNull);

    await tester.tap(within(card, find.text("Not a Pair")));
    await settleLong(tester);
    expect(card, findsNothing);
    await dismissSnackbars(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets("the card of a payment that Cashcaval added asks before it removes it (CP-02)",
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([payment]);
      await quickAddExternal(f.db, (await f.external("ZIPRIDE")).externalTransactionPk,
          categoryPk: "transport");
      await f.notify([refund]);
      await f.run();
    });
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk));
    ExternalTransaction back = await rowOf(tester, f, 14.12);
    Finder card = key("review-suggestion-" + back.externalTransactionPk);
    // In the header, and on the line of the Cashcaval transaction.
    expect(within(card, find.text("Card")), findsNWidgets(2));
    expect(within(card, find.byType(AccountColorDot)), findsNWidgets(2));
    expect(within(card, find.textContaining("Removes Zipride Trip from Cashcaval")), findsOneWidget);
    expect(within(card, find.text("Add as Refund")), findsOneWidget);

    Future<int> transactions() async =>
        (await dbWork(tester, () => f.db.select(f.db.transactions).get())).length;
    await tester.tap(within(card, find.text("Link Both")));
    await settleLong(tester);
    await tester.tap(find.text("Cancel"));
    await settleLong(tester);
    expect(await transactions(), 1);
    expect(card, findsOneWidget);

    await tester.tap(within(card, find.text("Link Both")));
    await settleLong(tester);
    await tester.tap(find.text("Delete"));
    await settleLong(tester);
    expect(await transactions(), 0);
    expect(card, findsNothing);
    await dismissSnackbars(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets("cancelled-out rows are faded in the account's list (CP-03)", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([payment, refund, fare]);
      await f.run();
      Map<double?, String> pks = {
        for (ExternalTransaction x in await f.db.select(f.db.externalTransactions).get())
          x.amount: x.externalTransactionPk,
      };
      await linkPair(f.db, pks[-14.12]!, pks[14.12]!);
    });
    ExternalAccount account = await dbWork(
        tester, () async => (await f.db.externalAccountsDao.getAccount(f.accountPk))!);
    await pumpAndPush(tester, ExternalTransactionsPage(account: account));
    for ((double, double, String) expected in [
      (-14.12, 0.5, "– Cancelled out"),
      (14.12, 0.5, "– Cancelled out"),
      (-14.99, 1, "• Unmatched"),
    ]) {
      ExternalTransaction x = await rowOf(tester, f, expected.$1);
      Finder shown = find.byWidgetPredicate((w) =>
          w is ExternalTransactionRow &&
          w.transaction.externalTransactionPk == x.externalTransactionPk);
      expect(tester.widget<Opacity>(within(shown, find.byType(Opacity)).first).opacity, expected.$2,
          reason: "${expected.$1}");
      expect(within(shown, find.text(expected.$3)), findsOneWidget, reason: "${expected.$1}");
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets("the page of each half shows the other one, and Unlink ends the pair (CP-04)",
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    ExternalTransaction? paid;
    ExternalTransaction? back;
    await dbWork(tester, () async {
      await f.notify([payment, refund]);
      await f.run();
      List<ExternalTransaction> all = await f.db.select(f.db.externalTransactions).get();
      paid = all.firstWhere((x) => x.amount == -14.12);
      back = all.firstWhere((x) => x.amount == 14.12);
      await linkPair(f.db, paid!.externalTransactionPk, back!.externalTransactionPk);
    });
    await pumpAndPush(
        tester, ExternalTransactionPage(externalTransactionPk: paid!.externalTransactionPk));
    expect(find.text("Cancelled Out By"), findsOneWidget);
    expect(find.text("In Cashcaval"), findsNothing);
    await tester.tap(key("external-cancelled-pair-row"));
    await settleLong(tester);
    expect(find.text("Cancels Out"), findsOneWidget);
    await tester.tap(key("external-cancelled-pair-unlink"));
    await settleLong(tester);
    expect(key("external-in-cashcaval-none"), findsOneWidget);
    expect(await dbWork(tester, () => counterpartOf(f.db, paid!.externalTransactionPk)), isNull);
    await dismissSnackbars(tester);
    expect(tester.takeException(), isNull);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets("an order that a shop cancelled later is linked by hand at text scale $scale (CP-05, CP-06)",
        (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () async {
        await f.notify([
          row(at(20, 11, 14), -249, "GADGETHUB"),
          row(at(8, 9, 30), 249, "GADGETHUB"),
          fare,
        ]);
        await f.run();
      });
      await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk),
          textScale: scale, size: const Size(360, 2000));
      ExternalTransaction bought = await rowOf(tester, f, -249);
      ExternalTransaction back = await rowOf(tester, f, 249);
      await tester.tap(key("review-row-amount-" + bought.externalTransactionPk));
      await settleLong(tester);
      expect(find.text("Link to Its Refund…"), findsOneWidget);
      await tester.tap(key("review-action-pair"));
      await settleLong(tester);
      Finder candidate = key("review-pair-" + back.externalTransactionPk);
      expect(within(candidate, find.textContaining("12 days later")), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(candidate);
      await settleLong(tester);
      expect(
          (await dbWork(tester, () => counterpartOf(f.db, bought.externalTransactionPk)))?.amount, 249);
      expect(key("review-row-amount-" + bought.externalTransactionPk), findsNothing);
      await dismissSnackbars(tester);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets("both cards fit a narrow phone at a large text size", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([payment, row(at(3, 9, 0), -30, "BOOKNOOK")]);
      ExternalTransaction book = await f.external("BOOKNOOK");
      await quickAddExternal(f.db, book.externalTransactionPk, categoryPk: "food");
      await f.notify([refund, row(at(2, 9, 0), 30, "BOOKNOOK")]);
      await f.run();
    });
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk),
        textScale: 1.5, size: const Size(360, 2000));
    expect(find.text("Link Both"), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });
}

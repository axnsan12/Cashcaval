import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/reviewActions.dart' show ReviewEntryRow;
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/struct/external/decisions.dart' show ExternalConflict, linkExternal;
import 'package:budget/struct/external/links.dart' show entryKey;
import 'package:budget/struct/external/notificationRuntime.dart' show newRowNotifier;
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/globalSnackbar.dart' show SnackbarMessage;
import 'package:budget/widgets/navigationFramework.dart' show snackbarKey;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart' show dismissSnackbars;

// What Others lists on each kind of card of the review queue (docs/features/external-accounts.md §5.6): every entry but
// the one that the main button links the row to. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(setUpStatementTests);
  setUp(() => newRowNotifier = SilentNewRowNotifier());

  // Adds a transaction that is linked to `main`: its fee, or money that came back for it.
  Future<void> linked(MatchingFixture f, String pk, String name, double amount, TransactionLinkType type,
      {required String main, required DateTime date}) async {
    await f.cashcaval(pk, name, amount, date, category: "fees");
    await (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals(pk))).write(
        TransactionsCompanion(linkedTransactionFk: Value(main), linkType: Value(type)));
  }

  // Adds a transfer of 1,200.00 from the card to the savings account with a fee of 1.50, three days ago.
  Future<void> transferWithFee(MatchingFixture f) async {
    await f.cashcaval("in", "To savings", 1200, daysAgo(3), wallet: "savings", category: "0");
    await f.cashcaval("out", "To savings", -1200, daysAgo(3), category: "0", paired: "in");
    await linked(f, "fee", "Transfer fee", -1.50, TransactionLinkType.fee, main: "out", date: daysAgo(3));
  }

  // The entries of the open picker, from the top.
  List<String> listed(WidgetTester tester) => [
        for (Element e in find.byType(ReviewEntryRow).evaluate())
          if ((e.widget.key as ValueKey<String>).value case String key when key.startsWith("review-entry-"))
            key.replaceFirst("review-entry-", ""),
      ];

  Finder inEntry(String key, String text) =>
      find.descendant(of: find.byKey(ValueKey("review-entry-" + key)), matching: find.textContaining(text));

  Future<ReviewQueue> queueOf(WidgetTester tester, MatchingFixture f) =>
      dbWork(tester, () => loadReviewQueue(f.db, f.account));

  Future<String?> linkedTo(WidgetTester tester, MatchingFixture f, String name) => dbWork(tester, () async {
        CashcavalEntryRef? ref = (await f.decisionOf(name))?.entryRef;
        return ref == null ? null : entryKey(ref);
      });

  // Taps the snackbar, whose action is Undo.
  Future<void> undo(WidgetTester tester) async {
    SnackbarMessage message = snackbarKey.currentState!.currentQueue.first;
    await tester.runAsync(() async => message.onTap!());
    await settleLong(tester, rounds: 24);
  }

  String? reason(WidgetTester tester) =>
      tester.widget<AccountText>(find.byKey(const ValueKey("review-card-reason"))).text;

  void expectSettled(ReviewQueue queue) {
    expect(queue.suggested, isEmpty);
    expect(queue.unmatched, isEmpty);
    expect(queue.conflicts, isEmpty);
  }

  testWidgets("a payment with its fee in one bank row is a Link, and Others lists the fee", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await transferWithFee(f);
      await f.notify([MatchingFixture.row(daysAgo(3), -1201.50, "EASYPAY TRANSFER")]);
      await f.run();
    });
    Future<void> expectCard() async {
      SuggestionCard card = (await queueOf(tester, f)).suggested.single;
      expect((card.kind, card.entry?.key), (ExternalMatchKind.suggested, "t:out"));
      expect(reason(tester), "Net −1,201.50 RON · same day · names differ");
    }

    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk), size: const Size(360, 740), textScale: 1.3);
    await expectCard();
    expect(find.text("Combine"), findsNothing);
    await tapKey(tester, "review-card-others");
    expect(listed(tester), ["t:fee"]);
    await tester.tapAt(const Offset(180, 10));
    await settleLong(tester);

    await tapKey(tester, "review-card-primary");
    expect(await linkedTo(tester, f, "EASYPAY"), "t:out");
    expectSettled(await queueOf(tester, f));
    // The next run leaves it so.
    await dbWork(tester, f.run);
    expectSettled(await queueOf(tester, f));

    await undo(tester);
    expect(await linkedTo(tester, f, "EASYPAY"), isNull);
    await expectCard();
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets("Others puts the entry whose net is the row's amount first", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await transferWithFee(f);
      // The same amount in two parts, too far from the transfer for a suggestion.
      await f.cashcaval("chairs", "Chairs", -1000, daysAgo(20));
      await f.cashcaval("lamp", "Lamp", -201.50, daysAgo(20));
      await f.notify([MatchingFixture.row(daysAgo(18), -1201.50, "FURNITURE HOUSE")]);
      await f.run();
    });
    expect((await queueOf(tester, f)).suggested.single.kind, ExternalMatchKind.splitSuggested);
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk));
    await tapKey(tester, "review-card-others");
    expect(listed(tester), ["t:out", "t:chairs", "t:lamp", "t:fee"]);
    expect(inEntry("t:out", "same amount"), findsOneWidget);
    expect(inEntry("t:out", "net "), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets("a split card lists its parts, and one of them can be linked alone", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.cashcaval("pizza", "Pizza", -30, daysAgo(3));
      await f.cashcaval("drinks", "Drinks", -60, daysAgo(3));
      await f.cashcaval("rent", "Rent", -1210, daysAgo(3));
      await f.notify([MatchingFixture.row(daysAgo(3), -90, "PIZZERIA NAPOLI")]);
      await f.run();
    });
    expect((await queueOf(tester, f)).suggested.single.kind, ExternalMatchKind.splitSuggested);
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk));
    await tapKey(tester, "review-card-others");
    // The closest amount first.
    expect(listed(tester), ["t:drinks", "t:pizza", "t:rent"]);
    await tapKey(tester, "review-entry-t:pizza");
    await tapKey(tester, "review-link-confirm");
    expect(await linkedTo(tester, f, "NAPOLI"), "t:pizza");
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets("cashback on the same day counts too, and Others leaves the transfer out",
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await transferWithFee(f);
      await linked(f, "points", "Loyalty points", 2.10, TransactionLinkType.cashback, main: "out", date: daysAgo(3));
      await f.cashcaval("other", "Rent", -1210, daysAgo(3));
      await f.notify([MatchingFixture.row(daysAgo(3), -1199.40, "EASYPAY TRANSFER")]);
      await f.run();
    });
    SuggestionCard card = (await queueOf(tester, f)).suggested.single;
    expect((card.kind, card.entry?.key), (ExternalMatchKind.suggested, "t:out"));

    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk));
    expect(reason(tester), "Net −1,199.40 RON · same day · names differ");
    await tapKey(tester, "review-card-others");
    expect(listed(tester), isNot(contains("t:out")));
    expect(listed(tester), containsAll(["t:other", "t:fee"]));
    await tester.tapAt(const Offset(200, 10));
    await settleLong(tester);

    await tapKey(tester, "review-card-primary");
    expect(await linkedTo(tester, f, "EASYPAY"), "t:out");
    expectSettled(await queueOf(tester, f));

    await undo(tester);
    expect(await linkedTo(tester, f, "EASYPAY"), isNull);
    card = (await queueOf(tester, f)).suggested.single;
    expect((card.kind, card.entry?.key), (ExternalMatchKind.suggested, "t:out"));
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets("a refund card lists the purchase, which can hold the refund already", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      // Typed as what the purchase cost in the end.
      await f.cashcaval("shoes", "Shoes", -200, daysAgo(9));
      await f.notify([MatchingFixture.row(daysAgo(9), -249, "GADGETHUB")]);
      await linkExternal(f.db, (await f.external("GADGETHUB")).externalTransactionPk,
          const CashcavalEntryRef(transactionPk: "shoes"));
      await f.notify([MatchingFixture.row(daysAgo(2), 49, "GADGETHUB")]);
      await f.run();
    });
    ReviewQueue queue = await queueOf(tester, f);
    SuggestionCard card = queue.suggested.single;
    expect((card.kind, card.entry?.key), (ExternalMatchKind.refundSuggested, "t:shoes"));
    expect(queue.conflicts.single.kind, ExternalConflict.amountsDiffer);

    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk));
    await tapKey(tester, "review-card-others");
    expect(listed(tester), ["t:shoes"]);
    expect(inEntry("t:shoes", "same amount"), findsOneWidget);
    await tapKey(tester, "review-entry-t:shoes");
    await tapKey(tester, "review-link-confirm");
    expectSettled(await queueOf(tester, f));
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets("a group and a bill to mark paid leave out the entry of the main button", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.cashcaval("interest", "Interest", 8.50, daysAgo(3), category: "fees");
      await f.notify([
        MatchingFixture.row(daysAgo(3), 10, "INTEREST PAID"),
        MatchingFixture.row(daysAgo(3), -1.50, "TAX ON INTEREST"),
      ]);
      await f.cashcaval("bill", "Streamly", -49, daysAgo(12),
          paid: false, type: TransactionSpecialType.subscription);
      await f.cashcaval("lunch", "Lunch", -20, daysAgo(12));
      await f.notify([MatchingFixture.row(daysAgo(14), -50.10, "STREAMLY")]);
      await f.run();
    });
    Map<ExternalMatchKind, SuggestionCard> cards = {
      for (SuggestionCard c in (await queueOf(tester, f)).suggested) c.kind: c,
    };
    expect(cards.keys, unorderedEquals([ExternalMatchKind.groupSuggested, ExternalMatchKind.markPaidSuggested]));

    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk));
    for ((ExternalMatchKind, String) c in [
      (ExternalMatchKind.groupSuggested, "t:interest"),
      (ExternalMatchKind.markPaidSuggested, "t:bill"),
    ]) {
      await tester.tap(find.descendant(
        of: find.byKey(ValueKey("review-suggestion-" + cards[c.$1]!.row.pk)),
        matching: find.byKey(const ValueKey("review-card-others")),
      ));
      await settleLong(tester);
      expect(listed(tester), contains("t:lunch"));
      expect(listed(tester), isNot(contains(c.$2)));
      await tester.tapAt(const Offset(200, 10));
      await settleLong(tester);
    }
    expect(tester.takeException(), isNull);
  });
}

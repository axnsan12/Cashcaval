import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/external/notificationRuntime.dart' show newRowNotifier;
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/transactionPicker.dart' show PickerSectionTitle;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/account_text.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart' show dismissSnackbars;

// The card of income that may be the refund of a purchase of exactly its amount (docs/features/external-accounts.md
// §5.6). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(setUpStatementTests);
  setUp(() => newRowNotifier = SilentNewRowNotifier());

  // Opens the queue on an itemized purchase from 39 days ago and an income of `amount`. Returns the items by name.
  Future<(MatchingFixture, Map<String, Transaction>)> open(WidgetTester tester, double amount,
      {double textScale = 1, double back = 0}) async {
    MatchingFixture f = await openReviewFixture(tester);
    Map<String, Transaction> items = await dbWork(tester, () async {
      String? pk = await saveComposite(
          f.db,
          CompositeDraft(name: "Home store", walletPk: "card", date: daysAgo(42), items: [
            for ((String, double) i in [("Desk", -810.4), ("Kettle with a long name", -87.35)])
              CompositeItemDraft(name: i.$1, amount: i.$2, kind: CompositeItemKind.expense, categoryPk: "food"),
          ]));
      Map<String, Transaction> items = {for (Transaction t in await itemsOf(f.db, pk!)) t.name: t};
      if (back > 0) {
        await addAsRefund(f.db, items["Kettle with a long name"]!.transactionPk, amount: back, date: daysAgo(20));
      }
      await f.notify([MatchingFixture.row(daysAgo(3), amount, "PAYHUB SETTLEMENT")]);
      await f.run();
      return items;
    });
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk),
        size: const Size(360, 740), textScale: textScale);
    return (f, items);
  }

  Future<List<Transaction>> refundsOf(WidgetTester tester, MatchingFixture f) => dbWork(
      tester,
      () async => [
            for (Transaction t in await f.db.select(f.db.transactions).get())
              if (isLinked(t)) t,
          ]);

  Future<ReviewQueue> queueOf(WidgetTester tester, MatchingFixture f) =>
      dbWork(tester, () => loadReviewQueue(f.db, f.account));

  String? reason(WidgetTester tester) =>
      tester.widget<AccountText>(find.byKey(const ValueKey("review-card-reason"))).text;

  for (double textScale in [1, 1.3, 1.5]) {
    testWidgets("names the item, its receipt and its day, at text scale $textScale", (tester) async {
      await open(tester, 87.35, textScale: textScale);
      expect(findAccountText("● Card · may be a refund"), findsOneWidget);
      expect(find.text("Kettle with a long name"), findsOneWidget);
      expect(reason(tester), "Item of Home store · same amount · 39 days apart · names differ");
      expect(find.text("Add as Refund"), findsOneWidget);
      expect(find.text("Not a Refund"), findsOneWidget);
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });
  }

  testWidgets("names what is left of an item that came back in part", (tester) async {
    await open(tester, 57.35, back: 30);
    expect(reason(tester), "Item of Home store · net −57.35 RON · 39 days apart · names differ");
    await dismissSnackbars(tester);
  });

  testWidgets("adds the refund to the item, and Undo takes it back", (tester) async {
    var (MatchingFixture f, Map<String, Transaction> items) = await open(tester, 87.35);
    await tapKey(tester, "review-card-primary");
    Transaction refund = (await refundsOf(tester, f)).single;
    expect(refund.linkedTransactionFk, items["Kettle with a long name"]!.transactionPk);
    expect((refund.amount, refund.income, refund.walletFk, refund.categoryFk), (87.35, true, "card", "food"));
    expect(refund.dateCreated.difference(daysAgo(3)).inHours, lessThan(24));
    expect((await queueOf(tester, f)).badgeCount, 0);

    await tester.tap(find.textContaining("Tap to undo"));
    await settleLong(tester);
    expect(await refundsOf(tester, f), isEmpty);
    SuggestionCard card = (await queueOf(tester, f)).suggested.single;
    expect(card.entry!.ref.transactionPk, items["Kettle with a long name"]!.transactionPk);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets("adds the refund to a whole itemized transaction", (tester) async {
    var (MatchingFixture f, Map<String, Transaction> items) = await open(tester, 897.75);
    expect(reason(tester), "Same amount · 39 days apart · names differ");
    await tapKey(tester, "review-card-primary");
    expect(linkedCompositeOf((await refundsOf(tester, f)).single), items["Desk"]!.compositeFk);
    expect((await queueOf(tester, f)).badgeCount, 0);
    await dismissSnackbars(tester);
  });

  testWidgets("Not a Refund moves the row to Unmatched for good", (tester) async {
    var (MatchingFixture f, _) = await open(tester, 87.35);
    await tapKey(tester, "review-card-not-a-refund");
    await dbWorkBehind(tester, f.run);
    ReviewQueue queue = await queueOf(tester, f);
    expect((queue.suggested.length, queue.unmatched.length), (0, 1));
    expect(await refundsOf(tester, f), isEmpty);
    await dismissSnackbars(tester);
  });

  testWidgets("the ⋮ sheet leads to the other purchases and to existing transactions", (tester) async {
    await open(tester, 87.35);
    await tapKey(tester, "review-card-more");
    expect(find.byKey(const ValueKey("review-more-link")), findsOneWidget);
    await tapKey(tester, "review-more-refund");
    expect(find.widgetWithText(PickerSectionTitle, "Best match"), findsOneWidget);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });
}

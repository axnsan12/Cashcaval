import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/struct/external/cleanSlates.dart' show slateOf;
import 'package:budget/struct/external/reconcile.dart' show BalanceRowInput;
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/notificationRuntime.dart' show newRowNotifier;
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/slateHints.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/filter_chips.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart' show dismissSnackbars;

// The review queue (EA-24 to EA-29) on invented rows of "Northbank card", linked to the Card
// account: Link, Add on the prefilled page, Ignore before a date, Undo under Matched, and a
// friend's payment that settles up with the pending reimbursements account.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(setUpStatementTests);
  setUp(() => newRowNotifier = SilentNewRowNotifier());

  Finder segment(ReviewSegment s) => find.byKey(ValueKey("review-segment-" + s.name));

  String countOf(WidgetTester tester, ReviewSegment s) => tester
      .widget<Text>(find.descendant(
        of: find.byKey(ValueKey("review-count-" + s.name)),
        matching: find.byType(Text),
      ))
      .data!;

  testWidgets('Link takes one suggestion and leaves the other', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    String taxiPk = "";
    await dbWork(tester, () async {
      await f.notify([
        MatchingFixture.row(daysAgo(5), -23.40, "ZIPRIDE TRIP"),
        MatchingFixture.row(daysAgo(4), -9.50, "CAFE LUNA"),
      ]);
      taxiPk = await f.cashcaval("taxi", "Taxi home", -23.40, daysAgo(4));
      await f.cashcaval("coffee", "Breakfast", -9.50, daysAgo(4));
      await f.run();
    });
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk));

    expect(find.text("Review"), findsWidgets);
    expect(countOf(tester, ReviewSegment.suggested), "2");
    ExternalTransaction zip = await dbWork(tester, () => f.external("ZIPRIDE"));
    ExternalTransaction cafe = await dbWork(tester, () => f.external("CAFE LUNA"));
    Finder zipCard = find.byKey(ValueKey("review-suggestion-" + zip.externalTransactionPk));
    expect(zipCard, findsOneWidget);
    expect(find.descendant(of: zipCard, matching: find.text("Taxi home")), findsOneWidget);
    expect(
      find.descendant(
        of: zipCard,
        matching: find.text("Same amount · 1 day apart · names differ"),
      ),
      findsOneWidget,
    );

    await tester.tap(find.descendant(
      of: zipCard,
      matching: find.byKey(const ValueKey("review-card-primary")),
    ));
    await settleLong(tester);
    ExternalMatchDecision? linked = await dbWork(tester, () => f.decisionOf("ZIPRIDE"));
    expect(linked?.kind, ExternalDecisionKind.confirmed);
    expect(entryKey(linked!.entryRef!), "t:" + taxiPk);
    expect(zipCard, findsNothing);
    expect(countOf(tester, ReviewSegment.suggested), "1");

    expect(
      find.byKey(ValueKey("review-suggestion-" + cafe.externalTransactionPk)),
      findsOneWidget,
    );
    expect(await dbWork(tester, () => f.decisionOf("CAFE LUNA")), isNull);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('Add in a selection asks for a category when none is known and adds the row', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.statement(
        [MatchingFixture.row(daysAgo(3), -12.50, "MONTHLY CARD FEE")],
        daysAgo(30),
        daysAgo(1),
      );
      await f.run();
    });
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk));
    expect(countOf(tester, ReviewSegment.unmatched), "1");
    ExternalTransaction fee = await dbWork(tester, () => f.external("MONTHLY CARD FEE"));
    await tapKey(tester, "review-unmatched-" + fee.externalTransactionPk);
    expect(find.byKey(const ValueKey("review-action-add")), findsOneWidget);
    // A row that isn't from a person offers no settle-up.
    expect(find.byKey(const ValueKey("review-action-settle-up")), findsNothing);
    await tester.tapAt(const Offset(200, 40));
    await settleLong(tester);
    await tester.longPress(find.byKey(ValueKey("review-unmatched-" + fee.externalTransactionPk)));
    await settleLong(tester, rounds: 4);
    await tester.tap(find.byTooltip("Add"));
    await settleLong(tester);
    expect(find.text("Select Category"), findsOneWidget);
    // The category's name sits under its icon; the icon takes the tap.
    await tester.tap(find
        .descendant(
          of: find.ancestor(of: find.text("Fees").last, matching: find.byType(CategoryIcon)).first,
          matching: find.byType(Tappable),
        )
        .first);
    await settleLong(tester, rounds: 20);

    ExternalMatchDecision? decision = await dbWork(tester, () => f.decisionOf("MONTHLY CARD FEE"));
    expect(decision?.kind, ExternalDecisionKind.created);
    Transaction added = (await dbWork(
      tester,
      () => f.db.tryGetTransactionFromPk(decision!.entryRef!.transactionPk!),
    ))!;
    expect(added.amount, -12.50);
    expect(added.categoryFk, "fees");
    expect(added.walletFk, "card");
    expect(added.dateCreated, DateTime(daysAgo(3).year, daysAgo(3).month, daysAgo(3).day, 12));
    expect(countOf(tester, ReviewSegment.unmatched), "0");
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('Ignore everything before a date sets a clean slate and ignores the row',
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    appStateSettings[slateIntroSeenSetting] = true;
    await dbWork(tester, () async {
      await f.statement(
        [
          MatchingFixture.row(daysAgo(10), -5.00, "OLD PARKING"),
          MatchingFixture.row(daysAgo(6), -12.50, "MONTHLY CARD FEE"),
          MatchingFixture.row(daysAgo(2), -40.00, "GAS STATION 12"),
        ],
        daysAgo(30),
        daysAgo(1),
      );
      await f.run();
    });
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk));
    expect(countOf(tester, ReviewSegment.unmatched), "3");
    ExternalTransaction fee = await dbWork(tester, () => f.external("MONTHLY CARD FEE"));
    await tapKey(tester, "review-unmatched-" + fee.externalTransactionPk);
    await tapKey(tester, "review-action-ignore");
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey("review-ignore-reason")),
        matching: find.byType(EditableText),
      ),
      "Bank fees are in Cash",
    );
    await settleLong(tester, rounds: 2);
    await tapKey(tester, "review-ignore-before");

    // The clean slate sheet opens for the day of the row, without a balance.
    expect(find.byType(CleanSlateSheet), findsOneWidget);
    await tapKey(tester, "slate-save");
    BalanceRowInput? slate = await dbWork(tester, () => slateOf(f.db, f.accountPk));
    expect([slate?.startOnly, slate?.time], [true, daysAgo(6)]);
    ExternalMatchDecision? decision = await dbWork(tester, () => f.decisionOf("MONTHLY CARD FEE"));
    expect(decision?.kind, ExternalDecisionKind.ignored);
    expect(decision?.note, "Bank fees are in Cash");
    // Only the gas station stays: the parking row is before the clean slate now.
    expect(countOf(tester, ReviewSegment.unmatched), "1");
    ExternalTransaction gas = await dbWork(tester, () => f.external("GAS STATION"));
    expect(find.byKey(ValueKey("review-unmatched-" + gas.externalTransactionPk)), findsOneWidget);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('Undo under Matched turns an automatic link down', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(2), -23.40, "ZIPRIDE")]);
      await f.cashcaval("zip", "ZipRide", -23.40, daysAgo(2));
      await f.run();
    });
    ExternalMatch? match = await dbWork(tester, () => f.matchOf("ZIPRIDE"));
    expect(match?.kind, ExternalMatchKind.autoLinked);
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk));
    expect(countOf(tester, ReviewSegment.matched), "1");
    expect(countOf(tester, ReviewSegment.suggested), "0");
    await tester.tap(segment(ReviewSegment.matched));
    await settleLong(tester, rounds: 3);
    expect(find.text("Linked automatically in the last 14 days. Undo if one is wrong."),
        findsOneWidget);
    ExternalTransaction zip = await dbWork(tester, () => f.external("ZIPRIDE"));
    await tapKey(tester, "review-undo-" + zip.externalTransactionPk);

    ExternalMatchDecision? decision = await dbWork(tester, () => f.decisionOf("ZIPRIDE"));
    expect(decision?.kind, ExternalDecisionKind.rejected);
    expect(decision?.rejectedEntryRefs, contains("t:zip"));
    expect(countOf(tester, ReviewSegment.matched), "0");
    expect(countOf(tester, ReviewSegment.unmatched), "1");
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('a friend\'s payment offers Settle-up first and settles with pending reimbursements',
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.statement(
        [
          MatchingFixture.row(
            daysAgo(4),
            60.00,
            "TUDOR SAVA",
            note: "pizza friday",
            kindHint: "transfer",
          ),
        ],
        daysAgo(30),
        daysAgo(1),
      );
      await f.run();
    });
    expect(appStateSettings["pendingReimbursementsWalletPk"], isNull);
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk));
    ExternalTransaction tudor = await dbWork(tester, () => f.external("TUDOR SAVA"));
    Finder row = find.byKey(ValueKey("review-unmatched-" + tudor.externalTransactionPk));
    expect(find.descendant(of: row, matching: find.byKey(const ValueKey("review-person"))),
        findsOneWidget);
    expect(find.descendant(of: row, matching: find.textContaining("“pizza friday”")),
        findsOneWidget);
    await tapKey(tester, "review-unmatched-" + tudor.externalTransactionPk);

    double top(String key) => tester.getTopLeft(find.byKey(ValueKey(key))).dy;
    expect(top("review-action-settle-up"), lessThan(top("review-action-shared-expense")));
    expect(top("review-action-shared-expense"), lessThan(top("review-action-add")));
    // Money from a friend is never a refund.
    expect(find.byKey(const ValueKey("review-action-refund")), findsNothing);

    await tapKey(tester, "review-action-settle-up");
    // The pending reimbursements account is asked for once.
    expect(find.text("Pending Reimbursements Account"), findsOneWidget);
    await tester.tap(find.text("Pending reimbursements").last);
    await settleLong(tester);
    expect(appStateSettings["pendingReimbursementsWalletPk"], "pending");

    ExternalMatchDecision? decision = await dbWork(tester, () => f.decisionOf("TUDOR SAVA"));
    expect(decision?.kind, ExternalDecisionKind.created);
    Transaction leg = (await dbWork(
      tester,
      () => f.db.tryGetTransactionFromPk(decision!.entryRef!.transactionPk!),
    ))!;
    expect(leg.walletFk, "card");
    expect(leg.amount, 60.00);
    expect(leg.categoryFk, "0");
    List<Transaction> pendingLegs = await dbWork(
      tester,
      () => (f.db.select(f.db.transactions)..where((t) => t.walletFk.equals("pending"))).get(),
    );
    expect(pendingLegs, hasLength(1));
    expect(pendingLegs.single.amount, -60.00);
    expect(pendingLegs.single.pairedTransactionFk, leg.transactionPk);
    expect(pendingLegs.single.name, leg.name);
    expect(countOf(tester, ReviewSegment.unmatched), "0");
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
    appStateSettings["pendingReimbursementsWalletPk"] = null;
  });

  testWidgets('the list shows match states, the detail shows the suggestion and the link', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([
        MatchingFixture.row(daysAgo(2), -23.40, "ZIPRIDE"),
        MatchingFixture.row(daysAgo(3), -9.50, "CAFE LUNA"),
        MatchingFixture.row(daysAgo(5), -12.50, "MONTHLY CARD FEE"),
      ]);
      await f.cashcaval("zip", "ZipRide", -23.40, daysAgo(2));
      await f.cashcaval("coffee", "Breakfast", -9.50, daysAgo(2));
      await f.run();
    });
    ExternalAccount account = (await dbWork(tester, () => f.db.externalAccountsDao.getAccount(f.accountPk)))!;
    await pumpAndPush(tester, ExternalTransactionsPage(account: account), size: const Size(400, 2400));
    ExternalTransaction zip = await dbWork(tester, () => f.external("ZIPRIDE"));
    ExternalTransaction cafe = await dbWork(tester, () => f.external("CAFE LUNA"));
    ExternalTransaction fee = await dbWork(tester, () => f.external("MONTHLY CARD FEE"));
    Finder rowOf(ExternalTransaction x) =>
        find.byKey(ValueKey("external-row-" + x.externalTransactionPk));
    String stateOf(ExternalTransaction x) => tester
        .widget<Text>(find.descendant(
          of: find.descendant(of: rowOf(x), matching: find.byKey(const ValueKey("external-row-state"))),
          matching: find.byType(Text),
        ))
        .data!;
    expect(stateOf(zip), "✓ Linked");
    expect(stateOf(cafe), "? Suggested");
    expect(stateOf(fee), "• Unmatched");

    // The chips of the match states take several, with the rows of any of them.
    Future<void> tapState(String name) => tapChipIn(tester, "external-transactions-states", name);

    List<bool> shown() => [for (ExternalTransaction x in [zip, cafe, fee]) rowOf(x).evaluate().isNotEmpty];
    await tapState("Unmatched");
    expect(shown(), [false, false, true]);
    await tapState("Linked");
    expect(shown(), [true, false, true]);
    // Only transactions of a chosen source and of a chosen state are left.
    await tapChipIn(tester, "external-transactions-filters", "Notifications");
    expect(shown(), [true, false, true]);
    await tapState("Linked");
    await tapState("Unmatched");
    expect(shown(), [true, true, true]);
    await tapChipIn(tester, "external-transactions-filters", "Notifications");

    // A suggested row's detail shows its suggestion card above Add or Link.
    await tester.tap(rowOf(cafe));
    await settleLong(tester);
    Finder suggestion = find.byKey(ValueKey("external-row-suggestion-" + cafe.externalTransactionPk));
    Finder actions = find.byKey(const ValueKey("external-in-cashcaval-actions"));
    expect(suggestion, findsOneWidget);
    expect(actions, findsOneWidget);
    expect(tester.getTopLeft(suggestion).dy, lessThan(tester.getTopLeft(actions).dy));
    Navigator.of(tester.element(find.byType(ExternalTransactionPage))).pop();
    await settleLong(tester);

    await tester.tap(rowOf(zip));
    await settleLong(tester);
    expect(find.byType(ExternalTransactionPage), findsOneWidget);
    expect(find.text("In Cashcaval"), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey("external-in-cashcaval-entry")),
        matching: find.text("ZipRide"),
      ),
      findsOneWidget,
    );
    expect(find.text("Linked automatically: same amount, same day, names agree"), findsOneWidget);
    // Outside a picker, the entry has no room for a radio button beside its amount.
    Finder entry = find.byKey(const ValueKey("external-in-cashcaval-entry"));
    Rect amount = tester.getRect(find.descendant(of: entry, matching: find.textContaining("23.40")).last);
    expect(tester.getRect(entry).right - amount.right, closeTo(4, 0.5));
    await tapKey(tester, "external-in-cashcaval-unlink");
    ExternalMatchDecision? decision = await dbWork(tester, () => f.decisionOf("ZIPRIDE"));
    expect(decision?.rejectedEntryRefs, contains("t:zip"));
    expect(find.byKey(const ValueKey("external-in-cashcaval-none")), findsOneWidget);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('the queue holds up at text scale 1.3', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([
        MatchingFixture.row(daysAgo(5), -1523.40, "ZIPRIDE INTERNATIONAL TRIP AMSTERDAM"),
        MatchingFixture.row(daysAgo(3), 60.00, "TUDOR SAVA", kindHint: "transfer"),
      ]);
      await f.cashcaval("taxi", "Taxi home from the airport after the conference", -1523.40, daysAgo(4));
      await f.cashcaval("cash-fresh", "FreshMart", -84.00, daysAgo(6), wallet: "cash");
      await f.notify([MatchingFixture.row(daysAgo(6), -84.00, "FRESHMART 0423")]);
      // A linked pair whose amounts differ, for a conflict card with three buttons.
      await f.notify([MatchingFixture.row(daysAgo(8), -61.18, "BOOKNOOK")]);
      await f.cashcaval("books", "Books for the reading club", -59.64, daysAgo(8));
      await f.run();
      await linkExternal(
        f.db,
        (await f.external("BOOKNOOK")).externalTransactionPk,
        const CashcavalEntryRef(transactionPk: "books"),
      );
    });
    await pumpAndPush(
      tester,
      ReviewQueuePage(externalAccountPk: f.accountPk),
      textScale: 1.3,
      size: const Size(360, 2400),
    );
    expect(tester.takeException(), isNull);
    for (ReviewSegment s in ReviewSegment.values) {
      await tester.tap(segment(s));
      await settleLong(tester, rounds: 3);
      expect(tester.takeException(), isNull, reason: s.name);
    }
    expect(countOf(tester, ReviewSegment.conflicts), "1");
    expect(find.byKey(const ValueKey("review-conflict-use-bank")), findsNothing);
    await tester.tap(segment(ReviewSegment.conflicts));
    await settleLong(tester, rounds: 3);
    expect(find.byKey(const ValueKey("review-conflict-use-bank")), findsOneWidget);
    expect(find.textContaining("Amounts differ · "), findsOneWidget);
    ExternalTransaction tudor = await dbWork(tester, () => f.external("TUDOR SAVA"));
    await tester.tap(segment(ReviewSegment.unmatched));
    await settleLong(tester, rounds: 3);
    await tapKey(tester, "review-unmatched-" + tudor.externalTransactionPk);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the list and the detail hold up at text scale 1.3', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([
        MatchingFixture.row(daysAgo(2), -1523.40, "ZIPRIDE INTERNATIONAL TRIP AMSTERDAM"),
        MatchingFixture.row(daysAgo(3), -9.50, "CAFE LUNA"),
      ]);
      await f.cashcaval("zip", "ZipRide International Trip Amsterdam", -1523.40, daysAgo(2));
      await f.run();
    });
    ExternalAccount account =
        (await dbWork(tester, () => f.db.externalAccountsDao.getAccount(f.accountPk)))!;
    await pumpAndPush(
      tester,
      ExternalTransactionsPage(account: account),
      textScale: 1.3,
      size: const Size(360, 2400),
    );
    expect(tester.takeException(), isNull);
    ExternalTransaction zip = await dbWork(tester, () => f.external("ZIPRIDE"));
    await tapKey(tester, "external-row-" + zip.externalTransactionPk);
    expect(find.byKey(const ValueKey("external-in-cashcaval-linked")), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

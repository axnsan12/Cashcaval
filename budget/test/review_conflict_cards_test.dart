import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/deleteExternalSheet.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/notificationRuntime.dart' show newRowNotifier;
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/widgets/navigationFramework.dart' show snackbarKey;
import 'package:budget/widgets/textWidgets.dart' show TextFont;
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart';

// The conflict cards of the review queue (EA-27): the bar with two buttons and ⋮, the action that ⋮ holds, and Use Bank
// Amount on "Group doesn't add up". Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(setUpStatementTests);
  setUp(() => newRowNotifier = SilentNewRowNotifier());

  Finder button(String name) => find.byKey(ValueKey("review-conflict-" + name));

  // Opens the conflicts of an account that has a transaction of 1,250.00 with two bank rows: 1,100.40, and `second`.
  Future<MatchingFixture> open(WidgetTester tester,
      {double second = -160.1, double textScale = 1, Locale locale = const Locale("en")}) async {
    await loadAppFonts();
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.cashcaval("tiles", "Bathroom tiles", -1250, daysAgo(4));
      await f.notify([
        MatchingFixture.row(daysAgo(4), -1100.4, "NORTHWIND TILES"),
        MatchingFixture.row(daysAgo(3), second, "SWIFTCART DELIVERY"),
      ]);
      await linkGroup(
        f.db,
        [for (String name in ["NORTHWIND", "SWIFTCART"]) (await f.external(name)).externalTransactionPk],
        const CashcavalEntryRef(transactionPk: "tiles"),
      );
    });
    await pumpAndPush(
      tester,
      ReviewQueuePage(externalAccountPk: f.accountPk, initialSegment: ReviewSegment.conflicts),
      textScale: textScale,
      size: const Size(360, 1200),
      locale: locale,
    );
    return f;
  }

  Rect cardOf(WidgetTester tester, String kind) => tester.getRect(find.byWidgetPredicate((w) =>
      w.key is ValueKey<String> && (w.key as ValueKey<String>).value.startsWith("review-conflict-$kind-")));

  // Checks that the bar at the bottom of a card has two buttons and ⋮, beside each other and inside the card.
  void expectBar(WidgetTester tester, String kind, List<String> names) {
    Rect card = cardOf(tester, kind);
    List<Rect> bar = [
      for (String name in names) tester.getRect(button(name)),
      tester.getRect(find.byKey(const ValueKey("review-card-more"))),
    ];
    for (int i = 0; i < bar.length; i++) {
      expect(card.contains(bar[i].topLeft) && card.contains(bar[i].bottomRight), isTrue, reason: "$i");
      expect(bar[i].center.dy, closeTo(bar.first.center.dy, 0.5), reason: "$i");
      if (i > 0) expect(bar[i].left, greaterThanOrEqualTo(bar[i - 1].right), reason: "$i");
    }
    for (String name in names) {
      // Every label shows in full, inside its button.
      Finder label = find.descendant(of: button(name), matching: find.byType(RichText));
      Rect inside = tester.getRect(button(name)), text = tester.getRect(label);
      expect(inside.contains(text.topLeft) && inside.contains(text.bottomRight), isTrue, reason: name);
      expect(tester.renderObject<RenderParagraph>(label).didExceedMaxLines, isFalse, reason: name);
    }
  }

  for (Locale locale in const [Locale("en"), Locale("ro")]) {
    for (double scale in [1.0, 1.5]) {
      for (bool fits in [true, false]) {
        testWidgets(
            "a sum that ${fits ? "fits" : "comes to nothing"} has two buttons and ⋮ in ${locale.languageCode} "
            "at text scale $scale", (tester) async {
          await open(tester, second: fits ? -160.1 : 1100.4, textScale: scale, locale: locale);
          expect(tester.takeException(), isNull);
          expectBar(tester, "groupDoesntAddUp", [fits ? "use-bank" : "edit-amount", "unlink-one"]);
          expect(button(fits ? "edit-amount" : "use-bank"), findsNothing);
          expect(
              tester
                  .widget<TextFont>(find.descendant(
                      of: button(fits ? "use-bank" : "edit-amount"), matching: find.byType(TextFont)))
                  .text,
              switch ((locale.languageCode, fits)) {
                ("ro", true) => "Folosește suma băncii",
                ("ro", false) => "Modifică suma",
                (_, true) => "Use Bank Amount",
                (_, false) => "Edit Amount",
              });
        });
      }
    }
  }

  testWidgets("a possible duplicate has the same bar", (tester) async {
    await loadAppFonts();
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(5), -48, "BISTRO VERDE")]);
      for (int hour in [10, 18]) {
        await f.cashcaval("meal$hour", "Bistro Verde", -48, daysAgo(5).add(Duration(hours: hour)));
      }
      await f.run();
    });
    await pumpAndPush(
        tester, ReviewQueuePage(externalAccountPk: f.accountPk, initialSegment: ReviewSegment.conflicts),
        size: const Size(360, 1200));
    expectBar(tester, "duplicateInCashcaval", ["delete-one", "link-one"]);
  });

  // Opens the conflicts of an account with one of the kind `only`: "Cafe Luna" has another amount in Cashcaval, or
  // "Metro Market" isn't on the statement.
  Future<MatchingFixture> openOne(WidgetTester tester, ExternalConflict only, double scale, Locale locale) async {
    await loadAppFonts();
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      if (only == ExternalConflict.amountsDiffer) {
        await f.cashcaval("cafe", "Breakfast", -24, daysAgo(6));
        await f.notify([MatchingFixture.row(daysAgo(6), -26.5, "CAFE LUNA")]);
        await linkExternal(f.db, (await f.external("CAFE")).externalTransactionPk,
            const CashcavalEntryRef(transactionPk: "cafe"));
      } else {
        await f.notify([MatchingFixture.row(daysAgo(30), -80, "METRO MARKET")]);
        await f.statement([MatchingFixture.row(daysAgo(20), -9, "BOOK CORNER")], daysAgo(40), daysAgo(1));
        await f.run();
      }
    });
    await pumpAndPush(
        tester, ReviewQueuePage(externalAccountPk: f.accountPk, initialSegment: ReviewSegment.conflicts),
        textScale: scale, size: const Size(360, 1200), locale: locale);
    return f;
  }

  for (Locale locale in const [Locale("en"), Locale("ro")]) {
    for (double scale in [1.0, 1.5]) {
      testWidgets("Amounts differ has Unlink under ⋮ in ${locale.languageCode} at text scale $scale", (tester) async {
        MatchingFixture f = await openOne(tester, ExternalConflict.amountsDiffer, scale, locale);
        expectBar(tester, "amountsDiffer", ["use-bank", "keep-mine"]);
        expect(button("unlink"), findsNothing);
        await tapKey(tester, "review-card-more");
        expect(tester.takeException(), isNull);
        await tapKey(tester, "review-conflict-unlink");
        expect(find.byKey(const ValueKey("review-card-more")), findsNothing);
        expect((await dbWork(tester, () => f.decisionOf("CAFE")))!.kind, ExternalDecisionKind.rejected);
        expect((await dbWork(tester, () => f.db.getTransactionFromPk("cafe"))).amount, -24);
        await dismissSnackbars(tester);
      });

      testWidgets("Not on the statements has Delete under ⋮ in ${locale.languageCode} at text scale $scale",
          (tester) async {
        await openOne(tester, ExternalConflict.notConfirmed, scale, locale);
        expectBar(tester, "notConfirmed", ["merge-with", "keep"]);
        expect(button("delete"), findsNothing);
        await tapKey(tester, "review-card-more");
        // Cashcaval has no transaction for it to go to.
        expect(find.byKey(const ValueKey("review-go-to-candidate")), findsNothing);
        await tapKey(tester, "review-conflict-delete");
        expect(find.byType(DeleteExternalSheet), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets("⋮ goes to the linked transaction", (tester) async {
    await open(tester);
    await tapKey(tester, "review-card-more");
    expect(find.text("Go to Linked Transaction"), findsOneWidget);
    expect(find.text("Go to Candidate"), findsNothing);
  });

  testWidgets("Use Bank Amount sets the transaction to the sum, and the card goes", (tester) async {
    MatchingFixture f = await open(tester);
    expect(find.textContaining("add up to −1,260.50"), findsOneWidget);
    await tapKey(tester, "review-conflict-use-bank");
    expect(button("use-bank"), findsNothing);
    expect(snackbarKey.currentState!.currentQueue.single.title, "Amount set to the bank's");
    Transaction t = await dbWork(tester, () => f.db.getTransactionFromPk("tiles"));
    expect(t.amount, -1260.5);
    await dbWork(tester, () => f.run());
    expect(await dbWork(tester, () async => (await loadReviewQueue(f.db, f.account)).conflicts), isEmpty);
    await dismissSnackbars(tester);
  });
}

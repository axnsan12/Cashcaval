import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart' show AddTransactionPage;
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/pages/transactionsSearchPage.dart';
import 'package:budget/struct/external/decisions.dart' show quickAddExternal;
import 'package:budget/struct/external/notificationRuntime.dart' show newRowAsks, newRowNotifier;
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/dateDivider.dart';
import 'package:budget/widgets/externalMatchCard.dart' show ReviewPairLine;
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/util/scrollToRow.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart' show dismissSnackbars, loadAppFonts;

// Selecting several unmatched rows (EA-25), and "Go to Transaction" and "Go to Candidate" of the
// review queue, which open a list scrolled to one row. Data is invented.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
  });

  setUp(() => newRowNotifier = SilentNewRowNotifier());

  const Size phone = Size(360, 740);

  Finder unmatched(ExternalTransaction x) =>
      find.byKey(ValueKey("review-unmatched-" + x.externalTransactionPk));

  Future<void> openSegment(WidgetTester tester, ReviewSegment s) async {
    await tester.tap(find.byKey(ValueKey("review-segment-" + s.name)));
    await settleLong(tester, rounds: 4);
  }

  // The row stands whole on the screen, below the app bar.
  void expectOnScreen(WidgetTester tester, Finder row) {
    expect(row, findsOneWidget);
    Rect rect = tester.getRect(row);
    Size screen = tester.view.physicalSize;
    expect(rect.top, greaterThan(56));
    expect(rect.bottom, lessThan(screen.height));
  }

  // Three payments: "ZIPRIDE" has a known category, the others don't.
  Future<List<ExternalTransaction>> threeUnmatched(WidgetTester tester, MatchingFixture f) =>
      dbWork(tester, () async {
        await f.db.into(f.db.associatedTitles).insert(
              AssociatedTitlesCompanion.insert(
                categoryFk: "transport",
                title: "ZIPRIDE",
                order: 0,
                isExactMatch: const Value(true),
              ),
            );
        await f.notify([
          MatchingFixture.row(daysAgo(2), -20, "ZIPRIDE"),
          MatchingFixture.row(daysAgo(3), -30, "GAS STATION 12"),
          MatchingFixture.row(daysAgo(4), -5.5, "OLD PARKING"),
        ]);
        await f.run();
        return [
          for (String name in ["ZIPRIDE", "GAS STATION", "OLD PARKING"]) await f.external(name),
        ];
      });

  Future<void> pickFees(WidgetTester tester) async {
    // The category's name sits under its icon; the icon takes the tap.
    await tester.tap(find
        .descendant(
          of: find.ancestor(of: find.text("Fees").last, matching: find.byType(CategoryIcon)).first,
          matching: find.byType(Tappable),
        )
        .first);
    await settleLong(tester, rounds: 20);
  }

  testWidgets('a long press starts a selection, taps extend it, and Back clears it first',
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    List<ExternalTransaction> rows = await threeUnmatched(tester, f);
    await pumpAndPush(
      tester,
      ReviewQueuePage(externalAccountPk: f.accountPk),
      size: phone,
      textScale: 1.5,
    );
    Finder bar = find.byKey(const ValueKey("review-selection-bar"));
    expect(find.byIcon(Icons.check_box_outline_blank_rounded), findsNothing);
    expect(tester.getRect(bar).bottom, lessThanOrEqualTo(0));

    await tester.longPress(unmatched(rows[0]));
    await settleLong(tester, rounds: 4);
    expect(find.text("1 selected"), findsOneWidget);
    expect(tester.getRect(bar).top, 0);
    await tester.tap(unmatched(rows[1]));
    await settleLong(tester, rounds: 4);
    expect(find.text("2 selected"), findsOneWidget);
    // The count, the total and the icons share one row, also in large text.
    Finder inBar(Finder matching) => find.descendant(of: bar, matching: matching);
    double middle(Finder f) => tester.getCenter(f).dy;
    expect(inBar(find.textContaining("50")), findsOneWidget);
    expect(middle(inBar(find.textContaining("50"))), middle(find.text("2 selected")));
    expect(middle(inBar(find.byIcon(Icons.add_rounded))), closeTo(middle(find.text("2 selected")), 1));
    expect(inBar(find.byIcon(Icons.more_vert_rounded)), findsOneWidget);
    // A tap that selects opens no actions.
    expect(find.byKey(const ValueKey("review-action-add")), findsNothing);
    await tester.tap(unmatched(rows[0]));
    await settleLong(tester, rounds: 4);
    expect(find.text("1 selected"), findsOneWidget);

    await tester.runAsync(() => navigatorKey.currentState!.maybePop());
    await settleLong(tester, rounds: 4);
    expect(find.byType(ReviewQueuePage), findsOneWidget);
    expect(tester.getRect(bar).bottom, lessThanOrEqualTo(0));
    // Without a selection, a tap opens the actions again.
    await tester.tap(unmatched(rows[0]));
    await settleLong(tester, rounds: 4);
    expect(find.byKey(const ValueKey("review-action-add")), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Add on a selection adds known categories at once and asks for the others in turn',
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    List<ExternalTransaction> rows = await threeUnmatched(tester, f);
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk));
    await tester.longPress(unmatched(rows[0]));
    await settleLong(tester, rounds: 2);
    await tester.tap(unmatched(rows[1]));
    await tester.tap(unmatched(rows[2]));
    await settleLong(tester, rounds: 4);
    await tester.tap(find.byTooltip("Add"));
    await settleLong(tester, rounds: 20);

    List<Transaction> added =
        await dbWork(tester, () => f.db.select(f.db.transactions).get());
    expect(added.single.categoryFk, "transport");
    expect(find.text("New transaction from Northbank card · 1 of 2"), findsOneWidget);
    expect(find.byKey(ValueKey("external-ask-" + rows[1].externalTransactionPk)), findsOneWidget);
    await pickFees(tester);
    expect(find.text("New transaction from Northbank card · 2 of 2"), findsOneWidget);
    await tapKey(tester, "external-ask-later");

    added = await dbWork(tester, () => f.db.select(f.db.transactions).get());
    expect({for (Transaction t in added) t.categoryFk}, {"transport", "fees"});
    expect(unmatched(rows[1]), findsNothing);
    expect(unmatched(rows[2]), findsOneWidget);
    expect(find.text("0 selected"), findsOneWidget);
    expect(find.text("Added 2 transactions"), findsOneWidget);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  // Selects the rows and picks an item of the bar's ⋮ menu.
  Future<void> pickFromMenu(
    WidgetTester tester,
    List<ExternalTransaction> rows,
    String label,
  ) async {
    await tester.longPress(unmatched(rows.first));
    await settleLong(tester, rounds: 2);
    for (ExternalTransaction x in rows.skip(1)) {
      await tester.tap(unmatched(x));
      await settleLong(tester, rounds: 2);
    }
    await tester.tap(find.descendant(
      of: find.byKey(const ValueKey("review-selection-bar")),
      matching: find.byIcon(Icons.more_vert_rounded),
    ));
    await settleLong(tester, rounds: 4);
    await tester.tap(find.text(label).last);
    await settleLong(tester);
  }

  testWidgets('Link to Existing on a selection ranks by the sum and links every row to one entry',
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    List<ExternalTransaction> rows = await threeUnmatched(tester, f);
    await dbWork(tester, () async {
      // Closest to one row, closest to the sum of the two picked rows, and equal to their sum.
      await f.cashcaval("one", "Close to one row", -30.40, daysAgo(3), category: "fees");
      await f.cashcaval("near", "Near the sum", -34.50, daysAgo(3), category: "fees");
      await f.cashcaval("sum", "Car day", -35.50, daysAgo(9), category: "fees");
    });
    await pumpAndPush(
      tester,
      ReviewQueuePage(externalAccountPk: f.accountPk, initialSegment: ReviewSegment.unmatched),
    );
    await pickFromMenu(tester, [rows[1], rows[2]], "Link to Existing");
    expect(find.textContaining("2 bank transactions · "), findsOneWidget);
    double top(String pk) => tester.getTopLeft(find.byKey(ValueKey("review-entry-t:" + pk))).dy;
    expect(top("sum"), lessThan(top("near")));
    expect(top("near"), lessThan(top("one")));
    expect(find.textContaining("same amount"), findsOneWidget);
    await tapKey(tester, "review-entry-t:sum");
    await tapKey(tester, "review-link-confirm");
    for (String name in ["GAS STATION", "OLD PARKING"]) {
      ExternalMatchDecision? d = await dbWork(tester, () => f.decisionOf(name));
      expect(d?.kind, ExternalDecisionKind.confirmed);
      expect(d?.entryRef?.transactionPk, "sum");
    }
    expect(unmatched(rows[0]), findsOneWidget);
    expect(unmatched(rows[1]), findsNothing);
    // The sum fits, so the group raises no conflict.
    ReviewQueue queue = await dbWork(tester, () => loadReviewQueue(f.db, f.account));
    expect(queue.conflicts, isEmpty);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('Ignore on a selection takes one reason for every row, and Undo brings them back',
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    List<ExternalTransaction> rows = await threeUnmatched(tester, f);
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk));
    await pickFromMenu(tester, [rows[0], rows[2]], "Ignore");
    // Moving Match from is an option of a single row.
    expect(find.byKey(const ValueKey("review-ignore-before")), findsNothing);
    // Backing out keeps the selection.
    await tester.runAsync(() => navigatorKey.currentState!.maybePop());
    await settleLong(tester);
    expect(find.text("2 selected"), findsOneWidget);
    await tester.tap(find.descendant(
      of: find.byKey(const ValueKey("review-selection-bar")),
      matching: find.byIcon(Icons.more_vert_rounded),
    ));
    await settleLong(tester, rounds: 4);
    await tester.tap(find.text("Ignore").last);
    await settleLong(tester);
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey("review-ignore-reason")),
        matching: find.byType(EditableText),
      ),
      "Paid by work",
    );
    await tapKey(tester, "review-ignore-confirm");
    for (String name in ["ZIPRIDE", "OLD PARKING"]) {
      ExternalMatchDecision? d = await dbWork(tester, () => f.decisionOf(name));
      expect(d?.kind, ExternalDecisionKind.ignored);
      expect(d?.note, "Paid by work");
    }
    expect(unmatched(rows[1]), findsOneWidget);
    expect(unmatched(rows[0]), findsNothing);
    await tester.tap(find.text("Ignored 2 bank transactions"));
    await settleLong(tester);
    expect(unmatched(rows[0]), findsOneWidget);
    expect(unmatched(rows[2]), findsOneWidget);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('Others links a suggested row to another entry', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(5), -23.40, "ZIPRIDE TRIP")]);
      await f.cashcaval("taxi", "Taxi home", -23.40, daysAgo(4));
      await f.cashcaval("bus", "Bus pass", -25, daysAgo(4));
      await f.run();
    });
    await pumpAndPush(
      tester,
      ReviewQueuePage(externalAccountPk: f.accountPk),
      size: phone,
      textScale: 1.3,
    );
    expect(find.text("Others"), findsOneWidget);
    await tapKey(tester, "review-card-others");
    // The proposed entry isn't among the others.
    expect(find.byKey(const ValueKey("review-entry-t:taxi")), findsNothing);
    await tapKey(tester, "review-entry-t:bus");
    await tapKey(tester, "review-link-confirm");
    ExternalMatchDecision? d = await dbWork(tester, () => f.decisionOf("ZIPRIDE"));
    expect(d?.entryRef?.transactionPk, "bus");
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('Add on a selection skips a payment that is settled while the sheet is open, and what '
      'the user skips isn\'t asked about on the home screen', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    List<ExternalTransaction> rows = await threeUnmatched(tester, f);
    await dbWork(tester, () async {
      for (ExternalTransaction x in rows) await newRowAsks.ask(f.account, x);
    });
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk));
    await tester.longPress(unmatched(rows[1]));
    await settleLong(tester, rounds: 2);
    await tester.tap(unmatched(rows[2]));
    await settleLong(tester, rounds: 4);
    await tester.tap(find.byTooltip("Add"));
    await settleLong(tester, rounds: 20);
    expect(find.text("New transaction from Northbank card · 1 of 2"), findsOneWidget);
    // Another device or the notification adds the first one meanwhile. The open page reads the same
    // database, so the write runs along with the frames.
    String? elsewhere;
    unawaited(quickAddExternal(f.db, rows[1].externalTransactionPk, categoryPk: "food")
        .then((pk) => elsewhere = pk));
    await settleLong(tester);
    expect(elsewhere, isNotNull);
    await pickFees(tester);
    expect(find.text("New transaction from Northbank card · 2 of 2"), findsOneWidget);
    await tapKey(tester, "external-ask-later");
    await settleLong(tester);
    List<Transaction> added = await dbWork(tester, () => f.db.select(f.db.transactions).get());
    expect(added.single.categoryFk, "food");
    expect(await dbWork(tester, () => newRowAsks.waiting()), [rows[0].externalTransactionPk]);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('a rename rule with a deleted category doesn\'t stop the others', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    List<ExternalTransaction> rows = await threeUnmatched(tester, f);
    await dbWork(tester, () async {
      await f.db.into(f.db.merchantRenameRules).insert(MerchantRenameRulesCompanion.insert(
            merchantRenameRulePk: const Value("rule"),
            pattern: "ZIPRIDE",
            displayName: "ZIPRIDE",
            origin: RenameRuleOrigin.manual,
            categoryFk: const Value("gone"),
          ));
      await f.db.delete(f.db.associatedTitles).go();
      await (f.db.update(f.db.externalTransactions)
            ..where((x) => x.externalTransactionPk.equals(rows[0].externalTransactionPk)))
          .write(const ExternalTransactionsCompanion(renameRuleFk: Value("rule")));
      await f.db.into(f.db.associatedTitles).insert(
            AssociatedTitlesCompanion.insert(
                title: "GAS STATION 12", categoryFk: "transport", order: 0),
          );
    });
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk));
    await tester.longPress(unmatched(rows[0]));
    await settleLong(tester, rounds: 2);
    await tester.tap(unmatched(rows[1]));
    await settleLong(tester, rounds: 4);
    await tester.tap(find.byTooltip("Add"));
    await settleLong(tester, rounds: 20);
    List<Transaction> added = await dbWork(tester, () => f.db.select(f.db.transactions).get());
    expect(added.single.amount, -30);
    expect(find.byKey(ValueKey("external-ask-" + rows[0].externalTransactionPk)), findsOneWidget);
    await tapKey(tester, "external-ask-later");
    expect(find.text("Added 1 transaction"), findsOneWidget);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('Add opens the prefilled page, also with a known category', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    List<ExternalTransaction> rows = await threeUnmatched(tester, f);
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk));
    await tester.tap(unmatched(rows[0]));
    await settleLong(tester, rounds: 4);
    await tapKey(tester, "review-action-add");
    expect(find.byType(AddTransactionPage), findsOneWidget);
    expect(find.byKey(const ValueKey("external-add-banner")), findsOneWidget);
    expect(await dbWork(tester, () => f.db.select(f.db.transactions).get()), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Go to Transaction opens the external account at the row', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([
        for (int day = 1; day < 50; day++)
          for (int i = 0; i < 4; i++) MatchingFixture.row(daysAgo(day), -10.0 - i, "SHOP $day.$i"),
        MatchingFixture.row(daysAgo(40), -77, "OLD PARKING"),
      ]);
      await f.run();
    });
    ExternalTransaction parking = await dbWork(tester, () => f.external("OLD PARKING"));
    await pumpAndPush(
      tester,
      ReviewQueuePage(externalAccountPk: f.accountPk, initialSegment: ReviewSegment.unmatched),
      size: phone,
    );
    await tester.scrollUntilVisible(unmatched(parking), 600,
        scrollable: find.byType(Scrollable).first, maxScrolls: 200);
    await settleLong(tester, rounds: 2);
    await tester.tap(unmatched(parking));
    await settleLong(tester, rounds: 4);
    await tapKey(tester, "review-go-to-transaction");
    await settleLong(tester, rounds: 10);
    expect(find.byType(ExternalTransactionsPage), findsOneWidget);
    expectOnScreen(tester, find.byKey(ValueKey("external-row-" + parking.externalTransactionPk)));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Go to Candidate opens Search over all accounts and all time, at the candidate',
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      for (int day = 1; day < 50; day++) {
        for (int i = 0; i < 3; i++) {
          await f.cashcaval("t$day.$i", "Lunch $day.$i", -100.0 - day * 3 - i, daysAgo(day));
        }
        await f.cashcaval("c$day", "Other account $day", -3, daysAgo(day), wallet: "cash");
      }
      await f.cashcaval("taxi", "Taxi home", -23.40, daysAgo(39));
      await f.notify([MatchingFixture.row(daysAgo(40), -23.40, "ZIPRIDE TRIP")]);
      await f.run();
    });
    await pumpAndPush(
      tester,
      ReviewQueuePage(externalAccountPk: f.accountPk, initialSegment: ReviewSegment.suggested),
      size: phone,
    );
    expect(find.text("Not This"), findsNothing);
    await tapKey(tester, "review-card-more");
    expect(find.byKey(const ValueKey("review-go-to-transaction")), findsOneWidget);
    await tapKey(tester, "review-go-to-candidate");
    await settleLong(tester, rounds: 10);
    TransactionsSearchPage page =
        tester.widget<TransactionsSearchPage>(find.byType(TransactionsSearchPage));
    expect(page.initialFilters!.isClear(), isTrue);
    Finder taxi = find.byWidgetPredicate(
      (w) => w is TransactionEntry && w.transaction.transactionPk == "taxi",
    );
    expectOnScreen(tester, taxi);
    // What the other accounts have on the days around it shows too.
    expect(find.textContaining("Other account"), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a possible duplicate lists its transactions and goes to the newest one',
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(5), -48, "BISTRO VERDE")]);
      await f.cashcaval("late", "Bistro Verde", -48, daysAgo(5).add(const Duration(hours: 18)));
      await f.cashcaval(
          "early", "Bistro Verde", -48, daysAgo(5).add(const Duration(hours: 10)));
      await f.run();
    });
    await pumpAndPush(
      tester,
      ReviewQueuePage(externalAccountPk: f.accountPk, initialSegment: ReviewSegment.conflicts),
      size: phone,
      textScale: 1.3,
    );
    expect(find.byType(ReviewPairLine), findsNWidgets(3));
    expect(tester.takeException(), isNull);
    await tapKey(tester, "review-card-more");
    await tapKey(tester, "review-go-to-candidate");
    await settleLong(tester, rounds: 10);
    TransactionsSearchPage page =
        tester.widget<TransactionsSearchPage>(find.byType(TransactionsSearchPage));
    expect(page.scrollTo!.transactionPks, ["late"]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a matched row says why it was linked and goes to either side', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(2), -23.40, "ZIPRIDE")]);
      await f.cashcaval("zip", "ZipRide", -23.40, daysAgo(2));
      await f.run();
    });
    ExternalTransaction zip = await dbWork(tester, () => f.external("ZIPRIDE"));
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk), size: phone);
    await openSegment(tester, ReviewSegment.matched);
    await tapKey(tester, "review-matched-" + zip.externalTransactionPk);
    expect(find.text("Linked Automatically"), findsOneWidget);
    expect(find.textContaining("Same amount · same day"), findsOneWidget);
    expect(find.text("Go to Linked Transaction"), findsOneWidget);
    await tapKey(tester, "review-go-to-transaction");
    expect(find.byType(ExternalTransactionsPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('scrollToRow', () {
    late ScrollController controller;

    // Opens a list with `rowsPerDay` rows on each of 200 days, and scrolls to the row "day.0".
    Future<bool?> scrollTo(WidgetTester tester, int day, {int rowsPerDay = 5, int? without}) async {
      controller = ScrollController();
      bool? found;
      List<Widget> items = [
        for (int d = 0; d < 200; d++) ...[
          DateDivider(date: daysAgo(d)),
          for (int i = 0; i < rowsPerDay; i++)
            if (d != without) SizedBox(key: ValueKey("$d.$i"), height: 50.0 + (d + i) % 3 * 10),
        ],
      ];
      await pumpAndPush(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                found = await scrollToRow(
                  page: navigatorKey.currentContext!,
                  controller: controller,
                  date: daysAgo(day),
                  isRow: (key) => key == ValueKey("$day.0"),
                );
              },
              child: SizedBox(
                height: 600,
                child: ListView.builder(
                  controller: controller,
                  itemCount: items.length,
                  itemBuilder: (context, i) => items[i],
                ),
              ),
            ),
          ),
        ),
        size: phone,
      );
      await tester.tap(find.byType(TextButton).last, warnIfMissed: false);
      for (int i = 0; i < 120 && found == null; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      return found;
    }

    testWidgets('finds a row far down in a few frames, also in a long day', (tester) async {
      await openReviewFixture(tester);
      for ((int, int) c in [(0, 5), (3, 5), (150, 5), (199, 5), (2, 80)]) {
        expect(await scrollTo(tester, c.$1, rowsPerDay: c.$2), isTrue, reason: "$c");
        expect(find.byKey(ValueKey("${c.$1}.0")).hitTestable(), findsNothing);
        Rect rect = tester.getRect(find.byKey(ValueKey("${c.$1}.0")));
        expect(rect.top, greaterThanOrEqualTo(0));
        expect(rect.bottom, lessThanOrEqualTo(phone.height));
        await tester.pumpWidget(Container());
      }
    });

    testWidgets('stops around the date of a row that is not listed', (tester) async {
      await openReviewFixture(tester);
      expect(await scrollTo(tester, 150, without: 150), isFalse);
      Iterable<DateTime> days =
          tester.widgetList<DateDivider>(find.byType(DateDivider)).map((d) => d.date);
      expect(
        days.any((d) => d.difference(daysAgo(150)).inDays.abs() <= 4),
        isTrue,
        reason: "$days",
      );
    });
  });
}

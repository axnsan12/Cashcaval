import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/bankRowPicker.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/externalTransactionChip.dart';
import 'package:budget/widgets/navigationFramework.dart' show snackbarKey;
import 'package:budget/widgets/linkPickerSheet.dart' show openLinkPicker;
import 'package:budget/widgets/textInput.dart' show TextInput;
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionLinksSection.dart';
import 'package:budget/widgets/transactionPicker.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart' show dismissSnackbars;

// The sheets that pick what a transaction is linked to: "Link Bank Transactions" from the chip on a transaction (EA-30), and
// "Link to Existing" from bank rows (EA-25, EA-53). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(setUpStatementTests);

  Finder key(String name) => find.byKey(ValueKey(name));
  Finder field(String name) => find.descendant(of: key(name), matching: find.byType(TextField));

  Future<void> tapOn(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    await settleLong(tester);
  }

  Future<Map<String, String>> pksOf(WidgetTester tester, MatchingFixture f) => dbWork(tester, () async => {
        for (ExternalTransaction x in await f.db.select(f.db.externalTransactions).get())
          x.counterparty!: x.externalTransactionPk,
      });

  for (double scale in [1.0, 1.5]) {
    testWidgets('a long press on the chip links more bank rows, and unlinks one, at text scale $scale',
        (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () async {
        await f.notify([
          MatchingFixture.row(daysAgo(4), -20.00, "ZIPRIDE"),
          MatchingFixture.row(daysAgo(3), -3.40, "ZIPRIDE TIP"),
          MatchingFixture.row(daysAgo(50), -3.40, "OLD PARKING"),
        ]);
        await f.cashcaval("zip", "Zipride", -23.40, daysAgo(4));
        await linkExternal(f.db, (await f.external("ZIPRIDE")).externalTransactionPk,
            const CashcavalEntryRef(transactionPk: "zip"));
      });
      Map<String, String> pks = await pksOf(tester, f);
      String ride = pks["ZIPRIDE"]!, tip = pks["ZIPRIDE TIP"]!, parking = pks["OLD PARKING"]!;
      Future<Set<String>> linked() => dbWork(tester, () async => {
            for (ExternalRowOfEntry r
                in await externalRowsOfEntry(f.db, const CashcavalEntryRef(transactionPk: "zip")))
              r.transaction.externalTransactionPk,
          });
      bool checked(String pk) => find
          .descendant(of: key("external-pick-row-" + pk), matching: find.byIcon(Icons.check_box_rounded))
          .evaluate()
          .isNotEmpty;
      await pumpAndPush(
        tester,
        Scaffold(
          body: ListView(children: const [
            ExternalTransactionChip(entry: CashcavalEntryRef(transactionPk: "zip")),
          ]),
        ),
        size: const Size(360, 900),
        textScale: scale,
      );
      Future<void> open() async {
        await tester.tap(key("external-transaction-chip"));
        await settleLong(tester);
      }

      await open();
      expect([checked(ride), checked(tip)], [true, false]);
      expect(key("external-pick-row-" + parking), findsNothing);
      // Nothing to save until something changes.
      Button save() => tester.widget<Button>(key("external-pick-link"));
      expect([save().label, save().disabled], ["Save Changes", true]);

      // The search also finds rows that are too far from the day to be in the list.
      await tester.enterText(field("external-pick-search"), "parking");
      await settleLong(tester);
      expect(key("external-pick-row-" + parking), findsOneWidget);
      expect(key("external-pick-row-" + ride), findsNothing);
      await tester.enterText(field("external-pick-search"), "");
      await settleLong(tester);

      await tapOn(tester, key("external-pick-row-" + tip));
      expect(save().disabled, false);
      expect(tester.takeException(), isNull);
      await tapOn(tester, key("external-pick-link"));
      expect(await linked(), {ride, tip});
      await dismissSnackbars(tester);

      // Now both are checked, and unchecking one unlinks it.
      await open();
      expect([checked(ride), checked(tip)], [true, true]);
      await tapOn(tester, key("external-pick-row-" + ride));
      await tapOn(tester, key("external-pick-link"));
      expect(await linked(), {tip});
      expect(find.text("Unlinked"), findsOneWidget);
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });
  }

  testWidgets('the order of Link Bank Transactions stays for the next time', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([
        MatchingFixture.row(daysAgo(9), -23.40, "ZIPRIDE"),
        MatchingFixture.row(daysAgo(2), -80.00, "GROCER"),
      ]);
      await f.cashcaval("lunch", "Lunch", -23.40, daysAgo(4));
    });
    Map<String, String> pks = await pksOf(tester, f);
    double top(String name) => tester.getTopLeft(key("external-pick-row-" + pks[name]!)).dy;
    Future<void> open() async {
      ResolvedEntry entry = (await dbWork(
          tester, () => resolveEntry(f.db, const CashcavalEntryRef(transactionPk: "lunch"))))!;
      await pumpAndRun(
        tester,
        (context) => pickBankRowsFor(context, const CashcavalEntryRef(transactionPk: "lunch"), f.account, entry),
        size: const Size(360, 900),
      );
      await settleLong(tester);
    }

    await open();
    expect(top("ZIPRIDE"), lessThan(top("GROCER")));
    await tapOn(tester, find.text("Amount"));
    expect(find.text("Amount ↓"), findsOneWidget);
    expect(top("GROCER"), lessThan(top("ZIPRIDE")));
    expect(appStateSettings[PickerSort.bankRowsKey], "amount:desc");
    await tester.pumpWidget(Container());

    await open();
    expect(find.text("Amount ↓"), findsOneWidget);
    expect(top("GROCER"), lessThan(top("ZIPRIDE")));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a bank row that another transaction has moves over, and Undo puts it back', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(3), -23.40, "ZIPRIDE")]);
      await f.cashcaval("wrong", "Lunch", -20.00, daysAgo(3));
      await f.cashcaval("right", "Taxi home", -23.40, daysAgo(9));
      await linkExternal(f.db, (await f.external("ZIPRIDE")).externalTransactionPk,
          const CashcavalEntryRef(transactionPk: "wrong"));
    });
    String row = (await pksOf(tester, f))["ZIPRIDE"]!;
    Future<String?> entry() async => (await dbWork(tester, () => f.decisionOf("ZIPRIDE")))?.entryRef?.transactionPk;
    await pumpAndPush(
      tester,
      Scaffold(
        body: ListView(children: const [
          ExternalTransactionChip(entry: CashcavalEntryRef(transactionPk: "right")),
        ]),
      ),
      size: const Size(360, 900),
    );
    await tapOn(tester, key("external-transaction-ghost-chip"));
    Finder choice = key("external-pick-row-" + row);
    expect(find.descendant(of: choice, matching: find.text("⚠ Conflict")), findsOneWidget);
    expect(find.descendant(of: choice, matching: find.textContaining("Linked to Lunch")), findsOneWidget);
    await tapOn(tester, choice);
    await tapOn(tester, key("external-pick-link"));
    expect(await entry(), "right");
    snackbarKey.currentState!.currentQueue.single.onTap!();
    await settleLong(tester);
    expect(await entry(), "wrong");
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('Link to Existing searches every day, and Show Older widens the list', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(3), -23.40, "ZIPRIDE")]);
      await f.cashcaval("same", "Taxi", -23.40, daysAgo(20));
      await f.cashcaval("lunch", "Lunch", -20.00, daysAgo(3), note: "with Mira");
      await f.cashcaval("old", "Train ticket", -99.00, daysAgo(200));
      await saveComposite(
        f.db,
        CompositeDraft(name: "Mall", walletPk: "card", date: daysAgo(90), items: [
          CompositeItemDraft(name: "Jacket", amount: -60, kind: CompositeItemKind.expense, categoryPk: "food"),
          CompositeItemDraft(name: "Socks", amount: -5, kind: CompositeItemKind.expense, categoryPk: "food"),
        ]),
      );
    });
    ExternalTransaction x = await dbWork(tester, () => f.external("ZIPRIDE"));
    ReviewEntryFinder entries = ReviewEntryFinder();
    bool? done;
    await pumpAndRun(
      tester,
      (context) async => done = await reviewLinkToExisting(context, x, f.account),
      size: const Size(360, 900),
      textScale: 1.3,
    );
    await settleLong(tester);
    expect(entries.names(tester), ["t:same", "t:lunch"]);
    expect([for (Element e in find.byType(PickerSectionTitle).evaluate()) (e.widget as PickerSectionTitle).text],
        ["Best match", "Other transactions"]);

    Future<List<String>> search(String text) async {
      await tester.enterText(field("review-link-search"), text);
      await settleLong(tester);
      return entries.names(tester);
    }

    // By title, note, item of a receipt and amount.
    expect(await search("train"), ["t:old"]);
    expect(await search("mira"), ["t:lunch"]);
    expect(await search("socks"), [startsWith("c:")]);
    expect(await search("65"), [startsWith("c:")]);
    expect(await search("nothing like it"), isEmpty);
    expect(find.text("No transactions match"), findsOneWidget);
    expect(await search(""), ["t:same", "t:lunch"]);

    await tapOn(tester, key("link-show-older"));
    expect(entries.names(tester), ["t:same", "t:lunch", startsWith("c:"), "t:old"]);
    // Show Older is a small button at the end of the list.
    expect(tester.getTopLeft(key("link-show-older")).dy,
        greaterThan(tester.getBottomLeft(key("review-entry-t:old")).dy));

    // A tap on the receipt chooses it and shows its items under it. The next one folds them and leaves it chosen.
    String mall = entries.names(tester)[2];
    Finder items = find.byWidgetPredicate((w) =>
        w is ReviewEntryRow && w.key is ValueKey<String> && (w.key as ValueKey<String>).value.startsWith("review-item-"));
    expect(items, findsNothing);
    bool chosen(String entry) => tester
        .widget<PickerControl>(find.descendant(
            of: key("review-entry-" + entry), matching: find.byWidgetPredicate((w) => w is PickerControl)))
        .checked;
    Button link() => tester.widget<Button>(key("review-link-confirm"));
    expect([chosen(mall), link().disabled], [false, true]);
    await tapOn(tester, key("review-expand-" + mall));
    expect([chosen(mall), link().disabled], [true, false]);
    expect(items, findsNWidgets(2));
    expect(find.descendant(of: items, matching: find.byWidgetPredicate((w) => w is PickerControl)), findsNothing);
    await tapOn(tester, key("review-entry-" + mall));
    expect(items, findsNothing);
    expect(chosen(mall), true);

    // A tap on an item chooses the receipt too.
    await tapOn(tester, key("review-entry-t:lunch"));
    expect([chosen(mall), chosen("t:lunch")], [false, true]);
    await tapOn(tester, key("review-entry-" + mall));
    await tapOn(tester, key("review-entry-t:lunch"));
    await tapOn(tester, items.first);
    expect([chosen(mall), chosen("t:lunch"), link().disabled], [true, false, false]);

    // Another choice takes its place and stays in sight during a search. Nothing is stored before Link.
    await tapOn(tester, key("review-entry-t:old"));
    expect([chosen(mall), chosen("t:old")], [false, true]);
    expect(await search("lunch"), ["t:old", "t:lunch"]);
    expect(done, isNull);
    expect(tester.takeException(), isNull);
    await tapOn(tester, key("review-link-confirm"));
    expect(done, true);
    expect((await dbWork(tester, () => f.decisionOf("ZIPRIDE")))?.entryRef?.transactionPk, "old");
    await dismissSnackbars(tester);
  });

  testWidgets('Link to Existing sorts by the field the user picks, and keeps it', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(3), -23.40, "ZIPRIDE")]);
      await f.cashcaval("same", "Taxi", -23.40, daysAgo(20));
      await f.cashcaval("lunch", "Lunch", -20.00, daysAgo(3));
      await f.cashcaval("salary", "Salary", 900.00, daysAgo(10));
    });
    ExternalTransaction x = await dbWork(tester, () => f.external("ZIPRIDE"));
    ReviewEntryFinder entries = ReviewEntryFinder();
    Future<void> open() async {
      await pumpAndRun(tester, (context) => reviewLinkToExisting(context, x, f.account),
          size: const Size(360, 900));
      await settleLong(tester);
    }

    await open();
    expect(entries.names(tester), ["t:same", "t:lunch", "t:salary"]);
    await tapOn(tester, find.text("Date"));
    expect(entries.names(tester), ["t:lunch", "t:salary", "t:same"]);
    // The list has one order now, so nothing stands apart, and the same amount still says so.
    expect(find.text("Other transactions"), findsNothing);
    expect(find.text("same amount"), findsOneWidget);
    await tapOn(tester, find.text("Date ↓"));
    expect(entries.names(tester), ["t:same", "t:salary", "t:lunch"]);
    await tapOn(tester, find.text("Amount"));
    expect(entries.names(tester), ["t:salary", "t:same", "t:lunch"]);
    await tester.pumpWidget(Container());

    await open();
    expect(find.text("Amount ↓"), findsOneWidget);
    expect(entries.names(tester), ["t:salary", "t:same", "t:lunch"]);
    // "Link Bank Transactions" has an order of its own.
    expect(PickerSort.of(PickerSort.bankRowsKey).field, PickerSortField.bestMatch);
    expect(tester.takeException(), isNull);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('the chips start at the edge of the search field, a little below it, at text scale $scale',
        (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      late ResolvedEntry entry;
      late Transaction refund;
      await dbWork(tester, () async {
        await f.notify([MatchingFixture.row(daysAgo(3), -23.40, "ZIPRIDE")]);
        await f.cashcaval("lunch", "Lunch", -20.00, daysAgo(3));
        await f.cashcaval("back", "Lunch", 20.00, daysAgo(1));
        entry = (await resolveEntry(f.db, const CashcavalEntryRef(transactionPk: "lunch")))!;
        refund = (await f.db.tryGetTransactionFromPk("back"))!;
      });
      ExternalTransaction x = await dbWork(tester, () => f.external("ZIPRIDE"));
      for ((String, String, Future<void> Function(BuildContext context)) sheet in [
        (
          "external-pick-search",
          "Best match",
          (context) =>
              pickBankRowsFor(context, const CashcavalEntryRef(transactionPk: "lunch"), f.account, entry)
        ),
        ("review-link-search", "Best match", (context) => reviewLinkToExisting(context, x, f.account)),
        ("link-search", "Best match", (context) => openLinkPicker(context, row: refund)),
      ]) {
        await pumpAndRun(tester, sheet.$3, size: const Size(360, 900), textScale: scale);
        await settleLong(tester);
        // The box that a text field draws, and the one of a chip.
        Rect box = tester.getRect(find.descendant(of: key(sheet.$1), matching: find.byType(TextInput)).first);
        Rect chipOf(String label) => tester.getRect(find.ancestor(
            of: find.text(label), matching: find.byWidgetPredicate((w) => w is RawChip)).first);
        Rect chip = chipOf(sheet.$2);
        expect(chip.left, closeTo(box.left, 0.5), reason: sheet.$1);
        expect(chip.top - box.bottom, inInclusiveRange(10, 20), reason: sheet.$1);
        // The kinds of links stand above the search field, at the same edge.
        if (sheet.$1 == "link-search") {
          expect(chipOf("Refund").left, closeTo(box.left, 0.5));
          expect(chipOf("Refund").bottom, lessThan(box.top));
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(Container());
      }
    });
  }

  testWidgets('a long list builds its rows as they come near, with Link in sight, and ends with Show Older',
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(3), -23.40, "ZIPRIDE")]);
      for (int i = 0; i < 140; i++) {
        await f.cashcaval("t$i", "Lunch $i", -30.0 - i, daysAgo(3 + i % 20));
      }
    });
    ExternalTransaction x = await dbWork(tester, () => f.external("ZIPRIDE"));
    await pumpAndRun(tester, (context) => reviewLinkToExisting(context, x, f.account), size: const Size(360, 800));
    await settleLong(tester);
    int built() => find.byType(ReviewEntryRow, skipOffstage: false).evaluate().length;
    expect(built(), lessThan(70));
    expect(key("link-show-older"), findsNothing);
    // Link stands below the list all the time.
    Rect link = tester.getRect(key("review-link-confirm"));
    expect(link.bottom, lessThanOrEqualTo(800));
    expect(key("review-link-confirm").hitTestable(), findsOneWidget);
    // A choice builds the rows that it touches, and leaves the others.
    Map<Key?, ReviewEntryRow> before = {
      for (ReviewEntryRow row in tester.widgetList<ReviewEntryRow>(find.byType(ReviewEntryRow))) row.key: row,
    };
    await tapOn(tester, find.byType(ReviewEntryRow).at(1));
    await tapOn(tester, find.byType(ReviewEntryRow).at(2));
    expect(before.length, greaterThan(10));
    expect([
      for (ReviewEntryRow row in tester.widgetList<ReviewEntryRow>(find.byType(ReviewEntryRow)))
        if (before[row.key] != null && !identical(before[row.key], row)) row.key,
    ], hasLength(2));
    // The rows go on under a finger that scrolls, down to the last one.
    for (int i = 0; i < 30 && key("link-show-older").evaluate().isEmpty; i++) {
      await tester.dragFrom(const Offset(180, 650), const Offset(0, -600));
      await settleLong(tester, rounds: 3);
    }
    expect(built(), 140);
    expect(find.text("Lunch 139"), findsOneWidget);
    expect(key("link-show-older"), findsOneWidget);
    // Show Older scrolls with the rows, up to the end of the list.
    for (int i = 0; i < 4; i++) {
      await tester.dragFrom(const Offset(180, 650), const Offset(0, -600));
      await settleLong(tester, rounds: 3);
    }
    expect(tester.getRect(key("review-link-confirm")), link);
    expect(tester.getRect(key("link-show-older")).bottom, lessThanOrEqualTo(link.top));
    expect(key("link-show-older").hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('a short list that grows keeps Link in sight, at text scale $scale', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () async {
        await f.notify([MatchingFixture.row(daysAgo(3), -23.40, "ZIPRIDE")]);
        await saveComposite(
          f.db,
          CompositeDraft(name: "Mall", walletPk: f.account.walletFk, date: daysAgo(4), items: [
            for (int i = 0; i < 14; i++)
              CompositeItemDraft(
                  name: "Item $i", amount: -5.0 - i, kind: CompositeItemKind.expense, categoryPk: "food"),
          ]),
        );
      });
      ExternalTransaction x = await dbWork(tester, () => f.external("ZIPRIDE"));
      await pumpAndRun(tester, (context) => reviewLinkToExisting(context, x, f.account),
          size: const Size(360, 800), textScale: scale);
      await settleLong(tester);
      await tapOn(tester, find.text("Mall"));
      Finder items = find.byType(ReviewEntryRow, skipOffstage: false);
      expect(items, findsNWidgets(15));
      Rect link = tester.getRect(key("review-link-confirm"));
      expect(link.bottom, lessThanOrEqualTo(800));
      for (int i = 0; i < 6; i++) {
        await tester.dragFrom(const Offset(180, 500), const Offset(0, -400));
        await settleLong(tester, rounds: 3);
      }
      expect(tester.getRect(key("review-link-confirm")).bottom, lessThanOrEqualTo(800));
      // The end of the list is in reach above the button.
      expect(tester.getRect(key("link-show-older")).bottom,
          lessThanOrEqualTo(tester.getRect(key("review-link-confirm")).top));
      expect(key("link-show-older").hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the selected rows of the account\'s list link to one transaction', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.notify([
        MatchingFixture.row(daysAgo(3), -20.00, "ZIPRIDE"),
        MatchingFixture.row(daysAgo(3), -3.40, "TIP JAR"),
      ]);
      await f.cashcaval("zip", "Taxi", -23.40, daysAgo(3));
    });
    await pumpAndPush(tester, ExternalTransactionsPage(account: f.account));
    await tester.longPress(find.text("ZIPRIDE").first);
    await settleLong(tester);
    await tapOn(tester, find.text("TIP JAR").first);
    // Delete stands on the bar, and the others are in the menu.
    Finder bar = key("review-selection-bar");
    expect(find.descendant(of: bar, matching: find.byTooltip("Delete")), findsOneWidget);
    await tester.tap(find.descendant(of: bar, matching: find.byIcon(Icons.more_vert_rounded)));
    await settleLong(tester);
    expect(find.text("Ignore"), findsOneWidget);
    await tester.tap(find.text("Link to Existing").last);
    await settleLong(tester);
    await tapOn(tester, key("review-entry-t:zip"));
    await tapOn(tester, key("review-link-confirm"));
    for (String name in ["ZIPRIDE", "TIP JAR"]) {
      ExternalMatchDecision? d = await dbWork(tester, () => f.decisionOf(name));
      expect([d?.kind, d?.entryRef?.transactionPk], [ExternalDecisionKind.confirmed, "zip"]);
    }
    expect(find.text("2 selected"), findsNothing);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('"Linked To" lines up with the bank row\'s chip at text scale $scale', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      late Transaction purchase;
      await dbWork(tester, () async {
        await f.notify([MatchingFixture.row(daysAgo(2), 23.40, "ZIPRIDE")]);
        await f.cashcaval("back", "Zipride", 23.40, daysAgo(2));
        await f.cashcaval("ride", "Zipride", -40.00, daysAgo(5));
        await f.run();
        purchase = (await f.db.tryGetTransactionFromPk("ride"))!;
      });
      for (Transaction? target in [purchase, null]) {
        await pumpAndPush(
          tester,
          Scaffold(
            body: ListView(children: [
              LinkedToRow(target: target, type: TransactionLinkType.refund, onPick: () {}),
              const ExternalTransactionChip(entry: CashcavalEntryRef(transactionPk: "back")),
            ]),
          ),
          size: const Size(360, 900),
          textScale: scale,
        );
        Finder to = key("linked-to-row"), chip = key("external-transaction-chip");
        Rect edge(Finder of, Type type, {bool last = false}) {
          Finder all = find.descendant(of: of, matching: find.byType(type));
          return tester.getRect(last ? all.last : all.first);
        }

        expect(tester.getRect(to).left, tester.getRect(chip).left);
        expect(tester.getRect(to).right, tester.getRect(chip).right);
        for (Type type in [Icon, TextFont]) {
          expect(edge(to, type).left, closeTo(edge(chip, type).left, 0.01), reason: "$type");
        }
        expect(edge(to, Icon, last: true).right, closeTo(edge(chip, Icon, last: true).right, 0.01));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(Container());
      }
    });
  }
}

// Reads which transactions "Link to Existing" lists, from the top.
class ReviewEntryFinder {
  List<String> names(WidgetTester tester) => [
        for (Element e in find.byType(ReviewEntryRow).evaluate())
          if ((e.widget.key as ValueKey<String>).value case String name when name.startsWith("review-entry-"))
            name.replaceFirst("review-entry-", ""),
      ];
}

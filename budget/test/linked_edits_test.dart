import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/openTransaction.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/button.dart' show Button;
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/linkPickerSheet.dart' show LinkPickerSheet;
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/tappable.dart' show Tappable;
import 'package:budget/widgets/textWidgets.dart' show TextFont;
import 'package:budget/widgets/transactionItems/itemRows.dart' show TransactionItemRow;
import 'package:budget/widgets/transactionItems/itemsBox.dart' show TransactionItemsBox;
import 'package:budget/widgets/transactionItems/pageItems.dart';
import 'package:budget/widgets/transactionLinksSection.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart' hide Table;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/linked_edits_harness.dart';
import 'helpers/scheduled_rows.dart';
import 'helpers/widget_harness.dart';

// Fees and refunds that are added, changed and removed on the page of their main transaction wait for its save
// (docs/features/repeating-receipts-and-fees.md §4.10). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpLinkedEdits();

  for (bool save in [true, false]) {
    testWidgets('a fee and a refund of a new transaction are ${save ? "saved with it" : "gone when it is discarded"}',
        (tester) async {
      FinanceDatabase db = await openPage(tester, openNew);
      await tap(tester, find.text("More Options"));
      await tap(tester, key("linked-add-fee"));
      expect(find.textContaining("Fee · Console"), findsOneWidget);
      await enterAmount(tester, button("Enter Amount"), "2");
      await tap(tester, button("Done"));
      expect(find.text("Paid 480 RON · fees 2 RON · net 482 RON"), findsOneWidget);

      // What is open counts the refunds that wait too.
      // The fee has no title, so its row names its category.
      Finder feeRow = find.descendant(of: find.byType(LinkedCard), matching: find.text("Bank fees"));
      expect(feeRow, findsOneWidget);
      for ((String, String) refund in [("480", "60"), ("420", "20")]) {
        await tap(tester, key("linked-add-refund"));
        await enterAmount(tester, find.text("${refund.$1} RON").last, refund.$2);
        await tap(tester, button("Done"));
      }
      expect(find.text("Paid 480 RON · fees 2 RON · back 80 RON · net 402 RON"), findsOneWidget);
      expect(await rows(tester, db), isEmpty, reason: "nothing is saved yet");
      if (!save) {
        await discard(tester);
        expect(find.byType(AddTransactionPage), findsNothing);
        expect(await rows(tester, db), isEmpty);
        return;
      }
      await tap(tester, button("Add Transaction"));
      List<Transaction> saved = await rows(tester, db);
      String main = saved.first.transactionPk;
      expect([for (Transaction t in saved) (t.amount, t.name, t.categoryFk, t.linkedTransactionFk, t.linkType)], [
        (-480, "Console", "games", null, null),
        (-2, "", "fees", main, TransactionLinkType.fee),
        (20, "Console", "games", main, TransactionLinkType.refund),
        (60, "Console", "games", main, TransactionLinkType.refund),
      ]);
      expect(await dbRun(tester, () => repairLinks(db)), isFalse);
      await dismissSnackbars(tester);
    });
  }

  testWidgets('what waits follows the transaction, and can be opened and removed again', (tester) async {
    FinanceDatabase db = await openPage(tester, openNew);
    await tap(tester, find.text("More Options"));
    await tap(tester, key("linked-add-fee"));
    await enterAmount(tester, button("Enter Amount"), "2");
    await tap(tester, button("Done"));
    await tap(tester, key("linked-add-refund"));
    await tap(tester, button("Done"));
    // The purchase becomes a bill that repeats.
    await tap(tester, find.text("Subscription"));
    await tap(tester, find.descendant(of: find.byType(LinkedCard), matching: find.textContaining("Fee · ")));
    expect(find.text("Subscription").hitTestable(), findsOneWidget);
    expect(find.text("Repeat every").hitTestable(), findsOneWidget, reason: "the fee repeats too");
    // The digit goes behind the 2.
    await enterAmount(tester, find.text("2 RON").last, "3");
    await tap(tester, button("Done"));
    expect(find.textContaining("fees 23 RON"), findsOneWidget);

    await tap(tester, find.descendant(of: find.byType(LinkedCard), matching: find.textContaining("Refund · ")));
    await tap(tester, find.byTooltip("Delete transaction"));
    expect(find.text("Paid 480 RON · fees 23 RON · net 503 RON"), findsOneWidget);
    await tap(tester, button("Add Transaction"));
    List<Transaction> saved = await rows(tester, db);
    expect([for (Transaction t in saved) (t.amount, t.type, t.paid)],
        [(-480, TransactionSpecialType.subscription, false), (-23, TransactionSpecialType.subscription, false)]);
    await dismissSnackbars(tester);
  });

  for (bool inSheet in [false, true]) {
    testWidgets('a new fee that is opened from the card and deleted again leaves nothing, '
        '${inSheet ? "in the sheet of an item" : "on the page"}', (tester) async {
      late String bill;
      FinanceDatabase db = await openPage(tester, (context, db) => openCompositeEditor(context, bill),
          seed: (db) async => bill = (await saveComposite(db, unsavedBill()))!);
      List<Transaction> before = await rows(tester, db);
      Finder add;
      if (inSheet) {
        await tap(tester, find.text("TV"));
        add = key("item-add-fee");
      } else {
        await tap(tester, find.text("More Options"));
        add = key("linked-add-fee");
      }
      await tap(tester, add);
      await enterAmount(tester, button("Enter Amount"), "2");
      await tap(tester, button("Done"));
      await tap(tester, find.descendant(of: find.byType(LinkedCard), matching: find.textContaining("Fee · ")));
      // Nothing is stored yet, so there is nothing to ask.
      await tap(tester, find.byTooltip("Delete transaction"));
      expect(find.byType(LinkedCard), findsNothing);
      expect(add, findsOneWidget, reason: "the buttons are back");
      if (inSheet) {
        await tester.binding.handlePopRoute();
        await settle(tester);
        expect(find.byType(CompositeItemSheet), findsNothing, reason: "the sheet has no change to discard");
      }
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(AddTransactionPage), findsNothing, reason: "the page has no change to discard");
      expect(await rows(tester, db), before);
    });
  }

  for (String action in ["change", "deletion", "unlinking"]) {
    testWidgets('the $action of a saved fee is saved on its own page, whatever becomes of its main transaction',
        (tester) async {
      FinanceDatabase db = await openPage(
        tester,
        (context, db) => openRow(context, db, "game"),
        seed: (db) async {
          await addRow(db, "game", -480, repeats: false);
          await addRow(db, "fee", -2, category: "fees", to: "game", repeats: false);
        },
      );
      // A refund that waits stays with the page of the main transaction.
      await tap(tester, key("linked-add-refund"));
      await tap(tester, button("Done"));
      await tap(tester, key("refund-row-fee"));
      switch (action) {
        case "change":
          await enterAmount(tester, find.text("2 RON").last, "3");
          await tap(tester, button("Save Changes"));
        case "deletion":
          await tap(tester, find.byTooltip("Delete transaction"));
          await tap(tester, find.text("Delete"));
        case "unlinking":
          await tap(tester, key("linked-to-row"));
          await tap(tester, key("link-remove"));
          await tap(tester, button("Save Changes"));
      }
      expect(find.byType(AddTransactionPage), findsOneWidget);
      expect(
          find.text(action == "change"
              ? "Paid 480 RON · fees 23 RON · back 480 RON · net 23 RON"
              : "Paid 480 RON · back 480 RON · net 0 RON"),
          findsOneWidget);
      List<(String, double, String?)> saved = [
        ("game", -480, null),
        if (action == "change") ("fee", -23, "game"),
        if (action == "unlinking") ("fee", -2, null),
      ];
      Future<List<(String, double, String?)>> stored() async =>
          [for (Transaction t in await rows(tester, db)) (t.name, t.amount, t.linkedTransactionFk)];
      expect(await stored(), saved);
      await discard(tester);
      expect(await stored(), saved);
      await dismissSnackbars(tester);
    });
  }

  testWidgets('a saved fee changes in the sheet of an item too', (tester) async {
    late String bill;
    FinanceDatabase db = await openPage(tester, (context, db) => openCompositeEditor(context, bill), seed: (db) async {
      bill = (await saveComposite(db, unsavedBill()))!;
      await addRow(db, "fee", -2, category: "fees", to: (await itemsOf(db, bill)).last.transactionPk, repeats: false);
    });
    await tap(tester, find.text("TV").first);
    Finder inSheet(Finder finder) => find.descendant(of: find.byType(CompositeItemSheet), matching: finder);
    await tap(tester, inSheet(key("refund-row-fee")));
    await enterAmount(tester, find.text("2 RON").last, "3");
    await tap(tester, button("Save Changes"));
    expect(inSheet(find.text("Paid 20 RON · fees 23 RON · net 43 RON")), findsOneWidget);
    expect((await rows(tester, db)).singleWhere((t) => t.transactionPk == "fee").amount, -23);
    await dismissSnackbars(tester);
  });

  testWidgets('a new itemized transaction gets a fee for one item, from its sheet and from the picker',
      (tester) async {
    FinanceDatabase db = await openPage(
      tester,
      (context, db) => pushRoute(
          context,
          AddTransactionPage(
            startWithItems: StartWithItems(draft: unsavedBill()),
            routesToPopAfterDelete: RoutesToPopAfterDelete.None,
          )),
    );
    // From the sheet of TV.
    await tap(tester, find.text("TV"));
    expect(find.byType(CompositeItemSheet), findsOneWidget);
    await tap(tester, key("item-add-fee"));
    expect(find.textContaining("Fee · TV"), findsOneWidget);
    await enterAmount(tester, button("Enter Amount"), "1");
    await tap(tester, button("Done"));
    expect(find.text("Paid 20 RON · fees 1 RON · net 21 RON"), findsOneWidget);
    await tap(tester, find.descendant(of: find.byType(CompositeItemSheet), matching: find.text("Done")));
    expect(find.textContaining("Fee · TV"), findsOneWidget);
    expect(find.text("Paid 65 RON · fees 1 RON · net 66 RON"), findsOneWidget);

    // From the page, for the whole bill at first.
    await tap(tester, key("linked-add-refund"));
    await tap(tester, key("linked-to-row"));
    expect(find.text("Phone bill"), findsWidgets);
    expect(key("link-search"), findsNothing);
    expect(key("link-remove"), findsNothing);
    expect(find.text("old"), findsNothing);
    await tap(tester, find.descendant(of: find.byType(LinkPickerSheet), matching: find.text("Plan")));
    await tap(tester, key("link-confirm"));
    expect(find.textContaining("Refund · Plan"), findsOneWidget);
    await enterAmount(tester, find.text("65 RON").last, "5");
    await tap(tester, button("Done"));
    expect(find.textContaining("Refund · Plan"), findsOneWidget);
    expect(find.descendant(of: find.byType(LinkedCard), matching: find.text("Phone bill")), findsOneWidget,
        reason: "the refund took the title of the bill");

    await tap(tester, button("Add Transaction"));
    List<Transaction> saved = await rows(tester, db);
    Transaction named(String name) => saved.singleWhere((t) => t.name == name && t.compositeFk != null);
    expect({for (Transaction t in saved) if (isLinked(t)) (t.amount, t.linkedTransactionFk, t.linkType)}, {
      (-1, named("TV").transactionPk, TransactionLinkType.fee),
      (5, named("Plan").transactionPk, TransactionLinkType.refund),
    });
    await dismissSnackbars(tester);
  });

  testWidgets('a fee of an item that the user takes out goes to the whole transaction', (tester) async {
    late String bill;
    FinanceDatabase db = await openPage(
      tester,
      (context, db) => openCompositeEditor(context, bill),
      seed: (db) async => bill = (await saveComposite(
          db,
          unsavedBill()..items.add(billItem("Phone", -10, "phone"))))!,
    );
    await tap(tester, find.text("TV"));
    await tap(tester, key("item-add-fee"));
    await enterAmount(tester, button("Enter Amount"), "1");
    await tap(tester, button("Done"));
    await tap(tester, find.descendant(of: find.byType(CompositeItemSheet), matching: find.text("Done")));
    await tap(tester, find.text("TV"));
    await tap(tester, find.text("Delete Item"));
    await tap(tester, button("Save Changes"));
    Transaction fee = (await rows(tester, db)).singleWhere(isLinked);
    expect((fee.amount, mainKeyOf(fee)), (-1, wholeCompositeKey(bill)));
    await dismissSnackbars(tester);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('a side of a transfer gets a fee and money back on either side, at text scale $scale', (tester) async {
      FinanceDatabase db = await openPage(
        tester,
        scale: scale,
        (context, db) => openRow(context, db, "out"),
        seed: (db) => addTransfer(db, repeats: false),
      );
      await tap(tester, find.text("More Options"));
      // The buttons are as wide as each other, side by side. Larger text doesn't fit there, so they stand below each other.
      Rect fee = tester.getRect(key("linked-add-fee")), refund = tester.getRect(key("linked-add-refund"));
      expect((fee.height, fee.width), (refund.height, refund.width));
      expect((fee.left, refund.right), (22, 360 - 22));
      expect(refund.top, scale == 1 ? fee.top : fee.bottom + 8);
      expect(tester.takeException(), isNull);
      for ((String, String) add in [("linked-add-fee", "2"), ("linked-add-refund", "3")]) {
        await tap(tester, key(add.$1));
        // Both start in the category of the last one, on the side's day and without an amount.
        await enterAmount(tester, button("Enter Amount"), add.$2);
        expect(find.text("Bank fees"), findsWidgets);
        await tap(tester, button("Done"));
      }
      expect(find.text("Sent 1,000 RON · fees 2 RON · back 3 RON · net 999 RON"), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tap(tester, button("Save Changes"));
      expect(find.text("Update Both Balance Transfers?"), findsNothing);
      expect([for (Transaction t in await dbRun(tester, () => linkedRowsOf(db, "out"))) (t.amount, t.categoryFk, t.dateCreated.day)]
          .toSet(), {(-2, "fees", 28), (3, "fees", 28)});

      // The other side lists them one by one, and gets its own.
      openRow(tester.element(find.byType(Scaffold).first), db, "in");
      await settle(tester);
      Finder other = key("other-side-card");
      for (String text in ["Fee · Jan 28, 2027", "Refund · Jan 28, 2027", "Sent 1,000 RON · fees 2 RON · back 3 RON · net 999 RON"]) {
        expect(find.descendant(of: other, matching: find.text(text)), findsOneWidget);
      }
      await tap(tester, find.text("More Options"));
      await tap(tester, key("linked-add-refund"));
      await enterAmount(tester, button("Enter Amount"), "4");
      await tap(tester, button("Done"));
      expect(find.text("Received 1,000 RON · back 4 RON · net 1,004 RON"), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tap(tester, button("Save Changes"));
      Transaction back = (await dbRun(tester, () => linkedRowsOf(db, "in"))).single;
      expect((back.amount, back.income, back.walletFk), (4, true, "cash"));
      await dismissSnackbars(tester);
    });
  }

  for (String language in ["en", "ro"]) {
    for (double scale in [1.0, 1.3, 1.5]) {
      testWidgets('Add Fee and Add Refund stand on one line in the middle of their buttons, in $language at text scale $scale',
          (tester) async {
        phoneScreen(tester, width: 360);
        await openTestDatabase(tester);
        await pumpExternalApp(
          tester,
          Scaffold(body: CardOfLinks(title: "", below: AddLinkedButtons(onAdd: (_) {}))),
          textScale: scale,
          locale: Locale(language),
        );
        await settle(tester);
        for (Element button in find.descendant(of: find.byType(AddLinkedButtons), matching: find.byType(Button)).evaluate()) {
          Finder inButton(bool Function(Widget) test) =>
              find.descendant(of: find.byWidget(button.widget), matching: find.byWidgetPredicate(test));
          Rect outer = tester.getRect(find.byWidget(button.widget));
          Rect icon = tester.getRect(inButton((w) => w is Icon));
          Finder text = inButton((w) => w is Text);
          Rect label = tester.getRect(text);
          RenderParagraph drawn =
              tester.renderObject(find.descendant(of: text, matching: find.byType(RichText)));
          expect(drawn.size.width, closeTo(drawn.getMaxIntrinsicWidth(double.infinity), 1));
          expect((icon.left + label.right) / 2, closeTo(outer.center.dx, 1));
          expect(icon.center.dy, closeTo(outer.center.dy, 1));
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (double scale in [1.0, 1.5]) {
    testWidgets('the cards add up under the title, and their rows are as wide as the card, at text scale $scale',
        (tester) async {
      await openPage(tester, scale: scale, (context, db) => openRow(context, db, "out"), seed: (db) async {
        await addTransfer(db, repeats: false);
        await addRow(db, "fee", -2, category: "fees", to: "out", repeats: false);
        await addRow(db, "cash fee", -5, category: "fees", to: "in", repeats: false);
      });
      for ((String, List<String>, String) card in [
        ("refunds-card", ["refund-row-fee"], "Sent 1,000 RON · fees 2 RON · net 1,002 RON"),
        ("other-side-card", ["other-side-row", "refund-row-cash fee"], "Received 1,000 RON · fees 5 RON · net 995 RON"),
      ]) {
        Finder inCard(Finder finder) => find.descendant(of: key(card.$1), matching: finder);
        Rect title = tester.getRect(inCard(find.byType(TextFont)).first), sums = tester.getRect(find.text(card.$3));
        expect((title.left, sums.left), (13 + 15, 13 + 15));
        expect(sums.top, greaterThanOrEqualTo(title.bottom - 1));
        double above = sums.bottom;
        for (String name in card.$2) {
          Rect row = tester.getRect(key(name));
          expect((row.left, row.right), (13, 360 - 13));
          expect(tester.getRect(find.descendant(of: key(name), matching: find.byType(Icon))).left, 13 + 15);
          expect(row.top, greaterThanOrEqualTo(above));
          above = row.bottom;
        }
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a refund of several items is one row of the card, and opens as one', (tester) async {
    late String bill;
    await openPage(tester, (context, db) => openCompositeEditor(context, bill), seed: (db) async {
      bill = (await saveComposite(db, unsavedBill()))!;
      List<Transaction> items = await itemsOf(db, bill);
      await saveComposite(db, (await refundItemsDraft(db, items, name: "Goodwill"))..date = DateTime(2027, 1, 28, 9));
    });
    Finder inCard(Finder finder) => find.descendant(of: find.byType(LinkedCard), matching: finder);
    expect(find.text("Paid 65 RON · back 65 RON · net 0 RON"), findsOneWidget);
    expect(inCard(find.text("Goodwill")), findsOneWidget);
    expect(inCard(find.text("Refund · Plan, TV · Jan 28, 2027")), findsOneWidget);
    expect(inCard(find.text("+65 RON")), findsOneWidget);
    // The card lines up with the box of the items.
    Rect item = tester.getRect(find.byType(TransactionItemRow).first);
    Rect refund = tester.getRect(find.ancestor(of: inCard(find.text("Goodwill")), matching: find.byType(Tappable)).first);
    expect((refund.left, refund.right), (item.left, item.right));
    expect(tester.getRect(find.text("Fees and Refunds")).left, tester.getRect(find.text("Items")).left);
    Color? background(Type box) => (tester
            .widget<Container>(find
                .descendant(
                    of: find.byType(box),
                    matching: find.byWidgetPredicate((w) => w is Container && w.decoration is BoxDecoration))
                .first)
            .decoration as BoxDecoration)
        .color;
    expect(background(CardOfLinks), background(TransactionItemsBox));
    Rect add = tester.getRect(key("add-item")), fee = tester.getRect(key("linked-add-fee"));
    expect((fee.left, fee.height), (add.left, add.height));

    // The sheet of an item has the part of it, and the title says already which item that is.
    await tap(tester, find.text("TV").first);
    Finder inSheet(Finder finder) => find.descendant(of: find.byType(CompositeItemSheet), matching: finder);
    expect(inSheet(find.text("Refund · Jan 28, 2027")), findsOneWidget);
    expect(inSheet(find.text("+20 RON")), findsOneWidget);
    await tap(tester, inSheet(find.text("Done")));

    await tap(tester, inCard(find.text("Goodwill")));
    expect(find.byType(AddTransactionPage, skipOffstage: false), findsNWidgets(2));
    expect(find.byType(CompositeItemSheet), findsNothing);
    await tap(tester, find.byTooltip("Delete transaction"));
    expect(find.text("Delete transaction with 2 items?"), findsOneWidget);
    await tap(tester, find.text("Delete"));
    expect(find.byType(LinkedCard), findsNothing, reason: "both items go together");
    await dismissSnackbars(tester);
  });

  testWidgets('the picker shows the net with the sign and the colour of the amount', (tester) async {
    await openPage(tester, (context, db) => openRow(context, db, "back"), seed: (db) async {
      await addTransfer(db, repeats: false, date: DateTime(2027, 1, 20, 9));
      await addRow(db, "fee", -2, category: "fees", to: "out", repeats: false);
      await addRow(db, "cash fee", -5, category: "fees", to: "in", repeats: false);
      await addRow(db, "game", -80, repeats: false);
      await addRow(db, "part", 80, to: "game", type: TransactionLinkType.refund, repeats: false);
      await addRow(db, "back", 60, repeats: false);
    });
    await tap(tester, find.text("More Options"));
    await tap(tester, key("linked-to-row"));
    BuildContext context = tester.element(find.byType(LinkPickerSheet));
    for ((String, Color) net in [
      ("net −1,002 RON", getColor(context, "expenseAmount")),
      ("net +995 RON", getColor(context, "incomeAmount")),
      ("80 RON back ·", getColor(context, "incomeAmount")),
      ("net 0 RON", externalSecondaryText(context)),
    ]) {
      expect(tester.widget<TextFont>(find.ancestor(of: find.text(net.$1), matching: find.byType(TextFont))).textColor,
          net.$2, reason: net.$1);
    }
  });

  group('Linked To', () {
    Future<FinanceDatabase> openFee(WidgetTester tester) => openPage(
          tester,
          (context, db) => openRow(context, db, "fee"),
          seed: (db) async {
            await addRow(db, "game", -480, repeats: false);
            await addRow(db, "fee", -2, category: "fees", to: "game", repeats: false);
          },
        );
    Finder pages = find.byType(AddTransactionPage, skipOffstage: false);

    testWidgets('opens the transaction with a tap, and the picker with a long press', (tester) async {
      await openFee(tester);
      await tester.longPress(key("linked-to-row"));
      await settle(tester);
      expect(key("link-search"), findsOneWidget);
      expect(key("link-remove"), findsOneWidget);
      Navigator.of(tester.element(key("link-search"))).pop();
      await settle(tester);

      await tap(tester, key("linked-to-row"));
      expect(pages, findsNWidgets(2));
      expect(find.text("Fees and Refunds"), findsOneWidget);
      // The way back to the fee is not another page of it.
      await tap(tester, key("refund-row-fee"));
      expect(pages, findsOneWidget);
      expect(key("linked-to-row"), findsOneWidget);
    });

    testWidgets('opens the page of the fee again after the transaction changed it', (tester) async {
      FinanceDatabase db = await openFee(tester);
      await tap(tester, key("linked-to-row"));
      await tap(tester, find.text("Upcoming"));
      await tap(tester, button("Save Changes"));
      await tap(tester, find.text("Update All"));
      expect(pages, findsOneWidget);
      expect((await dbRun(tester, () => db.getTransactionFromPk("fee"))).type, TransactionSpecialType.upcoming);
      expect(tester.widget<AddTransactionPage>(pages).transaction?.type, TransactionSpecialType.upcoming);
      await dismissSnackbars(tester);
    });

    for (bool fromCard in [true, false]) {
      testWidgets(
          'offers the purchase alone for a saved refund that is opened '
          '${fromCard ? "from the purchase" : "on its own and reached again from the purchase"}', (tester) async {
        await openPage(tester, (context, db) => openRow(context, db, fromCard ? "game" : "back"), seed: (db) async {
          await addRow(db, "console", -480, repeats: false);
          await addRow(db, "game", -480, repeats: false);
          await addRow(db, "back", 60, to: "game", type: TransactionLinkType.refund, repeats: false);
        });
        if (!fromCard) await tap(tester, key("linked-to-row"));
        await tap(tester, key("refund-row-back"));
        for (Future<void> Function(Finder) press in [tester.tap, tester.longPress]) {
          await tester.ensureVisible(key("linked-to-row"));
          await press(key("linked-to-row"));
          await settle(tester);
          Finder picker = find.byType(LinkPickerSheet);
          expect(find.descendant(of: picker, matching: find.text("game")), findsOneWidget);
          expect(find.descendant(of: picker, matching: find.text("console")), findsNothing);
          expect(key("link-search"), findsNothing);
          expect(key("link-remove"), findsOneWidget);
          Navigator.of(tester.element(picker)).pop();
          await settle(tester);
        }
        if (fromCard) return;
        // Without its link, it can go to any transaction again.
        await tap(tester, key("linked-to-row"));
        await tap(tester, key("link-remove"));
        await tap(tester, find.text("More Options"));
        await tap(tester, key("linked-to-row").hitTestable());
        expect(key("link-search"), findsOneWidget);
      });
    }

    testWidgets('offers the other side alone for a fee that is opened from the card of that side', (tester) async {
      FinanceDatabase db = await openPage(tester, (context, db) => openRow(context, db, "out"), seed: (db) async {
        await addTransfer(db, repeats: false);
        await addRow(db, "cash fee", -5, category: "fees", to: "in", repeats: false);
      });
      await tap(tester, key("refund-row-cash fee"));
      expect(pages, findsNWidgets(2));
      await tap(tester, key("linked-to-row"));
      expect(find.byType(LinkPickerSheet), findsOneWidget);
      expect(key("link-search"), findsNothing);
      await tap(tester, key("link-remove"));
      // This page saves by itself.
      await tap(tester, button("Save Changes"));
      expect(pages, findsOneWidget);
      expect(isLinked(await dbRun(tester, () => db.getTransactionFromPk("cash fee"))), isFalse);
      await dismissSnackbars(tester);
    });

    testWidgets('is a picker with a tap while there is no link', (tester) async {
      await openPage(tester, (context, db) => openRow(context, db, "game"),
          seed: (db) => addRow(db, "game", -480, repeats: false));
      await tap(tester, find.text("More Options"));
      await tap(tester, key("linked-to-row"));
      expect(key("link-search"), findsOneWidget);
    });
  });

  testWidgets('a refund that waits keeps the direction of its purchase', (tester) async {
    await openPage(tester, openNew);
    await tap(tester, find.text("More Options"));
    await tap(tester, key("linked-add-refund"));
    await tap(tester, button("Done"));
    await tap(tester, find.text("Income"));
    expect(find.text("Unlink the refunds first"), findsOneWidget);
    expect(find.textContaining("Paid 480 RON"), findsOneWidget);
    await dismissSnackbars(tester);
  });
}

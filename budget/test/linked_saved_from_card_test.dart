import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/openTransaction.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/linkPickerSheet.dart' show LinkPickerSheet;
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/transactionItems/pageItems.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/widgets.dart' show EditableText, Navigator;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/linked_edits_harness.dart';
import 'helpers/scheduled_rows.dart';
import 'helpers/widget_harness.dart';

// A saved fee or refund that is opened from the card saves by itself, while the page of its main transaction can have
// unsaved changes under it (docs/features/repeating-receipts-and-fees.md §4.10). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  setUpLinkedEdits();

  Finder inSheet(Finder finder) => find.descendant(of: find.byType(CompositeItemSheet), matching: finder);
  Finder inPicker(Finder finder) => find.descendant(of: find.byType(LinkPickerSheet), matching: finder);

  Finder fieldWith(String text) => find.byWidgetPredicate((w) => w is EditableText && w.controller.text == text);

  Future<void> closePicker(WidgetTester tester) async {
    Navigator.of(tester.element(find.byType(LinkPickerSheet))).pop();
    await settle(tester);
  }

  testWidgets('the picker of a saved refund offers the items that are stored, not the ones that the page has', (tester) async {
    late String bill;
    late String plan;
    FinanceDatabase db = await openPage(tester, (context, db) => openCompositeEditor(context, bill), seed: (db) async {
      bill = await addBill(db, repeats: false, items: [
        billItem("Plan", -45, "phone"),
        billItem("TV", -20, "tv"),
        billItem("Phone", -10, "phone"),
      ]);
      plan = (await itemsOf(db, bill)).first.transactionPk;
      await addRow(db, "back", 5, to: wholeCompositeKey(bill), type: TransactionLinkType.refund, repeats: false);
    });
    // The page takes one item out and gives another one a new name.
    await tap(tester, find.text("Plan"));
    await tap(tester, inSheet(find.text("Delete Item")));
    await tap(tester, find.text("TV"));
    await tester.enterText(inSheet(fieldWith("TV")), "Television");
    await settle(tester);
    await tap(tester, inSheet(find.text("Done")));

    await tap(tester, key("refund-row-back"));
    await tap(tester, mainRow);
    for (String name in ["Plan", "TV", "Phone"]) {
      expect(inPicker(find.text(name)), findsOneWidget);
    }
    expect(inPicker(find.text("Television")), findsNothing);
    // The item that the page took out is still there, so the link holds, and the save of the bill moves it.
    await tap(tester, inPicker(find.text("Plan")));
    await tap(tester, key("link-confirm"));
    await tap(tester, button("Save Changes"));
    expect(mainKeyOf(await dbRun(tester, () => db.getTransactionFromPk("back"))), plan);
    await tap(tester, button("Save Changes"));
    expect(mainKeyOf(await dbRun(tester, () => db.getTransactionFromPk("back"))), wholeCompositeKey(bill));
    await dismissSnackbars(tester);
  });

  testWidgets('the picker of a saved fee offers the whole while a split of it is not saved', (tester) async {
    await openPage(tester, (context, db) async {
      Transaction game = await db.getTransactionFromPk("game");
      await pushRoute(
          context,
          AddTransactionPage(
            transaction: game,
            startWithItems: StartWithItems(
                draft: draftFromTransaction(game)
                  ..items = [billItem("Console", -400, "games"), billItem("Pad", -80, "games")]),
            routesToPopAfterDelete: RoutesToPopAfterDelete.One,
          ));
    }, seed: (db) async {
      await addRow(db, "game", -480, repeats: false);
      await addRow(db, "fee", -2, category: "fees", to: "game", repeats: false);
    });
    await tap(tester, key("refund-row-fee"));
    await tap(tester, mainRow);
    expect(inPicker(find.text("game")), findsOneWidget);
    expect(inPicker(find.text("Console")), findsNothing);
    await closePicker(tester);
  });

  testWidgets('a new refund starts with what is open after a saved one changed', (tester) async {
    await openPage(tester, (context, db) => openRow(context, db, "game"), seed: (db) async {
      await addRow(db, "game", -480, repeats: false);
      await addRow(db, "back", 10, to: "game", type: TransactionLinkType.refund, repeats: false);
    });
    // One of 470 waits, and gets 8 instead.
    await tap(tester, key("linked-add-refund"));
    expect(find.text("470 RON"), findsWidgets);
    await enterAmount(tester, find.text("470 RON").last, "8");
    await tap(tester, button("Done"));
    expect(find.text("Paid 480 RON · back 18 RON · net 462 RON"), findsOneWidget);
    // The digit goes behind the 10.
    await tap(tester, key("refund-row-back"));
    await enterAmount(tester, find.text("10 RON").last, "5");
    await tap(tester, button("Save Changes"));
    expect(find.text("Paid 480 RON · back 113 RON · net 367 RON"), findsOneWidget);
    await tap(tester, key("linked-add-refund"));
    expect(find.text("367 RON"), findsWidgets);
  });

  testWidgets('a fee that was changed in between is still asked about by the save of its main transaction',
      (tester) async {
    FinanceDatabase db = await openPage(tester, (context, db) => openRow(context, db, "game"), seed: (db) async {
      await addRow(db, "game", -480, repeats: false);
      await addRow(db, "fee", -2, category: "fees", to: "game", repeats: false);
    });
    await tap(tester, find.text("Subscription"));
    await tap(tester, key("refund-row-fee"));
    expect(find.text("Repeat every").hitTestable(), findsNothing, reason: "the fee is as it is stored");
    await enterAmount(tester, find.text("2 RON").last, "3");
    await tap(tester, button("Save Changes"));
    expect(find.text("Repeat every").hitTestable(), findsOneWidget, reason: "the change of the page is still there");
    await tap(tester, button("Save Changes"));
    expect(find.text("Update Fees and Refunds?"), findsOneWidget);
    await tap(tester, find.text("Update All"));
    expect([for (Transaction t in await rows(tester, db)) (t.name, t.amount, t.type)], [
      ("game", -480, TransactionSpecialType.subscription),
      ("fee", -23, TransactionSpecialType.subscription),
    ]);
    await dismissSnackbars(tester);
  });

  for (String action in ["nothing", "a fee that waits", "a new title"]) {
    testWidgets('leaving asks about $action, and not about a saved fee that changed', (tester) async {
      FinanceDatabase db = await openPage(tester, (context, db) => openRow(context, db, "game"), seed: (db) async {
        await addRow(db, "game", -480, repeats: false);
        await addRow(db, "fee", -2, category: "fees", to: "game", repeats: false);
      });
      if (action == "a fee that waits") {
        await tap(tester, key("linked-add-fee"));
        await enterAmount(tester, button("Enter Amount"), "7");
        await tap(tester, button("Done"));
      } else if (action == "a new title") {
        await tester.enterText(fieldWith("game"), "Console");
        await settle(tester);
      }
      await tap(tester, key("refund-row-fee"));
      await enterAmount(tester, find.text("2 RON").last, "3");
      await tap(tester, button("Save Changes"));
      await dismissSnackbars(tester);
      if (action == "nothing") {
        await tester.binding.handlePopRoute();
        await settle(tester);
      } else {
        await discard(tester);
      }
      expect(find.byType(AddTransactionPage), findsNothing);
      expect([for (Transaction t in await rows(tester, db)) (t.name, t.amount)], [("game", -480), ("fee", -23)]);
    });
  }

  testWidgets('a fee whose main transaction is deleted elsewhere is saved without a link', (tester) async {
    FinanceDatabase db = await openPage(tester, (context, db) => openRow(context, db, "game"), seed: (db) async {
      await addRow(db, "game", -480, repeats: false);
      await addRow(db, "fee", -2, category: "fees", to: "game", repeats: false);
    });
    await tap(tester, key("refund-row-fee"));
    await enterAmount(tester, find.text("2 RON").last, "3");
    await dbRun(tester, () => (db.delete(db.transactions)..where((t) => t.transactionPk.equals("game"))).go());
    await tap(tester, button("Save Changes"));
    Transaction fee = (await rows(tester, db)).single;
    expect((fee.amount, mainKeyOf(fee), fee.linkType), (-23, null, null));
    // The page below has no link to it any more either.
    expect(find.byType(AddTransactionPage), findsOneWidget);
    expect(key("refund-row-fee"), findsNothing);
    await dismissSnackbars(tester);
  });
}

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/openTransaction.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/linkPickerSheet.dart' show LinkPickerSheet;
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/transactionItems/itemsBox.dart' show TransactionItemsBox;
import 'package:budget/widgets/transactionItems/pageItems.dart' show StartWithItems;
import 'package:budget/widgets/transactionLinksSection.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/day_text.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/linked_edits_harness.dart';
import 'helpers/scheduled_rows.dart';
import 'helpers/widget_harness.dart';

// Fee and Refund as types of a transaction and of an item (docs/features/linked-transactions.md). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpLinkedEdits();

  final Finder sheet = find.byType(CompositeItemSheet);
  Finder inSheet(Finder finder) => find.descendant(of: sheet, matching: finder);

  // The labels of the types on the page, or in the sheet of an item, and the ones that are on.
  (List<String>, List<String>) types(WidgetTester tester, {bool ofItem = false}) {
    dynamic chips = tester.widget(typeRow(ofItem: ofItem));
    List<dynamic> items = chips.items;
    return (
      [for (dynamic i in items) chips.getLabel(i)],
      [for (dynamic i in items) if (chips.getSelected(i)) chips.getLabel(i)],
    );
  }

  Future<void> pickMain(WidgetTester tester, String name) async {
    await tap(tester, find.descendant(of: find.byType(LinkPickerSheet), matching: find.text(name)));
    await tap(tester, key("link-confirm"));
  }

  Future<void> seedPurchases(FinanceDatabase db) async {
    await addRow(db, "shoes", -320, category: "games", repeats: false, date: DateTime(2027, 1, 20));
    await addRow(db, "console", -480, category: "games", repeats: false, date: DateTime(2027, 1, 21));
    await addRow(db, "back", 60, category: "phone", repeats: false);
    await addRow(db, "charge", -2, category: "fees", repeats: false);
  }

  Future<Transaction> stored(WidgetTester tester, FinanceDatabase db, String pk) =>
      dbRun(tester, () => db.getTransactionFromPk(pk));

  testWidgets('a tap on Refund opens nothing, and the save waits for the purchase', (tester) async {
    FinanceDatabase db = await openPage(tester, (context, db) => openRow(context, db, "back"), seed: seedPurchases);
    expect(types(tester).$1.take(3), ["Default", "Refund", "Upcoming"]);
    expect(types(tester).$2, ["Default"]);
    expect(mainRow.hitTestable(), findsNothing);
    await tapType(tester, "Refund");
    expect(types(tester).$2, ["Refund"]);
    expect(find.byType(LinkPickerSheet), findsNothing);
    expectMain("Refund for", "Tap to choose");
    expect(button("Save Changes"), findsNothing);
    await tap(tester, button("Choose Transaction"));
    expect(find.text("Refund For…"), findsOneWidget);
    await pickMain(tester, "shoes");
    expectMain("Refund for", "shoes");
    await tap(tester, button("Save Changes"));
    Transaction back = await stored(tester, db, "back");
    expect((back.linkedTransactionFk, back.linkType, back.categoryFk), ("shoes", TransactionLinkType.refund, "games"));
    await dismissSnackbars(tester);
  });

  testWidgets('Default makes a refund an ordinary transaction, and Refund brings the purchase back', (tester) async {
    FinanceDatabase db = await openPage(tester, (context, db) => openRow(context, db, "back"), seed: (db) async {
      await seedPurchases(db);
      await (db.update(db.transactions)..where((t) => t.transactionPk.equals("back"))).write(const TransactionsCompanion(
          linkedTransactionFk: Value("shoes"), linkType: Value(TransactionLinkType.cashback)));
    });
    expect(types(tester).$2, ["Cashback"]);
    expectMain("Cashback for", "shoes");
    await tapType(tester, "Default");
    expect(types(tester).$2, ["Default"]);
    expect(mainRow.hitTestable(), findsNothing);
    await tapType(tester, "Refund");
    expectMain("Cashback for", "shoes");
    // Lent and Borrowed stand alone too. They have a sign of their own, which goes with them.
    for (String loan in ["Borrowed", "Lent"]) {
      await tapType(tester, loan);
      expect(types(tester).$2, [loan]);
      await tapType(tester, "Refund");
      expect(types(tester).$2, ["Cashback"], reason: loan);
      expectMain("Cashback for", "shoes");
    }
    await tapType(tester, "Lent");
    await tapType(tester, "Default");
    await tap(tester, button("Save Changes"));
    Transaction back = await stored(tester, db, "back");
    expect((isLinked(back), back.amount, back.income), (false, 60, true));
    await dismissSnackbars(tester);
  });

  testWidgets('a fee can repeat, and a tap on one of the two types turns it off', (tester) async {
    FinanceDatabase db = await openPage(tester, (context, db) => openRow(context, db, "charge"), seed: (db) async {
      await seedPurchases(db);
      await (db.update(db.transactions)..where((t) => t.transactionPk.equals("charge"))).write(
          const TransactionsCompanion(linkedTransactionFk: Value("shoes"), linkType: Value(TransactionLinkType.fee)));
    });
    expect(types(tester).$2, ["Fee"]);
    expect(find.text("Default").hitTestable(), findsOneWidget, reason: "the row opens at its start");
    await tapType(tester, "Subscription");
    expect(types(tester).$2, ["Fee", "Subscription"]);
    expect(find.text("Repeat every").hitTestable(), findsOneWidget);
    expect(tester.getRect(mainRow).bottom, lessThanOrEqualTo(tester.getRect(find.text("Repeat every")).top));
    expectMain("Fee for", "shoes");
    await tapType(tester, "Subscription");
    expect(types(tester).$2, ["Fee"]);
    await tapType(tester, "Subscription");
    await tapType(tester, "Fee");
    expect(types(tester).$2, ["Subscription"]);
    await tapType(tester, "Fee");
    await tap(tester, button("Save Changes"));
    Transaction charge = await stored(tester, db, "charge");
    expect((charge.type, charge.linkedTransactionFk), (TransactionSpecialType.subscription, "shoes"));
    await dismissSnackbars(tester);
  });

  testWidgets('without a purchase, Refund and Fee follow the sign', (tester) async {
    await openPage(tester, (context, db) => openRow(context, db, "back"), seed: seedPurchases);
    await tapType(tester, "Refund");
    await tap(tester, find.text("Expense"));
    expect(types(tester).$2, ["Fee"]);
    expectMain("Fee for", "Tap to choose");
    await tap(tester, mainRow);
    await pickMain(tester, "shoes");
    // Now the sign stays.
    await tap(tester, find.text("Income"));
    expect(find.text("Choose Default first"), findsOneWidget);
    expect(types(tester).$2, ["Fee"]);
    await dismissSnackbars(tester);
  });

  testWidgets('a transfer, a purchase with a refund and an itemized transaction are none of them', (tester) async {
    late String bill;
    for (String pk in ["out", "shoes", "bill"]) {
      await openPage(
        tester,
        (context, db) => pk == "bill" ? openCompositeEditor(context, bill) : openRow(context, db, pk),
        seed: (db) async {
          await seedPurchases(db);
          await addTransfer(db, repeats: false);
          await addRow(db, "part", 5, to: "shoes", type: TransactionLinkType.refund, repeats: false);
          bill = await addBill(db, repeats: false);
        },
      );
      expect(types(tester).$1.toSet().intersection({"Fee", "Refund", "Cashback"}), isEmpty, reason: pk);
      await tester.pumpWidget(Container());
    }
  });

  testWidgets('a new fee can be nothing else', (tester) async {
    await openPage(tester, openNew);
    await tap(tester, find.text("More Options"));
    await tap(tester, key("linked-add-fee"));
    expect(types(tester).$1, ["Fee", "Upcoming", "Subscription", "Repetitive"]);
    await tapType(tester, "Subscription");
    await tapType(tester, "Fee");
    expect(types(tester).$2, ["Fee", "Subscription"], reason: "a new fee is saved with its link or not at all");
    await tap(tester, find.text("Income"));
    expect(find.text("Fees and refunds keep their sign"), findsOneWidget);
    await dismissSnackbars(tester);
  });

  testWidgets('the sheet of the types explains Fee and selects it', (tester) async {
    await openPage(tester, (context, db) => openRow(context, db, "charge"), seed: seedPurchases);
    await tap(tester, find.byIcon(Icons.info_outline_rounded).first);
    expect(find.text("Charged for another transaction, such as a transfer"), findsOneWidget);
    await tap(tester, find.text("Fee").last);
    expect(types(tester).$2, ["Fee"]);
    expectMain("Fee for", "Tap to choose");
  });

  testWidgets('the items of a split refund are refunds, and merging them brings the type back', (tester) async {
    FinanceDatabase db = await openPage(tester, (context, db) => openRow(context, db, "back"), seed: (db) async {
      await seedPurchases(db);
      await (db.update(db.transactions)..where((t) => t.transactionPk.equals("back"))).write(const TransactionsCompanion(
          linkedTransactionFk: Value("shoes"), linkType: Value(TransactionLinkType.refund)));
    });
    await tap(tester, find.byIcon(Icons.more_vert_rounded));
    await tap(tester, find.text("Split into Items"));
    expect(mainRow.hitTestable(), findsNothing);
    expect(types(tester).$1, isNot(contains("Refund")));
    expect(key("item-link-chip"), findsOneWidget, reason: "the amount that is not itemized is a refund");
    await tap(tester, key("add-item"));
    expect(types(tester, ofItem: true).$2, ["Refund"]);
    expect(inSheet(find.text("shoes")), findsOneWidget);
    await tester.enterText(inSheet(find.byType(TextField)).first, "Laces");
    await enterAmount(tester, inSheet(key("item-amount")), "20");
    await tap(tester, inSheet(find.text("Done")));
    expect(key("item-link-chip"), findsNWidgets(2));

    await tap(tester, find.byIcon(Icons.more_vert_rounded));
    await tap(tester, find.text("Merge Items"));
    await tap(tester, key("merge-confirm"));
    expect(types(tester).$2, ["Refund"]);
    expectMain("Refund for", "shoes");
    await tap(tester, find.byIcon(Icons.more_vert_rounded));
    await tap(tester, find.text("Split into Items"));
    await tap(tester, button("Save Changes"));
    Transaction back = await stored(tester, db, "back");
    List<Transaction> items = await dbRun(tester, () => itemsOf(db, back.compositeFk!));
    expect([for (Transaction t in items) t.linkedTransactionFk], everyElement("shoes"));
    await dismissSnackbars(tester);
  });

  for (String by in ["the type Default", "Transfer and back"]) {
    testWidgets('the rest of a split refund stays a refund beside an item that $by made an ordinary one', (tester) async {
      FinanceDatabase db = await openPage(tester, (context, db) => openRow(context, db, "back"), seed: (db) async {
        await seedPurchases(db);
        await (db.update(db.transactions)..where((t) => t.transactionPk.equals("back"))).write(const TransactionsCompanion(
            linkedTransactionFk: Value("shoes"), linkType: Value(TransactionLinkType.refund)));
      });
      await tap(tester, find.byIcon(Icons.more_vert_rounded));
      await tap(tester, find.text("Split into Items"));
      await tap(tester, key("add-item"));
      await tester.enterText(inSheet(find.byType(TextField)).first, "Tip");
      if (by == "the type Default") {
        await tapType(tester, "Default", ofItem: true);
      } else {
        await tap(tester, inSheet(find.text("Transfer")));
        await tap(tester, inSheet(find.text("Income")));
      }
      expect(types(tester, ofItem: true).$2, ["Default"]);
      await enterAmount(tester, inSheet(key("item-amount")), "20");
      await tap(tester, inSheet(find.text("Done")));
      expect(key("item-link-chip"), findsOneWidget);
      await tap(tester, find.text("Expense"));
      expect(find.text("Fees and refunds keep their sign"), findsOneWidget);
      await dismissSnackbars(tester);
      await tap(tester, find.byIcon(Icons.more_vert_rounded));
      await tap(tester, find.text("Merge Items"));
      expect(find.textContaining("Not every item is a fee or refund for the same transaction."), findsOneWidget);
      Navigator.of(tester.element(key("merge-confirm"))).pop();
      await settle(tester);
      await tap(tester, button("Save Changes"));

      Future<Map<double, String?>> links() async =>
          {for (Transaction t in await rows(tester, db)) if (t.compositeFk != null) t.amount: t.linkedTransactionFk};
      expect(await links(), {20.0: null, 40.0: "shoes"});
      await dismissSnackbars(tester);
    });
  }

  testWidgets('a refund that waits can have ordinary items beside what is not itemized', (tester) async {
    FinanceDatabase db = await openPage(tester, openNew);
    await tap(tester, find.text("More Options"));
    await tap(tester, key("linked-add-refund"));
    await tap(tester, find.text("More Options"));
    await tap(tester, find.text("Split into Items"));
    for ((String, String, String) item in [("Tip", "20", "Income"), ("Return shipping", "15", "Expense")]) {
      await tap(tester, key("add-item"));
      await tester.enterText(inSheet(find.byType(TextField)).first, item.$1);
      await tapType(tester, "Default", ofItem: true);
      await tap(tester, inSheet(find.text(item.$3)));
      await enterAmount(tester, inSheet(key("item-amount")), item.$2);
      await tap(tester, inSheet(find.text("Done")));
    }
    await tap(tester, button("Done"));
    // What isn't itemized is the refund.
    expect(find.text("Paid 480 RON · back 475 RON · net 5 RON"), findsOneWidget);
    await tap(tester, button("Add Transaction"));
    List<Transaction> saved = await rows(tester, db);
    String console = saved.singleWhere((t) => t.amount == -480).transactionPk;
    expect({for (Transaction t in saved) t.amount: t.linkedTransactionFk},
        {-480.0: null, 20.0: null, -15.0: null, 475.0: console});
    await dismissSnackbars(tester);
  });

  testWidgets('a sign that the user picks after Lent stays', (tester) async {
    FinanceDatabase db = await openPage(tester, (context, db) => openRow(context, db, "back"), seed: seedPurchases);
    await tapType(tester, "Refund");
    await tapType(tester, "Lent");
    // The tabs of the sign, which are called like the two types now.
    await tap(tester, find.text("Borrowed").first);
    expect(types(tester).$2, ["Borrowed"]);
    await tap(tester, find.text("Lent").first);
    expect(types(tester).$2, ["Lent"]);
    await tapType(tester, "Default");
    await tap(tester, button("Save Changes"));
    expect((await stored(tester, db, "back")).amount, -60);
    await dismissSnackbars(tester);
  });

  testWidgets('a save changes none of the links that the items have', (tester) async {
    late String receipt;
    FinanceDatabase db = await openPage(tester, (context, db) => openCompositeEditor(context, receipt),
        seed: (db) async {
      await seedPurchases(db);
      receipt = (await saveComposite(
          db,
          CompositeDraft(name: "Outlet", walletPk: "card", date: DateTime(2027, 1, 22), items: [
            for ((String, double, TransactionLinkType) i in [
              ("Laces", 20, TransactionLinkType.refund),
              ("", 40, TransactionLinkType.cashback),
            ])
              CompositeItemDraft(name: i.$1, amount: i.$2, kind: CompositeItemKind.income, categoryPk: "games")
                ..linkedTransactionFk = "shoes"
                ..linkType = i.$3,
          ])
            ..total = 60
            ..ownTotal = 60))!;
    });
    await tester.enterText(
        find.descendant(of: find.byType(TitleInput), matching: find.byType(TextField)).first, "Outlet store");
    await settle(tester);
    await tap(tester, button("Save Changes"));
    expect({for (Transaction t in await dbRun(tester, () => itemsOf(db, receipt))) t.amount: (t.linkedTransactionFk, t.linkType)}, {
      20.0: ("shoes", TransactionLinkType.refund),
      40.0: ("shoes", TransactionLinkType.cashback),
    });
    await dismissSnackbars(tester);
  });

  testWidgets('the item after a fee is an ordinary one, and keeps the price that is typed first', (tester) async {
    await openPage(
      tester,
      (context, db) => pushRoute(
          context,
          AddTransactionPage(
            startWithItems: StartWithItems(
              draft: CompositeDraft(
                  name: "Market", walletPk: "card", date: DateTime.now(), items: [billItem("Delivery", -15, "fees")]),
            ),
            routesToPopAfterDelete: RoutesToPopAfterDelete.None,
          )),
      seed: (db) async {
        await seedPurchases(db);
        await addRow(db, "order", -70, category: "games", repeats: false,
            date: DateTime.now().subtract(const Duration(days: 3)));
      },
    );
    await tap(tester, find.text("Delivery"));
    await tapType(tester, "Fee", ofItem: true);
    await tap(tester, inSheet(find.text("Choose")));
    await pickMain(tester, "order");
    await tap(tester, inSheet(find.text("Done")));
    await tap(tester, key("add-item"));
    expect(types(tester, ofItem: true).$2, ["Default"]);
    await enterAmount(tester, inSheet(key("item-unit-price")), "7.46");
    await enterAmount(tester, inSheet(key("item-quantity")), "5");
    expect(inSheet(find.text("7.46 RON")), findsOneWidget);
    expect(inSheet(find.text("37.30 RON")), findsOneWidget);
  });

  // Opens the sheet of an item of a new receipt: 5 g at 17.00 each, and one piece.
  Future<void> openReceipt(BuildContext context, FinanceDatabase db) => pushRoute(
      context,
      AddTransactionPage(
        startWithItems: StartWithItems(
          draft: CompositeDraft(name: "Market", walletPk: "card", date: DateTime.now(), items: [
            billItem("Saffron", -85, "games")
              ..quantity = 5
              ..quantityUnit = "g"
              ..unitPrice = 17,
            billItem("Cheese", -56.7, "games"),
          ]),
        ),
        routesToPopAfterDelete: RoutesToPopAfterDelete.None,
      ));

  for (double scale in [1.0, 1.5]) {
    testWidgets('an item shows its amounts in the header, and as a fee the amount alone, at text scale $scale',
        (tester) async {
      await openPage(tester, openReceipt, seed: seedPurchases, scale: scale);
      await tap(tester, find.text("Cheese"));
      for (String text in ["1", "56.70 RON"]) {
        expect(inSheet(find.text(text)), findsWidgets, reason: text);
      }
      Navigator.of(tester.element(sheet)).pop();
      await settle(tester);

      await tap(tester, find.text("Saffron"));
      Rect at(String of) => tester.getRect(inSheet(key(of)));
      Rect heading = tester.getRect(inSheet(find.byType(TitleInput)));
      expect(inSheet(find.text("5 g")), findsOneWidget);
      expect(inSheet(find.text("17 RON")), findsOneWidget);
      expect(at("item-quantity").right, lessThan(at("item-unit-price").left));
      // The amount ends at the edge of the fields, over them in the header.
      expect(at("item-amount").right, closeTo(348, 0.5));
      expect(at("item-amount").bottom, lessThan(heading.top));
      expect(at("item-quantity").left, greaterThanOrEqualTo(12));
      if (scale == 1) expect(at("item-amount").left, greaterThan(at("item-unit-price").right));

      await tapType(tester, "Fee", ofItem: true);
      expect(inSheet(key("item-quantity")), findsNothing);
      expect(inSheet(key("item-unit-price")), findsNothing);
      expect(inSheet(find.text("85 RON")), findsOneWidget);
      expect(inSheet(find.text("Tap to choose")), findsOneWidget);
      expect(inSheet(key("item-add-fee")), findsNothing, reason: "a fee has no fees");
      // Default brings the quantity back.
      await tapType(tester, "Default", ofItem: true);
      expect(inSheet(find.text("5 g")), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('an item of a new receipt becomes a fee for another transaction', (tester) async {
    FinanceDatabase db = await openPage(tester, openReceipt, seed: (db) async {
      await seedPurchases(db);
      await addRow(db, "order", -70, category: "games", repeats: false,
          date: DateTime.now().subtract(const Duration(days: 3)));
    });
    await tap(tester, find.text("Cheese"));
    await tapType(tester, "Fee", ofItem: true);
    // Done asks for the transaction first.
    await tap(tester, inSheet(find.text("Choose")));
    await pickMain(tester, "order");
    expect(inSheet(find.text("order")), findsOneWidget);
    await tap(tester, inSheet(find.text("Done")));
    expect(find.descendant(of: find.byType(TransactionItemsBox), matching: find.textContaining("% ")),
        findsOneWidget);
    await tap(tester, button("Add Transaction"));
    Transaction cheese = (await rows(tester, db)).singleWhere((t) => t.name == "Cheese");
    expect((cheese.linkedTransactionFk, cheese.linkType), ("order", TransactionLinkType.fee));
    await dismissSnackbars(tester);
  });

  testWidgets('a receipt with a refund, a return charge and an ordinary item can have a fee', (tester) async {
    late String receipt;
    FinanceDatabase db = await openPage(tester, (context, db) => openCompositeEditor(context, receipt),
        seed: (db) async {
      await seedPurchases(db);
      receipt = (await saveComposite(
          db,
          CompositeDraft(name: "Outlet", walletPk: "card", date: DateTime(2027, 1, 22), items: [
            billItem("Socks", -45, "games"),
            CompositeItemDraft(name: "Shoes back", amount: 20, kind: CompositeItemKind.income, categoryPk: "games")
              ..linkedTransactionFk = "shoes"
              ..linkType = TransactionLinkType.refund,
            billItem("Return charge", -15, "fees")
              ..linkedTransactionFk = "shoes"
              ..linkType = TransactionLinkType.fee,
          ])))!;
    });
    expect(types(tester).$2, ["Default"]);
    for (String chip in ["↩ ${dayText(DateTime(2027, 1, 20))}", "% ${dayText(DateTime(2027, 1, 20))}"]) {
      expect(find.text(chip), findsOneWidget);
    }
    await tap(tester, find.text("More Options"));
    await tap(tester, key("linked-add-fee"));
    await enterAmount(tester, button("Enter Amount"), "1");
    await tap(tester, button("Done"));
    await tap(tester, button("Save Changes"));
    Transaction fee = (await rows(tester, db)).singleWhere((t) => t.amount == -1);
    expect(mainKeyOf(fee), wholeCompositeKey(receipt));
    await dismissSnackbars(tester);
  });

  for (TransactionLinkType right in [TransactionLinkType.refund, TransactionLinkType.cashback]) {
    testWidgets('a receipt with a refund and a ${right.name} alone has no fees or refunds', (tester) async {
      late String receipt;
      await openPage(tester, (context, db) => openCompositeEditor(context, receipt), seed: (db) async {
        await seedPurchases(db);
        receipt = (await saveComposite(
            db,
            CompositeDraft(name: "Outlet", walletPk: "card", date: DateTime(2027, 1, 22), items: [
              for ((String, TransactionLinkType) i in [("Left shoe", TransactionLinkType.refund), ("Right shoe", right)])
                CompositeItemDraft(name: i.$1, amount: 20, kind: CompositeItemKind.income, categoryPk: "games")
                  ..linkedTransactionFk = "shoes"
                  ..linkType = i.$2,
            ])))!;
      });
      await tap(tester, find.text("More Options"));
      expect(key("linked-add-fee"), findsNothing);
      expect(key("linked-add-refund"), findsNothing);
      // With an ordinary item it is no refund any more.
      await tap(tester, find.text("Left shoe"));
      await tapType(tester, "Default", ofItem: true);
      await tap(tester, inSheet(find.text("Done")));
      expect(key("linked-add-fee"), findsOneWidget);
    });
  }

  for (double scale in [1.0, 1.5]) {
    testWidgets('the row of the purchase keeps its height and lines up with the fields at text scale $scale',
        (tester) async {
      await openPage(tester, (context, db) => openRow(context, db, "back"), seed: seedPurchases, scale: scale);
      await tapType(tester, "Refund");
      Rect empty = tester.getRect(mainRow);
      await tap(tester, mainRow);
      await pickMain(tester, "shoes");
      Rect filled = tester.getRect(mainRow);
      expect(filled.height, closeTo(empty.height, 1));
      expect((filled.left, filled.right), (0, 360));
      Rect field = tester.getRect(find.descendant(of: find.byType(TitleInput), matching: find.byType(ClipRRect)).first);
      expect(tester.getRect(find.descendant(of: mainRow, matching: find.text("−320 RON"))).right,
          closeTo(field.right, 0.5));
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });

    testWidgets('the card of an item is wider than its fields, as on the page, at text scale $scale', (tester) async {
      late String bill;
      await openPage(tester, (context, db) => openCompositeEditor(context, bill), scale: scale, seed: (db) async {
        bill = await addBill(db, repeats: false);
        await addRow(db, "fee", -2, category: "fees", to: (await itemsOf(db, bill)).last.transactionPk, repeats: false);
      });
      await tap(tester, find.text("TV").first);
      Rect card = tester.getRect(
          find.descendant(of: inSheet(find.byType(CardOfLinks)), matching: find.byType(Container)).first);
      expect((card.left, card.right), (9, 351));
      expect(tester.takeException(), isNull);
    });
  }
}

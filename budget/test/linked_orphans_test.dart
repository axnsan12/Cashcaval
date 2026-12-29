import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/openTransaction.dart';
import 'package:budget/struct/balanceTransfer.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/linkedEdits.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/tappable.dart' show Tappable;
import 'package:budget/widgets/transactionLinksSection.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/linked_edits_harness.dart';
import 'helpers/scheduled_rows.dart';
import 'helpers/widget_harness.dart';

// A new fee or refund is saved with its link or not at all, from the add page and from the Transfer page
// (docs/features/repeating-receipts-and-fees.md §4.10). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  setUpLinkedEdits();

  Finder inSheet(Finder finder) => find.descendant(of: find.byType(CompositeItemSheet), matching: finder);

  bool offersType(WidgetTester tester, TransactionSpecialType type) => tester
      .widgetList<SelectChips>(find.byType(SelectChips))
      .any((chips) => chips.items.contains(type));
  bool offersLoan(WidgetTester tester) => tester
      .widgetList<SelectObjective>(find.byType(SelectObjective))
      .any((select) => select.objectiveType == ObjectiveType.loan);
  bool offersTransfer() => find.text("Transfer").evaluate().isNotEmpty;

  testWidgets('a transaction with a new fee offers nothing that would take the link away', (tester) async {
    await updateSettings("showTransactionsBalanceTransferTab", true, updateGlobalState: false);
    FinanceDatabase db = await openPage(tester, openNew);
    void expectOffers(bool all, String reason) => expect(
        (offersType(tester, TransactionSpecialType.credit), offersType(tester, TransactionSpecialType.debt),
            offersLoan(tester), offersTransfer()),
        (all, all, all, all),
        reason: reason);
    expectOffers(true, "before");
    await tap(tester, find.text("More Options"));
    await tap(tester, key("linked-add-fee"));
    expectOffers(false, "on the page of the fee");
    expect(offersType(tester, TransactionSpecialType.upcoming), isTrue);
    await enterAmount(tester, button("Enter Amount"), "2");
    await tap(tester, button("Done"));
    expectOffers(false, "on the page of the transaction");
    // Without the fee, everything is there again.
    await tap(tester, find.descendant(of: find.byType(LinkedCard), matching: find.textContaining("Fee · ")));
    await tap(tester, find.byTooltip("Delete transaction"));
    expectOffers(true, "after the fee went");
    expect(await rows(tester, db), isEmpty);
  });

  for (bool saved in [false, true]) {
    testWidgets('a ${saved ? "saved" : "new"} refund of a bill that becomes an income stays with it', (tester) async {
      late String bill;
      FinanceDatabase db = await openPage(tester, (context, db) => openCompositeEditor(context, bill), seed: (db) async {
        bill = (await saveComposite(db, unsavedBill()))!;
        if (saved) {
          await addRow(db, "Phone bill", 5, to: wholeCompositeKey(bill), type: TransactionLinkType.refund, repeats: false);
        }
      });
      if (!saved) {
        await tap(tester, find.text("More Options"));
        await tap(tester, key("linked-add-refund"));
        await enterAmount(tester, find.text("65 RON").last, "5");
        await tap(tester, button("Done"));
      }
      expect(find.text("Paid 65 RON · back 5 RON · net 60 RON"), findsOneWidget);
      // The bill of 65 becomes an income of 155.
      await tap(tester, find.text("TV").first);
      await tap(tester, inSheet(find.text("Income")));
      await enterAmount(tester, inSheet(find.text("20 RON")).last, "0");
      await tap(tester, inSheet(find.text("Done")));
      expect(find.text("Received 155 RON · back 5 RON · net 160 RON"), findsOneWidget);
      expect(find.text("More came back than was paid"), findsNothing);
      await tap(tester, button("Save Changes"));
      expect(find.byType(AddTransactionPage), findsNothing);
      Transaction back = (await rows(tester, db)).singleWhere((t) => t.amount == 5);
      expect((mainKeyOf(back), back.linkType), (wholeCompositeKey(bill), TransactionLinkType.refund));
      expect(await dbRun(tester, () => repairLinks(db)), isFalse);
      await dismissSnackbars(tester);
    });
  }

  testWidgets('Add Refund on a receipt that comes to an income starts with what was bought', (tester) async {
    late String receipt;
    FinanceDatabase db = await openPage(tester, (context, db) => openCompositeEditor(context, receipt), seed: (db) async {
      await addRow(db, "boots", -260, repeats: false);
      receipt = await addBill(db, repeats: false, items: [
        billItem("Groceries", -45, "phone"),
        billItem("Boots", 60, "games")
          ..linkedTransactionFk = "boots"
          ..linkType = TransactionLinkType.refund,
      ]);
    });
    await tap(tester, find.text("More Options"));
    await tap(tester, key("linked-add-refund"));
    expect(find.text("45 RON"), findsWidgets);
    expect(find.text("phone"), findsWidgets, reason: "the category of the groceries");
    await tap(tester, button("Done"));
    expect(find.text("Received 15 RON · back 45 RON · net 60 RON"), findsOneWidget);
    await tap(tester, button("Save Changes"));
    Transaction back = (await rows(tester, db)).singleWhere((t) => t.amount == 45);
    expect((mainKeyOf(back), back.categoryFk, back.income), (wholeCompositeKey(receipt), "phone", true));
    await dismissSnackbars(tester);
  });

  testWidgets('a refund of an income keeps its category, and can be turned around', (tester) async {
    FinanceDatabase db = await openPage(tester, (context, db) => openRow(context, db, "back"), seed: (db) async {
      await addRow(db, "salary", 3000, category: "phone", repeats: false, date: DateTime(2027, 1, 20));
      await addRow(db, "back", 50, category: "tv", repeats: false);
    });
    await tap(tester, find.text("More Options"));
    await tap(tester, key("linked-to-row"));
    // An income is listed, but it is no best match.
    expect(find.text("Earlier"), findsNothing, reason: "without a best match, there are no groups");
    await tap(tester, find.text("salary"));
    await tap(tester, key("link-confirm"));
    await tap(tester, find.text("Expense"));
    expect(find.text("Remove the link first"), findsNothing);
    await tap(tester, find.text("Income"));
    await tap(tester, button("Save Changes"));
    Transaction back = (await rows(tester, db)).singleWhere((t) => t.name == "back");
    expect((back.linkedTransactionFk, back.amount, back.categoryFk), ("salary", 50, "tv"));
    await dismissSnackbars(tester);
  });

  testWidgets('no new one is written without its link', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      for (String c in ["games", "fees"]) {
        await db.into(db.categories).insert(CategoriesCompanion.insert(categoryPk: Value(c), name: c, order: 1));
      }
      Transaction game = await addRow(db, "game", -480, repeats: false);
      Transaction fee(TransactionLinkType? type) => withLink(
          game.copyWith(transactionPk: "new", amount: -2, categoryFk: "fees"), type == null ? null : game, type);
      Transaction lent = game.copyWith(type: const Value(TransactionSpecialType.credit));
      CompositeDraft items(TransactionLinkType? type) => CompositeDraft(
            name: "",
            walletPk: "card",
            date: game.dateCreated,
            items: [
              for (String name in ["One", "Two"])
                type == null
                    ? billItem(name, -1, "fees")
                    : (billItem(name, -1, "fees")..linkTo(game, type)),
            ],
          );
      for ((Transaction, LinkedEdit) c in [
        (lent, LinkedEdit(row: fee(TransactionLinkType.fee), main: game)),
        (lent, LinkedEdit(row: fee(null), main: game, items: items(TransactionLinkType.fee))),
        (game, LinkedEdit(row: fee(null), main: game)),
        (game, LinkedEdit(row: fee(null), main: game, items: items(null))),
        (game, LinkedEdit(row: fee(TransactionLinkType.refund), main: game)),
      ]) {
        await expectLater(
            db.transaction(() =>
                (LinkedEdits()..put(c.$2)).save(db, c.$1, page: EditedMain(c.$1), accounts: const {})),
            throwsA(isA<LinkedEditError>()));
        expect(await db.select(db.transactions).get(), [game]);
      }
    });
  });

  testWidgets('a new refund of several items that loses them all belongs to the bill', (tester) async {
    late String bill;
    FinanceDatabase db = await openPage(tester, (context, db) => openCompositeEditor(context, bill),
        seed: (db) async => bill = (await saveComposite(db, unsavedBill()))!);
    await tap(tester, find.byIcon(Icons.more_vert_rounded));
    await tap(tester, find.text("Refund Items"));
    for (Transaction t in await dbRun(tester, () => itemsOf(db, bill))) {
      await tap(tester, key("link-candidate-" + t.transactionPk));
    }
    await tap(tester, key("refund-items-confirm"));
    for (String name in ["Plan", "TV"]) {
      await tap(tester, find.text(name));
      await tap(tester, inSheet(find.text("Delete Item")));
    }
    await tap(tester, button("Select Category"));
    expect(find.text("Transfer"), findsNothing, reason: "a side of a transfer is no refund");
    await tap(
        tester,
        find.descendant(
            of: find.ancestor(of: find.text("games").last, matching: find.byType(CategoryIcon)),
            matching: find.byType(Tappable)).first);
    await enterAmount(tester, button("Enter Amount"), "7");
    await tap(tester, button("Done"));
    expect(find.text("Paid 65 RON · back 7 RON · net 58 RON"), findsOneWidget);
    await tap(tester, button("Save Changes"));
    Transaction back = (await rows(tester, db)).singleWhere((t) => t.amount == 7);
    expect((mainKeyOf(back), back.linkType), (wholeCompositeKey(bill), TransactionLinkType.refund));
    await dismissSnackbars(tester);
  });

  testWidgets('an item of a receipt that comes to an income can be refunded, and the card adds that up', (tester) async {
    late String receipt;
    FinanceDatabase db = await openPage(tester, (context, db) => openCompositeEditor(context, receipt), seed: (db) async {
      await addRow(db, "boots", -260, repeats: false);
      // Groceries, and boots that were returned with them.
      receipt = await addBill(db, repeats: false, items: [
        billItem("Groceries", -45, "phone"),
        billItem("Boots", 60, "games")
          ..linkedTransactionFk = "boots"
          ..linkType = TransactionLinkType.refund,
      ]);
    });
    await tap(tester, find.text("Groceries"));
    await tap(tester, key("item-add-refund"));
    await enterAmount(tester, find.text("45 RON").last, "70");
    await tap(tester, button("Done"));
    expect(inSheet(find.text("Paid 45 RON · back 70 RON · net -25 RON")), findsOneWidget);
    expect(inSheet(find.text("More came back than was paid")), findsOneWidget);
    await tap(tester, inSheet(find.text("Done")));
    expect(find.text("Received 15 RON · back 70 RON · net 85 RON"), findsOneWidget);
    expect(find.text("More came back than was paid"), findsNothing);
    // The refund of an item stays with it, whatever the receipt comes to.
    await tap(tester, button("Save Changes"));
    Transaction groceries = (await dbRun(tester, () => itemsOf(db, receipt))).first;
    Transaction back = (await rows(tester, db)).singleWhere((t) => t.amount == 70);
    expect((back.linkedTransactionFk, back.linkType), (groceries.transactionPk, TransactionLinkType.refund));
    expect(await dbRun(tester, () => repairLinks(db)), isFalse);
    await dismissSnackbars(tester);
  });

  testWidgets('a transfer is saved with all of its fees and refunds, or not at all', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      for (String c in ["0", "fees"]) {
        await db.into(db.categories).insert(CategoriesCompanion.insert(categoryPk: Value(c), name: c, order: 1));
      }
      Future<void> save(String lastCategory) async => saveBalanceTransfer(
            legs: const BalanceTransferLegs(sourceAmount: -500, destinationAmount: 500),
            source: testAllWallets.indexedByPk["card"]!,
            destination: testAllWallets.indexedByPk["cash"]!,
            dateTime: DateTime(2027, 1, 10, 9),
            note: "",
            sourceTitle: "Savings",
            destinationTitle: "Savings",
            sourceFees: [
              const TransferFee(amount: 2, categoryPk: "fees"),
              TransferFee(amount: 3, categoryPk: lastCategory, type: TransactionLinkType.refund),
            ],
            destinationFees: const [TransferFee(amount: 1, categoryPk: "fees")],
          );
      // The category of the last one is gone.
      await expectLater(save("gone"), throwsA(anything));
      expect(await db.select(db.transactions).get(), isEmpty);

      await save("fees");
      List<Transaction> all = await db.select(db.transactions).get();
      Map<String, double> sides = {
        for (Transaction t in all)
          if (isTransferSide(t)) t.transactionPk: t.amount
      };
      expect({for (Transaction t in all) if (!isTransferSide(t)) (t.amount, sides[mainKeyOf(t)])},
          {(-2, -500), (3, -500), (-1, 500)});
    });
  });
}

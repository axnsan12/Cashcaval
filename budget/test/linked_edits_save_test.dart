import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/openTransaction.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/linkedEdits.dart';
import 'package:budget/struct/noteLabels.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/linkedEdits/linkedPage.dart';
import 'package:budget/widgets/linkedEdits/pageLinks.dart' show attachBoth;
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/transactionItems/pageItems.dart';
import 'package:budget/widgets/transactionLinksSection.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/linked_edits_harness.dart';
import 'helpers/scheduled_rows.dart';
import 'helpers/widget_harness.dart';

// What the save of a main transaction writes of the fees and refunds that its page holds
// (docs/features/repeating-receipts-and-fees.md §4.10): nothing is lost and nothing counts twice. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  setUpLinkedEdits();

  CompositeItemDraft backItem(String name, double amount, {String? to}) => billItem(name, amount, "games")
    ..linkedTransactionFk = to
    ..linkType = to == null ? null : TransactionLinkType.refund;

  Finder inCard(Finder finder) => find.descendant(of: find.byType(LinkedCard), matching: finder);
  Finder inSheet(Finder finder) => find.descendant(of: find.byType(CompositeItemSheet), matching: finder);

  Future<void> deleteItem(WidgetTester tester, String name) async {
    if (find.byType(CompositeItemSheet).evaluate().isEmpty) await tap(tester, find.text(name));
    await tap(tester, inSheet(find.text("Delete Item")));
  }

  testWidgets('a saved refund that loses its items on the page that the card opened is one plain refund', (tester) async {
    late String refund;
    FinanceDatabase db = await openPage(tester, (context, db) => openRow(context, db, "game"), seed: (db) async {
      await addRow(db, "game", -480, repeats: false);
      refund = (await saveComposite(
          db,
          CompositeDraft(name: "Phone bill", walletPk: "card", date: dueDay, total: 40, categoryPk: "games", items: [
            backItem("Goodwill", 30, to: "game"),
            backItem("Voucher", 10, to: "game"),
          ])))!;
    });
    await tap(tester, key("refund-row-" + wholeCompositeKey(refund)));
    await deleteItem(tester, "Goodwill");
    await deleteItem(tester, "Voucher");
    await tap(tester, button("Save Changes"));
    expect(find.text("Paid 480 RON · back 40 RON · net 440 RON"), findsOneWidget);
    await tap(tester, button("Save Changes"));
    List<Transaction> saved = await rows(tester, db);
    expect([for (Transaction t in saved) (t.name, t.amount, t.linkedTransactionFk, t.compositeFk)],
        [("game", -480, null, null), ("Phone bill", 40, "game", null)]);
    expect(await dbRun(tester, () => db.select(db.compositeTransactions).get()), isEmpty);
    await dismissSnackbars(tester);
  });

  testWidgets('no row gets the key of a whole itemized transaction', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      await db.into(db.categories).insert(CategoriesCompanion.insert(categoryPk: const Value("games"), name: "", order: 1));
      Transaction game = await addRow(db, "game", -480, repeats: false);
      await expectLater(db.createOrUpdateTransaction(game.copyWith(transactionPk: wholeCompositeKey("bill"))),
          throwsArgumentError);
    });
  });

  testWidgets('a save that fails because of a fee writes nothing, names the fee, and works afterwards', (tester) async {
    late TransactionCategory fees;
    FinanceDatabase db = await openPage(tester, (context, db) async {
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
    }, seed: (db) async => addRow(db, "game", -480, repeats: false));
    await tap(tester, find.text("More Options"));
    await tap(tester, key("linked-add-fee"));
    await enterAmount(tester, button("Enter Amount"), "2");
    await tap(tester, button("Done"));

    List<Transaction> before = await rows(tester, db);
    fees = await dbRun(tester, () => db.getCategoryInstance("fees"));
    await dbRun(tester, () => (db.delete(db.categories)..where((c) => c.categoryPk.equals("fees"))).go());
    await tap(tester, button("Save Changes"));
    expect(await rows(tester, db), before);
    // The message opens the fee, which asks for another category.
    await tap(tester, find.text("Fee · Category no longer exists"));
    expect(find.byType(AddTransactionPage, skipOffstage: false), findsNWidgets(2));
    expect(button("Select Category"), findsOneWidget);
    await discard(tester);
    expect(find.byType(LinkedCard), findsOneWidget);
    await dismissSnackbars(tester);

    await dbRun(tester, () => db.into(db.categories).insert(fees));
    await tap(tester, button("Save Changes"));
    expect(find.byType(AddTransactionPage), findsNothing, reason: "the transaction kept its own category");
    List<Transaction> saved = await rows(tester, db);
    String? receipt = saved.first.compositeFk;
    expect(receipt, isNotNull);
    expect({for (Transaction t in saved) (t.amount, t.compositeFk, t.linkedCompositeFk)},
        {(-400, receipt, null), (-80, receipt, null), (-2, null, receipt)});
    expect(saved.map((t) => t.transactionPk), contains("game"));
    await dismissSnackbars(tester);
  });

  testWidgets('money back for an item stays linked when the total goes the other way', (tester) async {
    late String salary, tax;
    FinanceDatabase db = await openPage(tester, (context, db) => openCompositeEditor(context, salary), seed: (db) async {
      salary = await addBill(db, repeats: false, items: [billItem("Pay", 3000, "phone"), billItem("Tax", -500, "tv")]);
      tax = (await itemsOf(db, salary)).last.transactionPk;
      await addRow(db, "tax back", 50, to: tax, type: TransactionLinkType.refund, repeats: false);
    });
    await tap(tester, button("Save Changes"));
    Transaction back = (await rows(tester, db)).singleWhere((t) => t.name == "tax back");
    expect((back.linkedTransactionFk, back.linkType), (tax, TransactionLinkType.refund));
    await dismissSnackbars(tester);
  });

  testWidgets('a part of a refund goes to the whole transaction when its item is deleted before the refund is opened',
      (tester) async {
    late String bill, refund;
    late List<Transaction> items;
    FinanceDatabase db = await openPage(tester, (context, db) => openCompositeEditor(context, bill), seed: (db) async {
      bill = await addBill(db, repeats: false, items: [
        billItem("Plan", -45, "phone"),
        billItem("TV", -20, "tv"),
        billItem("Phone", -10, "phone"),
      ]);
      items = await itemsOf(db, bill);
      refund = await addBill(db, repeats: false, items: [
        backItem("Plan back", 5, to: items[0].transactionPk),
        backItem("TV back", 3, to: items[1].transactionPk),
      ]);
    });
    await deleteItem(tester, "Plan");
    // The page of the refund saves it with the item, which goes with the save of the bill.
    await tap(tester, key("refund-row-" + wholeCompositeKey(refund)));
    await tap(tester, button("Save Changes"));
    await tap(tester, button("Save Changes"));
    expect([
      for (Transaction t in await dbRun(tester, () => itemsOf(db, refund))) (t.name, mainKeyOf(t))
    ], [
      ("Plan back", wholeCompositeKey(bill)),
      ("TV back", items[1].transactionPk),
    ]);
    await dismissSnackbars(tester);
  });

  // Opens the page of `row`, which the page of "game" holds as `edit` has it. The result comes with Done.
  Future<(FinanceDatabase, Future<LinkedEdit?> Function())> openHeld(
    WidgetTester tester,
    LinkedEdit Function(Transaction game) edit,
  ) async {
    late Future<LinkedEdit?> result;
    FinanceDatabase db = await openPage(tester, (context, db) async {
      Transaction game = await db.getTransactionFromPk("game");
      LinkedEdit held = edit(game);
      result = openHeldLinked(context, EditedMain(game), held);
    }, seed: (db) async => addRow(db, "game", -480, repeats: false));
    return (db, () => result);
  }

  Transaction feeOf(Transaction game) => withLink(
      game.copyWith(transactionPk: "new fee", name: "Card fee", amount: -2, categoryFk: "fees"),
      game,
      TransactionLinkType.fee);

  testWidgets('the photos of a scan wait on when the page is opened again', (tester) async {
    List<String> attached = [];
    var (_, result) = await openHeld(
        tester,
        (game) => LinkedEdit(
              row: feeOf(game),
              main: game,
              attach: (context, saved) async {
                attached.add(saved.transactionPk!);
                return true;
              },
            ));
    BuildContext context = tester.element(find.byType(AddTransactionPage));
    await tap(tester, button("Done"));
    LinkedEdit held = (await tester.runAsync<LinkedEdit?>(result))!;
    expect(await held.attach!(context, const CashcavalEntryRef(transactionPk: "saved")), isTrue);
    expect(attached, ["saved"]);
  });

  testWidgets('the photos of two scans are both attached, and a missing one shows', (tester) async {
    await tester.pumpWidget(const SizedBox());
    BuildContext context = tester.element(find.byType(SizedBox));
    List<String> attached = [];
    Future<bool> Function(BuildContext, CashcavalEntryRef) attach(String name, bool works) => (context, saved) async {
          attached.add(name);
          return works;
        };
    const CashcavalEntryRef saved = CashcavalEntryRef(transactionPk: "saved");
    expect(await attachBoth(attach("first", false), attach("second", true))!(context, saved), isFalse);
    expect(attached, ["first", "second"]);
    expect(await attachBoth(null, attach("second", true))!(context, saved), isTrue);
    expect(attachBoth(null, null), isNull);
  });

  testWidgets('deleting a receipt that only a part of belongs here asks first, and deletes it at once', (tester) async {
    FinanceDatabase db = await openPage(tester, (context, db) => openRow(context, db, "game"), seed: (db) async {
      await addRow(db, "game", -480, repeats: false);
      await addBill(db, repeats: false, items: [backItem("Groceries", -45), backItem("Jacket", 40, to: "game")]);
    });
    await tap(tester, inCard(find.text("Jacket")));
    await tap(tester, inSheet(find.text("Done")));
    await tap(tester, find.byTooltip("Delete transaction"));
    expect(find.text("Delete transaction with 2 items?"), findsOneWidget);
    await tap(tester, find.text("Delete"));
    expect(find.byType(LinkedCard), findsNothing);
    expect([for (Transaction t in await rows(tester, db)) t.name], ["game"]);
    await dismissSnackbars(tester);
  });

  for (bool itemized in [false, true]) {
    testWidgets('a new tag stays when a later change of it is discarded, on ${itemized ? "items" : "a plain fee"}',
        (tester) async {
      late NoteLabels labels;
      late LinkedEdit held;
      late Transaction main;
      var (db, _) = await openHeld(tester, (game) {
        main = game;
        TextEditingController note = TextEditingController();
        labels = NoteLabels(noteController: note, watchLabels: false)..setLabels(LabelKind.tag, const []);
        labels.createAndSelect(LabelKind.tag, "trip");
        return held = LinkedEdit(
          row: feeOf(game).copyWith(note: note.text),
          main: game,
          labels: itemized ? null : labels,
          items: !itemized
              ? null
              : (CompositeDraft(
                  name: "Card fee",
                  walletPk: "card",
                  date: game.dateCreated,
                  note: note.text,
                  tagPks: labels.selectedPks(LabelKind.tag),
                  unsavedLabels: labels.unsaved,
                  items: [
                    for (String name in ["One", "Two"])
                      billItem(name, -1, "fees")..linkTo(game, TransactionLinkType.fee),
                  ])),
        );
      });
      // The button that lists all tags comes before the chip.
      await tap(tester, find.text("#trip").last);
      expect(find.text("#trip"), findsNothing);
      await discard(tester);
      await dbRun(tester, () => (LinkedEdits()..put(held)).save(db, main, page: EditedMain(main), accounts: const {}));
      Tag tag = (await dbRun(tester, () => db.select(db.tags).get())).single;
      expect(tag.name, "trip");
      Set<String?> tagged = {
        for (TransactionToTagLink link in await dbRun(tester, () => db.select(db.transactionToTagLinks).get()))
          if (link.tagPk == tag.tagPk) link.transactionPk
      };
      expect(tagged, {
        for (Transaction t in await rows(tester, db))
          if (isLinked(t)) t.transactionPk
      });
      expect(tagged, hasLength(itemized ? 2 : 1));
    });
  }

  for (String later in ["nothing", "the tag is taken off", "the tag is renamed", "the tag is deleted"]) {
    testWidgets('a fee that waits has the tags of its note when it is saved, after $later', (tester) async {
      FinanceDatabase db = await openPage(tester, (context, db) => openRow(context, db, "game"), seed: (db) async {
        await addRow(db, "game", -480, repeats: false);
        await db.into(db.tags).insert(TagsCompanion.insert(tagPk: const Value("work"), name: "work", order: 0));
      });
      await tap(tester, find.text("More Options"));
      await tap(tester, key("linked-add-fee"));
      await enterAmount(tester, button("Enter Amount"), "2");
      Finder note = find.descendant(of: find.byType(TransactionNotesTextInput).last, matching: find.byType(EditableText));
      await tester.ensureVisible(note);
      // The caret stays behind the last word, which counts all the same.
      await tester.showKeyboard(note);
      await tester.enterText(note, "Card #work #trip");
      await settle(tester);
      await tap(tester, button("Done"));
      Future<TagLabel> work() async => TagLabel(await (db.select(db.tags)..where((t) => t.tagPk.equals("work"))).getSingle());
      if (later == "the tag is taken off") {
        await tap(tester, find.textContaining("Fee · "));
        await tap(tester, find.descendant(of: find.byType(AddTransactionPage).last, matching: find.text("#work")).last);
        await tap(tester, button("Done"));
      } else if (later == "the tag is renamed") {
        await dbRun(tester, () async => updateLabel(db, LabelKind.tag, await work(), const LabelChanges(name: "office")));
      } else if (later == "the tag is deleted") {
        await dbRun(tester, () async => deleteLabel(db, LabelKind.tag, await work()));
      }
      await tap(tester, button("Save Changes"));
      Transaction fee = (await rows(tester, db)).singleWhere(isFee);
      expect(fee.note, switch (later) {
        "the tag is taken off" => "Card #trip",
        "the tag is renamed" => "Card #office #trip",
        _ => "Card #work #trip",
      });
      List<(String, String)> tagged = await dbRun(tester, () async {
        Map<String, String> names = {for (Tag tag in await db.select(db.tags).get()) tag.tagPk: tag.name};
        return [
          for (TransactionToTagLink link in await db.select(db.transactionToTagLinks).get())
            if (link.transactionPk != null) (link.transactionPk!, names[link.tagPk] ?? "gone"),
        ];
      });
      expect(tagged, unorderedEquals([
        (fee.transactionPk, "trip"),
        if (later == "nothing") (fee.transactionPk, "work"),
        if (later == "the tag is renamed") (fee.transactionPk, "office"),
      ]));
      expect(await dbRun(tester, () => offWordsOfRow(db, fee.transactionPk)),
          later == "the tag is deleted" ? {"#work"} : isEmpty);
      await dismissSnackbars(tester);
    });
  }

  for (bool deletedHere in [true, false]) {
    testWidgets('the link goes when the main transaction is deleted ${deletedHere ? "on its page" : "elsewhere"}',
        (tester) async {
      FinanceDatabase db = await openPage(tester, (context, db) => openRow(context, db, "fee"), seed: (db) async {
        await addRow(db, "game", -480, repeats: false);
        await addRow(db, "fee", -2, category: "fees", to: "game", repeats: false);
      });
      await enterAmount(tester, find.text("2 RON").last, "3");
      if (deletedHere) {
        await tap(tester, key("linked-to-row"));
        await tap(tester, find.byTooltip("Delete transaction"));
        await tap(tester, find.text("Delete Only This"));
        expect(find.byType(AddTransactionPage), findsOneWidget);
        expect(key("linked-to-row").hitTestable(), findsNothing);
      } else {
        await dbRun(tester, () => (db.delete(db.transactions)..where((t) => t.transactionPk.equals("game"))).go());
      }
      await tap(tester, button("Save Changes"));
      Transaction fee = (await rows(tester, db)).single;
      expect((fee.amount, fee.linkedTransactionFk, fee.linkType), (-23, null, null));
      await dismissSnackbars(tester);
    });
  }

  testWidgets('a new refund of several items follows the bill without a question', (tester) async {
    late String bill;
    FinanceDatabase db = await openPage(tester, (context, db) => openCompositeEditor(context, bill),
        seed: (db) async => bill = await addBill(db, repeats: false, date: DateTime.now()));
    await tap(tester, find.byIcon(Icons.more_vert_rounded));
    await tap(tester, find.text("Refund Items"));
    for (Transaction t in await dbRun(tester, () => itemsOf(db, bill))) {
      await tap(tester, key("link-candidate-" + t.transactionPk));
    }
    await tap(tester, key("refund-items-confirm"));
    await tap(tester, button("Done"));
    await tap(tester, find.text("Upcoming"));
    await tap(tester, button("Save Changes"));
    expect(find.text("Update Linked Transactions?"), findsNothing);
    List<Transaction> saved = await rows(tester, db);
    expect(saved, hasLength(4));
    expect({for (Transaction t in saved) (t.type, t.paid)}, {(TransactionSpecialType.upcoming, false)});
    await dismissSnackbars(tester);
  });
}

import 'package:budget/database/placeholderTransaction.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/activityPage.dart';
import 'package:budget/struct/compositeSelection.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/entryCallbacks.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// Keep Total outside the editor: deleting an item of a receipt leaves the total, and restoring the item
// undoes the deletion. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  final DateTime march3 = DateTime(2026, 3, 3, 18, 20);

  CompositeItemDraft item(String name, double amount, String category,
          {List<String>? tags, double? quantity}) =>
      CompositeItemDraft(
        name: name,
        amount: amount,
        kind: amount > 0 ? CompositeItemKind.income : CompositeItemKind.expense,
        categoryPk: category,
        tagPks: tags,
        quantity: quantity,
        unitPrice: quantity == null ? null : amount.abs() / quantity,
      );

  // Saves a receipt and returns its key. Without a `total`, the total follows the items.
  // With `followsItems`, no category is chosen for it.
  Future<String> receipt(List<CompositeItemDraft> items,
          {double? total, bool followsItems = false}) async =>
      (await saveComposite(
          db,
          CompositeDraft(
              name: "Market", walletPk: "card", date: march3, total: total, items: items)
            ..setRootCategory(
                followsItems ? null : (categoryPk: "food", subCategoryPk: null))))!;

  // Bread, cheese and soap: 22.00.
  List<CompositeItemDraft> market() => [
        item("Bread", -4, "food"),
        item("Cheese", -12, "food", quantity: 2),
        item("Soap", -6, "home"),
      ];

  Future<double?> totalOf(String pk) async => (await (db.select(db.compositeTransactions)
            ..where((c) => c.compositePk.equals(pk)))
          .getSingle())
      .total;

  Future<List<(String, double)>> itemsIn(String pk) async =>
      [for (Transaction t in await itemsOf(db, pk)) (t.name, t.amount)];

  // The item `name`. The other side of a transfer item has the same name.
  Future<Transaction> row(String name) => (db.select(db.transactions)
        ..where((t) => t.name.equals(name) & t.compositeFk.isNotNull()))
      .getSingle();

  // Deletes the item `name` from the list and returns it as it was, with the popup's line.
  Future<(Transaction, PartialDelete)> delete(String name, {bool lowerTotal = false}) async {
    Transaction t = await row(name);
    CompositeSelection selection = await readSelection(db, [t]);
    PartialDelete line = (await partialDeletesOf(db, selection)).single;
    await deleteSelection(db, selection, lowerTotal: lowerTotal);
    return (t, line);
  }

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    recentlyDeletedTransactions = [];
    deletedAmountHolders = {};
    hiddenDeletions = {};
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    for (String w in ["card", "cash"]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(w), name: w, order: 0, currency: Value("ron")));
    }
    for (var (int order, String c) in ["0", "food", "home"].indexed) {
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value(c), name: c, order: order));
    }
    await db.into(db.tags).insert(
        TagsCompanion.insert(tagPk: Value("trip"), name: "trip", order: 0));
  });
  tearDown(() => db.close());

  group('deleting an item', () {
    test('leaves the total, and its amount becomes an item of the receipt\'s category', () async {
      String pk = await receipt(market(), total: -22);
      var (_, PartialDelete line) = await delete("Cheese");
      expect([line.count, line.amount, line.keptTotal, line.loweredTotal], [1, -12, -22, -10]);
      expect(await totalOf(pk), -22);
      expect(await itemsIn(pk), [("Bread", -4), ("Soap", -6), ("", -12)]);
      expect((await itemsOf(db, pk)).last.categoryFk, "food");
    });

    test('leaves a receipt that follows its items in the category it had', () async {
      // The bread and the cheese make it food, and the soap left would make it home.
      String pk = await receipt(market(), total: -22, followsItems: true);
      await delete("Cheese");
      expect((await itemsOf(db, pk)).last.categoryFk, "food");
      expect((await loadAllComposites(db)).categoryByComposite[pk]?.categoryPk, "food");
    });

    test('adds its amount to the rest when there is one', () async {
      String pk = await receipt([...market(), item("", -8, "home")], total: -30);
      await delete("Cheese");
      expect(await totalOf(pk), -30);
      expect(await itemsIn(pk), [("Bread", -4), ("Soap", -6), ("", -20)]);
    });

    test('lowers the total when asked to', () async {
      String pk = await receipt([...market(), item("", -8, "home")], total: -30);
      await delete("Cheese", lowerTotal: true);
      expect(await totalOf(pk), -18);
      expect(await itemsIn(pk), [("Bread", -4), ("Soap", -6), ("", -8)]);
    });

    test('changes a total that follows the items', () async {
      String pk = await receipt(market());
      var (_, PartialDelete line) = await delete("Cheese");
      expect([line.keptTotal, line.loweredTotal], [null, -10]);
      expect(await totalOf(pk), isNull);
      expect(await itemsIn(pk), [("Bread", -4), ("Soap", -6)]);
    });

    test('leaves the not itemized amount, alone or with other items', () async {
      String pk = await receipt([...market(), item("", -8, "home")], total: -30);
      Transaction rest = (await itemsOf(db, pk)).last;
      CompositeSelection alone = await readSelection(db, [rest]);
      PartialDelete line = (await partialDeletesOf(db, alone)).single;
      expect([line.count, line.amount, line.keptTotal], [0, 0, -30]);
      for (bool lowerTotal in [false, true]) {
        await deleteSelection(db, alone, lowerTotal: lowerTotal);
        expect(await totalOf(pk), -30);
        expect(await itemsIn(pk), hasLength(4));
      }
      CompositeSelection both = await readSelection(db, [await row("Bread"), rest]);
      line = (await partialDeletesOf(db, both)).single;
      expect([line.count, line.amount, line.keptTotal, line.loweredTotal], [1, -4, -30, -26]);
      await deleteSelection(db, both);
      expect(await itemsIn(pk), [("Cheese", -12), ("Soap", -6), ("", -12)]);
      expect((await itemsOf(db, pk)).last.transactionPk, rest.transactionPk);
    });

    test('of a receipt whose items are all selected deletes the receipt', () async {
      String pk = await receipt([...market(), item("", -8, "home")], total: -30);
      CompositeSelection all = await readSelection(db, await itemsOf(db, pk));
      expect(await partialDeletesOf(db, all), isEmpty);
      await deleteSelection(db, all);
      expect(await db.select(db.transactions).get(), isEmpty);
      expect(await db.select(db.compositeTransactions).get(), isEmpty);
    });

    test('without a name is an ordinary one while the total follows the items', () async {
      String pk = await receipt([...market(), item("", -8, "home")]);
      CompositeSelection selection = await readSelection(db, [(await itemsOf(db, pk)).last]);
      expect((await partialDeletesOf(db, selection)).single.count, 1);
      await deleteSelection(db, selection);
      expect(await itemsIn(pk), hasLength(3));
    });

    test('changes the total when the other items come to more', () async {
      // Without the discount the items are 22.00, more than the 20.00 paid.
      String pk = await receipt([...market(), item("Discount", 2, "food")], total: -20);
      var (_, PartialDelete line) = await delete("Discount");
      expect([line.keptTotal, line.loweredTotal], [null, -22]);
      expect(await totalOf(pk), -22);
    });

    test('takes a discount out of the rest, and drops a rest that comes to nothing', () async {
      String pk = await receipt(
          [...market(), item("Discount", 2, "food"), item("", -5, "home")], total: -25);
      await delete("Discount");
      expect(await itemsIn(pk),
          [("Bread", -4), ("Cheese", -12), ("Soap", -6), ("", -3)]);
      pk = await receipt([
        item("Rolls", -4, "food"),
        item("Cake", -6, "food"),
        item("Voucher", 5, "food"),
        item("", -5, "home"),
      ], total: -10);
      await delete("Voucher");
      expect(await totalOf(pk), -10);
      expect(await itemsIn(pk), [("Rolls", -4), ("Cake", -6)]);
    });

    test('keeps the tags that all items share on the amount it leaves', () async {
      String pk = await receipt([
        item("Bread", -4, "food", tags: ["trip"]),
        item("Cheese", -12, "food", tags: ["trip"]),
        item("Soap", -6, "home", tags: ["trip"]),
      ], total: -22);
      await delete("Cheese");
      CompositeDraft draft = (await loadCompositeDraft(db, pk))!;
      expect(draft.items, hasLength(3));
      expect(sharedTags(draft.items), ["trip"]);
    });

    test('that leaves only the rest makes one transaction of the whole total', () async {
      await receipt([item("Cheese", -12, "food"), item("", -8, "home")], total: -20);
      await delete("Cheese");
      Transaction left = await db.select(db.transactions).getSingle();
      expect([left.name, left.amount, left.compositeFk], ["Market", -20, null]);
    });

    test('through its category lowers the total, as the popup says', () async {
      String pk = await receipt([...market(), item("Sponge", -3, "home")], total: -25);
      await deleteItems(db, await itemPksInCategory(db, "food"),
          lowerTotal: true, alsoNotItemized: true);
      expect(await totalOf(pk), -9);
    });

    test('through its category takes the not itemized amount in that category too', () async {
      String pk = await receipt([...market(), item("", -8, "food"), item("Sponge", -3, "home")],
          total: -33);
      await deleteItems(db, await itemPksInCategory(db, "food"),
          lowerTotal: true, alsoNotItemized: true);
      expect(await itemsIn(pk), [("Soap", -6), ("Sponge", -3)]);
      expect(await totalOf(pk), -9);
    });
  });

  group('the not itemized amount', () {
    test('goes when the other items make up the total, and the activity log leaves it out',
        () async {
      String pk = await receipt([...market(), item("", -8, "home")], total: -30);
      CompositeDraft draft = (await loadCompositeDraft(db, pk))!;
      draft.items.first.amount = -12;
      applyKeepTotal(draft, 0);
      await saveComposite(db, draft);
      expect(await itemsIn(pk), [("Bread", -12), ("Cheese", -12), ("Soap", -6)]);
      expect(await totalOf(pk), -30);
      expect(await db.getAllDeleteLogs(), hasLength(1), reason: "the other devices delete it too");
      expect(await db.watchAllTransactionDeleteActivityLog().first, isEmpty);
      // Also after a restart.
      await saveRecentlyDeletedTransactions();
      hiddenDeletions = {};
      await loadRecentlyDeletedTransactions();
      expect(await db.watchAllTransactionDeleteActivityLog().first, isEmpty);
    });

    test('goes with Keep Total and comes back with it', () async {
      String pk = await receipt([...market(), item("", -8, "home")], total: -30);
      CompositeDraft draft = (await loadCompositeDraft(db, pk))!;
      KeptTotal before = stopKeepingTotal(draft)!;
      CompositeItemDraft held = before.held!.$1;
      expect([draft.total, draft.itemsSum, draft.items.length], [null, -22, 3]);
      // The cheese costs 1.00 more before Keep Total is on again.
      draft.items[1].amount = -13;
      keepTotalOf(draft, before: before);
      expect([draft.total, draft.itemsSum, held.amount], [-30, -30, -7]);
      expect(draft.items.last, held);
      // Items that come to more than the total set a new one.
      before = stopKeepingTotal(draft)!;
      draft.items[1].amount = -40;
      keepTotalOf(draft, before: before);
      expect([draft.total, held.amount, saveBlocker(draft)], [-50, 0, null]);
      await saveComposite(db, draft);
      expect(await itemsIn(pk), [("Bread", -4), ("Cheese", -40), ("Soap", -6)]);
    });

    CompositeDraft draftOf(double total, List<CompositeItemDraft> items) => CompositeDraft(
        walletPk: "card", date: march3, total: total, items: items, categoryPk: "food");

    test('that no item holds yet comes back with Keep Total too', () {
      CompositeDraft draft = draftOf(-30, market());
      KeptTotal before = stopKeepingTotal(draft)!;
      expect([draft.total, draft.notItemized], [null, 0]);
      keepTotalOf(draft, before: before);
      expect([draft.total, draft.notItemized], [-30, -8]);
    });

    test('of nothing brings no old total back', () {
      CompositeDraft draft = draftOf(-15, [item("Bread", -10, "food"), item("Soap", -5, "home")]);
      expect(stopKeepingTotal(draft), isNull);
      draft.items.first.amount = -8;
      keepTotalOf(draft);
      expect([draft.total, draft.notItemized], [-13, 0]);
    });

    for ((String, CompositeItemDraft Function()) own in [
      ("a note", () => item("", -5, "home")..note = "for the party"),
      ("a goal", () => item("", -5, "home")..objectiveFk = "goal"),
      ("a budget exclusion", () => item("", -5, "home")..budgetFksExclude = ["budget"]),
    ]) {
      test('stays without Keep Total and at nothing when it has ${own.$1}', () async {
        CompositeDraft draft = draftOf(-15, [item("Bread", -10, "food"), own.$2()]);
        expect(stopKeepingTotal(draft), isNull);
        expect(draft.items, hasLength(2));
        keepTotalOf(draft);
        draft.items.first.amount = -15;
        applyKeepTotal(draft, 0);
        String pk = (await saveComposite(db, draft))!;
        expect(await itemsIn(pk), [("Bread", -15), ("", 0)]);
      });
    }

    test('stays without Keep Total when another item has no name either', () {
      CompositeDraft draft = draftOf(-13, [item("", -8, "food"), item("", -5, "home")]);
      expect(stopKeepingTotal(draft), isNull);
      expect(draft.items, hasLength(2));
    });
  });

  group('restoring an item', () {
    test('undoes a deletion that left the total', () async {
      String pk = await receipt(market(), total: -22);
      var (Transaction cheese, _) = await delete("Cheese");
      await restoreDeletedTransaction(db, cheese);
      expect(await totalOf(pk), -22);
      expect(await itemsIn(pk), [("Bread", -4), ("Cheese", -12), ("Soap", -6)]);
      Transaction back = await row("Cheese");
      expect([back.transactionPk, back.quantity, back.unitPrice, back.categoryFk],
          [cheese.transactionPk, 2, 6, "food"]);
    });

    test('takes its amount back out of a rest that holds more', () async {
      String pk = await receipt([...market(), item("", -8, "home")], total: -30);
      var (Transaction cheese, _) = await delete("Cheese");
      await restoreDeletedTransaction(db, cheese);
      expect(await totalOf(pk), -30);
      expect(await itemsIn(pk),
          [("Bread", -4), ("Cheese", -12), ("Soap", -6), ("", -8)]);
    });

    test('raises a total that the deletion lowered', () async {
      String pk = await receipt([...market(), item("", -8, "home")], total: -30);
      var (Transaction cheese, _) = await delete("Cheese", lowerTotal: true);
      expect(await totalOf(pk), -18);
      await restoreDeletedTransaction(db, cheese);
      expect(await totalOf(pk), -30);
      expect(await itemsIn(pk),
          [("Bread", -4), ("Cheese", -12), ("Soap", -6), ("", -8)]);
    });

    test('follows the date and the account that the receipt has now', () async {
      String pk = await receipt(market());
      var (Transaction cheese, _) = await delete("Cheese");
      DateTime moved = DateTime(2026, 3, 9, 8);
      await saveComposite(db, (await loadCompositeDraft(db, pk))!
        ..date = moved
        ..walletPk = "cash"
        ..paid = false);
      await restoreDeletedTransaction(db, cheese);
      List<Transaction> items = await itemsOf(db, pk);
      expect(items.map((t) => t.compositeOrder), [0, 1, 2]);
      expect({for (Transaction t in items) (t.dateCreated, t.walletFk, t.paid)},
          {(moved, "cash", false)});
      expect(await repairComposites(db), isFalse);
    });

    test('whose receipt is gone makes it a plain transaction', () async {
      String pk = await receipt(market(), total: -22);
      Transaction cheese = await row("Cheese");
      await deleteComposite(db, pk);
      await restoreDeletedTransaction(db, cheese);
      Transaction back = await db.select(db.transactions).getSingle();
      expect([back.name, back.amount, back.compositeFk, back.quantity], ["Cheese", -12, null, null]);
    });

    test('that had the placeholder key gives it another one', () async {
      Transaction plain = (await row0(db)).copyWith(transactionPk: unsavedTransactionPk);
      await restoreDeletedTransaction(db, plain);
      expect(await db.tryGetTransactionFromPk(unsavedTransactionPk), isNull);
      expect(await db.select(db.transactions).get(), hasLength(2));
    });

    test('brings the amounts back after the receipt was edited', () async {
      String pk = await receipt(market(), total: -22);
      var (Transaction cheese, _) = await delete("Cheese");
      // The bread cost 1.00 more, which came out of the rest.
      CompositeDraft edited = (await loadCompositeDraft(db, pk))!;
      edited.items.first.amount = -5;
      applyKeepTotal(edited, 0);
      await saveComposite(db, edited);
      expect(await itemsIn(pk), [("Bread", -5), ("Soap", -6), ("", -11)]);
      await restoreDeletedTransaction(db, cheese);
      // The rest gives all it has, and the total grows by the 1.00 it lacks.
      expect(await itemsIn(pk), [("Bread", -5), ("Cheese", -12), ("Soap", -6)]);
      expect(await totalOf(pk), -23);
    });

    test('leaves no empty item when the total is no longer kept', () async {
      // The rest that took up the cheese stays without Keep Total, because the sponge has no name either.
      String pk = await receipt([...market(), item("", -3, "home", quantity: 1)], total: -25);
      var (Transaction cheese, _) = await delete("Cheese");
      CompositeDraft draft = (await loadCompositeDraft(db, pk))!;
      draft.items[2].quantity = null;
      expect(stopKeepingTotal(draft), isNull);
      await saveComposite(db, draft);
      expect((await itemsIn(pk)).last, ("", -12));
      await restoreDeletedTransaction(db, cheese);
      expect(await totalOf(pk), isNull);
      expect((await itemsIn(pk)).toSet(),
          {("Bread", -4.0), ("Cheese", -12.0), ("Soap", -6.0), ("", -3.0)});
      expect(await db.watchAllTransactionDeleteActivityLog().first
          .then((logs) => logs.where((l) => l.transaction?.name == "")), isEmpty);
    });

    test('raises the lowered total although a rest is large enough', () async {
      String pk = await receipt([...market(), item("", -20, "home")], total: -42);
      var (Transaction cheese, _) = await delete("Cheese", lowerTotal: true);
      await restoreDeletedTransaction(db, cheese);
      expect(await totalOf(pk), -42);
      expect((await itemsIn(pk)).last, ("", -20));
    });

    test('undoes the deletion of several items one by one, also after a restart', () async {
      String pk = await receipt(market(), total: -22);
      List<Transaction> gone = [await row("Bread"), await row("Cheese")];
      await deleteSelection(db, await readSelection(db, gone));
      expect(await itemsIn(pk), [("Soap", -6), ("", -16)]);
      await saveRecentlyDeletedTransactions();
      recentlyDeletedTransactions = [];
      deletedAmountHolders = {};
      await loadRecentlyDeletedTransactions();
      await restoreDeletedTransaction(db, gone.last);
      expect(await totalOf(pk), -22);
      expect((await itemsIn(pk)).toSet(), {("Cheese", -12.0), ("Soap", -6.0), ("", -4.0)});
      await restoreDeletedTransaction(db, gone.first);
      expect(await totalOf(pk), -22);
      expect((await itemsIn(pk)).toSet(),
          {("Bread", -4.0), ("Cheese", -12.0), ("Soap", -6.0)});
    });

    test('takes its amount out of the transaction that the receipt became', () async {
      await receipt([item("Cheese", -12, "food"), item("", -8, "home")], total: -20);
      var (Transaction cheese, _) = await delete("Cheese");
      await restoreDeletedTransaction(db, cheese);
      expect({for (Transaction t in await db.select(db.transactions).get()) (t.name, t.amount)},
          {("Market", -8.0), ("Cheese", -12.0)});
    });

    test('takes its amount out of the transaction that the receipt was merged into', () async {
      String pk = await receipt(market(), total: -22);
      Transaction cheese = await row("Cheese");
      await mergeComposite(db, pk, "food");
      await restoreDeletedTransaction(db, cheese);
      expect({for (Transaction t in await db.select(db.transactions).get()) (t.name, t.amount)},
          {("Market", -10.0), ("Cheese", -12.0)});
    });

    test('deleted by an older version takes its amount out of a rest that is large enough',
        () async {
      String pk = await receipt([...market(), item("", -8, "home")], total: -30);
      var (Transaction cheese, _) = await delete("Cheese");
      deletedAmountHolders = {};
      await restoreDeletedTransaction(db, cheese);
      expect(await totalOf(pk), -30);
      expect((await itemsIn(pk)).last, ("", -8));
    });

    test('that was deleted twice comes back as it was last', () async {
      String pk = await receipt(market(), total: -22);
      var (Transaction cheese, _) = await delete("Cheese");
      await restoreDeletedTransaction(db, cheese);
      CompositeDraft edited = (await loadCompositeDraft(db, pk))!;
      edited.items[1].name = "Old cheese";
      await saveComposite(db, edited);
      await delete("Old cheese");
      expect(getTransactionFromRecentlyDeleted(cheese.transactionPk)?.name, "Old cheese");
    });
  });

  group('a transfer item', () {
    Future<double> balance(String walletPk) async => sumOf([
          for (Transaction t in await db.select(db.transactions).get())
            if (t.walletFk == walletPk) t.amount
        ]);

    CompositeItemDraft cash() => CompositeItemDraft(
        name: "Cash back",
        amount: -20,
        kind: CompositeItemKind.transfer,
        transferWalletPk: "cash");

    for (bool fromLeg in [false, true]) {
      test('goes and comes back with its other side, from ${fromLeg ? "that side" : "the item"}',
          () async {
        String pk = await receipt([...market(), cash()], total: -42);
        Transaction transfer = await row("Cash back");
        Transaction leg = (await db.tryGetTransactionFromPk(transfer.pairedTransactionFk!))!;
        await deleteSelection(db, await readSelection(db, [fromLeg ? leg : transfer]));
        expect([await balance("card"), await balance("cash")], [-42, 0]);
        expect((await itemsIn(pk)).last, ("", -20));
        await restoreDeletedTransaction(db, fromLeg ? leg : transfer);
        expect([await balance("card"), await balance("cash")], [-42, 20]);
        expect((await itemsIn(pk)).last, ("Cash back", -20));
        Transaction back = await row("Cash back");
        expect([back.transactionPk, back.pairedTransactionFk],
            [transfer.transactionPk, leg.transactionPk]);
        expect(await db.getAllDeleteLogs().then((logs) => logs.where((l) =>
                [transfer.transactionPk, leg.transactionPk].contains(l.entryPk))),
            isEmpty);
        expect(await repairComposites(db), isFalse);
      });
    }

    test('whose other side is gone comes back for the editor to complete', () async {
      String pk = await receipt([...market(), cash()]);
      var (Transaction transfer, _) = await delete("Cash back");
      recentlyDeletedTransactions
          .removeWhere((e) => e.key == transfer.pairedTransactionFk);
      await restoreDeletedTransaction(db, transfer);
      expect((await row("Cash back")).compositeFk, pk);
      expect(await itemsOf(db, pk), hasLength(4));
    });
  });

  test('accounts and categories count the same while the total stays, and less when it is lowered',
      () async {
    Future<Map<String, double>> sums() async {
      Map<String, double> sums = {};
      for (Transaction t in await db.select(db.transactions).get()) {
        sums[t.walletFk] = sumOf([sums[t.walletFk] ?? 0, t.amount]);
        sums[t.categoryFk] = sumOf([sums[t.categoryFk] ?? 0, t.amount]);
      }
      return sums;
    }

    await receipt([...market(), item("", -8, "food")], total: -30);
    expect(await sums(), {"card": -30, "food": -24, "home": -6});
    await delete("Cheese");
    expect(await sums(), {"card": -30, "food": -24, "home": -6});
    await delete("Bread", lowerTotal: true);
    expect(await sums(), {"card": -26, "food": -20, "home": -6});
  });

  test('a refund of the deleted item belongs to the whole receipt from then on, also when the item is restored', () async {
    String pk = await receipt(market(), total: -22);
    Transaction cheese = await row("Cheese");
    String refund = (await addAsRefund(db, cheese.transactionPk, amount: 12))!;
    await delete("Cheese");
    Transaction left = (await db.tryGetTransactionFromPk(refund))!;
    expect([left.amount, mainKeyOf(left), left.linkType], [12, wholeCompositeKey(pk), TransactionLinkType.refund]);
    await restoreDeletedTransaction(db, cheese);
    expect((await row("Cheese")).amount, -12);
    expect(mainKeyOf((await db.tryGetTransactionFromPk(refund))!), wholeCompositeKey(pk));
    expect(await repairLinks(db), isFalse);
  });

  test('a bank row stays linked to the receipt, and to the transaction it becomes', () async {
    registerExternalEntryCallbacks(() => db);
    String pk = await receipt([...market(), item("", -8, "home")], total: -30);
    await db.into(db.externalMatchDecisions).insert(ExternalMatchDecisionsCompanion.insert(
        externalTransactionFk: "e1",
        externalAccountFk: "a",
        kind: ExternalDecisionKind.values.first,
        entryRef: Value(CashcavalEntryRef(compositePk: pk))));
    Future<ResolvedEntry?> linked() async => resolveEntry(
        db, (await db.select(db.externalMatchDecisions).getSingle()).entryRef!);
    await delete("Cheese");
    expect((await linked())?.total, -30);
    for (String name in ["Bread", "Soap"]) {
      await delete(name);
    }
    expect((await db.select(db.externalMatchDecisions).getSingle()).entryRef?.compositePk, isNull);
    expect((await linked())?.total, -30);
  });
}

// Stores a plain transaction and returns it.
Future<Transaction> row0(FinanceDatabase db) async {
  await db.into(db.transactions).insert(TransactionsCompanion.insert(
      name: "Coffee", amount: -3, note: "", categoryFk: "food", walletFk: Value("card")));
  return db.select(db.transactions).getSingle();
}

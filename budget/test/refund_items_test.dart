import 'package:budget/database/placeholderTransaction.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// Money back for several items of one receipt (L8), and links on receipt items surviving the
// receipt's save, merge and fold.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    await db.into(db.wallets).insert(WalletsCompanion.insert(
        walletPk: Value("card"), name: "Card", order: 0, currency: Value("usd")));
    int order = 0;
    for (String c in ["0", "clothing", "shoes", "home"]) {
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value(c), name: c, order: order++));
    }
  });
  tearDown(() => db.close());

  CompositeItemDraft bought(String name, double amount, String category) =>
      CompositeItemDraft(
          name: name, amount: amount, kind: CompositeItemKind.expense, categoryPk: category);

  // Saves the March 3 order: a shirt, jeans, boots and a lamp. Returns its items by name.
  Future<Map<String, Transaction>> order() async {
    String? pk = await saveComposite(
        db,
        CompositeDraft(name: "Online order", walletPk: "card", date: DateTime(2026, 3, 3), items: [
          bought("Shirt", -30, "clothing"),
          bought("Jeans", -50, "clothing"),
          bought("Boots", -90, "shoes"),
          bought("Lamp", -40, "home"),
        ]));
    return {for (Transaction t in await itemsOf(db, pk!)) t.name: t};
  }

  Future<double> spent(String category, DateTime start, DateTime end) async {
    List<TransactionWallet> wallets = await db.select(db.wallets).get();
    List<CategoryWithTotal> totals = await db
        .watchTotalSpentInEachCategoryInTimeRangeFromCategories(
          allWallets: AllWallets(
              list: wallets, indexedByPk: {for (var w in wallets) w.walletPk: w}),
          start: start,
          end: end,
          categoryFks: null,
          categoryFksExclude: null,
          budgetTransactionFilters: null,
          memberTransactionFilters: null,
          isIncome: false,
        )
        .first;
    return totals
        .where((t) => t.category.categoryPk == category)
        .fold<double>(0, (sum, t) => sum + t.total);
  }

  test('a new refund receipt has a linked item for each returned item, with what is still open',
      () async {
    Map<String, Transaction> items = await order();
    // 10.00 of the boots came back already.
    await addAsRefund(db, items["Boots"]!.transactionPk, amount: 10, date: DateTime(2026, 3, 20));
    CompositeDraft draft = await refundItemsDraft(
        db, [items["Jeans"]!, items["Boots"]!],
        name: "Online order");
    expect(draft.compositePk, isNull);
    expect(draft.total, isNull);
    expect(draft.walletPk, "card");
    expect(draft.name, "Online order");
    expect(
        draft.items.map((i) => [i.name, i.amount, i.kind, i.categoryPk, i.linkedTransactionFk]),
        [
          ["Jeans", 50, CompositeItemKind.income, "clothing", items["Jeans"]!.transactionPk],
          ["Boots", 80, CompositeItemKind.income, "shoes", items["Boots"]!.transactionPk],
        ]);
    expect(draft.items.every((i) => i.linkType == TransactionLinkType.refund), isTrue);

    draft.date = DateTime(2026, 4, 2);
    String? refundPk = await saveComposite(db, draft);
    List<Transaction> saved = await itemsOf(db, refundPk!);
    expect(saved.map((t) => [t.amount, t.linkedTransactionFk, t.linkType]), [
      [50, items["Jeans"]!.transactionPk, TransactionLinkType.refund],
      [80, items["Boots"]!.transactionPk, TransactionLinkType.refund],
    ]);
    // Counted with the purchase: March shows what was kept, April gains no spending or income.
    DateTime mar = DateTime(2026, 3, 1), endMar = DateTime(2026, 3, 31);
    expect(await spent("clothing", mar, endMar), closeTo(-30, 1e-9));
    expect(await spent("shoes", mar, endMar), closeTo(0, 1e-9));
    expect(await spent("home", mar, endMar), closeTo(-40, 1e-9));
    expect(await spent("clothing", DateTime(2026, 4, 1), DateTime(2026, 4, 30)), 0);
  });

  test('a second new refund of several items leaves the first one whole', () async {
    Map<String, Transaction> items = await order();
    List<String> refunds = [
      for (List<String> names in [["Shirt", "Jeans"], ["Boots", "Lamp"]])
        (await saveComposite(
            db,
            await refundItemsDraft(db, [for (String name in names) items[name]!],
                // What the add page makes for a new transaction.
                refund: Transaction(
                  transactionPk: unsavedTransactionPk,
                  name: "Return",
                  amount: 0,
                  note: "",
                  categoryFk: "clothing",
                  walletFk: "card",
                  dateCreated: DateTime(2026, 4, 2),
                  income: true,
                  paid: true,
                  skipPaid: false,
                ))))!,
    ];
    expect((await itemsOf(db, refunds[0])).map((t) => t.name), ["Shirt", "Jeans"]);
    expect((await itemsOf(db, refunds[1])).map((t) => t.name), ["Boots", "Lamp"]);
    expect(await db.tryGetTransactionFromPk(unsavedTransactionPk), isNull);
  });

  // Moves purchases to another category and their refunds after them, as a bulk edit does.
  Future<void> movePurchases(List<Transaction> rows, String categoryPk,
      {List<Transaction> selectedToo = const []}) async {
    List<Transaction> moved = [...rows, ...selectedToo];
    await db.moveTransactionsToCategory(moved, categoryPk, null, true);
    await moveToTargetsCategory(
      db,
      await linkedRowsOutOfStep(db, moved.map((t) => t.transactionPk),
          except: {for (Transaction t in moved) t.transactionPk}),
      movedAlready: moved,
    );
  }

  test('a refund receipt takes the category that all its items moved to', () async {
    Map<String, Transaction> items = await order();
    CompositeDraft draft =
        await refundItemsDraft(db, [items["Shirt"]!, items["Jeans"]!], name: "Return")
          ..setRootCategory((categoryPk: "clothing", subCategoryPk: null));
    String pk = (await saveComposite(db, draft))!;
    Future<String?> chosen() async => (await (db.select(db.compositeTransactions)
              ..where((c) => c.compositePk.equals(pk)))
            .getSingle())
        .categoryFk;

    await movePurchases([items["Shirt"]!], "home");
    expect((await itemsOf(db, pk)).map((t) => t.categoryFk), ["home", "clothing"]);
    expect(await chosen(), "clothing", reason: "an item stayed");

    await movePurchases([items["Shirt"]!, items["Jeans"]!], "shoes");
    expect((await itemsOf(db, pk)).map((t) => t.categoryFk), ["shoes", "shoes"]);
    expect(await chosen(), "shoes");

    // One item of the refund was selected with the purchases, the other follows its purchase.
    await movePurchases([items["Jeans"]!], "home", selectedToo: [(await itemsOf(db, pk)).first]);
    expect((await itemsOf(db, pk)).map((t) => t.categoryFk), ["home", "home"]);
    expect(await chosen(), "home");
  });

  test('splitting a refund keeps its amount; the part no item covers keeps the refund\'s key',
      () async {
    Map<String, Transaction> items = await order();
    await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value("credit"),
          name: "Return",
          amount: 75,
          note: "",
          categoryFk: "clothing",
          walletFk: Value("card"),
          dateCreated: Value(DateTime(2026, 4, 2)),
          income: Value(true),
          paid: Value(true),
        ));
    CompositeDraft draft = await refundItemsDraft(db, [items["Shirt"]!, items["Lamp"]!],
        refund: (await db.tryGetTransactionFromPk("credit"))!,
        type: TransactionLinkType.cashback);
    expect(draft.total, 75);
    expect(draft.adoptPk, "credit");
    expect(draft.notItemized, closeTo(5, 1e-9));
    String? pk = await saveComposite(db, draft);
    List<Transaction> saved = await itemsOf(db, pk!);
    expect(saved.map((t) => [t.name, t.amount, t.linkedTransactionFk, t.linkType]), [
      ["Shirt", 30, items["Shirt"]!.transactionPk, TransactionLinkType.cashback],
      ["Lamp", 40, items["Lamp"]!.transactionPk, TransactionLinkType.cashback],
      ["", 5, null, null],
    ]);
    expect(saved.last.transactionPk, "credit");
    expect(sumOf(saved.map((t) => t.amount)), 75);
  });

  test('a refund without an amount yet takes the items\' total', () async {
    Map<String, Transaction> items = await order();
    Transaction blank = Transaction(
      transactionPk: "new",
      name: "Return",
      amount: 0,
      note: "",
      categoryFk: "clothing",
      walletFk: "card",
      dateCreated: DateTime(2026, 4, 2),
      income: true,
      paid: true,
      skipPaid: false,
    );
    CompositeDraft draft =
        await refundItemsDraft(db, [items["Shirt"]!, items["Jeans"]!], refund: blank);
    expect(draft.total, isNull);
    expect(draft.itemsSum, 80);
  });

  test('editing a receipt keeps its items\' links, and drops one whose sign matches its purchase',
      () async {
    Map<String, Transaction> items = await order();
    CompositeDraft refund =
        await refundItemsDraft(db, [items["Jeans"]!, items["Boots"]!], name: "Return");
    String? pk = await saveComposite(db, refund);

    CompositeDraft loaded = (await loadCompositeDraft(db, pk!))!;
    expect(loaded.items.map((i) => i.linkedTransactionFk),
        [items["Jeans"]!.transactionPk, items["Boots"]!.transactionPk]);
    loaded.name = "Return, renamed";
    loaded.items.last
      ..kind = CompositeItemKind.expense
      ..amount = -80;
    await saveComposite(db, loaded);
    List<Transaction> saved = await itemsOf(db, pk);
    expect(saved.map((t) => t.linkedTransactionFk), [items["Jeans"]!.transactionPk, null]);
    expect(saved.map((t) => t.linkType), [TransactionLinkType.refund, null]);
  });

  test('folding items by category leaves linked items alone', () {
    List<CompositeItemDraft> folded = foldByCategory([
      CompositeItemDraft(name: "Jeans", amount: 50, kind: CompositeItemKind.income,
          categoryPk: "clothing", linkedTransactionFk: "jeans"),
      CompositeItemDraft(name: "Shirt", amount: 30, kind: CompositeItemKind.income,
          categoryPk: "clothing", linkedTransactionFk: "shirt"),
      CompositeItemDraft(name: "Belt", amount: 10, kind: CompositeItemKind.income,
          categoryPk: "clothing"),
      CompositeItemDraft(name: "Socks", amount: 5, kind: CompositeItemKind.income,
          categoryPk: "clothing"),
    ]);
    expect(folded.map((i) => [i.name, i.amount, i.linkedTransactionFk]), [
      ["Jeans", 50, "jeans"],
      ["Shirt", 30, "shirt"],
      ["", 15, null],
    ]);
  });

  test('merging a purchase receipt into one row keeps its refunds on that row', () async {
    Map<String, Transaction> items = await order();
    String? refundPk = await addAsRefund(db, items["Boots"]!.transactionPk, amount: 90);
    String survivor = await mergeComposite(db, items["Boots"]!.compositeFk!, "clothing") ?? "";
    expect((await db.tryGetTransactionFromPk(refundPk!))!.linkedTransactionFk, survivor);
    expect((await db.tryGetTransactionFromPk(survivor))!.amount, -210);
  });

  test('the picker\'s search finds a receipt\'s items by the receipt\'s name', () async {
    Map<String, Transaction> items = await order();
    Transaction back = Transaction(
      transactionPk: "back",
      name: "",
      amount: 50,
      note: "",
      categoryFk: "clothing",
      walletFk: "card",
      dateCreated: DateTime(2026, 4, 2),
      income: true,
      paid: true,
      skipPaid: false,
    );
    List<LinkCandidate> found = await linkCandidates(db, back, search: "online");
    expect(found.map((c) => c.transaction.transactionPk).toSet(),
        {for (Transaction t in items.values) t.transactionPk});
    expect(await linkCandidates(db, back, search: "bakery"), isEmpty);
  });

  test('a receipt\'s items that can get a refund come with what came back for each', () async {
    Map<String, Transaction> items = await order();
    await addAsRefund(db, items["Lamp"]!.transactionPk, amount: 15);
    List<LinkCandidate> refundable =
        await refundableItemsOf(db, items["Lamp"]!.compositeFk!);
    expect(refundable.map((c) => [c.transaction.name, c.amountBack]), [
      ["Shirt", 0],
      ["Jeans", 0],
      ["Boots", 0],
      ["Lamp", 15],
    ]);
    expect(appStateSettings["linkedCountWithOriginal"], isNot(false));
  });
}

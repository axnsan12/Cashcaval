import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeCategory.dart';
import 'package:budget/struct/compositeSelection.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// The category of a composite as a whole: which one it follows, what it is used for, and that it
// never counts an amount.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  final DateTime march3 = DateTime(2026, 3, 3, 18, 20);

  CategoryChoice choice(String categoryPk, [String? subCategoryPk]) =>
      (categoryPk: categoryPk, subCategoryPk: subCategoryPk);

  CompositeItemDraft item(String name, double amount, String category, {String? sub}) =>
      CompositeItemDraft(
        name: name,
        amount: amount,
        kind: amount > 0 ? CompositeItemKind.income : CompositeItemKind.expense,
        categoryPk: category,
        subCategoryPk: sub,
      );

  // −10.00 of groceries, −18.00 of household and −4.00 of groceries: household holds the most.
  CompositeDraft market({CategoryChoice? category, double? total}) => CompositeDraft(
        name: "Market",
        walletPk: "card",
        date: march3,
        total: total,
        items: [
          item("Cheese", -10, "groceries"),
          item("Towels", -18, "household"),
          item("Bread", -4, "groceries"),
        ],
      )..setRootCategory(category);

  Future<CompositeTransaction> header(String pk) => (db.select(db.compositeTransactions)
        ..where((c) => c.compositePk.equals(pk)))
      .getSingle();

  Future<CategoryChoice?> stored(String pk) async {
    CompositeTransaction c = await header(pk);
    return c.categoryFk == null ? null : choice(c.categoryFk!, c.subCategoryFk);
  }

  Future<TransactionCategory> category(String pk) => db.getCategoryInstance(pk);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card", "exchangeRatesByDate": false});
    db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
    global.database = db;
    for (String wallet in ["card", "pending"]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(wallet), name: wallet, order: 0, currency: Value("ron")));
    }
    int order = 0;
    for (String c in ["0", "groceries", "household", "travel", "salary"]) {
      await db.into(db.categories).insert(CategoriesCompanion.insert(
          categoryPk: Value(c), name: c, order: order++, income: Value(c == "salary")));
    }
    for ((String, String) sub in [
      ("dairy", "groceries"),
      ("fruit", "groceries"),
      ("flights", "travel"),
    ]) {
      await db.into(db.categories).insert(CategoriesCompanion.insert(
          categoryPk: Value(sub.$1),
          name: sub.$1,
          order: 0,
          mainCategoryPk: Value(sub.$2)));
    }
  });
  tearDown(() => db.close());

  group('largestCategory', () {
    test('adds up the amounts of each category', () {
      expect(largestCategory(categoryParts(market().items)), choice("household"));
      expect(
          largestCategory(categoryParts([
            item("Cheese", -10, "groceries"),
            item("Towels", -18, "household"),
            item("Bread", -9, "groceries"),
          ])),
          choice("groceries"));
      expect(largestCategory([]), isNull);
    });

    test('a tie goes to the category that comes first in the receipt', () {
      expect(
          largestCategory([(choice("household"), -5), (choice("groceries"), -5)]),
          choice("household"));
      expect(
          largestCategory([(choice("groceries"), -5), (choice("household"), -5)]),
          choice("groceries"));
      // 0.1 + 0.2 and 0.3 are a tie too.
      expect(
          largestCategory([
            (choice("household"), -0.3),
            (choice("groceries"), -0.1),
            (choice("groceries"), -0.2),
          ]),
          choice("household"));
    });

    test('a discount lowers its category', () {
      expect(
          largestCategory([
            (choice("groceries"), -20),
            (choice("household"), -15),
            (choice("groceries"), 8),
          ]),
          choice("household"));
    });

    test('a category that only gives money back never wins on a bill', () {
      // Returned bottles are worth more than any one category, and the receipt is still a purchase.
      expect(
          largestCategory([
            (choice("groceries"), -30),
            (choice("household"), -25),
            (choice("deposits"), 40),
          ]),
          choice("groceries"));
    });

    test('a refund receipt takes the category that gives the most back', () {
      expect(
          largestCategory([(choice("groceries"), 5), (choice("household"), 12)]),
          choice("household"));
      expect(
          largestCategory([(choice("groceries"), 5), (choice("household"), -5)]),
          choice("groceries"),
          reason: "a total of zero compares the sizes");
    });

    test('the subcategory comes along only when all parts share it', () {
      expect(
          largestCategory([
            (choice("groceries", "dairy"), -5),
            (choice("groceries", "dairy"), -7),
            (choice("household"), -3),
          ]),
          choice("groceries", "dairy"));
      expect(
          largestCategory([
            (choice("groceries", "dairy"), -5),
            (choice("groceries", "fruit"), -1),
          ]),
          choice("groceries"));
      expect(
          largestCategory(
              [(choice("groceries", "dairy"), -5), (choice("groceries"), -1)]),
          choice("groceries"));
    });
  });

  group('the draft', () {
    test('follows its items until a category is chosen, and transfers do not count', () {
      CompositeDraft draft = market();
      draft.items.add(CompositeItemDraft(
          amount: -200, kind: CompositeItemKind.transfer, transferWalletPk: "pending"));
      expect(draft.rootCategory, choice("household"));
      draft.items.add(item("Wine", -30, "groceries"));
      expect(draft.rootCategory, choice("groceries"));
      draft.setRootCategory(choice("travel", "flights"));
      expect(draft.rootCategory, choice("travel", "flights"));
      expect(draft.items.map((i) => i.categoryPk),
          ["groceries", "household", "groceries", null, "groceries"]);
    });

    test('what is not itemized is always in the category of the whole, also after a save', () async {
      CompositeDraft draft = market(total: -40, category: choice("travel"));
      String pk = (await saveComposite(db, draft))!;
      Future<List<String>> restCategories() async => [
            for (Transaction t in await itemsOf(db, pk))
              if (t.name == "") t.categoryFk
          ];
      expect(await restCategories(), ["travel"]);
      CompositeDraft edited = (await loadCompositeDraft(db, pk))!;
      takeOpenItemOut(edited);
      expect(edited.openItem, isNotNull);
      edited.setRootCategory(choice("household"));
      await saveComposite(db, edited);
      expect(await restCategories(), ["household"]);
    });

    test('an item without a name in another category stays an item', () async {
      // As an earlier version could save it.
      CompositeDraft draft = market(total: -40, category: choice("travel"));
      draft.items.add(item("", draft.notItemized, "groceries"));
      String pk = (await saveComposite(db, draft))!;
      CompositeDraft loaded = (await loadCompositeDraft(db, pk))!;
      takeOpenItemOut(loaded);
      expect((loaded.openItem, loaded.notItemized, loaded.items.length), (null, 0, draft.items.length));
    });

    test('the category follows the items with what was not itemized at the save', () async {
      CompositeDraft draft = market(total: -60);
      draft.items.add(item("", draft.notItemized, "groceries"));
      expect(draft.rootCategory, choice("groceries"));
      takeOpenItemOut(draft);
      expect((draft.openItem != null, draft.rootCategory), (true, choice("groceries")));
    });

    test('splitting a transaction gives its category to the composite', () async {
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value("shop"),
          name: "Shop",
          amount: -50,
          note: "",
          categoryFk: "groceries",
          subCategoryFk: Value("dairy"),
          walletFk: Value("card"),
          dateCreated: Value(march3)));
      CompositeDraft draft = draftFromTransaction(
          (await db.tryGetTransactionFromPk("shop"))!);
      expect(draft.rootCategory, choice("groceries", "dairy"));
      draft.items.add(item("Towels", -45, "household"));
      String pk = (await saveComposite(db, draft))!;
      // The larger item does not take the category away.
      expect(await stored(pk), choice("groceries", "dairy"));
      Transaction rest = (await db.tryGetTransactionFromPk("shop"))!;
      expect([rest.amount, rest.categoryFk, rest.subCategoryFk], [-5, "groceries", "dairy"]);
    });
  });

  group('saving', () {
    test('keeps the chosen category, and stores none for one that follows its items', () async {
      String chosen = (await saveComposite(db, market(category: choice("travel", "flights"))))!;
      String following = (await saveComposite(db, market()))!;
      expect(await stored(chosen), choice("travel", "flights"));
      expect(await stored(following), isNull);
      CompositeDraft loaded = (await loadCompositeDraft(db, chosen))!;
      expect(loaded.rootCategory, choice("travel", "flights"));
      loaded.setRootCategory(choice("groceries"));
      await saveComposite(db, loaded);
      expect(await stored(chosen), choice("groceries"));
      expect((await itemsOf(db, chosen)).map((t) => t.categoryFk),
          ["groceries", "household", "groceries"]);
    });

    test('a chosen category that is gone does not stop the save', () async {
      CompositeDraft draft = market(category: choice("deleted", "gone"));
      String pk = (await saveComposite(db, draft))!;
      expect(await stored(pk), isNull);
    });

    test('the list index shows the chosen category, or else the largest', () async {
      String chosen = (await saveComposite(db, market(category: choice("travel"))))!;
      String following = (await saveComposite(db, market()))!;
      AllComposites all = await loadAllComposites(db);
      expect(all.categoryByComposite[chosen]?.categoryPk, "travel");
      expect(all.categoryByComposite[following]?.categoryPk, "household");
    });

    test('merging takes the subcategory it is given', () async {
      String pk = (await saveComposite(db, market(category: choice("travel"))))!;
      String survivor = (await mergeComposite(db, pk, "groceries",
          subCategoryPk: Value("dairy")))!;
      Transaction merged = (await db.tryGetTransactionFromPk(survivor))!;
      expect([merged.categoryFk, merged.subCategoryFk, merged.amount], ["groceries", "dairy", -32]);
    });

    test('a copy keeps the category', () async {
      String pk = (await saveComposite(db, market(category: choice("travel", "flights"))))!;
      await duplicateCompositesOfSelection(
          db, await readSelection(db, await itemsOf(db, pk)));
      List<CompositeTransaction> all = await db.select(db.compositeTransactions).get();
      expect(all, hasLength(2));
      expect(all.map((c) => (c.categoryFk, c.subCategoryFk)).toSet(), {("travel", "flights")});
    });
  });

  group('totals, budgets and filters count the items only', () {
    Future<Map<String, double>> categoryTotals() async => {
          for (CategoryWithTotal c in await db
              .watchTotalSpentInEachCategoryInTimeRangeFromCategories(
                allWallets: await allWalletsOf(db),
                start: DateTime(2026, 3, 1),
                end: DateTime(2026, 3, 31),
                categoryFks: null,
                categoryFksExclude: null,
                budgetTransactionFilters: null,
                memberTransactionFilters: null,
              )
              .first)
            if (c.total != 0) c.category.categoryPk: c.total.abs()
        };

    Future<double> budget(String categoryPk) async => (await db
                .watchTotalOfBudget(
                  allWallets: await allWalletsOf(db),
                  start: DateTime(2026, 3, 1),
                  end: DateTime(2026, 3, 31),
                  categoryFks: [categoryPk],
                  categoryFksExclude: null,
                  budgetTransactionFilters: null,
                  memberTransactionFilters: null,
                )
                .first ??
            0)
        .abs();

    Future<Set<String>> listed({List<String>? categoryFks, String search = ""}) async =>
        (await db
                .getTransactionCategoryWithDay(null, null,
                    categoryFks: categoryFks,
                    search: search,
                    budgetTransactionFilters: null,
                    memberTransactionFilters: null)
                .first)
            .map((t) => t.transaction.name)
            .toSet();

    test('choosing a category changes no total', () async {
      String pk = (await saveComposite(db, market()))!;
      Map<String, double> before = await categoryTotals();
      expect(before, {"groceries": 14, "household": 18});
      for (CategoryChoice c in [choice("travel", "flights"), choice("groceries", "dairy")]) {
        CompositeDraft draft = (await loadCompositeDraft(db, pk))!..setRootCategory(c);
        await saveComposite(db, draft);
        expect(await categoryTotals(), before);
        expect(await budget("travel"), 0);
        expect(await budget("groceries"), 14);
      }
    });

    test('a category that only the composite has lists nothing', () async {
      await saveComposite(db, market(category: choice("travel")));
      expect(await listed(categoryFks: ["travel"]), isEmpty);
      expect(await listed(search: "travel"), isEmpty);
      expect(await listed(categoryFks: ["household"]), {"Towels"});
      expect(await listed(search: "household"), {"Towels"});
      expect(await listed(search: "market"), {"Cheese", "Towels", "Bread"});
    });
  });

  group('editing categories', () {
    test('deleting a category that only a composite has keeps the composite', () async {
      String pk = (await saveComposite(db, market(category: choice("travel", "flights"))))!;
      TransactionCategory travel = await category("travel");
      await db.deleteCategory(travel.categoryPk, travel.order);
      expect(await stored(pk), isNull);
      expect(await itemsOf(db, pk), hasLength(3));
      expect((await loadAllComposites(db)).categoryByComposite[pk]?.categoryPk, "household");
    });

    test('deleting a subcategory keeps the main category', () async {
      String pk = (await saveComposite(db, market(category: choice("travel", "flights"))))!;
      TransactionCategory flights = await category("flights");
      await db.deleteCategory(flights.categoryPk, flights.order);
      expect(await stored(pk), choice("travel"));
    });

    test('merging a category moves the composite, with its subcategory', () async {
      String pk = (await saveComposite(db, market(category: choice("travel", "flights"))))!;
      await db.mergeAndDeleteCategory(await category("travel"), await category("household"));
      expect(await stored(pk), choice("household", "flights"));
      expect((await category("flights")).mainCategoryPk, "household");
    });

    test('merging a subcategory moves the composite', () async {
      String pk = (await saveComposite(db, market(category: choice("groceries", "dairy"))))!;
      await db.mergeAndDeleteSubCategory(await category("dairy"), await category("fruit"));
      expect(await stored(pk), choice("groceries", "fruit"));
    });

    test('a category that becomes a subcategory, and one that stops being one', () async {
      String pk = (await saveComposite(db, market(category: choice("travel"))))!;
      await db.makeMainCategoryIntoSubcategory(
          await category("travel"), await category("household"));
      expect(await stored(pk), choice("household", "travel"));
      await db.makeSubcategoryIntoMainCategory(await category("travel"));
      expect(await stored(pk), choice("travel"));
    });

    test('a bulk change of every item moves a chosen category, and part of them does not',
        () async {
      String chosen = (await saveComposite(db, market(category: choice("groceries"))))!;
      String following = (await saveComposite(db, market()))!;
      List<Transaction> items = await itemsOf(db, chosen);
      await setCategoryOfWholeComposites(db, items.take(2).toList(), choice("travel"));
      expect(await stored(chosen), choice("groceries"));
      await setCategoryOfWholeComposites(
          db, [...items, ...await itemsOf(db, following)], choice("travel", "flights"));
      expect(await stored(chosen), choice("travel", "flights"));
      expect(await stored(following), isNull);
    });

    test('a bulk change of the part that is not itemized moves the category of the whole', () async {
      for (CategoryChoice? chosen in [choice("groceries"), null]) {
        CompositeDraft draft = CompositeDraft(name: "Market", walletPk: "card", date: march3, total: -60, items: [
          item("Towels", -18, "household"),
          item("", -42, "groceries"),
        ])..setRootCategory(chosen);
        String pk = (await saveComposite(db, draft))!;
        List<Transaction> open = [(await itemsOf(db, pk)).firstWhere((t) => t.name == "")];
        await db.moveTransactionsToCategory(open, "travel", "flights", false);
        await setCategoryOfWholeComposites(db, open, choice("travel", "flights"));
        expect(await stored(pk), choice("travel", "flights"));
        CompositeDraft loaded = (await loadCompositeDraft(db, pk))!;
        takeOpenItemOut(loaded);
        expect((loaded.items.single.name, loaded.notItemized), ("Towels", -42));
        // Another item moves alone.
        List<Transaction> named = [(await itemsOf(db, pk)).firstWhere((t) => t.name == "Towels")];
        await db.moveTransactionsToCategory(named, "groceries", null, true);
        await setCategoryOfWholeComposites(db, named, choice("groceries"));
        expect(await stored(pk), choice("travel", "flights"));
      }
    });

    test('a subcategory given as the main category is saved under its main one', () async {
      String pk = (await saveComposite(
          db,
          CompositeDraft(name: "Market", walletPk: "card", date: march3, items: [
            item("Cheese", -10, "dairy"),
            item("Apples", -3, "groceries", sub: "fruit"),
            item("Towels", -18, "household"),
          ])..setRootCategory(choice("flights"))))!;
      List<(String, String?)> expected = [
        ("groceries", "dairy"),
        ("groceries", "fruit"),
        ("household", null),
      ];
      expect((await itemsOf(db, pk)).map((t) => (t.categoryFk, t.subCategoryFk)), expected);
      expect(await stored(pk), choice("travel", "flights"));
      // The clean-up at the start deletes rows without a main category.
      await db.deleteWanderingTransactions();
      expect((await itemsOf(db, pk)).map((t) => (t.categoryFk, t.subCategoryFk)), expected);
    });

    test('the clean-up at the start keeps a row whose main category is a subcategory', () async {
      String pk = (await saveComposite(db, market()))!;
      Future<void> put(String name, String categoryPk) =>
          (db.update(db.transactions)..where((t) => t.name.equals(name)))
              .write(TransactionsCompanion(categoryFk: Value(categoryPk)));
      await put("Cheese", "dairy");
      await put("Bread", "gone");
      await db.deleteWanderingTransactions();
      expect((await itemsOf(db, pk)).map((t) => (t.name, t.categoryFk, t.subCategoryFk)),
          [("Cheese", "groceries", "dairy"), ("Towels", "household", null)]);
    });

    test('the repair drops a category that is gone and moves one that became a subcategory',
        () async {
      String gone = (await saveComposite(db, market(category: choice("travel", "flights"))))!;
      String moved = (await saveComposite(db, market(category: choice("groceries", "dairy"))))!;
      String fine = (await saveComposite(db, market(category: choice("household"))))!;
      expect(await repairComposites(db), isFalse);
      await (db.delete(db.categories)..where((c) => c.categoryPk.isIn(["travel", "flights"]))).go();
      await (db.update(db.categories)..where((c) => c.categoryPk.equals("groceries")))
          .write(const CategoriesCompanion(mainCategoryPk: Value("household")));
      expect(await repairComposites(db), isTrue);
      expect(await stored(gone), isNull);
      expect(await stored(moved), choice("household", "groceries"));
      expect(await stored(fine), choice("household"));
      expect(await repairComposites(db), isFalse);
    });
  });
}

Future<AllWallets> allWalletsOf(FinanceDatabase db) async {
  List<TransactionWallet> wallets = await db.select(db.wallets).get();
  return AllWallets(
      list: wallets, indexedByPk: {for (var w in wallets) w.walletPk: w});
}

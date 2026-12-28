import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/transactionItems.dart';
import 'package:budget/struct/transactionLinks.dart' show isWholeComposite;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

// The items of a transaction while a page edits them. No page and no saved transaction is needed.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  CompositeItemDraft item(String name, double amount,
          {String category = "food",
          String? goal,
          String? link,
          List<String>? tags,
          List<String>? people,
          String? budget}) =>
      CompositeItemDraft(
        name: name,
        amount: amount,
        kind: amount > 0 ? CompositeItemKind.income : CompositeItemKind.expense,
        categoryPk: category,
        objectiveFk: goal,
        manualBudgetFk: budget,
        linkedTransactionFk: link,
        linkType: link == null ? null : TransactionLinkType.refund,
        tagPks: tags,
        personPks: people,
      );

  CompositeItemDraft transfer(double amount) => CompositeItemDraft(
      amount: amount, kind: CompositeItemKind.transfer, transferWalletPk: "pending");

  // The items of a page, and how often it was told about a change.
  late TransactionItems items;
  late int changes;
  CompositeDraft edit(List<CompositeItemDraft> list, {double? total, String? category}) {
    CompositeDraft draft = CompositeDraft(
      walletPk: "card",
      date: DateTime(2026, 6, 1, 12),
      total: total,
      categoryPk: category,
      items: list,
    );
    items = TransactionItems(draft)..addListener(() => changes++);
    changes = 0;
    return draft;
  }

  List<(String, double)> amounts() =>
      [for (CompositeItemDraft i in items.draft.items) (i.name, i.amount)];

  group('the total', () {
    test('keeps its direction when another amount is typed, and the rest takes the difference', () {
      CompositeDraft draft = edit([item("Milk", -6.4), item("", -77.8)], total: -84.2);
      items.setTotal(90);
      expect(items.total, -90);
      expect(draft.ownTotal, -90);
      expect(amounts(), [("Milk", -6.4), ("", -83.6)]);
      expect(changes, 1);
    });

    test('a typed total of income items is income', () {
      edit([item("Salary", 100)]);
      items.setTotal(120);
      expect(items.total, 120);
      expect(items.draft.notItemized, 20);
    });

    test('follows the items without Keep Total, and comes back with the rest at its place', () {
      edit([item("Milk", -6.4), item("", -70.9), item("Soap", -6.9)], total: -84.2);
      items.setKeepTotal(false);
      expect(items.total, closeTo(-13.3, 1e-9));
      expect(amounts(), [("Milk", -6.4), ("Soap", -6.9)]);

      items.add(item("Bread", -10));
      expect(items.total, closeTo(-23.3, 1e-9));
      expect(items.rest, isNull);

      items.setKeepTotal(true);
      expect(items.total, -84.2);
      expect(amounts(), [("Milk", -6.4), ("", -60.9), ("Soap", -6.9), ("Bread", -10.0)]);
      expect(items.rest!.amount, -60.9);
      expect(changes, 3);
    });

    test('is what the items come to when Keep Total is turned on without an open amount before', () {
      edit([item("Milk", -6.4), item("Cheese", -77.8)], total: -84.2);
      items
        ..setKeepTotal(false)
        ..add(item("Bread", -10))
        ..setKeepTotal(true);
      expect(items.total, closeTo(-94.2, 1e-9));
      expect(items.draft.notItemized, 0);
    });
  });

  group('changes of the list', () {
    test('the rest takes up an item that is added, changed or removed', () {
      edit([item("", -84.2)], total: -84.2);
      items.add(item("Milk", -6.4));
      expect(amounts(), [("", -77.8), ("Milk", -6.4)]);
      items.replace(1, item("Milk", -4.2));
      expect(amounts(), [("", -80.0), ("Milk", -4.2)]);
      items.removeAt(1);
      expect(amounts(), [("", -84.2)]);
      expect(changes, 3);
    });

    test('what every item had goes to the next one after the last item is removed', () async {
      CompositeDraft draft = edit([item("Milk", -6.4, goal: "trip", tags: ["weekly"], people: ["ana"])]);
      items.removeAt(0);
      expect(draft.items, isEmpty);
      expect(items.tagPks, ["weekly"]);
      expect(items.personPks, ["ana"]);
      expect(goalAndBudgetsOfNewItem(draft).objectiveFk, "trip");
    });

    test('an item is at the given place after a move', () {
      edit([item("a", -1), item("b", -2), item("c", -3)]);
      items.move(0, 2);
      expect([for ((String, double) i in amounts()) i.$1], ["b", "c", "a"]);
      items.move(2, 0);
      expect([for ((String, double) i in amounts()) i.$1], ["a", "b", "c"]);
    });
  });

  group('a new item', () {
    late FinanceDatabase db;
    setUp(() async {
      db = FinanceDatabase(NativeDatabase.memory());
      for ((String, bool) c in [("food", false), ("salary", true)]) {
        await db.into(db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value(c.$1), name: c.$1, order: 0, income: Value(c.$2)));
      }
    });
    tearDown(() => db.close());

    test('starts with what the total lacks, and with what all items share', () async {
      edit([
        item("Milk", -6.4, goal: "trip", tags: ["weekly", "gift"]),
        item("Soap", -6.9, goal: "trip", tags: ["weekly"]),
      ], total: -84.2)
          .newItemTagPks = ["weekly", "own of the open amount"];
      CompositeItemDraft added = await items.newItem(db);
      expect(added.amount, closeTo(-70.9, 1e-9));
      expect(added.kind, CompositeItemKind.expense);
      expect(added.categoryPk, "food");
      expect(added.tagPks, ["weekly"]);
      expect(added.objectiveFk, "trip");
      // It joins the items only when the user takes it over.
      expect(items.draft.items, hasLength(2));
      expect(changes, 0);
    });

    test('takes its kind from the category when the total lacks nothing', () async {
      edit([], category: "salary");
      expect((await items.newItem(db)).kind, CompositeItemKind.income);
      edit([], category: "food");
      expect((await items.newItem(db)).kind, CompositeItemKind.expense);
      edit([]);
      CompositeItemDraft bare = await items.newItem(db);
      expect((bare.kind, bare.categoryPk, bare.amount), (CompositeItemKind.expense, null, 0));
    });

    test('is income when the total lacks income, also in an expense category', () async {
      edit([], total: 50, category: "food");
      CompositeItemDraft added = await items.newItem(db);
      expect((added.kind, added.amount), (CompositeItemKind.income, 50));
    });
  });

  test('tags and people wait for the first item, and go on every item afterwards', () {
    CompositeDraft draft = edit([]);
    items.setLabels(tagPks: ["weekly"], personPks: ["ana"]);
    expect(draft.newItemTagPks, ["weekly"]);
    expect(draft.newItemPersonPks, ["ana"]);

    draft = edit([item("Milk", -1, tags: ["own"]), item("Soap", -2)]);
    items.setLabels(tagPks: ["weekly"], personPks: ["ana"]);
    expect(draft.items.first.tagPks, ["own", "weekly"]);
    expect(items.tagPks, ["weekly"]);
    expect(items.personPks, ["ana"]);
    items.setLabels(tagPks: [], personPks: []);
    expect(draft.items.first.tagPks, ["own"]);
    expect(items.personPks, isEmpty);
    expect(changes, 2);
  });

  group('links', () {
    Transaction purchase(String pk) => Transaction(
          transactionPk: pk,
          name: "Headphones",
          amount: -100,
          note: "",
          categoryFk: "food",
          walletFk: "card",
          dateCreated: DateTime(2026, 5, 1),
          income: false,
          paid: true,
          skipPaid: false,
        );

    test('a link of the whole transaction leaves transfers out', () {
      CompositeDraft draft = edit([item("a", 10), item("b", 20), transfer(-5)]);
      expect(items.sharedMainKey, isNull);
      expect(items.sharedLinkType, isNull);

      items.linkAll(purchase("one"), TransactionLinkType.cashback);
      expect(items.sharedMainKey, "one");
      expect(items.sharedLinkType, TransactionLinkType.cashback);
      expect(draft.items.last.mainKey, isNull);

      items.linkAll(null, null);
      expect(items.sharedMainKey, isNull);
      expect(draft.items.map((i) => i.linkType), everyElement(isNull));
    });

    test('an item with a link of its own keeps it', () {
      CompositeDraft draft = edit([item("a", 10, link: "other"), item("b", 20)]);
      expect(items.sharedMainKey, isNull);
      items.linkAll(purchase("one"), TransactionLinkType.refund);
      expect(draft.items.map((i) => i.mainKey), ["other", "one"]);
      expect(items.sharedMainKey, isNull);
    });
  });

  test('categories that are gone leave the draft without telling the page, which is building', () {
    CompositeDraft draft = edit([item("Milk", -6.4, category: "food")], total: -84.2, category: "gone");
    items.setRestCategory((categoryPk: "home", subCategoryPk: "garden"));
    expect((draft.restCategoryPk, draft.restSubCategoryPk), ("home", "garden"));
    expect(changes, 1);

    items.dropDeletedCategories({"food", "home"});
    expect(draft.categoryPk, isNull);
    expect(draft.rootCategory?.categoryPk, "home");
    expect(draft.restCategoryPk, "home");

    items.dropDeletedCategories({"food"});
    expect((draft.restCategoryPk, draft.restSubCategoryPk), (null, null));
    expect(draft.rootCategory?.categoryPk, "food");
    expect(changes, 1);
  });

  // The tables of docs/features/transaction-editor.md §5.
  group('what the page sets for all items', () {
    CompositeItemDraft milk({String? budget, List<String>? tags}) =>
        item("Milk", -10, budget: budget, tags: tags);
    CompositeItemDraft skis({String? budget, List<String>? tags}) =>
        item("Skis", -90, budget: budget, tags: tags);
    List<String?> budgets() => [for (CompositeItemDraft i in items.draft.items) i.manualBudgetFk];
    List<List<String>> tags() => [for (CompositeItemDraft i in items.draft.items) i.tagPks];
    late FinanceDatabase db;
    setUp(() => db = FinanceDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('a budget goes on every item', () {
      edit([milk(), skis()]);
      expect(items.budget, (pk: null, mixed: false));
      items.setBudget("ski");
      expect(budgets(), ["ski", "ski"]);
      expect(items.budget, (pk: "ski", mixed: false));
    });

    test('an item that leaves the budget leaves nothing selected', () {
      edit([milk(budget: "ski"), skis(budget: "ski")]);
      items.replace(0, milk());
      expect(budgets(), [null, "ski"]);
      expect(items.budget, (pk: null, mixed: true));
    });

    test('a new item has no budget while they differ', () async {
      edit([milk(), skis(budget: "ski")]);
      expect((await items.newItem(db)).manualBudgetFk, isNull);
      edit([milk(budget: "ski"), skis(budget: "ski")]);
      expect((await items.newItem(db)).manualBudgetFk, "ski");
    });

    test('No Budget and another budget replace what items have', () {
      edit([milk(), skis(budget: "ski")]);
      items.setBudget(null);
      expect(budgets(), [null, null]);
      edit([milk(budget: "home"), skis(budget: "ski")]);
      items.setBudget("ski");
      expect(budgets(), ["ski", "ski"]);
    });

    test('a tag comes on and off every item, and the other tags of an item stay', () {
      edit([milk(tags: ["weekly"]), skis(tags: ["weekly", "gift"])]);
      expect(items.tagPks, ["weekly"]);
      items.setLabels(tagPks: ["weekly", "work"], personPks: []);
      expect(tags(), [["weekly", "work"], ["weekly", "gift", "work"]]);

      edit([milk(tags: ["weekly"]), skis(tags: ["weekly", "gift"])]);
      items.setLabels(tagPks: ["weekly", "gift"], personPks: []);
      items.setLabels(tagPks: ["weekly"], personPks: []);
      expect(tags(), [["weekly"], ["weekly"]]);
    });

    test('excluded budgets are set one by one, like tags', () {
      edit([milk(), skis()..budgetFksExclude = ["food"]]);
      expect(items.excludedBudgetPks, isEmpty);
      items.setExcludedBudgets(["home"]);
      expect([for (CompositeItemDraft i in items.draft.items) i.budgetFksExclude], [
        ["home"],
        ["food", "home"],
      ]);
      items.setExcludedBudgets([]);
      expect([for (CompositeItemDraft i in items.draft.items) i.budgetFksExclude], [
        null,
        ["food"],
      ]);
    });

    test('a transfer gets tags, and no budget and no goal', () {
      CompositeDraft draft = edit([milk(), transfer(-5)]);
      items
        ..setBudget("ski")
        ..setGoal("trip")
        ..setLabels(tagPks: ["work"], personPks: ["ana"]);
      expect((draft.items.last.manualBudgetFk, draft.items.last.objectiveFk), (null, null));
      expect(draft.items.last.tagPks, ["work"]);
      expect(items.budget, (pk: "ski", mixed: false));
      expect(items.goal, (pk: "trip", mixed: false));
    });

    test('the amount that is not itemized yet counts like an item', () {
      CompositeDraft draft = edit([milk(budget: "ski")], total: -100)
        ..newItemGoalAndBudgets =
            (objectiveFk: null, manualBudgetFk: "ski", budgetFksExclude: null);
      expect(items.budget, (pk: "ski", mixed: false));
      items.replace(0, milk());
      expect(items.budget, (pk: null, mixed: true));

      items.setBudget("home");
      items.setLabels(tagPks: ["work"], personPks: []);
      expect(draft.newItemGoalAndBudgets?.manualBudgetFk, "home");
      expect(draft.newItemTagPks, ["work"]);
      expect(items.tagPks, ["work"]);
    });

    test('an amount that a removed item leaves open has what all items shared', () {
      CompositeDraft draft = edit([milk(budget: "ski", tags: ["work"]), skis(budget: "ski", tags: ["work", "gift"])],
          total: -100)
        // Left over from a split, before both items got another budget.
        ..newItemGoalAndBudgets =
            (objectiveFk: "old", manualBudgetFk: "old", budgetFksExclude: null)
        ..newItemTagPks = ["old"];
      items.removeAt(1);
      expect(draft.newItemGoalAndBudgets,
          (objectiveFk: null, manualBudgetFk: "ski", budgetFksExclude: null));
      expect(draft.newItemTagPks, ["work"]);
    });
  });

  group('Expense and Income', () {
    test('turning around changes every sign, and a second time gives the first state back', () {
      CompositeDraft draft = edit([item("Bread", -10), item("Discount", 2)]);
      String before = draftSignature(draft);
      expect(items.income, isFalse);
      items.turnAround();
      expect(amounts(), [("Bread", 10.0), ("Discount", -2.0)]);
      expect([for (CompositeItemDraft i in draft.items) i.kind],
          [CompositeItemKind.income, CompositeItemKind.expense]);
      expect((items.total, items.income), (8, true));
      items.turnAround();
      expect(draftSignature(draft), before);
    });

    test('a kept total and a transfer turn too, and so does a total that Keep Total brings back', () {
      CompositeDraft draft = edit([item("", -45), transfer(-135)], total: -180);
      items
        ..setKeepTotal(false)
        ..turnAround();
      expect(draft.items.map((i) => i.amount), [135]);
      items.setKeepTotal(true);
      expect(items.total, 180);
      expect(draft.items.map((i) => i.amount), [45, 135]);
      items.turnAround();
      expect((items.total, draft.items.last.amount), (-180, -135));
    });

    // An income with a deduction, and an expense with a discount: the first item goes the other way.
    for ((double, double) c in [(5000, -500), (-5000, 500)]) {
      test('a total of 0 keeps the direction, from ${c.$1}', () {
        edit([item("Other way", c.$2)], total: c.$1);
        for (double amount in [500, 50, 5, 0, 6, 60, 600, 6000]) {
          items.setTotal(amount);
          expect(items.income, c.$1 > 0, reason: "after $amount");
        }
        expect(items.total, c.$1.sign * 6000);
      });
    }

    test('items that add up to 0 keep the direction', () {
      edit([item("Bread", -10)]);
      items.add(item("Refund", 10));
      expect((items.total, items.income), (0, false));
      items.turnAround();
      expect((items.total, items.income), (0, true));
    });

    test('an item that turns the total around turns the direction', () {
      edit([item("Bread", -10)]);
      items.add(item("Refund", 25));
      expect(items.income, isTrue);
    });
  });

  group('splitting', () {
    Transaction entered({String pk = "shop", double amount = -84.2, bool income = false}) => Transaction(
          transactionPk: pk,
          name: "FreshMart",
          amount: amount,
          note: "",
          categoryFk: "food",
          walletFk: "card",
          dateCreated: DateTime(2026, 6, 1, 12),
          income: income,
          paid: true,
          skipPaid: false,
          sharedReferenceBudgetPk: "ski",
        );

    test('starts with the whole amount open, and what the transaction has', () {
      items = TransactionItems.split(entered(), tagPks: ["weekly"], personPks: ["ana"]);
      expect((items.total, items.draft.notItemized), (-84.2, -84.2));
      expect(items.draft.adoptPk, "shop");
      expect(items.budget, (pk: "ski", mixed: false));
      expect((items.tagPks, items.personPks).toString(), "([weekly], [ana])");
      expect(items.blocker, isNull);
    });

    test('without an amount the total follows the items, in the direction of the page', () async {
      FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      items = TransactionItems.split(entered(pk: "-1", amount: 0, income: true));
      expect(items.draft.keepTotal, isFalse);
      expect(items.income, isTrue);
      expect((await items.newItem(db)).kind, CompositeItemKind.income);
      items.setTotal(20);
      expect(items.total, 20);
    });

    test('takes over the fields of the page', () {
      items = TransactionItems.split(entered());
      items.takePage(
        entered().copyWith(name: "Market", walletFk: "cash", dateCreated: DateTime(2026, 7, 2)),
        category: (categoryPk: "home", subCategoryPk: null),
      );
      CompositeDraft draft = items.draft;
      expect((draft.name, draft.walletPk, draft.date, draft.categoryPk),
          ("Market", "cash", DateTime(2026, 7, 2), "home"));
      expect(items.total, -84.2);
      items.takePage(entered());
      expect(draft.categoryPk, isNull);
    });

    test('an open amount without a category blocks saving', () {
      items = TransactionItems.split(entered())..takePage(entered());
      expect(items.blocker, "item-needs-category");
      items.setRestCategory((categoryPk: "food", subCategoryPk: null));
      expect(items.blocker, isNull);
    });

    test('a new item without a name blocks saving, and a transfer or a saved item does not', () {
      edit([item("", -5), item("Milk", -6)]);
      expect(items.blocker, "item-needs-name");
      edit([item("", -5)..transactionPk = "saved", item("Milk", -6), transfer(-3)]);
      expect(items.blocker, isNull);
    });

    test('the amount is there again when the box closes', () {
      items = TransactionItems.split(entered());
      expect(items.amountWithoutItems, -84.2);
      items.setKeepTotal(false);
      expect(items.total, 0);
      expect(items.amountWithoutItems, -84.2);
    });
  });

  test('a long list shows five items until one is added or the others are asked for', () {
    List<CompositeItemDraft> many(int count) => [for (int i = 0; i < count; i++) item("$i", -1)];
    edit(many(6));
    expect(items.shownCount, 6);
    edit(many(18));
    expect(items.shownCount, 5);
    items.unfold();
    expect(items.shownCount, 18);
    items.tookReceipt();
    expect(items.shownCount, 5);
    items.add(item("last", -1));
    expect(items.shownCount, 19);
  });

  group('saving', () {
    late FinanceDatabase db;
    setUp(() async {
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: const Value("card"), name: "Card", order: 0, currency: const Value("ron")));
      for (String pk in ["food", "home"]) {
        await db.into(db.categories).insert(
            CategoriesCompanion.insert(categoryPk: Value(pk), name: pk, order: 0));
      }
    });
    tearDown(() => db.close());

    test('returns the transaction as a whole', () async {
      edit([item("Milk", -6.4), item("Soap", -6.9, category: "home")], total: -84.2, category: "food").name =
          "FreshMart";
      Transaction saved = await items.save(db);
      expect(isWholeComposite(saved), isTrue);
      expect((saved.name, saved.amount, saved.categoryFk), ("FreshMart", -84.2, "food"));
    });

    test('a single item leaves a plain transaction with the title of the page', () async {
      edit([item("Milk", -6.4, category: "home")..note = "2 l"], category: "food")
        ..name = "FreshMart"
        ..note = "Card 4";
      Transaction saved = await items.save(db);
      expect(isWholeComposite(saved), isFalse);
      expect((saved.name, saved.note, saved.categoryFk, saved.compositeFk),
          ("FreshMart", "Card 4\nMilk\n2 l", "home", null));
    });

    test('an empty rest beside a single item leaves a plain transaction too', () async {
      edit([item("", 0), item("Milk", -84.2)], total: -84.2, category: "food");
      Transaction saved = await items.save(db);
      expect((saved.name, saved.amount), ("Milk", -84.2));
    });
  });
}

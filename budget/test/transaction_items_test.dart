import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/transactionItems.dart';
import 'package:budget/struct/transactionLinks.dart' show isWholeComposite;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// The items of a transaction while a page edits them. No page and no saved transaction is needed.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // Deleting a transaction keeps a copy in the app's shared preferences.
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await loadTestSettings({"selectedWalletPk": "card", "exchangeRatesByDate": false});
  });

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
    test('keeps its direction when another amount is typed, and what is not itemized takes the difference', () {
      CompositeDraft draft = edit([item("Milk", -6.4)], total: -84.2);
      items.setTotal(90);
      expect(items.total, -90);
      expect(draft.ownTotal, -90);
      expect(amounts(), [("Milk", -6.4)]);
      expect(draft.notItemized, -83.6);
      expect(changes, 1);
    });

    test('a typed total of income items is income', () {
      edit([item("Salary", 100)]);
      items.setTotal(120);
      expect(items.total, 120);
      expect(items.draft.notItemized, 20);
    });

    test('follows the items without Keep Total, and comes back with it', () {
      edit([item("Milk", -6.4), item("Soap", -6.9)], total: -84.2);
      items.setKeepTotal(false);
      expect(items.total, closeTo(-13.3, 1e-9));
      expect(amounts(), [("Milk", -6.4), ("Soap", -6.9)]);

      items.add(item("Bread", -10));
      expect(items.total, closeTo(-23.3, 1e-9));

      items.setKeepTotal(true);
      expect(items.total, -84.2);
      expect(amounts(), [("Milk", -6.4), ("Soap", -6.9), ("Bread", -10.0)]);
      expect(items.draft.notItemized, -60.9);
      expect(changes, 3);
    });

    test('is what the items come to when they pass the one from before', () {
      edit([item("Milk", -6.4)], total: -20);
      items
        ..setKeepTotal(false)
        ..add(item("Bread", -30))
        ..setKeepTotal(true);
      expect((items.total, items.draft.notItemized, items.blocker), (-36.4, 0, null));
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
    test('changes what is not itemized, and no other item', () {
      CompositeDraft draft = edit([item("", -20)], total: -84.2);
      items.add(item("Milk", -6.4));
      expect(amounts(), [("", -20.0), ("Milk", -6.4)]);
      expect(draft.notItemized, -57.8);
      items.replace(1, item("Milk", -4.2));
      expect(amounts(), [("", -20.0), ("Milk", -4.2)]);
      expect(draft.notItemized, -60);
      items.removeAt(1);
      expect(amounts(), [("", -20.0)]);
      expect(draft.notItemized, -64.2);
      expect(changes, 3);
    });

    test('what every item had goes to the next one after the last item is removed', () async {
      CompositeDraft draft = edit([item("Milk", -6.4, goal: "trip")]);
      items.removeAt(0);
      expect(draft.items, isEmpty);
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
    test('starts with what the total lacks, and with what all items share', () {
      edit([
        item("Milk", -6.4, goal: "trip", tags: ["gift"]),
        item("Soap", -6.9, goal: "trip"),
      ], total: -84.2)
          .tagPks = ["weekly"];
      CompositeItemDraft added = items.newItem();
      expect(added.amount, closeTo(-70.9, 1e-9));
      expect(added.kind, CompositeItemKind.expense);
      expect(added.categoryPk, "food");
      // The tags of the whole receipt are not its own.
      expect(added.tagPks, isEmpty);
      expect(added.objectiveFk, "trip");
      // It joins the items only when the user takes it over.
      expect(items.draft.items, hasLength(2));
      expect(changes, 0);
    });

    test('goes the way of the transaction when the total lacks nothing', () {
      edit([item("Salary", 100)]);
      expect(items.newItem().kind, CompositeItemKind.income);
      edit([]);
      CompositeItemDraft bare = items.newItem();
      expect((bare.kind, bare.categoryPk, bare.amount), (CompositeItemKind.expense, null, 0));
    });

    test('is income when the total lacks income, also in an expense category', () {
      edit([], total: 50, category: "food");
      CompositeItemDraft added = items.newItem();
      expect((added.kind, added.amount), (CompositeItemKind.income, 50));
    });
  });

  test('the tags and people of the note belong to the whole receipt, and not to its items', () {
    CompositeDraft draft = edit([item("Milk", -1, tags: ["own"]), item("Soap", -2)]);
    items
      ..setLabels(tagPks: ["weekly"], personPks: ["ana"], offWords: {"#home"})
      ..labelsChanged();
    expect([items.tagPks, items.personPks], [["weekly"], ["ana"]]);
    expect([draft.tagPks, draft.personPks, draft.offWords], [["weekly"], ["ana"], {"#home"}]);
    expect([for (CompositeItemDraft i in draft.items) i.tagPks], [["own"], isEmpty]);
    expect(changes, 1);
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
      expect(items.sharedLink, isNull);

      items.linkOrdinary(purchase("one"), TransactionLinkType.cashback);
      expect(items.sharedLink, (key: "one", type: TransactionLinkType.cashback));
      expect(draft.items.last.mainKey, isNull);
      // A return charge for the same purchase is a fee, so the transaction isn't one refund.
      draft.items.first.linkType = TransactionLinkType.fee;
      expect(items.sharedLink, isNull);
      expect(items.merged.linksDiffer, isTrue);

      items.dropLinksTo("one");
      expect(items.sharedLink, isNull);
      expect(draft.items.map((i) => i.linkType), everyElement(isNull));
    });

    test('an item with a link of its own keeps it', () {
      CompositeDraft draft = edit([item("a", 10, link: "other"), item("b", 20)]);
      expect(items.sharedLink, isNull);
      items.linkOrdinary(purchase("one"), TransactionLinkType.refund);
      expect(draft.items.map((i) => i.mainKey), ["other", "one"]);
      expect(items.sharedLink, isNull);
    });

    test('what is not itemized counts like an item', () {
      CompositeDraft draft = edit([item("a", 10, link: "one")], total: 30);
      expect(items.sharedLink, isNull);
      draft.restLinkedTransactionFk = "one";
      expect(items.sharedLink?.key, "one");
      edit([], total: 30)
        ..restLinkedTransactionFk = "one"
        ..restLinkType = TransactionLinkType.cashback;
      expect(items.sharedLink, (key: "one", type: TransactionLinkType.cashback));
      // An item that is added is a refund too, unless the user makes it an ordinary one.
      expect(items.newItem().mainKey, "one");
    });

    test('the page sets the link of the Not itemized amount only while there are no items', () {
      Transaction page({String? link}) => purchase("page").copyWith(
          linkedTransactionFk: Value(link), linkType: Value(link == null ? null : TransactionLinkType.refund));
      // An ordinary item in a refund that is split.
      edit([item("a", 20)], total: 60)
        ..restLinkedTransactionFk = "one"
        ..restLinkType = TransactionLinkType.refund;
      items.takePage(page());
      expect(items.openLink, (key: "one", type: TransactionLinkType.refund));
      expect(items.hasLinks, isTrue);
      // The first item of an ordinary receipt is a refund, and the page shows that.
      edit([item("a", 20, link: "one")]);
      items.takePage(page(link: "one"));
      expect(items.openLink, isNull);
      expect(items.newItem().mainKey, isNull);

      edit([], total: 60);
      items.takePage(page(link: "one"));
      expect(items.openLink?.key, "one");
    });

    test('a saved amount without a name is the Not itemized one, unless its link is of its own', () {
      CompositeDraft opened(String? named, TransactionLinkType rest) {
        CompositeDraft draft = edit([item("a", 20, link: named), item("", 40, link: "one")..linkType = rest], total: 60);
        items = TransactionItems.opened(draft);
        return draft;
      }

      expect(opened(null, TransactionLinkType.refund).items, hasLength(1));
      expect(items.openLink, (key: "one", type: TransactionLinkType.refund));
      expect(opened("one", TransactionLinkType.refund).items, hasLength(1));
      expect(items.sharedLink, (key: "one", type: TransactionLinkType.refund));
      expect(opened("one", TransactionLinkType.cashback).items, hasLength(2));
      expect(items.sharedLink, isNull);
      expect(items.allLinked, isTrue);
      expect(opened("other", TransactionLinkType.refund).items, hasLength(2));
    });

    test('a new item of an itemized refund is a refund too', () {
      items = TransactionItems.opened(edit([item("a", 20, link: "one"), item("b", 40, link: "one")], total: 60));
      expect(items.newItem().mainKey, "one");
      items = TransactionItems.opened(edit([item("a", 20, link: "one"), item("b", 40)], total: 60));
      expect(items.newItem().mainKey, isNull);
    });
  });

  test('categories that are gone leave the draft', () {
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
    expect(changes, 3);
  });

  // The tables of docs/features/transaction-editor.md §5.
  group('what the page sets for all items', () {
    CompositeItemDraft milk({String? budget}) => item("Milk", -10, budget: budget);
    CompositeItemDraft skis({String? budget}) => item("Skis", -90, budget: budget);
    List<String?> budgets() => [for (CompositeItemDraft i in items.draft.items) i.manualBudgetFk];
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
      expect(items.newItem().manualBudgetFk, isNull);
      edit([milk(budget: "ski"), skis(budget: "ski")]);
      expect(items.newItem().manualBudgetFk, "ski");
    });

    test('No Budget and another budget replace what items have', () {
      edit([milk(), skis(budget: "ski")]);
      items.setBudget(null);
      expect(budgets(), [null, null]);
      edit([milk(budget: "home"), skis(budget: "ski")]);
      items.setBudget("ski");
      expect(budgets(), ["ski", "ski"]);
    });

    test('excluded budgets are set one by one', () {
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

    test('a transfer gets no budget and no goal', () {
      CompositeDraft draft = edit([milk(), transfer(-5)]);
      items
        ..setBudget("ski")
        ..setGoal("trip");
      expect((draft.items.last.manualBudgetFk, draft.items.last.objectiveFk), (null, null));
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
      expect(draft.newItemGoalAndBudgets?.manualBudgetFk, "home");
    });

    test('an amount that a removed item leaves open has what all items shared', () {
      CompositeDraft draft = edit([milk(budget: "ski"), skis(budget: "ski")], total: -100)
        // Left over from a split, before both items got another budget.
        ..newItemGoalAndBudgets =
            (objectiveFk: "old", manualBudgetFk: "old", budgetFksExclude: null);
      items.removeAt(1);
      expect(draft.newItemGoalAndBudgets,
          (objectiveFk: null, manualBudgetFk: "ski", budgetFksExclude: null));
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
      CompositeDraft draft = edit([transfer(-135)], total: -180, category: "food");
      items
        ..setKeepTotal(false)
        ..turnAround();
      expect(draft.items.map((i) => i.amount), [135]);
      items.setKeepTotal(true);
      expect((items.total, draft.notItemized), (180, 45));
      expect(draft.items.map((i) => i.amount), [135]);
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

    test('without an amount the total follows the items, in the direction of the page', () {
      items = TransactionItems.split(entered(pk: "-1", amount: 0, income: true));
      expect(items.draft.keepTotal, isFalse);
      expect(items.income, isTrue);
      expect(items.newItem().kind, CompositeItemKind.income);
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

    test('leaves the items on the page as they are', () async {
      edit([item("Milk", -6.4), item("Soap", -6.9, category: "home")], total: -84.2, category: "food");
      List<Object?> shown = [for (CompositeItemDraft i in items.draft.items) itemSignature(i)];
      await items.save(db);
      expect([for (CompositeItemDraft i in items.draft.items) itemSignature(i)], shown);
      expect((items.draft.items.length, items.draft.notItemized), (2, -70.9));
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

  group('a saved transaction', () {
    late FinanceDatabase db;
    setUp(() async {
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      for (String pk in ["card", "pending"]) {
        await db.into(db.wallets).insert(WalletsCompanion.insert(
            walletPk: Value(pk), name: pk, order: 0, currency: const Value("ron")));
      }
      for (String pk in ["0", "food", "home"]) {
        await db.into(db.categories).insert(
            CategoriesCompanion.insert(categoryPk: Value(pk), name: pk, order: 0));
      }
      for (String pk in ["weekly", "gift"]) {
        await db.into(db.tags).insert(TagsCompanion.insert(tagPk: Value(pk), name: pk, order: 0));
      }
    });
    tearDown(() => db.close());

    // Saves a bill with the items, and opens it as the page does.
    Future<(String, TransactionItems)> saved(List<CompositeItemDraft> list, {double? total}) async {
      CompositeDraft draft = edit(list, total: total, category: "food")
        ..name = "FreshMart"
        ..tagPks = ["weekly"];
      String pk = (await saveComposite(db, draft))!;
      return (pk, TransactionItems.opened((await loadCompositeDraft(db, pk))!));
    }

    Future<List<(String, double, String?)>> rowsOf(String pk) async =>
        [for (Transaction t in await itemsOf(db, pk)) (t.name, t.amount, t.subCategoryFk)];

    test('shows what is not itemized as before the save, and keeps its row', () async {
      var (String pk, TransactionItems opened) = await saved([item("Milk", -6.4), item("Soap", -6.9)], total: -84.2);
      String row = (await itemsOf(db, pk)).firstWhere((t) => t.name == "").transactionPk;
      expect([for (CompositeItemDraft i in opened.draft.items) i.name], ["Milk", "Soap"]);
      expect((opened.draft.notItemized, opened.total), (-70.9, -84.2));
      expect([opened.draft.tagPks, opened.draft.note], [["weekly"], "#weekly"]);

      opened.add(item("Bread", -10));
      await opened.save(db);
      Transaction after = (await itemsOf(db, pk)).firstWhere((t) => t.name == "");
      expect((after.transactionPk, after.amount), (row, -60.9));
      expect(await db.getTagPksOfTransaction(row), ["weekly"]);
    });

    test('opened and saved again without a change leaves the same rows', () async {
      var (String pk, TransactionItems opened) =
          await saved([item("Milk", -6.4), item("", -70.9), item("Soap", -6.9)], total: -84.2);
      List<(String, double, String?)> before = await rowsOf(pk);
      List<String> keys = [for (Transaction t in await itemsOf(db, pk)) t.transactionPk];
      await opened.save(db);
      expect(await rowsOf(pk), before);
      expect([for (Transaction t in await itemsOf(db, pk)) t.transactionPk], keys);
    });

    test('the row goes when everything is itemized, and stays at 0 when it has a note', () async {
      for (String note in ["", "Coupon"]) {
        var (String pk, TransactionItems opened) =
            await saved([item("Milk", -6.4), item("Soap", -7), item("", -10)..note = note], total: -23.4);
        opened.add(item("Bread", -10));
        expect(opened.draft.notItemized, 0);
        await opened.save(db);
        expect([for ((String, double, String?) r in await rowsOf(pk)) (r.$1, r.$2)],
            unorderedEquals([("Milk", -6.4), ("Soap", -7.0), ("Bread", -10.0), if (note != "") ("", 0.0)]));
      }
    });

    test('an item without a name that goes against the total stays an item, and the transaction can be saved', () async {
      for (double sign in [1, -1]) {
        var (String pk, TransactionItems opened) =
            await saved([item("Milk", -60 * sign), item("", 10 * sign), item("", 0)..note = "Coupon"], total: -50 * sign);
        List<(String, double, String?)> before = await rowsOf(pk);
        expect(opened.draft.items, hasLength(3));
        expect((opened.draft.notItemized, opened.draft.itemsExceedTotal, opened.blocker), (0, false, null));
        await opened.save(db);
        expect(await rowsOf(pk), before);
      }
    });

    test('the line is the first item without a name that goes the way of the total', () async {
      var (String pk, TransactionItems opened) =
          await saved([item("", 10), item("Milk", -40), item("", -20)], total: -50);
      List<(String, double, String?)> before = await rowsOf(pk);
      expect([for (CompositeItemDraft i in opened.draft.items) i.amount], [10, -40]);
      expect(opened.draft.notItemized, -20);
      await opened.save(db);
      expect(await rowsOf(pk), before);
    });

    test('items that come to a total of 0 can be saved', () async {
      for (double amount in [10, -10]) {
        var (String pk, TransactionItems opened) = await saved([item("Milk", -amount), item("", amount)], total: 0);
        List<(String, double, String?)> before = await rowsOf(pk);
        expect(opened.blocker, isNull);
        await opened.save(db);
        expect(await rowsOf(pk), before);
      }
    });

    test('an item without a name stays an item when the total follows the items', () async {
      var (String _, TransactionItems opened) = await saved([item("Milk", -6.4), item("", -5)]);
      expect(opened.draft.items, hasLength(2));
      expect(opened.blocker, isNull);
    });
  });

  group('merging', () {
    test('a saved transfer comes off the total, and an unsaved one goes back in', () {
      CompositeItemDraft share = item("My share", -45);
      edit([share, transfer(-135)..legPk = "leg"], total: -180);
      expect((items.merged.amount, items.merged.transfers.length), (-45, 1));
      edit([share, transfer(-135)], total: -180);
      expect((items.merged.amount, items.merged.transfers.length), (-180, 0));
      edit([item("Milk", -6.4), item("Soap", -6.9)], total: -84.2);
      expect(items.merged.amount, -84.2);
    });

    test('tags and people of all items stay, and a budget only when they share it', () {
      edit([
        item("Milk", -10, tags: ["weekly"], people: ["ana"], budget: "ski", goal: "trip"),
        item("Skis", -90, tags: ["gift"], budget: "home", goal: "trip"),
      ])
        ..tagPks = ["work"];
      MergedItems merged = items.merged;
      expect(merged.tagPks, ["work", "weekly", "gift"]);
      expect(merged.personPks, ["ana"]);
      expect((merged.budget, merged.goal), ((pk: null, mixed: true), (pk: "trip", mixed: false)));
      expect(merged.linksDiffer, isFalse);
    });

    test('different links leave none', () {
      edit([item("a", 10, link: "one"), item("b", 20, link: "one")]);
      expect(items.merged.linksDiffer, isFalse);
      expect(items.merged.main, (key: "one", type: TransactionLinkType.refund));
      edit([item("a", 10, link: "one"), item("b", 20, link: "two")]);
      expect(items.merged.linksDiffer, isTrue);
      expect(items.merged.main, isNull);
      edit([item("a", 10, link: "one"), item("b", 20)]);
      expect(items.merged.linksDiffer, isTrue);
    });

    test('the list in the note stops where the note is full', () {
      expect(noteWithItems("Card 4 ", ["Milk · 6.40", "Soap · 6.90"]),
          (note: "Card 4\nMilk · 6.40\nSoap · 6.90", left: 0));
      expect(noteWithItems("", ["Milk"]), (note: "Milk", left: 0));
      expect(noteWithItems("1234", ["567", "8901", "2"], limit: 9), (note: "1234\n567", left: 2));
      expect(noteWithItems("x" * NOTE_LIMIT, ["Milk"]).left, 1);
    });
  });
}

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/transactionItems.dart';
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
          List<String>? people}) =>
      CompositeItemDraft(
        name: name,
        amount: amount,
        kind: amount > 0 ? CompositeItemKind.income : CompositeItemKind.expense,
        categoryPk: category,
        objectiveFk: goal,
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
      ], total: -84.2);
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
}

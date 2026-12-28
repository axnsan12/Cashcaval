import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeCategory.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:flutter/foundation.dart';

// The items of the transaction that a page edits, and what a user can do with them.
//
// `draft` holds the items and the kept total, and is what `saveComposite` takes. The page sets its fields for the whole
// transaction, such as the account and the date. The methods here tell the listeners about every change, except
// `dropDeletedCategories`, which runs while the page builds.
class TransactionItems extends ChangeNotifier {
  TransactionItems(this.draft);

  final CompositeDraft draft;

  // The total whose Not itemized amount went when Keep Total was turned off. Turning it on again brings both back.
  KeptTotal? _totalBeforeOff;

  // What the transaction comes to: the kept total, or else the sum of the items.
  double get total => draft.total ?? draft.itemsSum;

  // Keeps `amount` as the total from now on, in the direction that the transaction has.
  void setTotal(double amount) {
    bool income = draft.itemsSum > 0 || (draft.total ?? 0) > 0;
    draft.total = income ? amount.abs() : -amount.abs();
    draft.ownTotal = draft.total;
    applyKeepTotal(draft, null);
    notifyListeners();
  }

  void setKeepTotal(bool on) {
    if (on) {
      keepTotalOf(draft, before: _totalBeforeOff);
      _totalBeforeOff = null;
    } else {
      _totalBeforeOff = stopKeepingTotal(draft);
    }
    notifyListeners();
  }

  // The item that takes up what the others lack to a kept total, or null.
  CompositeItemDraft? get rest {
    int? index = draft.keepTotal ? draft.restIndex : null;
    return index == null ? null : draft.items[index];
  }

  // Returns the item that "Add Item" starts with. It isn't in the list yet. It has the category of the whole transaction,
  // what every item shares, and the amount that the total lacks. Its kind follows that amount, or else the category.
  Future<CompositeItemDraft> newItem(FinanceDatabase db) async {
    CategoryChoice? root = draft.rootCategory;
    bool income = draft.notItemized > 0;
    if (root != null && draft.notItemized == 0) {
      TransactionCategory? category =
          await db.getCategoryInstanceOrNull(root.categoryPk);
      income = category?.income == true;
    }
    return CompositeItemDraft(
      amount: draft.notItemized != 0 ? draft.notItemized : 0,
      kind: income ? CompositeItemKind.income : CompositeItemKind.expense,
      categoryPk: root?.categoryPk,
      subCategoryPk: root?.subCategoryPk,
      tagPks: [...sharedTags(draft.items), ...draft.newItemTagPks],
      personPks: [...sharedPeople(draft.items), ...draft.newItemPersonPks],
    )..takeGoalAndBudgets(goalAndBudgetsOfNewItem(draft));
  }

  // Each change of the list lets the rest take up the difference to a kept total.

  void add(CompositeItemDraft item) {
    draft.items.add(item);
    applyKeepTotal(draft, draft.items.length - 1);
    notifyListeners();
  }

  void replace(int index, CompositeItemDraft item) {
    draft.items[index] = item;
    applyKeepTotal(draft, index);
    notifyListeners();
  }

  void removeAt(int index) {
    shareWithNewItems(draft);
    draft.items.removeAt(index);
    applyKeepTotal(draft, null);
    notifyListeners();
  }

  // Moves the item at `from`, so that it is at `to` afterwards.
  void move(int from, int to) {
    draft.items.insert(to, draft.items.removeAt(from));
    notifyListeners();
  }

  // Sets the category that the Not itemized amount is saved in.
  void setRestCategory(CategoryChoice category) {
    draft.restCategoryPk = category.categoryPk;
    draft.restSubCategoryPk = category.subCategoryPk;
    notifyListeners();
  }

  // The tags and people that every item has, or the ones that wait for the first item.
  List<String> get tagPks =>
      draft.items.isEmpty ? draft.newItemTagPks : sharedTags(draft.items);
  List<String> get personPks =>
      draft.items.isEmpty ? draft.newItemPersonPks : sharedPeople(draft.items);

  // Sets the tags and people that every item has. The ones that only some items have stay.
  void setLabels({required List<String> tagPks, required List<String> personPks}) {
    setSharedTagsOf(draft, tagPks);
    setSharedPeopleOf(draft, personPks);
    notifyListeners();
  }

  // The key of the main transaction that all items share, except transfers: the transaction is then linked as a whole.
  // Null when the items are linked to different ones, or to none.
  String? get sharedMainKey {
    Set<String?> keys = {
      for (CompositeItemDraft item in draft.items)
        if (!item.isTransfer) item.mainKey
    };
    return keys.length == 1 ? keys.single : null;
  }

  TransactionLinkType? get sharedLinkType => sharedMainKey == null
      ? null
      : draft.items.firstWhere((item) => !item.isTransfer).linkType;

  // Links the whole transaction to `main`, or takes its link off when that is null. Items with a link of their own keep it.
  void linkAll(Transaction? main, TransactionLinkType? type) {
    String? shared = sharedMainKey;
    for (CompositeItemDraft item in draft.items) {
      if (!item.isTransfer && item.mainKey == shared) item.linkTo(main, type);
    }
    notifyListeners();
  }

  // Takes categories that are gone off the draft. The transaction then follows its items again, as it does in the
  // database, and so does the Not itemized amount. `mains` holds the keys of every main category.
  void dropDeletedCategories(Set<String> mains) {
    if (draft.categoryPk != null && !mains.contains(draft.categoryPk)) {
      draft.setRootCategory(null);
    }
    if (draft.restCategoryPk != null && !mains.contains(draft.restCategoryPk)) {
      draft.restCategoryPk = null;
      draft.restSubCategoryPk = null;
    }
  }
}

import 'package:budget/database/placeholderTransaction.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeCategory.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/labels.dart' show UnsavedLabels;
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';

// The budget or the goal that all items have, or null when they have none. `mixed` when they have different ones.
typedef SharedChoice = ({String? pk, bool mixed});

// The items of the transaction that a page edits, and what a user can do with them.
//
// `draft` holds the items and the kept total, and is what `saveComposite` takes. The page sets its fields for the whole
// transaction, such as the account and the date (`takePage`). The methods that change items tell the listeners.
// `takePage` doesn't, because it runs while the page builds.
class TransactionItems extends ChangeNotifier {
  TransactionItems(this.draft) {
    if (total != 0) _direction = total > 0;
  }

  // Starts to split `entered`, the transaction as the page has it, saved or not. There are no items yet, and its whole
  // amount is not itemized. Without an amount, the total follows the items.
  factory TransactionItems.split(
    Transaction entered, {
    List<String>? tagPks,
    List<String>? personPks,
    UnsavedLabels? unsavedLabels,
    int decimals = 2,
  }) {
    CompositeDraft draft = draftFromTransaction(entered,
        tagPks: tagPks, personPks: personPks, decimals: decimals);
    if (draft.total == 0) {
      draft.total = null;
      draft.ownTotal = null;
    }
    if (entered.transactionPk == unsavedTransactionPk) draft.source = CompositeSource.manual;
    if (unsavedLabels != null) draft.unsavedLabels = unsavedLabels;
    return TransactionItems(draft).._direction = entered.income;
  }

  // Shows the items of a saved transaction, or ones that another page prepared. What is not itemized is a line, as before
  // a save.
  factory TransactionItems.opened(CompositeDraft draft) {
    takeOpenItemOut(draft);
    return TransactionItems(draft);
  }

  final CompositeDraft draft;

  // Takes over the fields that a page has for the whole transaction. `entered` is the transaction as the page would save
  // it, whose amount doesn't count. `category` is the one that the user chose for the whole, or null when it follows the
  // items.
  void takePage(Transaction entered, {CategoryChoice? category, TransactionCurrency? currency}) {
    draft
      ..name = entered.name
      ..note = entered.note
      ..walletPk = entered.walletFk
      ..date = entered.dateCreated
      ..paid = entered.paid
      ..skipPaid = entered.skipPaid
      // The page always has a period, which only a type that is due uses.
      ..schedule = isScheduledType(entered.type) ? CompositeSchedule.of(entered) : const CompositeSchedule()
      ..currency = currency
      ..exchangeRate = currency == null ? entered.exchangeRate : null
      ..exchangeRateCurrency = currency == null ? entered.exchangeRateCurrency : null
      ..exchangeRateOrigin = currency == null ? entered.exchangeRateOrigin : null
      ..restLinkedTransactionFk = entered.linkedTransactionFk
      ..restLinkedCompositeFk = linkedCompositeOf(entered)
      ..restLinkType = entered.linkType
      ..setRootCategory(category);
    _direction = entered.income;
  }

  // The last direction that the transaction had. It stays while the total is 0. Null before the first change.
  bool? _direction;

  @override
  void notifyListeners() {
    _direction = income;
    super.notifyListeners();
  }

  // The total whose Not itemized amount went when Keep Total was turned off. Turning it on again brings both back.
  double? _totalBeforeOff;

  // What the transaction comes to: the kept total, or else the sum of the items.
  double get total => draft.total ?? draft.itemsSum;

  // Whether the transaction is income as a whole. A total of 0, such as while an amount is cleared, changes nothing.
  bool get income => total != 0 ? total > 0 : _direction ?? draft.income;

  // The amount that the transaction has without its box, which has no items.
  double get amountWithoutItems =>
      total == 0 ? _totalBeforeOff ?? 0 : total;

  // Keeps `amount` as the total from now on, in the direction that the transaction has.
  void setTotal(double amount) {
    _shareWithOpenAmount();
    _direction = income;
    draft.total = _direction! ? amount.abs() : -amount.abs();
    draft.ownTotal = draft.total;
    notifyListeners();
  }

  // Keeps the total from now on, or lets it follow the items. The total from before comes back, unless the items come to
  // more, or nothing says which category the difference is in.
  void setKeepTotal(bool on) {
    if (on) {
      draft.total = _totalBeforeOff ?? draft.itemsSum;
      _totalBeforeOff = null;
      if (draft.itemsExceedTotal || draft.notItemized != 0 && draft.restCategory == null) {
        draft.total = draft.itemsSum;
      }
    } else {
      _totalBeforeOff = draft.notItemized == 0 ? null : draft.total;
      draft.total = null;
    }
    notifyListeners();
  }

  // Turns every item around, and the total with them: what was paid comes in, and what came in is paid. Doing it twice
  // changes nothing.
  void turnAround() {
    _direction = !income;
    draft.items.forEach(_turn);
    if (draft.total case double total) draft.total = _negated(total);
    if (draft.ownTotal case double total) draft.ownTotal = _negated(total);
    if (_totalBeforeOff case double before) _totalBeforeOff = _negated(before);
    notifyListeners();
  }

  static double _negated(double amount) => amount == 0 ? 0 : -amount;

  static void _turn(CompositeItemDraft item) {
    item
      ..amount = _negated(item.amount)
      ..kind = switch (item.kind) {
        CompositeItemKind.expense => CompositeItemKind.income,
        CompositeItemKind.income => CompositeItemKind.expense,
        CompositeItemKind.transfer => CompositeItemKind.transfer,
      }
      ..transfersIn = !item.transfersIn
      ..payment = item.payment?.negated;
  }

  // Why the transaction can't be saved with these items, as a translation key, or null when it can. A new item needs a
  // name, because an item that is saved without one holds the Not itemized amount.
  String? get blocker {
    String? reason = saveBlocker(draft);
    if (reason != null) return reason;
    if (draft.notItemized != 0 && draft.restCategory == null) return "item-needs-category";
    bool unnamed = _flows.any((item) => item.transactionPk == null && item.name.trim() == "");
    return unnamed ? "item-needs-name" : null;
  }

  // Whether there is an expense or an income to merge. Transfers alone have nothing to become.
  bool get canMerge => _flows.isNotEmpty || draft.notItemized != 0;

  // Whether money can come back for an item: an expense that isn't linked itself.
  bool get canRefundItems => _flows.any((item) => item.amount < 0 && !item.isLinked);

  // The keys of the rows that the last save wrote for the items, by the keys that the items have here.
  Map<String, String> savedKeys = const {};

  // Returns the item that "Add" starts with. It isn't in the list yet. It has the category of the whole transaction, the
  // goal and budgets that every item shares, and the amount that the total lacks. Its kind follows that amount, or else the transaction.
  CompositeItemDraft newItem() {
    CategoryChoice? root = draft.rootCategory;
    bool itemIncome = draft.notItemized != 0 ? draft.notItemized > 0 : income;
    return CompositeItemDraft(
      amount: draft.notItemized != 0 ? draft.notItemized : 0,
      kind: itemIncome ? CompositeItemKind.income : CompositeItemKind.expense,
      categoryPk: root?.categoryPk,
      subCategoryPk: root?.subCategoryPk,
    )..takeGoalAndBudgets(_shown);
  }

  // A change of the list changes no other item. The Not itemized amount takes up the difference to a kept total.

  void add(CompositeItemDraft item) {
    _shareWithOpenAmount();
    draft.items.add(item);
    _unfolded = true;
    notifyListeners();
  }

  void replace(int index, CompositeItemDraft item) {
    _shareWithOpenAmount();
    draft.items[index] = item;
    notifyListeners();
  }

  void removeAt(int index) {
    _shareWithOpenAmount();
    draft.items.removeAt(index);
    notifyListeners();
  }

  // Moves the item at `from`, so that it is at `to` afterwards.
  void move(int from, int to) {
    draft.items.insert(to, draft.items.removeAt(from));
    notifyListeners();
  }

  // Shows the items that a receipt scan has put in the draft.
  void tookReceipt() {
    _totalBeforeOff = null;
    _unfolded = false;
    notifyListeners();
  }

  // A box with more than six items shows five of them until the user asks for the others, or adds one.
  bool _unfolded = false;
  int get shownCount =>
      _unfolded || draft.items.length <= 6 ? draft.items.length : 5;

  void unfold() {
    _unfolded = true;
    notifyListeners();
  }

  // Sets the category that the Not itemized amount is saved in.
  void setRestCategory(CategoryChoice category) {
    draft.restCategoryPk = category.categoryPk;
    draft.restSubCategoryPk = category.subCategoryPk;
    notifyListeners();
  }

  // The tags and people of the whole transaction, which its note names. Every item has them, and an item's own note can
  // name others.
  List<String> get tagPks => draft.tagPks;
  List<String> get personPks => draft.personPks;

  // Takes over what the note of the page names, and its words that are turned off. The page rebuilds its items with
  // `labelsChanged`, but not while it builds.
  void setLabels({
    required List<String> tagPks,
    required List<String> personPks,
    required Set<String> offWords,
  }) {
    draft
      ..tagPks = tagPks
      ..personPks = personPks
      ..offWords = offWords;
  }

  void labelsChanged() => notifyListeners();

  // What the page shows for all items: the goal and budgets that every item has. The Not itemized amount counts like an
  // item. Transfers have no goal and no budget. Setting one of them sets it on every item.

  // What the Not itemized amount has.
  GoalAndBudgets get openGoalAndBudgets => goalAndBudgetsOfNewItem(draft);

  SharedChoice get budget => _shared((of) => of.manualBudgetFk);
  SharedChoice get goal => _shared((of) => of.objectiveFk);
  List<String> get excludedBudgetPks {
    List<GoalAndBudgets> all = _goalsAndBudgets;
    return [
      for (String pk in all.first.budgetFksExclude ?? const [])
        if (all.every((of) => of.budgetFksExclude?.contains(pk) == true)) pk
    ];
  }

  void setBudget(String? pk) => _setOnAll((of) => (
        objectiveFk: of.objectiveFk,
        manualBudgetFk: pk,
        budgetFksExclude: of.budgetFksExclude,
      ));

  void setGoal(String? pk) => _setOnAll((of) => (
        objectiveFk: pk,
        manualBudgetFk: of.manualBudgetFk,
        budgetFksExclude: of.budgetFksExclude,
      ));

  void setExcludedBudgets(List<String> pks) {
    List<String> before = excludedBudgetPks;
    _setOnAll((of) {
      List<String> now = withSharedChange(of.budgetFksExclude ?? const [], before, pks);
      return (
        objectiveFk: of.objectiveFk,
        manualBudgetFk: of.manualBudgetFk,
        budgetFksExclude: now.isEmpty ? null : now,
      );
    });
  }

  Iterable<CompositeItemDraft> get _flows => draft.items.where((item) => !item.isTransfer);

  // The goals and budgets of the expense and income items and of the Not itemized amount. Never empty.
  List<GoalAndBudgets> get _goalsAndBudgets => [
        for (CompositeItemDraft item in _flows) item.goalAndBudgets,
        if (hasOpenAmount(draft) || _flows.isEmpty) goalAndBudgetsOfNewItem(draft),
      ];

  SharedChoice _shared(String? Function(GoalAndBudgets of) read) {
    Set<String?> values = _goalsAndBudgets.map(read).toSet();
    return values.length == 1 ? (pk: values.single, mixed: false) : (pk: null, mixed: true);
  }

  void _setOnAll(GoalAndBudgets Function(GoalAndBudgets of) change) {
    draft.newItemGoalAndBudgets = change(goalAndBudgetsOfNewItem(draft));
    for (CompositeItemDraft item in _flows) {
      item.takeGoalAndBudgets(change(item.goalAndBudgets));
    }
    notifyListeners();
  }

  GoalAndBudgets get _shown {
    List<String> excluded = excludedBudgetPks;
    return (
      objectiveFk: goal.pk,
      manualBudgetFk: budget.pk,
      budgetFksExclude: excluded.isEmpty ? null : excluded,
    );
  }

  // Runs before a change that can leave part of the total not itemized. That part starts with what all items share.
  void _shareWithOpenAmount() {
    if (hasOpenAmount(draft)) return;
    draft.newItemGoalAndBudgets = _shown;
  }

  // The key of the main transaction that the Not itemized amount is linked to, or null.
  String? get _openMainKey =>
      draft.restLinkedTransactionFk ??
      (draft.restLinkedCompositeFk == null ? null : wholeCompositeKey(draft.restLinkedCompositeFk!));

  // The keys of the main transactions of the expense and income items and of the Not itemized amount.
  Set<String?> get _mainKeys => {
        for (CompositeItemDraft item in _flows) item.mainKey,
        if (draft.notItemized != 0) _openMainKey,
      };

  // The key of the main transaction that all items share, except transfers: the transaction is then linked as a whole.
  // Null when the items are linked to different ones, or to none.
  String? get sharedMainKey {
    Set<String?> keys = _mainKeys;
    return keys.length == 1 ? keys.single : null;
  }

  TransactionLinkType? get sharedLinkType =>
      sharedMainKey == null ? null : _flows.firstOrNull?.linkType ?? draft.restLinkType;

  // Links the whole transaction to `main`, or takes its link off when that is null. Items with a link of their own keep it.
  void linkAll(Transaction? main, TransactionLinkType? type) {
    String? shared = sharedMainKey;
    for (CompositeItemDraft item in _flows) {
      if (item.mainKey == shared) item.linkTo(main, type);
    }
    notifyListeners();
  }

  // What the transaction is without its items, when they are merged into it (docs/features/transaction-editor.md §5.4).
  // Nothing changes here. A saved transfer stays a transfer, so its amount comes off the total, and the money of one that
  // was never saved is still in the transaction.
  MergedItems get merged {
    List<CompositeItemDraft> transfers = [
      for (CompositeItemDraft item in draft.items)
        if (item.isTransfer && item.legPk != null) item
    ];
    bool open = hasOpenAmount(draft);
    return MergedItems(
      amount: sumOf([total, for (CompositeItemDraft item in transfers) -item.amount]),
      transfers: transfers,
      tagPks: {
        ...draft.tagPks,
        for (CompositeItemDraft item in _flows) ...item.tagPks,
        if (open) ...draft.newItemTagPks,
      }.toList(),
      personPks: {
        ...draft.personPks,
        for (CompositeItemDraft item in _flows) ...item.personPks,
        if (open) ...draft.newItemPersonPks,
      }.toList(),
      budget: budget,
      goal: goal,
      excludedBudgetPks: excludedBudgetPks,
      linksDiffer: _mainKeys.length > 1,
    );
  }

  // Saves the transaction as a plain one, after its items were merged on the page. `created` is that transaction, and the
  // rows are the ones that were saved. The saved transfers stay transfers, as the page left them. Returns the plain
  // transaction.
  Future<Transaction> saveMerged(FinanceDatabase db, Transaction created) => db.transaction(() async {
        CompositeDraft stored = (await loadCompositeDraft(db, draft.compositePk!))!;
        Map<String, CompositeItemDraft> transfers = {
          for (CompositeItemDraft item in merged.transfers) item.transactionPk!: item
        };
        String? pk;
        String before = draftSignature(stored);
        stored.items = [
          for (CompositeItemDraft item in stored.items)
            if (!item.isTransfer) item else ?transfers[item.transactionPk],
        ];
        bool dissolves = stored.items.length == 1;
        if (draftSignature(stored) != before) {
          // The stored items keep their amounts, and `created` has the one that the page shows.
          stored.total = null;
          await saveComposite(db, stored);
          if (dissolves) pk = stored.items.single.transactionPk;
        }
        pk ??= await mergeComposite(db, draft.compositePk!, created.categoryFk,
            subCategoryPk: Value(created.subCategoryFk));
        Transaction row = await db.getTransactionFromPk(pk!);
        await db.createOrUpdateTransaction(
            created.copyWith(transactionPk: pk, compositeFk: const Value(null)),
            originalTransaction: row);
        return db.getTransactionFromPk(pk);
      });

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
    notifyListeners();
  }

  // The draft as the last save left it.
  CompositeDraft? _written;

  // Saves the transaction with its items. Returns it as one transaction (`wholeComposite`), or the plain transaction that
  // a single item leaves. The save works on a copy of the draft, because the page shows the items until it has closed, and
  // because the database takes the save back when a later part of the same transaction fails. `keepSaved` runs once that
  // can't happen any more.
  Future<Transaction> save(FinanceDatabase db) async {
    CompositeDraft writing = draft.copy();
    List<CompositeItemDraft> copies = [...writing.items];
    String? compositePk = await saveComposite(db, writing, keepTitle: true);
    savedKeys = {
      for (int i = 0; i < copies.length; i++) draft.items[i].key: ?copies[i].transactionPk,
    };
    _written = writing;
    String key = compositePk != null
        ? wholeCompositeKey(compositePk)
        : writing.items.map((item) => item.transactionPk).nonNulls.single;
    return (await mainTransaction(db, key))!;
  }

  // Makes the draft one of the transaction that the last save wrote, so that another save changes the same one.
  void keepSaved() {
    CompositeDraft? written = _written;
    if (written == null) return;
    _written = null;
    draft
      ..compositePk = written.compositePk
      ..adoptPk = written.adoptPk
      ..emptiedPks = written.emptiedPks;
  }
}

// The transaction that the items leave when they are merged.
class MergedItems {
  const MergedItems({
    required this.amount,
    required this.transfers,
    required this.tagPks,
    required this.personPks,
    required this.budget,
    required this.goal,
    required this.excludedBudgetPks,
    required this.linksDiffer,
  });
  final double amount;
  // The saved transfers, which stay transfers of their own.
  final List<CompositeItemDraft> transfers;
  // The tags and people of all items.
  final List<String> tagPks;
  final List<String> personPks;
  // The budget and the goal that all items have. Different ones leave none.
  final SharedChoice budget;
  final SharedChoice goal;
  final List<String> excludedBudgetPks;
  // Whether the items are linked to different transactions. No link stays then.
  final bool linksDiffer;
}

// Adds `lines`, one for each item, to a note as long as they fit in it. Returns the note, and how many don't fit.
({String note, int left}) noteWithItems(String note, List<String> lines, {int limit = NOTE_LIMIT}) {
  String result = note.trim();
  for (int i = 0; i < lines.length; i++) {
    String next = result == "" ? lines[i] : result + "\n" + lines[i];
    if (next.length > limit) return (note: result, left: lines.length - i);
    result = next;
  }
  return (note: result, left: 0);
}

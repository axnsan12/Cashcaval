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
    // A purchase whose own account gained money is none, so a transfer into it is an item.
    if (paidByMain > 0) {
      _direction = true;
    } else if (total != 0) {
      _direction = total > 0;
    }
    _payersLast();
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
    TransactionItems opened = TransactionItems(draft);
    // What all items are for is also what a new item, or an amount that a change leaves not itemized, starts with.
    if (opened.openLink == null && opened.sharedLink != null) {
      CompositeItemDraft like = opened._flows.first;
      draft
        ..restLinkedTransactionFk = like.linkedTransactionFk
        ..restLinkedCompositeFk = like.linkedCompositeFk
        ..restLinkType = like.linkType;
    }
    return opened;
  }

  final CompositeDraft draft;

  // Takes over the fields that a page has for the whole transaction. `entered` is the transaction as the page would save
  // it, whose amount doesn't count. `category` is the one that the user chose for the whole, or null when it follows the
  // items. What the transaction is a fee or a refund for counts only while the box is empty. From the first item on, each
  // item and the Not itemized amount have a link of their own, and the page shows what they share (`sharedLink`).
  void takePage(Transaction entered, {CategoryChoice? category, TransactionCurrency? currency}) {
    // An estimate on another day is one of another rate, for every account that paid.
    if (draft.currency case TransactionCurrency before
        when before.source == AccountAmountSource.dayRate &&
            currency?.source == AccountAmountSource.dayRate &&
            currency!.rate != before.rate) {
      for (CompositeItemDraft item in payments) item.paidInAccount = null;
    }
    draft
      ..name = entered.name
      ..note = entered.note
      ..walletPk = entered.walletFk
      ..date = entered.dateCreated
      ..paid = entered.paid
      ..skipPaid = entered.skipPaid
      // The page always has a period, which only a type that is due uses.
      ..schedule = isScheduledType(entered.type) ? CompositeSchedule.of(entered) : const CompositeSchedule()
      // The page has the price at the rate, and the main account is charged for its part.
      ..currency = payments.isEmpty ? currency : currency?.scaledTo(paidByMain.abs())
      ..exchangeRate = currency == null ? entered.exchangeRate : null
      ..exchangeRateCurrency = currency == null ? entered.exchangeRateCurrency : null
      ..exchangeRateOrigin = currency == null ? entered.exchangeRateOrigin : null
      ..setRootCategory(category);
    if (draft.items.isEmpty) {
      draft
        ..restLinkedTransactionFk = entered.linkedTransactionFk
        ..restLinkedCompositeFk = linkedCompositeOf(entered)
        ..restLinkType = entered.linkType;
    }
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

  // What the other accounts paid of a purchase, besides the main one: transfer items that bring their money in. The main
  // account pays the rest of the price. An income has none, and such a transfer is an item there.
  List<CompositeItemDraft> get payments => _direction == true ? const [] : [...draft.moneyFromAccounts];

  // The items that say what was bought, or what an income is made of.
  List<CompositeItemDraft> get shownItems {
    List<CompositeItemDraft> paid = payments;
    return [for (CompositeItemDraft item in draft.items) if (!paid.contains(item)) item];
  }

  double get _paidByOthers => sumOf(payments.map((item) => item.amount));

  // What the main account pays, signed. It is what is stored as the total, and what a bank row of the account has.
  double get paidByMain => draft.total ?? draft.itemsSum;

  // The price in another currency than the main account's, at the rate of what that account pays. Null in its own.
  TransactionCurrency? get priceInCurrency =>
      payments.isEmpty ? draft.payment : draft.payment?.scaledTo(total);

  // Whether the others pay more than the price.
  bool get payersExceedTotal => payments.isNotEmpty && paidByMain > 0;

  // Whether the main account's part is the charge of a bank row. A change of what the others paid then changes the price.
  bool chargeIsFixed = false;

  // Whether the user opened the box of the items. A purchase that several accounts paid needs none for that.
  bool boxOpened = false;
  bool get showsBox => boxOpened || payments.isEmpty || payments.length < draft.items.length;

  // Lets the accounts `walletPks` pay a part, besides the main one. The new ones pay nothing yet.
  void setPayers(Iterable<String> walletPks) => _changePayments(() {
        List<CompositeItemDraft> paid = payments;
        draft.items.removeWhere((item) => paid.contains(item) && !walletPks.contains(item.transferWalletPk));
        for (String pk in walletPks) {
          if (paid.any((item) => item.transferWalletPk == pk)) continue;
          draft.items.add(CompositeItemDraft(
            amount: 0,
            kind: CompositeItemKind.transfer,
            transferWalletPk: pk,
            transfersIn: true,
          ));
        }
      });

  // Sets what one of the other accounts paid: `amount` of the price, and `legAmount`, what left the account, when that is
  // in another currency or another amount. With `keepLeg`, what left the account stays.
  void setPayment(CompositeItemDraft item, double amount, {double? legAmount, bool keepLeg = false}) =>
      _changePayments(() {
        item
          ..amount = amount.abs()
          ..transfersIn = true;
        if (keepLeg) return;
        item
          ..legAmount = legAmount?.abs()
          ..unevenSides = legAmount != null && legAmount.abs() != amount.abs();
      });

  // Changes what the other accounts paid. The price stays, so the main account pays the difference, unless its part is
  // fixed.
  void _changePayments(VoidCallback change) {
    double price = total;
    double before = _paidByOthers;
    bool own = draft.hasOwnTotal;
    TransactionCurrency? payment = draft.payment;
    change();
    double more = sumOf([_paidByOthers, -before]);
    if (!chargeIsFixed) {
      if (draft.keepTotal) draft.total = sumOf([price, _paidByOthers]);
      if (_totalBeforeOff case double off) _totalBeforeOff = sumOf([off, more]);
      // The main account wasn't charged for its new part yet, so what it was charged says only the rate.
      if (payment != null && !payment.isEstimate) {
        draft.currency = payment.withTypedRate(payment.rate).withOriginalAmount(paidByMain);
      }
    }
    if (own) draft.ownTotal = draft.total;
    _payersLast();
    notifyListeners();
  }

  // Lets the account of `next`, one of the other payers, take the place of the main one, which no longer pays. The price stays
  // in its currency, and every other account keeps what it paid. The new main account pays the rest at the rate of the part
  // that it paid so far, or at the one of the day when it had no amount yet. `accounts` are all accounts by key.
  void passOnMain(CompositeItemDraft next, Map<String, TransactionWallet> accounts) {
    TransactionWallet from = accounts[draft.walletPk]!;
    TransactionWallet to = accounts[next.transferWalletPk]!;
    String priceCurrency = draft.currency?.originalCurrency ?? from.currency ?? "";
    double price = total;
    bool own = draft.hasOwnTotal;
    double? worthOf(CompositeItemDraft item) => switch (accounts[item.transferWalletPk]) {
          TransactionWallet account => legAmountOf(item, draft, from, account)?.abs(),
          null => null,
        };
    double worth = worthOf(next) ?? 0;
    Map<CompositeItemDraft, double?> kept = {for (CompositeItemDraft item in payments) if (item != next) item: worthOf(item)};

    draft.items.remove(next);
    if (draft.keepTotal) draft.total = sumOf([price, _paidByOthers]);
    if (_totalBeforeOff case double off) _totalBeforeOff = sumOf([off, -next.amount]);
    bool atPartsRate = next.amount != 0 && worth != 0;
    draft
      ..walletPk = to.walletPk
      ..currency = to.currency == priceCurrency
          ? null
          : TransactionCurrency.atRate(
              originalAmount: paidByMain,
              originalCurrency: priceCurrency,
              rate: atPartsRate
                  ? worth / next.amount
                  : accountRateOn(draft.date, currency: priceCurrency, accountCurrency: to.currency ?? "") ?? 0,
              source: atPartsRate ? AccountAmountSource.userRate : AccountAmountSource.dayRate,
              decimals: to.decimals,
            );
    if (own) draft.ownTotal = draft.total;
    kept.forEach((item, paid) {
      String? currency = accounts[item.transferWalletPk]?.currency;
      item
        ..legAmount = paid
        ..unevenSides = currency == priceCurrency && paid != null && paid != item.amount
        ..paidInAccount = draft.currency != null && currency == to.currency && paid != null
            ? (original: item.amount, currency: priceCurrency, account: paid)
            : null;
    });
    // The amounts of single items in another currency were the old account's.
    if (from.currency != to.currency) {
      for (CompositeItemDraft item in draft.items) item.payment = null;
    }
    _payersLast();
    notifyListeners();
  }

  // Keeps the payments behind the items, so that the places of the items are those of the list that the user sees.
  void _payersLast() {
    List<CompositeItemDraft> paid = payments;
    if (paid.isNotEmpty) draft.items = [...shownItems, ...paid];
  }

  // What the transaction comes to: the kept total, or else the sum of the items. For a purchase it is the price, whoever
  // paid it.
  double get total => sumOf([paidByMain, -_paidByOthers]);

  // Whether the transaction is income as a whole. A total of 0, such as while an amount is cleared, changes nothing.
  bool get income => total != 0 ? total > 0 : _direction ?? draft.income;

  // The amount that the transaction has without its box, which has no items.
  double get amountWithoutItems =>
      total == 0 ? _totalBeforeOff ?? 0 : total;

  // Keeps `amount` as the total from now on, in the direction that the transaction has. The main account pays what the
  // others leave of it.
  void setTotal(double amount) {
    _shareWithOpenAmount();
    _direction = income;
    draft.total = sumOf([_direction! ? amount.abs() : -amount.abs(), _paidByOthers]);
    draft.ownTotal = draft.total;
    notifyListeners();
  }

  // Keeps the total from now on, or lets it follow the items. The total from before comes back, unless the items come to
  // more, or nothing says which category the difference is in.
  void setKeepTotal(bool on) {
    if (on) {
      draft.total = _totalBeforeOff ?? draft.itemsSum;
      _totalBeforeOff = null;
      if (draft.itemsExceedTotal || draft.notItemized != 0 && draft.rootCategory == null) {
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

  // The first of the other accounts that has no amount yet, or null.
  CompositeItemDraft? get openPayment => payments.where((item) => item.amount == 0).firstOrNull;

  // Whether something is not itemized and the whole transaction has no category for it.
  bool get needsCategory => draft.notItemized != 0 && draft.rootCategory == null;

  // Why the transaction can't be saved with these items, as a translation key, or null when it can. A new item needs a
  // name, because an item that is saved without one holds the Not itemized amount.
  String? get blocker {
    String? reason = saveBlocker(draft);
    if (reason != null) return reason;
    if (needsCategory) return "item-needs-category";
    if (openPayment != null) return "enter-amount";
    if (payersExceedTotal) return "payers-exceed-total";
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
  // goal and budgets that every item shares, what the Not itemized amount is for, and the amount that the total lacks. Its
  // kind follows that amount, or else the transaction.
  CompositeItemDraft newItem() {
    CategoryChoice? root = draft.rootCategory;
    bool itemIncome = draft.notItemized != 0 ? draft.notItemized > 0 : income;
    bool linked = _openMainKey != null && itemIncome == income;
    return CompositeItemDraft(
      linkedTransactionFk: linked ? draft.restLinkedTransactionFk : null,
      linkedCompositeFk: linked ? draft.restLinkedCompositeFk : null,
      linkType: linked ? draft.restLinkType : null,
      amount: draft.notItemized != 0 ? draft.notItemized : 0,
      kind: itemIncome ? CompositeItemKind.income : CompositeItemKind.expense,
      categoryPk: root?.categoryPk,
      subCategoryPk: root?.subCategoryPk,
    )..takeGoalAndBudgets(_shown);
  }

  // A change of the list changes no other item. The Not itemized amount takes up the difference to a kept total.

  void add(CompositeItemDraft item) => _changeItems(() => draft.items.add(item));

  void replace(int index, CompositeItemDraft item) =>
      _changeItems(() => draft.items[index] = item);

  void removeAt(int index) => _changeItems(() => draft.items.removeAt(index));

  void _changeItems(VoidCallback change) {
    _shareWithOpenAmount();
    change();
    _payersLast();
    notifyListeners();
  }

  // Moves the item at `from`, so that it is at `to` afterwards.
  void move(int from, int to) {
    draft.items.insert(to, draft.items.removeAt(from));
    notifyListeners();
  }

  // Shows the items that a receipt scan has put in the draft.
  void tookReceipt() {
    _linkNewItems();
    _totalBeforeOff = null;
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

  // What the expense and income items and the Not itemized amount are for, with null for an ordinary one.
  Set<MainLink?> get _links => {
        for (CompositeItemDraft item in _flows)
          item.isLinked ? (key: item.mainKey!, type: item.linkType ?? TransactionLinkType.refund) : null,
        if (draft.notItemized != 0) openLink,
      };

  // Whether something in the box is a fee or a refund, or all of it is, for whatever transactions.
  bool get hasLinks => _links.any((link) => link != null);
  bool get allLinked => _links.isNotEmpty && !_links.contains(null);

  // What the Not itemized amount is for.
  MainLink? get openLink => _openMainKey == null
      ? null
      : (key: _openMainKey!, type: draft.restLinkType ?? TransactionLinkType.refund);

  // What all items are for, except transfers. Null when they are for different transactions, of different kinds, or
  // when one of them is an ordinary item.
  MainLink? get sharedLink {
    Set<MainLink?> links = _links;
    return links.length == 1 ? links.single : null;
  }

  // Links the ordinary items to `main`.
  void linkOrdinary(Transaction main, TransactionLinkType type) {
    for (CompositeItemDraft item in _flows) {
      if (!item.isLinked) item.linkTo(main, type);
    }
    notifyListeners();
  }

  // Makes the items ordinary ones that are for `mainKey`, a transaction that is gone.
  void dropLinksTo(String mainKey) {
    for (CompositeItemDraft item in _flows) {
      if (item.mainKey == mainKey) item.clearLink();
    }
    if (_openMainKey == mainKey) {
      draft
        ..restLinkedTransactionFk = null
        ..restLinkedCompositeFk = null
        ..restLinkType = null;
    }
    notifyListeners();
  }

  // Gives the new items what the amount is for that they take their amount from: the items of a fee or a refund that was
  // split are fees or refunds too. One with the other sign can't be, and one that the user made ordinary stays so.
  void _linkNewItems() {
    if (_openMainKey == null) return;
    for (CompositeItemDraft item in _flows) {
      if (item.transactionPk != null || item.isLinked || item.staysOrdinary || item.income != income) continue;
      item
        ..linkedTransactionFk = draft.restLinkedTransactionFk
        ..linkedCompositeFk = draft.restLinkedCompositeFk
        ..linkType = draft.restLinkType;
    }
  }

  // What the transaction is without its items, when they are merged into it (docs/features/transaction-editor.md §5.4).
  // Nothing changes here. A saved transfer stays a transfer, so its amount comes off the total, and the money of one that
  // was never saved is still in the transaction. What other accounts paid is no part of this (`folded`).
  MergedItems get merged {
    List<CompositeItemDraft> transfers = [
      for (CompositeItemDraft item in shownItems)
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
      linksDiffer: _links.length > 1,
      main: sharedLink,
    );
  }

  // Returns the purchase with its expense and income items merged, for one that several accounts paid. Who paid stays, and
  // so do its transfers to other accounts. The row of an item that is saved holds what is not itemized from then on, as
  // in `mergeComposite`.
  TransactionItems folded() {
    CompositeDraft folded = draft.copy();
    List<CompositeItemDraft> flows = [for (CompositeItemDraft item in folded.items) if (!item.isTransfer) item];
    folded
      ..total = paidByMain
      ..items = [for (CompositeItemDraft item in folded.items) if (item.isTransfer) item]
      ..newItemGoalAndBudgets = _shown
      ..newItemTagPks = []
      ..newItemPersonPks = [];
    if (folded.openItem == null && flows.isNotEmpty) {
      folded.openItem = (
        flows.first
          ..name = ""
          ..note = "",
        0,
      );
    }
    return TransactionItems(folded).._direction = income;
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
  // database. `mains` holds the keys of every main category.
  void dropDeletedCategories(Set<String> mains) {
    if (draft.categoryPk != null && !mains.contains(draft.categoryPk)) {
      draft.setRootCategory(null);
    }
    if (draft.openItem?.$1 case CompositeItemDraft open when !mains.contains(open.categoryPk)) {
      open
        ..categoryPk = null
        ..subCategoryPk = null;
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
    // The user has seen each item as what it is, so the save makes no fee or refund of an ordinary one.
    for (CompositeItemDraft item in writing.items) {
      if (!item.isLinked) item.staysOrdinary = true;
    }
    String? compositePk = await saveComposite(db, writing, keepTitle: true);
    savedKeys = {
      for (int i = 0; i < copies.length; i++) draft.items[i].key: ?copies[i].transactionPk,
    };
    _written = writing;
    String key = compositePk != null
        ? wholeCompositeKey(compositePk)
        : writing.items.map((item) => item.transactionPk).nonNulls.single;
    return (await storedTransaction(db, key))!;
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

// What a fee or a refund is for: the key of its main transaction, and the kind.
typedef MainLink = ({String key, TransactionLinkType type});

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
    required this.main,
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
  // Whether the items are for different transactions, of different kinds, or only some of them are for one. The merged
  // transaction is an ordinary one then.
  final bool linksDiffer;
  // What all items are for.
  final MainLink? main;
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

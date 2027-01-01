import 'dart:convert';

import 'package:budget/database/placeholderTransaction.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/activityPage.dart'
    show
        DeletedPart,
        deletedAmountHolders,
        deletedLinks,
        deletedOffWords,
        getTransactionFromRecentlyDeleted,
        hideDeletedTransaction,
        recentlyDeletedTransactions,
        rememberDeletedAmounts,
        rememberDeletedPart;
import 'package:budget/pages/addWalletPage.dart';
import 'package:budget/struct/databaseGlobal.dart' show uuid;
import 'package:budget/struct/datedRates.dart' show DatedRates;
import 'package:budget/struct/balanceTransfer.dart';
import 'package:budget/struct/compositeCategory.dart';
import 'package:budget/struct/compositeCurrency.dart';
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/labels.dart' show Label, LabelKind, UnsavedLabels;
import 'package:budget/struct/purchaseParts.dart' show mendPurchases, restorePart;
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart'
    show
        isLinked,
        isWholeComposite,
        linkedCompositeOf,
        linkFits,
        mainTransaction,
        mainKeyOf,
        mainTransactions,
        wholeCompositeKey,
        withLink;
import 'package:drift/drift.dart' hide Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart' show mapEquals;

// Composite transactions: one payment split into items. Each item is a row in `transactions` whose
// `compositeFk` names a row of `composite_transactions`, the header. A transfer item is a Balance
// Correction row of the composite, paired through `pairedTransactionFk` with a leg in another account.
//
// This file is the only code that writes items and their paired legs. It keeps these invariants:
// 1. The items of a composite share the account, date, paid state, method, exchange rate and schedule
//    (CompositeSchedule).
// 2. Items have no loan, and are neither credit nor debt.
// 3. An expense or income item has a category other than "0" and no paired transaction. A transfer
//    item has category "0", no subcategory or quantity, and names its leg in pairedTransactionFk.
// 4. A leg is a row in another account with category "0", the opposite sign, and the item's date,
//    paid state and schedule. In one currency its amount is the item's amount negated.
// 5. A composite has at least two items: with one it dissolves, with none it goes.
// 6. compositeOrder runs 0…n−1 within a composite.
// 7. One save stamps every row it writes with the same modification time, in one database
//    transaction.
// 8. The items that have an original amount share their original currency, where the account's amount comes from and
//    the rate (compositeCurrency.dart). The leg of such an item holds the original amount when its account has that
//    currency.

enum CompositeItemKind { expense, income, transfer }

// The id of the Balance Correction category, which transfers and transfer items use.
const String balanceCorrectionCategoryPk = "0";

// When a transaction is due and how it repeats: the fields that a scheduled transaction has, which every item
// of a composite shares.
class CompositeSchedule {
  const CompositeSchedule({
    this.type,
    this.reoccurrence,
    this.periodLength,
    this.repeatDay,
    this.endDate,
    this.createdAnotherFutureTransaction,
    this.originalDateDue,
    this.upcomingTransactionNotification,
  });

  // Lent and borrowed transactions have no composites, so their type is left out.
  CompositeSchedule.of(Transaction t)
      : this(
          type: isScheduledType(t.type) ? t.type : null,
          reoccurrence: t.reoccurrence,
          periodLength: t.periodLength,
          repeatDay: t.repeatDay,
          endDate: t.endDate,
          createdAnotherFutureTransaction: t.createdAnotherFutureTransaction,
          originalDateDue: t.originalDateDue,
          upcomingTransactionNotification: t.upcomingTransactionNotification,
        );

  final TransactionSpecialType? type;
  final BudgetReoccurence? reoccurrence;
  final int? periodLength;
  final int? repeatDay;
  final DateTime? endDate;
  final bool? createdAnotherFutureTransaction;
  final DateTime? originalDateDue;
  final bool? upcomingTransactionNotification;

  // Returns `t` with this schedule.
  Transaction on(Transaction t) => t.copyWith(
        type: Value(type),
        reoccurrence: Value(reoccurrence),
        periodLength: Value(periodLength),
        repeatDay: Value(repeatDay),
        endDate: Value(endDate),
        createdAnotherFutureTransaction: Value(createdAnotherFutureTransaction),
        originalDateDue: Value(originalDateDue ?? t.originalDateDue),
        upcomingTransactionNotification: Value(upcomingTransactionNotification),
      );
}

// Whether a transaction of this type is due on a day and can repeat: upcoming, subscription or repetitive.
bool isScheduledType(TransactionSpecialType? type) =>
    type == TransactionSpecialType.upcoming ||
    type == TransactionSpecialType.subscription ||
    type == TransactionSpecialType.repetitive;

// What a transaction counts toward besides its category: a goal, the manual budget it was added to and the
// budgets that leave it out.
typedef GoalAndBudgets = ({
  String? objectiveFk,
  String? manualBudgetFk,
  List<String>? budgetFksExclude,
});

// Whether the two sides of a transfer in one currency have different amounts. A user can change one side alone.
bool sidesDiffer(double item, double leg) => (item + leg).abs() >= 0.005;

// The amounts of the two sides of a saved transfer item: the item's with its currency, and the leg's with its account.
typedef SavedTransfer = ({double amount, String? currency, double legAmount, String? legWalletPk});

// What `original` of another currency, `currency`, was worth in the currency of the composite's account, unsigned.
typedef PaidInAccount = ({double original, String currency, double account});

// One item of a composite the editor is working on.
class CompositeItemDraft {
  CompositeItemDraft({
    this.transactionPk,
    this.name = "",
    required this.amount,
    required this.kind,
    this.categoryPk,
    this.subCategoryPk,
    this.note = "",
    List<String>? tagPks,
    List<String>? personPks,
    this.objectiveFk,
    this.manualBudgetFk,
    this.budgetFksExclude,
    this.quantity,
    this.quantityUnit,
    this.unitPrice,
    this.transferWalletPk,
    this.transfersIn = false,
    this.legPk,
    this.legAmount,
    this.unevenSides = false,
    this.paidInAccount,
    this.savedAmount,
    this.savedCurrency,
    this.savedLegAmount,
    this.savedLegWalletPk,
    this.linkedTransactionFk,
    this.linkedCompositeFk,
    this.linkType,
    this.staysOrdinary = false,
    this.payment,
    Set<String>? offWords,
  })  : tagPks = tagPks ?? [],
        personPks = personPks ?? [],
        offWords = offWords ?? {};

  // The row this item is, or null for a new item.
  String? transactionPk;
  // Tells this item from the others while a page edits it, and stays with its copies: the key of its row, or one of its
  // own for a new item. A save gives a new item another key for its row.
  String get key => transactionPk ?? (_newKey ??= uuid.v4());
  String? _newKey;
  String name;
  // Signed, in the currency of the draft: an expense or a transfer out is negative.
  double amount;
  CompositeItemKind kind;
  String? categoryPk;
  String? subCategoryPk;
  String note;
  // The tags and people of the item alone, which its own note names. Those of the whole composite are in the draft.
  List<String> tagPks;
  List<String> personPks;
  // The words of the note that are turned off (`wordId` in struct/labelNotes.dart).
  Set<String> offWords;
  String? objectiveFk;
  String? manualBudgetFk;
  List<String>? budgetFksExclude;
  double? quantity;
  String? quantityUnit;
  double? unitPrice;
  // For a transfer: the other account, its leg, and the leg's signed amount in that account's
  // currency when the user set it, which fixes the transfer's rate. A null legAmount scales the
  // saved leg with the item, or converts the item at the known rate.
  String? transferWalletPk;
  // For a transfer whose amount is 0: whether it moves money into the composite's account.
  bool transfersIn;
  String? legPk;
  double? legAmount;
  // Whether the leg has an amount of its own although it is in the currency of the item, because the user changed one side
  // alone. The leg then stays when the item changes. Without it, such a leg is the item's amount negated.
  bool unevenSides;
  // For money that another account paid of a price in another currency: what its part was worth in the currency of the
  // composite's account. Each account paid at a rate of its own, so another charge of the composite's account leaves this
  // alone. It counts while the item has that amount and the draft that currency (`accountAmountIn`).
  PaidInAccount? paidInAccount;
  // The item's amount and its leg's amount as saved, for showing the leg before the next save, with the currency of the
  // first and the account of the second.
  double? savedAmount;
  String? savedCurrency;
  double? savedLegAmount;
  String? savedLegWalletPk;
  // The transaction this item gives money back for, such as a returned item of a refund receipt.
  String? linkedTransactionFk;
  // The composite that this item is linked to as a whole, instead of a transaction.
  String? linkedCompositeFk;
  TransactionLinkType? linkType;
  // Whether the user made a new item an ordinary one. It then doesn't become a fee or a refund like the transaction that
  // is split.
  bool staysOrdinary;
  // The two amounts of an item that was paid in another currency, while other items are in the account's, such as a
  // payment that was combined with its exchange fee. `amount` is the account's then. Null in a draft that has a
  // currency of its own.
  TransactionCurrency? payment;

  bool get isLinked => linkedTransactionFk != null || linkedCompositeFk != null;

  // The key of the item's main transaction (mainKeyOf), or null.
  String? get mainKey =>
      linkedTransactionFk ??
      (linkedCompositeFk == null ? null : wholeCompositeKey(linkedCompositeFk!));

  void clearLink() => linkTo(null, null);

  // Links the item to `main`, a row or a whole composite, or takes its link off when that is null.
  void linkTo(Transaction? main, TransactionLinkType? type) {
    bool whole = main != null && isWholeComposite(main);
    linkedTransactionFk = main == null || whole ? null : main.transactionPk;
    linkedCompositeFk = whole ? main.compositeFk : null;
    linkType = main == null ? null : type;
  }

  bool get isTransfer => kind == CompositeItemKind.transfer;

  // The signed amount that `paidInAccount` says for a draft in `currency`, or null.
  double? accountAmountIn(TransactionCurrency? currency) => switch (paidInAccount) {
        PaidInAccount paid
            when isTransfer &&
                income &&
                currency?.originalCurrency == paid.currency &&
                amount.abs() == paid.original =>
          paid.account,
        _ => null,
      };

  // The two amounts of a transfer as saved, or null before its first save.
  SavedTransfer? get savedTransfer => savedAmount == null || savedLegAmount == null
      ? null
      : (
          amount: savedAmount!,
          currency: savedCurrency,
          legAmount: savedLegAmount!,
          legWalletPk: savedLegWalletPk,
        );

  // The category of an expense or income item.
  CategoryChoice? get category => isTransfer || categoryPk == null
      ? null
      : (categoryPk: categoryPk!, subCategoryPk: subCategoryPk);

  // Whether the item brings money into the composite's account. An item keeps its direction at an amount of 0.
  bool get income => switch (kind) {
        CompositeItemKind.expense => false,
        CompositeItemKind.income => true,
        CompositeItemKind.transfer => amount == 0 ? transfersIn : amount > 0,
      };

  // The rest takes up the difference when the total is kept: an expense or income item without a
  // name, a quantity or a link.
  bool get canBeRest =>
      !isTransfer &&
      name.trim() == "" &&
      quantity == null &&
      !isLinked;

  // Whether the item holds what only a user adds. The goal and the budgets in `shared` can come from the whole
  // composite.
  bool hasOwnDetails(GoalAndBudgets shared) =>
      note.trim() != "" ||
      (objectiveFk != null && objectiveFk != shared.objectiveFk) ||
      (manualBudgetFk != null && manualBudgetFk != shared.manualBudgetFk) ||
      (budgetFksExclude ?? const [])
          .any((pk) => !(shared.budgetFksExclude ?? const []).contains(pk));

  GoalAndBudgets get goalAndBudgets => (
        objectiveFk: objectiveFk,
        manualBudgetFk: manualBudgetFk,
        budgetFksExclude: budgetFksExclude,
      );

  void takeGoalAndBudgets(GoalAndBudgets from) {
    objectiveFk = from.objectiveFk;
    manualBudgetFk = from.manualBudgetFk;
    budgetFksExclude = from.budgetFksExclude == null ? null : [...from.budgetFksExclude!];
  }

  CompositeItemDraft copy() => _copy().._newKey = transactionPk == null ? key : null;

  CompositeItemDraft _copy() => CompositeItemDraft(
        transactionPk: transactionPk,
        name: name,
        amount: amount,
        kind: kind,
        categoryPk: categoryPk,
        subCategoryPk: subCategoryPk,
        note: note,
        tagPks: [...tagPks],
        personPks: [...personPks],
        offWords: {...offWords},
        objectiveFk: objectiveFk,
        manualBudgetFk: manualBudgetFk,
        budgetFksExclude:
            budgetFksExclude == null ? null : [...budgetFksExclude!],
        quantity: quantity,
        quantityUnit: quantityUnit,
        unitPrice: unitPrice,
        transferWalletPk: transferWalletPk,
        transfersIn: transfersIn,
        legPk: legPk,
        legAmount: legAmount,
        unevenSides: unevenSides,
        paidInAccount: paidInAccount,
        savedAmount: savedAmount,
        savedCurrency: savedCurrency,
        savedLegAmount: savedLegAmount,
        savedLegWalletPk: savedLegWalletPk,
        linkedTransactionFk: linkedTransactionFk,
        linkedCompositeFk: linkedCompositeFk,
        linkType: linkType,
        staysOrdinary: staysOrdinary,
        payment: payment,
      );
}

// The fields of an item that a user can change, for telling whether an item was changed.
List<Object?> itemSignature(CompositeItemDraft item) => [
      item.transactionPk,
      item.name.trim(),
      item.amount,
      item.kind.index,
      item.categoryPk,
      item.subCategoryPk,
      item.note.trim(),
      [...item.tagPks]..sort(),
      [...item.personPks]..sort(),
      item.offWords.toList()..sort(),
      item.objectiveFk,
      item.manualBudgetFk,
      [...?item.budgetFksExclude]..sort(),
      item.quantity,
      item.quantityUnit,
      item.unitPrice,
      item.transferWalletPk,
      item.legAmount,
      item.unevenSides,
      item.mainKey,
      item.linkType?.index,
    ];

// A composite the editor is working on: the header and the fields its items share.
class CompositeDraft {
  CompositeDraft({
    this.compositePk,
    this.name = "",
    this.note = "",
    required this.walletPk,
    required this.date,
    this.paid = true,
    this.skipPaid = false,
    this.methodAdded,
    this.total,
    this.ownTotal,
    this.source = CompositeSource.manual,
    List<CompositeItemDraft>? items,
    this.categoryPk,
    this.subCategoryPk,
    this.restLinkedTransactionFk,
    this.restLinkedCompositeFk,
    this.restLinkType,
    this.schedule = const CompositeSchedule(),
    this.adoptPk,
    this.exchangeRate,
    this.exchangeRateCurrency,
    this.exchangeRateOrigin,
    List<String>? tagPks,
    List<String>? personPks,
    Set<String>? offWords,
    List<String>? newItemTagPks,
    List<String>? newItemPersonPks,
    this.newItemGoalAndBudgets,
    this.currency,
    UnsavedLabels? unsavedLabels,
  })  : items = items ?? [],
        tagPks = tagPks ?? [],
        personPks = personPks ?? [],
        offWords = offWords ?? {},
        newItemTagPks = newItemTagPks ?? [],
        newItemPersonPks = newItemPersonPks ?? [],
        unsavedLabels = unsavedLabels ?? UnsavedLabels();

  String? compositePk;
  String name;
  String note;
  String walletPk;
  DateTime date;
  bool paid;
  bool skipPaid;
  MethodAdded? methodAdded;
  // The amount the items must add up to ("Keep Total" on), or null when the total follows them.
  double? total;
  // The total that a receipt scan leaves alone: the amount that the user typed last, or the charge of the
  // bank row that the composite is made from. Null when there is none.
  double? ownTotal;
  CompositeSource source;
  List<CompositeItemDraft> items;
  // The category chosen for the whole composite, or null when it follows its items (rootCategory).
  // Changing it leaves the items as they are.
  String? categoryPk;
  String? subCategoryPk;
  // The link of the "Not itemized" line: the link of the transaction being split. Every new item without a
  // link of its own takes it too, so that the composite stays linked as a whole.
  String? restLinkedTransactionFk;
  String? restLinkedCompositeFk;
  TransactionLinkType? restLinkType;
  // When the composite is due and how it repeats.
  CompositeSchedule schedule;
  // A row that is not an item yet and becomes one on save, keeping its primary key: the transaction
  // being split. It becomes the rest, or else the first expense or income item without a row.
  String? adoptPk;
  double? exchangeRate;
  String? exchangeRateCurrency;
  FixedRateOrigin? exchangeRateOrigin;
  // The tags and people of the whole composite, which its note names. Every item has them.
  List<String> tagPks;
  List<String> personPks;
  // The words of the note that are turned off.
  Set<String> offWords;
  // The tags and people that the Not itemized amount has of its own, from the note of the item that held it.
  List<String> newItemTagPks;
  List<String> newItemPersonPks;
  // The goal and the budgets that every new item gets, such as the split transaction's. Null gives it the
  // ones that the items share.
  GoalAndBudgets? newItemGoalAndBudgets;
  // The tags and people made while editing. `saveComposite` creates the ones that the composite and its items have.
  UnsavedLabels unsavedLabels;
  // Set for a composite in another currency than its account's, such as a receipt in euros: the amounts of the items,
  // `total` and `ownTotal` are then in that currency. It says what the account pays, and `payment` works that out for
  // what the items come to now.
  TransactionCurrency? currency;
  // The saved item that holds the Not itemized amount, and its place among the items, for a draft that shows it as a
  // line (`takeOpenItemOut`). It isn't in `items`. The save gives its row what is not itemized then.
  (CompositeItemDraft, int)? openItem;
  // The rows of items that the app took off the draft because nothing was left in them. The user didn't
  // delete them, so the activity log doesn't offer them.
  Set<String> emptiedPks = {};

  // A draft of its own with the same values, items included. The labels made while editing are the same ones.
  CompositeDraft copy() => CompositeDraft(
        compositePk: compositePk,
        name: name,
        note: note,
        walletPk: walletPk,
        date: date,
        paid: paid,
        skipPaid: skipPaid,
        methodAdded: methodAdded,
        total: total,
        ownTotal: ownTotal,
        source: source,
        items: [for (CompositeItemDraft item in items) item.copy()],
        categoryPk: categoryPk,
        subCategoryPk: subCategoryPk,
        restLinkedTransactionFk: restLinkedTransactionFk,
        restLinkedCompositeFk: restLinkedCompositeFk,
        restLinkType: restLinkType,
        schedule: schedule,
        adoptPk: adoptPk,
        exchangeRate: exchangeRate,
        exchangeRateCurrency: exchangeRateCurrency,
        exchangeRateOrigin: exchangeRateOrigin,
        tagPks: [...tagPks],
        personPks: [...personPks],
        offWords: {...offWords},
        newItemTagPks: [...newItemTagPks],
        newItemPersonPks: [...newItemPersonPks],
        newItemGoalAndBudgets: newItemGoalAndBudgets,
        currency: currency,
        unsavedLabels: unsavedLabels,
      )
        ..openItem = openItem == null ? null : (openItem!.$1.copy(), openItem!.$2)
        ..emptiedPks = {...emptiedPks};

  bool get keepTotal => total != null;

  // Whether the kept total is still that amount. Zero counts as no amount.
  bool get hasOwnTotal => keepTotal && total != 0 && total == ownTotal;

  double get itemsSum => sumOf(items.map((item) => item.amount));

  // Whether the composite is income as a whole (isIncomeAsWhole).
  bool get income {
    double sum = total ?? itemsSum;
    if (sum != 0) return sum > 0;
    return (items.where((item) => !item.isTransfer).firstOrNull ?? items.firstOrNull)?.income ?? false;
  }

  // The two amounts of a composite in another currency. An estimate follows the items, and a final amount stays, with
  // their sign.
  TransactionCurrency? get payment => currency?.withOriginalAmount(keepTotal ? total! : itemsSum);

  // The currency of the draft's amounts, and the decimals they show, for a composite in `account`.
  String? currencyIn(TransactionWallet? account) => currency?.originalCurrency ?? account?.currency;
  int decimalsIn(TransactionWallet? account) => currency != null ? 2 : account?.decimals ?? 2;

  // The index of the rest item, or null. The rest has the category of the whole composite.
  int? get restIndex {
    CategoryChoice? root = rootCategory;
    for (int i = 0; i < items.length; i++) {
      if (items[i].canBeRest && items[i].category == root) return i;
    }
    return null;
  }

  // With Keep Total on: what the items lack to reach the total, the "Not itemized" amount. Zero when
  // the items add up or the total follows them.
  double get notItemized =>
      keepTotal ? roundToDecimals(total! - itemsSum, 9) : 0;

  // Whether the Not itemized amount is a fee or a refund.
  bool get openAmountIsLinked => restLinkType != null && notItemized != 0;

  // The index of the item that holds the Not itemized amount of a kept total: the rest, once the items add
  // up. The app makes and changes it, so nobody deletes it. It goes when the other items make up the
  // total, and when the total is no longer kept.
  int? get notItemizedIndex => keepTotal && notItemized == 0 ? restIndex : null;

  // The items that bring money in from other accounts. In a purchase each is what that account paid of the price.
  Iterable<CompositeItemDraft> get moneyFromAccounts => items.where((item) => item.isTransfer && item.income);

  // Whether it is a purchase that several accounts paid (purchasePrice).
  bool get isPurchaseOfSeveral {
    double paid = total ?? itemsSum;
    return moneyFromAccounts.isNotEmpty &&
        paid <= 0 &&
        sumOf([paid, for (CompositeItemDraft item in moneyFromAccounts) -item.amount]) < 0;
  }

  // Whether the kept total goes down as a whole. What other accounts paid of a purchase doesn't count, because they can
  // pay all of it.
  bool get _isSpending => total! - sumOf(moneyFromAccounts.map((item) => item.amount)) < 0;

  // Whether the items add up to more than the total, which blocks saving ("Items are 0.50 more than
  // the total").
  bool get itemsExceedTotal => keepTotal && notItemized != 0 && notItemized < 0 != _isSpending;

  // The category the composite shows and gives to new items: the chosen one, or else the one that
  // holds most of the items' value. The Not itemized amount always has it too. A saved one counts with the category it
  // was saved in.
  CategoryChoice? get rootCategory {
    if (categoryPk != null) {
      return (categoryPk: categoryPk!, subCategoryPk: subCategoryPk);
    }
    return largestCategory([
      ...categoryParts(items),
      if (openItem?.$1.category case CategoryChoice saved when notItemized != 0) (saved, notItemized),
    ]);
  }

  void setRootCategory(CategoryChoice? choice) {
    categoryPk = choice?.categoryPk;
    subCategoryPk = choice?.subCategoryPk;
  }

  int get transferCount => items.where((item) => item.isTransfer).length;

  Set<String> get categoryPks => {
        for (CompositeItemDraft item in items)
          if (!item.isTransfer && item.categoryPk != null) item.categoryPk!,
      };
}

// Describes everything the user can change in a draft, so the editor can tell whether there is
// anything to discard. The order of tags, people and excluded budgets doesn't count, and neither does the
// whitespace around a text, which a save removes.
String draftSignature(CompositeDraft d) => jsonEncode({
      "name": d.name.trim(),
      "note": d.note.trim(),
      "wallet": d.walletPk,
      "date": d.date.toIso8601String(),
      "paid": d.paid,
      "total": d.total,
      "rate": [d.exchangeRate, d.exchangeRateCurrency, d.exchangeRateOrigin?.index],
      if (d.currency case TransactionCurrency c)
        "currency": [
          c.originalCurrency,
          c.source.index,
          // An estimate follows the items, and its rate says which one it is.
          c.isEstimate ? c.rate : c.accountAmount.abs(),
        ],
      "category": [d.categoryPk, d.subCategoryPk],
      "schedule": [
        d.schedule.type?.index,
        d.schedule.reoccurrence?.index,
        d.schedule.periodLength,
        d.schedule.repeatDay,
        d.schedule.endDate?.toIso8601String(),
      ],
      "labels": [
        [...d.tagPks, ...d.newItemTagPks]..sort(),
        [...d.personPks, ...d.newItemPersonPks]..sort(),
        d.offWords.toList()..sort(),
      ],
      "items": [for (CompositeItemDraft i in d.items) itemSignature(i)],
    });

// The categories and amounts of the expense and income items, for largestCategory.
List<(CategoryChoice, double)> categoryParts(Iterable<CompositeItemDraft> items) => [
      for (CompositeItemDraft item in items)
        if (item.category case CategoryChoice category) (category, item.amount),
    ];

// Whether a composite with this total is income as a whole. At 0 its first expense or income item says so, or its
// first transfer item when it has no other.
bool isIncomeAsWhole(double total, Iterable<Transaction> items) {
  if (total != 0) return total > 0;
  bool isTransfer(Transaction t) => t.categoryFk == balanceCorrectionCategoryPk;
  return items
      .reduce((a, b) => isTransfer(a) == isTransfer(b)
          ? ((b.compositeOrder ?? 0) < (a.compositeOrder ?? 0) ? b : a)
          : (isTransfer(a) ? b : a))
      .income;
}

// What tells the item of a composite that holds what is not itemized. `category` is null for a transfer.
typedef OpenItemSigns = ({
  String name,
  double? quantity,
  double amount,
  CategoryChoice? category,
  (String, TransactionLinkType?)? link,
});

// Returns the place of the item that holds what is not itemized of a kept total, or null. It is the first expense or
// income item without a name and a quantity that has the category of the whole composite, `root`, and goes the way of what
// is itemized, `income`. When it is a fee or a refund, the other ones have to be of its kind and for the same
// transaction, or else it is an item like them. It stands for what is missing to the total, so an amount against that,
// such as a discount in a purchase, is an item, and so is one of 0.
int? openItemAt(List<OpenItemSigns> items, {required CategoryChoice? root, required bool income}) {
  if (items.length < 2 || root == null) return null;
  bool oneLink = {for (OpenItemSigns item in items) if (item.category != null) ?item.link}.length == 1;
  int at = items.indexWhere((item) =>
      item.category == root &&
      item.name.trim() == "" &&
      item.quantity == null &&
      item.amount != 0 &&
      (item.amount > 0) == income &&
      (item.link == null || oneLink));
  return at < 0 ? null : at;
}

// Takes the saved item that holds what is not itemized (openItemAt) out of the items of a draft that keeps its total, so
// that the amount shows as the Not itemized line. The tags, people, goal, budgets and link of the item stay with the line.
void takeOpenItemOut(CompositeDraft draft) {
  if (!draft.keepTotal || draft.notItemized != 0) return;
  int? at = openItemAt([
    for (CompositeItemDraft item in draft.items)
      (
        name: item.name,
        quantity: item.quantity,
        amount: item.amount,
        category: item.category,
        link: item.isLinked ? (item.mainKey!, item.linkType) : null,
      ),
  ], root: draft.rootCategory, income: !draft._isSpending);
  if (at == null) return;
  CompositeItemDraft open = draft.items.removeAt(at);
  draft
    ..openItem = (open, at)
    ..newItemTagPks = [...open.tagPks]
    ..newItemPersonPks = [...open.personPks]
    ..newItemGoalAndBudgets = open.goalAndBudgets
    ..restLinkedTransactionFk = open.linkedTransactionFk
    ..restLinkedCompositeFk = open.linkedCompositeFk
    ..restLinkType = open.linkType;
}

double sumOf(Iterable<double> amounts) =>
    roundToDecimals(amounts.fold(0.0, (sum, amount) => sum + amount), 9);

// The amount the rest item gets with Keep Total on: the total minus every other item. Null when the
// total follows the items or there is no rest.
double? restAmount(CompositeDraft draft) {
  int? rest = draft.restIndex;
  if (!draft.keepTotal || rest == null) return null;
  return roundToDecimals(
      draft.total! -
          sumOf([
            for (int i = 0; i < draft.items.length; i++)
              if (i != rest) draft.items[i].amount,
          ]),
      9);
}

// After an edit to item `changedIndex`, lets the rest absorb the change so the total stays. Does
// nothing when the total follows the items, when there is no rest, or when the rest itself changed.
void applyKeepTotal(CompositeDraft draft, int? changedIndex) {
  int? rest = draft.restIndex;
  if (!draft.keepTotal || rest == null || rest == changedIndex) return;
  draft.items[rest].amount = restAmount(draft)!;
}

// Returns the goal and the budgets that a new item starts with: the ones that wait for it, or else the
// ones that every expense and income item has. A split transaction then still counts in full toward them.
GoalAndBudgets goalAndBudgetsOfNewItem(CompositeDraft draft) {
  if (draft.newItemGoalAndBudgets != null) return draft.newItemGoalAndBudgets!;
  List<CompositeItemDraft> items = [
    for (CompositeItemDraft item in draft.items)
      if (!item.isTransfer) item
  ];
  String? shared(String? Function(CompositeItemDraft item) read) {
    Set<String?> values = items.map(read).toSet();
    return values.length == 1 ? values.single : null;
  }

  List<String> excluded = [
    for (String pk in items.firstOrNull?.budgetFksExclude ?? const <String>[])
      if (items.every((item) => item.budgetFksExclude?.contains(pk) ?? false)) pk
  ];
  return (
    objectiveFk: shared((item) => item.objectiveFk),
    manualBudgetFk: shared((item) => item.manualBudgetFk),
    budgetFksExclude: excluded.isEmpty ? null : excluded,
  );
}

// The keys among `pks` that a deletion takes off `draft`: all of them when the whole composite goes, and
// otherwise all but the one of the Not itemized amount.
Set<String> deletableItems(CompositeDraft draft, Set<String> pks) {
  int? held = draft.notItemizedIndex;
  if (held == null || draft.items.every((item) => pks.contains(item.transactionPk))) return pks;
  return {...pks}..remove(draft.items[held].transactionPk);
}

// Takes the items with the keys `pks` off a draft. When it keeps its total, the rest takes up their
// amounts, or else the Not itemized amount. The draft then keeps the category that it had with all its items. The total
// becomes the sum of the items left when `lowerTotal` asks for that, and when the items left come to more than the total.
// Returns whether the draft still keeps the total it had.
//
// What another account paid of a purchase comes off the price instead (`_takePartsOff`), so its own account still pays what
// it did. With `lowerTotal`, the price stays, and its own account pays that part too. `accountNames` are the names of the
// accounts by key.
bool takeItemsOff(CompositeDraft draft, Set<String> pks,
    {bool lowerTotal = false, Map<String, String> accountNames = const {}}) {
  List<CompositeItemDraft> parts = [
    if (!lowerTotal && draft.isPurchaseOfSeveral)
      for (CompositeItemDraft item in draft.moneyFromAccounts)
        if (pks.contains(item.transactionPk)) item,
  ];
  if (parts.isNotEmpty && draft.items.any((item) => !item.isTransfer && !pks.contains(item.transactionPk))) {
    Set<String> others = pks.difference({for (CompositeItemDraft part in parts) part.transactionPk});
    bool kept = others.isEmpty || takeItemsOff(draft, others);
    _takePartsOff(draft, parts, accountNames);
    return kept;
  }
  CategoryChoice? category = draft.rootCategory;
  // What every item shares goes to the items that the draft gets next, the one of the Not itemized amount included.
  // Otherwise it would stop being shared.
  draft.newItemGoalAndBudgets = goalAndBudgetsOfNewItem(draft);
  draft.items.removeWhere((item) => pks.contains(item.transactionPk));
  if (!draft.keepTotal) return false;
  if (!lowerTotal && draft.items.isNotEmpty) {
    if (draft.categoryPk == null && draft.notItemized != 0) draft.setRootCategory(category);
    if (_moveToRest(draft)) return true;
  }
  draft.total = draft.itemsSum;
  return false;
}

// Takes what other accounts paid off the price of a purchase. The amount that is not itemized gets smaller by it. When that
// isn't enough, the items stand for more than what is paid now, so each part stays as an amount that came off the price,
// with the name of its account.
void _takePartsOff(CompositeDraft draft, List<CompositeItemDraft> parts, Map<String, String> accountNames) {
  CategoryChoice? category = draft.rootCategory;
  bool keeps = draft.keepTotal;
  draft
    ..newItemGoalAndBudgets = goalAndBudgetsOfNewItem(draft)
    ..total = draft.total ?? draft.itemsSum;
  List<CompositeItemDraft> before = [...draft.items];
  draft.items.removeWhere(parts.contains);
  if (draft.categoryPk == null && draft.notItemized != 0) draft.setRootCategory(category);
  if (!_moveToRest(draft)) {
    draft.items = before;
    for (CompositeItemDraft part in parts) {
      part
        ..kind = CompositeItemKind.income
        ..name = accountNames[part.transferWalletPk] ?? "other-account".tr()
        ..categoryPk = category?.categoryPk
        ..subCategoryPk = category?.subCategoryPk
        ..transferWalletPk = null
        ..legPk = null
        ..legAmount = null
        ..unevenSides = false
        ..paidInAccount = null
        ..takeGoalAndBudgets(goalAndBudgetsOfNewItem(draft));
    }
  }
  if (!keeps && draft.notItemized == 0) draft.total = null;
}

// Puts a deleted item back into the draft of its composite, at the place `order`. `holder` is the item of
// the draft that took up the amount when the item was deleted. It gives the amount back, and the total
// grows by what it lacks. Without a holder the deletion changed the total, so a kept total grows by the
// whole amount.
void putItemBack(CompositeDraft draft, CompositeItemDraft item, int? order,
    {CompositeItemDraft? holder}) {
  draft.items.insert(
      (order ?? draft.items.length).clamp(0, draft.items.length), item);
  if (holder == null) {
    if (draft.keepTotal) draft.total = sumOf([draft.total!, item.amount]);
    return;
  }
  holder.amount = _amountLeft(holder.amount, item.amount);
  if (draft.itemsExceedTotal) draft.total = draft.itemsSum;
  // While the total is kept, the save takes an empty holder off.
  if (!draft.keepTotal &&
      holder.amount == 0 &&
      !holder.hasOwnDetails(goalAndBudgetsOfNewItem(draft))) {
    draft.items.remove(holder);
    if (holder.transactionPk != null) draft.emptiedPks.add(holder.transactionPk!);
  }
}

// Returns the transaction that a composite became with `left`, after the item `t` took its amounts back.
Transaction _givenBack(Transaction holder, Transaction t, double left) {
  TransactionCurrency? currency = currencyOfTransaction(holder);
  if (currency == null) return holder.copyWith(amount: left);
  double original = t.originalCurrency == currency.originalCurrency
      ? _amountLeft(currency.originalAmount, t.originalAmount!)
      : currency.originalAmount;
  if (original == 0) return withoutTransactionCurrency(holder, amount: left);
  return withTransactionCurrency(
    holder,
    TransactionCurrency.withAmounts(
      originalAmount: original,
      originalCurrency: currency.originalCurrency,
      accountAmount: left,
      source: currency.source,
    ),
  );
}

// What is left of `amount` after `taken` came out of it, or 0 when it doesn't hold that much.
double _amountLeft(double amount, double taken) {
  double left = roundToDecimals(amount - taken, 9);
  return left.isNegative == amount.isNegative ? left : 0;
}

// Lets the rest, or the Not itemized amount, take up what the items lack to the total. Returns false,
// and changes nothing, when the items come to more than the total.
bool _moveToRest(CompositeDraft draft) {
  int? rest = draft.restIndex;
  double amount = rest == null ? draft.notItemized : restAmount(draft)!;
  if (amount != 0 && amount < 0 != draft._isSpending) return false;
  if (rest == null) return amount == 0 || draft.rootCategory != null;
  draft.items[rest].amount = amount;
  if (amount != 0) {
    draft.items[rest].kind = amount > 0 ? CompositeItemKind.income : CompositeItemKind.expense;
  }
  return true;
}

// The sign an item's amount takes for its kind: expenses negative, income positive. A transfer keeps
// the sign it has: negative when money leaves the composite's account.
double signedForKind(double amount, CompositeItemKind kind) {
  switch (kind) {
    case CompositeItemKind.expense:
      return -amount.abs();
    case CompositeItemKind.income:
      return amount.abs();
    case CompositeItemKind.transfer:
      return amount;
  }
}

// Recalculates an item from its quantity row. Quantity or unit price edits set the amount to their
// product, rounded to `decimals`. An amount typed while a quantity is set keeps the quantity and sets
// the unit price. Clearing the quantity clears the unit price. Amounts keep the item's sign.
void applyQuantity(
  CompositeItemDraft item, {
  double? quantity,
  double? unitPrice,
  double? amount,
  bool clearQuantity = false,
  required int decimals,
}) {
  if (clearQuantity) {
    item.quantity = null;
    item.unitPrice = null;
    item.quantityUnit = null;
    return;
  }
  if (amount != null) {
    item.amount = signedForKind(amount, item.kind);
    if (item.quantity != null && item.quantity! > 0) {
      item.unitPrice = amount.abs() / item.quantity!;
    }
    return;
  }
  if (quantity != null) item.quantity = quantity;
  if (unitPrice != null) item.unitPrice = unitPrice.abs();
  if (item.quantity != null && item.unitPrice != null) {
    item.amount = signedForKind(
        roundToDecimals(item.quantity! * item.unitPrice!, decimals), item.kind);
  }
}

// Whether a transaction can be split into items: not a transfer, a loan, a credit or debt, and not
// already an item. One that is due or repeats can.
bool canSplit(Transaction t) =>
    t.categoryFk != balanceCorrectionCategoryPk &&
    t.pairedTransactionFk == null &&
    (t.type == null || isScheduledType(t.type)) &&
    t.objectiveLoanFk == null &&
    t.compositeFk == null &&
    t.sharedKey == null;

// The draft that "Split into Items" opens: the transaction's total and category kept, no items, and
// a Not itemized line that follows the category. Every item starts with the transaction's goal and
// budgets. On save the transaction becomes the rest and keeps its key. A transaction that is not saved
// yet has no key to keep.
CompositeDraft draftFromTransaction(Transaction t,
    {List<String>? tagPks, List<String>? personPks, int decimals = 2}) {
  TransactionCurrency? currency = currencyOfTransaction(t, decimals: decimals);
  double total = currency?.originalAmount ?? t.amount;
  return CompositeDraft(
    name: t.name,
    note: t.note,
    walletPk: t.walletFk,
    date: t.dateCreated,
    paid: t.paid,
    skipPaid: t.skipPaid,
    methodAdded: t.methodAdded,
    total: total,
    ownTotal: t.transactionPk == unsavedTransactionPk ? total : null,
    currency: currency,
    source: CompositeSource.split,
    categoryPk: t.categoryFk,
    subCategoryPk: t.subCategoryFk,
    restLinkedTransactionFk: t.linkedTransactionFk,
    restLinkedCompositeFk: linkedCompositeOf(t),
    restLinkType: t.linkType,
    schedule: CompositeSchedule.of(t),
    adoptPk: t.transactionPk == unsavedTransactionPk ? null : t.transactionPk,
    exchangeRate: currency == null ? t.exchangeRate : null,
    exchangeRateCurrency: currency == null ? t.exchangeRateCurrency : null,
    exchangeRateOrigin: currency == null ? t.exchangeRateOrigin : null,
    items: [],
    tagPks: [...?tagPks],
    personPks: [...?personPks],
    newItemGoalAndBudgets: goalAndBudgetsOf(t),
  );
}

GoalAndBudgets goalAndBudgetsOf(Transaction t) => (
      objectiveFk: t.objectiveFk,
      manualBudgetFk: t.sharedReferenceBudgetPk,
      budgetFksExclude: t.budgetFksExclude,
    );

// Whether part of a kept total is not itemized yet, or there is no item yet. That part counts like an item with the
// goal and budgets that wait for the next one.
bool hasOpenAmount(CompositeDraft draft) => draft.items.isEmpty || draft.notItemized != 0;

// Returns `own` after what all lists share changed from `before` to `now`: what is new in it comes in, and what left
// it goes. The rest of `own` stays.
List<String> withSharedChange(List<String> own, List<String> before, List<String> now) => [
      for (String pk in own)
        if (!before.contains(pk) || now.contains(pk)) pk,
      for (String pk in now)
        if (!own.contains(pk)) pk,
    ];

bool itemHasLabel(CompositeItemDraft item, String pk) =>
    item.tagPks.contains(pk) || item.personPks.contains(pk);

// Whether the note of an item of the draft has the word of the tag or person with the key `pk`. The note of the whole
// composite is on the page.
bool itemsHaveLabel(CompositeDraft draft, String pk) =>
    draft.newItemTagPks.contains(pk) ||
    draft.newItemPersonPks.contains(pk) ||
    draft.items.any((item) => itemHasLabel(item, pk));

// Puts the tag or person `now` in the place of `old` in the note of an item, as `LabelHolder.replace` says.
void replaceLabelOfItem(CompositeItemDraft item, Label old, Label? now) {
  if (!itemHasLabel(item, old.pk)) return;
  var (String note, Set<String> offWords) = noteAfterLabelChange(item.note, item.offWords, old, now);
  item.note = note;
  item.offWords = offWords;
  item.tagPks = _replaced(item.tagPks, old, now);
  item.personPks = _replaced(item.personPks, old, now);
}

// Does the same in the notes of every item and of the whole composite.
void replaceLabel(CompositeDraft draft, Label old, Label? now) {
  if (draft.tagPks.contains(old.pk) || draft.personPks.contains(old.pk)) {
    var (String note, Set<String> offWords) = noteAfterLabelChange(draft.note, draft.offWords, old, now);
    draft.note = note;
    draft.offWords = offWords;
    draft.tagPks = _replaced(draft.tagPks, old, now);
    draft.personPks = _replaced(draft.personPks, old, now);
  }
  for (CompositeItemDraft item in [...draft.items, ?draft.openItem?.$1]) {
    replaceLabelOfItem(item, old, now);
  }
  draft.newItemTagPks = _replaced(draft.newItemTagPks, old, now);
  draft.newItemPersonPks = _replaced(draft.newItemPersonPks, old, now);
}

List<String> _replaced(List<String> pks, Label old, Label? now) => [
      for (String pk in pks)
        if (pk != old.pk) pk else ?now?.pk
    ];

// Folds expense and income items into one per category, in the order each category first appears.
// Transfer items and linked items stay as they are.
List<CompositeItemDraft> foldByCategory(List<CompositeItemDraft> items) {
  Map<String, CompositeItemDraft> byCategory = {};
  List<CompositeItemDraft> result = [];
  for (CompositeItemDraft item in items) {
    if (item.isTransfer ||
        item.categoryPk == null ||
        item.isLinked) {
      result.add(item.copy());
      continue;
    }
    String key = "${item.categoryPk}/${item.subCategoryPk ?? ""}";
    CompositeItemDraft? folded = byCategory[key];
    if (folded == null) {
      folded = item.copy()
        ..name = ""
        ..quantity = null
        ..quantityUnit = null
        ..unitPrice = null;
      byCategory[key] = folded;
      result.add(folded);
    } else {
      folded.amount = sumOf([folded.amount, item.amount]);
    }
  }
  for (CompositeItemDraft folded in byCategory.values) {
    if (folded.amount == 0) continue;
    folded.kind = folded.amount > 0
        ? CompositeItemKind.income
        : CompositeItemKind.expense;
  }
  return result;
}

// The signed amount of a transfer item's leg: the item's amount negated, converted at `rate` other
// units per unit of the composite's currency and rounded to `decimals`.
double legAmount(double itemAmount, double rate, int decimals) {
  BalanceTransferLegs legs = buildBalanceTransferLegs(
    amount: itemAmount.abs(),
    rate: rate,
    sourceReceives: itemAmount > 0,
    destinationDecimals: decimals,
  );
  return legs.destinationAmount;
}

// A Cashcaval entry that other features (external accounts) point to: a plain transaction or a
// composite. Items are never entries of their own.
class CashcavalEntryRef {
  const CashcavalEntryRef({this.transactionPk, this.compositePk});
  final String? transactionPk;
  final String? compositePk;

  @override
  bool operator ==(Object other) =>
      other is CashcavalEntryRef &&
      other.transactionPk == transactionPk &&
      other.compositePk == compositePk;

  @override
  int get hashCode => Object.hash(transactionPk, compositePk);
}

CashcavalEntryRef entryRefOf(Transaction t) => t.compositeFk != null
    ? CashcavalEntryRef(compositePk: t.compositeFk)
    : CashcavalEntryRef(transactionPk: t.transactionPk);

class ResolvedEntry {
  const ResolvedEntry({
    required this.date,
    required this.walletPk,
    required this.total,
    required this.name,
    this.categoryName,
    this.receiptName,
    bool? income,
    this.originalAmount,
    this.originalCurrency,
    this.source,
    this.fromStatement = false,
  }) : income = income ?? total > 0;
  final DateTime date;
  final String walletPk;
  final double total;
  // The direction of the entry, also when its total is 0.
  final bool income;
  final String name;
  // The name of the category of a transaction without a name of its own.
  final String? categoryName;
  // The name of the composite that a transaction is an item of, which can be empty. Null for any other entry.
  final String? receiptName;

  // What cards and lists call the entry: its name, or else its category, or a receipt.
  String get title => name.trim() != "" ? name.trim() : categoryName ?? "receipt".tr();

  // What was paid in another currency, that currency, and where the total comes from then.
  final double? originalAmount;
  final String? originalCurrency;
  final AccountAmountSource? source;
  // Whether the original amount came with the link from the bank, to a payment that never was an estimate.
  final bool fromStatement;

  bool get estimated => isEstimateSource(source);
}

// Returns an entry's date, account, total and display name, or null when it no longer exists.
Future<ResolvedEntry?> resolveEntry(FinanceDatabase db, CashcavalEntryRef ref) async =>
    (await resolveEntries(db, {ref}))[ref];

// Resolves many entries as resolveEntry does, and leaves out the ones that no longer exist. Runs at
// most six queries, however many entries there are.
Future<Map<CashcavalEntryRef, ResolvedEntry>> resolveEntries(
    FinanceDatabase db, Set<CashcavalEntryRef> refs,
    {Map<String, EntryRow> known = const {}}) async {
  Set<String> compositePks = {
    for (CashcavalEntryRef ref in refs)
      if (ref.compositePk != null) ref.compositePk!,
  };
  Set<String> transactionPks = {
    for (CashcavalEntryRef ref in refs)
      if (ref.compositePk == null) ref.transactionPk!,
  };
  Map<String, ResolvedEntry> composites = {};
  if (compositePks.isNotEmpty) {
    Map<String, List<Transaction>> items = {};
    for (Transaction item in await (db.select(db.transactions)
          ..where((t) => t.compositeFk.isIn(compositePks))
          ..orderBy(_itemOrder))
        .get()) {
      items.putIfAbsent(item.compositeFk!, () => []).add(item);
    }
    for (CompositeTransaction header in await (db.select(db.compositeTransactions)
          ..where((c) => c.compositePk.isIn(compositePks)))
        .get()) {
      List<Transaction>? own = items[header.compositePk];
      if (own == null) continue;
      TransactionCurrency? currency = currencyOfItems(own);
      double total = header.total ?? sumOf(own.map((t) => t.amount));
      composites[header.compositePk] = ResolvedEntry(
        date: own.first.dateCreated,
        walletPk: own.first.walletFk,
        total: total,
        name: header.name,
        income: isIncomeAsWhole(total, own),
        originalAmount: currency?.originalAmount,
        originalCurrency: currency?.originalCurrency,
        source: currency?.source,
      );
    }
  }
  Map<String, EntryRow> plain = {
    for (String pk in transactionPks)
      if (known[pk] case EntryRow row) pk: row,
  };
  Set<String> missing = transactionPks.difference(plain.keys.toSet());
  if (missing.isNotEmpty) {
    for (EntryRow row in await readEntryRows(
        db, "transaction_pk IN (${List.filled(missing.length, "?").join(", ")})",
        [for (String pk in missing) Variable(pk)])) {
      plain[row.transactionPk] = row;
    }
  }
  Map<String, String> purchases = await purchaseNamesOfLegs(db, legPks: {
    for (EntryRow row in plain.values)
      if (row.name.trim() == "" && row.shownCategoryPk == balanceCorrectionCategoryPk) row.transactionPk
  });
  Set<String> unnamed = {
    for (EntryRow row in plain.values)
      if (row.name.trim() == "" && purchases[row.transactionPk] == null) row.shownCategoryPk
  };
  Map<String, String> categoryNames = {
    if (unnamed.isNotEmpty)
      for (TransactionCategory c in await (db.select(db.categories)
            ..where((c) => c.categoryPk.isIn(unnamed)))
          .get())
        c.categoryPk: c.name
  };
  Set<String> receiptPks = {for (EntryRow row in plain.values) ?row.compositePk};
  Map<String, String> receiptNames = {
    if (receiptPks.isNotEmpty)
      for (CompositeTransaction c in await (db.select(db.compositeTransactions)
            ..where((c) => c.compositePk.isIn(receiptPks)))
          .get())
        c.compositePk: c.name.trim()
  };
  Map<String, ResolvedEntry> transactions = {
    for (EntryRow row in plain.values)
      row.transactionPk: row.resolved(
          receiptName: receiptNames[row.compositePk],
          purchaseName: row.name.trim() == "" ? purchases[row.transactionPk] : null,
          categoryName: row.name.trim() == "" ? categoryNames[row.shownCategoryPk] : null),
  };
  Map<CashcavalEntryRef, ResolvedEntry> resolved = {};
  for (CashcavalEntryRef ref in refs) {
    ResolvedEntry? entry = ref.compositePk != null
        ? composites[ref.compositePk]
        : transactions[ref.transactionPk];
    if (entry != null) resolved[ref] = entry;
  }
  return resolved;
}

// What an entry needs of a transaction. A review queue resolves hundreds of them, and reading all forty columns of each
// takes most of its time.
class EntryRow {
  EntryRow._(QueryRow row)
      : transactionPk = row.data["transaction_pk"] as String,
        compositePk = row.data["composite_fk"] as String?,
        date = row.read<DateTime>("date_created"),
        walletPk = row.data["wallet_fk"] as String,
        amount = (row.data["amount"] as num).toDouble(),
        name = row.data["name"] as String,
        shownCategoryPk = (row.data["sub_category_fk"] ?? row.data["category_fk"]) as String,
        originalAmount = (row.data["original_amount"] as num?)?.toDouble(),
        originalCurrency = row.data["original_currency"] as String?,
        source = row.data["amount_source"] == null
            ? null
            : AccountAmountSource.values[row.data["amount_source"] as int],
        fromStatement = row.data["exchange_rate_origin"] == FixedRateOrigin.statement.index;

  final String transactionPk;
  final String? compositePk;
  final DateTime date;
  final String walletPk;
  final double amount;
  final String name;
  // The subcategory, or else the category.
  final String shownCategoryPk;
  final double? originalAmount;
  final String? originalCurrency;
  final AccountAmountSource? source;
  final bool fromStatement;

  CashcavalEntryRef get ref => compositePk != null
      ? CashcavalEntryRef(compositePk: compositePk)
      : CashcavalEntryRef(transactionPk: transactionPk);

  ResolvedEntry resolved({String? purchaseName, String? categoryName, String? receiptName}) => ResolvedEntry(
        date: date,
        walletPk: walletPk,
        total: amount,
        name: purchaseName ?? name,
        categoryName: categoryName,
        receiptName: receiptName,
        originalAmount: originalAmount,
        originalCurrency: originalCurrency,
        source: source,
        fromStatement: fromStatement,
      );
}

// Reads the transactions that pass the SQL condition `where`.
Future<List<EntryRow>> readEntryRows(
        FinanceDatabase db, String where, List<Variable> variables) async =>
    [
      for (QueryRow row in await db
          .customSelect(
              "SELECT transaction_pk, composite_fk, date_created, wallet_fk, amount, name, category_fk, "
              "sub_category_fk, original_amount, original_currency, amount_source, exchange_rate_origin "
              "FROM transactions WHERE $where",
              variables: variables)
          .get())
        EntryRow._(row),
    ];

// A transaction as the entry it is on its own.
ResolvedEntry resolvedTransaction(Transaction t, {String? categoryName}) => ResolvedEntry(
      date: t.dateCreated,
      walletPk: t.walletFk,
      total: t.amount,
      name: t.name,
      categoryName: categoryName,
      originalAmount: t.originalAmount,
      originalCurrency: t.originalCurrency,
      source: t.amountSource,
      fromStatement: t.exchangeRateOrigin == FixedRateOrigin.statement,
    );

// Hooks for features that keep references to entries; external accounts move their mappings here.
// onSplit and onMerge run inside the database transaction of the split or merge, so the moved
// references commit with it. onDeleted runs after a composite is deleted.
class CompositeHooks {
  static final List<
          Future<void> Function(String transactionPk, String compositePk)>
      onSplit = [];
  static final List<
          Future<void> Function(String compositePk, String transactionPk)>
      onMerge = [];
  static final List<Future<void> Function(CashcavalEntryRef ref)> onDeleted = [];
}

// The items of a composite, in order.
Future<List<Transaction>> itemsOf(FinanceDatabase db, String compositePk) {
  return (db.select(db.transactions)
        ..where((t) => t.compositeFk.equals(compositePk))
        ..orderBy(_itemOrder))
      .get();
}

final List<OrderingTerm Function($TransactionsTable t)> _itemOrder = [
  (t) => OrderingTerm.asc(t.compositeOrder),
  (t) => OrderingTerm.asc(t.transactionPk),
];

CompositeItemKind kindOf(Transaction t) => t.categoryFk ==
        balanceCorrectionCategoryPk
    ? CompositeItemKind.transfer
    : (t.income ? CompositeItemKind.income : CompositeItemKind.expense);

// An item as a plain transaction, without its composite and its quantity. One in another currency gets a rate that
// fits its own two amounts, because the items share one that can be a cent off.
Transaction withoutComposite(Transaction item) {
  Transaction plain = item.copyWith(
    compositeFk: Value(null),
    compositeOrder: Value(null),
    quantity: Value(null),
    quantityUnit: Value(null),
    unitPrice: Value(null),
  );
  TransactionCurrency? currency = currencyOfTransaction(plain);
  return currency == null
      ? plain
      : withTransactionCurrency(
          plain,
          TransactionCurrency.withAmounts(
            originalAmount: currency.originalAmount,
            originalCurrency: currency.originalCurrency,
            accountAmount: currency.accountAmount,
            source: currency.source,
          ));
}

// Whether the leg of the item `t` is in the currency of the item and isn't its amount negated. A leg in the original
// currency of the item compares with its original amount. Two other currencies have a rate between them instead.
bool _hasOwnLeg(Transaction t, Transaction leg, {required String? accountCurrency, required String? legCurrency}) =>
    legCurrency == accountCurrency
        ? sidesDiffer(t.amount, leg.amount)
        : t.originalAmount != null &&
            t.originalCurrency == legCurrency &&
            sidesDiffer(t.originalAmount!, leg.amount);

// A saved item as a draft. `leg` is the other side of a transfer item. `currency` is the one of the draft: an item of
// a composite in another currency goes by its original amount.
CompositeItemDraft itemDraftOf(Transaction t,
    {Transaction? leg,
    List<String>? tagPks,
    List<String>? personPks,
    Set<String>? offWords,
    TransactionCurrency? currency,
    String? accountCurrency,
    String? legCurrency,
    int decimals = 2}) {
  double amount = currency == null
      ? t.amount
      : t.originalCurrency == currency.originalCurrency
          ? t.originalAmount!
          : roundAmount(currency.rate == 0 ? t.amount : t.amount / currency.rate, 2);
  return CompositeItemDraft(
      transactionPk: t.transactionPk,
      name: t.name,
      amount: amount,
      kind: kindOf(t),
      categoryPk: t.categoryFk == balanceCorrectionCategoryPk ? null : t.categoryFk,
      subCategoryPk: t.subCategoryFk,
      note: t.note,
      tagPks: tagPks,
      personPks: personPks,
      offWords: offWords,
      objectiveFk: t.objectiveFk,
      manualBudgetFk: t.sharedReferenceBudgetPk,
      budgetFksExclude: t.budgetFksExclude,
      quantity: t.quantity,
      quantityUnit: t.quantityUnit,
      unitPrice: t.unitPrice,
      transferWalletPk: leg?.walletFk,
      transfersIn: t.income,
      legPk: t.pairedTransactionFk,
      unevenSides: leg != null && _hasOwnLeg(t, leg, accountCurrency: accountCurrency, legCurrency: legCurrency),
      paidInAccount: currency == null || !isMoneyFromAccount(t) || t.originalCurrency != currency.originalCurrency
          ? null
          : (original: amount.abs(), currency: currency.originalCurrency, account: t.amount.abs()),
      savedAmount: amount,
      savedCurrency: currency?.originalCurrency ?? accountCurrency,
      savedLegAmount: leg?.amount,
      savedLegWalletPk: leg?.walletFk,
      linkedTransactionFk: t.linkedTransactionFk,
      linkedCompositeFk: linkedCompositeOf(t),
      linkType: t.linkType,
      payment: currency == null ? currencyOfTransaction(t, decimals: decimals) : null,
    );
}

// Loads a saved composite as a draft for the editor.
Future<CompositeDraft?> loadCompositeDraft(
    FinanceDatabase db, String compositePk) async {
  CompositeTransaction? header = await (db.select(db.compositeTransactions)
        ..where((c) => c.compositePk.equals(compositePk)))
      .getSingleOrNull();
  List<Transaction> items = await itemsOf(db, compositePk);
  if (header == null || items.isEmpty) return null;
  EntryNotes notes = (await loadEntryNotes(db, compositePks: [compositePk])).single;
  LabelNames names = await LabelNames.load(db);
  Set<String> sharedLinks = names.linksOf(notes.sharedNote, notes.sharedOff);
  Map<String, RowNote> rowNotes = {for (RowNote row in notes.rows) row.transactionPk: row};
  Transaction first = items.first;
  TransactionWallet? account = await db.getWalletInstanceOrNull(first.walletFk);
  int decimals = account?.decimals ?? 2;
  TransactionCurrency? shared = currencyOfItems(items, decimals: decimals);
  TransactionCurrency? currency =
      items.every((t) => t.originalAmount != null) ? shared : null;
  List<CompositeItemDraft> drafts = [];
  for (Transaction t in items) {
    Transaction? leg = t.pairedTransactionFk == null
        ? null
        : await db.tryGetTransactionFromPk(t.pairedTransactionFk!);
    RowNote row = rowNotes[t.transactionPk]!;
    Set<String> own = {
      ...names.linksOf(row.note, row.off),
      ...row.links.difference(sharedLinks),
    };
    drafts.add(itemDraftOf(t,
        leg: leg,
        legCurrency: leg == null ? null : (await db.getWalletInstanceOrNull(leg.walletFk))?.currency,
        tagPks: pksOfLinks(LabelKind.tag, own),
        personPks: pksOfLinks(LabelKind.person, own),
        offWords: row.off,
        currency: currency,
        accountCurrency: account?.currency,
        decimals: decimals));
  }
  return CompositeDraft(
    compositePk: header.compositePk,
    name: header.name,
    note: header.note,
    walletPk: first.walletFk,
    date: first.dateCreated,
    paid: first.paid,
    skipPaid: first.skipPaid,
    methodAdded: first.methodAdded,
    total: header.total == null ? null : currency?.originalAmount ?? header.total,
    source: header.source ?? CompositeSource.manual,
    items: drafts,
    categoryPk: header.categoryFk,
    subCategoryPk: header.subCategoryFk,
    exchangeRate: shared == null ? first.exchangeRate : null,
    exchangeRateCurrency: shared == null ? first.exchangeRateCurrency : null,
    exchangeRateOrigin: shared == null ? first.exchangeRateOrigin : null,
    currency: currency,
    schedule: CompositeSchedule.of(first),
    tagPks: pksOfLinks(LabelKind.tag, sharedLinks),
    personPks: pksOfLinks(LabelKind.person, sharedLinks),
    offWords: notes.sharedOff,
  );
}

// Why a draft cannot be saved, as a translation key, or null when it can.
String? saveBlocker(CompositeDraft draft) {
  for (CompositeItemDraft item in draft.items) {
    if (item.isTransfer) {
      if (item.transferWalletPk == null) return "transfer-item-needs-account";
      if (item.transferWalletPk == draft.walletPk) {
        return "transfer-item-own-account";
      }
    } else if (item.categoryPk == null) {
      return "item-needs-category";
    }
  }
  if (draft.itemsExceedTotal) return "items-exceed-total";
  if (draft.items.isEmpty && draft.notItemized == 0) return "composite-needs-items";
  return null;
}

class CompositeError implements Exception {
  CompositeError(this.reason);
  // A translation key.
  final String reason;
  @override
  String toString() => reason;
}

// Saves a composite: the header, every item and the legs of transfer items, in one database
// transaction with one modification time. Items the draft no longer holds are deleted with their
// legs. A Not itemized difference becomes an unnamed item in the composite's category. With fewer than two
// items the composite dissolves into a plain transaction. Returns the composite's key, or null when
// it dissolved. `modifiedAt` replaces the current time as the rows' modification time. With `keepEmptyRest`, a
// rest that nothing is left for stays as an item of 0, so that a payment never takes an item off its composite. With
// `keepTitle`, the plain transaction that a composite dissolves into has the composite's name, and the name of its item
// goes to the note. Otherwise the item's name comes first.
Future<String?> saveComposite(FinanceDatabase db, CompositeDraft draft,
    {DateTime? modifiedAt, bool keepEmptyRest = false, bool keepTitle = false}) async {
  String? blocker = saveBlocker(draft);
  if (blocker != null) throw CompositeError(blocker);
  List<CompositeItemDraft> items = [...draft.items];
  double difference = draft.notItemized;
  CompositeItemDraft? open = draft.openItem?.$1;
  // An emptied item with a note of its own stays at 0.
  if (difference != 0 || (open != null && open.note.trim() != "")) {
    CategoryChoice? rest = draft.rootCategory;
    items.insert(
        (draft.openItem?.$2 ?? items.length).clamp(0, items.length), CompositeItemDraft(
      transactionPk: open?.transactionPk,
      note: open?.note ?? "",
      offWords: open?.offWords,
      savedAmount: open?.savedAmount,
      amount: difference,
      kind: difference > 0 || (difference == 0 && open?.income == true)
          ? CompositeItemKind.income
          : CompositeItemKind.expense,
      categoryPk: rest?.categoryPk,
      subCategoryPk: rest?.subCategoryPk,
      tagPks: [...draft.newItemTagPks],
      personPks: [...draft.newItemPersonPks],
      linkedTransactionFk: draft.restLinkedTransactionFk,
      linkedCompositeFk: draft.restLinkedCompositeFk,
      linkType: draft.restLinkType,
    )..takeGoalAndBudgets(goalAndBudgetsOfNewItem(draft)));
    if (rest == null) throw CompositeError("item-needs-category");
  } else if (open?.transactionPk case String pk) {
    draft.emptiedPks.add(pk);
  }
  // The items of a linked transaction that is split stay linked with it.
  if (draft.restLinkedTransactionFk != null || draft.restLinkedCompositeFk != null) {
    for (CompositeItemDraft item in items) {
      if (item.isTransfer || item.isLinked || item.staysOrdinary || item.transactionPk != null) continue;
      item
        ..linkedTransactionFk = draft.restLinkedTransactionFk
        ..linkedCompositeFk = draft.restLinkedCompositeFk
        ..linkType = draft.restLinkType;
    }
  }
  // Nothing is left to itemize, so the item that held the amount goes. One that is saved at 0 stays.
  int? held = draft.notItemizedIndex;
  if (held != null &&
      !keepEmptyRest &&
      items[held].amount == 0 &&
      items[held].savedAmount != 0 &&
      items.length > 1 &&
      !items[held].hasOwnDetails(goalAndBudgetsOfNewItem(draft))) {
    String? pk = items.removeAt(held).transactionPk;
    if (pk != null) draft.emptiedPks.add(pk);
  }
  if (draft.adoptPk != null &&
      !items.any((item) => item.transactionPk == draft.adoptPk)) {
    int? target;
    for (int i = 0; i < items.length; i++) {
      if (items[i].transactionPk == null && items[i].canBeRest) {
        target = i;
        break;
      }
    }
    target ??= items.indexWhere(
        (item) => item.transactionPk == null && !item.isTransfer);
    if (target >= 0) items[target].transactionPk = draft.adoptPk;
  }

  late String? result;
  double? totalBefore;
  double? totalAfter;
  List<String> deletedItems = [];
  // The rows of accounts that no longer pay a part of the purchase, with what each part was.
  Map<String, DeletedPart> partsGone = {};
  double paidBefore = 0;
  double paidAfter = 0;
  await db.transaction(() async {
    DateTime now = modifiedAt ?? DateTime.now();
    Map<String, TransactionWallet> wallets = {
      for (TransactionWallet wallet in await db.select(db.wallets).get())
        wallet.walletPk: wallet
    };
    TransactionWallet? account = wallets[draft.walletPk];
    if (account == null) throw CompositeError("account-no-longer-exists");
    // An account in the currency of the items pays their amounts as they are.
    if (draft.currency?.originalCurrency == account.currency) draft.currency = null;
    if (draft.currency?.rate == 0 && items.any((item) => item.amount != 0)) {
      throw CompositeError("payment-rate-missing");
    }
    _ItemAmounts amounts = _amountsOf(items, draft.currency, decimals: account.decimals);
    totalAfter = draft.total == null || draft.currency == null
        ? draft.total
        : sumOf(amounts.account);

    if (draft.compositePk != null) {
      totalBefore = (await (db.select(db.compositeTransactions)
                ..where((c) => c.compositePk.equals(draft.compositePk!)))
              .getSingleOrNull())
          ?.total;
    }
    List<Transaction> existingItems = draft.compositePk == null
        ? []
        : await itemsOf(db, draft.compositePk!);
    Map<String, Transaction> base = {
      for (Transaction t in existingItems) t.transactionPk: t,
    };
    for (CompositeItemDraft item in items) {
      String? pk = item.transactionPk;
      if (pk != null && !base.containsKey(pk)) {
        Transaction? row = await db.tryGetTransactionFromPk(pk);
        if (row != null) base[pk] = row;
      }
    }

    // A category can be a subcategory by now, or come from a title that belongs to one.
    Map<(String, String?), (String, String?)?> known = {};
    for (CompositeItemDraft item in items) {
      if (item.isTransfer) continue;
      (String, String?) given = (item.categoryPk!, item.subCategoryPk);
      if (!known.containsKey(given)) {
        known[given] = await existingCategory(db, given.$1, given.$2);
      }
      (String, String?)? category = known[given];
      if (category == null) throw CompositeError("category-no-longer-exists");
      item.categoryPk = category.$1;
      item.subCategoryPk = category.$2;
    }

    // A link holds only while its main transaction is there and the rules allow it.
    Map<String, Transaction> mains =
        await mainTransactions(db, [for (CompositeItemDraft item in items) ?item.mainKey]);
    for (CompositeItemDraft item in items) {
      if (!item.isLinked) continue;
      Transaction? main = mains[item.mainKey];
      item.linkType ??= TransactionLinkType.refund;
      if (item.isTransfer ||
          main == null ||
          (draft.compositePk != null && main.compositeFk == draft.compositePk) ||
          !linkFits(main, income: item.income, type: item.linkType!)) {
        item.clearLink();
      }
    }

    // Items the draft dropped go, with their legs.
    Set<String> kept = {
      for (CompositeItemDraft item in items)
        if (item.transactionPk != null) item.transactionPk!
    };
    List<String> toDelete = [];
    for (Transaction t in existingItems) {
      if (kept.contains(t.transactionPk)) continue;
      toDelete.add(t.transactionPk);
      deletedItems.add(t.transactionPk);
      if (t.pairedTransactionFk != null) toDelete.add(t.pairedTransactionFk!);
    }
    // An item that stopped being a transfer drops its leg; a transfer item keeps the leg it has.
    for (CompositeItemDraft item in items) {
      String? oldLeg = base[item.transactionPk]?.pairedTransactionFk;
      if (oldLeg == null) continue;
      if (item.isTransfer) {
        item.legPk ??= oldLeg;
      } else {
        toDelete.add(oldLeg);
      }
    }
    if (toDelete.isNotEmpty && purchasePrice(existingItems) != null) {
      paidBefore = sumOf(existingItems.map((t) => t.amount));
      paidAfter = sumOf(amounts.account);
      for (Transaction t in existingItems) {
        if (!isMoneyFromAccount(t) || !toDelete.contains(t.pairedTransactionFk)) continue;
        partsGone[t.pairedTransactionFk!] = (
          itemPk: t.transactionPk,
          compositePk: draft.compositePk!,
          amount: draft.currency == null ? t.amount : t.originalAmount ?? t.amount,
          survivorPk: null,
          offPrice: false,
        );
      }
    }
    if (items.any((item) => item.isTransfer)) {
      await initializeBalanceCorrectionCategory();
    }

    String compositePk = draft.compositePk ?? uuid.v4();
    bool dissolve = items.length < 2;
    Set<String> categoriesUsed = {};
    List<Transaction> rows = [];
    Map<String, Set<String>> offWordsOf = {};

    for (int i = 0; i < items.length; i++) {
      CompositeItemDraft item = items[i];
      Transaction? old = base[item.transactionPk];
      String pk = item.transactionPk ?? uuid.v4();
      item.transactionPk = pk;
      String categoryPk =
          item.isTransfer ? balanceCorrectionCategoryPk : item.categoryPk!;
      double amount = amounts.account[i];
      double? original = amounts.original[i];
      String name = item.name.trim();
      String note = item.note.trim();
      Set<String> offWords = item.offWords;
      if (dissolve) {
        String title = draft.name.trim();
        bool moveName = keepTitle && title != "" && name != title;
        List<(String, Set<String>)> parts = [
          (draft.note.trim(), draft.offWords),
          if (moveName) (name, machineWordsOf(name)),
          (note, item.offWords),
        ];
        offWords = offWordsOfJoined(parts);
        note = parts.map((part) => part.$1).where((n) => n != "").join("\n");
        if (moveName || name == "") name = title;
      }
      offWordsOf[pk] = offWords;
      bool hasQuantity = !dissolve && !item.isTransfer && item.quantity != null;
      Transaction row = Transaction(
        transactionPk: pk,
        pairedTransactionFk: null,
        name: name,
        amount: amount,
        note: note,
        categoryFk: categoryPk,
        subCategoryFk: item.isTransfer ? null : item.subCategoryPk,
        walletFk: draft.walletPk,
        dateCreated: draft.date,
        dateTimeModified: now,
        originalDateDue: old?.originalDateDue,
        income: item.income,
        paid: draft.paid,
        skipPaid: draft.skipPaid,
        methodAdded: draft.methodAdded,
        transactionOwnerEmail: old?.transactionOwnerEmail,
        transactionOriginalOwnerEmail: old?.transactionOriginalOwnerEmail,
        objectiveFk: item.isTransfer ? null : item.objectiveFk,
        sharedReferenceBudgetPk: item.isTransfer ? null : item.manualBudgetFk,
        budgetFksExclude: item.isTransfer ? null : item.budgetFksExclude,
        exchangeRate: draft.exchangeRate,
        exchangeRateCurrency: draft.exchangeRateCurrency,
        exchangeRateOrigin: draft.exchangeRateOrigin,
        compositeFk: dissolve ? null : compositePk,
        compositeOrder: dissolve ? null : i,
        quantity: hasQuantity ? item.quantity : null,
        quantityUnit: hasQuantity ? item.quantityUnit : null,
        unitPrice: hasQuantity ? item.unitPrice : null,
        linkedTransactionFk: item.linkedTransactionFk,
        linkedCompositeFk: item.linkedCompositeFk ??
            (old?.linkedCompositeFk == null ? null : linkTakenOff),
        linkType: item.isLinked ? item.linkType : null,
      );
      row = _withItemCurrency(row, amounts.whole, original: original);
      row = draft.schedule.on(row);
      categoriesUsed.add(categoryPk);
      if (row.subCategoryFk != null) categoriesUsed.add(row.subCategoryFk!);

      if (item.isTransfer) {
        TransactionWallet? other = wallets[item.transferWalletPk];
        if (other == null) throw CompositeError("account-no-longer-exists");
        Transaction? oldLeg = item.legPk == null
            ? null
            : await db.tryGetTransactionFromPk(item.legPk!);
        double? oldAmount = original == null ? old?.amount : old?.originalAmount;
        double? leg = transferLegAmount(
          itemAmount: original ?? amount,
          currency: original == null ? null : amounts.whole!.originalCurrency,
          accountAmount: amount,
          from: account,
          to: other,
          date: draft.date,
          draftLegAmount: item.legAmount,
          uneven: item.unevenSides,
          saved: oldAmount == null || oldLeg == null
              ? null
              : (
                  amount: oldAmount,
                  currency: original == null ? wallets[old!.walletFk]?.currency : old!.originalCurrency,
                  legAmount: oldLeg.amount,
                  legWalletPk: oldLeg.walletFk,
                ),
        );
        if (leg == null) throw CompositeError("transfer-item-rate-missing");
        String legPk = oldLeg?.transactionPk ?? item.legPk ?? uuid.v4();
        item.legPk = legPk;
        item.savedLegAmount = leg;
        item.savedLegWalletPk = other.walletPk;
        item.savedCurrency = draft.currencyIn(account);
        rows.add(draft.schedule.on(Transaction(
          transactionPk: legPk,
          name: name,
          amount: leg,
          note: oldLeg?.note ?? "",
          categoryFk: balanceCorrectionCategoryPk,
          walletFk: other.walletPk,
          dateCreated: draft.date,
          dateTimeModified: now,
          income: leg == 0 ? !item.income : leg > 0,
          paid: draft.paid,
          skipPaid: draft.skipPaid,
          methodAdded: oldLeg?.methodAdded ?? draft.methodAdded,
          exchangeRate: oldLeg?.exchangeRate,
          exchangeRateCurrency: oldLeg?.exchangeRateCurrency,
          exchangeRateOrigin: oldLeg?.exchangeRateOrigin,
        )));
        row = row.copyWith(pairedTransactionFk: Value(legPk));
      }
      item.savedAmount = signedForKind(item.amount, item.kind);
      if (item.payment != null) {
        item.payment = currencyOfTransaction(row, decimals: account.decimals);
      }
      rows.add(row);
    }

    // A chosen category that is gone leaves the composite to follow its items.
    (String, String?)? chosen = dissolve
        ? null
        : await existingCategory(db, draft.categoryPk, draft.subCategoryPk);
    if (chosen != null) {
      categoriesUsed.add(chosen.$1);
      if (chosen.$2 != null) categoriesUsed.add(chosen.$2!);
    }
    await _touchCategories(db, categoriesUsed, now);
    // What was linked to a deleted item belongs to the composite as a whole from now on.
    if (deletedItems.isNotEmpty && draft.compositePk != null) {
      await (db.update(db.transactions)..where((t) => t.linkedTransactionFk.isIn(deletedItems)))
          .write(TransactionsCompanion(
              linkedTransactionFk: const Value(null),
              linkedCompositeFk: Value(draft.compositePk),
              dateTimeModified: Value(now)));
    }
    if (toDelete.isNotEmpty) {
      await db.deleteTransactions(toDelete.toSet().toList());
    }
    for (Transaction row in rows) {
      await db
          .into(db.transactions)
          .insert(row.toCompanion(true), mode: InsertMode.insertOrReplace);
    }
    Map<String, String> created = await draft.unsavedLabels.insert({
      ...draft.tagPks,
      ...draft.personPks,
      for (CompositeItemDraft item in items) ...[...item.tagPks, ...item.personPks],
    });
    List<String> stored(List<String> pks) => [for (String pk in pks) created[pk] ?? pk];
    draft.tagPks = stored(draft.tagPks);
    draft.personPks = stored(draft.personPks);
    for (CompositeItemDraft item in items) {
      item.tagPks = stored(item.tagPks);
      item.personPks = stored(item.personPks);
      await setOffWords(db, item.transactionPk!, offWordsOf[item.transactionPk]!);
    }

    if (dissolve) {
      if (draft.compositePk != null) {
        if (items.length == 1) {
          await _moveLinksToRow(db, draft.compositePk!, items.single.transactionPk!, now);
        }
        await _deleteHeader(db, draft.compositePk!);
        if (items.length == 1) {
          for (var hook in CompositeHooks.onMerge) {
            await hook(draft.compositePk!, items.single.transactionPk!);
          }
        }
      }
      result = null;
    } else {
      await db.into(db.compositeTransactions).insert(
            CompositeTransactionsCompanion(
              compositePk: Value(compositePk),
              name: Value(draft.name.trim()),
              note: Value(draft.note.trim()),
              dismissedHashtags: Value(encodeOffWords(draft.offWords)),
              total: Value(totalAfter),
              source: Value(draft.source),
              dateCreated: Value(draft.date),
              dateTimeModified: Value(now),
              categoryFk: Value(chosen?.$1),
              subCategoryFk: Value(chosen?.$2),
            ),
            mode: InsertMode.insertOrReplace,
          );
      result = compositePk;
      if (draft.adoptPk != null && draft.compositePk == null) {
        await _moveLinksToComposite(db, draft.adoptPk!, compositePk, now);
        for (var hook in CompositeHooks.onSplit) {
          await hook(draft.adoptPk!, compositePk);
        }
      }
      if (deletedItems.isNotEmpty) await _dropUnfitLinks(db, compositePk, now);
    }
    await settleSavedNotes(
      db,
      shared: linksOfPks(draft.tagPks, draft.personPks),
      own: {
        for (CompositeItemDraft item in items)
          item.transactionPk!: linksOfPks(item.tagPks, item.personPks),
      },
    );
  });
  for (String pk in draft.emptiedPks) {
    if (deletedItems.remove(pk)) hideDeletedTransaction(pk);
  }
  draft.emptiedPks = {};
  if (deletedItems.isNotEmpty) {
    // With an unchanged total, the rest took up the amounts.
    bool keptTotal = totalBefore != null && totalBefore == totalAfter;
    rememberDeletedAmounts(
        deletedItems,
        keptTotal
            ? items.where((item) => item.canBeRest).firstOrNull?.transactionPk
            : null);
  }
  for (MapEntry<String, DeletedPart> gone in partsGone.entries) {
    rememberDeletedPart(gone.key, (
      itemPk: gone.value.itemPk,
      compositePk: gone.value.compositePk,
      amount: gone.value.amount,
      survivorPk: result == null && items.length == 1 ? items.single.transactionPk : null,
      offPrice: (paidAfter - paidBefore).abs() < 0.005,
    ));
    // The row of the account stands for the part in the activity log, as in the lists.
    if (deletedItems.contains(gone.value.itemPk)) hideDeletedTransaction(gone.value.itemPk);
  }
  draft.compositePk = result;
  draft.items = items;
  draft.adoptPk = null;
  return result;
}

// What each item of a composite pays: from the account, and in the original currency when it has one. `whole` holds
// the two amounts of those items together, or null when none has one.
typedef _ItemAmounts = ({List<double> account, List<double?> original, TransactionCurrency? whole});

// Works out what the items of a draft pay. In a draft with a `currency`, the account's amount is split over all of
// them. What other accounts paid keeps the amount that it has, or gets the rate of the draft, and the rest is split over
// the others. In one without, the items that have a payment of their own keep it, and an amount that changed counts as typed
// by the user.
_ItemAmounts _amountsOf(List<CompositeItemDraft> items, TransactionCurrency? currency, {required int decimals}) {
  List<double> amounts = [for (CompositeItemDraft item in items) signedForKind(item.amount, item.kind)];
  if (currency != null) {
    TransactionCurrency whole = currency.withDecimals(decimals).withOriginalAmount(sumOf(amounts));
    return (
      account: splitWithPayments(
        amounts,
        [
          for (int i = 0; i < items.length; i++)
            if (items[i].isTransfer && items[i].income)
              items[i].accountAmountIn(whole) ?? roundAmount(amounts[i] * whole.rate, decimals)
            else
              null,
        ],
        whole,
      ),
      original: amounts,
      whole: whole,
    );
  }
  TransactionCurrency? shared = items.map((item) => item.payment).nonNulls.firstOrNull;
  if (shared == null) return (account: amounts, original: [for (double _ in amounts) null], whole: null);
  double signed(double value, double like) => like.isNegative ? -value.abs() : value.abs();
  List<double?> originals = [
    for (int i = 0; i < items.length; i++)
      if (items[i].payment case TransactionCurrency p when p.originalCurrency == shared.originalCurrency)
        signed(p.originalAmount, amounts[i])
      else
        null,
  ];
  List<int> foreign = [
    for (int i = 0; i < items.length; i++)
      if (originals[i] != null) i,
  ];
  bool changed = foreign.any((i) => amounts[i] != signed(items[i].payment!.accountAmount, amounts[i]));
  TransactionCurrency whole = TransactionCurrency(
    originalAmount: sumOf(foreign.map((i) => originals[i]!)),
    originalCurrency: shared.originalCurrency,
    accountAmount: roundAmount(sumOf(foreign.map((i) => amounts[i])), decimals),
    source: shared.source,
    rate: shared.rate,
    decimals: decimals,
  );
  if (changed) {
    whole = whole.withAccountAmount(whole.accountAmount);
    List<double> shares = splitAccountAmount([for (int i in foreign) originals[i]!],
        rate: whole.rate, accountAmount: whole.accountAmount, decimals: decimals);
    for (int n = 0; n < foreign.length; n++) {
      amounts[foreign[n]] = shares[n];
    }
  }
  return (account: amounts, original: originals, whole: whole);
}

// Returns what isn't itemized as an item with the key `key`, or null when nothing is left.
CompositeItemDraft? notItemizedItemOf(CompositeDraft draft, {required String key}) => draft.notItemized == 0
    ? null
    : (CompositeItemDraft(
        transactionPk: key,
        amount: draft.notItemized,
        kind: draft.notItemized > 0 ? CompositeItemKind.income : CompositeItemKind.expense,
        categoryPk: draft.rootCategory?.categoryPk,
        subCategoryPk: draft.rootCategory?.subCategoryPk,
        linkedTransactionFk: draft.restLinkedTransactionFk,
        linkedCompositeFk: draft.restLinkedCompositeFk,
        linkType: draft.restLinkType,
      )..takeGoalAndBudgets(goalAndBudgetsOfNewItem(draft)));

// Returns the items of a draft as rows, for showing them and for linking others to them before they are saved. The key
// of a row is that of its item. What isn't itemized has no row.
List<Transaction> rowsOfDraft(CompositeDraft draft, TransactionWallet? account) {
  _ItemAmounts amounts = _amountsOf(draft.items, draft.currency, decimals: account?.decimals ?? 2);
  return [
    for (int i = 0; i < draft.items.length; i++)
      draft.schedule.on(_withItemCurrency(
        Transaction(
          transactionPk: draft.items[i].key,
          name: draft.items[i].name.trim(),
          amount: amounts.account[i],
          note: draft.items[i].note,
          categoryFk: draft.items[i].isTransfer
              ? balanceCorrectionCategoryPk
              : draft.items[i].categoryPk ?? "",
          subCategoryFk: draft.items[i].isTransfer ? null : draft.items[i].subCategoryPk,
          walletFk: draft.walletPk,
          dateCreated: draft.date,
          income: draft.items[i].income,
          paid: draft.paid,
          skipPaid: draft.skipPaid,
          budgetFksExclude: draft.items[i].budgetFksExclude,
          compositeFk: draft.compositePk,
          compositeOrder: i,
          linkedTransactionFk: draft.items[i].linkedTransactionFk,
          linkedCompositeFk: draft.items[i].linkedCompositeFk,
          linkType: draft.items[i].isLinked ? draft.items[i].linkType : null,
        ),
        amounts.whole,
        original: amounts.original[i],
      )),
  ];
}

// Returns an item's row with its original amount and the rate that the items share.
Transaction _withItemCurrency(Transaction row, TransactionCurrency? whole, {double? original}) {
  if (whole == null) return row;
  if (original != null) {
    return withShareOf(row, whole, originalAmount: original, accountAmount: row.amount);
  }
  return row.copyWith(
    exchangeRate: Value(whole.fixedRate),
    exchangeRateCurrency: Value(whole.fixedRate == null ? null : whole.originalCurrency),
    exchangeRateOrigin: const Value(FixedRateOrigin.user),
  );
}

// Returns what the other account of a transfer item of `draft` gets, signed, or null when no rate between the two
// currencies is known. `account` is the draft's own one and `other` the item's.
double? legAmountOf(
    CompositeItemDraft item, CompositeDraft draft, TransactionWallet account, TransactionWallet other) {
  TransactionCurrency? payment = draft.payment;
  return transferLegAmount(
    itemAmount: item.amount,
    currency: payment?.originalCurrency,
    accountAmount: payment == null
        ? null
        : item.accountAmountIn(payment) ?? roundAmount(item.amount * payment.rate, account.decimals),
    from: account,
    to: other,
    date: draft.date,
    draftLegAmount: item.legAmount,
    uneven: item.unevenSides,
    saved: item.savedTransfer,
  );
}

// The amount of a transfer item's leg. In one currency it is the item's amount negated, or with `uneven` the draft's own
// leg amount, or else the saved one. Across currencies it is the draft's own leg amount, or the saved leg scaled with the
// item so the transfer keeps its rate, or the item converted at the rate of its day, `date`, or else at the one known
// today. The saved leg counts only while the item has the currency and the other account that it was saved with. Returns
// null when nothing gives a rate.
//
// `currency` is that of `itemAmount` in a composite in another currency, and `accountAmount` what the item takes from
// its account. A leg in the account's currency then follows that, and one in `currency` holds the item's amount.
double? transferLegAmount({
  required double itemAmount,
  required TransactionWallet from,
  required TransactionWallet to,
  required DateTime date,
  String? currency,
  double? accountAmount,
  double? draftLegAmount,
  bool uneven = false,
  SavedTransfer? saved,
}) {
  double? even = from.currency == to.currency
      ? -(accountAmount ?? itemAmount)
      : currency != null && currency == to.currency
          ? roundToDecimals(-itemAmount, to.decimals)
          : null;
  if (even != null) {
    double? own = uneven ? draftLegAmount ?? (saved?.legWalletPk == to.walletPk ? saved!.legAmount : null) : null;
    if (own == null || own == 0) return even;
    return itemAmount == 0 ? saved?.legAmount ?? even : roundToDecimals(-itemAmount.sign * own.abs(), to.decimals);
  }
  int decimals = to.decimals;
  if (draftLegAmount != null && draftLegAmount != 0) {
    return roundToDecimals(-itemAmount.sign * draftLegAmount.abs(), decimals);
  }
  if (itemAmount == 0) return 0;
  String? itemCurrency = currency ?? from.currency;
  if (saved != null &&
      saved.amount != 0 &&
      saved.legWalletPk == to.walletPk &&
      saved.currency == itemCurrency) {
    return roundToDecimals(
        -itemAmount.sign * saved.legAmount.abs() * itemAmount.abs() / saved.amount.abs(),
        decimals);
  }
  double? rate = transferRateOn(date, itemCurrency, to.currency);
  return rate == null ? null : legAmount(itemAmount, rate, decimals);
}

// Gives the items of a stored composite the two amounts of `whole`, which are those of its items with an original
// amount: the bank's amount or an estimate. The items without one keep theirs, and a kept total becomes the sum of the
// items. A leg in the account's currency follows its item, unless it had another amount before. Without `modifiedAt`, the
// rows keep their modification time, as in setTransactionCurrency.
Future<void> setCompositeCurrency(FinanceDatabase db, String compositePk, TransactionCurrency whole,
        {DateTime? modifiedAt}) =>
    db.transaction(() async {
      List<Transaction> items = await itemsOf(db, compositePk);
      if (items.isEmpty) return;
      List<Transaction> changed = withItemsCurrency(items, whole);
      Future<void> write(Transaction t) => db.update(db.transactions).replace(
          modifiedAt == null ? t : t.copyWith(dateTimeModified: Value(modifiedAt)));
      TransactionWallet? account = await db.getWalletInstanceOrNull(items.first.walletFk);
      for (int i = 0; i < items.length; i++) {
        if (changed[i] != items[i]) await write(changed[i]);
        if (items[i].pairedTransactionFk == null || changed[i].amount == items[i].amount) continue;
        Transaction? leg = await db.tryGetTransactionFromPk(items[i].pairedTransactionFk!);
        if (leg == null || sidesDiffer(items[i].amount, leg.amount)) continue;
        TransactionWallet? other = await db.getWalletInstanceOrNull(leg.walletFk);
        if (account == null || other?.currency != account.currency) continue;
        await write(leg.copyWith(amount: -changed[i].amount, income: changed[i].amount < 0));
      }
      await totalsFollowItems(db, {compositePk}, modifiedAt: modifiedAt);
    });

// Brings a draft to the rate of its day, by the rules of §5.1 of docs/features/transaction-currency.md: an estimate at
// the rate of the day, and with `copied` any amount, because the rate and the charge belong to the payment that was
// copied. Without a known rate, the amounts stay. An item whose amount isn't the one of its payment was typed, and
// keeps it.
void toRateOfItsDay(CompositeDraft draft, TransactionWallet? account, {required bool copied, DatedRates? rates}) {
  TransactionCurrency moved(TransactionCurrency payment) {
    double? rate = accountRateOn(draft.date,
        currency: payment.originalCurrency, accountCurrency: account?.currency ?? "", rates: rates);
    if (rate == null) return payment;
    return copied ? payment.atDayRate(rate) : payment.onDayWithRate(rate);
  }

  if (draft.currency case TransactionCurrency before) {
    draft.currency = moved(before);
    if (copied || draft.currency!.rate != before.rate) {
      for (CompositeItemDraft item in draft.moneyFromAccounts) item.paidInAccount = null;
    }
  }
  for (CompositeItemDraft item in draft.items) {
    if (item.payment == null || item.amount.abs() != item.payment!.accountAmount.abs()) continue;
    TransactionCurrency payment = moved(item.payment!);
    double amount = item.amount.isNegative ? -payment.accountAmount.abs() : payment.accountAmount.abs();
    if (draft.total != null) {
      draft.total = sumOf([draft.total!, amount, -item.amount]);
    }
    item
      ..payment = payment
      ..amount = amount;
  }
}

// Makes the kept totals of composites the sums of their items, after a change that moved every item, such as another
// account currency. The headers keep their modification time when `modifiedAt` is null.
Future<void> totalsFollowItems(FinanceDatabase db, Set<String> compositePks,
    {required DateTime? modifiedAt}) async {
  for (CompositeTransaction header in await (db.select(db.compositeTransactions)
        ..where((c) => c.compositePk.isIn(compositePks) & c.total.isNotNull()))
      .get()) {
    double total = sumOf((await itemsOf(db, header.compositePk)).map((t) => t.amount));
    if (header.total == total) continue;
    await (db.update(db.compositeTransactions)
          ..where((c) => c.compositePk.equals(header.compositePk)))
        .write(CompositeTransactionsCompanion(
      total: Value(total),
      dateTimeModified: modifiedAt == null ? const Value.absent() : Value(modifiedAt),
    ));
  }
}

// Marks the categories rows use as still needed, so sync keeps them, as createOrUpdateTransaction
// does for one row.
Future<void> _touchCategories(
    FinanceDatabase db, Set<String> categoryPks, DateTime now) async {
  for (String categoryPk in categoryPks) {
    TransactionCategory category;
    try {
      category = await db.getCategoryInstance(categoryPk);
    } catch (e) {
      throw CompositeError("category-no-longer-exists");
    }
    await db.createOrUpdateCategory(
      category.copyWith(dateTimeModified: Value(now)),
      updateSharedEntry: false,
    );
  }
}

// Links what was linked to the transaction `transactionPk`, which is being split, to its composite.
Future<void> _moveLinksToComposite(
        FinanceDatabase db, String transactionPk, String compositePk, DateTime now) =>
    (db.update(db.transactions)..where((t) => t.linkedTransactionFk.equals(transactionPk)))
        .write(TransactionsCompanion(
            linkedTransactionFk: const Value(null),
            linkedCompositeFk: Value(compositePk),
            dateTimeModified: Value(now)));

// Links what was linked to a whole composite to the row `transactionPk`, which takes its place. A link that
// the rules don't allow there is cleared.
Future<void> _moveLinksToRow(
    FinanceDatabase db, String compositePk, String transactionPk, DateTime now) async {
  Transaction? main = await db.tryGetTransactionFromPk(transactionPk);
  for (Transaction t in await (db.select(db.transactions)
        ..where((t) => t.linkedCompositeFk.equals(compositePk)))
      .get()) {
    bool fits = main != null &&
        linkFits(withoutComposite(main), income: t.income, type: t.linkType ?? TransactionLinkType.refund);
    await db.into(db.transactions).insert(
        withLink(t, fits ? main : null, t.linkType)
            .copyWith(dateTimeModified: Value(now))
            .toCompanion(true),
        mode: InsertMode.insertOrReplace);
  }
}

// Clears the links to a whole composite that the rules don't allow, such as money that was given back for an income item
// which is gone.
Future<void> _dropUnfitLinks(FinanceDatabase db, String compositePk, DateTime now) async {
  Transaction? whole = await mainTransaction(db, wholeCompositeKey(compositePk));
  for (Transaction t in await (db.select(db.transactions)
        ..where((t) => t.linkedCompositeFk.equals(compositePk)))
      .get()) {
    if (whole != null &&
        linkFits(whole, income: t.income, type: t.linkType ?? TransactionLinkType.refund)) continue;
    await db.into(db.transactions).insert(
        withLink(t, null, null).copyWith(dateTimeModified: Value(now)).toCompanion(true),
        mode: InsertMode.insertOrReplace);
  }
}

// Deletes the header of a composite. What is still linked to the whole composite loses its link.
Future<void> _deleteHeader(FinanceDatabase db, String compositePk) async {
  await (db.update(db.transactions)..where((t) => t.linkedCompositeFk.equals(compositePk)))
      .write(TransactionsCompanion(
          linkedCompositeFk: const Value(linkTakenOff),
          linkType: const Value(null),
          dateTimeModified: Value(DateTime.now())));
  await db.createDeleteLog(DeleteLogType.CompositeTransaction, compositePk);
  await (db.delete(db.compositeTransactions)
        ..where((c) => c.compositePk.equals(compositePk)))
      .go();
}

// Gives the other side of `item` the name of its composite, which the item takes when it leaves that. The two are a
// transfer of their own then, with one title.
Future<void> _nameLeg(FinanceDatabase db, Transaction item, String name, DateTime now) =>
    (db.update(db.transactions)
          ..where((t) => t.transactionPk.equalsNullable(item.pairedTransactionFk) & t.name.trim().equals("")))
        .write(TransactionsCompanion(name: Value(name), dateTimeModified: Value(now)));

// Turns a composite back into one plain transaction in `categoryPk` and `subCategoryPk`. The rest, or
// else the first expense or income item, survives with the sum of the expense and income items, the
// composite's name and note, and every item's tags. Without a `subCategoryPk`, the row keeps its own
// subcategory when it is in `categoryPk` already. Transfer items stay as stand-alone transfers with
// their legs. Returns the surviving transaction's key, or null when the composite has no expense or
// income item.
Future<String?> mergeComposite(
    FinanceDatabase db, String compositePk, String categoryPk,
    {Value<String?> subCategoryPk = const Value.absent()}) async {
  CompositeTransaction? header = await (db.select(db.compositeTransactions)
        ..where((c) => c.compositePk.equals(compositePk)))
      .getSingleOrNull();
  List<Transaction> items = await itemsOf(db, compositePk);
  List<Transaction> flows =
      items.where((t) => t.categoryFk != balanceCorrectionCategoryPk).toList();
  if (header == null || flows.isEmpty) return null;
  Transaction survivor = flows.firstWhere(
      (t) => t.name.trim() == "" && t.quantity == null,
      orElse: () => flows.first);
  EntryNotes notes = (await loadEntryNotes(db, compositePks: [compositePk])).single;
  Map<String, RowNote> rowNotes = {for (RowNote row in notes.rows) row.transactionPk: row};
  Set<String> allLinks = {for (Transaction t in flows) ...rowNotes[t.transactionPk]!.links};
  double total = sumOf(flows.map((t) => t.amount));
  TransactionCurrency? currency = currencyOfItems(flows);
  DateTime now = DateTime.now();
  await db.transaction(() async {
    await _touchCategories(
        db,
        {
          categoryPk,
          if (subCategoryPk.present && subCategoryPk.value != null)
            subCategoryPk.value!,
        },
        now);
    for (Transaction t in items) {
      if (t.categoryFk != balanceCorrectionCategoryPk) continue;
      if (t.name.trim() == "") await _nameLeg(db, t, header.name, now);
      await db.into(db.transactions).insert(
          withoutComposite(t)
              .copyWith(
                name: t.name.trim() == "" ? header.name : t.name,
                dateTimeModified: Value(now),
              )
              .toCompanion(true),
          mode: InsertMode.insertOrReplace);
    }
    // What is linked to the merged items or to the whole composite follows the row that holds them all.
    List<String> merged = [
      for (Transaction t in flows)
        if (t.transactionPk != survivor.transactionPk) t.transactionPk
    ];
    await (db.update(db.transactions)
          ..where((t) => t.linkedTransactionFk.isIn(merged)))
        .write(TransactionsCompanion(
            linkedTransactionFk: Value(survivor.transactionPk),
            dateTimeModified: Value(now)));
    await db.deleteTransactions(merged);
    // The merged payment takes the original amounts together, and everything that the account paid.
    Transaction holder = currency == null || total == 0 || total.isNegative != currency.originalAmount.isNegative
        ? withoutTransactionCurrency(survivor)
        : withTransactionCurrency(
            survivor,
            TransactionCurrency.withAmounts(
              originalAmount: currency.originalAmount,
              originalCurrency: currency.originalCurrency,
              accountAmount: total,
              source: currency.source,
            ));
    await db.into(db.transactions).insert(
        holder
            .copyWith(
              name: header.name,
              note: [header.note, survivor.note]
                  .where((n) => n.trim() != "")
                  .join("\n"),
              amount: total,
              income: total == 0 ? survivor.income : total > 0,
              categoryFk: categoryPk,
              subCategoryFk: subCategoryPk.present
                  ? subCategoryPk
                  : Value(categoryPk == survivor.categoryFk
                      ? survivor.subCategoryFk
                      : null),
              compositeFk: Value(null),
              compositeOrder: Value(null),
              quantity: Value(null),
              quantityUnit: Value(null),
              unitPrice: Value(null),
              dateTimeModified: Value(now),
            )
            .toCompanion(true),
        mode: InsertMode.insertOrReplace);
    await setOffWords(
      db,
      survivor.transactionPk,
      offWordsOfJoined([
        (header.note, notes.sharedOff),
        (survivor.note, rowNotes[survivor.transactionPk]!.off),
      ]),
    );
    await settleSavedNotes(db, own: {
      survivor.transactionPk: allLinks,
      // A transfer that stays on its own keeps the tags that it had from the receipt.
      for (Transaction t in items)
        if (t.categoryFk == balanceCorrectionCategoryPk) t.transactionPk: rowNotes[t.transactionPk]!.links,
    });
    await _moveLinksToRow(db, compositePk, survivor.transactionPk, now);
    await _deleteHeader(db, compositePk);
    for (var hook in CompositeHooks.onMerge) {
      await hook(compositePk, survivor.transactionPk);
    }
  });
  rememberDeletedAmounts([
    for (Transaction t in flows)
      if (t.transactionPk != survivor.transactionPk) t.transactionPk
  ], survivor.transactionPk);
  return survivor.transactionPk;
}

// Deletes a composite: every item, the legs of transfer items, and the header.
Future<void> deleteComposite(FinanceDatabase db, String compositePk) async {
  List<Transaction> items = await itemsOf(db, compositePk);
  await db.transaction(() async {
    await db.deleteTransactions([
      for (Transaction t in items) ...[
        t.transactionPk,
        if (t.pairedTransactionFk != null) t.pairedTransactionFk!,
      ]
    ]);
    await _deleteHeader(db, compositePk);
  });
  for (var hook in CompositeHooks.onDeleted) {
    await hook(CashcavalEntryRef(compositePk: compositePk));
  }
}

// Returns the transfer item a leg belongs to, or null when the row is no leg.
Future<Transaction?> itemOfLeg(FinanceDatabase db, String legPk) {
  return (db.select(db.transactions)
        ..where((t) =>
            t.pairedTransactionFk.equals(legPk) & t.compositeFk.isNotNull())
        ..limit(1))
      .getSingleOrNull();
}

// Returns what the other side of a transfer item is called while the item has no name of its own: the name of the
// composite that has the item. The names are by the key of that side, for the ones in `legPks`, or for all of them.
Future<Map<String, String>> purchaseNamesOfLegs(FinanceDatabase db, {Set<String>? legPks}) async {
  if (legPks?.isEmpty == true) return const {};
  List<QueryRow> rows = await db.customSelect(
    "SELECT t.paired_transaction_fk AS leg, c.name FROM transactions t "
    "JOIN composite_transactions c ON c.composite_pk = t.composite_fk "
    "WHERE t.paired_transaction_fk IS NOT NULL AND TRIM(c.name) <> ''"
    "${legPks == null ? "" : " AND t.paired_transaction_fk IN (${List.filled(legPks.length, "?").join(", ")})"}",
    variables: [for (String pk in legPks ?? const {}) Variable(pk)],
  ).get();
  return {for (QueryRow row in rows) row.read<String>("leg"): row.read<String>("name")};
}

// Returns the names of the composites of the rows without a title among `pks`: items, and the other sides of transfer items.
Future<Map<String, String>> receiptNamesOf(FinanceDatabase db, Iterable<String> pks) async {
  Map<String, String> names = {};
  for (String pk in pks) {
    Transaction? row = await db.tryGetTransactionFromPk(pk);
    if (row == null || row.name.trim() != "") continue;
    String? compositePk = row.compositeFk ??
        (row.categoryFk == balanceCorrectionCategoryPk ? (await itemOfLeg(db, pk))?.compositeFk : null);
    if (compositePk == null) continue;
    CompositeTransaction? header = await (db.select(db.compositeTransactions)
          ..where((c) => c.compositePk.equals(compositePk)))
        .getSingleOrNull();
    if (header != null && header.name.trim() != "") names[pk] = header.name.trim();
  }
  return names;
}

// Another account's part of a purchase, or a friend's share: the name of the composite, and the accounts that take part.
typedef PurchasePart = ({String name, Set<String> walletPks});

// Returns the other sides of the transfer items of all composites, by their keys.
Future<Map<String, PurchasePart>> purchaseParts(FinanceDatabase db) async {
  List<QueryRow> rows = await db
      .customSelect("SELECT i.composite_fk AS composite, c.name, i.wallet_fk AS main, l.transaction_pk AS leg, "
          "l.wallet_fk AS wallet FROM transactions i "
          "JOIN transactions l ON l.transaction_pk = i.paired_transaction_fk "
          "JOIN composite_transactions c ON c.composite_pk = i.composite_fk")
      .get();
  Map<String, Set<String>> accounts = {};
  for (QueryRow row in rows) {
    accounts
        .putIfAbsent(row.read<String>("composite"), () => {row.read<String>("main")})
        .add(row.read<String>("wallet"));
  }
  return {
    for (QueryRow row in rows)
      row.read<String>("leg"): (name: row.read<String>("name"), walletPks: accounts[row.read<String>("composite")]!),
  };
}

// Deletes items of composites by key. A leg's key deletes its transfer item, and a transfer item
// takes its leg along. A composite that keeps its total still does (takeItemsOff), unless `lowerTotal`
// is set, and keeps its Not itemized amount (deletableItems), unless `alsoNotItemized` is set. A
// composite left with one item dissolves, one left with none goes. Keys of rows that are no items or legs
// are ignored. With `keepPaid`, also a composite whose total follows its items goes on paying what it did.
Future<void> deleteItems(FinanceDatabase db, List<String> pks,
    {bool lowerTotal = false, bool alsoNotItemized = false, bool keepPaid = false}) async {
  Map<String, Set<String>> byComposite = {};
  for (String pk in pks) {
    Transaction? row = await db.tryGetTransactionFromPk(pk);
    if (row == null) continue;
    if (row.compositeFk == null) {
      Transaction? item = await itemOfLeg(db, pk);
      if (item == null) continue;
      row = item;
    }
    byComposite.putIfAbsent(row.compositeFk!, () => {}).add(row.transactionPk);
  }
  for (MapEntry<String, Set<String>> entry in byComposite.entries) {
    CompositeDraft? draft = await loadCompositeDraft(db, entry.key);
    if (draft == null) continue;
    Set<String> taken =
        alsoNotItemized ? entry.value : deletableItems(draft, entry.value);
    if (taken.isEmpty) continue;
    if (keepPaid && !draft.isPurchaseOfSeveral) draft.total ??= draft.itemsSum;
    takeItemsOff(draft, taken, lowerTotal: lowerTotal, accountNames: {
      for (TransactionWallet w in await db.getAllWallets()) w.walletPk: w.name,
    });
    if (draft.items.isEmpty) {
      await deleteComposite(db, entry.key);
    } else {
      await saveComposite(db, draft);
    }
  }
}

// Brings a deleted transaction back, for the activity log, so that the amounts add up as before the
// deletion:
// - An item goes back into its composite, with the date, the account and the other shared fields that the
//   composite has now, and takes its amount from the row that took it up (putItemBack).
// - An item whose composite is gone comes back as a plain transaction, because an item opens through its
//   composite. When its amount went to the transaction that the composite became, that one gives it back.
// - A transfer item and its other side come back together, from either one.
// - The tags and people that its note names come back. The words that were turned off stay so, and a word that names
//   nothing makes no new tag. An item whose composite is gone also keeps the ones that it had by the composite's note.
// - What another account paid of a purchase is a part of it again (restorePart).
// A transaction that was stored under the placeholder key gets a key of its own.
Future<void> restoreDeletedTransaction(FinanceDatabase db, Transaction t) async {
  if (await restorePart(db, t)) return;
  if (t.compositeFk == null && t.categoryFk == balanceCorrectionCategoryPk) {
    Transaction? item = recentlyDeletedTransactions
        .map((entry) => entry.value)
        .where((d) => d.compositeFk != null && d.pairedTransactionFk == t.transactionPk)
        .lastOrNull;
    if (item != null && await db.tryGetTransactionFromPk(item.transactionPk) == null) {
      t = item;
    }
  }
  String deletedPk = t.transactionPk;
  String? holderPk = deletedAmountHolders[deletedPk];
  if (t.transactionPk == unsavedTransactionPk) {
    t = t.copyWith(transactionPk: uuid.v4());
  }
  if (t.compositeFk == null) t = await db.freeTransferLink(t);
  String? legPk = t.pairedTransactionFk;
  Transaction? leg = legPk == null ? null : await db.tryGetTransactionFromPk(legPk);
  Transaction? deletedLeg = legPk == null || leg != null || t.compositeFk == null
      ? null
      : getTransactionFromRecentlyDeleted(legPk);
  CompositeDraft? draft =
      t.compositeFk == null ? null : await loadCompositeDraft(db, t.compositeFk!);
  if (draft != null &&
      draft.items.any((item) => item.transactionPk == t.transactionPk)) return;
  Future<Set<String>> offWordsOf(Transaction row, String deletedPk) async =>
      {...?deletedOffWords[deletedPk], ...await unknownWordsOf(db, row.note)};

  await db.transaction(() async {
    if (draft != null) {
      CompositeItemDraft item =
          itemDraftOf(t,
              leg: leg ?? deletedLeg,
              currency: draft.currency,
              accountCurrency: (await db.getWalletInstanceOrNull(t.walletFk))?.currency,
              legCurrency: (await db.getWalletInstanceOrNull((leg ?? deletedLeg)?.walletFk ?? ""))?.currency)
            ..offWords = await offWordsOf(t, deletedPk);
      // The item has no stored row to compare with, so it brings the amount of its other side along.
      item.legAmount = (item.unevenSides ? leg ?? deletedLeg : deletedLeg)?.amount.abs();
      CompositeItemDraft? holder = deletedAmountHolders.containsKey(deletedPk)
          ? draft.items
              .where((i) => i.transactionPk == holderPk && i.canBeRest)
              .firstOrNull
          : _likelyHolder(draft, item);
      putItemBack(draft, item, t.compositeOrder, holder: holder);
    }
    if (draft != null && saveBlocker(draft) == null) {
      await saveComposite(db, draft);
    } else {
      // Also a transfer item that can't be saved with its composite: its other side is gone, or is in the
      // composite's account by now. The editor asks for the account.
      await db.createOrUpdateTransaction(draft == null ? withoutComposite(t) : t);
      if (deletedLeg != null) await db.createOrUpdateTransaction(deletedLeg);
      await setOffWords(db, t.transactionPk, await offWordsOf(t, deletedPk));
      if (deletedLeg != null) {
        await setOffWords(db, deletedLeg.transactionPk, await offWordsOf(deletedLeg, deletedLeg.transactionPk));
      }
      await settleSavedNotes(db, own: {
        t.transactionPk: draft == null ? {...?deletedLinks[deletedPk]} : const {},
        if (deletedLeg != null) deletedLeg.transactionPk: const {},
      });
      Transaction? holder = draft != null || holderPk == null
          ? null
          : await db.tryGetTransactionFromPk(holderPk);
      double left = holder == null ? 0 : _amountLeft(holder.amount, t.amount);
      if (holder != null && holder.compositeFk == null && left != 0) {
        await db.createOrUpdateTransaction(_givenBack(holder, t, left));
      }
    }
    // The other side came back too, so the log no longer offers it.
    if (deletedLeg != null) {
      await (db.delete(db.deleteLogs)
            ..where((l) =>
                l.type.equalsValue(DeleteLogType.Transaction) &
                l.entryPk.isIn([t.transactionPk, deletedLeg.transactionPk])))
          .go();
    }
  });
}

// The item that holds the amount of an item deleted by a version that didn't record it: the rest, when it
// is large enough. The editor moved the amount there, and the list lowered the total.
CompositeItemDraft? _likelyHolder(CompositeDraft draft, CompositeItemDraft item) {
  int? rest = draft.restIndex;
  if (!draft.keepTotal || rest == null) return null;
  double amount = draft.items[rest].amount;
  return amount == item.amount || _amountLeft(amount, item.amount) != 0
      ? draft.items[rest]
      : null;
}

// Returns the two amounts of transactions that become one composite: of those in the first original currency among
// them. The account's amount stays what they paid. It is an estimate when that of one of them is.
TransactionCurrency? _currencyOfRows(List<Transaction> rows, {required int decimals}) {
  String? currency = rows.map((t) => t.originalCurrency).nonNulls.firstOrNull;
  List<Transaction> foreign = [
    for (Transaction t in rows)
      if (currency != null && t.originalCurrency == currency && t.originalAmount != null) t,
  ];
  if (foreign.isEmpty) return null;
  Set<AccountAmountSource?> sources = {for (Transaction t in foreign) t.amountSource};
  return TransactionCurrency.withAmounts(
    originalAmount: sumOf(foreign.map((t) => t.originalAmount!)),
    originalCurrency: currency!,
    accountAmount: sumOf(foreign.map((t) => t.amount)),
    source: sources.length == 1
        ? sources.single!
        : foreign.any(hasEstimatedAmount)
            ? AccountAmountSource.userRate
            : AccountAmountSource.userAmount,
    decimals: decimals,
  );
}

// Turns 2–4 transactions of one account into a composite and returns its reference. A transfer leg
// among them becomes a transfer item paired with its other side. The other side of an item of another composite can't be
// among them, because it belongs to that one.
Future<CashcavalEntryRef> combineIntoComposite(
    FinanceDatabase db, List<String> transactionPks,
    {String? name}) async {
  List<Transaction> rows = [
    for (String pk in transactionPks) (await db.tryGetTransactionFromPk(pk))!,
  ];
  if (rows.length < 2 || rows.map((t) => t.walletFk).toSet().length != 1) {
    throw CompositeError("combine-needs-one-account");
  }
  for (Transaction t in rows) {
    if (t.categoryFk == balanceCorrectionCategoryPk && await itemOfLeg(db, t.transactionPk) != null) {
      throw CompositeError("combine-part-of-purchase");
    }
  }
  Map<String, RowNote> notes = {
    for (EntryNotes entry in await loadEntryNotes(db, transactionPks: transactionPks))
      for (RowNote row in entry.rows) row.transactionPk: row,
  };
  TransactionWallet? account = await db.getWalletInstanceOrNull(rows.first.walletFk);
  int decimals = account?.decimals ?? 2;
  TransactionCurrency? currency = _currencyOfRows(rows, decimals: decimals);
  // Payments in one currency make a composite in it. Otherwise each keeps its own amounts beside the others.
  bool inOneCurrency = currency != null &&
      rows.every((t) => t.originalAmount != null && t.originalCurrency == currency.originalCurrency);
  double amountOf(Transaction t) => inOneCurrency ? t.originalAmount! : t.amount;
  TransactionCurrency? paymentOf(Transaction t) =>
      inOneCurrency ? null : currencyOfTransaction(t, decimals: decimals);
  List<CompositeItemDraft> items = [];
  List<String> releasedLegs = [];
  for (Transaction t in rows) {
    if (t.categoryFk == balanceCorrectionCategoryPk) {
      Transaction? other = t.pairedTransactionFk != null
          ? await db.tryGetTransactionFromPk(t.pairedTransactionFk!)
          : await (db.select(db.transactions)
                ..where((o) => o.pairedTransactionFk.equals(t.transactionPk))
                ..limit(1))
              .getSingleOrNull();
      if (other != null) releasedLegs.add(other.transactionPk);
      items.add(CompositeItemDraft(
        transactionPk: t.transactionPk,
        name: t.name,
        amount: amountOf(t),
        payment: paymentOf(t),
        kind: CompositeItemKind.transfer,
        note: t.note,
        tagPks: pksOfLinks(LabelKind.tag, notes[t.transactionPk]!.links),
        personPks: pksOfLinks(LabelKind.person, notes[t.transactionPk]!.links),
        offWords: notes[t.transactionPk]!.off,
        transferWalletPk: other?.walletFk,
        transfersIn: t.income,
        legPk: other?.transactionPk,
        legAmount: other?.amount,
        unevenSides: other != null &&
            _hasOwnLeg(t, other,
                accountCurrency: account?.currency,
                legCurrency: (await db.getWalletInstanceOrNull(other.walletFk))?.currency),
        savedAmount: amountOf(t),
        savedCurrency: inOneCurrency ? currency.originalCurrency : account?.currency,
        savedLegAmount: other?.amount,
        savedLegWalletPk: other?.walletFk,
      ));
    } else {
      items.add(CompositeItemDraft(
        transactionPk: t.transactionPk,
        name: t.name,
        amount: amountOf(t),
        payment: paymentOf(t),
        kind: t.income ? CompositeItemKind.income : CompositeItemKind.expense,
        categoryPk: t.categoryFk,
        subCategoryPk: t.subCategoryFk,
        note: t.note,
        tagPks: pksOfLinks(LabelKind.tag, notes[t.transactionPk]!.links),
        personPks: pksOfLinks(LabelKind.person, notes[t.transactionPk]!.links),
        offWords: notes[t.transactionPk]!.off,
        objectiveFk: t.objectiveFk,
        manualBudgetFk: t.sharedReferenceBudgetPk,
        budgetFksExclude: t.budgetFksExclude,
        linkedTransactionFk: t.linkedTransactionFk,
        linkedCompositeFk: linkedCompositeOf(t),
        linkType: t.linkType,
      ));
    }
  }
  // The other side of a transfer may point at the row that becomes the item; the item holds the
  // link from now on.
  if (releasedLegs.isNotEmpty) {
    await (db.update(db.transactions)
          ..where((t) => t.transactionPk.isIn(releasedLegs)))
        .write(TransactionsCompanion(pairedTransactionFk: Value(null)));
  }
  Transaction first = rows.first;
  String? pk = await saveComposite(
    db,
    CompositeDraft(
      name: name ?? first.name,
      walletPk: first.walletFk,
      date: first.dateCreated,
      paid: first.paid,
      skipPaid: first.skipPaid,
      methodAdded: first.methodAdded,
      source: CompositeSource.external,
      items: items,
      currency: inOneCurrency ? currency : null,
      exchangeRate: currency == null ? first.exchangeRate : null,
      exchangeRateCurrency: currency == null ? first.exchangeRateCurrency : null,
      exchangeRateOrigin: currency == null ? first.exchangeRateOrigin : null,
      schedule: CompositeSchedule.of(first),
    ),
  );
  return CashcavalEntryRef(compositePk: pk);
}

// Lets the leg of each transfer item among `before` follow it, after a change that wrote the items alone, such as another
// day for an estimate. `before` holds the items as they were. A leg that had an amount of its own then stays.
Future<void> legsFollowItems(FinanceDatabase db, List<Transaction> before) async {
  for (Transaction old in before) {
    if (old.compositeFk == null || old.pairedTransactionFk == null) continue;
    Transaction? item = await db.tryGetTransactionFromPk(old.transactionPk);
    Transaction? leg = await db.tryGetTransactionFromPk(old.pairedTransactionFk!);
    if (item == null || leg == null || item.amount == old.amount) continue;
    String? currency = (await db.getWalletInstanceOrNull(leg.walletFk))?.currency;
    String? accountBefore = (await db.getWalletInstanceOrNull(old.walletFk))?.currency;
    String? account = (await db.getWalletInstanceOrNull(item.walletFk))?.currency;
    if (currency != account ||
        currency != accountBefore ||
        _hasOwnLeg(old, leg, accountCurrency: accountBefore, legCurrency: currency)) continue;
    await db.into(db.transactions).insert(
        leg
            .copyWith(amount: -item.amount, income: item.amount < 0, dateTimeModified: Value(DateTime.now()))
            .toCompanion(true),
        mode: InsertMode.insertOrReplace);
  }
}

// The amounts of both sides of each transfer item, by the item's key.
typedef TransferPairs = Map<String, (double, double)>;

Future<TransferPairs> transferPairsOf(FinanceDatabase db) async => {
      for (QueryRow row in await db
          .customSelect("SELECT i.transaction_pk AS pk, i.amount AS item, l.amount AS leg FROM transactions i "
              "JOIN transactions l ON l.transaction_pk = i.paired_transaction_fk WHERE i.composite_fk IS NOT NULL")
          .get())
        row.read<String>("pk"): (row.read<double>("item"), row.read<double>("leg")),
    };

// Makes the two sides of a transfer item equal again after a merge that took them from two different saves. That is so when
// neither device had the two amounts together before: `known` holds what each of them had. A pair that one of them had is
// the user's choice, also when its sides differ. The item says the amount, so every device comes to the same one.
Future<bool> mendMixedPairs(FinanceDatabase db, List<TransferPairs> known) async {
  bool changed = false;
  for (MapEntry<String, (double, double)> pair in (await transferPairsOf(db)).entries) {
    if (!sidesDiffer(pair.value.$1, pair.value.$2) || known.any((had) => had[pair.key] == pair.value)) continue;
    Transaction item = await db.getTransactionFromPk(pair.key);
    Transaction leg = await db.getTransactionFromPk(item.pairedTransactionFk!);
    TransactionWallet? from = await db.getWalletInstanceOrNull(item.walletFk);
    TransactionWallet? to = await db.getWalletInstanceOrNull(leg.walletFk);
    if (from == null || to == null) continue;
    double? amount = from.currency == to.currency
        ? -item.amount
        : item.originalAmount != null && item.originalCurrency == to.currency
            ? roundToDecimals(-item.originalAmount!, to.decimals)
            : null;
    if (amount == null || amount == leg.amount) continue;
    await db.into(db.transactions).insert(
        leg
            .copyWith(
                amount: amount,
                income: amount == 0 ? !item.income : amount > 0,
                dateTimeModified: Value(DateTime.now()))
            .toCompanion(true),
        mode: InsertMode.insertOrReplace);
    changed = true;
  }
  return changed;
}

// Gives the other side of a transfer item the amount that its bank reports, and leaves the item and the price as they are.
// `legPk` is its key. Returns false when the bank says that the money went the other way.
Future<bool> setLegAmount(FinanceDatabase db, String legPk, double amount) async {
  Transaction? row = await itemOfLeg(db, legPk);
  CompositeDraft? draft = row?.compositeFk == null ? null : await loadCompositeDraft(db, row!.compositeFk!);
  CompositeItemDraft? item = draft?.items.where((item) => item.legPk == legPk).firstOrNull;
  if (item == null || amount == 0 || (amount > 0) == item.income) return false;
  TransactionCurrency? currency = draft!.currency;
  TransactionWallet? account = await db.getWalletInstanceOrNull(draft.walletPk);
  TransactionWallet? other = await db.getWalletInstanceOrNull(item.transferWalletPk ?? "");
  bool ownRate = item.income && currency != null && account != null && other?.currency == account.currency;
  item
    ..legAmount = amount.abs()
    // Of a price in another currency, the bank says what the part was worth in the account's.
    ..paidInAccount = ownRate
        ? (original: item.amount, currency: currency.originalCurrency, account: amount.abs())
        : item.paidInAccount
    ..unevenSides = !ownRate;
  await saveComposite(db, draft, keepTitle: true, keepEmptyRest: true);
  return true;
}

// Restores the invariants after a sync merge or an import, where another device or other code may
// have changed one item alone. The two sides of a transfer item keep their amounts when they differ, because a user can
// choose that (`mendMixedPairs` finds the ones that a merge mixed up). Returns whether it changed anything.
Future<bool> repairComposites(FinanceDatabase db) async {
  bool changed = false;
  DateTime now = DateTime.now();
  await db.transaction(() async {
    Map<String, CompositeTransaction> headers = {
      for (CompositeTransaction c in await db.select(db.compositeTransactions).get())
        c.compositePk: c
    };
    List<Transaction> allItems = await (db.select(db.transactions)
          ..where((t) => t.compositeFk.isNotNull()))
        .get();
    Map<String, List<Transaction>> byComposite = {};
    for (Transaction t in allItems) {
      byComposite.putIfAbsent(t.compositeFk!, () => []).add(t);
    }

    // The rows that left their composite, which keep its tags in a note of their own.
    List<String> released = [];
    Future<void> write(Transaction row) async {
      changed = true;
      if (row.compositeFk == null) released.add(row.transactionPk);
      await db.into(db.transactions).insert(
          row.copyWith(dateTimeModified: Value(now)).toCompanion(true),
          mode: InsertMode.insertOrReplace);
    }

    for (MapEntry<String, List<Transaction>> entry in byComposite.entries) {
      CompositeTransaction? header = headers[entry.key];
      List<Transaction> items = entry.value;
      if (header == null) {
        for (Transaction t in items) {
          await write(withoutComposite(t));
        }
        continue;
      }
      if (items.length == 1) {
        Transaction last = items.single;
        if (last.name.trim() == "") await _nameLeg(db, last, header.name, now);
        await write(withoutComposite(last).copyWith(
          name: last.name.trim() == "" ? header.name : last.name,
          note: [header.note, last.note].where((n) => n.trim() != "").join("\n"),
        ));
        await setOffWords(
          db,
          last.transactionPk,
          offWordsOfJoined([
            (header.note, decodeOffWords(header.dismissedHashtags)),
            (last.note, await offWordsOfRow(db, last.transactionPk)),
          ]),
        );
        await _moveLinksToRow(db, header.compositePk, last.transactionPk, now);
        await _deleteHeader(db, header.compositePk);
        changed = true;
        continue;
      }
      Transaction newest = items.reduce((a, b) =>
          (b.dateTimeModified ?? DateTime(0)).isAfter(a.dateTimeModified ?? DateTime(0))
              ? b
              : a);
      // Gives a row the schedule of the newest item. Without one only the fields that would repeat it go, so
      // a composite that isn't scheduled is not written again for what no one reads there.
      Transaction scheduled(Transaction t) => isScheduledType(newest.type)
          ? CompositeSchedule.of(newest).on(t)
          : t.copyWith(
              type: Value(null),
              reoccurrence: Value(null),
              periodLength: Value(null),
              repeatDay: Value(null),
              endDate: Value(null),
            );
      items.sort((a, b) {
        int byOrder = (a.compositeOrder ?? 1 << 30).compareTo(b.compositeOrder ?? 1 << 30);
        return byOrder != 0 ? byOrder : a.transactionPk.compareTo(b.transactionPk);
      });
      TransactionWallet? from = await db.getWalletInstanceOrNull(newest.walletFk);
      List<Transaction> sharing = [
        for (int i = 0; i < items.length; i++)
          scheduled(items[i].copyWith(
            walletFk: newest.walletFk,
            dateCreated: newest.dateCreated,
            paid: newest.paid,
            skipPaid: newest.skipPaid,
            methodAdded: Value(newest.methodAdded),
            exchangeRate: Value(newest.exchangeRate),
            exchangeRateCurrency: Value(newest.exchangeRateCurrency),
            exchangeRateOrigin: Value(newest.exchangeRateOrigin),
            objectiveLoanFk: Value(null),
            compositeOrder: Value(i),
          )),
      ];
      sharing = repairedItemsCurrency(sharing,
          accountCurrency: from?.currency, decimals: from?.decimals ?? 2);
      for (int i = 0; i < items.length; i++) {
        Transaction t = items[i];
        Transaction fixed = sharing[i];
        if (fixed != t) await write(fixed);
        if (t.pairedTransactionFk != null) {
          Transaction? leg = await db.tryGetTransactionFromPk(t.pairedTransactionFk!);
          if (leg == null) continue;
          TransactionWallet? to = await db.getWalletInstanceOrNull(leg.walletFk);
          double legAmount = leg.amount;
          // Tells the sides apart by their sizes, because a leg can have the wrong sign.
          bool own = _hasOwnLeg(t, leg.copyWith(amount: t.amount < 0 ? leg.amount.abs() : -leg.amount.abs()),
              accountCurrency: from?.currency, legCurrency: to?.currency);
          if (!own && from != null && to != null && from.currency == to.currency) {
            legAmount = -fixed.amount;
          } else if (!own &&
              to != null &&
              fixed.originalAmount != null &&
              fixed.originalCurrency == to.currency) {
            legAmount = roundToDecimals(-fixed.originalAmount!, to.decimals);
          } else if (legAmount != 0 && legAmount.isNegative == fixed.amount.isNegative) {
            legAmount = -legAmount;
          }
          Transaction fixedLeg = scheduled(leg.copyWith(
            dateCreated: fixed.dateCreated,
            paid: fixed.paid,
            skipPaid: isScheduledType(newest.type) ? fixed.skipPaid : leg.skipPaid,
            amount: legAmount,
            income: legAmount == 0 ? !fixed.income : legAmount > 0,
            compositeFk: Value(null),
            compositeOrder: Value(null),
            pairedTransactionFk: Value(null),
            quantity: Value(null),
            quantityUnit: Value(null),
            unitPrice: Value(null),
          ));
          if (fixedLeg != leg) await write(fixedLeg);
        }
      }
      double? total = header.total;
      double sum = sumOf(sharing.map((t) => t.amount));
      if (total != null && sharing.any((t) => t.originalAmount != null)) {
        // The items of a payment in another currency always make up its total.
        if (total != sum) {
          changed = true;
          await totalsFollowItems(db, {header.compositePk}, modifiedAt: now);
          headers[header.compositePk] = header.copyWith(total: Value(sum));
        }
        continue;
      }
      // Two devices can change the total and the items of a bill apart. The rest then takes the difference. Without a
      // rest that can, and in a composite without a schedule, the total becomes the sum of the items instead.
      double missing = total == null ? 0 : roundToDecimals(total - sum, 9);
      if (total != null && missing != 0) {
        Transaction? rest = sharing
            .where((t) =>
                isScheduledType(t.type) &&
                t.categoryFk != balanceCorrectionCategoryPk &&
                t.name.trim() == "" &&
                t.quantity == null &&
                !isLinked(t))
            .firstOrNull;
        double amount = rest == null ? 0 : roundToDecimals(rest.amount + missing, 9);
        bool income = total == 0 ? rest?.income == true : total > 0;
        if (rest != null && (amount == 0 || (amount > 0) == income)) {
          await write((await db.getTransactionFromPk(rest.transactionPk))
              .copyWith(amount: amount, income: amount == 0 ? rest.income : amount > 0));
        } else {
          CompositeTransaction fixed =
              header.copyWith(total: Value(roundToDecimals(total - missing, 9)));
          headers[entry.key] = fixed;
          await db.into(db.compositeTransactions).insert(
              fixed.copyWith(dateTimeModified: Value(now)).toCompanion(true),
              mode: InsertMode.insertOrReplace);
          changed = true;
        }
      }
    }
    Map<String, TransactionCategory> categories = {
      for (TransactionCategory c in await db.select(db.categories).get())
        c.categoryPk: c
    };
    for (CompositeTransaction header in headers.values) {
      int items = byComposite[header.compositePk]?.length ?? 0;
      if (items == 0) {
        await _deleteHeader(db, header.compositePk);
        changed = true;
      } else if (items > 1) {
        CompositeTransaction? fixed = repairedCompositeCategory(header, categories);
        if (fixed == null) continue;
        await db.into(db.compositeTransactions).insert(
            fixed.copyWith(dateTimeModified: Value(now)).toCompanion(true),
            mode: InsertMode.insertOrReplace);
        changed = true;
      }
    }
    await keepLinksInNotes(db, released);
    if (await mendPurchases(db)) changed = true;
  });
  return changed;
}

// What lists need to know about composites: each header, its items' total and count, its category
// (the chosen one, or else the one that holds most of its items' value), and for each leg the item it
// belongs to.
class AllComposites {
  const AllComposites({
    required this.byPk,
    required this.totals,
    required this.itemCounts,
    required this.categoryByComposite,
    required this.itemByLegPk,
    this.accountAcross = const {},
    this.openItemOf = const {},
    this.prices = const {},
    this.shownCounts = const {},
  });
  const AllComposites.empty()
      : byPk = const {},
        totals = const {},
        itemCounts = const {},
        categoryByComposite = const {},
        itemByLegPk = const {},
        accountAcross = const {},
        openItemOf = const {},
        prices = const {},
        shownCounts = const {};

  final Map<String, CompositeTransaction> byPk;
  final Map<String, double> totals;
  final Map<String, int> itemCounts;
  // Has no entry for a composite of only transfer items without a chosen category.
  final Map<String, TransactionCategory> categoryByComposite;
  final Map<String, Transaction> itemByLegPk;
  // The account at the other end of each side of a transfer, by the key of the side. It holds every transfer, with items
  // or without.
  final Map<String, String> accountAcross;
  // The key of the row that holds what is not itemized (openItemAt), by the composite's key. Lists show no item for it.
  final Map<String, String> openItemOf;
  // What each purchase cost that several accounts paid, signed (purchasePrice), by the composite's key.
  final Map<String, double> prices;

  // How many of the items of each composite lists show: neither what is not itemized, nor what other accounts paid.
  final Map<String, int> shownCounts;

  // The amount a composite stands for: its kept total, or the sum of its items.
  double totalOf(String compositePk) =>
      byPk[compositePk]?.total ?? totals[compositePk] ?? 0;

  // How many rows of a list the selected keys `pks` are. What other accounts paid of a purchase, and what is not itemized,
  // are selected with their transaction and have no row of their own. A transaction without items is one row.
  int rowsAmong(Iterable<String> pks) {
    Set<String> selected = pks.toSet();
    Set<String> paid = {
      for (MapEntry<String, Transaction> leg in itemByLegPk.entries)
        if (leg.value.income && prices.containsKey(leg.value.compositeFk)) ...[
          leg.value.transactionPk,
          if (selected.contains(leg.value.transactionPk)) leg.key,
        ],
    };
    Set<String> withoutRow = {
      for (MapEntry<String, String> open in openItemOf.entries)
        if ((shownCounts[open.key] ?? 0) > 0) open.value,
    };
    return selected.where((pk) => !paid.contains(pk) && !withoutRow.contains(pk)).length;
  }

  bool isNotItemized(Transaction t) => t.compositeFk != null && openItemOf[t.compositeFk] == t.transactionPk;

  // What lists call a composite: its name, or null without one. A purchase that several accounts paid and that has no
  // items is called after its category then, like a plain transaction.
  String? titleOf(String? compositePk) {
    String name = byPk[compositePk]?.name.trim() ?? "";
    if (name != "") return name;
    return prices.containsKey(compositePk) && shownCounts[compositePk] == 0
        ? categoryByComposite[compositePk]?.name
        : null;
  }

  // The name that a row without one of its own shows, or null for the name of its category. What is not itemized, and
  // both sides of a transfer item, are called after their composite.
  String? nameFor(Transaction t) {
    if (t.name.trim() != "") return null;
    String? compositePk = isNotItemized(t)
        ? t.compositeFk
        : t.categoryFk == balanceCorrectionCategoryPk
            ? t.compositeFk ?? itemByLegPk[t.transactionPk]?.compositeFk
            : null;
    return titleOf(compositePk);
  }

  // Whether both hold the same, so that lists can stay as they are.
  bool sameAs(AllComposites other) =>
      mapEquals(byPk, other.byPk) &&
      mapEquals(totals, other.totals) &&
      mapEquals(itemCounts, other.itemCounts) &&
      mapEquals(categoryByComposite, other.categoryByComposite) &&
      mapEquals(itemByLegPk, other.itemByLegPk) &&
      mapEquals(accountAcross, other.accountAcross) &&
      mapEquals(openItemOf, other.openItemOf) &&
      mapEquals(prices, other.prices) &&
      mapEquals(shownCounts, other.shownCounts);
}

// Whether `t`, an item of a composite, is money that another account brings in. In a purchase it is what that account
// paid of the price.
bool isMoneyFromAccount(Transaction t) => t.categoryFk == balanceCorrectionCategoryPk && t.income;

// Returns what a purchase cost that several accounts paid, signed: its items without the money that the other accounts
// brought in. Null for every other composite: an income, one that no other account paid for, and one that left its own
// account with more money.
double? purchasePrice(List<Transaction> items) {
  if (!items.any(isMoneyFromAccount) || sumOf(items.map((t) => t.amount)) > 0) return null;
  double price = sumOf([for (Transaction t in items) if (!isMoneyFromAccount(t)) t.amount]);
  return price < 0 ? price : null;
}

// Emits the composites, and again when one of them changes. Every write to the transactions runs the queries, and every
// list of transactions reads the composites, so a write that changes none of them emits nothing.
Stream<AllComposites> watchAllCompositesIndexed(FinanceDatabase db) {
  return db
      .customSelect(
        "SELECT composite_fk, COUNT(*) AS n FROM transactions "
        "WHERE composite_fk IS NOT NULL GROUP BY composite_fk",
        readsFrom: {db.transactions, db.compositeTransactions, db.categories},
      )
      .watch()
      .asyncMap((_) => loadAllComposites(db))
      .distinct((a, b) => a.sameAs(b));
}

CategoryChoice? _categoryOfItem(Transaction t) => t.categoryFk == balanceCorrectionCategoryPk
    ? null
    : (categoryPk: t.categoryFk, subCategoryPk: t.subCategoryFk);

// Returns the category of a stored composite as a whole: the chosen one while it `exists`, or the one that holds the most
// of its items.
CategoryChoice? rootCategoryOf(CompositeTransaction? header, List<Transaction> items, {bool exists = true}) =>
    exists && header?.categoryFk != null
        ? (categoryPk: header!.categoryFk!, subCategoryPk: header.subCategoryFk)
        : largestCategory([
            for (Transaction t in items)
              if (_categoryOfItem(t) case CategoryChoice category) (category, t.amount),
          ]);

// Returns the item that holds what is not itemized in a stored composite whose category is `root`, or null.
Transaction? openRowOf(CompositeTransaction? header, List<Transaction> items, CategoryChoice? root) {
  double? total = header?.total;
  if (total == null) return null;
  int? at = openItemAt([
    for (Transaction t in items)
      (
        name: t.name,
        quantity: t.quantity,
        amount: t.amount,
        category: _categoryOfItem(t),
        link: mainKeyOf(t) == null ? null : (mainKeyOf(t)!, t.linkType),
      ),
  ], root: root, income: total - sumOf(items.where(isMoneyFromAccount).map((t) => t.amount)) >= 0);
  return at == null ? null : items[at];
}

Future<AllComposites> loadAllComposites(FinanceDatabase db) async {
  Map<String, CompositeTransaction> byPk = {
    for (CompositeTransaction c in await db.select(db.compositeTransactions).get())
      c.compositePk: c
  };
  List<Transaction> items = await (db.select(db.transactions)
        ..where((t) => t.compositeFk.isNotNull())
        ..orderBy([
          (t) => OrderingTerm.asc(t.compositeOrder),
          (t) => OrderingTerm.asc(t.transactionPk),
        ]))
      .get();
  Map<String, TransactionCategory> categories = {
    if (byPk.isNotEmpty)
      for (TransactionCategory c in await db.select(db.categories).get())
        c.categoryPk: c
  };
  Map<String, List<Transaction>> itemsOfComposite = {};
  for (Transaction t in items) {
    itemsOfComposite.putIfAbsent(t.compositeFk!, () => []).add(t);
  }
  Map<String, double> totals = {};
  Map<String, TransactionCategory> categoryByComposite = {};
  Map<String, String> openItemOf = {};
  Map<String, double> prices = {};
  Map<String, int> shownCounts = {};
  for (MapEntry<String, List<Transaction>> entry in itemsOfComposite.entries) {
    CompositeTransaction? header = byPk[entry.key];
    totals[entry.key] = sumOf(entry.value.map((t) => t.amount));
    CategoryChoice? root =
        rootCategoryOf(header, entry.value, exists: categories.containsKey(header?.categoryFk));
    if (categories[root?.categoryPk] case TransactionCategory category) {
      categoryByComposite[entry.key] = category;
    }
    if (openRowOf(header, entry.value, root) case Transaction open) {
      openItemOf[entry.key] = open.transactionPk;
    }
    double? price = purchasePrice(entry.value);
    if (price != null) prices[entry.key] = price;
    shownCounts[entry.key] = entry.value
        .where((t) => t.transactionPk != openItemOf[entry.key] && (price == null || !isMoneyFromAccount(t)))
        .length;
  }
  return AllComposites(
    byPk: byPk,
    totals: totals,
    itemCounts: {
      for (MapEntry<String, List<Transaction>> entry in itemsOfComposite.entries) entry.key: entry.value.length,
    },
    categoryByComposite: categoryByComposite,
    itemByLegPk: {
      for (Transaction t in items)
        if (t.categoryFk == balanceCorrectionCategoryPk && t.pairedTransactionFk != null) t.pairedTransactionFk!: t,
    },
    accountAcross: {
      for (QueryRow row in await db.customSelect(
        "SELECT a.transaction_pk AS a, a.wallet_fk AS a_wallet, b.transaction_pk AS b, b.wallet_fk AS b_wallet "
        "FROM transactions a JOIN transactions b ON b.transaction_pk = a.paired_transaction_fk "
        "WHERE a.category_fk = '0' AND a.paired_transaction_fk IS NOT NULL",
      ).get()) ...{
        row.read<String>("a"): row.read<String>("b_wallet"),
        row.read<String>("b"): row.read<String>("a_wallet"),
      },
    },
    openItemOf: openItemOf,
    prices: prices,
    shownCounts: shownCounts,
  );
}

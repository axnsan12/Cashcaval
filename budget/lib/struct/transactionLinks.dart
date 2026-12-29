import 'package:budget/database/tables.dart';
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/cashewExport.dart';
import 'package:budget/struct/compositeCategory.dart';
import 'package:budget/struct/compositeCurrency.dart' show currencyOfItems;
import 'package:budget/struct/compositeSelection.dart'
    show deleteSelection, moveWholeCompositesWithItems, readSelection;
import 'package:budget/struct/compositeTransactions.dart'
    show
        balanceCorrectionCategoryPk,
        CompositeDraft,
        CompositeItemDraft,
        CompositeItemKind,
        draftFromTransaction,
        isIncomeAsWhole,
        itemsOf,
        sumOf;
import 'package:budget/struct/currencyFunctions.dart' show todaysRatio;
import 'package:budget/struct/databaseGlobal.dart' show uuid;
import 'package:budget/struct/depositsCategory.dart';
import 'package:budget/struct/textSearch.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:sqlite3/common.dart' hide Row;
import 'package:sqlite3/common.dart' as sqlite show Row;

// Linked transactions: a linked row names its main transaction. A refund, cashback or reimbursement gives
// money back for it, and a fee was paid with it. The main transaction is a row, which can be an item of a
// composite, or a whole composite (linkedCompositeFk). The rules, kept here and restored by repairLinks:
// 1. Money back has the opposite income flag of its main transaction. A fee is an expense.
// 2. A main transaction is not linked itself.
// 3. A linked row is no transfer or balance correction, no loan's transaction, and no credit or debt. Its
//    main transaction isn't one either, except that a side of a transfer can have fees.
// 4. A row does not name itself, its own composite or an item of it.
// 5. link_type is set exactly when one of the two links is, and never both are.

// How far back the link picker and the suggestions look for a purchase, in days.
const int linkCandidateDays = 120;
// The window, in days, in which a purchase in the same category counts as a best match.
const int linkBestMatchDays = 60;

// A whole composite as a main transaction is one `Transaction` that stands for it: wholeComposite makes it
// from the header and the items. Its key names no row, so it is never written or looked up as one.
const String _wholePrefix = "composite:";

String wholeCompositeKey(String compositePk) => _wholePrefix + compositePk;

bool isWholeComposite(Transaction t) => t.transactionPk.startsWith(_wholePrefix);

// The key of the main transaction that `t` is linked to: a row's key, or wholeCompositeKey. Null for a row
// without a link.
String? mainKeyOf(Transaction t) {
  String? compositePk = linkedCompositeOf(t);
  return t.linkedTransactionFk ??
      (compositePk == null ? null : wholeCompositeKey(compositePk));
}

// The key of the composite that `t` is linked to as a whole, or null.
String? linkedCompositeOf(Transaction t) =>
    t.linkedCompositeFk == linkTakenOff ? null : t.linkedCompositeFk;

// The value that says that `row` is linked to no composite as a whole.
String? _noComposite(Transaction? row) =>
    row?.linkedCompositeFk == null ? null : linkTakenOff;

bool isLinked(Transaction t) => mainKeyOf(t) != null;

bool isFee(Transaction t) => t.linkType == TransactionLinkType.fee;

// Returns `row` with a link to `main`, or without a link when `main` is null.
Transaction withLink(Transaction row, Transaction? main, TransactionLinkType? type) {
  bool whole = main != null && isWholeComposite(main);
  return row.copyWith(
    linkedTransactionFk: Value(main == null || whole ? null : main.transactionPk),
    linkedCompositeFk: Value(whole ? main.compositeFk : _noComposite(row)),
    linkType: Value(main == null ? null : type ?? TransactionLinkType.refund),
  );
}

// The transaction that stands for a whole composite: its name, note, total and main category, and what its
// items share. It counts as linked when every item is. It has an original amount when every item has one, as the
// draft of the composite does (loadCompositeDraft).
Transaction wholeComposite(CompositeTransaction header, List<Transaction> items) {
  Transaction first = items.first;
  double amount = header.total ?? sumOf(items.map((t) => t.amount));
  CategoryChoice? category = header.categoryFk != null
      ? (categoryPk: header.categoryFk!, subCategoryPk: header.subCategoryFk)
      : largestCategory([
          for (Transaction t in items)
            if (t.categoryFk != balanceCorrectionCategoryPk)
              ((categoryPk: t.categoryFk, subCategoryPk: t.subCategoryFk), t.amount)
        ]);
  Set<String> excluded = {
    for (String pk in first.budgetFksExclude ?? const <String>[])
      if (items.every((t) => t.budgetFksExclude?.contains(pk) ?? false)) pk
  };
  bool linked = items.every(isLinked);
  Transaction whole = first.copyWith(
    transactionPk: wholeCompositeKey(header.compositePk),
    pairedTransactionFk: const Value(null),
    name: header.name,
    note: header.note,
    amount: amount,
    income: isIncomeAsWhole(amount, items),
    categoryFk: category?.categoryPk ?? balanceCorrectionCategoryPk,
    subCategoryFk: Value(category?.subCategoryPk),
    objectiveFk: const Value(null),
    objectiveLoanFk: const Value(null),
    sharedReferenceBudgetPk: const Value(null),
    budgetFksExclude: Value(excluded.isEmpty ? null : excluded.toList()),
    compositeFk: Value(header.compositePk),
    compositeOrder: const Value(null),
    quantity: const Value(null),
    quantityUnit: const Value(null),
    unitPrice: const Value(null),
    linkedTransactionFk: Value(linked ? first.linkedTransactionFk : null),
    linkedCompositeFk: Value(linked ? linkedCompositeOf(first) : null),
    linkType: Value(linked ? first.linkType : null),
  );
  if (items.every((t) => t.originalAmount == null)) return whole;
  TransactionCurrency? currency =
      items.every((t) => t.originalAmount != null) ? currencyOfItems(items) : null;
  return currency == null
      ? whole.copyWith(
          originalAmount: const Value(null),
          originalCurrency: const Value(null),
          amountSource: const Value(null),
          exchangeRate: const Value(null),
          exchangeRateCurrency: const Value(null),
          exchangeRateOrigin: const Value(null),
        )
      : withTransactionCurrency(whole, currency);
}

// Returns the main transactions with the given keys that exist, by key.
Future<Map<String, Transaction>> mainTransactions(
    FinanceDatabase db, Iterable<String> keys) async {
  Set<String> all = keys.toSet();
  Set<String> compositePks = {
    for (String key in all)
      if (key.startsWith(_wholePrefix)) key.substring(_wholePrefix.length)
  };
  List<String> pks = [
    for (String key in all)
      if (!key.startsWith(_wholePrefix)) key
  ];
  Map<String, Transaction> found = {
    if (pks.isNotEmpty)
      for (Transaction t in await (db.select(db.transactions)
            ..where((t) => t.transactionPk.isIn(pks)))
          .get())
        t.transactionPk: t
  };
  if (compositePks.isEmpty) return found;
  Map<String, List<Transaction>> items = {};
  for (Transaction t in await (db.select(db.transactions)
        ..where((t) => t.compositeFk.isIn(compositePks))
        ..orderBy([
          (t) => OrderingTerm.asc(t.compositeOrder),
          (t) => OrderingTerm.asc(t.transactionPk),
        ]))
      .get()) {
    items.putIfAbsent(t.compositeFk!, () => []).add(t);
  }
  for (CompositeTransaction header in await (db.select(db.compositeTransactions)
        ..where((c) => c.compositePk.isIn(compositePks)))
      .get()) {
    List<Transaction>? own = items[header.compositePk];
    if (own != null) {
      found[wholeCompositeKey(header.compositePk)] = wholeComposite(header, own);
    }
  }
  return found;
}

// Returns the main transaction with the key `key`, or null when it is gone.
Future<Transaction?> mainTransaction(FinanceDatabase db, String? key) async =>
    key == null ? null : (await mainTransactions(db, [key]))[key];

// Whether `t` can be on either side of a link that gives money back (rule 3). A linked row of every kind
// follows it too.
bool canBeLinkSide(Transaction t) =>
    t.categoryFk != balanceCorrectionCategoryPk &&
    t.objectiveLoanFk == null &&
    t.type != TransactionSpecialType.credit &&
    t.type != TransactionSpecialType.debt;

// Whether money can come back for `t` (rules 2 and 3).
bool canBeTarget(Transaction t) => canBeLinkSide(t) && !isLinked(t);

// Whether "Add Refund" applies to `t`: a purchase, an expense that can be named by a link.
bool canAddRefund(Transaction t) => canBeTarget(t) && !t.income;

// Whether `t` can have fees: an expense, an income or a side of a transfer, also one of a long-term loan.
bool canHaveFee(Transaction t) =>
    !isLinked(t) &&
    t.type != TransactionSpecialType.credit &&
    t.type != TransactionSpecialType.debt &&
    (t.objectiveLoanFk == null || t.categoryFk == balanceCorrectionCategoryPk);

// Whether `row` may name `target` as `type`. `rowIsTarget` says whether other rows name `row`: a main
// transaction is never linked itself.
bool canLink(Transaction row, Transaction target,
    {bool rowIsTarget = false, TransactionLinkType type = TransactionLinkType.refund}) {
  if (row.transactionPk == target.transactionPk ||
      rowIsTarget ||
      !canBeLinkSide(row) ||
      (row.compositeFk != null && row.compositeFk == target.compositeFk)) return false;
  return linkFits(target, income: row.income, type: type);
}

// Whether a row with this income flag can be linked to `main` as `type`: a fee is an expense, and money back
// has the opposite sign.
bool linkFits(Transaction main, {required bool income, required TransactionLinkType type}) =>
    type == TransactionLinkType.fee
        ? !income && canHaveFee(main)
        : income != main.income && canBeTarget(main);

// The rows that `key` names as their main transaction. For a whole composite they are the ones of the
// composite and, with `ofItems`, the ones of its items.
Expression<bool> _linkedTo(FinanceDatabase db, $TransactionsTable t, String key,
    {bool ofItems = true}) {
  if (!key.startsWith(_wholePrefix)) return t.linkedTransactionFk.equals(key);
  String compositePk = key.substring(_wholePrefix.length);
  if (!ofItems) return t.linkedCompositeFk.equals(compositePk);
  final $TransactionsTable item = db.alias(db.transactions, 'main_item');
  return t.linkedCompositeFk.equals(compositePk) |
      t.linkedTransactionFk.isInQuery(db.selectOnly(item)
        ..addColumns([item.transactionPk])
        ..where(item.compositeFk.equals(compositePk)));
}

// Returns the rows linked to the main transaction with the key `key`, oldest first. The ones of a whole
// composite include those of its items, unless `ofItems` is off.
Future<List<Transaction>> linkedRowsOf(FinanceDatabase db, String key,
        {bool ofItems = true}) =>
    (db.select(db.transactions)
          ..where((t) => _linkedTo(db, t, key, ofItems: ofItems))
          ..orderBy([
            (t) => OrderingTerm.asc(t.dateCreated),
            (t) => OrderingTerm.asc(t.transactionPk),
          ]))
        .get();

// Deletes linked transactions. An itemized one goes as a whole.
Future<void> deleteLinked(FinanceDatabase db, Iterable<Transaction> linked) async {
  await deleteSelection(db, await readSelection(db, linked.toList()), lowerTotal: true);
}

// Links copies to each other as their originals are. `copies` holds the key of each copy by the key of its original,
// rows and whole composites. A copy whose main transaction wasn't copied stays without a link.
Future<void> linkCopies(FinanceDatabase db, Map<String, String> copies) async {
  for (MapEntry<String, String> copy in copies.entries) {
    if (copy.key.startsWith(_wholePrefix)) continue;
    Transaction? original = await db.tryGetTransactionFromPk(copy.key);
    String? mainKey = original == null ? null : copies[mainKeyOf(original)];
    if (mainKey == null) continue;
    Transaction? row = await db.tryGetTransactionFromPk(copy.value);
    Transaction? main = await mainTransaction(db, mainKey);
    if (row == null || main == null) continue;
    await db.into(db.transactions).insert(
        withLink(row, main, original!.linkType)
            .copyWith(dateTimeModified: Value(DateTime.now()))
            .toCompanion(true),
        mode: InsertMode.insertOrReplace);
  }
}

// What the rows linked to a target add up to, signed, such as +40.00 for a refunded purchase.
class MoneyBack {
  const MoneyBack({required this.account, this.original, this.currency});
  // In the currency of the target's account, at today's rate.
  final double account;
  // In `currency`, the target's original one, while every linked row has an original amount in it too.
  final double? original;
  final String? currency;

  // The sum in the currency that it counts in: `currency`, or the account's when that is null.
  double get amount => original ?? account;

  @override
  bool operator ==(Object other) =>
      other is MoneyBack &&
      other.account == account &&
      other.original == original &&
      other.currency == currency;

  @override
  int get hashCode => Object.hash(account, original, currency);
}

// Returns how much came back for the main transaction with the key `key`, unsigned, in the currency of its account.
// What came back for the items of a whole composite is part of it. Fees aren't.
Future<double> amountBack(FinanceDatabase db, String key) async =>
    ((await _signedBack(db, keys: [key]))[key]?.account ?? 0).abs();

// Returns the money that came back for each main transaction. `keys` limits the sums to those main transactions;
// null sums every one.
Future<Map<String, MoneyBack>> _signedBack(FinanceDatabase db,
    {Iterable<String>? keys}) async {
  Set<String>? wanted = keys?.toSet();
  if (wanted != null && wanted.isEmpty) return {};
  Map<String, double> sums = {};
  // The sums in the original currencies, null from the first row on that has none.
  Map<String, double?> originals = {};
  Map<String, String> currencies = {};
  // Adds a linked row to its main transaction, whose original currency is `currency`.
  void add(String? key, double amount, {double? original, String? currency}) {
    if (key == null || (wanted != null && !wanted.contains(key))) return;
    sums[key] = (sums[key] ?? 0) + amount;
    double? before = originals.containsKey(key) ? originals[key] : 0;
    originals[key] = original == null || before == null ? null : before + original;
    if (currency != null) currencies[key] = currency;
  }

  // The original currency of a whole composite is the one that all of its items have.
  String currencyOfWhole(String compositePk) =>
      "(SELECT CASE WHEN COUNT(*) = COUNT(i.original_amount) THEN MIN(i.original_currency) END "
      "FROM transactions i WHERE i.composite_fk = $compositePk)";

  for (QueryRow row in await db.customSelect(
    "SELECT t.linked_transaction_fk AS target, g.composite_fk AS composite, t.amount AS amount, "
    "t.original_amount AS original, t.original_currency AS currency, g.original_currency AS main_currency, "
    "${currencyOfWhole("g.composite_fk")} AS whole_currency, "
    "rw.currency AS row_currency, tw.currency AS target_currency "
    "FROM transactions t "
    "JOIN transactions g ON g.transaction_pk = t.linked_transaction_fk "
    "LEFT JOIN wallets rw ON rw.wallet_pk = t.wallet_fk "
    "LEFT JOIN wallets tw ON tw.wallet_pk = g.wallet_fk "
    "WHERE t.linked_transaction_fk IS NOT NULL AND t.link_type <> ? "
    "UNION ALL "
    "SELECT NULL, t.linked_composite_fk, t.amount, t.original_amount, t.original_currency, NULL, "
    "${currencyOfWhole("t.linked_composite_fk")}, rw.currency, "
    "(SELECT w.currency FROM transactions i JOIN wallets w ON w.wallet_pk = i.wallet_fk "
    "WHERE i.composite_fk = t.linked_composite_fk LIMIT 1) "
    "FROM transactions t "
    "LEFT JOIN wallets rw ON rw.wallet_pk = t.wallet_fk "
    "WHERE t.linked_composite_fk <> '$linkTakenOff' AND t.link_type <> ?",
    variables: [
      Variable.withInt(TransactionLinkType.fee.index),
      Variable.withInt(TransactionLinkType.fee.index),
    ],
    readsFrom: {db.transactions, db.wallets},
  ).get()) {
    String? from = row.readNullable<String>("row_currency");
    String? to = row.readNullable<String>("target_currency");
    double ratio = from == null || to == null ? 1 : todaysRatio(from, to);
    double amount = row.read<double>("amount") * ratio;
    double? original = row.readNullable<double>("original");
    String? currency = row.readNullable<String>("currency");
    void addIn(String? key, String? mainCurrency) => add(key, amount,
        original: currency == mainCurrency ? original : null, currency: mainCurrency);
    addIn(row.readNullable<String>("target"), row.readNullable<String>("main_currency"));
    String? composite = row.readNullable<String>("composite");
    if (composite != null) {
      addIn(wholeCompositeKey(composite), row.readNullable<String>("whole_currency"));
    }
  }
  double rounded(double sum) => double.parse(sum.toStringAsFixed(9));
  return {
    for (MapEntry<String, double> sum in sums.entries)
      sum.key: MoneyBack(
        account: rounded(sum.value),
        original: originals[sum.key] == null ? null : rounded(originals[sum.key]!),
        currency: originals[sum.key] == null ? null : currencies[sum.key],
      ),
  };
}

// Returns what hasn't come back for `target` yet, unsigned and at least 0, and its currency: the target's original one,
// or null for the account's.
({double amount, String? currency}) _stillOpen(Transaction target, MoneyBack? back) {
  bool original = target.originalAmount != null && (back == null || back.original != null);
  double open = original
      ? target.originalAmount!.abs() - (back?.original ?? 0).abs()
      : target.amount.abs() - (back?.account ?? 0).abs();
  return (amount: open < 0 ? 0 : roundAmount(open, 9), currency: original ? target.originalCurrency : null);
}

// Links `row` to `target` as `type`. For money that comes back, `copyCategory` copies the target's category,
// subcategory and budget exclusions to it; a fee keeps its own. Returns false, and changes nothing, when the
// rules refuse the pair.
Future<bool> linkTransaction(
  FinanceDatabase db,
  Transaction row,
  Transaction target,
  TransactionLinkType type, {
  bool copyCategory = true,
}) async {
  bool rowIsTarget = (await linkedRowsOf(db, row.transactionPk)).isNotEmpty;
  if (!canLink(row, target, rowIsTarget: rowIsTarget, type: type)) return false;
  Transaction linked = withLink(row, target, type);
  if (copyCategory && type != TransactionLinkType.fee) {
    linked = linked.copyWith(
      categoryFk: target.categoryFk,
      subCategoryFk: Value(target.subCategoryFk),
      budgetFksExclude: Value(target.budgetFksExclude),
    );
  }
  await db.createOrUpdateTransaction(linked);
  return true;
}

Future<void> unlinkTransaction(FinanceDatabase db, Transaction row) async {
  if (!isLinked(row) && row.linkType == null) return;
  await db.createOrUpdateTransaction(withLink(row, null, null));
}

// Returns a new transaction that gives money back for `target`, unsaved: the opposite sign, the
// target's title, category, subcategory and budget exclusions, and the link. `amount`, in the currency of its
// account, defaults to what is still open (the target's amount less what came back, at least 0). For a purchase in
// another currency that is open in its currency, at the rate of the refund's day. `payment` holds both amounts of a
// bank row.
Future<Transaction> refundDraft(
  FinanceDatabase db,
  Transaction target, {
  double? amount,
  TransactionCurrency? payment,
  DateTime? date,
  String? walletPk,
  TransactionLinkType type = TransactionLinkType.refund,
}) async {
  TransactionWallet? account = await db.getWalletInstanceOrNull(walletPk ?? target.walletFk);
  double value = amount?.abs() ?? 0;
  if (amount == null && payment == null) {
    var open = _stillOpen(target, (await _signedBack(db, keys: [target.transactionPk]))[target.transactionPk]);
    value = open.amount;
    if (open.currency != null && open.currency != account?.currency) {
      payment = TransactionCurrency.atRate(
        originalAmount: open.amount,
        originalCurrency: open.currency!,
        rate: accountRateOn(date ?? DateTime.now(),
                currency: open.currency!, accountCurrency: account?.currency ?? "") ??
            currencyOfTransaction(target)!.rate,
        decimals: account?.decimals ?? 2,
      );
    }
  }
  Transaction draft = Transaction(
    transactionPk: uuid.v4(),
    name: target.name,
    amount: target.income ? -value : value,
    note: "",
    categoryFk: target.categoryFk,
    subCategoryFk: target.subCategoryFk,
    walletFk: walletPk ?? target.walletFk,
    dateCreated: date ?? DateTime.now(),
    income: !target.income,
    paid: true,
    skipPaid: false,
    budgetFksExclude: target.budgetFksExclude,
  );
  draft = withLink(draft, target, type);
  if (payment == null) return draft;
  return withTransactionCurrency(draft, target.income ? payment.unsigned.negated : payment.unsigned);
}

// Returns a new fee of `target`, unsaved: an expense of `amount` in the target's account, on its day and with
// its schedule, in the category of the newest fee. Its category is empty when there is no fee yet.
Future<Transaction> feeDraft(FinanceDatabase db, Transaction target,
    {double amount = 0}) async {
  (String, String?)? category = await lastFeeCategory(db);
  bool scheduled = target.type != null;
  return withLink(
    Transaction(
      transactionPk: uuid.v4(),
      name: "",
      amount: -amount.abs(),
      note: "",
      categoryFk: category?.$1 ?? "",
      subCategoryFk: category?.$2,
      walletFk: target.walletFk,
      dateCreated: target.dateCreated,
      income: false,
      paid: target.paid,
      skipPaid: target.skipPaid,
      type: target.type,
      reoccurrence: target.reoccurrence,
      periodLength: target.periodLength,
      repeatDay: target.repeatDay,
      endDate: target.endDate,
      createdAnotherFutureTransaction:
          scheduled ? target.createdAnotherFutureTransaction : null,
    ),
    target,
    TransactionLinkType.fee,
  );
}

// The category and subcategory of the newest fee, or null without one.
Future<(String, String?)?> lastFeeCategory(FinanceDatabase db) async {
  Transaction? fee = await (db.select(db.transactions)
        ..where((t) =>
            t.linkType.equalsValue(TransactionLinkType.fee) &
            t.categoryFk.equals(balanceCorrectionCategoryPk).not())
        ..orderBy([
          (t) => OrderingTerm.desc(t.dateTimeModified),
          (t) => OrderingTerm.desc(t.dateCreated),
        ])
        ..limit(1))
      .getSingleOrNull();
  return fee == null ? null : (fee.categoryFk, fee.subCategoryFk);
}

// Creates and saves a transaction that gives money back for the transaction `targetPk` names, for
// "Add Refund" and for statement rows. Returns its key, or null when the target can't be named.
Future<String?> addAsRefund(
  FinanceDatabase db,
  String targetPk, {
  double? amount,
  TransactionCurrency? payment,
  DateTime? date,
  String? walletPk,
  TransactionLinkType type = TransactionLinkType.refund,
}) async {
  Transaction? target = await mainTransaction(db, targetPk);
  if (target == null || !canBeTarget(target)) return null;
  Transaction draft = await refundDraft(db, target,
      amount: amount, payment: payment, date: date, walletPk: walletPk, type: type);
  await db.createOrUpdateTransaction(draft);
  return draft.transactionPk;
}

// Builds a receipt of money back for several items of a purchase: one item for each of `targets`, linked to it as
// `type`, with what has not come back for it yet. With `refund`, the transaction being split, the receipt keeps its
// amount as the total, the items keep its goal and budgets, and the part no item covers keeps its link; a refund of
// 0 takes the items' total. Without it the receipt is new, named `name`, dated now in the first target's account,
// and its total follows the items. It is in the original currency of the purchase when all of `targets` have one.
Future<CompositeDraft> refundItemsDraft(
  FinanceDatabase db,
  List<Transaction> targets, {
  Transaction? refund,
  String name = "",
  TransactionLinkType type = TransactionLinkType.refund,
  List<String>? tagPks,
  List<String>? personPks,
}) async {
  Map<String, MoneyBack> back =
      await _signedBack(db, keys: targets.map((t) => t.transactionPk));
  ({double amount, String? currency}) openOf(Transaction target) =>
      _stillOpen(target, back[target.transactionPk]);
  TransactionWallet? account = await db.getWalletInstanceOrNull((refund ?? targets.first).walletFk);
  TransactionCurrency? currency = refund == null
      ? currencyOfTransaction(targets.first, decimals: account?.decimals ?? 2)
      : currencyOfTransaction(refund, decimals: account?.decimals ?? 2);
  // Whether the items count in that currency. Otherwise they count in the account's.
  bool inCurrency =
      currency != null && targets.every((t) => openOf(t).currency == currency!.originalCurrency);
  if (refund == null && !inCurrency) currency = null;
  List<CompositeItemDraft> items = [];
  for (Transaction target in targets) {
    double value = openOf(target).amount;
    if (!inCurrency) {
      double open = target.amount.abs() - (back[target.transactionPk]?.account ?? 0).abs();
      value = open < 0 ? 0 : open;
      if (currency != null && currency.rate != 0) value = roundAmount(value / currency.rate, 2);
    }
    List<String> excluded =
        {...?target.budgetFksExclude, ...?refund?.budgetFksExclude}.toList();
    items.add(CompositeItemDraft(
      name: target.name,
      amount: target.income ? -value : value,
      kind: target.income ? CompositeItemKind.expense : CompositeItemKind.income,
      categoryPk: target.categoryFk,
      subCategoryPk: target.subCategoryFk,
      objectiveFk: refund?.objectiveFk,
      manualBudgetFk: refund?.sharedReferenceBudgetPk,
      budgetFksExclude: excluded.isEmpty ? null : excluded,
      linkedTransactionFk: target.transactionPk,
      linkType: type,
    ));
  }
  if (refund != null) {
    CompositeDraft draft = draftFromTransaction(refund, tagPks: tagPks, personPks: personPks)
      ..items = items;
    // A refund without an amount yet takes the items' total.
    if (refund.amount == 0) draft.total = null;
    return draft;
  }
  DateTime now = DateTime.now();
  return CompositeDraft(
    name: name,
    walletPk: targets.first.walletFk,
    date: now,
    currency: currency?.atDayRate(accountRateOn(now,
            currency: currency.originalCurrency, accountCurrency: account?.currency ?? "") ??
        currency.rate),
    items: items,
    note: await noteWithLinks(db, "", linksOfPks([...?tagPks], [...?personPks])),
    tagPks: [...?tagPks],
    personPks: [...?personPks],
  );
}

// The items of the receipt `compositePk` that can get a refund, with how much already came back
// for each, for "Refund Items".
Future<List<LinkCandidate>> refundableItemsOf(
    FinanceDatabase db, String compositePk) async {
  List<Transaction> items =
      (await itemsOf(db, compositePk)).where(canAddRefund).toList();
  Map<String, MoneyBack> back =
      await _signedBack(db, keys: items.map((t) => t.transactionPk));
  return [
    for (Transaction t in items)
      LinkCandidate(transaction: t, back: back[t.transactionPk]),
  ];
}

// A transaction the link picker offers, with how much already came back for it.
class LinkCandidate {
  const LinkCandidate({
    required this.transaction,
    this.back,
    this.bestMatch = false,
    this.sameAmount = false,
  });
  final Transaction transaction;
  final MoneyBack? back;
  // Unsigned, in the currency of `back`.
  double get amountBack => back?.amount.abs() ?? 0;
  // In the row's category, as large as the row at least, within linkBestMatchDays.
  final bool bestMatch;
  final bool sameAmount;
}

// Returns the transactions `row` can name as `type`, for the link picker and the suggestions. Candidates follow the
// rules and are dated up to `days` before the row's day (or on it), or any time before without `days`. A paid row gets paid ones only. Money that
// comes back needs the opposite sign. A fee can name any sign and a side of a transfer, and the candidates of its
// own account and day are its best matches. The best matches come first, an exact amount at the top; then the rest,
// newest first. `search` keeps the rows whose title or note contains it, or whose amount starts with it.
Future<List<LinkCandidate>> linkCandidates(
  FinanceDatabase db,
  Transaction row, {
  String search = "",
  int? days = linkCandidateDays,
  TransactionLinkType type = TransactionLinkType.refund,
}) async {
  bool fee = type == TransactionLinkType.fee;
  DateTime day = DateTime(row.dateCreated.year, row.dateCreated.month,
      row.dateCreated.day);
  DateTime end = day.add(const Duration(days: 1));
  List<Transaction> rows = await (db.select(db.transactions)
        ..where((t) =>
            (fee
                ? const Constant(true)
                : t.income.equals(!row.income) &
                    t.categoryFk.equals(balanceCorrectionCategoryPk).not() &
                    t.objectiveLoanFk.isNull()) &
            t.transactionPk.equals(row.transactionPk).not() &
            t.linkedTransactionFk.isNull() &
            coalesce([t.linkedCompositeFk, const Constant(linkTakenOff)]).equals(linkTakenOff) &
            (row.paid ? t.paid.equals(true) : const Constant(true)) &
            (days == null
                ? const Constant(true)
                : t.dateCreated.isBiggerOrEqualValue(day.subtract(Duration(days: days)))) &
            t.dateCreated.isSmallerThanValue(end))
        ..orderBy([(t) => OrderingTerm.desc(t.dateCreated)]))
      .get();
  SearchQuery query = SearchQuery(search);
  // A search also finds the items of a receipt by the receipt's name, the merchant.
  Map<String, String> receiptNames = {};
  Set<String> receiptPks = {
    for (Transaction t in rows)
      if (t.compositeFk != null) t.compositeFk!
  };
  if (!query.isEmpty && receiptPks.isNotEmpty) {
    for (CompositeTransaction c in await (db.select(db.compositeTransactions)
          ..where((c) => c.compositePk.isIn(receiptPks)))
        .get()) {
      receiptNames[c.compositePk] = c.name;
    }
  }
  rows = [
    for (Transaction t in rows)
      if ((fee ? canHaveFee(t) : canBeLinkSide(t)) &&
          !(row.compositeFk != null && row.compositeFk == t.compositeFk) &&
          (query.matchesAny([t.name, t.note, receiptNames[t.compositeFk]]) ||
              t.amount.abs().toStringAsFixed(2).startsWith(query.folded) ||
              (t.originalAmount?.abs().toStringAsFixed(2).startsWith(query.folded) ?? false)))
        t,
  ];
  Map<String, MoneyBack> back =
      await _signedBack(db, keys: rows.map((t) => t.transactionPk));
  DateTime bestFrom = day.subtract(const Duration(days: linkBestMatchDays));
  List<LinkCandidate> best = [];
  List<LinkCandidate> rest = [];
  for (Transaction t in rows) {
    // Two payments in one original currency compare in it.
    bool original = row.originalAmount != null && t.originalCurrency == row.originalCurrency;
    double paid = (original ? t.originalAmount! : t.amount).abs();
    double returned = (original ? row.originalAmount! : row.amount).abs();
    bool sameAmount = (paid - returned).abs() < 0.005;
    bool isBest = fee
        ? t.walletFk == row.walletFk && !t.dateCreated.isBefore(day)
        : t.categoryFk == row.categoryFk &&
            paid >= returned - 0.005 &&
            !t.dateCreated.isBefore(bestFrom);
    LinkCandidate candidate = LinkCandidate(
      transaction: t,
      back: back[t.transactionPk],
      bestMatch: isBest,
      sameAmount: sameAmount,
    );
    (isBest ? best : rest).add(candidate);
  }
  best.sort((a, b) => a.sameAmount == b.sameAmount
      ? b.transaction.dateCreated.compareTo(a.transaction.dateCreated)
      : (a.sameAmount ? -1 : 1));
  return [...best, ...rest];
}

// The whole composites of the items among `candidates` that `row` can be linked to as `type`, by their key.
Future<Map<String, LinkCandidate>> wholeCandidates(
  FinanceDatabase db,
  Transaction row,
  List<LinkCandidate> candidates,
  TransactionLinkType type,
) async {
  Map<String, Transaction> mains = await mainTransactions(db, {
    for (LinkCandidate c in candidates)
      if (c.transaction.compositeFk != null) wholeCompositeKey(c.transaction.compositeFk!)
  });
  Map<String, MoneyBack> back = await _signedBack(db, keys: mains.keys);
  return {
    for (MapEntry<String, Transaction> main in mains.entries)
      if (canLink(row, main.value, type: type))
        main.value.compositeFk!:
            LinkCandidate(transaction: main.value, back: back[main.key])
  };
}

// Returns the purchase that `row`, an income just saved without a link, most likely gives money back
// for: the first best match, or null. Stays quiet for an income in an income category, an item of a
// composite, a row that cannot be linked, and the Deposits category, where income is deposit money
// coming back.
Future<Transaction?> suggestedLinkTarget(FinanceDatabase db, Transaction row) async {
  if (!row.income ||
      isLinked(row) ||
      row.compositeFk != null ||
      row.type != null ||
      !canBeLinkSide(row) ||
      row.categoryFk == depositsCategoryPk) return null;
  TransactionCategory? category = await db.getCategoryInstanceOrNull(row.categoryFk);
  if (category == null || category.income || isDepositsCategory(category)) return null;
  if ((await db.linkTargetsAmong([row.transactionPk])).isNotEmpty) return null;
  for (LinkCandidate candidate in await linkCandidates(db, row)) {
    if (candidate.bestMatch) return candidate.transaction;
  }
  return null;
}

// Moves the money that came back for `targetPk` to the target's new category and subcategory, after the user
// agreed to move it along. Fees keep their category.
Future<void> moveLinkedRows(FinanceDatabase db, String targetPk,
    {required String categoryPk, String? subCategoryPk}) async {
  for (Transaction t in await linkedRowsOf(db, targetPk)) {
    if (isFee(t)) continue;
    await db.createOrUpdateTransaction(t.copyWith(
        categoryFk: categoryPk, subCategoryFk: Value(subCategoryPk)));
  }
}

// Returns the rows linked to `targetPks` whose category or subcategory differs from their target's,
// leaving out the rows in `except` and the fees, whose category is their own.
Future<List<Transaction>> linkedRowsOutOfStep(
    FinanceDatabase db, Iterable<String> targetPks,
    {Set<String> except = const {}}) async {
  List<String> pks = targetPks.toSet().toList();
  if (pks.isEmpty) return [];
  Map<String, Transaction> targets = {
    for (Transaction t in await (db.select(db.transactions)
          ..where((t) => t.transactionPk.isIn(pks)))
        .get())
      t.transactionPk: t
  };
  return [
    for (Transaction t in await (db.select(db.transactions)
          ..where((t) => t.linkedTransactionFk.isIn(pks))
          ..orderBy([(t) => OrderingTerm.asc(t.dateCreated)]))
        .get())
      if (!except.contains(t.transactionPk) &&
          !isFee(t) &&
          targets[t.linkedTransactionFk] != null &&
          (t.categoryFk != targets[t.linkedTransactionFk]!.categoryFk ||
              t.subCategoryFk != targets[t.linkedTransactionFk]!.subCategoryFk))
        t
  ];
}

// Moves each of `rows` to the category and subcategory of the transaction it is linked to. A refund
// receipt whose items all moved gets their category too. `movedAlready` are the rows that changed
// category along with the targets, which may be items of the same receipt.
Future<void> moveToTargetsCategory(FinanceDatabase db, List<Transaction> rows,
    {Iterable<Transaction> movedAlready = const []}) async {
  List<Transaction> moved = [...movedAlready];
  for (String targetPk in {
    for (Transaction t in rows)
      if (t.linkedTransactionFk != null) t.linkedTransactionFk!
  }) {
    Transaction? target = await db.tryGetTransactionFromPk(targetPk);
    if (target == null) continue;
    moved.addAll(await linkedRowsOf(db, targetPk));
    await moveLinkedRows(db, targetPk,
        categoryPk: target.categoryFk, subCategoryPk: target.subCategoryFk);
  }
  await moveWholeCompositesWithItems(db, moved);
}

// Restores rules 1–5 after a sync merge or an import, where another device or a file may have
// broken a link. A linked row that others name loses its own link first, which keeps the most links;
// then each link that still breaks a rule, or whose main transaction is missing, is cleared. Returns
// whether it changed anything.
Future<bool> repairLinks(FinanceDatabase db) async {
  bool changed = false;
  DateTime now = DateTime.now();
  await db.transaction(() async {
    List<Transaction> linked = await (db.select(db.transactions)
          ..where((t) =>
              t.linkedTransactionFk.isNotNull() |
              t.linkedCompositeFk.equals(linkTakenOff).not() |
              t.linkType.isNotNull()))
        .get();
    if (linked.isEmpty) return;

    Future<void> write(Transaction t) async {
      changed = true;
      await db.into(db.transactions).insert(
          t.copyWith(dateTimeModified: Value(now)).toCompanion(true),
          mode: InsertMode.insertOrReplace);
    }

    Set<String> named = {for (Transaction t in linked) ?mainKeyOf(t)};
    List<Transaction> remaining = [];
    for (Transaction t in linked) {
      if (named.contains(t.transactionPk)) {
        await write(withLink(t, null, null));
      } else {
        remaining.add(t);
      }
    }
    Map<String, Transaction> mains = await mainTransactions(db, named);
    for (Transaction t in remaining) {
      Transaction? main = mains[mainKeyOf(t)];
      bool valid = main != null && t.linkType != null && canLink(t, main, type: t.linkType!);
      if (!valid) {
        await write(withLink(t, null, null));
      } else if (t.linkedTransactionFk != null && linkedCompositeOf(t) != null) {
        await write(withLink(t, main, t.linkType));
      }
    }
  });
  return changed;
}

// What lists need to know about links: for each main transaction, the sum of the money that came back; for
// each linked row, its main transaction. The keys are the ones of mainKeyOf.
class AllLinks {
  const AllLinks({required this.backByTarget, required this.targets});
  const AllLinks.empty()
      : backByTarget = const {},
        targets = const {};

  // The money that came back for each main transaction. A whole composite includes what came back for its items.
  final Map<String, MoneyBack> backByTarget;
  // The main transactions of linked rows, by key. A whole composite is there also when only its items have
  // linked rows.
  final Map<String, Transaction> targets;

  Transaction? targetOf(Transaction t) => targets[mainKeyOf(t)];

  bool sameAs(AllLinks other) =>
      mapEquals(backByTarget, other.backByTarget) && mapEquals(targets, other.targets);
}

// Emits the links again when a change to transactions or accounts shows in them, so a renamed purchase and
// a changed currency show at once. Any other write leaves the lists that read the links alone.
Stream<AllLinks> watchAllLinks(FinanceDatabase db) {
  return db
      .customSelect(
        "SELECT COUNT(*) AS n FROM transactions WHERE link_type IS NOT NULL",
        readsFrom: {db.transactions, db.wallets, db.compositeTransactions},
      )
      .watch()
      .asyncMap((_) => loadAllLinks(db))
      .distinct((a, b) => a.sameAs(b));
}

Future<AllLinks> loadAllLinks(FinanceDatabase db) async {
  Set<String> keys = {};
  for (QueryRow row in await db.customSelect(
    "SELECT t.linked_transaction_fk AS target, "
    "COALESCE(NULLIF(t.linked_composite_fk, '$linkTakenOff'), g.composite_fk) AS composite "
    "FROM transactions t LEFT JOIN transactions g ON g.transaction_pk = t.linked_transaction_fk "
    "WHERE t.linked_transaction_fk IS NOT NULL OR t.linked_composite_fk <> '$linkTakenOff'",
    readsFrom: {db.transactions},
  ).get()) {
    String? target = row.readNullable<String>("target");
    String? composite = row.readNullable<String>("composite");
    if (target != null) keys.add(target);
    if (composite != null) keys.add(wholeCompositeKey(composite));
  }
  if (keys.isEmpty) return const AllLinks.empty();
  return AllLinks(
    backByTarget: await _signedBack(db),
    targets: await mainTransactions(db, keys),
  );
}

// Appends a line naming each linked row's target to the row's note, such as "Refund for Running
// shoes, Mar 28, 2026", so the link stays readable in a file without the link columns. `line` writes
// the text from the link's type, the target's title and its date.
void foldLinksIntoNotes(
  CommonDatabase snapshot, {
  required String Function(TransactionLinkType type, String target, DateTime date) line,
}) {
  List<sqlite.Row> rows = snapshot.select(
    "SELECT t.transaction_pk, t.note, t.link_type, g.name AS target_name, "
    "g.date_created AS target_date "
    "FROM transactions t JOIN transactions g ON g.transaction_pk = t.linked_transaction_fk "
    "WHERE t.link_type IS NOT NULL "
    "UNION ALL "
    "SELECT t.transaction_pk, t.note, t.link_type, c.name, "
    "(SELECT MIN(i.date_created) FROM transactions i WHERE i.composite_fk = c.composite_pk) "
    "FROM transactions t JOIN composite_transactions c ON c.composite_pk = t.linked_composite_fk "
    "WHERE t.link_type IS NOT NULL",
  );
  for (sqlite.Row row in rows) {
    if (row["target_date"] == null) continue;
    int index = row["link_type"] as int;
    if (index < 0 || index >= TransactionLinkType.values.length) continue;
    DateTime date = DateTime.fromMillisecondsSinceEpoch(
        (row["target_date"] as int) * 1000);
    String note = (row["note"] as String?) ?? "";
    String folded = (note.trim() == "" ? "" : note + "\n") +
        line(TransactionLinkType.values[index],
            (row["target_name"] as String?) ?? "", date);
    if (folded.length > NOTE_LIMIT) folded = folded.substring(0, NOTE_LIMIT);
    snapshot.execute("UPDATE transactions SET note = ? WHERE transaction_pk = ?",
        [folded, row["transaction_pk"]]);
  }
}

// Export to Cashew's step for links: each linked row names its target in its note, and the export
// popup says that refunds count as income on their own dates in Cashew.
CashewExportStep linksExportStep({
  required String Function(TransactionLinkType type, String target, DateTime date) line,
}) =>
    CashewExportStep(
      apply: (snapshot) => foldLinksIntoNotes(snapshot, line: line),
      lostKey: "export-to-cashew-lost-links",
    );

// Emits what linkedRowsOf returns, again after each change.
Stream<List<Transaction>> watchLinkedRowsOf(FinanceDatabase db, String key) =>
    (db.select(db.transactions)
          ..where((t) => _linkedTo(db, t, key))
          ..orderBy([
            (t) => OrderingTerm.asc(t.dateCreated),
            (t) => OrderingTerm.asc(t.transactionPk),
          ]))
        .watch();

// Cashcaval's CSV columns for links, after the other columns. A row's id is its key, so a linked row can
// name its target's row in the same file. A row linked to a whole composite names its composite id.
const String csvId = "id";
const String csvLinkedToId = "linked to id";
const String csvLinkType = "link type";

// Returns a row's link columns for Cashcaval's CSV export.
Map<String, String> linkCsvValues(Transaction transaction) => {
      csvId: transaction.transactionPk,
      csvLinkedToId: transaction.linkedTransactionFk ?? linkedCompositeOf(transaction) ?? "",
      csvLinkType: transaction.linkType?.name ?? "",
    };

// A CSV row's link columns: the id the row had in the file, and the id of the row it is linked to.
class LinkCsvCells {
  const LinkCsvCells({required this.id, this.linkedToId, this.type});
  final String id;
  final String? linkedToId;
  final TransactionLinkType? type;
}

// Reads a row's link columns, found by their header names, or null for a file without an id column,
// such as Cashew's.
LinkCsvCells? linkFromCsv(List<String> headers, List<String> row) {
  String? cell(String name) {
    int index = headers.indexWhere((h) => h.trim().toLowerCase() == name);
    if (index < 0 || index >= row.length) return null;
    String value = row[index].trim();
    return value == "" ? null : value;
  }

  String? id = cell(csvId);
  if (id == null) return null;
  String? typeName = cell(csvLinkType);
  TransactionLinkType? type;
  for (TransactionLinkType t in TransactionLinkType.values) {
    if (t.name == typeName) type = t;
  }
  String? linkedToId = cell(csvLinkedToId);
  return LinkCsvCells(
    id: id,
    linkedToId: type == null ? null : linkedToId,
    type: linkedToId == null ? null : type,
  );
}

// Restores links after a CSV import, given each imported row's new key and its link columns: a row
// that names an id of the same file is linked to the row imported with that id. `composites` holds the
// new key of each composite by its id in the file. Ends with repairLinks, which clears any pair the
// rules refuse.
Future<void> restoreLinksFromCsv(
    FinanceDatabase db, List<(String, LinkCsvCells)> rows,
    {Map<String, String> composites = const {}}) async {
  Map<String, String> keyById = {for ((String, LinkCsvCells) row in rows) row.$2.id: row.$1};
  DateTime now = DateTime.now();
  for ((String, LinkCsvCells) row in rows) {
    String? target = keyById[row.$2.linkedToId];
    String? composite = target == null ? composites[row.$2.linkedToId] : null;
    if ((target == null && composite == null) || row.$2.type == null) continue;
    await (db.update(db.transactions)..where((t) => t.transactionPk.equals(row.$1))).write(
      TransactionsCompanion(
        linkedTransactionFk: Value(target),
        linkedCompositeFk: Value(composite),
        linkType: Value(row.$2.type),
        dateTimeModified: Value(now),
      ),
    );
  }
  await repairLinks(db);
}

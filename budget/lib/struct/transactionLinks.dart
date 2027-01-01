import 'dart:math' show max;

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
        isMoneyFromAccount,
        isScheduledType,
        itemOfLeg,
        itemsOf,
        purchasePrice,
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
// 1. Money back is an income, whatever its main transaction is. For an income that is no transfer it can also be an
//    expense: money that was given back. A fee is an expense.
// 2. A main transaction is not linked itself.
// 3. A linked row is no transfer or balance correction, no loan's transaction, and no credit or debt. Its
//    main transaction isn't one either, except that a side of a transfer can have linked rows, also one of a loan.
// 4. A row does not name itself, its own composite or an item of it.
// 5. link_type is set exactly when one of the two links is, and never both are.

// How far back the link picker and the suggestions look for a purchase, in days.
const int linkCandidateDays = 120;
// The window, in days, in which a purchase in the same category counts as a best match.
const int linkBestMatchDays = 60;
// The category of an unsaved row, such as one of the bank, that has none yet.
const String noCategoryPk = "-1";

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

// Returns `whole`, which stands for a composite with these items, with the price of a purchase that several accounts paid
// (purchasePrice). Fees and refunds belong to the purchase and not to what one of the accounts paid. Any other composite
// stays as it is.
Transaction atPrice(Transaction whole, List<Transaction> items) {
  double? price = purchasePrice(items);
  if (price == null) return whole;
  TransactionCurrency? currency = whole.originalAmount == null
      ? null
      : currencyOfItems([for (Transaction t in items) if (!isMoneyFromAccount(t)) t]);
  Transaction priced = whole.copyWith(amount: price, income: false);
  return currency == null
      ? priced
      : priced.copyWith(
          originalAmount: Value(currency.originalAmount),
          originalCurrency: Value(currency.originalCurrency),
        );
}

// Returns the main transactions with the given keys that exist, by key. A purchase that several accounts paid has its
// price, unless `price` is off: then it has what its own account paid, as the bank and a payment have it.
Future<Map<String, Transaction>> mainTransactions(FinanceDatabase db, Iterable<String> keys,
    {bool price = true}) async {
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
      Transaction whole = wholeComposite(header, own);
      found[wholeCompositeKey(header.compositePk)] = price ? atPrice(whole, own) : whole;
    }
  }
  return found;
}

// Returns the main transaction with the key `key`, or null when it is gone.
Future<Transaction?> mainTransaction(FinanceDatabase db, String? key) async =>
    key == null ? null : (await mainTransactions(db, [key]))[key];

// Returns the plain transaction or the whole composite with the key `key` as its own account has it, or null when it is
// gone. It differs from `mainTransaction` for a purchase that several accounts paid.
Future<Transaction?> storedTransaction(FinanceDatabase db, String key) async =>
    (await mainTransactions(db, [key], price: false))[key];

// Returns the purchase that `t` pays a part of, as the row of another account, or null for any other row. A fee or a
// refund of the part belongs to the purchase.
Future<Transaction?> purchaseOfPart(FinanceDatabase db, Transaction t) async {
  Transaction? item = !isTransferSide(t) || t.income ? null : await itemOfLeg(db, t.transactionPk);
  if (item == null || purchasePrice(await itemsOf(db, item.compositeFk!)) == null) return null;
  return mainTransaction(db, wholeCompositeKey(item.compositeFk!));
}

// Whether `t` can be on either side of a link that gives money back (rule 3). A linked row of every kind
// follows it too.
bool canBeLinkSide(Transaction t) =>
    t.categoryFk != balanceCorrectionCategoryPk &&
    t.objectiveLoanFk == null &&
    t.type != TransactionSpecialType.credit &&
    t.type != TransactionSpecialType.debt;

// Whether `t` is a side of a transfer. A whole composite is one when it holds nothing but transfers.
bool isTransferSide(Transaction t) => t.categoryFk == balanceCorrectionCategoryPk;

// Whether others can be linked to `t`, fees and money that comes back alike (rules 2 and 3): to an expense, an income or
// a side of a transfer, also one of a long-term loan.
bool canHaveLinked(Transaction t) =>
    !isLinked(t) &&
    t.type != TransactionSpecialType.credit &&
    t.type != TransactionSpecialType.debt &&
    (t.objectiveLoanFk == null || isTransferSide(t));

// Whether `t` is something that was bought: an expense that can have linked rows and is no transfer.
bool isPurchase(Transaction t) => canHaveLinked(t) && !t.income && !isTransferSide(t);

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

// Whether a row with this income flag can be linked to `main` as `type` (rule 1).
bool linkFits(Transaction main, {required bool income, required TransactionLinkType type}) =>
    canHaveLinked(main) &&
    (type == TransactionLinkType.fee ? !income : income || main.income && !isTransferSide(main));

// Whether money back takes the category of its main transaction: that of a purchase, or of an income that it was given
// back for. A receipt can come to an income although an item of it was bought, and that income's category isn't the one
// of the money that comes back.
bool copiesCategoryOf(Transaction main, {required bool income, required TransactionLinkType type}) =>
    type != TransactionLinkType.fee && !isTransferSide(main) && main.income != income;

// The income flag that a new row linked to `main` as `type` starts with.
bool incomeOfLinked(Transaction main, TransactionLinkType type) =>
    type != TransactionLinkType.fee && (isTransferSide(main) || !main.income);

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
Future<Map<String, MoneyBack>> _signedBack(FinanceDatabase db, {Iterable<String>? keys, Transaction? except}) =>
    _signedSums(db, keys: keys, except: except);

// Returns what the rows linked to each main transaction add up to, signed: the money that came back, and with `fees` the
// fees too. `except` is a linked transaction that doesn't count, itemized or not.
Future<Map<String, MoneyBack>> _signedSums(FinanceDatabase db,
        {Iterable<String>? keys, bool fees = false, Transaction? except}) async =>
    _sumsOf(await _signedRows(db, keys: keys, fees: fees, except: except));

Map<String, MoneyBack> _sumsOf(Map<String, Map<String, MoneyBack>> rows) =>
    {for (MapEntry<String, Map<String, MoneyBack>> main in rows.entries) main.key: _sumOf(main.value.values)};

// Adds up linked rows of one main transaction, at least one. The sum has an original amount while every row has one.
MoneyBack _sumOf(Iterable<MoneyBack> rows) {
  double account = 0;
  double? original = 0;
  for (MoneyBack row in rows) {
    account += row.account;
    original = original == null || row.original == null ? null : original + row.original!;
  }
  double rounded(double sum) => double.parse(sum.toStringAsFixed(9));
  return MoneyBack(
    account: rounded(account),
    original: original == null ? null : rounded(original),
    currency: original == null ? null : rows.first.currency,
  );
}

// Returns the amount of each row that _signedSums adds up, by the key of its main transaction and its own key.
Future<Map<String, Map<String, MoneyBack>>> _signedRows(FinanceDatabase db,
    {Iterable<String>? keys, bool fees = false, Transaction? except}) async {
  Set<String>? wanted = keys?.toSet();
  if (wanted != null && wanted.isEmpty) return {};
  String kinds = fees ? "t.link_type IS NOT NULL" : "t.link_type <> ${TransactionLinkType.fee.index}";
  Map<String, Map<String, MoneyBack>> rows = {};

  // The original currency of a whole composite is the one that all of its items have.
  String currencyOfWhole(String compositePk) =>
      "(SELECT CASE WHEN COUNT(*) = COUNT(i.original_amount) THEN MIN(i.original_currency) END "
      "FROM transactions i WHERE i.composite_fk = $compositePk)";

  for (QueryRow row in await db.customSelect(
    "SELECT t.transaction_pk AS pk, t.composite_fk AS own_composite, "
    "t.linked_transaction_fk AS target, g.composite_fk AS composite, t.amount AS amount, "
    "t.original_amount AS original, t.original_currency AS currency, g.original_currency AS main_currency, "
    "${currencyOfWhole("g.composite_fk")} AS whole_currency, "
    "rw.currency AS row_currency, tw.currency AS target_currency "
    "FROM transactions t "
    "JOIN transactions g ON g.transaction_pk = t.linked_transaction_fk "
    "LEFT JOIN wallets rw ON rw.wallet_pk = t.wallet_fk "
    "LEFT JOIN wallets tw ON tw.wallet_pk = g.wallet_fk "
    "WHERE t.linked_transaction_fk IS NOT NULL AND $kinds "
    "UNION ALL "
    "SELECT t.transaction_pk, t.composite_fk, NULL, t.linked_composite_fk, t.amount, t.original_amount, t.original_currency, NULL, "
    "${currencyOfWhole("t.linked_composite_fk")}, rw.currency, "
    "(SELECT w.currency FROM transactions i JOIN wallets w ON w.wallet_pk = i.wallet_fk "
    "WHERE i.composite_fk = t.linked_composite_fk LIMIT 1) "
    "FROM transactions t "
    "LEFT JOIN wallets rw ON rw.wallet_pk = t.wallet_fk "
    "WHERE t.linked_composite_fk <> '$linkTakenOff' AND $kinds",
    readsFrom: {db.transactions, db.wallets},
  ).get()) {
    if (except != null &&
        (row.read<String>("pk") == except.transactionPk ||
            except.compositeFk != null &&
                row.readNullable<String>("own_composite") == except.compositeFk)) continue;
    String? from = row.readNullable<String>("row_currency");
    String? to = row.readNullable<String>("target_currency");
    double ratio = from == null || to == null ? 1 : todaysRatio(from, to);
    double amount = row.read<double>("amount") * ratio;
    double? original = row.readNullable<double>("original");
    String? currency = row.readNullable<String>("currency");
    // Adds the row to a main transaction, whose original currency is `mainCurrency`.
    void add(String? key, String? mainCurrency) {
      if (key == null || (wanted != null && !wanted.contains(key))) return;
      bool sameCurrency = original != null && currency == mainCurrency;
      (rows[key] ??= {})[row.read<String>("pk")] = MoneyBack(
        account: amount,
        original: sameCurrency ? original : null,
        currency: sameCurrency ? mainCurrency : null,
      );
    }

    add(row.readNullable<String>("target"), row.readNullable<String>("main_currency"));
    String? composite = row.readNullable<String>("composite");
    if (composite != null) add(wholeCompositeKey(composite), row.readNullable<String>("whole_currency"));
  }
  return rows;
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

// Adds up what `linked` holds for `target`, as _signedSums does for stored rows: the money that came back, and with
// `fees` the fees too. `currencies` are the currencies of the accounts, by key. Null without any.
MoneyBack? moneyBackOf(Transaction target, Iterable<Transaction> linked,
    {required Map<String, String?> currencies, bool fees = false}) {
  List<Transaction> rows = [
    for (Transaction t in linked)
      if (fees || !isFee(t)) t
  ];
  if (rows.isEmpty) return null;
  double account = 0;
  double? original = 0;
  String? to = currencies[target.walletFk];
  for (Transaction t in rows) {
    String? from = currencies[t.walletFk];
    account += t.amount * (from == null || to == null ? 1 : todaysRatio(from, to));
    original = original == null || t.originalAmount == null || t.originalCurrency != target.originalCurrency
        ? null
        : original + t.originalAmount!;
  }
  return MoneyBack(
    account: roundAmount(account, 9),
    original: original == null ? null : roundAmount(original, 9),
    currency: original == null ? null : target.originalCurrency,
  );
}

// Returns what `target` comes to with everything that is linked to it, unsigned: its amount less what came back, plus the
// fees. `linked` is the signed sum of those (_signedSums, moneyBackOf). 0 when more came back than was paid.
MoneyBack netOf(Transaction target, MoneyBack? linked) {
  double rest(double amount, double linked) {
    double net = roundAmount(amount + linked, 9);
    return net == 0 || net.isNegative != amount.isNegative ? 0 : net.abs();
  }

  bool original = target.originalAmount != null && (linked == null || linked.original != null);
  return MoneyBack(
    account: rest(target.amount, linked?.account ?? 0),
    original: original ? rest(target.originalAmount!, linked?.original ?? 0) : null,
    currency: original ? target.originalCurrency : null,
  );
}

// Returns what each of `targets` with a linked transaction comes to (netOf), by key. The others come to their amount.
Future<Map<String, MoneyBack>> netsOfLinked(FinanceDatabase db, Iterable<Transaction> targets) async {
  Map<String, MoneyBack> linked =
      await _signedSums(db, keys: targets.map((t) => t.transactionPk), fees: true);
  return {
    for (Transaction t in targets)
      if (linked[t.transactionPk] case MoneyBack sum) t.transactionPk: netOf(t, sum),
  };
}

// Links `row` to `target` as `type`. `copyCategory` copies the target's category, subcategory and budget exclusions to
// money that takes them over (copiesCategoryOf). Returns false, and changes nothing, when the rules refuse the pair.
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
  if (copyCategory && copiesCategoryOf(target, income: row.income, type: type)) {
    linked = linked.copyWith(
      categoryFk: target.categoryFk,
      subCategoryFk: Value(target.subCategoryFk),
      budgetFksExclude: Value(target.budgetFksExclude),
    );
  }
  await db.createOrUpdateTransaction(linked);
  return true;
}

// Takes off the links to the main transaction with the key `key`, or to an item of it, that the rules don't allow after
// it changed. Returns the linked rows that stay.
Future<List<Transaction>> dropUnfitLinks(FinanceDatabase db, String key) async {
  List<Transaction> linked = await linkedRowsOf(db, key);
  Map<String, Transaction> mains = await mainTransactions(db, {for (Transaction t in linked) ?mainKeyOf(t)});
  List<Transaction> left = [];
  for (Transaction t in linked) {
    Transaction? main = mains[mainKeyOf(t)];
    if (main != null && linkFits(main, income: t.income, type: t.linkType ?? TransactionLinkType.refund)) {
      left.add(t);
    } else {
      await unlinkTransaction(db, t);
    }
  }
  return left;
}

// Returns `row` without its link when its main transaction is gone, such as one that was deleted while a page had it.
Future<Transaction> withExistingMain(FinanceDatabase db, Transaction row) async =>
    isLinked(row) && await mainTransaction(db, mainKeyOf(row)) == null ? withLink(row, null, null) : row;

Future<void> unlinkTransaction(FinanceDatabase db, Transaction row) async {
  if (!isLinked(row) && row.linkType == null) return;
  await db.createOrUpdateTransaction(withLink(row, null, null));
}

// Returns a new transaction that gives money back for `target`, unsaved, with the link. For a purchase it has the
// opposite sign and the purchase's title, category, subcategory and budget exclusions, and goes along with a purchase that
// is due. A receipt that comes to an income gets money back too, for what was bought with it (_boughtWith). For a side of a transfer it is an income like a fee is an expense (_draftWith), in the category of the newest
// one, or in none when there is none yet.
//
// `amount`, in the currency of its account, defaults to what is still open (the target's amount less what came back, at
// least 0), and to 0 for a transfer. For a purchase in another currency that is open in its currency, at the rate of the
// refund's day. `payment` holds both amounts of a bank row. `income` is the direction when it is known, such as that of
// a bank row. Money for an income that isn't given back has no category to take over. `linked` and `items` hold what is linked to the target and
// the items it has on the page that edits it, in place of the stored rows, and `payer` the account that it starts in then
// (PayerInPlace).
Future<Transaction> refundDraft(
  FinanceDatabase db,
  Transaction target, {
  double? amount,
  TransactionCurrency? payment,
  DateTime? date,
  String? walletPk,
  TransactionLinkType type = TransactionLinkType.refund,
  bool? income,
  Iterable<Transaction>? linked,
  List<Transaction>? items,
  PayerInPlace? payer,
}) async {
  if (walletPk == null && payment == null) {
    if (items == null) payer ??= await payerInPlaceOf(db, target);
    if (payer != null) {
      TransactionWallet? account = await db.getWalletInstanceOrNull(payer.walletPk);
      double back = (linked == null
              ? (await _signedBack(db, keys: [target.transactionPk]))[target.transactionPk]?.account ?? 0
              : moneyBackOf(target, linked, currencies: await _currenciesOf(db))?.account ?? 0)
          .abs();
      amount ??= roundAmount(max(0, target.amount.abs() - back) * payer.rate, account?.decimals ?? 2);
      walletPk = payer.walletPk;
    }
  }
  if (isTransferSide(target)) {
    Transaction draft = _draftWith(target, type,
            amount: amount ?? payment?.accountAmount ?? 0, category: await lastBackOfTransferCategory(db))
        .copyWith(dateCreated: date, walletFk: walletPk);
    return payment == null ? draft : withTransactionCurrency(draft, payment.unsigned);
  }
  TransactionWallet? account = await db.getWalletInstanceOrNull(walletPk ?? target.walletFk);
  bool due = _isDue(target);
  DateTime day = date ?? (due ? target.dateCreated : DateTime.now());
  double value = amount?.abs() ?? 0;
  Transaction? bought = !target.income || income == false
      ? null
      : _boughtWith(target, items ?? (isWholeComposite(target) ? await itemsOf(db, target.compositeFk!) : const []));
  if (bought != null && amount == null && payment == null) {
    double back = linked == null
        ? (await _signedBack(db, keys: [target.transactionPk]))[target.transactionPk]?.account ?? 0
        : moneyBackOf(target, linked, currencies: await _currenciesOf(db))?.account ?? 0;
    value = max(0, roundAmount(bought.amount.abs() - back, account?.decimals ?? 2));
  } else if (amount == null && payment == null) {
    MoneyBack? back = linked == null
        ? (await _signedBack(db, keys: [target.transactionPk]))[target.transactionPk]
        : moneyBackOf(target, linked, currencies: await _currenciesOf(db));
    var open = _stillOpen(target, back);
    value = open.amount;
    if (open.currency != null && open.currency != account?.currency) {
      payment = TransactionCurrency.atRate(
        originalAmount: open.amount,
        originalCurrency: open.currency!,
        rate: accountRateOn(day,
                currency: open.currency!, accountCurrency: account?.currency ?? "") ??
            currencyOfTransaction(target)!.rate,
        decimals: account?.decimals ?? 2,
      );
    }
  }
  income ??= !target.income || bought != null;
  bool ownCategory = income && target.income && bought == null && !isWholeComposite(target);
  Transaction draft = Transaction(
    transactionPk: uuid.v4(),
    name: target.name,
    amount: income ? value : -value,
    note: "",
    categoryFk: ownCategory ? "" : (bought ?? target).categoryFk,
    subCategoryFk: ownCategory ? null : (bought ?? target).subCategoryFk,
    walletFk: walletPk ?? target.walletFk,
    dateCreated: day,
    income: income,
    paid: true,
    skipPaid: false,
    budgetFksExclude: target.budgetFksExclude,
  );
  if (due) draft = _withScheduleOf(target, draft);
  draft = withLink(draft, target, type);
  if (payment == null) return draft;
  return withTransactionCurrency(draft, income ? payment.unsigned : payment.unsigned.negated);
}

// Returns what was bought with a receipt that comes to an income, such as the groceries of one with a returned jacket:
// the largest expense among its items, with the sum of all of them. Null without any.
Transaction? _boughtWith(Transaction whole, List<Transaction> items) {
  List<Transaction> bought = items.where(isPurchase).toList();
  if (bought.isEmpty) return null;
  return bought
      .reduce((a, b) => b.amount < a.amount ? b : a)
      .copyWith(amount: sumOf(bought.map((t) => t.amount)));
}

Future<Map<String, String?>> _currenciesOf(FinanceDatabase db) async => {
      for (TransactionWallet w in await db.getAllWallets()) w.walletPk: w.currency,
    };

bool _isDue(Transaction t) => isScheduledType(t.type) && !t.paid && !t.skipPaid;

Transaction _withScheduleOf(Transaction main, Transaction row) => row.copyWith(
      paid: main.paid,
      skipPaid: main.skipPaid,
      type: Value(main.type),
      reoccurrence: Value(main.reoccurrence),
      periodLength: Value(main.periodLength),
      repeatDay: Value(main.repeatDay),
      endDate: Value(main.endDate),
      createdAnotherFutureTransaction:
          Value(main.type != null ? main.createdAnotherFutureTransaction : null),
    );

// Returns a new transaction that goes with `main`, unsaved: in its account, on its day and with its schedule, in
// `category`, which is empty without one.
Transaction _draftWith(Transaction main, TransactionLinkType type,
    {required double amount, (String, String?)? category}) {
  bool income = incomeOfLinked(main, type);
  return withLink(
    _withScheduleOf(
      main,
      Transaction(
        transactionPk: uuid.v4(),
        name: "",
        amount: income ? amount.abs() : -amount.abs(),
        note: "",
        categoryFk: category?.$1 ?? "",
        subCategoryFk: category?.$2,
        walletFk: main.walletFk,
        dateCreated: main.dateCreated,
        income: income,
        paid: true,
        skipPaid: false,
      ),
    ),
    main,
    type,
  );
}

// Returns a new fee of `target`, unsaved: an expense of `amount` in the target's account, on its day and with
// its schedule, in the category of the newest fee. Its category is empty when there is no fee yet.
Future<Transaction> feeDraft(FinanceDatabase db, Transaction target, {double amount = 0}) async =>
    _draftWith(target, TransactionLinkType.fee, amount: amount, category: await lastFeeCategory(db));

// The category and subcategory of the newest fee, or null without one.
Future<(String, String?)?> lastFeeCategory(FinanceDatabase db) =>
    _lastCategory(db, (t) => t.linkType.equalsValue(TransactionLinkType.fee));

// The category and subcategory of the newest money that came back for a transfer, or null without any.
Future<(String, String?)?> lastBackOfTransferCategory(FinanceDatabase db) {
  final $TransactionsTable side = db.alias(db.transactions, 'transfer_side');
  return _lastCategory(
      db,
      (t) =>
          t.linkType.equalsValue(TransactionLinkType.fee).not() &
          t.linkedTransactionFk.isInQuery(db.selectOnly(side)
            ..addColumns([side.transactionPk])
            ..where(side.categoryFk.equals(balanceCorrectionCategoryPk))));
}

Future<(String, String?)?> _lastCategory(
    FinanceDatabase db, Expression<bool> Function($TransactionsTable t) of) async {
  Transaction? last = await (db.select(db.transactions)
        ..where((t) => of(t) & t.categoryFk.equals(balanceCorrectionCategoryPk).not())
        ..orderBy([
          (t) => OrderingTerm.desc(t.dateTimeModified),
          (t) => OrderingTerm.desc(t.dateCreated),
        ])
        ..limit(1))
      .getSingleOrNull();
  return last == null ? null : (last.categoryFk, last.subCategoryFk);
}

// The account that a fee or a refund of a purchase starts in when the purchase's own account paid nothing: the one that
// paid most, and what one unit of the price is worth there.
typedef PayerInPlace = ({String walletPk, double rate});

// Returns it for a stored purchase, or null when its own account paid something.
Future<PayerInPlace?> payerInPlaceOf(FinanceDatabase db, Transaction target) async {
  if (!isWholeComposite(target)) return null;
  List<Transaction> items = await itemsOf(db, target.compositeFk!);
  if (purchasePrice(items) == null || sumOf(items.map((t) => t.amount)) != 0) return null;
  Transaction most = items.where(isMoneyFromAccount).reduce((a, b) => b.amount > a.amount ? b : a);
  Transaction? leg =
      most.pairedTransactionFk == null ? null : await db.tryGetTransactionFromPk(most.pairedTransactionFk!);
  return leg == null ? null : (walletPk: leg.walletFk, rate: leg.amount.abs() / most.amount);
}

// Creates and saves a transaction that gives money back for the transaction `targetPk` names, for
// "Add Refund" and for statement rows. Without a category to take over (refundDraft), it goes in `category`, and for a
// transfer in the one of the newest. Returns its key, or null when the target can't be named or the category is open.
Future<String?> addAsRefund(
  FinanceDatabase db,
  String targetPk, {
  double? amount,
  TransactionCurrency? payment,
  DateTime? date,
  String? walletPk,
  TransactionLinkType type = TransactionLinkType.refund,
  bool? income,
  (String, String?)? category,
}) async {
  Transaction? target = await mainTransaction(db, targetPk);
  if (target == null) return null;
  if (await purchaseOfPart(db, target) case Transaction purchase) {
    if (payment == null) amount ??= target.amount;
    walletPk ??= target.walletFk;
    target = purchase;
  }
  if (!canHaveLinked(target)) return null;
  Transaction draft = await refundDraft(db, target,
      amount: amount, payment: payment, date: date, walletPk: walletPk, type: type, income: income);
  if (category != null && (isTransferSide(target) || draft.categoryFk == "")) {
    draft = draft.copyWith(categoryFk: category.$1, subCategoryFk: Value(category.$2));
  }
  if (draft.categoryFk == "") return null;
  await db.createOrUpdateTransaction(draft);
  return draft.transactionPk;
}

// Builds a receipt of money back for several items of a purchase: one item for each of `targets`, linked to it as
// `type`, with what has not come back for it yet. With `refund`, the transaction being split, the receipt keeps its
// amount as the total, the items keep its goal and budgets, and the part no item covers keeps its link; a refund of
// 0 takes the items' total. Without it the receipt is new, named `name`, dated now in the first target's account,
// and its total follows the items. It is in the original currency of the purchase when all of `targets` have one.
// `linked` holds what is linked to the purchase on the page that edits it, in place of the stored rows.
Future<CompositeDraft> refundItemsDraft(
  FinanceDatabase db,
  List<Transaction> targets, {
  Transaction? refund,
  String name = "",
  TransactionLinkType type = TransactionLinkType.refund,
  List<String>? tagPks,
  List<String>? personPks,
  Iterable<Transaction>? linked,
}) async {
  Map<String, MoneyBack> back = linked == null
      ? await _signedBack(db, keys: targets.map((t) => t.transactionPk))
      : {
          for (LinkCandidate c in refundableItems(targets, linked, currencies: await _currenciesOf(db)))
            if (c.back != null) c.transaction.transactionPk: c.back!,
        };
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
      (await itemsOf(db, compositePk)).where(isPurchase).toList();
  Map<String, MoneyBack> back =
      await _signedBack(db, keys: items.map((t) => t.transactionPk));
  return [
    for (Transaction t in items)
      LinkCandidate(transaction: t, back: back[t.transactionPk]),
  ];
}

// The ones of `items` that can get a refund, with what came back for each among `linked`, for the page that edits the
// receipt.
List<LinkCandidate> refundableItems(Iterable<Transaction> items, Iterable<Transaction> linked,
        {required Map<String, String?> currencies}) =>
    [
      for (Transaction t in items)
        if (isPurchase(t))
          LinkCandidate(
            transaction: t,
            back: moneyBackOf(t, linked.where((row) => row.linkedTransactionFk == t.transactionPk),
                currencies: currencies),
          ),
    ];

// A transaction the link picker offers, with how much already came back for it.
class LinkCandidate {
  const LinkCandidate({
    required this.transaction,
    this.back,
    this.net,
    this.bestMatch = false,
    this.sameAmount = false,
  });
  final Transaction transaction;
  final MoneyBack? back;
  // What it comes to with everything that is linked to it (netOf). Null when nothing is.
  final MoneyBack? net;
  // Unsigned, in the currency of `back`.
  double get amountBack => back?.amount.abs() ?? 0;
  // Likely what the row belongs to (_rated).
  final bool bestMatch;
  // Whether it comes to as much as the row.
  final bool sameAmount;

  // The best matches come first, and those with the same amount before the others.
  int get rank => !bestMatch ? 2 : (sameAmount ? 0 : 1);
}

// Rates `t` as the main transaction of `row`. It compares the amount of the row with what `t` comes to with everything
// else that is linked to it, so a purchase that is refunded in part fits a refund of the rest. What `row` itself gives
// back doesn't count. The best matches are:
// - for a fee, and for money that comes back for a transfer, the ones of the row's account and day;
// - for other money that comes back, the ones of its category, as large as the row at least, within linkBestMatchDays. For
//   a row without a category, the ones of exactly its amount.
LinkCandidate _rated(Transaction row, Transaction t, TransactionLinkType type,
    {MoneyBack? back, MoneyBack? linked}) {
  DateTime day = DateTime(row.dateCreated.year, row.dateCreated.month, row.dateCreated.day);
  MoneyBack net = netOf(t, linked);
  // Two payments in one original currency compare in it.
  bool original = row.originalAmount != null && net.original != null && t.originalCurrency == row.originalCurrency;
  double paid = original ? net.original! : net.account;
  double returned = (original ? row.originalAmount! : row.amount).abs();
  // An income is hardly what an income gives money back for, so it is never a best match for one.
  bool likely = t.income != row.income;
  bool same = (paid - returned).abs() < 0.005;
  return LinkCandidate(
    transaction: t,
    back: back,
    net: linked == null ? null : net,
    bestMatch: type == TransactionLinkType.fee || isTransferSide(t)
        ? t.walletFk == row.walletFk && !t.dateCreated.isBefore(day)
        : likely &&
            (row.categoryFk == noCategoryPk ? same : t.categoryFk == row.categoryFk && paid >= returned - 0.005) &&
            !t.dateCreated.isBefore(day.subtract(const Duration(days: linkBestMatchDays))),
    sameAmount: (likely || isTransferSide(t)) && same,
  );
}

// Returns the transactions `row` can name as `type`, for the link picker and the suggestions. Candidates follow the
// rules and are dated up to `days` before the row's day (or on it), or any time before without `days`. A paid row gets
// paid ones only. The best matches come first (_rated), an exact amount at the top, and then the rest. Each group is
// newest first. `search` keeps the rows whose title or note contains it, or whose amount starts with it.
Future<List<LinkCandidate>> linkCandidates(
  FinanceDatabase db,
  Transaction row, {
  String search = "",
  int? days = linkCandidateDays,
  TransactionLinkType type = TransactionLinkType.refund,
}) async {
  DateTime day = DateTime(row.dateCreated.year, row.dateCreated.month, row.dateCreated.day);
  DateTime end = day.add(const Duration(days: 1));
  List<Transaction> rows = await (db.select(db.transactions)
        ..where((t) =>
            (type == TransactionLinkType.fee || row.income ? const Constant(true) : t.income.equals(true)) &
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
  // What another account paid of a purchase is no choice of its own: neither its row nor the item for it.
  Set<String> payments = await _paymentsOfPurchases(db, rows);
  rows.removeWhere((t) => payments.contains(t.transactionPk));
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
      if (linkFits(t, income: row.income, type: type) &&
          !(row.compositeFk != null && row.compositeFk == t.compositeFk) &&
          (query.matchesAny([t.name, t.note, receiptNames[t.compositeFk]]) ||
              t.amount.abs().toStringAsFixed(2).startsWith(query.folded) ||
              (t.originalAmount?.abs().toStringAsFixed(2).startsWith(query.folded) ?? false)))
        t,
  ];
  Iterable<String> keys = rows.map((t) => t.transactionPk);
  Map<String, MoneyBack> back = await _signedBack(db, keys: keys, except: row);
  Map<String, MoneyBack> linked = await _signedSums(db, keys: keys, fees: true, except: row);
  List<LinkCandidate> found = [
    for (Transaction t in rows)
      _rated(row, t, type, back: back[t.transactionPk], linked: linked[t.transactionPk])
  ];
  return [
    for (int rank = 0; rank < 3; rank++)
      for (LinkCandidate c in found)
        if (c.rank == rank) c
  ];
}

// Returns the ones of `rows` that are what another account paid of a purchase, by key: the rows of those accounts, and the
// items that stand for them.
Future<Set<String>> _paymentsOfPurchases(FinanceDatabase db, List<Transaction> rows) async {
  if (!rows.any(isTransferSide)) return const {};
  final $TransactionsTable paid = db.alias(db.transactions, 'paid');
  Map<String, List<Transaction>> composites = {};
  for (Transaction t in await (db.select(db.transactions)
        ..where((t) => t.compositeFk.isInQuery(db.selectOnly(paid)
          ..addColumns([paid.compositeFk])
          ..where(paid.compositeFk.isNotNull() &
              paid.categoryFk.equals(balanceCorrectionCategoryPk) &
              paid.income.equals(true)))))
      .get()) {
    composites.putIfAbsent(t.compositeFk!, () => []).add(t);
  }
  return {
    for (List<Transaction> items in composites.values)
      if (purchasePrice(items) != null)
        for (Transaction t in items)
          if (isMoneyFromAccount(t)) ...[t.transactionPk, ?t.pairedTransactionFk],
  };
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
  Map<String, MoneyBack> back = await _signedBack(db, keys: mains.keys, except: row);
  Map<String, MoneyBack> linked = await _signedSums(db, keys: mains.keys, fees: true, except: row);
  return {
    for (MapEntry<String, Transaction> main in mains.entries)
      if (canLink(row, main.value, type: type))
        main.value.compositeFk!:
            _rated(row, main.value, type, back: back[main.key], linked: linked[main.key])
  };
}

// Returns the purchase that `row`, an income just saved without a link, most likely gives money back
// for: the first best match, or null. Stays quiet for an income in an income category, an item of a
// composite, a row that cannot be linked, and the Deposits category, where income is deposit money
// coming back. Never names a transfer.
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
    if (candidate.bestMatch && !isTransferSide(candidate.transaction)) return candidate.transaction;
  }
  return null;
}

// Moves the money that came back for `targetPk` to the target's new category and subcategory, after the user
// agreed to move it along. Fees keep their category.
Future<void> moveLinkedRows(FinanceDatabase db, String targetPk,
    {required String categoryPk, String? subCategoryPk}) async {
  Transaction? target = await mainTransaction(db, targetPk);
  for (Transaction t in await linkedRowsOf(db, targetPk)) {
    if (target == null || !copiesCategoryOf(target, income: t.income, type: t.linkType!)) continue;
    await db.createOrUpdateTransaction(t.copyWith(
        categoryFk: categoryPk, subCategoryFk: Value(subCategoryPk)));
  }
}

// Returns the rows linked to `targetPks` whose category or subcategory differs from their target's,
// leaving out the rows in `except` and the ones whose category is their own (copiesCategoryOf).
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
          targets[t.linkedTransactionFk] != null &&
          copiesCategoryOf(targets[t.linkedTransactionFk]!, income: t.income, type: t.linkType!) &&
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

// What lists need to know about links: for each main transaction, the money that came back; for each linked
// row, its main transaction. The keys are the ones of mainKeyOf.
class AllLinks {
  AllLinks({required this.backRows, required this.targets}) : backByTarget = _sumsOf(backRows);
  const AllLinks.empty()
      : backRows = const {},
        backByTarget = const {},
        targets = const {};

  // The amount of each row that gave money back, by the key of its main transaction and its own key. A whole
  // composite includes what came back for its items.
  final Map<String, Map<String, MoneyBack>> backRows;
  // The sum of those rows for each main transaction.
  final Map<String, MoneyBack> backByTarget;
  // The main transactions of linked rows, by key. A whole composite is there also when only its items have
  // linked rows.
  final Map<String, Transaction> targets;

  Transaction? targetOf(Transaction t) => targets[mainKeyOf(t)];

  // Returns the money that came back for the main transaction with the key `key`, without the linked rows `except`.
  // Null when nothing else came back.
  MoneyBack? backWithout(String key, List<String> except) {
    if (except.isEmpty) return backByTarget[key];
    List<MoneyBack> rows = [
      for (MapEntry<String, MoneyBack> row in (backRows[key] ?? const {}).entries)
        if (!except.contains(row.key)) row.value
    ];
    return rows.isEmpty ? null : _sumOf(rows);
  }

  bool sameAs(AllLinks other) =>
      backRows.length == other.backRows.length &&
      backRows.entries.every((main) => mapEquals(main.value, other.backRows[main.key])) &&
      mapEquals(targets, other.targets);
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
    backRows: await _signedRows(db),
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

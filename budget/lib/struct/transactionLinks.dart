import 'package:budget/database/tables.dart';
import 'package:budget/struct/cashewExport.dart';
import 'package:budget/struct/compositeSelection.dart' show moveWholeCompositesWithItems;
import 'package:budget/struct/compositeTransactions.dart'
    show
        balanceCorrectionCategoryPk,
        CompositeDraft,
        CompositeItemDraft,
        CompositeItemKind,
        draftFromTransaction,
        itemsOf;
import 'package:budget/struct/currencyFunctions.dart' show todaysRatio;
import 'package:budget/struct/databaseGlobal.dart' show uuid;
import 'package:budget/struct/depositsCategory.dart';
import 'package:budget/struct/textSearch.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:drift/drift.dart';
import 'package:sqlite3/common.dart' hide Row;
import 'package:sqlite3/common.dart' as sqlite show Row;

// Linked transactions: a refund, cashback or reimbursement names the transaction it gives money back
// for. The rules, kept here and restored by repairLinks:
// 1. A linked row and its target have opposite income flags.
// 2. A target is not linked itself.
// 3. Neither side is a transfer or balance correction, a loan's transaction, or credit or debt.
// 4. A row does not name itself or an item of its own composite.
// 5. link_type is set exactly when linked_transaction_fk is.

// How far back the link picker and the suggestions look for a purchase, in days.
const int linkCandidateDays = 120;
// The window, in days, in which a purchase in the same category counts as a best match.
const int linkBestMatchDays = 60;

// Whether `t` can be on either side of a link (rule 3).
bool canBeLinkSide(Transaction t) =>
    t.categoryFk != balanceCorrectionCategoryPk &&
    t.objectiveLoanFk == null &&
    t.type != TransactionSpecialType.credit &&
    t.type != TransactionSpecialType.debt;

// Whether `t` can be named by a link (rules 2 and 3).
bool canBeTarget(Transaction t) =>
    canBeLinkSide(t) && t.linkedTransactionFk == null;

// Whether "Add Refund" applies to `t`: a purchase, an expense that can be named by a link.
bool canAddRefund(Transaction t) => canBeTarget(t) && !t.income;

// Whether `row` may name `target`. `rowIsTarget` says whether other rows name `row`: a target is
// never linked itself.
bool canLink(Transaction row, Transaction target, {bool rowIsTarget = false}) =>
    row.transactionPk != target.transactionPk &&
    !rowIsTarget &&
    canBeLinkSide(row) &&
    canBeTarget(target) &&
    row.income != target.income &&
    !(row.compositeFk != null && row.compositeFk == target.compositeFk);

Future<List<Transaction>> linkedRowsOf(FinanceDatabase db, String targetPk) =>
    (db.select(db.transactions)
          ..where((t) => t.linkedTransactionFk.equals(targetPk))
          ..orderBy([(t) => OrderingTerm.asc(t.dateCreated)]))
        .get();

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
}

// Returns how much came back for `targetPk`, unsigned, in the currency of the target's account.
Future<double> amountBack(FinanceDatabase db, String targetPk) async =>
    ((await _signedBack(db, targetPks: [targetPk]))[targetPk]?.account ?? 0).abs();

// Returns what the rows linked to each target add up to. `targetPks` limits the sums to those targets; null
// sums every target.
Future<Map<String, MoneyBack>> _signedBack(FinanceDatabase db,
    {Iterable<String>? targetPks}) async {
  List<String>? pks = targetPks?.toList();
  if (pks != null && pks.isEmpty) return {};
  Map<String, double> sums = {};
  // The sums in the original currencies, null from the first row on that has none.
  Map<String, double?> originals = {};
  Map<String, String> currencies = {};
  for (QueryRow row in await db.customSelect(
    "SELECT t.linked_transaction_fk AS target, t.amount AS amount, "
    "CASE WHEN t.original_currency = g.original_currency THEN t.original_amount END AS original, "
    "g.original_currency AS original_currency, "
    "rw.currency AS row_currency, tw.currency AS target_currency "
    "FROM transactions t "
    "JOIN transactions g ON g.transaction_pk = t.linked_transaction_fk "
    "LEFT JOIN wallets rw ON rw.wallet_pk = t.wallet_fk "
    "LEFT JOIN wallets tw ON tw.wallet_pk = g.wallet_fk "
    "WHERE t.linked_transaction_fk IS NOT NULL" +
        (pks == null
            ? ""
            : " AND t.linked_transaction_fk IN (${List.filled(pks.length, "?").join(", ")})"),
    variables: [for (String pk in pks ?? []) Variable.withString(pk)],
    readsFrom: {db.transactions, db.wallets},
  ).get()) {
    String target = row.read<String>("target");
    String? from = row.readNullable<String>("row_currency");
    String? to = row.readNullable<String>("target_currency");
    double ratio = from == null || to == null ? 1 : todaysRatio(from, to);
    double? original = row.readNullable<double>("original");
    double? before = originals.containsKey(target) ? originals[target] : 0;
    originals[target] = original == null || before == null ? null : before + original;
    if (row.readNullable<String>("original_currency") case String currency) currencies[target] = currency;
    sums[target] = (sums[target] ?? 0) + row.read<double>("amount") * ratio;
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

// Links `row` to `target` as `type`, and copies the target's category, subcategory and budget
// exclusions to it when `copyCategory` is set. Returns false, and changes nothing, when the rules
// refuse the pair.
Future<bool> linkTransaction(
  FinanceDatabase db,
  Transaction row,
  Transaction target,
  TransactionLinkType type, {
  bool copyCategory = true,
}) async {
  bool rowIsTarget = (await linkedRowsOf(db, row.transactionPk)).isNotEmpty;
  if (!canLink(row, target, rowIsTarget: rowIsTarget)) return false;
  await db.createOrUpdateTransaction(row.copyWith(
    linkedTransactionFk: Value(target.transactionPk),
    linkType: Value(type),
    categoryFk: copyCategory ? target.categoryFk : row.categoryFk,
    subCategoryFk:
        copyCategory ? Value(target.subCategoryFk) : Value(row.subCategoryFk),
    budgetFksExclude: copyCategory
        ? Value(target.budgetFksExclude)
        : Value(row.budgetFksExclude),
  ));
  return true;
}

Future<void> unlinkTransaction(FinanceDatabase db, Transaction row) async {
  if (row.linkedTransactionFk == null && row.linkType == null) return;
  await db.createOrUpdateTransaction(row.copyWith(
    linkedTransactionFk: Value(null),
    linkType: Value(null),
  ));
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
    var open = _stillOpen(target, (await _signedBack(db, targetPks: [target.transactionPk]))[target.transactionPk]);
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
    linkedTransactionFk: target.transactionPk,
    linkType: type,
  );
  if (payment == null) return draft;
  return withTransactionCurrency(draft, target.income ? payment.unsigned.negated : payment.unsigned);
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
  Transaction? target = await db.tryGetTransactionFromPk(targetPk);
  if (target == null || !canBeTarget(target)) return null;
  Transaction draft = await refundDraft(db, target,
      amount: amount, payment: payment, date: date, walletPk: walletPk, type: type);
  await db.createOrUpdateTransaction(draft);
  return draft.transactionPk;
}

// Builds a receipt of money back for several items of a purchase: one item for each of `targets`,
// linked to it as `type`, with what has not come back for it yet. With `refund`, the transaction
// being split, the receipt keeps its amount as the total, the items keep its goal and budgets, and the
// part no item covers keeps its link; a refund of 0 takes the items' total. Without it the receipt is new, named `name`,
// dated now in the first target's account, and its total follows the items. It is in the original currency of the
// purchase when all of `targets` have one.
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
      await _signedBack(db, targetPks: targets.map((t) => t.transactionPk));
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
      tagPks: [...?tagPks],
      personPks: [...?personPks],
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
    newItemTagPks: [...?tagPks],
    newItemPersonPks: [...?personPks],
  );
}

// The items of the receipt `compositePk` that can get a refund, with how much already came back
// for each, for "Refund Items".
Future<List<LinkCandidate>> refundableItemsOf(
    FinanceDatabase db, String compositePk) async {
  List<Transaction> items =
      (await itemsOf(db, compositePk)).where(canAddRefund).toList();
  Map<String, MoneyBack> back =
      await _signedBack(db, targetPks: items.map((t) => t.transactionPk));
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

// Returns the transactions `row` can name, for the link picker and the suggestions. Candidates have
// the opposite sign, follow the rules, are paid, and are dated up to `days` before the row's day (or
// on it). The best matches come first, an exact amount at the top; then the rest, newest first.
// `search` keeps the rows whose title or note contains it, or whose amount starts with it.
Future<List<LinkCandidate>> linkCandidates(
  FinanceDatabase db,
  Transaction row, {
  String search = "",
  int days = linkCandidateDays,
}) async {
  DateTime day = DateTime(row.dateCreated.year, row.dateCreated.month,
      row.dateCreated.day);
  DateTime end = day.add(const Duration(days: 1));
  DateTime start = day.subtract(Duration(days: days));
  List<Transaction> rows = await (db.select(db.transactions)
        ..where((t) =>
            t.income.equals(!row.income) &
            t.transactionPk.equals(row.transactionPk).not() &
            t.categoryFk.equals(balanceCorrectionCategoryPk).not() &
            t.objectiveLoanFk.isNull() &
            t.linkedTransactionFk.isNull() &
            t.paid.equals(true) &
            t.dateCreated.isBiggerOrEqualValue(start) &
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
      if (canBeLinkSide(t) &&
          !(row.compositeFk != null && row.compositeFk == t.compositeFk) &&
          (query.matchesAny([t.name, t.note, receiptNames[t.compositeFk]]) ||
              t.amount.abs().toStringAsFixed(2).startsWith(query.folded) ||
              (t.originalAmount?.abs().toStringAsFixed(2).startsWith(query.folded) ?? false)))
        t,
  ];
  Map<String, MoneyBack> back =
      await _signedBack(db, targetPks: rows.map((t) => t.transactionPk));
  DateTime bestFrom = day.subtract(const Duration(days: linkBestMatchDays));
  List<LinkCandidate> best = [];
  List<LinkCandidate> rest = [];
  for (Transaction t in rows) {
    // Two payments in one original currency compare in it.
    bool original = row.originalAmount != null && t.originalCurrency == row.originalCurrency;
    double paid = (original ? t.originalAmount! : t.amount).abs();
    double returned = (original ? row.originalAmount! : row.amount).abs();
    bool sameAmount = (paid - returned).abs() < 0.005;
    bool isBest = t.categoryFk == row.categoryFk &&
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

// Returns the purchase that `row`, an income just saved without a link, most likely gives money back
// for: the first best match, or null. Stays quiet for an income in an income category, an item of a
// composite, a row that cannot be linked, and the Deposits category, where income is deposit money
// coming back.
Future<Transaction?> suggestedLinkTarget(FinanceDatabase db, Transaction row) async {
  if (!row.income ||
      row.linkedTransactionFk != null ||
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

// Moves the rows linked to `targetPk` to the target's new category and subcategory, after the user
// agreed to move them along.
Future<void> moveLinkedRows(FinanceDatabase db, String targetPk,
    {required String categoryPk, String? subCategoryPk}) async {
  for (Transaction t in await linkedRowsOf(db, targetPk)) {
    await db.createOrUpdateTransaction(t.copyWith(
        categoryFk: categoryPk, subCategoryFk: Value(subCategoryPk)));
  }
}

// Returns the rows linked to `targetPks` whose category or subcategory differs from their target's,
// leaving out the rows in `except`.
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
// then each link that still breaks a rule, or whose target is missing, is cleared. Returns whether it
// changed anything.
Future<bool> repairLinks(FinanceDatabase db) async {
  bool changed = false;
  DateTime now = DateTime.now();
  await db.transaction(() async {
    List<Transaction> linked = await (db.select(db.transactions)
          ..where((t) => t.linkedTransactionFk.isNotNull() | t.linkType.isNotNull()))
        .get();
    if (linked.isEmpty) return;
    Set<String> named = {
      for (Transaction t in linked)
        if (t.linkedTransactionFk != null) t.linkedTransactionFk!
    };
    Map<String, Transaction> targets = {
      for (Transaction t in await (db.select(db.transactions)
            ..where((t) => t.transactionPk.isIn(named)))
          .get())
        t.transactionPk: t
    };

    Future<void> clear(Transaction t) async {
      changed = true;
      Transaction cleared = t.copyWith(
        linkedTransactionFk: Value(null),
        linkType: Value(null),
        dateTimeModified: Value(now),
      );
      if (targets.containsKey(t.transactionPk)) targets[t.transactionPk] = cleared;
      await db.into(db.transactions).insert(cleared.toCompanion(true),
          mode: InsertMode.insertOrReplace);
    }

    List<Transaction> remaining = [];
    for (Transaction t in linked) {
      if (named.contains(t.transactionPk)) {
        await clear(t);
      } else {
        remaining.add(t);
      }
    }
    for (Transaction t in remaining) {
      Transaction? target = t.linkedTransactionFk == null
          ? null
          : targets[t.linkedTransactionFk!];
      bool valid = t.linkedTransactionFk != null &&
          t.linkType != null &&
          target != null &&
          canLink(t, target);
      if (!valid) await clear(t);
    }
  });
  return changed;
}

// What lists need to know about links: for each target, the sum and count of its linked rows; for
// each linked row, its target.
class AllLinks {
  const AllLinks({required this.backByTarget, required this.countByTarget, required this.targets});
  const AllLinks.empty()
      : backByTarget = const {},
        countByTarget = const {},
        targets = const {};

  // What the rows linked to each target add up to.
  final Map<String, MoneyBack> backByTarget;
  final Map<String, int> countByTarget;
  // The targets of linked rows, by key.
  final Map<String, Transaction> targets;
}

// Emits the links again after each change to transactions or accounts, so a renamed purchase and
// a changed currency show at once.
Stream<AllLinks> watchAllLinks(FinanceDatabase db) {
  return db
      .customSelect(
        "SELECT COUNT(*) AS n FROM transactions WHERE linked_transaction_fk IS NOT NULL",
        readsFrom: {db.transactions, db.wallets},
      )
      .watch()
      .asyncMap((_) => loadAllLinks(db));
}

Future<AllLinks> loadAllLinks(FinanceDatabase db) async {
  Map<String, MoneyBack> back = await _signedBack(db);
  Map<String, int> counts = {};
  for (QueryRow row in await db.customSelect(
    "SELECT linked_transaction_fk AS target, COUNT(*) AS n "
    "FROM transactions WHERE linked_transaction_fk IS NOT NULL GROUP BY linked_transaction_fk",
    readsFrom: {db.transactions},
  ).get()) {
    counts[row.read<String>("target")] = row.read<int>("n");
  }
  Map<String, Transaction> targets = back.isEmpty
      ? {}
      : {
          for (Transaction t in await (db.select(db.transactions)
                ..where((t) => t.transactionPk.isIn(back.keys)))
              .get())
            t.transactionPk: t
        };
  return AllLinks(backByTarget: back, countByTarget: counts, targets: targets);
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
    "WHERE t.link_type IS NOT NULL",
  );
  for (sqlite.Row row in rows) {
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

Stream<List<Transaction>> watchLinkedRowsOf(FinanceDatabase db, String targetPk) =>
    (db.select(db.transactions)
          ..where((t) => t.linkedTransactionFk.equals(targetPk))
          ..orderBy([(t) => OrderingTerm.asc(t.dateCreated)]))
        .watch();

// Cashcaval's CSV columns for links, after the other columns. A row's id is its key, so a linked row can
// name its target's row in the same file.
const String csvId = "id";
const String csvLinkedToId = "linked to id";
const String csvLinkType = "link type";

// Returns a row's link columns for Cashcaval's CSV export.
Map<String, String> linkCsvValues(Transaction transaction) => {
      csvId: transaction.transactionPk,
      csvLinkedToId: transaction.linkedTransactionFk ?? "",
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
// that names an id of the same file is linked to the row imported with that id. Ends with
// repairLinks, which clears any pair the rules refuse.
Future<void> restoreLinksFromCsv(
    FinanceDatabase db, List<(String, LinkCsvCells)> rows) async {
  Map<String, String> keyById = {for ((String, LinkCsvCells) row in rows) row.$2.id: row.$1};
  DateTime now = DateTime.now();
  for ((String, LinkCsvCells) row in rows) {
    String? target = keyById[row.$2.linkedToId];
    if (target == null || row.$2.type == null) continue;
    await (db.update(db.transactions)..where((t) => t.transactionPk.equals(row.$1))).write(
      TransactionsCompanion(
        linkedTransactionFk: Value(target),
        linkType: Value(row.$2.type),
        dateTimeModified: Value(now),
      ),
    );
  }
  await repairLinks(db);
}

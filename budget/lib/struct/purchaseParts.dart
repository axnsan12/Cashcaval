import 'package:budget/database/tables.dart';
import 'package:budget/pages/activityPage.dart'
    show DeletedPart, deletedParts, getTransactionFromRecentlyDeleted, hideDeletedTransaction;
import 'package:budget/struct/compositeCategory.dart';
import 'package:budget/struct/compositeSelection.dart' show deleteSelection, readSelection;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/external/entryCallbacks.dart' show moveEntryReferences;
import 'package:budget/struct/external/links.dart' show entryKey;
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/labels.dart' show LabelKind;
import 'package:budget/struct/transactionCurrency.dart';
import 'package:drift/drift.dart';

// The accounts that paid a purchase together (docs/features/composite-transactions.md, "A purchase that several accounts
// paid"), when something outside the purchase changes one of their rows: a deletion, a merge of two accounts, or an
// account that goes. No path leaves one side of a transfer item without the other, and every other account keeps its
// balance.

// Deletes the transaction with this key. A row of a composite goes through it, with its other side: what another account
// paid of a purchase comes off the price, and a friend's share becomes not itemized. The account of the composite pays
// what it did.
Future<void> deleteRow(FinanceDatabase db, String transactionPk) async {
  Transaction? row = await db.tryGetTransactionFromPk(transactionPk);
  if (row == null) return;
  // Deleting an item itself is another matter: its account then pays less.
  await deleteSelection(db, await readSelection(db, [row]), keepPaid: row.compositeFk == null);
}

// Brings back what an account paid of a purchase, from its deleted row or the item for it. A purchase that had no other part
// became a plain transaction by the deletion, and is one from several accounts again. A part that came off the price
// makes the price higher again, and one that the purchase's own account paid as well goes back to the other account.
// Returns false, and changes nothing, when `t` isn't such a part or its purchase is gone.
Future<bool> restorePart(FinanceDatabase db, Transaction t) async {
  String? legPk = [t.transactionPk, t.pairedTransactionFk].where(deletedParts.containsKey).firstOrNull;
  Transaction? leg = legPk == null ? null : getTransactionFromRecentlyDeleted(legPk);
  if (leg == null || await db.tryGetTransactionFromPk(legPk!) != null) return false;
  DeletedPart part = deletedParts[legPk]!;
  Transaction? survivor = part.survivorPk == null ? null : await db.tryGetTransactionFromPk(part.survivorPk!);
  CompositeDraft? draft = await loadCompositeDraft(db, survivor?.compositeFk ?? part.compositePk);
  if (draft == null && survivor != null && !survivor.income && survivor.categoryFk != balanceCorrectionCategoryPk) {
    RowNote note = (await loadEntryNotes(db, transactionPks: [survivor.transactionPk])).single.rows.single;
    draft = draftFromTransaction(survivor,
        tagPks: pksOfLinks(LabelKind.tag, note.links), personPks: pksOfLinks(LabelKind.person, note.links))
      ..offWords = {...note.off};
  }
  if (draft == null || draft.walletPk == leg.walletFk || draft.income) return false;

  TransactionWallet? account = await db.getWalletInstanceOrNull(draft.walletPk);
  TransactionWallet? other = await db.getWalletInstanceOrNull(leg.walletFk);
  if (account == null || other == null) return false;
  TransactionCurrency? payment = draft.payment;
  double worth = leg.amount.abs();
  bool inAccountCurrency = other.currency == account.currency;
  CompositeItemDraft item = CompositeItemDraft(
    transactionPk: part.itemPk,
    amount: part.amount,
    kind: CompositeItemKind.transfer,
    transfersIn: true,
    transferWalletPk: leg.walletFk,
    legPk: leg.transactionPk,
    legAmount: worth,
    unevenSides: (payment == null ? inAccountCurrency : other.currency == payment.originalCurrency) &&
        sidesDiffer(part.amount, leg.amount),
    paidInAccount: payment != null && inAccountCurrency
        ? (original: part.amount, currency: payment.originalCurrency, account: worth)
        : null,
  );
  double paid = draft.total ?? draft.itemsSum;
  int reduced = draft.items.indexWhere((i) => i.transactionPk == part.itemPk);
  if (reduced >= 0) {
    draft.items[reduced] = item;
  } else {
    int place = getTransactionFromRecentlyDeleted(part.itemPk)?.compositeOrder ?? draft.items.length;
    draft.items.insert(place.clamp(0, draft.items.length), item);
    if (part.offPrice || draft.keepTotal) {
      draft.total = part.offPrice ? paid : sumOf([paid, part.amount]);
      applyKeepTotal(draft, null);
    }
    if (!part.offPrice && payment != null && !payment.isEstimate) {
      draft.currency = TransactionCurrency.withAmounts(
        originalAmount: sumOf([payment.originalAmount, part.amount]),
        originalCurrency: payment.originalCurrency,
        accountAmount: sumOf([payment.accountAmount, item.accountAmountIn(payment) ?? part.amount * payment.rate]),
        source: payment.source,
        decimals: account.decimals,
      );
    }
  }
  await saveComposite(db, draft, keepTitle: true);
  await (db.delete(db.deleteLogs)
        ..where((l) =>
            l.type.equalsValue(DeleteLogType.Transaction) & l.entryPk.isIn([leg.transactionPk, part.itemPk])))
      .go();
  return true;
}

// Prepares the deletion of an account with all of its transactions, for the composites that it shares with others:
// - What it paid of a purchase comes off the price, and a friend's share of it becomes not itemized (`deleteRow`).
// - Of a purchase of its own that others paid a part of, each of them keeps that part as an ordinary payment.
Future<void> takeAccountOutOfComposites(FinanceDatabase db, String walletPk) => db.transaction(() async {
      List<QueryRow> rows = await db.customSelect(
        "SELECT i.composite_fk AS composite, l.transaction_pk AS leg, l.wallet_fk = ? AS gone FROM transactions i "
        "JOIN transactions l ON l.transaction_pk = i.paired_transaction_fk "
        "WHERE i.composite_fk IS NOT NULL AND (i.wallet_fk = ?) <> (l.wallet_fk = ?)",
        variables: [Variable(walletPk), Variable(walletPk), Variable(walletPk)],
      ).get();
      await deleteItems(db, [
        for (QueryRow row in rows)
          if (row.read<bool>("gone")) row.read<String>("leg"),
      ], keepPaid: true);
      Map<String, List<String>> left = {};
      for (QueryRow row in rows) {
        if (!row.read<bool>("gone")) {
          left.putIfAbsent(row.read<String>("composite"), () => []).add(row.read<String>("leg"));
        }
      }
      DateTime now = DateTime.now();
      for (MapEntry<String, List<String>> entry in left.entries) {
        CompositeDraft? draft = await loadCompositeDraft(db, entry.key);
        if (draft == null) continue;
        CategoryChoice? category = draft.isPurchaseOfSeveral ? draft.rootCategory : null;
        for (String pk in entry.value) {
          Transaction leg = await db.getTransactionFromPk(pk);
          await db.into(db.transactions).insert(
              leg
                  .copyWith(
                    name: leg.name.trim() == "" ? draft.name : leg.name,
                    categoryFk: leg.income ? null : category?.categoryPk,
                    subCategoryFk: leg.income ? const Value.absent() : Value(category?.subCategoryPk),
                    dateTimeModified: Value(now),
                  )
                  .toCompanion(true),
              mode: InsertMode.insertOrReplace);
        }
      }
    });

// Puts right the purchases whose parts no longer fit, and returns whether it changed any. No balance changes.
// - A part is in the purchase's own account, because another account was merged into it. The part goes, and the account pays
//   it as well.
// - A part has lost the row of its account, by a version that deleted the row alone. It comes off the price.
// - With `join`, after a merge of accounts, two parts of one account become one.
//
// The bank transactions of a part that goes follow it to what holds its amount now. Every device comes to the same rows,
// because a part keeps its keys.
Future<bool> mendPurchases(FinanceDatabase db, {bool join = false}) => db.transaction(() async {
      Set<String> broken = {
        for (QueryRow row in await db
            .customSelect("SELECT i.composite_fk AS composite FROM transactions i "
                "LEFT JOIN transactions l ON l.transaction_pk = i.paired_transaction_fk "
                "WHERE i.composite_fk IS NOT NULL AND i.category_fk = '0' "
                "AND (l.transaction_pk IS NULL AND i.income = 1 OR l.wallet_fk = i.wallet_fk) "
                "${!join ? "" : "UNION SELECT i.composite_fk FROM transactions i "
                    "JOIN transactions l ON l.transaction_pk = i.paired_transaction_fk "
                    "WHERE i.composite_fk IS NOT NULL AND i.income = 1 "
                    "GROUP BY i.composite_fk, l.wallet_fk HAVING COUNT(*) > 1"}")
            .get())
          row.read<String>("composite"),
      };
      bool changed = false;
      for (String compositePk in broken) {
        if (await _mend(db, compositePk, join: join)) changed = true;
      }
      return changed;
    });

Future<bool> _mend(FinanceDatabase db, String compositePk, {required bool join}) async {
  CompositeDraft? draft = await loadCompositeDraft(db, compositePk);
  if (draft == null) return false;
  TransactionWallet? account = await db.getWalletInstanceOrNull(draft.walletPk);
  // The keys of rows that go, and of what holds their amount afterwards. Null stands for the purchase.
  Map<String, String?> gone = {};

  bool purchase = draft.isPurchaseOfSeveral;
  Set<String> halves = {
    if (purchase)
      for (CompositeItemDraft item in draft.moneyFromAccounts)
        if (item.savedLegAmount == null && item.transactionPk != null) item.transactionPk!,
  };
  if (halves.isNotEmpty) takeItemsOff(draft, halves);

  for (CompositeItemDraft item in [...draft.items]) {
    if (!item.isTransfer || item.transferWalletPk != draft.walletPk || item.savedLegAmount == null) continue;
    _payAsWell(draft, item, account?.decimals ?? 2);
    gone[item.legPk!] = null;
  }

  Map<String, CompositeItemDraft> parts = {};
  if (join && purchase) {
    for (CompositeItemDraft item in [...draft.moneyFromAccounts]) {
      CompositeItemDraft? first = parts[item.transferWalletPk];
      if (item.savedLegAmount == null) continue;
      if (first == null) {
        parts[item.transferWalletPk!] = item;
        continue;
      }
      _join(draft, first, item);
      gone[item.legPk!] = first.legPk;
    }
  }
  if (halves.isEmpty && gone.isEmpty) return false;

  // The user didn't delete these rows, so the activity log doesn't offer them.
  Set<String> kept = {for (CompositeItemDraft item in draft.items) ?item.transactionPk};
  for (Transaction t in await itemsOf(db, compositePk)) {
    if (!kept.contains(t.transactionPk)) draft.emptiedPks.add(t.transactionPk);
  }
  String? only = draft.items.length == 1 ? draft.items.single.transactionPk : null;
  String? pk = await saveComposite(db, draft, keepTitle: true, keepEmptyRest: true);
  String whole = entryKey(pk == null ? CashcavalEntryRef(transactionPk: only) : CashcavalEntryRef(compositePk: pk));
  for (MapEntry<String, String?> leg in gone.entries) {
    hideDeletedTransaction(leg.key);
    await moveEntryReferences(db, "t:" + leg.key, leg.value == null ? whole : "t:" + leg.value!);
  }
  return true;
}

// Takes the transfer item `item` out of its composite, whose account has its other side as well. The account paid both, so
// its total takes up the other side.
void _payAsWell(CompositeDraft draft, CompositeItemDraft item, int decimals) {
  double other = draft.currency == null ? item.savedLegAmount! : -item.amount;
  TransactionCurrency? payment = draft.payment;
  bool keeps = draft.keepTotal;
  double total = sumOf([draft.total ?? draft.itemsSum, other]);
  draft.items.remove(item);
  draft.total = total;
  if (payment != null) {
    TransactionCurrency whole = payment.withOriginalAmount(total);
    double paid = roundAmount(payment.accountAmount + item.savedLegAmount!, decimals);
    draft.currency = whole.isEstimate && isRounded(paid, whole.accountAmount, decimals: decimals, units: 1)
        ? whole
        : TransactionCurrency.withAmounts(
            originalAmount: total,
            originalCurrency: payment.originalCurrency,
            accountAmount: paid,
            source: payment.source,
            decimals: decimals,
          );
  }
  double open = draft.notItemized;
  if (open != 0) {
    int? rest = draft.restIndex;
    if (rest != null) draft.items[rest].amount = sumOf([draft.items[rest].amount, open]);
  }
  if (!keeps && draft.notItemized == 0) draft.total = null;
}

// Makes one part of two parts that the same account paid. The first one keeps its keys.
void _join(CompositeDraft draft, CompositeItemDraft first, CompositeItemDraft second) {
  double? inAccount(CompositeItemDraft item) => item.accountAmountIn(draft.currency);
  double paid = sumOf([first.savedLegAmount!.abs(), second.savedLegAmount!.abs()]);
  double amount = sumOf([first.amount, second.amount]);
  first
    ..paidInAccount = inAccount(first) == null || inAccount(second) == null
        ? null
        : (
            original: amount,
            currency: draft.currency!.originalCurrency,
            account: sumOf([inAccount(first)!, inAccount(second)!]),
          )
    ..amount = amount
    ..legAmount = paid
    ..unevenSides = first.unevenSides || second.unevenSides;
  draft.items.remove(second);
}

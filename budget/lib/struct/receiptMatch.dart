import 'package:budget/database/tables.dart';
import 'package:budget/struct/attachedReceipts.dart' show attachedFileLinks;
import 'package:budget/struct/compositeTransactions.dart' show canSplit;
import 'package:budget/struct/external/matching.dart' show autoLinkSimilarity;
import 'package:budget/struct/merchantNames.dart' show textSimilarity;
import 'package:budget/struct/textSearch.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:drift/drift.dart';

// The transaction that a scanned receipt may belong to already, for the box on the review page
// (docs/features/composite-transactions.md, "A transaction that exists already").

// How many days a transaction with a similar name can be off the receipt's day. A bank can report a payment a day later,
// and a receipt without a printed day has the day of the scan.
const int receiptMatchDays = 1;

// What the review knows about a receipt.
typedef ScannedPayment = ({double amount, String currency, DateTime date, String name});

bool _sameName(String a, String b) =>
    foldForSearch(a).trim() == foldForSearch(b).trim() || textSimilarity(a, b) >= autoLinkSimilarity;

// Returns the one transaction among `transactions` that `payment` fits, or null when none does, or when two fit equally
// well. It has the receipt's amount and currency. It is on the receipt's day, or a day off with a similar name. A
// similar name counts before the day. `currencyOf` returns the currency of a transaction's account.
Transaction? transactionOfReceipt(
  ScannedPayment payment,
  Iterable<Transaction> transactions, {
  required String? Function(Transaction transaction) currencyOf,
}) {
  DateTime day = DateTime.utc(payment.date.year, payment.date.month, payment.date.day);
  Transaction? best;
  (int, int)? bestRank;
  bool tied = false;
  for (Transaction t in transactions) {
    if (!canTakeReceipt(t) || !_hasAmount(t, payment, currencyOf(t))) continue;
    int days = DateTime.utc(t.dateCreated.year, t.dateCreated.month, t.dateCreated.day).difference(day).inDays.abs();
    bool named = _sameName(t.name, payment.name);
    if (days > (named ? receiptMatchDays : 0)) continue;
    (int, int) rank = (named ? 0 : 1, days);
    int order = bestRank == null
        ? -1
        : rank.$1 != bestRank.$1
            ? rank.$1.compareTo(bestRank.$1)
            : rank.$2.compareTo(bestRank.$2);
    if (order < 0) (best, bestRank, tied) = (t, rank, false);
    if (order == 0) tied = true;
  }
  return tied ? null : best;
}

// Whether a receipt can be added to a transaction: a paid expense that can be split, without a file attached.
bool canTakeReceipt(Transaction t) =>
    t.paid && t.amount < 0 && canSplit(t) && attachedFileLinks(t.note).isEmpty;

// Whether the transaction has the receipt's amount, in the currency of its account or in the one it was paid in.
bool _hasAmount(Transaction t, ScannedPayment payment, String? accountCurrency) {
  bool same(double amount, String? currency) =>
      currency?.toLowerCase() == payment.currency.toLowerCase() &&
      (amount.abs() - payment.amount).abs() < 0.005;
  TransactionCurrency? paidIn = currencyOfTransaction(t);
  return paidIn == null ? same(t.amount, accountCurrency) : same(paidIn.originalAmount, paidIn.originalCurrency);
}

// Looks for the transaction of `payment` in every account.
Future<Transaction?> findTransactionOfReceipt(FinanceDatabase db, ScannedPayment payment) async {
  DateTime day = DateTime(payment.date.year, payment.date.month, payment.date.day);
  List<TypedResult> rows = await (db.select(db.transactions).join([
    innerJoin(db.wallets, db.wallets.walletPk.equalsExp(db.transactions.walletFk)),
  ])
        ..where(db.transactions.compositeFk.isNull() &
            db.transactions.amount.isSmallerThanValue(0) &
            db.transactions.dateCreated.isBiggerOrEqualValue(
                DateTime(day.year, day.month, day.day - receiptMatchDays)) &
            db.transactions.dateCreated.isSmallerThanValue(
                DateTime(day.year, day.month, day.day + receiptMatchDays + 1))))
      .get();
  Map<String, String?> currencies = {
    for (TypedResult row in rows)
      row.readTable(db.transactions).transactionPk: row.readTable(db.wallets).currency,
  };
  return transactionOfReceipt(
    payment,
    [for (TypedResult row in rows) row.readTable(db.transactions)],
    currencyOf: (t) => currencies[t.transactionPk],
  );
}

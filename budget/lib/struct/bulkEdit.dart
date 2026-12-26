import 'package:budget/database/tables.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart' show isLinked;

/// Returns the date of [day] at the time of day of [original].
///
/// Builds the result from calendar fields, so the wall-clock time stays the
/// same across a daylight saving change.
DateTime onDayKeepingTime(DateTime original, DateTime day) {
  if (original.isUtc) {
    return DateTime.utc(day.year, day.month, day.day, original.hour,
        original.minute, original.second, original.millisecond,
        original.microsecond);
  }
  return DateTime(day.year, day.month, day.day, original.hour, original.minute,
      original.second, original.millisecond, original.microsecond);
}

/// Returns the size of [amount] with the sign that [income] calls for. An
/// amount of 0 stays 0, never -0.
double signedAmount(double amount, bool income) {
  double size = amount.abs();
  if (size == 0) return 0;
  return income ? size : -size;
}

/// Returns [transaction] with an amount the size of [amount]. The sign follows
/// the transaction's `income` flag.
Transaction withAbsoluteAmount(Transaction transaction, double amount) {
  return withPaidAmount(
      transaction, signedAmount(amount, transaction.income));
}

/// Returns [transaction] marked as income or expense, with the sign of its
/// amount to match. A payment in another currency changes the sign of both amounts.
Transaction withIncome(Transaction transaction, bool income) {
  TransactionCurrency? currency = currencyOfTransaction(transaction)?.unsigned;
  if (currency != null && currency.originalAmount != 0) {
    return withTransactionCurrency(
        transaction, income ? currency : currency.negated);
  }
  return transaction.copyWith(
    income: income,
    amount: signedAmount(transaction.amount, income),
  );
}

/// Says whether a bulk Income or Expense edit may change [transaction].
///
/// Lent and borrowed transactions take their direction from their type, and
/// balance corrections (category "0") from their transfer pair. A linked
/// refund and its purchase have opposite signs. Flipping any of them would
/// break the loan, the pair or the link. [isTarget] says whether other rows
/// link to [transaction].
bool canBulkSetIncome(Transaction transaction, {bool isTarget = false}) {
  if (transaction.type == TransactionSpecialType.credit ||
      transaction.type == TransactionSpecialType.debt) return false;
  if (isLinked(transaction) || isTarget) return false;
  return transaction.categoryFk != "0";
}

/// Says whether a bulk Include or Exclude edit may change [transaction].
///
/// Only the Default type uses `paid` to include its amount, and only its edit
/// page shows "Include Amount". The other types use `paid` for paid or
/// settled.
bool canBulkSetIncluded(Transaction transaction) => transaction.type == null;

/// Returns the value that all [values] share, or null when they differ or
/// there are none.
T? sharedValue<T>(Iterable<T> values) {
  if (values.isEmpty) return null;
  T first = values.first;
  for (T value in values) {
    if (value != first) return null;
  }
  return first;
}

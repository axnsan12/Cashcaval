import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:drift/drift.dart';

// Composites in another currency (docs/features/transaction-currency.md §4.1, §5.3 rule 5).
//
// The items of a receipt in euros keep their euros, as printed. What the account pays for all of them, an estimate or
// the bank's amount, is split over the items, so that they add up to it. An item without an original amount is exact,
// in the account's currency, and no split changes it. The items share the original currency, the source and the rate.

double _sum(Iterable<double> amounts) =>
    roundAmount(amounts.fold(0.0, (sum, amount) => sum + amount), 9);

// Splits `accountAmount`, what an account pays for items of `originals`, over them: each takes its original amount at
// `rate`, cut off after the account's decimals. The cents that this leaves go one by one to the items that lost the
// most, the first one first.
List<double> splitAccountAmount(
  List<double> originals, {
  required double rate,
  required double accountAmount,
  required int decimals,
}) {
  num factor = pow(10, decimals);
  List<double> exact = [for (double original in originals) original * rate * factor];
  // The nudge keeps whole cents that binary numbers store as slightly less.
  List<int> cents = [for (double value in exact) (value + value.sign * 1e-6).truncate()];
  int left = (accountAmount * factor).round() - cents.fold(0, (sum, value) => sum + value);
  double lost(int i) => (exact[i] - cents[i]) * left.sign;
  List<int> order = [for (int i = 0; i < originals.length; i++) i]
    ..sort((a, b) {
      int byLoss = (lost(b) - lost(a)).abs() < 1e-6 ? 0 : lost(b).compareTo(lost(a));
      return byLoss != 0 ? byLoss : a.compareTo(b);
    });
  for (int i = 0; left != 0 && order.isNotEmpty; i++) {
    cents[order[i % order.length]] += left.sign;
    left -= left.sign;
  }
  return [for (int value in cents) value / factor];
}

// Splits what the account pays for a composite, `whole`, over its items with these original amounts. `payments` has, for
// each item that another account paid, what its part was worth in the account's currency, and null for the others. The
// others share what is left. Each account paid its part at a rate of its own, so they get the rate that this comes to.
List<double> splitWithPayments(List<double> originals, List<double?> payments, TransactionCurrency whole) {
  if (payments.every((payment) => payment == null)) {
    return splitAccountAmount(originals,
        rate: whole.rate, accountAmount: whole.accountAmount, decimals: whole.decimals);
  }
  List<int> bought = [for (int i = 0; i < originals.length; i++) if (payments[i] == null) i];
  double original = _sum(bought.map((i) => originals[i]));
  double account = roundAmount(whole.accountAmount - _sum(payments.nonNulls), whole.decimals);
  List<double> shares = splitAccountAmount(
    [for (int i in bought) originals[i]],
    rate: original == 0 ? whole.rate : account / original,
    accountAmount: account,
    decimals: whole.decimals,
  );
  return [
    for (int i = 0; i < originals.length; i++) payments[i] ?? shares[bought.indexOf(i)],
  ];
}

// Whether `t`, an item of a composite, is money that another account brought in, with two amounts of its own.
bool _isPayment(Transaction t) => t.categoryFk == "0" && t.income && t.originalAmount != null;

// Returns the two amounts of a composite: those of its items with an original amount, added up. Null when none has
// one.
TransactionCurrency? currencyOfItems(List<Transaction> items, {int decimals = 2}) {
  List<Transaction> foreign = [
    for (Transaction t in items)
      if (t.originalAmount != null && t.originalCurrency != null && t.amountSource != null) t,
  ];
  if (foreign.isEmpty) return null;
  TransactionCurrency shared = currencyOfTransaction(foreign.first, decimals: decimals)!;
  double original = _sum(foreign.map((t) => t.originalAmount!));
  double account = roundAmount(_sum(foreign.map((t) => t.amount)), decimals);
  return TransactionCurrency(
    originalAmount: original,
    originalCurrency: shared.originalCurrency,
    accountAmount: account,
    source: shared.source,
    rate: shared.rate,
    decimals: decimals,
  );
}

// Returns the items with the two amounts of `currency` split over those that have an original amount, which keep it.
// Every item gets the rate. What other accounts paid stays as it is.
List<Transaction> withItemsCurrency(List<Transaction> items, TransactionCurrency currency) {
  List<Transaction> foreign = [
    for (Transaction t in items)
      if (t.originalAmount != null) t,
  ];
  List<double> shares = splitWithPayments(
    [for (Transaction t in foreign) t.originalAmount!],
    [for (Transaction t in foreign) _isPayment(t) ? t.amount : null],
    currency,
  );
  int next = 0;
  return [
    for (Transaction t in items)
      t.originalAmount == null
          ? t.copyWith(
              exchangeRate: Value(currency.fixedRate),
              exchangeRateCurrency:
                  Value(currency.fixedRate == null ? null : currency.originalCurrency),
              exchangeRateOrigin: const Value(FixedRateOrigin.user),
            )
          : withShareOf(t, currency, originalAmount: t.originalAmount!, accountAmount: shares[next++]),
  ];
}

// Returns one item of a composite in another currency: its own two amounts, with the source and the rate of the whole.
Transaction withShareOf(
  Transaction t,
  TransactionCurrency whole, {
  required double originalAmount,
  required double accountAmount,
}) =>
    withTransactionCurrency(
      t,
      TransactionCurrency(
        originalAmount: originalAmount,
        originalCurrency: whole.originalCurrency,
        accountAmount: accountAmount,
        source: whole.source,
        rate: whole.rate,
        decimals: whole.decimals,
      ),
    );

// Returns the items of a composite with their columns in agreement, or the same ones when they agree already. Two
// devices may have changed different items, or an older version one of them alone. The items follow the one that
// changed last:
// - an item in another original currency than it, or in the account's, becomes an exact one with the amount that it has;
// - when their amounts have different sources, such as the bank's and an estimate, all of them take its rate and source;
// - otherwise, amounts that don't fit the rate count as typed by the user, and are split again.
// What other accounts paid keeps its amount in all of this.
List<Transaction> repairedItemsCurrency(
  List<Transaction> items, {
  required String? accountCurrency,
  required int decimals,
}) {
  bool foreign(Transaction t) =>
      t.originalAmount != null && t.originalCurrency != null && t.amountSource != null;
  if (items.every((t) =>
      t.originalAmount == null && t.originalCurrency == null && t.amountSource == null)) return items;
  DateTime changed(Transaction t) => t.dateTimeModified ?? DateTime(0);
  Transaction? newest = items
      .where((t) => foreign(t) && t.originalCurrency != accountCurrency)
      .fold<Transaction?>(null, (a, b) => a == null || changed(b).isAfter(changed(a)) ? b : a);
  if (newest == null ||
      (newest.exchangeRate != null && newest.exchangeRateCurrency != newest.originalCurrency)) {
    return [
      for (Transaction t in items)
        repairedTransactionCurrency(t, accountCurrency: accountCurrency, decimals: decimals),
    ];
  }
  List<Transaction> agreeing = [
    for (Transaction t in items)
      foreign(t) && t.originalCurrency == newest.originalCurrency
          ? t.copyWith(
              amountSource: Value(newest.amountSource),
              originalAmount: Value(t.amount == 0
                  ? t.originalAmount
                  : (t.amount.isNegative ? -1 : 1) * t.originalAmount!.abs()),
            )
          : t.copyWith(
              originalAmount: const Value(null),
              originalCurrency: const Value(null),
              amountSource: const Value(null),
            ),
  ];
  TransactionCurrency shared = currencyOfTransaction(newest, decimals: decimals)!;
  TransactionCurrency whole = currencyOfItems(agreeing, decimals: decimals)!;
  // What was bought has the rate that is left for it by what other accounts paid (splitWithPayments).
  List<Transaction> bought = [for (Transaction t in agreeing) if (t.originalAmount != null && !_isPayment(t)) t];
  double boughtFor = _sum(bought.map((t) => t.originalAmount!));
  double rate = bought.length == agreeing.length || boughtFor == 0
      ? shared.rate
      : (whole.originalAmount * shared.rate - whole.accountAmount + _sum(bought.map((t) => t.amount))) / boughtFor;
  // A share may be up to a cent off.
  bool fits = shared.rate != 0 &&
      bought.every((t) => isRounded(t.amount, t.originalAmount! * rate, decimals: decimals, units: 1));
  if (!fits && whole.originalAmount != 0) {
    bool oneSource = items
            .where((t) => foreign(t) && t.originalCurrency == newest.originalCurrency)
            .map((t) => t.amountSource)
            .toSet()
            .length ==
        1;
    return withItemsCurrency(
        agreeing,
        oneSource || shared.rate == 0
            ? whole.withAccountAmount(whole.accountAmount)
            : TransactionCurrency(
                originalAmount: whole.originalAmount,
                originalCurrency: whole.originalCurrency,
                accountAmount: roundAmount(whole.originalAmount * shared.rate, decimals),
                source: shared.source,
                rate: shared.rate,
                decimals: decimals,
              ));
  }
  // Items that were each worked out on their own can miss the estimate of the whole by a cent.
  if (whole.isEstimate &&
      !isRounded(whole.accountAmount, whole.originalAmount * shared.rate, decimals: decimals, units: 0.5)) {
    return withItemsCurrency(agreeing, whole.withOriginalAmount(whole.originalAmount));
  }
  double? fixed = shared.fixedRate;
  return [
    for (Transaction t in agreeing)
      t.copyWith(
        exchangeRate: Value(fixed),
        exchangeRateCurrency: Value(fixed == null ? null : shared.originalCurrency),
        exchangeRateOrigin: const Value(FixedRateOrigin.user),
      ),
  ];
}

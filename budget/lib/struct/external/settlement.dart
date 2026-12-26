import 'package:budget/database/tables.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/statementRates.dart' show reportsBookedAmount;
import 'package:budget/struct/transactionCurrency.dart';
import 'package:drift/drift.dart';

// How the bank's amount reaches a payment in another currency (docs/features/transaction-currency.md §5.3). The match
// run of an external account ends with it, so a new link, an import and a merge all settle through the same code.

// How far the rate that a bank's amount gives may be from the rate of the day. Beyond it, "Amounts differ" asks.
const double settlementRateShare = 0.10;

// What the external transactions that are linked to one payment say about it together, such as a payment and its
// exchange fee.
class BankPayment {
  const BankPayment({
    required this.amount,
    required this.booked,
    this.originalAmount,
    this.originalCurrency,
  });
  // Signed, in the account's currency.
  final double amount;
  // Whether every row is booked. A pending amount, a scan or a notification can still change.
  final bool booked;
  // What the rows that name one say was paid, and its lower-case currency.
  final double? originalAmount;
  final String? originalCurrency;
}

// Returns what an external transaction of an account in `accountCurrency` says was paid in another currency, and that
// currency in lower case. Null when it names nothing else: a scanned app can show the account's own amount a second
// time, and an amount that went the other way than the account's says nothing about the payment.
({double amount, String currency})? namedOriginal(ExternalTransaction x, String? accountCurrency) {
  double? original = x.originalAmount;
  String? currency = x.originalCurrency?.toLowerCase();
  if (original == null || original == 0 || currency == null || currency == accountCurrency) return null;
  if (x.amount != null && x.amount != 0 && x.amount!.isNegative != original.isNegative) return null;
  return (amount: original, currency: currency);
}

// Returns what linked external transactions of an account in `accountCurrency` report, or null while one of them has
// no amount in that currency, or when they name original amounts in several other ones.
BankPayment? bankPaymentOf(List<ExternalTransaction> rows, String? accountCurrency) {
  if (rows.isEmpty || rows.any((x) => x.amount == null)) return null;
  List<({double amount, String currency})> named = [
    for (ExternalTransaction x in rows) ?namedOriginal(x, accountCurrency),
  ];
  Set<String> currencies = {for (var original in named) original.currency};
  if (currencies.length > 1) return null;
  return BankPayment(
    amount: rows.fold(0.0, (sum, x) => sum + x.amount!),
    booked: rows.every(reportsBookedAmount),
    originalAmount: named.isEmpty ? null : named.fold<double>(0.0, (sum, original) => sum + original.amount),
    originalCurrency: currencies.firstOrNull,
  );
}

// Returns the payment with the bank's amount, or null when nothing changes: it has that amount already, or the bank
// contradicts it and "Amounts differ" asks. `dayRate` is the rate of the payment's day. While none is known, the rate of
// the payment stands in for it.
TransactionCurrency? settledBy(TransactionCurrency payment, BankPayment bank, {required double? dayRate}) {
  if (bank.amount == 0 || payment.originalAmount == 0) return null;
  if (bank.amount.isNegative != payment.originalAmount.isNegative) return null;
  bool originalsAgree = bank.originalAmount == null ||
      (bank.originalCurrency == payment.originalCurrency &&
          (bank.originalAmount! - payment.originalAmount).abs() <= 0.005);
  if (!originalsAgree) return null;
  switch (payment.source) {
    // An amount that the user typed is asked about, unless the bank booked the same.
    case AccountAmountSource.userAmount:
      if (!bank.booked || roundAmount(bank.amount, payment.decimals) != payment.accountAmount) return null;
    // The bank may correct what it booked, but a pending amount says nothing about it.
    case AccountAmountSource.bankBooked:
      if (!bank.booked) return null;
    case AccountAmountSource.dayRate || AccountAmountSource.userRate || AccountAmountSource.bankPending:
      break;
  }
  double rate = bank.amount / payment.originalAmount;
  double expected = dayRate ?? payment.rate;
  if (expected > 0 && (rate - expected).abs() / expected > settlementRateShare) return null;
  TransactionCurrency settled = payment.withAccountAmount(
    roundAmount(bank.amount, payment.decimals),
    source: bank.booked ? AccountAmountSource.bankBooked : AccountAmountSource.bankPending,
  );
  return settled.accountAmount == payment.accountAmount && settled.source == payment.source ? null : settled;
}

// Settles the payments in another currency of a Cashcaval account with the external transactions that are linked to
// them. Returns how many it changed.
Future<int> settlePayments(FinanceDatabase db, AccountLinkState state, {DatedRates? rates}) async {
  TransactionWallet? account = await db.getWalletInstanceOrNull(state.account.walletFk);
  if (account?.currency == null) return 0;
  int settled = 0;
  for (Transaction t in await (db.select(db.transactions)
        ..where((t) =>
            t.walletFk.equals(account!.walletPk) &
            t.originalAmount.isNotNull() &
            t.compositeFk.isNull()))
      .get()) {
    List<String>? linked = state.externalsByEntry["t:" + t.transactionPk];
    TransactionCurrency? payment = currencyOfTransaction(t, decimals: account!.decimals);
    if (linked == null || payment == null) continue;
    BankPayment? bank = bankPaymentOf([
      for (String pk in linked)
        if (state.transactions[pk] case ExternalTransaction x when x.status != ExternalRowStatus.voided) x,
    ], account!.currency);
    if (bank == null) continue;
    TransactionCurrency? changed = settledBy(
      payment,
      bank,
      dayRate: accountRateOn(t.dateCreated,
          currency: payment.originalCurrency, accountCurrency: account.currency!, rates: rates),
    );
    if (changed == null) continue;
    await setTransactionCurrency(db, t, changed);
    settled++;
  }
  return settled;
}

// Turns an amount that came from the bank back into an estimate, for a payment that lost its link, so that the right
// bank row can settle it. Returns whether it changed the transaction.
Future<bool> unsettlePayment(FinanceDatabase db, Transaction t, {DatedRates? rates}) async {
  if (t.amountSource != AccountAmountSource.bankBooked && t.amountSource != AccountAmountSource.bankPending) {
    return false;
  }
  TransactionWallet? account = await db.getWalletInstanceOrNull(t.walletFk);
  TransactionCurrency? payment = currencyOfTransaction(t, decimals: account?.decimals ?? 2);
  if (payment == null) return false;
  double? rate = accountRateOn(t.dateCreated,
      currency: payment.originalCurrency, accountCurrency: account?.currency ?? "", rates: rates);
  await setTransactionCurrency(
      db, t, rate == null ? payment.withTypedRate(payment.rate) : payment.atDayRate(rate));
  return true;
}

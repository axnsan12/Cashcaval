import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeCurrency.dart' show currencyOfItems;
import 'package:budget/struct/compositePayments.dart' show roundToNine;
import 'package:budget/struct/compositeTransactions.dart'
    show CashcavalEntryRef, entryRefOf, itemsOf, setCompositeCurrency, sumOf;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show StatementAmounts, hasUserRate;
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/links.dart' show entryKey, entryRefOfKey;
import 'package:budget/struct/external/statementRates.dart' show reportsBookedAmount, statementAmountsImplausible;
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

  // What is left of it for the items in another currency, after the exact ones.
  BankPayment without(double exact) => exact == 0
      ? this
      : BankPayment(
          amount: roundAmount(amount - exact, 9),
          booked: booked,
          originalAmount: originalAmount,
          originalCurrency: originalCurrency,
        );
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
    amount: roundToNine(rows.fold(0.0, (sum, x) => sum + x.amount!)),
    booked: rows.every(reportsBookedAmount),
    originalAmount: named.isEmpty
        ? null
        : roundToNine(named.fold(0.0, (sum, original) => sum + original.amount)),
    originalCurrency: currencies.firstOrNull,
  );
}

// Whether the bank's amount can be that of the payment: both go the same way, and the bank says the same original
// amount or none.
bool sameOriginalAmounts(TransactionCurrency payment, BankPayment bank) =>
    bank.amount != 0 &&
    payment.originalAmount != 0 &&
    bank.amount.isNegative == payment.originalAmount.isNegative &&
    (bank.originalAmount == null ||
        (bank.originalCurrency == payment.originalCurrency &&
            (bank.originalAmount! - payment.originalAmount).abs() <= 0.005));

// Returns the payment with the bank's amount, or null when nothing changes: it has that amount already, or the bank
// contradicts it and "Amounts differ" asks. `dayRate` is the rate of the payment's day. While none is known, the rate of
// the payment stands in for it.
TransactionCurrency? settledBy(TransactionCurrency payment, BankPayment bank, {required double? dayRate}) {
  // The bank books what was pending.
  if (payment.source == AccountAmountSource.bankPending &&
      bank.booked &&
      roundAmount(bank.amount, payment.decimals) == payment.accountAmount) {
    return payment.withAccountAmount(payment.accountAmount, source: AccountAmountSource.bankBooked);
  }
  if (!sameOriginalAmounts(payment, bank)) return null;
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
// them, and gives ordinary payments the original amount that theirs name. Returns how many it changed.
Future<int> settlePayments(FinanceDatabase db, AccountLinkState state, {DatedRates? rates}) async {
  TransactionWallet? account = await db.getWalletInstanceOrNull(state.account.walletFk);
  if (account?.currency == null) return 0;
  int settled = 0;
  Set<CashcavalEntryRef> entries = {
    for (Transaction t in await (db.select(db.transactions)
          ..where((t) => t.walletFk.equals(account!.walletPk) & t.originalAmount.isNotNull()))
        .get())
      entryRefOf(t),
  };
  for (CashcavalEntryRef ref in entries) {
    List<ExternalTransaction> payments = state.paymentsOf(entryKey(ref));
    if (payments.isEmpty) continue;
    ForeignPayment? entry = await foreignPaymentOf(db, ref);
    if (entry == null) continue;
    TransactionCurrency payment = entry.currency;
    BankPayment? bank = bankPaymentOf(payments, account!.currency);
    if (bank == null) continue;
    TransactionCurrency? changed = settledBy(
      payment,
      bank.without(entry.exact),
      dayRate: accountRateOn(entry.date,
          currency: payment.originalCurrency, accountCurrency: account.currency!, rates: rates),
    );
    if (changed == null) continue;
    await setForeignPayment(db, ref, changed);
    settled++;
  }
  return settled + await _takeStatementOriginals(db, state, account!, rates: rates);
}

// Does that for the links of every external account, without settling anything. Returns whether it changed a payment.
Future<bool> takeAllStatementOriginals(FinanceDatabase db) async {
  int changed = 0;
  for (ExternalAccount account in await db.externalAccountsDao.getAccounts()) {
    TransactionWallet? wallet = await db.getWalletInstanceOrNull(account.walletFk);
    if (wallet?.currency == null) continue;
    changed += await _takeStatementOriginals(db, await loadLinkState(db, account), wallet!);
  }
  return changed > 0;
}

// Gives ordinary payments that the user entered in the account's currency the original amount that their bank rows name,
// and follows a corrected one. All rows have to be booked, and their rate has to be within 10 % of the day's. A rate that
// the user set, or a currency that they took off, stays.
Future<int> _takeStatementOriginals(FinanceDatabase db, AccountLinkState state, TransactionWallet account,
    {DatedRates? rates}) async {
  Map<String, BankPayment> payments = {};
  for (String key in state.externalsByEntry.keys) {
    String? pk = entryRefOfKey(key).transactionPk;
    if (pk == null) continue;
    BankPayment? bank = bankPaymentOf(state.paymentsOf(key), account.currency);
    if (bank != null && bank.booked && bank.originalAmount != null) payments[pk] = bank;
  }
  if (payments.isEmpty) return 0;
  int changed = 0;
  for (Transaction t in await (db.select(db.transactions)
        ..where((t) => t.walletFk.equals(account.walletPk) & t.transactionPk.isIn(payments.keys)))
      .get()) {
    BankPayment bank = payments[t.transactionPk]!;
    if (!t.paid || hasUserRate(t) || t.amount == 0 || t.amount.isNegative != bank.amount.isNegative) continue;
    if (!await takesStatementOriginal(db, t, bank.originalCurrency!)) continue;
    StatementAmounts amounts = StatementAmounts(
      bookedAmount: bank.amount,
      originalAmount: bank.originalAmount!,
      originalCurrency: bank.originalCurrency!,
    );
    if (bank.originalAmount!.isNegative != bank.amount.isNegative ||
        statementAmountsImplausible(amounts, t.dateCreated, account.currency!, rates: rates)) continue;
    // A payment of about the bank's amount is the whole one. Of another amount, such as the user's share, the original
    // one is a share as well.
    bool whole = (t.amount - bank.amount).abs() <= settlementRateShare * bank.amount.abs();
    Transaction taken = withStatementOriginal(
      t,
      original: whole ? bank.originalAmount! : roundAmount(bank.originalAmount! * t.amount / bank.amount, 2),
      currency: bank.originalCurrency!,
      booked: bank.amount,
    );
    // A device on an older version can have worked the rate out with other last digits.
    if (t.exchangeRate != null &&
        sameRate(t.exchangeRate!, taken.exchangeRate!) &&
        taken.copyWith(exchangeRate: Value(t.exchangeRate)) == t) continue;
    await db.update(db.transactions).replace(taken);
    changed++;
  }
  return changed;
}

// Turns an amount that came from the bank back into an estimate, for a payment that lost its link, so that the right
// bank row can settle it. One that has only its original amount from the bank is in the account's currency again, and
// keeps what its account paid. Returns whether it changed the transaction.
Future<bool> unsettlePayment(FinanceDatabase db, CashcavalEntryRef ref, {DatedRates? rates}) async {
  Transaction? single =
      ref.transactionPk == null ? null : await db.tryGetTransactionFromPk(ref.transactionPk!);
  if (single != null && single.originalAmount != null && single.exchangeRateOrigin == FixedRateOrigin.statement) {
    await db.update(db.transactions).replace(withoutTransactionCurrency(single));
    return true;
  }
  ForeignPayment? entry = await foreignPaymentOf(db, ref);
  if (entry == null || !isBankSource(entry.currency.source)) return false;
  TransactionCurrency payment = entry.currency;
  double? rate = accountRateOn(entry.date,
      currency: payment.originalCurrency, accountCurrency: entry.accountCurrency, rates: rates);
  await setForeignPayment(
      db, ref, rate == null ? payment.withTypedRate(payment.rate) : payment.atDayRate(rate));
  return true;
}

// The two amounts of a Cashcaval entry in another currency.
class ForeignPayment {
  const ForeignPayment({
    required this.currency,
    required this.date,
    required this.accountCurrency,
    this.exact = 0,
  });
  final TransactionCurrency currency;
  final DateTime date;
  final String accountCurrency;
  // What the items of a composite without an original amount pay, such as an exchange fee. The bank's amount holds it,
  // and it never changes.
  final double exact;
}

// Returns the two amounts of an entry, or null for one in its account's currency.
Future<ForeignPayment?> foreignPaymentOf(FinanceDatabase db, CashcavalEntryRef ref) async {
  Transaction? single =
      ref.transactionPk == null ? null : await db.tryGetTransactionFromPk(ref.transactionPk!);
  List<Transaction> rows = ref.compositePk != null
      ? await itemsOf(db, ref.compositePk!)
      : [?single];
  if (rows.isEmpty) return null;
  TransactionWallet? account = await db.getWalletInstanceOrNull(rows.first.walletFk);
  TransactionCurrency? currency = currencyOfItems(rows, decimals: account?.decimals ?? 2);
  if (currency == null || account?.currency == null) return null;
  return ForeignPayment(
    currency: currency,
    date: rows.first.dateCreated,
    accountCurrency: account!.currency!,
    exact: sumOf([
      for (Transaction t in rows)
        if (t.originalAmount == null) t.amount,
    ]),
  );
}

// Writes the two amounts of an entry in another currency for the app. The rows keep their modification time.
Future<void> setForeignPayment(FinanceDatabase db, CashcavalEntryRef ref, TransactionCurrency currency) async {
  if (ref.compositePk != null) return setCompositeCurrency(db, ref.compositePk!, currency);
  await setTransactionCurrency(db, await db.getTransactionFromPk(ref.transactionPk!), currency);
}

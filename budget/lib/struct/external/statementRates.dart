import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef, itemsOf;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/settlement.dart' show unsettlePayment;
import 'package:budget/struct/settingsTables.dart' show dayOf;

// Keeps the rate the bank applied on linked Cashcaval transactions (docs/features/external-accounts.md
// §9, item 5). A link that appears, or a linked external transaction whose amounts change, writes
// the rate; a link that goes clears it. A rate the user set always stays.

bool _hasKind(ExternalTransaction x, ExternalSourceKind kind) =>
    x.sourceKinds & (1 << kind.index) != 0;

// Whether an external transaction has the amount that the bank booked.
bool reportsBookedAmount(ExternalTransaction x) =>
    x.amount != null &&
    x.status == ExternalRowStatus.booked &&
    (_hasKind(x, ExternalSourceKind.statement) ||
        _hasKind(x, ExternalSourceKind.api) ||
        _hasKind(x, ExternalSourceKind.psd2));

// Returns the amounts that may set a rate: both must come from a statement, a booked bank row or an
// API row. Pending rows, notifications and scans can still change, so they never do.
StatementAmounts? statementAmountsOf(ExternalTransaction x) {
  if (x.originalAmount == null || x.originalCurrency == null || !reportsBookedAmount(x)) return null;
  return StatementAmounts(
    bookedAmount: x.amount!,
    originalAmount: x.originalAmount!,
    originalCurrency: x.originalCurrency!.toLowerCase(),
  );
}

// Returns the transaction that holds an entry's rate: the transaction itself, or a composite's
// first item, since a composite's items share one rate.
Future<String?> rateTransactionOf(FinanceDatabase db, CashcavalEntryRef ref) async {
  if (ref.transactionPk != null) return ref.transactionPk;
  List<Transaction> items = await itemsOf(db, ref.compositePk!);
  return items.isEmpty ? null : items.first.transactionPk;
}

Future<ExternalTransaction?> _external(FinanceDatabase db, String externalTransactionPk) =>
    db.externalAccountsDao.getTransaction(externalTransactionPk);

// Returns the entry an external transaction is linked to now, or null.
Future<EffectiveLink?> linkOf(FinanceDatabase db, String externalTransactionPk) async {
  ExternalMatchDecision? decision = await db.externalAccountsDao.decisionOf(externalTransactionPk);
  ExternalMatch? match = await (db.select(db.externalMatches)
        ..where((m) => m.externalTransactionFk.equals(externalTransactionPk)))
      .getSingleOrNull();
  Set<String> named = {
    if (decision?.entryRef != null) entryKey(decision!.entryRef!),
    if (match?.entryRef != null) entryKey(match!.entryRef!),
  };
  Set<String> existing = await _existing(db, named);
  return effectiveLink(decision, match, (ref) => existing.contains(entryKey(ref)));
}

Future<Set<String>> _existing(FinanceDatabase db, Set<String> keys) async {
  Set<String> found = {};
  for (String key in keys) {
    CashcavalEntryRef ref = entryRefOfKey(key);
    if (ref.transactionPk != null) {
      if (await db.tryGetTransactionFromPk(ref.transactionPk!) != null) found.add(key);
    } else if ((await itemsOf(db, ref.compositePk!)).isNotEmpty) {
      found.add(key);
    }
  }
  return found;
}

// Writes the bank's rate on the entry an external transaction is linked to. Returns null when it is
// not linked or its amounts can't set a rate.
Future<StatementRateResult?> syncStatementRate(FinanceDatabase db, String externalTransactionPk,
    {DatedRates? rates}) async {
  ExternalTransaction? x = await _external(db, externalTransactionPk);
  if (x == null) return null;
  StatementAmounts? amounts = statementAmountsOf(x);
  if (amounts == null) return null;
  EffectiveLink? link = await linkOf(db, externalTransactionPk);
  if (link == null) return null;
  String? transactionPk = await rateTransactionOf(db, link.ref);
  if (transactionPk == null) return null;
  return applyStatementRate(db, transactionPk, amounts, rates: rates);
}

// Clears a statement rate on an entry whose link went away, and turns the bank's amount of a payment in another
// currency back into an estimate. Leaves a rate or an amount that the user set.
Future<bool> clearStatementRateOf(FinanceDatabase db, CashcavalEntryRef ref) async {
  String? transactionPk = await rateTransactionOf(db, ref);
  if (transactionPk == null) return false;
  Transaction? t =
      ref.transactionPk == null ? null : await db.tryGetTransactionFromPk(ref.transactionPk!);
  if (t?.originalAmount != null) return unsettlePayment(db, t!);
  return clearStatementRate(db, transactionPk);
}

// Returns whether the bank's rate of a linked external transaction is more than 10 % from the
// day's rate, for the note on match cards and in EA-23. Computed on read with the same check
// applyStatementRate makes, so nothing is stored for it.
Future<bool> statementRateImplausible(FinanceDatabase db, ExternalTransaction x, CashcavalEntryRef ref,
    {DatedRates? rates}) async {
  StatementAmounts? amounts = statementAmountsOf(x);
  if (amounts == null) return false;
  String? transactionPk = await rateTransactionOf(db, ref);
  Transaction? t = transactionPk == null ? null : await db.tryGetTransactionFromPk(transactionPk);
  if (t == null || t.originalAmount != null) return false;
  TransactionWallet? wallet = await db.getWalletInstanceOrNull(t.walletFk);
  return statementAmountsImplausible(amounts, t.dateCreated, wallet?.currency ?? "", rates: rates);
}

// The check of statementRateImplausible for a transaction of `date` in an account in `accountCurrency`.
bool statementAmountsImplausible(StatementAmounts amounts, DateTime date, String accountCurrency,
    {DatedRates? rates}) {
  if (amounts.originalCurrency == accountCurrency ||
      amounts.bookedAmount == 0 ||
      amounts.originalAmount == 0 ||
      amounts.bookedAmount.isNegative != amounts.originalAmount.isNegative) {
    return false;
  }
  double rate = amounts.originalAmount / amounts.bookedAmount;
  double dayRate = (rates ?? currentDatedRates)
      .rateOn(dayOf(date), accountCurrency, amounts.originalCurrency);
  return dayRate > 0 && (rate - dayRate).abs() / dayRate > 0.10;
}

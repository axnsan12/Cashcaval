import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef, balanceCorrectionCategoryPk;
import 'package:budget/struct/external/cleanSlates.dart' show rowsBeforeSlate;
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/merge.dart' show dayGap;
import 'package:budget/struct/transactionLinks.dart' show isLinked;
import 'package:drift/drift.dart';

// Payments that a refund cancels out (docs/features/cancelled-pairs.md): a payment and its refund, two
// external transactions of one account, that are linked to each other and need no Cashcaval transaction.
// Both decisions are `ignored` and name the other half in pairedExternalFk. A pair counts only while it
// holds, which is worked out on read: `pairsThatHold` for an account, `counterpartOf` for one row.

// How far apart the two halves may be when the user links them by hand, in days.
const int pairPickerDays = 90;

// Returns half a minor unit of a currency with `decimals`: amounts closer than this are equal.
double halfMinorUnit(int decimals) => 0.5 / pow(10, decimals);

// Whether two external transactions of one account cancel each other out: neither is voided, and their
// amounts in the account's currency are exactly opposite.
bool cancelOut(ExternalTransaction a, ExternalTransaction b, double unit) =>
    a.externalAccountFk == b.externalAccountFk &&
    a.externalTransactionPk != b.externalTransactionPk &&
    a.status != ExternalRowStatus.voided &&
    b.status != ExternalRowStatus.voided &&
    (a.amount ?? 0) != 0 &&
    b.amount != null &&
    (a.amount! + b.amount!).abs() < unit;

// What a decision without another half stores. Null means that an older version of the app wrote it, which
// says nothing about a pair (syncRegistry.dart).
const String noCounterpart = "";

// Whether a decision names the other half of a pair, whether or not the pair still holds.
bool namesCounterpart(ExternalMatchDecision? decision) =>
    decision?.kind == ExternalDecisionKind.ignored &&
    (decision?.pairedExternalFk ?? noCounterpart) != noCounterpart;

// Returns the other half of each external transaction in a pair that holds: both decisions name each
// other, and the two rows still cancel out.
Map<String, String> pairsThatHold(
  Map<String, ExternalMatchDecision> decisions,
  Map<String, ExternalTransaction> transactions,
  double unit,
) {
  Map<String, String> pairs = {};
  for (ExternalMatchDecision d in decisions.values) {
    if (!namesCounterpart(d)) continue;
    String other = d.pairedExternalFk!;
    ExternalMatchDecision? theirs = decisions[other];
    ExternalTransaction? a = transactions[d.externalTransactionFk];
    ExternalTransaction? b = transactions[other];
    if (a == null || b == null || !namesCounterpart(theirs)) continue;
    if (theirs!.pairedExternalFk != d.externalTransactionFk || !cancelOut(a, b, unit)) continue;
    pairs[d.externalTransactionFk] = other;
  }
  return pairs;
}

// Returns what a decision counts as once its pair no longer holds: one that settles nothing and keeps the
// entries that the user turned down.
ExternalMatchDecision withoutPair(ExternalMatchDecision d) =>
    d.copyWith(kind: ExternalDecisionKind.rejected, pairedExternalFk: const Value(noCounterpart));

// Returns the other half of an external transaction, or null when it is in no pair that holds.
Future<ExternalTransaction?> counterpartOf(FinanceDatabase db, String externalTransactionPk) async {
  ExternalMatchDecision? decision = await db.externalAccountsDao.decisionOf(externalTransactionPk);
  if (!namesCounterpart(decision)) return null;
  String other = decision!.pairedExternalFk!;
  ExternalMatchDecision? theirs = await db.externalAccountsDao.decisionOf(other);
  ExternalTransaction? a = await db.externalAccountsDao.getTransaction(externalTransactionPk);
  ExternalTransaction? b = await db.externalAccountsDao.getTransaction(other);
  ExternalAccount? account =
      a == null ? null : await db.externalAccountsDao.getAccount(a.externalAccountFk);
  if (a == null || b == null || theirs == null || account == null) return null;
  Map<String, String> pairs = pairsThatHold(
    {externalTransactionPk: decision, other: theirs},
    {externalTransactionPk: a, other: b},
    await pairUnitOf(db, account),
  );
  if (!pairs.containsKey(externalTransactionPk)) return null;
  Set<String> before = await rowsBeforeSlate(db, account);
  return before.contains(externalTransactionPk) == before.contains(other) ? b : null;
}

Future<double> pairUnitOf(FinanceDatabase db, ExternalAccount account) async =>
    halfMinorUnit((await db.getWalletInstanceOrNull(account.walletFk))?.decimals ?? 2);

// Returns those of the entry `keys` that a cancelled payment may let go of: plain transactions that only one
// external transaction links, without a refund or a fee. Receipts, transfers, loans and repeating transactions stay
// with their bank row.
Future<Set<String>> pairableEntries(
  FinanceDatabase db,
  AccountLinkState state,
  Iterable<String> keys,
) async {
  Set<String> pks = {
    for (String key in keys)
      if (entryRefOfKey(key).transactionPk case String pk)
        if ((state.externalsByEntry[key]?.length ?? 0) <= 1) pk,
  };
  if (pks.isEmpty) return {};
  Set<String> refunded = {
    for (Transaction t in await (db.select(db.transactions)
          ..where((t) => t.linkedTransactionFk.isIn(pks)))
        .get())
      t.linkedTransactionFk!,
  };
  return {
    for (Transaction t in await (db.select(db.transactions)
          ..where((t) => t.transactionPk.isIn(pks)))
        .get())
      if (t.compositeFk == null &&
          t.categoryFk != balanceCorrectionCategoryPk &&
          t.type == null &&
          !isLinked(t) &&
          !refunded.contains(t.transactionPk))
        "t:" + t.transactionPk,
  };
}

// An external transaction that can be the other half of a pair, with the Cashcaval entry it is linked to.
class PairCandidate {
  const PairCandidate(this.transaction, {this.entry});
  final ExternalTransaction transaction;
  final CashcavalEntryRef? entry;
}

// Whether the user may link an external transaction to another one: it isn't in a pair, and nothing in
// Cashcaval accounts for it, or, for a payment, only a transaction that it can let go of.
Future<bool> canBePaired(FinanceDatabase db, AccountLinkState state, ExternalTransaction x) async {
  if ((x.amount ?? 0) == 0 || x.status == ExternalRowStatus.voided) return false;
  if (state.pairs.containsKey(x.externalTransactionPk)) return false;
  EffectiveLink? link = state.links[x.externalTransactionPk];
  if (link == null) return true;
  return x.amount! < 0 && (await pairableEntries(db, state, [link.key])).contains(link.key);
}

// Returns the external transactions that can cancel out `x`, the nearest first: those of its account with
// exactly the opposite amount within `pairPickerDays`, a refund on or after the day of its payment,
// whatever their merchants are. A clean slate between the two rules a row out.
Future<List<PairCandidate>> pairCandidates(
  FinanceDatabase db,
  ExternalAccount account,
  ExternalTransaction x,
) async {
  AccountLinkState state = await loadLinkState(db, account);
  Set<String> before = await rowsBeforeSlate(db, account, linkState: state);
  double unit = await pairUnitOf(db, account);
  bool side = before.contains(x.externalTransactionPk);
  int gap(ExternalTransaction other) => x.amount! < 0
      ? dayGap(x.eventDate, other.eventDate)
      : dayGap(other.eventDate, x.eventDate);
  List<PairCandidate> found = [];
  for (ExternalTransaction other in state.transactions.values) {
    if (!cancelOut(x, other, unit) || gap(other) < 0 || gap(other) > pairPickerDays) continue;
    if (before.contains(other.externalTransactionPk) != side) continue;
    if (!await canBePaired(db, state, other)) continue;
    found.add(PairCandidate(other, entry: state.links[other.externalTransactionPk]?.ref));
  }
  return found
    ..sort((a, b) {
      int byGap = gap(a.transaction).compareTo(gap(b.transaction));
      return byGap != 0
          ? byGap
          : a.transaction.externalTransactionPk.compareTo(b.transaction.externalTransactionPk);
    });
}

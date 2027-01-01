import 'package:budget/database/tables.dart';
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/balanceTransfer.dart' show roundToDecimals;
import 'package:budget/struct/compositeCategory.dart' show existingCategory;
import 'package:budget/struct/compositePayments.dart' show applyPaidTotal, roundToNine;
import 'package:budget/struct/compositeTransactions.dart'
    show
        CashcavalEntryRef,
        CompositeDraft,
        ResolvedEntry,
        combineIntoComposite,
        entryRefOf,
        itemOfLeg,
        loadCompositeDraft,
        purchaseParts,
        resolveEntry,
        saveComposite,
        setCompositeCurrency,
        setLegAmount;
import 'package:budget/struct/purchaseParts.dart' show deleteRow;
import 'package:budget/struct/external/cancelledPairs.dart';
import 'package:budget/struct/external/deletedRows.dart';
import 'package:budget/struct/external/externalImporter.dart' show ExternalImporter;
import 'package:budget/struct/external/linkState.dart' show AccountLinkState, loadLinkState;
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/matching.dart'
    show autoLinkSimilarity, estimateShare, exactNearDays, notARefundKey, otherCurrencyShare, pairRejectionKey;
import 'package:budget/struct/external/merge.dart' show dayGap;
import 'package:budget/struct/external/reconcile.dart' show estimateOf;
import 'package:budget/struct/external/settlement.dart';
import 'package:budget/struct/external/statementRates.dart';
import 'package:budget/struct/merchantNames.dart' show textSimilarity;
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart'
    show addAsRefund, storedTransaction, wholeCompositeKey;
import 'package:drift/drift.dart';

// The user's decisions on external transactions (docs/features/external-accounts.md §5.6, §6.2):
// link, ignore, add, undo, and the actions of the review queue's other cards. Decisions are
// user rows; each action writes them and then runs the engine for the account, so the queue shows
// the next candidate at once. Actions that create Cashcaval transactions write them first and record
// the decision `created` with the new entry.

// The conflicts of §7.4.6, each with its bit in external_match_decisions.dismissedConflicts. Bit 3 stays free,
// because stored rows can have it set.
enum ExternalConflict {
  amountsDiffer(0),
  notConfirmed(1),
  sourcesDisagree(2),
  groupDoesntAddUp(4),
  duplicateInCashcaval(5),
  duplicateFromBank(6);

  const ExternalConflict(this.bit);
  final int bit;
}

ExternalTransaction _required(ExternalTransaction? x, String pk) =>
    x ?? (throw StateError("No external transaction $pk"));

Future<ExternalTransaction> _externalOf(FinanceDatabase db, String pk) async =>
    _required(await db.externalAccountsDao.getTransaction(pk), pk);

// Writes the decision of an external transaction, keeping what the arguments leave out.
Future<void> _writeDecision(
  FinanceDatabase db,
  ExternalTransaction x, {
  required ExternalDecisionKind kind,
  Value<CashcavalEntryRef?> entryRef = const Value.absent(),
  List<String>? rejected,
  bool? acceptedDifference,
  int? dismissedConflicts,
  Value<String?> note = const Value.absent(),
  String? paired,
}) async {
  ExternalMatchDecision? current = await db.externalAccountsDao.decisionOf(x.externalTransactionPk);
  // Any other kind of decision ends a pair.
  String counterpart = paired ??
      (kind == ExternalDecisionKind.ignored ? current?.pairedExternalFk : null) ??
      noCounterpart;
  await db.into(db.externalMatchDecisions).insertOnConflictUpdate(ExternalMatchDecisionsCompanion(
        externalTransactionFk: Value(x.externalTransactionPk),
        externalAccountFk: Value(x.externalAccountFk),
        kind: Value(kind),
        entryRef: entryRef.present ? entryRef : Value(current?.entryRef),
        pairedExternalFk: Value(counterpart),
        rejectedEntryRefs: Value(rejected ?? current?.rejectedEntryRefs),
        acceptedDifference: Value(acceptedDifference ?? current?.acceptedDifference ?? false),
        dismissedConflicts: Value(dismissedConflicts ?? current?.dismissedConflicts ?? 0),
        note: note.present ? note : Value(current?.note),
        dateTimeModified: Value(DateTime.now()),
      ));
}

Future<void> _rerun(FinanceDatabase db, String accountPk) async {
  await runMatchingForAccount(db, accountPk);
}

// Whether the user accepted that the amounts of an external transaction and of `ref` differ. That says nothing about
// another entry.
bool _stillAccepted(ExternalMatchDecision? current, CashcavalEntryRef ref) =>
    (current?.acceptedDifference ?? false) && current?.entryRef == ref;

// Links an external transaction to a Cashcaval entry (Link, Link all, Link to existing…). The entry
// leaves the rejected list if it was there.
Future<void> linkExternal(FinanceDatabase db, String externalTransactionPk, CashcavalEntryRef ref,
    {String? note}) async {
  ExternalTransaction x = await _externalOf(db, externalTransactionPk);
  ExternalMatchDecision? current = await db.externalAccountsDao.decisionOf(externalTransactionPk);
  await _writeDecision(
    db,
    x,
    kind: ExternalDecisionKind.confirmed,
    entryRef: Value(ref),
    rejected: [...?current?.rejectedEntryRefs]..remove(entryKey(ref)),
    acceptedDifference: _stillAccepted(current, ref),
    note: note == null ? const Value.absent() : Value(note),
  );
  await _mergeRowsWithoutAmount(db, x, ref);
  await syncStatementRate(db, externalTransactionPk);
  await _rerun(db, x.externalAccountFk);
}

// Merges the rows without an amount in the account's currency that an entry is linked to into `x`, the row of the
// same payment that has one. A notification in euros and the bank's row then are one external transaction again.
Future<void> _mergeRowsWithoutAmount(FinanceDatabase db, ExternalTransaction x, CashcavalEntryRef ref) async {
  if (x.amount == null) return;
  ExternalAccount? account = await db.externalAccountsDao.getAccount(x.externalAccountFk);
  ResolvedEntry? entry = await resolveEntry(db, ref);
  if (account == null || entry == null) return;
  AccountLinkState state = await loadLinkState(db, account);
  List<ExternalTransaction> open = [
    for (String pk in [...?state.externalsByEntry[entryKey(ref)]])
      if (state.transactions[pk] case ExternalTransaction other when other.amount == null) other,
  ];
  // A fee of the payment has another amount and stays a row of its own.
  var named = namedOriginal(x, account.currency);
  bool near(double? worth, double share) => worth != null && (x.amount! - worth).abs() <= share * worth.abs();
  bool? sameOriginal(ExternalTransaction o) => named == null || o.originalAmount == null
      ? null
      : named.currency == o.originalCurrency?.toLowerCase() && (named.amount - o.originalAmount!).abs() <= 0.005;
  List<ExternalTransaction> same = [
    if (entry.estimated)
      for (ExternalTransaction o in open)
        if (sameOriginal(o) ?? near(entry.total, estimateShare)) o,
  ];
  if (same.isEmpty) {
    // Further off, or with an amount that the user typed, the entry can hold other payments too. Then only one row is
    // the same payment: the nearest one of the name, when the entry and that row are both worth about as much as `x`.
    double similarity(ExternalTransaction o) => (o.displayName ?? "") != "" && o.displayName == x.displayName
        ? 1
        : textSimilarity(o.merchantKey ?? "", x.merchantKey ?? "");
    int days(ExternalTransaction o) => dayGap(o.eventDate, x.eventDate).abs();
    open.removeWhere((o) =>
        sameOriginal(o) == false ||
        !near(entry.total, otherCurrencyShare) ||
        !near(estimateOf(o, account.currency), otherCurrencyShare) ||
        days(o) > exactNearDays ||
        similarity(o) < autoLinkSimilarity);
    open.sort((a, b) {
      int c = days(a).compareTo(days(b));
      if (c == 0) c = similarity(b).compareTo(similarity(a));
      return c != 0 ? c : a.externalTransactionPk.compareTo(b.externalTransactionPk);
    });
    same = open.take(1).toList();
  }
  for (ExternalTransaction other in same) {
    await ExternalImporter(db).mergeByHand(x.externalTransactionPk, other.externalTransactionPk);
  }
}

// Links several external transactions of one account to one entry: a group suggestion's "Link all",
// and Link to Existing on selected rows.
Future<void> linkGroup(FinanceDatabase db, List<String> externalTransactionPks, CashcavalEntryRef ref,
    {String? note}) async {
  String? accountPk;
  for (String pk in externalTransactionPks) {
    ExternalTransaction x = await _externalOf(db, pk);
    accountPk = x.externalAccountFk;
    ExternalMatchDecision? current = await db.externalAccountsDao.decisionOf(pk);
    await _writeDecision(db, x,
        kind: ExternalDecisionKind.confirmed,
        entryRef: Value(ref),
        rejected: [...?current?.rejectedEntryRefs]..remove(entryKey(ref)),
        acceptedDifference: _stillAccepted(current, ref),
        note: note == null ? const Value.absent() : Value(note));
  }
  if (accountPk != null) await _rerun(db, accountPk);
}

// Confirms the automatic links of an entry that the user saved with another amount or on another day. The engine would
// take such a link off without a word, although the page showed it. Now the conflict "Amounts differ" asks about it.
// `before` and `after` are the entry around the save, a plain transaction or a whole composite. In another account, or
// turned around, it isn't the payment that the bank saw, and the engine decides. The same goes for one that waits to be
// paid now, because the bank transaction paid something else. The caller's change of the entry runs the engine.
Future<void> keepAutomaticLinks(FinanceDatabase db, Transaction before, Transaction after) async {
  bool changed = (before.amount - after.amount).abs() >= 0.005 ||
      dayGap(before.dateCreated, after.dateCreated) != 0;
  if (!changed || !after.paid || before.walletFk != after.walletFk || before.amount < 0 != after.amount < 0) return;
  CashcavalEntryRef ref = entryRefOf(after);
  for (ExternalMatch match in await (db.select(db.externalMatches)
        ..where((m) => m.kind.equalsValue(ExternalMatchKind.autoLinked) & m.entryRef.equalsValue(ref)))
      .get()) {
    ExternalMatchDecision? decision =
        await db.externalAccountsDao.decisionOf(match.externalTransactionFk);
    EffectiveLink? link = effectiveLink(decision, match, (_) => true);
    if (link?.origin != LinkOrigin.automatic) continue;
    await _writeDecision(
      db,
      await _externalOf(db, match.externalTransactionFk),
      kind: ExternalDecisionKind.confirmed,
      entryRef: Value(ref),
    );
  }
}

// Links the external transactions that the user chose for an entry before its first save (§5.5). Runs in the database
// transaction of that save, so the engine never sees the entry without them, and links no other one to it. `chosen` holds
// what each of them was linked to when the user chose it, which it is taken from. One that has gone, or that somebody
// linked or ignored since, stays as it is. Returns the ones that it linked, for `settleChosen`.
Future<List<String>> linkChosen(
    FinanceDatabase db, Map<String, CashcavalEntryRef?> chosen, CashcavalEntryRef ref) async {
  List<String> linked = [];
  for (MapEntry<String, CashcavalEntryRef?> choice in chosen.entries) {
    ExternalTransaction? x = await db.externalAccountsDao.getTransaction(choice.key);
    if (x == null || !await _stillAsChosen(db, x, choice.value)) continue;
    ExternalMatchDecision? current = await db.externalAccountsDao.decisionOf(choice.key);
    await _writeDecision(
      db,
      x,
      kind: ExternalDecisionKind.confirmed,
      entryRef: Value(ref),
      rejected: {...?current?.rejectedEntryRefs, if (choice.value != null) entryKey(choice.value!)}.toList(),
      acceptedDifference: false,
    );
    linked.add(choice.key);
  }
  return linked;
}

// Returns those of the chosen external transactions that are still as the user chose them (linkChosen).
Future<List<String>> stillAsChosen(FinanceDatabase db, Map<String, CashcavalEntryRef?> chosen) async => [
      for (MapEntry<String, CashcavalEntryRef?> choice in chosen.entries)
        if (await db.externalAccountsDao.getTransaction(choice.key) case ExternalTransaction x)
          if (await _stillAsChosen(db, x, choice.value)) choice.key,
    ];

Future<bool> _stillAsChosen(FinanceDatabase db, ExternalTransaction x, CashcavalEntryRef? linkedTo) async =>
    x.status != ExternalRowStatus.voided &&
    (await db.externalAccountsDao.decisionOf(x.externalTransactionPk))?.kind != ExternalDecisionKind.ignored &&
    (await linkOf(db, x.externalTransactionPk))?.ref == linkedTo;

// Does the rest of a link once the save is done: gives the entry the bank's amount or rate, takes that from the entries
// that lost an external transaction, and runs the engine. `linked` is what linkChosen returned. One that has gone since,
// such as with a merge, has nothing left to do.
Future<void> settleChosen(FinanceDatabase db, List<String> linked, Map<String, CashcavalEntryRef?> chosen,
    CashcavalEntryRef ref) async {
  for (String pk in linked) {
    if (chosen[pk] case CashcavalEntryRef before) await clearStatementRateOf(db, before);
  }
  List<ExternalTransaction> rows = [
    for (String pk in linked) ?await db.externalAccountsDao.getTransaction(pk),
  ];
  if (rows.isEmpty) return;
  if (linked.length == 1) {
    await _mergeRowsWithoutAmount(db, rows.single, ref);
    await syncStatementRate(db, linked.single);
  }
  await _rerun(db, rows.first.externalAccountFk);
}

// Records that the user created a Cashcaval entry from an external transaction: Add, Settle-up,
// Split… and the refund actions.
Future<void> recordCreated(FinanceDatabase db, String externalTransactionPk, CashcavalEntryRef ref,
    {bool rerun = true, String? note}) async {
  ExternalTransaction x = await _externalOf(db, externalTransactionPk);
  await _writeDecision(db, x,
      kind: ExternalDecisionKind.created,
      entryRef: Value(ref),
      note: note == null ? const Value.absent() : Value(note));
  await syncStatementRate(db, externalTransactionPk);
  if (rerun) await _rerun(db, x.externalAccountFk);
}

// Turns a candidate down for good (Undo under Matched, Change, Unlink). When it was the link, the
// external transaction goes back to the queue and the entry loses the bank's rate.
Future<void> rejectCandidate(
    FinanceDatabase db, String externalTransactionPk, CashcavalEntryRef ref) async {
  ExternalTransaction x = await _externalOf(db, externalTransactionPk);
  ExternalMatchDecision? current = await db.externalAccountsDao.decisionOf(externalTransactionPk);
  EffectiveLink? link = await linkOf(db, externalTransactionPk);
  String key = entryKey(ref);
  bool linkedHere = current?.entryRef != null && entryKey(current!.entryRef!) == key;
  ExternalDecisionKind kind = current == null || linkedHere
      ? ExternalDecisionKind.rejected
      : current.kind;
  await _writeDecision(
    db,
    x,
    kind: kind,
    entryRef: linkedHere ? const Value(null) : const Value.absent(),
    rejected: {...?current?.rejectedEntryRefs, key}.toList(),
  );
  if (link != null && link.key == key) await clearStatementRateOf(db, ref);
  await _rerun(db, x.externalAccountFk);
}

// Unlinks an external transaction from its entry, which it never proposes again.
Future<void> unlinkExternal(FinanceDatabase db, String externalTransactionPk) async {
  EffectiveLink? link = await linkOf(db, externalTransactionPk);
  if (link != null) await rejectCandidate(db, externalTransactionPk, link.ref);
}

// Ignores an external transaction, with an optional reason.
Future<void> ignoreExternal(FinanceDatabase db, String externalTransactionPk, {String? note}) =>
    ignoreSeveral(db, [externalTransactionPk], note: note);

// Ignores several external transactions with one reason, then runs the engine once for each account.
Future<void> ignoreSeveral(FinanceDatabase db, List<String> externalTransactionPks,
    {String? note}) async {
  Set<String> accountPks = {};
  for (String pk in externalTransactionPks) {
    ExternalTransaction x = await _externalOf(db, pk);
    EffectiveLink? link = await linkOf(db, pk);
    await _writeDecision(db, x,
        kind: ExternalDecisionKind.ignored,
        entryRef: const Value(null),
        paired: noCounterpart,
        note: Value(note));
    if (link != null) await clearStatementRateOf(db, link.ref);
    accountPks.add(x.externalAccountFk);
  }
  for (String accountPk in accountPks) {
    await _rerun(db, accountPk);
  }
}

// Marks external transactions as deleted (deletedRows.dart), without running the engine. They and their rows count as
// changed now, so a device that removed one of them before this doesn't take it away.
Future<void> markDeleted(FinanceDatabase db, List<String> externalTransactionPks) => db.transaction(() async {
      DateTime now = DateTime.now();
      for (String pk in externalTransactionPks) {
        ExternalMatchDecision? current = await db.externalAccountsDao.decisionOf(pk);
        await _writeDecision(db, await _externalOf(db, pk),
            kind: ExternalDecisionKind.ignored,
            entryRef: const Value(null),
            paired: noCounterpart,
            rejected: withDeletionTime(current?.rejectedEntryRefs, now),
            note: const Value(deletedDecisionNote));
        await (db.update(db.externalTransactions)..where((x) => x.externalTransactionPk.equals(pk)))
            .write(ExternalTransactionsCompanion(dateTimeModified: Value(now)));
        await (db.update(db.externalSourceRows)..where((r) => r.externalTransactionFk.equals(pk)))
            .write(ExternalSourceRowsCompanion(dateTimeModified: Value(now)));
      }
    });

// Brings deleted external transactions back into the queue.
Future<void> restoreDeleted(FinanceDatabase db, List<String> externalTransactionPks) =>
    unignoreSeveral(db, externalTransactionPks);

// Takes an ignored external transaction back into the queue.
Future<void> unignoreExternal(FinanceDatabase db, String externalTransactionPk) =>
    unignoreSeveral(db, [externalTransactionPk]);

Future<void> unignoreSeveral(FinanceDatabase db, List<String> externalTransactionPks) async {
  Set<String> accountPks = {};
  for (String pk in externalTransactionPks) {
    ExternalTransaction x = await _externalOf(db, pk);
    ExternalMatchDecision? current = await db.externalAccountsDao.decisionOf(pk);
    await _writeDecision(db, x,
        kind: ExternalDecisionKind.rejected,
        rejected: current?.rejectedEntryRefs == null ? null : withoutDeletionTime(current!.rejectedEntryRefs),
        note: const Value(null));
    accountPks.add(x.externalAccountFk);
  }
  for (String accountPk in accountPks) {
    await _rerun(db, accountPk);
  }
}

// A transaction that an action on external transactions deletes, with what goes with it, so that Undo can put it back.
class RemovedTransaction {
  const RemovedTransaction._(this.transaction, this.tags, this.people, this.hashtags);
  final Transaction transaction;
  final List<TransactionToTagLink> tags;
  final List<TransactionToPersonLink> people;
  final List<DismissedHashtag> hashtags;

  static Future<RemovedTransaction> of(FinanceDatabase db, Transaction t) async =>
      RemovedTransaction._(
        t,
        await (db.select(db.transactionToTagLinks)
              ..where((l) => l.transactionPk.equals(t.transactionPk)))
            .get(),
        await (db.select(db.transactionToPersonLinks)
              ..where((l) => l.transactionPk.equals(t.transactionPk)))
            .get(),
        await (db.select(db.transactionDismissedHashtags)
              ..where((d) => d.transactionPk.equals(t.transactionPk)))
            .get(),
      );

  Future<void> restore(FinanceDatabase db) async {
    await db.createOrUpdateTransaction(transaction);
    await db.batch((batch) {
      batch.insertAllOnConflictUpdate(db.transactionToTagLinks, tags);
      batch.insertAllOnConflictUpdate(db.transactionToPersonLinks, people);
      batch.insertAllOnConflictUpdate(db.transactionDismissedHashtags, hashtags);
    });
    await (db.delete(db.deleteLogs)
          ..where((l) =>
              l.type.equalsValue(DeleteLogType.Transaction) &
              l.entryPk.equals(transaction.transactionPk)))
        .go();
  }
}

// What Link Both changed, for its Undo.
class LinkedPair {
  const LinkedPair._(this._before, this._removed);
  final Map<String, ExternalMatchDecision?> _before;
  final RemovedTransaction? _removed;

  // Whether a transaction that Cashcaval had made from the payment is gone.
  bool get removedTransaction => _removed != null;
}

// Returns the transaction that Link Both deletes: the one that Cashcaval made from the payment. Null when
// none is linked to the payment, or when the user typed it.
Future<Transaction?> removedByPair(FinanceDatabase db, String paymentPk) async {
  EffectiveLink? link = await linkOf(db, paymentPk);
  return link?.origin == LinkOrigin.created && link!.ref.transactionPk != null
      ? db.tryGetTransactionFromPk(link.ref.transactionPk!)
      : null;
}

// Links a payment and the refund that cancels it out to each other (docs/features/cancelled-pairs.md).
// Neither needs a Cashcaval transaction then: one that Cashcaval made from the payment is deleted, and one
// that the user typed stays without its bank row. Returns null, and changes nothing, when the two don't
// cancel out or something in Cashcaval accounts for one of them that a pair can't take the place of.
Future<LinkedPair?> linkPair(FinanceDatabase db, String paymentPk, String refundPk) async {
  ExternalTransaction payment = await _externalOf(db, paymentPk);
  ExternalTransaction refund = await _externalOf(db, refundPk);
  ExternalAccount? account = await db.externalAccountsDao.getAccount(payment.externalAccountFk);
  if (account == null || (payment.amount ?? 0) >= 0) return null;
  if (!cancelOut(payment, refund, await pairUnitOf(db, account))) return null;
  AccountLinkState state = await loadLinkState(db, account);
  if (!await canBePaired(db, state, payment) || !await canBePaired(db, state, refund)) return null;
  EffectiveLink? link = state.links[paymentPk];
  Transaction? added = await removedByPair(db, paymentPk);
  LinkedPair pair = LinkedPair._(
    {
      paymentPk: await db.externalAccountsDao.decisionOf(paymentPk),
      refundPk: await db.externalAccountsDao.decisionOf(refundPk),
    },
    added == null ? null : await RemovedTransaction.of(db, added),
  );
  if (link != null && added == null) await clearStatementRateOf(db, link.ref);
  await db.transaction(() async {
    for ((ExternalTransaction, String) half in [(payment, refundPk), (refund, paymentPk)]) {
      await _writeDecision(
        db,
        half.$1,
        kind: ExternalDecisionKind.ignored,
        entryRef: const Value(null),
        paired: half.$2,
        rejected: [...?pair._before[half.$1.externalTransactionPk]?.rejectedEntryRefs]
          ..remove(pairRejectionKey(half.$2)),
        note: const Value(null),
      );
    }
    if (added != null) await deleteRow(db, added.transactionPk);
  });
  await _rerun(db, payment.externalAccountFk);
  return pair;
}

// Puts back what Link Both changed.
Future<void> undoLinkedPair(FinanceDatabase db, LinkedPair pair) async {
  await pair._removed?.restore(db);
  for (MapEntry<String, ExternalMatchDecision?> d in pair._before.entries) {
    await restoreDecision(db, d.key, d.value);
  }
}

// Ends the pair of an external transaction. Both halves go back to the queue, and Cashcaval doesn't propose
// the pair again.
Future<void> unlinkPair(FinanceDatabase db, String externalTransactionPk) async {
  ExternalMatchDecision? decision = await db.externalAccountsDao.decisionOf(externalTransactionPk);
  if (!namesCounterpart(decision)) return;
  ExternalTransaction x = await _externalOf(db, externalTransactionPk);
  ExternalTransaction? other =
      await db.externalAccountsDao.getTransaction(decision!.pairedExternalFk!);
  await db.transaction(() async {
    for ((ExternalTransaction, String) half in [
      (x, decision.pairedExternalFk!),
      if (other != null) (other, externalTransactionPk),
    ]) {
      ExternalMatchDecision? current =
          await db.externalAccountsDao.decisionOf(half.$1.externalTransactionPk);
      if (current?.pairedExternalFk != half.$2) continue;
      await _writeDecision(
        db,
        half.$1,
        kind: ExternalDecisionKind.rejected,
        rejected: {...?current?.rejectedEntryRefs, pairRejectionKey(half.$2)}.toList(),
      );
    }
  });
  await _rerun(db, x.externalAccountFk);
}

// Turns a proposed pair down for good ("Not a Pair"). The refund remembers it.
Future<void> rejectPair(FinanceDatabase db, String paymentPk, String refundPk) async {
  ExternalTransaction refund = await _externalOf(db, refundPk);
  ExternalMatchDecision? current = await db.externalAccountsDao.decisionOf(refundPk);
  await _writeDecision(
    db,
    refund,
    kind: current?.kind ?? ExternalDecisionKind.rejected,
    rejected: {...?current?.rejectedEntryRefs, pairRejectionKey(paymentPk)}.toList(),
  );
  await _rerun(db, refund.externalAccountFk);
}

// Turns down for good that money in gives back a purchase of exactly its amount ("Not a Refund").
Future<void> rejectRefundByAmount(FinanceDatabase db, String externalTransactionPk) async {
  ExternalTransaction x = await _externalOf(db, externalTransactionPk);
  ExternalMatchDecision? current = await db.externalAccountsDao.decisionOf(externalTransactionPk);
  await _writeDecision(
    db,
    x,
    kind: current?.kind ?? ExternalDecisionKind.rejected,
    rejected: {...?current?.rejectedEntryRefs, notARefundKey}.toList(),
  );
  await _rerun(db, x.externalAccountFk);
}

// Keeps a linked pair whose amounts differ ("Keep mine").
Future<void> acceptDifference(FinanceDatabase db, String externalTransactionPk) async {
  ExternalTransaction x = await _externalOf(db, externalTransactionPk);
  ExternalMatchDecision? current = await db.externalAccountsDao.decisionOf(externalTransactionPk);
  EffectiveLink? link = await linkOf(db, externalTransactionPk);
  await _writeDecision(
    db,
    x,
    kind: current?.kind == ExternalDecisionKind.created
        ? ExternalDecisionKind.created
        : ExternalDecisionKind.confirmed,
    entryRef: Value(link?.ref ?? current?.entryRef),
    acceptedDifference: true,
  );
}

// Hides one conflict of an external transaction ("Keep", "Dismiss").
Future<void> dismissConflict(
    FinanceDatabase db, String externalTransactionPk, ExternalConflict conflict) async {
  ExternalTransaction x = await _externalOf(db, externalTransactionPk);
  ExternalMatchDecision? current = await db.externalAccountsDao.decisionOf(externalTransactionPk);
  EffectiveLink? link = await linkOf(db, externalTransactionPk);
  // An automatic link becomes the user's when they keep it, so the dismissal sticks to it.
  ExternalDecisionKind kind = current?.kind ??
      (link != null ? ExternalDecisionKind.confirmed : ExternalDecisionKind.rejected);
  await _writeDecision(
    db,
    x,
    kind: kind,
    entryRef: current == null && link != null ? Value(link.ref) : const Value.absent(),
    dismissedConflicts: (current?.dismissedConflicts ?? 0) | (1 << conflict.bit),
  );
}

// Returns whether the user dismissed a conflict of a decision.
bool conflictDismissed(ExternalMatchDecision? decision, ExternalConflict conflict) =>
    ((decision?.dismissedConflicts ?? 0) & (1 << conflict.bit)) != 0;

// Whether Use Bank Amount can give an entry what several external transactions add up to. A sum of 0, or one that goes
// the other way than the entry, such as that of a payment and its refund, isn't what the entry cost. An entry in another
// currency also needs one original amount, so rows that name several currencies don't fit it.
bool groupAmountFits(List<ExternalTransaction> rows, ResolvedEntry entry, String? accountCurrency) {
  double? sum = totalOfRows(rows);
  if (sum == null || sum == 0 || sum > 0 != (entry.total == 0 ? entry.income : entry.total > 0)) return false;
  if (entry.originalAmount == null) return true;
  BankPayment? bank = bankPaymentOf(rows, accountCurrency);
  return bank != null && (bank.originalAmount == null || bank.originalAmount!.sign == sum.sign);
}

// Sets an entry's amount to what the bank says ("Use bank amount"), and the other leg of a transfer with it.
// `externalTransactionPks` has every external transaction that is linked to the entry, and their sum counts.
// A composite gets it as its total, and its rest takes the difference. One in another currency keeps its items
// while they add up to what the bank says was paid, and what the account pays for them changes. Automatic links become
// the user's own. Returns false, and changes nothing, when the entry can't have that amount.
Future<bool> useBankAmount(FinanceDatabase db, List<String> externalTransactionPks) => db.transaction(() async {
      List<(ExternalTransaction, EffectiveLink)> linked = [];
      for (String pk in externalTransactionPks) {
        ExternalTransaction x = await _externalOf(db, pk);
        EffectiveLink? link = await linkOf(db, pk);
        if (x.amount == null || link == null || (linked.isNotEmpty && linked.first.$2.key != link.key)) return false;
        linked.add((x, link));
      }
      if (linked.isEmpty) return false;
      List<ExternalTransaction> rows = [for ((ExternalTransaction, EffectiveLink) l in linked) l.$1];
      if (!await _payAsBank(db, linked.first.$2.ref, rows)) return false;
      for ((ExternalTransaction, EffectiveLink) l in linked) {
        await _confirmLink(db, l.$1, l.$2);
      }
      return true;
    });

// Writes the sum of the external transactions `rows` as the amount of the entry `ref` that they are linked to. Returns
// false when it can't be that. The other side of a transfer follows, unless `withOtherSide` is false.
Future<bool> _payAsBank(FinanceDatabase db, CashcavalEntryRef ref, List<ExternalTransaction> rows,
    {bool withOtherSide = true}) async {
  double total = totalOfRows(rows)!;
  if (rows.length > 1) {
    ResolvedEntry? entry = await resolveEntry(db, ref);
    if (entry == null) return false;
    String? currency = (await db.getWalletInstanceOrNull(entry.walletPk))?.currency;
    if (!groupAmountFits(rows, entry, currency)) return false;
  }
  if (ref.compositePk != null) return _payCompositeAsBank(db, ref, rows);
  Transaction? t = await db.tryGetTransactionFromPk(ref.transactionPk!);
  if (t == null) return false;
  // The part of an account that paid a purchase, or a friend's share: only what the bank reports for changes.
  if (t.categoryFk == "0" && await itemOfLeg(db, t.transactionPk) != null) {
    return setLegAmount(db, t.transactionPk, total);
  }
  Transaction? leg = withOtherSide ? await _mirroredLeg(db, t) : null;
  Transaction? changed = await _withBankAmount(db, t, rows);
  if (changed == null) return false;
  await db.createOrUpdateTransaction(
    changed.copyWith(dateTimeModified: Value(DateTime.now())),
    originalTransaction: t,
  );
  if (leg != null) {
    // The leg in the original currency holds what the bank says was paid there.
    double amount = t.originalAmount != null ? -changed.originalAmount! : -total;
    await db.createOrUpdateTransaction(
      leg.copyWith(amount: amount, income: amount > 0, dateTimeModified: Value(DateTime.now())),
      originalTransaction: leg,
    );
  }
  return true;
}

// Gives a payment in another currency, which was due until now, what its bank rows say that was paid: their sum, and
// their original amount where Use Bank Amount would take it. Where their original amounts don't fit, such as those of
// two currencies, it keeps its own and takes the sum alone. Without an amount of each row it stays an estimate.
Future<void> _payDueAsBank(FinanceDatabase db, CashcavalEntryRef ref, List<ExternalTransaction> rows,
    {required bool withOtherSide}) async {
  double? total = totalOfRows(rows);
  if (total == null || await _payAsBank(db, ref, rows, withOtherSide: withOtherSide)) return;
  ForeignPayment? entry = await foreignPaymentOf(db, ref);
  if (entry == null) return;
  double amount = roundAmount(total - entry.exact, entry.currency.decimals);
  if (amount == 0 || amount.isNegative != entry.currency.originalAmount.isNegative) return;
  await setForeignPayment(
    db,
    ref,
    entry.currency.withAccountAmount(
      amount,
      source: rows.every(reportsBookedAmount) ? AccountAmountSource.bankBooked : AccountAmountSource.bankPending,
    ),
  );
}

// Gives a composite the amount of its bank rows. Returns false when they say nothing that fits it.
Future<bool> _payCompositeAsBank(
    FinanceDatabase db, CashcavalEntryRef ref, List<ExternalTransaction> rows) async {
  CompositeDraft? draft = await loadCompositeDraft(db, ref.compositePk!);
  if (draft == null) return false;
  ForeignPayment? entry = await foreignPaymentOf(db, ref);
  if (entry == null) {
    applyPaidTotal(draft, totalOfRows(rows)!);
    await saveComposite(db, draft, keepEmptyRest: true);
    return true;
  }
  BankPayment? bank = bankPaymentOf(rows, entry.accountCurrency)?.without(entry.exact);
  if (bank == null) return false;
  TransactionCurrency payment = entry.currency;
  if (!sameOriginalAmounts(payment, bank)) {
    // The bank says that another amount was paid in the currency of the items, such as one with a tip.
    if (draft.currency == null ||
        bank.originalAmount == null ||
        bank.originalCurrency != payment.originalCurrency ||
        bank.amount == 0 ||
        (bank.amount > 0) != draft.income) return false;
    applyPaidTotal(draft, bank.originalAmount!);
    await saveComposite(db, draft, keepEmptyRest: true);
    payment = (await foreignPaymentOf(db, ref))!.currency;
  }
  await setCompositeCurrency(
    db,
    ref.compositePk!,
    payment.withAccountAmount(
      bank.amount,
      source: bank.booked ? AccountAmountSource.bankBooked : AccountAmountSource.bankPending,
    ),
    modifiedAt: DateTime.now(),
  );
  return true;
}

// Makes an automatic link the user's own.
Future<void> _confirmLink(FinanceDatabase db, ExternalTransaction x, EffectiveLink link) async {
  if (link.origin != LinkOrigin.automatic) return;
  await _writeDecision(db, x, kind: ExternalDecisionKind.confirmed, entryRef: Value(link.ref));
}

// Returns the transaction with the sum of its bank rows. A payment in another currency also takes the bank's original
// amount when it gives one, such as a dinner with a tip. Null when the rows name several other currencies.
Future<Transaction?> _withBankAmount(
    FinanceDatabase db, Transaction t, List<ExternalTransaction> rows) async {
  TransactionWallet? account = await db.getWalletInstanceOrNull(t.walletFk);
  int decimals = account?.decimals ?? 2;
  double total = totalOfRows(rows)!;
  TransactionCurrency? payment = currencyOfTransaction(t, decimals: decimals);
  if (payment == null) return t.copyWith(amount: total, income: total > 0);
  BankPayment? bank = bankPaymentOf(rows, account?.currency);
  if (bank == null) return null;
  // A side of a transfer stays in the currency of the other side.
  bool named = bank.originalAmount != null &&
      (t.categoryFk != "0" || bank.originalCurrency == payment.originalCurrency);
  return withTransactionCurrency(
    t,
    TransactionCurrency.withAmounts(
      originalAmount: named
          ? bank.originalAmount!
          : total.isNegative == payment.originalAmount.isNegative
              ? payment.originalAmount
              : -payment.originalAmount,
      originalCurrency: named ? bank.originalCurrency! : payment.originalCurrency,
      accountAmount: roundAmount(total, decimals),
      source: bank.booked ? AccountAmountSource.bankBooked : AccountAmountSource.bankPending,
      decimals: decimals,
    ),
  );
}

// Returns the other leg of a transfer when it has the same amount in the same currency, or the leg's original amount,
// so it has to follow a change. Null for one that a bank row of its own accounts for, and for a transaction that is
// no transfer.
Future<Transaction?> _mirroredLeg(FinanceDatabase db, Transaction t) async {
  Transaction? leg =
      t.categoryFk == "0" ? await db.getCloselyRelatedBalanceCorrectionTransaction(t) : null;
  if (leg == null || (leg.amount + (t.originalAmount ?? t.amount)).abs() >= 0.005) return null;
  String? currency = t.originalCurrency ?? (await db.getWalletInstanceOrNull(t.walletFk))?.currency;
  if (currency != (await db.getWalletInstanceOrNull(leg.walletFk))?.currency) return null;
  return (await linkedEntryKeys(db)).contains(entryKey(entryRefOf(leg))) ? null : leg;
}

Future<String> _insertTransaction(FinanceDatabase db, Transaction draft) async {
  int? rowId = await db.createOrUpdateTransaction(draft, insert: true);
  return (await db.getTransactionFromRowId(rowId!)).transactionPk;
}

// Returns the category that associated titles give a title, ignoring case, or null.
Future<String?> categoryForTitle(FinanceDatabase db, String title) async {
  String folded = title.trim().toLowerCase();
  if (folded.isEmpty) return null;
  TransactionAssociatedTitle? match = await (db.select(db.associatedTitles)
        ..where((a) => a.title.lower().equals(folded))
        ..orderBy([(a) => OrderingTerm.desc(a.order)])
        ..limit(1))
      .getSingleOrNull();
  return match?.categoryFk;
}

// Returns what an external transaction is worth in its account's currency: its amount, or the original one at
// the rate of the payment's day while no source gave another. Null without a rate for it.
Future<double?> worthOf(FinanceDatabase db, ExternalTransaction x, ExternalAccount account) async {
  if (x.amount != null) return x.amount;
  int decimals = (await db.getWalletInstanceOrNull(account.walletFk))?.decimals ?? 2;
  double? estimate = estimateOf(x, account.currency);
  return estimate == null ? null : roundToDecimals(estimate, decimals);
}

// Returns the payment that an external transaction reports in another currency (§5.4 rule 6): the bank's amount
// beside it, or an estimate at the rate of its day. Null for one in the account's currency, and without a known rate.
Future<TransactionCurrency?> paymentOf(
    FinanceDatabase db, ExternalTransaction x, ExternalAccount account) async {
  var named = namedOriginal(x, account.currency);
  if (named == null || x.amount == 0) return null;
  int decimals = (await db.getWalletInstanceOrNull(account.walletFk))?.decimals ?? 2;
  if (x.amount != null) {
    return TransactionCurrency.withAmounts(
      originalAmount: named.amount,
      originalCurrency: named.currency,
      accountAmount: roundAmount(x.amount!, decimals),
      source: reportsBookedAmount(x) ? AccountAmountSource.bankBooked : AccountAmountSource.bankPending,
      decimals: decimals,
    );
  }
  double? rate =
      accountRateOn(x.eventDate, currency: named.currency, accountCurrency: account.currency);
  return rate == null
      ? null
      : TransactionCurrency.atRate(
          originalAmount: named.amount,
          originalCurrency: named.currency,
          rate: rate,
          decimals: decimals,
        );
}

// What Add starts from: the renamed merchant, its category from the rename rule or
// associated titles, and the event date (12:00 when the time is unknown).
class ExternalDraft {
  const ExternalDraft({
    required this.title,
    required this.amount,
    required this.date,
    required this.walletPk,
    this.categoryPk,
    this.subCategoryPk,
    this.payment,
  });
  final String title;
  // The two amounts of a payment in another currency.
  final TransactionCurrency? payment;
  // The bank's amount, or an estimate while the external transaction has none (worthOf).
  final double amount;
  final DateTime date;
  final String walletPk;
  final String? categoryPk;
  final String? subCategoryPk;

  // Returns the draft as a new transaction, titled `name` when it is given.
  Transaction toTransaction({String? name, required String categoryPk, String? subCategoryPk}) {
    Transaction added = Transaction(
      transactionPk: "-1",
      name: name ?? title,
      amount: amount,
      note: "",
      categoryFk: categoryPk,
      subCategoryFk: subCategoryPk,
      walletFk: walletPk,
      dateCreated: date,
      income: amount > 0,
      paid: true,
      skipPaid: false,
    );
    return payment == null ? added : withTransactionCurrency(added, payment!);
  }
}

Future<ExternalDraft?> draftFromExternal(FinanceDatabase db, String externalTransactionPk) async {
  ExternalTransaction x = await _externalOf(db, externalTransactionPk);
  ExternalAccount? account = await db.externalAccountsDao.getAccount(x.externalAccountFk);
  TransactionCurrency? payment = account == null ? null : await paymentOf(db, x, account);
  double? amount =
      account == null ? null : payment?.accountAmount ?? await worthOf(db, x, account);
  if (account == null || amount == null) return null;
  String title = (x.displayName ?? x.counterparty ?? "").trim();
  (String, String?)? category;
  if (x.renameRuleFk != null) {
    MerchantRenameRule? rule = await (db.select(db.merchantRenameRules)
          ..where((r) => r.merchantRenameRulePk.equals(x.renameRuleFk!)))
        .getSingleOrNull();
    category = await existingCategory(db, rule?.categoryFk, rule?.subCategoryFk);
  }
  category ??= await existingCategory(db, await categoryForTitle(db, title), null);
  DateTime date = paymentTimeOf(x);
  return ExternalDraft(
    title: title,
    amount: amount,
    date: date,
    walletPk: account.walletFk,
    categoryPk: category?.$1,
    subCategoryPk: category?.$2,
    payment: payment,
  );
}

// What became of an external transaction that needs no answer anymore.
class SettledRow {
  const SettledRow(this.entry);
  // The Cashcaval entry it is linked to, or null when it is ignored, voided or gone.
  final CashcavalEntryRef? entry;
}

// Returns what became of an external transaction, or null while nothing in Cashcaval accounts for it. A
// decision that names a deleted entry settles nothing here, so the row can be added again.
Future<SettledRow?> settledRowOf(FinanceDatabase db, String externalTransactionPk) async {
  ExternalTransaction? x = await db.externalAccountsDao.getTransaction(externalTransactionPk);
  if (x == null || x.status == ExternalRowStatus.voided) return const SettledRow(null);
  EffectiveLink? link = await linkOf(db, externalTransactionPk);
  if (link != null) return SettledRow(link.ref);
  ExternalMatchDecision? decision = await db.externalAccountsDao.decisionOf(externalTransactionPk);
  if (decision?.kind != ExternalDecisionKind.ignored) return null;
  // A pair settles its rows only while it holds.
  bool settles = !namesCounterpart(decision) || await counterpartOf(db, externalTransactionPk) != null;
  return settles ? const SettledRow(null) : null;
}

// Adds a Cashcaval transaction for an external transaction and records it as created: Add on several
// rows, Add Again, and the sheet of EA-47. Returns its key, or null when no category is known and
// none was given, or when the row was settled in the meantime.
Future<String?> quickAddExternal(FinanceDatabase db, String externalTransactionPk,
    {String? categoryPk, String? subCategoryPk, String? title, String? note}) async {
  if (await settledRowOf(db, externalTransactionPk) != null) return null;
  ExternalDraft? draft = await draftFromExternal(db, externalTransactionPk);
  if (draft == null) return null;
  String? category = categoryPk ?? draft.categoryPk;
  if (category == null) return null;
  // In one step, because Android can end the background job that adds a payment, and it would add it again.
  return db.transaction(() async {
    String pk = await _insertTransaction(
      db,
      draft.toTransaction(
        name: title,
        categoryPk: category,
        subCategoryPk: categoryPk != null ? subCategoryPk : draft.subCategoryPk,
      ),
    );
    await recordCreated(db, externalTransactionPk, CashcavalEntryRef(transactionPk: pk), note: note);
    return pk;
  });
}

// Moves a transaction that Cashcaval has under another account into this one and links it ("Move to
// Card and link").
Future<void> moveAndLink(FinanceDatabase db, String externalTransactionPk, CashcavalEntryRef ref,
    {String? note}) async {
  ExternalTransaction x = await _externalOf(db, externalTransactionPk);
  ExternalAccount? account = await db.externalAccountsDao.getAccount(x.externalAccountFk);
  if (account == null || ref.transactionPk == null) return;
  Transaction? t = await db.tryGetTransactionFromPk(ref.transactionPk!);
  // An account that takes part in the purchase already can't get another account's part of it.
  if (t == null || (await purchaseParts(db))[t.transactionPk]?.walletPks.contains(account.walletFk) == true) return;
  await db.createOrUpdateTransaction(
    // Move offers only accounts in the currency of this one, so both amounts stay.
    t.copyWith(walletFk: account.walletFk, dateTimeModified: Value(DateTime.now())),
    originalTransaction: t,
  );
  await linkExternal(db, externalTransactionPk, ref, note: note);
}

// Writes the two legs of a transfer and returns their keys, source first. Each leg is a Balance
// Correction; the source leg names the destination in pairedTransactionFk.
Future<(String, String)> _writeTransfer(
  FinanceDatabase db, {
  required String sourceWalletPk,
  required double sourceAmount,
  required String destinationWalletPk,
  required double destinationAmount,
  required DateTime date,
  required String title,
  String note = "",
  TransactionCurrency? sourceCurrency,
  TransactionCurrency? destinationCurrency,
}) async {
  Transaction withCurrency(Transaction leg, TransactionCurrency? currency) =>
      currency == null ? leg : withTransactionCurrency(leg, currency);
  String destinationPk = await _insertTransaction(
    db,
    withCurrency(
      Transaction(
        transactionPk: "-1",
        name: title,
        amount: destinationAmount,
        note: note,
        categoryFk: "0",
        walletFk: destinationWalletPk,
        dateCreated: date.add(const Duration(seconds: 1)),
        income: destinationAmount > 0,
        paid: true,
        skipPaid: false,
      ),
      destinationCurrency,
    ),
  );
  String sourcePk = await _insertTransaction(
    db,
    withCurrency(
      Transaction(
        transactionPk: "-1",
        pairedTransactionFk: destinationPk,
        name: title,
        amount: sourceAmount,
        note: note,
        categoryFk: "0",
        walletFk: sourceWalletPk,
        dateCreated: date,
        income: sourceAmount > 0,
        paid: true,
        skipPaid: false,
      ),
      sourceCurrency,
    ),
  );
  if (note.trim() != "") await turnOffNotes(db, [sourcePk, destinationPk]);
  return (sourcePk, destinationPk);
}

// Creates a transfer between two linked accounts for a transfer suggestion and links each leg to
// its account's external transaction. Returns the leg keys, this account's first.
Future<(String, String)?> createTransferAndLink(
    FinanceDatabase db, String externalTransactionPk, String otherExternalPk,
    {required String title}) async {
  ExternalTransaction x = await _externalOf(db, externalTransactionPk);
  ExternalTransaction y = await _externalOf(db, otherExternalPk);
  ExternalAccount? a = await db.externalAccountsDao.getAccount(x.externalAccountFk);
  ExternalAccount? b = await db.externalAccountsDao.getAccount(y.externalAccountFk);
  if (a == null || b == null || x.amount == null || y.amount == null) return null;
  bool outOfThis = x.amount! < 0;
  (String, String) legs = await _writeTransfer(
    db,
    sourceWalletPk: outOfThis ? a.walletFk : b.walletFk,
    sourceAmount: outOfThis ? x.amount! : y.amount!,
    destinationWalletPk: outOfThis ? b.walletFk : a.walletFk,
    destinationAmount: outOfThis ? y.amount! : x.amount!,
    date: outOfThis ? x.eventDate : y.eventDate,
    title: title,
  );
  String here = outOfThis ? legs.$1 : legs.$2;
  String there = outOfThis ? legs.$2 : legs.$1;
  await recordCreated(db, externalTransactionPk, CashcavalEntryRef(transactionPk: here), rerun: false);
  await recordCreated(db, otherExternalPk, CashcavalEntryRef(transactionPk: there), rerun: false);
  await _rerun(db, a.externalAccountPk);
  await _rerun(db, b.externalAccountPk);
  return (here, there);
}

// Records a bank row as a transfer between this account and another Cashcaval account ("Transfer to or
// from another account…"), with the bank's amount, date and note. The bank row links to the leg in
// this account. Returns that leg's key. A transfer across currencies converts the other leg with
// `otherAmount`, signed for the other account; without it the other leg mirrors the bank amount. A bank row that names
// an amount in the other account's currency, such as a cash withdrawal abroad, gives the other leg that amount.
Future<String?> transferWithWallet(FinanceDatabase db, String externalTransactionPk,
    {required String otherWalletPk, String? title, double? otherAmount}) async {
  ExternalTransaction x = await _externalOf(db, externalTransactionPk);
  ExternalAccount? account = await db.externalAccountsDao.getAccount(x.externalAccountFk);
  if (account == null || otherWalletPk == account.walletFk) return null;
  TransactionCurrency? payment = await paymentOf(db, x, account);
  TransactionWallet? otherWallet = await db.getWalletInstanceOrNull(otherWalletPk);
  if (payment?.originalCurrency != otherWallet?.currency) payment = null;
  double? amount = payment?.accountAmount ?? await worthOf(db, x, account);
  if (amount == null) return null;
  bool incoming = amount > 0;
  double other = payment != null ? -payment.originalAmount : otherAmount ?? -amount;
  String name = title ?? (x.displayName ?? x.counterparty ?? "").trim();
  DateTime date = paymentTimeOf(x);
  (String, String) legs = await _writeTransfer(
    db,
    sourceWalletPk: incoming ? otherWalletPk : account.walletFk,
    sourceAmount: incoming ? other : amount,
    destinationWalletPk: incoming ? account.walletFk : otherWalletPk,
    destinationAmount: incoming ? amount : other,
    date: date,
    title: name,
    note: x.note ?? "",
    sourceCurrency: incoming ? null : payment,
    destinationCurrency: incoming ? payment : null,
  );
  String here = incoming ? legs.$2 : legs.$1;
  await recordCreated(db, externalTransactionPk, CashcavalEntryRef(transactionPk: here));
  return here;
}

// Records a row from a person as a settle-up (§5.6): a transfer between this account and the
// pending reimbursements account, titled with the person's name. Returns the leg in this account.
Future<String?> settleUp(FinanceDatabase db, String externalTransactionPk,
        {required String pendingWalletPk, String? title}) =>
    transferWithWallet(db, externalTransactionPk, otherWalletPk: pendingWalletPk, title: title);

// Combines the transactions of a split suggestion into one composite and links it ("Combine").
Future<CashcavalEntryRef> combineAndLink(
    FinanceDatabase db, String externalTransactionPk, List<String> transactionPks,
    {String? name}) async {
  ExternalTransaction x = await _externalOf(db, externalTransactionPk);
  CashcavalEntryRef ref = await combineIntoComposite(db, transactionPks,
      name: name ?? (x.displayName ?? x.counterparty));
  await linkExternal(db, externalTransactionPk, ref);
  return ref;
}

// Adds a credit row as money back for a purchase (refund suggestions and "Add as refund, cashback
// or reimbursement…") and records the new row as created. `targetPk` is a transaction, an item of a
// composite, or a whole composite (wholeCompositeKey). Money back for a transfer goes in `category`
// (addAsRefund). Returns the new row's key.
Future<String?> addRefundAndLink(FinanceDatabase db, String externalTransactionPk, String targetPk,
    {TransactionLinkType type = TransactionLinkType.refund, (String, String?)? category}) async {
  ExternalTransaction x = await _externalOf(db, externalTransactionPk);
  ExternalAccount? account = await db.externalAccountsDao.getAccount(x.externalAccountFk);
  TransactionCurrency? payment = account == null ? null : await paymentOf(db, x, account);
  double? amount = account == null ? null : await worthOf(db, x, account);
  if (account == null || amount == null) return null;
  String? pk = await addAsRefund(db, targetPk,
      amount: amount.abs(),
      payment: payment,
      date: x.eventDate,
      walletPk: account.walletFk,
      type: type,
      income: amount > 0 ? true : null,
      category: category);
  if (pk == null) return null;
  await recordCreated(db, externalTransactionPk, CashcavalEntryRef(transactionPk: pk));
  return pk;
}

// Returns when a payment took place: the event date, at 12:00 when its time isn't known.
DateTime paymentTimeOf(ExternalTransaction x) => x.eventTimeKnown
    ? x.eventDate
    : DateTime(x.eventDate.year, x.eventDate.month, x.eventDate.day, 12);

// Returns the sum of external transactions in the account's currency, or null when one of them has no amount
// in it.
double? totalOfRows(List<ExternalTransaction> rows) => rows.any((x) => x.amount == null)
    ? null
    : roundToNine(rows.fold<double>(0, (sum, x) => sum + x.amount!));

// Returns how far the amounts of two external transactions of one account are apart: those in its currency,
// else the original ones when both are in the same. Null when nothing compares.
double? amountGap(ExternalTransaction a, ExternalTransaction b) {
  if (a.amount != null && b.amount != null) return (a.amount! - b.amount!).abs();
  if (a.originalAmount == null || b.originalAmount == null || a.originalCurrency == null) return null;
  return a.originalCurrency == b.originalCurrency
      ? (a.originalAmount! - b.originalAmount!).abs()
      : null;
}

// Returns whether external transactions together brought money in, or null when that isn't known. Without
// their sum, it is known when each of them went the same way, by its original amount if need be.
bool? cameIn(List<ExternalTransaction> rows) {
  double? total = totalOfRows(rows);
  Set<double> signs = total != null
      ? {total.sign}
      : {for (ExternalTransaction x in rows) (x.amount ?? x.originalAmount ?? 0).sign};
  return signs.length != 1 || signs.single == 0 ? null : signs.single > 0;
}

// Why external transactions can't pay a transaction: it is in another Cashcaval account, or its money goes
// the other way.
enum PaymentMisfit { account, direction }

Future<PaymentMisfit?> _misfitOf(
    FinanceDatabase db, List<ExternalTransaction> rows, Transaction t) async {
  ExternalAccount? account =
      await db.externalAccountsDao.getAccount(rows.first.externalAccountFk);
  if (account?.walletFk != t.walletFk) return PaymentMisfit.account;
  bool? incoming = cameIn(rows);
  return incoming == null || incoming == t.income ? null : PaymentMisfit.direction;
}

// Links external transactions of one account to an entry, one as a link and several as a group. A pending
// entry (links.dart) is marked paid first: with their sum, at the time of the last one. `markPaid` is the
// app's mark-as-paid, which also schedules the next occurrence and pays the other leg of a transfer. It
// gets no amount when an external transaction has none in the account's currency, and for the other side of a transfer
// item, so the scheduled amounts stay. It gets none for a payment in another currency either, which takes both amounts of
// the bank once it is paid.
//
// Returns why the external transactions can't pay the entry, and then changes nothing. The entry may have
// changed since the user picked it. `asPayment` also checks an entry that isn't pending anymore.
// An external transaction that is linked to another entry turns that one down first.
Future<PaymentMisfit?> linkRowsToEntry(
  FinanceDatabase db,
  List<String> externalTransactionPks,
  CashcavalEntryRef ref, {
  required Future<void> Function(Transaction due, double? paidAmount, DateTime paidDate) markPaid,
  bool asPayment = false,
}) async {
  Transaction? t = ref.compositePk != null
      ? await storedTransaction(db, wholeCompositeKey(ref.compositePk!))
      : await db.tryGetTransactionFromPk(ref.transactionPk!);
  bool pending = t != null && isPendingEntry(t);
  List<ExternalTransaction> rows = [
    for (String pk in externalTransactionPks) await _externalOf(db, pk),
  ];
  if (t != null && (pending || asPayment)) {
    PaymentMisfit? misfit = await _misfitOf(db, rows, t);
    if (misfit != null) return misfit;
  }
  for (String pk in externalTransactionPks) {
    EffectiveLink? link = await linkOf(db, pk);
    if (link != null && link.key != entryKey(ref)) await rejectCandidate(db, pk, link.ref);
  }
  if (pending) {
    // The other side of a transfer item is paid with the whole composite, whose total its bank rows don't have.
    bool ofItem = ref.compositePk == null && await itemOfLeg(db, t.transactionPk) != null;
    bool foreign = await foreignPaymentOf(db, ref) != null;
    // A side of a transfer that was paid before keeps its amount.
    bool otherSidePaid = ref.compositePk == null &&
        t.categoryFk == "0" &&
        (await db.getCloselyRelatedBalanceCorrectionTransaction(t))?.paid == true;
    await markPaid(
      t,
      foreign || ofItem ? null : totalOfRows(rows),
      rows.map(paymentTimeOf).reduce((a, b) => b.isAfter(a) ? b : a),
    );
    if (foreign && !ofItem) await _payDueAsBank(db, ref, rows, withOtherSide: !otherSidePaid);
  }
  if (externalTransactionPks.length == 1) {
    await linkExternal(db, externalTransactionPks.single, ref);
  } else {
    await linkGroup(db, externalTransactionPks, ref);
  }
  return null;
}

// Puts back the decision an action replaced, for its Undo snackbar. Without one, the external
// transaction returns to the queue with a `rejected` decision that names nothing, which the engine
// treats like no decision. The entry's statement rate follows the restored link.
Future<void> restoreDecision(FinanceDatabase db, String externalTransactionPk,
    ExternalMatchDecision? previous) async {
  ExternalTransaction x = await _externalOf(db, externalTransactionPk);
  EffectiveLink? before = await linkOf(db, externalTransactionPk);
  if (previous != null) {
    // As a companion, because an update with the row itself leaves out the columns that are null in it.
    await db.into(db.externalMatchDecisions).insertOnConflictUpdate(
          previous
              .copyWith(
                  pairedExternalFk: Value(previous.pairedExternalFk ?? noCounterpart),
                  dateTimeModified: Value(DateTime.now()))
              .toCompanion(false),
        );
  } else {
    await db.into(db.externalMatchDecisions).insertOnConflictUpdate(ExternalMatchDecisionsCompanion(
          externalTransactionFk: Value(externalTransactionPk),
          externalAccountFk: Value(x.externalAccountFk),
          kind: const Value(ExternalDecisionKind.rejected),
          entryRef: const Value(null),
          pairedExternalFk: const Value(noCounterpart),
          rejectedEntryRefs: const Value(null),
          acceptedDifference: const Value(false),
          dismissedConflicts: const Value(0),
          note: const Value(null),
          dateTimeModified: Value(DateTime.now()),
        ));
  }
  await _rerun(db, x.externalAccountFk);
  EffectiveLink? after = await linkOf(db, externalTransactionPk);
  if (before != null && before.key != after?.key) await clearStatementRateOf(db, before.ref);
  if (after != null) await syncStatementRate(db, externalTransactionPk);
}

// Moves the chosen source rows into a new external transaction ("Split sources"), then runs the
// engine. Returns the new key, or null when nothing moved.
Future<String?> splitExternalSources(
    FinanceDatabase db, String externalTransactionPk, Set<String> rowPks) async {
  ExternalTransaction x = await _externalOf(db, externalTransactionPk);
  String? created = await ExternalImporter(db).splitByHand(externalTransactionPk, rowPks);
  if (created != null) await _rerun(db, x.externalAccountFk);
  return created;
}

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeSelection.dart';
import 'package:budget/struct/compositeTransactions.dart'
    show CashcavalEntryRef, ResolvedEntry, deleteComposite, resolveEntries;
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/decisions.dart' show RemovedTransaction, markDeleted, restoreDecision;
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/linkState.dart' show typedOnly;
import 'package:budget/struct/external/matchRunner.dart' show runMatchingForAccount;
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/statementRates.dart';
import 'package:budget/struct/purchaseParts.dart' show deleteRow;
import 'package:budget/struct/transactionLinks.dart' show isLinked;
import 'package:drift/drift.dart';

// Deleting external transactions (docs/features/external-accounts.md §5.11 and §7.9.6): what a deletion
// would do, for the sheet that asks first, the deletion itself, and its Undo. A deleted external transaction stays
// stored (deletedRows.dart), so that it doesn't come back when a source reports it again. One that only the user
// inserted goes for good.

// A Cashcaval entry that the deleted rows are linked to.
class DeletedLink {
  const DeletedLink({
    required this.ref,
    required this.entry,
    required this.others,
    this.addedFromRow = false,
    this.partial,
  });
  final CashcavalEntryRef ref;
  final ResolvedEntry entry;
  // How many external transactions that stay are linked to it as well.
  final int others;
  // Whether Cashcaval added the entry from one of the deleted rows. The user entered it otherwise.
  final bool addedFromRow;
  // What deleting the entry too does to its composite, when it is only the row of another account there.
  final PartialDelete? partial;
}

// What a deletion does to a balance line: how far the line is off afterwards, 0 when it matches.
class DeletedLineEffect {
  const DeletedLineEffect({required this.account, required this.row, required this.gapAfter});
  final ExternalAccount account;
  final BalanceRowInput row;
  final double gapAfter;
  bool get matches => gapAfter == 0;
}

class ExternalDeletePlan {
  const ExternalDeletePlan({
    required this.pks,
    this.links = const [],
    this.effects = const [],
  });

  final List<String> pks;
  final List<DeletedLink> links;
  // The first balance line of each account that the deletion changes.
  final List<DeletedLineEffect> effects;
}

// Works out what deleting external transactions would do.
Future<ExternalDeletePlan> planExternalDelete(FinanceDatabase db, List<String> pks) async {
  Set<String> going = pks.toSet();
  Map<String, List<ExternalTransaction>> byAccount = {};
  for (String pk in going) {
    ExternalTransaction? x = await db.externalAccountsDao.getTransaction(pk);
    if (x != null) byAccount.putIfAbsent(x.externalAccountFk, () => []).add(x);
  }
  Map<String, (CashcavalEntryRef, int)> linked = {};
  Set<String> addedFromRow = {};
  List<DeletedLineEffect> effects = [];
  for (MapEntry<String, List<ExternalTransaction>> entry in byAccount.entries) {
    ExternalAccount? account = await db.externalAccountsDao.getAccount(entry.key);
    if (account == null) continue;
    BalanceCheckData data = await loadBalanceCheck(db, account);
    for (ExternalTransaction x in entry.value) {
      EffectiveLink? link = data.linkState.links[x.externalTransactionPk];
      if (link == null) continue;
      int others = (data.linkState.externalsByEntry[link.key] ?? const [])
          .where((pk) => !going.contains(pk))
          .length;
      linked[link.key] = (link.ref, others);
      if (data.linkState.decisions[x.externalTransactionPk]?.kind == ExternalDecisionKind.created) {
        addedFromRow.add(link.key);
      }
    }
    DeletedLineEffect? effect = _effectOn(data, going);
    if (effect != null) effects.add(effect);
  }
  Map<CashcavalEntryRef, ResolvedEntry> resolved =
      await resolveEntries(db, {for ((CashcavalEntryRef, int) l in linked.values) l.$1});
  Map<CashcavalEntryRef, PartialDelete> partial = {};
  for ((CashcavalEntryRef, int) l in linked.values) {
    Transaction? row = l.$1.transactionPk == null ? null : await db.tryGetTransactionFromPk(l.$1.transactionPk!);
    if (row == null) continue;
    CompositeSelection selection = await readSelection(db, [row]);
    if (selection.touchesComposites) partial[l.$1] = (await partialDeletesOf(db, selection)).single;
  }
  return ExternalDeletePlan(
    pks: going.toList(),
    links: [
      for (MapEntry<String, (CashcavalEntryRef, int)> l in linked.entries)
        if (resolved[l.value.$1] != null)
          DeletedLink(
            ref: l.value.$1,
            entry: resolved[l.value.$1]!,
            others: l.value.$2,
            addedFromRow: addedFromRow.contains(l.key),
            partial: partial[l.value.$1],
          ),
    ],
    effects: effects,
  );
}

// Returns the first balance line that changes when the rows go, or null when none does.
DeletedLineEffect? _effectOn(BalanceCheckData data, Set<String> going) {
  BalanceLines after = BalanceReconciler(
    data.input.copyWith(externals: [
      for (ExternalRowInput x in data.input.externals)
        if (!going.contains(x.key)) x,
    ]),
    now: data.now,
  ).lines;
  Map<String, BalanceLine> byKey = {for (BalanceLine line in after.lines) line.row.key: line};
  bool compared(BalanceLine line) =>
      line.status == BalanceLineStatus.matches || line.status == BalanceLineStatus.differs;
  for (BalanceLine line in data.reconciler.lines.lines) {
    // A balance that repeats the one before has no line of its own once nothing is left between the two. The next line
    // then checks the same rows.
    BalanceLine? then = byKey[line.row.key] ??
        after.lines.where((l) => !l.row.time.isBefore(line.row.time)).firstOrNull;
    if (then == null || !compared(line) || !compared(then)) continue;
    double gap(BalanceLine l) => l.status == BalanceLineStatus.matches ? 0 : l.gap;
    if (data.reconciler.agrees(gap(line), gap(then))) continue;
    return DeletedLineEffect(account: data.account, row: line.row, gapAfter: gap(then));
  }
  return null;
}

// What a deletion changed, for its Undo.
class DeletedExternals {
  const DeletedExternals._(this._decisions, this._typed, this._typedRows, this._entries, {required this.canUndo});
  // The decision that each external transaction had. Null for none.
  final Map<String, ExternalMatchDecision?> _decisions;
  // The external transactions that went for good, with their rows.
  final List<ExternalTransaction> _typed;
  final List<ExternalSourceRow> _typedRows;
  // The Cashcaval transactions that went too.
  final List<RemovedTransaction> _entries;
  // Whether everything can come back. A receipt, a transfer, a loan and a transaction with a refund or a fee can't.
  final bool canUndo;
}

// Deletes external transactions, and with `entries` the Cashcaval entries they are linked to. An entry that stays loses
// its link and the bank's rate, and can match another row at once.
Future<DeletedExternals> deleteExternals(
  FinanceDatabase db,
  ExternalDeletePlan plan, {
  bool entries = false,
}) async {
  Map<String, ExternalMatchDecision?> decisions = {};
  List<ExternalTransaction> typed = [];
  Set<String> accounts = {};
  for (String pk in plan.pks) {
    ExternalTransaction? x = await db.externalAccountsDao.getTransaction(pk);
    if (x == null) continue;
    accounts.add(x.externalAccountFk);
    decisions[pk] = await db.externalAccountsDao.decisionOf(pk);
    if (typedOnly(x)) typed.add(x);
  }
  Set<String> typedPks = {for (ExternalTransaction x in typed) x.externalTransactionPk};
  List<RemovedTransaction> removed = [];
  bool canUndo = true;
  if (entries) {
    for (DeletedLink link in plan.links) {
      Transaction? t = link.ref.transactionPk == null ? null : await db.tryGetTransactionFromPk(link.ref.transactionPk!);
      if (t == null || !await _comesBack(db, t)) {
        canUndo = false;
      } else {
        removed.add(await RemovedTransaction.of(db, t));
      }
    }
  }
  DeletedExternals deleted = DeletedExternals._(
    decisions,
    typed,
    await (db.select(db.externalSourceRows)..where((r) => r.externalTransactionFk.isIn(typedPks))).get(),
    removed,
    canUndo: canUndo,
  );
  await db.transaction(() async {
    for (DeletedLink link in plan.links) {
      if (link.others == 0) await clearStatementRateOf(db, link.ref);
    }
    await db.externalAccountsDao.deleteTransactions(typedPks);
    await markDeleted(db, [for (String pk in decisions.keys) if (!typedPks.contains(pk)) pk]);
  });
  if (entries) {
    for (DeletedLink link in plan.links) {
      if (link.ref.compositePk != null) {
        await deleteComposite(db, link.ref.compositePk!);
      } else {
        await deleteRow(db, link.ref.transactionPk!);
      }
    }
  }
  for (String account in accounts) {
    await runMatchingForAccount(db, account);
  }
  return deleted;
}

// Whether a Cashcaval transaction can be put back as it was: nothing else changes with its deletion.
Future<bool> _comesBack(FinanceDatabase db, Transaction t) async =>
    t.compositeFk == null &&
    t.pairedTransactionFk == null &&
    t.objectiveLoanFk == null &&
    !isLinked(t) &&
    await (db.select(db.transactions)
              ..where((o) =>
                  o.linkedTransactionFk.equals(t.transactionPk) | o.pairedTransactionFk.equals(t.transactionPk))
              ..limit(1))
            .getSingleOrNull() ==
        null;

// Puts back what a deletion took away.
Future<void> undoDeleteExternals(FinanceDatabase db, DeletedExternals deleted) async {
  for (RemovedTransaction t in deleted._entries) {
    await t.restore(db);
  }
  DateTime now = DateTime.now();
  await db.transaction(() async {
    for (ExternalTransaction x in deleted._typed) {
      await db.into(db.externalTransactions).insertOnConflictUpdate(x.copyWith(dateTimeModified: Value(now)));
    }
    for (ExternalSourceRow r in deleted._typedRows) {
      await db.into(db.externalSourceRows).insertOnConflictUpdate(r.copyWith(dateTimeModified: Value(now)));
    }
    await (db.delete(db.deleteLogs)
          ..where((l) =>
              (l.type.equalsValue(DeleteLogType.ExternalTransaction) &
                  l.entryPk.isIn([for (ExternalTransaction x in deleted._typed) x.externalTransactionPk])) |
              (l.type.equalsValue(DeleteLogType.ExternalSourceRow) &
                  l.entryPk.isIn([for (ExternalSourceRow r in deleted._typedRows) r.externalSourceRowPk]))))
        .go();
  });
  for (MapEntry<String, ExternalMatchDecision?> d in deleted._decisions.entries) {
    if (await db.externalAccountsDao.getTransaction(d.key) != null) await restoreDecision(db, d.key, d.value);
  }
}

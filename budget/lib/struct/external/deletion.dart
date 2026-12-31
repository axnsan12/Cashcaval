import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeSelection.dart';
import 'package:budget/struct/compositeTransactions.dart'
    show CashcavalEntryRef, ResolvedEntry, deleteComposite, resolveEntries;
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/enableBanking/ebFetch.dart'
    show bankRereadDays, newestBookedRow;
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/matchRunner.dart' show runMatchingForAccount;
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/statementRates.dart';
import 'package:budget/struct/purchaseParts.dart' show deleteRow;

// Deleting external transactions (docs/features/external-accounts.md §5.11 and §7.9.6): what a deletion
// would do, for the sheet that asks first, and the deletion itself. A deleted external transaction leaves
// nothing behind, so a source that reports it again adds it as a new one.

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
    this.returning = 0,
  });

  final List<String> pks;
  final List<DeletedLink> links;
  // The first balance line of each account that the deletion changes.
  final List<DeletedLineEffect> effects;
  // How many of the rows the bank connection reports again at its next update.
  final int returning;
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
  int returning = 0;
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
    returning += await _returningRows(db, account, entry.value);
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
    returning: returning,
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
    BalanceLine? then = byKey[line.row.key];
    if (then == null || !compared(line) || !compared(then)) continue;
    double gap(BalanceLine l) => l.status == BalanceLineStatus.matches ? 0 : l.gap;
    if (data.reconciler.agrees(gap(line), gap(then))) continue;
    return DeletedLineEffect(account: data.account, row: line.row, gapAfter: gap(then));
  }
  return null;
}

// Counts the rows that the bank connection still lists: those that it reported, dated within the days that
// the next update reads again.
Future<int> _returningRows(
  FinanceDatabase db,
  ExternalAccount account,
  List<ExternalTransaction> rows,
) async {
  Set<String> returning = {};
  for (ExternalSource source
      in await db.externalAccountsDao.getSources(account.externalAccountPk)) {
    if (source.kind != ExternalSourceKind.psd2) continue;
    DateTime? newest = await newestBookedRow(db, source.externalSourcePk);
    if (newest == null) continue;
    DateTime from = addDays(newest, -bankRereadDays);
    for (ExternalTransaction x in rows) {
      if (x.sourceKinds & (1 << ExternalSourceKind.psd2.index) == 0) continue;
      if (!(x.bookingDate ?? x.eventDate).isBefore(from)) returning.add(x.externalTransactionPk);
    }
  }
  return returning.length;
}

// Deletes external transactions for good, and with `entries` the Cashcaval entries they are linked to. An
// entry that stays loses its link and the bank's rate, and can match another row at once.
Future<void> deleteExternals(
  FinanceDatabase db,
  ExternalDeletePlan plan, {
  bool entries = false,
}) async {
  Set<String> accounts = {};
  for (String pk in plan.pks) {
    ExternalTransaction? x = await db.externalAccountsDao.getTransaction(pk);
    if (x != null) accounts.add(x.externalAccountFk);
  }
  await db.transaction(() async {
    for (DeletedLink link in plan.links) {
      if (link.others == 0) await clearStatementRateOf(db, link.ref);
    }
    await db.externalAccountsDao.deleteTransactions(plan.pks);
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
}

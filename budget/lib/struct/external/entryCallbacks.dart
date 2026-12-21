import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CompositeHooks, CashcavalEntryRef;
import 'package:budget/struct/external/links.dart';
import 'package:drift/drift.dart';

// Keeps external transactions linked when the user splits a transaction into a composite or merges
// a composite back (docs/features/external-accounts.md §9, item 2). Decisions and matches that
// name the old entry move to the new one, rejected entries included. The moves are part of the
// user's split or merge, so they run in its database transaction and write decision rows with a
// new modification time.

// Rewrites every decision and match that names `from` to name `to`. Returns how many rows changed.
Future<int> moveEntryReferences(FinanceDatabase db, String from, String to) async {
  CashcavalEntryRef target = entryRefOfKey(to);
  DateTime now = DateTime.now();
  int changed = 0;
  for (ExternalMatchDecision d in await db.select(db.externalMatchDecisions).get()) {
    bool names = d.entryRef != null && entryKey(d.entryRef!) == from;
    bool rejects = d.rejectedEntryRefs?.contains(from) ?? false;
    if (!names && !rejects) continue;
    await (db.update(db.externalMatchDecisions)
          ..where((r) => r.externalTransactionFk.equals(d.externalTransactionFk)))
        .write(ExternalMatchDecisionsCompanion(
      entryRef: names ? Value(target) : const Value.absent(),
      rejectedEntryRefs: rejects
          ? Value([for (String key in d.rejectedEntryRefs!) key == from ? to : key])
          : const Value.absent(),
      dateTimeModified: Value(now),
    ));
    changed++;
  }
  for (ExternalMatch m in await db.select(db.externalMatches).get()) {
    bool names = m.entryRef != null && entryKey(m.entryRef!) == from;
    bool lists = m.entryRefs?.contains(from) ?? false;
    if (!names && !lists) continue;
    await (db.update(db.externalMatches)
          ..where((r) => r.externalTransactionFk.equals(m.externalTransactionFk)))
        .write(ExternalMatchesCompanion(
      entryRef: names ? Value(target) : const Value.absent(),
      entryRefs: lists
          ? Value([for (String key in m.entryRefs!) key == from ? to : key])
          : const Value.absent(),
      dateTimeModified: Value(now),
    ));
    changed++;
  }
  return changed;
}

bool _registered = false;

// Registers the composite hooks once. `onChange` runs after a deleted composite, so the engine can
// raise "Cashcaval transaction deleted" and look for new candidates; the scheduler's table watch covers
// splits and merges.
void registerExternalEntryCallbacks(FinanceDatabase Function() db, {void Function()? onChange}) {
  if (_registered) return;
  _registered = true;
  CompositeHooks.onSplit.add((transactionPk, compositePk) async {
    await moveEntryReferences(db(), "t:" + transactionPk, "c:" + compositePk);
  });
  CompositeHooks.onMerge.add((compositePk, transactionPk) async {
    await moveEntryReferences(db(), "c:" + compositePk, "t:" + transactionPk);
  });
  CompositeHooks.onDeleted.add((ref) async => onChange?.call());
}

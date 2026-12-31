import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef, ResolvedEntry, resolveEntries;
import 'package:budget/struct/external/cancelledPairs.dart' show noCounterpart;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/deletedRows.dart' show isDeletedExternal;
import 'package:budget/struct/external/editedValues.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/matchRunner.dart' show runMatchingForAccount;
import 'package:budget/struct/external/merge.dart';
import 'package:budget/struct/external/pickedTexts.dart';
import 'package:budget/struct/external/reviewQueue.dart' show ReviewEntry;
import 'package:budget/struct/external/settlement.dart' show namedOriginal;
import 'package:budget/struct/external/statementRates.dart';
import 'package:drift/drift.dart';

// Merging external transactions by hand (EA-71, docs/features/external-accounts.md §7.2.5): what a merge would do, for
// the sheet that asks first, the merge itself, and its Undo. The result is what the automatic merge would have made:
// one external transaction with the rows of all, and one decision.

// Why external transactions can't be one payment.
enum MergeRefusal { direction, currency }

// What one of the external transactions is linked to: a Cashcaval entry, or the row that cancels it out.
class MergeLink {
  const MergeLink({required this.externalTransactionPk, this.entry, this.counterpart});
  final String externalTransactionPk;
  final ReviewEntry? entry;
  final ExternalTransaction? counterpart;

  String get key => entry?.key ?? "x:" + counterpart!.externalTransactionPk;
}

// A source that reported several of the payments, which it takes for as many payments.
class RepeatedSource {
  const RepeatedSource(this.kind, this.rows);
  final ExternalSourceKind kind;
  final int rows;
}

class ManualMergePlan {
  const ManualMergePlan({
    required this.account,
    required this.transactions,
    required this.merged,
    required this.primaryPk,
    required this.titles,
    required this.decisions,
    this.refusal,
    this.links = const [],
    this.repeated = const [],
  });

  final ExternalAccount account;
  final List<ExternalTransaction> transactions;
  // The values that the merged transaction gets, apart from the title and the note that the user picks.
  final MergedValues merged;
  // The one whose title the automatic merge would show.
  final String primaryPk;
  // The text that the title of each one comes from. One without a name has none.
  final Map<String, String> titles;
  // The user's decisions, as they count.
  final Map<String, ExternalMatchDecision> decisions;
  final MergeRefusal? refusal;
  // The different things that they are linked to, the proposed one first. One payment keeps only one of them.
  final List<MergeLink> links;
  final List<RepeatedSource> repeated;

  // The one created first stays, then the one with the smaller key, as in the automatic merge.
  String get survivorPk => transactions.reduce((a, b) {
        int byAge = a.dateCreated.compareTo(b.dateCreated);
        return byAge < 0 || (byAge == 0 && a.externalTransactionPk.compareTo(b.externalTransactionPk) < 0) ? a : b;
      }).externalTransactionPk;
}

// Works out what merging external transactions of one account would do. Returns null when one of them is gone, or
// when they aren't at least two of one account.
Future<ManualMergePlan?> planManualMerge(FinanceDatabase db, List<String> pks) async {
  List<ExternalTransaction> transactions = [
    for (String pk in pks.toSet()) ?await db.externalAccountsDao.getTransaction(pk),
  ];
  if (transactions.length < 2 || transactions.length < pks.toSet().length) return null;
  String accountPk = transactions.first.externalAccountFk;
  ExternalAccount? account = await db.externalAccountsDao.getAccount(accountPk);
  if (account == null || transactions.any((x) => x.externalAccountFk != accountPk)) return null;

  MergeContext context = await ExternalImporter(db).contextFor(account);
  Map<String, ExternalSource> sources = {
    for (ExternalSource s in await db.externalAccountsDao.getSources(accountPk)) s.externalSourcePk: s,
  };
  Map<String, List<MergeRow>> rows = {for (ExternalTransaction x in transactions) x.externalTransactionPk: []};
  for (ExternalSourceRow r in await (db.select(db.externalSourceRows)
        ..where((r) => r.externalTransactionFk.isIn(rows.keys)))
      .get()) {
    ExternalSource? source = sources[r.externalSourceFk];
    if (source != null) rows[r.externalTransactionFk]!.add(mergeRowOf(r, source.kind));
  }
  List<MergeRow> all = [for (List<MergeRow> own in rows.values) ...own];
  if (all.isEmpty) return null;
  AccountLinkState state = await loadLinkState(db, account);
  Map<String, ExternalMatchDecision> decisions = {
    for (String pk in rows.keys) pk: ?state.decisions[pk],
  };

  // A title that the user typed, or picked in an earlier merge, stays the first choice.
  PickedTexts before =
      decisions.values.map(pickedTextsOf).where((texts) => texts.counterparty != null).firstOrNull ?? PickedTexts.none;
  MergedValues merged =
      mergeValues(all, names: context.names, decimals: context.decimals, picked: before);
  ExternalTransaction primary =
      transactions.where((x) => _editsIn(decisions[x.externalTransactionPk]).name != null).firstOrNull ??
          transactions.where((x) => x.displayName != null && x.displayName == merged.displayName).firstOrNull ??
          transactions.first;

  Map<String, int> rowsOfSource = {};
  for (MergeRow row in all) {
    rowsOfSource.update(row.sourcePk, (n) => n + 1, ifAbsent: () => 1);
  }
  return ManualMergePlan(
    account: account,
    transactions: transactions,
    merged: merged.withEdits(_editedFigures(transactions, decisions)),
    primaryPk: primary.externalTransactionPk,
    titles: {
      for (ExternalTransaction x in transactions)
        x.externalTransactionPk:
            ?_titleOf(x, rows[x.externalTransactionPk]!, decisions[x.externalTransactionPk], context),
    },
    decisions: decisions,
    refusal: _refusalOf(transactions, account),
    links: await _linksOf(db, [primary, ...transactions.where((x) => x != primary)], state),
    repeated: [
      for (MapEntry<String, int> s in rowsOfSource.entries)
        // One that has several rows from an earlier merge is no news.
        if (rows.values.where((own) => own.any((r) => r.sourcePk == s.key)).length > 1)
          RepeatedSource(sources[s.key]!.kind, s.value),
    ],
  );
}

EditedValues _editsIn(ExternalMatchDecision? decision) => editedValuesOf(decision?.rejectedEntryRefs);

// Returns the amounts and the day that the user gave the transactions. When several have one, the first one's counts.
EditedValues _editedFigures(List<ExternalTransaction> transactions, Map<String, ExternalMatchDecision> decisions) {
  EditedValues all = transactions.fold(
      EditedValues.none, (edits, x) => edits.orElse(_editsIn(decisions[x.externalTransactionPk])));
  return EditedValues(
    amount: all.amount,
    originalAmount: all.originalAmount,
    date: all.date,
    timeKnown: all.timeKnown,
  );
}

MergeRefusal? _refusalOf(List<ExternalTransaction> transactions, ExternalAccount account) {
  Set<bool> out = {for (ExternalTransaction x in transactions) (x.amount ?? x.originalAmount ?? 0) < 0};
  if (out.length > 1) return MergeRefusal.direction;
  // Without an amount in the account's currency on both sides, two original currencies don't compare.
  Set<String> currencies = {
    for (ExternalTransaction x in transactions) ?namedOriginal(x, account.currency.toLowerCase())?.currency,
  };
  return currencies.length > 1 ? MergeRefusal.currency : null;
}

// Returns the text that the title of `x` comes from: the one that the user picked, the one that a rename rule
// matched, or its counterparty.
String? _titleOf(
  ExternalTransaction x,
  List<MergeRow> rows,
  ExternalMatchDecision? decision,
  MergeContext context,
) {
  String? text = pickedTextsOf(decision).counterparty ??
      (x.renameRuleFk == null
          ? null
          : rows.where((r) => context.names(r).ruleFk == x.renameRuleFk).firstOrNull?.counterparty) ??
      x.counterparty;
  return (text ?? "").trim().isEmpty ? null : text;
}

// Returns the different things that the transactions are linked to: the user's own links before the automatic ones, and
// apart from that in the order of `transactions`. When two are linked to the same one, the user's own link stands for
// both.
Future<List<MergeLink>> _linksOf(
  FinanceDatabase db,
  List<ExternalTransaction> transactions,
  AccountLinkState state,
) async {
  Map<CashcavalEntryRef, ResolvedEntry> resolved = await resolveEntries(db, {
    for (ExternalTransaction x in transactions) ?state.links[x.externalTransactionPk]?.ref,
  });
  Map<String, MergeLink> links = {};
  bool byUser(String pk) => state.links[pk]?.origin != LinkOrigin.automatic;
  for (ExternalTransaction x in transactions) {
    String pk = x.externalTransactionPk;
    CashcavalEntryRef? ref = state.links[pk]?.ref;
    ExternalTransaction? other = state.transactions[state.pairs[pk]];
    MergeLink? link = resolved[ref] != null
        ? MergeLink(externalTransactionPk: pk, entry: ReviewEntry(ref: ref!, resolved: resolved[ref]!))
        : other != null
        ? MergeLink(externalTransactionPk: pk, counterpart: other)
        : null;
    if (link == null) continue;
    MergeLink? known = links[link.key];
    if (known == null || (!byUser(known.externalTransactionPk) && byUser(pk))) links[link.key] = link;
  }
  return [
    ...links.values.where((l) => byUser(l.externalTransactionPk)),
    ...links.values.where((l) => !byUser(l.externalTransactionPk)),
  ];
}

// What a merge by hand changed, for its Undo.
class ManualMerge {
  const ManualMerge._(this.survivorPk, this._transactions, this._rows, this._decisions);
  final String survivorPk;
  final List<ExternalTransaction> _transactions;
  // The external transaction of each source row.
  final Map<String, String> _rows;
  // The stored decisions, also of the row that cancels one of them out.
  final Map<String, ExternalMatchDecision?> _decisions;
}

// Merges external transactions of one account into one. The title and the note of `primaryPk` stay, and what
// `linkPk` is linked to, or the first link when it is null. Returns null, and changes nothing, when they can't be
// one payment or one of them is gone.
Future<ManualMerge?> mergeExternals(
  FinanceDatabase db,
  List<String> pks, {
  required String primaryPk,
  String? linkPk,
}) async {
  ManualMergePlan? plan = await planManualMerge(db, pks);
  if (plan == null || plan.refusal != null) return null;
  ExternalAccountsDao dao = db.externalAccountsDao;
  String survivorPk = plan.survivorPk;
  Set<String> merging = {for (ExternalTransaction x in plan.transactions) x.externalTransactionPk};
  MergeLink? link = plan.links.where((l) => l.externalTransactionPk == linkPk).firstOrNull ?? plan.links.firstOrNull;
  AccountLinkState state = await loadLinkState(db, plan.account);
  ManualMerge merge = ManualMerge._(
    survivorPk,
    plan.transactions,
    {
      for (ExternalSourceRow r in await (db.select(db.externalSourceRows)
            ..where((r) => r.externalTransactionFk.isIn(merging)))
          .get())
        r.externalSourceRowPk: r.externalTransactionFk!,
    },
    {
      for (String pk in {
        survivorPk,
        ...merging,
        for (MergeLink l in plan.links) ?l.counterpart?.externalTransactionPk,
      })
        pk: await dao.decisionOf(pk),
    },
  );

  // An entry that no other bank row has loses the bank's rate with its link.
  for (MergeLink other in plan.links) {
    if (other == link || other.entry == null) continue;
    bool shared = (state.externalsByEntry[other.key] ?? const []).any((pk) => !merging.contains(pk));
    if (!shared) await clearStatementRateOf(db, other.entry!.ref);
  }
  await db.transaction(() async {
    ExternalImporter importer = ExternalImporter(db);
    for (String pk in merging) {
      if (pk != survivorPk) await importer.mergeByHand(survivorPk, pk);
    }
    await db.into(db.externalMatchDecisions).insertOnConflictUpdate(
          _decisionOf(plan, survivorPk, link, primaryPk),
        );
    if (link?.counterpart != null) {
      await (db.update(db.externalMatchDecisions)
            ..where((d) => d.externalTransactionFk.equals(link!.counterpart!.externalTransactionPk)))
          .write(ExternalMatchDecisionsCompanion(
        pairedExternalFk: Value(survivorPk),
        dateTimeModified: Value(DateTime.now()),
      ));
    }
    await importer.recompute(survivorPk, await importer.contextFor(plan.account));
  });
  await syncStatementRate(db, survivorPk);
  await runMatchingForAccount(db, plan.account.externalAccountPk);
  return merge;
}

// Returns the one decision of the merged transaction. A link wins over "ignored", and that one over the entries that
// the user turned down, which stay turned down. An automatic link becomes the user's, because the matching may not
// make it again under another title.
ExternalMatchDecisionsCompanion _decisionOf(
  ManualMergePlan plan,
  String survivorPk,
  MergeLink? link,
  String primaryPk,
) {
  Iterable<ExternalMatchDecision> all = plan.decisions.values;
  Iterable<ExternalMatchDecision> ignored = all.where((d) => d.kind == ExternalDecisionKind.ignored);
  ExternalMatchDecision? base = link != null
      ? plan.decisions[link.externalTransactionPk]
      // A deleted row counts nowhere, which says nothing about the other ones.
      : ignored.where((d) => !isDeletedExternal(d)).firstOrNull ??
          (ignored.length == plan.transactions.length ? ignored.first : null);
  bool byUser = link?.entry != null && base?.entryRef == link!.entry!.ref;
  ExternalDecisionKind kind = link?.entry != null
      ? (byUser ? base!.kind : ExternalDecisionKind.confirmed)
      : link != null || base != null
      ? ExternalDecisionKind.ignored
      : ExternalDecisionKind.rejected;
  ExternalTransaction primary = plan.transactions.firstWhere((x) => x.externalTransactionPk == primaryPk);
  String note = (primary.note ?? "").trim();
  // A name that the user typed stays with the title that they pick here. A note that they typed stays too, unless the
  // picked transaction has another one.
  EditedValues typed = _editsIn(plan.decisions[primaryPk]);
  String? typedNote = [
    typed.note,
    if (note.isEmpty)
      for (ExternalTransaction x in plan.transactions) _editsIn(plan.decisions[x.externalTransactionPk]).note,
  ].where((text) => (text ?? "").isNotEmpty).firstOrNull;
  Set<String> rejected = {for (ExternalMatchDecision d in all) ...?d.rejectedEntryRefs}..remove(link?.key);
  int dismissed = all.fold(0, (bits, d) => bits | d.dismissedConflicts);
  // The sheet said that the amounts differ, so the queue doesn't ask about it again.
  if (plan.merged.sourcesDisagree) dismissed |= 1 << ExternalConflict.sourcesDisagree.bit;
  return ExternalMatchDecisionsCompanion(
    externalTransactionFk: Value(survivorPk),
    externalAccountFk: Value(plan.account.externalAccountPk),
    kind: Value(kind),
    entryRef: Value(link?.entry?.ref),
    pairedExternalFk: Value(link?.counterpart?.externalTransactionPk ?? noCounterpart),
    rejectedEntryRefs: Value(withEditedValues(
      withPickedTexts(
        rejected,
        PickedTexts(
          counterparty: plan.titles[primaryPk],
          note: note.isEmpty || typedNote != null ? null : primary.note,
        ),
      ),
      EditedValues(name: typed.name, note: typedNote).orElse(_editedFigures(plan.transactions, plan.decisions)),
    )),
    acceptedDifference: Value(byUser && base!.acceptedDifference),
    dismissedConflicts: Value(dismissed),
    note: Value(base?.note),
    dateTimeModified: Value(DateTime.now()),
  );
}

// Puts back what a merge by hand changed. A row that an import took away since stays gone.
Future<void> undoManualMerge(FinanceDatabase db, ManualMerge merge) async {
  DateTime now = DateTime.now();
  await db.transaction(() async {
    for (ExternalTransaction x in merge._transactions) {
      await db.into(db.externalTransactions).insertOnConflictUpdate(x.copyWith(dateTimeModified: Value(now)));
      await (db.delete(db.deleteLogs)
            ..where((l) =>
                l.type.equalsValue(DeleteLogType.ExternalTransaction) &
                l.entryPk.equals(x.externalTransactionPk)))
          .go();
    }
    for (MapEntry<String, String> row in merge._rows.entries) {
      if (row.value == merge.survivorPk) continue;
      await (db.update(db.externalSourceRows)
            ..where((r) =>
                r.externalSourceRowPk.equals(row.key) & r.externalTransactionFk.equals(merge.survivorPk)))
          .write(ExternalSourceRowsCompanion(
        externalTransactionFk: Value(row.value),
        dateTimeModified: Value(now),
      ));
    }
    await db.externalAccountsDao
        .deleteEmptyTransactions([for (ExternalTransaction x in merge._transactions) x.externalTransactionPk]);
  });
  for (MapEntry<String, ExternalMatchDecision?> d in merge._decisions.entries) {
    // Only the merged transaction has got a decision that it didn't have.
    if (d.value == null && d.key != merge.survivorPk) continue;
    if (await db.externalAccountsDao.getTransaction(d.key) == null) continue;
    await restoreDecision(db, d.key, d.value);
  }
  // A row that a source changed since counts with its new values.
  ExternalImporter importer = ExternalImporter(db);
  ExternalAccount? account = await db.externalAccountsDao.getAccount(merge._transactions.first.externalAccountFk);
  if (account == null) return;
  MergeContext context = await importer.contextFor(account);
  for (ExternalTransaction x in merge._transactions) {
    await importer.recompute(x.externalTransactionPk, context);
  }
}

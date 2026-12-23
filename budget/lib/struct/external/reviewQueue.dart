import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart'
    show CashcavalEntryRef, ResolvedEntry, resolveEntry;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/matching.dart' show MatchReason, autoLinkSimilarity;
import 'package:budget/struct/external/postingDelay.dart';
import 'package:budget/struct/external/statementRates.dart';
import 'package:budget/struct/renameRules.dart' show looksLikePerson;
import 'package:drift/drift.dart';

// The review queue of one external account (docs/features/external-accounts.md §5.6): Suggested,
// Unmatched, Conflicts and Matched, computed on read from the matches, the decisions and the
// account's rows. Conflicts (§7.4.6) are never stored; the user's dismissals are.

enum ReviewSegment { suggested, unmatched, conflicts, matched }

// How long Matched lists automatic links.
const Duration matchedWindow = Duration(days: 14);

// A Cashcaval entry as the cards show it.
class ReviewEntry {
  const ReviewEntry({required this.ref, required this.resolved});
  final CashcavalEntryRef ref;
  final ResolvedEntry resolved;
  String get key => entryKey(ref);
  bool get isComposite => ref.compositePk != null;
}

// One external transaction in the queue.
class ReviewRow {
  ReviewRow({
    required this.x,
    this.match,
    this.decision,
    this.link,
    this.posting = PostingStatus.none,
    this.fromPerson = false,
  });
  final ExternalTransaction x;
  final ExternalMatch? match;
  final ExternalMatchDecision? decision;
  final EffectiveLink? link;
  final PostingStatus posting;
  // The counterparty looks like a person, so Settle-up comes first (§5.6).
  final bool fromPerson;

  String get pk => x.externalTransactionPk;
  double get amount => x.amount ?? 0;
}

// A card of Suggested: one external transaction and its proposal, or the rows of one group.
class SuggestionCard {
  SuggestionCard({
    required this.kind,
    required this.rows,
    this.entry,
    this.entries = const [],
    this.otherExternal,
    this.implausibleRate = false,
  });
  final ExternalMatchKind kind;
  // One row, or the rows of a group suggestion.
  final List<ReviewRow> rows;
  // The proposed entry: one to one, group, other account, mark paid, refund.
  final ReviewEntry? entry;
  // The parts of a split suggestion.
  final List<ReviewEntry> entries;
  // The other account's row of a transfer suggestion.
  final ExternalTransaction? otherExternal;
  // The bank's rate is more than 10 % from the day's, so Cashcaval won't store it.
  final bool implausibleRate;

  ReviewRow get row => rows.first;
}

// A conflict of one external transaction.
class ConflictCard {
  ConflictCard({required this.kind, required this.row, this.entry, this.groupRows = const [], this.duplicates = const []});
  final ExternalConflict kind;
  final ReviewRow row;
  // The linked entry, when it still exists.
  final ReviewEntry? entry;
  // Group doesn't add up: the external transactions linked to the entry.
  final List<ReviewRow> groupRows;
  // Possible duplicate in Cashcaval: the entry that is this row's, then those left over.
  final List<ReviewEntry> duplicates;
}

class ReviewQueue {
  ReviewQueue({
    required this.state,
    required this.suggested,
    required this.unmatched,
    required this.conflicts,
    required this.matched,
  });
  final AccountLinkState state;
  final List<SuggestionCard> suggested;
  final List<ReviewRow> unmatched;
  final List<ConflictCard> conflicts;
  // Automatic links of the last 14 days, newest first.
  final List<(ReviewRow, ReviewEntry)> matched;

  int get suggestedCount => suggested.fold(0, (n, card) => n + card.rows.length);
  int get unmatchedCount => unmatched.length;
  int get conflictCount => conflicts.length;
  // The badge leaves Matched out.
  int get badgeCount => suggestedCount + unmatchedCount + conflictCount;

  int countOf(ReviewSegment segment) => switch (segment) {
        ReviewSegment.suggested => suggestedCount,
        ReviewSegment.unmatched => unmatchedCount,
        ReviewSegment.conflicts => conflictCount,
        ReviewSegment.matched => matched.length,
      };
}

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

Future<ReviewEntry?> _entry(FinanceDatabase db, CashcavalEntryRef? ref, Map<String, ReviewEntry?> cache) async {
  if (ref == null) return null;
  String key = entryKey(ref);
  if (cache.containsKey(key)) return cache[key];
  ResolvedEntry? resolved = await resolveEntry(db, ref);
  ReviewEntry? entry = resolved == null ? null : ReviewEntry(ref: ref, resolved: resolved);
  cache[key] = entry;
  return entry;
}

// Returns the Cashcaval entries of the wallet with the bank row's exact amount on its event day.
Future<List<ReviewEntry>> _sameDayEntries(FinanceDatabase db,
    {required ExternalAccount account,
    required ExternalTransaction x,
    required int decimals,
    required Map<String, ReviewEntry?> cache}) async {
  if (x.amount == null) return [];
  DateTime day = _day(x.eventDate);
  List<Transaction> rows = await (db.select(db.transactions)
        ..where((t) =>
            t.walletFk.equals(account.walletFk) &
            t.paid.equals(true) &
            t.dateCreated.isBiggerOrEqualValue(day) &
            t.dateCreated.isSmallerThanValue(day.add(const Duration(days: 1)))))
      .get();
  double unit = 0.5 / pow(10, decimals);
  List<ReviewEntry> found = [];
  Set<String> seen = {};
  for (Transaction t in rows) {
    CashcavalEntryRef ref = t.compositeFk != null
        ? CashcavalEntryRef(compositePk: t.compositeFk)
        : CashcavalEntryRef(transactionPk: t.transactionPk);
    if (!seen.add(entryKey(ref))) continue;
    ReviewEntry? entry = await _entry(db, ref, cache);
    if (entry != null && (entry.resolved.total - x.amount!).abs() < unit) found.add(entry);
  }
  return found;
}

// How well the names of a match agree, from 0 to 1.
double _nameFit(ExternalMatch? match) {
  MatchReason reason = MatchReason.decode(match?.reason);
  return reason.namesEqual ? 1 : reason.similarity ?? 0;
}

// Returns the external transactions with a possible duplicate in Cashcaval, each with the entries that
// fit it (§7.4.6): its own entry, and the ones that no other external transaction accounts for. Another
// one accounts for an entry when it links it, or when the engine proposes the entry to it and the names
// partly agree, or agree as well as here. Identical payments on both sides therefore pair one to one,
// and only the entries left over count. Each of those shows on one external transaction, the closest
// in time.
Future<Map<String, List<ReviewEntry>>> _possibleDuplicates(
    FinanceDatabase db,
    AccountLinkState state,
    List<ExternalTransaction> current,
    int decimals,
    Map<String, ReviewEntry?> cache) async {
  ExternalMatch? proposalOf(String pk) {
    ExternalMatch? m = state.matches[pk];
    if (m == null || !m.kind.isSuggestion || decisionSettles(state.decisions[pk])) return null;
    return m;
  }

  // For each entry, how well the external transactions that take it fit it. A link always counts.
  Map<String, Map<String, double>> takers = {};
  void take(String key, String pk, double fit) => takers.putIfAbsent(key, () => {})[pk] = fit;
  for (String pk in state.transactions.keys) {
    EffectiveLink? link = state.links[pk];
    if (link != null) {
      take(link.key, pk, double.infinity);
      continue;
    }
    ExternalMatch? m = proposalOf(pk);
    if (m == null) continue;
    if (m.entryRef != null) take(entryKey(m.entryRef!), pk, _nameFit(m));
    for (String key in m.entryRefs ?? const []) {
      take(key, pk, _nameFit(m));
    }
  }

  Map<String, ReviewEntry> own = {};
  Map<String, (ReviewEntry, List<ExternalTransaction>)> leftOver = {};
  for (ExternalTransaction x in current) {
    String pk = x.externalTransactionPk;
    ExternalMatchDecision? decision = state.decisions[pk];
    EffectiveLink? link = state.links[pk];
    if (decision?.kind == ExternalDecisionKind.ignored) continue;
    // A link that the user made is settled. After Link One and Keep Both it still stands for the
    // entries that the user kept, so they don't move on to another external transaction.
    if (link != null &&
        link.origin != LinkOrigin.automatic &&
        !conflictDismissed(decision, ExternalConflict.duplicateInCashcaval)) {
      continue;
    }
    ExternalMatch? proposal = proposalOf(pk);
    String? ownKey = link?.key ?? (proposal?.entryRef == null ? null : entryKey(proposal!.entryRef!));
    double fit = min(_nameFit(state.matches[pk]), autoLinkSimilarity);
    List<String> rejected = decision?.rejectedEntryRefs ?? const [];
    bool takenElsewhere(String key) =>
        takers[key]?.entries.any((t) => t.key != pk && t.value >= fit) ?? false;
    Map<String, List<ReviewEntry>> byName = {};
    List<ReviewEntry> sameDay = await _sameDayEntries(db,
        account: state.account, x: x, decimals: decimals, cache: cache);
    for (ReviewEntry e in sameDay) {
      if (e.key != ownKey && (rejected.contains(e.key) || takenElsewhere(e.key))) continue;
      byName.putIfAbsent(e.resolved.name.trim().toLowerCase(), () => []).add(e);
    }
    List<ReviewEntry>? twins = byName.values
        .where((list) => list.length >= 2 && (ownKey == null || list.any((e) => e.key == ownKey)))
        .firstOrNull;
    if (twins == null) continue;
    ReviewEntry mine = twins.firstWhere((e) => e.key == ownKey, orElse: () => twins.first);
    own[pk] = mine;
    for (ReviewEntry e in twins) {
      if (e.key != mine.key) leftOver.putIfAbsent(e.key, () => (e, [])).$2.add(x);
    }
  }

  Map<String, List<ReviewEntry>> found = {};
  for ((ReviewEntry, List<ExternalTransaction>) entry in leftOver.values) {
    int gap(ExternalTransaction x) => x.eventTimeKnown
        ? x.eventDate.difference(entry.$1.resolved.date).inSeconds.abs()
        : 1 << 30;
    ExternalTransaction closest = entry.$2.reduce((a, b) => gap(b) < gap(a) ? b : a);
    String pk = closest.externalTransactionPk;
    found.putIfAbsent(pk, () => [own[pk]!]).add(entry.$1);
  }
  return found;
}

// Loads the queue of an account.
Future<ReviewQueue> loadReviewQueue(FinanceDatabase db, ExternalAccount account, {DateTime? now}) async {
  now ??= DateTime.now();
  AccountLinkState state = await loadLinkState(db, account);
  TransactionWallet? wallet = await db.getWalletInstanceOrNull(account.walletFk);
  int decimals = wallet?.decimals ?? 2;
  double unit = 0.5 / pow(10, decimals);
  DateTime matchFrom = _day(account.matchFrom);
  Map<String, ReviewEntry?> cache = {};

  Map<String, ExternalSourceRow> primary = {
    for (ExternalSourceRow r in await (db.select(db.externalSourceRows)
          ..where((r) => r.externalAccountFk.equals(account.externalAccountPk)))
        .get())
      r.externalSourceRowPk: r,
  };
  ReviewRow rowOf(ExternalTransaction x) {
    ExternalSourceRow? p = primary[x.primaryRowFk];
    return ReviewRow(
      x: x,
      match: state.matches[x.externalTransactionPk],
      decision: state.decisions[x.externalTransactionPk],
      link: state.links[x.externalTransactionPk],
      posting: state.posting[x.externalTransactionPk] ?? PostingStatus.none,
      fromPerson: looksLikePerson(x.merchantKey ?? x.counterparty ?? "",
          counterparty: x.counterparty, kindHint: p?.kindHint),
    );
  }

  List<ExternalTransaction> current = [
    for (ExternalTransaction x in state.transactions.values)
      if (x.status != ExternalRowStatus.voided && !x.eventDate.isBefore(matchFrom)) x,
  ]..sort((a, b) {
      int byDate = b.eventDate.compareTo(a.eventDate);
      return byDate != 0 ? byDate : a.externalTransactionPk.compareTo(b.externalTransactionPk);
    });

  Map<String, List<ReviewEntry>> duplicates =
      await _possibleDuplicates(db, state, current, decimals, cache);

  // Conflicts first: a row with one leaves Suggested and Unmatched.
  List<ConflictCard> conflicts = [];
  Set<String> inConflict = {};
  void raise(ConflictCard card) {
    if (conflictDismissed(card.row.decision, card.kind)) return;
    conflicts.add(card);
    inConflict.add(card.row.pk);
  }

  for (ExternalTransaction x in current) {
    ReviewRow row = rowOf(x);
    ExternalMatchDecision? d = row.decision;
    bool ignored = d?.kind == ExternalDecisionKind.ignored;
    // Cashcaval transaction deleted.
    if (d != null &&
        (d.kind == ExternalDecisionKind.confirmed || d.kind == ExternalDecisionKind.created) &&
        d.entryRef != null &&
        !state.existingKeys.contains(entryKey(d.entryRef!))) {
      raise(ConflictCard(kind: ExternalConflict.entryDeleted, row: row));
    }
    if (ignored) continue;
    ReviewEntry? linked = await _entry(db, row.link?.ref, cache);
    // Amounts differ.
    if (linked != null &&
        x.amount != null &&
        !(d?.acceptedDifference ?? false) &&
        (state.externalsByEntry[linked.key]?.length ?? 0) <= 1 &&
        (linked.resolved.total - x.amount!).abs() >= unit) {
      raise(ConflictCard(kind: ExternalConflict.amountsDiffer, row: row, entry: linked));
    }
    // Not confirmed by the bank, or not on the statements.
    if (row.posting.state == PostingState.notConfirmed) {
      raise(ConflictCard(kind: ExternalConflict.notConfirmed, row: row, entry: linked));
    }
    if (x.sourcesDisagree) {
      raise(ConflictCard(kind: ExternalConflict.sourcesDisagree, row: row, entry: linked));
    }
    // Possible duplicate in Cashcaval: more entries fit exactly than there are bank rows for them.
    if (duplicates[row.pk] case List<ReviewEntry> entries) {
      raise(ConflictCard(
          kind: ExternalConflict.duplicateInCashcaval, row: row, duplicates: entries));
    }
  }
  // Group doesn't add up: several external transactions link one entry and their sum differs.
  for (MapEntry<String, List<String>> e in state.externalsByEntry.entries) {
    if (e.value.length < 2) continue;
    ReviewEntry? entry = await _entry(db, entryRefOfKey(e.key), cache);
    if (entry == null) continue;
    List<ReviewRow> rows = [for (String pk in e.value) rowOf(state.transactions[pk]!)];
    double sum = rows.fold(0.0, (s, r) => s + r.amount);
    if ((sum - entry.resolved.total).abs() < unit) continue;
    raise(ConflictCard(
        kind: ExternalConflict.groupDoesntAddUp, row: rows.first, entry: entry, groupRows: rows));
  }

  // Suggested and Unmatched: rows with no link and no ignore.
  List<SuggestionCard> suggested = [];
  List<ReviewRow> unmatched = [];
  Map<String, List<ReviewRow>> groups = {};
  for (ExternalTransaction x in current) {
    ReviewRow row = rowOf(x);
    if (row.link != null || inConflict.contains(row.pk)) continue;
    if (row.decision?.kind == ExternalDecisionKind.ignored) continue;
    if (row.decision?.kind == ExternalDecisionKind.confirmed ||
        row.decision?.kind == ExternalDecisionKind.created) {
      continue;
    }
    ExternalMatch? m = row.match;
    if (m == null || !m.kind.isSuggestion) {
      unmatched.add(row);
      continue;
    }
    if (m.kind == ExternalMatchKind.groupSuggested && m.groupId != null) {
      groups.putIfAbsent(m.groupId!, () => []).add(row);
      continue;
    }
    ReviewEntry? entry = await _entry(db, m.entryRef, cache);
    List<ReviewEntry> parts = [
      for (String key in m.entryRefs ?? const [])
        if (await _entry(db, entryRefOfKey(key), cache) case ReviewEntry part) part,
    ];
    bool entryNeeded = m.kind != ExternalMatchKind.transferSuggested &&
        m.kind != ExternalMatchKind.splitSuggested;
    if ((entryNeeded && entry == null) ||
        (m.kind == ExternalMatchKind.splitSuggested && parts.length != (m.entryRefs?.length ?? 0))) {
      unmatched.add(row);
      continue;
    }
    ExternalTransaction? other;
    if (m.kind == ExternalMatchKind.transferSuggested) {
      String? otherPk = MatchReason.decode(m.reason).otherExternal;
      other = otherPk == null ? null : await db.externalAccountsDao.getTransaction(otherPk);
      if (other == null) {
        unmatched.add(row);
        continue;
      }
    }
    suggested.add(SuggestionCard(
      kind: m.kind,
      rows: [row],
      entry: entry,
      entries: parts,
      otherExternal: other,
      implausibleRate: entry != null && await statementRateImplausible(db, x, entry.ref),
    ));
  }
  for (List<ReviewRow> rows in groups.values) {
    ReviewEntry? entry = await _entry(db, rows.first.match!.entryRef, cache);
    if (entry == null || rows.length < 2) {
      unmatched.addAll(rows);
      continue;
    }
    rows.sort((a, b) => b.amount.compareTo(a.amount));
    suggested.add(SuggestionCard(kind: ExternalMatchKind.groupSuggested, rows: rows, entry: entry));
  }
  suggested.sort((a, b) => b.row.x.eventDate.compareTo(a.row.x.eventDate));

  // Matched: automatic links made in the last 14 days, newest first.
  List<(ReviewRow, ReviewEntry)> matched = [];
  DateTime since = now.subtract(matchedWindow);
  for (ExternalTransaction x in current) {
    ReviewRow row = rowOf(x);
    if (row.link?.origin != LinkOrigin.automatic) continue;
    DateTime? when = row.match?.dateTimeModified;
    if (when == null || when.isBefore(since)) continue;
    ReviewEntry? entry = await _entry(db, row.link!.ref, cache);
    if (entry != null) matched.add((row, entry));
  }
  matched.sort((a, b) =>
      b.$1.match!.dateTimeModified!.compareTo(a.$1.match!.dateTimeModified!));

  return ReviewQueue(
    state: state,
    suggested: suggested,
    unmatched: unmatched,
    conflicts: conflicts,
    matched: matched,
  );
}

// Returns the number of rows to review for each account, for badges: Suggested, Unmatched and
// Conflicts.
Future<int> reviewCountOf(FinanceDatabase db, ExternalAccount account) async =>
    (await loadReviewQueue(db, account)).badgeCount;

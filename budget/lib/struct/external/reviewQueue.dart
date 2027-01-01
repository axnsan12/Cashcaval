import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart'
    show CashcavalEntryRef, EntryRow, ResolvedEntry, readEntryRows, resolveEntries;
import 'package:budget/struct/exchangeRateHistory.dart' show StatementAmounts;
import 'package:budget/struct/external/cancelledPairs.dart' show cancelOut;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/matching.dart'
    show MatchReason, autoLinkSimilarity, refundByAmountPass;
import 'package:budget/struct/external/matchRunner.dart' show proposalsFor;
import 'package:budget/struct/external/postingDelay.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/slateStretch.dart';
import 'package:budget/struct/external/statementRates.dart';
import 'package:budget/struct/renameRules.dart' show looksLikePerson;
import 'package:budget/struct/transactionCurrency.dart' show isBankSource;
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
  // When a row of Matched was linked or settled.
  DateTime? matchedAt;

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
    this.removesEntry = false,
  });
  final ExternalMatchKind kind;
  // One row, or the rows of a group suggestion. For a payment and the refund that cancels it out, the
  // payment and the refund, or the refund alone when a transaction is linked to the payment.
  final List<ReviewRow> rows;
  // The proposed entry: one to one, group, other account, mark paid, refund.
  final ReviewEntry? entry;
  // The parts of a split suggestion.
  final List<ReviewEntry> entries;
  // The other account's row of a transfer suggestion, or the linked payment that a refund cancels out.
  final ExternalTransaction? otherExternal;
  // The bank's rate is more than 10 % from the day's, so Cashcaval won't store it.
  final bool implausibleRate;
  // Whether linking a pair deletes `entry`, because Cashcaval made it from the payment.
  final bool removesEntry;

  ReviewRow get row => rows.first;

  // Whether only the amount says that the row gives `entry` back (pass 13).
  bool get refundByAmount => row.match?.pass == refundByAmountPass;

  // Tells the cards apart. A row can have a proposal of its own and also be a side of a transfer that the other account
  // proposes. The two cards of a transfer, in the queues of its two accounts, have the same ID.
  String get id => kind == ExternalMatchKind.transferSuggested
      ? ([row.pk, otherExternal!.externalTransactionPk]..sort()).join(" ")
      : row.pk;

  // The payment and the refund of a pair suggestion.
  ExternalTransaction get payment => otherExternal ?? rows.first.x;
  ExternalTransaction get refund => rows.last.x;
}

// The order of Suggested: newest first, and the refunds that only an amount speaks for after all others.
int compareSuggestions(SuggestionCard a, SuggestionCard b) => a.refundByAmount != b.refundByAmount
    ? (a.refundByAmount ? 1 : -1)
    : b.row.x.eventDate.compareTo(a.row.x.eventDate);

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
    required this.balances,
    required this.covers,
    this.stretch,
  });
  final AccountLinkState state;
  // The account's balance check, which the queue reads to leave out the rows before the clean slate. For the
  // stretch before a clean slate, the check as of that clean slate.
  final BalanceCheckData balances;
  // Whether the queue is about an external transaction of the account.
  final bool Function(String externalTransactionPk) covers;
  // The stretch before a clean slate that the queue is about. Null for what comes after the clean slate.
  final SlateStretch? stretch;
  final List<SuggestionCard> suggested;
  final List<ReviewRow> unmatched;
  final List<ConflictCard> conflicts;
  // Automatic links of the last 14 days, newest first. In a stretch before a clean slate, all of them.
  final List<(ReviewRow, ReviewEntry)> matched;

  // Returns when the next statement should list an external transaction that the last one doesn't list yet (§7.7). Null
  // for any other, and for one that the user ignored, that a refund cancels out, or that the queue isn't about.
  DateTime? nextStatementOf(String externalTransactionPk) {
    bool waits = state.isAwaiting(externalTransactionPk) &&
        covers(externalTransactionPk) &&
        !state.pairs.containsKey(externalTransactionPk) &&
        state.decisions[externalTransactionPk]?.kind != ExternalDecisionKind.ignored;
    return waits ? state.posting[externalTransactionPk]!.expectedBy : null;
  }

  // Every external transaction of the account, in the order of its list.
  List<ExternalTransaction> get newestFirst => [...state.transactions.values]..sort((a, b) {
      int byDate = b.eventDate.compareTo(a.eventDate);
      return byDate != 0 ? byDate : a.externalTransactionPk.compareTo(b.externalTransactionPk);
    });

  // Each card asks one question, also one with several rows.
  int get suggestedCount => suggested.length;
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

// The Cashcaval entries that a load of the queue reads. One batch of queries at the start reads all of
// them, so the number of queries doesn't depend on the number of external transactions.
class _Entries {
  _Entries._(this._byRef, this._byDate);

  final Map<CashcavalEntryRef, ReviewEntry> _byRef;
  // The linked account's paid transactions on the days of the external transactions, by date.
  final List<EntryRow> _byDate;

  // Reads the entries on the days of `current`, and the ones that links and matches name.
  static Future<_Entries> load(
      FinanceDatabase db, AccountLinkState state, List<ExternalTransaction> current) async {
    List<EntryRow> byDate = [];
    if (current.isNotEmpty) {
      Iterable<DateTime> days = current.map((x) => _day(x.eventDate));
      DateTime first = days.reduce((a, b) => b.isBefore(a) ? b : a);
      DateTime last = days.reduce((a, b) => b.isAfter(a) ? b : a);
      byDate = await readEntryRows(
        db,
        "wallet_fk = ? AND paid = 1 AND date_created >= ? AND date_created < ? ORDER BY date_created",
        [Variable(state.account.walletFk), Variable(first), Variable(_endOf(last))],
      );
    }
    Set<CashcavalEntryRef> refs = {
      for (EntryRow t in byDate)
        if (t.compositePk != null) t.ref,
      for (EffectiveLink link in state.links.values) link.ref,
      for (ExternalMatch m in state.matches.values) ...[
        if (m.entryRef != null) m.entryRef!,
        for (String key in m.entryRefs ?? const []) entryRefOfKey(key),
      ],
    };
    Map<CashcavalEntryRef, ReviewEntry> byRef = {
      for (MapEntry<CashcavalEntryRef, ResolvedEntry> e in (await resolveEntries(db, refs, known: {
        for (EntryRow t in byDate)
          if (t.compositePk == null) t.transactionPk: t,
      })).entries)
        e.key: ReviewEntry(ref: e.key, resolved: e.value),
    };
    return _Entries._(byRef, byDate);
  }

  static DateTime _endOf(DateTime day) => day.add(const Duration(days: 1));

  // Returns the entry of `ref`, or null when it no longer exists.
  ReviewEntry? of(CashcavalEntryRef? ref) => ref == null ? null : _byRef[ref];

  // Returns the index of the first transaction dated `time` or later.
  int _from(DateTime time) {
    int low = 0;
    int high = _byDate.length;
    while (low < high) {
      int mid = (low + high) >> 1;
      if (_byDate[mid].date.isBefore(time)) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  // Returns the entries of the linked account with the external transaction's exact amount on its
  // event day.
  List<ReviewEntry> onDayOf(ExternalTransaction x, double unit) {
    if (x.amount == null) return [];
    DateTime day = _day(x.eventDate);
    Set<ReviewEntry> found = {};
    for (EntryRow t in _byDate.getRange(_from(day), _from(_endOf(day)))) {
      if (t.compositePk == null && (t.amount - x.amount!).abs() >= unit) continue;
      CashcavalEntryRef ref = t.ref;
      ReviewEntry? entry = t.compositePk != null
          ? _byRef[ref]
          : _byRef.putIfAbsent(ref, () => ReviewEntry(ref: ref, resolved: t.resolved()));
      if (entry != null && (entry.resolved.total - x.amount!).abs() < unit) found.add(entry);
    }
    return found.toList();
  }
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
Map<String, List<ReviewEntry>> _possibleDuplicates(
    AccountLinkState state, List<ExternalTransaction> current, double unit, _Entries entries) {
  ExternalMatch? proposalOf(String pk) {
    ExternalMatch? m = state.matches[pk];
    if (m == null || !m.kind.isSuggestion || decisionSettles(state.decisions[pk])) return null;
    // An amount alone says nothing about which payment a purchase belongs to.
    return m.pass == refundByAmountPass ? null : m;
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
    for (ReviewEntry e in entries.onDayOf(x, unit)) {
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

// Returns the card of each payment and refund that the engine proposes as a pair, by the keys of both. Leaves
// out those that changed since the engine ran.
Map<String, SuggestionCard> _pairCards(AccountLinkState state, List<ExternalTransaction> current,
    double unit, _Entries entries, ReviewRow Function(ExternalTransaction x) rowOf) {
  ExternalMatch? proposalOf(String pk) {
    ExternalMatch? m = state.matches[pk];
    return m?.kind == ExternalMatchKind.pairSuggested && !decisionSettles(state.decisions[pk])
        ? m
        : null;
  }

  Map<String, SuggestionCard> cards = {};
  Set<String> covered = {for (ExternalTransaction x in current) x.externalTransactionPk};
  for (ExternalTransaction refund in current) {
    ExternalMatch? m = proposalOf(refund.externalTransactionPk);
    ExternalTransaction? payment = state.transactions[MatchReason.decode(m?.reason).otherExternal];
    if (m == null || (refund.amount ?? 0) <= 0 || payment == null) continue;
    String paymentPk = payment.externalTransactionPk;
    if (!covered.contains(paymentPk) || !cancelOut(payment, refund, unit)) continue;
    EffectiveLink? link = state.links[paymentPk];
    ReviewEntry? entry = entries.of(link?.ref);
    // An open payment has a proposal of its own. A linked one is still linked to what the engine saw.
    bool holds = link == null
        ? proposalOf(paymentPk) != null
        : entry != null && m.entryRef != null && entry.key == entryKey(m.entryRef!);
    if (!holds) continue;
    cards[refund.externalTransactionPk] = cards[paymentPk] = SuggestionCard(
      kind: ExternalMatchKind.pairSuggested,
      rows: [if (link == null) rowOf(payment), rowOf(refund)],
      entry: entry,
      otherExternal: link == null ? null : payment,
      removesEntry: link?.origin == LinkOrigin.created,
    );
  }
  return cards;
}

// Returns the transfers that are proposed for `open`, the account's rows that wait for the user: the other accounts' rows,
// by the key of the account's row. The run of either account can have proposed one. It gives each of its own rows one
// proposal, so a transfer can be stored on one side alone. With `ownOnly`, the runs of the other accounts don't count.
// Leaves out the transfers whose other side no longer waits.
Future<Map<String, List<ExternalTransaction>>> _transfersOf(
    FinanceDatabase db, AccountLinkState state, Set<String> open, {required bool ownOnly}) async {
  $ExternalMatchesTable matches = db.externalMatches;
  Set<(String, String)> pairs = {
    for (String pk in open)
      if (state.matches[pk] case ExternalMatch m when m.kind == ExternalMatchKind.transferSuggested)
        if (MatchReason.decode(m.reason).otherExternal case String other) (pk, other),
    if (!ownOnly)
      for (TypedResult m in await (db.selectOnly(matches)
            ..addColumns([matches.externalTransactionFk, matches.reason])
            ..where(matches.kind.equalsValue(ExternalMatchKind.transferSuggested) &
                matches.externalAccountFk.equals(state.account.externalAccountPk).not()))
          .get())
        if (MatchReason.decode(m.read(matches.reason)).otherExternal case String pk when open.contains(pk))
          (pk, m.read(matches.externalTransactionFk)!),
  };
  Map<String, ExternalTransaction> others = await openTransactions(db, {for (var (_, String other) in pairs) other});
  Map<String, List<ExternalTransaction>> transfers = {};
  for (var (String pk, String other) in pairs) {
    if (others[other] case ExternalTransaction x) transfers.putIfAbsent(pk, () => []).add(x);
  }
  return transfers;
}

// Loads the queue of an account, without the rows that its clean slate holds. The number of queries is
// fixed: it doesn't grow with the account's external transactions or with the Cashcaval transactions near
// them.
Future<ReviewQueue> loadReviewQueue(FinanceDatabase db, ExternalAccount account, {DateTime? now}) async {
  now ??= DateTime.now();
  AccountLinkState state = await loadLinkState(db, account);
  BalanceCheckData balances = await loadBalanceCheck(db, account, now: now, linkState: state);
  Set<String> beforeSlate = balances.reconciler.lines.beforeSlate;
  return _queueOf(
    db,
    account,
    state,
    balances,
    covers: (pk) => !beforeSlate.contains(pk),
    matchedSince: now.subtract(matchedWindow),
  );
}

// Loads the queue of the stretch before the clean slate `slateKey` (§7.9.9). Null when that clean slate is
// gone or has no balance.
Future<ReviewQueue?> loadStretchQueue(
  FinanceDatabase db,
  ExternalAccount account,
  String slateKey, {
  DateTime? now,
}) async {
  AccountLinkState state = await loadLinkState(db, account);
  SlateStretch? stretch =
      stretchBefore(await loadBalanceCheck(db, account, now: now, linkState: state), slateKey);
  if (stretch == null) return null;
  // What was stored for these rows dates from before the clean slate.
  Map<String, ExternalMatch> matches = {
    for (MapEntry<String, ExternalMatch> m in state.matches.entries)
      if (!stretch.rows.contains(m.key) || state.links.containsKey(m.key)) m.key: m.value,
    ...await proposalsFor(db, stretch),
  };
  return _queueOf(
    db,
    account,
    state.withMatches(matches),
    stretch.data,
    covers: stretch.rows.contains,
    stretch: stretch,
  );
}

Future<ReviewQueue> _queueOf(
  FinanceDatabase db,
  ExternalAccount account,
  AccountLinkState state,
  BalanceCheckData balances, {
  required bool Function(String externalTransactionPk) covers,
  DateTime? matchedSince,
  SlateStretch? stretch,
}) async {
  state = state.withPairsWithin(covers);
  // Only these columns, so that a change to another one, such as an icon, leaves the queue as it is.
  Map<String, ({String? currency, int decimals})> wallets = {
    for (TypedResult w in await (db.selectOnly(db.wallets)
          ..addColumns([db.wallets.walletPk, db.wallets.currency, db.wallets.decimals]))
        .get())
      w.read(db.wallets.walletPk)!: (
        currency: w.read(db.wallets.currency),
        decimals: w.read(db.wallets.decimals)!,
      ),
  };
  int decimals = wallets[account.walletFk]?.decimals ?? 2;
  double unit = 0.5 / pow(10, decimals);

  // The kind hints of the source rows that have one, by key.
  $ExternalSourceRowsTable sourceRows = db.externalSourceRows;
  Map<String, String> kindHints = {
    for (TypedResult r in await (db.selectOnly(sourceRows)
          ..addColumns([sourceRows.externalSourceRowPk, sourceRows.kindHint])
          ..where(sourceRows.externalAccountFk.equals(account.externalAccountPk) &
              sourceRows.kindHint.isNotNull()))
        .get())
      r.read(sourceRows.externalSourceRowPk)!: r.read(sourceRows.kindHint)!,
  };
  // Both passes over the rows ask for each of them.
  Map<String, bool> people = {};
  ReviewRow rowOf(ExternalTransaction x) {
    return ReviewRow(
      x: x,
      match: state.matches[x.externalTransactionPk],
      decision: state.decisions[x.externalTransactionPk],
      link: state.links[x.externalTransactionPk],
      posting: state.posting[x.externalTransactionPk] ?? PostingStatus.none,
      fromPerson: people[x.externalTransactionPk] ??= looksLikePerson(
          x.merchantKey ?? x.counterparty ?? "",
          counterparty: x.counterparty,
          kindHint: kindHints[x.primaryRowFk]),
    );
  }

  List<ExternalTransaction> current = [
    for (ExternalTransaction x in state.transactions.values)
      if (x.status != ExternalRowStatus.voided && covers(x.externalTransactionPk)) x,
  ]..sort((a, b) {
      int byDate = b.eventDate.compareTo(a.eventDate);
      return byDate != 0 ? byDate : a.externalTransactionPk.compareTo(b.externalTransactionPk);
    });

  _Entries entries = await _Entries.load(db, state, current);
  Map<String, List<ExternalTransaction>> transfers = await _transfersOf(
    db,
    state,
    {
      for (ExternalTransaction x in current)
        if (!state.links.containsKey(x.externalTransactionPk) &&
            !decisionSettles(state.decisions[x.externalTransactionPk]))
          x.externalTransactionPk,
    },
    ownOnly: stretch != null,
  );
  // A payment in another currency takes the bank's amount instead of a rate, and "Amounts differ" asks about it.
  bool rateImplausible(ExternalTransaction x, ReviewEntry entry) {
    StatementAmounts? amounts = statementAmountsOf(x);
    return amounts != null &&
        entry.resolved.originalAmount == null &&
        statementAmountsImplausible(amounts, entry.resolved.date,
            wallets[entry.resolved.walletPk]?.currency ?? "");
  }

  Map<String, List<ReviewEntry>> duplicates =
      _possibleDuplicates(state, current, unit, entries);
  Map<String, SuggestionCard> pairCards = _pairCards(state, current, unit, entries, rowOf);

  // Whether a payment that its refund cancels out, or that refund, is missing on the statements that list the
  // other one. When they list neither, the bank released the payment and never booked it.
  bool aloneMissing(String pk, String other) =>
      state.posting[pk]?.state == PostingState.notConfirmed &&
      confirmedByCompleteSource(state.transactions[other]!);

  // Whether an amount is what the entry comes to with the fees and the money that came back that day.
  bool isNet(ReviewEntry entry, double amount) {
    List<(String, double)> parts = [
      for ((String, double) part in balances.input.linkedParts[entry.key] ?? const [])
        // One with bank rows of its own is listed apart.
        if (!state.externalsByEntry.containsKey(part.$1)) part,
    ];
    double sum = parts.fold(0, (sum, part) => sum + part.$2);
    return parts.isNotEmpty && (entry.resolved.total + sum - amount).abs() < unit;
  }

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
    if (ignored) {
      String? other = state.pairs[row.pk];
      if (other != null && aloneMissing(row.pk, other)) {
        raise(ConflictCard(kind: ExternalConflict.notConfirmed, row: row));
      }
      continue;
    }
    ReviewEntry? linked = entries.of(row.link?.ref);
    // Amounts differ.
    if (linked != null &&
        x.amount != null &&
        !(d?.acceptedDifference ?? false) &&
        state.paymentsOf(linked.key).length <= 1 &&
        (linked.resolved.total - x.amount!).abs() >= unit &&
        !isNet(linked, x.amount!)) {
      raise(ConflictCard(kind: ExternalConflict.amountsDiffer, row: row, entry: linked));
    }
    // Not confirmed by the bank, or not on the statements.
    SuggestionCard? pair = pairCards[row.pk];
    bool released = pair != null &&
        !aloneMissing(
            row.pk,
            row.pk == pair.payment.externalTransactionPk
                ? pair.refund.externalTransactionPk
                : pair.payment.externalTransactionPk);
    if (row.posting.state == PostingState.notConfirmed && !released) {
      raise(ConflictCard(kind: ExternalConflict.notConfirmed, row: row, entry: linked));
    }
    if (x.sourcesDisagree) {
      raise(ConflictCard(kind: ExternalConflict.sourcesDisagree, row: row, entry: linked));
    }
    // Possible duplicate in Cashcaval: more entries fit exactly than there are bank rows for them.
    if (duplicates[row.pk] case List<ReviewEntry> found) {
      raise(ConflictCard(
          kind: ExternalConflict.duplicateInCashcaval, row: row, duplicates: found));
    }
  }
  // Group doesn't add up: several external transactions link one entry and their sum differs. Without an
  // amount of each, there is no sum to compare.
  for (String key in state.externalsByEntry.keys) {
    List<ExternalTransaction> payments = state.paymentsOf(key);
    if (payments.length < 2 || !payments.any((x) => covers(x.externalTransactionPk))) continue;
    ReviewEntry? entry = entries.of(entryRefOfKey(key));
    if (entry == null) continue;
    List<ReviewRow> rows = [for (ExternalTransaction x in payments) rowOf(x)];
    double? sum = totalOfRows(payments);
    if (sum == null || (sum - entry.resolved.total).abs() < unit || isNet(entry, sum)) continue;
    raise(ConflictCard(
        kind: ExternalConflict.groupDoesntAddUp, row: rows.first, entry: entry, groupRows: rows));
  }

  // Suggested and Unmatched: rows with no link and no ignore.
  List<SuggestionCard> suggested = [];
  List<ReviewRow> unmatched = [];
  Map<String, List<ReviewRow>> groups = {};
  // A row that a transfer card names doesn't wait under Unmatched.
  void unmatch(ReviewRow row) {
    if (!transfers.containsKey(row.pk)) unmatched.add(row);
  }

  for (ExternalTransaction x in current) {
    ReviewRow row = rowOf(x);
    if (row.link != null || decisionSettles(row.decision)) continue;
    // Also for a row in a conflict, which the queue of the other account knows nothing about.
    for (ExternalTransaction other in transfers[row.pk] ?? const []) {
      suggested.add(
          SuggestionCard(kind: ExternalMatchKind.transferSuggested, rows: [row], otherExternal: other));
    }
    if (inConflict.contains(row.pk)) continue;
    ExternalMatch? m = row.match;
    if (m == null || !m.kind.isSuggestion || m.kind == ExternalMatchKind.transferSuggested) {
      unmatch(row);
      continue;
    }
    if (m.kind == ExternalMatchKind.pairSuggested) {
      SuggestionCard? card = pairCards[row.pk];
      if (card == null || card.rows.any((r) => inConflict.contains(r.pk))) {
        unmatch(row);
      } else if (row.pk == card.row.pk) {
        suggested.add(card);
      }
      continue;
    }
    if (m.kind == ExternalMatchKind.groupSuggested && m.groupId != null) {
      groups.putIfAbsent(m.groupId!, () => []).add(row);
      continue;
    }
    // The other account proposes a transfer, which comes first.
    if (m.pass == refundByAmountPass && transfers.containsKey(row.pk)) continue;
    ReviewEntry? entry = entries.of(m.entryRef);
    List<ReviewEntry> parts = [
      for (String key in m.entryRefs ?? const [])
        if (entries.of(entryRefOfKey(key)) case ReviewEntry part) part,
    ];
    bool stands = m.kind == ExternalMatchKind.splitSuggested
        ? parts.length == (m.entryRefs?.length ?? 0)
        : entry != null;
    if (!stands) {
      unmatch(row);
      continue;
    }
    suggested.add(SuggestionCard(
      kind: m.kind,
      rows: [row],
      entry: entry,
      entries: parts,
      implausibleRate: entry != null && rateImplausible(x, entry),
    ));
  }
  for (List<ReviewRow> rows in groups.values) {
    ReviewEntry? entry = entries.of(rows.first.match!.entryRef);
    if (entry == null || rows.length < 2) {
      rows.forEach(unmatch);
      continue;
    }
    rows.sort((a, b) => b.amount.compareTo(a.amount));
    suggested.add(SuggestionCard(kind: ExternalMatchKind.groupSuggested, rows: rows, entry: entry));
  }
  suggested.sort(compareSuggestions);

  // Matched: automatic links made since `matchedSince`, and payments in another currency that the bank's amount
  // settled since then, by the day of the payment, newest first.
  List<(ReviewRow, ReviewEntry)> matched = [];
  for (ExternalTransaction x in current) {
    ReviewRow row = rowOf(x);
    ReviewEntry? entry = entries.of(row.link?.ref);
    if (entry == null) continue;
    row.matchedAt = _matchedAt(row, entry);
    if (row.matchedAt == null || (matchedSince != null && row.matchedAt!.isBefore(matchedSince))) continue;
    matched.add((row, entry));
  }
  matched.sort((a, b) {
    int byDay = b.$1.x.eventDate.compareTo(a.$1.x.eventDate);
    return byDay != 0 ? byDay : b.$1.matchedAt!.compareTo(a.$1.matchedAt!);
  });

  return ReviewQueue(
    state: state,
    suggested: suggested,
    unmatched: unmatched,
    conflicts: conflicts,
    matched: matched,
    balances: balances,
    covers: covers,
    stretch: stretch,
  );
}

// Returns when a linked external transaction took its place in Cashcaval by itself: when the engine linked it, or when
// the bank's amount reached a payment in another currency that the user had linked or added before. Null when the user
// did it.
DateTime? _matchedAt(ReviewRow row, ReviewEntry entry) {
  if (row.link!.origin == LinkOrigin.automatic) return row.match?.dateTimeModified;
  DateTime? decided = row.decision?.dateTimeModified;
  DateTime? changed = row.x.dateTimeModified;
  if (entry.resolved.fromStatement || !isBankSource(entry.resolved.source) || decided == null || changed == null) return null;
  // Linking merges bank rows at once, which is still the user's doing.
  return changed.difference(decided) < const Duration(minutes: 1) ? null : changed;
}

// Returns the number of rows to review for each account, for badges: Suggested, Unmatched and
// Conflicts.
Future<int> reviewCountOf(FinanceDatabase db, ExternalAccount account) async =>
    (await loadReviewQueue(db, account)).badgeCount;

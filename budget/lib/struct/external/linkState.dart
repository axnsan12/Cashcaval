import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/external/cancelledPairs.dart';
import 'package:budget/struct/external/deletedRows.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/postingDelay.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show setEquals;

// What the review queue, the balance check and the transaction chips read about one external
// account: the effective links, the posting delay and the posting state of each external
// transaction. Everything is computed on read from synced rows.

// Returns which of the stored entry keys still resolve to a transaction or a composite with items.
Future<Set<String>> existingEntryKeys(FinanceDatabase db, Iterable<String> keys) async {
  // Reads the one column alone: an account can link hundreds of transactions.
  Future<List<String>> keysOf(GeneratedColumn<String> column, {required Set<String> among}) =>
      (db.selectOnly(db.transactions, distinct: true)
            ..addColumns([column])
            ..where(column.isIn(among)))
          .map((row) => row.read(column)!)
          .get();

  Set<String> transactionPks = {};
  Set<String> compositePks = {};
  for (String key in keys) {
    CashcavalEntryRef ref = entryRefOfKey(key);
    if (ref.compositePk != null) {
      compositePks.add(ref.compositePk!);
    } else {
      transactionPks.add(ref.transactionPk!);
    }
  }
  Set<String> found = {};
  if (transactionPks.isNotEmpty) {
    for (String pk in await keysOf(db.transactions.transactionPk, among: transactionPks)) {
      found.add("t:" + pk);
    }
  }
  if (compositePks.isNotEmpty) {
    Set<String> withHeader = {
      for (CompositeTransaction c in await (db.select(db.compositeTransactions)
            ..where((c) => c.compositePk.isIn(compositePks)))
          .get())
        c.compositePk,
    };
    for (String pk in await keysOf(db.transactions.compositeFk, among: withHeader)) {
      found.add("c:" + pk);
    }
  }
  return found;
}

// Whether a decision links an entry that is gone: a transaction or a composite that was deleted.
bool _linksGoneEntry(ExternalMatchDecision d, Set<String> existing) =>
    (d.kind == ExternalDecisionKind.confirmed || d.kind == ExternalDecisionKind.created) &&
    d.entryRef != null &&
    !existing.contains(entryKey(d.entryRef!));

// Returns the decisions as they count while `existing` are the entry keys that still resolve. One that links an
// entry that is gone counts as `rejected`, so its external transaction is open again. The stored decision stays,
// and links again when the entry comes back, such as with a sync.
Map<String, ExternalMatchDecision> openWithoutEntry(
        Map<String, ExternalMatchDecision> decisions, Set<String> existing) =>
    {
      for (MapEntry<String, ExternalMatchDecision> d in decisions.entries)
        d.key: _linksGoneEntry(d.value, existing)
            ? d.value.copyWith(kind: ExternalDecisionKind.rejected, entryRef: const Value(null))
            : d.value,
    };

// Returns the keys of the entries that a bank row of any external account links, by the user's
// decision or by an automatic match. Without `checkExisting`, an entry that was deleted counts too.
Future<Set<String>> linkedEntryKeys(FinanceDatabase db, {bool checkExisting = true}) async {
  Map<String, ExternalMatchDecision> decisions = {
    for (ExternalMatchDecision d in await db.select(db.externalMatchDecisions).get())
      d.externalTransactionFk: d,
  };
  Map<String, ExternalMatch> matches = {
    for (ExternalMatch m in await (db.select(db.externalMatches)
          ..where((m) => m.kind.equalsValue(ExternalMatchKind.autoLinked)))
        .get())
      m.externalTransactionFk: m,
  };
  Set<String>? existing = !checkExisting
      ? null
      : await existingEntryKeys(db, {
          for (ExternalMatchDecision d in decisions.values)
            if (d.entryRef != null) entryKey(d.entryRef!),
          for (ExternalMatch m in matches.values)
            if (m.entryRef != null) entryKey(m.entryRef!),
        });
  Set<String> linked = {};
  for (String pk in {...decisions.keys, ...matches.keys}) {
    EffectiveLink? link = effectiveLink(decisions[pk], matches[pk],
        (ref) => existing == null || existing.contains(entryKey(ref)));
    if (link != null) linked.add(link.key);
  }
  return linked;
}

// Returns those of the external transactions `pks`, which can be of any account, that nothing settles yet, by key: no
// link, and no decision that ignores them or makes them half of a pair.
Future<Map<String, ExternalTransaction>> openTransactions(FinanceDatabase db, Set<String> pks) async {
  if (pks.isEmpty) return const {};
  Map<String, ExternalMatchDecision> decisions = {
    for (ExternalMatchDecision d in await (db.select(db.externalMatchDecisions)
          ..where((d) => d.externalTransactionFk.isIn(pks)))
        .get())
      d.externalTransactionFk: d,
  };
  Map<String, ExternalMatch> linked = {
    for (ExternalMatch m in await (db.select(db.externalMatches)
          ..where((m) => m.externalTransactionFk.isIn(pks) & m.kind.equalsValue(ExternalMatchKind.autoLinked)))
        .get())
      m.externalTransactionFk: m,
  };
  Set<String> existing = await existingEntryKeys(db, {
    for (ExternalMatchDecision d in decisions.values)
      if (d.entryRef != null) entryKey(d.entryRef!),
    for (ExternalMatch m in linked.values)
      if (m.entryRef != null) entryKey(m.entryRef!),
  });
  decisions = openWithoutEntry(decisions, existing);
  for (ExternalMatchDecision d in [...decisions.values]) {
    if (namesCounterpart(d) && await counterpartOf(db, d.externalTransactionFk) == null) {
      decisions[d.externalTransactionFk] = withoutPair(d);
    }
  }
  bool isOpen(String pk) =>
      !decisionSettles(decisions[pk]) &&
      effectiveLink(decisions[pk], linked[pk], (ref) => existing.contains(entryKey(ref))) == null;
  return {
    for (ExternalTransaction x in await (db.select(db.externalTransactions)
          ..where((x) => x.externalTransactionPk.isIn(pks)))
        .get())
      if (x.status != ExternalRowStatus.voided && isOpen(x.externalTransactionPk)) x.externalTransactionPk: x,
  };
}

// The Cashcaval entries that a bank row links, which lists mark with a small link.
class LinkedEntries {
  const LinkedEntries(this.keys, {this.anyAccount = false});
  final Set<String> keys;
  // Whether there is an external account at all, so that a list can offer to filter by them.
  final bool anyAccount;

  bool contains(CashcavalEntryRef entry) => keys.contains(entryKey(entry));
}

// Emits the linked entries at once, and again when a link is made or removed. Listens to the links alone,
// so an edit of a transaction costs nothing: a list never shows an entry that was deleted. The query has a
// text of its own, because queries with the same text share the watch of the first one's tables.
Stream<LinkedEntries> watchLinkedEntries(FinanceDatabase db) => db
    .customSelect("SELECT 1 AS linked_entries",
        readsFrom: {db.externalMatches, db.externalMatchDecisions, db.externalAccounts})
    .watch()
    .asyncMap((_) async => LinkedEntries(
          await linkedEntryKeys(db, checkExisting: false),
          anyAccount: await (db.select(db.externalAccounts)..limit(1)).getSingleOrNull() != null,
        ))
    .distinct((a, b) => a.anyAccount == b.anyAccount && setEquals(a.keys, b.keys));

// Returns the keys of the Cashcaval accounts in `currency`, ignoring case. Only their transactions can
// move into an external account of that currency: a move keeps the number and not its value.
Future<Set<String>> walletsInCurrency(FinanceDatabase db, String currency) async => {
      for (TransactionWallet w in await db.select(db.wallets).get())
        if (w.currency?.toLowerCase() == currency.toLowerCase()) w.walletPk,
    };

// Returns the event and booking dates of the account's statement and bank rows of the last 12
// months that have both, for the learned posting delay.
Future<List<(DateTime, DateTime)>> postingDelayPairs(FinanceDatabase db, String accountPk) async {
  DateTime since = DateTime.now().subtract(const Duration(days: 365));
  $ExternalSourceRowsTable r = db.externalSourceRows;
  return [
    for (TypedResult row in await (db.selectOnly(r)
          ..addColumns([r.eventDate, r.bookingDate])
          ..where(r.externalAccountFk.equals(accountPk) &
              r.bookingDate.isNotNull() &
              r.eventDateFromBooking.equals(false) &
              r.eventDate.isBiggerOrEqualValue(since)))
        .get())
      (row.read(r.eventDate)!, row.read(r.bookingDate)!),
  ];
}

Future<int> postingDelayOf(FinanceDatabase db, ExternalAccount account) async => postingDelay(
    userDays: account.postingDelayDays,
    pairs: await postingDelayPairs(db, account.externalAccountPk));

// The kinds of source that never hold every transaction of a period, whatever their imports say: a
// payment that they lack, or that only they have, says nothing about the bank's own list.
const Set<ExternalSourceKind> _neverComplete = {
  ExternalSourceKind.notification,
  ExternalSourceKind.scan,
  ExternalSourceKind.manual,
};

// Returns the periods of the account's applied, complete imports with their source kinds. Leaves out
// notifications and scans.
Future<List<CompletePeriod>> completePeriodsOf(FinanceDatabase db, String accountPk) async {
  Map<String, ExternalSourceKind> kinds = {
    for (ExternalSource s in await db.externalAccountsDao.getSources(accountPk))
      s.externalSourcePk: s.kind,
  };
  return [
    for (ExternalImport i in await (db.select(db.externalImports)
          ..where((i) =>
              i.externalAccountFk.equals(accountPk) &
              i.complete.equals(true) &
              i.status.equalsValue(ExternalImportStatus.applied)))
        .get())
      if (kinds[i.externalSourceFk] != null && !_neverComplete.contains(kinds[i.externalSourceFk]))
        CompletePeriod(i.periodStart, i.periodEnd, kinds[i.externalSourceFk]!),
  ];
}

// Whether a statement row or a booked bank row confirms an external transaction.
bool confirmedByCompleteSource(ExternalTransaction x) {
  bool has(ExternalSourceKind kind) => x.sourceKinds & (1 << kind.index) != 0;
  return has(ExternalSourceKind.statement) ||
      (has(ExternalSourceKind.psd2) && x.status == ExternalRowStatus.booked);
}

// Whether only notifications or the user reported a payment, so nothing says yet that the bank booked it.
bool statusUnknown(ExternalTransaction x) =>
    x.sourceKinds &
        ~(1 << ExternalSourceKind.notification.index | 1 << ExternalSourceKind.manual.index) ==
    0;

// Whether only the user reported a payment.
bool typedOnly(ExternalTransaction x) => x.sourceKinds == 1 << ExternalSourceKind.manual.index;

// Whether the bank lists a payment as pending, in its feed or in its app. A payment that only
// notifications or the user reported isn't pending: neither tells its status.
bool pendingAtBank(ExternalTransaction x) =>
    x.status == ExternalRowStatus.pending && !statusUnknown(x);

class AccountLinkState {
  AccountLinkState({
    required this.account,
    required this.transactions,
    required this.matches,
    required this.decisions,
    required this.links,
    this.pairs = const {},
    required this.postingDelay,
    required this.posting,
  });

  final ExternalAccount account;
  // Every external transaction of the account, by key. One that the user deleted is voided here, so that everything that
  // reads the state leaves it out.
  final Map<String, ExternalTransaction> transactions;
  final Map<String, ExternalMatch> matches;
  // The user's decisions. One whose pair no longer holds, or whose entry is gone, counts as `rejected`.
  final Map<String, ExternalMatchDecision> decisions;
  // The effective link of each linked external transaction.
  final Map<String, EffectiveLink> links;
  // The other half of each payment and refund that cancel each other out (cancelledPairs.dart).
  final Map<String, String> pairs;
  final int postingDelay;
  // The posting state of each external transaction that has one other than none.
  final Map<String, PostingStatus> posting;

  // The external transactions linked to each entry key.
  late final Map<String, List<String>> externalsByEntry = () {
    Map<String, List<String>> result = {};
    links.forEach((pk, link) => result.putIfAbsent(link.key, () => []).add(pk));
    return result;
  }();

  // The external transactions that pay an entry, for every sum of them. One that is voided stays linked, but its payment
  // never happened.
  List<ExternalTransaction> paymentsOf(String entryKey) => [
        for (String pk in externalsByEntry[entryKey] ?? const <String>[])
          if (transactions[pk] case ExternalTransaction x when x.status != ExternalRowStatus.voided) x,
      ];

  bool isAwaiting(String externalTransactionPk) =>
      posting[externalTransactionPk]?.state == PostingState.awaiting;

  // The same state for a check or a queue that covers only some rows, such as those after a clean slate. A
  // pair with one half on each side doesn't hold: the balance that starts the check has only the payment.
  AccountLinkState withPairsWithin(bool Function(String externalTransactionPk) covers) {
    Set<String> apart = {
      for (MapEntry<String, String> p in pairs.entries)
        if (covers(p.key) != covers(p.value)) p.key,
    };
    if (apart.isEmpty) return this;
    return _with(
      decisions: {
        for (MapEntry<String, ExternalMatchDecision> d in decisions.entries)
          d.key: apart.contains(d.key) ? withoutPair(d.value) : d.value,
      },
      pairs: {
        for (MapEntry<String, String> p in pairs.entries)
          if (!apart.contains(p.key)) p.key: p.value,
      },
    );
  }

  // The same state with other matches, which change none of the links.
  AccountLinkState withMatches(Map<String, ExternalMatch> matches) => _with(matches: matches);

  AccountLinkState _with({
    Map<String, ExternalMatch>? matches,
    Map<String, ExternalMatchDecision>? decisions,
    Map<String, String>? pairs,
  }) =>
      AccountLinkState(
        account: account,
        transactions: transactions,
        matches: matches ?? this.matches,
        decisions: decisions ?? this.decisions,
        links: links,
        pairs: pairs ?? this.pairs,
        postingDelay: postingDelay,
        posting: posting,
      );
}

// Loads the link state of an account.
Future<AccountLinkState> loadLinkState(FinanceDatabase db, ExternalAccount account) async {
  String accountPk = account.externalAccountPk;
  Map<String, ExternalTransaction> transactions = {
    for (ExternalTransaction x in await (db.select(db.externalTransactions)
          ..where((x) => x.externalAccountFk.equals(accountPk)))
        .get())
      x.externalTransactionPk: x,
  };
  Map<String, ExternalMatch> matches = {
    for (ExternalMatch m in await (db.select(db.externalMatches)
          ..where((m) => m.externalAccountFk.equals(accountPk)))
        .get())
      m.externalTransactionFk: m,
  };
  Map<String, ExternalMatchDecision> decisions = {
    for (ExternalMatchDecision d in await (db.select(db.externalMatchDecisions)
          ..where((d) => d.externalAccountFk.equals(accountPk)))
        .get())
      d.externalTransactionFk: d,
  };
  transactions.updateAll((pk, x) =>
      isDeletedExternal(decisions[pk]) ? x.copyWith(status: ExternalRowStatus.voided) : x);
  Set<String> named = {
    for (ExternalMatch m in matches.values)
      if (m.entryRef != null) entryKey(m.entryRef!),
    for (ExternalMatchDecision d in decisions.values)
      if (d.entryRef != null) entryKey(d.entryRef!),
  };
  Set<String> existing = await existingEntryKeys(db, named);
  bool exists(CashcavalEntryRef ref) => existing.contains(entryKey(ref));
  Map<String, EffectiveLink> links = {};
  for (String pk in transactions.keys) {
    EffectiveLink? link = effectiveLink(decisions[pk], matches[pk], exists);
    if (link != null) links[pk] = link;
  }
  Map<String, String> pairs = !decisions.values.any(namesCounterpart)
      ? const {}
      : pairsThatHold(decisions, transactions, await pairUnitOf(db, account));
  decisions = openWithoutEntry(decisions, existing);
  decisions.updateAll(
      (pk, d) => namesCounterpart(d) && !pairs.containsKey(pk) ? withoutPair(d) : d);
  int delay = await postingDelayOf(db, account);
  List<CompletePeriod> periods = await completePeriodsOf(db, accountPk);
  Map<String, PostingStatus> posting = {};
  for (ExternalTransaction x in transactions.values) {
    if (x.status == ExternalRowStatus.voided) continue;
    PostingStatus status = postingStatus(
      eventDate: x.eventDate,
      delay: delay,
      confirmed: confirmedByCompleteSource(x),
      periods: periods,
    );
    if (status.state != PostingState.none) posting[x.externalTransactionPk] = status;
  }
  return AccountLinkState(
    account: account,
    transactions: transactions,
    matches: matches,
    decisions: decisions,
    links: links,
    pairs: pairs,
    postingDelay: delay,
    posting: posting,
  );
}

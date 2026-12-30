import 'package:budget/database/tables.dart';
import 'package:budget/database/transferLinks.dart' show transferSideKeys;
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/linkState.dart' show AccountLinkState;
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/matchRunner.dart' show matchEntriesOf, matchExternalOf;
import 'package:budget/struct/external/matching.dart';
import 'package:budget/struct/external/merge.dart' show dayGap;
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/settlement.dart' show namedOriginal;
import 'package:drift/drift.dart';

// The automatic links before a clean slate (docs/features/external-accounts.md §7.9.5). The match run gives the engine
// only the external transactions after the clean slate. For the older ones that nothing links yet, it then makes the
// links that pass 1 is sure of and that move no balance. It never proposes anything for them, and it takes no link away.

// Returns the links that a match run makes before the clean slate that applies, by external transaction. `after` and
// `outcomes` are what the engine got and found for the external transactions after it, which go first.
//
// The run follows every edit, so this looks for transactions of a fitting amount and day among what the balance check
// has read already. It reads more only when there are some.
Future<Map<String, MatchOutcome>> linksBeforeSlate(
  FinanceDatabase db,
  BalanceCheckData data,
  MatchInput after,
  Map<String, MatchOutcome> outcomes,
) async {
  BalanceLines lines = data.reconciler.lines;
  if (!after.account.autoLink || lines.beforeSlate.isEmpty) return const {};
  AccountLinkState state = data.linkState.withPairsWithin(lines.beforeSlate.contains);
  List<ExternalTransaction> open = [
    for (String pk in lines.beforeSlate)
      if (state.transactions[pk] case ExternalTransaction x
          when x.amount != null &&
              x.status != ExternalRowStatus.voided &&
              !state.links.containsKey(pk) &&
              !decisionSettles(state.decisions[pk]))
        x,
  ];
  // The newest clean slate first.
  List<BalanceRowInput> slates = [for (BalanceLine line in lines.lines.reversed) if (line.row.cleanSlate) line.row];
  // Whether the stretch that holds a row has a review. The user ignores the others, and nothing before a start without a
  // balance is ever reviewed.
  bool reviewed(ExternalTransaction x) {
    BalanceRowInput end =
        slates.takeWhile((slate) => lines.heldBySlates[slate.key]!.contains(x.externalTransactionPk)).last;
    return !end.startOnly && !end.ignoresBefore;
  }

  Set<String> linkable = {for (ExternalTransaction x in open) if (reviewed(x)) x.externalTransactionPk};
  if (linkable.isEmpty) return const {};
  // Every other row that waits may be the payment of the same transaction, and then nothing is sure.
  List<MatchExternal> waiting = [
    for (MatchExternal x in after.externals)
      if (x.amount != null && outcomes[x.pk]?.kind != ExternalMatchKind.autoLinked) x,
  ];

  int minorOf(double amount) => data.reconciler.minorOf(amount);
  Set<int> amounts = {
    for (ExternalTransaction x in open)
      if (linkable.contains(x.externalTransactionPk)) minorOf(x.amount!),
  };
  Map<int, List<DateTime>> days = {};
  for (var (double amount, DateTime day) in [
    for (ExternalTransaction x in open) (x.amount!, x.eventDate),
    for (MatchExternal x in waiting) (x.amount!, x.eventDate),
  ]) {
    if (amounts.contains(minorOf(amount))) days.putIfAbsent(minorOf(amount), () => []).add(day);
  }
  bool near(Iterable<DateTime> days, DateTime date) => days.any((day) => dayGap(day, date).abs() <= exactNearDays);

  // The free entries, each with its transactions in the account.
  Set<String> linkedAfter = {
    for (MatchOutcome o in outcomes.values)
      if (o.kind == ExternalMatchKind.autoLinked) o.entryKey!,
  };
  bool linkedHere(String key) =>
      linkedAfter.contains(key) || (state.externalsByEntry[key]?.any((pk) => !outcomes.containsKey(pk)) ?? false);
  Map<String, List<CashcavalRowInput>> free = {};
  for (CashcavalRowInput k in data.input.cashcaval) {
    if (k.paid && !k.correction) free.putIfAbsent(k.entryKey, () => []).add(k);
  }
  Map<String, double> lockedTotals = free.keys.any(_isComposite) ? await _lockedTotals(db) : const {};
  Map<String, int> fitting = {
    for (MapEntry<String, List<CashcavalRowInput>> e in free.entries)
      if (minorOf(lockedTotals[e.key] ?? e.value.fold<double>(0, (sum, k) => sum + k.amount)) case int total)
        if (near(days[total] ?? const [], e.value.first.date) && !linkedHere(e.key)) e.key: total,
  };
  if (fitting.isEmpty) return const {};
  Set<String> linkedElsewhere = await _linkedByOthers(db, data.account, fitting.keys);
  fitting.removeWhere((key, _) => linkedElsewhere.contains(key));
  Set<int> totals = fitting.values.toSet();
  // Also what may cancel one of them out: the refund of a payment has the opposite amount.
  List<ExternalTransaction> rows = [
    for (ExternalTransaction x in open)
      if (totals.contains(minorOf(x.amount!)) || totals.contains(-minorOf(x.amount!))) x,
  ];
  if (!rows.any((x) => linkable.contains(x.externalTransactionPk))) return const {};

  Set<String> sameOriginal = {
    for (String key in await _ofSameOriginal(db, data.account, rows, near))
      if (free.containsKey(key) && !fitting.containsKey(key) && !linkedHere(key)) key,
  };
  Set<String> candidates = {
    ...fitting.keys,
    ...sameOriginal.difference(await _linkedByOthers(db, data.account, sameOriginal)),
  };
  List<Transaction> transactions = await (db.select(db.transactions)
        ..where((t) => t.transactionPk.isIn([
              for (String key in candidates)
                for (CashcavalRowInput k in free[key]!) k.key,
            ])))
      .get();
  List<MatchEntry> entries = await matchEntriesOf(
    db,
    transactions,
    legKeys: transactions.any((t) => t.categoryFk == "0") ? await transferSideKeys(db) : const {},
  );
  Map<String, String> kindHints = await _kindHints(db, rows);
  Map<String, ExternalMatchDecision> decisions = {
    for (ExternalMatchDecision d in await (db.select(db.externalMatchDecisions)
          ..where((d) => d.externalTransactionFk.isIn([for (ExternalTransaction x in rows) x.externalTransactionPk])))
        .get())
      d.externalTransactionFk: d,
  };
  List<MatchExternal> externals = [
    for (ExternalTransaction x in rows)
      matchExternalOf(
        x,
        kindHint: kindHints[x.primaryRowFk],
        decision: decisions[x.externalTransactionPk],
        currency: data.account.currency,
        decimals: after.account.decimals,
      ),
  ];

  // The entries that the engine proposes for the rows after the clean slate stay theirs.
  Set<String> proposedAfter = {
    for (MatchOutcome o in outcomes.values) ...[?o.entryKey, ...?o.entryKeys],
  };
  // Whether each clean slate holds both sides of a pair, or neither. Only then does the link move neither the account's
  // balance nor what any clean slate lacks: without a link an entry counts by its own date, and with one by the row's
  // (§7.9.5).
  bool onOneSide(MatchExternal x, MatchEntry e) => slates.every((slate) =>
      free[e.key]!.every((k) => slate.includes(k.date) == lines.heldBySlates[slate.key]!.contains(x.pk)));
  return automaticLinks(
    MatchInput(
      account: after.account,
      externals: [for (MatchExternal x in externals) if (linkable.contains(x.pk)) x],
      entries: entries,
    ),
    rivals: [
      for (MatchExternal x in externals) if (!linkable.contains(x.pk)) x,
      for (MatchExternal x in waiting) if (totals.contains(minorOf(x.amount!))) x,
    ],
    // The bank's amount settles a payment in another currency, so the user decides about those.
    allowed: (x, e) => e.originalCurrency == null && !proposedAfter.contains(e.key) && onOneSide(x, e),
  );
}

// Returns those of the entry `keys` that an external transaction of another account links.
Future<Set<String>> _linkedByOthers(FinanceDatabase db, ExternalAccount account, Iterable<String> keys) async {
  if (keys.isEmpty) return const {};
  List<CashcavalEntryRef> refs = [for (String key in keys) entryRefOfKey(key)];
  $ExternalMatchDecisionsTable d = db.externalMatchDecisions;
  $ExternalMatchesTable m = db.externalMatches;
  return {
    for (TypedResult row in await (db.selectOnly(d)
          ..addColumns([d.entryRef])
          ..where(d.kind.isInValues([ExternalDecisionKind.confirmed, ExternalDecisionKind.created]) &
              d.externalAccountFk.equals(account.externalAccountPk).not() &
              d.entryRef.isInValues(refs)))
        .get())
      row.read(d.entryRef)!,
    for (TypedResult row in await (db.selectOnly(m)
          ..addColumns([m.entryRef])
          ..where(m.kind.equalsValue(ExternalMatchKind.autoLinked) &
              m.externalAccountFk.equals(account.externalAccountPk).not() &
              m.entryRef.isInValues(refs)))
        .get())
      row.read(m.entryRef)!,
  };
}

bool _isComposite(String entryKey) => entryRefOfKey(entryKey).compositePk != null;

// Returns the totals of the composites that have one of their own, by entry key. The others come to their items.
Future<Map<String, double>> _lockedTotals(FinanceDatabase db) async {
  $CompositeTransactionsTable c = db.compositeTransactions;
  return {
    for (TypedResult row
        in await (db.selectOnly(c)..addColumns([c.compositePk, c.total])..where(c.total.isNotNull())).get())
      "c:" + row.read(c.compositePk)!: row.read(c.total)!,
  };
}

// Returns the kind hints of the primary source rows of external transactions, by the source row's key.
Future<Map<String, String>> _kindHints(FinanceDatabase db, List<ExternalTransaction> rows) async {
  $ExternalSourceRowsTable r = db.externalSourceRows;
  return {
    for (TypedResult row in await (db.selectOnly(r)
          ..addColumns([r.externalSourceRowPk, r.kindHint])
          ..where(r.kindHint.isNotNull() &
              r.externalSourceRowPk.isIn([for (ExternalTransaction x in rows) x.primaryRowFk])))
        .get())
      row.read(r.externalSourceRowPk)!: row.read(r.kindHint)!,
  };
}

// Returns the entries of the account in a currency that one of `rows`, a payment of those days, names as its original
// one. They are as likely as an entry with the row's amount in the account's currency.
Future<Set<String>> _ofSameOriginal(
  FinanceDatabase db,
  ExternalAccount account,
  List<ExternalTransaction> rows,
  bool Function(Iterable<DateTime> days, DateTime date) near,
) async {
  Map<String, List<DateTime>> days = {};
  for (ExternalTransaction x in rows) {
    if (namedOriginal(x, account.currency) case ({double amount, String currency}) original) {
      days.putIfAbsent(original.currency, () => []).add(x.eventDate);
    }
  }
  if (days.isEmpty) return const {};
  $TransactionsTable t = db.transactions;
  return {
    for (TypedResult row in await (db.selectOnly(t)
          ..addColumns([t.transactionPk, t.compositeFk, t.dateCreated, t.originalCurrency])
          ..where(t.walletFk.equals(account.walletFk) & t.originalAmount.isNotNull()))
        .get())
      if (near(days[row.read(t.originalCurrency)] ?? const [], row.read(t.dateCreated)!))
        row.read(t.compositeFk) == null ? "t:" + row.read(t.transactionPk)! : "c:" + row.read(t.compositeFk)!,
  };
}

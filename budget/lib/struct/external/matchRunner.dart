import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/database/transferLinks.dart' show transferSideKeys;
import 'package:budget/struct/compositeCurrency.dart' show currencyOfItems;
import 'package:budget/struct/compositeTransactions.dart'
    show CashcavalEntryRef, PurchasePart, isIncomeAsWhole, purchaseNamesOfLegs, purchaseParts;
import 'package:budget/struct/databaseErrors.dart';
import 'package:budget/struct/databaseGlobal.dart' show database;
import 'package:budget/struct/external/backgroundReads.dart';
import 'package:budget/struct/external/cancelledPairs.dart' show namesCounterpart, pairableEntries;
import 'package:budget/struct/external/cleanSlates.dart';
import 'package:budget/struct/external/entryCallbacks.dart';
import 'package:budget/struct/external/entryNet.dart' show linkedParts;
import 'package:budget/struct/external/linkState.dart'
    show AccountLinkState, existingEntryKeys, loadLinkState, openWithoutEntry;
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/matching.dart';
import 'package:budget/struct/external/postingDelay.dart' show longestPostingDelay;
import 'package:budget/struct/external/recordedReads.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/refundPurchases.dart';
import 'package:budget/struct/external/settlement.dart';
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/struct/external/slateLinks.dart';
import 'package:budget/struct/external/slateStretch.dart';
import 'package:budget/struct/external/statementRates.dart';
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show compute;

// Runs the matching engine against the database (docs/features/external-accounts.md §7.4.5): loads
// an account's inputs, runs the passes, and writes only the match rows that changed. Runs after an
// import or a consolidation, after a sync, after a decision, and, debounced by 2 seconds, after
// changes to Cashcaval transactions, composites and external rows.

// Runs with more external transactions than this go to an isolate.
const int matchingIsolateThreshold = 400;

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

// The entry keys that some external transaction links, through a decision or an automatic match,
// in any account.
Future<Set<String>> linkedEntryKeys(FinanceDatabase db, {String? exceptAccountPk}) async {
  Set<String> keys = {};
  for (ExternalMatchDecision d in await db.select(db.externalMatchDecisions).get()) {
    if (d.entryRef == null) continue;
    if (d.kind == ExternalDecisionKind.confirmed || d.kind == ExternalDecisionKind.created) {
      keys.add(entryKey(d.entryRef!));
    }
  }
  for (ExternalMatch m in await (db.select(db.externalMatches)
        ..where((m) => m.kind.equalsValue(ExternalMatchKind.autoLinked)))
      .get()) {
    if (m.entryRef != null && m.externalAccountFk != exceptAccountPk) keys.add(entryKey(m.entryRef!));
  }
  return keys;
}

// Builds the engine's entries from the transactions of some wallets: one per plain transaction and
// one per composite, with its total. `linked` has the fees and what came back of each (linkedParts).
Future<List<MatchEntry>> matchEntriesOf(
  FinanceDatabase db,
  List<Transaction> rows, {
  required Set<String> legKeys,
  Map<String, List<(String, double)>> linked = const {},
}) async {
  List<MatchEntry> entries = [];
  Map<String, PurchasePart> parts = legKeys.isEmpty ? const {} : await purchaseParts(db);
  Map<String, List<Transaction>> byComposite = {};
  for (Transaction t in rows) {
    if (isSlateCorrection(t.transactionPk)) continue;
    if (t.compositeFk != null) {
      byComposite.putIfAbsent(t.compositeFk!, () => []).add(t);
      continue;
    }
    if (t.categoryFk == "0" && !legKeys.contains(t.transactionPk)) continue;
    entries.add(MatchEntry(
      key: "t:" + t.transactionPk,
      walletPk: t.walletFk,
      date: t.dateCreated,
      total: t.amount,
      // The bank names the shop on the part that this account paid.
      name: t.name.trim() == "" ? parts[t.transactionPk]?.name ?? "" : t.name,
      note: t.note,
      originalAmount: t.originalAmount,
      originalCurrency: t.originalCurrency,
      estimated: hasEstimatedAmount(t),
      fromBank: isBankSource(t.amountSource),
      linked: linked["t:" + t.transactionPk] ?? const [],
      purchaseWalletPks: parts[t.transactionPk]?.walletPks ?? const {},
    ));
  }
  if (byComposite.isNotEmpty) {
    Map<String, CompositeTransaction> headers = {
      for (CompositeTransaction c in await (db.select(db.compositeTransactions)
            ..where((c) => c.compositePk.isIn(byComposite.keys)))
          .get())
        c.compositePk: c,
    };
    // A composite's total counts every item, also those outside the loaded rows.
    Map<String, List<Transaction>> allItems = {};
    for (Transaction t in await (db.select(db.transactions)
          ..where((t) => t.compositeFk.isIn(byComposite.keys)))
        .get()) {
      allItems.putIfAbsent(t.compositeFk!, () => []).add(t);
    }
    for (MapEntry<String, List<Transaction>> entry in byComposite.entries) {
      CompositeTransaction? header = headers[entry.key];
      if (header == null) continue;
      List<Transaction> items = allItems[entry.key] ?? entry.value;
      TransactionCurrency? currency = currencyOfItems(items);
      double total = header.total ?? items.fold(0.0, (s, t) => s + t.amount);
      entries.add(MatchEntry(
        key: "c:" + entry.key,
        walletPk: items.first.walletFk,
        date: items.first.dateCreated,
        total: total,
        name: header.name,
        note: header.note,
        composite: true,
        originalAmount: currency?.originalAmount,
        originalCurrency: currency?.originalCurrency,
        estimated: isEstimateSource(currency?.source),
        fromBank: isBankSource(currency?.source),
        income: isIncomeAsWhole(total, items),
        linked: linked["c:" + entry.key] ?? const [],
      ));
    }
  }
  return entries;
}

// Returns an external transaction as the engine sees it. The group reference and the kind hint are those of its primary
// source row, `decision` is the stored one, and `currency` the external account's.
MatchExternal matchExternalOf(
  ExternalTransaction x, {
  String? groupRef,
  required String? kindHint,
  required ExternalMatchDecision? decision,
  required String currency,
  required int decimals,
}) {
  ({double amount, String currency})? original = namedOriginal(x, currency);
  return MatchExternal(
    pk: x.externalTransactionPk,
    eventDate: x.eventDate,
    timeKnown: x.eventTimeKnown,
    amount: x.amount,
    bookingDate: x.bookingDate,
    displayName: x.displayName,
    counterparty: x.counterparty,
    note: x.note,
    merchantKey: x.merchantKey,
    groupRef: groupRef,
    kindHint: kindHint,
    originalAmount: original?.amount,
    originalCurrency: original?.currency,
    estimate: switch (x.amount == null ? estimateOf(x, currency) : null) {
      double worth => roundAmount(worth, decimals),
      null => null,
    },
    rejected: {...?decision?.rejectedEntryRefs},
    // Only the user ends a pair, so no link takes its place by itself.
    suggestOnly: namesCounterpart(decision),
  );
}

// What one run of an account changed.
class MatchRunResult {
  const MatchRunResult({required this.writes, required this.changedExternals});
  final int writes;
  final Set<String> changedExternals;
}

// Loads the inputs of one account. Returns null when the account or its wallet is gone. Leaves out the
// external transactions that the account's clean slate holds, for which `linksBeforeSlate` looks; `balances` is its
// balance check when the caller has it. `only` limits the search to some external transactions, for which the engine
// then proposes and never links.
Future<MatchInput?> loadMatchInput(
  FinanceDatabase db,
  String accountPk, {
  DateTime? now,
  BalanceCheckData? balances,
  Set<String>? only,
}) async {
  DateTime today = _day(now ?? DateTime.now());
  ExternalAccount? account = await db.externalAccountsDao.getAccount(accountPk);
  if (account == null) return null;
  TransactionWallet? wallet = await db.getWalletInstanceOrNull(account.walletFk);
  if (wallet == null) return null;
  balances ??= await loadBalanceCheck(db, account, now: now);
  Set<String> beforeSlate = balances.reconciler.lines.beforeSlate;
  BalanceRowInput? slate = balances.input.slate;
  bool leftOut(String pk) => beforeSlate.contains(pk) || !(only?.contains(pk) ?? true);

  Map<String, ExternalMatchDecision> decisions = {
    for (ExternalMatchDecision d in await (db.select(db.externalMatchDecisions)
          ..where((d) => d.externalAccountFk.equals(accountPk)))
        .get())
      d.externalTransactionFk: d,
  };
  // The decisions of pairs that no longer hold settle nothing.
  AccountLinkState state = balances.linkState.withPairsWithin((pk) => !leftOut(pk));
  bool settled(String pk) => decisionSettles(state.decisions[pk]);
  List<ExternalTransaction> all = await (db.select(db.externalTransactions)
        ..where((x) => x.externalAccountFk.equals(accountPk)))
      .get();
  Map<String, ExternalSourceRow> primary = await _primaryRows(db, all);
  MatchExternal externalOf(ExternalTransaction x) => matchExternalOf(
        x,
        groupRef: primary[x.primaryRowFk]?.groupRef,
        kindHint: primary[x.primaryRowFk]?.kindHint,
        decision: decisions[x.externalTransactionPk],
        currency: account.currency,
        decimals: wallet.decimals,
      );
  List<MatchExternal> externals = [
    for (ExternalTransaction x in all)
      if (x.status != ExternalRowStatus.voided &&
          !leftOut(x.externalTransactionPk) &&
          !settled(x.externalTransactionPk))
        externalOf(x),
  ];
  Map<String, MatchPrevious> previous = {
    for (ExternalMatch m in await (db.select(db.externalMatches)
          ..where((m) => m.externalAccountFk.equals(accountPk)))
        .get())
      m.externalTransactionFk: MatchPrevious(
        kind: m.kind,
        entryKey: m.entryRef == null ? null : entryKey(m.entryRef!),
      ),
  };
  MatchAccount matchAccount = MatchAccount(
    pk: accountPk,
    walletPk: wallet.walletPk,
    currency: wallet.currency ?? account.currency,
    autoLink: account.autoLink && only == null,
    decimals: wallet.decimals,
  );
  if (externals.isEmpty) {
    return MatchInput(account: matchAccount, externals: [], entries: [], previous: previous);
  }

  DateTime earliest = externals.map((x) => x.eventDate).reduce((a, b) => a.isBefore(b) ? a : b);
  DateTime latest = externals.map((x) => x.eventDate).reduce((a, b) => a.isAfter(b) ? a : b);
  DateTime from = _day(earliest).subtract(const Duration(days: exactFarDays));
  if (slate != null) {
    DateTime floor = _day(slate.time).subtract(const Duration(days: exactFarDays));
    if (from.isBefore(floor)) from = floor;
  }
  DateTime to = _day(latest).add(const Duration(days: exactFarDays + 1));
  DateTime tomorrowEnd = today.add(const Duration(days: 2));
  if (to.isAfter(tomorrowEnd)) to = tomorrowEnd;

  // Cashcaval entries that other external transactions link stay out; this account's automatic links
  // go through pass 0 instead, apart from those of the rows left out, which keep their entries.
  Set<String> linked = await linkedEntryKeys(db, exceptAccountPk: accountPk);
  for (MapEntry<String, EffectiveLink> link in balances.linkState.links.entries) {
    if (leftOut(link.key)) linked.add(link.value.key);
  }
  for (MapEntry<String, ExternalMatchDecision> d in decisions.entries) {
    if (d.value.entryRef != null &&
        (d.value.kind == ExternalDecisionKind.confirmed ||
            d.value.kind == ExternalDecisionKind.created)) {
      linked.add(entryKey(d.value.entryRef!));
    }
  }

  // Cashew saves ordinary transactions with skipPaid set, so paid alone decides.
  List<Transaction> qualifying = await (db.select(db.transactions)
        ..where((t) =>
            t.paid.equals(true) &
            t.dateCreated.isBiggerOrEqualValue(from) &
            t.dateCreated.isSmallerThanValue(to)))
      .get();
  // The fees and what came back, without those that have a bank row of their own.
  Map<String, List<(String, double)>> parts = {
    for (MapEntry<String, List<(String, double)>> e in (await linkedParts(db, wallet.walletPk)).entries)
      e.key: [
        for ((String, double) part in e.value)
          if (!linked.contains(part.$1)) part,
      ],
  };
  List<MatchEntry> allEntries =
      await matchEntriesOf(db, qualifying, legKeys: await transferSideKeys(db), linked: parts);
  linked.addAll(_inNetRows(allEntries, balances.linkState));
  Map<String, String> currencyOfWallet = {
    for (TransactionWallet w in await db.getAllWallets()) w.walletPk: w.currency ?? "",
  };
  List<MatchEntry> entries = [
    for (MatchEntry e in allEntries)
      if (e.walletPk == wallet.walletPk && !linked.contains(e.key)) e,
  ];
  // The entries that wait for the bank: everything linked to them has no amount in the account's currency.
  AccountLinkState linksBefore = balances.linkState;
  List<MatchEntry> openEntries = [
    for (MatchEntry e in allEntries)
      if (e.walletPk == wallet.walletPk)
        if (linksBefore.externalsByEntry[e.key] case List<String> pks
            when pks.every((pk) => linksBefore.transactions[pk]?.amount == null))
          e,
  ];
  Set<String> amounts = {
    for (MatchExternal x in externals)
      if (x.amount != null) x.amount!.toStringAsFixed(wallet.decimals),
  };
  List<MatchEntry> otherEntries = [
    for (MatchEntry e in allEntries)
      if (e.walletPk != wallet.walletPk &&
          currencyOfWallet[e.walletPk] == matchAccount.currency &&
          !linked.contains(e.key) &&
          !e.purchaseWalletPks.contains(wallet.walletPk) &&
          amounts.contains(e.total.toStringAsFixed(wallet.decimals)))
        e,
  ];

  // The due date may still lie ahead: a bill can be paid before it.
  DateTime dueTo = _day(latest).add(const Duration(days: markPaidDays + 1));
  List<Transaction> waiting = [
    for (Transaction t in await (db.select(db.transactions)
          ..where((t) =>
              t.walletFk.equals(wallet.walletPk) &
              t.paid.equals(false) &
              t.type.isNotNull() &
              t.dateCreated.isBiggerOrEqualValue(from) &
              t.dateCreated.isSmallerThanValue(dueTo)))
        .get())
      if (isPendingEntry(t)) t,
  ];
  // A composite waits as one entry with its total.
  List<MatchEntry> composites = await matchEntriesOf(
    db,
    [for (Transaction t in waiting) if (t.compositeFk != null) t],
    legKeys: const {},
  );
  Map<String, String> purchases = await purchaseNamesOfLegs(db, legPks: {
    for (Transaction t in waiting)
      if (t.compositeFk == null && t.categoryFk == "0" && t.name.trim() == "") t.transactionPk,
  });
  List<MatchDue> dues = [
    for (MatchEntry e in composites)
      if (!linked.contains(e.key))
        MatchDue(
          key: e.key,
          walletPk: e.walletPk,
          date: e.date,
          amount: e.total,
          name: e.name,
          originalAmount: e.originalAmount,
          originalCurrency: e.originalCurrency,
          estimated: e.estimated,
          income: e.income,
        ),
    for (Transaction t in waiting)
      if (t.compositeFk == null && !linked.contains("t:" + t.transactionPk))
        MatchDue(
          key: "t:" + t.transactionPk,
          walletPk: t.walletFk,
          date: t.dateCreated,
          amount: t.amount,
          name: purchases[t.transactionPk] ?? t.name,
          originalAmount: t.originalAmount,
          originalCurrency: t.originalCurrency,
          estimated: hasEstimatedAmount(t),
          transfer: t.categoryFk == "0",
          income: t.income,
        ),
  ];

  // The payments that a refund near them may cancel out although a transaction is linked to them.
  bool mayBeCancelled(ExternalTransaction x) =>
      (x.amount ?? 0) < 0 &&
      x.status != ExternalRowStatus.voided &&
      !leftOut(x.externalTransactionPk) &&
      externals.any((refund) =>
          refund.amount != null &&
          (refund.amount! + x.amount!).abs() < 0.005 &&
          refund.eventDate.difference(x.eventDate).inDays.abs() <= pairDays);
  List<ExternalTransaction> cancellable = [
    for (ExternalTransaction x in all)
      if (state.links.containsKey(x.externalTransactionPk) && mayBeCancelled(x)) x,
  ];
  Set<String> pairable = await pairableEntries(
      db, state, [for (ExternalTransaction x in cancellable) state.links[x.externalTransactionPk]!.key]);
  List<MatchLinkedPayment> linkedPayments = [
    for (ExternalTransaction x in cancellable)
      if (state.links[x.externalTransactionPk] case EffectiveLink link
          when settled(x.externalTransactionPk) && pairable.contains(link.key))
        MatchLinkedPayment(externalOf(x), link.key),
  ];

  List<MatchOtherExternal> otherExternals = [];
  for (ExternalAccount other in await db.externalAccountsDao.getAccounts()) {
    if (other.externalAccountPk == accountPk) continue;
    Map<String, ExternalMatchDecision> otherDecisions = {
      for (ExternalMatchDecision d in await (db.select(db.externalMatchDecisions)
            ..where((d) => d.externalAccountFk.equals(other.externalAccountPk)))
          .get())
        d.externalTransactionFk: d,
    };
    otherDecisions = openWithoutEntry(
      otherDecisions,
      await existingEntryKeys(db, {
        for (ExternalMatchDecision d in otherDecisions.values)
          if (d.entryRef != null) entryKey(d.entryRef!),
      }),
    );
    // Linked automatically, or half of a payment and its refund.
    Set<String> autoLinked = {
      for (ExternalMatch m in await (db.select(db.externalMatches)
            ..where((m) =>
                m.externalAccountFk.equals(other.externalAccountPk) &
                m.kind.isInValues([ExternalMatchKind.autoLinked, ExternalMatchKind.pairSuggested])))
          .get())
        m.externalTransactionFk,
    };
    List<ExternalTransaction> candidates = await (db.select(db.externalTransactions)
          ..where((o) =>
              o.externalAccountFk.equals(other.externalAccountPk) &
              o.amount.isNotNull() &
              o.eventDate.isBiggerOrEqualValue(from) &
              o.eventDate.isSmallerThanValue(to)))
        .get();
    Map<String, ExternalSourceRow> otherPrimary = await _primaryRows(db, candidates);
    List<MatchOtherExternal> open = [
      for (ExternalTransaction o in candidates)
        if (o.status != ExternalRowStatus.voided &&
            !decisionSettles(otherDecisions[o.externalTransactionPk]) &&
            !autoLinked.contains(o.externalTransactionPk))
          MatchOtherExternal(
            pk: o.externalTransactionPk,
            accountPk: other.externalAccountPk,
            currency: other.currency,
            eventDate: o.eventDate,
            amount: o.amount!,
            kindHint: otherPrimary[o.primaryRowFk]?.kindHint,
          ),
    ];
    // The review of a stretch before a clean slate also looks at what the other accounts had by then.
    if (only == null) open = await _afterOwnSlate(db, other, matchAccount, externals, open);
    otherExternals.addAll(open);
  }

  Map<String, ExternalMatch> matches = {
    for (ExternalMatch m in await (db.select(db.externalMatches)
          ..where((m) => m.externalAccountFk.equals(accountPk)))
        .get())
      m.externalTransactionFk: m,
  };
  DateTime debitsFrom = from.subtract(const Duration(days: refundDays));
  List<MatchPastDebit> pastDebits = [];
  for (ExternalTransaction x in all) {
    if ((x.amount ?? 0) >= 0 || (x.merchantKey ?? "").isEmpty || x.eventDate.isBefore(debitsFrom)) {
      continue;
    }
    EffectiveLink? link = effectiveLink(
        decisions[x.externalTransactionPk], matches[x.externalTransactionPk], (_) => true);
    if (link == null) continue;
    pastDebits.add(MatchPastDebit(
      merchantKey: x.merchantKey!,
      eventDate: x.eventDate,
      amount: x.amount!,
      entryKey: link.key,
      originalAmount: namedOriginal(x, account.currency)?.amount,
      originalCurrency: namedOriginal(x, account.currency)?.currency,
    ));
  }

  return MatchInput(
    account: matchAccount,
    externals: externals,
    entries: entries,
    otherEntries: otherEntries,
    openEntries: openEntries,
    dues: dues,
    otherExternals: otherExternals,
    pastDebits: pastDebits,
    purchases: await purchasesToGiveBack(db, matchAccount, externals, currencies: currencyOfWallet),
    linkedPayments: linkedPayments,
    pairableEntries: pairable,
    previous: previous,
  );
}

// Returns the fees and what came back that are in the bank rows of their entry already: those rows add up to its net
// (entryNet.dart) and not to its total.
Set<String> _inNetRows(List<MatchEntry> entries, AccountLinkState links) {
  Set<String> found = {};
  for (MatchEntry e in entries) {
    List<ExternalTransaction> rows = links.paymentsOf(e.key);
    if (e.linked.isEmpty || rows.isEmpty) continue;
    double sum = 0;
    double net = e.total;
    for (ExternalTransaction x in rows) sum += x.amount ?? double.nan;
    for ((String, double) part in e.linked) {
      if (!links.externalsByEntry.containsKey(part.$1)) net += part.$2;
    }
    // A row without an amount makes both comparisons false.
    if ((sum - e.total).abs() >= 0.005 && (sum - net).abs() < 0.005) found.addAll(wholeParts(e));
  }
  return found.difference(links.externalsByEntry.keys.toSet());
}

// Leaves out those of `rows` that the clean slate of `other`, their account, holds, since nothing asks about them there.
// Only the balance check of `other` tells which ones those are. It takes long, so it is loaded only when a row that can
// be one transfer with one of `externals` is old enough.
Future<List<MatchOtherExternal>> _afterOwnSlate(FinanceDatabase db, ExternalAccount other, MatchAccount account,
    List<MatchExternal> externals, List<MatchOtherExternal> rows) async {
  ExternalBalance? slate = await (db.select(db.externalBalances)
        ..where((b) => b.externalAccountFk.equals(other.externalAccountPk) & b.cleanSlate.equals(true))
        ..orderBy([(b) => OrderingTerm.desc(b.referenceDate)])
        ..limit(1))
      .getSingleOrNull();
  if (slate == null) return rows;
  // A payment that the bank booked shortly after the clean slate can still belong before it.
  DateTime until =
      _day(slate.referenceDate).add(Duration(days: (other.postingDelayDays ?? longestPostingDelay) + 1));
  bool asks(MatchOtherExternal o) =>
      !o.eventDate.isAfter(until) && externals.any((x) => transferGap(account, x, o) != null);
  if (!rows.any(asks)) return rows;
  Set<String> held = await rowsBeforeSlate(db, other);
  return [
    for (MatchOtherExternal o in rows)
      if (!held.contains(o.pk)) o,
  ];
}

// Returns the primary source rows of external transactions, by key. Their kind hint and group
// reference stand for the external transaction.
Future<Map<String, ExternalSourceRow>> _primaryRows(
    FinanceDatabase db, List<ExternalTransaction> transactions) async {
  List<String> pks = [for (ExternalTransaction x in transactions) x.primaryRowFk];
  Map<String, ExternalSourceRow> rows = {};
  for (int i = 0; i < pks.length; i += 500) {
    List<String> chunk = pks.sublist(i, i + 500 > pks.length ? pks.length : i + 500);
    for (ExternalSourceRow r in await (db.select(db.externalSourceRows)
          ..where((r) => r.externalSourceRowPk.isIn(chunk)))
        .get()) {
      rows[r.externalSourceRowPk] = r;
    }
  }
  return rows;
}

ExternalMatchesCompanion _companionOf(
    String accountPk, String externalPk, MatchOutcome outcome, DateTime now) {
  return ExternalMatchesCompanion(
    externalTransactionFk: Value(externalPk),
    externalAccountFk: Value(accountPk),
    kind: Value(outcome.kind),
    entryRef: Value(outcome.entryKey == null ? null : entryRefOfKey(outcome.entryKey!)),
    entryRefs: Value(outcome.entryKeys),
    groupId: Value(outcome.groupId),
    pass: Value(outcome.pass),
    cost: Value(outcome.cost),
    reason: Value(outcome.reason),
    dateTimeModified: Value(now),
  );
}

MatchOutcome _outcomeOf(ExternalMatch m) => MatchOutcome(
      kind: m.kind,
      entryKey: m.entryRef == null ? null : entryKey(m.entryRef!),
      entryKeys: m.entryRefs,
      groupId: m.groupId,
      pass: m.pass,
      cost: m.cost,
      reason: m.reason,
    );

// Runs the engine, for many external transactions on a background isolate. On the web, compute runs in place.
Future<Map<String, MatchOutcome>> _run(MatchInput input) async =>
    input.externals.length > matchingIsolateThreshold
        ? await compute(runMatching, input)
        : runMatching(input);

// Returns what the engine proposes for the external transactions of a stretch before a clean slate that
// nothing links yet, by their keys. Writes nothing: of these rows, the match run links the sure ones, and the user
// decides about the others.
Future<Map<String, ExternalMatch>> proposalsFor(FinanceDatabase db, SlateStretch stretch) async {
  String accountPk = stretch.data.account.externalAccountPk;
  MatchInput? input = await loadMatchInput(
    db,
    accountPk,
    balances: stretch.data,
    only: stretch.rows.difference(stretch.data.linkState.links.keys.toSet()),
  );
  if (input == null) return const {};
  return {
    for (MapEntry<String, MatchOutcome> o in (await _run(input)).entries)
      if (o.value.kind.isSuggestion)
        o.key: ExternalMatch(
          externalTransactionFk: o.key,
          externalAccountFk: accountPk,
          kind: o.value.kind,
          entryRef: o.value.entryKey == null ? null : entryRefOfKey(o.value.entryKey!),
          entryRefs: o.value.entryKeys,
          groupId: o.value.groupId,
          pass: o.value.pass,
          cost: o.value.cost,
          reason: o.value.reason,
        ),
  };
}

// What the engine finds for an account, before anything is written.
class _MatchPlan {
  const _MatchPlan({
    required this.account,
    required this.balances,
    required this.changed,
    required this.unlinked,
  });
  final ExternalAccount account;
  final BalanceCheckData balances;
  // The outcomes that differ from the stored matches, by external transaction.
  final Map<String, MatchOutcome> changed;
  // The entries that lose their automatic link.
  final List<CashcavalEntryRef> unlinked;

  // Whether a clean slate has a balance, which only a balance correction makes Cashcaval's account agree with.
  bool get correctsSlates => balances.input.balances.any((b) => b.cleanSlate && !b.startOnly);
}

// Loads what an account's run needs and runs the engine. Returns null when the account or its wallet is gone.
Future<_MatchPlan?> _planOf(FinanceDatabase db, String accountPk, DateTime? now) async {
  ExternalAccount? account = await db.externalAccountsDao.getAccount(accountPk);
  if (account == null) return null;
  BalanceCheckData balances = await loadBalanceCheck(db, account, now: now);
  MatchInput? input = await loadMatchInput(db, accountPk, now: now, balances: balances);
  if (input == null) return null;
  Set<String> beforeSlate = balances.reconciler.lines.beforeSlate;
  Map<String, MatchOutcome> outcomes = await _run(input);
  Map<String, MatchOutcome> older = await linksBeforeSlate(db, balances, input, outcomes);
  Map<String, ExternalMatch> stored = {
    for (ExternalMatch m in await (db.select(db.externalMatches)
          ..where((m) => m.externalAccountFk.equals(accountPk)))
        .get())
      m.externalTransactionFk: m,
  };
  Set<String> inInput = {for (MatchExternal x in input.externals) x.pk};
  Set<String> settled = {
    for (ExternalMatchDecision d in await (db.select(db.externalMatchDecisions)
          ..where((d) => d.externalAccountFk.equals(accountPk)))
        .get())
      if (decisionSettles(d)) d.externalTransactionFk,
  };
  // Rows the engine no longer looks at, because they are voided, lose their proposal; rows with a decision
  // that settles them keep theirs, so Matched can still show when they were linked. So do the rows before the
  // clean slate without a new link, except for a transfer: the other account would go on asking about it.
  for (MapEntry<String, ExternalMatch> m in stored.entries) {
    bool keeps = beforeSlate.contains(m.key)
        ? m.value.kind != ExternalMatchKind.transferSuggested
        : settled.contains(m.key);
    if (!inInput.contains(m.key) && !keeps && m.value.kind != ExternalMatchKind.none) {
      outcomes[m.key] = MatchOutcome.none;
    }
  }
  outcomes.addAll(older);
  Map<String, MatchOutcome> changed = {
    for (MapEntry<String, MatchOutcome> o in outcomes.entries)
      if (stored[o.key] case ExternalMatch? current
          when current == null ? o.value.kind != ExternalMatchKind.none : _outcomeOf(current) != o.value)
        o.key: o.value,
  };
  return _MatchPlan(
    account: account,
    balances: balances,
    changed: changed,
    unlinked: [
      for (MapEntry<String, MatchOutcome> o in changed.entries)
        if (stored[o.key] case ExternalMatch(kind: ExternalMatchKind.autoLinked, entryRef: CashcavalEntryRef entry)
            when !settled.contains(o.key) &&
                (o.value.kind != ExternalMatchKind.autoLinked || o.value.entryKey != entryKey(entry)))
          entry,
    ],
  );
}

// Brings what follows from an account's links up to date: the statement rates of its entries, the payments in another
// currency that the bank's amount settles, and the balance corrections of the clean slates. `links` and `balances` are
// those of the account when the caller has them. Returns how many payments and corrections it wrote.
Future<int> _followLinks(
  FinanceDatabase db,
  ExternalAccount account, {
  required bool correctsSlates,
  AccountLinkState? links,
  BalanceCheckData? balances,
  DateTime? now,
  Set<String> correcting = const {},
}) async {
  // Every linked row with amounts from a statement, a booked bank row or an API keeps its entry's rate in step, also
  // after an import changed those amounts.
  for (ExternalTransaction x in await (db.select(db.externalTransactions)
        ..where((x) =>
            x.externalAccountFk.equals(account.externalAccountPk) & x.originalAmount.isNotNull()))
      .get()) {
    if (statementAmountsOf(x) != null) await syncStatementRate(db, x.externalTransactionPk);
  }
  links ??= await loadLinkState(db, account);
  int settled = await settlePayments(db, links);
  if (!correctsSlates) return settled + await writeSlateCorrections(db, null);
  // The links decide which entries a clean slate holds, so the corrections come after them.
  if (balances == null || settled > 0) {
    balances = await loadBalanceCheck(db, account, now: now, linkState: links, correcting: correcting);
  }
  return settled + await writeSlateCorrections(db, balances);
}

// Returns the work that makes an account's plan. With `tryRest`, it also finds out whether a run would write nothing
// at all, and then returns no plan.
Future<_MatchPlan?> Function(ReadSession session) _planJob(String accountPk, DateTime? now,
        {required bool tryRest}) =>
    (session) async {
      var (_MatchPlan? plan, _) = await session.record(() => _planOf(session.db, accountPk, now));
      if (plan == null || !tryRest || plan.changed.isNotEmpty) return plan;
      bool idle = await session.writesNothing(() => _followLinks(
            session.db,
            plan.account,
            correctsSlates: plan.correctsSlates,
            links: plan.balances.linkState,
            balances: plan.balances,
            now: now,
          ));
      return idle ? null : plan;
    };

// Returns the work that finds out whether nothing follows from the links that were just written.
Future<bool> Function(ReadSession session) _nothingFollows(
        ExternalAccount account, DateTime? now, bool correctsSlates) =>
    (session) => session.writesNothing(
        () => _followLinks(session.db, account, correctsSlates: correctsSlates, now: now));

// Runs the engine for one account and writes the rows that changed, then keeps the statement rates
// of automatic links and the balance corrections of the clean slates in step. Returns what it wrote. `correcting` has the
// keys of the clean slates that the user is correcting the account to: only those can get a new correction.
//
// On Android, reading and computing happen in another isolate (§7.10). It also tries whether anything would be
// written, so most runs do nothing on the UI thread.
Future<MatchRunResult> runMatchingForAccount(FinanceDatabase db, String accountPk,
    {DateTime? now, Set<String> correcting = const {}}) async {
  // With a clean slate to correct there is something to write, so there is nothing to try out.
  bool background = correcting.isEmpty && await canReadInBackground(db);
  _MatchPlan? plan = await runReads(db, _planJob(accountPk, now, tryRest: background));
  if (plan == null) return const MatchRunResult(writes: 0, changedExternals: {});
  Map<String, MatchOutcome> changed = plan.changed;
  if (changed.isNotEmpty) {
    DateTime written = DateTime.now();
    // The next run knows of the links that went only from the matches, so both change together or not at all.
    await db.transaction(() async {
      await db.batch((batch) => batch.insertAllOnConflictUpdate(db.externalMatches, [
            for (MapEntry<String, MatchOutcome> o in changed.entries)
              _companionOf(accountPk, o.key, o.value, written),
          ]));
      // Automatic links that went give the bank's rate back.
      for (CashcavalEntryRef entry in plan.unlinked) {
        await clearStatementRateOf(db, entry);
      }
    });
  }
  int followed = 0;
  if (changed.isEmpty ||
      !background ||
      !await runReads(db, _nothingFollows(plan.account, now, plan.correctsSlates))) {
    followed = await _followLinks(
      db,
      plan.account,
      correctsSlates: plan.correctsSlates,
      links: changed.isEmpty ? plan.balances.linkState : null,
      balances: changed.isEmpty && correcting.isEmpty ? plan.balances : null,
      now: now,
      correcting: correcting,
    );
  }
  return MatchRunResult(writes: changed.length + followed, changedExternals: changed.keys.toSet());
}

// Returns the keys of the external transactions of an account that the engine would link with a Cashcaval entry by
// itself. Writes nothing.
Future<Set<String>> linkedByMatching(FinanceDatabase db, String accountPk) async {
  ExternalAccount? account = await db.externalAccountsDao.getAccount(accountPk);
  if (account == null) return const {};
  BalanceCheckData balances = await loadBalanceCheck(db, account);
  MatchInput? input = await loadMatchInput(db, accountPk, balances: balances);
  if (input == null) return const {};
  Map<String, MatchOutcome> outcomes = await _run(input);
  return {
    for (MapEntry<String, MatchOutcome> o in outcomes.entries)
      if (o.value.kind == ExternalMatchKind.autoLinked) o.key,
    ...(await linksBeforeSlate(db, balances, input, outcomes)).keys,
  };
}

// Returns the work that looks for the first of some accounts for which a run would write something, and returns how
// many come before it.
Future<int> Function(ReadSession session) _countIdle(List<String> accountPks) => (session) async {
      for (int i = 0; i < accountPks.length; i++) {
        if (await _planJob(accountPks[i], null, tryRest: true)(session) != null) return i;
        session.forget();
      }
      return accountPks.length;
    };

// Runs the engine for every external account. Returns whether it wrote anything. An account that fails doesn't keep the
// others from their matches: the first error comes out once all accounts had their turn.
Future<bool> runMatchingForAll(FinanceDatabase db) async {
  bool wrote = false;
  FirstError failed = FirstError();
  bool background = await canReadInBackground(db);
  List<String> left = [
    for (ExternalAccount account in await db.externalAccountsDao.getAccounts()) account.externalAccountPk,
  ];
  while (left.isNotEmpty) {
    // One isolate looks through all the accounts that have nothing to write. It can't tell which account made it fail, so
    // the next one then runs by itself.
    if (background) {
      try {
        left = left.sublist(await runReads(db, _countIdle(left)));
      } catch (e) {
        print("Error looking for accounts to match: " + errorForLog(e));
      }
    }
    if (left.isEmpty) break;
    String account = left.removeAt(0);
    await failed.guard("the matching of an account", () async {
      MatchRunResult result = await runMatchingForAccount(db, account);
      wrote = wrote || result.writes > 0;
    });
  }
  failed.rethrowIt();
  return wrote;
}

// Watches the tables the engine reads and runs it 2 seconds after the last change. A change that
// arrives during a run schedules one more run after it.
class MatchScheduler {
  MatchScheduler(this.db, {this.delay = const Duration(seconds: 2), this.afterRun});

  final FinanceDatabase db;
  final Duration delay;
  // Runs after each run, once the matches are up to date.
  final Future<void> Function()? afterRun;
  StreamSubscription<Set<TableUpdate>>? _subscription;
  Timer? _timer;
  bool _running = false;
  bool _again = false;

  // Whether a run is at work or about to start.
  bool get isBusy => _running || _timer?.isActive == true;

  void start() {
    _subscription ??= db
        .tableUpdates(TableUpdateQuery.onAllTables([
          db.transactions,
          db.compositeTransactions,
          db.externalTransactions,
          db.externalMatchDecisions,
          db.externalAccounts,
          db.externalBalances,
          db.externalBalanceOffsets,
        ]))
        .listen((_) => schedule());
  }

  void schedule() {
    if (_running) {
      _again = true;
      return;
    }
    _timer?.cancel();
    _timer = Timer(delay, runNow);
  }

  Future<void> runNow() async {
    _timer?.cancel();
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    _again = false;
    try {
      await runMatchingForAll(db);
      await afterRun?.call();
    } catch (e) {
      print("Matching failed: " + errorForLog(e));
    } finally {
      _running = false;
      if (_again) schedule();
    }
  }

  Future<void> stop() async {
    _timer?.cancel();
    await _subscription?.cancel();
    _subscription = null;
  }
}

MatchScheduler? matchScheduler;

// Starts matching for the app's database: the scheduler that watches its tables, and the composite
// hooks that keep links when the user splits or merges an entry. A first run follows shortly, so
// rows that arrived while the app was closed get their matches. `afterRun` runs after each run.
void startExternalMatching(FinanceDatabase db, {Future<void> Function()? afterRun}) {
  matchScheduler?.stop();
  matchScheduler = MatchScheduler(db, afterRun: afterRun)
    ..start()
    ..schedule();
  registerExternalEntryCallbacks(() => database, onChange: () => matchScheduler?.schedule());
}

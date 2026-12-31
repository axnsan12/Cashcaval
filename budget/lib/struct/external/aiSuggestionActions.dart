import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart'
    show CashcavalEntryRef, PurchasePart, ResolvedEntry, entryRefOf, purchaseParts, resolveEntries, resolveEntry;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/aiReconcile.dart';
import 'package:budget/struct/external/aiSuggestionStore.dart';
import 'package:budget/struct/external/cleanSlates.dart' show rowsBeforeSlate;
import 'package:budget/struct/external/entryNet.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/statementRates.dart' show linkOf;
import 'package:budget/struct/transactionLinks.dart' show isPurchase, mainTransactions;
import 'package:drift/drift.dart';

// What confirming a Gemini suggestion writes (docs/features/external-accounts.md §5.6). Each
// function writes the decision that the review queue's own action writes, with the note "Suggested by
// Gemini". Nothing runs before the user confirms a card, and every function first checks that the rows
// still fit.

// Returns the suggestions about `accountPk` that wait for the user, newest first: those of its own answer, and the
// transfers with a bank row of the account that an answer about another account found.
Future<List<AiSuggestion>> suggestionsAbout(FinanceDatabase db, String accountPk) async {
  List<AiSuggestion> all = await aiSuggestionStore.pending();
  Set<String> elsewhere = {
    for (AiSuggestion s in all)
      if (s.kind == ReconcileKind.transfer && s.accountPk != accountPk) ...s.externalPks,
  };
  $ExternalTransactionsTable x = db.externalTransactions;
  Set<String> own = {
    if (elsewhere.isNotEmpty)
      for (TypedResult row in await (db.selectOnly(x)
            ..addColumns([x.externalTransactionPk])
            ..where(x.externalTransactionPk.isIn(elsewhere) & x.externalAccountFk.equals(accountPk)))
          .get())
        row.read(x.externalTransactionPk)!,
  };
  return [
    for (AiSuggestion s in all)
      if (s.accountPk == accountPk || s.kind == ReconcileKind.transfer && s.externalPks.any(own.contains)) s,
  ];
}

// Returns the suggestions whose rows still fit: every bank row and entry exists, no bank row is linked
// or settled, no entry waits to be paid, and none is linked to a bank row of any account, except the one
// that a duplicate names as linked. An entry of another account must also be able to move into this one, the parts of a
// split can't be receipts, and a refund needs purchases that money can still come back for. A link whose amounts differ
// can be corrected, completed or moved, as long as the user hasn't accepted the difference. The amounts of the other
// kinds still have to agree, since the user can have edited one (_amountsAgree). Neither side of a transfer may lie before
// the clean slate of its account.
Future<List<AiSuggestion>> applicableSuggestions(
  FinanceDatabase db,
  ExternalAccount account,
  List<AiSuggestion> suggestions,
) async {
  if (suggestions.isEmpty) return [];
  AccountLinkState state = await loadLinkState(db, account);
  // A transfer also has a row of another account.
  Map<String, AccountLinkState> further = {};
  Map<String, AccountLinkState> others = {};
  for (AiSuggestion s in suggestions) {
    for (String pk in s.externalPks) {
      if (state.transactions.containsKey(pk) || further.containsKey(pk)) continue;
      ExternalTransaction? x = await db.externalAccountsDao.getTransaction(pk);
      ExternalAccount? other = x == null ? null : await db.externalAccountsDao.getAccount(x.externalAccountFk);
      if (other != null) further[pk] = others[other.externalAccountPk] ??= await loadLinkState(db, other);
    }
  }
  Set<String> beforeSlate = {
    if (suggestions.any((s) => s.kind == ReconcileKind.transfer))
      for (AccountLinkState side in [state, ...others.values])
        ...await rowsBeforeSlate(db, side.account, linkState: side),
  };
  Set<String> existing = await existingEntryKeys(db, [
    for (AiSuggestion s in suggestions) ...[?s.linkedKey, ...s.entryKeys],
    for (AiSuggestion s in suggestions) ...s.otherKeys,
  ]);
  Set<String> linked = await linkedEntryKeys(db);
  Set<String> movable = await _movableKeys(db, account, [
    for (AiSuggestion s in suggestions) ...s.otherKeys,
  ]);
  Map<String, Transaction> purchases = await mainTransactions(db, {
    for (AiSuggestion s in suggestions) ...s.purchaseKeys,
  });
  bool canComeBack(String key) => purchases[key] != null && isPurchase(purchases[key]!);
  Set<String> pending = {
    for (Transaction t in await (db.select(db.transactions)..where((t) => t.paid.equals(false))).get())
      if (isPendingEntry(t)) entryKey(entryRefOf(t)),
  };
  Set<String> items = await _itemKeys(db, [for (AiSuggestion s in suggestions) ...s.entryKeys]);
  Map<String, PurchasePart> parts =
      suggestions.any((s) => s.kind == ReconcileKind.split) ? await purchaseParts(db) : const {};
  bool free(String key) =>
      existing.contains(key) &&
      !linked.contains(key) &&
      !pending.contains(key) &&
      !items.contains(key);
  Set<String> gaps = await _openGaps(db, account, state, {
    for (AiSuggestion s in suggestions) ...[
      ...s.entryKeys,
      for (String pk in s.externalPks) ?state.links[pk]?.key,
    ],
  });
  bool relinks(AiSuggestion s) =>
      s.kind == ReconcileKind.link || s.kind == ReconcileKind.group || s.kind == ReconcileKind.split;
  bool bankFits(AiSuggestion s, String pk) =>
      _isOpen(further[pk] ?? state, pk) || (relinks(s) && gaps.contains(state.links[pk]?.key));
  // An entry keeps every bank row that it is linked to.
  bool entryFits(AiSuggestion s, String key) =>
      free(key) ||
      (relinks(s) &&
          gaps.contains(key) &&
          !items.contains(key) &&
          state.paymentsOf(key).every((x) => s.externalPks.contains(x.externalTransactionPk)));
  Map<CashcavalEntryRef, ResolvedEntry> entries = await resolveEntries(db, {
    for (AiSuggestion s in suggestions)
      for (String key in [?s.linkedKey, ...s.entryKeys, ...s.otherKeys]) entryRefOfKey(key),
  });
  double entryAmount(String key) => entries[entryRefOfKey(key)]?.total ?? 0;
  double bankAmount(String pk) => (further[pk] ?? state).transactions[pk]?.amount ?? 0;
  return [
    for (AiSuggestion s in suggestions)
      if (s.externalPks.every((pk) => bankFits(s, pk)) &&
          s.entryKeys.every((key) => entryFits(s, key)) &&
          (s.linkedKey == null || existing.contains(s.linkedKey) && linked.contains(s.linkedKey)) &&
          (s.kind != ReconcileKind.split ||
              s.entryKeys.every((k) => switch (entryRefOfKey(k).transactionPk) {
                    String pk => !parts.containsKey(pk),
                    null => false,
                  })) &&
          s.purchaseKeys.every(canComeBack) &&
          s.otherKeys.every((k) => free(k) && movable.contains(k)) &&
          (s.kind != ReconcileKind.transfer || !s.externalPks.any(beforeSlate.contains)) &&
          _amountsAgree(
            s.kind,
            banks: [for (String pk in s.externalPks) bankAmount(pk)],
            entries: [for (String key in [?s.linkedKey, ...s.entryKeys, ...s.otherKeys]) entryAmount(key)],
          ))
        s,
  ];
}

// Whether the amounts still are what a suggestion of `kind` says about them. A link takes over another amount, a refund
// can be a part of the price, and the two sides of a transfer can have different currencies.
bool _amountsAgree(ReconcileKind kind, {required List<double> banks, required List<double> entries}) {
  double sum(List<double> amounts) => amounts.fold(0.0, (total, amount) => total + amount);
  return switch (kind) {
    ReconcileKind.group || ReconcileKind.split || ReconcileKind.wrongAccount => !amountsDiffer(sum(banks), sum(entries)),
    ReconcileKind.duplicate => [...banks, ...entries].every((amount) => !amountsDiffer(amount, entries.first)),
    ReconcileKind.cancelled || ReconcileKind.passThrough => !amountsDiffer(sum(banks), 0),
    ReconcileKind.link || ReconcileKind.refund || ReconcileKind.transfer => true,
  };
}

// Links a payment and what cancelled it to each other (docs/features/cancelled-pairs.md). More than two rows are ignored,
// since only two can be linked. Returns whether they were linked.
Future<bool> confirmCancelledSuggestion(FinanceDatabase db, AiSuggestion s) async {
  List<ExternalTransaction> rows = [
    for (String pk in s.externalPks) ?await db.externalAccountsDao.getTransaction(pk),
  ]..sort((a, b) => (a.amount ?? 0).compareTo(b.amount ?? 0));
  if (rows.length == 2 &&
      await linkPair(db, rows.first.externalTransactionPk, rows.last.externalTransactionPk) != null) {
    return true;
  }
  await ignoreSeveral(db, s.externalPks, note: geminiDecisionNote);
  return false;
}

// Ignores the bank rows of money that passed through an account.
Future<void> confirmPassThroughSuggestion(FinanceDatabase db, AiSuggestion s) =>
    ignoreSeveral(db, s.externalPks, note: geminiDecisionNote);

// Creates the transfer of a transfer suggestion and links both bank rows to it.
Future<bool> confirmTransferSuggestion(FinanceDatabase db, AiSuggestion s, {required String title}) async =>
    await createTransferAndLink(db, s.externalPks.first, s.externalPks.last, title: title) != null;

// Returns how many of the bank rows `pks` still wait for an entry.
Future<int> countOpenBankRows(FinanceDatabase db, ExternalAccount account, Iterable<String> pks) async {
  if (pks.isEmpty) return 0;
  AccountLinkState state = await loadLinkState(db, account);
  return pks.where((pk) => _isOpen(state, pk)).length;
}

// Whether the bank row `pk` exists and is neither linked nor settled.
bool _isOpen(AccountLinkState state, String pk) =>
    state.transactions.containsKey(pk) &&
    !state.links.containsKey(pk) &&
    !decisionSettles(state.decisions[pk]);

// Returns which of the entries `keys` are linked to bank rows with another amount than theirs and than their net
// (entryNet.dart), without the ones whose difference the user accepted.
Future<Set<String>> _openGaps(
  FinanceDatabase db,
  ExternalAccount account,
  AccountLinkState state,
  Iterable<String> keys,
) async {
  Map<CashcavalEntryRef, List<ExternalTransaction>> linked = {
    for (String key in keys)
      if (state.paymentsOf(key) case List<ExternalTransaction> rows when rows.isNotEmpty) entryRefOfKey(key): rows,
  };
  if (linked.isEmpty) return {};
  bool accepted(ExternalTransaction x) {
    ExternalMatchDecision? d = state.decisions[x.externalTransactionPk];
    return (d?.acceptedDifference ?? false) ||
        conflictDismissed(d, ExternalConflict.amountsDiffer) ||
        conflictDismissed(d, ExternalConflict.groupDoesntAddUp);
  }

  Map<CashcavalEntryRef, ResolvedEntry> entries = await resolveEntries(db, linked.keys.toSet());
  Map<String, double> sums = await linkedSums(db, account.walletFk, linked: state.externalsByEntry.keys.toSet());
  return {
    for (MapEntry<CashcavalEntryRef, ResolvedEntry> e in entries.entries)
      if (totalOfRows(linked[e.key]!) case double sum
          when _isOff(sum, e.value.total, sums[entryKey(e.key)]) && !linked[e.key]!.any(accepted))
        entryKey(e.key),
  };
}

// Takes the bank rows of a suggestion off the entries that they are linked to and that it doesn't name.
Future<void> _unlinkFromOthers(FinanceDatabase db, AiSuggestion s) async {
  for (String pk in s.externalPks) {
    EffectiveLink? link = await linkOf(db, pk);
    if (link != null && !s.entryKeys.contains(link.key)) await rejectCandidate(db, pk, link.ref);
  }
}

// Returns which of `keys` name a transaction that became an item of a receipt. Only the receipt can be linked then.
Future<Set<String>> _itemKeys(FinanceDatabase db, Iterable<String> keys) async {
  Set<String> pks = {
    for (String key in keys)
      if (entryRefOfKey(key).transactionPk case String pk) pk,
  };
  if (pks.isEmpty) return {};
  return {
    for (Transaction t in await (db.select(db.transactions)
          ..where((t) => t.transactionPk.isIn(pks) & t.compositeFk.isNotNull()))
        .get())
      entryKey(CashcavalEntryRef(transactionPk: t.transactionPk)),
  };
}

// Returns which of `keys` name a transaction that can move into `account`: one in the account's
// currency, since the move keeps the number, and not an item of a composite, which moves only with it. An account's part of
// a purchase moves only into one that has no part in it.
Future<Set<String>> _movableKeys(
  FinanceDatabase db,
  ExternalAccount account,
  Iterable<String> keys,
) async {
  Set<String> pks = {
    for (String key in keys)
      if (entryRefOfKey(key).transactionPk case String pk) pk,
  };
  if (pks.isEmpty) return {};
  Set<String> wallets = await walletsInCurrency(db, account.currency);
  Map<String, PurchasePart> parts = await purchaseParts(db);
  return {
    for (Transaction t in await (db.select(db.transactions)
          ..where((t) =>
              t.transactionPk.isIn(pks) & t.compositeFk.isNull() & t.walletFk.isIn(wallets)))
        .get())
      if (parts[t.transactionPk]?.walletPks.contains(account.walletFk) != true)
        entryKey(CashcavalEntryRef(transactionPk: t.transactionPk)),
  };
}

// Links the rows of a link or group suggestion to its entry. An entry gets the amount of its bank row, as "Use bank
// amount" does, unless the row has the entry's own amount or its net.
Future<void> confirmLinkSuggestion(FinanceDatabase db, AiSuggestion s) async {
  CashcavalEntryRef entry = entryRefOfKey(s.entryKeys.single);
  await _unlinkFromOthers(db, s);
  if (s.kind == ReconcileKind.group) {
    await linkGroup(db, s.externalPks, entry, note: geminiDecisionNote);
  } else {
    await linkExternal(db, s.externalPks.single, entry, note: geminiDecisionNote);
    ExternalTransaction? bank = await db.externalAccountsDao.getTransaction(s.externalPks.single);
    ResolvedEntry? linked = await resolveEntry(db, entry);
    if (bank?.amount == null || linked == null) return;
    if (_isOff(bank!.amount!, linked.total, await linkedSumOf(db, bank, entry))) {
      await useBankAmount(db, s.externalPks);
    }
  }
}

// Whether two amounts of one account differ by more than rounding.
bool amountsDiffer(double a, double b) => (a - b).abs() >= 0.005;

// Returns the sum of the fees and of what came back for `entry` in the account of the bank row `x`, or null without any
// (linkedSums).
Future<double?> linkedSumOf(FinanceDatabase db, ExternalTransaction x, CashcavalEntryRef entry) async {
  ExternalAccount? account = await db.externalAccountsDao.getAccount(x.externalAccountFk);
  if (account == null) return null;
  AccountLinkState state = await loadLinkState(db, account);
  return (await linkedSums(db, account.walletFk, linked: state.externalsByEntry.keys.toSet()))[entryKey(entry)];
}

// Whether an amount of the bank is neither an entry's total nor its net. `linked` is the sum of its fees and of what came
// back, or null without any (linkedSums).
bool _isOff(double bank, double total, double? linked) =>
    amountsDiffer(bank, total) && (linked == null || amountsDiffer(bank, total + linked));

// Combines the entries of a split suggestion into one receipt and links the bank row to it.
Future<void> confirmSplitSuggestion(FinanceDatabase db, AiSuggestion s) async {
  await _unlinkFromOthers(db, s);
  await combineAndLink(
    db,
    s.externalPks.single,
    [for (String key in s.entryKeys) entryRefOfKey(key).transactionPk!],
  );
}

// Moves the entry of another account into the bank row's account and links it.
Future<void> confirmWrongAccountSuggestion(FinanceDatabase db, AiSuggestion s) =>
    moveAndLink(db, s.externalPks.single, entryRefOfKey(s.otherKeys.single), note: geminiDecisionNote);

// After the user deleted one of a duplicate's two entries: links the bank row that came with the
// suggestion to the entry that stays.
Future<void> linkDuplicateSurvivor(
  FinanceDatabase db,
  AiSuggestion s,
  String keptEntryKey,
) async {
  if (s.externalPks.isEmpty) return;
  await linkExternal(db, s.externalPks.single, entryRefOfKey(keptEntryKey), note: geminiDecisionNote);
}

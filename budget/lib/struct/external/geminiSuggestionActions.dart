import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/geminiReconcile.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/links.dart';
import 'package:drift/drift.dart';

// What confirming a Gemini suggestion writes (docs/features/external-accounts.md §5.6). Each
// function writes the decision that the review queue's own action writes, with the note "Suggested by
// Gemini". Nothing runs before the user confirms a card, and every function first checks that the rows
// still fit.

// Returns the suggestions whose rows still fit: every bank row and entry exists, no bank row is linked
// or settled, no entry waits to be paid, and none is linked to a bank row of any account, except the one
// that a duplicate names as linked. An entry of another account must also be able to move into this one.
Future<List<GeminiSuggestion>> applicableSuggestions(
  FinanceDatabase db,
  ExternalAccount account,
  List<GeminiSuggestion> suggestions,
) async {
  if (suggestions.isEmpty) return [];
  AccountLinkState state = await loadLinkState(db, account);
  Set<String> existing = await existingEntryKeys(db, [
    for (GeminiSuggestion s in suggestions) ...[?s.linkedKey, ...s.entryKeys],
    for (GeminiSuggestion s in suggestions) ...s.otherKeys,
  ]);
  Set<String> linked = await linkedEntryKeys(db);
  Set<String> movable = await _movableKeys(db, account, [
    for (GeminiSuggestion s in suggestions) ...s.otherKeys,
  ]);
  Set<String> pending = {
    for (Transaction t in await (db.select(db.transactions)..where((t) => t.paid.equals(false))).get())
      if (isPendingEntry(t)) "t:" + t.transactionPk,
  };
  bool free(String key) =>
      existing.contains(key) && !linked.contains(key) && !pending.contains(key);
  return [
    for (GeminiSuggestion s in suggestions)
      if (s.externalPks.every((pk) => _isOpen(state, pk)) &&
          s.entryKeys.every(free) &&
          (s.linkedKey == null || existing.contains(s.linkedKey) && linked.contains(s.linkedKey)) &&
          s.otherKeys.every((k) => free(k) && movable.contains(k)))
        s,
  ];
}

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

// Returns which of `keys` name a transaction that can move into `account`: one in the account's
// currency, since the move keeps the number, and not an item of a composite, which moves only with it.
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
  return {
    for (Transaction t in await (db.select(db.transactions)
          ..where((t) =>
              t.transactionPk.isIn(pks) & t.compositeFk.isNull() & t.walletFk.isIn(wallets)))
        .get())
      entryKey(CashcavalEntryRef(transactionPk: t.transactionPk)),
  };
}

// Links the rows of a link or group suggestion to its entry.
Future<void> confirmLinkSuggestion(FinanceDatabase db, GeminiSuggestion s) async {
  CashcavalEntryRef entry = entryRefOfKey(s.entryKeys.single);
  if (s.kind == ReconcileKind.group) {
    await linkGroup(db, s.externalPks, entry, note: geminiDecisionNote);
  } else {
    await linkExternal(db, s.externalPks.single, entry, note: geminiDecisionNote);
  }
}

// Moves the entry of another account into the bank row's account and links it.
Future<void> confirmWrongAccountSuggestion(FinanceDatabase db, GeminiSuggestion s) =>
    moveAndLink(db, s.externalPks.single, entryRefOfKey(s.otherKeys.single), note: geminiDecisionNote);

// After the user deleted one of a duplicate's two entries: links the bank row that came with the
// suggestion to the entry that stays.
Future<void> linkDuplicateSurvivor(
  FinanceDatabase db,
  GeminiSuggestion s,
  String keptEntryKey,
) async {
  if (s.externalPks.isEmpty) return;
  await linkExternal(db, s.externalPks.single, entryRefOfKey(keptEntryKey), note: geminiDecisionNote);
}

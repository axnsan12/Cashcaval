import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;

// Which Cashcaval entry an external transaction is linked to (docs/features/external-accounts.md
// §7.4.4). The user's decision wins; an automatic match counts until the user rejects its entry.

// Returns the stored form of an entry, "t:<pk>" or "c:<pk>".
String entryKey(CashcavalEntryRef ref) => storedEntryRef(ref);

// Returns the entry a stored key names.
CashcavalEntryRef entryRefOfKey(String key) => const CashcavalEntryRefConverter().fromSql(key);

// How an external transaction came to be linked.
enum LinkOrigin { confirmed, created, automatic }

class EffectiveLink {
  const EffectiveLink(this.ref, this.origin);
  final CashcavalEntryRef ref;
  final LinkOrigin origin;
  String get key => entryKey(ref);
}

// Returns the Cashcaval entry that an external transaction is linked to, or null. `exists` tells
// whether the entry still resolves; a decision that names a deleted entry links nothing.
EffectiveLink? effectiveLink(ExternalMatchDecision? decision, ExternalMatch? match,
    bool Function(CashcavalEntryRef ref) exists) {
  if (decision != null &&
      (decision.kind == ExternalDecisionKind.confirmed ||
          decision.kind == ExternalDecisionKind.created) &&
      decision.entryRef != null &&
      exists(decision.entryRef!)) {
    return EffectiveLink(
      decision.entryRef!,
      decision.kind == ExternalDecisionKind.created ? LinkOrigin.created : LinkOrigin.confirmed,
    );
  }
  if (decision?.kind == ExternalDecisionKind.ignored) return null;
  List<String> rejected = decision?.rejectedEntryRefs ?? const [];
  if (match != null &&
      match.kind == ExternalMatchKind.autoLinked &&
      match.entryRef != null &&
      !rejected.contains(entryKey(match.entryRef!)) &&
      exists(match.entryRef!)) {
    return EffectiveLink(match.entryRef!, LinkOrigin.automatic);
  }
  return null;
}

// Whether a decision settles its external transaction, so the engine leaves it out.
bool decisionSettles(ExternalMatchDecision? decision) =>
    decision != null &&
    (decision.kind == ExternalDecisionKind.confirmed ||
        decision.kind == ExternalDecisionKind.created ||
        decision.kind == ExternalDecisionKind.ignored);

// The kinds of transaction that wait to be paid on their due date.
const Set<TransactionSpecialType> pendingTypes = {
  TransactionSpecialType.upcoming,
  TransactionSpecialType.subscription,
  TransactionSpecialType.repetitive,
};

// Whether a transaction is a pending entry: an upcoming, subscription or repetitive transaction that is
// neither paid nor skipped. Linking a bank row to one marks it paid.
bool isPendingEntry(Transaction t) => !t.paid && !t.skipPaid && pendingTypes.contains(t.type);

import 'package:budget/database/tables.dart';

// How Cashcaval remembers an external transaction that the user deleted (docs/features/external-accounts.md §7.9.6). It
// stays stored with the rows of its sources, so that a source that reports it again finds it. Its decision is `ignored`
// with the note "void", which Cashcaval 7.1.1 wrote for a transaction that never happened: every version since counts it
// in no balance. `rejectedEntryRefs` has the time of the deletion in an entry of its own.

const String deletedDecisionNote = "void";

const String _deletedPrefix = "deleted:";

// Whether the user deleted an external transaction.
bool isDeletedExternal(ExternalMatchDecision? decision) =>
    decision?.kind == ExternalDecisionKind.ignored && decision?.note == deletedDecisionNote;

// Returns when the user deleted an external transaction, or null when they didn't. A decision that names no time is from
// Cashcaval up to 7.1.1.
DateTime? deletedAtOf(ExternalMatchDecision? decision) {
  if (!isDeletedExternal(decision)) return null;
  String? stored = decision!.rejectedEntryRefs?.where((ref) => ref.startsWith(_deletedPrefix)).firstOrNull;
  int? seconds = stored == null ? null : int.tryParse(stored.substring(_deletedPrefix.length));
  return seconds == null
      ? decision.dateTimeModified ?? DateTime(2000)
      : DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
}

// Returns the stored entries of a decision without the time of a deletion.
List<String> withoutDeletionTime(List<String>? refs) =>
    [for (String ref in refs ?? const []) if (!ref.startsWith(_deletedPrefix)) ref];

// Returns the stored entries of a decision with the time of the deletion.
List<String> withDeletionTime(List<String>? refs, DateTime at) =>
    [...withoutDeletionTime(refs), "$_deletedPrefix${at.millisecondsSinceEpoch ~/ 1000}"];

import 'package:budget/database/tables.dart' show DeleteLogType;
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

// The key a transaction has in the add page before it is saved. A stored row must not have it: the
// next row saved under it would replace the first.
const String unsavedTransactionPk = "-1";

const String _keyNamespace = "61eb8094-afe3-4cdd-bb2f-1be024c4abe6";

// Gives the transaction stored under the placeholder key a key of its own, and moves everything that
// names it. Cashcaval up to 7.1.0 stored an item of a new refund receipt there. Returns whether there
// was such a row.
//
// It runs whenever a database opens, so a sync compares two databases that both went through it. Every
// device has to come to the same rows on its own, so nothing here depends on the device or the time:
// - The key follows from the receipt that holds the item. Items that two devices stored under the
//   placeholder in different receipts get different keys, and both stay.
// - The row keeps its modification time, so an edit made after the move is newer than the move on
//   another device.
// - The delete log is one second newer than the row. It removes this row from a device that still has
//   it under the placeholder, but not a row stored there later.
// - A row that names the moved one becomes one second newer, so it replaces the version that names the
//   placeholder and loses to a later edit.
//
// A database can't start a transaction while it opens. The row itself therefore moves last, so a run
// that was cut off repeats on the next start and finishes.
Future<bool> rekeyPlaceholderTransaction(DatabaseConnectionUser db) async {
  QueryRow? row = await db.customSelect(
    "SELECT composite_fk, date_created, COALESCE(date_time_modified, 0) AS modified "
    "FROM transactions WHERE transaction_pk = ?",
    variables: [Variable.withString(unsavedTransactionPk)],
  ).getSingleOrNull();
  if (row == null) return false;
  int modified = row.read<int>("modified");
  String key = const Uuid().v5(
      _keyNamespace,
      row.readNullable<String>("composite_fk") ??
          "date:" + row.read<int>("date_created").toString());

  Future<void> run(String sql, [List<Object?> args = const []]) =>
      db.customStatement(sql, args);

  // The key is taken when this device moved the row before and another one sent it again.
  QueryRow? taken = await db.customSelect(
    "SELECT COALESCE(date_time_modified, 0) AS modified FROM transactions WHERE transaction_pk = ?",
    variables: [Variable.withString(key)],
  ).getSingleOrNull();
  bool keepTaken = taken != null && taken.read<int>("modified") >= modified;
  const List<String> children = [
    "transaction_to_tag_links",
    "transaction_to_person_links",
    "transaction_dismissed_hashtags",
  ];
  if (taken != null && !keepTaken) {
    await run("DELETE FROM transactions WHERE transaction_pk = ?", [key]);
    for (String table in children) {
      await run("DELETE FROM $table WHERE transaction_pk = ?", [key]);
    }
  }

  for (String column in ["linked_transaction_fk", "paired_transaction_fk"]) {
    await run(
        "UPDATE transactions SET $column = ?, "
        "date_time_modified = COALESCE(date_time_modified, 0) + 1 WHERE $column = ?",
        [key, unsavedTransactionPk]);
  }
  for (String table in children) {
    await run(
        keepTaken
            ? "DELETE FROM $table WHERE transaction_pk = ?"
            : "UPDATE OR REPLACE $table SET transaction_pk = ? WHERE transaction_pk = ?",
        [if (!keepTaken) key, unsavedTransactionPk]);
  }
  await run(
      "UPDATE OR REPLACE pinned_transactions SET transaction_pk = ? WHERE transaction_pk = ?",
      [key, unsavedTransactionPk]);
  // Bank rows name a transaction as "t:<key>", alone or in a JSON list.
  String oldRef = "t:" + unsavedTransactionPk, newRef = "t:" + key;
  for (final (String table, String list) in [
    ("external_match_decisions", "rejected_entry_refs"),
    ("external_matches", "entry_refs"),
  ]) {
    await run(
        "UPDATE $table SET entry_ref = CASE entry_ref WHEN ?1 THEN ?2 ELSE entry_ref END, "
        "$list = REPLACE($list, '\"' || ?1 || '\"', '\"' || ?2 || '\"'), "
        "date_time_modified = COALESCE(date_time_modified, 0) + 1 "
        "WHERE entry_ref = ?1 OR INSTR($list, '\"' || ?1 || '\"') > 0",
        [oldRef, newRef]);
  }

  await run(
      "INSERT OR REPLACE INTO delete_logs (delete_log_pk, entry_pk, type, date_time_modified) "
      "VALUES (?, ?, ?, ?)",
      [
        const Uuid().v5(_keyNamespace, "deleted:$key:$modified"),
        unsavedTransactionPk,
        DeleteLogType.Transaction.index,
        modified + 1,
      ]);
  await run(
      keepTaken
          ? "DELETE FROM transactions WHERE transaction_pk = ?"
          : "UPDATE transactions SET transaction_pk = ? WHERE transaction_pk = ?",
      [if (!keepTaken) key, unsavedTransactionPk]);
  return true;
}

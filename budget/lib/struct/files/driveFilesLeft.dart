import 'package:budget/database/tables.dart';
import 'package:budget/struct/attachedReceipts.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/storage/storageConnection.dart' show googleDrivePlace;
import 'package:drift/drift.dart';

// The files that are still in Google Drive alone (docs/features/storage.md §8).

// Returns the Drive files that notes and imports name and that have no row, by their id: the attachments and the statement
// files from before version 1017. The value is null for an attachment. For a statement file it is the stored name of the
// account, which named its folder in Drive.
Future<Map<String, String?>> driveFilesWithoutRow(FinanceDatabase db) async {
  Map<String, String?> found = {};
  for (QueryRow row in await db.customSelect(
    "SELECT i.drive_file_id, a.name FROM external_imports i "
    "LEFT JOIN external_accounts a ON a.external_account_pk = i.external_account_fk "
    "WHERE i.drive_file_id IS NOT NULL AND i.named_file_fk IS NULL ORDER BY i.period_end DESC",
  ).get()) {
    found[row.read<String>("drive_file_id")] = row.readNullable<String>("name") ?? "";
  }
  // The newest first, because a copy goes in this order.
  for (QueryRow row in await db.customSelect(
    "SELECT note, date_created FROM transactions WHERE note LIKE '%drive.google.com%' "
    "UNION ALL SELECT note, date_created FROM composite_transactions WHERE note LIKE '%drive.google.com%' "
    "ORDER BY date_created DESC",
  ).get()) {
    for (String link in attachedFileLinks(row.read<String>("note"))) {
      if (fileKeyOfLink(link) == null) found.putIfAbsent(attachedFileIdOf(link)!, () => null);
    }
  }
  for (QueryRow row
      in await db.customSelect("SELECT drive_file_id FROM named_files WHERE drive_file_id IS NOT NULL").get()) {
    found.remove(row.read<String>("drive_file_id"));
  }
  return found;
}

// Returns how many files open only from Google Drive.
Future<int> countFilesInDrive(FinanceDatabase db) async {
  QueryRow named = await db.customSelect(
    "SELECT COUNT(*) AS files FROM named_files WHERE provider = ?",
    variables: [const Variable(googleDrivePlace)],
  ).getSingle();
  return named.read<int>("files") + (await driveFilesWithoutRow(db)).length;
}

// Puts the link of a named file in the place of the link to a Drive file, in every note. A row holds the id of one Drive
// file, so a second one with the same content is found only this way.
Future<void> replaceDriveLinks(FinanceDatabase db, {required String driveFileId, required String filePk}) =>
    db.transaction(() async {
      Value<String> changed(String note) =>
          Value(withoutDriveLink(note, driveFileId: driveFileId, link: fileLinkOf(filePk)));
      Value<DateTime> now = Value(DateTime.now());
      for (Transaction t
          in await (db.select(db.transactions)..where((t) => t.note.contains(driveFileId))).get()) {
        await (db.update(db.transactions)..where((row) => row.transactionPk.equals(t.transactionPk)))
            .write(TransactionsCompanion(note: changed(t.note), dateTimeModified: now));
      }
      for (CompositeTransaction c
          in await (db.select(db.compositeTransactions)..where((c) => c.note.contains(driveFileId))).get()) {
        await (db.update(db.compositeTransactions)..where((row) => row.compositePk.equals(c.compositePk)))
            .write(CompositeTransactionsCompanion(note: changed(c.note), dateTimeModified: now));
      }
    });

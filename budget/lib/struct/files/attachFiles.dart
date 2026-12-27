import 'package:budget/database/tables.dart';
import 'package:budget/struct/attachmentCompression.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:drift/drift.dart';
import 'package:easy_localization/easy_localization.dart';

// Files attached to transactions (docs/features/storage.md §8). An attachment is the link of a file in the note.

class NoteFullException implements Exception {
  const NoteFullException();

  @override
  String toString() => "note-full-for-attachment".tr(args: [NOTE_LIMIT.toString()]);
}

// Adds a file as an attachment, and returns its link.
Future<String> addAttachment(FinanceDatabase db, PreparedAttachment file) async => fileLinkOf(await addFile(
      db,
      bytes: file.bytes,
      path: attachmentPath(file.name, DateTime.now()),
      mimeType: mimeTypeOf(file.name),
    ));

// Adds files as attachments of a saved entry, each with its link on a line of its own at the end of the note. Does
// nothing when the entry is gone. Throws a NoteFullException before a file whose link doesn't fit.
Future<void> attachToEntry(FinanceDatabase db, CashcavalEntryRef entry, List<PreparedAttachment> files) async {
  for (PreparedAttachment file in files) {
    String? note = await _noteOf(db, entry);
    if (note == null) return;
    String link = fileLinkOf(fileKeyOf(file.bytes));
    if (note.contains(link)) continue;
    if (_withLink(note, link).length > NOTE_LIMIT) throw const NoteFullException();
    await addAttachment(db, file);
    await addLinkToEntryNote(db, entry, link);
  }
}

String _withLink(String note, String link) =>
    [if (note.trim().isNotEmpty) note.trimRight(), link].join("\n");

// The note of the composite, or that of the transaction. Null when the entry is gone.
Future<String?> _noteOf(FinanceDatabase db, CashcavalEntryRef entry) async {
  if (entry.compositePk == null) return (await db.tryGetTransactionFromPk(entry.transactionPk!))?.note;
  return (await (db.select(db.compositeTransactions)..where((c) => c.compositePk.equals(entry.compositePk!)))
          .getSingleOrNull())
      ?.note;
}

// Adds a link on a line of its own at the end of a saved entry's note. Does nothing when the entry is gone.
Future<void> addLinkToEntryNote(FinanceDatabase db, CashcavalEntryRef entry, String link) =>
    db.transaction(() async {
      String? note = await _noteOf(db, entry);
      if (note == null) return;
      if (entry.compositePk != null) {
        await (db.update(db.compositeTransactions)..where((c) => c.compositePk.equals(entry.compositePk!)))
            .write(CompositeTransactionsCompanion(
          note: Value(_withLink(note, link)),
          dateTimeModified: Value(DateTime.now()),
        ));
        return;
      }
      await (db.update(db.transactions)..where((t) => t.transactionPk.equals(entry.transactionPk!)))
          .write(TransactionsCompanion(
        note: Value(_withLink(note, link)),
        dateTimeModified: Value(DateTime.now()),
      ));
    });

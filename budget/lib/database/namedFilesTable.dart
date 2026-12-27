import 'package:drift/drift.dart';

// A file that Cashcaval saved in the folder of a storage: an attachment or a statement (docs/features/storage.md §8).
// Notes and imports name the row, the row says where the file is, and the key says whether a file is the right one.
@DataClassName('NamedFile')
class NamedFiles extends Table {
  // The first 128 bits of the SHA-256 of the content, in lower-case base32: 26 characters.
  TextColumn get filePk => text()();
  // The provider that the file was written to, such as "cloud.example.org / Cashcaval". Empty until the device that
  // added the file has uploaded it.
  TextColumn get provider => text()();
  // Relative to the folder of the provider, such as "Statements/ING/2026-12-31 ING statement.pdf".
  TextColumn get path => text()();
  TextColumn get mimeType => text().nullable()();
  // In bytes.
  IntColumn get size => integer()();
  // Set for a file in Google Drive, which finds files by id.
  TextColumn get driveFileId => text().nullable()();
  DateTimeColumn get dateCreated => dateTime().clientDefault(() => DateTime.now())();
  DateTimeColumn get dateTimeModified => dateTime().clientDefault(() => DateTime.now()).nullable()();

  @override
  Set<Column> get primaryKey => {filePk};
}

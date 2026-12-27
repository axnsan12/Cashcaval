import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/files/fileReader.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/fake_drive_files.dart';
import 'helpers/file_storage.dart';
import 'helpers/widget_harness.dart';

// Opening the files that notes and imports name (docs/features/storage.md §8). Data is invented.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late TestFiles files;
  late FakeDriveFiles drive;
  final Uint8List bill = utf8.encode("%PDF-1.7 invented bill");
  final Uint8List other = utf8.encode("%PDF-1.7 another bill!");
  final String filePk = fileKeyOf(bill);
  const String path = "Statements/ING/bill.pdf";

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await loadTestSettings();
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    files = await connectTestFiles();
    drive = FakeDriveFiles();
    attachmentDriveFiles = () async => drive;
  });
  tearDown(() => db.close());

  Future<void> addRow({String provider = testServerPlace, String? driveFileId}) =>
      db.into(db.namedFiles).insert(NamedFilesCompanion.insert(
            filePk: filePk,
            provider: provider,
            path: path,
            size: bill.length,
            driveFileId: Value(driveFileId),
          ));

  Matcher problem(FileProblem problem, {String place = ""}) => throwsA(isA<FileProblemException>()
      .having((e) => e.problem, "problem", problem)
      .having((e) => e.place, "place", place));

  test('the first time reads the storage, and the next times the device', () async {
    await addRow();
    files.storage.files[path] = bill;
    List<double> shares = [];
    expect(await readNamedFile(db, filePk, onProgress: shares.add), bill);
    expect(shares.last, 1);
    files.storage.failure = const StorageException(StorageProblem.unreachable);
    expect(await readNamedFile(db, filePk), bill);
  });

  test('a file that waits for its upload opens from the device', () async {
    files.local.waitingFiles[filePk] = bill;
    expect(await readNamedFile(db, filePk), bill);
    expect(files.storage.calls, 0);
  });

  test('a damaged copy on the device is read again', () async {
    await addRow();
    files.storage.files[path] = bill;
    files.local.copies[filePk] = other;
    expect(await readNamedFile(db, filePk), bill);
    expect(files.local.copies[filePk], bill);
  });

  test('the storage in use counts, whatever provider the row names', () async {
    await addRow(provider: "nas.example.org / Cashcaval");
    files.storage.files[path] = bill;
    expect(await readNamedFile(db, filePk), bill);
  });

  test('a file with other content never opens, and a copy next to it is found by its content', () async {
    await addRow();
    files.storage.files[path] = other;
    await expectLater(readNamedFile(db, filePk), problem(FileProblem.changed, place: testServerPlace));
    expect(await files.local.read(filePk), isNull);
    files.storage.files["Statements/ING/bill.sync-conflict-20261226-093000-ABCDEFG.pdf"] = bill;
    expect(await readNamedFile(db, filePk), bill);
  });

  test('a storage that has the file without the number of the row finds it', () async {
    await addRow();
    await db.update(db.namedFiles).write(const NamedFilesCompanion(path: Value("Statements/ING/bill (2).pdf")));
    files.storage.files[path] = bill;
    expect(await readNamedFile(db, filePk), bill);
  });

  test('a path that leads out of the folder is not read', () async {
    await addRow();
    files.storage.files["bill.pdf"] = bill;
    for (String bad in ["../bill.pdf", "/bill.pdf", r"..\bill.pdf", ""]) {
      await db.update(db.namedFiles).write(NamedFilesCompanion(path: Value(bad)));
      await expectLater(readNamedFile(db, filePk), problem(FileProblem.missing, place: testServerPlace));
    }
  });

  test('says where the file should be, or that it was never uploaded', () async {
    await expectLater(readNamedFile(db, filePk), problem(FileProblem.unknown));
    await addRow(provider: "");
    await expectLater(readNamedFile(db, filePk), problem(FileProblem.notUploaded));
    await db.delete(db.namedFiles).go();
    await addRow(provider: "nas.example.org / Cashcaval");
    await expectLater(
      readNamedFile(db, filePk),
      problem(FileProblem.missing, place: "nas.example.org / Cashcaval"),
    );
    await deleteStorageConnection();
    await expectLater(
      readNamedFile(db, filePk),
      problem(FileProblem.missing, place: "nas.example.org / Cashcaval"),
    );
  });

  test('a storage that cannot be reached says so', () async {
    await addRow();
    files.storage.failure = const StorageException(StorageProblem.unreachable);
    await expectLater(readNamedFile(db, filePk), throwsA(isA<StorageException>()));
  });

  test('a file that is still in Google Drive opens from there', () async {
    String id = drive.addContent("bill.pdf", bill);
    await addRow(provider: googleDrivePlace, driveFileId: id);
    expect(await readNamedFile(db, filePk), bill);
    expect(drive.downloads, 1);

    // Also while the storage in use is out of reach.
    files.local.copies.clear();
    files.storage.failure = const StorageException(StorageProblem.unreachable);
    expect(await readNamedFile(db, filePk), bill);

    // When Drive doesn't have it either, the storage may.
    files.local.copies.clear();
    drive.files.clear();
    await expectLater(readNamedFile(db, filePk), throwsA(isA<StorageException>()));
    files.storage.failure = null;
    await expectLater(readNamedFile(db, filePk), problem(FileProblem.missing, place: googleDrivePlace));
  });

  test('a file that is only in Google Drive says so to a user who does not sign in', () async {
    await addRow(provider: googleDrivePlace, driveFileId: "d1");
    attachmentDriveFiles = () async => throw "Error signing in";
    await expectLater(readNamedFile(db, filePk), throwsA("Error signing in"));
  });

  test('a file that was changed in Google Drive never opens', () async {
    await addRow(provider: googleDrivePlace, driveFileId: drive.addContent("bill.pdf", other));
    await expectLater(readNamedFile(db, filePk), problem(FileProblem.changed, place: googleDrivePlace));
  });

  test('a file that the new storage has needs no Google', () async {
    attachmentDriveFiles = () async => fail("Google was asked");
    await addRow(provider: googleDrivePlace, driveFileId: "invented-drive-id");
    files.storage.files[path] = bill;
    expect(await readNamedFile(db, filePk), bill);
  });
}

import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/files/driveFilesLeft.dart';
import 'package:budget/struct/files/fileReader.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/files/filesCopy.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/storage/driveFileStorage.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/storage/storageCopy.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/fake_drive_files.dart';
import 'fakes/fake_file_storage.dart';
import 'helpers/file_storage.dart';
import 'helpers/widget_harness.dart';

// Copying attachments, receipts and statement files to another storage (docs/features/storage.md §8). Data is invented.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late TestFiles files;
  late FakeDriveFiles driveFiles;
  late FakeFileStorage to;

  Uint8List content(String text) => utf8.encode(text);

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await loadTestSettings();
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    files = await connectTestFiles();
    to = files.storage;
    driveFiles = FakeDriveFiles();
    await db.into(db.wallets).insert(WalletsCompanion.insert(walletPk: const Value("card"), name: "Card", order: 0));
    await db
        .into(db.categories)
        .insert(CategoriesCompanion.insert(categoryPk: const Value("food"), name: "Food", order: 0));
  });
  tearDown(() => db.close());

  Future<void> addNote(String pk, String note) => db.into(db.transactions).insert(TransactionsCompanion.insert(
        transactionPk: Value(pk),
        name: pk,
        amount: -5,
        note: note,
        categoryFk: "food",
        walletFk: const Value("card"),
        dateCreated: Value(DateTime(2026, 12, 1).add(Duration(days: pk.length))),
      ));

  Future<void> addRow(String text, String path, {required String provider, String? driveFileId}) =>
      db.into(db.namedFiles).insert(NamedFilesCompanion.insert(
            filePk: fileKeyOf(content(text)),
            provider: provider,
            path: path,
            size: text.length,
            driveFileId: Value(driveFileId),
          ));

  Future<NamedFile> row(String text) async => (await namedFileOf(db, fileKeyOf(content(text))))!;

  Future<FilesCopy> fromDrive({bool adopt = false}) => FilesCopy.prepare(
        db,
        from: DriveFileStorage(driveFiles),
        fromPlace: googleDrivePlace,
        to: to..closed = false,
        toPlace: testServerPlace,
        adopt: adopt,
      );

  Future<bool> run(FilesCopy copy, {bool Function()? shouldStop}) =>
      StorageCopy(copy.items).run(shouldStop: shouldStop ?? () => false, onProgress: () {});

  Future<void> copyAll({bool adopt = false}) async {
    FilesCopy copy = await fromDrive(adopt: adopt);
    expect(await run(copy), isTrue);
    await copy.finish();
  }

  // An import whose statement file a version before 1017 kept in Google Drive.
  Future<ExternalImport> addImport(String driveFileId) async {
    ExternalAccount account = await db.externalAccountsDao.createAccount(
      walletPk: "card",
      currency: "usd",
      name: "Meridian / Card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10, 1),
    );
    ExternalSource source = await db.externalAccountsDao
        .sourceOfKind(account.externalAccountPk, ExternalSourceKind.statement, label: "Statements");
    return db.into(db.externalImports).insertReturning(ExternalImportsCompanion.insert(
          externalSourceFk: source.externalSourcePk,
          externalAccountFk: account.externalAccountPk,
          periodStart: DateTime(2026, 11, 1),
          periodEnd: DateTime(2026, 11, 30),
          complete: true,
          status: ExternalImportStatus.applied,
          totalsCheck: ExternalTotalsCheck.passed,
          rowCount: 3,
          driveFileId: Value(driveFileId),
        ));
  }

  group('from Google Drive', () {
    test('files that only old links name get a row, and open without Google afterwards', () async {
      String receipt = driveFiles.addContent("2026-12-26-093000receipt.jpg", content("receipt"), mimeType: "image/jpeg");
      String onComposite = driveFiles.addContent("2026-12-25-101500bill.pdf", content("bill"));
      String statement = driveFiles.addContent("2026-11-30 Meridian - Card statement.csv", content("statement"));
      await addNote("shop", "Lunch ${driveLinkOf(receipt)}");
      await db.into(db.compositeTransactions).insert(CompositeTransactionsCompanion.insert(
          compositePk: const Value("receipt"), name: "Shop", note: Value(driveLinkOf(onComposite))));
      ExternalImport import = await addImport(statement);
      expect(await countFilesInDrive(db), 3);

      FilesCopy copy = await fromDrive();
      expect(copy.items, hasLength(3));
      expect(StorageCopy(copy.items).size, "receiptbillstatement".length);
      await copyAll();
      expect(to.files, {
        "Statements/Meridian - Card/2026-11-30 Meridian - Card statement.csv": content("statement"),
        "2026-12-26-093000receipt.jpg": content("receipt"),
        "2026-12-25-101500bill.pdf": content("bill"),
      });
      NamedFile file = await row("receipt");
      expect((file.provider, file.driveFileId, file.mimeType), (testServerPlace, receipt, "image/jpeg"));
      // The notes stay as they are, and the import leads to the row.
      expect((await db.getTransactionFromPk("shop")).note, "Lunch ${driveLinkOf(receipt)}");
      expect((await db.select(db.externalImports).getSingle()).namedFileFk, fileKeyOf(content("statement")));
      expect(import.namedFileFk, isNull);
      expect(await countFilesInDrive(db), 0);
      expect(driveFiles.files, hasLength(3));

      attachmentDriveFiles = () async => fail("Google was asked");
      files.local.copies.clear();
      NamedFile behind = (await namedFileInDrive(db, receipt))!;
      expect(await readNamedFile(db, behind.filePk), content("receipt"));
      expect((await fromDrive()).items, isEmpty);
    });

    test('new attachments keep their paths', () async {
      String id = driveFiles.addContent("2026-12-26-093000receipt.jpg", content("receipt"));
      await addRow("receipt", "2026-12-26-093000receipt.jpg", provider: googleDrivePlace, driveFileId: id);
      await copyAll();
      expect(to.files.keys, ["2026-12-26-093000receipt.jpg"]);
      NamedFile file = await row("receipt");
      expect((file.provider, file.driveFileId), (testServerPlace, id));
    });

    test('files that Cashcaval may not read are counted apart', () async {
      String known = driveFiles.addContent("bill.pdf", content("bill"));
      await addNote("a", "${driveLinkOf("cashew-file-1")} ${driveLinkOf(known)}");
      FilesCopy copy = await fromDrive();
      expect(copy.items, hasLength(1));
      expect(copy.unreadable, ["cashew-file-1"]);
      expect(copy.pickable, ["cashew-file-1"]);
    });

    test('a file that no list of Drive has is still there after a copy that broke off at its write', () async {
      String id = driveFiles.addContent("receipt.jpg", content("receipt"));
      driveFiles.trash(id);
      await addNote("a", driveLinkOf(id));
      to.beforeWrite = (_) => throw const StorageException(StorageProblem.unreachable);
      await expectLater(run(await fromDrive()), throwsA(isA<StorageCopyException>()));
      // The file has its row by now, and the app ends here.
      expect((await row("receipt")).provider, googleDrivePlace);
      to.beforeWrite = null;
      expect(await countFilesInDrive(db), 1);
      FilesCopy again = await fromDrive();
      expect(again.items, hasLength(1));
      expect(await run(again), isTrue);
      await again.finish();
      expect(to.files, {"receipt.jpg": content("receipt")});
      expect(await countFilesInDrive(db), 0);
    });

    test('a file with a row that is gone from Drive is counted apart', () async {
      await addRow("gone", "gone.pdf", provider: googleDrivePlace, driveFileId: "deleted-1");
      // Another storage has this one, so nobody misses the original in Drive.
      await addRow("elsewhere", "elsewhere.pdf", provider: "nas.example.org / Cashcaval", driveFileId: "deleted-2");
      FilesCopy copy = await fromDrive();
      expect(copy.items, isEmpty);
      expect(copy.unreadable, ["deleted-1"]);
      expect(copy.pickable, isEmpty, reason: "nobody can give access to it");
      await copy.finish();
      expect((await row("gone")).provider, googleDrivePlace);
    });

    test('a file that was changed in Drive or is gone by its turn does not count as copied', () async {
      String changed = driveFiles.addContent("bill.pdf", content("BILL"));
      await addRow("bill", "bill.pdf", provider: googleDrivePlace, driveFileId: changed);
      String gone = driveFiles.addContent("receipt.jpg", content("receipt"));
      await addNote("a", driveLinkOf(gone));
      FilesCopy files = await fromDrive();
      expect(files.items, hasLength(2));
      driveFiles.files.remove(gone);
      StorageCopy copy = StorageCopy(files.items);
      expect(await copy.run(shouldStop: () => false, onProgress: () {}), isTrue);
      expect((copy.copied, copy.count), (0, 2));
      expect(files.unreadable, [changed, gone]);
      expect(to.files, isEmpty);
    });

    test('a document of Google itself is left out', () async {
      driveFiles.files["google-document-1"] =
          (drive.File(id: "google-document-1", name: "Notes", mimeType: "application/vnd.google-apps.document"), "drive", false);
      await addNote("a", driveLinkOf("google-document-1"));
      FilesCopy copy = await fromDrive();
      expect(copy.items, isEmpty);
      expect(copy.unreadable, isEmpty);
    });

    test('two files with the same content become one, and both notes find it', () async {
      List<String> ids = [
        for (int i = 1; i <= 2; i++) driveFiles.addContent("2026-12-2$i-093000receipt.jpg", content("receipt")),
      ];
      await addNote("a", "First ${driveLinkOf(ids[0])}");
      await addNote("bb", "Second ${driveLinkOf(ids[1])} end");
      await copyAll();
      expect(to.files, hasLength(1));
      NamedFile file = await row("receipt");
      List<String> notes = [
        for (String pk in ["a", "bb"]) (await db.getTransactionFromPk(pk)).note,
      ];
      expect(file.driveFileId, ids[1]);
      expect(notes, ["First ${fileLinkOf(file.filePk)}", "Second ${driveLinkOf(ids[1])} end"]);
      expect(await countFilesInDrive(db), 0);
    });

    test('files of the same name get a number', () async {
      for (String text in ["one", "two"]) {
        await addNote(text + text, driveLinkOf(driveFiles.addContent("receipt.jpg", content(text))));
      }
      await copyAll();
      expect(to.files.keys, unorderedEquals(["receipt.jpg", "receipt (2).jpg"]));
      for (String text in ["one", "two"]) {
        expect(to.files[(await row(text)).path], content(text));
      }
    });

    test('goes on where it stopped, without reading a file twice', () async {
      for (String text in ["one", "three"]) {
        await addNote(text, driveLinkOf(driveFiles.addContent("$text.jpg", content(text))));
      }
      FilesCopy copy = await fromDrive();
      expect(await run(copy, shouldStop: () => to.files.isNotEmpty), isFalse);
      expect(to.files, hasLength(1));
      // The app ends here, so nothing says that the storage has changed.
      expect((await row("three")).provider, googleDrivePlace);
      FilesCopy again = await fromDrive();
      expect(again.items, hasLength(1));
      expect(await run(again), isTrue);
      await again.finish();
      expect(driveFiles.downloads, 2);
      expect([(await row("one")).provider, (await row("three")).provider], [testServerPlace, testServerPlace]);
    });

    test('a file that another device has copied already is left to the sync, or gets its row from here', () async {
      await addNote("a", driveLinkOf(driveFiles.addContent("receipt.jpg", content("receipt"))));
      to.files["receipt.jpg"] = content("receipt");
      expect((await fromDrive()).items, isEmpty);
      await copyAll(adopt: true);
      expect(to.writes, isEmpty);
      expect(driveFiles.downloads, 0);
      expect((await row("receipt")).provider, testServerPlace);
    });

    test('says which storage failed, and copies the rest later', () async {
      for (String text in ["one", "three"]) {
        await addNote(text, driveLinkOf(driveFiles.addContent("$text.jpg", content(text))));
      }
      FilesCopy copy = await fromDrive();
      StorageCopy files = StorageCopy(copy.items);
      Future<bool> go() => files.run(shouldStop: () => false, onProgress: () {});
      to.beforeWrite = (_) => throw const StorageException(StorageProblem.full, status: 507);
      await expectLater(go(), throwsA(isA<StorageCopyException>().having((e) => e.whileReading, "whileReading", false)));
      to.beforeWrite = null;
      driveFiles.readFailure = "The network dropped";
      await expectLater(go(), throwsA(isA<StorageCopyException>().having((e) => e.whileReading, "whileReading", true)));
      driveFiles.readFailure = null;
      expect(await go(), isTrue);
      expect(to.files, hasLength(2));
    });
  });

  group('from one server to another', () {
    late FakeFileStorage from;
    const String fromPlace = "nas.example.org / Cashcaval";
    setUp(() => from = FakeFileStorage());

    Future<FilesCopy> prepare() =>
        FilesCopy.prepare(db, from: from, fromPlace: fromPlace, to: to, toPlace: testServerPlace);

    test('copies what the old one has, and leaves out files that wait or are missing', () async {
      from.files["a.pdf"] = content("one");
      await addRow("one", "a.pdf", provider: fromPlace);
      await addRow("missing", "b.pdf", provider: fromPlace);
      await addFile(db, bytes: content("waits"), path: "c.pdf");
      FilesCopy copy = await prepare();
      expect(copy.items, hasLength(1));
      expect(await run(copy), isTrue);
      expect((await row("one")).provider, fromPlace, reason: "the old storage is still in use");
      await copy.finish();
      expect(to.files, {"a.pdf": content("one")});
      expect(from.files, {"a.pdf": content("one")});
      expect(from.writes, isEmpty);
      expect((await row("one")).provider, testServerPlace);
      expect((await row("missing")).provider, fromPlace);
      expect((await row("waits")).provider, "");
    });

    test('a file with the path in the new one stays, and the copy gets a number', () async {
      from.files["a.pdf"] = content("one");
      to.files["a.pdf"] = content("somebody else's");
      await addRow("one", "a.pdf", provider: fromPlace);
      FilesCopy copy = await prepare();
      expect(await run(copy), isTrue);
      expect((await row("one")).path, "a.pdf", reason: "the old storage still has it there");
      await copy.finish();
      expect((await row("one")).path, "a (2).pdf");
      expect(to.files["a.pdf"], content("somebody else's"));
    });

    test('a file with other content is not copied, and its row stays', () async {
      from.files["bill.pdf"] = content("BILL");
      await addRow("bill", "bill.pdf", provider: fromPlace);
      FilesCopy copy = await prepare();
      expect(await run(copy), isTrue);
      await copy.finish();
      expect(to.files, isEmpty);
      expect((await row("bill")).provider, fromPlace);
    });

    test('a path that leads out of the folder is neither read nor written', () async {
      from.files["bill.pdf"] = content("bill");
      await addRow("bill", "../bill.pdf", provider: fromPlace);
      FilesCopy copy = await prepare();
      expect(copy.items, isEmpty);
      expect((await row("bill")).path, "../bill.pdf");
    });

    test('a folder that the user copied by hand needs no copy, and the rows name the new storage', () async {
      from.files["a.pdf"] = to.files["a.pdf"] = content("one");
      await addRow("one", "a.pdf", provider: fromPlace);
      FilesCopy copy = await prepare();
      expect(copy.items, isEmpty);
      await copy.finish();
      expect((await row("one")).provider, testServerPlace);
    });

    test('takes the copy on the device instead of reading the old storage', () async {
      from.files["a.pdf"] = content("one");
      await addRow("one", "a.pdf", provider: fromPlace);
      files.local.copies[fileKeyOf(content("one"))] = content("one");
      FilesCopy copy = await prepare();
      from.failure = const StorageException(StorageProblem.unreachable);
      expect(await run(copy), isTrue);
      expect(to.files, hasLength(1));
    });
  });

  test('to Google Drive, the rows get the ids of the new files', () async {
    to.files["a.pdf"] = content("one");
    await addRow("one", "a.pdf", provider: testServerPlace);
    FilesCopy copy = await FilesCopy.prepare(db,
        from: to, fromPlace: testServerPlace, to: DriveFileStorage(driveFiles), toPlace: googleDrivePlace);
    expect(await run(copy), isTrue);
    await copy.finish();
    NamedFile file = await row("one");
    expect(file.provider, googleDrivePlace);
    expect(driveFiles.files[file.driveFileId]!.$1.name, "a.pdf");
  });
}

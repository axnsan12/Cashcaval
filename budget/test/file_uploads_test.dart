import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpOverrides;

import 'package:budget/database/tables.dart';
import 'package:budget/struct/attachmentCompression.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/files/attachFiles.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/storage/webDavStorage.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/dav_server.dart';
import 'helpers/file_storage.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// The files on their way to the storage (docs/features/storage.md §8). Data is invented.

Uint8List content(String text) => utf8.encode(text);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late TestFiles files;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await loadTestSettings();
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    files = await connectTestFiles();
  });
  tearDown(() => db.close());

  Future<String> add(String text, {String path = "note.txt"}) => addFile(db, bytes: content(text), path: path);
  Future<NamedFile> row(String filePk) async => (await namedFileOf(db, filePk))!;

  Future<int> upload({bool Function()? shouldStop}) => uploadWaitingFiles(
        db,
        files.storage..closed = false,
        place: testServerPlace,
        shouldStop: shouldStop ?? () => false,
      );

  group('adding a file', () {
    test('keeps it on the device and gives it a row without a place', () async {
      String filePk = await add("Boiler service", path: "2026-12-26-093000boiler.pdf");
      expect(files.local.waitingFiles.keys, [filePk]);
      NamedFile file = await row(filePk);
      expect((file.provider, file.path, file.size), ("", "2026-12-26-093000boiler.pdf", 14));
      expect(file.mimeType, "application/pdf");
      expect(fileUploads.waiting, {filePk});
      expect(global.sharedPreferences.getBool(filesWaitingPreference), isTrue);
      expect(files.storage.files, isEmpty);
    });

    test('twice leaves one row and one file', () async {
      String filePk = await add("One");
      await upload();
      expect(await add("One", path: "other.txt"), filePk);
      expect((await row(filePk)).provider, testServerPlace);
      expect(await upload(), 1);
      expect(files.storage.files.keys, ["note.txt"]);
      expect(files.storage.writes, hasLength(1));
      expect(await db.select(db.namedFiles).get(), hasLength(1));
    });

    test('brings it back when it went missing in the storage', () async {
      await add("One");
      await upload();
      files.storage.files.clear();
      await add("One");
      await upload();
      expect(files.storage.files["note.txt"], content("One"));
    });

    test('with a path that another file has takes the next one', () async {
      await add("One");
      expect((await row(await add("Two"))).path, "note (2).txt");
    });
  });

  group('uploading', () {
    test('stores where each file is, and keeps a copy on the device', () async {
      List<String> keys = [await add("One"), await add("Two", path: "Statements/ING/a.pdf")];
      expect(await upload(), 2);
      expect(files.storage.writes, ["note.txt", "Statements/ING/a.pdf"]);
      for (String filePk in keys) {
        expect((await row(filePk)).provider, testServerPlace);
      }
      expect(files.local.waitingFiles, isEmpty);
      expect(files.local.copies.keys, keys);
      expect(await upload(), 0);
    });

    test('of a file that another one with the name is in front of gives it a number', () async {
      files.storage.files["note.txt"] = content("From another device");
      String filePk = await add("One");
      await upload();
      expect((await row(filePk)).path, "note (2).txt");
      expect(files.storage.files["note.txt"], content("From another device"));
    });

    test('goes on after the app ended between the upload and the row', () async {
      String filePk = await add("One");
      // The storage has the file, and the device doesn't know.
      files.storage.files["note.txt"] = content("One");
      expect(await upload(), 1);
      expect(files.storage.writes, isEmpty);
      expect((await row(filePk)).provider, testServerPlace);
    });

    test('goes on after the app ended between the row and the copy', () async {
      String filePk = await add("One");
      await upload();
      files.local.waitingFiles[filePk] = content("One");
      expect(await upload(), 1);
      expect(files.storage.files, hasLength(1));
      expect(files.local.waitingFiles, isEmpty);
    });

    test('leaves a file without a row on the device, until the row is back', () async {
      String filePk = await add("One");
      NamedFile file = await row(filePk);
      await db.delete(db.namedFiles).go();
      expect(await upload(), 0);
      expect(files.local.waitingFiles.keys, [filePk]);
      await db.into(db.namedFiles).insert(file);
      expect(await upload(), 1);
    });

    test('does not send a file whose content changed on the device', () async {
      String filePk = await add("One");
      files.local.waitingFiles[filePk] = content("damaged");
      expect(await upload(), 0);
      expect(files.storage.files, isEmpty);
    });

    test('goes on with the others when the storage refuses one file, and tells at the end', () async {
      await add("One", path: "refused.txt");
      await add("Two");
      files.storage.beforeWrite = (path) {
        if (path == "refused.txt") throw const StorageException(StorageProblem.failed, status: 400);
      };
      await expectLater(upload(), throwsA(isA<StorageException>()));
      expect(files.storage.files.keys, ["note.txt"]);
      expect(files.local.waitingFiles, hasLength(1));
    });

    test('ends at the first file when the storage has a problem', () async {
      await add("One");
      await add("Two");
      for (StorageProblem problem in [StorageProblem.unreachable, StorageProblem.refused, StorageProblem.full]) {
        int tries = 0;
        files.storage.beforeWrite = (_) {
          tries++;
          throw StorageException(problem);
        };
        await expectLater(upload(), throwsA(isA<StorageException>()));
        expect(tries, 1, reason: problem.name);
      }
      expect(files.local.waitingFiles, hasLength(2));
    });

    test('keeps the place that a sync brought meanwhile', () async {
      String filePk = await add("One");
      files.storage.beforeWrite = (_) => unawaited(
            (db.update(db.namedFiles)..where((f) => f.filePk.equals(filePk)))
                .write(const NamedFilesCompanion(driveFileId: Value("invented-drive-id"))),
          );
      await upload();
      NamedFile file = await row(filePk);
      expect((file.provider, file.driveFileId), (testServerPlace, "invented-drive-id"));
    });

    test('leaves the row at the file of another device that was faster', () async {
      String filePk = await add("One");
      files.storage.beforeWrite = (_) {
        files.storage.files["theirs.txt"] = content("One");
        unawaited((db.update(db.namedFiles)..where((f) => f.filePk.equals(filePk)))
            .write(const NamedFilesCompanion(provider: Value(testServerPlace), path: Value("theirs.txt"))));
      };
      expect(await upload(), 1);
      expect((await row(filePk)).path, "theirs.txt");
      expect(files.local.waitingFiles, isEmpty);
    });

    test('takes the name alone from a path that leads out of the folder', () async {
      String filePk = await add("One");
      await db.update(db.namedFiles).write(const NamedFilesCompanion(path: Value("../../other/note.txt")));
      expect(await upload(), 1);
      expect(files.storage.files.keys, ["note.txt"]);
      expect((await row(filePk)).path, "note.txt");
    });
  });

  group('the uploads of the app', () {
    test('end with nothing waiting, and tell how far they are', () async {
      String filePk = await add("One");
      List<(String?, double)> seen = [];
      void listen() => seen.add((fileUploads.current, fileUploads.share));
      fileUploads.addListener(listen);
      addTearDown(() => fileUploads.removeListener(listen));
      await fileUploads.run();
      expect(seen.first, (filePk, 0));
      expect(seen.any((step) => step.$1 == filePk && step.$2 > 0), isTrue);
      expect(fileUploads.waiting, isEmpty);
      expect(fileUploads.problem, isNull);
      expect(fileUploads.current, isNull);
      expect(global.sharedPreferences.getBool(filesWaitingPreference), isFalse);
    });

    test('find what waited when the app ended', () async {
      await add("One");
      fileUploads.reset();
      await fileUploads.run();
      expect(files.storage.files, hasLength(1));
    });

    test('take a file that is added while one is on its way', () async {
      await add("One");
      Completer<void> hold = files.storage.waitBeforeWrite = Completer();
      Future<void> running = fileUploads.run();
      await waitUntil(() => fileUploads.current != null);
      await add("Two");
      Future<void> second = fileUploads.run();
      hold.complete();
      await Future.wait([running, second]);
      expect(files.storage.writes, ["note.txt", "note (2).txt"]);
      expect(files.storage.files, hasLength(2));
    });

    test('keep the file and the reason when the storage is out of reach, and go on later', () async {
      String filePk = await add("One");
      files.storage.failure = const StorageException(StorageProblem.unreachable);
      await fileUploads.run();
      expect((fileUploads.problem as StorageException).problem, StorageProblem.unreachable);
      expect(fileUploads.waiting, {filePk});
      files.storage.failure = null;
      // The last try is a moment ago.
      await fileUploads.runIfDue();
      expect(files.storage.files, isEmpty);
      await fileUploads.runIfDue(networkChanged: true);
      expect(files.storage.files, hasLength(1));
      expect(fileUploads.problem, isNull);
    });

    test('know the half file of a job that was cut off after the app had started', () async {
      await add("One and more");
      files.storage.files["note.txt"] = content("One");
      // The job notes the file in its own isolate, and this one has read its notes before.
      SharedPreferences seen = global.sharedPreferences;
      SharedPreferences.setMockInitialValues({
        for (String key in seen.getKeys()) key: seen.get(key)!,
        "fileBeingWritten":
            json.encode({"place": testServerPlace, "path": "note.txt", "file": fileKeyOf(content("One and more"))}),
      });
      expect(seen.getString("fileBeingWritten"), isNull);
      await fileUploads.run();
      expect(files.storage.files, {"note.txt": content("One and more")});
    });

    test('try a refused password only once', () async {
      await add("One");
      files.storage.failure = const StorageException(StorageProblem.refused, status: 401);
      await fileUploads.run();
      expect(storageRefused, isTrue);
      expect(storageSignInFailed, isTrue);
      int calls = files.storage.calls;
      await fileUploads.run();
      expect(files.storage.calls, calls);
      storageRefused = false;
    });

    test('stop for a change of the storage, and the file goes to the new one', () async {
      String filePk = await add("One");
      Completer<void> hold = files.storage.waitBeforeWrite = Completer();
      Future<void> running = fileUploads.run();
      await waitUntil(() => fileUploads.current != null);
      TestFiles next = TestFiles();
      Future<void> change = fileUploads.whilePaused(() async {
        // Nothing starts while the user decides.
        await fileUploads.run();
        openFileStorage = (_, {password, byUser = false}) async => next.storage..closed = false;
        await saveWebDavConnection(
          const StorageConnection.webDav(address: "https://nas.example.org/dav", user: "mira", folder: "Cashcaval"),
          "invented-password",
        );
      });
      // The closed connection ends the request.
      hold.complete();
      await Future.wait([running, change]);
      await waitUntil(() => fileUploads.waiting.isEmpty && !fileUploads.isRunning);
      expect(files.storage.files, isEmpty);
      expect(next.storage.files.keys, ["note.txt"]);
      expect((await row(filePk)).provider, "nas.example.org / Cashcaval");
    });

    test('wait for the user on a server that names no realm, and send it no password before', () async {
      HttpOverrides.global = null;
      DavServer server = await DavServer.start();
      addTearDown(server.stop);
      server.challenge = null;
      await saveWebDavConnection(
        StorageConnection.webDav(
            address: server.address.toString(), user: DavServer.user, folder: "Cashcaval", serverMark: "401"),
        DavServer.password,
      );
      openFileStorage = (connection, {password, byUser = false}) async => WebDavStorage(
            address: server.address,
            user: DavServer.user,
            password: DavServer.password,
            folder: connection.folder,
            serverMark: connection.serverMark,
            byUser: byUser,
          );
      String filePk = await add("One");
      await fileUploads.run();
      expect((fileUploads.problem as StorageException).problem, StorageProblem.needsUser);
      expect(fileUploads.waiting, {filePk});
      expect(server.passwords, [null]);
      await fileUploads.run(interactive: true);
      expect(fileUploads.problem, isNull);
      expect(fileUploads.waiting, isEmpty);
      expect(server.files["Cashcaval/note.txt"], content("One"));
    });

    test('wait without a storage', () async {
      await deleteStorageConnection();
      await add("One");
      await fileUploads.run();
      expect(fileUploads.waiting, hasLength(1));
      expect(files.storage.calls, 0);
    });
  });

  group('attaching to a saved entry', () {
    setUp(() async {
      await db.into(db.wallets).insert(WalletsCompanion.insert(walletPk: const Value("card"), name: "Card", order: 0));
      await db
          .into(db.categories)
          .insert(CategoriesCompanion.insert(categoryPk: const Value("food"), name: "Food", order: 0));
    });

    Future<void> shop(String note) => db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: const Value("shop"),
          name: "Shop",
          amount: -5,
          note: note,
          categoryFk: "food",
          walletFk: const Value("card"),
          dateTimeModified: Value(DateTime(2026, 3, 1)),
        ));
    const CashcavalEntryRef entry = CashcavalEntryRef(transactionPk: "shop");
    PreparedAttachment file(String text) => PreparedAttachment(name: "$text.txt", bytes: content(text));

    test('puts each link on a line of its own, before anything is uploaded', () async {
      await shop("Weekly shopping\n");
      await attachToEntry(db, entry, [file("One"), file("Two"), file("One")]);
      expect((await db.getTransactionFromPk("shop")).note.split("\n"), [
        "Weekly shopping",
        for (String text in ["One", "Two"]) fileLinkOf(fileKeyOf(content(text))),
      ]);
      expect((await db.getTransactionFromPk("shop")).dateTimeModified!.isAfter(DateTime(2026, 3, 1)), isTrue);
      expect(files.local.waitingFiles, hasLength(2));
      expect(files.storage.files, isEmpty);
    });

    test('adds no file whose link does not fit the note', () async {
      await shop("x" * (NOTE_LIMIT - 60));
      await expectLater(attachToEntry(db, entry, [file("One"), file("Two")]), throwsA(isA<NoteFullException>()));
      expect(files.local.waitingFiles, hasLength(1));
      expect((await db.getTransactionFromPk("shop")).note, hasLength(NOTE_LIMIT - 2));
    });

    test('works on the note of a composite, and leaves an entry alone that is gone', () async {
      await db.into(db.compositeTransactions).insert(
          CompositeTransactionsCompanion.insert(compositePk: const Value("receipt"), name: "Shop"));
      await attachToEntry(db, const CashcavalEntryRef(compositePk: "receipt"), [file("One")]);
      expect((await db.select(db.compositeTransactions).getSingle()).note, fileLinkOf(fileKeyOf(content("One"))));
      await attachToEntry(db, const CashcavalEntryRef(transactionPk: "gone"), [file("Two")]);
      expect(files.local.waitingFiles, hasLength(1));
    });
  });
}

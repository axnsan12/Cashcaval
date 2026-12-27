import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/files/fileReader.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/files/localFiles.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/memory_local_files.dart';
import 'helpers/file_storage.dart';
import 'helpers/passing_time.dart';
import 'helpers/sync_harness.dart';
import 'helpers/widget_harness.dart';

// The rows of files on several devices that share one storage (docs/features/storage.md §8). Data is invented.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;
  late DateTime now;
  late FakeRemote remote;
  late TestFiles files;
  late Device a, b;
  late Map<Device, LocalFiles> onDevice;
  DateTime clock() => now;
  final Uint8List bill = utf8.encode("%PDF-1.7 invented bill");

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await loadTestSettings();
    folder = Directory.systemTemp.createTempSync('cashcaval-files-sync');
    now = DateTime(2026, 12, 27, 10);
    remote = FakeRemote(clock);
    files = await connectTestFiles();
    a = Device("a", folder);
    b = Device("b", folder);
    onDevice = {a: MemoryLocalFiles(), b: MemoryLocalFiles()};
  });
  tearDown(() async {
    await a.db.close();
    await b.db.close();
    folder.deleteSync(recursive: true);
  });

  Future<T> on<T>(Device device, Future<T> Function() action) {
    global.database = device.db;
    localFiles = onDevice[device]!;
    return action();
  }

  Future<String> add(Device device, String path) => on(device, () => addFile(device.db, bytes: bill, path: path));
  Future<int> upload(Device device) => on(
        device,
        () => uploadWaitingFiles(device.db, files.storage..closed = false,
            place: testServerPlace, shouldStop: () => false),
      );
  Future<void> sync(Device device) => on(device, () => device.sync(remote, clock: clock));
  Future<List<NamedFile>> rows(Device device) => device.db.select(device.db.namedFiles).get();

  test('a file of one device opens on the other, once it is uploaded', () async {
    String filePk = await add(a, "2026-12-27-100000bill.pdf");
    await sync(a);
    await sync(b);
    await expectLater(
      on(b, () => readNamedFile(b.db, filePk)),
      throwsA(isA<FileProblemException>().having((e) => e.problem, "problem", FileProblem.notUploaded)),
    );
    await upload(a);
    // Without another sync, because the path is the one that the row had from the start.
    expect(await on(b, () => readNamedFile(b.db, filePk)), bill);
  });

  test('the same file on two devices that are apart ends as one row with one place', () async {
    String filePk = await add(a, "2026-12-27-100000bill.pdf");
    await upload(a);
    await sync(a);
    await letTimePass([a.db]);
    // Added later, under another name, and not uploaded yet. Its row is the newer one.
    await add(b, "2026-12-27-110000copy.pdf");
    await sync(b);
    await sync(a);
    await sync(b);
    for (Device device in [a, b]) {
      NamedFile file = (await rows(device)).single;
      expect((file.filePk, file.provider, file.path), (filePk, testServerPlace, "2026-12-27-100000bill.pdf"));
    }
    expect(await upload(b), 1);
    expect(files.storage.files.keys, ["2026-12-27-100000bill.pdf"]);
    expect(onDevice[b]!.waiting(), completion(isEmpty));
  });

  test('the same file that two devices uploaded before they synced ends as one row, and both files stay', () async {
    String filePk = await add(a, "2026-12-27-100000bill.pdf");
    await upload(a);
    await letTimePass([a.db]);
    await add(b, "2026-12-27-110000copy.pdf");
    await upload(b);
    for (Device device in [a, b, a, b]) {
      await sync(device);
    }
    NamedFile file = (await rows(a)).single;
    expect((await rows(b)).single, file);
    expect(files.storage.files.keys, unorderedEquals(["2026-12-27-100000bill.pdf", "2026-12-27-110000copy.pdf"]));
    for (Device device in [a, b]) {
      expect(await upload(device), 0);
      onDevice[device] = MemoryLocalFiles();
      expect(await on(device, () => readNamedFile(device.db, filePk)), bill);
    }
    expect(files.storage.files.keys, contains(file.path));
    expect(files.storage.writes, hasLength(2));
  });

  test('a copy to another storage on one device does not take the id in Google Drive away', () async {
    String filePk = await add(a, "bill.pdf");
    await (a.db.update(a.db.namedFiles)..where((f) => f.filePk.equals(filePk)))
        .write(const NamedFilesCompanion(provider: Value("drive.google.com / Cashcaval"), driveFileId: Value("d1")));
    await sync(a);
    await sync(b);
    await letTimePass([a.db, b.db]);
    await upload(a);
    await sync(a);
    await sync(b);
    NamedFile file = (await rows(b)).single;
    expect((file.provider, file.driveFileId), (testServerPlace, "d1"));
  });
}

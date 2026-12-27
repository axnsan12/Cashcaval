import 'dart:typed_data';

import 'package:budget/struct/cloudBackups.dart';
import 'package:budget/struct/storage/driveFileStorage.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageCopy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/drive/v3.dart' as drive;

import 'fakes/fake_drive_files.dart';
import 'fakes/fake_file_storage.dart';

// Copying the cloud backups to another storage (docs/features/storage.md §8). Data is invented.

String backupOf(int day) => "cashcaval-2026-12-${day.toString().padLeft(2, "0")}-090000-Pixel-v1016.sqlite";

Uint8List content(int length) => Uint8List.fromList(List.filled(length, 7));

void main() {
  late FakeFileStorage from;
  late FakeFileStorage to;

  setUp(() {
    from = FakeFileStorage();
    to = FakeFileStorage();
    for (int day in [1, 2, 3]) {
      from.files["$backupsFolder/${backupOf(day)}"] = content(day * 10);
    }
  });

  Future<StorageCopy> prepareCopy(List<CloudBackup> backups, FileStorage to) async =>
      StorageCopy(await backupsToCopy(backups, to));

  Future<StorageCopy> prepare() async => prepareCopy(await CloudBackups(from).list(), to);

  Future<bool> run(StorageCopy copy, {bool Function()? shouldStop, void Function()? onProgress}) =>
      copy.run(shouldStop: shouldStop ?? () => false, onProgress: onProgress ?? () {});

  test('copies the backups that the new storage lacks, newest first, and leaves the old ones', () async {
    to.files["$backupsFolder/${backupOf(2)}"] = content(20);
    to.files["$backupsFolder/holiday.txt"] = content(1);
    StorageCopy copy = await prepare();
    expect((copy.count, copy.size, copy.copied, copy.copiedSize), (2, 40, 0, 0));
    List<(int, int)> progress = [];
    expect(await run(copy, onProgress: () => progress.add((copy.copied, copy.copiedSize))), isTrue);
    expect(progress, [(1, 30), (2, 40)]);
    for (int day in [1, 2, 3]) {
      expect(to.files["$backupsFolder/${backupOf(day)}"], content(day * 10));
    }
    expect(to.files, hasLength(4));
    expect(from.files, hasLength(3));
    expect((await prepare()).count, 0);
  });

  test('replaces a backup whose upload was cut off, also in Google Drive', () async {
    FakeDriveFiles files = FakeDriveFiles();
    DriveFileStorage drive = DriveFileStorage(files);
    await drive.write("$backupsFolder/${backupOf(3)}", content(4));
    StorageCopy copy = await prepareCopy(await CloudBackups(from).list(), drive);
    expect(copy.count, 3);
    expect(await run(copy), isTrue);
    List<CloudBackup> copied = await CloudBackups(drive).list();
    expect(copied.map((backup) => backup.name), [backupOf(3), backupOf(2), backupOf(1)]);
    expect(files.files.values.where((file) => file.$1.name == backupOf(3)), hasLength(1));
  });

  test('goes on after a failure where it stopped, and says which storage failed', () async {
    StorageCopy copy = await prepare();
    await expectLater(
      run(copy, onProgress: () => to.failure = const StorageException(StorageProblem.full, status: 507)),
      throwsA(isA<StorageCopyException>()
          .having((e) => e.whileReading, "whileReading", isFalse)
          .having((e) => (e.cause as StorageException).problem, "problem", StorageProblem.full)),
    );
    expect(copy.copied, 1);
    to.failure = null;
    from.failure = const StorageException(StorageProblem.unreachable);
    await expectLater(
      run(copy),
      throwsA(isA<StorageCopyException>().having((e) => e.whileReading, "whileReading", isTrue)),
    );
    from.failure = null;
    int calls = to.calls;
    expect(await run(copy), isTrue);
    expect(copy.copied, 3);
    expect(to.calls - calls, 2);
    expect(to.files, hasLength(3));
  });

  test('leaves out a backup that is gone by now, and ends when it is stopped', () async {
    StorageCopy copy = await prepare();
    from.files.remove("$backupsFolder/${backupOf(3)}");
    expect(await run(copy, shouldStop: () => to.files.isNotEmpty), isFalse);
    expect(to.files.keys, ["$backupsFolder/${backupOf(2)}"]);
    expect(copy.copied, 1);
    expect(await run(copy), isTrue);
    expect(to.files, hasLength(2));
    expect((copy.copied, copy.count), (2, 3));
  });

  test("the older backups of Google Drive get their time into the name, and rotation keeps them", () async {
    FakeDriveFiles files = FakeDriveFiles();
    for (int month in [1, 2]) {
      String id = files.add(
        drive.File()
          ..name = "db-v49-Pixel.sqlite"
          ..size = "$month"
          ..modifiedTime = DateTime(2024, month, 5, 8, 30),
        space: "appDataFolder",
      );
      files.contents[id] = content(month);
    }
    List<CloudBackup> older = await listOlderDriveBackups(files, (_) => false);
    StorageCopy copy = await prepareCopy(older, to);
    expect(copy.count, 2);
    expect(await run(copy), isTrue);
    List<String> names = [
      "cashcaval-2024-02-05-083000-Pixel-v49-manual.sqlite",
      "cashcaval-2024-01-05-083000-Pixel-v49-manual.sqlite",
    ];
    expect((await CloudBackups(to).list()).map((backup) => backup.name), names);
    expect(to.files["$backupsFolder/${names.last}"], content(1));
    expect(await CloudBackups(to).rotate(DateTime(2026, 12, 27)), 0);
    expect((await prepareCopy(older, to)).count, 0);
  });
}

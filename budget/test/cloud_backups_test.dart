import 'dart:typed_data';

import 'package:budget/struct/cloudBackups.dart';
import 'package:budget/struct/driveFolders.dart';
import 'package:budget/struct/storage/driveFileStorage.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/drive/v3.dart' as drive;

import 'fakes/fake_drive_files.dart';
import 'fakes/fake_file_storage.dart';

void main() {
  test(
    'backup names carry the time, the device, the schema and a manual mark',
    () {
      DateTime time = DateTime(2026, 12, 17, 9, 5, 7);
      expect(
        cloudBackupName(time, "Pixel", 1000),
        "cashcaval-2026-12-17-090507-Pixel-v1000.sqlite",
      );
      String manual = cloudBackupName(time, "Pixel", 1000, manual: true);
      expect(manual, "cashcaval-2026-12-17-090507-Pixel-v1000-manual.sqlite");
      expect(isManualCloudBackup(manual), isTrue);
      expect(
        isManualCloudBackup("cashcaval-2026-12-17-090507-Pixel-v1000.sqlite"),
        isFalse,
      );
    },
  );

  test('a backup name gives its time, and a device name in it is a file name', () {
    DateTime time = DateTime(2026, 12, 17, 9, 5, 7);
    expect(cloudBackupTime(cloudBackupName(time, "Pixel", 1000)), time);
    expect(cloudBackupTime(cloudBackupName(time, "Pixel", 1000, manual: true)), time);
    expect(cloudBackupTime("db-v49-Pixel.sqlite"), isNull);
    expect(cloudBackupName(time, "A/B: C", 1000), "cashcaval-2026-12-17-090507-A_B_ C-v1000.sqlite");
  });

  // The Backups folder on both kinds of storage.
  for (var (String storage, FileStorage Function() open) in [
    ("Google Drive", () => DriveFileStorage(FakeDriveFiles())),
    ("a folder", () => FakeFileStorage()),
  ]) {
    test('rotation on $storage keeps the tiers, the manual backups and the files of the user', () async {
      FileStorage files = open();
      CloudBackups backups = CloudBackups(files);
      DateTime now = DateTime(2026, 12, 17, 20);
      for (int day = 0; day < 60; day++) {
        await backups.upload(cloudBackupName(DateTime(2026, 12, 17 - day, 9), "Pixel", 1000), content(3));
      }
      await backups.upload(cloudBackupName(DateTime(2026, 6, 1), "Pixel", 1000, manual: true), content(1));
      await files.write("Backups/my copy.sqlite", content(1));
      await files.write("Backups/notes.txt", content(1));
      int deleted = await backups.rotate(now);
      List<CloudBackup> left = await backups.list();
      expect(deleted, greaterThan(40));
      // The list holds the user's copy, and not the text file.
      expect(left.length, 62 - deleted);
      expect(left.where((backup) => isManualCloudBackup(backup.name)), hasLength(1));
      expect(left.map((backup) => backup.name), contains("my copy.sqlite"));
      expect(left.first.createdAt, DateTime(2026, 12, 17, 9));
      expect(left.first.size, 3);
      expect(await left.first.read(), content(3));
      await left.first.delete();
      expect((await backups.list()).first.createdAt, DateTime(2026, 12, 16, 9));
    });
  }

  test('Google Drive gets its folders with the first backup, once, and again when they are gone', () async {
    FakeDriveFiles fake = FakeDriveFiles();
    CloudBackups backups = CloudBackups(DriveFileStorage(fake));
    expect(await backups.list(), isEmpty);
    expect(fake.creates, 0);
    await backups.upload("a.sqlite", content(1));
    await backups.upload("b.sqlite", content(1));
    // Two folders and two files.
    expect(fake.creates, 4);
    drive.File folder = fake.files.values.map((entry) => entry.$1).singleWhere((file) => file.name == backupsFolder);
    expect(fake.files[folder.parents!.single]!.$1.name, cashcavalDriveFolderName);

    fake.files[folder.id!] = (folder, "drive", true);
    expect(await backups.list(), isEmpty);
    await backups.upload("c.sqlite", content(1));
    expect((await backups.list()).single.name, "c.sqlite");
  });

  test(
    'older backups come from the app-data folder without the sync files',
    () async {
      FakeDriveFiles fake = FakeDriveFiles();
      // Cashew gave the backups of one device the same name.
      List<String> ids = [
        for (int day in [1, 2])
          fake.add(
            drive.File()
              ..name = "db-v49-Pixel.sqlite"
              ..modifiedTime = DateTime(2026, 1, day),
            space: "appDataFolder",
          ),
      ];
      fake.add(
        drive.File()
          ..name = "syncdb.sqlite"
          ..modifiedTime = DateTime(2026, 1, 2),
        space: "appDataFolder",
      );
      fake.contents[ids[0]] = content(1);
      fake.contents[ids[1]] = content(2);
      List<CloudBackup> older = await listOlderDriveBackups(fake, (name) => name == "syncdb.sqlite");
      expect(older.map((backup) => backup.createdAt), [DateTime(2026, 1, 2), DateTime(2026, 1, 1)]);
      expect(older.every((backup) => backup.isOlder), isTrue);
      expect(await older.first.read(), content(2));
      await older.last.delete();
      expect(fake.files.keys, isNot(contains(ids[0])));
      expect(fake.files.keys, contains(ids[1]));
    },
  );
}

Uint8List content(int length) => Uint8List.fromList(List.filled(length, 7));

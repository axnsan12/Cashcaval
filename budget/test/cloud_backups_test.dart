import 'package:budget/struct/cloudBackups.dart';
import 'package:budget/struct/driveFolders.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/drive/v3.dart' as drive;

import 'fakes/fake_drive_files.dart';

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

  test('the folders are created once and found again', () async {
    FakeDriveFiles fake = FakeDriveFiles();
    CloudBackups backups = CloudBackups(fake);
    String first = await backups.folderId();
    String second = await backups.folderId();
    expect(second, first);
    expect(fake.creates, 2);
    drive.File folder = fake.files[first]!.$1;
    expect(folder.name, backupsDriveFolderName);
    expect(fake.files[folder.parents!.single]!.$1.name, cashcavalDriveFolderName);
  });

  test('a trashed or deleted folder is made again', () async {
    FakeDriveFiles fake = FakeDriveFiles();
    CloudBackups backups = CloudBackups(fake);
    String first = await backups.folderId();
    fake.files[first] = (fake.files[first]!.$1, "drive", true);
    String second = await backups.folderId();
    expect(second, isNot(first));
    fake.files.remove(second);
    expect(await backups.folderId(), isNot(second));
  });

  test('uploads land in the Backups folder, and rotation keeps the tiers and manual backups', () async {
    FakeDriveFiles fake = FakeDriveFiles();
    CloudBackups backups = CloudBackups(fake);
    DateTime now = DateTime(2026, 12, 17, 20);
    for (int day = 0; day < 60; day++) {
      DateTime time = DateTime(2026, 12, 17 - day, 9);
      await backups.upload(cloudBackupName(time, "Pixel", 1000), [
        1,
        2,
        3,
      ], now: time);
    }
    DateTime old = DateTime(2026, 6, 1);
    await backups.upload(cloudBackupName(old, "Pixel", 1000, manual: true), [
      1,
    ], now: old);
    int deleted = await backups.rotate(now);
    List<drive.File> left = await backups.list();
    expect(deleted, greaterThan(40));
    expect(left.length, 61 - deleted);
    expect(left.any((file) => isManualCloudBackup(file.name)), isTrue);
    expect(left.first.modifiedTime, DateTime(2026, 12, 17, 9).toUtc());
  });

  test(
    'older backups come from the app-data folder without the sync files',
    () async {
      FakeDriveFiles fake = FakeDriveFiles();
      fake.add(
        drive.File()
          ..name = "db-v49-Pixel.sqlite"
          ..modifiedTime = DateTime(2026, 1, 1),
        space: "appDataFolder",
      );
      fake.add(
        drive.File()
          ..name = "syncdb.sqlite"
          ..modifiedTime = DateTime(2026, 1, 2),
        space: "appDataFolder",
      );
      List<drive.File> older = await CloudBackups(fake)
          .listOlder((name) => name == "syncdb.sqlite");
      expect(older.map((file) => file.name), ["db-v49-Pixel.sqlite"]);
    },
  );
}

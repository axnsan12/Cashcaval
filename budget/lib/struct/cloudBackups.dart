import 'dart:typed_data';

import 'package:budget/struct/backupRetention.dart';
import 'package:budget/struct/driveFolders.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:googleapis/drive/v3.dart' as drive;

// Cashcaval's cloud backups: database snapshots in the Backups folder of the storage, where the user can see and
// download them without Cashcaval. In Google Drive, backups from before this folder existed stay in the app-data
// folder; Cashcaval lists them as older backups and writes no new ones there.

const String backupsFolder = "Backups";
const String _manualSuffix = "-manual";

String _two(int value) => value.toString().padLeft(2, "0");

// cashcaval-<yyyy-MM-dd-HHmmss>-<device>-v<schema>.sqlite, with -manual before the extension for a backup
// the user started.
String cloudBackupName(
  DateTime time,
  String device,
  int schemaVersion, {
  bool manual = false,
}) {
  String stamp =
      time.year.toString() +
      "-" +
      _two(time.month) +
      "-" +
      _two(time.day) +
      "-" +
      _two(time.hour) +
      _two(time.minute) +
      _two(time.second);
  // Characters that a path or a file system gives a meaning.
  String safeDevice = device.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), "_");
  return "cashcaval-$stamp-$safeDevice-v$schemaVersion" +
      (manual ? _manualSuffix : "") +
      ".sqlite";
}

bool isManualCloudBackup(String name) => name.endsWith(_manualSuffix + ".sqlite");

final RegExp _backupTime = RegExp(r'^cashcaval-(\d{4})-(\d\d)-(\d\d)-(\d\d)(\d\d)(\d\d)-.*\.sqlite$');

// Returns when a backup was made, by its name, or null for a file that isn't named as one. A server's time of a file can
// be the time at which the user copied it there.
DateTime? cloudBackupTime(String name) {
  RegExpMatch? match = _backupTime.firstMatch(name);
  if (match == null) return null;
  var [year, month, day, hour, minute, second] = [for (int i = 1; i <= 6; i++) int.parse(match.group(i)!)];
  return DateTime(year, month, day, hour, minute, second);
}

class CloudBackup {
  const CloudBackup({
    required this.name,
    required this.createdAt,
    required this.size,
    required this.read,
    required this.delete,
    this.isOlder = false,
  });
  final String name;
  // Null when neither the name nor the storage has a time.
  final DateTime? createdAt;
  // In bytes.
  final int size;
  final Future<Uint8List> Function() read;
  final Future<void> Function() delete;
  // Whether the backup is one of the hidden ones in the app-data folder of Google Drive.
  final bool isOlder;
}

List<CloudBackup> _newestFirst(List<CloudBackup> backups) => backups
  ..sort((a, b) => (b.createdAt ?? DateTime(0)).compareTo(a.createdAt ?? DateTime(0)));

class CloudBackups {
  CloudBackups(this.storage);
  final FileStorage storage;

  Future<void> upload(String name, Uint8List bytes) => storage.write("$backupsFolder/$name", bytes);

  // The backups in the Backups folder, newest first. Leaves out other files that the user keeps there.
  Future<List<CloudBackup>> list() async {
    StorageListing listing = await storage.list(backupsFolder);
    return _newestFirst([
      for (StorageEntry file in listing.files)
        if (file.name.endsWith(".sqlite"))
          CloudBackup(
            name: file.name,
            createdAt: cloudBackupTime(file.name) ?? file.modified?.toLocal(),
            size: file.size,
            read: () => storage.read("$backupsFolder/${file.name}"),
            delete: () => storage.delete("$backupsFolder/${file.name}"),
          ),
    ]);
  }

  // Deletes the automatic backups that fall outside the tiers, and leaves files with another name than Cashcaval's.
  // Returns how many it deleted.
  Future<int> rotate(DateTime now) async {
    Map<String, CloudBackup> backups = {
      for (CloudBackup backup in await list())
        if (cloudBackupTime(backup.name) != null) backup.name: backup,
    };
    Set<String> deleted = backupsToDelete([
      for (CloudBackup backup in backups.values)
        BackupEntry(id: backup.name, createdAt: backup.createdAt!, manual: isManualCloudBackup(backup.name)),
    ], now);
    for (String name in deleted) {
      await backups[name]!.delete();
    }
    return deleted.length;
  }
}

// Returns the backups Cashcaval wrote to the app-data folder of Google Drive before the Backups folder existed, newest
// first. `isSyncFile` tells the sync files of that folder apart.
Future<List<CloudBackup>> listOlderDriveBackups(
  DriveFiles files,
  bool Function(String? name) isSyncFile,
) async {
  List<drive.File> found = await files.list(
    "mimeType != '$driveFolderMimeType' and trashed = false",
    spaces: "appDataFolder",
  );
  return _newestFirst([
    for (drive.File file in found)
      if (file.id != null && !isSyncFile(file.name))
        CloudBackup(
          name: file.name ?? "",
          createdAt: file.modifiedTime?.toLocal(),
          size: int.tryParse(file.size ?? "") ?? 0,
          read: () => files.download(file.id!),
          delete: () => files.delete(file.id!),
          isOlder: true,
        ),
  ]);
}

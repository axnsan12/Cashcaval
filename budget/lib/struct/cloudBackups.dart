import 'package:budget/struct/backupRetention.dart';
import 'package:budget/struct/driveFolders.dart';
import 'package:googleapis/drive/v3.dart' as drive;

// Cashcaval's cloud backups: database snapshots in My Drive › Cashcaval › Backups, where the user can see and
// download them without Cashcaval. Backups from before this folder existed stay in the Drive app-data
// folder; Cashcaval lists them as older backups and writes no new ones there.

const String backupsDriveFolderName = "Backups";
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
  return "cashcaval-$stamp-$device-v$schemaVersion" +
      (manual ? _manualSuffix : "") +
      ".sqlite";
}

bool isManualCloudBackup(String? name) =>
    name != null && name.endsWith(_manualSuffix + ".sqlite");

class CloudBackups {
  CloudBackups(this.files);
  final DriveFiles files;

  Future<String> folderId() async => findOrCreateDriveFolder(
    files,
    backupsDriveFolderName,
    parentId: await cashcavalDriveFolderId(files),
  );

  // Uploads a backup into the Backups folder.
  Future<drive.File> upload(
    String name,
    List<int> bytes, {
    DateTime? now,
  }) async {
    drive.File file = drive.File()
      ..name = name
      ..modifiedTime = (now ?? DateTime.now()).toUtc()
      ..parents = [await folderId()];
    return files.create(
      file,
      media: drive.Media(Stream.value(bytes), bytes.length),
    );
  }

  // The backups in the Backups folder, newest first.
  Future<List<drive.File>> list() async {
    String folder = await folderId();
    List<drive.File> found = await files.list(
      "'$folder' in parents and "
      "mimeType != '$driveFolderMimeType' and trashed = false",
    );
    return _newestFirst(found);
  }

  // The backups Cashcaval wrote to the app-data folder before the Backups folder existed, newest first.
  // `isSyncFile` tells the sync files of that folder apart.
  Future<List<drive.File>> listOlder(
    bool Function(String? name) isSyncFile,
  ) async {
    List<drive.File> found = await files.list(
      "mimeType != '$driveFolderMimeType' and trashed = false",
      spaces: "appDataFolder",
    );
    return _newestFirst(found.where((file) => !isSyncFile(file.name)).toList());
  }

  // Deletes the automatic backups that fall outside the tiers. Returns how many it deleted.
  Future<int> rotate(DateTime now) async {
    List<drive.File> backups = await list();
    Set<String> deleted = backupsToDelete([
      for (drive.File file in backups)
        if (file.id != null && file.modifiedTime != null)
          BackupEntry(
            id: file.id!,
            createdAt: file.modifiedTime!,
            manual: isManualCloudBackup(file.name),
          ),
    ], now);
    for (String id in deleted) {
      await files.delete(id);
    }
    return deleted.length;
  }

  static List<drive.File> _newestFirst(List<drive.File> found) => found
    ..sort(
      (a, b) => (b.modifiedTime ?? DateTime(0)).compareTo(
        a.modifiedTime ?? DateTime(0),
      ),
    );
}

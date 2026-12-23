import 'dart:io';
import 'dart:typed_data';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/appRestart.dart';
import 'package:budget/struct/settings.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

// Local "Data Recovery" backups: database snapshots kept in the app's private storage, so data can be
// recovered without Google Drive. Uninstalling the app removes them. The web build has no local
// backups.

class LocalBackup {
  LocalBackup({required this.file, required this.createdAt, this.reason});
  final File file;
  final DateTime createdAt;
  // For a safety snapshot, the step it was taken before; null for the regular backups.
  final SafetySnapshotReason? reason;

  String get fileName => p.basename(file.path);
}

const String _localBackupPrefix = "cashcaval-recovery-";

// Safety snapshots: local copies Cashcaval takes before a risky step. They have their own limit, so they
// never push out the regular backups.
enum SafetySnapshotReason { upgrade, restore, delete, sync, tags }

const String _safetySnapshotPrefix = "cashcaval-safety-";
const int safetySnapshotLimit = 5;

// Deletes of this many transactions at once, or sync merges that delete this many local rows, take a
// safety snapshot first.
const int safetySnapshotDeleteThreshold = 20;

String _stampOf(DateTime time) =>
    time.toIso8601String().split('.').first.replaceAll(':', '-');

SafetySnapshotReason? _reasonOf(String name) {
  if (!name.startsWith(_safetySnapshotPrefix)) return null;
  String rest = name.substring(_safetySnapshotPrefix.length);
  for (SafetySnapshotReason reason in SafetySnapshotReason.values) {
    if (rest.startsWith(reason.name + "-")) return reason;
  }
  return null;
}

Future<Directory> _localBackupsFolder() async {
  Directory folder = Directory(
    p.join((await getApplicationDocumentsDirectory()).path, "local_backups"),
  );
  if (!await folder.exists()) await folder.create(recursive: true);
  return folder;
}

// Returns the local backups, newest first.
Future<List<LocalBackup>> getLocalBackups() async {
  if (kIsWeb) return [];
  List<LocalBackup> backups = [];
  await for (FileSystemEntity entity in (await _localBackupsFolder()).list()) {
    if (entity is! File) continue;
    String name = p.basename(entity.path);
    SafetySnapshotReason? reason = _reasonOf(name);
    if (!(name.startsWith(_localBackupPrefix) || reason != null) ||
        !name.endsWith(".sqlite")) {
      continue;
    }
    backups.add(
      LocalBackup(
        file: entity,
        createdAt: await entity.lastModified(),
        reason: reason,
      ),
    );
  }
  backups.sort((a, b) => b.createdAt.compareTo(a.createdAt));
  return backups;
}

// Stores the current settings in the database, for a copy of it. A failure doesn't stop the copy, which
// then holds the settings of the last backup.
Future<void> storeSettingsForCopy() async {
  try {
    await backupSettings();
  } catch (e) {
    print("Error creating settings entry in the db: " + e.toString());
  }
}

// Writes a snapshot of the database, including the current settings, and deletes the oldest backups
// beyond the limit.
Future<LocalBackup> createLocalBackup({bool automatic = false}) async {
  await storeSettingsForCopy();
  DBFileInfo snapshot = await getCurrentDBFileInfo();
  DateTime now = DateTime.now();
  File file = File(
    p.join(
      (await _localBackupsFolder()).path,
      _localBackupPrefix +
          "v" +
          schemaVersionGlobal.toString() +
          "-" +
          _stampOf(now) +
          ".sqlite",
    ),
  );
  await file.writeAsBytes(snapshot.dbFileBytes as Uint8List, flush: true);
  await updateSettings(
    automatic ? "lastAutoLocalBackup" : "lastManualLocalBackup",
    now.toString(),
    updateGlobalState: false,
  );
  await deleteOldLocalBackups();
  return LocalBackup(file: file, createdAt: now);
}

// Returns the backups beyond their limits, from a list sorted newest first: regular backups beyond
// `limit`, and safety snapshots beyond safetySnapshotLimit.
List<LocalBackup> localBackupsBeyondLimits(
  List<LocalBackup> backups,
  int limit,
) => [
  ...backups.where((backup) => backup.reason == null).skip(limit),
  ...backups.where((backup) => backup.reason != null).skip(safetySnapshotLimit),
];

Future<void> deleteOldLocalBackups() async {
  int limit = appStateSettings["backupLimitLocalBackup"] ?? 7;
  for (LocalBackup backup in localBackupsBeyondLimits(
    await getLocalBackups(),
    limit,
  )) {
    await backup.file.delete();
  }
}

// Writes a safety snapshot of the open database, including the current settings, before a risky step
// and returns it, or null when it could not be written. Does nothing on the web, which has no local
// backups.
Future<LocalBackup?> createSafetySnapshot(SafetySnapshotReason reason) async {
  if (kIsWeb) return null;
  await storeSettingsForCopy();
  try {
    DBFileInfo snapshot = await getCurrentDBFileInfo();
    File file = File(
      p.join(
        (await _localBackupsFolder()).path,
        _safetySnapshotPrefix +
            reason.name +
            "-" +
            _stampOf(DateTime.now()) +
            ".sqlite",
      ),
    );
    await file.writeAsBytes(snapshot.dbFileBytes as Uint8List, flush: true);
    await deleteOldLocalBackups();
    return LocalBackup(file: file, createdAt: DateTime.now(), reason: reason);
  } catch (e) {
    print("Error creating a safety snapshot: " + e.toString());
    return null;
  }
}

// Copies the database file before drift opens it, when the file's schema version is below the app's,
// so a failed upgrade can be undone. Reads user_version from the SQLite header.
Future<void> copyBeforeUpgrade(File database, {Directory? folder}) async {
  if (!await database.exists()) return;
  RandomAccessFile header = await database.open();
  Uint8List bytes;
  try {
    bytes = await header.read(100);
  } finally {
    await header.close();
  }
  if (bytes.length < 100) return;
  int version = ByteData.sublistView(bytes, 60, 64).getUint32(0);
  if (version == 0 || version >= schemaVersionGlobal) return;
  Directory target = folder ?? await _localBackupsFolder();
  await database.copy(
    p.join(
      target.path,
      _safetySnapshotPrefix +
          SafetySnapshotReason.upgrade.name +
          "-v" +
          version.toString() +
          "-v" +
          schemaVersionGlobal.toString() +
          "-" +
          _stampOf(DateTime.now()) +
          ".sqlite",
    ),
  );
}

// Creates an automatic local backup when one is due.
Future<void> createLocalBackupIfDue() async {
  if (kIsWeb || appStateSettings["autoBackupsLocalBackup"] != true) return;
  DateTime? last = DateTime.tryParse(
    appStateSettings["lastAutoLocalBackup"] ?? "",
  );
  int frequencyDays = appStateSettings["autoBackupsFrequencyLocalBackup"] ?? 1;
  if (last != null &&
      DateTime.now().difference(last) < Duration(days: frequencyDays)) {
    return;
  }
  try {
    await createLocalBackup(automatic: true);
    print("Created a local backup");
  } catch (e) {
    print("Error creating a local backup: " + e.toString());
  }
}

// Replaces the database with a local backup. Returns why the backup cannot be restored, or null once
// it is restored; the app must restart afterwards.
Future<String?> restoreLocalBackup(LocalBackup backup) async {
  Uint8List bytes = await backup.file.readAsBytes();
  String? problem = databaseFileProblem(bytes);
  if (problem != null) return problem;
  await replaceAppData(bytes);
  return null;
}

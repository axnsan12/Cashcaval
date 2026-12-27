import 'dart:typed_data';

import 'package:budget/struct/cloudBackups.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:googleapis/drive/v3.dart' show DetailedApiRequestError;

// Copies the cloud backups of a storage to the one that takes its place (docs/features/storage.md §8).

final RegExp _olderName = RegExp(r'^db-v(\d+)-(.*)\.sqlite$');

// Returns the name of a backup in the new storage. The older backups of Google Drive have their time only in Drive, and
// several can share a name, so they get a name with the time. It marks them as manual, because rotation leaves them alone
// in Drive too.
String copiedBackupName(CloudBackup backup) {
  RegExpMatch? older = backup.isOlder ? _olderName.firstMatch(backup.name) : null;
  if (older == null || backup.createdAt == null) return backup.name;
  return cloudBackupName(backup.createdAt!, older.group(2)!, int.parse(older.group(1)!), manual: true);
}

class BackupCopyException implements Exception {
  const BackupCopyException(this.cause, {required this.whileReading});
  final Object cause;
  // Whether the old storage failed, rather than the new one.
  final bool whileReading;

  @override
  String toString() => cause.toString();
}

class BackupCopy {
  BackupCopy._(this._to, this._left, this._present)
      : count = _left.length,
        size = _left.fold(0, (sum, backup) => sum + backup.size);

  // Looks for the backups that the new storage doesn't have yet. A file there with another size counts as missing,
  // because its upload was cut off.
  static Future<BackupCopy> prepare(List<CloudBackup> backups, FileStorage to) async {
    Map<String, int> present;
    try {
      present = {for (StorageEntry file in (await to.list(backupsFolder)).files) file.name: file.size};
    } catch (e) {
      throw BackupCopyException(e, whileReading: false);
    }
    return BackupCopy._(
      to,
      [
        for (CloudBackup backup in backups)
          if (present[copiedBackupName(backup)] != backup.size) backup,
      ],
      present.keys.toSet(),
    );
  }

  final FileStorage _to;
  // The backups that are still to be copied, newest first.
  final List<CloudBackup> _left;
  // The names of the files that the new storage had before.
  final Set<String> _present;
  final int count;
  // In bytes.
  final int size;

  int get copied => count - _left.length;
  int get copiedSize => size - _left.fold(0, (sum, backup) => sum + backup.size);

  // Copies the backups one after the other, and goes on where the last run ended. Returns false when `shouldStop` ended
  // it.
  Future<bool> run({required bool Function() shouldStop, required void Function() onProgress}) async {
    while (_left.isNotEmpty) {
      if (shouldStop()) return false;
      Uint8List? bytes = await _read(_left.first);
      if (shouldStop()) return false;
      if (bytes != null) await _write(copiedBackupName(_left.first), bytes);
      _left.removeAt(0);
      onProgress();
    }
    return true;
  }

  // Returns null for a backup that is gone, such as one that the rotation of another device has deleted meanwhile.
  Future<Uint8List?> _read(CloudBackup backup) async {
    try {
      return await backup.read();
    } catch (e) {
      if (e is StorageException && e.problem == StorageProblem.missing) return null;
      if (e is DetailedApiRequestError && e.status == 404) return null;
      throw BackupCopyException(e, whileReading: true);
    }
  }

  Future<void> _write(String name, Uint8List bytes) async {
    try {
      // Google Drive would keep both files.
      if (_present.contains(name)) await _to.delete("$backupsFolder/$name");
      await CloudBackups(_to).upload(name, bytes);
    } catch (e) {
      throw BackupCopyException(e, whileReading: false);
    }
  }
}

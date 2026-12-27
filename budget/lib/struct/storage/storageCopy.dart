import 'dart:typed_data';

import 'package:budget/struct/cloudBackups.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:googleapis/drive/v3.dart' show DetailedApiRequestError;

// Copies files of a storage to the one that takes its place (docs/features/storage.md §8). filesCopy.dart has the
// attachments and the statement files.

class StorageCopyException implements Exception {
  const StorageCopyException(this.cause, {required this.whileReading});
  final Object cause;
  // Whether the old storage failed, rather than the new one.
  final bool whileReading;

  @override
  String toString() => cause.toString();
}

// Runs a step that reads the old storage or writes to the new one, and says which one failed.
Future<T> copyStep<T>(Future<T> Function() step, {required bool whileReading}) async {
  try {
    return await step();
  } on StorageCopyException {
    rethrow;
  } catch (e) {
    throw StorageCopyException(e, whileReading: whileReading);
  }
}

// Whether a storage answered that it has no such file.
bool isMissingFile(Object error) =>
    (error is StorageException && error.problem == StorageProblem.missing) ||
    (error is DetailedApiRequestError && error.status == 404);

// A file to copy.
abstract class CopyItem {
  // In bytes.
  int get size;
  // Returns null for a file that is gone, such as a backup that the rotation of another device has deleted meanwhile, or
  // that has other content by now.
  Future<Uint8List?> read();
  Future<void> write(Uint8List bytes);
}

class StorageCopy {
  StorageCopy(List<CopyItem> items)
      : _left = [...items],
        count = items.length,
        size = items.fold(0, (sum, item) => sum + item.size);

  // The files that are still to be copied, in order.
  final List<CopyItem> _left;
  final int count;
  // In bytes.
  final int size;

  // How many files had nothing to copy by their turn.
  int _gone = 0;

  int get copied => count - _left.length - _gone;
  int get copiedSize => size - _left.fold(0, (sum, item) => sum + item.size);

  // Copies the files one after the other, and goes on where the last run ended. Returns false when `shouldStop` ended
  // it.
  Future<bool> run({required bool Function() shouldStop, required void Function() onProgress}) async {
    while (_left.isNotEmpty) {
      if (shouldStop()) return false;
      Uint8List? bytes = await copyStep(_left.first.read, whileReading: true);
      if (shouldStop()) return false;
      if (bytes != null) {
        await copyStep(() => _left.first.write(bytes), whileReading: false);
      } else {
        _gone++;
      }
      _left.removeAt(0);
      onProgress();
    }
    return true;
  }
}

final RegExp _olderName = RegExp(r'^db-v(\d+)-(.*)\.sqlite$');

// Returns the name of a backup in the new storage. The older backups of Google Drive have their time only in Drive, and
// several can share a name, so they get a name with the time. It marks them as manual, because rotation leaves them alone
// in Drive too.
String copiedBackupName(CloudBackup backup) {
  RegExpMatch? older = backup.isOlder ? _olderName.firstMatch(backup.name) : null;
  if (older == null || backup.createdAt == null) return backup.name;
  return cloudBackupName(backup.createdAt!, older.group(2)!, int.parse(older.group(1)!), manual: true);
}

// Returns the backups that the new storage doesn't have yet, in their order. A file there with another size counts as
// missing, because its upload was cut off.
Future<List<CopyItem>> backupsToCopy(List<CloudBackup> backups, FileStorage to) async {
  Map<String, int> present = await copyStep(
    () async => {for (StorageEntry file in (await to.list(backupsFolder)).files) file.name: file.size},
    whileReading: false,
  );
  return [
    for (CloudBackup backup in backups)
      if (present[copiedBackupName(backup)] != backup.size)
        _BackupItem(backup, to, replaces: present.containsKey(copiedBackupName(backup))),
  ];
}

class _BackupItem implements CopyItem {
  _BackupItem(this.backup, this.to, {required this.replaces});
  final CloudBackup backup;
  final FileStorage to;
  // Whether the new storage has a part of the backup from an upload that was cut off.
  final bool replaces;

  @override
  int get size => backup.size;

  @override
  Future<Uint8List?> read() async {
    try {
      return await backup.read();
    } catch (e) {
      if (isMissingFile(e)) return null;
      rethrow;
    }
  }

  @override
  Future<void> write(Uint8List bytes) async {
    String name = copiedBackupName(backup);
    // Google Drive would keep both files.
    if (replaces) await to.delete("$backupsFolder/$name");
    await CloudBackups(to).upload(name, bytes);
  }
}

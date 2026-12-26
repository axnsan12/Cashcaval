import 'dart:typed_data';

import 'package:budget/struct/sync/sharedDatabaseFolder.dart' show RemoteFile;

// The folder that holds the sync files of all devices (docs/features/storage.md §5.3). A file is written once and never
// changes, and only the device that wrote it deletes it, apart from a device that the user removes. The folder needs no
// lock, no rename and no modification times. DriveSyncStorage talks to Google Drive; tests use a fake.
abstract class SyncStorage {
  Future<SyncListing> list();
  // Throws a MissingSyncFile when the file is gone.
  Future<Uint8List> read(String name);
  Future<void> write(String name, Uint8List bytes);
  // Does nothing when the file is gone.
  Future<void> delete(String name);
}

class StoredFile {
  const StoredFile(this.name, this.size);
  final String name;
  final int size;
}

class SyncListing {
  const SyncListing(this.files, {this.clockError, this.sharedFolder = const []});
  final List<StoredFile> files;
  // What to add to this device's clock to get the server's, in milliseconds. 0 when the clock is right, and null when
  // the storage has no clock that the device can read.
  final int? clockError;
  // The files in the folder of the shared database, on a storage that versions up to 7.2.0 also use.
  final List<RemoteFile> sharedFolder;
}

class MissingSyncFile implements Exception {
  const MissingSyncFile(this.name);
  final String name;
  @override
  String toString() => "The sync file $name is gone";
}

// Works out how far this device's clock is off from the time in a server's answer. That time holds whole seconds, and
// the server set it somewhere between `sent` and `received`, so the error lies in a range. A range that includes zero
// means a right clock. Otherwise the result is the middle of the range. Returns null when the clock was set back while
// the request ran.
int? clockErrorFrom({
  required DateTime server,
  required DateTime sent,
  required DateTime received,
}) {
  if (received.isBefore(sent)) return null;
  int low = server.millisecondsSinceEpoch - received.millisecondsSinceEpoch;
  int high = server.millisecondsSinceEpoch + 1000 - sent.millisecondsSinceEpoch;
  return low <= 0 && high >= 0 ? 0 : (low + high) ~/ 2;
}

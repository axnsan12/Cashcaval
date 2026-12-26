import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:budget/database/tables.dart' show cashcavalApplicationId;

// The shared database that versions up to 7.2.0 sync through: `syncdb.sqlite` in the `sync` folder of the Google Drive
// appDataFolder, with a lock. The first device that updates merges it into a file of its own and leaves a marker in its
// place, which every older version refuses as a file from a newer one (docs/features/storage.md §5.5).

const String sharedDatabaseName = "syncdb.sqlite";
const String sharedDatabasePendingPrefix = "syncdb.sqlite.pending::";
const String sharedDatabaseLockPrefix = "current::";
const Duration _lockStaleAfter = Duration(seconds: 60);
const Duration _lockRefreshInterval = Duration(seconds: 20);

class RemoteFile {
  const RemoteFile({
    required this.id,
    required this.name,
    required this.modifiedTime,
    required this.size,
  });
  final String id;
  final String name;
  final DateTime modifiedTime;
  final int size;
}

// The files in the remote folder. DriveSharedFolder talks to Google Drive; tests use a fake.
abstract class SyncRemote {
  Future<List<RemoteFile>> listFiles();
  Future<Uint8List> download(String fileId);
  // The new file gets the server's time as its modification time.
  Future<String> upload(String name, String mimeType, Uint8List bytes);
  // Does nothing when the file is gone.
  Future<void> delete(String fileId);
  Future<void> setModifiedTime(String fileId, DateTime time);
}

// A SQLite header without a database behind it, with a schema version that no app reaches.
final Uint8List sharedDatabaseMarker = () {
  Uint8List bytes = Uint8List(100);
  bytes.setAll(0, ascii.encode("SQLite format 3\u0000"));
  ByteData header = ByteData.sublistView(bytes);
  header.setUint16(16, 4096);
  header.setUint32(60, 0x7FFFFFFF);
  header.setUint32(68, cashcavalApplicationId);
  return bytes;
}();

class SharedDatabaseFolder {
  SharedDatabaseFolder(this.remote, {required this.sessionId, required this.clock});

  final SyncRemote remote;
  final String sessionId;
  // The server's time, as far as this device can tell. The age of a lock goes by it.
  final DateTime Function() clock;
  String? _lockId;
  Timer? _refresher;

  static bool _isMarker(RemoteFile file) =>
      file.name == sharedDatabaseName && file.size == sharedDatabaseMarker.length;

  // Returns the databases among the files of the folder. More than one is there when an upload stopped halfway.
  static List<RemoteFile> databasesIn(List<RemoteFile> files) => [
        for (RemoteFile file in files)
          if ((file.name == sharedDatabaseName || file.name.startsWith(sharedDatabasePendingPrefix)) &&
              !_isMarker(file))
            file,
      ];

  bool _isStale(RemoteFile lock) {
    Duration age = clock().difference(lock.modifiedTime);
    return age > _lockStaleAfter || age < -_lockStaleAfter;
  }

  String _lockName(DateTime startedAt) {
    String two(int value) => value.toString().padLeft(2, "0");
    DateTime utc = startedAt.toUtc();
    return "$sharedDatabaseLockPrefix$sessionId::${utc.year}${two(utc.month)}${two(utc.day)}"
        "_${two(utc.hour)}${two(utc.minute)}${two(utc.second)}.txt";
  }

  List<RemoteFile> _liveLocks(List<RemoteFile> files) => files
      .where((file) => file.name.startsWith(sharedDatabaseLockPrefix) && !_isStale(file))
      .toList();

  // The lock that wins when several are present: the oldest, then the lowest name.
  RemoteFile _winningLock(List<RemoteFile> locks) => locks.reduce((a, b) {
        int byTime = a.modifiedTime.compareTo(b.modifiedTime);
        return (byTime != 0 ? byTime : a.name.compareTo(b.name)) <= 0 ? a : b;
      });

  // Keeps older versions from syncing until `unlock`. Returns false when one of them is syncing.
  Future<bool> lock() async {
    List<RemoteFile> files = await remote.listFiles();
    for (RemoteFile lock in files.where(
      (file) => file.name.startsWith(sharedDatabaseLockPrefix) && _isStale(file),
    )) {
      await remote.delete(lock.id);
    }
    if (_liveLocks(files).isNotEmpty) return false;
    String lockId = _lockId = await remote.upload(
      _lockName(clock()),
      "text/plain",
      utf8.encode("sync started for session $sessionId\n"),
    );
    if (!await holdsLock()) {
      await unlock();
      return false;
    }
    _refresher = Timer.periodic(_lockRefreshInterval, (_) {
      remote.setModifiedTime(lockId, clock()).catchError((Object error) {
        print("Error refreshing the lock of the shared database: " + error.toString());
      });
    });
    return true;
  }

  Future<bool> holdsLock() async {
    List<RemoteFile> locks = _liveLocks(await remote.listFiles());
    return locks.isNotEmpty && _winningLock(locks).id == _lockId;
  }

  Future<void> unlock() async {
    _refresher?.cancel();
    if (_lockId == null) return;
    try {
      await remote.delete(_lockId!);
    } catch (error) {
      print("Error removing the lock of the shared database: " + error.toString());
    }
    _lockId = null;
  }

  // Puts the marker in the place of `databases`, which this device has merged and written into its own file. Does
  // nothing when the lock is lost. An older version may have uploaded a newer database then, and the next sync looks
  // at it.
  Future<void> leaveMarker(List<RemoteFile> databases) async {
    if (!await holdsLock()) return;
    if (!(await remote.listFiles()).any(_isMarker)) {
      await remote.upload(sharedDatabaseName, "application/x-sqlite3", sharedDatabaseMarker);
    }
    for (RemoteFile database in databases) {
      await remote.delete(database.id);
    }
  }
}

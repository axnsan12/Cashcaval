// shared.dart
import 'package:budget/database/rowVersions.dart' show forgetWrittenTimes;
import 'package:sqlite3/common.dart';

export 'unsupported.dart'
    if (dart.library.ffi) 'native.dart'
    if (dart.library.js_interop) 'web.dart';

// Prepares a snapshot of the database for export the way Cashew does: runs `transform` when given,
// drops the given indexes, which every database recreates when it opens, and compacts the file.
// Disposes of the snapshot.
void prepareExportSnapshot(CommonDatabase snapshot, Iterable<String> indexNames,
    {void Function(CommonDatabase snapshot)? transform}) {
  try {
    transform?.call(snapshot);
    forgetWrittenTimes(snapshot);
    for (String indexName in indexNames) {
      snapshot.execute('DROP INDEX IF EXISTS "' + indexName + '"');
    }
    snapshot.execute('VACUUM');
  } finally {
    snapshot.dispose();
  }
}

class DBFileInfo {
  DBFileInfo(
    this.dbFileBytes,
    this.mediaStream,
  );
  var dbFileBytes;
  Stream<List<int>> mediaStream;
}

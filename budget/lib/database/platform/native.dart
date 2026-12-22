// native.dart
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/localBackups.dart';
import 'package:drift/native.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:drift/drift.dart';
import 'dart:io';
import 'package:sqlite3/common.dart' show CommonDatabase;
import 'package:sqlite3/sqlite3.dart' as sqlite;

// Makes a connection wait up to 5 seconds for another connection's lock instead of failing at once.
// Reads and writes use separate connections, and a background job may open a third.
void _waitForLocks(sqlite.Database db) => db.execute('PRAGMA busy_timeout = 5000');

Future<FinanceDatabase> constructDb(String dbName,
    {Uint8List? initialDataWeb}) async {
  // the LazyDatabase util lets us find the right location for the file async.
  final db = LazyDatabase(() async {
    // put the database file, called db.sqlite here, into the documents folder
    // for your app.
    final dbFolder = await getApplicationDocumentsDirectory();
    final file = File(p.join(dbFolder.path, dbName + '.sqlite'));
    if (dbName == 'db') {
      try {
        await copyBeforeUpgrade(file);
      } catch (e) {
        print("Error copying the database before its upgrade: " + e.toString());
      }
    }
    // return NativeDatabase(file);
    QueryExecutor foregroundExecutor =
        NativeDatabase(file, setup: _waitForLocks);
    QueryExecutor backgroundExecutor =
        NativeDatabase.createInBackground(file, setup: _waitForLocks);
    return MultiExecutor(read: foregroundExecutor, write: backgroundExecutor);
  });
  return FinanceDatabase(db, isMainDatabase: dbName == 'db');
}

// Returns a consistent snapshot of the main database for backups, exports and sync uploads. `transform`
// changes the snapshot before it is compacted, as Export to Cashew does.
Future<DBFileInfo> getCurrentDBFileInfo(
    {void Function(CommonDatabase snapshot)? transform}) async {
  final Directory tempFolder = await getTemporaryDirectory();
  final File snapshot = File(p.join(tempFolder.path,
      'snapshot-' + DateTime.now().microsecondsSinceEpoch.toString() + '.sqlite'));
  await database.customStatement('VACUUM INTO ?', [snapshot.path]);
  try {
    prepareExportSnapshot(sqlite.sqlite3.open(snapshot.path),
        database.localIndexes.map((index) => index.entityName),
        transform: transform);
    Uint8List dbFileBytes = await snapshot.readAsBytes();
    return DBFileInfo(dbFileBytes, Stream.value(List<int>.from(dbFileBytes)));
  } finally {
    await snapshot.delete();
  }
}

// Replaces the main database with a restored or imported one, after a safety snapshot of the current
// data.
Future overwriteDefaultDB(Uint8List dataStore) async {
  await createSafetySnapshot(SafetySnapshotReason.restore);
  final dbFolder = await getApplicationDocumentsDirectory();
  final dbFile = File(p.join(dbFolder.path, 'db.sqlite'));
  await dbFile.writeAsBytes(dataStore);
}

Future deleteDefaultDB() async {
  final dbFolder = await getApplicationDocumentsDirectory();
  final dbFile = File(p.join(dbFolder.path, 'db.sqlite'));
  await dbFile.delete();
}

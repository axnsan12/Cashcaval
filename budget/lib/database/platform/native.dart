// native.dart
import 'dart:async';
import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/localBackups.dart';
import 'package:drift/isolate.dart';
import 'package:drift/native.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:drift/drift.dart';
import 'dart:io';
import 'package:sqlite3/common.dart' show CommonDatabase;
import 'package:sqlite3/sqlite3.dart' as sqlite;

// Makes a connection wait up to 5 seconds for another connection's lock instead of failing at once.
// Reads and writes use separate connections, and a background job may open a third. This handler goes
// by the clock. SQLite's own busy_timeout adds up the sleeps it asked for, and gives up far too early
// in `flutter test` on Linux.
void _waitForLocks(sqlite.Database db) {
  Stopwatch waiting = Stopwatch();
  db.busyHandler = (int attempt) {
    if (attempt == 0) {
      waiting
        ..reset()
        ..start();
    }
    if (waiting.elapsed >= const Duration(seconds: 5)) return false;
    sleep(Duration(milliseconds: attempt < 10 ? 1 : 10));
    return true;
  };
}

// The number of changed pages that a transaction keeps in memory, 48 MB of them at SQLite's 4 KB a page. SQLite writes the
// rest to the file before the transaction ends, and from then on no other connection can read: a page that opens during a
// long merge would wait for its end, or fail after the 5 seconds of `_waitForLocks`. This is enough for a first sync of a
// few tens of thousands of transactions. The commit frees the memory. A connection that only reads changes no pages, so
// the limit costs it nothing.
const int _changedPagesInMemory = 12288;

// Prepares each connection when it opens, in the isolate that uses it.
void _setUpConnection(sqlite.Database db) {
  _waitForLocks(db);
  db.execute('PRAGMA cache_spill = $_changedPagesInMemory');
  registerSearchFunctions(db);
}

Future<FinanceDatabase> constructDb(String dbName,
    {Uint8List? initialDataWeb}) async {
  // The isolate that runs the queries, for `canReadInBackground`.
  final Completer<Object?> isolate = Completer();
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
    // Reads and writes each have an isolate, so no query blocks the UI thread.
    final DatabaseConnection connection = NativeDatabase.createBackgroundConnection(file,
        setup: _setUpConnection, readPool: 1);
    if (!isolate.isCompleted) isolate.complete(connection.connectionData);
    return connection;
  });
  return FinanceDatabase(DatabaseConnection(db, connectionData: isolate.future),
      isMainDatabase: dbName == 'db');
}

// Whether another isolate can read `db` by itself: its queries run in isolates of their own, and the caller has no
// transaction open, which the other isolate would wait for.
Future<bool> canReadInBackground(FinanceDatabase db) async {
  // ignore: invalid_use_of_internal_member
  if (!identical(db.resolvedEngine, db)) return false;
  // The isolate is known once the database is open.
  await db.executor.ensureOpen(db);
  // ignore: invalid_use_of_protected_member
  return await db.connection.connectionData is DriftIsolate;
}

// Returns a consistent snapshot of the main database for exports, uploaded backups and sync. `transform`
// changes the snapshot before it is compacted, as Export to Cashew does.
Future<Uint8List> readDatabaseSnapshot(
        {void Function(CommonDatabase snapshot)? transform}) =>
    _withSnapshot((snapshot) => snapshot.readAsBytes(), transform: transform);

// Writes the snapshot to `target` without loading it, and returns once the disk has it.
Future<void> writeDatabaseSnapshot(File target) => _withSnapshot((snapshot) async {
      RandomAccessFile copy = await (await snapshot.copy(target.path)).open(mode: FileMode.append);
      try {
        await copy.flush();
      } finally {
        await copy.close();
      }
    });

Future<T> _withSnapshot<T>(Future<T> Function(File snapshot) use,
    {void Function(CommonDatabase snapshot)? transform}) async {
  final Directory tempFolder = await getTemporaryDirectory();
  final File snapshot = File(p.join(tempFolder.path,
      'snapshot-' + DateTime.now().microsecondsSinceEpoch.toString() + '.sqlite'));
  await database.customStatement('VACUUM INTO ?', [snapshot.path]);
  try {
    prepareExportSnapshot(sqlite.sqlite3.open(snapshot.path),
        database.localIndexes.map((index) => index.entityName),
        transform: transform);
    return await use(snapshot);
  } finally {
    await snapshot.delete();
  }
}

// Closes the connections to the main database.
Future<void> closeDefaultDB() => database.executor.close();

// Replaces the main database with a restored or imported one. Writes the new file next to it first, so a
// full device leaves the data and the open database as they are. Then `closeDatabase` closes the
// connections, and the new file takes the old one's place in one step.
Future overwriteDefaultDB(Uint8List dataStore,
    {required Future<void> Function() closeDatabase}) async {
  final dbFolder = await getApplicationDocumentsDirectory();
  final incoming = File(p.join(dbFolder.path, 'db-incoming.sqlite'));
  try {
    await incoming.writeAsBytes(dataStore, flush: true);
  } catch (e) {
    if (await incoming.exists()) await incoming.delete();
    rethrow;
  }
  await closeDatabase();
  final String path = p.join(dbFolder.path, 'db.sqlite');
  // SQLite would replay a journal of the old file into the new one. A background job may still have the
  // old file open and start a journal between the first call and the rename. After the rename SQLite
  // refuses its writes, so the second call removes the last one.
  await _deleteJournals(path);
  await incoming.rename(path);
  await _deleteJournals(path);
}

Future<void> _deleteJournals(String path) async {
  for (String suffix in ['-journal', '-wal', '-shm']) {
    File journal = File(path + suffix);
    if (await journal.exists()) await journal.delete();
  }
}

Future deleteDefaultDB() async {
  final dbFolder = await getApplicationDocumentsDirectory();
  final dbFile = File(p.join(dbFolder.path, 'db.sqlite'));
  await dbFile.delete();
}

// web.dart
import 'dart:async';
import 'dart:io' show File;
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:budget/database/platform/storedFile.dart';
import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:drift/wasm.dart';
import 'package:sqlite3/wasm.dart';
import 'package:web/web.dart' as web;

// The IndexedDB database that stores the SQLite files, split into blocks.
const String _indexedDbName = 'cashcaval';

// The Web Lock that keeps a single tab using the database.
const String _tabLockName = 'cashcaval-database';

class _WebSqlite {
  _WebSqlite(this.sqlite3, this.fileSystem, this.downloads);

  final WasmSqlite3 sqlite3;

  // The default file system. It keeps every file in memory and writes changed blocks to IndexedDB.
  final IndexedDbFileSystem fileSystem;

  // Holds databases downloaded for sync. They are read in memory and never persisted.
  final InMemoryFileSystem downloads;
}

Future<_WebSqlite>? _webSqlite;

// Loads sqlite3.wasm and the file systems on the first database access. Later calls return the same
// future.
Future<_WebSqlite> _loadWebSqlite() {
  return _webSqlite ??= () async {
    await _holdTabLock();
    WasmSqlite3 sqlite3 =
        await WasmSqlite3.loadFromUrl(Uri.parse('sqlite3.wasm'));
    IndexedDbFileSystem fileSystem =
        await IndexedDbFileSystem.open(dbName: _indexedDbName);
    InMemoryFileSystem downloads = InMemoryFileSystem(name: 'downloads');
    sqlite3.registerVirtualFileSystem(fileSystem, makeDefault: true);
    sqlite3.registerVirtualFileSystem(downloads);
    return _WebSqlite(sqlite3, fileSystem, downloads);
  }();
}

// The channel tabs use to hand the database over.
const String _tabChannelName = 'cashcaval-tabs';
const String _takeOverMessage = 'take-over';
const String _releasedMessage = 'released';

// Takes an exclusive Web Lock and holds it until the page closes or another tab takes over. Each tab
// keeps its own copy of the files in memory and writes changed blocks back, so two tabs writing the
// same database would corrupt it. A second tab shows a notice and waits for the first one to close,
// or takes the database over when the user presses "Use here".
Future<void> _holdTabLock() async {
  // Web Locks need a secure context (https or localhost).
  if (!web.window.navigator.has('locks')) return;
  web.BroadcastChannel channel = web.BroadcastChannel(_tabChannelName);

  // A granted lock stays held until the page closes, because this future never completes.
  Completer<void> heldForever = Completer<void>();

  // Requests the lock and returns whether it was granted. When another tab takes the lock over later,
  // this page reloads and then waits for its turn.
  Future<bool> request(
      {bool ifAvailable = false, bool steal = false, web.AbortSignal? signal}) {
    Completer<bool> granted = Completer<bool>();
    web.LockOptions options = signal == null
        ? web.LockOptions(ifAvailable: ifAvailable, steal: steal)
        : web.LockOptions(ifAvailable: ifAvailable, steal: steal, signal: signal);
    web.window.navigator.locks
        .request(
          _tabLockName,
          options,
          ((web.Lock? lock) {
            granted.complete(lock != null);
            return lock == null ? null : heldForever.future.toJS;
          }).toJS,
        )
        .toDart
        .then((_) {}, onError: (Object error) {
      if (!granted.isCompleted) {
        // The wait was cancelled.
        granted.complete(false);
      } else {
        // Another tab took the lock.
        web.window.location.reload();
      }
    });
    return granted.future;
  }

  void giveWayOnRequest() {
    channel.onmessage = ((web.MessageEvent event) {
      if (event.data.dartify() == _takeOverMessage) _giveWay(channel);
    }).toJS;
  }

  if (await request(ifAvailable: true)) {
    giveWayOnRequest();
    return;
  }

  Completer<void> acquired = Completer<void>();
  web.AbortController waiting = web.AbortController();
  web.HTMLButtonElement useHere = web.HTMLButtonElement()..textContent = 'Use here';
  useHere.style.cssText = 'padding: 10px 24px; border: none; border-radius: 20px; '
      'background: #3d7af0; color: white; font: 16px sans-serif; cursor: pointer;';
  web.HTMLDivElement notice =
      _showNotice('Cashcaval is open in another tab.', action: useHere);

  // Asks the tab that holds the lock to close its database, then takes the lock. A tab that does not
  // answer in time, for example one the browser froze, is not writing either.
  Future<void> takeOver() async {
    if (acquired.isCompleted) return;
    useHere.disabled = true;
    Completer<void> released = Completer<void>();
    channel.onmessage = ((web.MessageEvent event) {
      if (event.data.dartify() == _releasedMessage && !released.isCompleted) {
        released.complete();
      }
    }).toJS;
    channel.postMessage(_takeOverMessage.toJS);
    await released.future.timeout(Duration(seconds: 3), onTimeout: () {});
    if (acquired.isCompleted) return;
    waiting.abort();
    if (await request(steal: true) && !acquired.isCompleted) acquired.complete();
  }

  useHere.onclick = ((web.Event event) {
    takeOver();
  }).toJS;
  request(signal: waiting.signal).then((bool granted) {
    if (granted && !acquired.isCompleted) acquired.complete();
  });
  await acquired.future;
  notice.remove();
  giveWayOnRequest();
}

// Closes the database for the tab that takes over. The page reloads once that tab holds the lock, or
// after 5 seconds if it never takes it.
Future<void> _giveWay(web.BroadcastChannel channel) async {
  _showNotice('Cashcaval is now open in another tab.');
  try {
    await closeDefaultDB();
  } catch (e) {
    print("Error closing the database for another tab: " + e.toString());
  }
  channel.postMessage(_releasedMessage.toJS);
  Timer(Duration(seconds: 5), () => web.window.location.reload());
}

// Covers the page with a message and an optional button.
web.HTMLDivElement _showNotice(String text, {web.HTMLElement? action}) {
  web.HTMLDivElement message = web.HTMLDivElement()..textContent = text;
  web.HTMLDivElement notice = web.HTMLDivElement()..append(message);
  if (action != null) notice.append(action);
  notice.style.cssText = 'position: fixed; inset: 0; z-index: 2147483647; display: flex; '
      'flex-direction: column; gap: 20px; align-items: center; justify-content: center; '
      'padding: 24px; text-align: center; font: 18px sans-serif; '
      'color-scheme: light dark; background: Canvas; color: GrayText;';
  web.document.body?.append(notice);
  return notice;
}

String _filePath(String dbName) => '/' + dbName + '.sqlite';

Uint8List _readFile(VirtualFileSystem fileSystem, String path) {
  if (fileSystem.xAccess(path, 0) == 0) return Uint8List(0);
  VirtualFileSystemFile file = fileSystem
      .xOpen(Sqlite3Filename(path),
          SqlFlag.SQLITE_OPEN_READONLY | SqlFlag.SQLITE_OPEN_MAIN_DB)
      .file;
  try {
    Uint8List bytes = Uint8List(file.xFileSize());
    file.xRead(bytes, 0);
    return bytes;
  } finally {
    file.xClose();
  }
}

// Waits until every write so far is in IndexedDB. The file system's own flush waits only for the write
// in progress. The writes queued behind it start together when that one ends, so a second flush waits
// for them.
Future<void> _flushAll(IndexedDbFileSystem fileSystem) async {
  await fileSystem.flush();
  await fileSystem.flush();
}

// Writes a whole file to a file system in memory.
void _writeFile(VirtualFileSystem fileSystem, String path, Uint8List bytes) {
  VirtualFileSystemFile file = fileSystem
      .xOpen(
          Sqlite3Filename(path),
          SqlFlag.SQLITE_OPEN_CREATE |
              SqlFlag.SQLITE_OPEN_READWRITE |
              SqlFlag.SQLITE_OPEN_MAIN_DB)
      .file;
  try {
    file.xTruncate(0);
    file.xWrite(bytes, 0);
  } finally {
    file.xClose();
  }
}

Future<FinanceDatabase> constructDb(String dbName,
    {Uint8List? initialDataWeb}) async {
  _WebSqlite webSqlite = await _loadWebSqlite();

  if (initialDataWeb != null) {
    // Sync opens one downloaded database at a time and closes it before the next download, so each
    // download replaces the previous file.
    String path = _filePath(dbName);
    _writeFile(webSqlite.downloads, path, initialDataWeb);
    CommonDatabase downloaded =
        webSqlite.sqlite3.open(path, vfs: webSqlite.downloads.name);
    return FinanceDatabase(
        WasmDatabase.opened(downloaded, setup: registerSearchFunctions));
  }

  // Passing the file system makes drift wait for IndexedDB after each write.
  return FinanceDatabase(
    WasmDatabase(
      sqlite3: webSqlite.sqlite3,
      path: _filePath(dbName),
      fileSystem: webSqlite.fileSystem,
      setup: registerSearchFunctions,
    ),
    isMainDatabase: dbName == 'db',
  );
}

// Returns a snapshot of the main database for backups, exports and sync uploads. The copy is prepared
// in memory, so the stored files stay untouched. `transform` changes the snapshot before it is
// compacted, as Export to Cashew does.
Future<Uint8List> readDatabaseSnapshot(
    {void Function(CommonDatabase snapshot)? transform}) async {
  _WebSqlite webSqlite = await _loadWebSqlite();
  const String snapshotPath = '/snapshot.sqlite';
  _writeFile(webSqlite.downloads, snapshotPath,
      _readFile(webSqlite.fileSystem, _filePath('db')));
  try {
    prepareExportSnapshot(
        webSqlite.sqlite3.open(snapshotPath, vfs: webSqlite.downloads.name),
        database.localIndexes.map((index) => index.entityName),
        transform: transform);
    return _readFile(webSqlite.downloads, snapshotPath);
  } finally {
    webSqlite.downloads.xDelete(snapshotPath, 0);
  }
}

// The web build has no local backups.
Future<void> writeDatabaseSnapshot(File target) => throw UnsupportedError("No files on the web");

// Closes the connection to the main database, once its writes are in IndexedDB.
Future<void> closeDefaultDB() async {
  await database.executor.close();
  await _flushAll((await _loadWebSqlite()).fileSystem);
}

// Replaces the main database with a restored or imported one, after `closeDatabase` has closed the
// connection. The new file is in IndexedDB once this returns, so the page can reload.
Future overwriteDefaultDB(Uint8List dataStore,
    {required Future<void> Function() closeDatabase}) async {
  _WebSqlite webSqlite = await _loadWebSqlite();
  await closeDatabase();
  // SQLite would replay a journal of the old file into the new one.
  String journal = _filePath('db') + '-journal';
  if (webSqlite.fileSystem.xAccess(journal, 0) != 0) {
    webSqlite.fileSystem.xDelete(journal, 0);
    await _flushAll(webSqlite.fileSystem);
  }
  await replaceStoredFile(webSqlite.fileSystem, _filePath('db'), dataStore,
      flush: () => _flushAll(webSqlite.fileSystem));
}

Future deleteDefaultDB() async {
  _WebSqlite webSqlite = await _loadWebSqlite();
  for (String path in [_filePath('db'), _filePath('db') + '-journal']) {
    if (webSqlite.fileSystem.xAccess(path, 0) != 0) {
      webSqlite.fileSystem.xDelete(path, 0);
    }
  }
  await _flushAll(webSqlite.fileSystem);
}

// The page has only one thread.
Future<bool> canReadInBackground(FinanceDatabase db) async => false;

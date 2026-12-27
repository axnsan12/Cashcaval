import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:budget/struct/files/localFiles.dart';
import 'package:web/web.dart' as web;

LocalFiles createLocalFiles() => BrowserLocalFiles();

extension type _StoredFile._(JSObject _) implements JSObject {
  external factory _StoredFile({JSUint8Array bytes, int size, int time});
  external JSUint8Array get bytes;
}

// Keeps the files in a database of the browser, in two stores by their key.
class BrowserLocalFiles implements LocalFiles {
  static const String _database = "cashcaval-files";
  static const String _waiting = "waiting";
  static const String _copies = "copies";
  // The time and the size of each file, so that a list of them doesn't read their content.
  static const String _byTime = "byTime";

  Future<web.IDBDatabase>? _opened;

  Future<web.IDBDatabase> _open() => _opened ??= _openDatabase().catchError((Object error) {
        _opened = null;
        throw error;
      });

  static Future<web.IDBDatabase> _openDatabase() async {
    web.IDBOpenDBRequest request = web.window.indexedDB.open(_database, 1);
    request.onupgradeneeded = ((web.Event _) {
      web.IDBDatabase database = request.result as web.IDBDatabase;
      for (String name in const [_waiting, _copies]) {
        database.createObjectStore(name).createIndex(_byTime, <JSAny?>["time".toJS, "size".toJS].toJS);
      }
    }).toJS;
    return await _resultOf(request) as web.IDBDatabase;
  }

  static Future<JSAny?> _resultOf(web.IDBRequest request) {
    Completer<JSAny?> done = Completer();
    request.onsuccess = ((web.Event _) => done.complete(request.result)).toJS;
    request.onerror =
        ((web.Event _) => done.completeError(request.error?.message ?? "The browser can't store files")).toJS;
    return done.future;
  }

  // Runs the steps in one transaction, and returns once the browser has stored them.
  Future<void> _change(FutureOr<void> Function(web.IDBObjectStore waiting, web.IDBObjectStore copies) steps) async {
    web.IDBDatabase database = await _open();
    web.IDBTransaction transaction = database.transaction(<JSAny?>[_waiting.toJS, _copies.toJS].toJS, "readwrite");
    Completer<void> done = Completer();
    void fail(web.Event _) {
      if (!done.isCompleted) done.completeError(transaction.error?.message ?? "The browser can't store files");
    }

    transaction.oncomplete = ((web.Event _) => done.complete()).toJS;
    transaction.onerror = fail.toJS;
    transaction.onabort = fail.toJS;
    // The browser reports an error of a step on the transaction, too.
    unawaited(done.future.then((_) {}, onError: (_) {}));
    await steps(transaction.objectStore(_waiting), transaction.objectStore(_copies));
    await done.future;
  }

  static _StoredFile _stored(Uint8List bytes) =>
      _StoredFile(bytes: bytes.toJS, size: bytes.length, time: DateTime.now().millisecondsSinceEpoch);

  // The keys and the sizes of the files in a store, from the oldest.
  static Future<List<(String, int)>> _list(web.IDBObjectStore store) {
    Completer<List<(String, int)>> done = Completer();
    List<(String, int)> files = [];
    web.IDBRequest request = store.index(_byTime).openKeyCursor();
    request.onsuccess = ((web.Event _) {
      web.IDBCursor? cursor = request.result as web.IDBCursor?;
      if (cursor == null) return done.complete(files);
      List<JSAny?> timeAndSize = (cursor.key as JSArray<JSAny?>).toDart;
      files.add(((cursor.primaryKey as JSString).toDart, (timeAndSize[1] as JSNumber).toDartInt));
      cursor.continue_();
    }).toJS;
    request.onerror = ((web.Event _) => done.completeError(request.error?.message ?? "")).toJS;
    return done.future;
  }

  static Future<void> _deleteOldCopies(web.IDBObjectStore copies) async {
    for (String filePk in copiesToDelete(await _list(copies), limit: localCopiesLimitWeb)) {
      copies.delete(filePk.toJS);
    }
  }

  @override
  Future<void> addWaiting(String filePk, Uint8List bytes) =>
      _change((waiting, _) => waiting.put(_stored(bytes), filePk.toJS));

  @override
  Future<List<String>> waiting() async {
    web.IDBTransaction transaction = (await _open()).transaction(_waiting.toJS, "readonly");
    return [for (var (String filePk, _) in await _list(transaction.objectStore(_waiting))) filePk];
  }

  @override
  Future<void> markUploaded(String filePk) => _change((waiting, copies) async {
        JSAny? file = await _resultOf(waiting.get(filePk.toJS));
        if (file == null) return;
        copies.put(_stored((file as _StoredFile).bytes.toDart), filePk.toJS);
        waiting.delete(filePk.toJS);
        await _deleteOldCopies(copies);
      });

  @override
  Future<void> keepCopy(String filePk, Uint8List bytes) async {
    if (bytes.length > localCopiesLimitWeb) return;
    await _change((_, copies) async {
      copies.put(_stored(bytes), filePk.toJS);
      await _deleteOldCopies(copies);
    });
  }

  @override
  Future<Uint8List?> read(String filePk) async {
    web.IDBTransaction transaction =
        (await _open()).transaction(<JSAny?>[_waiting.toJS, _copies.toJS].toJS, "readonly");
    for (String store in const [_waiting, _copies]) {
      JSAny? file = await _resultOf(transaction.objectStore(store).get(filePk.toJS));
      if (file != null) return (file as _StoredFile).bytes.toDart;
    }
    return null;
  }

  @override
  Future<void> deleteAll() => _change((waiting, copies) {
        waiting.clear();
        copies.clear();
      });
}

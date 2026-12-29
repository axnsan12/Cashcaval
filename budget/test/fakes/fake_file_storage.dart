import 'dart:async';
import 'dart:typed_data';

import 'package:budget/struct/files/namedFile.dart' show folderOf, nameOf;
import 'package:budget/struct/storage/fileStorage.dart';

// The folder of a storage in memory.
class FakeFileStorage implements FileStorage {
  final Map<String, Uint8List> files = {};
  // Thrown by every call while set.
  Object? failure;
  // The calls so far.
  int calls = 0;
  // The paths of the files that were written, in order.
  final List<String> writes = [];
  bool closed = false;
  // Holds back every read until it completes.
  Completer<void>? waitBeforeRead;
  // Holds back every write until it completes.
  Completer<void>? waitBeforeWrite;
  // Runs before a file is stored, such as a write of another device in the same moment.
  void Function(String path)? beforeWrite;
  // Whether the server refuses a new file under a taken name. Not every server does.
  bool checksNames = true;
  // Breaks off the next upload after this many bytes and keeps them, as some servers do.
  int? cutsOffAfter;

  void _called() {
    calls++;
    if (closed) throw const StorageException(StorageProblem.unreachable);
    if (failure != null) throw failure!;
  }

  @override
  Future<StorageListing> list(String folder) async {
    _called();
    partsOfPath(folder);
    return StorageListing([
      for (var MapEntry(:key, :value) in files.entries)
        if (folderOf(key) == folder) StorageEntry(name: nameOf(key), size: value.length),
    ]);
  }

  @override
  Future<Uint8List> read(String path, {void Function(int bytes)? onProgress}) async {
    _called();
    partsOfPath(path);
    await waitBeforeRead?.future;
    Uint8List content = files[path] ?? (throw const StorageException(StorageProblem.missing, status: 404));
    onProgress?.call(content.length);
    return content;
  }

  @override
  Future<String?> write(
    String path,
    Uint8List bytes, {
    String? mimeType,
    bool onlyNew = false,
    void Function(int bytes)? onProgress,
  }) async {
    _called();
    partsOfPath(path);
    onProgress?.call(bytes.length ~/ 2);
    await waitBeforeWrite?.future;
    if (closed) throw const StorageException(StorageProblem.unreachable);
    beforeWrite?.call(path);
    if (onlyNew && checksNames && files.containsKey(path)) {
      throw const StorageException(StorageProblem.taken, status: 412);
    }
    if (cutsOffAfter case int length) {
      cutsOffAfter = null;
      files[path] = Uint8List.sublistView(bytes, 0, length);
      throw const StorageException(StorageProblem.unreachable);
    }
    files[path] = bytes;
    writes.add(path);
    return null;
  }

  @override
  Future<void> delete(String path) async {
    _called();
    partsOfPath(path);
    files.remove(path);
  }

  @override
  void close() => closed = true;
}

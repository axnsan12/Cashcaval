import 'dart:async';
import 'dart:typed_data';

import 'package:budget/struct/storage/fileStorage.dart';

// The folder of a storage in memory.
class FakeFileStorage implements FileStorage {
  final Map<String, Uint8List> files = {};
  // Thrown by every call while set.
  Object? failure;
  // The calls so far.
  int calls = 0;
  bool closed = false;
  // Holds back every write until it completes.
  Completer<void>? waitBeforeWrite;

  void _called() {
    calls++;
    if (failure != null) throw failure!;
  }

  @override
  Future<StorageListing> list(String folder) async {
    _called();
    return StorageListing([
      for (var MapEntry(:key, :value) in files.entries)
        if (key.startsWith("$folder/") && !key.substring(folder.length + 1).contains("/"))
          StorageEntry(name: key.substring(folder.length + 1), size: value.length),
    ]);
  }

  @override
  Future<Uint8List> read(String path) async {
    _called();
    return files[path] ?? (throw const StorageException(StorageProblem.missing, status: 404));
  }

  @override
  Future<void> write(String path, Uint8List bytes, {String? mimeType}) async {
    _called();
    await waitBeforeWrite?.future;
    files[path] = bytes;
  }

  @override
  Future<void> delete(String path) async {
    _called();
    files.remove(path);
  }

  @override
  void close() => closed = true;
}

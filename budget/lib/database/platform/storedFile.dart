import 'dart:typed_data';

import 'package:sqlite3/common.dart';

// Replaces the content of a file in a file system that stores changes later, in steps that can fail
// one by one, as the web build's does with IndexedDB. `flush` waits for the steps so far and throws
// when one of them failed.
//
// The steps after a failed one still run. So the rest of a longer old file is cut off only once the new
// content is stored: when the browser refuses the new content, such as for lack of space, the old file
// stays whole. The new file is complete without the cut, because SQLite takes the size of a database
// from its header, so a cut that fails is no error.
Future<void> replaceStoredFile(
  VirtualFileSystem fileSystem,
  String path,
  Uint8List bytes, {
  required Future<void> Function() flush,
}) async {
  VirtualFileSystemFile file = fileSystem
      .xOpen(
          Sqlite3Filename(path),
          SqlFlag.SQLITE_OPEN_CREATE |
              SqlFlag.SQLITE_OPEN_READWRITE |
              SqlFlag.SQLITE_OPEN_MAIN_DB)
      .file;
  try {
    file.xWrite(bytes, 0);
    await flush();
    if (file.xFileSize() <= bytes.length) return;
    try {
      file.xTruncate(bytes.length);
      await flush();
    } catch (e) {
      print("Error cutting off the rest of the old file: " + e.toString());
    }
  } finally {
    file.xClose();
  }
}

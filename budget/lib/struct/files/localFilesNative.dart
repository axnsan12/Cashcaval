import 'dart:io';
import 'dart:typed_data';

import 'package:budget/struct/files/localFiles.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

LocalFiles createLocalFiles() => FolderLocalFiles(
      waitingFolder: () async => Directory(p.join((await getApplicationSupportDirectory()).path, "file_uploads")),
      copiesFolder: () async => Directory(p.join((await getApplicationCacheDirectory()).path, "files")),
    );

// Keeps the files in two folders, named by their key. Android may empty the folder of the copies.
class FolderLocalFiles implements LocalFiles {
  FolderLocalFiles({
    required Future<Directory> Function() waitingFolder,
    required Future<Directory> Function() copiesFolder,
    this.limit = localCopiesLimit,
  })  : _waitingFolder = waitingFolder,
        _copiesFolder = copiesFolder;

  final Future<Directory> Function() _waitingFolder;
  final Future<Directory> Function() _copiesFolder;
  final int limit;

  static const String _unfinished = ".part";

  Future<File> _waitingFile(String filePk) async => File(p.join((await _waitingFolder()).path, filePk));
  Future<File> _copy(String filePk) async => File(p.join((await _copiesFolder()).path, filePk));

  // Writes the file under another name first, so that an app that ends in the middle leaves no half of it.
  static Future<void> _write(File file, Uint8List bytes) async {
    await file.parent.create(recursive: true);
    File unfinished = File(file.path + _unfinished);
    await unfinished.writeAsBytes(bytes, flush: true);
    await unfinished.rename(file.path);
  }

  static Future<List<(File, FileStat)>> _filesIn(Directory folder) async {
    if (!await folder.exists()) return [];
    List<(File, FileStat)> files = [];
    await for (FileSystemEntity entity in folder.list()) {
      if (entity is! File || entity.path.endsWith(_unfinished)) continue;
      files.add((entity, await entity.stat()));
    }
    files.sort((a, b) {
      int byTime = a.$2.modified.compareTo(b.$2.modified);
      return byTime != 0 ? byTime : a.$1.path.compareTo(b.$1.path);
    });
    return files;
  }

  @override
  Future<void> addWaiting(String filePk, Uint8List bytes) async => _write(await _waitingFile(filePk), bytes);

  @override
  Future<List<String>> waiting() async =>
      [for (var (File file, _) in await _filesIn(await _waitingFolder())) p.basename(file.path)];

  @override
  Future<void> markUploaded(String filePk) async {
    File waiting = await _waitingFile(filePk);
    if (!await waiting.exists()) return;
    File copy = await _copy(filePk);
    try {
      await copy.parent.create(recursive: true);
      await waiting.rename(copy.path);
    } on FileSystemException {
      // The two folders can be on different volumes. The storage has the file by now.
      if (await waiting.exists()) await waiting.delete();
      return;
    }
    await _touch(copy);
    await _deleteOldCopies();
  }

  @override
  Future<void> keepCopy(String filePk, Uint8List bytes) async {
    if (bytes.length > limit) return;
    await _write(await _copy(filePk), bytes);
    await _deleteOldCopies();
  }

  @override
  Future<Uint8List?> read(String filePk) async {
    for (File file in [await _waitingFile(filePk), await _copy(filePk)]) {
      try {
        Uint8List bytes = await file.readAsBytes();
        if (p.dirname(file.path) == (await _copiesFolder()).path) await _touch(file);
        return bytes;
      } on FileSystemException {
        // Not there, or deleted meanwhile.
      }
    }
    return null;
  }

  // Marks a copy as used now.
  static Future<void> _touch(File copy) async {
    try {
      await copy.setLastModified(DateTime.now());
    } on FileSystemException {
      // Android has emptied the folder.
    }
  }

  Future<void> _deleteOldCopies() async {
    List<(File, FileStat)> copies = await _filesIn(await _copiesFolder());
    for (String path in copiesToDelete([for (var (File file, stat) in copies) (file.path, stat.size)], limit: limit)) {
      try {
        await File(path).delete();
      } on FileSystemException {
        // Gone already.
      }
    }
  }

  @override
  Future<void> deleteAll() async {
    for (Directory folder in [await _waitingFolder(), await _copiesFolder()]) {
      if (await folder.exists()) await folder.delete(recursive: true);
    }
  }
}

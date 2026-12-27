import 'dart:typed_data';

import 'package:budget/struct/driveFolders.dart';
import 'package:budget/struct/files/namedFile.dart' show folderOf;
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:googleapis/drive/v3.dart' as drive;

// The Cashcaval folder in My Drive. The errors of Google's API pass through, because a refused sign-in is renewed there.
class DriveFileStorage implements FileStorage {
  DriveFileStorage(this.files, {this.onClose});

  final DriveFiles files;
  // Ends the connections of the client behind `files`.
  final void Function()? onClose;
  // The ids of the files that the listings found, by path. Drive allows several files with one name.
  final Map<String, List<String>> _ids = {};

  static String _pathIn(String folder, String name) => folder == "" ? name : "$folder/$name";

  Future<String?> _findFolder(String folder) async {
    String? id;
    for (String name in [cashcavalDriveFolderName, ...partsOfPath(folder)]) {
      id = await findDriveFolder(files, name, parentId: id);
      if (id == null) return null;
    }
    return id;
  }

  @override
  Future<StorageListing> list(String folder) async {
    String? folderId = await _findFolder(folder);
    if (folderId == null) return const StorageListing([]);
    List<drive.File> found = await files.list(
      "'$folderId' in parents and mimeType != '$driveFolderMimeType' and trashed = false",
    );
    _ids.removeWhere((path, _) => folderOf(path) == folder);
    List<StorageEntry> entries = [];
    for (drive.File file in found) {
      if (file.id == null || file.name == null) continue;
      List<String> ids = _ids.putIfAbsent(_pathIn(folder, file.name!), () => []);
      ids.add(file.id!);
      if (ids.length > 1) continue;
      entries.add(StorageEntry(
        name: file.name!,
        size: int.tryParse(file.size ?? "") ?? 0,
        modified: file.modifiedTime,
        id: file.id,
      ));
    }
    return StorageListing(entries);
  }

  // Returns the ids of a file, from the last listing of its folder where there was one.
  Future<List<String>> _idsOf(String path) async {
    partsOfPath(path);
    if (!_ids.containsKey(path)) await list(folderOf(path));
    return _ids[path] ?? const [];
  }

  @override
  Future<Uint8List> read(String path, {void Function(int bytes)? onProgress}) async {
    List<String> ids = await _idsOf(path);
    if (ids.isEmpty) throw const StorageException(StorageProblem.missing);
    return files.download(ids.first, onReceived: onProgress);
  }

  @override
  Future<String?> write(
    String path,
    Uint8List bytes, {
    String? mimeType,
    bool onlyNew = false,
    void Function(int bytes)? onProgress,
  }) async {
    List<String> parts = partsOfPath(path);
    drive.File created = await files.create(
      drive.File(
        name: parts.last,
        mimeType: mimeType,
        parents: [
          await findOrCreateDriveFolderPath(
            files,
            [cashcavalDriveFolderName, ...parts.sublist(0, parts.length - 1)],
          ),
        ],
      ),
      media: drive.Media(
        // A browser takes the whole file before it sends any of it, so there is no progress to tell.
        onProgress == null || kIsWeb ? Stream.value(bytes) : countedChunks(bytes, onProgress),
        bytes.length,
        contentType: mimeType ?? "application/octet-stream",
      ),
    );
    if (created.id != null) _ids[path] = [created.id!];
    return created.id;
  }

  @override
  Future<void> delete(String path) async {
    for (String id in await _idsOf(path)) {
      await files.delete(id);
    }
    _ids.remove(path);
  }

  @override
  void close() => onClose?.call();
}

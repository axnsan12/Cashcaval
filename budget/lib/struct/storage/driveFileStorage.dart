import 'dart:typed_data';

import 'package:budget/struct/driveFolders.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:googleapis/drive/v3.dart' as drive;

// The Cashcaval folder in My Drive. The errors of Google's API pass through, because a refused sign-in is renewed there.
class DriveFileStorage implements FileStorage {
  DriveFileStorage(this.files);

  final DriveFiles files;
  // The ids of the files that the listings found, by path. Drive allows several files with one name.
  final Map<String, List<String>> _ids = {};

  static List<String> _segments(String path) => path.split("/").where((segment) => segment != "").toList();

  Future<String?> _findFolder(String folder) async {
    String? id;
    for (String name in [cashcavalDriveFolderName, ..._segments(folder)]) {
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
    _ids.removeWhere((path, _) => path.startsWith("$folder/"));
    List<StorageEntry> entries = [];
    for (drive.File file in found) {
      if (file.id == null || file.name == null) continue;
      List<String> ids = _ids.putIfAbsent("$folder/${file.name}", () => []);
      ids.add(file.id!);
      if (ids.length > 1) continue;
      entries.add(StorageEntry(
        name: file.name!,
        size: int.tryParse(file.size ?? "") ?? 0,
        modified: file.modifiedTime,
      ));
    }
    return StorageListing(entries);
  }

  // Returns the ids of a file, from the last listing of its folder where there was one.
  Future<List<String>> _idsOf(String path) async {
    if (!_ids.containsKey(path)) await list(path.substring(0, path.lastIndexOf("/")));
    return _ids[path] ?? const [];
  }

  @override
  Future<Uint8List> read(String path) async {
    List<String> ids = await _idsOf(path);
    if (ids.isEmpty) throw const StorageException(StorageProblem.missing);
    return files.download(ids.first);
  }

  @override
  Future<void> write(String path, Uint8List bytes, {String? mimeType}) async {
    List<String> segments = _segments(path);
    drive.File created = await files.create(
      drive.File(
        name: segments.last,
        mimeType: mimeType,
        parents: [
          await findOrCreateDriveFolderPath(
            files,
            [cashcavalDriveFolderName, ...segments.sublist(0, segments.length - 1)],
          ),
        ],
      ),
      media: drive.Media(Stream.value(bytes), bytes.length, contentType: mimeType ?? "application/octet-stream"),
    );
    if (created.id != null) _ids[path] = [created.id!];
  }

  @override
  Future<void> delete(String path) async {
    for (String id in await _idsOf(path)) {
      await files.delete(id);
    }
    _ids.remove(path);
  }

  @override
  void close() {}
}

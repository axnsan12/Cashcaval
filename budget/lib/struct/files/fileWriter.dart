import 'dart:convert';
import 'dart:typed_data';

import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/storage/fileStorage.dart';

// SharedPreferences key of the file that this device writes into a storage right now: the place, the path and the key of
// the file. It outlasts an upload that breaks off, so that the next one knows the half file as its own.
const String _writingPreference = "fileBeingWritten";

// Where a file is after a write.
class WrittenFile {
  const WrittenFile(this.path, {this.id});
  final String path;
  // In a storage that finds files by id.
  final String? id;
}

// Writes files into the folder of a storage (docs/features/storage.md §8). A file never takes the place of another one: a
// taken name gets " (2)", " (3)" and so on. A file that is there already isn't written again.
class FileWriter {
  FileWriter(this.storage, {required this.place});

  final FileStorage storage;
  // The provider of the storage, such as "cloud.example.org / Cashcaval".
  final String place;
  // What the storage holds, by folder. Read once for all files of a run.
  final Map<String, List<StorageEntry>> _listings = {};

  Future<List<StorageEntry>> filesIn(String folder) async =>
      _listings[folder] ??= [...(await storage.list(folder)).files];

  // Returns the file at a path, or null.
  Future<StorageEntry?> find(String path) async => !isPathInside(path)
      ? null
      : (await filesIn(folderOf(path))).where((file) => file.name == nameOf(path)).firstOrNull;

  // Writes a file under `path` or under the next free name. `takenPaths` holds the paths of other files that the storage
  // may not have yet, in lower case.
  Future<WrittenFile> write(
    Uint8List bytes, {
    required String filePk,
    required String path,
    required String? mimeType,
    required Set<String> takenPaths,
    void Function(int bytes)? onProgress,
  }) async {
    path = pathInside(path);
    String folder = folderOf(path);
    // The number under which another device was faster than the listing.
    int? overtaken;
    for (int number = 1; number < 100; number++) {
      String candidate = numberedPath(path, number);
      if (takenPaths.contains(candidate.toLowerCase())) continue;
      // Some servers don't tell names apart that differ only in upper and lower case.
      StorageEntry? file = (await filesIn(folder))
          .where((file) => file.name.toLowerCase() == nameOf(candidate).toLowerCase())
          .firstOrNull;
      if (file != null) {
        String found = folder == "" ? file.name : "$folder/${file.name}";
        if (file.size == bytes.length && fileKeyOf(await storage.read(found)) == filePk) {
          return WrittenFile(found, id: file.id);
        }
        if (!await _isOwnHalf(found, file, bytes, filePk)) continue;
        await storage.delete(found);
      }
      await sharedPreferences.setString(
        _writingPreference,
        json.encode({"place": place, "path": candidate, "file": filePk}),
      );
      String? id;
      try {
        id = await storage.write(candidate, bytes, mimeType: mimeType, onlyNew: true, onProgress: onProgress);
      } on StorageException catch (e) {
        if (e.problem != StorageProblem.taken) rethrow;
        await sharedPreferences.remove(_writingPreference);
        // Another device was faster, maybe with the same file. A new listing shows it.
        if (overtaken != number) {
          overtaken = number--;
          _listings.remove(folder);
        }
        continue;
      }
      await sharedPreferences.remove(_writingPreference);
      (await filesIn(folder))
        ..removeWhere((file) => file.name == nameOf(candidate))
        ..add(StorageEntry(name: nameOf(candidate), size: bytes.length, id: id));
      return WrittenFile(candidate, id: id);
    }
    throw const StorageException(StorageProblem.taken);
  }

  // Whether the file is what an upload of this device left behind when it broke off. Some servers keep that part under the
  // name of the file.
  Future<bool> _isOwnHalf(String path, StorageEntry there, Uint8List bytes, String filePk) async {
    if (there.size >= bytes.length) return false;
    String? writing = sharedPreferences.getString(_writingPreference);
    if (writing != json.encode({"place": place, "path": path, "file": filePk})) return false;
    Uint8List half = await storage.read(path);
    if (half.length >= bytes.length) return false;
    for (int i = 0; i < half.length; i++) {
      if (half[i] != bytes[i]) return false;
    }
    return true;
  }
}

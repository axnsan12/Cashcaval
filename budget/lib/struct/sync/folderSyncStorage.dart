import 'dart:typed_data';

import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/sync/syncStorage.dart';

// The folder of the sync files on every storage but Google Drive.
const String syncFolder = "Sync";

// Sync in the `Sync` folder of a storage.
class FolderSyncStorage implements SyncStorage {
  FolderSyncStorage(this.storage);

  final FileStorage storage;

  @override
  Future<SyncListing> list() async {
    StorageListing listing = await storage.list(syncFolder);
    return SyncListing(
      [for (StorageEntry file in listing.files) StoredFile(file.name, file.size)],
      clockError: listing.clockError,
    );
  }

  @override
  Future<Uint8List> read(String name) async {
    try {
      return await storage.read("$syncFolder/$name");
    } on StorageException catch (e) {
      if (e.problem == StorageProblem.missing) throw MissingSyncFile(name);
      rethrow;
    }
  }

  @override
  Future<void> write(String name, Uint8List bytes) =>
      storage.write("$syncFolder/$name", bytes, mimeType: "application/gzip");

  @override
  Future<void> delete(String name) => storage.delete("$syncFolder/$name");
}

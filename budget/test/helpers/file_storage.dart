import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/files/knownFiles.dart';
import 'package:budget/struct/files/localFiles.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../fakes/fake_file_storage.dart';
import '../fakes/memory_local_files.dart';
import '../fakes/memory_secret_store.dart';

// An invented server that takes the user's files.
const StorageConnection testServer = StorageConnection.webDav(
  address: "https://cloud.example.org/remote.php/dav/files/mira",
  user: "mira",
  folder: "Cashcaval",
);
const String testServerPlace = "cloud.example.org / Cashcaval";

class TestFiles {
  final MemoryLocalFiles local = MemoryLocalFiles();
  final FakeFileStorage storage = FakeFileStorage();
}

// Connects the app to a storage in memory, with nothing on the device yet. The next test starts without a storage. Call
// it before a page opens, outside of the test's fake time or in setUp.
Future<TestFiles> connectTestFiles({bool connected = true}) async {
  TestFiles files = TestFiles();
  LocalFiles localBefore = localFiles;
  SecretStore secretsBefore = secretStore;
  Future<FileStorage> Function(StorageConnection connection, {String? password, bool byUser}) openBefore = openFileStorage;
  global.sharedPreferences = await SharedPreferences.getInstance();
  localFiles = files.local;
  openFileStorage = (_, {password, byUser = false}) async => files.storage..closed = false;
  fileUploads.reset();
  knownFiles.show(const []);
  if (connected) {
    if (secretStore is PlatformSecretStore) secretStore = MemorySecretStore();
    await saveWebDavConnection(testServer, "invented-password");
  } else {
    await global.sharedPreferences.remove(storageConnectionPreference);
    loadStorageConnection();
  }
  addTearDown(() async {
    await global.sharedPreferences.remove(storageConnectionPreference);
    loadStorageConnection();
    localFiles = localBefore;
    secretStore = secretsBefore;
    openFileStorage = openBefore;
    fileUploads.reset();
  });
  return files;
}

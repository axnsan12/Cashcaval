import 'dart:convert';

import 'package:budget/pages/homePage/homePageBackupBanner.dart';
import 'package:budget/pages/storage/storageFlow.dart';
import 'package:budget/pages/storage/webDavPage.dart';
import 'package:budget/struct/backupRetention.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/storage/webDavStorage.dart';
import 'package:budget/struct/sync/syncFile.dart';
import 'package:budget/struct/sync/syncState.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/widgets/accountAndBackup.dart' show openStorage;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/memory_secret_store.dart';
import 'helpers/widget_harness.dart';

// Which storage a device uses (docs/features/storage.md §7). Servers, names and passwords are invented.

const StorageConnection nextcloud = StorageConnection.webDav(
  address: "https://cloud.example.org/remote.php/dav/files/mira",
  user: "mira",
  folder: "Cashcaval",
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MemorySecretStore secrets;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    secretStore = secrets = MemorySecretStore();
    storageRefused = false;
    await loadTestSettings();
    loadStorageConnection();
  });

  tearDown(() {
    global.sharedPreferences.remove(storageConnectionPreference);
    loadStorageConnection();
  });

  test('a device that is signed in to Google starts with Google Drive', () {
    expect(storageConnection, isNull);
    appStateSettings["hasSignedIn"] = true;
    expect(isGoogleDriveStorage, isTrue);
    expect(isStorageReady, isFalse, reason: "the sign-in of this launch is still to come");
    appStateSettings["hasSignedIn"] = false;
    expect(storageConnection, isNull);
  });

  test('a connection comes back with the next start, and only the secret store has the password', () async {
    await useWebDavStorage(nextcloud, "invented-password");
    loadStorageConnection();
    expect(storageConnection!.place, "cloud.example.org / Cashcaval");
    expect(storageConnection!.user, "mira");
    expect(isStorageReady, isTrue);
    expect(secrets.values, {webDavPasswordSecret: "invented-password"});
    for (String key in global.sharedPreferences.getKeys()) {
      expect(global.sharedPreferences.get(key).toString(), isNot(contains("invented-password")));
    }
    // Neither do the settings hold the server, because backups and sync files carry them.
    expect(json.encode(appStateSettings), isNot(contains("cloud.example.org")));

    FileStorage storage = await openFileStorage(storageConnection!);
    expect(storage, isA<WebDavStorage>());
    expect((storage as WebDavStorage).password, "invented-password");
    storage.close();
  });

  test('a server without HTTPS is known again after a start, and knows who opens it', () async {
    const StorageConnection nas = StorageConnection.webDav(
      address: "http://127.0.0.1:5005/files",
      user: "mira",
      folder: "Cashcaval",
      serverMark: "401 files",
    );
    await useWebDavStorage(nas, "x");
    loadStorageConnection();
    for (var (bool byUser, FileStorage storage) in [
      (false, await openFileStorage(storageConnection!)),
      (false, await openStorage(interactive: false)),
      (true, await openFileStorage(storageConnection!, byUser: true)),
      (true, await openStorage(interactive: true)),
    ]) {
      expect(((storage as WebDavStorage).serverMark, storage.byUser), ("401 files", byUser));
      storage.close();
    }
  });

  test('a phone that Android set up from another one asks for the password', () async {
    await useWebDavStorage(nextcloud, "invented-password");
    secrets.values.clear();
    await expectLater(
      openFileStorage(storageConnection!),
      throwsA(isA<StorageException>().having((e) => e.problem, "problem", StorageProblem.refused)),
    );
  });

  test('a sign-in to Google for an attachment leaves the storage alone', () async {
    await useWebDavStorage(nextcloud, "x");
    appStateSettings["hasSignedIn"] = true;
    expect(storageConnection!.kind, StorageKind.webDav);
    expect(googleSignInConnectsStorage, isFalse);

    // Without a storage, sync doesn't go to the account of the attachments by itself.
    await deleteStorageConnection();
    loadStorageConnection();
    expect(storageConnection, isNull);
    expect(secrets.values, isEmpty);

    await useGoogleDriveStorage();
    expect(isGoogleDriveStorage, isTrue);
    loadStorageConnection();
    expect(isGoogleDriveStorage, isTrue);
  });

  test('another storage starts afresh, and a new password for the same one does not', () async {
    SyncState state = SyncState(device: "me", written: ["me.1.0123456789abcdef.sqlite.gz"], number: 1)
      ..merged["other"] = ["other.1.0123456789abcdef.sqlite.gz"]
      ..devices["other"] = SyncedDevice(
        name: "Pixel 10a",
        kind: SyncDeviceKind.phone,
        writtenAt: DateTime(2026, 12, 1),
        file: "other.1.0123456789abcdef.sqlite.gz",
        size: 1,
        schemaVersion: 1,
      );
    await global.sharedPreferences.setString(syncStatePreference, json.encode(state.toJson()));
    Future<void> syncedOnce() async {
      await updateSettings("shouldSyncSettings", false, updateGlobalState: false);
      await updateSettings("lastSynced", DateTime(2026, 12, 1).toString(), updateGlobalState: false);
      await updateSettings("lastBackup", DateTime(2026, 12, 1).toString(), updateGlobalState: false);
      await updateSettings("cloudBackupNeedsSignIn", true, updateGlobalState: false);
    }

    await syncedOnce();
    await useWebDavStorage(nextcloud, "x");
    expect(appStateSettings["shouldSyncSettings"], isTrue);
    expect(appStateSettings["lastSynced"], isNull);
    expect(currentBackupWarning(), BackupWarning.none);
    // The key and the files of this device stay, so that a user who goes back finds them.
    expect(loadSyncState().devices, isEmpty);
    expect(loadSyncState().merged, isEmpty);
    expect(loadSyncState().device, "me");
    expect(loadSyncState().written, hasLength(1));
    DateTime lastBackup = DateTime.parse(appStateSettings["lastBackup"]);
    expect(DateTime.now().difference(lastBackup), greaterThanOrEqualTo(const Duration(days: 1)));

    await syncedOnce();
    storageRefused = true;
    await useWebDavStorage(nextcloud, "y");
    expect(appStateSettings["shouldSyncSettings"], isFalse);
    expect(appStateSettings["lastSynced"], isNotNull);
    expect(storageRefused, isFalse);
    expect(secrets.values[webDavPasswordSecret], "y");
  });

  test('a connection that this version does not know counts as none', () async {
    appStateSettings["hasSignedIn"] = true;
    await global.sharedPreferences.setString(storageConnectionPreference, '{"kind": "carrierPigeon"}');
    loadStorageConnection();
    expect(storageConnection, isNull);
  });

  test('the place of a file names the server and the folder, and no user or password', () {
    for (var (String address, String place) in [
      ("https://cloud.example.org/remote.php/dav/files/mira", "cloud.example.org / Cashcaval"),
      ("http://192.168.1.20:8080/dav", "192.168.1.20:8080 / Cashcaval"),
      ("http://[fd00::20]:8080/dav", "[fd00::20]:8080 / Cashcaval"),
      ("https://mira:secret@cloud.example.org/dav", "cloud.example.org / Cashcaval"),
    ]) {
      expect(StorageConnection.webDav(address: address, user: "mira", folder: "Cashcaval").place, place);
    }
  });

  test('an address is read as people type it', () {
    for (var (String typed, String? address) in [
      (" cloud.example.org/remote.php/dav/ ", "https://cloud.example.org/remote.php/dav"),
      ("http://192.168.1.20:8080/dav", "http://192.168.1.20:8080/dav"),
      ("https://mira:secret@cloud.example.org/dav?x=1#y", "https://cloud.example.org/dav"),
      ("https://cloud.example.org", "https://cloud.example.org"),
      ("https://cloud.example.org/My%20Files/a b", "https://cloud.example.org/My%20Files/a%20b"),
      ("ftp://cloud.example.org", null),
      ("https://", null),
      ("", null),
    ]) {
      expect(parseServerAddress(typed)?.toString(), address, reason: typed);
    }
    expect(parseStorageFolder(" /Apps//Cashcaval/ "), "Apps/Cashcaval");
    expect(parseStorageFolder("../other"), isNull);
    expect(parseStorageFolder(" / "), isNull);
  });
}

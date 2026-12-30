import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:budget/database/rowVersions.dart' show hasUnsentVersions;
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/sync/folderSyncStorage.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/struct/syncRegistry.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter/material.dart' show Scaffold;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart' show GoogleSignInPlatform;
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/fake_file_storage.dart';
import 'fakes/fake_google_sign_in.dart';
import 'fakes/memory_secret_store.dart';
import 'helpers/external_pages_harness.dart' show pumpExternalApp;
import 'helpers/settle_io.dart';
import 'helpers/sync_harness.dart';
import 'helpers/throwaway_database.dart';
import 'helpers/widget_harness.dart';

// "Sync on Every Change" (docs/features/storage.md §5.7). Data is invented.

// Counts the syncs that reached the storage.
class _CountingStorage extends FakeFileStorage {
  int syncs = 0;

  @override
  Future<StorageListing> list(String folder) {
    if (folder == syncFolder) syncs++;
    return super.list(folder);
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;
  late _CountingStorage storage;
  late Future<FileStorage> Function(StorageConnection connection, {String? password, bool byUser}) openStorage;

  setUpAll(() => TestWidgetsFlutterBinding.ensureInitialized());

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    folder = Directory.systemTemp.createTempSync("sync-after-change");
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("plugins.flutter.io/path_provider"),
      (call) async => folder.path,
    );
    secretStore = MemorySecretStore();
    storage = _CountingStorage();
    openStorage = openFileStorage;
    openFileStorage = (_, {password, byUser = false}) async => storage..closed = false;
    fileUploads.reset();
    resetSync();
    entireAppLoaded = true;
    storageRefused = runningCloudFunctions = false;
    await loadTestSettings({"autoBackups": false, "syncEveryChange": true});
    await global.sharedPreferences.setString("userSettings", json.encode(appStateSettings));
    await saveWebDavConnection(
      const StorageConnection.webDav(address: "https://nas.example.org/dav", user: "mira", folder: "Cashcaval"),
      "x",
    );
    global.database = FinanceDatabase(throwawayDatabase(File("${folder.path}/db.sqlite")), isMainDatabase: true);
    await global.database.into(global.database.wallets).insert(
        WalletsCompanion.insert(walletPk: const Value("0"), name: "Card", order: 0));
  });

  tearDown(() async {
    openFileStorage = openStorage;
    await global.sharedPreferences.remove(storageConnectionPreference);
    loadStorageConnection();
    await global.database.close();
    folder.deleteSync(recursive: true);
  });

  test("every synced table counts, but for those that the app works out by itself", () async {
    int events = 0;
    StreamSubscription<void> changes = global.database.watchAllForAutoSync().listen((_) => events++);
    await waitUntil(() => events == 1);
    for (SyncedTable table in syncedTables) {
      events = 0;
      global.database.notifyUpdates({TableUpdate(table.name)});
      await pumpEventQueue();
      expect(events, table.isDerived ? 0 : 1, reason: table.name);
    }
    expect(
      [for (SyncedTable table in syncedTables) if (table.isDerived) table.name],
      ["external_source_states", "external_transactions", "external_matches"],
    );
    await changes.cancel();
  });

  Future<void> addPerson(String name) =>
      global.database.into(global.database.people).insert(PeopleCompanion.insert(name: name, order: 0));

  // Listens as the app does, and brings its first data into the storage.
  Future<void> open(WidgetTester tester) async {
    await pumpExternalApp(tester, const Scaffold());
    StreamSubscription<void> changes = global.database.watchAllForAutoSync().listen((_) => syncAfterChange());
    addTearDown(changes.cancel);
    await settle(tester);
    await tester.pump(const Duration(seconds: 5));
    await settleIo(tester, until: () async => canSyncData && storage.writes.isNotEmpty);
    expect(storage.syncs, 1);
    storage.syncs = 0;
  }

  // Lets the 5 seconds after a change pass, and the sync that they start.
  Future<void> pass(WidgetTester tester, {int seconds = 5}) async {
    await settle(tester, rounds: 2);
    for (int i = 0; i < seconds; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await settle(tester, rounds: 2);
    await settleIo(tester, until: () async => canSyncData);
  }

  Future<void> write(WidgetTester tester, Future<Object?> Function() change) async {
    await tester.runAsync(change);
    await settle(tester, rounds: 1, step: Duration.zero);
  }

  Future<bool> hasUnsent(WidgetTester tester) async =>
      (await tester.runAsync(() => hasUnsentVersions(global.database)))!;

  testWidgets("many writes in a row make one sync, 5 seconds after the last one", (tester) async {
    await open(tester);
    for (int i = 0; i < 10; i++) {
      await write(tester, () => addPerson("Person $i"));
      await tester.pump(const Duration(seconds: 4));
    }
    expect(storage.syncs, 0);
    await pass(tester);
    expect(storage.syncs, 1);
    expect(await hasUnsent(tester), isFalse);
    await pass(tester, seconds: 60);
    expect(storage.syncs, 1);
  });

  // Ends the work that holds syncs back, and lets the sync that waits for it pass.
  Future<void> endWork(WidgetTester tester) async {
    runningCloudFunctions = false;
    await pass(tester);
    expect(await hasUnsent(tester), isFalse);
  }

  testWidgets("work that is not over yet holds the sync back, but not forever", (tester) async {
    await open(tester);
    runningCloudFunctions = true;
    addTearDown(() => runningCloudFunctions = false);
    await write(tester, () => addPerson("Ana"));
    await pass(tester, seconds: 40);
    expect(storage.syncs, 0);
    runningCloudFunctions = false;
    await pass(tester);
    expect(storage.syncs, 1);

    runningCloudFunctions = true;
    await write(tester, () => addPerson("Radu"));
    await pass(tester, seconds: 115);
    expect(storage.syncs, 1);
    await pass(tester, seconds: 15);
    expect(storage.syncs, 2);
    await endWork(tester);
  });

  testWidgets("the writes of the work that holds a sync back do not hold it back for longer", (tester) async {
    await open(tester);
    runningCloudFunctions = true;
    addTearDown(() => runningCloudFunctions = false);
    // As the upload of many files does, which writes a row after each one.
    for (int i = 0; i < 12; i++) {
      await write(tester, () => addPerson("Person $i"));
      await pass(tester, seconds: 8);
    }
    expect(storage.syncs, 0);
    for (int i = 12; i < 18; i++) {
      await write(tester, () => addPerson("Person $i"));
      await pass(tester, seconds: 8);
    }
    expect(storage.syncs, 1);
    await endWork(tester);
  });

  testWidgets("writes without a pause of 5 seconds get a sync after two minutes", (tester) async {
    await open(tester);
    Future<void> writes(int count) async {
      for (int i = 0; i < count; i++) {
        await write(tester, () => addPerson("Person"));
        await tester.pump(const Duration(seconds: 2));
      }
      await settle(tester, rounds: 2, step: Duration.zero);
      await settleIo(tester, until: () async => canSyncData);
    }

    await writes(57);
    expect(storage.syncs, 0);
    await writes(6);
    expect(storage.syncs, 1);
    // The first sync may lack the last writes.
    await pass(tester);
    expect(storage.syncs, lessThanOrEqualTo(2));
    expect(await hasUnsent(tester), isFalse);
  });

  testWidgets("what the app works out by itself goes along with the next sync", (tester) async {
    await open(tester);
    await write(tester, () => global.database.customStatement("PRAGMA foreign_keys = OFF"));
    await write(
      tester,
      () => global.database.into(global.database.externalSourceStates).insert(ExternalSourceStatesCompanion.insert(
            externalSourceFk: "bank",
            status: ExternalSourceStatus.values.first,
            dateTimeModified: Value(DateTime.now()),
          )),
    );
    // Something else can start the look for changes.
    syncAfterChange();
    await pass(tester, seconds: 10);
    expect((storage.syncs, await hasUnsent(tester)), (0, true));
    await write(tester, () => addPerson("Ana"));
    await pass(tester);
    expect((storage.syncs, await hasUnsent(tester)), (1, false));
  });

  testWidgets("a change during a sync gets one after it", (tester) async {
    await open(tester);
    Completer<void> server = storage.waitBeforeWrite = Completer();
    await write(tester, () => addPerson("Ana"));
    await settle(tester, rounds: 2);
    await tester.pump(const Duration(seconds: 5));
    await settleIo(tester, until: () async => loadSyncState().number == 2);
    await write(tester, () => addPerson("Radu"));
    storage.waitBeforeWrite = null;
    server.complete();
    await settleIo(tester, until: () async => canSyncData);
    expect((storage.syncs, await hasUnsent(tester)), (1, true));
    await pass(tester);
    expect((storage.syncs, await hasUnsent(tester)), (2, false));
    await pass(tester, seconds: 60);
    expect(storage.syncs, 2);
  });

  testWidgets("a sync that fails is not tried again until the next change", (tester) async {
    await open(tester);
    storage.failure = const StorageException(StorageProblem.unreachable);
    await write(tester, () => addPerson("Ana"));
    await pass(tester);
    await pass(tester, seconds: 60);
    expect(storage.syncs, 1);
    storage.failure = null;
    await write(tester, () => addPerson("Radu"));
    await pass(tester);
    expect((storage.syncs, await hasUnsent(tester)), (2, false));
  });

  // The popup of a sync that failed holds the sync until the user closes it.
  Future<void> expectFailed(WidgetTester tester, String reason, {required String button}) async {
    await settleIo(tester, until: () async => find.text("Syncing Failed").evaluate().isNotEmpty);
    expect(find.textContaining(reason, findRichText: true), findsOneWidget);
    await tester.tap(find.text(button));
    await settle(tester);
    expect(find.text("Syncing Failed"), findsNothing);
    await settleIo(tester, until: () async => canSyncData);
  }

  Future<void> change(WidgetTester tester, String name) async {
    await write(tester, () => addPerson(name));
    await settle(tester, rounds: 2);
    await tester.pump(const Duration(seconds: 5));
    await settle(tester, rounds: 2);
  }

  int popups() => find.text("Syncing Failed").evaluate().length;

  for (StorageException error in const [
    StorageException(StorageProblem.full, status: 507),
    StorageException(StorageProblem.failed, status: 500),
  ]) {
    testWidgets("an error ${error.status} is told once, and a change tries again after 15 minutes", (tester) async {
      await open(tester);
      storage.failure = error;
      await change(tester, "Ana");
      await expectFailed(tester, "${error.status}", button: "OK");
      expect(storage.syncs, 1);
      expect(loadSyncState().failure!.text, contains("${error.status}"));
      await write(tester, () => addPerson("Radu"));
      await pass(tester, seconds: 20);
      expect((storage.syncs, popups()), (1, 0));

      Future<void> passTime() async => storageFailedAt = storageFailedAt!.subtract(const Duration(minutes: 15));
      await passTime();
      await write(tester, () => addPerson("Mira"));
      await pass(tester);
      expect((storage.syncs, popups()), (2, 0));

      // The user hears it again.
      await tester.runAsync(() async => unawaited(syncData(navigatorKey.currentContext!)));
      await expectFailed(tester, "${error.status}", button: "OK");
      expect(storage.syncs, 3);

      storage.failure = null;
      await passTime();
      await write(tester, () => addPerson("Dan"));
      await pass(tester);
      expect((storage.syncs, await hasUnsent(tester), loadSyncState().failure), (4, false, null));
      await write(tester, () => addPerson("Ioana"));
      await pass(tester);
      expect((storage.syncs, await hasUnsent(tester)), (5, false));
    });
  }

  testWidgets("a missing sign-in to Google is told once, and the next change tries again", (tester) async {
    await open(tester);
    GoogleSignInPlatform platform = GoogleSignInPlatform.instance;
    FakeGoogleSignIn google = FakeGoogleSignIn();
    GoogleSignInPlatform.instance = google;
    errorSigningInDuringCloud = false;
    await tester.runAsync(saveGoogleDriveConnection);
    appStateSettings["hasSignedIn"] = true;
    appStateSettings["currentUserEmail"] = "mira@example.org";
    googleUser = GoogleUser.fromStoredAccount();
    addTearDown(() {
      GoogleSignInPlatform.instance = platform;
      googleUser = null;
      errorSigningInDuringCloud = false;
    });
    await change(tester, "Ana");
    await expectFailed(tester, "Sign in", button: "Later");
    int requests = google.tokenRequests;
    expect(requests, greaterThan(0));
    expect(loadSyncState().failure!.endedSync, isTrue);
    await write(tester, () => addPerson("Radu"));
    await pass(tester);
    expect((google.tokenRequests, popups()), (requests * 2, 0));
  });

  testWidgets("what a sync merges starts none", (tester) async {
    await open(tester);
    await tester.runAsync(() async {
      FinanceDatabase phone = global.database;
      Device laptop = Device("laptop", folder);
      await laptop.addTransaction("tea", DateTime(2026, 5));
      storage.closed = false;
      await laptop.sync(null, storage: FolderSyncStorage(storage));
      await laptop.db.close();
      global.database = phone;
    });
    storage.syncs = 0;
    await write(tester, () => addPerson("Ana"));
    await pass(tester);
    expect(await tester.runAsync(() async => (await global.database.select(global.database.transactions).get()).length), 1);
    await pass(tester, seconds: 60);
    expect((storage.syncs, await hasUnsent(tester)), (1, false));
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/storage/storageFlow.dart' show useWebDavStorage;
import 'package:budget/struct/backgroundJobs.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/files/localFiles.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/sync/syncTriggers.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/widgets/accountAndBackup.dart' show lastCloudBackup;
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/navigationSidebar.dart' show getTimeLastSynced;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/fake_file_storage.dart';
import 'fakes/memory_local_files.dart';
import 'fakes/memory_secret_store.dart';
import 'helpers/settle_io.dart';
import 'helpers/throwaway_database.dart';
import 'helpers/widget_harness.dart';

// Syncs that nobody asks for (docs/features/storage.md §5.7). Data is invented.

const StorageConnection nas = StorageConnection.webDav(
  address: "http://192.168.1.20/dav",
  user: "mira",
  folder: "Cashcaval",
);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;
  late FakeFileStorage storage;
  late MemoryLocalFiles local;
  late Future<FileStorage> Function(StorageConnection connection, {String? password, bool byUser}) openStorage;
  late List<MethodCall> scheduled;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    openStorage = openFileStorage;
  });

  setUp(() async {
    folder = Directory.systemTemp.createTempSync("sync_triggers");
    scheduled = [];
    var messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel("plugins.flutter.io/path_provider"),
      (call) async => folder.path,
    );
    messenger.setMockMethodCallHandler(backgroundScheduleChannel, (call) async {
      scheduled.add(call);
      return null;
    });
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    secretStore = MemorySecretStore();
    storage = FakeFileStorage();
    openFileStorage = (_, {password, byUser = false}) async {
      expect(byUser, isFalse, reason: "nobody has asked for these syncs, backups and uploads");
      return storage..closed = false;
    };
    localFiles = local = MemoryLocalFiles();
    fileUploads.reset();
    storageRefused = false;
    entireAppLoaded = true;
    runningCloudFunctions = false;
    await loadTestSettings({"autoBackups": false});
    // A copy of the database takes the settings that the app stored.
    await global.sharedPreferences.setString("userSettings", json.encode(appStateSettings));
    loadStorageConnection();
    global.database = FinanceDatabase(
      throwawayDatabase(File("${folder.path}/db.sqlite")),
      isMainDatabase: true,
    );
  });

  tearDown(() async {
    openFileStorage = openStorage;
    await global.sharedPreferences.remove(storageConnectionPreference);
    loadStorageConnection();
    await global.database.close();
    folder.deleteSync(recursive: true);
  });

  Future<void> addTransaction(String name) => global.database.into(global.database.transactions).insert(
        TransactionsCompanion.insert(name: name, amount: -1, note: "", categoryFk: "0"),
      );

  List<String> syncFiles() => [
        for (String path in storage.files.keys)
          if (path.startsWith("Sync/")) path,
      ];

  test('a sync is due for unsent changes, or after an hour without one', () {
    DateTime now = DateTime(2026, 12, 26, 18);
    bool due({bool unsent = false, int? synced, int? tried, bool network = false}) => syncIsDue(
          hasUnsentChanges: unsent,
          lastSync: synced == null ? null : now.subtract(Duration(minutes: synced)),
          lastTry: tried == null ? null : now.subtract(Duration(minutes: tried)),
          now: now,
          networkChanged: network,
        );
    expect(due(), isTrue, reason: "it has never synced");
    expect(due(synced: 59), isFalse);
    expect(due(synced: 60), isTrue);
    expect(due(synced: 5, unsent: true), isTrue);
    // After a sync that failed, it waits, or for another network.
    expect(due(synced: 600, unsent: true, tried: 14), isFalse);
    expect(due(synced: 600, unsent: true, tried: 15), isTrue);
    expect(due(synced: 600, unsent: true, tried: 1, network: true), isTrue);
    expect(due(synced: 5, tried: 1, network: true), isFalse);
    // A clock that was set back leaves times in the future.
    expect(due(synced: -600, tried: -600), isTrue);
  });

  test('the hourly job is there while a server is connected and sync is on', () async {
    await scheduleBackgroundSync();
    await saveWebDavConnection(nas, "x");
    await scheduleBackgroundSync();
    appStateSettings["backupSync"] = false;
    await scheduleBackgroundSync();
    appStateSettings["backupSync"] = true;
    await deleteStorageConnection();
    await scheduleBackgroundSync();
    expect(scheduled.map((call) => call.method), ["cancel", "schedulePeriodic", "cancel", "cancel"]);
    Map<dynamic, dynamic> job = scheduled[1].arguments;
    // StorageSync.kt goes by the name.
    expect((job["name"], job["task"], job["hours"], job["requiresNetwork"]), ("storageSync", "storageSync", 1, true));
  });

  test('the job sends the changes, and makes the backup of the day', () async {
    await addTransaction("Coffee");
    await syncStorageInBackground(storage, shouldStop: () => false);
    expect(syncFiles(), hasLength(1));
    expect(storage.files.keys.where((path) => path.startsWith("Backups/")), isEmpty);
    expect(DateTime.now().difference(getTimeLastSynced()!).inMinutes, 0);

    // StorageSync.kt learns about unsent changes from this alone.
    expect(global.sharedPreferences.getBool("storageUnsentChanges"), isFalse);
    await addTransaction("Tea");
    await noteUnsentChanges(global.database);
    expect(global.sharedPreferences.getBool("storageUnsentChanges"), isTrue);
    await syncStorageInBackground(storage, shouldStop: () => false);
    expect(global.sharedPreferences.getBool("storageUnsentChanges"), isFalse);

    appStateSettings["autoBackups"] = true;
    await syncStorageInBackground(storage, shouldStop: () => false);
    expect(DateTime.now().difference(lastCloudBackup()!).inMinutes, 0);
    await syncStorageInBackground(storage, shouldStop: () => false);
    expect(syncFiles(), hasLength(2), reason: "there was nothing more to send");
    expect(storage.files.keys.where((path) => path.startsWith("Backups/")), hasLength(1));
  });

  test('the job is there for files that wait, also while sync is off', () async {
    await saveWebDavConnection(nas, "x");
    appStateSettings["backupSync"] = false;
    await addFile(global.database, bytes: Uint8List(3), path: "a.txt");
    await scheduleBackgroundSync();
    await fileUploads.run();
    await scheduleBackgroundSync();
    expect(scheduled.map((call) => call.method), ["schedulePeriodic", "cancel"]);
  });

  group('the job uploads the files that wait', () {
    Future<void> job({bool sync = true, bool Function()? shouldStop}) =>
        uploadFilesInBackground(storage, nas, shouldStop: shouldStop ?? () => false, sync: sync);

    test('and then tells the other devices where they are', () async {
      String filePk = await addFile(global.database, bytes: Uint8List(3), path: "a.txt");
      await syncStorageInBackground(storage, shouldStop: () => false);
      expect(storage.files.keys, isNot(contains("a.txt")));
      // StorageSync.kt learns about them from this alone.
      expect(global.sharedPreferences.getBool("storageFilesWaiting"), isTrue);
      await job();
      expect(storage.files.keys, contains("a.txt"));
      expect(local.waitingFiles, isEmpty);
      expect((await namedFileOf(global.database, filePk))!.provider, nas.place);
      expect(syncFiles(), hasLength(2));
      expect(global.sharedPreferences.getBool("storageFilesWaiting"), isFalse);
      expect(global.sharedPreferences.getBool("storageUnsentChanges"), isFalse);
      int calls = storage.calls;
      await job();
      expect(storage.calls, calls, reason: "nothing waits");
    });

    test('and leaves the rest to the app when that starts', () async {
      for (int i = 1; i <= 2; i++) {
        await addFile(global.database, bytes: Uint8List(i), path: "$i.txt");
      }
      await job(shouldStop: () => storage.files.isNotEmpty);
      expect(storage.files, hasLength(1));
      expect(local.waitingFiles, hasLength(1));
      // The app finds what the job did, and goes on with the other file alone.
      await saveWebDavConnection(nas, "x");
      await fileUploads.run();
      expect(storage.writes, ["1.txt", "2.txt"]);
    });

    test('and tells the other devices about the rest when the server refuses one', () async {
      await addFile(global.database, bytes: Uint8List(3), path: "too-large.txt");
      await addFile(global.database, bytes: Uint8List(4), path: "b.txt");
      storage.beforeWrite = (path) {
        if (path == "too-large.txt") throw const StorageException(StorageProblem.failed, status: 413);
      };
      await expectLater(job(), throwsA(isA<StorageException>()));
      expect(storage.files.keys, contains("b.txt"));
      expect(syncFiles(), hasLength(1));
      expect(global.sharedPreferences.getBool("storageFilesWaiting"), isTrue);
    });

    test('without a sync while that is off', () async {
      await addFile(global.database, bytes: Uint8List(3), path: "a.txt");
      await job(sync: false);
      expect(storage.files.keys, ["a.txt"]);
    });
  });

  group('after a refusal', () {
    // StorageSync.kt goes by this alone.
    bool jobWaits() => global.sharedPreferences.getInt("storageRefusedAt") != null;

    test('the job waits, and not while the storage only cannot be reached', () async {
      for (StorageProblem problem in [
        StorageProblem.unreachable,
        StorageProblem.serverUnknown,
        StorageProblem.wrongAddress,
      ]) {
        await noteRefusal(StorageException(problem));
        expect(jobWaits(), isFalse, reason: problem.name);
      }
      for (StorageProblem problem in [
        StorageProblem.full,
        StorageProblem.readOnly,
        StorageProblem.refused,
        StorageProblem.failed,
        StorageProblem.needsUser,
      ]) {
        await noteRefusal(StorageException(problem));
        expect(jobWaits(), isTrue, reason: problem.name);
        await forgetRefusal();
        expect(jobWaits(), isFalse);
      }
    });

    test('of a file in the app, the job waits too, until the app is open again or the storage changes', () async {
      await saveWebDavConnection(nas, "x");
      await addFile(global.database, bytes: Uint8List(3), path: "a.txt");
      storage.failure = const StorageException(StorageProblem.unreachable);
      await fileUploads.run();
      expect(jobWaits(), isFalse);
      storage.failure = const StorageException(StorageProblem.full, status: 507);
      await fileUploads.run();
      expect(jobWaits(), isTrue);
      SyncTriggers().didChangeAppLifecycleState(AppLifecycleState.paused);
      await pumpEventQueue();
      expect(jobWaits(), isTrue);
      SyncTriggers().didChangeAppLifecycleState(AppLifecycleState.resumed);
      await waitUntil(() => !jobWaits());
      await noteRefusal(const StorageException(StorageProblem.full));
      await useWebDavStorage(nas, "another password");
      expect(jobWaits(), isFalse);
    });
  });

  test('the job leaves the settings alone, because the app may have changed them meanwhile', () async {
    appStateSettings["autoBackups"] = true;
    await global.sharedPreferences.setString("userSettings", '{"theme": "changed by the app"}');
    await syncStorageInBackground(storage, shouldStop: () => false);
    expect(storage.files, hasLength(2));
    expect(global.sharedPreferences.getString("userSettings"), '{"theme": "changed by the app"}');
  });

  test('the job stops when the app starts', () async {
    await addTransaction("Coffee");
    await expectLater(syncStorageInBackground(storage, shouldStop: () => true), throwsA(anything));
    expect(storage.files, isEmpty);
    expect(global.sharedPreferences.getInt(storageSyncedAtPreference), isNull);
  });

  group('in the app', () {
    late SyncTriggers triggers;

    Future<void> open(WidgetTester tester) async {
      triggers = SyncTriggers();
      await tester.pumpWidget(
        EasyLocalization(
          supportedLocales: const [Locale("en")],
          startLocale: const Locale("en"),
          saveLocale: false,
          path: "unused",
          assetLoader: const EnglishTranslations(),
          child: MaterialApp(navigatorKey: navigatorKey, theme: getLightTheme(), home: const Scaffold()),
        ),
      );
      await settle(tester);
      await tester.runAsync(() async {
        await saveWebDavConnection(nas, "x");
        // The app looks for its primary account after a sync.
        await global.database.into(global.database.wallets).insert(
              WalletsCompanion.insert(walletPk: const Value("0"), name: "Cash", order: 0),
            );
      });
    }

    // Runs a trigger to its end. The sync works with files, outside the clock of the test.
    Future<void> trigger(WidgetTester tester, {bool networkChanged = false}) async {
      await tester.runAsync(() => triggers.syncIfDue(networkChanged: networkChanged));
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('the return to the app syncs once, and not again right away', (tester) async {
      await open(tester);
      await trigger(tester);
      expect(syncFiles(), hasLength(1));
      int calls = storage.calls;
      await trigger(tester);
      await trigger(tester, networkChanged: true);
      expect(storage.calls, calls);

      await tester.runAsync(() => addTransaction("Coffee"));
      await trigger(tester);
      expect(syncFiles(), hasLength(2));
    });

    testWidgets('a server out of reach is asked again when the network changes, without a word', (tester) async {
      await open(tester);
      await tester.runAsync(() => addTransaction("Coffee"));
      storage.failure = const StorageException(StorageProblem.unreachable);
      await trigger(tester);
      expect(find.text("Syncing Failed"), findsNothing);
      int calls = storage.calls;
      expect(calls, greaterThan(0));
      await trigger(tester);
      expect(storage.calls, calls, reason: "it waits a while");

      storage.failure = null;
      await trigger(tester, networkChanged: true);
      expect(syncFiles(), hasLength(1));
    });

    testWidgets('files that wait go up when the network changes, also when no sync is due', (tester) async {
      await open(tester);
      await trigger(tester);
      storage.failure = const StorageException(StorageProblem.unreachable);
      await tester.runAsync(() async {
        await addFile(global.database, bytes: Uint8List(3), path: "a.txt");
        await fileUploads.run();
        await triggers.catchUp();
      });
      expect(fileUploads.waiting, hasLength(1));
      storage.failure = null;
      await tester.runAsync(() => triggers.catchUp(networkChanged: true));
      await tester.pump(const Duration(seconds: 1));
      expect(storage.files.keys, contains("a.txt"));
    });

    testWidgets('nothing syncs by itself without a storage, or before the question after a restore', (tester) async {
      await open(tester);
      await global.sharedPreferences.setBool(askBeforeSyncPreference, true);
      await trigger(tester);
      await global.sharedPreferences.remove(askBeforeSyncPreference);
      await tester.runAsync(deleteStorageConnection);
      await trigger(tester, networkChanged: true);
      expect(storage.calls, 0);
    });
  });
}

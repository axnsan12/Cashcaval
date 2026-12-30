import 'dart:convert';
import 'dart:io';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/activityPage.dart';
import 'package:budget/pages/storage/storageFlow.dart' show useWebDavStorage;
import 'package:budget/struct/backgroundJobs.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/matchRunner.dart' show runMatchingForAccount;
import 'package:budget/struct/external/notificationRuntime.dart' show loadTranslationsInBackground;
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/files/localFiles.dart';
import 'package:budget/struct/notificationPlans.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/sync/folderSyncStorage.dart';
import 'package:budget/struct/sync/syncTriggers.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/struct/tidyLabels.dart';
import 'package:budget/widgets/accountAndBackup.dart'
    show DriveFileAccessMissing, googleBaseScopes, googleUser, lastCloudBackup;
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/navigationSidebar.dart' show getTimeLastSynced;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart' show GoogleSignInPlatform;
import 'package:googleapis/drive/v3.dart' show DetailedApiRequestError, DriveApi;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' show MockClient;
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/fake_file_storage.dart';
import 'fakes/fake_google_sign_in.dart';
import 'fakes/memory_local_files.dart';
import 'fakes/memory_secret_store.dart';
import 'fakes/recording_notifications.dart';
import 'helpers/settle_io.dart';
import 'helpers/sync_harness.dart' show Device;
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
    resetSync();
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

  // What the app asked of StorageSync.kt.
  List<String> jobs() => [
        for (MethodCall call in scheduled)
          switch (call.method) {
            "scheduleSync" => call.arguments["restart"] == true ? "restart" : "keep",
            _ => call.method,
          },
      ];

  List<String> syncFiles() => [
        for (String path in storage.files.keys)
          if (path.startsWith("Sync/")) path,
      ];

  test('a sync is due for unsent changes, and in front of the user after an hour without one', () {
    DateTime now = DateTime(2026, 12, 26, 18);
    bool due({bool unsent = false, int? synced, int? tried, bool network = false, bool inForeground = true}) => syncIsDue(
          hasUnsentChanges: unsent,
          inForeground: inForeground,
          lastSync: synced == null ? null : now.subtract(Duration(minutes: synced)),
          lastTry: tried == null ? null : now.subtract(Duration(minutes: tried)),
          now: now,
          networkChanged: network,
        );
    expect(due(), isTrue, reason: "it has never synced");
    expect(due(synced: 59), isFalse);
    expect(due(synced: 60), isTrue);
    expect(due(synced: 5, unsent: true), isTrue);
    expect(due(inForeground: false), isFalse, reason: "the changes of other devices can wait");
    expect(due(synced: 5, unsent: true, inForeground: false), isTrue);
    // After a sync that failed, it waits, or for another network.
    expect(due(synced: 600, unsent: true, tried: 14), isFalse);
    expect(due(synced: 600, unsent: true, tried: 15), isTrue);
    expect(due(synced: 600, unsent: true, tried: 1, network: true), isTrue);
    expect(due(synced: 5, tried: 1, network: true), isFalse);
    // A clock that was set back leaves times in the future.
    expect(due(synced: -600, tried: -600), isTrue);
  });

  for (StorageKind kind in StorageKind.values) {
    test('the job is there for unsent changes to ${kind.name}, and not to fetch', () async {
      if (kind == StorageKind.webDav) {
        await saveWebDavConnection(nas, "x");
      } else {
        appStateSettings["hasSignedIn"] = true;
      }
      expect(storageConnection!.kind, kind);
      await noteUnsentChanges(global.database);
      await scheduleBackgroundSync();
      expect(scheduled, isEmpty, reason: "nothing waits");

      await addTransaction("Coffee");
      await noteUnsentChanges(global.database);
      await addTransaction("Tea");
      await noteUnsentChanges(global.database);
      expect(jobs(), ["restart"], reason: "the hour runs from the first change on");
      // Such as at the next start of the app.
      await scheduleBackgroundSync();
      expect(jobs(), ["restart", "keep"]);

      await syncStorageInBackground(JobStorage.folder(storage), shouldStop: () => false);
      await scheduleBackgroundSync();
      expect(jobs(), ["restart", "keep"], reason: "the job ends by itself");
      await addTransaction("Water");
      await noteUnsentChanges(global.database);
      expect(jobs(), ["restart", "keep", "restart"]);
    });
  }

  for (AppLifecycleState state in [AppLifecycleState.inactive, AppLifecycleState.paused]) {
    test('a change from right before the app is ${state.name} gets a job', () async {
      await saveWebDavConnection(nas, "x");
      await addTransaction("Coffee");
      SyncTriggers().didChangeAppLifecycleState(state);
      await waitUntil(() => scheduled.isNotEmpty);
      expect(jobs().first, "restart");
      expect(jobHasWork(), isTrue);
    });
  }

  test('the first change is noted at once, while the app is open', () async {
    await saveWebDavConnection(nas, "x");
    SyncTriggers triggers = SyncTriggers()..start();
    addTearDown(() => WidgetsBinding.instance.removeObserver(triggers));
    await pumpEventQueue();
    expect(jobs(), isEmpty);
    await addTransaction("Coffee");
    await addTransaction("Tea");
    await waitUntil(() => scheduled.isNotEmpty);
    await pumpEventQueue();
    expect(jobs(), ["restart"]);
    expect(global.sharedPreferences.getBool("storageUnsentChanges"), isTrue);
  });

  test('the job tells StorageSync.kt whether a later one has something to do', () async {
    List<Object?> answers = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(backgroundChannel,
        (call) async {
      if (call.method == "task") return backgroundTaskSync;
      if (call.method == "done") answers.add(call.arguments);
      return null;
    });
    for (BackgroundTask task in <BackgroundTask>[
      () async => true,
      () async => false,
      () async => null,
      () async => throw StateError("invented"),
    ]) {
      await runBackgroundJob({backgroundTaskSync: task});
    }
    expect(answers, [
      {"ok": true, "again": true},
      {"ok": true, "again": false},
      {"ok": true},
      {"ok": false},
    ]);
  });

  test('no job is there without a storage, or while it may not sync', () async {
    await addTransaction("Coffee");
    await noteUnsentChanges(global.database);
    expect(jobs(), ["cancel"]);
    await saveWebDavConnection(nas, "x");
    for (var (String setting, dynamic off, dynamic on) in [
      ("backupSync", false, true),
      // The settings of the other devices come first, and the user has to be there for them.
      ("shouldSyncSettings", true, false),
    ]) {
      scheduled.clear();
      appStateSettings[setting] = off;
      await scheduleBackgroundSync();
      appStateSettings[setting] = on;
      await scheduleBackgroundSync();
      expect(jobs(), ["cancel", "keep"], reason: setting);
    }
    scheduled.clear();
    await global.sharedPreferences.setBool(askBeforeSyncPreference, true);
    await scheduleBackgroundSync();
    await global.sharedPreferences.remove(askBeforeSyncPreference);
    // The user leaves the app after the answer.
    SyncTriggers().didChangeAppLifecycleState(AppLifecycleState.paused);
    await pumpEventQueue();
    expect(jobs(), ["cancel", "keep"]);
  });

  test('the job sends the changes, and makes the backup of the day', () async {
    await addTransaction("Coffee");
    await syncStorageInBackground(JobStorage.folder(storage), shouldStop: () => false);
    expect(syncFiles(), hasLength(1));
    expect(storage.files.keys.where((path) => path.startsWith("Backups/")), isEmpty);
    expect(DateTime.now().difference(getTimeLastSynced()!).inMinutes, 0);

    // StorageSync.kt learns about unsent changes from this alone.
    expect(global.sharedPreferences.getBool("storageUnsentChanges"), isFalse);
    await addTransaction("Tea");
    await noteUnsentChanges(global.database);
    expect(global.sharedPreferences.getBool("storageUnsentChanges"), isTrue);
    await syncStorageInBackground(JobStorage.folder(storage), shouldStop: () => false);
    expect(global.sharedPreferences.getBool("storageUnsentChanges"), isFalse);

    appStateSettings["autoBackups"] = true;
    await syncStorageInBackground(JobStorage.folder(storage), shouldStop: () => false);
    expect(DateTime.now().difference(lastCloudBackup()!).inMinutes, 0);
    await syncStorageInBackground(JobStorage.folder(storage), shouldStop: () => false);
    expect(syncFiles(), hasLength(2), reason: "there was nothing more to send");
    expect(storage.files.keys.where((path) => path.startsWith("Backups/")), hasLength(1));
  });

  test('the job deletes a balance correction that nothing needs, and keeps the list of deleted transactions', () async {
    FinanceDatabase db = global.database;
    DateTime day(int i) => DateTime(2026, 11, i, 12);
    await db.into(db.wallets).insert(
        WalletsCompanion.insert(walletPk: const Value("card"), name: "Card", order: 0, currency: const Value("ron")));
    ExternalAccount account = await db.externalAccountsDao.createAccount(
      walletPk: "card",
      currency: "ron",
      name: "Northbank card",
      kind: ExternalAccountKind.card,
      matchFrom: day(1),
    );
    Future<void> add(String pk, double amount) => db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value(pk),
          name: pk,
          amount: amount,
          note: "",
          categoryFk: "0",
          walletFk: const Value("card"),
          paid: const Value(true),
          dateCreated: Value(day(3)),
        ));
    await add("opening", 500);
    await add("fee", -2);
    String slate = await db.externalAccountsDao.saveSlate(
      accountPk: account.externalAccountPk,
      type: ExternalBalanceType.reading,
      amount: 500,
      referenceDate: day(5),
    );
    await runMatchingForAccount(db, account.externalAccountPk, correcting: {slate});
    expect((await db.getTransactionFromPk(correctionKey(slate))).amount, 2);
    await db.deleteTransaction("fee");

    // The job runs in an isolate of its own, whose list is empty at the start.
    await saveWebDavConnection(nas, "x");
    await global.sharedPreferences.setString("clientID", "test-device");
    await global.sharedPreferences.setInt("startedSchemaVersion", schemaVersionGlobal);
    await global.sharedPreferences.setString("userSettings",
        json.encode({...appStateSettings, "backupSync": true, "shouldSyncSettings": false}));
    await db.close();
    recentlyDeletedTransactions = [];
    await syncInBackground();
    recentlyDeletedTransactions = [];
    await loadRecentlyDeletedTransactions();
    global.database = FinanceDatabase(throwawayDatabase(File("${folder.path}/db.sqlite")), isMainDatabase: true);

    expect(syncFiles(), hasLength(1));
    expect(await global.database.tryGetTransactionFromPk(correctionKey(slate)), isNull);
    expect([for (var deleted in recentlyDeletedTransactions) deleted.key], ["fee", correctionKey(slate)]);
  });

  test('the job takes along the reminders of what another device deleted or moved', () async {
    RecordingNotifications notifications = RecordingNotifications();
    FlutterLocalNotificationsPlatform.instance = notifications;
    DateTime today = DateTime.now();
    DateTime inDays(int days) => DateTime(today.year, today.month, today.day + days, 9);
    FinanceDatabase db = global.database;
    for (var (String pk, int days) in [("Rent", 3), ("Gym", 4), ("Phone", 5)]) {
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value(pk),
            name: pk,
            amount: -1,
            note: "",
            categoryFk: "0",
            paid: const Value(false),
            type: const Value(TransactionSpecialType.upcoming),
            dateCreated: Value(inDays(days)),
          ));
    }
    // What the app scheduled before it was closed.
    await loadTranslationsInBackground();
    List<PlannedNotification> plan = [
      for (var (int i, String name) in ["Rent", "Gym", "Phone"].indexed)
        PlannedNotification(
            id: 101 + i, time: inDays(3 + i), title: "notification-upcoming-transaction-title".tr(), body: name),
    ];
    await rememberNotificationPlan(upcomingNotificationsPlanKey,
        describeNotificationPlan(["upcomingTransactions", 2, "Europe/Bucharest", 0xFF2196F3], plan));
    for (PlannedNotification n in plan) {
      notifications.pending[n.id] = PendingNotificationRequest(n.id, n.title, n.body, "upcomingTransaction");
    }

    await syncStorageInBackground(JobStorage.folder(storage), shouldStop: () => false);
    Device tablet = Device("tablet", folder);
    addTearDown(tablet.db.close);
    await tablet.sync(null, storage: FolderSyncStorage(storage));
    await tablet.deleteTransaction("Gym");
    await (tablet.db.update(tablet.db.transactions)..where((t) => t.transactionPk.equals("Phone")))
        .write(TransactionsCompanion(dateCreated: Value(inDays(6)), dateTimeModified: Value(DateTime.now())));
    await tablet.sync(null, storage: FolderSyncStorage(storage));

    await saveWebDavConnection(nas, "x");
    await global.sharedPreferences.setString("clientID", "test-device");
    await global.sharedPreferences.setInt("startedSchemaVersion", schemaVersionGlobal);
    await global.sharedPreferences.setString("userSettings",
        json.encode({...appStateSettings, "backupSync": true, "shouldSyncSettings": false}));
    await db.close();
    await syncInBackground();
    global.database = FinanceDatabase(throwawayDatabase(File("${folder.path}/db.sqlite")), isMainDatabase: true);

    expect(await global.database.tryGetTransactionFromPk("Gym"), isNull);
    expect({for (var p in notifications.pending.values) p.body}, {"Rent", "Phone"});
    expect(notifications.cancelled, unorderedEquals([102, 103]));
    expect(notifications.bodies.values, ["Phone"]);
    expect(notifications.times.values.single.day, inDays(6).day);
  });

  test('nothing is sent before the tags of the old notes are read', () async {
    FinanceDatabase db = global.database;
    await db.into(db.transactions).insert(
      TransactionsCompanion.insert(name: "Lunch", amount: -1, note: "#kfc", categoryFk: "0"),
    );
    await markLabelsFromNotesPending();
    await db.customStatement(
      "CREATE TEMP TRIGGER broken BEFORE INSERT ON main.tags BEGIN SELECT RAISE(ABORT, 'broken'); END",
    );
    Future<void> sync() => syncStorageInBackground(JobStorage.folder(storage), shouldStop: () => false);
    appStateSettings["autoBackups"] = true;
    await expectLater(sync(), throwsA(isA<OldNotesUnreadException>()));
    expect(syncFiles(), isEmpty);
    expect(storage.files.keys.where((path) => path.startsWith("Backups/")), hasLength(1));

    // The next sync reads them first.
    await db.customStatement("DROP TRIGGER broken");
    await sync();
    expect(syncFiles(), hasLength(1));
    expect((await db.select(db.tags).getSingle()).name, "kfc");
    expect(labelsFromNotesPending, isFalse);
  });

  test('the job is there for files that wait, also while sync is off', () async {
    await saveWebDavConnection(nas, "x");
    appStateSettings["backupSync"] = false;
    await addFile(global.database, bytes: Uint8List(3), path: "a.txt");
    await pumpEventQueue();
    expect(jobs(), ["restart"]);
    await fileUploads.run();
    await scheduleBackgroundSync();
    expect(jobs(), ["restart", "cancel"]);
  });

  group('the job uploads the files that wait', () {
    Future<void> job({bool sync = true, bool Function()? shouldStop}) =>
        uploadFilesInBackground(JobStorage.folder(storage), nas, shouldStop: shouldStop ?? () => false, sync: sync);

    test('and then tells the other devices where they are', () async {
      String filePk = await addFile(global.database, bytes: Uint8List(3), path: "a.txt");
      await syncStorageInBackground(JobStorage.folder(storage), shouldStop: () => false);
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

    test('without a sync while that is off, and then ends', () async {
      await saveWebDavConnection(nas, "x");
      appStateSettings["backupSync"] = false;
      await addFile(global.database, bytes: Uint8List(3), path: "a.txt");
      expect(jobHasWork(), isTrue);
      await job(sync: false);
      expect(storage.files.keys, ["a.txt"]);
      expect(global.sharedPreferences.getBool("storageUnsentChanges"), isTrue);
      expect(jobHasWork(), isFalse, reason: "it may not send the changes that wait");
    });
  });

  test('the job sends the changes to Google Drive also without the access to My Drive', () async {
    appStateSettings["autoBackups"] = true;
    DateTime? lastBackup = lastCloudBackup();
    await addTransaction("Coffee");
    JobStorage drive = JobStorage(
      sync: FolderSyncStorage(storage),
      openFiles: () async => throw DriveFileAccessMissing(),
      close: () {},
    );
    await syncStorageInBackground(drive, shouldStop: () => false);
    await uploadFilesInBackground(drive, const StorageConnection.googleDrive(), shouldStop: () => false, sync: true);
    expect(storage.files.keys, syncFiles(), reason: "the app asks for the access before it makes a backup");
    expect(syncFiles(), hasLength(1));
    expect(lastCloudBackup(), lastBackup);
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
      for (var (int status, bool waits) in [(429, false), (503, false), (403, true), (401, true)]) {
        await noteRefusal(DetailedApiRequestError(status, "invented"));
        expect(jobWaits(), waits, reason: "Google Drive answers $status");
        await forgetRefusal();
      }
      // Google Drive answers some requests with 403 when there were too many.
      DriveApi busy = DriveApi(MockClient((_) async => http.Response(
            '{"error": {"code": 403, "message": "invented", "errors": [{"reason": "userRateLimitExceeded"}]}}',
            403,
            headers: {"content-type": "application/json"},
          )));
      Object? answer;
      try {
        await busy.files.list();
      } catch (e) {
        answer = e;
      }
      expect(answer, isA<DetailedApiRequestError>());
      await noteRefusal(answer!);
      expect(jobWaits(), isFalse);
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
    await syncStorageInBackground(JobStorage.folder(storage), shouldStop: () => false);
    expect(storage.files, hasLength(2));
    expect(global.sharedPreferences.getString("userSettings"), '{"theme": "changed by the app"}');
  });

  test('the job stops when the app starts', () async {
    await addTransaction("Coffee");
    await expectLater(syncStorageInBackground(JobStorage.folder(storage), shouldStop: () => true), throwsA(anything));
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

    testWidgets('an app that started without a connection signs in to Google before it syncs', (tester) async {
      GoogleSignInPlatform before = GoogleSignInPlatform.instance;
      FakeGoogleSignIn google = FakeGoogleSignIn()..granted = {...googleBaseScopes};
      GoogleSignInPlatform.instance = google;
      addTearDown(() {
        GoogleSignInPlatform.instance = before;
        googleUser = null;
        errorSigningInDuringCloud = false;
      });
      await open(tester);
      await tester.runAsync(() async {
        await saveGoogleDriveConnection();
        // Nothing is due, because the test has no Google Drive.
        await global.database.customStatement("UPDATE row_versions SET unsent = 0");
        await global.sharedPreferences.setInt(storageSyncedAtPreference, DateTime.now().millisecondsSinceEpoch);
      });
      appStateSettings.addAll({"hasSignedIn": true, "currentUserEmail": "tester@example.com"});
      errorSigningInDuringCloud = true;
      await trigger(tester);
      expect(googleUser?.email, "tester@example.com");
      expect(storageSignInFailed, isFalse);
      expect((google.prompts, google.authentications), (0, 0));
    });

    testWidgets('while the app is not in front, only unsent changes start a sync', (tester) async {
      await open(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      await trigger(tester);
      expect(syncFiles(), hasLength(1), reason: "the primary account is new");
      int calls = storage.calls;
      await global.sharedPreferences.remove(storageSyncedAtPreference);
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

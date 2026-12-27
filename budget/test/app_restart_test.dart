// The tests open database files, which takes long on a busy machine.
@Timeout(Duration(minutes: 2))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/appRestart.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/exchangeRateUpdates.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/notificationFailures.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/localBackups.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart' as settings;
import 'package:budget/struct/settings.dart' show appStateSettings, updateSettings;
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/sync/syncLock.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/localBackupsSettings.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/restartNotice.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'fakes/fake_file_storage.dart';
import 'fakes/memory_secret_store.dart';
import 'helpers/file_storage.dart';
import 'helpers/settle_io.dart' show waitUntil;
import 'helpers/widget_harness.dart';

// Replacing and deleting the app's data, and the restart after it (docs/features/backup-and-sync.md
// §4.8). The database tests use real files, as the app opens them. Data is invented.

// Removes the new database file while the old one closes, so putting it in place fails.
class _LosesTheNewFile extends MatchScheduler {
  _LosesTheNewFile(super.db, this.incoming);
  final File incoming;

  @override
  Future<void> stop() async => incoming.deleteSync();
}

// Calls `onStop` once the restore closes the database, right before the new file takes its place.
class _ClosesTheDatabase extends MatchScheduler {
  _ClosesTheDatabase(super.db, this.onStop);
  final void Function() onStop;

  @override
  Future<void> stop() async => onStop();
}

// The new database file. A background job starts a journal for the old one right before the rename.
class _JournalAtRename implements File {
  _JournalAtRename(this.file);
  final File file;

  @override
  Future<File> writeAsBytes(List<int> bytes,
          {FileMode mode = FileMode.write, bool flush = false}) =>
      file.writeAsBytes(bytes, mode: mode, flush: flush);

  @override
  Future<File> rename(String newPath) {
    Zone.root.run(() => File(newPath + "-journal")).writeAsStringSync("old pages");
    return file.rename(newPath);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel paths = MethodChannel('plugins.flutter.io/path_provider');
  TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory folder;
  // An empty database file. Creating one on disk syncs after every statement, so the tests copy one
  // that was built in memory.
  late Directory templates;
  late File template;

  setUpAll(() async {
    templates = Directory.systemTemp.createTempSync('cashcaval-template');
    template = File(p.join(templates.path, "empty.sqlite"));
    FinanceDatabase memory = FinanceDatabase(NativeDatabase.memory());
    await memory.customStatement("VACUUM INTO ?", [template.path]);
    await memory.close();
  });
  tearDownAll(() => templates.deleteSync(recursive: true));

  setUp(() async {
    folder = Directory.systemTemp.createTempSync('cashcaval-restart');
    messenger.setMockMethodCallHandler(paths, (call) async => folder.path);
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    global.appDataClosed = false;
    settings.settingsDeleted = false;
    matchScheduler = null;
    lockAppWaitForRestart = false;
    await loadTestSettings({"hasOnboarded": true, "locale": "System"});
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(paths, null);
    matchScheduler = null;
    lockAppWaitForRestart = false;
    global.appDataClosed = false;
    settings.settingsDeleted = false;
    // Deletions and restores keep the lock, because the app starts again after them. The next one would wait for it.
    while (!await syncLock.tryAcquire()) {
      await syncLock.release();
      await pumpEventQueue();
    }
    await syncLock.release();
  });

  File databaseFile() => File(p.join(folder.path, "db.sqlite"));
  File failedNotifications() => File(p.join(folder.path, NotificationFailuresFile.fileName));

  Future<void> addWallet(FinanceDatabase db, String name) => db
      .into(db.wallets)
      .insert(WalletsCompanion.insert(name: name, order: 0));

  List<String> walletsIn(File file) {
    sqlite.Database db = sqlite.sqlite3.open(file.path);
    try {
      return [
        for (sqlite.Row row in db.select("SELECT name FROM wallets ORDER BY name"))
          row["name"] as String,
      ];
    } finally {
      db.close();
    }
  }

  Future<void> storeSettings(FinanceDatabase db, Map<String, dynamic> stored) =>
      db.createOrUpdateSettings(AppSetting(
          settingsPk: 0, settingsJSON: json.encode(stored), dateUpdated: DateTime(2026)));

  Map<String, dynamic> settingsIn(File file) {
    sqlite.Database db = sqlite.sqlite3.open(file.path);
    try {
      return json.decode(db.select("SELECT settings_j_s_o_n AS s FROM app_settings").single["s"]);
    } finally {
      db.close();
    }
  }

  // Returns a backup file with one account.
  Future<Uint8List> backupWith(String walletName,
      {Map<String, dynamic> backupSettings = const {}}) async {
    template.copySync(p.join(folder.path, "backup.sqlite"));
    FinanceDatabase backup = await constructDb("backup");
    await addWallet(backup, walletName);
    await storeSettings(backup, backupSettings);
    await backup.close();
    return File(p.join(folder.path, "backup.sqlite")).readAsBytesSync();
  }

  // Opens the app's database with one account.
  Future<void> openApp(String walletName) async {
    template.copySync(databaseFile().path);
    global.database = await constructDb("db");
    await addWallet(global.database, walletName);
  }

  group('replacing the data', () {
    test('swaps the file, keeps the earlier data in a snapshot and closes the database', () async {
      Uint8List backup = await backupWith("From the backup");
      await openApp("Before");
      exchangeRateUpdates.start();
      expect(await replaceAppData(backup), isTrue);

      expect(walletsIn(databaseFile()), ["From the backup"]);
      LocalBackup snapshot = (await getLocalBackups()).single;
      expect(snapshot.reason, SafetySnapshotReason.restore);
      expect(walletsIn(snapshot.file), ["Before"]);
      expect(File(p.join(folder.path, "db-incoming.sqlite")).existsSync(), isFalse);

      Uint8List afterReplacing = databaseFile().readAsBytesSync();
      await expectLater(addWallet(global.database, "Late"), throwsA(anything));
      await exchangeRateUpdates.check();
      expect(databaseFile().readAsBytesSync(), afterReplacing);

      Map<String, dynamic> stored =
          json.decode(global.sharedPreferences.getString("userSettings")!);
      expect(stored["databaseJustImported"], isTrue);
      RestartNotice notice = takeRestartNotice()!;
      expect(notice.keptEarlierData, isTrue);
      expect(notice.error, isNull);
      expect(takeRestartNotice(), isNull);
    });

    test('a first start mentions no earlier data', () async {
      Uint8List backup = await backupWith("From the backup");
      appStateSettings["hasOnboarded"] = false;
      await openApp("Default");
      await replaceAppData(backup);
      expect(takeRestartNotice()!.keptEarlierData, isFalse);
    });

    test('a leftover journal of the old file does not reach the new one', () async {
      Uint8List backup = await backupWith("From the backup");
      await openApp("Before");
      File journal = File(databaseFile().path + "-wal");
      await overwriteDefaultDB(backup, closeDatabase: () async {
        await closeAppData();
        journal.writeAsStringSync("old pages");
      });
      expect(journal.existsSync(), isFalse);
      expect(walletsIn(databaseFile()), ["From the backup"]);
    });

    test('neither does a journal that a background job starts at the last moment', () async {
      Uint8List backup = await backupWith("From the backup");
      await openApp("Before");
      await IOOverrides.runZoned(
        () => overwriteDefaultDB(backup, closeDatabase: closeAppData),
        createFile: (path) {
          File file = Zone.root.run(() => File(path));
          return path.endsWith("db-incoming.sqlite") ? _JournalAtRename(file) : file;
        },
      );
      expect(File(databaseFile().path + "-journal").existsSync(), isFalse);
      expect(walletsIn(databaseFile()), ["From the backup"]);
    });

    test('the snapshot holds the current settings', () async {
      Uint8List backup = await backupWith("From the backup");
      await openApp("Before");
      await storeSettings(global.database, {"username": "Of the last backup"});
      await updateSettings("username", "Current", updateGlobalState: false);
      await replaceAppData(backup);
      expect(settingsIn((await getLocalBackups()).single.file)["username"], "Current");
    });

    test('a damaged database can be replaced', () async {
      Uint8List backup = await backupWith("From the backup");
      databaseFile().writeAsStringSync("not a database " * 100);
      global.database = await constructDb("db");
      await expectLater(addWallet(global.database, "x"), throwsA(anything));
      expect(await replaceAppData(backup), isTrue);
      expect(walletsIn(databaseFile()), ["From the backup"]);
    });

    test('a file that cannot be written leaves the app as it is', () async {
      Uint8List backup = await backupWith("From the backup");
      await openApp("Before");
      // A folder in the new file's place stands in for a full device.
      Directory(p.join(folder.path, "db-incoming.sqlite")).createSync();
      await expectLater(replaceAppData(backup), throwsA(isA<FileSystemException>()));
      expect(global.appDataClosed, isFalse);
      await addWallet(global.database, "Later");
      expect(appStateSettings["databaseJustImported"], isFalse);
      expect(takeRestartNotice(), isNull);
      await global.database.close();
      expect(walletsIn(databaseFile()), ["Before", "Later"]);
    });

    test('a failure after the database closed is told after the restart', () async {
      Uint8List backup = await backupWith("From the backup");
      await openApp("Before");
      matchScheduler = _LosesTheNewFile(
          global.database, File(p.join(folder.path, "db-incoming.sqlite")));
      expect(await replaceAppData(backup), isFalse);
      expect(walletsIn(databaseFile()), ["Before"]);
      Map<String, dynamic> stored =
          json.decode(global.sharedPreferences.getString("userSettings")!);
      expect(stored["databaseJustImported"], isFalse);
      expect(takeRestartNotice()!.error, isNotNull);
    });
  });

  // Starts the app on the database in its folder with these stored preferences.
  Future<void> startAgain(Map<String, Object> stored) async {
    SharedPreferences.setMockInitialValues({...stored, "clientID": "test-device"});
    global.sharedPreferences = await SharedPreferences.getInstance();
    global.database = await constructDb("db");
    await settings.initializeSettings();
    await global.database.close();
  }

  // Returns the stored preferences as they are now.
  Map<String, Object> storedPreferences() => {
        for (String key in global.sharedPreferences.getKeys())
          key: global.sharedPreferences.get(key)!,
      };

  void prepareStarts() {
    setUp(() {
      PackageInfo.setMockInitialValues(
          appName: "Cashcaval",
          packageName: "test",
          version: "7.1.0",
          buildNumber: "70100",
          buildSignature: "");
      settings.isDatabaseImportedOnThisSession = false;
      settings.isDatabaseCorrupted = false;
      secretStore = MemorySecretStore();
    });
    tearDown(() {
      settings.isDatabaseImportedOnThisSession = false;
      settings.isDatabaseCorrupted = false;
      secretStore = const PlatformSecretStore();
    });
  }

  group('an app that ends during a restore', () {
    prepareStarts();

    // Restores a backup and returns the stored settings from the moment before the new file takes its
    // place: what the next start finds when the app ends then, or right after.
    Future<Map<String, Object>> endedDuringRestore() async {
      Uint8List backup = await backupWith("From the backup",
          backupSettings: {"username": "From the backup", "backupSync": true});
      await openApp("Before");
      await storeSettings(global.database, {"username": "Of the last backup"});
      await updateSettings("username", "Current", updateGlobalState: false);
      Map<String, Object> stored = {};
      matchScheduler = _ClosesTheDatabase(global.database, () {
        stored = storedPreferences();
        databaseFile().copySync(p.join(folder.path, "before.sqlite"));
      });
      await replaceAppData(backup);
      return stored;
    }

    test('with the new file in place loads its settings and asks about the sync', () async {
      Map<String, Object> stored = await endedDuringRestore();
      expect(walletsIn(databaseFile()), ["From the backup"]);
      await startAgain(stored);
      expect(appStateSettings["username"], "From the backup");
      expect(appStateSettings["databaseJustImported"], isFalse);
      expect(global.sharedPreferences.getBool(settings.askBeforeSyncPreference), isTrue);
    });

    test('with the old file still in place keeps the current settings', () async {
      Map<String, Object> stored = await endedDuringRestore();
      File(p.join(folder.path, "before.sqlite")).copySync(databaseFile().path);
      expect(walletsIn(databaseFile()), ["Before"]);
      await startAgain(stored);
      expect(appStateSettings["username"], "Current");
      expect(appStateSettings["databaseJustImported"], isFalse);
    });
  });

  group('deleting all data', () {
    test('deletes the database and the settings, and later writes bring nothing back', () async {
      await openApp("Before");
      await updateSettings("username", "Ana", updateGlobalState: false);
      failedNotifications().writeAsStringSync("{}");
      await deleteAppData();
      await updateSettings("username", "Ana", updateGlobalState: false);
      expect(global.sharedPreferences.getKeys(), isEmpty);
      expect(failedNotifications().existsSync(), isFalse);
      await expectLater(addWallet(global.database, "Late"), throwsA(anything));
      expect(databaseFile().existsSync(), isFalse);
    });

    test('takes the files along that wait for their upload, and an upload that runs', () async {
      await openApp("Before");
      FakeFileStorage storage = FakeFileStorage();
      TestFiles files = await connectTestFiles();
      openFileStorage = (_, {password, byUser = false}) async => storage;
      for (String name in ["a.txt", "b.txt"]) {
        await addFile(global.database, bytes: utf8.encode(name), path: name);
      }
      Completer<void> hold = storage.waitBeforeWrite = Completer();
      Future<void> running = fileUploads.run();
      await waitUntil(() => fileUploads.current != null);
      Future<void> deleting = deleteAppData();
      hold.complete();
      await deleting;
      await running;
      expect(files.local.waitingFiles, isEmpty);
      expect(files.local.copies, isEmpty);
      expect(storage.files, isEmpty);
      expect(global.sharedPreferences.getKeys(), isEmpty);
    });

    test('a restored backup keeps the files that wait, for when their row comes back', () async {
      await openApp("Before");
      TestFiles files = await connectTestFiles();
      String filePk = await addFile(global.database, bytes: utf8.encode("a"), path: "a.txt");
      await replaceAppData(await template.readAsBytes());
      expect(files.local.waitingFiles.keys, [filePk]);
    });

    test('a database that does not open is deleted with its file', () async {
      databaseFile().writeAsStringSync("not a database " * 100);
      global.database = await constructDb("db");
      await expectLater(addWallet(global.database, "x"), throwsA(anything));
      await deleteAppData();
      expect(databaseFile().existsSync(), isFalse);
      expect(global.sharedPreferences.getKeys(), isEmpty);
    });

    test('a deletion that fails is not finished later', () async {
      await openApp("Before");
      messenger.setMockMethodCallHandler(paths, (call) async => throw PlatformException(code: "no folder"));
      await expectLater(deleteAppData(), throwsA(anything));
      expect(global.sharedPreferences.containsKey(deletingAppDataPreference), isFalse);
      expect(walletsIn(databaseFile()), ["Before"]);
    });

    group('an app that ends before the settings are gone', () {
      prepareStarts();

      test('deletes the rest on the next start', () async {
        await openApp("Before");
        databaseFile().copySync(p.join(folder.path, "before.sqlite"));
        await updateSettings("hasSignedIn", true, updateGlobalState: false);
        Map<String, Object> stored = {};
        matchScheduler =
            _ClosesTheDatabase(global.database, () => stored = storedPreferences());
        await deleteAppData();
        expect(stored["userSettings"], contains('"hasSignedIn":true'));

        // The app ended after the database was deleted, and before.
        for (bool deleted in [true, false]) {
          if (!deleted) File(p.join(folder.path, "before.sqlite")).copySync(databaseFile().path);
          failedNotifications().writeAsStringSync("{}");
          await startAgain(stored);
          expect(failedNotifications().existsSync(), isFalse);
          expect(walletsIn(databaseFile()), isEmpty);
          expect(appStateSettings["hasSignedIn"], isFalse);
          expect(appStateSettings["hasOnboarded"], isFalse);
          expect(global.sharedPreferences.containsKey(deletingAppDataPreference), isFalse);
        }
      });

      test('starts with a database that does not open', () async {
        databaseFile().writeAsStringSync("not a database " * 100);
        global.database = await constructDb("db");
        await global.sharedPreferences.setBool(deletingAppDataPreference, true);
        await finishDeletingAppData();
        expect(global.sharedPreferences.containsKey(deletingAppDataPreference), isFalse);
        expect(databaseFile().existsSync(), isTrue);
      });
    });
  });

  group('the restart on Android', () {
    List<String> calls = [];

    setUp(() {
      calls = [];
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      messenger.setMockMethodCallHandler(appRestartChannel, (call) async {
        calls.add(call.method);
        return null;
      });
    });
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(appRestartChannel, null);
    });

    testWidgets('waits until the app is in front, and fails when the app still runs',
        (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      bool? restarted;
      restartApp().then((value) => restarted = value);
      await tester.pump(const Duration(minutes: 1));
      expect(calls, isEmpty);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(calls, ["restart"]);
      expect(restarted, isNull);
      await tester.pump(appRestartTimeout);
      expect(restarted, isFalse);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('has the theme of the app from the first frame on', (tester) async {
      List<Object?> sent = [];
      messenger.setMockMethodCallHandler(appRestartChannel, (call) async {
        expect(call.method, "setNightMode");
        sent.add(call.arguments);
        return null;
      });
      for (String theme in ["dark", "black", "light", "system"]) {
        appStateSettings["theme"] = theme;
        await setStartScreenTheme();
      }
      expect(sent, [true, true, false, null]);
      // An Android without the channel, or one that refuses, leaves the app running.
      messenger.setMockMethodCallHandler(
          appRestartChannel, (call) async => throw PlatformException(code: "night"));
      await setStartScreenTheme();
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('fails at once when Android refuses it', (tester) async {
      messenger.setMockMethodCallHandler(
          appRestartChannel, (call) async => throw PlatformException(code: "restart"));
      expect(await restartApp(), isFalse);
      debugDefaultTargetPlatformOverride = null;
    });
  });

  group('on screen', () {
    Future<void> pumpApp(WidgetTester tester, {double textScale = 1}) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() => EasyLocalization.ensureInitialized());
      await tester.pumpWidget(EasyLocalization(
        supportedLocales: const [Locale("en")],
        startLocale: const Locale("en"),
        fallbackLocale: const Locale("en"),
        saveLocale: false,
        path: "unused",
        assetLoader: const EnglishTranslations(),
        child: Builder(
          builder: (context) => MaterialApp(
            navigatorKey: navigatorKey,
            theme: getLightTheme(),
            localizationsDelegates: context.localizationDelegates,
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(textScale)),
              child: Stack(children: [child!, GlobalSnackbar(key: snackbarKey)]),
            ),
            home: const Scaffold(body: Text("Home")),
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 500));
    }

    tearDown(() => appRestarter = restartApp);

    testWidgets('a restart covers the app and asks nothing', (tester) async {
      await pumpApp(tester);
      appRestarter = () async => true;
      restartAppAfterDataChange(description: "Why");
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text("Please Restart the Application"), findsNothing);
      await tester.pumpWidget(Container());
    });

    testWidgets('a failed restart asks the user to restart', (tester) async {
      await pumpApp(tester);
      appRestarter = () async => false;
      restartAppAfterDataChange(description: "Why");
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text("Please Restart the Application"), findsOneWidget);
      expect(find.text("Why"), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text("Please Restart the Application"), findsOneWidget);
      expect(lockAppWaitForRestart, isTrue);
      await tester.pumpWidget(Container());
    });

    for (double textScale in [1.0, 1.5]) {
      testWidgets('the start after a restore leads to the earlier data, at text scale $textScale',
          (tester) async {
        await tester.runAsync(loadAppFonts);
        await pumpApp(tester, textScale: textScale);
        await saveRestartNotice(const RestartNotice(keptEarlierData: true));
        showRestartNotice(navigatorKey.currentContext!);
        for (int i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.text("Backup Restored"), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(find.textContaining("kept in Data Recovery"));
        for (int i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.byType(LocalBackupsPopup), findsOneWidget);
        await dismissSnackbars(tester);
        await tester.pumpWidget(Container());
      });
    }

    testWidgets('the start after a failed restore shows the error', (tester) async {
      await pumpApp(tester);
      await saveRestartNotice(const RestartNotice(error: "No space left"));
      bool goesOn = false;
      showRestartNotice(navigatorKey.currentContext!).then((_) => goesOn = true);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text("Backup Not Restored"), findsOneWidget);
      expect(find.text("No space left", findRichText: true), findsOneWidget);
      expect(goesOn, isFalse, reason: "The other dialogs of the start come after it.");
      await tester.tap(find.text("OK"));
      await tester.pump(const Duration(milliseconds: 500));
      expect(goesOn, isTrue);
      await tester.pumpWidget(Container());
    });

    group('the question about syncing a restored backup', () {
      const String question = "Sync this backup?";

      setUp(() async {
        await global.sharedPreferences.setBool(settings.askBeforeSyncPreference, true);
        appStateSettings["backupSync"] = appStateSettings["hasSignedIn"] = true;
      });

      Future<void> pumpFor(WidgetTester tester, Duration time) async {
        for (int i = 0; i < time.inMilliseconds; i += 100) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      testWidgets('waits at the start until the other dialogs are closed', (tester) async {
        await pumpApp(tester);
        openPopup(navigatorKey.currentContext!, title: "What's new");
        await tester.pump(const Duration(milliseconds: 500));
        bool? sync;
        confirmSyncAfterRestore(tester.element(find.text("Home")), atStart: true)
            .then((value) => sync = value);
        await pumpFor(tester, const Duration(seconds: 5));
        expect(find.text(question), findsNothing);
        navigatorKey.currentState!.pop();
        await pumpFor(tester, const Duration(seconds: 2));
        expect(find.text(question), findsOneWidget);
        expect(sync, isNull);
        await tester.tap(find.text("Sync Now"));
        await pumpFor(tester, const Duration(seconds: 1));
        expect(sync, isTrue);
        expect(await confirmSyncAfterRestore(tester.element(find.text("Home"))), isTrue);
        expect(find.text(question), findsNothing);
        await tester.pumpWidget(Container());
      });

      testWidgets('comes again when it was closed without an answer', (tester) async {
        await pumpApp(tester);
        for (int i = 0; i < 2; i++) {
          bool? sync;
          confirmSyncAfterRestore(tester.element(find.text("Home")))
              .then((value) => sync = value);
          await pumpFor(tester, const Duration(seconds: 1));
          expect(find.text(question), findsOneWidget);
          navigatorKey.currentState!.pop();
          await pumpFor(tester, const Duration(seconds: 1));
          expect(sync, isFalse);
        }
        await tester.pumpWidget(Container());
      });

      testWidgets('holds back the sync after a change', (tester) async {
        appStateSettings["syncEveryChange"] = true;
        bool startsSync() {
          bool started = false;
          runZoned(syncAfterChange, zoneSpecification: ZoneSpecification(
            createTimer: (self, parent, zone, duration, callback) {
              started = true;
              return parent.createTimer(zone, Duration.zero, () {});
            },
          ));
          return started;
        }

        expect(startsSync(), isFalse);
        await global.sharedPreferences.remove(settings.askBeforeSyncPreference);
        expect(startsSync(), isTrue);
        await tester.pump(const Duration(milliseconds: 1));
      });
    });

    testWidgets('a start without a restore shows nothing', (tester) async {
      await pumpApp(tester);
      showRestartNotice(navigatorKey.currentContext!);
      await tester.pump(const Duration(milliseconds: 500));
      expect(snackbarKey.currentState!.currentMessage, isNull);
      await tester.pumpWidget(Container());
    });
  });
}

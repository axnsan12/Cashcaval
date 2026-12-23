// The tests open database files, which takes long on a busy machine.
@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';
import 'dart:io';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/appRestart.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/exchangeRateUpdates.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/localBackups.dart';
import 'package:budget/struct/settings.dart' as settings;
import 'package:budget/struct/settings.dart' show appStateSettings, updateSettings;
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/localBackupsSettings.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/restartNotice.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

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
  });

  File databaseFile() => File(p.join(folder.path, "db.sqlite"));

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

  // Returns a backup file with one account.
  Future<Uint8List> backupWith(String walletName) async {
    template.copySync(p.join(folder.path, "backup.sqlite"));
    FinanceDatabase backup = await constructDb("backup");
    await addWallet(backup, walletName);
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
      expect(appStateSettings["databaseJustImported"], isFalse);
      expect(takeRestartNotice()!.error, isNotNull);
    });
  });

  group('deleting all data', () {
    test('empties the database and the settings, and later writes bring nothing back', () async {
      await openApp("Before");
      await updateSettings("username", "Ana", updateGlobalState: false);
      await deleteAppData();
      await updateSettings("username", "Ana", updateGlobalState: false);
      expect(global.sharedPreferences.getKeys(), isEmpty);
      await expectLater(addWallet(global.database, "Late"), throwsA(anything));
      expect(walletsIn(databaseFile()), isEmpty);
    });

    test('a database that does not open is deleted with its file', () async {
      databaseFile().writeAsStringSync("not a database " * 100);
      global.database = await constructDb("db");
      await expectLater(addWallet(global.database, "x"), throwsA(anything));
      await deleteAppData(deleteFile: true);
      expect(databaseFile().existsSync(), isFalse);
      expect(global.sharedPreferences.getKeys(), isEmpty);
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
      showRestartNotice(navigatorKey.currentContext!);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text("Backup Not Restored"), findsOneWidget);
      expect(find.text("No space left", findRichText: true), findsOneWidget);
      await tester.pumpWidget(Container());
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

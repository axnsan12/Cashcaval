import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/storage/firstSyncPopup.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/sync/deviceSync.dart' show SyncStep;
import 'package:budget/struct/sync/folderSyncStorage.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openPopup.dart' show loadingPopupInFront;
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/fake_file_storage.dart';
import 'fakes/memory_secret_store.dart';
import 'helpers/external_pages_harness.dart' show phoneScreen, pumpExternalApp;
import 'helpers/settle_io.dart';
import 'helpers/sync_harness.dart';
import 'helpers/throwaway_database.dart';
import 'helpers/widget_harness.dart';

// The popup of the first sync (docs/features/storage.md §5.4, ST-19). Data is invented.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await loadTestSettings({"autoBackups": false});
  });

  final Finder title = find.text("First Sync");
  final Finder leave = find.text("Continue in Background");

  // Lets a frame of the progress bar pass, which never settles.
  Future<void> frames(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  // The number of taps that reached the page below.
  late int taps;
  Future<void> open(WidgetTester tester, {double textScale = 1}) async {
    phoneScreen(tester, width: 360);
    taps = 0;
    await pumpExternalApp(
      tester,
      Scaffold(body: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => taps++, child: const SizedBox.expand())),
      textScale: textScale,
    );
  }

  for (double textScale in [1.0, 1.5]) {
    testWidgets('it covers the app and names the step at text scale $textScale', (tester) async {
      await open(tester, textScale: textScale);
      FirstSyncPopup popup = FirstSyncPopup();
      for ((SyncStep, String) step in [
        (SyncStep.downloading, "Downloading"),
        (SyncStep.saving, "Saving on this device"),
        (SyncStep.uploading, "Uploading"),
      ]) {
        popup.onStep(step.$1);
        await frames(tester);
        expect(title, findsOneWidget);
        expect(find.text(step.$2), findsOneWidget);
        expect(tester.getRect(find.text(step.$2)).right, lessThanOrEqualTo(360 - 45));
        expect(FirstSyncPopup.coversApp.value, isTrue);
        expect(loadingPopupInFront(navigatorKey.currentState!), isTrue);
        await tester.tapAt(const Offset(180, 30));
        await tester.binding.handlePopRoute();
        await frames(tester);
        expect(title, findsOneWidget, reason: "neither a tap next to it nor the back button closes it");
      }
      expect(taps, 0);
      popup.close();
      await tester.pumpAndSettle();
      expect(title, findsNothing);
      expect(FirstSyncPopup.coversApp.value, isFalse);
      await tester.tapAt(const Offset(180, 30));
      expect(taps, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a user who does not wait for the server is held only while the data is written', (tester) async {
    await open(tester);
    FirstSyncPopup popup = FirstSyncPopup();
    popup.onStep(SyncStep.downloading);
    await frames(tester);
    await tester.tap(leave);
    await tester.pumpAndSettle();
    expect(title, findsNothing);
    popup.onStep(SyncStep.downloading);
    await tester.pumpAndSettle();
    expect(title, findsNothing);

    popup.onStep(SyncStep.saving);
    await frames(tester);
    expect(find.text("Saving on this device"), findsOneWidget);
    await tester.tap(leave, warnIfMissed: false);
    await frames(tester);
    expect(title, findsOneWidget);

    popup.onStep(SyncStep.uploading);
    await tester.pumpAndSettle();
    expect(title, findsNothing);
  });

  testWidgets('a sync that the app started covers it only while the data is written', (tester) async {
    await open(tester);
    FirstSyncPopup popup = FirstSyncPopup(inBackground: true);
    popup.onStep(SyncStep.downloading);
    await tester.pumpAndSettle();
    expect(title, findsNothing);
    popup.onStep(SyncStep.saving);
    await frames(tester);
    expect(title, findsOneWidget);
    popup.onStep(SyncStep.uploading);
    await tester.pumpAndSettle();
    expect(title, findsNothing);
  });

  testWidgets('it stays away when there is nothing to get, and closes when the sync ends before it is drawn', (tester) async {
    await open(tester);
    FirstSyncPopup(inBackground: false).onStep(SyncStep.uploading);
    await tester.pumpAndSettle();
    expect(title, findsNothing);
    FirstSyncPopup()
      ..onStep(SyncStep.downloading)
      ..close();
    await tester.pumpAndSettle();
    expect(title, findsNothing);
  });

  testWidgets('it closes below a page that opened over it, and leaves that page', (tester) async {
    await open(tester);
    FirstSyncPopup popup = FirstSyncPopup()..onStep(SyncStep.saving);
    await frames(tester);
    navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const Scaffold(body: Text("Another page"))));
    await frames(tester);
    popup.close();
    await tester.pumpAndSettle();
    expect(find.text("Another page"), findsOneWidget);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(title, findsNothing);
  });

  group('a sync', () {
    late Directory folder;
    late FakeFileStorage storage;
    late Future<FileStorage> Function(StorageConnection connection, {String? password, bool byUser}) openStorage;
    // Whether the popup covered the app, each time that this changed.
    late List<bool> covered;
    void note() => covered.add(FirstSyncPopup.coversApp.value);

    setUp(() async {
      folder = Directory.systemTemp.createTempSync("first-sync");
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel("plugins.flutter.io/path_provider"),
        (call) async => folder.path,
      );
      secretStore = MemorySecretStore();
      storage = FakeFileStorage();
      openStorage = openFileStorage;
      openFileStorage = (_, {password, byUser = false}) async => storage..closed = false;
      entireAppLoaded = true;
      storageRefused = false;
      covered = [];
      FirstSyncPopup.coversApp.addListener(note);
      await global.sharedPreferences.setString("userSettings", json.encode(appStateSettings));
      await saveWebDavConnection(
        const StorageConnection.webDav(address: "https://nas.example.org/dav", user: "mira", folder: "Cashcaval"),
        "x",
      );
      // The laptop of the same user.
      Device laptop = Device("laptop", folder);
      await laptop.addTransaction("tea", DateTime(2026, 5));
      await laptop.sync(null, storage: FolderSyncStorage(storage));
      await laptop.db.close();
      global.database = FinanceDatabase(throwawayDatabase(File("${folder.path}/db.sqlite")), isMainDatabase: true);
      await global.database.into(global.database.wallets).insert(
          WalletsCompanion.insert(walletPk: const Value("0"), name: "Card", order: 0));
    });

    tearDown(() async {
      FirstSyncPopup.coversApp.removeListener(note);
      openFileStorage = openStorage;
      await global.sharedPreferences.remove(storageConnectionPreference);
      loadStorageConnection();
      await global.database.close();
      folder.deleteSync(recursive: true);
    });

    // Starts a sync. It works with files, outside the clock of the test.
    Future<bool? Function()> start(WidgetTester tester, {bool quiet = false}) async {
      bool? result;
      await tester.runAsync(() async {
        unawaited(syncData(navigatorKey.currentContext!, quiet: quiet).then((value) => result = value));
      });
      return () => result;
    }

    testWidgets('that the user starts covers the app until the data of the other device is there, once', (tester) async {
      await open(tester);
      Completer<void> server = storage.waitBeforeRead = Completer();
      bool? Function() result = await start(tester);
      await settleIo(tester, until: () async => find.text("Downloading").evaluate().isNotEmpty);
      expect(leave, findsOneWidget);
      server.complete();
      await settleIo(tester, until: () async => result() != null);
      await tester.pump(const Duration(seconds: 1));
      expect(result(), isTrue);
      expect(title, findsNothing);
      expect(covered, [true, false]);
      expect((await tester.runAsync(() => global.database.select(global.database.transactions).get()))!.single.transactionPk, "tea");

      await tester.runAsync(() => global.database.into(global.database.wallets).insert(
          WalletsCompanion.insert(walletPk: const Value("1"), name: "Cash", order: 1)));
      result = await start(tester);
      await settleIo(tester, until: () async => result() != null);
      expect(covered, [true, false], reason: "only the first sync covers the app");
      await tester.pump(const Duration(seconds: 1));

      // As with another storage that has the files of the laptop.
      await tester.runAsync(forgetSyncedDevices);
      result = await start(tester, quiet: true);
      await settleIo(tester, until: () async => result() != null);
      expect(covered, [true, false, true, false]);
      await tester.pump(const Duration(seconds: 1));
    });

    // Expects the popup with the reason alone, and closes it.
    Future<void> expectFailed(WidgetTester tester, String button) async {
      await settleIo(tester, until: () async => find.text("Syncing Failed").evaluate().isNotEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(title, findsNothing);
      expect(FirstSyncPopup.coversApp.value, isFalse);
      await tester.tap(find.text(button));
      await settle(tester);
      expect(find.text("Syncing Failed"), findsNothing);
    }

    for ((StorageProblem, String) problem in [(StorageProblem.unreachable, "OK"), (StorageProblem.refused, "Later")]) {
      testWidgets('that the server ends (${problem.$1.name}) gives way to the reason, and the next one covers the app again',
          (tester) async {
        await open(tester);
        Completer<void> server = storage.waitBeforeRead = Completer();
        await start(tester);
        await settleIo(tester, until: () async => title.evaluate().isNotEmpty);
        storage.failure = StorageException(problem.$1);
        server.completeError(StorageException(problem.$1));
        await expectFailed(tester, problem.$2);
        expect(loadSyncState().failure?.endedSync, problem.$1 == StorageProblem.refused ? isTrue : isNull);

        storage.failure = null;
        storage.waitBeforeRead = null;
        storageRefused = false;
        bool? Function() result = await start(tester);
        await settleIo(tester, until: () async => result() != null);
        expect(result(), isTrue);
        expect(loadSyncState().failure, isNull);
        expect(covered, [true, false, true, false]);
        await tester.pump(const Duration(seconds: 1));
        expect(title, findsNothing);
      });
    }

    testWidgets('that fails after it wrote the data gives way to the reason', (tester) async {
      await open(tester);
      // The repairs run after the merge. The first one reads the receipts.
      await tester.runAsync(() => global.database.customStatement("ALTER TABLE composite_transactions RENAME TO gone"));
      await start(tester);
      await expectFailed(tester, "OK");
      expect(covered, [true, false]);
    });

    testWidgets('that can not merge the data says so once, and shows it again when it comes back', (tester) async {
      final Finder incomplete = find.text("Sync Incomplete");
      Future<void> refuse(bool refused) async => tester.runAsync(() => global.database.customStatement(refused
          ? "CREATE TRIGGER refuse BEFORE INSERT ON transactions BEGIN SELECT RAISE(ABORT, 'refused'); END"
          : "DROP TRIGGER refuse"));
      Future<void> sync({bool quiet = false}) async {
        bool? Function() result = await start(tester, quiet: quiet);
        await settleIo(tester, until: () async => result() != null);
        await tester.pump(const Duration(seconds: 1));
        expect(result(), isTrue);
        expect(title, findsNothing);
      }

      await open(tester);
      await refuse(true);
      await sync();
      expect(incomplete, findsOneWidget);
      expect(find.textContaining("This device's changes were sent."), findsOneWidget);
      expect(find.textContaining("refused", findRichText: true), findsOneWidget);
      expect(storage.writes.where((path) => path.startsWith("Sync/")), hasLength(2), reason: "one of each device");
      expect(syncStateNotifier.value!.failure!.step, "merge");
      // Another sync can run while the popup is open.
      await sync(quiet: true);
      expect(incomplete, findsOneWidget);
      await tester.tap(find.text("OK"));
      await settle(tester);
      expect(incomplete, findsNothing);
      await sync();
      expect(incomplete, findsNothing);

      await refuse(false);
      await sync();
      expect(syncStateNotifier.value!.failure, isNull);
      expect((await tester.runAsync(() => global.database.select(global.database.transactions).get()))!.single.transactionPk, "tea");

      await tester.runAsync(() => global.database.customStatement("DELETE FROM transactions"));
      await tester.runAsync(forgetSyncedDevices);
      await refuse(true);
      await sync(quiet: true);
      expect(incomplete, findsOneWidget);
      await tester.tap(find.text("OK"));
      await settle(tester);
    });

    testWidgets('that the app starts leaves what the user is typing', (tester) async {
      await open(tester);
      TextEditingController note = TextEditingController();
      addTearDown(note.dispose);
      navigatorKey.currentState!.push(MaterialPageRoute(
          builder: (_) => Scaffold(body: Center(child: TextField(controller: note, autofocus: true)))));
      await settle(tester);
      await tester.enterText(find.byType(TextField), "Lunch with");
      bool? Function() result = await start(tester, quiet: true);
      await settleIo(tester, until: () async => result() != null);
      await tester.pump(const Duration(seconds: 1));
      expect(covered, [true, false]);
      expect(title, findsNothing);
      expect(find.text("Lunch with"), findsOneWidget);
      expect(note.text, "Lunch with");
    });
  });
}

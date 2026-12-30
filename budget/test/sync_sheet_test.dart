import 'dart:convert';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart' show schemaVersionGlobal;
import 'package:budget/functions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/sync/syncDeviceName.dart';
import 'package:budget/struct/sync/syncFile.dart';
import 'package:budget/struct/sync/syncState.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/syncSheet.dart';
import 'package:device_info_plus/device_info_plus.dart' show BrowserName;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// The sync sheet (docs/features/storage.md, ST-07 and ST-08) on a 360 dp wide phone. The devices are invented.
void main() {
  late DateTime now;
  late List<String> removed;
  late int syncs;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    now = DateTime.now();
    await loadTestSettings({
      "hasSignedIn": true,
      "backupSync": true,
      "lastSynced": DateTime(now.year, now.month, now.day, 0, 1).toString(),
    });
    removed = [];
    syncs = 0;
  });

  SyncedDevice device(
    String name,
    DateTime writtenAt, {
    SyncDeviceKind kind = SyncDeviceKind.phone,
    int size = 734003,
    int newer = 0,
  }) =>
      SyncedDevice(
        name: name,
        kind: kind,
        writtenAt: writtenAt,
        file: "x.1.0123456789abcdef.sqlite.gz",
        size: size,
        schemaVersion: schemaVersionGlobal + newer,
      );

  Future<void> storeDevices(Map<String, SyncedDevice> devices) => global.sharedPreferences.setString(
      syncStatePreference, json.encode(SyncState(device: "me", devices: devices).toJson()));

  DateTime yesterday() => DateTime(now.year, now.month, now.day - 1, 21, 40);

  Map<String, SyncedDevice> threeDevices({int newer = 0}) => {
        "old": device("Galaxy A5", DateTime(2025, 3, 2, 12), size: 629146),
        "web": device("Chrome on Windows", yesterday(), kind: SyncDeviceKind.web),
        "me": device("Pixel 10a", DateTime(now.year, now.month, now.day, 0, 2)),
        if (newer > 0) "new": device("Pixel 11 Pro", yesterday(), newer: newer),
      };

  Future<void> open(WidgetTester tester, {double textScale = 1}) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      EasyLocalization(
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
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
              child: Stack(children: [child!, GlobalSnackbar(key: snackbarKey)]),
            ),
            home: const Scaffold(),
          ),
        ),
      ),
    );
    await settle(tester);
    loadSyncState();
    openBottomSheet(
      navigatorKey.currentContext!,
      fullSnap: true,
      SyncSheet(
        syncNow: (_) async => syncs++,
        removeDevice: (_, device, {bool evenUnreadable = false}) async {
          removed.add(evenUnreadable ? "$device, also unreadable" : device);
          await saveSyncState(loadSyncState()..devices.remove(device));
          return true;
        },
      ),
    );
    await settle(tester, rounds: 10);
  }

  Future<void> close(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
    await tester.pumpWidget(Container());
    await tester.pump(const Duration(seconds: 1));
  }

  Finder menuOf(String name) => find.descendant(
        of: find.ancestor(of: find.text(name), matching: find.byType(SyncDeviceRow)),
        matching: find.byIcon(Icons.more_vert_rounded),
      );

  testWidgets("lists this device first, then the others by the time of their files", (tester) async {
    await storeDevices(threeDevices());
    await open(tester);
    String clock(DateTime time) => getWordedTime("en", time);
    expect(find.text("Google Drive · last sync ${clock(DateTime(2026, 1, 1, 0, 1))}"), findsOneWidget);
    expect(find.text("This device · ${clock(DateTime(2026, 1, 1, 0, 2))}"), findsOneWidget);
    expect(find.text("Yesterday, ${clock(DateTime(2026, 1, 1, 21, 40))} · 0.7 MB"), findsOneWidget);
    expect(find.textContaining("2025 · 0.6 MB"), findsOneWidget);
    List<double> tops = [
      for (String name in ["Pixel 10a", "Chrome on Windows", "Galaxy A5"]) tester.getTopLeft(find.text(name)).dy,
    ];
    expect(tops, List.of(tops)..sort());
    expect(menuOf("Pixel 10a"), findsNothing);
    expect(menuOf("Galaxy A5"), findsOneWidget);
    await close(tester);
  });

  testWidgets("asks before it removes a device", (tester) async {
    await storeDevices(threeDevices());
    await open(tester);
    await tester.tap(menuOf("Chrome on Windows"));
    await settle(tester);
    await tester.tap(find.text("Remove Device").last);
    await settle(tester);
    String time = getWordedTime("en", yesterday());
    expect(find.text("Its changes up to yesterday, $time stay. It appears again when it syncs."), findsOneWidget);
    await tester.tap(find.text("Cancel"));
    await settle(tester);
    expect(removed, isEmpty);

    await tester.tap(menuOf("Chrome on Windows"));
    await settle(tester);
    await tester.tap(find.text("Remove Device").last);
    await settle(tester);
    await tester.tap(find.text("Remove"));
    await settle(tester, rounds: 10);
    expect(removed, ["web"]);
    expect(find.byType(SyncDeviceRow), findsNWidgets(2));
    expect(find.text("Device Removed"), findsOneWidget);
    await close(tester);
  });

  testWidgets("names a device on a newer version, and doesn't remove it", (tester) async {
    await storeDevices(threeDevices(newer: 1));
    await open(tester);
    expect(find.text("Newer version · update Cashcaval to get its changes"), findsOneWidget);
    await tester.tap(menuOf("Pixel 11 Pro"));
    await settle(tester);
    await tester.tap(find.text("Remove Device").last);
    await settle(tester);
    expect(find.text("Update Cashcaval First"), findsOneWidget);
    expect(find.text("Remove"), findsNothing);
    await tester.tap(find.text("OK"));
    await settle(tester);
    expect(removed, isEmpty);
    await close(tester);
  });

  testWidgets("shows the devices only while sync is on", (tester) async {
    appStateSettings["backupSync"] = false;
    await storeDevices(threeDevices());
    await open(tester);
    expect(find.text("Sync Now").hitTestable(), findsNothing);
    await tester.tap(find.text("Sync Data"));
    await settle(tester, rounds: 10);
    expect(find.text("Pixel 10a").hitTestable(), findsOneWidget);
    await close(tester);
  });

  testWidgets("syncs with its button", (tester) async {
    await storeDevices({});
    await open(tester);
    expect(find.text("Devices"), findsNothing);
    await tester.tap(find.text("Sync Now"));
    await settle(tester);
    expect(syncs, 1);
    await close(tester);
  });

  for (double textScale in [1, 1.5]) {
    testWidgets("fits at text scale $textScale, with long names", (tester) async {
      await storeDevices({
        ...threeDevices(newer: 1),
        "long": device("Samsung Internet on a tablet with a very long name", yesterday()),
      });
      await open(tester, textScale: textScale);
      for (Element text in find.descendant(of: find.byType(SyncDeviceRow), matching: find.byType(RichText)).evaluate()) {
        expect((text.renderObject! as RenderParagraph).didExceedMaxLines, isFalse, reason: "${text.widget}");
      }
      for (Element row in find.byType(SyncDeviceRow).evaluate()) {
        Rect box = tester.getRect(find.byWidget(row.widget));
        expect(box.left >= 0 && box.right <= 360, isTrue);
        Finder menu = find.descendant(of: find.byWidget(row.widget), matching: find.byIcon(Icons.more_vert_rounded));
        if (menu.evaluate().isEmpty) continue;
        Rect text = tester.getRect(find.descendant(of: find.byWidget(row.widget), matching: find.byType(Text)).first);
        expect(text.right, lessThanOrEqualTo(tester.getRect(menu).left));
        expect(tester.getCenter(menu).dy, closeTo(box.center.dy, 1));
      }
      expect(find.byType(SettingsContainerSwitch), findsNWidgets(2));
      await tester.ensureVisible(find.byType(Button));
      await tester.pump();
      expect(tester.getRect(find.byType(Button)).bottom, lessThanOrEqualTo(800));
      await close(tester);
    });
  }

  testWidgets("a browser is named with its system", (tester) async {
    await storeDevices({});
    await open(tester);
    expect(
        webDeviceName(BrowserName.chrome,
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0 Safari/537.36"),
        "Chrome on Windows");
    expect(webDeviceName(BrowserName.firefox, "Mozilla/5.0 (Android 16; Mobile; rv:146.0) Gecko/146.0 Firefox/146.0"),
        "Firefox on Android");
    expect(webDeviceName(BrowserName.unknown, "Mozilla/5.0 (X11; Linux x86_64)"), "Linux");
    await close(tester);
  });

  for (double textScale in [1, 1.5]) {
    testWidgets("shows what went wrong in the last sync at text scale $textScale", (tester) async {
      await global.sharedPreferences.setString(
        syncStatePreference,
        json.encode(SyncState(
          device: "me",
          devices: {"me": device("Pixel 10a", now)},
          failure: SyncFailure.of("links", StateError("no such link\nwith the values of a row")),
        ).toJson()),
      );
      await open(tester, textScale: textScale);
      expect(find.text("Sync Incomplete"), findsOneWidget);
      expect(find.text("Bad state: no such link"), findsOneWidget);
      await tester.tap(find.text("Sync Incomplete"));
      await settle(tester);
      expect(find.text("This device's changes were sent. The next sync tries the rest again."), findsOneWidget);
      expect(find.textContaining("links\nBad state: no such link", findRichText: true), findsOneWidget);
      await tester.tap(find.text("OK"));
      await settle(tester);
      // An error that ended the sync says nothing of changes that were sent.
      await saveSyncState(loadSyncState()..failure = const SyncFailure.ofSync("Storage full"));
      await settle(tester);
      await tester.tap(find.text("Syncing Failed"));
      await settle(tester);
      expect(find.text("Storage full"), findsOneWidget);
      expect(find.textContaining("Storage full", findRichText: true), findsNWidgets(2));
      expect(find.textContaining("changes were sent"), findsNothing);
      await tester.tap(find.text("OK"));
      await settle(tester);
      await saveSyncState(loadSyncState()..failure = null);
      await settle(tester);
      expect(find.text("Sync Incomplete"), findsNothing);
      expect(find.text("Syncing Failed"), findsNothing);
      await close(tester);
    });
  }

  testWidgets("names a device whose latest file can't be read, and warns before it goes", (tester) async {
    await storeDevices({
      "me": device("Pixel 10a", now),
      "bad": SyncedDevice.fromJson(device("Galaxy A5", yesterday()).toJson()..["unreadable"] = true),
    });
    await open(tester);
    expect(find.text("Latest file can't be read"), findsOneWidget);
    await tester.tap(menuOf("Galaxy A5"));
    await settle(tester);
    await tester.tap(find.text("Remove Device").last);
    await settle(tester);
    expect(find.textContaining("Changes that only this file holds will be lost"), findsOneWidget);
    await tester.tap(find.text("Remove"));
    await settle(tester, rounds: 10);
    expect(removed, ["bad, also unreadable"]);
    await close(tester);
  });

  test("a sync that still runs during a restore doesn't bring its old state back", () async {
    await saveSyncState(SyncState(device: "me", merged: {"web": ["b"]}));
    SyncState running = loadSyncState();
    global.appDataClosed = true;
    addTearDown(() => global.appDataClosed = false);
    await resetSyncStateForNewData();
    await saveSyncState(running);
    expect(loadSyncState().device, isNot("me"));
    expect(loadSyncState().merged, isEmpty);
  });

  test("a restore gives the installation a new key, and keeps the old one to merge", () async {
    await saveSyncState(SyncState(device: "me", number: 4, written: ["a"], merged: {"web": ["b"]}, devices: threeDevices()));
    await resetSyncStateForNewData();
    SyncState state = loadSyncState();
    expect(state.device, isNot("me"));
    expect((state.number, state.written, state.merged, state.formerDevices).toString(), (0, [], {}, {"me"}).toString());
    expect(state.devices.keys, unorderedEquals(["old", "web"]));
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/scanAppIcon.dart';
import 'package:budget/pages/external/scanDiagnosticsPage.dart';
import 'package:budget/pages/external/scanPreviewPage.dart';
import 'package:budget/pages/external/scanSourcePage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/dateWords.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanBridge.dart';
import 'package:budget/struct/external/scan/scanDiagnostics.dart';
import 'package:budget/struct/external/scan/scanRun.dart';
import 'package:budget/struct/external/scan/scanSource.dart';
import 'package:budget/struct/recognizedLanguages.dart';
import 'package:budget/struct/settings.dart' show appStateSettings;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/guidePictures/restrictedSettingsPicture.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/fake_scan_bridge.dart';
import 'helpers/scan_fixtures.dart';
import 'helpers/scan_preview.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// The scan screens of EA9b: the disclosure and setup (EA-18), the scan and its preview (EA-19), the
// template offer and the diagnostics. Every screen is invented.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FakeScanBridge bridge;
  late Directory dir;
  late ScanDiagnosticsStore store;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await loadTestSettings({"selectedWalletPk": "card"});
    bridge = FakeScanBridge();
    scanBridge = bridge;
    resetScanAppIcons();
    dir = Directory.systemTemp.createTempSync("scan_pages");
    store = ScanDiagnosticsStore(Directory("${dir.path}/d"));
    openScanDiagnosticsStore = () async => store;
  });

  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold a file of the store for a moment longer; the system cleans the temp folder.
    }
  });

  Future<ExternalAccount> seed(WidgetTester tester, FinanceDatabase db) => dbRun(
        tester,
        () => db.externalAccountsDao.createAccount(
          walletPk: "card",
          currency: "ron",
          name: "Meridian Card",
          kind: ExternalAccountKind.card,
          matchFrom: DateTime(2026, 10, 1),
        ),
      );

  Future<void> accept() async => global.sharedPreferences.setBool(scanConsentSetting, true);

  Widget page(ExternalAccount account) => ScanSourcePage(account: account);

  testWidgets('the disclosure comes first and Turn on records the consent', (tester) async {
    phoneScreen(tester, width: 360, height: 2400);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    await pumpExternalApp(tester, page(account), textScale: 1.5);

    expect(find.byKey(const ValueKey("scan-disclosure")), findsOneWidget);
    expect(find.text("What Cashcaval reads"), findsOneWidget);
    expect(find.text("What it does not read"), findsOneWidget);
    expect(find.text("Where the data goes"), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-start")), findsNothing);
    expect(bridge.openedSettings, 0);

    await tester.ensureVisible(find.byKey(const ValueKey("scan-disclosure-turn-on")));
    await tester.tap(find.byKey(const ValueKey("scan-disclosure-turn-on")));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-service-off"))));
    expect(bridge.openedSettings, 1);
    expect(hasScanConsent(), true);
    expect(find.byKey(const ValueKey("scan-service-off")), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Not now closes the page without consent', (tester) async {
    phoneScreen(tester, width: 360, height: 2400);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    await pumpAndOpen(tester, (context) => openScanSetup(context, account));
    await tester.ensureVisible(find.byKey(const ValueKey("scan-disclosure-not-now")));
    await tester.tap(find.byKey(const ValueKey("scan-disclosure-not-now")));
    await settleIo(tester, until: disappears(find.byKey(const ValueKey("scan-disclosure"))));
    expect(find.byKey(const ValueKey("scan-disclosure")), findsNothing);
    expect(hasScanConsent(), false);
    expect(bridge.openedSettings, 0);
  });

  testWidgets('What the scan reads only shows the text again once the user agreed', (tester) async {
    phoneScreen(tester, width: 360, height: 2400);
    await accept();
    bridge.serviceStatus = const ScanServiceStatus(supported: true, enabled: true, sdk: 34, installer: "com.android.vending");
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    await pumpAndOpen(tester, (context) => openScanSetup(context, account), textScale: 1.3);
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-disclosure-again"))));

    await tester.ensureVisible(find.byKey(const ValueKey("scan-disclosure-again")));
    await tester.tap(find.byKey(const ValueKey("scan-disclosure-again")));
    await settleIo(tester, until: appears(find.text("What Cashcaval reads")));
    expect(find.text("What Cashcaval reads"), findsOneWidget);
    expect(find.text("What it does not read"), findsOneWidget);
    expect(find.text("Where the data goes"), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-disclosure-turn-on")), findsNothing);
    expect(find.byKey(const ValueKey("scan-disclosure-not-now")), findsNothing);
    expect(tester.takeException(), isNull);

    // Going back closes the text and leaves the source page as it was.
    await tester.binding.handlePopRoute();
    await settleIo(tester, until: disappears(find.text("What Cashcaval reads")));
    expect(find.text("What Cashcaval reads"), findsNothing);
    expect(find.byKey(const ValueKey("scan-start")), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-disclosure")), findsNothing);
    expect(hasScanConsent(), true);
    expect(bridge.openedSettings, 0);
  });

  testWidgets('with consent and the service off, the page offers the way to Settings', (tester) async {
    phoneScreen(tester, width: 360, height: 2400);
    await accept();
    bridge.serviceStatus = const ScanServiceStatus(supported: true, sdk: 34, installer: "com.android.vending");
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    await pumpExternalApp(tester, page(account));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-open-accessibility"))));
    expect(find.byKey(const ValueKey("scan-disclosure")), findsNothing);
    await tester.tap(find.byKey(const ValueKey("scan-open-accessibility")));
    await tester.pump();
    expect(bridge.openedSettings, 1);
  });

  testWidgets('an opened APK explains Allow restricted settings until the service is on', (tester) async {
    phoneScreen(tester, width: 360, height: 2400);
    await accept();
    bridge.serviceStatus =
        const ScanServiceStatus(supported: true, sdk: 34, installer: "com.google.android.packageinstaller");
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    await pumpExternalApp(tester, page(account), textScale: 1.5);

    expect(find.byKey(const ValueKey("restricted-settings-title")), findsOneWidget);
    expect(find.textContaining("choose Allow restricted settings"), findsOneWidget);
    expect(find.byType(RestrictedSettingsPicture), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.byKey(const ValueKey("restricted-settings-open-app-info")));
    await tester.tap(find.byKey(const ValueKey("restricted-settings-open-app-info")));
    await tester.pump();
    expect(bridge.openedDetails, 1);
    expect(find.byKey(const ValueKey("scan-start")), findsOneWidget);
    expect(tester.widget<Button>(find.byKey(const ValueKey("scan-start"))).disabled, true);

    bridge.serviceStatus = const ScanServiceStatus(
        supported: true, enabled: true, sdk: 34, installer: "com.google.android.packageinstaller");
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    expect(find.byKey(const ValueKey("restricted-settings-title")), findsNothing);
    expect(find.byType(RestrictedSettingsPicture), findsNothing);
    expect(find.byKey(const ValueKey("scan-service-off")), findsNothing);
  });

  testWidgets('the app list loads icons only for the rows in view, with a placeholder until each arrives',
      (tester) async {
    phoneScreen(tester, width: 360, height: 2400);
    await accept();
    bridge.serviceStatus = const ScanServiceStatus(supported: true, enabled: true, sdk: 34, installer: "com.android.vending");
    bridge.apps = [
      for (int i = 0; i < 60; i++) ScanApp(package: "ro.example.app$i", label: "App ${i.toString().padLeft(2, "0")}"),
    ];
    bridge.icons["ro.example.app0"] = base64Decode(
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==",
    );
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    await pumpExternalApp(tester, page(account));

    await tester.tap(find.byKey(const ValueKey("scan-choose-app")));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-app-ro.example.app0"))));
    await settleIo(tester, until: () async => bridge.iconRequests.contains("ro.example.app0"));
    expect(find.byKey(const ValueKey("scan-app-ro.example.app0")), findsOneWidget);
    expect(find.byType(ScanAppIcon), findsWidgets);
    expect(bridge.iconRequests, contains("ro.example.app0"));
    expect(bridge.iconRequests.length, lessThan(30));
    expect(find.byIcon(Icons.apps_rounded), findsWidgets);
    expect(
      find.descendant(of: find.byKey(const ValueKey("scan-app-ro.example.app0")), matching: find.byType(Image)),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  final Finder loadingApps = find.byKey(const ValueKey("scan-apps-loading"));

  // Opens the source page with the service on, for an account that has no app yet.
  Future<void> openReadyPage(WidgetTester tester, {double textScale = 1, double height = 800}) async {
    phoneScreen(tester, width: 360, height: height);
    await accept();
    bridge.serviceStatus = const ScanServiceStatus(supported: true, enabled: true, sdk: 34, installer: "com.android.vending");
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    await pumpExternalApp(tester, page(account), textScale: textScale);
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-choose-app"))));
  }

  Future<void> tapChooseApp(WidgetTester tester) async {
    await tester.ensureVisible(find.byKey(const ValueKey("scan-choose-app")));
    await tester.tap(find.byKey(const ValueKey("scan-choose-app")));
    await settle(tester);
  }

  for (double textScale in [1.0, 1.5]) {
    testWidgets('the app list opens at once, loads and keeps its place when the apps arrive, at $textScale',
        (tester) async {
      Completer<List<ScanApp>> answer = Completer();
      bridge.appsAnswer = () => answer.future;
      await openReadyPage(tester, textScale: textScale);
      await tapChooseApp(tester);
      expect(find.descendant(of: loadingApps, matching: find.byType(CircularProgressIndicator)), findsOneWidget);
      expect(find.text("No app matches."), findsNothing);
      Rect search = tester.getRect(find.byType(TextField));
      Rect loading = tester.getRect(loadingApps);
      expect(loading.left, greaterThanOrEqualTo(0));
      expect(loading.right, lessThanOrEqualTo(360));

      answer.complete([
        for (int i = 0; i < 40; i++)
          ScanApp(package: "ro.example.app$i", label: "Example Banking App With A Long Name ${i + 10}"),
      ]);
      await settle(tester);
      expect(loadingApps, findsNothing);
      expect(find.byKey(const ValueKey("scan-app-ro.example.app0")), findsOneWidget);
      expect(tester.getRect(find.byType(TextField)), search);
      expect(tester.getRect(find.byType(ListView).last), loading);
      expect(bridge.appRequests, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a search typed while the apps load filters them when they arrive', (tester) async {
    Completer<List<ScanApp>> answer = Completer();
    bridge.appsAnswer = () => answer.future;
    await openReadyPage(tester);
    await tapChooseApp(tester);
    await tester.enterText(find.byType(TextField), "zen");
    await settle(tester);
    expect(loadingApps, findsOneWidget);
    answer.complete(const [
      ScanApp(package: "ro.example.meridian", label: "Meridian Pay"),
      ScanApp(package: "ro.example.zenit", label: "Zenit"),
    ]);
    await settle(tester);
    expect(find.byKey(const ValueKey("scan-app-ro.example.zenit")), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-app-ro.example.meridian")), findsNothing);
  });

  testWidgets('a phone without apps says so', (tester) async {
    bridge.apps = const [];
    await openReadyPage(tester, textScale: 1.5);
    await tapChooseApp(tester);
    expect(loadingApps, findsNothing);
    expect(find.text("No app matches."), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failure to read the apps shows in the list, and the next tap asks again', (tester) async {
    Completer<List<ScanApp>> answer = Completer();
    bridge.appsAnswer = () => answer.future;
    await openReadyPage(tester, textScale: 1.5);
    await tapChooseApp(tester);
    answer.completeError(PlatformException(code: "apps_unavailable"));
    await settle(tester);
    expect(loadingApps, findsNothing);
    expect(find.text("An error occured"), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.binding.handlePopRoute();
    await settle(tester);
    bridge.appsAnswer = null;
    await tapChooseApp(tester);
    expect(find.byKey(const ValueKey("scan-app-ro.example.meridian")), findsOneWidget);
    expect(bridge.appRequests, 2);
  });

  testWidgets('the app list closes while it loads, and keeps the apps for the next time', (tester) async {
    Completer<List<ScanApp>> answer = Completer();
    bridge.appsAnswer = () => answer.future;
    await openReadyPage(tester);
    await tapChooseApp(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(ScanAppPickerSheet), findsNothing);
    expect(find.byKey(const ValueKey("scan-start")), findsOneWidget);

    answer.complete(bridge.apps);
    await settle(tester);
    expect(tester.takeException(), isNull);
    await tapChooseApp(tester);
    expect(find.byKey(const ValueKey("scan-app-ro.example.meridian")), findsOneWidget);
    expect(bridge.appRequests, 1);
  });

  testWidgets('leaving the page while the apps load causes no error', (tester) async {
    Completer<List<ScanApp>> answer = Completer();
    bridge.appsAnswer = () => answer.future;
    await openReadyPage(tester);
    expect(bridge.appRequests, 1);
    await tester.pumpWidget(Container());
    answer.completeError(PlatformException(code: "apps_unavailable"));
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the apps are read again after the user was outside Cashcaval', (tester) async {
    await openReadyPage(tester);
    expect(bridge.appRequests, 1);
    bridge.apps = const [ScanApp(package: "ro.example.zenit", label: "Zenit")];
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    await tapChooseApp(tester);
    expect(bridge.appRequests, 2);
    expect(find.byKey(const ValueKey("scan-app-ro.example.zenit")), findsOneWidget);
  });

  testWidgets('the outlined Remove Source button keeps a margin at the screen edges', (tester) async {
    phoneScreen(tester, width: 360, height: 2400);
    await accept();
    bridge.serviceStatus = const ScanServiceStatus(supported: true, enabled: true, sdk: 34, installer: "com.android.vending");
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    await dbRun(
      tester,
      () => db.externalAccountsDao.sourceOfKind(account.externalAccountPk, ExternalSourceKind.scan, label: "Scan"),
    );
    await pumpExternalApp(tester, page(account), textScale: 1.5);
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-remove"))));
    await tester.ensureVisible(find.byKey(const ValueKey("scan-remove")));
    await tester.pump();
    Rect box = tester.getRect(find.descendant(
        of: find.byKey(const ValueKey("scan-remove")), matching: find.byType(SettingsContainer)));
    expect(box.left, greaterThanOrEqualTo(16));
    expect(box.right, lessThanOrEqualTo(344));
  });

  testWidgets('an install from the Play Store has no restricted-settings help', (tester) async {
    phoneScreen(tester, width: 360, height: 2400);
    await accept();
    bridge.serviceStatus = const ScanServiceStatus(supported: true, sdk: 34, installer: "com.android.vending");
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    await pumpExternalApp(tester, page(account));
    expect(find.byKey(const ValueKey("restricted-settings-title")), findsNothing);
    expect(find.byType(RestrictedSettingsPicture), findsNothing);
    expect(find.byKey(const ValueKey("scan-service-off")), findsOneWidget);
  });

  testWidgets('choosing an app, scanning and Done lead to the preview and the import', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    await accept();
    bridge.serviceStatus = const ScanServiceStatus(supported: true, enabled: true, sdk: 34, installer: "com.android.vending");
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    await pumpExternalApp(tester, page(account), textScale: 1.5);

    await tester.tap(find.byKey(const ValueKey("scan-choose-app")));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-app-ro.example.meridian"))));
    await tester.tap(find.byKey(const ValueKey("scan-app-ro.example.meridian")));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-start"))));
    expect(find.text("Meridian Pay"), findsWidgets);

    await tester.ensureVisible(find.byKey(const ValueKey("scan-start")));
    await tester.tap(find.byKey(const ValueKey("scan-start")));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-running"))));
    expect(bridge.startedPackage, "ro.example.meridian");
    expect(find.byKey(const ValueKey("scan-running")), findsOneWidget);

    bridge.push(listScreen(1, [
      ["Today"],
      ["Cafe Luna", "-9,50 RON"],
      ["Sushi Bar", "-61,00 RON"],
      ["Yesterday"],
      ["Kaufland", "-140,00 RON"],
    ]));
    await settleIo(tester, until: appears(find.text("Scanning Meridian Pay · 3 rows")));
    expect(find.text("Scanning Meridian Pay · 3 rows"), findsOneWidget);

    bridge.tapDone();
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-preview-summary"))));
    expect(find.byKey(const ValueKey("scan-preview-summary")), findsOneWidget);
    expect(find.textContaining("3 rows"), findsWidgets);
    expect(find.text("Cafe Luna"), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-preview-send-diagnostics")), findsNothing);
    expect(bridge.stops, 1);
    expect((await dbRun(tester, store.list)).single.rows, 3);

    await settleScanPreview(tester);
    await tester.ensureVisible(find.byKey(const ValueKey("scan-preview-import")));
    await tester.tap(find.byKey(const ValueKey("scan-preview-import")));
    // The preview closes once the rows are stored.
    await settleIo(tester, until: disappears(find.byKey(const ValueKey("scan-preview-summary"))));
    List<ExternalSource> sources = await dbRun(tester, () => db.externalAccountsDao.getSources(account.externalAccountPk));
    // Lets the confirmation snackbar show for its time and animate out.
    await settleIo(tester);
    await tester.pump(const Duration(seconds: 8));
    expect(sources.single.kind, ExternalSourceKind.scan);
    expect(await dbRun(tester, () => db.externalAccountsDao.rowsOfSource(sources.single.externalSourcePk)), hasLength(3));
    expect(tester.takeException(), isNull);
  });

  Future<(ScanRunResult, ExternalSource)> finishedScan(
    WidgetTester tester,
    FinanceDatabase db,
    ExternalAccount account,
    List<List<List<String>>> screens, {
    String package = "ro.example.meridian",
    String id = "s1",
    DateWords? words,
  }) async {
    ExternalSource source = await dbRun(
      tester,
      () => db.externalAccountsDao.sourceOfKind(account.externalAccountPk, ExternalSourceKind.scan, label: "Scan"),
    );
    ScanContext context =
        ScanContext(today: DateTime(2026, 12, 14), words: words ?? testDateWords, accountCurrency: "ron");
    bridge.serviceStatus = const ScanServiceStatus(supported: true, enabled: true, sdk: 34, installer: "com.android.vending");
    ScanRun run = ScanRun(
      package: package,
      sourcePk: source.externalSourcePk,
      appLabel: "Meridian Pay",
      context: context,
      labels: const ScanOverlayLabels(reading: "reading", rows: "rows", done: "Done"),
      bridge: bridge,
      newId: () => id,
    );
    ScanRunResult result = (await tester.runAsync(() async {
      await run.start();
      for (int i = 0; i < screens.length; i++) {
        bridge.push(listScreen(i + 1, screens[i], package: package));
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return run.finish();
    }))!;
    await dbRun(tester, () => store.save(result.recorder, result.outcome));
    return (result, source);
  }

  testWidgets('a start that waits for the service runs once, and ends when the user leaves the page', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    await accept();
    bridge.serviceStatus = const ScanServiceStatus(supported: true, enabled: true, sdk: 34, installer: "com.android.vending");
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    await pumpAndOpen(tester, (context) => openScanSetup(context, account));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-choose-app"))));
    await tester.tap(find.byKey(const ValueKey("scan-choose-app")));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-app-ro.example.meridian"))));
    await tester.tap(find.byKey(const ValueKey("scan-app-ro.example.meridian")));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-start"))));

    bridge.startHeld = Completer();
    await tester.ensureVisible(find.byKey(const ValueKey("scan-start")));
    for (int tap = 0; tap < 2; tap++) {
      await tester.tap(find.byKey(const ValueKey("scan-start")));
      await settle(tester);
    }
    expect(bridge.starts, 1);
    expect(find.byKey(const ValueKey("scan-running")), findsNothing);

    tester.state<NavigatorState>(find.byType(Navigator).last).pop();
    await settleIo(tester, until: disappears(find.byKey(const ValueKey("scan-start"))));
    expect(bridge.stops, 0);
    bridge.startHeld!.complete();
    await settle(tester);
    expect(bridge.stops, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a scan with no rows offers to send the diagnostics and cannot be imported', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    var (ScanRunResult result, ExternalSource source) = await finishedScan(tester, db, account, [
      [
        ["Settings"],
        ["Notifications"],
      ],
    ]);
    await pumpExternalApp(
      tester,
      ScanPreviewPage(
        account: account,
        source: source,
        result: result,
        scanContext: ScanContext(today: DateTime(2026, 12, 14), words: testDateWords, accountCurrency: "ron"),
        store: store,
      ),
      textScale: 1.5,
    );
    expect(find.text("No rows read"), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-preview-send-diagnostics")), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-preview-diagnostics")), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-preview-ask-gemini")), findsNothing);
    await tester.ensureVisible(find.byKey(const ValueKey("scan-preview-import")));
    expect(tester.widget<Button>(find.byKey(const ValueKey("scan-preview-import"))).disabled, true);
    expect(tester.takeException(), isNull);
  });

  for (double scale in [1.0, 1.3, 1.5]) {
    testWidgets('the preview counts what the import adds, matches, changes and deletes, at text scale $scale',
        (tester) async {
      phoneScreen(tester, width: 360, height: 2600);
      FinanceDatabase db = await openTestDatabase(tester);
      ExternalAccount account = await seed(tester, db);
      var (ScanRunResult first, ExternalSource source) = await finishedScan(tester, db, account, [
        [
          ["Azi"],
          ["Cafe Luna", "-9,50 RON"],
          ["Ieri"],
          ["Kaufland", "-140,00 RON"],
          ["Bolt", "-18,00 RON"],
          ["12 decembrie"],
          ["Pharmacy", "-20,00 RON"],
        ],
      ]);
      Future<void> open(ScanRunResult result) => pumpExternalApp(
            tester,
            ScanPreviewPage(
              key: UniqueKey(),
              account: account,
              source: source,
              result: result,
              scanContext: ScanContext(today: DateTime(2026, 12, 14), words: testDateWords, accountCurrency: "ron"),
              store: store,
            ),
            textScale: scale,
          );
      Finder count(String change, int number) =>
          find.descendant(of: find.byKey(ValueKey("import-count-$change")), matching: find.text("$number"));
      Future<void> expectCounts(int added, int matched, int changed, int deleted) async {
        await settleIo(tester, until: appears(count("added", added)));
        expect(count("added", added), findsOneWidget);
        expect(count("matched", matched), findsOneWidget);
        expect(count("changed", changed), findsOneWidget);
        expect(count("deleted", deleted), findsOneWidget);
      }

      await open(first);
      await expectCounts(4, 0, 0, 0);
      expect(find.text("Only earlier scans listed them"), findsNothing);
      await dbRun(tester, () async {
        ScanPreview ready = await previewScan(db, account: account, source: source, outcome: first.outcome);
        await importScan(db, account: account, source: source, preview: ready);
        // The statement knows the payment at Kaufland under another name.
        ExternalSource statements = await db.externalAccountsDao
            .sourceOfKind(account.externalAccountPk, ExternalSourceKind.statement, label: "Statements");
        await ExternalImporter(db).apply(ExternalImportRequest(
          accountPk: account.externalAccountPk,
          sourcePk: statements.externalSourcePk,
          rows: [
            ParsedRow(
              eventDate: DateTime(2026, 12, 13),
              status: ExternalRowStatus.booked,
              amount: -140,
              counterparty: "NORDWIND RETAIL SRL",
              lineText: "NORDWIND RETAIL SRL",
            ),
          ],
          periodStart: DateTime(2026, 12, 1),
          periodEnd: DateTime(2026, 12, 14),
        ));
      });
      await open(first);
      await expectCounts(0, 4, 0, 0);

      // The next scan lacks two payments of a day that it reads in full. The statement confirms one of them,
      // so only the other goes.
      var (ScanRunResult second, _) = await finishedScan(tester, db, account, [
        [
          ["Azi"],
          ["Cafe Luna", "-9,50 RON"],
          ["Ieri"],
          ["Bakery", "-4,00 RON"],
          ["12 decembrie"],
          ["Pharmacy", "-20,00 RON"],
        ],
      ], id: "s2");
      await open(second);
      await expectCounts(1, 2, 0, 1);
      expect(find.text("Only earlier scans listed them"), findsOneWidget);
      expect(find.text("The app no longer lists them"), findsNothing);
      expect(find.text("Bolt"), findsOneWidget);
      expect(find.text("Kaufland"), findsNothing);
      // Only the matched rows are faded.
      double visibility(String name) => tester
          .widgetList<Opacity>(find.ancestor(of: find.text(name), matching: find.byType(Opacity)))
          .fold(1.0, (all, o) => all * o.opacity);
      expect(visibility("Pharmacy"), lessThan(0.8));
      for (String name in ["Bakery", "Bolt"]) {
        expect(visibility(name), 1, reason: name);
      }
      expect(tester.getRect(find.byKey(const ValueKey("import-count-deleted"))).right, lessThanOrEqualTo(347));
      expect(tester.takeException(), isNull);

      // A payment that only a notification confirms is pending again when the app no longer lists it.
      await dbRun(tester, () async {
        ExternalSource notifications = await db.externalAccountsDao
            .sourceOfKind(account.externalAccountPk, ExternalSourceKind.notification, label: "Notifications");
        await ExternalImporter(db).apply(ExternalImportRequest(
          accountPk: account.externalAccountPk,
          sourcePk: notifications.externalSourcePk,
          rows: [
            ParsedRow(
              eventDate: DateTime(2026, 12, 13),
              status: ExternalRowStatus.pending,
              amount: -18,
              counterparty: "BOLT",
              sourceId: "n1",
            ),
          ],
        ));
      });
      await open(second);
      await expectCounts(1, 2, 1, 0);
      expect(find.text("Only earlier scans listed them"), findsNothing);
      expect(find.text("The app no longer lists them"), findsOneWidget);
      expect(find.textContaining("Changed · was "), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the preview lists every row it read and every one the import deletes', (tester) async {
    phoneScreen(tester, width: 360, height: 1600);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    var (ScanRunResult result, ExternalSource source) = await finishedScan(tester, db, account, [
      [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Ieri"],
        for (int i = 1; i <= 90; i++) ["Shop $i", "-$i,50 RON"],
        ["12 decembrie"],
        ["Pharmacy", "-20,00 RON"],
      ],
    ]);
    // An earlier scan read other rows on the day that this one reads in full.
    await dbRun(
      tester,
      () => ExternalImporter(db).apply(
        ExternalImportRequest(
          accountPk: account.externalAccountPk,
          sourcePk: source.externalSourcePk,
          rows: [
            for (int i = 1; i <= 75; i++)
              ParsedRow(eventDate: DateTime(2026, 12, 13), amount: -200.0 - i, counterparty: "Hold $i"),
          ],
          readDays: {DateTime(2026, 12, 13)},
        ),
      ),
    );
    await pumpExternalApp(
      tester,
      ScanPreviewPage(
        account: account,
        source: source,
        result: result,
        scanContext: ScanContext(today: DateTime(2026, 12, 14), words: testDateWords, accountCurrency: "ron"),
        store: store,
      ),
    );
    await settleIo(tester, until: appears(find.byKey(const ValueKey("import-count-added"))));
    Set<String> names = {};
    void read() => names.addAll([
          for (Text text in tester.widgetList<Text>(find.byType(Text)))
            if (RegExp(r"^(Shop|Hold) \d+$").hasMatch(text.data ?? "")) text.data!,
        ]);
    read();
    for (int i = 0; i < 80 && names.length < 90 + 75; i++) {
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -900));
      await tester.pump(const Duration(milliseconds: 500));
      read();
    }
    expect(names, {
      for (int i = 1; i <= 90; i++) "Shop $i",
      for (int i = 1; i <= 75; i++) "Hold $i",
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('a preview that cannot be worked out says so, and Import stays off until it can', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    var (ScanRunResult result, ExternalSource source) = await finishedScan(tester, db, account, [
      [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
      ],
    ]);
    await dbRun(tester, () => db.delete(db.externalSources).delete(source));
    await pumpExternalApp(
      tester,
      ScanPreviewPage(
        account: account,
        source: source,
        result: result,
        scanContext: ScanContext(today: DateTime(2026, 12, 14), words: testDateWords, accountCurrency: "ron"),
        store: store,
      ),
      textScale: 1.3,
    );
    await settleIo(tester, until: appears(find.byKey(const ValueKey("import-preview-failed"))));
    expect(find.byKey(const ValueKey("import-preview-failed")), findsOneWidget);
    expect(find.byKey(const ValueKey("import-count-added")), findsNothing);
    Button import() => tester.widget<Button>(find.byKey(const ValueKey("scan-preview-import")));
    expect(import().disabled, true);

    await dbRun(tester, () => db.into(db.externalSources).insert(source));
    await tester.tap(find.byKey(const ValueKey("import-preview-try-again")));
    await settleIo(tester, until: disappears(find.byKey(const ValueKey("import-preview-failed"))));
    expect(find.byKey(const ValueKey("import-count-added")), findsOneWidget);
    expect(import().disabled, false);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the preview says which days are missing since the clean slate, and offers to record a balance',
      (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    var (ScanRunResult result, ExternalSource source) = await finishedScan(tester, db, account, [
      [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["12 decembrie"],
        ["Pharmacy", "-20,00 RON"],
      ],
    ]);
    Finder missing = find.byKey(const ValueKey("scan-preview-missing"));
    for ((int, String?) back in [(10, "Missing since the clean slate: "), (12, null)]) {
      await pumpExternalApp(
        tester,
        ScanPreviewPage(
          key: UniqueKey(),
          account: account,
          source: source,
          result: result,
          scanContext: ScanContext(today: DateTime(2026, 12, 14), words: testDateWords, accountCurrency: "ron"),
          store: store,
          scanBackTo: DateTime(2026, 12, back.$1),
        ),
        textScale: 1.5,
      );
      await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-preview-summary"))));
      // The oldest day counts as missing too, because the scan read it only in part.
      expect(missing, back.$2 == null ? findsNothing : findsOneWidget);
      if (back.$2 != null) {
        expect(find.descendant(of: missing, matching: find.textContaining(back.$2!)), findsOneWidget);
        expect(find.descendant(of: missing, matching: find.textContaining("11")), findsOneWidget);
      }
    }
    expect(find.byKey(const ValueKey("scan-preview-record-balance")), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the page says how far back a scan has to go for the clean slate', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    await accept();
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    Finder hint = find.byKey(const ValueKey("scan-back-to"));
    await pumpExternalApp(tester, page(account), textScale: 1.5);
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-start"))));
    expect(hint, findsNothing);

    // A scan reads its oldest day only in part, so it has to show the day before this one's.
    await dbRun(
        tester,
        () => db.externalAccountsDao.saveSlate(
            accountPk: account.externalAccountPk,
            type: ExternalBalanceType.reading,
            amount: 100,
            referenceDate: DateTime(2026, 12, 12, 9, 30)));
    await pumpExternalApp(tester, ScanSourcePage(key: UniqueKey(), account: account), textScale: 1.5);
    await settleIo(tester, until: appears(hint));
    expect(find.descendant(of: hint, matching: find.textContaining("Clean slate • scroll back past ")),
        findsOneWidget);
    expect(find.descendant(of: hint, matching: find.textContaining("11")), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the Template row opens the editor on the latest recording', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    await accept();
    bridge.serviceStatus = const ScanServiceStatus(supported: true, enabled: true, sdk: 34, installer: "com.android.vending");
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    await dbRun(
      tester,
      () => db.externalAccountsDao.sourceOfKind(
        account.externalAccountPk,
        ExternalSourceKind.scan,
        label: "Scan",
        config: {"package": "ro.example.meridian", "appLabel": "Meridian Pay"},
      ),
    );
    await finishedScan(tester, db, account, [
      [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
      ],
    ]);
    await pumpExternalApp(tester, page(account));
    await settleIo(tester, until: appears(find.textContaining("Tap to write one")));
    expect(find.textContaining("Tap to write one"), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey("scan-template")));
    await tester.tap(find.byKey(const ValueKey("scan-template")));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-editor-save"))));
    expect(find.byKey(const ValueKey("scan-editor-save")), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-editor-no-scan")), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the editor reads the latest recording of the source\'s own app', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    await accept();
    bridge.apps = const [
      ScanApp(package: "ro.example.meridian", label: "Meridian Pay"),
      ScanApp(package: "ro.example.zenit", label: "Zenit"),
    ];
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    var (_, source) = await finishedScan(tester, db, account, [
      [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
      ],
    ]);
    await finishedScan(tester, db, account, [
      [
        ["Azi"],
        ["Zenit Shop", "-1,00 RON"],
        ["Zenit Cafe", "-2,00 RON"],
        ["Zenit Market", "-3,00 RON"],
      ],
    ], package: "ro.example.zenit", id: "s2");
    expect((await dbRun(tester, store.list)).first.package, "ro.example.zenit");
    await dbRun(tester, () async {
      await db.externalAccountsDao.setSourceConfig(source.externalSourcePk, "package", "ro.example.meridian");
      await db.externalAccountsDao.setSourceConfig(source.externalSourcePk, "appLabel", "Meridian Pay");
    });

    await pumpExternalApp(tester, page(account));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-template"))));
    await tester.ensureVisible(find.byKey(const ValueKey("scan-template")));
    await tester.tap(find.byKey(const ValueKey("scan-template")));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-editor-save"))));
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey("scan-editor-scan-editor-amount")),
        matching: find.byType(EditableText),
      ),
      r"(?<sign>-)?(?<amount>[\d,]+) (?<currency>RON)",
    );
    await settleIo(tester, until: appears(find.textContaining("Cafe Luna")));
    expect(find.textContaining("Cafe Luna"), findsWidgets);
    expect(find.textContaining("Zenit"), findsNothing);
    await tester.ensureVisible(find.byKey(const ValueKey("scan-editor-save")));
    await tester.tap(find.byKey(const ValueKey("scan-editor-save")));
    await settleIo(tester, until: disappears(find.byKey(const ValueKey("scan-editor-save"))));
    await settleIo(tester, rounds: 5);
    List<ExternalParseTemplate> stored =
        await dbRun(tester, () => db.externalAccountsDao.scanTemplatesOf("ro.example.meridian"));
    expect(storedScanTemplate(stored.single)!.appVersion, "5.2.0");
    expect(tester.takeException(), isNull);
  });

  testWidgets('the pause switch keeps its value when the page rebuilds', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    await accept();
    bridge.serviceStatus = const ScanServiceStatus(supported: true, enabled: true, sdk: 34, installer: "com.android.vending");
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    ExternalSource source = await dbRun(
      tester,
      () => db.externalAccountsDao.sourceOfKind(account.externalAccountPk, ExternalSourceKind.scan, label: "Scan"),
    );
    await pumpExternalApp(tester, page(account));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-pause"))));
    Finder pause = find.descendant(of: find.byKey(const ValueKey("scan-pause")), matching: find.byType(Switch));
    await tester.ensureVisible(pause);
    await tester.tap(pause);
    await settleIo(tester, until: () async => tester.widget<Switch>(pause).value);
    // Returning to the app reads the service's status again and rebuilds the page.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settleIo(tester, rounds: 10);
    expect(tester.widget<Switch>(pause).value, true);
    expect((await dbRun(tester, () => db.externalAccountsDao.getSource(source.externalSourcePk)))!.paused, true);
  });

  testWidgets('a finish that fails leaves the scan running, and Finish works again', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    await accept();
    bridge.serviceStatus = const ScanServiceStatus(supported: true, enabled: true, sdk: 34, installer: "com.android.vending");
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    await dbRun(
      tester,
      () => db.externalAccountsDao.sourceOfKind(
        account.externalAccountPk,
        ExternalSourceKind.scan,
        label: "Scan",
        config: {"package": "ro.example.meridian", "appLabel": "Meridian Pay"},
      ),
    );
    await pumpExternalApp(tester, page(account));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-start"))));
    await tester.ensureVisible(find.byKey(const ValueKey("scan-start")));
    await tester.tap(find.byKey(const ValueKey("scan-start")));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-running"))));

    bridge.drainError = PlatformException(code: "gone");
    await tester.ensureVisible(find.byKey(const ValueKey("scan-finish")));
    await tester.tap(find.byKey(const ValueKey("scan-finish")));
    await settleIo(tester, until: appears(find.text("an-error-occured".tr())));
    expect(tester.widget<Button>(find.byKey(const ValueKey("scan-finish"))).disabled, false);

    await tester.tap(find.byKey(const ValueKey("scan-finish")));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-preview-summary"))));
    expect(find.byKey(const ValueKey("scan-preview-summary")), findsOneWidget);
    // Lets the error's snackbar show for its time and animate out.
    await settleIo(tester);
    await tester.pump(const Duration(seconds: 8));
    expect(tester.takeException(), isNull);
  });

  testWidgets('rows that did not parse are listed with their reasons and Gemini is offered', (tester) async {
    phoneScreen(tester, width: 360, height: 2800);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    var (ScanRunResult result, ExternalSource source) = await finishedScan(tester, db, account, [
      [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
        ["Pharmacy", "-20,00 RON"],
        ["Kaufland", "-140,00 RON"],
        ["Bolt", "-18,00 RON"],
        ["Plata Alfa", "numai text 12"],
        ["Plata Beta", "ceva 7"],
      ],
    ]);
    await pumpExternalApp(
      tester,
      ScanPreviewPage(
        account: account,
        source: source,
        result: result,
        scanContext: ScanContext(today: DateTime(2026, 12, 14), words: testDateWords, accountCurrency: "ron"),
        store: store,
      ),
    );
    expect(find.byKey(const ValueKey("scan-preview-ask-gemini")), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-preview-edit-template")), findsOneWidget);
    expect(find.textContaining("did not parse"), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-preview-unparsed-noAmount")), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('the preview names the language of dates it missed, and reads them once it is on, at scale $scale',
        (tester) async {
      phoneScreen(tester, width: 360, height: 2800);
      appStateSettings[recognizedLanguagesKey] = ["en"];
      addTearDown(() => appStateSettings[recognizedLanguagesKey] = null);
      FinanceDatabase db = await openTestDatabase(tester);
      ExternalAccount account = await seed(tester, db);
      DateWords english = DateWords.of(const ["en"]);
      var (ScanRunResult result, ExternalSource source) = await finishedScan(tester, db, account, words: english, [
        [
          ["1", "DEC", "Cafe Luna", "-9,50 RON"],
          ["1", "DEC", "Sushi Bar", "-61,00 RON"],
          ["28", "NOI", "Book Corner", "-54,90 RON"],
          ["28", "NOI", "Bakery", "-12,40 RON"],
        ],
      ]);
      await pumpExternalApp(
        tester,
        ScanPreviewPage(
          account: account,
          source: source,
          result: result,
          scanContext: ScanContext(today: DateTime(2026, 12, 14), words: english, accountCurrency: "ron"),
          store: store,
        ),
        textScale: scale,
      );
      Finder row = find.byKey(const ValueKey("scan-preview-date-languages"));
      Finder unread = find.byKey(const ValueKey("scan-preview-unparsed-dateLanguage"));
      Finder bookCorner = find.text("Book Corner");
      expect(find.descendant(of: row, matching: find.text("ro")), findsOneWidget);
      expect(unread, findsOneWidget);
      expect(bookCorner, findsNothing);
      // Half of the rows failed, but no template can read them.
      expect(find.byKey(const ValueKey("scan-preview-ask-gemini")), findsNothing);

      await tester.tap(row);
      Finder sheet = find.byKey(const ValueKey("recognized-languages"));
      await settleIo(tester, until: appears(sheet));
      // The missing language is the first one under those that are on.
      Finder romanian = find.descendant(of: sheet, matching: find.text("ro"));
      Finder french = find.descendant(of: sheet, matching: find.text("fr"));
      expect(tester.getTopLeft(romanian).dy, lessThan(tester.getTopLeft(french).dy));
      await tester.tap(romanian);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.binding.handlePopRoute();
      await settleIo(tester, until: appears(bookCorner));
      await settleIo(tester, until: disappears(sheet));
      expect(row, findsNothing);
      expect(unread, findsNothing);
      expect(recognizedLanguages(tester.element(find.byType(ScanPreviewPage))), ["en", "ro"]);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a scan that read no row of a list offers Gemini', (tester) async {
    phoneScreen(tester, width: 360, height: 2800);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    var (ScanRunResult result, ExternalSource source) = await finishedScan(tester, db, account, [
      [
        ["Plata Alfa", "numai text 12"],
        ["Plata Beta", "ceva 7"],
      ],
    ]);
    expect(result.outcome.rejected, isEmpty);
    await pumpExternalApp(
      tester,
      ScanPreviewPage(
        account: account,
        source: source,
        result: result,
        scanContext: ScanContext(today: DateTime(2026, 12, 14), words: testDateWords, accountCurrency: "ron"),
        store: store,
      ),
      textScale: 1.5,
    );
    expect(find.text("No rows read"), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-preview-ask-gemini")), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-preview-send-diagnostics")), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the diagnostics list shows the verdicts, and a session explains the rejected rows', (tester) async {
    await loadAppFonts();
    phoneScreen(tester, width: 360, height: 2800);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    await finishedScan(tester, db, account, [
      [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
        ["Pharmacy", "-20,00 RON"],
        ["Kaufland", "-140,00 RON"],
        ["Bolt", "-18,00 RON"],
        ["Plata Alfa", "numai text 12"],
        ["Plata Beta", "ceva 7"],
      ],
    ]);
    await pumpExternalApp(tester, ScanDiagnosticsPage(store: store), textScale: 1.5);
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-session-s1"))));
    expect(find.byKey(const ValueKey("scan-session-s1")), findsOneWidget);
    expect(find.textContaining("did not parse"), findsOneWidget);
    expect(find.textContaining("Meridian Pay"), findsWidgets);
    // Whether a text of `parent` is cut off at its last line.
    bool cut(Key parent) => tester
        .renderObjectList<RenderParagraph>(find.descendant(of: find.byKey(parent), matching: find.byType(RichText)))
        .any((p) => p.didExceedMaxLines);
    expect(cut(const ValueKey("scan-diagnostics-intro")), false);

    await tester.tap(find.byKey(const ValueKey("scan-session-s1")));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-reason-noAmount"))));
    expect(find.byKey(const ValueKey("scan-reason-noAmount")), findsOneWidget);
    expect(find.text("2 × No amount in the row"), findsOneWidget);
    expect(find.textContaining("a transaction list"), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey("scan-session-flag")));
    expect(find.textContaining("Kept after 5 days and newer scans. Above 20 MB in total"), findsOneWidget);
    expect(cut(const ValueKey("scan-session-flag")), false);
    Finder flagSwitch = find.descendant(of: find.byKey(const ValueKey("scan-session-flag")), matching: find.byType(Switch));
    expect(tester.widget<Switch>(flagSwitch).value, false);
    await tester.tap(flagSwitch);
    await settleIo(tester, until: () async => tester.widget<Switch>(flagSwitch).value);
    await settleIo(tester, until: () async => (await dbRun(tester, store.list)).single.flagged);
    expect(tester.widget<Switch>(flagSwitch).value, true);
    expect((await dbRun(tester, store.list)).single.flagged, true);

    await tester.ensureVisible(find.byKey(const ValueKey("scan-session-delete")));
    await tester.tap(find.byKey(const ValueKey("scan-session-delete")));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-diagnostics-empty"))));
    expect(await dbRun(tester, store.list), isEmpty);
    expect(find.byKey(const ValueKey("scan-diagnostics-empty")), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Returns the template that `source` reads with now.
  Future<StoredScanTemplate?> templateOf(FinanceDatabase db, ExternalSource source) async =>
      scanTemplateOfSource(db, (await db.externalAccountsDao.getSource(source.externalSourcePk))!);

  // Opens the recording `id` from the list of the diagnostics page.
  Future<void> openRecording(WidgetTester tester, String id) async {
    await settleIo(tester, until: appears(find.byKey(ValueKey("scan-session-$id"))));
    await tester.tap(find.byKey(ValueKey("scan-session-$id")));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-session-verdict"))));
  }

  testWidgets('a recording opens its screens, and the template editor for the source of its app', (tester) async {
    phoneScreen(tester, width: 360, height: 3000);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    var (_, source) = await finishedScan(tester, db, account, [
      [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
        ["Plata Alfa", "numai text 12"],
      ],
    ]);
    await finishedScan(tester, db, account, [
      [
        ["Azi"],
        ["Kaufland", "-140,00 RON"],
        ["Bolt", "-18,00 RON"],
      ],
    ], id: "s2");
    await pumpExternalApp(tester, ScanDiagnosticsPage(store: store), textScale: 1.3);

    // The source doesn't read the app yet, so there is no template to edit.
    Finder template = find.byKey(const ValueKey("scan-session-template"));
    await openRecording(tester, "s1");
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-session-screens"))));
    expect(template, findsNothing);
    await tester.ensureVisible(find.byKey(const ValueKey("scan-session-screens")));
    await tester.tap(find.byKey(const ValueKey("scan-session-screens")));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-screens-bar"))));
    expect(find.text("No amount in the row"), findsOneWidget);
    expect(find.textContaining("Cafe Luna"), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.binding.handlePopRoute();
    await settleIo(tester, until: disappears(find.byKey(const ValueKey("scan-screens-bar"))));
    await tester.binding.handlePopRoute();
    await settleIo(tester, until: disappears(find.byKey(const ValueKey("scan-session-verdict"))));

    await dbRun(tester, () => db.externalAccountsDao.setSourceConfig(source.externalSourcePk, "package", "ro.example.meridian"));
    await openRecording(tester, "s1");
    await settleIo(tester, until: appears(template));
    expect(find.descendant(of: template, matching: find.text("Meridian Card")), findsOneWidget);
    await tester.ensureVisible(template);
    await tester.tap(template);
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-editor-save"))));
    // The editor is on this recording, not on the latest one.
    expect(
      find.descendant(of: find.byKey(const ValueKey("scan-editor-scan")), matching: find.textContaining("1 of 3 rows did not parse")),
      findsOneWidget,
    );
    await tester.enterText(
      find.descendant(of: find.byKey(const ValueKey("scan-editor-scan-editor-amount")), matching: find.byType(EditableText)),
      r"(?<sign>-)?(?<amount>[\d,]+) (?<currency>RON)",
    );
    // Save is on once the editor has read the new pattern.
    await tester.pump(const Duration(milliseconds: 500));
    await tester.ensureVisible(find.byKey(const ValueKey("scan-editor-save")));
    await tester.tap(find.byKey(const ValueKey("scan-editor-save")));
    await settleIo(tester, until: disappears(find.byKey(const ValueKey("scan-editor-save"))));
    await settleIo(tester, until: () async => await dbRun(tester, () => templateOf(db, source)) != null);
    StoredScanTemplate stored = (await dbRun(tester, () => templateOf(db, source)))!;
    expect(stored.appVersion, "5.2.0");
    expect(stored.origin, ExternalTemplateOrigin.user);
    expect(find.byKey(const ValueKey("scan-session-verdict")), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('recordings that are cut off or without screens open with what is known', (tester) async {
    phoneScreen(tester, width: 360, height: 3000);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    var (_, source) = await finishedScan(tester, db, account, [
      [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
      ],
    ]);
    await finishedScan(tester, db, account, const [], id: "s2");
    await dbRun(tester, () => db.externalAccountsDao.setSourceConfig(source.externalSourcePk, "package", "ro.example.meridian"));
    await dbRun(tester, () async {
      File file = File("${store.directory.path}/s1.json");
      String json = await file.readAsString();
      await file.writeAsString(json.substring(0, json.length ~/ 2));
    });
    await pumpExternalApp(tester, ScanDiagnosticsPage(store: store), textScale: 1.3);

    await openRecording(tester, "s1");
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-session-unreadable"))));
    expect(find.byKey(const ValueKey("scan-session-unreadable")), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-session-screens")), findsNothing);
    expect(find.byKey(const ValueKey("scan-session-send")), findsNothing);
    expect(find.byKey(const ValueKey("scan-session-export")), findsNothing);
    expect(find.text("2 rows read"), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-session-delete")), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.binding.handlePopRoute();
    await settleIo(tester, until: disappears(find.byKey(const ValueKey("scan-session-verdict"))));

    await openRecording(tester, "s2");
    await settleIo(tester, until: appears(find.text("This scan recorded no screens.")));
    expect(find.text("This scan recorded no screens."), findsOneWidget);
    expect(find.byKey(const ValueKey("scan-session-template")), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the preview reads the scan with a template that was saved in the diagnostics', (tester) async {
    phoneScreen(tester, width: 360, height: 3000);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    var (ScanRunResult result, ExternalSource source) = await finishedScan(tester, db, account, [
      [
        ["Azi"],
        ["Cafe Luna", "9,50 lei noi"],
        ["Sushi Bar", "61,00 lei noi"],
      ],
    ]);
    await dbRun(tester, () => db.externalAccountsDao.setSourceConfig(source.externalSourcePk, "package", "ro.example.meridian"));
    await pumpExternalApp(
      tester,
      ScanPreviewPage(
        account: account,
        source: source,
        result: result,
        scanContext: ScanContext(today: DateTime(2026, 12, 14), words: testDateWords, accountCurrency: "ron"),
        store: store,
      ),
    );
    expect(find.text("No rows read"), findsOneWidget);
    // Opens the template editor on the recording, does `change` there and returns to the preview.
    Future<void> inEditor(Future<void> Function() change) async {
      await tester.ensureVisible(find.byKey(const ValueKey("scan-preview-diagnostics")));
      await tester.tap(find.byKey(const ValueKey("scan-preview-diagnostics")));
      await openRecording(tester, "s1");
      Finder template = find.byKey(const ValueKey("scan-session-template"));
      await settleIo(tester, until: appears(template));
      await tester.ensureVisible(template);
      await tester.tap(template);
      await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-editor-save"))));
      await change();
      await settleIo(tester, until: disappears(find.byKey(const ValueKey("scan-editor-save"))));
      await settleIo(tester, rounds: 5);
      await tester.binding.handlePopRoute();
      await settleIo(tester, until: disappears(find.byKey(const ValueKey("scan-session-verdict"))));
      await tester.binding.handlePopRoute();
    }

    Future<void> save(Map<String, String> patterns) async {
      for (MapEntry<String, String> e in patterns.entries) {
        await tester.enterText(
          find.descendant(of: find.byKey(ValueKey("scan-editor-${e.key}")), matching: find.byType(EditableText)),
          e.value,
        );
      }
      await tester.pump(const Duration(milliseconds: 500));
      await tester.ensureVisible(find.byKey(const ValueKey("scan-editor-save")));
      await tester.tap(find.byKey(const ValueKey("scan-editor-save")));
    }

    await inEditor(() => save({
          "scan-editor-amount": r"(?<amount>[\d,]+) lei noi",
          "scan-editor-heading": r"^(?<date>Azi)$",
        }));
    await settleIo(tester, until: appears(find.textContaining("2 rows ·")));
    expect(find.textContaining("2 rows ·"), findsOneWidget);
    expect(find.text("No rows read"), findsNothing);
    await settleScanPreview(tester);
    expect(await dbRun(tester, () => templateOf(db, source)), isNotNull);

    // A change to that template is read too.
    expect(find.textContaining("Cafe Luna"), findsWidgets);
    await inEditor(() => save({"scan-editor-merchant": r"^(?<merchant>\w+)"}));
    await settleIo(tester, until: disappears(find.textContaining("Cafe Luna")));
    expect(find.textContaining("Cafe Luna"), findsNothing);
    expect(find.textContaining("Cafe"), findsWidgets);

    // Without the template the built-in rules read the scan again.
    await inEditor(() async {
      await tester.ensureVisible(find.byKey(const ValueKey("scan-editor-remove")));
      await tester.tap(find.byKey(const ValueKey("scan-editor-remove")));
      await settleIo(tester, until: appears(find.text("Remove")));
      await tester.tap(find.text("Remove"));
    });
    await settleIo(tester, until: appears(find.text("No rows read")));
    expect(find.text("No rows read"), findsOneWidget);
    expect(await dbRun(tester, () => templateOf(db, source)), isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('starting a scan keeps the recordings of the scans before', (tester) async {
    phoneScreen(tester, width: 360, height: 2800);
    await accept();
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seed(tester, db);
    var (_, source) = await finishedScan(tester, db, account, [
      [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
      ],
    ]);
    await dbRun(tester, () async {
      await db.externalAccountsDao.setSourceConfig(source.externalSourcePk, "package", "ro.example.meridian");
      await db.externalAccountsDao.setSourceConfig(source.externalSourcePk, "appLabel", "Meridian Pay");
    });
    expect(await dbRun(tester, store.list), hasLength(1));

    await pumpExternalApp(tester, page(account));
    await settleIo(tester, until: appears(find.byKey(const ValueKey("scan-start"))));
    await tester.ensureVisible(find.byKey(const ValueKey("scan-start")));
    await tester.tap(find.byKey(const ValueKey("scan-start")));
    await settleIo(tester, until: () async => bridge.startedPackage != null);
    expect(bridge.startedPackage, "ro.example.meridian");
    expect(await dbRun(tester, store.list), hasLength(1));
  });
}

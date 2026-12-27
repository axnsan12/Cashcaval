import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/notificationSetupPage.dart';
import 'package:budget/struct/external/scan/scanBridge.dart';
import 'package:budget/pages/external/notificationSourcePage.dart';
import 'package:budget/pages/external/notificationTemplatePage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/notificationFailures.dart';
import 'package:budget/struct/external/notificationSource.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/widgets/guidePictures/restrictedSettingsPicture.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/memory_notification_failures.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/fake_notification_bridge.dart';
import 'helpers/fake_scan_bridge.dart';
import 'helpers/widget_harness.dart';

// The notification screens of EA7: the setup (EA-15) lists the apps seen since it started, the
// template builder (EA-16) reads every other sample live as words are marked and saves the source,
// and the source page (EA-35) shows the notifications it couldn't read. Every notification is
// invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const String app = "com.northbank.app";
  late FakeBridge bridge;

  CapturedNotification note(String text, int minute) => CapturedNotification(
        id: "k$minute@$minute",
        key: "k$minute",
        package: app,
        postTime: DateTime(2026, 12, 3, 18, minute),
        title: "Northbank",
        text: text,
      );

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    bridge = FakeBridge();
    notificationBridge = bridge;
    notificationFailures =
        NotificationFailures(file: MemoryNotificationFailuresFile(), clock: () => DateTime(2026, 12, 4));
  });

  testWidgets('marked words read the other samples live, and Save adds the source', (tester) async {
    phoneScreen(tester, height: 2600);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await dbRun(
      tester,
      () => db.externalAccountsDao.createAccount(
        walletPk: "card",
        currency: "ron",
        name: "Northbank card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      ),
    );
    await pumpExternalApp(
      tester,
      NotificationTemplatePage(
        account: account,
        package: app,
        appLabel: "Northbank",
        samples: [
          note("Your login code is 448210", 50),
          note("Card ••4821: 9.50 RON paid at CAFE LUNA", 45),
          note("Card ••4821: 23.40 RON paid at ZIPRIDE*TRIP", 42),
        ],
      ),
    );
    // The builder starts on the newest sample that prints an amount.
    List<String> tokens = [
      for (NotificationToken t in notificationTokens("Northbank\nCard ••4821: 9.50 RON paid at CAFE LUNA"))
        t.text,
    ];
    Finder token(String text) => find.byKey(ValueKey("notification-token-${tokens.indexOf(text)}"));
    expect(token("CAFE"), findsOneWidget);

    await tester.tap(token("9.50"));
    await tester.tap(find.text("Merchant"));
    await tester.pump();
    await tester.tap(token("CAFE"));
    await tester.tap(token("LUNA"));
    await tester.tap(find.text("Card number"));
    await tester.pump();
    await tester.tap(token("4821"));
    await settle(tester);

    expect(find.text("−23.40 · ZIPRIDE*TRIP · ••4821"), findsOneWidget);
    expect(find.text("Not a transaction · ignored"), findsOneWidget);
    expect(find.text("paid at"), findsOneWidget);

    // A new account adds payments directly, and that choice comes first.
    expect(tester.widget<NewRowActionChips>(find.byType(NewRowActionChips)).selected,
        ExternalNewRowAction.addAtOnce);
    List<double> tops = [
      for (String label in ["Add directly", "Ask me", "Review later"])
        tester.getTopLeft(find.text(label).last).dy * 1000 +
            tester.getTopLeft(find.text(label).last).dx,
    ];
    expect(tops, [...tops]..sort());
    await tester.tap(find.text("Ask me"));
    await tester.tap(find.byKey(const ValueKey("notification-template-save")));
    await settle(tester);

    List<ExternalSource> sources = await dbRun(
      tester,
      () => db.externalAccountsDao.sourcesOfKind(ExternalSourceKind.notification),
    );
    expect(sources, hasLength(1));
    Map<String, dynamic> config = jsonDecode(sources.single.config);
    expect(config["package"], app);
    expect(config["number"], "4821");
    expect(config["appLabel"], "Northbank");
    expect(sources.single.deviceId, "test-device");
    ExternalParseTemplate? template = await dbRun(
      tester,
      () => db.externalAccountsDao.getTemplate(config["templatePk"]),
    );
    expect(template?.appPackage, app);
    ExternalAccount? saved = await dbRun(tester, () => db.externalAccountsDao.getAccount(account.externalAccountPk));
    expect(saved?.newRowAction, ExternalNewRowAction.ask);
    expect(bridge.allowList, [app]);
    expect(bridge.capturing, isFalse);
  });

  testWidgets('the setup lists the apps seen since it started and asks for access first', (tester) async {
    phoneScreen(tester, height: 2600);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await dbRun(
      tester,
      () => db.externalAccountsDao.createAccount(
        walletPk: "card",
        currency: "ron",
        name: "Northbank card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      ),
    );
    bridge.access = false;
    bridge.apps = [
      CapturedApp(package: app, label: "Northbank", count: 2, latestText: "Northbank: Card ••4821: 9.50 RON"),
    ];
    await pumpExternalApp(tester, NotificationSetupPage(account: account));
    await settle(tester);
    expect(bridge.capturing, isTrue);
    expect(find.text("Notification access is off"), findsOneWidget);
    expect(find.text("Allow Access"), findsOneWidget);
    expect(find.text("Northbank"), findsOneWidget);
    expect(find.textContaining("2 notifications"), findsOneWidget);
    expect(find.textContaining("Not listed?"), findsOneWidget);

    bridge.access = true;
    await tester.tap(find.byKey(const ValueKey("notification-setup-app-$app")));
    await tester.pump(const Duration(seconds: 4));
    await settle(tester);
    expect(find.text("✓ Notification access is on"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the setup explains Allow restricted settings for an opened APK until access is on',
      (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    ScanBridge previous = scanBridge;
    addTearDown(() => scanBridge = previous);
    FakeScanBridge scan = FakeScanBridge()
      ..serviceStatus =
          const ScanServiceStatus(supported: true, sdk: 34, installer: "com.google.android.packageinstaller");
    scanBridge = scan;
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await dbRun(
      tester,
      () => db.externalAccountsDao.createAccount(
        walletPk: "card",
        currency: "ron",
        name: "Northbank card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      ),
    );
    bridge.access = false;
    await pumpExternalApp(tester, NotificationSetupPage(account: account));
    await settle(tester);
    expect(find.byKey(const ValueKey("restricted-settings-title")), findsOneWidget);
    expect(find.byType(RestrictedSettingsPicture), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey("restricted-settings-open-app-info")));
    await tester.tap(find.byKey(const ValueKey("restricted-settings-open-app-info")));
    await tester.pump();
    expect(scan.openedDetails, 1);

    bridge.access = true;
    await tester.pump(const Duration(seconds: 4));
    await settle(tester);
    expect(find.byKey(const ValueKey("restricted-settings-title")), findsNothing);
    expect(find.byType(RestrictedSettingsPicture), findsNothing);

    bridge.access = false;
    scan.serviceStatus = const ScanServiceStatus(supported: true, sdk: 34, installer: "com.android.vending");
    await pumpExternalApp(tester, const SizedBox());
    await pumpExternalApp(tester, NotificationSetupPage(account: account));
    await settle(tester);
    expect(find.byKey(const ValueKey("notification-setup-allow")), findsOneWidget);
    expect(find.byKey(const ValueKey("restricted-settings-title")), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the source page shows the notifications it couldn\'t read and holds at large text',
      (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    FinanceDatabase db = await openTestDatabase(tester);
    late ExternalSource source;
    await dbRun(tester, () async {
      ExternalAccount account = await db.externalAccountsDao.createAccount(
        walletPk: "card",
        currency: "ron",
        name: "Northbank card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      );
      source = await db.externalAccountsDao.sourceOfKind(
        account.externalAccountPk,
        ExternalSourceKind.notification,
        label: "Notifications",
      );
      await db.externalAccountsDao.updateSource(source.copyWith(
        deviceId: const Value("test-device"),
        config: jsonEncode({"package": app, "templatePk": "t1", "number": "4821", "appLabel": "Northbank"}),
      ));
      await notificationFailures.add(source.externalSourcePk, note("Card ••4821 paid at PETRO PLUS 112", 10));
      await notificationFailures.add(source.externalSourcePk, note("Card ••4821 paid at BOOKNOOK", 20));
    });
    await pumpExternalApp(
      tester,
      NotificationSourcePage(externalSourcePk: source.externalSourcePk),
      textScale: 1.3,
    );
    await settle(tester);
    expect(find.text("2 notifications couldn't be read"), findsOneWidget);
    expect(find.text("“Card ••4821 paid at BOOKNOOK”"), findsOneWidget);
    expect(find.text("••4821"), findsOneWidget);
    expect(find.text("This phone"), findsOneWidget);
    expect(find.textContaining("only when it doesn't know the merchant's category"), findsOneWidget);
    await tester.tap(find.text("Review later"));
    await settle(tester);
    expect(find.textContaining("New payments stay in the external account"), findsOneWidget);
    expect(
      (await dbRun(tester, () => db.externalAccountsDao.getAccounts())).single.newRowAction,
      ExternalNewRowAction.review,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('the source page explains Allow restricted settings when access was turned off', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    ScanBridge previous = scanBridge;
    addTearDown(() => scanBridge = previous);
    scanBridge = FakeScanBridge()
      ..serviceStatus =
          const ScanServiceStatus(supported: true, sdk: 34, installer: "com.google.android.packageinstaller");
    bridge.access = false;
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalSource source = await dbRun(tester, () async {
      ExternalAccount account = await db.externalAccountsDao.createAccount(
        walletPk: "card",
        currency: "ron",
        name: "Northbank card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      );
      ExternalSource created = await db.externalAccountsDao.sourceOfKind(
        account.externalAccountPk,
        ExternalSourceKind.notification,
        label: "Notifications",
      );
      ExternalSource updated = created.copyWith(
        deviceId: const Value("test-device"),
        config: jsonEncode({"package": app, "templatePk": "t1", "appLabel": "Northbank"}),
      );
      await db.externalAccountsDao.updateSource(updated);
      return updated;
    });
    await pumpExternalApp(
      tester,
      NotificationSourcePage(externalSourcePk: source.externalSourcePk),
      textScale: 1.3,
    );
    await settle(tester);
    expect(find.byKey(const ValueKey("restricted-settings-title")), findsOneWidget);
    Rect picture = tester.getRect(find.byType(RestrictedSettingsPicture));
    expect(picture.left, greaterThanOrEqualTo(16));
    expect(picture.right, lessThanOrEqualTo(344));

    bridge.access = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    expect(find.byKey(const ValueKey("notification-source-access-off")), findsNothing);
    expect(find.byKey(const ValueKey("restricted-settings-title")), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the source page lists earlier notifications its template reads and keeps them', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    FinanceDatabase db = await openTestDatabase(tester);
    const String text = "Card ••4821: 9.50 RON paid at CAFE LUNA";
    late ExternalSource source;
    late String accountPk;
    await dbRun(tester, () async {
      ExternalAccount account = await db.externalAccountsDao.createAccount(
        walletPk: "card",
        currency: "ron",
        name: "Northbank card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      );
      accountPk = account.externalAccountPk;
      List<NotificationToken> tokens = notificationTokens("Northbank\n$text");
      int at(String t) => tokens.indexWhere((x) => x.text == t);
      String templatePk = await db.externalAccountsDao.saveNotificationTemplate(
        name: "Northbank card payments",
        appPackage: app,
        definition: buildMarkedTemplate("Northbank\n$text", {
          NotificationField.number: (at("4821"), at("4821")),
          NotificationField.amount: (at("9.50"), at("9.50")),
          NotificationField.currency: (at("RON"), at("RON")),
          NotificationField.merchant: (at("CAFE"), at("LUNA")),
        }).toDefinition(),
      );
      source = await db.externalAccountsDao.sourceOfKind(
        accountPk,
        ExternalSourceKind.notification,
        label: "Notifications",
      );
      await db.externalAccountsDao.updateSource(source.copyWith(
        deviceId: const Value("test-device"),
        config: jsonEncode({"package": app, "templatePk": templatePk, "appLabel": "Northbank"}),
      ));
    });
    bridge.kept = [
      note(text, 5),
      note("Card ••4821: 23.40 RON paid at ZIPRIDE TRIP", 15),
      note("Your login code is 448210", 25),
    ];
    await pumpExternalApp(
      tester,
      NotificationSourcePage(externalSourcePk: source.externalSourcePk),
      textScale: 1.3,
    );
    await settle(tester);
    expect(find.text("Earlier Notifications"), findsOneWidget);
    expect(find.text("CAFE LUNA"), findsOneWidget);
    expect(find.text("ZIPRIDE TRIP"), findsOneWidget);
    expect(find.text("\u22129.50 RON"), findsOneWidget);
    expect(find.text("login"), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey("notification-earlier-add-all")));
    for (int i = 0; i < 20 && find.text("Earlier Notifications").evaluate().isNotEmpty; i++) {
      await settle(tester);
    }
    expect(find.text("Earlier Notifications"), findsNothing);
    List<ExternalTransaction> rows = await dbRun(
      tester,
      () => (db.select(db.externalTransactions)..where((x) => x.externalAccountFk.equals(accountPk))).get(),
    );
    expect(rows.map((x) => x.amount), unorderedEquals([-9.50, -23.40]));
    // The snackbar that confirms it comes and goes.
    expect(find.text("Kept 2 rows under Unmatched"), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
  });
}

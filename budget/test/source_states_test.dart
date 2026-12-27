import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/addSourceSheet.dart';
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/settingsPage.dart' show BiometricLockSetting;
import 'package:budget/struct/external/notificationSource.dart';
import 'package:budget/widgets/androidAppOnly.dart';
import 'package:budget/widgets/automationAppsSetting.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/fake_notification_bridge.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart' show loadTestSettings;

// What the app says about a source or a setting that doesn't work on this device. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  setUpAll(setUpStatementTests);
  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  testWidgets("the account page says that the access to notifications is off, and follows it", (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    FakeBridge bridge = FakeBridge()..access = false;
    NotificationBridge previous = notificationBridge;
    notificationBridge = bridge;
    addTearDown(() => notificationBridge = previous);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await dbRun(tester, () async {
      (ExternalAccount, ExternalSource) seeded = await seedCardAccount(db);
      ExternalSource source = await db.externalAccountsDao.sourceOfKind(
        seeded.$1.externalAccountPk,
        ExternalSourceKind.notification,
        label: "Notifications",
      );
      await db.externalAccountsDao.updateSource(source.copyWith(deviceId: const Value("test-device")));
      return seeded.$1;
    });
    await pumpExternalApp(tester, ExternalAccountPage(externalAccountPk: account.externalAccountPk));
    await settle(tester);
    Finder row = find.byKey(const ValueKey("external-source-row-notification"));
    Finder off = find.descendant(of: row, matching: find.text("Notification access is off"));
    expect(off, findsOneWidget);

    bridge.access = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    expect(row, findsOneWidget);
    expect(off, findsNothing);
  });

  testWidgets("sources that need Android say so elsewhere", (tester) async {
    phoneScreen(tester, width: 360, height: 1600);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await dbRun(tester, () async => (await seedCardAccount(db)).$1);
    await pumpExternalApp(
        tester, Scaffold(body: SingleChildScrollView(child: AddSourceSheet(account: account))));
    await settle(tester);
    // Tests run as Android, where the bank connection can be set up. The others need its native side.
    for (ExternalSourceKind kind in androidSourceKinds) {
      Finder label = find.descendant(
        of: find.byKey(ValueKey("external-source-option-" + kind.name)),
        matching: find.text("Android app only"),
      );
      expect(label, externalSourceAvailable(kind) ? findsNothing : findsOneWidget, reason: kind.name);
    }
    expect(find.textContaining("Coming later"), findsOneWidget);
  });

  testWidgets("the web app greys the settings that only the Android app has", (tester) async {
    phoneScreen(tester, width: 360, height: 1200);
    webAppOverride = true;
    addTearDown(() => webAppOverride = null);
    await openTestDatabase(tester);
    await pumpExternalApp(
      tester,
      const Scaffold(body: Column(children: [BiometricLockSetting(), AutomationAppsSetting()])),
    );
    expect(find.byType(AndroidAppOnlySetting), findsNWidgets(2));
    expect(find.text("Android app only"), findsNWidgets(2));
    expect(find.byType(Switch), findsNothing);
  });
}

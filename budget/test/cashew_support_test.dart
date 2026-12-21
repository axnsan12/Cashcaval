import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/cashewSupport.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/cashewSupportDialogs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

final DateTime now = DateTime(2026, 12, 21, 10, 0);

// Settings of a user who onboarded and has started the app since.
Map<String, dynamic> started([Map<String, dynamic> overrides = const {}]) => {
      "hasOnboarded": true,
      "numLogins": 1,
      cashewSupporterSetting: false,
      cashewThanksShownSetting: false,
      cashewSupportLastShownSetting: "",
      ...overrides,
    };

void main() {
  group('cashewSupportPromptAt', () {
    test('shows nothing before onboarding is done', () {
      expect(
        cashewSupportPromptAt(
            started({"hasOnboarded": false, "purchaseID": "cashew.pro.life"}),
            now),
        CashewSupportPrompt.none,
      );
      expect(cashewSupportPromptAt({}, now), CashewSupportPrompt.none);
    });

    test('shows nothing in the session that finishes onboarding', () {
      expect(cashewSupportPromptAt(started({"numLogins": 0}), now),
          CashewSupportPrompt.none);
    });

    test('asks for support at the first startup after onboarding', () {
      expect(cashewSupportPromptAt(started(), now), CashewSupportPrompt.support);
    });

    test('asks again only once 30 days have passed', () {
      String daysAgo(int days) =>
          now.subtract(Duration(days: days)).toString();
      expect(
          cashewSupportPromptAt(
              started({cashewSupportLastShownSetting: now.toString()}), now),
          CashewSupportPrompt.none);
      expect(
          cashewSupportPromptAt(
              started({cashewSupportLastShownSetting: daysAgo(29)}), now),
          CashewSupportPrompt.none);
      expect(
          cashewSupportPromptAt(
              started({cashewSupportLastShownSetting: daysAgo(30)}), now),
          CashewSupportPrompt.support);
      expect(
          cashewSupportPromptAt(
              started({cashewSupportLastShownSetting: daysAgo(400)}), now),
          CashewSupportPrompt.support);
    });

    test('treats an unreadable last time as never shown', () {
      expect(
          cashewSupportPromptAt(
              started({cashewSupportLastShownSetting: "soon"}), now),
          CashewSupportPrompt.support);
      expect(
          cashewSupportPromptAt(
              started({cashewSupportLastShownSetting: null}), now),
          CashewSupportPrompt.support);
    });

    test('thanks a user whose Cashew backup shows Cashew Pro', () {
      for (String product in [
        "cashew.pro.yearly",
        "cashew.pro.monthly",
        "cashew.pro.lifetime",
        "cashew.pro.life",
        "cashew.pro",
      ]) {
        Map<String, dynamic> settings = started({
          "purchaseID": product,
          cashewSupportLastShownSetting: now.toString(),
        });
        expect(boughtCashewPro(settings), isTrue, reason: product);
        expect(cashewSupportPromptAt(settings, now), CashewSupportPrompt.thanks,
            reason: product);
      }
    });

    test('takes no other purchaseID for Cashew Pro', () {
      for (Object? value in [null, "", "other.pro.yearly", 5, true]) {
        Map<String, dynamic> settings = started({"purchaseID": value});
        expect(boughtCashewPro(settings), isFalse, reason: "$value");
        expect(cashewSupportPromptAt(settings, now), CashewSupportPrompt.support,
            reason: "$value");
      }
    });

    test('thanks a user who said they support Cashew', () {
      expect(
        cashewSupportPromptAt(
            started({
              cashewSupporterSetting: true,
              cashewSupportLastShownSetting: now.toString(),
            }),
            now),
        CashewSupportPrompt.thanks,
      );
    });

    test('shows nothing ever again after the thank-you', () {
      for (Map<String, dynamic> settings in [
        started({cashewThanksShownSetting: true}),
        started({
          cashewThanksShownSetting: true,
          cashewSupporterSetting: true,
          "purchaseID": "cashew.pro.lifetime",
        }),
        started({
          cashewThanksShownSetting: true,
          cashewSupportLastShownSetting: "2020-01-01 00:00:00.000",
        }),
      ]) {
        expect(cashewSupportPromptAt(settings, now), CashewSupportPrompt.none);
      }
    });
  });

  test('Get Cashew opens the store of the platform', () {
    expect(cashewStoreUrl(PlatformOS.isAndroid), cashewPlayStoreUrl);
    expect(cashewStoreUrl(PlatformOS.web), cashewPlayStoreUrl);
    expect(cashewStoreUrl(PlatformOS.isIOS), cashewAppStoreUrl);
    expect(cashewPlayStoreUrl, contains("id=com.budget.tracker_app"));
    expect(cashewAppStoreUrl, contains("id6463662930"));
  });

  group('restores', () {
    test('keep this device\'s last support dialog and onboarding', () {
      Map<String, dynamic> restored = settingsAfterRestore(
        {
          "hasOnboarded": true,
          cashewSupportLastShownSetting: "2026-12-01 10:00:00.000",
        },
        {"hasOnboarded": false, cashewSupportLastShownSetting: ""},
      );
      expect(restored["hasOnboarded"], true);
      expect(restored[cashewSupportLastShownSetting], "2026-12-01 10:00:00.000");
      expect(deviceSettingsKeys, contains(cashewSupportLastShownSetting));
    });

    test('keep a Cashew backup\'s purchaseID', () {
      Map<String, dynamic> restored = settingsAfterRestore(
        {"hasOnboarded": true},
        {"purchaseID": "cashew.pro.yearly"},
      );
      expect(restored["purchaseID"], "cashew.pro.yearly");
    });

    test('turn the supporter settings on but never off', () {
      Map<String, dynamic> keptOn = settingsAfterRestore(
        {cashewSupporterSetting: true, cashewThanksShownSetting: true},
        {cashewSupporterSetting: false},
      );
      expect(keptOn[cashewSupporterSetting], true);
      expect(keptOn[cashewThanksShownSetting], true);
      Map<String, dynamic> turnedOn = settingsAfterRestore(
        {cashewSupporterSetting: false, cashewThanksShownSetting: false},
        {cashewSupporterSetting: true, cashewThanksShownSetting: true},
      );
      expect(turnedOn[cashewSupporterSetting], true);
      expect(turnedOn[cashewThanksShownSetting], true);
    });
  });

  group('dialogs', () {
    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      global.sharedPreferences = await SharedPreferences.getInstance();
    });

    setUp(() async {
      await loadTestSettings({"hasOnboarded": true, "numLogins": 3});
    });

    Future<void> settle(WidgetTester tester) async {
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    // Pumps a page whose button runs open with the page's context.
    Future<void> pumpOpener(
        WidgetTester tester, void Function(BuildContext context) open) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: getLightTheme(),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => open(context),
              child: Text("open"),
            ),
          ),
        ),
      );
      await tester.tap(find.text("open"));
      await settle(tester);
    }

    testWidgets('the support dialog credits Cashew and offers three buttons',
        (tester) async {
      await pumpOpener(tester, (context) => openCashewSupportPopup(context));
      expect(find.text("cashew-support-title"), findsOneWidget);
      expect(find.text("cashew-support-description"), findsOneWidget);
      expect(find.text("get-cashew"), findsOneWidget);
      expect(find.text("already-support-cashew"), findsOneWidget);
      expect(find.text("not-now"), findsOneWidget);
    });

    testWidgets('Get Cashew opens the store page', (tester) async {
      List<String> opened = [];
      await pumpOpener(
        tester,
        (context) => openCashewSupportPopup(context, openLink: (url) async {
          opened.add(url);
          return true;
        }),
      );
      await tester.tap(find.text("get-cashew"));
      await settle(tester);
      expect(opened, [cashewStoreUrl()]);
      expect(find.text("cashew-support-title"), findsNothing);
      expect(appStateSettings[cashewSupporterSetting], false);
    });

    testWidgets('Not Now closes the dialog and records nothing',
        (tester) async {
      await pumpOpener(tester, (context) => openCashewSupportPopup(context));
      await tester.tap(find.text("not-now"));
      await settle(tester);
      expect(find.text("cashew-support-title"), findsNothing);
      expect(appStateSettings[cashewSupporterSetting], false);
      expect(appStateSettings[cashewThanksShownSetting], false);
    });

    testWidgets('I Already Support Cashew records it and says thank you',
        (tester) async {
      await pumpOpener(tester, (context) => openCashewSupportPopup(context));
      await tester.tap(find.text("already-support-cashew"));
      await settle(tester);
      expect(find.text("cashew-support-title"), findsNothing);
      expect(find.text("cashew-thanks-title"), findsOneWidget);
      expect(find.text("cashew-thanks-description"), findsOneWidget);
      expect(appStateSettings[cashewSupporterSetting], true);
      expect(appStateSettings[cashewThanksShownSetting], true);
      await tester.tap(find.text("ok"));
      await settle(tester);
      expect(find.text("cashew-thanks-title"), findsNothing);
      expect(cashewSupportPromptAt(appStateSettings, now),
          CashewSupportPrompt.none);
    });

    testWidgets('the startup check shows the support dialog and records when',
        (tester) async {
      bool shown = false;
      await pumpOpener(tester,
          (context) => shown = openCashewSupportPromptCheck(context, now: now));
      expect(shown, isTrue);
      expect(find.text("cashew-support-title"), findsOneWidget);
      expect(appStateSettings[cashewSupportLastShownSetting], now.toString());
      expect(
          cashewSupportPromptAt(
              appStateSettings, now.add(const Duration(days: 29))),
          CashewSupportPrompt.none);
    });

    testWidgets('the startup check thanks a Cashew Pro buyer once',
        (tester) async {
      appStateSettings["purchaseID"] = "cashew.pro.lifetime";
      bool shown = false;
      await pumpOpener(tester,
          (context) => shown = openCashewSupportPromptCheck(context, now: now));
      expect(shown, isTrue);
      expect(find.text("cashew-thanks-title"), findsOneWidget);
      expect(find.text("cashew-support-title"), findsNothing);
      expect(appStateSettings[cashewThanksShownSetting], true);
      expect(appStateSettings[cashewSupportLastShownSetting], "");
    });

    testWidgets('the startup check shows nothing when nothing is due',
        (tester) async {
      appStateSettings[cashewSupportLastShownSetting] = now.toString();
      bool shown = true;
      await pumpOpener(tester,
          (context) => shown = openCashewSupportPromptCheck(context, now: now));
      expect(shown, isFalse);
      expect(find.text("cashew-support-title"), findsNothing);
      expect(find.text("cashew-thanks-title"), findsNothing);
    });
  });
}

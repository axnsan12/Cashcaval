import 'package:budget/pages/external/restrictedSettingsHint.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/scan/scanBridge.dart';
import 'package:budget/widgets/guidePictures/restrictedSettingsPicture.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/fake_scan_bridge.dart';
import 'helpers/widget_harness.dart';

// Which installs get the help about "Allow restricted settings". The pages that hold the hint show it
// only while the access is off, which notification_pages_test.dart and scan_pages_test.dart cover.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  setUp(() => loadTestSettings());

  const String packageInstaller = "com.google.android.packageinstaller";
  for ((String, int, String?, bool) install in [
    ("an APK opened on Android 13", 33, packageInstaller, true),
    ("an APK opened on Android 17", 37, packageInstaller, true),
    ("an APK opened on a device without Google's package installer", 34, "com.android.packageinstaller", true),
    ("an install with adb", 34, null, true),
    ("an install from another store", 34, "org.fdroid.fdroid", true),
    ("an install from the Play Store", 34, "com.android.vending", false),
    ("an APK opened on Android 12", 32, packageInstaller, false),
    ("an install with adb on Android 12", 32, null, false),
  ]) {
    var (String name, int sdk, String? installer, bool shown) = install;
    testWidgets('$name ${shown ? "shows" : "hides"} the help', (tester) async {
      phoneScreen(tester, width: 360, height: 1200);
      ScanBridge previous = scanBridge;
      addTearDown(() => scanBridge = previous);
      scanBridge = FakeScanBridge()
        ..serviceStatus = ScanServiceStatus(supported: true, sdk: sdk, installer: installer);
      await pumpExternalApp(
        tester,
        const Scaffold(body: SingleChildScrollView(child: RestrictedSettingsHint())),
      );
      await settle(tester);
      Matcher found = shown ? findsOneWidget : findsNothing;
      expect(find.byKey(const ValueKey("restricted-settings-title")), found);
      expect(find.byType(RestrictedSettingsPicture), found);
      expect(find.byKey(const ValueKey("restricted-settings-open-app-info")), found);
      expect(tester.takeException(), isNull);
    });
  }
}

import 'dart:ui' show Rect, Size;

import 'package:budget/pages/homePage/homePage.dart';
import 'package:budget/pages/homePage/homePageUsername.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/navigationSidebar.dart' show enableDoubleColumn;
import 'package:budget/widgets/privateModeSheet.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The buttons in the header of Home: the eye of private mode stands left of the ⋮ (PM-1). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card", "hasOnboarded": true, "username": "Alexandra"});
    // Only the header.
    for (String key in [...appStateSettings.keys]) {
      if (key.startsWith("show") && appStateSettings[key] == true) appStateSettings[key] = false;
    }
  });

  for (var (String layout, Size size) in [("a phone", const Size(360, 731)), ("two columns", const Size(1400, 900))]) {
    for (bool extraTopSpace in [true, false]) {
      for (double scale in [1.0, 1.3]) {
        testWidgets(
            "the eye stands left of the menu on $layout, with Extra Top Space ${extraTopSpace ? "on" : "off"}, "
            "at text scale $scale", (tester) async {
          appStateSettings["showUsernameWelcomeBanner"] = extraTopSpace;
          appStateSettings["showUsernameWelcomeBannerFullScreen"] = extraTopSpace;
          phoneScreen(tester, width: size.width, height: size.height);
          await openTestDatabase(tester);
          await pumpExternalApp(tester, const HomePage(), textScale: scale);
          await settle(tester);
          expect(tester.takeException(), isNull);
          Finder home = find.byType(HomePage);
          expect(enableDoubleColumn(tester.element(home)), size.width > 1000);
          expect(find.byType(HomePageWelcomeBannerSmall), extraTopSpace ? findsNothing : findsOneWidget);

          Rect eye = tester.getRect(find.byType(PrivateModeButton));
          Rect menu = tester.getRect(find.byTooltip("Edit Home"));
          expect(menu.right, closeTo(tester.getRect(home).right, 0.5));
          expect(eye.right, closeTo(menu.left, 0.5));
          expect(eye.center.dy, closeTo(menu.center.dy, 0.5));
        });
      }
    }
  }
}

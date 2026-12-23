import 'dart:io';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/moveFromCashewPage.dart';
import 'package:budget/pages/onBoardingPage.dart';
import 'package:budget/struct/cashewApp.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/systemBarStyle.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart' show testAllWallets;
import 'helpers/widget_harness.dart';

// The first-start screens follow the system's theme: the page, the illustrations, and the icons of
// the status and navigation bars.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  late FinanceDatabase db;
  setUp(() async {
    await loadTestSettings();
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
  });
  tearDown(() async {
    showMoveFromCashewGuide = false;
    await db.close();
  });

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  void setSystemTheme(WidgetTester tester, Brightness brightness) {
    tester.platformDispatcher.platformBrightnessTestValue = brightness;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
  }

  // Shows the first-start page in a MaterialApp that takes its themes and its bar style as main.dart
  // does.
  Future<void> pumpFirstStart(WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(EasyLocalization(
      supportedLocales: const [Locale("en")],
      startLocale: const Locale("en"),
      fallbackLocale: const Locale("en"),
      saveLocale: false,
      path: "unused",
      assetLoader: const EnglishTranslations(),
      child: Builder(
        builder: (context) => Provider<AllWallets>.value(
          value: testAllWallets,
          child: MaterialApp(
            theme: getLightTheme(),
            darkTheme: getDarkTheme(),
            themeMode: getSettingConstants(appStateSettings)["theme"],
            localizationsDelegates: context.localizationDelegates,
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            builder: (context, child) => AppSystemBarStyle(child: child!),
            home: const FirstStartPage(),
          ),
        ),
      ),
    ));
    await settle(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(Container());
    await tester.pump(const Duration(seconds: 2));
    debugDefaultTargetPlatformOverride = null;
  }

  Set<String> shownIllustrations(WidgetTester tester) => {
        for (Image image in tester.widgetList<Image>(find.byType(Image)))
          if (image.image is AssetImage)
            (image.image as AssetImage).assetName.split("/").last,
      };

  void expectBars(Brightness theme) {
    Brightness icons =
        theme == Brightness.light ? Brightness.dark : Brightness.light;
    SystemUiOverlayStyle? style = SystemChrome.latestStyle;
    expect(style?.statusBarIconBrightness, icons);
    expect(style?.systemNavigationBarIconBrightness, icons);
    expect(
      ThemeData.estimateBrightnessForColor(style!.systemNavigationBarColor!),
      theme,
    );
  }

  for (Brightness theme in Brightness.values) {
    String name = theme.name;

    testWidgets('the Cashew guide and its system bars are $name in a $name system theme',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      setSystemTheme(tester, theme);
      showMoveFromCashewGuide = true;
      await pumpFirstStart(tester);
      expect(
          Theme.of(tester.element(find.byType(MoveFromCashewPage))).brightness,
          theme);
      expectBars(theme);
      await close(tester);
    });

    testWidgets('every welcome page is $name in a $name system theme',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      setSystemTheme(tester, theme);
      await pumpFirstStart(tester);
      String suffix = theme == Brightness.dark ? "Dark.png" : ".png";
      for (String illustration in ["Graph", "BankOrPig", "PigBank"]) {
        expect(shownIllustrations(tester), {illustration + suffix});
        expect(Theme.of(tester.element(find.byType(OnBoardingPage))).brightness,
            theme);
        expectBars(theme);
        await tester.drag(find.byType(PageView), const Offset(-360, 0));
        await settle(tester);
      }
      await close(tester);
    });
  }

  testWidgets('the welcome pages follow a system theme that changes while they are open',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    setSystemTheme(tester, Brightness.light);
    await pumpFirstStart(tester);
    expect(shownIllustrations(tester), {"Graph.png"});
    expectBars(Brightness.light);
    setSystemTheme(tester, Brightness.dark);
    await settle(tester);
    expect(shownIllustrations(tester), {"GraphDark.png"});
    expectBars(Brightness.dark);
    await close(tester);
  });

  testWidgets('a theme that the user chose wins over the system theme',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await loadTestSettings({"theme": "light"});
    setSystemTheme(tester, Brightness.dark);
    await pumpFirstStart(tester);
    expect(shownIllustrations(tester), {"Graph.png"});
    expectBars(Brightness.light);
    await close(tester);
  });

  test('every welcome illustration has a dark version', () {
    for (String name in welcomeIllustrations) {
      for (Brightness brightness in Brightness.values) {
        String path = welcomeIllustration(name, brightness).assetName;
        expect(File(path).existsSync(), isTrue, reason: path);
      }
    }
  });
}

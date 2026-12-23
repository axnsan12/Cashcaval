import 'package:budget/colors.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/bottomButtonBar.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/systemBarStyle.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() => loadTestSettings({"materialYou": true}));

  (Brightness?, Brightness?) icons() => (
    SystemChrome.latestStyle?.statusBarIconBrightness,
    SystemChrome.latestStyle?.systemNavigationBarIconBrightness,
  );

  Future<void> pumpApp(
    WidgetTester tester,
    Widget home, {
    required ThemeMode mode,
    required Brightness system,
  }) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 48);
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 48);
    tester.platformDispatcher.platformBrightnessTestValue = system;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        theme: getLightTheme(),
        darkTheme: getDarkTheme(),
        themeMode: mode,
        builder: (context, child) => AppSystemBarStyle(child: child!),
        home: home,
      ),
    );
    await tester.pumpAndSettle();
  }

  const Widget noAppBar = Scaffold(body: Text("page"));
  const dark = (Brightness.dark, Brightness.dark);
  const light = (Brightness.light, Brightness.light);

  testWidgets('a page without an app bar follows the theme of the app', (
    tester,
  ) async {
    // The theme of the app counts, also against the one of the system. MaterialApp sets its own style on
    // each change.
    for ((ThemeMode, Brightness, (Brightness, Brightness)) step in [
      (ThemeMode.light, Brightness.light, dark),
      (ThemeMode.light, Brightness.dark, dark),
      (ThemeMode.dark, Brightness.dark, light),
      (ThemeMode.dark, Brightness.light, light),
      (ThemeMode.system, Brightness.light, dark),
      (ThemeMode.system, Brightness.dark, light),
      (ThemeMode.system, Brightness.light, dark),
    ]) {
      await pumpApp(tester, noAppBar, mode: step.$1, system: step.$2);
      expect(icons(), step.$3, reason: "${step.$1}, system ${step.$2}");
      expect(
        SystemChrome.latestStyle?.systemNavigationBarContrastEnforced,
        isFalse,
      );
    }
  });

  testWidgets('an app bar styles both bars with the accent of its page', (
    tester,
  ) async {
    await loadTestSettings({"materialYou": false});
    late SystemUiOverlayStyle own;
    await pumpApp(
      tester,
      CustomColorTheme(
        accentColor: Colors.orange,
        child: Builder(
          builder: (context) {
            own = pageSystemUiOverlayStyle(context);
            return Scaffold(appBar: AppBar());
          },
        ),
      ),
      mode: ThemeMode.light,
      system: Brightness.light,
    );
    expect(
      SystemChrome.latestStyle?.systemNavigationBarColor,
      own.systemNavigationBarColor,
    );
    expect(icons(), dark);
  });

  testWidgets('the icons of a shaded button end with its page', (tester) async {
    late BuildContext home;
    await pumpApp(
      tester,
      Builder(
        builder: (context) {
          home = context;
          return noAppBar;
        },
      ),
      mode: ThemeMode.light,
      system: Brightness.light,
    );
    expect(icons(), dark);
    pushRoute(
      home,
      Stack(
        children: [
          Scaffold(appBar: AppBar()),
          Align(
            alignment: AlignmentDirectional.bottomCenter,
            child: BottomButtonBar(
              main: BottomButton(label: "Save", onTap: () {}),
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(icons(), (Brightness.dark, Brightness.light));
    // A dialog leaves the button visible around it.
    showDialog(context: home, builder: (context) => const Text("dialog"));
    await tester.pumpAndSettle();
    expect(icons(), (Brightness.dark, Brightness.light));
    Navigator.of(home).pop();
    await tester.pumpAndSettle();
    Navigator.of(home).pop();
    await tester.pumpAndSettle();
    expect(icons(), dark);
  });

  testWidgets('the keyboard builds the style once as it opens and once as it closes', (
    tester,
  ) async {
    await pumpApp(
      tester,
      Align(
        alignment: AlignmentDirectional.bottomCenter,
        child: BottomButtonBar(main: BottomButton(label: "Save", onTap: () {})),
      ),
      mode: ThemeMode.light,
      system: Brightness.light,
    );
    List<Type> built = [];
    debugOnRebuildDirtyWidget = (element, _) => built.add(element.widget.runtimeType);
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    // The heights of a keyboard that opens and then closes, frame by frame.
    List<double> opening = [for (int i = 1; i <= 20; i++) i * 15];
    for ((List<double>, Brightness) step in [
      (opening, Brightness.dark),
      ([...opening.reversed, 0], Brightness.light),
    ]) {
      built.clear();
      for (double height in step.$1) {
        tester.view.viewInsets = FakeViewPadding(bottom: height);
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(icons().$2, step.$2);
      expect(built.where((type) => type == BottomSystemBarStyle), hasLength(1));
      for (Type type in [AppSystemBarStyle, PageSystemBarStyle, BottomButtonBar, Button]) {
        expect(built, isNot(contains(type)));
      }
    }
    debugOnRebuildDirtyWidget = null;
  });
}

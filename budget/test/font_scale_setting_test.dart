import 'package:budget/colors.dart';
import 'package:budget/struct/accessibilityTreePace.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/styleSettings.dart';
import 'package:budget/widgets/sliderSelector.dart';
import 'package:budget/widgets/themeStyleSettings.dart';
import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

Future<void> pumpSetting(
  WidgetTester tester, {
  double fontScale = 1,
  double phoneScale = 1,
  Locale locale = const Locale("en"),
  bool screenReader = false,
}) async {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await loadTestSettings({"fontScale": fontScale});
  await tester.runAsync(() async {
    await tester.pumpWidget(
      EasyLocalization(
        key: UniqueKey(),
        supportedLocales: const [Locale("en"), Locale("ro")],
        path: "assets/translations/generated",
        assetLoader: const AppTranslations(),
        startLocale: locale,
        saveLocale: false,
        useOnlyLangCode: true,
        child: Builder(
          builder: (context) => MaterialApp(
            theme: getLightTheme(),
            locale: context.locale,
            supportedLocales: context.supportedLocales,
            localizationsDelegates: context.localizationDelegates,
            builder: (context, child) => MediaQuery(
              data: withTextSize(
                MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(phoneScale),
                  accessibleNavigation: screenReader,
                ),
                fontScale,
              ),
              child: child!,
            ),
            home: const Scaffold(
              body: SingleChildScrollView(child: FontScaleSetting()),
            ),
          ),
        ),
      ),
    );
  });
  await tester.pumpAndSettle();
}

/// The slider's position for [value], on a track as wide as the slider. Both ends
/// stay a pixel inside, because a press on the right edge misses the slider.
Offset positionOf(WidgetTester tester, double value) {
  Rect slider = tester.getRect(find.byType(Slider)).deflate(1);
  return Offset(
    slider.left +
        slider.width * (value - minFontScale) / (maxFontScale - minFontScale),
    slider.center.dy,
  );
}

/// Returns where the letters of a text on one line stand on the screen.
double baselineOf(WidgetTester tester, Finder text) {
  RenderBox box = tester.renderObject(text);
  return tester.getRect(text).top +
      box.getDryBaseline(box.constraints, TextBaseline.alphabetic)!;
}

/// Records the texts of the bubbles that a slider draws.
class _BubbleSpy extends SliderComponentShape {
  final Set<String> drawn = {};

  @override
  Size getPreferredSize(
    bool isEnabled,
    bool isDiscrete, {
    TextPainter? labelPainter,
    double? textScaleFactor,
  }) => const Size(40, 40);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    if (activationAnimation.value > 0) drawn.add(labelPainter.plainText);
  }
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  testWidgets("the title shows the current size", (tester) async {
    await pumpSetting(tester, fontScale: 1.05);
    expect(find.text("105%"), findsOneWidget);
    Rect title = tester.getRect(find.text("Text Size"));
    Rect value = tester.getRect(find.text("105%"));
    expect(value.left, greaterThan(title.right));
    expect(value.left, lessThan(title.right + 12));
    expect(
      baselineOf(tester, find.text("105%")),
      closeTo(baselineOf(tester, find.text("Text Size")), 0.1),
    );
  });

  testWidgets("a size outside the slider's range shows the nearest end", (
    tester,
  ) async {
    await pumpSetting(tester, fontScale: 2);
    expect(find.text("150%"), findsOneWidget);
  });

  testWidgets("the size follows the slider, and is saved on release", (
    tester,
  ) async {
    await pumpSetting(tester);
    TestGesture drag = await tester.startGesture(positionOf(tester, 1));
    await tester.pump(const Duration(milliseconds: 200));
    for (double size in [1.2, 1.4, 0.95]) {
      await drag.moveTo(positionOf(tester, size));
      await tester.pumpAndSettle();
      expect(find.text("${(size * 100).round()}%"), findsOneWidget);
      expect(
        tester.widget<Slider>(find.byType(Slider)).value,
        closeTo(size, 1e-9),
      );
      expect(appStateSettings["fontScale"], 1);
    }
    await drag.up();
    await tester.pumpAndSettle();
    expect(find.text("95%"), findsOneWidget);
    expect(appStateSettings["fontScale"], 0.95);
  });

  testWidgets("a screen reader reads the size once, from the slider", (
    tester,
  ) async {
    SemanticsHandle handle = tester.ensureSemantics();
    await pumpSetting(tester, fontScale: 1.05, screenReader: true);
    expect(
      find.semantics.byValue("105%").evaluate().single,
      isSemantics(
        isSlider: true,
        label: "",
        value: "105%",
        increasedValue: "110%",
        decreasedValue: "100%",
      ),
    );
    expect(find.bySemanticsLabel("Text Size"), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp("%")), findsNothing);
    handle.dispose();
  });

  for (var (String name, bool mayBeOn, bool navigation, Set<String> bubbles)
      in [
    ("without accessibility services", true, false, {"75%"}),
    ("with a service that isn't a screen reader", false, true, {"75%"}),
    ("with a screen reader", true, true, <String>{}),
  ]) {
    testWidgets("the bubble while dragging $name", (tester) async {
      screenReaderMayBeOn = mayBeOn;
      addTearDown(() => screenReaderMayBeOn = true);
      _BubbleSpy spy = _BubbleSpy();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(accessibleNavigation: navigation),
                child: SliderTheme(
                  data: SliderThemeData(valueIndicatorShape: spy),
                  child: SliderSelector(
                    min: 0,
                    max: 1,
                    divisions: 4,
                    initialValue: 0.5,
                    onChange: (_) {},
                    displayFilter: (value) => "${(value * 100).round()}%",
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      Rect slider = tester.getRect(find.byType(Slider));
      TestGesture drag = await tester.startGesture(slider.center);
      await tester.pumpAndSettle();
      spy.drawn.clear();
      await drag.moveTo(
        slider.centerLeft + Offset(slider.width * 0.74, 0),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<Slider>(find.byType(Slider)).value, 0.75);
      expect(spy.drawn.difference({"50%"}), bubbles);
      await drag.up();
      await tester.pumpAndSettle();
    });
  }

  // The phone's text size comes on top of the app's own.
  for (String language in ["en", "ro"]) {
    for (double fontScale in [0.6, 1, 1.5]) {
      for (double phoneScale in [1, 1.3, 2]) {
        testWidgets(
          "fits at $fontScale on a phone at $phoneScale in $language",
          (tester) async {
            await pumpSetting(
              tester,
              fontScale: fontScale,
              phoneScale: phoneScale,
              locale: Locale(language),
            );
            expect(tester.takeException(), isNull);
            String title =
                language == "en" ? "Text Size" : "Dimensiunea textului";
            Rect titleRect = tester.getRect(find.text(title));
            Rect slider = tester.getRect(find.byType(Slider));
            TestGesture drag = await tester.startGesture(
              positionOf(tester, fontScale),
            );
            await tester.pump(const Duration(milliseconds: 200));
            for (int percent = 60; percent <= 150; percent += 5) {
              await drag.moveTo(positionOf(tester, percent / 100));
              await tester.pumpAndSettle();
              Finder text = find.text("$percent%");
              expect(text, findsOneWidget);
              Rect value = tester.getRect(text);
              // TextFont draws each text a fraction of a pixel below its line.
              expect(value.deflate(0.5).overlaps(titleRect), isFalse);
              expect(value.right, lessThanOrEqualTo(360 - 18));
              expect(value.bottom, lessThanOrEqualTo(slider.top + 1));
              expect(tester.getRect(find.text(title)), titleRect);
              expect(tester.getRect(find.byType(Slider)), slider);
            }
            await drag.up();
            await tester.pumpAndSettle();
          },
        );
      }
    }
  }
}

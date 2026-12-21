import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/scrollBehaviorOverride.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/styleSettings.dart';
import 'package:budget/widgets/themeStyleSettings.dart';
import 'package:budget/widgets/wavyProgress.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

/// Fills [stored] the way getUserSettings does: migrations first, then the
/// defaults for missing keys.
Future<Map<String, dynamic>> loadLikeTheApp(Map<String, dynamic> stored) async {
  Map<String, dynamic> defaults = await getDefaultPreferences();
  Map<String, dynamic> settings = {...stored};
  defaults.forEach((key, value) {
    settings = attemptToMigrateCyclePreferences(settings, key);
    if (settings[key] == null) settings[key] = value;
  });
  return settings;
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  group('Net Total Style', () {
    test('new settings start colourful', () async {
      expect(colorfulTotals(await loadLikeTheApp({})), isTrue);
    });

    test('older settings keep the look of their two switches', () async {
      Map<String, dynamic> plain = await loadLikeTheApp({
        "netTotalsColorful": false,
        "accountColorfulAmountsWithArrows": false,
      });
      expect(netTotalStyleOf(plain), NetTotalStyle.simple);
      Map<String, dynamic> arrows = await loadLikeTheApp({
        "accountColorfulAmountsWithArrows": true,
      });
      expect(netTotalStyleOf(arrows), NetTotalStyle.colorful);
    });

    test('a stored style wins over the old switches', () async {
      Map<String, dynamic> settings = await loadLikeTheApp({
        "amountTotalsStyle": NetTotalStyle.simple.index,
        "netTotalsColorful": true,
      });
      expect(colorfulTotals(settings), isFalse);
    });

    test('an unknown value reads as colourful', () {
      expect(netTotalStyleOf({"amountTotalsStyle": 5}), NetTotalStyle.colorful);
      // A Cashew backup set to Colorful stores 1, and Simple is 0.
      expect(netTotalStyleOf({"amountTotalsStyle": 1}), NetTotalStyle.colorful);
      expect(netTotalStyleOf({"amountTotalsStyle": 0}), NetTotalStyle.simple);
    });
  });

  test('progress bar, scroll and left-handed readers', () {
    expect(progressBarStyleOf({}), ProgressBarStyle.simple);
    expect(
      progressBarStyleOf({"linearProgressBarStyle": 1}),
      ProgressBarStyle.wavy,
    );
    expect(scrollBehaviorOf({}), ScrollBehaviorStyle.platform);
    expect(
      scrollBehaviorOf({"scrollBehavior": "odd"}),
      ScrollBehaviorStyle.platform,
    );
    for (ScrollBehaviorStyle style in ScrollBehaviorStyle.values) {
      expect(
        scrollBehaviorOf({"scrollBehavior": scrollBehaviorValue(style)}),
        style,
      );
    }
    expect(flippedNavigationBar({}), isFalse);
    expect(flippedNavigationBar({"leftHandedNavbar": true}), isTrue);
    expect(flippedNavigationBar({"leftHandedTabBar": true}), isTrue);
    expect(leftHandedActionButton({"leftHandedFAB": true}), isTrue);
  });

  test('font scale stays readable', () {
    expect(fontScaleOf({}), 1);
    expect(fontScaleOf({"fontScale": 1.25}), 1.25);
    expect(fontScaleOf({"fontScale": 3}), 2);
    expect(fontScaleOf({"fontScale": 0.1}), 0.5);
    expect(fontScaleOf({"fontScale": "big"}), 1);
  });

  test('the Text Size slider runs from 60% to 150% in 5% steps, as in Cashew', () {
    expect(minFontScale, 0.6);
    expect(maxFontScale, 1.5);
    expect(((maxFontScale - minFontScale) / 0.05).round(), 18);
  });

  group('Text Size keeps the system curve', () {
    // Doubles 14 px body text but makes a 30 px title only 1.5 times as big,
    // as Android 14 does at its largest font size.
    final TextScaler androidLargest = _CurvedScaler({14.0: 28.0, 30.0: 45.0});

    test('it multiplies what the system gives each size', () {
      TextScaler scaler =
          withTextSize(MediaQueryData(textScaler: androidLargest), 0.9)
              .textScaler;
      expect(scaler.scale(14), closeTo(25.2, 1e-9));
      expect(scaler.scale(30), closeTo(40.5, 1e-9));
    });

    test('at 100% it leaves the system scaler alone', () {
      MediaQueryData data = MediaQueryData(textScaler: androidLargest);
      expect(identical(withTextSize(data, 1), data), isTrue);
    });

    test('equal settings give equal scalers, so the MediaQuery stays quiet', () {
      MediaQueryData data = MediaQueryData(textScaler: androidLargest);
      expect(withTextSize(data, 1.2), withTextSize(data, 1.2));
      expect(withTextSize(data, 1.2) == withTextSize(data, 1.25), isFalse);
    });
  });

  testWidgets('the scroll behaviour follows the setting', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      Builder(
        builder: (c) {
          context = c;
          return SizedBox();
        },
      ),
    );
    await loadTestSettings({"scrollBehavior": "bounce"});
    ScrollBehaviorOverride bounce = ScrollBehaviorOverride();
    expect(bounce.getScrollPhysics(context), isA<BouncingScrollPhysics>());
    await loadTestSettings({"scrollBehavior": "simple"});
    ScrollBehaviorOverride simple = ScrollBehaviorOverride();
    expect(simple.getScrollPhysics(context), isA<ClampingScrollPhysics>());
    expect(simple.shouldNotify(bounce), isTrue);
    expect(ScrollBehaviorOverride().shouldNotify(simple), isFalse);
  });

  testWidgets('wavy bars clip the fill; simple bars do not', (tester) async {
    await loadTestSettings();
    await tester.pumpWidget(
      cashcavalTestApp(
        Column(
          children: [
            ProgressStyleClip(
              style: ProgressBarStyle.simple,
              child: SizedBox(height: 10),
            ),
          ],
        ),
      ),
    );
    expect(find.byType(ClipPath), findsNothing);
    await tester.pumpWidget(
      cashcavalTestApp(
        Column(
          children: [
            ProgressStyleClip(
              style: ProgressBarStyle.wavy,
              child: SizedBox(height: 10),
            ),
          ],
        ),
      ),
    );
    expect(find.byType(ClipPath), findsOneWidget);
  });

  testWidgets('the left-handed sheet writes the button and both bar keys', (
    tester,
  ) async {
    await loadTestSettings();
    await tester.pumpWidget(cashcavalTestApp(LeftHandedAccessSettings()));
    await tester.tap(find.text("main-action-button"));
    await tester.pumpAndSettle();
    expect(appStateSettings["leftHandedFAB"], isTrue);
    await tester.tap(find.text("flip-navigation-bar"));
    await tester.pumpAndSettle();
    expect(appStateSettings["leftHandedNavbar"], isTrue);
    expect(appStateSettings["leftHandedTabBar"], isTrue);
  });
}

/// A text scaler that maps given font sizes to fixed results, and other sizes
/// by the factor at 1 px, like a non-linear system scaler.
class _CurvedScaler extends TextScaler {
  const _CurvedScaler(this.sizes);

  final Map<double, double> sizes;

  @override
  double scale(double fontSize) => sizes[fontSize] ?? fontSize * 2;

  @override
  double get textScaleFactor => 2;
}

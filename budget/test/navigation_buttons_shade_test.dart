import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:budget/colors.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/bottomButtonBar.dart';
import 'package:budget/widgets/bottomNavBar.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

const double threeButtons = 48;
const double gestures = 24;

final Finder shade = find.byKey(const ValueKey("navigation-buttons-shade"));

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  setUp(loadTestSettings);

  void setScreen(WidgetTester tester, {double systemBar = threeButtons}) {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    tester.view.viewPadding = FakeViewPadding(top: 24, bottom: systemBar);
    tester.view.padding = FakeViewPadding(top: 24, bottom: systemBar);
    addTearDown(tester.view.reset);
  }

  // The keyboard takes the bottom padding away, and the view keeps its own.
  void openKeyboard(WidgetTester tester, double height) {
    tester.view.viewInsets = FakeViewPadding(bottom: height);
    tester.view.padding = FakeViewPadding(
      top: 24,
      bottom: (threeButtons - height).clamp(0, threeButtons),
    );
  }

  const Key screen = ValueKey("screen");

  Future<void> pumpHome(
    WidgetTester tester,
    Widget home, {
    ThemeData? theme,
  }) async {
    await tester.pumpWidget(
      RepaintBoundary(
        key: screen,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme ?? getLightTheme(),
          home: home,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  // Black blocks in place of text, so that a pixel shows what lies behind the buttons.
  List<Widget> blackRows() => [
    for (int i = 0; i < 40; i++)
      Container(height: 50, color: const Color(0xFF000000)),
  ];

  Widget page({Widget? staticOverlay, bool resize = false}) => PageFramework(
    title: "Page",
    dragDownToDismiss: true,
    resizeToAvoidBottomInset: resize,
    staticOverlay: staticOverlay,
    listWidgets: blackRows(),
  );

  // Returns the colour on the screen at `position`.
  Future<Color> colorAt(WidgetTester tester, Offset position) async {
    RenderRepaintBoundary boundary = tester.renderObject(find.byKey(screen));
    late Color color;
    await tester.runAsync(() async {
      ui.Image image = await boundary.toImage();
      ByteDataView bytes = ByteDataView((await image.toByteData())!);
      color = bytes.at(position.dx.toInt(), position.dy.toInt(), image.width);
      image.dispose();
    });
    return color;
  }

  double contrast(Color a, Color b) {
    double x = a.computeLuminance() + 0.05, y = b.computeLuminance() + 0.05;
    return x > y ? x / y : y / x;
  }

  for (Brightness brightness in Brightness.values) {
    testWidgets(
      'content behind the navigation buttons fades into the page, ${brightness.name} theme',
      (tester) async {
        setScreen(tester);
        ThemeData theme = brightness == Brightness.light
            ? getLightTheme()
            : getDarkTheme();
        Color text = theme.colorScheme.onSurface;
        await pumpHome(
          tester,
          PageFramework(
            title: "Page",
            listWidgets: [
              for (int i = 0; i < 40; i++) Container(height: 50, color: text),
            ],
          ),
          theme: theme,
        );
        expect(tester.getRect(shade), const Rect.fromLTRB(0, 752, 360, 800));
        expect(await colorAt(tester, const Offset(180, 740)), text);
        // Even solid text colour leaves the system's icons readable.
        Color icons =
            theme
                    .appBarTheme
                    .systemOverlayStyle!
                    .systemNavigationBarIconBrightness ==
                Brightness.dark
            ? Colors.black
            : Colors.white;
        Color behind = await colorAt(tester, const Offset(180, 776));
        expect(contrast(behind, icons), greaterThan(7));
      },
    );
  }

  testWidgets('gesture navigation gets no shade', (tester) async {
    setScreen(tester, systemBar: gestures);
    await pumpHome(tester, page());
    expect(shade, findsNothing);
    expect(
      await colorAt(tester, const Offset(180, 790)),
      const Color(0xFF000000),
    );
  });

  testWidgets('full-width buttons keep their own colour over the shade', (
    tester,
  ) async {
    Widget bar(Key key) => BottomButtonBar(
      main: BottomButton(key: key, label: "Save", onTap: () {}),
    );
    Future<Color> underSystemBar(double systemBar, Widget home) async {
      setScreen(tester, systemBar: systemBar);
      await pumpHome(tester, home);
      return colorAt(tester, const Offset(180, 776));
    }

    // The same button on a page without PageFramework.
    Color alone = await underSystemBar(
      threeButtons,
      Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: bar(const ValueKey("alone")),
        ),
      ),
    );
    Color onPage = await underSystemBar(
      threeButtons,
      page(
        staticOverlay: Align(
          alignment: Alignment.bottomCenter,
          child: bar(const ValueKey("on-page")),
        ),
      ),
    );
    expect(shade, findsOneWidget);
    expect(onPage, alone);
  });

  testWidgets(
    'the bottom bar needs no shade, and a floating one gets it below',
    (tester) async {
      setScreen(tester);
      for (bool floating in [false, true]) {
        await loadTestSettings({"androidFloatingTabBar": floating});
        await pumpHome(
          tester,
          NavigationBarScaffold(
            key: ValueKey(floating),
            body: page(),
            bottomNavigationBar: floating
                ? const FloatingNavigationBarCard(
                    child: SizedBox(
                      height: navigationBarHeight,
                      key: Key("bar"),
                    ),
                  )
                : const SizedBox(
                    height: navigationBarHeight + threeButtons,
                    key: Key("bar"),
                  ),
          ),
        );
        if (!floating) {
          expect(shade, findsNothing);
        } else {
          Rect area = tester.getRect(shade);
          expect(area, const Rect.fromLTRB(0, 752, 360, 800));
          expect(
            tester.getRect(find.byKey(const Key("bar"))).bottom,
            lessThan(area.top),
          );
        }
      }
    },
  );

  testWidgets('the keyboard leaves no shade above it', (tester) async {
    setScreen(tester);
    for (bool resize in [false, true]) {
      await pumpHome(tester, page(resize: resize));
      expect(shade, findsOneWidget);
      openKeyboard(tester, 300);
      await tester.pumpAndSettle();
      expect(shade, findsNothing, reason: "resize: $resize");
      openKeyboard(tester, 0);
      await tester.pumpAndSettle();
      expect(shade, findsOneWidget, reason: "resize: $resize");
    }
  });

  group('a sheet', () {
    late BuildContext context;

    Future<void> open(
      WidgetTester tester,
      Widget child, {
      Widget Function(BuildContext)? footer,
    }) async {
      await pumpHome(
        tester,
        Scaffold(
          body: Builder(
            builder: (c) {
              context = c;
              return const SizedBox.expand();
            },
          ),
        ),
      );
      openBottomSheet(context, child, footer: footer);
      await tester.pumpAndSettle();
    }

    Widget longContent() => PopupFramework(
      title: "Sheet",
      child: Column(children: blackRows()),
    );

    testWidgets('fades its content behind the navigation buttons', (
      tester,
    ) async {
      setScreen(tester);
      await open(tester, longContent());
      // At the bottom of the screen while the sheet is partly open, and once it is dragged up.
      for (int i = 0; i < 2; i++) {
        expect(tester.getRect(shade), const Rect.fromLTRB(0, 752, 360, 800));
        Color behind = await colorAt(tester, const Offset(180, 776));
        expect(contrast(behind, Colors.black), greaterThan(7));
        await tester.drag(find.text("Sheet"), const Offset(0, -500));
        await tester.pumpAndSettle();
      }
      expect(tester.getRect(find.byType(PopupFramework)).top, lessThan(30));

      openKeyboard(tester, 300);
      await tester.pumpAndSettle();
      expect(shade, findsNothing);
    });

    testWidgets('has no shade with gesture navigation', (tester) async {
      setScreen(tester, systemBar: gestures);
      await open(tester, longContent());
      expect(shade, findsNothing);
    });

    testWidgets('with a footer of its own needs none', (tester) async {
      setScreen(tester);
      await open(
        tester,
        longContent(),
        footer: (context) => const SizedBox(height: 100),
      );
      expect(shade, findsNothing);
    });

    testWidgets('is as high with the shade as its content', (tester) async {
      setScreen(tester);
      await open(
        tester,
        const SizedBox(
          width: double.infinity,
          height: 200,
          key: Key("content"),
        ),
      );
      expect(
        tester.getRect(find.byKey(const Key("content"))),
        const Rect.fromLTRB(0, 600, 360, 800),
      );
    });
  });
}

// Reads colours from the raw pixels of an image.
class ByteDataView {
  const ByteDataView(this.data);

  final ByteData data;

  Color at(int x, int y, int width) {
    int rgba = data.getUint32((y * width + x) * 4);
    return Color(((rgba & 0xFF) << 24) | (rgba >> 8));
  }
}

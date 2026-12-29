import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/aboutPage.dart';
import 'package:budget/pages/onBoardingPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/logging.dart';
import 'package:budget/widgets/developerCredit.dart';
import 'package:budget/widgets/showChangelog.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/text_baseline.dart';
import 'helpers/widget_harness.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await loadTestSettings();
  });

  testWidgets('the About card lists its rows in order', (tester) async {
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      cashcavalTestApp(AboutLinks(containerColor: Colors.white)),
    );
    List<String> rows = [
      "app-is-open-source",
      "guide-and-faq",
      "feedback",
      "changelog",
      "view-app-intro",
      "privacy-policy",
      "view-licenses-and-legalese",
      "debug-logging",
    ];
    for (String row in rows) {
      expect(find.text(row), findsOneWidget, reason: row);
    }
    for (int i = 0; i < rows.length - 1; i++) {
      expect(
        tester.getTopLeft(find.text(rows[i])).dy,
        lessThan(tester.getTopLeft(find.text(rows[i + 1])).dy),
        reason: rows[i] + " before " + rows[i + 1],
      );
    }
  });

  testWidgets('Licenses shows Cashcaval, its version and the disclaimers', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: getLightTheme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => openLicensesPage(context),
            child: Text("open"),
          ),
        ),
      ),
    );
    await tester.tap(find.text("open"));
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text("Cashcaval"), findsWidgets);
    expect(find.text(getVersionString()), findsWidgets);
    expect(find.text(cashcavalLegalese()), findsOneWidget);
    expect(cashcavalLegalese(), "legalese-license\n\nlegalese-exchange-rates");
  });

  testWidgets('Debug Logging has the switch and keeps logs on the device', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(theme: getLightTheme(), home: LogPage()),
    );
    for (int i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text("Debug-logging"), findsWidgets);
    expect(find.text("enable-logging"), findsOneWidget);
    expect(find.text("debug-logging-description"), findsOneWidget);
  });

  group('onboarding', () {
    late FinanceDatabase db;
    setUp(() {
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
    });
    tearDown(() => db.close());

    Future<void> pumpOnboarding(
      WidgetTester tester, {
      required bool fromAbout,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: getLightTheme(),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => OnBoardingPage(
                    popNavigationWhenDone: fromAbout,
                    showPreviewDemoButton: false,
                  ),
                ),
              ),
              child: Text("open"),
            ),
          ),
        ),
      );
      await tester.tap(find.text("open"));
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('opened from About, it has a close button', (tester) async {
      await pumpOnboarding(tester, fromAbout: true);
      expect(find.byType(OnBoardingPage), findsOneWidget);
      await tester.tap(find.byKey(ValueKey("onboarding-close")));
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(OnBoardingPage), findsNothing);
      expect(find.text("open"), findsOneWidget);
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('on first launch, it has no close button', (tester) async {
      await pumpOnboarding(tester, fromAbout: false);
      expect(find.byType(OnBoardingPage), findsOneWidget);
      expect(find.byKey(ValueKey("onboarding-close")), findsNothing);
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 2));
    });
  });

  // Stays last: the translations it loads remain for the tests after it, and those above look for keys.
  group('development team', () {
    setUpAll(loadAppFonts);

    // Returns the card that holds `name`: the smallest tappable area around it.
    Finder cardOf(String name) => find.ancestor(of: find.text(name), matching: find.byType(Tappable)).first;

    // Returns the texts of the card that holds `name`, from top to bottom.
    List<String> textsOf(WidgetTester tester, String name) => tester
        .widgetList<TextFont>(find.descendant(of: cardOf(name), matching: find.byType(TextFont)))
        .map((text) => text.text)
        .toList();

    const Map<String, (String, String, String)> roles = {
      "en": ("Project Lead", "Full Stack Developer", "Based on Cashew by"),
      "ro": ("Lider de proiect", "Dezvoltator full stack", "Bazat pe Cashew, creat de"),
    };
    for (var MapEntry(key: language, value: (lead, developer, basedOn)) in roles.entries) {
      for (double scale in [1.0, 1.5]) {
        testWidgets('credits both projects in $language at text scale $scale', (tester) async {
          phoneScreen(tester, width: 360, height: 3000);
          await pumpExternalApp(tester, AboutPage(), textScale: scale, locale: Locale(language));
          expect(tester.takeException(), isNull);

          expect(textsOf(tester, "Cristi"), [
            lead,
            "Cristi",
            "cashcaval@cvjd.me",
            "github.com/axnsan12/Cashcaval",
            developer,
            "Claude",
          ]);
          expect(textsOf(tester, "James"), [basedOn, "James", "github.com/jameskokoska/Cashew"]);

          for (String name in ["Cristi", "James"]) {
            Rect card = tester.getRect(cardOf(name));
            Finder texts = find.descendant(of: cardOf(name), matching: find.byType(RichText));
            for (int i = 0; i < texts.evaluate().length; i++) {
              expect(tester.renderObject<RenderParagraph>(texts.at(i)).didExceedMaxLines, isFalse);
              Rect text = tester.getRect(texts.at(i));
              expect(text.left, greaterThanOrEqualTo(card.left));
              expect(text.right, lessThanOrEqualTo(card.right));
            }
          }

          // The mascot stands on the name's baseline, as high as its capitals. The two are centered
          // together in the card.
          Rect mascot = tester.getRect(find.byType(ClaudeMascot));
          Rect name = tester.getRect(find.text("Claude"));
          expect(mascot.right, lessThan(name.left));
          expect(mascot.height, closeTo(29 * 0.705 * scale, 5));
          double capMiddle = drawnBaseline(tester, find.text("Claude")) - 29 * 0.705 * scale / 2;
          expect(mascot.center.dy, closeTo(capMiddle, 0.1));
          expect((mascot.left + name.right) / 2, closeTo(tester.getCenter(cardOf("Claude")).dx, 0.1));
        });
      }
    }

    testWidgets('each card opens its repository', (tester) async {
      const MethodChannel launcher = MethodChannel("plugins.flutter.io/url_launcher");
      List<String> opened = [];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(launcher, (call) async {
        if (call.method == "launch") opened.add((call.arguments as Map)["url"] as String);
        return true;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(launcher, null));
      phoneScreen(tester, width: 360, height: 3000);
      await pumpExternalApp(tester, AboutPage());
      for (String name in ["Cristi", "Claude", "James"]) {
        await tester.tap(find.text(name));
        await tester.pump(const Duration(seconds: 1));
      }
      expect(opened, [
        "https://github.com/axnsan12/Cashcaval",
        "https://github.com/axnsan12/Cashcaval",
        "https://github.com/jameskokoska/Cashew",
      ]);
    });

    for (double pixelRatio in [1.0, 2.625, 3.0]) {
      testWidgets('the mascot is sharp at $pixelRatio pixels per dp', (tester) async {
        tester.view.devicePixelRatio = pixelRatio;
        addTearDown(tester.view.reset);
        for (double height in [2.0, 20.3, 33.0]) {
          await tester.pumpWidget(Center(child: ClaudeMascot(height: height)));
          Size size = tester.getSize(find.byType(ClaudeMascot));
          double cell = size.height * pixelRatio / ClaudeMascot.rows;
          expect(cell, greaterThan(0.99));
          expect(cell, closeTo(cell.roundToDouble(), 0.001));
          expect(size.width / size.height, closeTo(1.6, 0.001));
        }
      });
    }
  });
}

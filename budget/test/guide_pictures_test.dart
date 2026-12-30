import 'dart:convert';
import 'dart:io';

import 'package:budget/colors.dart';
import 'package:budget/pages/moveFromCashewPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/guidePictures/cashewExportPicture.dart';
import 'package:budget/widgets/guidePictures/guidePictureParts.dart';
import 'package:budget/widgets/guidePictures/restrictedSettingsPicture.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// The drawn pictures of the guides: they fit a narrow phone at large text in both themes and
// languages, highlight the thing to tap, and tell a screen reader what it is.

Map<String, dynamic> strings(String language) => jsonDecode(
    File("assets/translations/generated/$language.json").readAsStringSync());

class LanguageStrings extends AssetLoader {
  const LanguageStrings();

  @override
  Future<Map<String, dynamic>?> load(String path, Locale locale) async =>
      strings(locale.languageCode);
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() async {
    await loadTestSettings();
  });

  Future<void> pump(
    WidgetTester tester,
    Widget home, {
    String language = "en",
    Brightness theme = Brightness.light,
    double textScale = 1,
    double height = 2400,
  }) async {
    tester.view.physicalSize = Size(360, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(EasyLocalization(
      supportedLocales: const [Locale("en"), Locale("ro")],
      startLocale: Locale(language),
      fallbackLocale: const Locale("en"),
      saveLocale: false,
      path: "unused",
      assetLoader: const LanguageStrings(),
      child: Builder(
        builder: (context) => MaterialApp(
          theme: theme == Brightness.light ? getLightTheme() : getDarkTheme(),
          localizationsDelegates: context.localizationDelegates,
          supportedLocales: context.supportedLocales,
          locale: context.locale,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: home,
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
  }

  // A picture in the space that a card of a 360 dp wide page leaves it.
  Widget inCard(Widget picture) => Scaffold(
        body: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 34),
            child: picture,
          ),
        ),
      );

  void expectNoTextCutOff(WidgetTester tester, Finder picture) {
    for (Element element in find
        .descendant(of: picture, matching: find.byType(RichText))
        .evaluate()) {
      RenderParagraph paragraph = element.renderObject as RenderParagraph;
      expect(paragraph.didExceedMaxLines, isFalse,
          reason: paragraph.text.toPlainText());
    }
  }

  for (String language in ["en", "ro"]) {
    for (Brightness theme in Brightness.values) {
      for (double textScale in [1.0, 1.3, 1.6]) {
        String variant = "$language, ${theme.name}, text scale $textScale";

        testWidgets('the Cashew export picture fits the guide ($variant)',
            (tester) async {
          await pump(tester,
              MoveFromCashewPage(onStartWithoutImporting: () {}),
              language: language, theme: theme, textScale: textScale);
          expect(tester.takeException(), isNull);
          Finder picture = find.byType(CashewExportPicture);
          expect(picture, findsOneWidget);
          expectNoTextCutOff(tester, picture);

          // The picture belongs to step 2: below its text and above step 3.
          Rect box = tester.getRect(picture);
          Map<String, dynamic> texts = strings(language);
          expect(
              box.top,
              greaterThanOrEqualTo(tester
                  .getRect(find.text(texts["move-from-cashew-step-2"]))
                  .bottom));
          expect(
              box.bottom,
              lessThanOrEqualTo(tester
                  .getRect(find.text(texts["move-from-cashew-step-3"]))
                  .top));
          expect(box.right, lessThanOrEqualTo(360 - 25));

          // Only the row of the data file is highlighted.
          List<GuideRow> rows = tester
              .widgetList<GuideRow>(find.byType(GuideRow))
              .where((row) => row.highlighted)
              .toList();
          expect(rows.map((row) => row.label),
              [texts["cashew-export-data-file"]]);
          expect(find.byType(GuideHighlight), findsOneWidget);
        });

        testWidgets('the restricted settings picture fits a card ($variant)',
            (tester) async {
          await pump(tester, inCard(const RestrictedSettingsPicture()),
              language: language, theme: theme, textScale: textScale);
          expect(tester.takeException(), isNull);
          expectNoTextCutOff(tester, find.byType(RestrictedSettingsPicture));
          Rect dots = tester.getRect(
              find.byKey(const ValueKey("guide-restricted-settings-dots")));
          Rect target = tester.getRect(
              find.byKey(const ValueKey("guide-restricted-settings-target")));
          Rect frame = tester.getRect(find.byType(GuidePhoneFrame));
          // The menu hangs under the dots, and its entry is the highlighted one.
          expect(target.top, greaterThan(dots.bottom));
          expect(dots.center.dx, inInclusiveRange(target.left, target.right));
          expect(frame.contains(target.topLeft), isTrue);
          expect(frame.contains(target.bottomRight), isTrue);
          expect(
              find.descendant(
                of: find.byType(GuideHighlight),
                matching: find.text(strings(
                    language)["android-allow-restricted-settings"]),
              ),
              findsOneWidget);
        });
      }
    }
  }

  testWidgets('a screen reader hears what to tap and none of the drawn rows',
      (tester) async {
    SemanticsHandle handle = tester.ensureSemantics();
    Map<String, dynamic> texts = strings("en");
    await pump(
      tester,
      inCard(const Column(
          children: [CashewExportPicture(), RestrictedSettingsPicture()])),
    );
    for (String key in [
      "guide-cashew-export-picture",
      "guide-restricted-settings-picture",
    ]) {
      SemanticsNode node =
          tester.getSemantics(find.bySemanticsLabel(texts[key] as String));
      expect(node, isSemantics(label: texts[key], isImage: true, isButton: false));
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isFalse);
      expect(node.childrenCount, 0);
    }
    for (String key in ["cashew-export-csv", "cashew-import-data-file", "android-app-info"]) {
      expect(find.text(texts[key]), findsOneWidget);
      expect(find.bySemanticsLabel(texts[key] as String), findsNothing);
    }
    handle.dispose();
  });

  testWidgets('the pictures have nothing to tap', (tester) async {
    await pump(
      tester,
      inCard(const Column(
          children: [CashewExportPicture(), RestrictedSettingsPicture()])),
    );
    for (Type type in [CashewExportPicture, RestrictedSettingsPicture]) {
      for (Type tap in [Tappable, InkWell, GestureDetector]) {
        expect(
            find.descendant(of: find.byType(type), matching: find.byType(tap)),
            findsNothing);
      }
    }
  });
}

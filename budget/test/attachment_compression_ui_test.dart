import 'package:budget/colors.dart';
import 'package:budget/struct/attachmentCompression.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/addAttachmentSheet.dart';
import 'package:budget/widgets/attachmentCompressionWidgets.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

const double phoneWidth = 360;
const List<double> textScales = [1.0, 1.3];

Future<void> settle(WidgetTester tester) async {
  for (int i = 0; i < 6; i++) {
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 200));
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

  setUp(() => avifEncodingAvailable = () async => true);
  tearDown(() => avifEncodingAvailable = deviceEncodesAvif);

  // Pumps a 360 dp wide page at `textScale` with `body`, settings loaded from `settings`.
  Future<void> pumpPage(
    WidgetTester tester,
    Widget body, {
    double textScale = 1.0,
    Map<String, dynamic> settings = const {},
  }) async {
    await loadTestSettings(settings);
    tester.view.physicalSize = const Size(phoneWidth, 800);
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
        builder: (context) => MaterialApp(
          navigatorKey: navigatorKey,
          theme: getLightTheme(),
          localizationsDelegates: context.localizationDelegates,
          supportedLocales: context.supportedLocales,
          locale: context.locale,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(body: body),
        ),
      ),
    ));
    await settle(tester);
  }

  // Opens the Add attachment sheet and returns a getter for what it popped.
  Future<AttachmentChoice? Function()> openSheet(WidgetTester tester,
      {double textScale = 1.0, Map<String, dynamic> settings = const {}}) async {
    AttachmentChoice? popped;
    await pumpPage(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            dynamic result = await openBottomSheet(context, AddAttachmentSheet());
            popped = result is AttachmentChoice ? result : null;
          },
          child: const Text("open"),
        ),
      ),
      textScale: textScale,
      settings: settings,
    );
    await tester.tap(find.text("open"));
    await settle(tester);
    return () => popped;
  }

  bool ticked(WidgetTester tester) =>
      tester.widget<Checkbox>(find.byType(Checkbox)).value == true;

  group('Add attachment sheet', () {
    testWidgets('the Compress box starts ticked from the setting and goes in the choice',
        (tester) async {
      AttachmentChoice? Function() popped = await openSheet(tester);
      expect(ticked(tester), isTrue);
      expect(
          find.text(
              "Shorter side up to 1080 px, AVIF, without location data. Other files are attached as they are."),
          findsOneWidget);

      await tester.tap(find.byKey(const ValueKey("attachment-source-gallery")));
      await settle(tester);
      expect(popped()!.source, AttachmentSource.gallery);
      expect(popped()!.compress, isTrue);
    });

    testWidgets('starts unticked when the setting is off, and the box changes this upload only',
        (tester) async {
      AttachmentChoice? Function() popped = await openSheet(tester,
          settings: {attachmentCompressSetting: false});
      expect(ticked(tester), isFalse);

      await tester.tap(find.text("Compress photos"));
      await settle(tester);
      expect(ticked(tester), isTrue);
      expect(appStateSettings[attachmentCompressSetting], isFalse);

      await tester.tap(find.byKey(const ValueKey("attachment-source-file")));
      await settle(tester);
      expect(popped()!.source, AttachmentSource.file);
      expect(popped()!.compress, isTrue);
    });

    testWidgets('names JPEG where the device can\'t encode AVIF', (tester) async {
      avifEncodingAvailable = () async => false;
      await openSheet(tester, settings: {attachmentCompressMaxSideSetting: 1440});
      expect(find.textContaining("Shorter side up to 1440 px, JPEG"),
          findsOneWidget);
    });

    for (double scale in textScales) {
      testWidgets('fits a 360 dp screen at text scale $scale', (tester) async {
        await openSheet(tester, textScale: scale);
        expect(tester.takeException(), isNull);

        Rect box = tester.getRect(find.byType(Checkbox));
        Rect label = tester.getRect(find.text("Compress photos"));
        Rect summary =
            tester.getRect(find.byKey(const ValueKey("compress-photos-summary")));
        Rect camera = tester
            .getRect(find.byKey(const ValueKey("attachment-source-camera")));
        // The box sits before the text, centred on the label and summary together.
        expect(box.right, lessThan(label.left));
        expect((box.center.dy - (label.top + summary.bottom) / 2).abs(),
            lessThan(2));
        // The summary wraps inside the screen and ends above the first button.
        expect(summary.right, lessThanOrEqualTo(phoneWidth));
        expect(summary.bottom, lessThanOrEqualTo(camera.top));
        for (String key in ["camera", "gallery", "file"]) {
          Rect button =
              tester.getRect(find.byKey(ValueKey("attachment-source-" + key)));
          expect(button.left, greaterThanOrEqualTo(0));
          expect(button.right, lessThanOrEqualTo(phoneWidth));
        }
      });
    }
  });

  group('Photo Compression settings', () {
    testWidgets('the row sums up the settings, and the sheet changes them',
        (tester) async {
      await pumpPage(tester, ListView(children: [PhotoCompressionSetting()]));
      expect(find.text("Compress by default, 1080p AVIF"), findsOneWidget);

      await tester.tap(find.text("Photo Compression"));
      await settle(tester);
      expect(find.text("Compress by Default"), findsOneWidget);
      expect(find.text("Photo Size"), findsOneWidget);
      expect(find.text("Photo Format"), findsOneWidget);
      expect(
          find.text(
              "AVIF files are about half the size of JPEG. The web app and Android 11 and older save JPEG instead."),
          findsOneWidget);

      await tester.tap(find.text("Compress by Default"));
      await settle(tester);
      expect(appStateSettings[attachmentCompressSetting], isFalse);

      await tester.tap(find.text("Photo Size"));
      await settle(tester);
      await tester.tap(find.text("1440p").last);
      await settle(tester);
      expect(appStateSettings[attachmentCompressMaxSideSetting], 1440);

      await tester.tap(find.text("Photo Format"));
      await settle(tester);
      await tester.tap(find.text("JPEG").last);
      await settle(tester);
      expect(appStateSettings[attachmentCompressFormatSetting], "jpeg");

      await tester.tapAt(const Offset(phoneWidth / 2, 20));
      await settle(tester);
      expect(find.text("Not compressed by default, 1440p JPEG"), findsOneWidget);
    });

    for (double scale in textScales) {
      testWidgets('fit a 360 dp screen at text scale $scale', (tester) async {
        await pumpPage(tester, ListView(children: [PhotoCompressionSetting()]),
            textScale: scale);
        expect(tester.takeException(), isNull);
        expect(tester.getRect(find.text("Compress by default, 1080p AVIF")).right,
            lessThanOrEqualTo(phoneWidth));

        await tester.tap(find.text("Photo Compression"));
        await settle(tester);
        expect(tester.takeException(), isNull);
        for (String key in ["compress-by-default", "photo-size", "photo-format"]) {
          Rect row = tester.getRect(find.byKey(ValueKey(key)));
          expect(row.left, greaterThanOrEqualTo(0), reason: key);
          expect(row.right, lessThanOrEqualTo(phoneWidth), reason: key);
        }
        // The values stay on screen beside their titles.
        for (String value in ["1080p", "AVIF"]) {
          Rect rect = tester.getRect(find.text(value).last);
          expect(rect.right, lessThanOrEqualTo(phoneWidth), reason: value);
        }
        Rect description = tester.getRect(find.text(
            "AVIF files are about half the size of JPEG. The web app and Android 11 and older save JPEG instead."));
        expect(description.right, lessThanOrEqualTo(phoneWidth));
      });
    }
  });
}

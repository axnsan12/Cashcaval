import 'dart:convert';

import 'package:budget/functions.dart' show PlatformOS, debugPlatform;
import 'package:budget/pages/aboutPage.dart';
import 'package:budget/pages/morePageTiles.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/diagnostics/diagnosticsBundle.dart' show DiagnosticsEnvironment;
import 'package:budget/struct/feedback.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/feedbackSheet.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/selectCategoryImage.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

const DiagnosticsEnvironment _environment =
    DiagnosticsEnvironment(appVersion: "7.4.0", buildNumber: "70400", platform: "android");

void main() {
  const MethodChannel launcher = MethodChannel("plugins.flutter.io/url_launcher");
  late List<Uri> opened;
  late List<String> copied;
  // Whether the device has an app for the link.
  late bool hasApp;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() async {
    await loadTestSettings();
    debugPlatform = PlatformOS.isAndroid;
    opened = [];
    copied = [];
    hasApp = true;
    TestDefaultBinaryMessenger messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(launcher, (call) async {
      if (call.method == "launch") {
        if (!hasApp) throw PlatformException(code: "ACTIVITY_NOT_FOUND");
        opened.add(Uri.parse((call.arguments as Map)["url"] as String));
      }
      return true;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == "Clipboard.setData") copied.add((call.arguments as Map)["text"] as String);
      return null;
    });
  });

  tearDown(() {
    debugPlatform = null;
    TestDefaultBinaryMessenger messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(launcher, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  group('the drafts', () {
    test('the email holds the address, the subject, the version and the platform, and nothing else', () {
      Uri uri = feedbackMailUri(environment: _environment);
      expect(uri.scheme, "mailto");
      expect(uri.path, "cashcaval@cvjd.me");
      expect(uri.queryParameters, {
        "subject": "Cashcaval feedback",
        "body": "\r\n\r\nApp version: 7.4.0+70400\r\nPlatform: android\r\n\r\n",
      });
      // An email app shows a plus sign as it is, so a space can't be one.
      expect(uri.query, contains("Cashcaval%20feedback"));
    });

    test('the issue holds the version and the platform, and leaves the title to the user', () {
      Uri uri = feedbackIssueUri(environment: _environment);
      expect(uri.replace(query: "").toString(), "https://github.com/axnsan12/Cashcaval/issues/new?");
      expect(uri.queryParameters, {"body": "\n\nApp version: 7.4.0+70400\nPlatform: android\n\n"});
    });
  });

  group('the sheet', () {
    Future<void> open(WidgetTester tester, {double textScale = 1, Locale locale = const Locale("en")}) async {
      phoneScreen(tester, width: 360, height: 800);
      await pumpExternalApp(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => openBottomSheet(context, const FeedbackSheet(), fullSnap: true),
              child: const Text("open"),
            ),
          ),
        ),
        textScale: textScale,
        locale: locale,
      );
      await tester.tap(find.text("open"));
      await settle(tester);
    }

    const Map<String, List<String>> texts = {
      "en": [
        "Feedback",
        "Send by Email",
        "cashcaval@cvjd.me",
        "Open an Issue on GitHub",
        "Public · needs a GitHub account",
        "FAQ, Guides, and Help",
      ],
      "ro": [
        "Feedback",
        "Trimite prin e-mail",
        "cashcaval@cvjd.me",
        "Deschide un tichet pe GitHub",
        "Public · necesită un cont GitHub",
        "Întrebări frecvente, ghiduri și ajutor",
      ],
    };
    for (var MapEntry(key: language, value: lines) in texts.entries) {
      for (double scale in [1.0, 1.5]) {
        testWidgets('shows both ways in full in $language at text scale $scale', (tester) async {
          await open(tester, textScale: scale, locale: Locale(language));
          expect(tester.takeException(), isNull);
          double above = 0;
          for (String line in lines) {
            Finder text = find.descendant(of: find.byType(FeedbackSheet), matching: find.text(line));
            expect(text, findsOneWidget, reason: line);
            Rect rect = tester.getRect(text);
            expect(rect.left, greaterThanOrEqualTo(0), reason: line);
            expect(rect.right, lessThanOrEqualTo(360), reason: line);
            expect(rect.top, greaterThan(above), reason: line);
            above = rect.top;
            Finder paragraph = find.descendant(of: text, matching: find.byType(RichText));
            expect(tester.renderObject<RenderParagraph>(paragraph).didExceedMaxLines, isFalse, reason: line);
          }
          // The whole sheet is on the screen, down to the link to the FAQ.
          expect(tester.getRect(find.byKey(const ValueKey("feedback-faq"))).bottom, lessThanOrEqualTo(800));
          expect(find.byType(TextField), findsNothing);
        });
      }
    }

    testWidgets('Send by Email opens the draft and closes the sheet', (tester) async {
      await open(tester);
      await tester.tap(find.text("Send by Email"));
      await settle(tester);
      expect(opened.single.scheme, "mailto");
      expect(opened.single.path, "cashcaval@cvjd.me");
      expect(opened.single.queryParameters["subject"], "Cashcaval feedback");
      expect(find.byType(FeedbackSheet), findsNothing);
      expect(copied, isEmpty);
    });

    testWidgets('without an email app, it says so and keeps the address on the screen', (tester) async {
      hasApp = false;
      await open(tester);
      await tester.tap(find.text("Send by Email"));
      await settle(tester);
      expect(find.text("Couldn't Open an Email App"), findsOneWidget);
      expect(find.text("cashcaval@cvjd.me"), findsOneWidget);
      await dismissSnackbars(tester);
    });

    testWidgets('on the web, the address stays, because a browser may not open an email app', (tester) async {
      debugPlatform = PlatformOS.web;
      await open(tester);
      await tester.tap(find.text("Send by Email"));
      await settle(tester);
      expect(opened.single.scheme, "mailto");
      expect(find.text("cashcaval@cvjd.me"), findsOneWidget);
    });

    testWidgets('the copy button copies the address and opens nothing', (tester) async {
      await open(tester);
      await tester.tap(find.byKey(const ValueKey("feedback-copy-address")));
      await settle(tester);
      expect(copied, ["cashcaval@cvjd.me"]);
      expect(opened, isEmpty);
      await dismissSnackbars(tester);
    });

    testWidgets('Open an Issue on GitHub opens a new issue and closes the sheet', (tester) async {
      await open(tester);
      await tester.tap(find.text("Open an Issue on GitHub"));
      await settle(tester);
      expect(opened.single.host, "github.com");
      expect(opened.single.path, "/axnsan12/Cashcaval/issues/new");
      expect(find.byType(FeedbackSheet), findsNothing);
    });

    testWidgets('the link to the FAQ goes with its setting', (tester) async {
      await open(tester);
      await tester.tap(find.byKey(const ValueKey("feedback-faq")));
      await settle(tester);
      expect(opened.single.toString(), "https://cashcaval.cvjd.me/faq.html");

      await tester.pumpWidget(Container());
      appStateSettings["showFAQAndHelpLink"] = false;
      await open(tester);
      expect(find.text("Send by Email"), findsOneWidget);
      expect(find.byKey(const ValueKey("feedback-faq")), findsNothing);
    });
  });

  group('the sheet opens', () {
    testWidgets('from About', (tester) async {
      phoneScreen(tester, width: 360);
      await pumpExternalApp(tester, const Scaffold(body: AboutLinks(containerColor: Colors.white)));
      await tester.tap(find.text("Feedback"));
      await settle(tester);
      expect(find.byType(FeedbackSheet), findsOneWidget);
    });

    testWidgets('from the More page', (tester) async {
      phoneScreen(tester, width: 360);
      await pumpExternalApp(
        tester,
        Scaffold(body: Builder(builder: (context) => morePageEntryTile(context, "morePageFeedback"))),
      );
      await tester.tap(find.text("Feedback"));
      await settle(tester);
      expect(find.byType(FeedbackSheet), findsOneWidget);
    });

    testWidgets('from Suggest Icon, with a title and an email subject of its own', (tester) async {
      phoneScreen(tester, width: 360);
      await pumpExternalApp(tester, const Scaffold(body: SuggestIcon()));
      await tester.tap(find.byType(SuggestIcon));
      await settle(tester);
      expect(find.text("Suggest Icon"), findsOneWidget);
      await tester.tap(find.text("Send by Email"));
      await settle(tester);
      expect(opened.single.queryParameters["subject"], "Cashcaval icon suggestion");
    });
  });

  test('settings that hold the answers to an older feedback form still load', () async {
    Map<String, dynamic> stored = {
      "username": "Robin",
      "submittedFeedback": true,
      "openedStoreRating": true,
      "dismissedStoreRating": false,
    };
    await global.sharedPreferences.setString("userSettings", json.encode(stored));
    addTearDown(() => global.sharedPreferences.remove("userSettings"));
    Map<String, dynamic> loaded = await getUserSettings();
    expect(loaded["username"], "Robin");
    expect(loaded["showFAQAndHelpLink"], isTrue);
  });
}

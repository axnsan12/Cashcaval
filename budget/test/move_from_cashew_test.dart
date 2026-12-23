import 'dart:typed_data';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/moveFromCashewPage.dart';
import 'package:budget/pages/onBoardingPage.dart';
import 'package:budget/struct/cashewApp.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/importDB.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  setUp(() async {
    await loadTestSettings();
  });

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  void phoneSize(WidgetTester tester) {
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  group('the guide', () {
    testWidgets('shows the three steps and their buttons', (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(MaterialApp(
        theme: getLightTheme(),
        home: MoveFromCashewPage(onStartWithoutImporting: () {}),
      ));
      for (String text in [
        "move-from-cashew-title",
        "move-from-cashew-description",
        "move-from-cashew-step-1",
        "move-from-cashew-step-2",
        "move-from-cashew-step-3",
        "move-from-cashew-note",
        "open-cashew",
        "choose-cashew-file",
        "start-without-importing",
      ]) {
        expect(find.text(text), findsOneWidget, reason: text);
      }
      for (int step = 1; step <= 3; step++) {
        expect(find.text(step.toString()), findsOneWidget);
      }
      expect(
        tester.getTopLeft(find.text("move-from-cashew-step-1")).dy,
        lessThan(tester.getTopLeft(find.text("move-from-cashew-step-2")).dy),
      );
      expect(
        tester.getTopLeft(find.text("move-from-cashew-step-2")).dy,
        lessThan(tester.getTopLeft(find.text("move-from-cashew-step-3")).dy),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('each button runs its own callback', (tester) async {
      phoneSize(tester);
      List<String> calls = [];
      BuildContext? chooseContext;
      await tester.pumpWidget(MaterialApp(
        theme: getLightTheme(),
        home: MoveFromCashewPage(
          onStartWithoutImporting: () => calls.add("start"),
          onOpenCashew: () async => calls.add("open"),
          onChooseFile: (context) async {
            chooseContext = context;
            calls.add("choose");
          },
        ),
      ));
      await tester.tap(find.byKey(ValueKey("open-cashew")));
      await settle(tester);
      expect(calls, ["open"]);
      await tester.ensureVisible(find.byKey(ValueKey("choose-cashew-file")));
      await tester.pump();
      await tester.tap(find.byKey(ValueKey("choose-cashew-file")));
      await settle(tester);
      expect(calls, ["open", "choose"]);
      expect(chooseContext?.mounted, isTrue);
      await tester.ensureVisible(find.byKey(ValueKey("start-without-importing")));
      await tester.pump();
      await tester.tap(find.byKey(ValueKey("start-without-importing")));
      await settle(tester);
      expect(calls, ["open", "choose", "start"]);
    });
  });

  // Shows the first-start page with Cashcaval's English strings: the welcome pages read the locale.
  Future<void> pumpFirstStart(WidgetTester tester) async {
    await tester.pumpWidget(EasyLocalization(
      supportedLocales: [Locale("en")],
      startLocale: Locale("en"),
      fallbackLocale: Locale("en"),
      saveLocale: false,
      path: "unused",
      assetLoader: const EnglishTranslations(),
      child: Builder(
        builder: (context) => MaterialApp(
          theme: getLightTheme(),
          localizationsDelegates: context.localizationDelegates,
          supportedLocales: context.supportedLocales,
          locale: context.locale,
          home: FirstStartPage(),
        ),
      ),
    ));
    await settle(tester);
  }

  group('the first start', () {
    late FinanceDatabase db;
    setUp(() {
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
    });
    tearDown(() async {
      showMoveFromCashewGuide = false;
      await db.close();
    });

    testWidgets('shows the guide next to Cashew, then the welcome pages',
        (tester) async {
      phoneSize(tester);
      showMoveFromCashewGuide = true;
      await pumpFirstStart(tester);
      expect(find.byType(MoveFromCashewPage), findsOneWidget);
      expect(find.byType(OnBoardingPage), findsNothing);
      await tester.ensureVisible(find.byKey(ValueKey("start-without-importing")));
      await tester.pump();
      await tester.tap(find.byKey(ValueKey("start-without-importing")));
      await settle(tester);
      expect(find.byType(MoveFromCashewPage), findsNothing);
      expect(find.byType(OnBoardingPage), findsOneWidget);
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('shows the welcome pages without Cashew', (tester) async {
      phoneSize(tester);
      await pumpFirstStart(tester);
      expect(find.byType(MoveFromCashewPage), findsNothing);
      expect(find.byType(OnBoardingPage), findsOneWidget);
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 2));
    });
  });

  group('the Cashew channel', () {
    List<String> calls = [];
    Object? Function(String method) answer = (_) => null;

    setUp(() {
      calls = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(cashewAppChannel, (call) async {
        calls.add(call.method);
        return answer(call.method);
      });
    });
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(cashewAppChannel, null);
    });

    test('the guide shows on Android before onboarding with Cashew installed',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      answer = (_) => true;
      expect(await shouldShowMoveFromCashewGuide({"hasOnboarded": false}),
          isTrue);
      answer = (_) => false;
      expect(await shouldShowMoveFromCashewGuide({"hasOnboarded": false}),
          isFalse);
      expect(calls, ["isCashewInstalled", "isCashewInstalled"]);
    });

    test('the guide never shows after onboarding or off Android', () async {
      answer = (_) => true;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(await shouldShowMoveFromCashewGuide({"hasOnboarded": true}),
          isFalse);
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(await shouldShowMoveFromCashewGuide({"hasOnboarded": false}),
          isFalse);
      expect(calls, isEmpty);
    });

    test('Open Cashew asks Android to open it', () async {
      answer = (_) => true;
      expect(await openCashewApp(), isTrue);
      answer = (_) => false;
      expect(await openCashewApp(), isFalse);
      expect(calls, ["openCashew", "openCashew"]);
    });

    test('the Downloads picker returns the picked file, or null', () async {
      Uint8List bytes = Uint8List.fromList([1, 2, 3]);
      answer = (_) => {"name": "cashew-2026-12-21.sql", "bytes": bytes};
      PickedDatabaseFile? picked = await pickCashewFileFromDownloads();
      expect(picked?.name, "cashew-2026-12-21.sql");
      expect(picked?.bytes, bytes);
      answer = (_) => null;
      expect(await pickCashewFileFromDownloads(), isNull);
      expect(calls, ["pickFromDownloads", "pickFromDownloads"]);
    });
  });
}


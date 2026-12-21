import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/aboutPage.dart';
import 'package:budget/pages/onBoardingPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/logging.dart';
import 'package:budget/widgets/cashcavalChangelog.dart';
import 'package:budget/widgets/showChangelog.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
      "delete-all-data",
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

  testWidgets('the changelog shows the version and one card per feature', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(cashcavalTestApp(CashcavalChangelogSheet()));
    expect(find.text("Changelog"), findsOneWidget);
    expect(find.text(getVersionString()), findsOneWidget);
    expect(find.text("view-detailed-changelog"), findsNothing);
    expect(find.text("changelog-compared-with-cashew"), findsOneWidget);
    for (CashcavalChange change in cashcavalChanges) {
      expect(
        find.text(change.titleKey),
        findsOneWidget,
        reason: change.titleKey,
      );
      expect(
        find.text(change.descriptionKey),
        findsOneWidget,
        reason: change.descriptionKey,
      );
      expect(find.byIcon(change.icon), findsOneWidget, reason: change.titleKey);
    }
  });

  test('every changelog entry has its own title and description', () {
    Set<String> keys = {
      for (CashcavalChange change in cashcavalChanges) ...[
        change.titleKey,
        change.descriptionKey,
      ],
    };
    expect(keys.length, cashcavalChanges.length * 2);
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
}

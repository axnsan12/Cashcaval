import 'dart:io';

import 'package:budget/colors.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/cashcavalChangelog.dart';
import 'package:budget/widgets/showChangelog.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

/// Every card of the app's changelog.
List<CashcavalChange> allChanges() => [
      ...nextVersionChanges,
      for (CashcavalRelease release in cashcavalReleases) ...release.changes,
      ...cashcavalChanges,
    ];

/// Turns "7.1.0" into 70100, as the build number does.
int versionOrder(String version) {
  List<int> parts = version.split(".").map(int.parse).toList();
  return parts[0] * 10000 + parts[1] * 100 + parts[2];
}

/// Pumps [sheet] with the app's English texts.
Future<void> pumpChangelogInEnglish(WidgetTester tester, Widget sheet) async {
  await tester.pumpWidget(EasyLocalization(
    supportedLocales: const [Locale("en")],
    path: "unused",
    assetLoader: const EnglishTranslations(),
    fallbackLocale: const Locale("en"),
    child: Builder(
      builder: (context) => MaterialApp(
        theme: getLightTheme(),
        localizationsDelegates: context.localizationDelegates,
        supportedLocales: context.supportedLocales,
        locale: context.locale,
        home: Scaffold(body: SingleChildScrollView(child: sheet)),
      ),
    ),
  ));
  await tester.pumpAndSettle();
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

  testWidgets('the changelog shows the version and one card per feature', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpChangelogInEnglish(tester, CashcavalChangelogSheet());
    expect(find.text("Changelog"), findsOneWidget);
    expect(find.text(getVersionString()), findsOneWidget);
    expect(find.text("View Detailed Changelog"), findsNothing);
    for (CashcavalChange change in allChanges()) {
      for (String key in [change.titleKey, change.descriptionKey]) {
        expect(key.tr(), isNot(key), reason: key + " has a text");
        expect(find.text(key.tr()), findsOneWidget, reason: key);
      }
      expect(find.byIcon(change.icon), findsWidgets, reason: change.titleKey);
    }
  });

  for (double textScale in [1.0, 1.5]) {
    testWidgets(
        'the changelog lists the next version, then the releases, at text scale $textScale',
        (tester) async {
      tester.view.physicalSize = const Size(360, 4000);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpChangelogInEnglish(
        tester,
        CashcavalChangelogSheet(
          nextChanges: [
            CashcavalChange("Next card", "Not released yet", Icons.add),
          ],
          releases: [
            CashcavalRelease("7.2.0", [
              CashcavalChange("Newer card", "In 7.2.0", Icons.star),
            ]),
            CashcavalRelease("7.1.1", [
              CashcavalChange("Older card", "In 7.1.1", Icons.bolt),
            ]),
          ],
          changes: [
            CashcavalChange("First card", "In 7.1.0", Icons.flag),
          ],
        ),
      );
      List<String> inOrder = [
        "Next Version",
        "Next card",
        "7.2.0",
        "Newer card",
        "7.1.1",
        "Older card",
        "7.1.0 and Earlier",
        "What Cashcaval adds and changes compared with Cashew 6.8.4",
        "First card",
      ];
      for (int i = 0; i < inOrder.length; i++) {
        expect(find.text(inOrder[i]), findsOneWidget, reason: inOrder[i]);
        if (i == 0) continue;
        expect(
          tester.getBottomLeft(find.text(inOrder[i - 1])).dy,
          lessThanOrEqualTo(tester.getTopLeft(find.text(inOrder[i])).dy),
          reason: inOrder[i - 1] + " above " + inOrder[i],
        );
      }
      // The section titles share the start edge.
      expect(
        {
          for (String title in ["Next Version", "7.2.0", "7.1.0 and Earlier"])
            tester.getTopLeft(find.text(title)).dx,
        },
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the changelog has no next version section without changes', (
    tester,
  ) async {
    await pumpChangelogInEnglish(
      tester,
      CashcavalChangelogSheet(nextChanges: [], releases: []),
    );
    expect(find.text("7.1.0 and Earlier"), findsOneWidget);
    expect(find.text("Next Version"), findsNothing);
  });

  test('every changelog entry has its own title and description', () {
    List<CashcavalChange> changes = allChanges();
    Set<String> keys = {
      for (CashcavalChange change in changes) ...[
        change.titleKey,
        change.descriptionKey,
      ],
    };
    expect(keys.length, changes.length * 2);
  });

  test('the changelog sections run from the app version down to 7.1.0', () {
    String pubspec = File("pubspec.yaml").readAsStringSync();
    String appVersion = RegExp(
      r"^version: *([\d.]+)",
      multiLine: true,
    ).firstMatch(pubspec)!.group(1)!;
    int previous = versionOrder(appVersion) + 1;
    for (CashcavalRelease release in cashcavalReleases) {
      expect(versionOrder(release.version), lessThan(previous),
          reason: release.version);
      expect(release.changes, isNotEmpty, reason: release.version);
      previous = versionOrder(release.version);
    }
    expect(versionOrder(cashewComparisonVersion), lessThan(previous));
  });
}

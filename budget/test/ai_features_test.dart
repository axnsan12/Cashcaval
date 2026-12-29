import 'package:budget/database/tables.dart';
import 'package:budget/pages/aiSettingsPage.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/external/aiSuggestionStore.dart';
import 'package:budget/struct/external/reconcilePairs.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/aiFeatureGate.dart';
import 'package:budget/widgets/receiptScanFlow.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes/memory_secret_store.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart';

// The switches of the AI features (docs/features/ai-providers.md §5.8): what is on at first, what a button does while its
// feature is off, and when the buttons go. Data and the key are invented.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(setUpStatementTests);

  late MemorySecretStore secrets;

  setUp(() async {
    await loadTestSettings({aiFeaturesSetting: {}});
    linkedAiProviders = {};
    secrets = MemorySecretStore();
    secretStore = secrets;
    aiSuggestionStore = AiSuggestionStore(storage: MemorySuggestionStorage());
  });

  void addKey() => secrets.values[geminiApiKeySecret] = "fake-key";

  // Shows a button of `feature` that counts how often its action runs.
  Future<List<bool>> pumpButton(WidgetTester tester, AiFeature feature, {double textScale = 1}) async {
    List<bool> answers = [];
    await pumpAndPush(
      tester,
      Scaffold(
        body: AiFeatureBuilder(
          feature: feature,
          builder: (context, shown) => !shown
              ? const Text("hidden")
              : TextButton(
                  key: const ValueKey("feature-button"),
                  onPressed: () async => answers.add(await checkAiFeature(context, feature)),
                  child: const Text("use"),
                ),
        ),
      ),
      textScale: textScale,
      size: const Size(360, 1800),
    );
    return answers;
  }

  test('every feature starts off, with its buttons there', () async {
    addKey();
    await loadLinkedAiProviders();
    for (AiFeature feature in AiFeature.values) {
      expect(isAiFeatureOn(feature), isFalse);
      expect(showsAiFeature(feature), isTrue);
    }
    await setAiFeature(AiFeature.appScan, true);
    await setAiFeature(AiFeature.reconcile, false);
    expect([for (AiFeature f in AiFeature.values) isAiFeatureOn(f)], [false, false, true, false, false]);
    expect([for (AiFeature f in AiFeature.values) showsAiFeature(f)], [true, true, true, false, true]);
  });

  test('without a key, a feature is off, and it is on again with one', () async {
    await setAiFeature(AiFeature.reconcile, true);
    expect(isAiFeatureOn(AiFeature.reconcile), isFalse);
    expect(showsAiFeature(AiFeature.reconcile), isTrue);
    await saveGeminiKey("fake-key");
    expect(isAiFeatureOn(AiFeature.reconcile), isTrue);
    await saveGeminiKey(null);
    expect(isAiFeatureOn(AiFeature.reconcile), isFalse);
  });

  test('a restored backup keeps the switches of the device', () {
    Map<String, dynamic> restored = settingsAfterRestore({
      aiFeaturesSetting: {"reconcile": true},
    }, {
      aiFeaturesSetting: {"receiptScan": true},
    });
    expect(restored[aiFeaturesSetting], {"reconcile": true});
    expect(deviceSettingsKeys, contains(aiFeaturesSetting));
  });

  // The category suggestions run by themselves and have no buttons.
  for (AiFeature feature in AiFeature.values.where((f) => f != AiFeature.categorySuggestions)) {
    testWidgets('${feature.name}: a button explains the feature, and can hide itself', (tester) async {
      await tester.runAsync(loadAppFonts);
      List<bool> answers = await pumpButton(tester, feature);
      await tapKey(tester, "feature-button");
      expect(find.textContaining("Add your AI key in the AI settings"), findsOneWidget);
      expect(find.text("Open AI Settings"), findsOneWidget);

      // A tap outside changes nothing.
      await tester.tapAt(const Offset(5, 5));
      await settleLong(tester);
      expect(answers, [false]);
      expect(find.byKey(const ValueKey("feature-button")), findsOneWidget);

      await tapKey(tester, "feature-button");
      await tester.tap(find.text("Don't show again"));
      await settleLong(tester);
      expect(answers, [false, false]);
      expect(find.text("hidden"), findsOneWidget);
      expect(showsAiFeature(feature), isFalse);

      // The switch brings the button back.
      addKey();
      await setAiFeature(feature, true);
      await settleLong(tester);
      await tapKey(tester, "feature-button");
      expect(answers, [false, false, true]);
      expect(tester.takeException(), isNull);
    });
  }

  for (double scale in [1.0, 1.5]) {
    testWidgets('the settings turn the feature on, and the button goes on, at text scale $scale', (tester) async {
      await tester.runAsync(loadAppFonts);
      addKey();
      List<bool> answers = await pumpButton(tester, AiFeature.reconcile, textScale: scale);
      await tapKey(tester, "feature-button");
      expect(find.textContaining("Turn it on in the AI settings"), findsOneWidget);
      await tester.tap(find.text("Open AI Settings"));
      await settleLong(tester);
      expect(find.byType(AiSettingsPage), findsOneWidget);
      expect(find.byKey(const ValueKey("ai-features-need-key")), findsNothing);
      for (AiFeature feature in AiFeature.values) {
        await tester.ensureVisible(find.byKey(ValueKey("ai-feature-" + feature.name)));
        await settleLong(tester, rounds: 2);
        Rect row = tester.getRect(find.byKey(ValueKey("ai-feature-" + feature.name)));
        expect(row.left, greaterThanOrEqualTo(0));
        expect(row.right, lessThanOrEqualTo(360));
      }
      await tapKey(tester, "ai-feature-reconcile");
      expect(isAiFeatureOn(AiFeature.reconcile), isTrue);
      Navigator.of(tester.element(find.byType(AiSettingsPage))).pop();
      await settleLong(tester);
      expect(answers, [true]);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('without a key, the switches are off and locked', (tester) async {
    await setAiFeature(AiFeature.reconcile, true);
    await pumpAndPush(tester, const AiSettingsPage(), size: const Size(360, 2400));
    expect(find.text("Off until you add a key."), findsOneWidget);
    Finder row = find.byKey(const ValueKey("ai-feature-receiptScan"));
    await tester.tap(row, warnIfMissed: false);
    await settleLong(tester);
    expect(appStateSettings[aiFeaturesSetting], {"reconcile": true}, reason: "the user's choice waits for a key");
    for (AiFeature feature in AiFeature.values) {
      expect(
          tester
              .widget<Opacity>(find
                  .ancestor(of: find.byKey(ValueKey("ai-feature-" + feature.name)), matching: find.byType(Opacity))
                  .first)
              .opacity,
          0.5);
    }
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('the Scan Receipt sheet says that AI reads the photos, at text scale $scale', (tester) async {
      await tester.runAsync(loadAppFonts);
      addKey();
      await pumpAndRun(tester, (context) async {
        await pickReceiptPhotos(context);
      }, textScale: scale, size: const Size(360, 1400));
      Rect says = tester.getRect(find.byKey(const ValueKey("receipt-scan-ai")));
      expect(find.text("Scans with AI"), findsOneWidget);
      expect(says.bottom, lessThanOrEqualTo(tester.getRect(find.byKey(const ValueKey("receipt-source-gallery"))).top));
      expect(says.right, lessThanOrEqualTo(360));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('reconciliation that is off for good leaves the review queue without Ask AI and suggestions',
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await updateSettings(aiFeaturesSetting, {}, updateGlobalState: false);
    await dbWork(
        tester,
        () => f.notify([
              for (int i = 0; i < 7; i++) MatchingFixture.row(daysAgo(3 + i), -10.00 - i, "KIOSK $i"),
            ]));
    await pumpAndPush(tester, ReviewQueuePage(externalAccountPk: f.accountPk), size: const Size(400, 2400));
    ExternalTransaction row = await dbWork(tester, () => f.external("KIOSK 1"));
    await tapKey(tester, "review-ask-ai");
    expect(find.textContaining("You confirm each suggestion yourself."), findsOneWidget);
    await tester.tap(find.text("Don't show again"));
    await settleLong(tester);
    expect(find.byKey(const ValueKey("review-ask-ai")), findsNothing);

    // An answer from before stays on the device, and the page doesn't show it.
    await dbWork(
        tester,
        () => aiSuggestionStore.replacePending(f.accountPk, const [],
            ReconcileRun(
              at: DateTime.now(),
              bankRows: 7,
              cashcavalRows: 0,
              asked: 0,
              missing: const [],
              breakdown: const ReconcileBreakdown(
                duplicates: ReconcileShare(0, 0),
                wrongAccount: ReconcileShare(0, 0),
                missing: ReconcileShare(0, 0),
                extra: ReconcileShare(0, 0),
              ),
            )));
    await settleLong(tester);
    expect(find.byKey(const ValueKey("ai-suggestions-card")), findsNothing);

    await tapKey(tester, "review-segment-unmatched");
    await tapKey(tester, "review-unmatched-" + row.externalTransactionPk);
    expect(find.byKey(const ValueKey("review-action-ignore")), findsOneWidget);
    expect(find.byKey(const ValueKey("review-action-ask-gemini")), findsNothing);
    await tester.binding.handlePopRoute();
    await settleLong(tester);
    await setAiFeature(AiFeature.reconcile, true);
    await settleLong(tester);
    expect(find.byKey(const ValueKey("ai-suggestions-card")), findsOneWidget);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });
}

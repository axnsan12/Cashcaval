import 'package:budget/pages/settingsPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/initializeBiometrics.dart';
import 'package:budget/struct/settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  group('biometricLockMode', () {
    test('requireAuth decides whether the lock is on', () {
      expect(
        biometricLockMode({"requireAuth": false, "authType": 3}),
        BiometricLockMode.disabled,
      );
      expect(biometricLockMode({}), BiometricLockMode.disabled);
    });

    test('authType picks the mode; anything else locks on open', () {
      expect(
        biometricLockMode({"requireAuth": true}),
        BiometricLockMode.appOpened,
      );
      expect(
        biometricLockMode({"requireAuth": true, "authType": 0}),
        BiometricLockMode.appOpened,
      );
      expect(
        biometricLockMode({"requireAuth": true, "authType": 1}),
        BiometricLockMode.appOpened,
      );
      expect(
        biometricLockMode({"requireAuth": true, "authType": 2}),
        BiometricLockMode.afterOneMinute,
      );
      expect(
        biometricLockMode({"requireAuth": true, "authType": 3}),
        BiometricLockMode.afterFiveMinutes,
      );
      expect(
        biometricLockMode({"requireAuth": true, "authType": 9}),
        BiometricLockMode.appOpened,
      );
    });

    test('setBiometricLockMode writes both keys', () async {
      await loadTestSettings();
      await setBiometricLockMode(BiometricLockMode.afterFiveMinutes);
      expect(appStateSettings["requireAuth"], isTrue);
      expect(appStateSettings["authType"], 3);
      await setBiometricLockMode(BiometricLockMode.disabled);
      expect(appStateSettings["requireAuth"], isFalse);
      expect(biometricLockMode(appStateSettings), BiometricLockMode.disabled);
    });
  });

  group('shouldLockOnResume', () {
    DateTime left = DateTime(2026, 12, 14, 9, 0);

    test('locking on open never locks on return', () {
      expect(
        shouldLockOnResume(
          BiometricLockMode.appOpened,
          left,
          left.add(Duration(hours: 1)),
        ),
        isFalse,
      );
      expect(
        shouldLockOnResume(
          BiometricLockMode.disabled,
          left,
          left.add(Duration(hours: 1)),
        ),
        isFalse,
      );
    });

    test('the timed modes lock once the time away is reached', () {
      expect(
        shouldLockOnResume(
          BiometricLockMode.afterOneMinute,
          left,
          left.add(Duration(seconds: 59)),
        ),
        isFalse,
      );
      expect(
        shouldLockOnResume(
          BiometricLockMode.afterOneMinute,
          left,
          left.add(Duration(minutes: 1)),
        ),
        isTrue,
      );
      expect(
        shouldLockOnResume(
          BiometricLockMode.afterFiveMinutes,
          left,
          left.add(Duration(minutes: 4, seconds: 59)),
        ),
        isFalse,
      );
      expect(
        shouldLockOnResume(
          BiometricLockMode.afterFiveMinutes,
          left,
          left.add(Duration(minutes: 5)),
        ),
        isTrue,
      );
    });

    test('without a time of leaving nothing locks', () {
      expect(
        shouldLockOnResume(
          BiometricLockMode.afterOneMinute,
          null,
          DateTime.now(),
        ),
        isFalse,
      );
    });
  });

  testWidgets('the lock row shows the current mode', (tester) async {
    await loadTestSettings({"requireAuth": true, "authType": 2});
    await tester.pumpWidget(cashcavalTestApp(BiometricLockSetting()));
    expect(find.text("biometric-lock"), findsOneWidget);
    expect(find.text("lock-after-one-minute"), findsOneWidget);
  });

  testWidgets('the haptics sheet has a switch per interaction', (tester) async {
    await loadTestSettings();
    await tester.pumpWidget(cashcavalTestApp(HapticFeedbackSettings()));
    for (String label in [
      "haptics-number-pad",
      "haptics-saving",
      "haptics-changing-tabs",
      "haptics-closing-pages",
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    await tester.tap(find.text("haptics-saving"));
    await tester.pumpAndSettle();
    expect(appStateSettings["savingHapticFeedback"], isTrue);
    expect(appStateSettings["numberPadHapticFeedback"], isFalse);
    await tester.tap(find.text("haptics-closing-pages"));
    await tester.pumpAndSettle();
    expect(appStateSettings["closeNavigationHapticFeedback"], isTrue);
  });
}

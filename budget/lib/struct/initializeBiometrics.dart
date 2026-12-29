import 'package:animations/animations.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/newRowPrompt.dart' show newRowPrompts;
import 'package:budget/pages/sharedFiles/sharedFilesFlow.dart' show sharedFilesInbox;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/breathingAnimation.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:local_auth/local_auth.dart';

enum AuthResult {
  waiting,
  authenticated,
  unauthenticated,
  error,
  errorBackupRestoreLaunch,
}

bool authAvailable = false;

/// The Biometric Lock modes, in the order the sheet lists them. Every mode
/// except [disabled] locks the app when it starts; the last two also lock it
/// when the user comes back after being away for a while.
enum BiometricLockMode { disabled, appOpened, afterOneMinute, afterFiveMinutes }

/// Returns the lock mode stored in [settings]. `requireAuth` decides whether
/// the lock is on, and `authType` holds the mode's index. A missing or unknown
/// `authType` with the lock on means [BiometricLockMode.appOpened].
BiometricLockMode biometricLockMode(Map<String, dynamic> settings) {
  if (settings["requireAuth"] != true) return BiometricLockMode.disabled;
  dynamic type = settings["authType"];
  if (type == BiometricLockMode.afterOneMinute.index)
    return BiometricLockMode.afterOneMinute;
  if (type == BiometricLockMode.afterFiveMinutes.index)
    return BiometricLockMode.afterFiveMinutes;
  return BiometricLockMode.appOpened;
}

/// Writes [mode] to `requireAuth` and `authType`.
Future<void> setBiometricLockMode(BiometricLockMode mode) async {
  await updateSettings("authType", mode.index, updateGlobalState: false);
  await updateSettings("requireAuth", mode != BiometricLockMode.disabled,
      updateGlobalState: false);
}

/// Returns how long the user can be away before [mode] locks the app again,
/// or null when it only locks on start.
Duration? lockAfterLeaving(BiometricLockMode mode) {
  switch (mode) {
    case BiometricLockMode.afterOneMinute:
      return Duration(minutes: 1);
    case BiometricLockMode.afterFiveMinutes:
      return Duration(minutes: 5);
    default:
      return null;
  }
}

/// Returns whether the app locks when it comes back at [now] after the user
/// left it at [leftAt].
bool shouldLockOnResume(
    BiometricLockMode mode, DateTime? leftAt, DateTime now) {
  Duration? after = lockAfterLeaving(mode);
  if (after == null || leftAt == null) return false;
  return now.difference(leftAt) >= after;
}

Future<AuthResult> checkBiometrics({
  bool checkAlways = false,
}) async {
  try {
    if (kIsWeb) {
      authAvailable = false;
      await updateSettings("requireAuth", false, updateGlobalState: false);
      return AuthResult.authenticated;
    }

    final LocalAuthentication auth = LocalAuthentication();
    authAvailable =
        await auth.isDeviceSupported() || await auth.canCheckBiometrics;

    final bool requireAuth =
        checkAlways || appStateSettings["requireAuth"] == true;
    if (requireAuth == false) return AuthResult.authenticated;

    await auth.stopAuthentication();

    if (authAvailable) {
      //bool biometricsOnly = (await auth.canCheckBiometrics);
      return (await auth.authenticate(
        localizedReason: "verify-identity".tr(),
        biometricOnly: false,
      ))
          ? AuthResult.authenticated
          : AuthResult.unauthenticated;
    }

    return isDatabaseImportedOnThisSession
        ? AuthResult.errorBackupRestoreLaunch
        : AuthResult.error;
  } catch (e) {
    return isDatabaseImportedOnThisSession
        ? AuthResult.errorBackupRestoreLaunch
        : AuthResult.error;
  }
}

/// Asks for the device's screen lock and returns whether the user confirmed it. The web app, and a device without a
/// screen lock, have nothing to ask and return true.
Future<bool> confirmScreenLock() async {
  if (screenLockForTesting != null) return screenLockForTesting!();
  if (kIsWeb) return true;
  try {
    // A device with a fingerprint sensor but no screen lock can check biometrics, and isn't supported.
    if (!await LocalAuthentication().isDeviceSupported()) return true;
  } catch (e) {
    print("The screen lock can't be asked for: $e");
    return true;
  }
  return await checkBiometrics(checkAlways: true) == AuthResult.authenticated;
}

/// Stands in for the device's screen lock in tests.
@visibleForTesting
Future<bool> Function()? screenLockForTesting;

// The last answer to the app lock, for code outside the widgets below.
AuthResult _lastAuthResult = AuthResult.waiting;

// Whether the lock screen covers the app.
bool get appIsLocked =>
    appStateSettings["requireAuth"] == true &&
    _lastAuthResult != AuthResult.authenticated;

class InitializeBiometrics extends StatefulWidget {
  final Widget child;
  const InitializeBiometrics({required this.child, super.key});

  @override
  State<InitializeBiometrics> createState() => _InitializeBiometricsState();
}

class _InitializeBiometricsState extends State<InitializeBiometrics>
    with WidgetsBindingObserver {
  AuthResult authResult = AuthResult.waiting;
  // Becomes true after the first successful check. The app below is built
  // from then on and stays mounted while a later lock covers it.
  bool unlockedOnce = false;
  // Set while the system prompt is open, so the prompt itself never counts
  // as leaving the app.
  bool authenticating = false;
  DateTime? leftAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future.delayed(Duration.zero, () async {
      _biometricCheck();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      if (authenticating == false) leftAt ??= DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      DateTime? left = leftAt;
      leftAt = null;
      if (authResult == AuthResult.authenticated &&
          shouldLockOnResume(
              biometricLockMode(appStateSettings), left, DateTime.now())) {
        setState(() {
          authResult = _lastAuthResult = AuthResult.waiting;
        });
        _biometricCheck();
      }
    }
  }

  _biometricCheck() async {
    authenticating = true;
    AuthResult result = await checkBiometrics();
    authenticating = false;
    if (!mounted) return;
    setState(() {
      authResult = _lastAuthResult = result;
      if (result == AuthResult.authenticated) unlockedOnce = true;
    });
    if (authResult == AuthResult.errorBackupRestoreLaunch) {
      // Allow bypass on initial backup restore launch
      _biometricErrorPopup();
      setState(() {
        authResult = _lastAuthResult = AuthResult.authenticated;
        unlockedOnce = true;
      });
    }
    // Cashcaval: shared files and new bank rows wait for the unlock.
    if (authResult == AuthResult.authenticated) {
      sharedFilesInbox.schedule();
      newRowPrompts.schedule();
    }
  }

  _biometricErrorPopup() {
    // Wait so that we get a context on the navigatorKey
    // Since Initialize biometrics does not have access to Material navigator in the widget tree
    // because we want to keep the app fully locked
    Future.delayed(Duration(milliseconds: 500), () {
      openPopup(
        null,
        barrierDismissible: false,
        icon: appStateSettings["outlinedIcons"]
            ? Icons.warning_outlined
            : Icons.warning_rounded,
        title: "biometrics-error".tr(),
        description: "biometrics-error-description".tr(),
        onSubmitLabel: "ok".tr(),
        onSubmit: () {
          updateSettings("requireAuth", false, updateGlobalState: false);
          popRoute(null);
        },
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    bool lockOn = appStateSettings["requireAuth"] == true;
    bool locked = lockOn && authResult != AuthResult.authenticated;
    bool showApp = unlockedOnce || lockOn == false;
    Widget lockScreen = Scaffold(
      key: ValueKey(0),
      resizeToAvoidBottomInset: false,
      body: Tappable(
        onTap: () async {
          setState(() {
            authResult = AuthResult.waiting;
          });
          _biometricCheck();
        },
        child: Column(
          key: ValueKey(0),
          crossAxisAlignment: CrossAxisAlignment.center,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            BreathingWidget(
              child: Center(
                child: AnimatedSwitcher(
                  duration: Duration(milliseconds: 500),
                  switchInCurve: Curves.easeInOut,
                  switchOutCurve: Curves.easeInOut,
                  transitionBuilder:
                      (Widget child, Animation<double> animation) {
                    return FadeScaleTransition(
                        animation: animation, child: child);
                  },
                  child: authResult != AuthResult.waiting
                      ? Icon(
                          Icons.lock,
                          size: 50,
                          color: Theme.of(context).colorScheme.secondary,
                        )
                      : SizedBox.shrink(),
                ),
              ),
            ),
            AnimatedExpanded(
              expand: authResult == AuthResult.error ||
                  authResult == AuthResult.errorBackupRestoreLaunch,
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: 18, vertical: 20),
                child: TextFont(
                  text: "biometrics-error-description".tr() +
                      "\n" +
                      "please-check-your-system-settings".tr(),
                  textAlign: TextAlign.center,
                  maxLines: 5,
                  fontSize: 16,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    // The lock screen covers the app instead of replacing it, so a lock after
    // leaving keeps the open pages.
    return Stack(
      fit: StackFit.expand,
      children: [
        if (showApp) widget.child,
        AnimatedSwitcher(
          key: ValueKey("lock-screen"),
          duration: Duration(milliseconds: 500),
          switchInCurve: Curves.easeInOut,
          switchOutCurve: Curves.easeInOut,
          transitionBuilder: (Widget child, Animation<double> animation) {
            return FadeScaleTransition(animation: animation, child: child);
          },
          child: locked ? lockScreen : SizedBox.shrink(key: ValueKey(1)),
        ),
      ],
    );
  }
}

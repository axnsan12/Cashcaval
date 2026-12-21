import 'package:budget/colors.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// Google sign-in as Android's plugin reports it. The consent screen grants only the scopes in
// `ticked` and still answers with a token. A request without a prompt gets a token only when every
// scope it names was granted.
class FakeGoogleSignIn extends GoogleSignInPlatform {
  Set<String> ticked = {};
  Set<String> granted = {};
  int prompts = 0;

  void reset({required Set<String> ticked}) {
    this.ticked = ticked;
    granted = {};
    prompts = 0;
  }

  @override
  Future<void> init(InitParameters params) async {}

  @override
  Future<AuthenticationResults?>? attemptLightweightAuthentication(
          AttemptLightweightAuthenticationParameters params) async =>
      null;

  @override
  bool supportsAuthenticate() => true;

  @override
  Future<AuthenticationResults> authenticate(
          AuthenticateParameters params) async =>
      const AuthenticationResults(
        user: GoogleSignInUserData(
            email: "tester@example.com", id: "1", displayName: "Tester"),
        authenticationTokens: AuthenticationTokenData(idToken: null),
      );

  @override
  bool authorizationRequiresUserInteraction() => false;

  @override
  Future<ClientAuthorizationTokenData?> clientAuthorizationTokensForScopes(
      ClientAuthorizationTokensForScopesParameters params) async {
    List<String> scopes = params.request.scopes;
    if (!granted.containsAll(scopes)) {
      if (!params.request.promptIfUnauthorized) return null;
      prompts++;
      granted.addAll(scopes.where(ticked.contains));
    }
    return const ClientAuthorizationTokenData(accessToken: "token");
  }

  @override
  Future<ServerAuthorizationTokenData?> serverAuthorizationTokensForScopes(
          ServerAuthorizationTokensForScopesParameters params) async =>
      null;

  @override
  Future<void> signOut(SignOutParams params) async {}

  @override
  Future<void> disconnect(DisconnectParams params) async {}
}

// Shows an empty page with Cashcaval's English strings and the snackbar host.
Future<void> pumpSnackbarHost(WidgetTester tester) async {
  await tester.pumpWidget(EasyLocalization(
    supportedLocales: [Locale("en")],
    startLocale: Locale("en"),
    fallbackLocale: Locale("en"),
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
        builder: (context, child) =>
            Stack(children: [child!, GlobalSnackbar(key: snackbarKey)]),
        home: Scaffold(),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

// Runs a sign-in call outside the test's fake clock, where its settings writes complete. Returns its
// error, or null when it succeeds.
Future<Object?> errorOf(
    WidgetTester tester, Future<Object?> Function() call) async {
  Object? error;
  await tester.runAsync(() async {
    try {
      await call();
    } catch (e) {
      error = e;
    }
  });
  return error;
}

void main() {
  FakeGoogleSignIn google = FakeGoogleSignIn();
  List<String> baseScopes = [...googleBaseScopes];
  String driveFile = drive.DriveApi.driveFileScope;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    GoogleSignInPlatform.instance = google;
  });

  setUp(() async {
    await loadTestSettings({"hasSignedIn": false});
    await signOutGoogle();
  });

  testWidgets("signs in when the user ticks every Drive box", (tester) async {
    await pumpSnackbarHost(tester);
    google.reset(ticked: {...baseScopes});

    expect(await errorOf(tester, () => signInGoogle()), isNull);

    expect(googleUser?.email, "tester@example.com");
    expect(appStateSettings["hasSignedIn"], isTrue);
    expect(googleScopes, baseScopes);
    expect(google.prompts, 1);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets("refuses the sign-in when the user leaves Drive unticked",
      (tester) async {
    await pumpSnackbarHost(tester);
    google.reset(
        ticked: {...baseScopes}..remove(drive.DriveApi.driveAppdataScope));

    expect(await errorOf(tester, () => signInGoogle()), isNotNull);
    await tester.pump(const Duration(milliseconds: 500));

    expect(googleUser, isNull);
    expect(appStateSettings["hasSignedIn"], isFalse);
    expect(find.text("Google Drive Access Needed"), findsOneWidget);
    expect(find.textContaining("tick every box Google shows"), findsOneWidget);
    expect(find.text("Sign-in Error"), findsNothing);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets("keeps the sign-in when the user refuses access to their files",
      (tester) async {
    await pumpSnackbarHost(tester);
    google.reset(ticked: {...baseScopes});
    expect(await errorOf(tester, () => signInGoogle()), isNull);

    bool? granted = await tester
        .runAsync(() => ensureDriveFileAccess(interactive: true));
    expect(granted, isFalse);
    await tester.pump(const Duration(milliseconds: 500));

    expect(google.prompts, 2);
    expect(googleUser?.email, "tester@example.com");
    expect(appStateSettings["hasSignedIn"], isTrue);
    expect(googleScopes, baseScopes);
    expect(googleScopes, isNot(contains(driveFile)));
    expect(find.text("Google Drive Access Needed"), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets("adds access to the user's files when the user grants it",
      (tester) async {
    await pumpSnackbarHost(tester);
    google.reset(ticked: {...baseScopes, driveFile});
    expect(await errorOf(tester, () => signInGoogle()), isNull);

    bool? granted = await tester
        .runAsync(() => ensureDriveFileAccess(interactive: true));
    expect(granted, isTrue);

    expect(googleScopes, [...baseScopes, driveFile]);
    expect(appStateSettings["hasSignedIn"], isTrue);
    await tester.pump(const Duration(seconds: 10));
  });
}

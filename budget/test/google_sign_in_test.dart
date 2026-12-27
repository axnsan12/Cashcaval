import 'dart:async';
import 'dart:convert';

import 'package:budget/colors.dart';
import 'package:budget/pages/homePage/homePageBackupBanner.dart';
import 'package:budget/pages/storage/copyBackups.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// Google sign-in as Android's plugin reports it. The consent screen grants only the scopes in
// `ticked` and still answers with a token. A request without a prompt gets a token only when every
// scope it names was granted. `authentications` counts the calls that can show an account sheet, and
// `tokenRequests` every authorization request.
class FakeGoogleSignIn extends GoogleSignInPlatform {
  Set<String> ticked = {};
  Set<String> granted = {};
  int prompts = 0;
  int authentications = 0;
  int tokenRequests = 0;
  int clearedTokens = 0;
  String? lastEmail;
  // Makes a request fail with an error, as Google does for an account that it does not know and for a
  // passing failure alike.
  bool failWithError = false;
  // The account the user picks in the account chooser, or null when the user cancels it.
  String? picked = "tester@example.com";

  void reset({required Set<String> ticked}) {
    this.ticked = ticked;
    granted = {};
    prompts = 0;
    authentications = 0;
    tokenRequests = 0;
    clearedTokens = 0;
    lastEmail = null;
    failWithError = false;
    picked = "tester@example.com";
  }

  @override
  Future<void> clearAuthorizationToken(
      ClearAuthorizationTokenParams params) async {
    clearedTokens++;
  }

  @override
  Future<void> init(InitParameters params) async {}

  @override
  Future<AuthenticationResults?>? attemptLightweightAuthentication(
      AttemptLightweightAuthenticationParameters params) async {
    authentications++;
    return null;
  }

  @override
  bool supportsAuthenticate() => true;

  @override
  Future<AuthenticationResults> authenticate(
      AuthenticateParameters params) async {
    authentications++;
    String? email = picked;
    if (email == null) {
      throw const GoogleSignInException(
          code: GoogleSignInExceptionCode.canceled);
    }
    return AuthenticationResults(
      user: GoogleSignInUserData(
          email: email,
          id: email,
          displayName: email == "tester@example.com" ? "Tester" : "Other"),
      authenticationTokens: const AuthenticationTokenData(idToken: null),
    );
  }

  @override
  bool authorizationRequiresUserInteraction() => false;

  @override
  Future<ClientAuthorizationTokenData?> clientAuthorizationTokensForScopes(
      ClientAuthorizationTokensForScopesParameters params) async {
    List<String> scopes = params.request.scopes;
    tokenRequests++;
    lastEmail = params.request.email;
    if (failWithError) {
      throw const GoogleSignInException(
          code: GoogleSignInExceptionCode.unknownError,
          description: "Cannot find a matching credential.");
    }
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

// Shows a page with the Home banner, Cashcaval's English strings and the snackbar host.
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
        home: Scaffold(body: HomePageBackupBanner()),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

// Runs a call outside the test's fake clock, where a sign-in's settings writes complete. A snackbar
// that the call shows stays on the screen: its timer runs on the real clock, so it would otherwise
// hide the snackbar at a moment that depends on how fast the test runs.
Future<T?> runReal<T>(WidgetTester tester, Future<T> Function() call) async {
  T? result = await tester.runAsync(call);
  GlobalSnackbarState? snackbar = snackbarKey.currentState;
  snackbar?.currentTimeout?.cancel();
  snackbar?.currentQueue.clear();
  return result;
}

// Taps a widget that starts a sign-in which nothing awaits, and waits until that sign-in failed.
// Returns the errors that nothing caught; the app's guarded zone takes them.
Future<List<Object>> tapFailingSignIn(WidgetTester tester, Finder finder) async {
  List<Object> uncaught = [];
  await runReal(tester, () async {
    runZonedGuarded(() => tester.tap(finder),
        (error, stackTrace) => uncaught.add(error));
    await waitUntil(() => snackbarKey.currentState!.currentQueue.isNotEmpty);
    // The sign-in shows its snackbar first and then writes the settings, all in the test's own isolate.
    await pumpEventQueue();
  });
  return uncaught;
}

// Runs a sign-in call as runReal does. Returns its error, or null when it succeeds.
Future<Object?> errorOf(
    WidgetTester tester, Future<Object?> Function() call) async {
  Object? error;
  await runReal(tester, () async {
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
    entireAppLoaded = false;
    googleConnectionCheck = () async => true;
    googleUserInfoRequest = (accessToken) async => http.Response("", 404);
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

  testWidgets("a cancelled first sign-in stays signed out", (tester) async {
    await pumpSnackbarHost(tester);
    google.reset(ticked: {...baseScopes});
    google.picked = null;

    expect(await errorOf(tester, () => signInGoogle()), isNotNull);
    await tester.pump(const Duration(milliseconds: 500));

    expect(googleUser, isNull);
    expect(appStateSettings["hasSignedIn"], isFalse);
    expect(appStateSettings["currentUserEmail"], "");
    expect(appStateSettings["googleSignInNeeded"], isFalse);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets("keeps the sign-in when the user refuses access to their files",
      (tester) async {
    await pumpSnackbarHost(tester);
    google.reset(ticked: {...baseScopes});
    expect(await errorOf(tester, () => signInGoogle()), isNull);

    bool? granted = await runReal(
        tester, () => ensureDriveFileAccess(interactive: true));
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

    bool? granted = await runReal(
        tester, () => ensureDriveFileAccess(interactive: true));
    expect(granted, isTrue);

    expect(googleScopes, [...baseScopes, driveFile]);
    expect(appStateSettings["hasSignedIn"], isTrue);
    await tester.pump(const Duration(seconds: 10));
  });

  group("launch after the first sign-in", () {
    // A launch that follows a sign-in: the settings hold the account, and the process has none.
    Future<void> storedAccountWithoutGrant(WidgetTester tester) async {
      await loadTestSettings({
        "hasSignedIn": true,
        "currentUserEmail": "tester@example.com",
        "googleDisplayName": "Tester",
      });
      google.reset(ticked: {...baseScopes});
      googleUser = null;
    }

    testWidgets("a silent launch without a grant shows no Google UI and asks once",
        (tester) async {
      await pumpSnackbarHost(tester);
      await storedAccountWithoutGrant(tester);

      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNotNull);
      await tester.pump(const Duration(milliseconds: 500));

      expect(google.prompts, 0);
      expect(google.authentications, 0);
      expect(google.lastEmail, "tester@example.com");
      expect(googleUser, isNull);
      expect(appStateSettings["googleSignInNeeded"], isTrue);
      expect(appStateSettings["googleSignInFailedLaunches"], 0);
      expect(appStateSettings["hasSignedIn"], isTrue);
      expect(appStateSettings["currentUserEmail"], "tester@example.com");
      expect(find.text("Sign-in Error"), findsNothing);
      await tester.pump(const Duration(seconds: 10));
    });

    // With sync and automatic backups off, no launch signs in.
    for (bool granted in [true, false]) {
      testWidgets(
          "changing the storage ${granted ? "finds" : "goes on without"} the account of the last sign-in, with no Google UI",
          (tester) async {
        await pumpSnackbarHost(tester);
        await storedAccountWithoutGrant(tester);
        loadStorageConnection();
        if (granted) google.granted = {...baseScopes};
        bool opened = false;
        bool? goOn;
        await runReal(tester, () async {
          unawaited(offerToCopyBackups(
            navigatorKey.currentContext!,
            to: const StorageConnection.webDav(address: "https://cloud.example.org/dav", user: "mira", folder: "Cashcaval"),
            open: () async {
              opened = true;
              throw const StorageException(StorageProblem.full, status: 507);
            },
          ).then((value) => goOn = value));
          await waitUntil(() => opened || goOn != null);
          await pumpEventQueue();
        });
        await settle(tester);
        expect(opened, granted);
        expect(googleUser?.email, granted ? "tester@example.com" : null);
        expect(google.prompts, 0);
        expect(google.authentications, 0);
        expect(appStateSettings["googleSignInNeeded"], isNot(isTrue));
        if (granted) {
          expect(find.text("Storage full · 507"), findsOneWidget);
          await tester.tap(find.text("Cancel"));
          await settle(tester);
          expect(goOn, isFalse);
        } else {
          expect(goOn, isTrue);
        }
      });
    }

    testWidgets("the next launch makes no request until the user signs in",
        (tester) async {
      await pumpSnackbarHost(tester);
      await storedAccountWithoutGrant(tester);
      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNotNull);
      int requests = google.tokenRequests;

      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNotNull);

      expect(google.tokenRequests, requests);
      expect(google.authentications, 0);
      expect(google.prompts, 0);
      expect(appStateSettings["googleSignInNeeded"], isTrue);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets("one interactive sign-in clears the state and later launches are silent",
        (tester) async {
      await pumpSnackbarHost(tester);
      await storedAccountWithoutGrant(tester);
      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNotNull);

      expect(await errorOf(tester, () => signInGoogle()), isNull);

      expect(appStateSettings["googleSignInNeeded"], isFalse);
      expect(google.prompts, 1);
      int authentications = google.authentications;

      googleUser = null;
      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNull);

      expect(googleUser?.email, "tester@example.com");
      expect(googleUser?.displayName, "Tester");
      expect(google.prompts, 1);
      expect(google.authentications, authentications);
      expect(appStateSettings["googleSignInNeeded"], isFalse);
      await tester.pump(const Duration(seconds: 10));
    });

    // Starts the next launch: the settings stay, and the process forgets the account.
    void newLaunch() {
      googleUser = null;
      countedFailedGoogleLaunch = false;
    }

    // Draws Home again with the current settings and returns its banner that asks for a sign-in.
    Future<Finder> signInBanner(WidgetTester tester) async {
      await tester.pumpWidget(SizedBox());
      await pumpSnackbarHost(tester);
      return find.textContaining("needs you to sign in to Google again");
    }

    testWidgets("one error from Google keeps sync on, and the next launch signs in",
        (tester) async {
      await pumpSnackbarHost(tester);
      await storedAccountWithoutGrant(tester);
      google.granted = {...baseScopes};
      google.failWithError = true;
      newLaunch();

      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNotNull);
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text("Sign-in Error"), findsNothing);
      expect(appStateSettings["googleSignInNeeded"], isFalse);
      expect(appStateSettings["googleSignInFailedLaunches"], 1);
      expect(appStateSettings["hasSignedIn"], isTrue);
      expect(appStateSettings["currentUserEmail"], "tester@example.com");
      expect(await signInBanner(tester), findsNothing);

      google.failWithError = false;
      newLaunch();
      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNull);

      expect(googleUser?.email, "tester@example.com");
      expect(appStateSettings["googleSignInFailedLaunches"], 0);
      expect(await signInBanner(tester), findsNothing);
      expect(google.prompts, 0);
      expect(google.authentications, 0);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets("an error on three launches in a row, as for an unknown account, asks for a sign-in",
        (tester) async {
      await pumpSnackbarHost(tester);
      await storedAccountWithoutGrant(tester);
      google.failWithError = true;

      for (int launch = 1; launch <= failedLaunchesBeforeSignIn; launch++) {
        newLaunch();
        // The sync and the backup of one launch both try, and the launch counts once.
        for (int attempt = 0; attempt < 2; attempt++) {
          expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
              isNotNull);
        }
        expect(appStateSettings["googleSignInFailedLaunches"], launch);
        bool asks = launch == failedLaunchesBeforeSignIn;
        expect(appStateSettings["googleSignInNeeded"], asks);
        expect(await signInBanner(tester), asks ? findsOneWidget : findsNothing);
      }

      expect(find.text("Sign-in Error"), findsNothing);
      expect(appStateSettings["hasSignedIn"], isTrue);
      expect(appStateSettings["currentUserEmail"], "tester@example.com");
      expect(google.prompts, 0);
      expect(google.authentications, 0);

      google.failWithError = false;
      expect(await errorOf(tester, () => signInGoogle()), isNull);
      expect(appStateSettings["googleSignInNeeded"], isFalse);
      expect(appStateSettings["googleSignInFailedLaunches"], 0);
      expect(await signInBanner(tester), findsNothing);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets("a launch that signs in starts the count of failed launches again",
        (tester) async {
      await pumpSnackbarHost(tester);
      await storedAccountWithoutGrant(tester);
      google.granted = {...baseScopes};

      for (bool fails in [true, true, false, true, true]) {
        google.failWithError = fails;
        newLaunch();
        expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
            fails ? isNotNull : isNull);
        expect(appStateSettings["googleSignInNeeded"], isFalse);
      }

      expect(appStateSettings["googleSignInFailedLaunches"], 2);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets("errors without a connection never count", (tester) async {
      await pumpSnackbarHost(tester);
      await storedAccountWithoutGrant(tester);
      google.failWithError = true;
      googleConnectionCheck = () async => false;

      for (int launch = 0; launch <= failedLaunchesBeforeSignIn; launch++) {
        newLaunch();
        expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
            isNotNull);
      }
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text("Sign-in Error"), findsNothing);
      expect(appStateSettings["googleSignInFailedLaunches"], 0);
      expect(appStateSettings["googleSignInNeeded"], isFalse);
      expect(appStateSettings["hasSignedIn"], isTrue);
      expect(appStateSettings["currentUserEmail"], "tester@example.com");
      expect(google.authentications, 0);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets("an error while renewing after the launch keeps the account and tells the user",
        (tester) async {
      await pumpSnackbarHost(tester);
      await storedAccountWithoutGrant(tester);
      google.granted = {...baseScopes};
      newLaunch();
      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNull);
      entireAppLoaded = true;
      google.failWithError = true;

      bool? renewed = await runReal(tester, refreshGoogleSignIn);
      await tester.pump(const Duration(milliseconds: 500));

      expect(renewed, isFalse);
      expect(find.text("Sign-in Error"), findsOneWidget);
      expect(appStateSettings["googleSignInNeeded"], isFalse);
      expect(appStateSettings["hasSignedIn"], isTrue);
      expect(appStateSettings["currentUserEmail"], "tester@example.com");
      expect(google.prompts, 0);
      expect(google.authentications, 0);
      await tester.pump(const Duration(seconds: 10));
    });

    // Expects that the app still knows the account of storedAccountWithoutGrant and asks for a sign-in,
    // once the snackbar of the failed sign-in stops moving.
    Future<void> expectStillAsking(WidgetTester tester) async {
      await tester.pumpAndSettle(const Duration(seconds: 10));
      expect(googleUser, isNull);
      expect(appStateSettings["googleSignInNeeded"], isTrue);
      expect(appStateSettings["hasSignedIn"], isTrue);
      expect(appStateSettings["currentUserEmail"], "tester@example.com");
      expect(appStateSettings["googleDisplayName"], "Tester");
      expect(await signInBanner(tester), findsOneWidget);
    }

    testWidgets("cancelling the sign-in from the banner keeps the account and the banner",
        (tester) async {
      await storedAccountWithoutGrant(tester);
      await pumpSnackbarHost(tester);
      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNotNull);
      google.picked = null;

      await tapFailingSignIn(tester, await signInBanner(tester));

      expect(google.authentications, 1);
      await expectStillAsking(tester);

      google.picked = "tester@example.com";
      expect(await errorOf(tester, () => signInGoogle()), isNull);
      expect(await signInBanner(tester), findsNothing);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets("signing in from the banner asks before it syncs a restored backup",
        (tester) async {
      const String question = "Sync this backup?";
      await storedAccountWithoutGrant(tester);
      await pumpSnackbarHost(tester);
      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNotNull);
      appStateSettings["backupSync"] = true;
      appStateSettings["autoBackups"] = false;
      await global.sharedPreferences.setBool(askBeforeSyncPreference, true);
      addTearDown(() => global.sharedPreferences.remove(askBeforeSyncPreference));

      await tester.tap(await signInBanner(tester));
      await settleIo(tester, until: appears(find.text(question)));
      expect(googleUser?.email, "tester@example.com");
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text("Turn Off Sync"));
      await settleIo(tester, until: disappears(find.text(question)));

      expect(find.text(question), findsNothing);
      expect(appStateSettings["backupSync"], isFalse);
      expect(global.sharedPreferences.containsKey(askBeforeSyncPreference), isFalse);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets("a first sign-in after a restore asks before it syncs the backup",
        (tester) async {
      await pumpSnackbarHost(tester);
      google.reset(ticked: {...baseScopes});
      // The backup comes from a device that synced; this one never signed in.
      appStateSettings["backupSync"] = true;
      appStateSettings["autoBackups"] = false;
      await global.sharedPreferences.setBool(askBeforeSyncPreference, true);
      addTearDown(() => global.sharedPreferences.remove(askBeforeSyncPreference));

      signInAndSync(navigatorKey.currentContext!, next: () {});
      await settleIo(tester, until: appears(find.text("Sync this backup?")));

      expect(find.text("Sync this backup?"), findsOneWidget);
      expect(appStateSettings["hasSignedIn"], isTrue);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text("Turn Off Sync"));
      await settleIo(tester, until: disappears(find.text("Sync this backup?")));
      expect(appStateSettings["backupSync"], isFalse);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets("cancelling the sign-in from the error snackbar keeps the account and sync on",
        (tester) async {
      await pumpSnackbarHost(tester);
      await storedAccountWithoutGrant(tester);
      google.granted = {...baseScopes};
      google.failWithError = true;
      newLaunch();
      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNotNull);

      // The user starts a sync after the launch, and it fails in the same way.
      entireAppLoaded = true;
      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNotNull);
      // The snackbar slides in from above the screen.
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      google.picked = null;
      List<Object> uncaught =
          await tapFailingSignIn(tester, find.text("Sign-in Error"));
      await tester.pumpAndSettle(const Duration(seconds: 10));

      expect(uncaught, ["Error signing in"]);
      expect(google.authentications, 1);
      expect(googleUser, isNull);
      expect(appStateSettings["hasSignedIn"], isTrue);
      expect(appStateSettings["currentUserEmail"], "tester@example.com");
      expect(appStateSettings["googleSignInNeeded"], isFalse);
      expect(await signInBanner(tester), findsNothing);

      google.failWithError = false;
      entireAppLoaded = false;
      newLaunch();
      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNull);
      expect(googleUser?.email, "tester@example.com");
      expect(google.authentications, 1);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets("picking another account and refusing Drive keeps the stored account",
        (tester) async {
      await pumpSnackbarHost(tester);
      await storedAccountWithoutGrant(tester);
      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNotNull);
      google.picked = "other@example.com";
      google.ticked = {...baseScopes}..remove(drive.DriveApi.driveAppdataScope);

      expect(await errorOf(tester, () => signInGoogle()), isNotNull);
      await tester.pump(const Duration(milliseconds: 500));

      expect(google.prompts, 1);
      expect(find.text("Google Drive Access Needed"), findsOneWidget);
      await expectStillAsking(tester);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets("picking another account and granting Drive replaces the stored account",
        (tester) async {
      await pumpSnackbarHost(tester);
      await storedAccountWithoutGrant(tester);
      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNotNull);
      google.picked = "other@example.com";

      expect(await errorOf(tester, () => signInGoogle()), isNull);

      expect(googleUser?.email, "other@example.com");
      expect(appStateSettings["currentUserEmail"], "other@example.com");
      expect(appStateSettings["googleDisplayName"], "Other");
      expect(appStateSettings["googleSignInNeeded"], isFalse);
      expect(await signInBanner(tester), findsNothing);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets("signing out while the banner asks forgets the account", (tester) async {
      await pumpSnackbarHost(tester);
      await storedAccountWithoutGrant(tester);
      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNotNull);

      expect(await errorOf(tester, () => signOutGoogle()), isNull);

      expect(appStateSettings["googleSignInNeeded"], isFalse);
      expect(appStateSettings["googleSignInFailedLaunches"], 0);
      expect(appStateSettings["hasSignedIn"], isFalse);
      expect(appStateSettings["currentUserEmail"], "");
      expect(appStateSettings["googleDisplayName"], "");
      expect(await signInBanner(tester), findsNothing);
      await tester.pump(const Duration(seconds: 10));
    });

    test("the sign-in state belongs to the device", () {
      for (String key in ["googleSignInNeeded", "googleSignInFailedLaunches"]) {
        expect(deviceSettingsKeys, contains(key));
        expect(restoreKeepsDeviceKeys, contains(key));
      }
    });

    testWidgets("a launch without a stored account shows no Google UI", (tester) async {
      await pumpSnackbarHost(tester);
      await loadTestSettings({"hasSignedIn": true});
      google.reset(ticked: {...baseScopes});
      googleUser = null;

      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNotNull);

      expect(google.tokenRequests, 0);
      expect(google.authentications, 0);
      expect(appStateSettings["googleSignInNeeded"], isTrue);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets("renewing refused credentials shows no Google UI", (tester) async {
      await pumpSnackbarHost(tester);
      await storedAccountWithoutGrant(tester);
      google.granted = {...baseScopes};
      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNull);

      bool? renewed = await runReal(tester, refreshGoogleSignIn);

      expect(renewed, isTrue);
      expect(googleUser?.email, "tester@example.com");
      expect(google.clearedTokens, 1);
      expect(google.prompts, 0);
      expect(google.authentications, 0);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets("renewing without a grant asks the user and does not loop",
        (tester) async {
      await pumpSnackbarHost(tester);
      await storedAccountWithoutGrant(tester);

      bool? renewed = await runReal(tester, refreshGoogleSignIn);

      expect(renewed, isFalse);
      expect(google.prompts, 0);
      expect(google.authentications, 0);
      expect(appStateSettings["googleSignInNeeded"], isTrue);

      bool? first = await runReal(tester, renewGoogleCredentialsOncePerLaunch);
      bool? second = await runReal(tester, renewGoogleCredentialsOncePerLaunch);
      expect(first, isFalse);
      expect(second, isFalse);
      expect(google.tokenRequests, lessThanOrEqualTo(2));
      await tester.pump(const Duration(seconds: 10));
    });

    // A launch after an upgrade from a version that stored the account's email alone.
    Future<void> storedAccountWithoutName(WidgetTester tester) async {
      await loadTestSettings({
        "hasSignedIn": true,
        "currentUserEmail": "tester@example.com",
      });
      google.reset(ticked: {...baseScopes});
      google.granted = {...baseScopes};
      googleUser = null;
    }

    // Shows the settings row of the account at 360 dp.
    Future<void> pumpAccountButton(WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(cashcavalTestApp(
        GoogleAccountLoginButton(key: settingsGoogleAccountLoginButtonKey),
      ));
      await tester.pump();
    }

    testWidgets("a silent launch without a stored name reads the name and photo from Google",
        (tester) async {
      await storedAccountWithoutName(tester);
      List<String> tokens = [];
      googleUserInfoRequest = (accessToken) async {
        tokens.add(accessToken);
        return http.Response.bytes(
          utf8.encode(jsonEncode({
            "email": "tester@example.com",
            "name": "Téster Ășț",
            "picture": "https://example.com/photo.png",
          })),
          200,
        );
      };

      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNull);
      await pumpAccountButton(tester);
      await settleIo(tester,
          until: () async => appStateSettings["googlePhotoUrl"] != "");

      expect(tokens, ["token"]);
      expect(googleUser?.displayName, "Téster Ășț");
      expect(googleUser?.photoUrl, "https://example.com/photo.png");
      expect(appStateSettings["googleDisplayName"], "Téster Ășț");
      expect(appStateSettings["googlePhotoUrl"], "https://example.com/photo.png");
      expect(find.text("Téster Ășț"), findsOneWidget);
      expect(google.prompts, 0);
      expect(google.authentications, 0);

      newLaunch();
      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNull);
      expect(googleUser?.displayName, "Téster Ășț");
      expect(tokens, hasLength(1));
    });

    testWidgets("the account's email stands in while its name is unknown",
        (tester) async {
      await storedAccountWithoutName(tester);
      int requests = 0;
      googleUserInfoRequest = (accessToken) async {
        requests++;
        throw http.ClientException("offline");
      };

      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNull);
      await settleIo(tester, until: () async => requests > 0);
      await pumpAccountButton(tester);

      expect(find.text("tester@example.com"), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(googleUser?.email, "tester@example.com");
      expect(appStateSettings["googleDisplayName"], "");
      expect(appStateSettings["googleSignInNeeded"], isFalse);
      expect(appStateSettings["hasSignedIn"], isTrue);
    });

    testWidgets("the name of another account is not stored", (tester) async {
      await storedAccountWithoutName(tester);
      int requests = 0;
      googleUserInfoRequest = (accessToken) async {
        requests++;
        return http.Response(
            jsonEncode({"email": "other@example.com", "name": "Other"}), 200);
      };

      expect(await errorOf(tester, () => signInGoogle(silentSignIn: true)),
          isNull);
      await settleIo(tester, until: () async => requests > 0);

      expect(googleUser?.displayName, isNull);
      expect(appStateSettings["googleDisplayName"], "");
    });
  });
}

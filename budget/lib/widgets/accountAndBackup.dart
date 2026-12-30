import 'dart:async';
import 'dart:convert';
import 'package:budget/colors.dart';
import 'package:budget/database/generatePreviewData.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/main.dart';
import 'package:budget/pages/accountsPage.dart';
import 'package:budget/struct/googleDriveAccessRefused.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/appRestart.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/struct/webGoogleToken.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/exportCSV.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/importDB.dart';
import 'package:budget/widgets/moreIcons.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/navigationSidebar.dart';
import 'package:budget/struct/userFolders.dart';
import 'package:budget/widgets/folderField.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/saveFile.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:googleapis/abusiveexperiencereport/v1.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:google_sign_in/google_sign_in.dart' as signIn;
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart'
    as signInPlatform;
import 'package:http/http.dart' as http;
import 'package:shimmer/shimmer.dart';
import 'dart:io';
import 'package:budget/struct/randomConstants.dart';
import 'package:budget/struct/backupRetention.dart';
import 'package:budget/struct/cloudBackups.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/driveFolders.dart';
import 'package:budget/struct/googleAuthClient.dart';
import 'package:budget/struct/storage/driveFileStorage.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/storage/storageErrorText.dart';
import 'package:budget/pages/storage/copyToStorage.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/pages/storage/storageFlow.dart';
import 'package:budget/struct/storage/errorForLog.dart';

Future<bool> checkConnection() async {
  late bool isConnected;
  if (!kIsWeb) {
    try {
      final result = await InternetAddress.lookup('example.com');
      if (result.isNotEmpty && result[0].rawAddress.isNotEmpty) {
        isConnected = true;
      }
    } on SocketException catch (e) {
      print(e.toString());
      isConnected = false;
    }
  } else {
    isConnected = true;
  }
  return isConnected;
}

// Tells whether the device is online. Tests replace it.
Future<bool> Function() googleConnectionCheck = () async {
  try {
    return await checkConnection();
  } catch (e) {
    return false;
  }
};

// The iOS OAuth client id of the Cashcaval Google Cloud project (see docs/google-cloud-setup.md). It stays
// null until an iOS client exists; google_sign_in then reads GIDClientID from Info.plist.
const String? googleIosClientId = null;

// The web OAuth client id of the Cashcaval Google Cloud project (see docs/google-cloud-setup.md). The web
// build signs in with it. Android and iOS pass it as the server client id, which google_sign_in
// requires on Android because Cashcaval has no google-services.json.
const String googleWebClientId =
    "347228924455-on92c5o2msbuml55151rjnihp1d59pk8.apps.googleusercontent.com";

List<String> googleBaseScopes = [
  "https://www.googleapis.com/auth/userinfo.profile",
  "https://www.googleapis.com/auth/userinfo.email",
  drive.DriveApi.driveAppdataScope,
];

// The scopes for the files that Cashcaval has in the user's Drive.
List<String> get filesGoogleScopes => [...googleBaseScopes, drive.DriveApi.driveFileScope];

// Scopes this session has been authorized for. Attachments add the drive.file scope on first use.
List<String> googleScopes = [...googleBaseScopes];

// The signed-in Google account.
class GoogleUser {
  GoogleUser({required this.email, this.displayName, this.photoUrl, this.account});

  GoogleUser.fromAccount(signIn.GoogleSignInAccount account)
      : this(
          email: account.email,
          displayName: account.displayName,
          photoUrl: account.photoUrl,
          account: account,
        );

  final String email;
  final String? displayName;
  final String? photoUrl;

  // The text that stands for the account on a button: its name, or its email while the name is
  // unknown.
  String get label => displayName ?? email;

  // The google_sign_in account where authenticate() is supported. It is null on web, where Cashcaval
  // signs in through authorization alone.
  final signIn.GoogleSignInAccount? account;

  // Restores the account that the last sign-in stored, without asking Google about it. The account
  // stays null: authorization then asks Google for the stored email directly.
  static GoogleUser? fromStoredAccount() {
    String email = (appStateSettings["currentUserEmail"] ?? "").toString();
    if (email == "") return null;
    String name = (appStateSettings["googleDisplayName"] ?? "").toString();
    String photo = (appStateSettings["googlePhotoUrl"] ?? "").toString();
    return GoogleUser(
      email: email,
      displayName: name == "" ? null : name,
      photoUrl: photo == "" ? null : photo,
    );
  }

  // Returns an access token that covers the scopes. Without a grant, it returns null when `prompt` is
  // false and opens Google's consent screen when it is true.
  Future<String?> accessTokenFor(List<String> scopes,
      {bool prompt = false}) async {
    signIn.GoogleSignInAccount? signedIn = account;
    if (signedIn != null) {
      signIn.GoogleSignInAuthorizationClient client =
          signedIn.authorizationClient;
      signIn.GoogleSignInClientAuthorization? authorization =
          await client.authorizationForScopes(scopes) ??
              (prompt ? await client.authorizeScopes(scopes) : null);
      return authorization?.accessToken;
    }
    signInPlatform.ClientAuthorizationTokenData? tokens =
        await signInPlatform.GoogleSignInPlatform.instance
            .clientAuthorizationTokensForScopes(
      signInPlatform.ClientAuthorizationTokensForScopesParameters(
        request: signInPlatform.AuthorizationRequestDetails(
          scopes: scopes,
          userId: null,
          email: email,
          promptIfUnauthorized: prompt,
        ),
      ),
    );
    return tokens?.accessToken;
  }
}

// A sign-in that may not show Google's UI found no account or no grant for the scopes. Only a sign-in
// that the user starts can fix it, so the app records it and asks.
class GoogleGrantMissing implements Exception {
  @override
  String toString() => "Google sign-in needs the user";
}

// How many launches in a row may get an error from Google before the app asks the user to sign in.
const int failedLaunchesBeforeSignIn = 3;

// Whether the stored count of failed launches already includes this launch. Tests reset it to start
// a new launch.
bool countedFailedGoogleLaunch = false;

// Counts this launch as one where Google answered a silent sign-in with an error, once however many
// attempts fail. Returns whether enough launches in a row failed that the user has to sign in.
Future<bool> _countFailedGoogleLaunch() async {
  int failed = appStateSettings["googleSignInFailedLaunches"] ?? 0;
  if (!countedFailedGoogleLaunch) {
    countedFailedGoogleLaunch = true;
    failed++;
    await updateSettings("googleSignInFailedLaunches", failed,
        updateGlobalState: false);
  }
  return failed >= failedLaunchesBeforeSignIn;
}

// Starts the count of failed launches again and stops asking the user to sign in.
Future<void> _clearFailedGoogleLaunches() async {
  countedFailedGoogleLaunch = false;
  if ((appStateSettings["googleSignInFailedLaunches"] ?? 0) != 0) {
    await updateSettings("googleSignInFailedLaunches", 0,
        updateGlobalState: false);
  }
  await recordGoogleSignInNeeded(false);
}

GoogleUser? googleUser;

Future<void>? _googleSignInInitialization;

// Initializes google_sign_in once per process. Every call after the first returns the same future,
// until an initialization fails; the next call then tries again.
Future<void> initializeGoogleSignIn() {
  return _googleSignInInitialization ??= signIn.GoogleSignIn.instance
      .initialize(
    clientId: kIsWeb
        ? googleWebClientId
        : getPlatform() == PlatformOS.isIOS
            ? googleIosClientId
            : null,
    serverClientId: kIsWeb ? null : googleWebClientId,
  )
      .catchError((Object error) {
    _googleSignInInitialization = null;
    throw error;
  });
}

// Returns the Authorization headers for Google API calls with the scopes this session uses. Throws
// GoogleGrantMissing when the user is not signed in or has not granted the scopes.
Future<Map<String, String>> googleAuthHeaders(
    {bool promptIfNecessary = false}) async {
  if (googleUser == null) throw GoogleGrantMissing();
  if (kIsWeb) {
    WebGoogleToken? token =
        await _webGoogleTokenFor(googleScopes, interactive: promptIfNecessary);
    if (token == null) throw GoogleGrantMissing();
    return {"Authorization": "Bearer " + token.accessToken};
  }
  String? token = await googleUser!
      .accessTokenFor(googleScopes, prompt: promptIfNecessary);
  if (token == null) throw GoogleGrantMissing();
  return {"Authorization": "Bearer " + token, "X-Goog-AuthUser": "0"};
}

// Makes sure this session may use the drive.file scope, which cloud backups and attachments need.
// Without the scope, asks the user only when `interactive`; otherwise returns false.
Future<bool> ensureDriveFileAccess({bool interactive = false}) async {
  if (googleScopes.contains(drive.DriveApi.driveFileScope)) return true;
  if (interactive) {
    try {
      return await signInGoogle(drivePermissionsAttachments: true);
    } catch (e) {
      return false;
    }
  }
  if (googleUser == null) return false;
  List<String> scopes = [...googleScopes, drive.DriveApi.driveFileScope];
  if (kIsWeb) {
    if (await _webGoogleTokenFor(scopes, interactive: false) == null) {
      return false;
    }
  } else if (await googleUser!.accessTokenFor(scopes) == null) {
    return false;
  }
  googleScopes = scopes;
  return true;
}

// The Google access token of this page on web (see webGoogleToken.dart).
WebGoogleToken? _webGoogleToken;

// Returns a web token that grants the scopes: the one this page holds, then the stored one, then a
// fresh one that Cashcaval's server renews from this browser's session. When none does and interactive
// is true, opens Google's popup with the stored email as the hint: through the server where the
// site has one, so the server keeps a session, and with the browser token flow otherwise.
Future<WebGoogleToken?> _webGoogleTokenFor(List<String> scopes,
    {required bool interactive}) async {
  WebGoogleToken? token = _webGoogleToken ?? storedWebGoogleToken();
  if (token != null && token.covers(scopes)) return _webGoogleToken = token;
  bool server = await webGoogleServerAvailable();
  if (server) {
    WebGoogleToken? renewed = await renewWebGoogleTokenThroughServer();
    if (renewed != null) {
      storeWebGoogleToken(renewed, session: true);
      if (renewed.covers(scopes)) return _webGoogleToken = renewed;
    }
  }
  if (!interactive) return null;
  await initializeGoogleSignIn();
  String? loginHint = storedWebGoogleProfile()?.email;
  if (server) {
    WebGoogleSignIn signIn = await signInWebGoogleThroughServer(
        googleWebClientId, scopes,
        loginHint: loginHint);
    storeWebGoogleToken(signIn.token, session: signIn.session);
    _webGoogleToken = signIn.token;
    if (!signIn.session) unawaited(_offerWebGoogleSession(scopes));
    return signIn.token;
  }
  token = await requestWebGoogleToken(googleWebClientId, scopes,
      loginHint: loginHint);
  storeWebGoogleToken(token);
  return _webGoogleToken = token;
}

// When a sign-in on web got no lasting session, because Google issues a refresh token only when the
// user consents and this user consented before, asks once whether to consent again. Consenting
// again means revoking the grant first, which signs Cashcaval out of Google on the user's other devices
// too, so the user decides. "Later" holds for 30 days in this browser.
Future<void> _offerWebGoogleSession(List<String> scopes) async {
  DateTime? declined = webGoogleSessionDeclinedAt();
  if (declined != null &&
      DateTime.now().difference(declined) < const Duration(days: 30)) {
    return;
  }
  BuildContext? context = navigatorKey.currentContext;
  if (context == null) return;
  bool? accepted = await openPopup<bool>(
    context,
    title: "web-google-session-title".tr(),
    description: "web-google-session-description".tr(),
    icon: appStateSettings["outlinedIcons"]
        ? Icons.lock_clock_outlined
        : Icons.lock_clock_rounded,
    onCancel: () => popRoute(context, false),
    onCancelLabel: "later".tr(),
    onSubmit: () => popRoute(context, true),
    onSubmitLabel: "continue".tr(),
  );
  if (accepted != true) {
    markWebGoogleSessionDeclined();
    return;
  }
  WebGoogleToken? current = _webGoogleToken ?? storedWebGoogleToken();
  if (current != null) await revokeWebGoogleGrant(current.accessToken);
  _webGoogleToken = null;
  clearWebGoogleToken(keepAccount: true);
  try {
    WebGoogleSignIn signIn = await signInWebGoogleThroughServer(
        googleWebClientId, scopes,
        loginHint: storedWebGoogleProfile()?.email);
    storeWebGoogleToken(signIn.token, session: signIn.session);
    _webGoogleToken = signIn.token;
    openSnackbar(SnackbarMessage(
      title: signIn.session
          ? "web-google-session-kept".tr()
          : "web-google-session-failed".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.lock_clock_outlined
          : Icons.lock_clock_rounded,
    ));
  } catch (e) {
    openSnackbar(SnackbarMessage(
      title: "web-google-session-failed".tr(),
      description: e.toString(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.warning_outlined
          : Icons.warning_rounded,
    ));
  }
}

// Whether a sign-in on web can finish without the user, because a stored token is still valid.
bool canSignInSilentlyOnWeb() =>
    (_webGoogleToken ?? storedWebGoogleToken())?.covers(googleScopes) == true;

// Asks Google for the email, the name and the photo of the account behind an access token. Tests
// replace it.
Future<http.Response> Function(String accessToken) googleUserInfoRequest =
    (accessToken) => http.get(
          Uri.parse("https://www.googleapis.com/oauth2/v3/userinfo"),
          headers: {"Authorization": "Bearer " + accessToken},
        );

// Reads the signed-in account's name and photo from Google and stores them, when the settings have no
// name. Off web, a silent sign-in restores the account from the settings, so an account whose name
// was never stored would stay without one. Shows no Google UI. After a failure, the next launch tries
// again.
Future<void> fetchMissingGoogleProfile() async {
  GoogleUser? user = googleUser;
  if (kIsWeb || user == null || user.displayName != null) return;
  try {
    String? token = await user.accessTokenFor(googleBaseScopes);
    if (token == null) return;
    http.Response response = await googleUserInfoRequest(token);
    if (response.statusCode != 200) return;
    Map<String, dynamic> userInfo =
        json.decode(utf8.decode(response.bodyBytes));
    String name = (userInfo["name"] ?? "").toString();
    String photo = (userInfo["picture"] ?? "").toString();
    // The user can sign out or pick another account while the request runs.
    if (name == "" ||
        userInfo["email"] != user.email ||
        googleUser?.email != user.email) return;
    googleUser = GoogleUser(
      email: user.email,
      displayName: name,
      photoUrl: photo == "" ? null : photo,
      account: googleUser?.account,
    );
    await updateSettings("googleDisplayName", name, updateGlobalState: false);
    await updateSettings("googlePhotoUrl", photo, updateGlobalState: false);
    refreshUIAfterLoginChange();
  } catch (e) {
    print("Reading the Google account failed: " + e.toString());
  }
}

// Signs in on web, where google_sign_in cannot run authenticate() without Google's own button. Cashcaval
// requests the scopes instead: Google's popup asks for the account and the consent together. The
// account details then come from the userinfo endpoint.
Future<GoogleUser> _signInGoogleWeb(List<String> scopes,
    {required bool interactive}) async {
  WebGoogleToken? token =
      await _webGoogleTokenFor(scopes, interactive: interactive);
  if (token == null) throw ("Google sign-in needs the user on web");
  http.Response response = await googleUserInfoRequest(token.accessToken);
  if (response.statusCode == 401) {
    // Google revoked the stored token or it expired early.
    _webGoogleToken = null;
    clearWebGoogleToken(keepAccount: true);
    if (!interactive) throw ("Google sign-in needs the user on web");
    token = (await _webGoogleTokenFor(scopes, interactive: true))!;
    response = await googleUserInfoRequest(token.accessToken);
  }
  if (response.statusCode != 200) {
    throw ("Reading the Google account failed: " +
        response.statusCode.toString());
  }
  Map<String, dynamic> userInfo = json.decode(response.body);
  WebGoogleProfile profile = WebGoogleProfile(
    email: userInfo["email"],
    name: userInfo["name"],
    photoUrl: userInfo["picture"],
  );
  storeWebGoogleToken(token, profile: profile);
  return GoogleUser(
    email: profile.email,
    displayName: profile.name,
    photoUrl: profile.photoUrl,
  );
}

// Restores the signed-in account on web from a stored token that is still valid, or from a session
// that Cashcaval's server renews. Runs before the first frame, so a reload shows the account right away
// instead of the sign-in button; with an expired token, the first Drive request renews it.
void restoreWebGoogleSignIn() {
  if (!kIsWeb || googleUser != null) return;
  if (appStateSettings["hasSignedIn"] != true) return;
  WebGoogleToken? token = storedWebGoogleToken();
  WebGoogleProfile? profile = storedWebGoogleProfile();
  bool valid = token != null && token.covers(googleBaseScopes);
  // A profile without a name comes from an earlier version; the first sync then signs in instead.
  if (profile?.name == null || (!valid && !storedWebGoogleSession())) {
    return;
  }
  if (valid) _webGoogleToken = token;
  googleUser = GoogleUser(
    email: profile!.email,
    displayName: profile.name,
    photoUrl: profile.photoUrl,
  );
}

Future<bool> signInGoogle(
    {BuildContext? context,
    bool? waitForCompletion,
    bool? drivePermissionsAttachments,
    bool? silentSignIn,
    Function()? next}) async {
  if (await checkLockedFeatureIfInDemoMode(context) == false) return false;

  bool wasSignedIn = googleUser != null;
  try {
    if (googleUser == null) {
      settingsPageStateKey.currentState?.refreshState();
    }

    if (waitForCompletion == true && context != null) openLoadingPopup(context);
    // While the Home banner asks the user to sign in, no silent attempt runs.
    if (silentSignIn == true &&
        !kIsWeb &&
        appStateSettings["googleSignInNeeded"] == true) {
      throw GoogleGrantMissing();
    }
    await initializeGoogleSignIn();

    List<String> scopes = [
      ...googleBaseScopes,
      if (drivePermissionsAttachments == true ||
          googleScopes.contains(drive.DriveApi.driveFileScope))
        drive.DriveApi.driveFileScope,
    ];

    if (googleUser == null) {
      if (kIsWeb) {
        googleUser =
            await _signInGoogleWeb(scopes, interactive: silentSignIn != true);
      } else if (silentSignIn == true && getPlatform() != PlatformOS.isIOS) {
        // Android's lightweight sign-in shows Google's account sheet whenever it cannot select the
        // account itself, so a silent attempt restores the stored account and only checks its grant.
        googleUser = GoogleUser.fromStoredAccount();
        if (googleUser == null) throw GoogleGrantMissing();
      } else {
        signIn.GoogleSignIn instance = signIn.GoogleSignIn.instance;
        signIn.GoogleSignInAccount? account =
            silentSignIn != true && instance.supportsAuthenticate()
                ? await instance.authenticate(scopeHint: scopes)
                : await instance.attemptLightweightAuthentication();
        if (account == null) {
          if (silentSignIn == true) throw GoogleGrantMissing();
          throw ("Login failed");
        }
        googleUser = GoogleUser.fromAccount(account);
      }
    }

    // Authorization is separate from authentication: request the Drive scopes, and only show a
    // prompt when the sign-in was user initiated.
    if (kIsWeb) {
      if (await _webGoogleTokenFor(scopes, interactive: silentSignIn != true) ==
          null) throw ("Google Drive access needs consent");
    } else {
      if (await googleUser!.accessTokenFor(scopes) == null) {
        if (silentSignIn == true) throw GoogleGrantMissing();
        await googleUser!.accessTokenFor(scopes, prompt: true);
        // The consent screen succeeds when the user unticks a scope on Google's consent screen, and
        // it doesn't report which scopes were granted. Asking again without a prompt returns null
        // unless every scope was granted.
        if (await googleUser!.accessTokenFor(scopes) == null) {
          throw GoogleDriveAccessRefused();
        }
      }
    }
    googleScopes = scopes;

    // Replaces the stored account only now that it has the scopes, so a refused scope keeps the
    // account that was stored before.
    if (!wasSignedIn) {
      await updateSettings("currentUserEmail", googleUser?.email ?? "",
          updateGlobalState: false);
      if (!kIsWeb && googleUser?.account != null) {
        await updateSettings("googleDisplayName", googleUser?.displayName ?? "",
            updateGlobalState: false);
        await updateSettings("googlePhotoUrl", googleUser?.photoUrl ?? "",
            updateGlobalState: false);
      }
    }

    if (waitForCompletion == true && context != null) popRoute(context);
    if (next != null) next();

    if (appStateSettings["hasSignedIn"] == false) {
      await updateSettings("hasSignedIn", true, updateGlobalState: false);
      // With another storage, the user signs in for the attachments alone.
      if (googleSignInConnectsStorage) {
        await updateSettings("shouldSyncSettings", true, updateGlobalState: false);
      }
    }
    if (silentSignIn != true) errorSigningInDuringCloud = false;
    await _clearFailedGoogleLaunches();

    refreshUIAfterLoginChange();
    unawaited(fetchMissingGoogleProfile());
    return true;
  } catch (e) {
    print(e);
    if (waitForCompletion == true && context != null) popRoute(context);
    bool silent = silentSignIn == true && !kIsWeb;
    bool needsUser = e is GoogleGrantMissing;
    // Google reports a passing failure, such as Play services updating, with the same error as an
    // account that it does not know. Only an error that repeats over several launches means that the
    // user has to sign in, and without a connection it says nothing about the account.
    if (silent &&
        e is signIn.GoogleSignInException &&
        await googleConnectionCheck()) {
      needsUser = await _countFailedGoogleLaunch();
    }
    if (needsUser) {
      // The Home banner asks the user to sign in, so a missing grant shows no snackbar. The stored
      // account and the sign-in state stay, for that sign-in to start from.
      googleUser = null;
      await recordGoogleSignInNeeded(true);
      errorSigningInDuringCloud = true;
      refreshUIAfterLoginChange();
      throw ("Error signing in");
    }
    bool refused = e is GoogleDriveAccessRefused;
    // A launch says nothing about a silent attempt that failed, because the next one tries again.
    // After the launch, the user started the sync or the backup that failed.
    if (!silent || entireAppLoaded) {
      openSnackbar(
        SnackbarMessage(
          title: refused
              ? "google-drive-access-refused".tr()
              : "sign-in-error".tr(),
          description: refused
              ? "google-drive-access-refused-description".tr()
              : "sign-in-error-description".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.error_outlined
              : Icons.error_rounded,
          timeout: Duration(milliseconds: refused ? 6000 : 3400),
          onTap: () => signInGoogle(
            context: context,
            drivePermissionsAttachments: drivePermissionsAttachments,
            next: next,
            silentSignIn: false,
            waitForCompletion: waitForCompletion,
          ),
        ),
      );
    }
    // A refused scope on top of an existing sign-in, such as the one for attachments, leaves the
    // account signed in with the scopes it had.
    if (refused && wasSignedIn) throw ("Error signing in");
    googleUser = null;
    // Off web, a silent attempt that fails, such as one without a connection, keeps the account and the
    // sign-in state for the next. So does a sign-in that fails, or that the user cancels, when the app
    // was signed in already: the next launch tries again, or the Home banner stays.
    bool keepAccount =
        silent || (!kIsWeb && appStateSettings["hasSignedIn"] == true);
    if (silentSignIn != true && !keepAccount) {
      await updateSettings("currentUserEmail", "", updateGlobalState: false);
    }
    if (runningCloudFunctions) {
      errorSigningInDuringCloud = true;
    } else if (!keepAccount) {
      await updateSettings("hasSignedIn", false, updateGlobalState: false);
    }
    refreshUIAfterLoginChange();
    throw ("Error signing in");
  }
}

// Records whether the Google account or its Drive grant is missing and only the user can fix it. The
// Home banner shows while it is true. Writes only when the value changes.
Future<void> recordGoogleSignInNeeded(bool needed) async {
  if ((appStateSettings["googleSignInNeeded"] == true) == needed) return;
  await updateSettings("googleSignInNeeded", needed,
      pagesNeedingRefresh: [0], updateGlobalState: false);
}

// Counts the sign-ins, sign-outs and changes of the storage. The widgets that show one of them listen to it.
final ValueNotifier<int> loginChanges = ValueNotifier(0);

void refreshUIAfterLoginChange() {
  sidebarStateKey.currentState?.refreshState();
  loginChanges.value++;
}

// Signs out of Google. With forgetAccount false, the account stays signed in for Cashcaval and its email
// stays the hint for the sign-in that follows, so that sign-in does not count as a first one.
Future<bool> signOutGoogle({bool forgetAccount = true}) async {
  await initializeGoogleSignIn();
  await signIn.GoogleSignIn.instance.signOut();
  if (kIsWeb && forgetAccount) await signOutWebGoogleOnServer();
  googleUser = null;
  _webGoogleToken = null;
  clearWebGoogleToken(keepAccount: !forgetAccount);
  googleScopes = [...googleBaseScopes];
  if (forgetAccount) {
    await updateSettings("currentUserEmail", "", updateGlobalState: false);
    await updateSettings("googleDisplayName", "", updateGlobalState: false);
    await updateSettings("googlePhotoUrl", "", updateGlobalState: false);
    await updateSettings("hasSignedIn", false, updateGlobalState: false);
    await _clearFailedGoogleLaunches();
  }
  refreshUIAfterLoginChange();
  print("Signedout");
  return true;
}

// Signs in to Google, when that is still needed, for the files that Cashcaval has in the user's Drive. The sign-in at the
// start of the app runs only while Google Drive is the storage, so with another storage this first tries the account of
// the last sign-in, without any UI.
Future<void> signInForDriveFiles() async {
  if (googleUser != null &&
      googleScopes.contains(drive.DriveApi.driveFileScope)) return;
  if (!isGoogleDriveStorage &&
      await restoreGoogleAccount(filesGoogleScopes)) return;
  await signInGoogle(drivePermissionsAttachments: true);
}

// Takes the account of the last sign-in when it still has the access, without any UI. Returns whether it did. The web app
// has restored its account already, when it could.
Future<bool> restoreGoogleAccount(List<String> scopes) async {
  if (kIsWeb ||
      googleUser != null ||
      appStateSettings["previewDemo"] == true ||
      appStateSettings["hasSignedIn"] != true) return false;
  try {
    GoogleUser? stored = GoogleUser.fromStoredAccount();
    await initializeGoogleSignIn();
    if (await stored?.accessTokenFor(scopes) == null) return false;
    googleUser = stored;
    googleScopes = scopes;
    refreshUIAfterLoginChange();
    return true;
  } catch (e) {
    print("Silent Google sign-in failed: " + e.toString());
    return false;
  }
}

// Takes the account of the last sign-in for a background job, which can't show anything. Throws `needsUser` when only a
// sign-in helps, and `unreachable` when Google gave no answer, because a later job may get one.
Future<void> restoreGoogleAccountForJob() async {
  if (googleUser != null) return;
  GoogleUser? stored = GoogleUser.fromStoredAccount();
  String? token;
  try {
    await initializeGoogleSignIn();
    token = await stored?.accessTokenFor(googleBaseScopes);
  } catch (e) {
    print("Silent Google sign-in failed: " + e.toString());
    throw const StorageException(StorageProblem.unreachable);
  }
  if (token == null) throw const StorageException(StorageProblem.needsUser);
  googleUser = stored;
}

// Drops the access token that Google has refused, so that the next request gets a new one. Without `refused`, that is the
// one that the account has now.
Future<void> dropGoogleToken([String? refused]) async {
  try {
    refused ??= await googleUser?.accessTokenFor(googleScopes);
    if (refused != null) {
      await signIn.GoogleSignIn.instance.authorizationClient
          .clearAuthorizationToken(accessToken: refused);
    }
  } catch (e) {
    print("Dropping the refused Google token failed: " + e.toString());
  }
}

// Runs `action` once more with a new access token when Google refuses the first one, without any UI.
Future<T> retryWithNewGoogleToken<T>(Future<T> Function() action) async {
  try {
    return await action();
  } on drive.DetailedApiRequestError catch (e) {
    if (e.status != 401 || kIsWeb) rethrow;
  }
  await dropGoogleToken();
  return await action();
}

// Signs in again after Google refused the current credentials. Off web, this drops the access token
// that Google refused and asks Google for a new one for the same account without any UI. Returns
// whether that worked. A missing grant makes the Home banner ask the user to sign in.
Future<bool> refreshGoogleSignIn() async {
  if (kIsWeb) {
    await signOutGoogle(forgetAccount: false);
    await signInGoogle(silentSignIn: false);
    return true;
  }
  await dropGoogleToken();
  googleUser = null;
  googleScopes = [...googleBaseScopes];
  try {
    await signInGoogle(silentSignIn: true);
    return true;
  } catch (e) {
    print("Silent Google sign-in failed: " + e.toString());
    return false;
  }
}

Future<bool> signInAndSync(BuildContext context,
    {required dynamic Function() next}) async {
  dynamic result = true;
  if (getPlatform() == PlatformOS.isIOS &&
      appStateSettings["hasSignedIn"] != true) {
    result = await openPopup(
      null,
      icon: appStateSettings["outlinedIcons"]
          ? Icons.badge_outlined
          : Icons.badge_rounded,
      title: "backups".tr(),
      description: "google-drive-backup-disclaimer".tr(),
      onSubmitLabel: "continue".tr(),
      onSubmit: () {
        popRoute(null, true);
      },
      onCancel: () {
        popRoute(null);
      },
      onCancelLabel: "cancel".tr(),
    );
  }

  if (result != true) return false;
  loadingIndeterminateKey.currentState?.setVisibility(true);
  try {
    await signInGoogle(
      context: context,
      waitForCompletion: false,
      next: next,
    );
    bool changed = await fileUploads.whilePaused(() async {
      if (!await offerToCopy(
        liveContext(context),
        to: const StorageConnection.googleDrive(),
        open: () => openDriveFolder(interactive: true),
      )) return false;
      await useGoogleDriveStorage();
      return true;
    });
    if (!changed) {
      loadingIndeterminateKey.currentState?.setVisibility(false);
      return false;
    }
    if (appStateSettings["username"] == "" && googleUser != null) {
      await updateSettings("username", googleUser?.displayName ?? "",
          pagesNeedingRefresh: [0], updateGlobalState: false);
    }
    if (googleUser != null) {
      loadingIndeterminateKey.currentState?.setVisibility(true);
      if (await confirmSyncAfterRestore(liveContext(context))) {
        await syncData(liveContext(context));
      }
      loadingIndeterminateKey.currentState?.setVisibility(true);
      await createBackupInBackground(context);
    } else {
      throw ("cannot sync data - user not logged in");
    }
    loadingIndeterminateKey.currentState?.setVisibility(false);
    return true;
  } catch (e) {
    print("Error syncing data after login!");
    print(e.toString());
    loadingIndeterminateKey.currentState?.setVisibility(false);
    return false;
  }
}

// When the last cloud backup succeeded, one of a background job included.
DateTime? lastCloudBackup() {
  DateTime? last = DateTime.tryParse(appStateSettings["lastBackup"] ?? "");
  int? inBackground = sharedPreferences.getInt(storageBackedUpAtPreference);
  if (inBackground == null) return last;
  DateTime time = DateTime.fromMillisecondsSinceEpoch(inBackground);
  return last == null || time.isAfter(last) ? time : last;
}

// Whether the automatic backup of the day is on its way. Several things can ask for it at once, such as a return to the
// app in a new network.
bool _backingUp = false;

Future<void> createBackupInBackground(context) async {
  if (_backingUp) return;
  _backingUp = true;
  try {
    await _createBackupInBackground(context);
  } finally {
    _backingUp = false;
  }
}

Future<void> _createBackupInBackground(context) async {
  if (storageConnection == null) return;
  if (storageSignInFailed) return;
  // On the web, a sign-in to Google at the start would need the user.
  if (kIsWeb && !entireAppLoaded && isGoogleDriveStorage) return;
  // print(entireAppLoaded);
  print("Last backup: " + appStateSettings["lastBackup"]);
  //Only run this once, don't run again if the global state changes (e.g. when changing a setting)
  // Update: Does this still run when global state changes? I don't think so...
  // If the entire app is loaded and we want to do an auto backup, lets do it no matter what!
  // if (entireAppLoaded == false || entireAppLoaded) {
  // One automatic cloud backup a day; rotation keeps them in tiers (backupRetention.dart).
  if (appStateSettings["autoBackups"] == true) {
    if (automaticBackupIsDue(lastCloudBackup(), DateTime.now())) {
      print("auto backing up");

      bool hasSignedIn = false;
      if (googleUser == null && isGoogleDriveStorage) {
        hasSignedIn = await signInGoogle(
            context: context,
            waitForCompletion: false,
            silentSignIn: true);
      } else {
        hasSignedIn = true;
      }
      if (hasSignedIn == false) {
        return;
      }
      await createBackup(context, silentBackup: true, deleteOldBackups: true);
    } else {
      print("backup already made today");
      // The settings learn about the backup of a background job.
      if (lastCloudBackup() != DateTime.tryParse(appStateSettings["lastBackup"] ?? "")) {
        await recordCloudBackupResult(succeededAt: lastCloudBackup());
      }
    }
  }
  // }
  return;
}

bool openDatabaseCorruptedPopup(BuildContext context) {
  if (isDatabaseCorrupted) {
    openPopup(
      context,
      icon: appStateSettings["outlinedIcons"]
          ? Icons.heart_broken_outlined
          : Icons.heart_broken_rounded,
      title: "database-corrupted".tr(),
      description: "database-corrupted-description".tr(),
      descriptionWidget: CodeBlock(
        text: databaseCorruptedError,
      ),
      barrierDismissible: false,
      onSubmit: () async {
        popRoute(context);
        await importDB(context, ignoreOverwriteWarning: true);
      },
      onSubmitLabel: "import-backup".tr(),
      onCancel: () async {
        popRoute(context);
        await openLoadingPopupTryCatch(
          deleteAppData,
          onSuccess: (_) => restartAppAfterDataChange(),
        );
      },
      onCancelLabel: "reset".tr(),
    );
    // Lock the side navigation
    lockAppWaitForRestart = true;
    appStateKey.currentState?.refreshAppState();
    return true;
  }
  return false;
}

Future<void> createBackup(
  context, {
  bool? silentBackup,
  bool deleteOldBackups = false,
}) async {
  try {
    if (silentBackup == false || silentBackup == null) {
      loadingIndeterminateKey.currentState?.setVisibility(true);
    }
    await backupSettings();
  } catch (e) {
    if (silentBackup == false || silentBackup == null) {
      maybePopRoute(context);
    }
    openSnackbar(
      SnackbarMessage(
          title: e.toString(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.error_outlined
              : Icons.error_rounded),
    );
  }

  FileStorage? storage;
  try {
    storage = await openStorage(interactive: silentBackup != true);
    CloudBackups backups = CloudBackups(storage);
    Uint8List snapshot = await readDatabaseSnapshot();

    DateTime now = DateTime.now();
    String name = cloudBackupName(
        now, getCurrentDeviceName(), schemaVersionGlobal,
        manual: silentBackup != true);
    await backups.upload(name, snapshot);
    if (deleteOldBackups) await backups.rotate(now);

    openSnackbar(
      SnackbarMessage(
        title: "backup-created".tr(),
        description: name,
        icon: appStateSettings["outlinedIcons"]
            ? Icons.backup_outlined
            : Icons.backup_rounded,
      ),
    );
    await recordCloudBackupResult(succeededAt: now);

    if (silentBackup == false || silentBackup == null) {
      loadingIndeterminateKey.currentState?.setVisibility(false);
    }
  } catch (e) {
    if (silentBackup == false || silentBackup == null) {
      loadingIndeterminateKey.currentState?.setVisibility(false);
    }
    bool expired = (e is DetailedApiRequestError && e.status == 401) ||
        e is PlatformException;
    StorageProblem? problem = e is StorageException ? e.problem : null;
    await recordCloudBackupResult(
        error: storageErrorText(e),
        needsSignIn: expired ||
            e is DriveFileAccessMissing ||
            problem == StorageProblem.refused);
    // Home asks for a sign-in, and a server in the home network can't be reached on the way.
    bool isExpected = e is DriveFileAccessMissing || problem?.isConnection == true;
    if (expired) {
      await refreshGoogleSignIn();
    } else if (!isExpected || silentBackup != true) {
      openSnackbar(
        SnackbarMessage(
            title: storageErrorText(e),
            icon: appStateSettings["outlinedIcons"]
                ? Icons.error_outlined
                : Icons.error_rounded),
      );
    }
  } finally {
    storage?.close();
  }
}

// Opens the storage for cloud backups and files. In Google Drive they go to a folder in My Drive, which needs the
// drive.file scope. An automatic backup cannot ask for it, so it stops and the home page asks the user to sign in.
Future<FileStorage> openStorage({required bool interactive}) async {
  StorageConnection? connection = storageConnection;
  // The user has just disconnected it.
  if (connection == null) throw const StorageException(StorageProblem.failed);
  if (connection.kind != StorageKind.googleDrive) return openFileStorage(connection, byUser: interactive);
  return openDriveFolder(interactive: interactive);
}

Future<DriveFileStorage> openDriveFolder({required bool interactive}) async {
  if (!await ensureDriveFileAccess(interactive: interactive)) {
    throw DriveFileAccessMissing();
  }
  DriveFiles files = await openDriveFiles();
  return DriveFileStorage(files, onClose: files.close);
}

// Returns the Drive files of the signed-in user. Tests replace it.
Future<DriveFiles> Function() openDriveFiles = () async {
  http.Client client = await GoogleAuthClient.open();
  return DriveApiFiles(drive.DriveApi(client), onClose: client.close);
};

class DriveFileAccessMissing implements Exception {
  @override
  String toString() => "cloud-backup-needs-drive-access".tr();
}

// Records how the last cloud backup went, for the Backups section and the home page warning.
Future<void> recordCloudBackupResult(
    {DateTime? succeededAt, String? error, bool needsSignIn = false}) async {
  if (succeededAt != null) {
    await updateSettings("lastBackup", succeededAt.toString(),
        pagesNeedingRefresh: [0], updateGlobalState: false);
  }
  await updateSettings("lastCloudBackupError", error ?? "",
      updateGlobalState: false);
  await updateSettings("cloudBackupNeedsSignIn", needsSignIn,
      pagesNeedingRefresh: [0], updateGlobalState: false);
}

Future<void> deleteBackup(CloudBackup backup) async {
  try {
    await backup.delete();
  } catch (e) {
    openSnackbar(SnackbarMessage(title: storageErrorText(e)));
  }
}

Future<void> chooseBackup(context,
    {bool isManaging = false, bool hideDownloadButton = false}) async {
  try {
    openBottomSheet(
      context,
      BackupManagement(
        isManaging: isManaging,
        hideDownloadButton: hideDownloadButton,
      ),
    );
  } catch (e) {
    popRoute(context);
    openSnackbar(
      SnackbarMessage(
          title: e.toString(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.error_outlined
              : Icons.error_rounded),
    );
  }
}

Future<void> loadBackup(BuildContext context, CloudBackup backup) async {
  try {
    openLoadingPopup(context);

    await cancelAndPreventSyncOperation();

    Uint8List content = await backup.read();
    String? problem = databaseFileProblem(content);
    if (problem != null) {
      popRoute(context);
      openPopup(
        context,
        title: "an-error-occured".tr(),
        description: problem,
        icon: appStateSettings["outlinedIcons"]
            ? Icons.error_outlined
            : Icons.error_rounded,
        onSubmit: () => popRoute(context),
        onSubmitLabel: "ok".tr(),
      );
      return;
    }
    await replaceAppData(content);
    await resetLanguageToSystem(context);
    popRoute(context);
    popRoute(context);
    restartAppAfterDataChange(
      description: kIsWeb
          ? "refresh-required-to-load-backup".tr()
          : "restart-required-to-load-backup".tr(),
    );
  } catch (e) {
    popRoute(context);
    openSnackbar(
      SnackbarMessage(
          title: storageErrorText(e),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.error_outlined
              : Icons.error_rounded),
    );
  }
}

class GoogleAccountLoginButton extends StatefulWidget {
  const GoogleAccountLoginButton({
    super.key,
    this.navigationSidebarButton = false,
    this.isButtonSelected = false,
    this.isOutlinedButton = true,
    this.namesStorage = false,
  });
  final bool navigationSidebarButton;
  final bool isButtonSelected;
  final bool isOutlinedButton;
  // Whether the button goes by the storage, and not by the Google account.
  final bool namesStorage;

  @override
  State<GoogleAccountLoginButton> createState() =>
      GoogleAccountLoginButtonState();
}

class GoogleAccountLoginButtonState extends State<GoogleAccountLoginButton> {
  void refreshState() {
    setState(() {});
  }

  @override
  void initState() {
    super.initState();
    loginChanges.addListener(refreshState);
  }

  @override
  void dispose() {
    loginChanges.removeListener(refreshState);
    super.dispose();
  }

  // Opens the page in the place of the main page, next to the sidebar.
  void openPage() {
    pageNavigationFrameworkKey.currentState!
        .changePage(8, switchNavbar: true);
    appStateKey.currentState?.refreshAppState();
  }

  // The name, the icon and the scale of the icon. Google's account goes by its name. Without a storage, or while the
  // account needs a sign-in, the page lists the storages to pick from.
  (String, IconData, double) get look {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    StorageConnection? connection = storageConnection;
    if (connection == null || !isStorageReady) {
      return (
        "sync-and-backup".tr(),
        outlined ? Icons.cloud_sync_outlined : Icons.cloud_sync_rounded,
        1,
      );
    }
    if (connection.kind != StorageKind.googleDrive) {
      return (connection.label, storageIcon(connection.kind), 1);
    }
    if (widget.namesStorage || getPlatform() == PlatformOS.isIOS) {
      return (
        widget.namesStorage ? connection.label : "backup".tr(),
        MoreIcons.google_drive,
        0.87,
      );
    }
    return (
      googleUser!.label,
      outlined ? Icons.person_outlined : Icons.person_rounded,
      1,
    );
  }

  @override
  Widget build(BuildContext context) {
    var (String label, IconData icon, double iconScale) = look;
    if (widget.navigationSidebarButton == true) {
      return AnimatedSwitcher(
        duration: Duration(milliseconds: 600),
        child: NavigationSidebarButton(
          key: ValueKey(label),
          label: label,
          icon: icon,
          iconScale: iconScale,
          onTap: openPage,
          isSelected: widget.isButtonSelected,
        ),
      );
    }
    return SettingsContainerOpenPage(
      openPage: AccountsPage(),
      isOutlined: widget.isOutlinedButton,
      title: label,
      icon: icon,
      iconScale: iconScale,
    );
  }
}

// The cloud backups of the storage in use. In Google Drive, the older backups of the app-data folder come after those of
// the Backups folder. Without the drive.file scope Cashcaval cannot see the Backups folder there; the second field is
// then false and the list holds the older backups only.
Future<(List<CloudBackup>, bool)> listCloudBackups({bool signInAgain = true}) async {
  StorageConnection connection = storageConnection!;
  try {
    if (connection.kind != StorageKind.googleDrive) {
      return (await CloudBackups(await openFileStorage(connection, byUser: true)).list(), true);
    }
    bool folderVisible = await ensureDriveFileAccess();
    DriveFiles files = await openDriveFiles();
    return (
      [
        if (folderVisible) ...await CloudBackups(DriveFileStorage(files)).list(),
        ...await listOlderDriveBackups(files, isSyncBackupFile),
      ],
      folderVisible,
    );
  } catch (e) {
    print("Error listing cloud backups: " + errorForLog(e));
    bool expired = (e is DetailedApiRequestError && e.status == 401) || e is PlatformException;
    if (!expired || !signInAgain) rethrow;
    await refreshGoogleSignIn();
    return await listCloudBackups(signInAgain: false);
  }
}

// The cloud backups for the restore and manage lists, or null when they can't be read. The user sees the reason then.
Future<(List<CloudBackup>, bool)?> getCloudBackupFiles() async {
  if (storageConnection == null) return null;
  try {
    return await listCloudBackups();
  } catch (e) {
    openSnackbar(
      SnackbarMessage(
          title: storageErrorText(e),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.error_outlined
              : Icons.error_rounded),
    );
  }
  return null;
}

// The status line of the Backups section: when the last cloud backup succeeded, or why it failed.
String cloudBackupStatusText() {
  String error = appStateSettings["lastCloudBackupError"] ?? "";
  if (error != "") return "last-cloud-backup-failed".tr() + "\n" + error;
  DateTime? last = lastCloudBackup();
  if (last == null || storageConnection == null) return "";
  return "last-cloud-backup".tr() + " " + getTimeAgo(last);
}

class BackupManagement extends StatefulWidget {
  const BackupManagement({
    Key? key,
    required this.isManaging,
    this.hideDownloadButton = false,
  }) : super(key: key);

  final bool isManaging;
  final bool hideDownloadButton;

  @override
  State<BackupManagement> createState() => _BackupManagementState();
}

class _BackupManagementState extends State<BackupManagement> {
  List<CloudBackup> filesState = [];
  // Whether Cashcaval may see the Backups folder in My Drive.
  bool backupsFolderVisible = true;
  List<int> deletedIndices = [];
  UniqueKey dropDownKey = UniqueKey();
  bool isLoading = true;
  bool autoBackups = appStateSettings["autoBackups"];

  @override
  void initState() {
    super.initState();
    Future.delayed(Duration.zero, () async {
      var backups = await getCloudBackupFiles();
      if (!mounted) return;
      setState(() {
        if (backups != null) {
          filesState = backups.$1;
          backupsFolderVisible = backups.$2;
        }
        isLoading = false;
      });
      if (backups != null) bottomSheetControllerGlobal.snapToExtent(0);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (filesState.length > 0) {
      updateSettings("numBackups", filesState.length, updateGlobalState: false);
    }
    Iterable<MapEntry<int, CloudBackup>> filesMap = filesState.asMap().entries;
    return PopupFramework(
      title:
          widget.isManaging ? "backups".tr() : "restore-a-backup".tr(),
      subtitle: widget.isManaging
          ? (isGoogleDriveStorage
              ? "cloud-backups-location".tr()
              : (storageConnection?.place ?? "") + " / " + backupsFolder)
          : "overwrite-warning".tr(),
      child: Column(
        children: [
          widget.isManaging
              ? SettingsContainerSwitch(
                  enableBorderRadius: true,
                  onSwitched: (value) async {
                    await updateSettings("autoBackups", value,
                        pagesNeedingRefresh: [], updateGlobalState: false);
                    setState(() {
                      autoBackups = value;
                    });
                  },
                  initialValue: appStateSettings["autoBackups"],
                  title: "auto-backups".tr(),
                  description: "auto-backups-tiers-description".tr(),
                  icon: appStateSettings["outlinedIcons"]
                      ? Icons.cloud_done_outlined
                      : Icons.cloud_done_rounded,
                )
              : SizedBox.shrink(),
          backupsFolderVisible == false
              ? SettingsContainer(
                  enableBorderRadius: true,
                  title: "cloud-backups-need-access".tr(),
                  description: "cloud-backup-needs-drive-access".tr(),
                  icon: appStateSettings["outlinedIcons"]
                      ? Icons.folder_off_outlined
                      : Icons.folder_off_rounded,
                  onTap: () async {
                    if (await ensureDriveFileAccess(interactive: true)) {
                      popRoute(context);
                      chooseBackup(context, isManaging: widget.isManaging);
                    }
                  },
                )
              : SizedBox.shrink(),
          widget.isManaging && cloudBackupStatusText() != ""
              ? Padding(
                  padding: const EdgeInsetsDirectional.symmetric(
                      horizontal: 10, vertical: 6),
                  child: TextFont(
                    text: cloudBackupStatusText(),
                    fontSize: 14,
                    maxLines: 5,
                    textColor: getColor(context, "textLight"),
                  ),
                )
              : SizedBox.shrink(),
          if (widget.isManaging) SizedBox(height: 10),
          isLoading
              ? Column(
                  children: [
                    for (int i = 0; i < appStateSettings["numBackups"]; i++)
                      LoadingShimmerDriveFiles(
                          isManaging: widget.isManaging, i: i),
                  ],
                )
              : SizedBox.shrink(),
          ...filesMap
              .map(
                (MapEntry<int, CloudBackup> file) => AnimatedSizeSwitcher(
                  child: deletedIndices.contains(file.key)
                      ? Container(
                          key: ValueKey(1),
                        )
                      : Padding(
                          padding:
                              const EdgeInsetsDirectional.only(bottom: 8.0),
                          child: Tappable(
                            onTap: () async {
                              if (!widget.isManaging) {
                                final result = await openPopup(
                                  context,
                                  title: "load-backup".tr(),
                                  subtitle: getWordedDateShortMore(
                                        file.value.createdAt ?? DateTime.now(),
                                        includeTime: true,
                                        includeYear: true,
                                        showTodayTomorrow: false,
                                      ) +
                                      "\n" +
                                      getWordedTime(
                                          navigatorKey.currentContext?.locale
                                              .toString(),
                                          file.value.createdAt ?? DateTime.now()),
                                  beforeDescriptionWidget: Padding(
                                    padding: const EdgeInsetsDirectional.only(
                                      top: 8,
                                      bottom: 5,
                                    ),
                                    child: CodeBlock(
                                        text: file.value.name),
                                  ),
                                  description: "load-backup-warning".tr(),
                                  icon: appStateSettings["outlinedIcons"]
                                      ? Icons.warning_outlined
                                      : Icons.warning_rounded,
                                  onSubmit: () async {
                                    popRoute(context, true);
                                  },
                                  onSubmitLabel: "load".tr(),
                                  onCancelLabel: "cancel".tr(),
                                  onCancel: () {
                                    popRoute(context);
                                  },
                                );
                                if (result == true)
                                  loadBackup(context, file.value);
                              }
                            },
                            borderRadius: 15,
                            color: appStateSettings["materialYou"]
                                ? Theme.of(context)
                                    .colorScheme
                                    .secondaryContainer
                                : getColor(
                                    context, "lightDarkAccentHeavyLight"),
                            child: Container(
                              padding: EdgeInsetsDirectional.symmetric(
                                  horizontal: 20, vertical: 15),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Row(
                                      children: [
                                        Icon(
                                          appStateSettings["outlinedIcons"]
                                              ? Icons.description_outlined
                                              : Icons.description_rounded,
                                          color: Theme.of(context)
                                              .colorScheme
                                              .secondary,
                                          size: 30,
                                        ),
                                        SizedBox(width: 13),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              TextFont(
                                                text: getTimeAgo(
                                                  file.value.createdAt ?? DateTime.now(),
                                                ).capitalizeFirst,
                                                fontSize: 18,
                                                fontWeight: FontWeight.bold,
                                                maxLines: 2,
                                              ),
                                              TextFont(
                                                text: file.value.name +
                                                    (file.value.isOlder
                                                        ? "\n" +
                                                            "older-backup".tr()
                                                        : ""),
                                                fontSize: 14,
                                                maxLines: 3,
                                              ),
                                              // isSyncBackupFile(
                                              //         file.value.name)
                                              //     ? Padding(
                                              //         padding:
                                              //             const EdgeInsetsDirectional
                                              //                 .only(top: 3),
                                              //         child: TextFont(
                                              //           text:
                                              //               file.value.name ??
                                              //                   "",
                                              //           fontSize: 11,
                                              //           maxLines: 2,
                                              //         ),
                                              //       )
                                              //     : SizedBox.shrink()
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  widget.isManaging
                                      ? Row(
                                          children: [
                                            widget.hideDownloadButton
                                                ? SizedBox.shrink()
                                                : Padding(
                                                    padding:
                                                        const EdgeInsetsDirectional
                                                            .only(
                                                      start: 8.0,
                                                    ),
                                                    child: Builder(
                                                        builder: (boxContext) {
                                                      return ButtonIcon(
                                                        color: appStateSettings[
                                                                "materialYou"]
                                                            ? Theme.of(context)
                                                                .colorScheme
                                                                .onSecondaryContainer
                                                                .withOpacity(
                                                                    0.08)
                                                            : getColor(context,
                                                                    "lightDarkAccentHeavy")
                                                                .withOpacity(
                                                                    0.7),
                                                        onTap: () {
                                                          saveCloudBackupToDevice(
                                                            boxContext:
                                                                boxContext,
                                                            backup: file.value,
                                                          );
                                                        },
                                                        icon: Icons
                                                            .download_rounded,
                                                      );
                                                    }),
                                                  ),
                                            Padding(
                                              padding:
                                                  const EdgeInsetsDirectional
                                                      .only(start: 5),
                                              child: ButtonIcon(
                                                color: appStateSettings[
                                                        "materialYou"]
                                                    ? Theme.of(context)
                                                        .colorScheme
                                                        .onSecondaryContainer
                                                        .withOpacity(0.08)
                                                    : getColor(context,
                                                            "lightDarkAccentHeavy")
                                                        .withOpacity(0.7),
                                                onTap: () {
                                                  openPopup(
                                                    context,
                                                    icon: appStateSettings[
                                                            "outlinedIcons"]
                                                        ? Icons.delete_outlined
                                                        : Icons.delete_rounded,
                                                    title: "delete-backup".tr(),
                                                    subtitle:
                                                        getWordedDateShortMore(
                                                              file.value.createdAt ?? DateTime.now(),
                                                              includeTime: true,
                                                              includeYear: true,
                                                              showTodayTomorrow:
                                                                  false,
                                                            ) +
                                                            "\n" +
                                                            getWordedTime(
                                                                navigatorKey
                                                                    .currentContext
                                                                    ?.locale
                                                                    .toString(),
                                                                file.value.createdAt ?? DateTime.now()),
                                                    beforeDescriptionWidget:
                                                        Padding(
                                                      padding:
                                                          const EdgeInsetsDirectional
                                                              .only(
                                                        top: 8,
                                                        bottom: 5,
                                                      ),
                                                      child: CodeBlock(
                                                        text: file.value.name +
                                                            "\n" +
                                                            (file.value.size /
                                                                    (1024 * 1024))
                                                                .toStringAsFixed(
                                                                    2) +
                                                            " MB",
                                                      ),
                                                    ),
                                                    onSubmit: () async {
                                                      popRoute(context);
                                                      loadingIndeterminateKey
                                                          .currentState
                                                          ?.setVisibility(true);
                                                      await deleteBackup(
                                                          file.value);
                                                      openSnackbar(
                                                        SnackbarMessage(
                                                            title:
                                                                "deleted-backup"
                                                                    .tr(),
                                                            description: file.value.name,
                                                            icon: Icons
                                                                .delete_rounded),
                                                      );
                                                      setState(() {
                                                        deletedIndices
                                                            .add(file.key);
                                                      });
                                                      // bottomSheetControllerGlobal
                                                      //     .snapToExtent(0);
                                                      if (widget.isManaging) {
                                                        await updateSettings(
                                                            "numBackups",
                                                            appStateSettings[
                                                                    "numBackups"] -
                                                                1,
                                                            updateGlobalState:
                                                                false);
                                                      }
                                                      loadingIndeterminateKey
                                                          .currentState
                                                          ?.setVisibility(
                                                              false);
                                                    },
                                                    onSubmitLabel:
                                                        "delete".tr(),
                                                    onCancel: () {
                                                      popRoute(context);
                                                    },
                                                    onCancelLabel:
                                                        "cancel".tr(),
                                                  );
                                                },
                                                icon: appStateSettings[
                                                        "outlinedIcons"]
                                                    ? Icons.close_outlined
                                                    : Icons.close_rounded,
                                              ),
                                            ),
                                          ],
                                        )
                                      : SizedBox.shrink(),
                                ],
                              ),
                            ),
                          ),
                        ),
                ),
              )
              .toList(),
        ],
      ),
    );
  }
}

class LoadingShimmerDriveFiles extends StatelessWidget {
  const LoadingShimmerDriveFiles({
    Key? key,
    required this.isManaging,
    required this.i,
  }) : super(key: key);

  final bool isManaging;
  final int i;

  @override
  Widget build(BuildContext context) {
    return Shimmer.fromColors(
      period:
          Duration(milliseconds: (1000 + randomDouble[i % 10] * 520).toInt()),
      baseColor: appStateSettings["materialYou"]
          ? Theme.of(context).colorScheme.secondaryContainer
          : getColor(context, "lightDarkAccentHeavyLight"),
      highlightColor: appStateSettings["materialYou"]
          ? Theme.of(context).colorScheme.secondaryContainer.withOpacity(0.2)
          : getColor(context, "lightDarkAccentHeavy").withAlpha(20),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(bottom: 8.0),
        child: Tappable(
          onTap: () {},
          borderRadius: 15,
          color: appStateSettings["materialYou"]
              ? Theme.of(context)
                  .colorScheme
                  .secondaryContainer
                  .withOpacity(0.5)
              : getColor(context, "lightDarkAccentHeavy").withOpacity(0.5),
          child: Container(
              padding:
                  EdgeInsetsDirectional.symmetric(horizontal: 20, vertical: 15),
              child: Row(
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        Icon(
                          appStateSettings["outlinedIcons"]
                              ? Icons.description_outlined
                              : Icons.description_rounded,
                          color: Theme.of(context).colorScheme.secondary,
                          size: 30,
                        ),
                        SizedBox(width: 13),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Container(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadiusDirectional.all(
                                      Radius.circular(5)),
                                  color: Colors.white,
                                ),
                                height: 20,
                                width: 70 + randomDouble[i % 10] * 120 + 13,
                              ),
                              SizedBox(height: 6),
                              Container(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadiusDirectional.all(
                                      Radius.circular(5)),
                                  color: Colors.white,
                                ),
                                height: 14,
                                width: 90 + randomDouble[i % 10] * 120,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(width: 13),
                  isManaging
                      ? Row(
                          children: [
                            ButtonIcon(
                                onTap: () {},
                                icon: appStateSettings["outlinedIcons"]
                                    ? Icons.close_outlined
                                    : Icons.close_rounded),
                            SizedBox(width: 5),
                            ButtonIcon(
                                onTap: () {},
                                icon: appStateSettings["outlinedIcons"]
                                    ? Icons.close_outlined
                                    : Icons.close_rounded),
                          ],
                        )
                      : SizedBox.shrink(),
                ],
              )),
        ),
      ),
    );
  }
}

Future<void> saveCloudBackupToDevice({
  required BuildContext boxContext,
  required CloudBackup backup,
}) {
  String fileName = "cashcaval-" +
      (backup.name +
              cleanFileNameString(
                  (backup.createdAt ?? DateTime.now()).toString()))
          .replaceAll(".sqlite", "") +
      ".sql";
  return askToSaveFile(
    boxContext,
    fileName: fileName,
    onSave: (folder) => _downloadCloudBackup(
      boxContext: boxContext,
      backup: backup,
      fileName: fileName,
      folder: folder,
    ),
  );
}

Future<void> _downloadCloudBackup({
  required BuildContext boxContext,
  required CloudBackup backup,
  required String fileName,
  required UserFolder? folder,
}) async {
  Uint8List content;
  try {
    content = await backup.read();
  } catch (e) {
    openSnackbar(SnackbarMessage(
      title: "error-downloading".tr(),
      description: e.toString(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.error_outlined
          : Icons.error_rounded,
    ));
    return;
  }
  await saveFile(
    boxContext: boxContext,
    dataStore: content,
    dataString: null,
    fileName: fileName,
    successMessage: "backup-downloaded-success".tr(),
    errorMessage: "error-downloading".tr(),
    folder: folder,
  );
}

bool openBackupReminderPopupCheck(BuildContext context) {
  if (storageConnection == null &&
      ((appStateSettings["numLogins"] + 1) % 7 == 0) &&
      appStateSettings["canShowBackupReminderPopup"] == true) {
    openPopup(
      context,
      icon: appStateSettings["outlinedIcons"]
          ? Icons.cloud_sync_outlined
          : Icons.cloud_sync_rounded,
      title: "backup-your-data-reminder".tr(),
      description: "backup-your-data-reminder-description".tr() +
          " " +
          [for (StorageKind kind in StorageKind.values) storageLabel(kind)]
              .join(" / "),
      onSubmitLabel: "backup".tr().capitalizeFirst,
      onSubmit: () async {
        popRoute(context);
        pushRoute(context, AccountsPage());
      },
      onCancelLabel: "never".tr().capitalizeFirst,
      onCancel: () async {
        popRoute(context);
        await updateSettings("canShowBackupReminderPopup", false,
            updateGlobalState: false);
      },
      onExtraLabel: "later".tr().capitalizeFirst,
      onExtra: () {
        popRoute(context);
      },
    );
    return true;
  }
  return false;
}

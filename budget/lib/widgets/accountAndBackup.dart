import 'dart:async';
import 'dart:convert';
import 'package:budget/colors.dart';
import 'package:budget/database/generatePreviewData.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/main.dart';
import 'package:budget/pages/aboutPage.dart';
import 'package:budget/pages/accountsPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/googleDriveAccessRefused.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/sharedSync.dart';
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
import 'package:budget/struct/cloudBackups.dart';
import 'package:budget/struct/driveFolders.dart';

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

class GoogleAuthClient extends http.BaseClient {
  final Map<String, String> _headers;
  final http.Client _client = new http.Client();
  GoogleAuthClient(this._headers);
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    return _client.send(request..headers.addAll(_headers));
  }
}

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
// when the user is not signed in or has not granted the scopes.
Future<Map<String, String>> googleAuthHeaders(
    {bool promptIfNecessary = false}) async {
  if (googleUser == null) throw ("Not signed in to Google");
  if (kIsWeb) {
    WebGoogleToken? token =
        await _webGoogleTokenFor(googleScopes, interactive: promptIfNecessary);
    if (token == null) throw ("Google Drive access was not granted");
    return {"Authorization": "Bearer " + token.accessToken};
  }
  String? token = await googleUser!
      .accessTokenFor(googleScopes, prompt: promptIfNecessary);
  if (token == null) throw ("Google Drive access was not granted");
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
      await updateSettings("shouldSyncSettings", true, updateGlobalState: false);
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

void refreshUIAfterLoginChange() {
  sidebarStateKey.currentState?.refreshState();
  accountsPageStateKey.currentState?.refreshState();
  settingsGoogleAccountLoginButtonKey.currentState?.refreshState();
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

// Signs in again after Google refused the current credentials. Off web, this drops the access token
// that Google refused and asks Google for a new one for the same account without any UI. Returns
// whether that worked. A missing grant makes the Home banner ask the user to sign in.
Future<bool> refreshGoogleSignIn() async {
  if (kIsWeb) {
    await signOutGoogle(forgetAccount: false);
    await signInGoogle(silentSignIn: false);
    return true;
  }
  try {
    String? refused = await googleUser?.accessTokenFor(googleScopes);
    if (refused != null) {
      await signIn.GoogleSignIn.instance.authorizationClient
          .clearAuthorizationToken(accessToken: refused);
    }
  } catch (e) {
    print("Dropping the refused Google token failed: " + e.toString());
  }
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
    if (appStateSettings["username"] == "" && googleUser != null) {
      await updateSettings("username", googleUser?.displayName ?? "",
          pagesNeedingRefresh: [0], updateGlobalState: false);
    }
    if (googleUser != null) {
      loadingIndeterminateKey.currentState?.setVisibility(true);
      await syncData(context);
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

Future<void> createBackupInBackground(context) async {
  if (appStateSettings["hasSignedIn"] == false) return;
  if (errorSigningInDuringCloud == true) return;
  if (kIsWeb && !entireAppLoaded) return;
  // print(entireAppLoaded);
  print("Last backup: " + appStateSettings["lastBackup"]);
  //Only run this once, don't run again if the global state changes (e.g. when changing a setting)
  // Update: Does this still run when global state changes? I don't think so...
  // If the entire app is loaded and we want to do an auto backup, lets do it no matter what!
  // if (entireAppLoaded == false || entireAppLoaded) {
  // One automatic cloud backup a day; rotation keeps them in tiers (backupRetention.dart).
  if (appStateSettings["autoBackups"] == true) {
    DateTime lastUpdate = DateTime.parse(appStateSettings["lastBackup"]);
    DateTime nextPlannedBackup = lastUpdate.add(Duration(days: 1));
    print("next backup planned on " + nextPlannedBackup.toString());
    if (DateTime.now().millisecondsSinceEpoch >=
        nextPlannedBackup.millisecondsSinceEpoch) {
      print("auto backing up");

      bool hasSignedIn = false;
      if (googleUser == null) {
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
    }
  }
  // }
  return;
}

Future forceDeleteDB() async {
  await deleteDefaultDB();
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
        await openLoadingPopupTryCatch(() async {
          await forceDeleteDB();
          await sharedPreferences.clear();
        });
        restartAppPopup(context);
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

  try {
    // Backups go to a folder in My Drive, which needs the drive.file scope. An automatic backup
    // cannot ask for it, so it stops and the home page asks the user to sign in.
    if (!await ensureDriveFileAccess(interactive: silentBackup != true)) {
      throw DriveFileAccessMissing();
    }
    DBFileInfo currentDBFileInfo = await getCurrentDBFileInfo();

    final authHeaders = await googleAuthHeaders();
    final authenticateClient = GoogleAuthClient(authHeaders);
    final driveApi = drive.DriveApi(authenticateClient);
    CloudBackups backups = CloudBackups(DriveApiFiles(driveApi));

    DateTime now = DateTime.now();
    String name = cloudBackupName(
        now, getCurrentDeviceName(), schemaVersionGlobal,
        manual: silentBackup != true);
    await backups.upload(name, currentDBFileInfo.dbFileBytes, now: now);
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
    await recordCloudBackupResult(
        error: e.toString(),
        needsSignIn: expired || e is DriveFileAccessMissing);
    if (expired) {
      await refreshGoogleSignIn();
    } else if (e is! DriveFileAccessMissing || silentBackup != true) {
      openSnackbar(
        SnackbarMessage(
            title: e.toString(),
            icon: appStateSettings["outlinedIcons"]
                ? Icons.error_outlined
                : Icons.error_rounded),
      );
    }
  }
}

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

Future<void> deleteBackup(drive.DriveApi driveApi, String fileId) async {
  try {
    await driveApi.files.delete(fileId);
  } catch (e) {
    openSnackbar(SnackbarMessage(title: e.toString()));
  }
}

Future<void> chooseBackup(context,
    {bool isManaging = false,
    bool isClientSync = false,
    bool hideDownloadButton = false}) async {
  try {
    openBottomSheet(
      context,
      BackupManagement(
        isManaging: isManaging,
        isClientSync: isClientSync,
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

Future<void> loadBackup(
    BuildContext context, drive.DriveApi driveApi, drive.File file) async {
  try {
    openLoadingPopup(context);

    await cancelAndPreventSyncOperation();

    List<int> dataStore = [];
    dynamic response = await driveApi.files
        .get(file.id ?? "", downloadOptions: drive.DownloadOptions.fullMedia);
    response.stream.listen(
      (data) {
        // print("Data: ${data.length}");
        dataStore.insertAll(dataStore.length, data);
      },
      onDone: () async {
        String? problem = databaseFileProblem(Uint8List.fromList(dataStore));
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
        await overwriteDefaultDB(Uint8List.fromList(dataStore));

        // if this is added, it doesn't restore the database properly on web
        // await database.close();
        popRoute(context);
        await resetLanguageToSystem(context);
        await updateSettings("databaseJustImported", true,
            pagesNeedingRefresh: [], updateGlobalState: false);
        print(appStateSettings);
        openSnackbar(
          SnackbarMessage(
              title: "backup-restored".tr(),
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.settings_backup_restore_outlined
                  : Icons.settings_backup_restore_rounded),
        );
        popRoute(context);
        restartAppPopup(
          context,
          description: kIsWeb
              ? "refresh-required-to-load-backup".tr()
              : "restart-required-to-load-backup".tr(),
          // codeBlock: file.name.toString() +
          //     (file.modifiedTime == null
          //         ? ""
          //         : ("\n" +
          //             getWordedDateShort(
          //               file.modifiedTime!,
          //               showTodayTomorrow: false,
          //               includeYear: true,
          //             ))),
        );
      },
      onError: (error) {
        openSnackbar(
          SnackbarMessage(
              title: error.toString(),
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.error_outlined
                  : Icons.error_rounded),
        );
      },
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

class GoogleAccountLoginButton extends StatefulWidget {
  const GoogleAccountLoginButton({
    super.key,
    this.navigationSidebarButton = false,
    this.isButtonSelected = false,
    this.isOutlinedButton = true,
    this.forceButtonName,
  });
  final bool navigationSidebarButton;
  final bool isButtonSelected;
  final bool isOutlinedButton;
  final String? forceButtonName;

  @override
  State<GoogleAccountLoginButton> createState() =>
      GoogleAccountLoginButtonState();
}

class GoogleAccountLoginButtonState extends State<GoogleAccountLoginButton> {
  void refreshState() {
    setState(() {});
  }

  void openPage({VoidCallback? onNext}) {
    if (widget.navigationSidebarButton) {
      pageNavigationFrameworkKey.currentState!
          .changePage(8, switchNavbar: true);
      appStateKey.currentState?.refreshAppState();
    } else {
      if (onNext != null) onNext();
    }
  }

  void loginWithSync({VoidCallback? onNext}) {
    signInAndSync(
      widget.navigationSidebarButton
          ? navigatorKey.currentContext ?? context
          : context,
      next: () {
        setState(() {});
        openPage(onNext: onNext);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.navigationSidebarButton == true) {
      return AnimatedSwitcher(
        duration: Duration(milliseconds: 600),
        child: googleUser == null
            ? getPlatform() == PlatformOS.isIOS
                ? NavigationSidebarButton(
                    key: ValueKey("login"),
                    label: "backup".tr(),
                    icon: MoreIcons.google_drive,
                    iconScale: 0.87,
                    onTap: loginWithSync,
                    isSelected: false,
                  )
                : NavigationSidebarButton(
                    key: ValueKey("login"),
                    label: "login".tr(),
                    icon: MoreIcons.google,
                    onTap: loginWithSync,
                    isSelected: false,
                  )
            : getPlatform() == PlatformOS.isIOS
                ? NavigationSidebarButton(
                    key: ValueKey("user"),
                    label: "backup".tr(),
                    icon: MoreIcons.google_drive,
                    iconScale: 0.87,
                    onTap: openPage,
                    isSelected: widget.isButtonSelected,
                  )
                : NavigationSidebarButton(
                    key: ValueKey("user"),
                    label: googleUser!.label,
                    icon: widget.forceButtonName == null
                        ? appStateSettings["outlinedIcons"]
                            ? Icons.person_outlined
                            : Icons.person_rounded
                        : MoreIcons.google_drive,
                    iconScale: widget.forceButtonName == null ? 1 : 0.87,
                    onTap: openPage,
                    isSelected: widget.isButtonSelected,
                  ),
      );
    }
    return googleUser == null
        ? getPlatform() == PlatformOS.isIOS
            ? SettingsContainerOpenPage(
                openPage: AccountsPage(),
                isOutlined: widget.isOutlinedButton,
                onTap: (openContainer) {
                  loginWithSync(onNext: openContainer);
                },
                title: widget.forceButtonName ?? "backup".tr(),
                icon: MoreIcons.google_drive,
                iconScale: 0.87,
              )
            : SettingsContainerOpenPage(
                openPage: AccountsPage(),
                isOutlined: widget.isOutlinedButton,
                onTap: (openContainer) {
                  loginWithSync(onNext: openContainer);
                },
                title: widget.forceButtonName ?? "login".tr(),
                icon: widget.forceButtonName == null
                    ? MoreIcons.google
                    : MoreIcons.google_drive,
                iconScale: widget.forceButtonName == null ? 1 : 0.87,
              )
        : getPlatform() == PlatformOS.isIOS
            ? SettingsContainerOpenPage(
                openPage: AccountsPage(),
                title: widget.forceButtonName ?? "backup".tr(),
                icon: MoreIcons.google_drive,
                isOutlined: widget.isOutlinedButton,
                iconScale: 0.87,
              )
            : SettingsContainerOpenPage(
                openPage: AccountsPage(),
                title: widget.forceButtonName ?? googleUser!.label,
                icon: widget.forceButtonName == null
                    ? appStateSettings["outlinedIcons"]
                        ? Icons.person_outlined
                        : Icons.person_rounded
                    : MoreIcons.google_drive,
                iconScale: widget.forceButtonName == null ? 1 : 0.87,
                isOutlined: widget.isOutlinedButton,
              );
  }
}

// Lists the files of the appDataFolder, including the ones in the sync folder, but not the folder.
const String appDataFilesQuery =
    "mimeType != 'application/vnd.google-apps.folder' and trashed = false";

Future<(drive.DriveApi? driveApi, List<drive.File>?)> getDriveFiles() async {
  try {
    final authHeaders = await googleAuthHeaders();
    final authenticateClient = GoogleAuthClient(authHeaders);
    drive.DriveApi driveApi = drive.DriveApi(authenticateClient);

    drive.FileList fileList = await driveApi.files.list(
        spaces: 'appDataFolder',
        q: appDataFilesQuery,
        orderBy: 'modifiedTime desc',
        $fields: 'files(id, name, modifiedTime, size)');
    return (driveApi, fileList.files);
  } catch (e) {
    if (e is DetailedApiRequestError && e.status == 401) {
      await refreshGoogleSignIn();
      return await getDriveFiles();
    } else if (e is PlatformException) {
      await refreshGoogleSignIn();
      return await getDriveFiles();
    } else {
      openSnackbar(
        SnackbarMessage(
            title: e.toString(),
            icon: appStateSettings["outlinedIcons"]
                ? Icons.error_outlined
                : Icons.error_rounded),
      );
    }
  }
  return (null, null);
}

// The cloud backups for the restore and manage lists: the Backups folder first, then the older backups
// of the app-data folder, whose ids the set holds. Without the drive.file scope Cashcaval cannot see the
// Backups folder; the last field is then false and the list holds the older backups only.
Future<(drive.DriveApi?, List<drive.File>?, Set<String>, bool)>
    getCloudBackupFiles() async {
  try {
    bool folderVisible = await ensureDriveFileAccess();
    drive.DriveApi driveApi =
        drive.DriveApi(GoogleAuthClient(await googleAuthHeaders()));
    CloudBackups backups = CloudBackups(DriveApiFiles(driveApi));
    List<drive.File> current = folderVisible ? await backups.list() : [];
    List<drive.File> older = await backups.listOlder(isSyncBackupFile);
    return (
      driveApi,
      [...current, ...older],
      {for (drive.File file in older) file.id ?? ""},
      folderVisible,
    );
  } catch (e) {
    print("Error listing cloud backups: " + e.toString());
    if ((e is DetailedApiRequestError && e.status == 401) ||
        e is PlatformException) {
      await refreshGoogleSignIn();
      return await getCloudBackupFiles();
    }
    openSnackbar(
      SnackbarMessage(
          title: e.toString(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.error_outlined
              : Icons.error_rounded),
    );
  }
  return (null, null, <String>{}, false);
}

// The status line of the Backups section: when the last cloud backup succeeded, or why it failed.
String cloudBackupStatusText() {
  String error = appStateSettings["lastCloudBackupError"] ?? "";
  if (error != "") return "last-cloud-backup-failed".tr() + "\n" + error;
  DateTime? last = DateTime.tryParse(appStateSettings["lastBackup"] ?? "");
  if (last == null || appStateSettings["hasSignedIn"] != true) return "";
  return "last-cloud-backup".tr() + " " + getTimeAgo(last);
}

class BackupManagement extends StatefulWidget {
  const BackupManagement({
    Key? key,
    required this.isManaging,
    required this.isClientSync,
    this.hideDownloadButton = false,
  }) : super(key: key);

  final bool isManaging;
  final bool isClientSync;
  final bool hideDownloadButton;

  @override
  State<BackupManagement> createState() => _BackupManagementState();
}

class _BackupManagementState extends State<BackupManagement> {
  List<drive.File> filesState = [];
  // The older backups, from the app-data folder.
  Set<String> olderBackupIds = {};
  // Whether Cashcaval may see the Backups folder in My Drive.
  bool backupsFolderVisible = true;
  List<int> deletedIndices = [];
  late drive.DriveApi driveApiState;
  UniqueKey dropDownKey = UniqueKey();
  bool isLoading = true;
  bool autoBackups = appStateSettings["autoBackups"];
  bool backupSync = appStateSettings["backupSync"];

  @override
  void initState() {
    super.initState();
    Future.delayed(Duration.zero, () async {
      (drive.DriveApi?, List<drive.File>?) result;
      if (widget.isClientSync) {
        result = await getDriveFiles();
      } else {
        var backups = await getCloudBackupFiles();
        result = (backups.$1, backups.$2);
        olderBackupIds = backups.$3;
        backupsFolderVisible = backups.$4;
      }
      drive.DriveApi? driveApi = result.$1;
      List<drive.File>? files = result.$2;
      if (files == null || driveApi == null) {
        setState(() {
          filesState = [];
          isLoading = false;
        });
      } else {
        setState(() {
          filesState = files;
          driveApiState = driveApi;
          isLoading = false;
        });
        bottomSheetControllerGlobal.snapToExtent(0);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isClientSync) {
      if (filesState.length > 0) {
        filesState = filesState
            .where((file) =>
                file.name == syncDatabaseName || isLegacySyncFile(file.name))
            .toList();
        updateSettings("devicesHaveBeenSynced", filesState.length,
            updateGlobalState: false);
      }
    } else {
      if (filesState.length > 0) {
        filesState =
            filesState.where((file) => !isSyncBackupFile(file.name)).toList();
        updateSettings("numBackups", filesState.length,
            updateGlobalState: false);
      }
    }
    Iterable<MapEntry<int, drive.File>> filesMap = filesState.asMap().entries;
    return PopupFramework(
      title: widget.isClientSync
          ? "devices".tr().capitalizeFirst
          : widget.isManaging
              ? "backups".tr()
              : "restore-a-backup".tr(),
      subtitle: widget.isClientSync
          ? "manage-syncing-info".tr()
          : widget.isManaging
              ? "cloud-backups-location".tr()
              : "overwrite-warning".tr(),
      child: Column(
        children: [
          widget.isClientSync && kIsWeb == false
              ? Row(
                  children: [
                    Expanded(
                      child: AboutInfoBox(
                        title: "web-app".tr(),
                        link: "https://cashcaval.cvjd.me/",
                        color: appStateSettings["materialYou"]
                            ? Theme.of(context).colorScheme.secondaryContainer
                            : getColor(context, "lightDarkAccentHeavyLight"),
                        padding: EdgeInsetsDirectional.only(
                          start: 5,
                          end: 5,
                          bottom: 10,
                          top: 5,
                        ),
                      ),
                    ),
                  ],
                )
              : SizedBox.shrink(),
          widget.isManaging && widget.isClientSync == false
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
          widget.isClientSync == false && backupsFolderVisible == false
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
          widget.isManaging &&
                  widget.isClientSync == false &&
                  cloudBackupStatusText() != ""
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
          widget.isClientSync
              ? SettingsContainerSwitch(
                  enableBorderRadius: true,
                  onSwitched: (value) async {
                    // Only update global is the sidebar is shown
                    await updateSettings("backupSync", value,
                        pagesNeedingRefresh: [], updateGlobalState: false);
                    sidebarStateKey.currentState?.refreshState();
                    setState(() {
                      backupSync = value;
                    });
                    // Future.delayed(Duration(milliseconds: 100), () {
                    //   bottomSheetControllerGlobal.snapToExtent(0);
                    // });
                  },
                  initialValue: appStateSettings["backupSync"],
                  title: "sync-data".tr(),
                  description: "sync-data-description".tr(),
                  icon: appStateSettings["outlinedIcons"]
                      ? Icons.cloud_sync_outlined
                      : Icons.cloud_sync_rounded,
                )
              : SizedBox.shrink(),
          // Only allow sync on every change for web
          // Only on web, disabled automatically in initializeSettings if not web
          widget.isClientSync && kIsWeb
              ? AnimatedExpanded(
                  expand: backupSync,
                  child: SettingsContainerSwitch(
                    enableBorderRadius: true,
                    onSwitched: (value) async {
                      await updateSettings("syncEveryChange", value,
                          pagesNeedingRefresh: [], updateGlobalState: false);
                    },
                    initialValue: appStateSettings["syncEveryChange"],
                    title: "sync-every-change".tr(),
                    descriptionWithValue: (value) {
                      return value
                          ? "sync-every-change-description1".tr()
                          : "sync-every-change-description2".tr();
                    },
                    icon: appStateSettings["outlinedIcons"]
                        ? Icons.all_inbox_outlined
                        : Icons.all_inbox_rounded,
                  ),
                )
              : SizedBox.shrink(),
          if ((widget.isManaging == false && widget.isClientSync == false) ==
              false)
            SizedBox(height: 10),
          isLoading
              ? Column(
                  children: [
                    for (int i = 0;
                        i <
                            (widget.isClientSync
                                ? appStateSettings["devicesHaveBeenSynced"]
                                : appStateSettings["numBackups"]);
                        i++)
                      LoadingShimmerDriveFiles(
                          isManaging: widget.isManaging, i: i),
                  ],
                )
              : SizedBox.shrink(),
          ...filesMap
              .map(
                (MapEntry<int, drive.File> file) => AnimatedSizeSwitcher(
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
                                        (file.value.modifiedTime ??
                                                DateTime.now())
                                            .toLocal(),
                                        includeTime: true,
                                        includeYear: true,
                                        showTodayTomorrow: false,
                                      ) +
                                      "\n" +
                                      getWordedTime(
                                          navigatorKey.currentContext?.locale
                                              .toString(),
                                          (file.value.modifiedTime ??
                                                  DateTime.now())
                                              .toLocal()),
                                  beforeDescriptionWidget: Padding(
                                    padding: const EdgeInsetsDirectional.only(
                                      top: 8,
                                      bottom: 5,
                                    ),
                                    child: CodeBlock(
                                        text: (file.value.name ?? "No name")),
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
                                  loadBackup(
                                      context, driveApiState, file.value);
                              }
                              // else {
                              //   await openPopup(
                              //     context,
                              //     title: "Backup Details",
                              //     description: (file.value.name ?? "") +
                              //         "\n" +
                              //         (file.value.size ?? "") +
                              //         "\n" +
                              //         (file.value.description ?? ""),
                              //     icon: appStateSettings["outlinedIcons"] ? Icons.warning_outlined : Icons.warning_rounded,
                              //     onSubmit: () async {
                              //       popRoute(context, true);
                              //     },
                              //     onSubmitLabel: "Close",
                              //   );
                              // }
                            },
                            borderRadius: 15,
                            color: widget.isClientSync &&
                                    file.value.name == syncDatabaseName
                                ? Theme.of(context)
                                    .colorScheme
                                    .primary
                                    .withOpacity(0.4)
                                : appStateSettings["materialYou"]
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
                                          widget.isClientSync
                                              ? appStateSettings[
                                                      "outlinedIcons"]
                                                  ? Icons.devices_outlined
                                                  : Icons.devices_rounded
                                              : appStateSettings[
                                                      "outlinedIcons"]
                                                  ? Icons.description_outlined
                                                  : Icons.description_rounded,
                                          color: Theme.of(context)
                                              .colorScheme
                                              .secondary,
                                          size: 30,
                                        ),
                                        SizedBox(
                                            width:
                                                widget.isClientSync ? 17 : 13),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              TextFont(
                                                text: getTimeAgo(
                                                  (file.value.modifiedTime ??
                                                          DateTime.now())
                                                      .toLocal(),
                                                ).capitalizeFirst,
                                                fontSize: 18,
                                                fontWeight: FontWeight.bold,
                                                maxLines: 2,
                                              ),
                                              TextFont(
                                                text: (file.value.name ==
                                                        syncDatabaseName
                                                    ? "shared-sync-database"
                                                        .tr()
                                                    : isLegacySyncFile(
                                                            file.value.name)
                                                        ? getDeviceFromSyncBackupFileName(
                                                                file.value
                                                                    .name) +
                                                            " " +
                                                            "old-sync-file"
                                                                .tr()
                                                        : (file.value.name ??
                                                                "No name") +
                                                            (olderBackupIds
                                                                    .contains(
                                                                        file.value
                                                                            .id)
                                                                ? "\n" +
                                                                    "older-backup"
                                                                        .tr()
                                                                : "")),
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
                                                          saveDriveFileToDevice(
                                                            boxContext:
                                                                boxContext,
                                                            driveApi:
                                                                driveApiState,
                                                            fileToSave:
                                                                file.value,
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
                                                              (file.value.modifiedTime ??
                                                                      DateTime
                                                                          .now())
                                                                  .toLocal(),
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
                                                                (file.value.modifiedTime ??
                                                                        DateTime
                                                                            .now())
                                                                    .toLocal()),
                                                    beforeDescriptionWidget:
                                                        Padding(
                                                      padding:
                                                          const EdgeInsetsDirectional
                                                              .only(
                                                        top: 8,
                                                        bottom: 5,
                                                      ),
                                                      child: CodeBlock(
                                                        text: (file.value
                                                                    .name ??
                                                                "No name") +
                                                            "\n" +
                                                            convertBytesToMB(file
                                                                        .value
                                                                        .size ??
                                                                    "0")
                                                                .toStringAsFixed(
                                                                    2) +
                                                            " MB",
                                                      ),
                                                    ),
                                                    description: (widget
                                                                .isClientSync &&
                                                            file.value.name ==
                                                                syncDatabaseName
                                                        ? "reset-sync-description"
                                                            .tr()
                                                        : null),
                                                    onSubmit: () async {
                                                      popRoute(context);
                                                      loadingIndeterminateKey
                                                          .currentState
                                                          ?.setVisibility(true);
                                                      await deleteBackup(
                                                          driveApiState,
                                                          file.value.id ?? "");
                                                      openSnackbar(
                                                        SnackbarMessage(
                                                            title:
                                                                "deleted-backup"
                                                                    .tr(),
                                                            description: (file
                                                                    .value
                                                                    .name ??
                                                                "No name"),
                                                            icon: Icons
                                                                .delete_rounded),
                                                      );
                                                      setState(() {
                                                        deletedIndices
                                                            .add(file.key);
                                                      });
                                                      // bottomSheetControllerGlobal
                                                      //     .snapToExtent(0);
                                                      if (widget.isClientSync)
                                                        await updateSettings(
                                                            "devicesHaveBeenSynced",
                                                            appStateSettings[
                                                                    "devicesHaveBeenSynced"] -
                                                                1,
                                                            updateGlobalState:
                                                                false);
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

double convertBytesToMB(String bytesString) {
  try {
    int bytes = int.parse(bytesString);
    double megabytes = bytes / (1024 * 1024);
    return megabytes;
  } catch (e) {
    print("Error parsing bytes string: $e");
    return 0.0; // or throw an exception, depending on your requirements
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

Future<bool> saveDriveFileToDevice({
  required BuildContext boxContext,
  required drive.DriveApi driveApi,
  required drive.File fileToSave,
}) async {
  List<int> dataStore = [];
  dynamic response = await driveApi.files
      .get(fileToSave.id!, downloadOptions: drive.DownloadOptions.fullMedia);
  await for (var data in response.stream) {
    dataStore.insertAll(dataStore.length, data);
  }
  String fileName = "cashcaval-" +
      ((fileToSave.name ?? "") +
              cleanFileNameString(
                  (fileToSave.modifiedTime ?? DateTime.now()).toString()))
          .replaceAll(".sqlite", "") +
      ".sql";

  return await saveFile(
    boxContext: boxContext,
    dataStore: dataStore,
    dataString: null,
    fileName: fileName,
    successMessage: "backup-downloaded-success".tr(),
    errorMessage: "error-downloading".tr(),
  );
}

bool openBackupReminderPopupCheck(BuildContext context) {
  if ((appStateSettings["currentUserEmail"] == null ||
          appStateSettings["currentUserEmail"] == "") &&
      ((appStateSettings["numLogins"] + 1) % 7 == 0) &&
      appStateSettings["canShowBackupReminderPopup"] == true) {
    openPopup(
      context,
      icon: MoreIcons.google_drive,
      iconScale: 0.9,
      title: "backup-your-data-reminder".tr(),
      description: "backup-your-data-reminder-description".tr() +
          " " +
          "google-drive".tr(),
      onSubmitLabel: "backup".tr().capitalizeFirst,
      onSubmit: () async {
        popRoute(context);
        await signInAndSync(context, next: () {});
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

import 'dart:async';
import 'dart:convert';

import 'package:budget/struct/googleDriveAccessRefused.dart';
import 'package:budget/struct/webGoogleToken.dart';
import 'package:google_identity_services_web/oauth2.dart';
import 'package:http/http.dart' as http;
import 'package:web/web.dart' as web;

const String _storageKey = 'cashcaval.googleAuth';

Map<String, dynamic> _stored() {
  String? value = web.window.localStorage.getItem(_storageKey);
  if (value == null) return {};
  try {
    return Map<String, dynamic>.from(json.decode(value));
  } catch (e) {
    return {};
  }
}

// Returns the stored token, expired or not.
WebGoogleToken? storedWebGoogleToken() {
  Map<String, dynamic> stored = _stored();
  Object? accessToken = stored["accessToken"];
  Object? expiresAt = stored["expiresAt"];
  if (accessToken is! String || expiresAt is! int) return null;
  return WebGoogleToken(
    accessToken: accessToken,
    expiresAt: DateTime.fromMillisecondsSinceEpoch(expiresAt),
    scopes: List<String>.from(stored["scopes"] ?? []),
  );
}

WebGoogleProfile? storedWebGoogleProfile() {
  Map<String, dynamic> stored = _stored();
  Object? email = stored["email"];
  if (email is! String || email == "") return null;
  Object? name = stored["name"];
  Object? photoUrl = stored["photoUrl"];
  return WebGoogleProfile(
    email: email,
    name: name is String ? name : null,
    photoUrl: photoUrl is String ? photoUrl : null,
  );
}

Map<String, dynamic> _profileJSON(WebGoogleProfile? profile) => {
      "email": profile?.email,
      "name": profile?.name,
      "photoUrl": profile?.photoUrl,
    };

// Whether Cashcaval's server holds a session for this browser, so it can renew the token without the
// user. Set when a sign-in through the server keeps one, cleared when the server reports none.
bool storedWebGoogleSession() => _stored()["session"] == true;

// Stores the token. Without a profile, the stored account stays; without session, the stored
// session flag stays.
void storeWebGoogleToken(WebGoogleToken token,
    {WebGoogleProfile? profile, bool? session}) {
  web.window.localStorage.setItem(
    _storageKey,
    json.encode({
      ..._profileJSON(profile ?? storedWebGoogleProfile()),
      "accessToken": token.accessToken,
      "expiresAt": token.expiresAt.millisecondsSinceEpoch,
      "scopes": token.scopes,
      "session": session ?? storedWebGoogleSession(),
    }),
  );
}

// Forgets the token. With keepAccount, the account and the session flag stay.
void clearWebGoogleToken({bool keepAccount = false}) {
  WebGoogleProfile? profile = storedWebGoogleProfile();
  if (keepAccount && profile != null) {
    web.window.localStorage.setItem(
        _storageKey,
        json.encode({
          ..._profileJSON(profile),
          "session": storedWebGoogleSession(),
        }));
  } else {
    web.window.localStorage.removeItem(_storageKey);
  }
}

const String _declinedKey = 'cashcaval.googleSessionDeclined';

// When the user last answered "Later" to keeping this browser signed in, or null.
DateTime? webGoogleSessionDeclinedAt() =>
    DateTime.tryParse(web.window.localStorage.getItem(_declinedKey) ?? "");

void markWebGoogleSessionDeclined() => web.window.localStorage
    .setItem(_declinedKey, DateTime.now().toIso8601String());

void _setStoredSession(bool session) {
  Map<String, dynamic> stored = _stored();
  if (stored.isEmpty) return;
  stored["session"] = session;
  web.window.localStorage.setItem(_storageKey, json.encode(stored));
}

// Opens Google's authorization popup for the scopes. Google asks for consent only the first time, and
// skips the account chooser when loginHint names a signed-in account. Call it from a user action, or
// the browser may block the popup.
Future<WebGoogleToken> requestWebGoogleToken(String clientId, List<String> scopes,
    {String? loginHint}) {
  Completer<WebGoogleToken> completer = Completer<WebGoogleToken>();
  TokenClient client = oauth2.initTokenClient(TokenClientConfig(
    client_id: clientId,
    scope: scopes,
    prompt: '',
    login_hint: loginHint,
    include_granted_scopes: true,
    callback: (TokenResponse response) {
      String? accessToken = response.access_token;
      if (response.error != null || accessToken == null) {
        completer.completeError(
            "Google sign-in failed: " + (response.error ?? "no access token"));
      } else if (!oauth2.hasGrantedAllScopes(response, scopes)) {
        completer.completeError(const GoogleDriveAccessRefused());
      } else {
        completer.complete(WebGoogleToken(
          accessToken: accessToken,
          expiresAt:
              DateTime.now().add(Duration(seconds: response.expires_in ?? 3599)),
          scopes: response.scope,
        ));
      }
    },
    error_callback: (GoogleIdentityServicesError? error) {
      completer.completeError("Google sign-in failed: " +
          (error?.message ?? error?.type.name ?? "unknown error"));
    },
  ));
  client.requestAccessToken();
  return completer.future;
}

// Cashcaval's server on the same site (server/cashcaval-server, at /api/auth/google). It exchanges the code
// from Google's sign-in popup with the client secret, keeps the refresh token in a cookie that the
// page cannot read, and answers with fresh access tokens from it. A copy of the web app served
// without the server, such as a local build, signs in with the token popup above instead.
Future<bool>? _serverAvailable;

// Whether the site answers /api/health. Asked once per page load.
Future<bool> webGoogleServerAvailable() => _serverAvailable ??= () async {
      try {
        http.Response response = await http
            .get(Uri.base.resolve("/api/health"))
            .timeout(const Duration(seconds: 5));
        if (response.statusCode != 200) return false;
        Object? body = json.decode(response.body);
        return body is Map && body["ok"] == true;
      } catch (e) {
        return false;
      }
    }();

// Posts to an auth route of Cashcaval's server. The browser adds the page's Origin and sends the
// session cookie; X-Requested-With proves the request comes from the page's own script, as Google's
// guide for the popup code flow asks.
Future<http.Response> _postToServer(String route, [Map<String, Object?>? body]) =>
    http.post(
      Uri.base.resolve("/api/auth/google/$route"),
      headers: {
        "Content-Type": "application/json",
        "X-Requested-With": "XmlHttpRequest",
      },
      body: json.encode(body ?? {}),
    );

Map<String, dynamic> _decodeObject(String text) {
  try {
    Object? value = json.decode(text);
    return value is Map<String, dynamic> ? value : {};
  } catch (e) {
    return {};
  }
}

WebGoogleToken _tokenFromServer(Map<String, dynamic> body) => WebGoogleToken(
      accessToken: body["accessToken"] as String,
      expiresAt: DateTime.now().add(
          Duration(seconds: (body["expiresIn"] as num?)?.toInt() ?? 3599)),
      scopes: ((body["scope"] as String?) ?? "")
          .split(" ")
          .where((scope) => scope.isNotEmpty)
          .toList(),
    );

// Signs in through Cashcaval's server: Google's popup gives a code, and the server exchanges it. Call it
// from a user action, or the browser may block the popup.
Future<WebGoogleSignIn> signInWebGoogleThroughServer(
    String clientId, List<String> scopes,
    {String? loginHint}) async {
  String code = await _requestCode(clientId, scopes, loginHint: loginHint);
  http.Response response = await _postToServer("code", {"code": code});
  Map<String, dynamic> body = _decodeObject(response.body);
  if (response.statusCode != 200 || body["accessToken"] is! String) {
    throw "Google sign-in failed: ${body["error"] ?? response.statusCode}";
  }
  WebGoogleToken token = _tokenFromServer(body);
  if (!scopes.every(token.scopes.contains)) {
    throw const GoogleDriveAccessRefused();
  }
  return WebGoogleSignIn(token, session: body["session"] == true);
}

Future<String> _requestCode(String clientId, List<String> scopes,
    {String? loginHint}) {
  Completer<String> completer = Completer<String>();
  CodeClient client = oauth2.initCodeClient(CodeClientConfig(
    client_id: clientId,
    scope: scopes,
    login_hint: loginHint,
    include_granted_scopes: true,
    ux_mode: UxMode.popup,
    callback: (CodeResponse response) {
      String? code = response.code;
      if (response.error != null || code == null) {
        completer.completeError(
            "Google sign-in failed: " + (response.error ?? "no code"));
      } else {
        completer.complete(code);
      }
    },
    error_callback: (GoogleIdentityServicesError? error) {
      completer.completeError("Google sign-in failed: " +
          (error?.message ?? error?.type.name ?? "unknown error"));
    },
  ));
  client.requestCode();
  return completer.future;
}

// Asks Cashcaval's server for a fresh token from this browser's session, without the user. Returns null
// when the browser holds no session, Google no longer accepts it, or the server can't be reached.
Future<WebGoogleToken?> renewWebGoogleTokenThroughServer() async {
  try {
    http.Response response = await _postToServer("token");
    Map<String, dynamic> body = _decodeObject(response.body);
    if (response.statusCode == 200 && body["accessToken"] is String) {
      return _tokenFromServer(body);
    }
    if (response.statusCode == 401) _setStoredSession(false);
    return null;
  } catch (e) {
    return null;
  }
}

// Deletes this browser's session on Cashcaval's server. The grant at Google stays, so Cashcaval stays signed
// in on the user's other devices.
Future<void> signOutWebGoogleOnServer() async {
  try {
    await _postToServer("signout");
  } catch (e) {
    // The cookie then stays until the next sign-in replaces it or Google stops accepting it.
  }
}

// Revokes the user's grant to Cashcaval at Google, for every client of the project, Android included.
// Google issues a refresh token only when the user consents, so this is how a browser gets one for a
// user who consented before.
Future<void> revokeWebGoogleGrant(String accessToken) {
  Completer<void> completer = Completer<void>();
  oauth2.revoke(accessToken, (TokenRevocationResponse response) {
    if (!completer.isCompleted) completer.complete();
  });
  return completer.future.timeout(const Duration(seconds: 10), onTimeout: () {});
}

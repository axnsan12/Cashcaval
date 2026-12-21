import 'package:http/http.dart' as http;
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'config.dart';
import 'http_util.dart';
import 'session_cookie.dart';

// The cookie that holds a browser's sealed Google session. With the __Host- prefix the browser
// accepts it only from this host, over HTTPS, with no Domain and the path /.
const String sessionCookieName = "__Host-cashcaval-google";

// About 400 days, the longest a browser keeps a cookie. Each renewal sets the cookie again, so a
// browser that opens the web app now and then stays signed in.
const int sessionCookieMaxAge = 400 * 24 * 60 * 60;

// Renews the web app's Google access. A browser token from Google lasts an hour and comes with no
// refresh token; Google gives refresh tokens only through the authorization code flow, whose
// exchange needs the client secret. The web app sends the code from Google's sign-in popup to
// /code, and this exchanges it, keeps the refresh token in the browser's session cookie and answers
// with the access token. /token answers with a fresh access token from that cookie. /signout
// deletes the cookie.
//
// Sign-out doesn't revoke the refresh token at Google: a revocation removes the user's grant for
// every client of the project, so it would sign Cashcaval out on Android too.
class GoogleAuth {
  GoogleAuth(this.config, this.client, this.sealer, {DateTime Function()? now})
      : _now = now ?? DateTime.now;

  final ServerConfig config;
  final http.Client client;
  final SessionSealer sealer;
  final DateTime Function() _now;

  Router get router => Router()
    ..post('/code', _code)
    ..post('/token', _token)
    ..post('/signout', _signOut);

  // Exchanges a code from Google's popup. Answers with the access token, its lifetime and scopes,
  // and `session`: whether this browser now holds a session that /token can renew. Google issues a
  // refresh token only when the user consents, so a user who consented before, on another device
  // or through the browser token flow, gets none, and the browser keeps a session only if it already
  // held one for the same account.
  Future<Response> _code(Request request) async {
    Map<String, Object?>? body = await readJsonBody(request);
    Object? code = body?["code"];
    if (code is! String || code.isEmpty || code.length > 4096) {
      return jsonError(400, "bad_request");
    }

    _GoogleReply reply = await _postToGoogle({
      "grant_type": "authorization_code",
      "code": code,
      "redirect_uri": config.origin,
    });
    if (reply.unavailable) return jsonError(502, "google_unavailable");
    String? accessToken = reply.json?["access_token"] as String?;
    if (reply.status != 200 || accessToken == null) {
      return jsonError(400, (reply.json?["error"] as String?) ?? "exchange_failed");
    }

    _TokenInfo? info = await _tokenInfo(accessToken);
    if (info == null) return jsonError(502, "google_unavailable");
    if (info.audience != config.googleClientId) return jsonError(400, "wrong_client");

    GoogleSession? existing = await sealer.open(sessionCookie(request));
    String? refreshToken = reply.json?["refresh_token"] as String?;
    GoogleSession? session = refreshToken != null
        ? GoogleSession(refreshToken: refreshToken, subject: info.subject, created: _now())
        : existing?.subject == info.subject
            ? existing
            : null;

    List<String> cookies = [
      if (session != null)
        _sessionCookie(await sealer.seal(session))
      else if (sessionCookie(request) != null)
        _clearedCookie(),
    ];
    return jsonOk(
      {
        "accessToken": accessToken,
        "expiresIn": reply.json?["expires_in"] ?? 3599,
        "scope": reply.json?["scope"] ?? "",
        "session": session != null,
      },
      cookies: cookies,
    );
  }

  // Answers with a fresh access token for the browser's session. A session Google no longer
  // accepts is deleted and answers 401 `signed_out`; Google being unreachable answers 502 and keeps
  // the session.
  Future<Response> _token(Request request) async {
    String? cookie = sessionCookie(request);
    GoogleSession? session = await sealer.open(cookie);
    if (session == null) {
      return jsonError(401, "no_session", cookies: [if (cookie != null) _clearedCookie()]);
    }

    _GoogleReply reply = await _postToGoogle({
      "grant_type": "refresh_token",
      "refresh_token": session.refreshToken,
    });
    if (reply.unavailable || reply.status >= 500) {
      return jsonError(502, "google_unavailable");
    }
    String? accessToken = reply.json?["access_token"] as String?;
    if (reply.status != 200 || accessToken == null) {
      return jsonError(401, "signed_out", cookies: [_clearedCookie()]);
    }

    // Google may answer with a new refresh token; the session then keeps that one.
    String? newRefreshToken = reply.json?["refresh_token"] as String?;
    GoogleSession renewed = newRefreshToken == null
        ? session
        : GoogleSession(
            refreshToken: newRefreshToken,
            subject: session.subject,
            created: session.created,
          );
    return jsonOk(
      {
        "accessToken": accessToken,
        "expiresIn": reply.json?["expires_in"] ?? 3599,
        "scope": reply.json?["scope"] ?? "",
        "session": true,
      },
      cookies: [_sessionCookie(await sealer.seal(renewed))],
    );
  }

  Future<Response> _signOut(Request request) async =>
      Response(204, headers: {...noStore, "set-cookie": _clearedCookie()});

  // Posts a form to Google's token endpoint with the client's credentials.
  Future<_GoogleReply> _postToGoogle(Map<String, String> form) async {
    try {
      http.Response response = await client.post(config.googleTokenEndpoint, body: {
        ...form,
        "client_id": config.googleClientId,
        "client_secret": config.googleClientSecret,
      });
      return _GoogleReply(response.statusCode, decodeJsonObject(response.body));
    } catch (e) {
      return _GoogleReply.unreachable();
    }
  }

  // Reads which account and which client an access token belongs to. Returns null when Google
  // doesn't answer or the answer lacks them.
  Future<_TokenInfo?> _tokenInfo(String accessToken) async {
    try {
      http.Response response = await client.get(config.googleTokenInfoEndpoint
          .replace(queryParameters: {"access_token": accessToken}));
      Map<String, Object?>? info = decodeJsonObject(response.body);
      Object? subject = info?["sub"];
      Object? audience = info?["aud"] ?? info?["azp"];
      if (response.statusCode != 200 || subject is! String || audience is! String) return null;
      return _TokenInfo(subject, audience);
    } catch (e) {
      return null;
    }
  }

  String _sessionCookie(String value) =>
      "$sessionCookieName=$value; Path=/; Max-Age=$sessionCookieMaxAge; Secure; HttpOnly; "
      "SameSite=Strict";

  String _clearedCookie() =>
      "$sessionCookieName=; Path=/; Max-Age=0; Secure; HttpOnly; SameSite=Strict";

  // The browser's session cookie, or null.
  static String? sessionCookie(Request request) {
    String? header = request.headers["cookie"];
    if (header == null) return null;
    for (String part in header.split(";")) {
      int equals = part.indexOf("=");
      if (equals < 0) continue;
      if (part.substring(0, equals).trim() == sessionCookieName) {
        String value = part.substring(equals + 1).trim();
        return value.isEmpty ? null : value;
      }
    }
    return null;
  }
}

class _GoogleReply {
  _GoogleReply(this.status, this.json) : unavailable = false;
  _GoogleReply.unreachable()
      : status = 0,
        json = null,
        unavailable = true;

  final int status;
  final Map<String, Object?>? json;
  final bool unavailable;
}

class _TokenInfo {
  _TokenInfo(this.subject, this.audience);
  final String subject;
  final String audience;
}

// Lets a request through only when it comes from a page of the site: browsers send the page's
// Origin with a POST, and only the site's own scripts can add X-Requested-With, a header that a
// form or a link on another site cannot set. Google's guide for the popup code flow asks for that
// header.
Middleware sameSiteOnly(String origin) => (Handler inner) => (Request request) {
      String? requestedWith = request.headers["x-requested-with"];
      if (request.headers["origin"] != origin ||
          requestedWith == null ||
          requestedWith.toLowerCase() != "xmlhttprequest") {
        return jsonError(403, "forbidden");
      }
      return inner(request);
    };

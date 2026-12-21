import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:cashcaval_server/cashcaval_server.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

const String origin = "https://cashcaval.cvjd.me";
const String clientId = "client-id.apps.googleusercontent.com";
final List<int> key = List<int>.generate(32, (i) => i);

ServerConfig testConfig() => ServerConfig(
      googleClientId: clientId,
      googleClientSecret: "client-secret",
      cookieKey: key,
      origin: origin,
    );

// A stand-in for Google's token and tokeninfo endpoints. Each test sets what they answer and reads
// what they were sent.
class FakeGoogle {
  List<http.Request> tokenRequests = [];
  int tokenStatus = 200;
  Map<String, Object?> tokenAnswer = {
    "access_token": "access-1",
    "expires_in": 3599,
    "scope": "openid drive.appdata",
    "refresh_token": "refresh-1",
  };
  String subject = "user-1";
  String audience = clientId;
  bool unreachable = false;

  late final MockClient client = MockClient((http.Request request) async {
    if (unreachable) throw http.ClientException("no route to Google");
    if (request.url.path == "/token") {
      tokenRequests.add(request);
      return http.Response(json.encode(tokenAnswer), tokenStatus);
    }
    if (request.url.path == "/tokeninfo") {
      return http.Response(json.encode({"sub": subject, "aud": audience}), 200);
    }
    return http.Response("", 404);
  });
}

Request post(String path, {Object? body, String? cookie, Map<String, String>? headers}) => Request(
      "POST",
      Uri.parse("$origin$path"),
      body: body == null ? null : json.encode(body),
      headers: headers ??
          {
            "origin": origin,
            "x-requested-with": "XMLHttpRequest",
            "content-type": "application/json",
            if (cookie != null) "cookie": "other=1; $sessionCookieName=$cookie",
          },
    );

Future<Map<String, Object?>> bodyOf(Response response) async =>
    json.decode(await response.readAsString()) as Map<String, Object?>;

// The session cookie a response sets, or "" for a cleared one, or null for none.
String? cookieOf(Response response) {
  List<String>? cookies = response.headersAll["set-cookie"];
  if (cookies == null || cookies.isEmpty) return null;
  String cookie = cookies.single;
  expect(cookie, startsWith("$sessionCookieName="));
  expect(cookie, contains("Path=/"));
  expect(cookie, contains("Secure"));
  expect(cookie, contains("HttpOnly"));
  expect(cookie, contains("SameSite=Strict"));
  return cookie.substring(sessionCookieName.length + 1, cookie.indexOf(";"));
}

void main() {
  late FakeGoogle google;
  late Handler handler;
  late SessionSealer sealer;

  setUp(() {
    google = FakeGoogle();
    handler = buildHandler(testConfig(), client: google.client);
    sealer = SessionSealer(key);
  });

  Future<String> sessionFor(String subject, {String refreshToken = "refresh-old"}) => sealer.seal(
        GoogleSession(refreshToken: refreshToken, subject: subject, created: DateTime.utc(2026)),
      );

  group("config", () {
    test("names every missing variable", () {
      expect(
        () => ServerConfig.fromEnvironment({}),
        throwsA(isA<ConfigError>().having((e) => e.problems.length, "problems", 3)),
      );
    });

    test("needs a 32-byte cookie key and a bare origin", () {
      Map<String, String> env = {
        "CASHCAVAL_GOOGLE_CLIENT_ID": clientId,
        "CASHCAVAL_GOOGLE_CLIENT_SECRET": "secret",
        "CASHCAVAL_COOKIE_KEY": base64.encode(List<int>.filled(16, 1)),
        "CASHCAVAL_ORIGIN": "https://cashcaval.cvjd.me/app",
      };
      expect(
        () => ServerConfig.fromEnvironment(env),
        throwsA(isA<ConfigError>().having((e) => e.problems.length, "problems", 2)),
      );
      env["CASHCAVAL_COOKIE_KEY"] = base64.encode(key);
      env["CASHCAVAL_ORIGIN"] = "https://cashcaval.cvjd.me/";
      ServerConfig config = ServerConfig.fromEnvironment(env);
      expect(config.origin, origin);
      expect(config.port, 8081);
    });
  });

  group("session cookie", () {
    test("opens what it sealed", () async {
      GoogleSession? opened = await sealer.open(await sessionFor("user-1"));
      expect(opened?.subject, "user-1");
      expect(opened?.refreshToken, "refresh-old");
    });

    test("doesn't open a changed value or one sealed with another key", () async {
      String sealed = await sessionFor("user-1");
      String changed = sealed.substring(0, sealed.length - 2) +
          (sealed.endsWith("A") ? "BB" : "AA");
      expect(await sealer.open(changed), isNull);
      SessionSealer other = SessionSealer(List<int>.filled(32, 7));
      expect(await other.open(sealed), isNull);
      expect(await sealer.open("not a session"), isNull);
    });
  });

  test("health answers without a session", () async {
    Response response = await handler(Request("GET", Uri.parse("$origin/api/health")));
    expect(response.statusCode, 200);
    expect(await bodyOf(response), {"ok": true});
  });

  test("an unknown path answers 404", () async {
    Response response = await handler(Request("GET", Uri.parse("$origin/api/nothing")));
    expect(response.statusCode, 404);
  });

  group("requests from elsewhere", () {
    test("need the site's origin and X-Requested-With", () async {
      for (Map<String, String> headers in [
        {"x-requested-with": "XMLHttpRequest"},
        {"origin": "https://example.com", "x-requested-with": "XMLHttpRequest"},
        {"origin": origin},
      ]) {
        Response response =
            await handler(post("/api/auth/google/code", body: {"code": "c"}, headers: headers));
        expect(response.statusCode, 403, reason: headers.toString());
      }
      expect(google.tokenRequests, isEmpty);
    });
  });

  group("/code", () {
    test("exchanges the code and sets the session", () async {
      Response response =
          await handler(post("/api/auth/google/code", body: {"code": "code-1"}));
      expect(response.statusCode, 200);
      expect(response.headers["cache-control"], "no-store");
      Map<String, Object?> body = await bodyOf(response);
      expect(body["accessToken"], "access-1");
      expect(body["session"], true);
      expect(body.containsKey("refresh_token"), isFalse);
      expect(body.toString(), isNot(contains("refresh-1")));

      GoogleSession? session = await sealer.open(cookieOf(response));
      expect(session?.refreshToken, "refresh-1");
      expect(session?.subject, "user-1");

      Map<String, String> sent = google.tokenRequests.single.bodyFields;
      expect(sent["grant_type"], "authorization_code");
      expect(sent["code"], "code-1");
      expect(sent["redirect_uri"], origin);
      expect(sent["client_id"], clientId);
      expect(sent["client_secret"], "client-secret");
    });

    test("without a refresh token, keeps the same account's session", () async {
      google.tokenAnswer.remove("refresh_token");
      Response response = await handler(post("/api/auth/google/code",
          body: {"code": "code-1"}, cookie: await sessionFor("user-1")));
      expect((await bodyOf(response))["session"], true);
      expect((await sealer.open(cookieOf(response)))?.refreshToken, "refresh-old");
    });

    test("without a refresh token, drops another account's session", () async {
      google.tokenAnswer.remove("refresh_token");
      Response response = await handler(post("/api/auth/google/code",
          body: {"code": "code-1"}, cookie: await sessionFor("user-2")));
      expect((await bodyOf(response))["session"], false);
      expect(cookieOf(response), "");
    });

    test("without a refresh token or a session, answers without one", () async {
      google.tokenAnswer.remove("refresh_token");
      Response response = await handler(post("/api/auth/google/code", body: {"code": "code-1"}));
      expect((await bodyOf(response))["session"], false);
      expect(cookieOf(response), isNull);
    });

    test("refuses a token issued to another client", () async {
      google.audience = "someone-else.apps.googleusercontent.com";
      Response response = await handler(post("/api/auth/google/code", body: {"code": "code-1"}));
      expect(response.statusCode, 400);
      expect((await bodyOf(response))["error"], "wrong_client");
      expect(cookieOf(response), isNull);
    });

    test("passes on Google's refusal", () async {
      google.tokenStatus = 400;
      google.tokenAnswer = {"error": "invalid_grant"};
      Response response = await handler(post("/api/auth/google/code", body: {"code": "code-1"}));
      expect(response.statusCode, 400);
      expect((await bodyOf(response))["error"], "invalid_grant");
    });

    test("needs a code", () async {
      Response response = await handler(post("/api/auth/google/code", body: {"other": 1}));
      expect(response.statusCode, 400);
      expect(google.tokenRequests, isEmpty);
    });
  });

  group("/token", () {
    test("renews the access token and the cookie", () async {
      google.tokenAnswer = {"access_token": "access-2", "expires_in": 3599, "scope": "s"};
      Response response =
          await handler(post("/api/auth/google/token", cookie: await sessionFor("user-1")));
      expect(response.statusCode, 200);
      expect((await bodyOf(response))["accessToken"], "access-2");
      expect((await sealer.open(cookieOf(response)))?.refreshToken, "refresh-old");
      Map<String, String> sent = google.tokenRequests.single.bodyFields;
      expect(sent["grant_type"], "refresh_token");
      expect(sent["refresh_token"], "refresh-old");
      expect(sent["client_secret"], "client-secret");
    });

    test("keeps a new refresh token that Google sends", () async {
      google.tokenAnswer = {"access_token": "access-2", "refresh_token": "refresh-2"};
      Response response =
          await handler(post("/api/auth/google/token", cookie: await sessionFor("user-1")));
      expect((await sealer.open(cookieOf(response)))?.refreshToken, "refresh-2");
    });

    test("signs out a session Google no longer accepts", () async {
      google.tokenStatus = 400;
      google.tokenAnswer = {"error": "invalid_grant"};
      Response response =
          await handler(post("/api/auth/google/token", cookie: await sessionFor("user-1")));
      expect(response.statusCode, 401);
      expect((await bodyOf(response))["error"], "signed_out");
      expect(cookieOf(response), "");
    });

    test("keeps the session when Google can't be reached", () async {
      google.unreachable = true;
      Response response =
          await handler(post("/api/auth/google/token", cookie: await sessionFor("user-1")));
      expect(response.statusCode, 502);
      expect(cookieOf(response), isNull);
    });

    test("answers 401 without a session", () async {
      Response response = await handler(post("/api/auth/google/token"));
      expect(response.statusCode, 401);
      expect((await bodyOf(response))["error"], "no_session");
      expect(google.tokenRequests, isEmpty);

      Response forged = await handler(post("/api/auth/google/token", cookie: "v1.forged"));
      expect(forged.statusCode, 401);
      expect(cookieOf(forged), "");
    });
  });

  test("/signout deletes the cookie without calling Google", () async {
    Response response =
        await handler(post("/api/auth/google/signout", cookie: await sessionFor("user-1")));
    expect(response.statusCode, 204);
    expect(cookieOf(response), "");
    expect(google.tokenRequests, isEmpty);
  });
}

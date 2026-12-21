import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:budget/struct/external/enableBanking/client.dart';
import 'package:budget/struct/external/enableBanking/jwt.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// The Enable Banking client (EA8): JWTs from a fake
// signer, and the client against a fake HTTP client that answers in Enable Banking's shapes. Every
// bank, account and value is invented.

const String appId = "00000000-test-4000-8000-000000000001";

// Signs by returning fixed bytes, and records what it was asked to sign.
class FakeSigner implements EbSigner {
  final List<String> signed = [];
  Completer<void>? gate;

  @override
  Future<Uint8List> sign(Uint8List data) async {
    signed.add(utf8.decode(data));
    if (gate != null) await gate!.future;
    return Uint8List.fromList([1, 2, 3, 250, 251, 252]);
  }
}

Map<String, dynamic> decodeSegment(String segment) =>
    jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(segment))))
        as Map<String, dynamic>;

class Recorder {
  final List<http.Request> requests = [];
}

EnableBankingClient clientWith(
  Recorder recorder,
  FutureOr<http.Response> Function(http.Request request) handler, {
  FakeSigner? signer,
  DateTime Function()? clock,
}) =>
    EnableBankingClient(
      appId: appId,
      signer: signer ?? FakeSigner(),
      clock: clock ?? () => DateTime.utc(2026, 12, 3, 9),
      httpClient: MockClient((request) async {
        recorder.requests.add(request);
        return handler(request);
      }),
    );

http.Response json(Object body, {int status = 200}) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      status,
      headers: {"content-type": "application/json"},
    );

Future<EbException> errorOf(Future<Object?> Function() call) async {
  try {
    await call();
  } on EbException catch (e) {
    return e;
  }
  fail("Expected an EbException");
}

void main() {
  group('JWT', () {
    test('the header names the application and the claims last one hour', () async {
      FakeSigner signer = FakeSigner();
      DateTime now = DateTime.utc(2026, 12, 3, 9, 30, 15);
      String token = await enableBankingJwt(appId: appId, signer: signer, now: now);

      List<String> parts = token.split(".");
      expect(parts, hasLength(3));
      expect(token.contains("="), isFalse);
      expect(decodeSegment(parts[0]), {"typ": "JWT", "alg": "RS256", "kid": appId});
      Map<String, dynamic> claims = decodeSegment(parts[1]);
      int iat = now.millisecondsSinceEpoch ~/ 1000;
      expect(claims, {
        "iss": "enablebanking.com",
        "aud": "api.enablebanking.com",
        "iat": iat,
        "exp": iat + 3600,
      });
      // The signer signs exactly the header and claims, and the signature is its bytes in base64url.
      expect(signer.signed, ["${parts[0]}.${parts[1]}"]);
      expect(parts[2], base64Url.encode([1, 2, 3, 250, 251, 252]).replaceAll("=", ""));
    });

    test('a lifetime over 24 hours is refused', () async {
      expect(
        () => enableBankingJwt(
          appId: appId,
          signer: FakeSigner(),
          now: DateTime.utc(2026, 12, 3),
          lifetime: const Duration(hours: 25),
        ),
        throwsArgumentError,
      );
    });

    test('the cache reuses a token until a minute before it expires', () async {
      FakeSigner signer = FakeSigner();
      DateTime now = DateTime.utc(2026, 12, 3, 9);
      EbJwtCache cache = EbJwtCache(appId: appId, signer: signer, clock: () => now);

      String first = await cache.token();
      now = now.add(const Duration(minutes: 58, seconds: 59));
      expect(await cache.token(), first);
      expect(signer.signed, hasLength(1));

      now = now.add(const Duration(seconds: 2));
      String second = await cache.token();
      expect(signer.signed, hasLength(2));
      expect(decodeSegment(second.split(".")[1])["iat"], now.millisecondsSinceEpoch ~/ 1000);

      cache.clear();
      await cache.token();
      expect(signer.signed, hasLength(3));
    });

    test('calls during a signature wait for it instead of signing again', () async {
      FakeSigner signer = FakeSigner()..gate = Completer<void>();
      EbJwtCache cache =
          EbJwtCache(appId: appId, signer: signer, clock: () => DateTime.utc(2026, 12, 3));
      Future<String> a = cache.token();
      Future<String> b = cache.token();
      signer.gate!.complete();
      expect(await a, await b);
      expect(signer.signed, hasLength(1));
    });
  });

  group('client', () {
    test('lists personal AIS banks with a bearer token', () async {
      Recorder recorder = Recorder();
      EnableBankingClient client = clientWith(recorder, (request) => json({
            "aspsps": [
              {
                "name": "Northbank",
                "country": "RO",
                "logo": "https://enablebanking.com/brands/RO/Northbank/",
                "psu_types": ["personal", "business"],
                "auth_methods": [
                  {"psu_type": "personal", "approach": "REDIRECT", "hidden_method": false}
                ],
                "maximum_consent_validity": 15552000,
                "beta": true,
                "bic": "NBNKRO00",
                "required_psu_headers": ["psu-ip-address"],
              },
              {"name": "Southbank", "country": "RO", "beta": false},
            ],
          }));

      List<EbAspsp> banks = await client.aspsps(country: "RO");
      http.Request request = recorder.requests.single;
      expect(request.method, "GET");
      expect(request.url.path, "/aspsps");
      expect(request.url.queryParameters,
          {"country": "RO", "psu_type": "personal", "service": "AIS"});
      String authorization = request.headers["Authorization"]!;
      expect(authorization, startsWith("Bearer "));
      expect(decodeSegment(authorization.substring(7).split(".")[0])["kid"], appId);

      expect(banks, hasLength(2));
      EbAspsp north = banks.first;
      expect(north.name, "Northbank");
      expect(north.country, "RO");
      expect(north.beta, isTrue);
      expect(north.maximumConsentValidity, const Duration(days: 180));
      expect(north.requiredPsuHeaders, ["psu-ip-address"]);
      expect(north.psuTypes, ["personal", "business"]);
      expect(north.logo, "https://enablebanking.com/brands/RO/Northbank/");
      expect(north.raw["bic"], "NBNKRO00");
      expect(banks[1].maximumConsentValidity, isNull);
      expect(banks[1].requiredPsuHeaders, isEmpty);
    });

    test('starts a bank login with balances and transactions until valid_until', () async {
      Recorder recorder = Recorder();
      EnableBankingClient client = clientWith(recorder, (request) => json({
            "url": "https://auth.enablebanking.com/ais/start?sessionid=auth-1",
            "authorization_id": "auth-1",
            "psu_id_hash": "hash",
          }));

      EbAuthStart start = await client.startAuth(
        aspspName: "Northbank",
        aspspCountry: "RO",
        validUntil: DateTime.utc(2027, 6, 1, 8),
        redirectUrl: "https://cashcaval.example/eb/callback",
        state: "state-123",
      );
      http.Request request = recorder.requests.single;
      expect(request.method, "POST");
      expect(request.url.path, "/auth");
      expect(request.headers["Content-Type"], startsWith("application/json"));
      expect(jsonDecode(request.body), {
        "access": {
          "valid_until": "2027-06-01T08:00:00.000Z",
          "balances": true,
          "transactions": true,
        },
        "aspsp": {"name": "Northbank", "country": "RO"},
        "state": "state-123",
        "redirect_url": "https://cashcaval.example/eb/callback",
        "psu_type": "personal",
        "language": "en",
      });
      expect(start.url, "https://auth.enablebanking.com/ais/start?sessionid=auth-1");
      expect(start.authorizationId, "auth-1");
    });

    test('creates a session and reads its accounts, the IBAN from either field', () async {
      Recorder recorder = Recorder();
      EnableBankingClient client = clientWith(recorder, (request) => json({
            "session_id": "session-1",
            "accounts": [
              {
                "account_id": {"iban": "RO00TEST0000000000000001", "other": null},
                "all_account_ids": [
                  {"identification": "RO00TEST0000000000000001", "scheme_name": "IBAN"}
                ],
                "name": "Current account",
                "usage": "PRIV",
                "cash_account_type": "CACC",
                "product": "Everyday",
                "currency": "RON",
                "uid": "uid-1",
                "identification_hash": "hash-1",
              },
              {
                "account_id": {"iban": null, "other": null},
                "all_account_ids": [
                  {"identification": "4000000000004821", "scheme_name": "PAN"},
                  {"identification": "RO00TEST0000000000000002", "scheme_name": "IBAN"},
                ],
                "cash_account_type": "SVGS",
                "currency": "EUR",
                "uid": "uid-2",
                "identification_hash": "hash-2",
              },
            ],
            "aspsp": {"name": "Northbank", "country": "RO"},
            "psu_type": "personal",
            "access": {"valid_until": "2027-06-01T08:00:00.000000+00:00"},
          }));

      EbSession session = await client.createSession("code-1");
      http.Request request = recorder.requests.single;
      expect(request.method, "POST");
      expect(request.url.path, "/sessions");
      expect(jsonDecode(request.body), {"code": "code-1"});

      expect(session.sessionId, "session-1");
      expect(session.aspspName, "Northbank");
      expect(session.aspspCountry, "RO");
      expect(session.psuType, "personal");
      expect(session.validUntil, DateTime.utc(2027, 6, 1, 8));
      expect(session.accounts, hasLength(2));
      EbAccount current = session.accounts[0];
      expect(current.uid, "uid-1");
      expect(current.identificationHash, "hash-1");
      expect(current.iban, "RO00TEST0000000000000001");
      expect(current.name, "Current account");
      expect(current.currency, "RON");
      expect(current.cashAccountType, "CACC");
      expect(current.product, "Everyday");
      expect(current.usage, "PRIV");
      expect(session.accounts[1].iban, "RO00TEST0000000000000002");
      expect(session.accounts[1].raw["cash_account_type"], "SVGS");
    });

    test('reads a session by ID, its accounts as uids with their hashes', () async {
      Recorder recorder = Recorder();
      EnableBankingClient client = clientWith(recorder, (request) => json({
            "access": {"valid_until": "2027-06-01T08:00:00Z"},
            "accounts": ["uid-1", "uid-2"],
            "accounts_data": [
              {"uid": "uid-1", "identification_hash": "hash-1"},
              {"uid": "uid-2", "identification_hash": "hash-2"},
            ],
            "aspsp": {"name": "Northbank", "country": "RO"},
            "psu_type": "personal",
            "status": "AUTHORIZED",
          }));

      EbSession session = await client.getSession("session-1");
      expect(recorder.requests.single.url.path, "/sessions/session-1");
      expect(session.status, "AUTHORIZED");
      expect([for (EbAccount a in session.accounts) "${a.uid}:${a.identificationHash}"],
          ["uid-1:hash-1", "uid-2:hash-2"]);
    });

    test('deletes a session', () async {
      Recorder recorder = Recorder();
      EnableBankingClient client = clientWith(recorder, (request) => http.Response("", 200));
      await client.deleteSession("session-1");
      expect(recorder.requests.single.method, "DELETE");
      expect(recorder.requests.single.url.path, "/sessions/session-1");
    });

    test('reads signed balances and sends the PSU headers', () async {
      Recorder recorder = Recorder();
      EnableBankingClient client = clientWith(recorder, (request) => json({
            "balances": [
              {
                "name": "Expected balance",
                "balance_amount": {"currency": "RON", "amount": "-120.50"},
                "balance_type": "XPCD",
                "reference_date": "2026-12-02",
                "last_committed_transaction": "700123",
              },
              {
                "name": "Available",
                "balance_amount": {"currency": "RON", "amount": "1500.00"},
                "balance_type": "ITAV",
              },
            ],
          }));

      List<EbBalance> balances = await client.balances("uid-1",
          psuHeaders: {"Psu-Ip-Address": "203.0.113.7", "Psu-User-Agent": "Cashcaval"});
      http.Request request = recorder.requests.single;
      expect(request.url.path, "/accounts/uid-1/balances");
      expect(request.headers["Psu-Ip-Address"], "203.0.113.7");
      expect(request.headers["Psu-User-Agent"], "Cashcaval");

      expect(balances[0].type, "XPCD");
      expect(balances[0].name, "Expected balance");
      expect(balances[0].amount, -120.50);
      expect(balances[0].currency, "RON");
      expect(balances[0].referenceDate, DateTime(2026, 12, 2));
      expect(balances[0].lastCommittedTransaction, "700123");
      expect(balances[1].amount, 1500);
      expect(balances[1].referenceDate, isNull);
    });

    test('follows continuation keys, an empty page with a key included', () async {
      Recorder recorder = Recorder();
      Map<String?, Map<String, Object?>> pages = {
        null: {
          "transactions": [
            {"entry_reference": "1"},
            {"entry_reference": "2"},
          ],
          "continuation_key": "key-a",
        },
        "key-a": {"transactions": [], "continuation_key": "key-b"},
        "key-b": {
          "transactions": [
            {"entry_reference": "3"},
          ],
          "continuation_key": null,
        },
      };
      EnableBankingClient client = clientWith(
        recorder,
        (request) => json(pages[request.url.queryParameters["continuation_key"]]!),
      );

      List<Map<String, dynamic>> all = await client.allTransactions(
        "uid-1",
        dateFrom: DateTime(2026, 9, 4),
        strategy: "longest",
        psuHeaders: {"Psu-Ip-Address": "203.0.113.7"},
      );
      expect([for (Map<String, dynamic> t in all) t["entry_reference"]], ["1", "2", "3"]);
      expect(recorder.requests, hasLength(3));
      expect([for (http.Request r in recorder.requests) r.url.queryParameters["continuation_key"]],
          [null, "key-a", "key-b"]);
      for (http.Request r in recorder.requests) {
        expect(r.url.path, "/accounts/uid-1/transactions");
        expect(r.url.queryParameters["date_from"], "2026-09-04");
        expect(r.url.queryParameters["strategy"], "longest");
        expect(r.headers["Psu-Ip-Address"], "203.0.113.7");
      }
    });

    test('one page reports its continuation key', () async {
      Recorder recorder = Recorder();
      EnableBankingClient client = clientWith(recorder, (request) => json({
            "transactions": [
              {"entry_reference": "1"}
            ],
            "continuation_key": "key-a",
          }));
      EbTransactionsPage page = await client.transactionsPage("uid-1",
          dateFrom: DateTime(2026, 11, 1), dateTo: DateTime(2026, 11, 30));
      expect(page.transactions.single["entry_reference"], "1");
      expect(page.continuationKey, "key-a");
      expect(recorder.requests.single.url.queryParameters,
          {"date_from": "2026-11-01", "date_to": "2026-11-30"});
    });

    test('stops paging after maxPages', () async {
      Recorder recorder = Recorder();
      int n = 0;
      EnableBankingClient client = clientWith(recorder, (request) => json({
            "transactions": [
              {"entry_reference": "${n++}"}
            ],
            "continuation_key": "key-$n",
          }));
      List<Map<String, dynamic>> all = await client.allTransactions("uid-1", maxPages: 4);
      expect(all, hasLength(4));
    });
  });

  group('errors', () {
    Future<EbException> failing(int status, Map<String, Object?> body) async {
      Recorder recorder = Recorder();
      EnableBankingClient client =
          clientWith(recorder, (request) => json(body, status: status));
      return errorOf(() => client.balances("uid-1"));
    }

    test('EXPIRED_SESSION asks for a new bank login', () async {
      EbException e = await failing(401, {
        "message": "Session is expired",
        "code": 401,
        "error": "EXPIRED_SESSION",
      });
      expect(e.status, 401);
      expect(e.error, "EXPIRED_SESSION");
      expect(e.message, "Session is expired");
      expect(e.expiredSession, isTrue);
      expect(e.sessionEnded, isTrue);
      expect(e.badJwt, isFalse);
      expect(e.rateLimited, isFalse);
    });

    test('ASPSP_RATE_LIMIT_EXCEEDED, and any 429, is a rate limit', () async {
      EbException e = await failing(429, {
        "message": "ASPSP rate limit exceeded",
        "code": 429,
        "error": "ASPSP_RATE_LIMIT_EXCEEDED",
      });
      expect(e.rateLimited, isTrue);
      expect(e.expiredSession, isFalse);
      expect((await failing(429, {"message": "Too many requests"})).rateLimited, isTrue);
    });

    test('WRONG_TRANSACTIONS_PERIOD and REDIRECT_URI_NOT_ALLOWED', () async {
      EbException period = await failing(422, {
        "message": "Wrong transactions period requested",
        "code": 422,
        "error": "WRONG_TRANSACTIONS_PERIOD",
      });
      expect(period.wrongPeriod, isTrue);
      expect(period.badJwt, isFalse);
      EbException redirect = await failing(400, {
        "message": "Redirect URI not allowed",
        "code": 400,
        "error": "REDIRECT_URI_NOT_ALLOWED",
      });
      expect(redirect.redirectNotAllowed, isTrue);
    });

    test('an application that is not active', () async {
      EbException e = await failing(403, {"message": "Application is not active", "code": 403});
      expect(e.inactiveApplication, isTrue);
      expect(e.badJwt, isFalse);
    });

    test('a refused token clears the cached JWT', () async {
      Recorder recorder = Recorder();
      FakeSigner signer = FakeSigner();
      bool refuse = true;
      EnableBankingClient client = clientWith(
        recorder,
        (request) => refuse
            ? json({"message": "JWT signature verification failed", "code": 401}, status: 401)
            : json({"balances": []}),
        signer: signer,
      );
      EbException e = await errorOf(() => client.balances("uid-1"));
      expect(e.badJwt, isTrue);
      expect(e.error, isNull);
      refuse = false;
      await client.balances("uid-1");
      expect(signer.signed, hasLength(2));
    });

    test('a body that is not JSON keeps the HTTP status', () async {
      Recorder recorder = Recorder();
      EnableBankingClient client =
          clientWith(recorder, (request) => http.Response("Bad gateway", 502));
      EbException e = await errorOf(() => client.aspsps());
      expect(e.status, 502);
      expect(e.error, isNull);
      expect(e.body, isNull);
    });
  });

  group('PSU headers', () {
    const EbAspsp needsIp = EbAspsp(
      name: "Northbank",
      country: "RO",
      requiredPsuHeaders: ["psu-ip-address"],
    );
    const EbAspsp needsNothing = EbAspsp(name: "Southbank", country: "RO");

    test('every header when the bank requires ones Cashcaval has', () {
      expect(
        psuHeadersFor(needsIp,
            ipAddress: "203.0.113.7", userAgent: "Cashcaval/1.0", acceptLanguage: "ro-RO"),
        {
          "Psu-Ip-Address": "203.0.113.7",
          "Psu-User-Agent": "Cashcaval/1.0",
          "Psu-Accept-Language": "ro-RO",
        },
      );
    });

    test('none when a required header is missing', () {
      expect(psuHeadersFor(needsIp, userAgent: "Cashcaval/1.0", acceptLanguage: "ro-RO"), isEmpty);
      expect(
        psuHeadersFor(needsIp, ipAddress: " ", userAgent: "Cashcaval/1.0", acceptLanguage: "ro-RO"),
        isEmpty,
      );
      const EbAspsp needsLocation = EbAspsp(
        name: "Eastbank",
        country: "RO",
        requiredPsuHeaders: ["Psu-Geo-Location"],
      );
      expect(
        psuHeadersFor(needsLocation,
            ipAddress: "203.0.113.7", userAgent: "Cashcaval/1.0", acceptLanguage: "ro-RO"),
        isEmpty,
      );
    });

    test('names compare in any spelling', () {
      const EbAspsp camel = EbAspsp(
        name: "Westbank",
        country: "RO",
        requiredPsuHeaders: ["psuIpAddress", "PSU_USER_AGENT"],
      );
      expect(
        psuHeadersFor(camel,
                ipAddress: "203.0.113.7", userAgent: "Cashcaval/1.0", acceptLanguage: "ro-RO")
            .keys,
        containsAll(["Psu-Ip-Address", "Psu-User-Agent"]),
      );
    });

    test('without requirements, the headers Cashcaval can fill', () {
      expect(psuHeadersFor(needsNothing, userAgent: "Cashcaval/1.0", acceptLanguage: "ro-RO"), {
        "Psu-User-Agent": "Cashcaval/1.0",
        "Psu-Accept-Language": "ro-RO",
      });
      expect(psuHeadersFor(null, userAgent: "Cashcaval/1.0", acceptLanguage: "ro-RO"), hasLength(2));
    });
  });
}

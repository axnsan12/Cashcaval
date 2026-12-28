import 'dart:async';
import 'dart:convert';

import 'package:budget/struct/external/enableBanking/jwt.dart';
import 'package:http/http.dart' as http;

// Enable Banking's account information API: the bank list, the bank login, sessions, balances and
// paged transactions, and the error codes Cashcaval branches on. Every request carries a JWT from
// EbJwtCache. Transactions stay JSON maps here; psd2Rows.dart turns them into ParsedRows.

Map<String, dynamic>? _map(Object? value) =>
    value is Map ? value.cast<String, dynamic>() : null;

String? _string(Object? value) {
  if (value is! String) return null;
  String trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

List<String> _strings(Object? value) => [
      if (value is List)
        for (Object? item in value)
          if (_string(item) != null) _string(item)!,
    ];

// Reads a date or date-time such as "2026-12-03" or "2026-12-03T10:15:00Z".
DateTime? _dateTime(Object? value) {
  String? text = _string(value);
  return text == null ? null : DateTime.tryParse(text);
}

// Reads a calendar date as local midnight.
DateTime? _date(Object? value) {
  String? text = _string(value);
  if (text == null) return null;
  RegExpMatch? match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(text);
  if (match == null) return null;
  return DateTime(int.parse(match[1]!), int.parse(match[2]!), int.parse(match[3]!));
}

double? _number(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value.trim());
  return null;
}

// Formats a date for a query parameter: its own year, month and day, whatever its time zone.
String ebDate(DateTime date) =>
    "${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-"
    "${date.day.toString().padLeft(2, '0')}";

// A bank as GET /aspsps lists it.
class EbAspsp {
  const EbAspsp({
    required this.name,
    required this.country,
    this.beta = false,
    this.maximumConsentValidity,
    this.requiredPsuHeaders = const [],
    this.psuTypes = const [],
    this.logo,
    this.bic,
    this.raw = const {},
  });

  factory EbAspsp.fromJson(Map<String, dynamic> json) {
    Object? validity = json["maximum_consent_validity"];
    return EbAspsp(
      name: _string(json["name"]) ?? "",
      country: _string(json["country"]) ?? "",
      beta: json["beta"] == true,
      maximumConsentValidity: validity is num ? Duration(seconds: validity.toInt()) : null,
      requiredPsuHeaders: _strings(json["required_psu_headers"]),
      psuTypes: _strings(json["psu_types"]),
      logo: _string(json["logo"]),
      bic: _string(json["bic"]),
      raw: json,
    );
  }

  final String name;
  // The ISO 3166 two-letter code.
  final String country;
  final bool beta;
  // The longest consent the bank grants; `valid_until` may not go past now plus this.
  final Duration? maximumConsentValidity;
  // The PSU headers a user-triggered fetch must send all of. Enable Banking spells them in kebab
  // case, such as "psu-ip-address".
  final List<String> requiredPsuHeaders;
  final List<String> psuTypes;
  final String? logo;
  final String? bic;
  final Map<String, dynamic> raw;
}

// An account of a session. Only POST /sessions gives the full description; GET /sessions/{id}
// gives the uid and the identification hash.
class EbAccount {
  const EbAccount({
    required this.uid,
    this.identificationHash,
    this.iban,
    this.name,
    this.currency,
    this.cashAccountType,
    this.product,
    this.usage,
    this.raw = const {},
  });

  factory EbAccount.fromJson(Map<String, dynamic> json) {
    String? iban = _string(_map(json["account_id"])?["iban"]);
    if (iban == null) {
      for (Object? id in json["all_account_ids"] is List ? json["all_account_ids"] as List : []) {
        Map<String, dynamic>? entry = _map(id);
        if (entry != null && _string(entry["scheme_name"])?.toUpperCase() == "IBAN") {
          iban = _string(entry["identification"]);
          if (iban != null) break;
        }
      }
    }
    return EbAccount(
      uid: _string(json["uid"]) ?? "",
      identificationHash: _string(json["identification_hash"]),
      iban: iban,
      name: _string(json["name"]),
      currency: _string(json["currency"]),
      cashAccountType: _string(json["cash_account_type"]),
      product: _string(json["product"]),
      usage: _string(json["usage"]),
      raw: json,
    );
  }

  // Valid only within its session; a new consent gives new uids.
  final String uid;
  // Stays the same across sessions, so Cashcaval matches accounts by it.
  final String? identificationHash;
  final String? iban;
  final String? name;
  final String? currency;
  // CACC for a current account, SVGS for savings, CARD for a card account.
  final String? cashAccountType;
  final String? product;
  // PRIV or ORGA.
  final String? usage;
  final Map<String, dynamic> raw;

  // The bank's name for the account: its product, else its details, else its name, which many
  // banks fill with the holder's name.
  String? get displayName => _string(product) ?? _string(raw["details"]) ?? _string(name);
}

// A session: the consent the user gave at one bank, and its accounts.
class EbSession {
  const EbSession({
    required this.sessionId,
    required this.aspspName,
    required this.aspspCountry,
    this.validUntil,
    this.psuType,
    this.accounts = const [],
    this.status,
    this.raw = const {},
  });

  // Reads both shapes: POST /sessions lists full account objects; GET /sessions/{id} lists uids and
  // puts each uid's identification hash in `accounts_data`.
  factory EbSession.fromJson(Map<String, dynamic> json) {
    Map<String, String> hashes = {};
    for (Object? item in json["accounts_data"] is List ? json["accounts_data"] as List : []) {
      Map<String, dynamic>? data = _map(item);
      String? uid = _string(data?["uid"]);
      String? hash = _string(data?["identification_hash"]);
      if (uid != null && hash != null) hashes[uid] = hash;
    }
    List<EbAccount> accounts = [
      for (Object? item in json["accounts"] is List ? json["accounts"] as List : [])
        if (item is String)
          EbAccount(uid: item, identificationHash: hashes[item])
        else if (_map(item) != null)
          EbAccount.fromJson(_map(item)!),
    ];
    Map<String, dynamic>? aspsp = _map(json["aspsp"]);
    return EbSession(
      sessionId: _string(json["session_id"]) ?? "",
      aspspName: _string(aspsp?["name"]) ?? "",
      aspspCountry: _string(aspsp?["country"]) ?? "",
      validUntil: _dateTime(_map(json["access"])?["valid_until"]),
      psuType: _string(json["psu_type"]),
      accounts: accounts,
      status: _string(json["status"]),
      raw: json,
    );
  }

  final String sessionId;
  final String aspspName;
  final String aspspCountry;
  final DateTime? validUntil;
  final String? psuType;
  final List<EbAccount> accounts;
  // GET /sessions/{id} only: AUTHORIZED, EXPIRED, REVOKED, CLOSED and others.
  final String? status;
  final Map<String, dynamic> raw;
}

// One balance of an account.
class EbBalance {
  const EbBalance({
    required this.type,
    this.name,
    required this.amount,
    required this.currency,
    this.referenceDate,
    this.lastChangeDateTime,
    this.lastCommittedTransaction,
    this.raw = const {},
  });

  factory EbBalance.fromJson(Map<String, dynamic> json) {
    Map<String, dynamic>? amount = _map(json["balance_amount"]);
    return EbBalance(
      type: _string(json["balance_type"]) ?? "",
      name: _string(json["name"]),
      amount: _number(amount?["amount"]) ?? 0,
      currency: _string(amount?["currency"]) ?? "",
      referenceDate: _date(json["reference_date"]),
      lastChangeDateTime: _dateTime(json["last_change_date_time"]),
      lastCommittedTransaction: _string(json["last_committed_transaction"]),
      raw: json,
    );
  }

  // The ISO 20022 balance type: CLBD, ITAV, XPCD, CLAV, ITBD, OPBD and others.
  final String type;
  final String? name;
  // Signed: Enable Banking gives a balance's sign in the amount itself.
  final double amount;
  final String currency;
  final DateTime? referenceDate;
  final DateTime? lastChangeDateTime;
  // The entry reference of the last transaction the balance counts.
  final String? lastCommittedTransaction;
  final Map<String, dynamic> raw;
}

// One page of GET /accounts/{uid}/transactions.
class EbTransactionsPage {
  const EbTransactionsPage({required this.transactions, this.continuationKey});

  final List<Map<String, dynamic>> transactions;
  // Asks for the next page. An empty page can still carry one; null means the last page.
  final String? continuationKey;
}

// The start of a bank login: the URL to open, and the authorization's ID.
class EbAuthStart {
  const EbAuthStart({required this.url, required this.authorizationId});

  final String url;
  final String authorizationId;
}

// A refusal from Enable Banking: any answer outside 2xx. `error` holds the text error code of the
// JSON body, such as EXPIRED_SESSION; Cashcaval branches on it rather than on the HTTP status.
class EbException implements Exception {
  EbException({required this.status, this.error, required this.message, this.body});

  factory EbException.fromResponse(int status, String text, {String? reasonPhrase}) {
    Map<String, dynamic>? body;
    try {
      body = _map(jsonDecode(text));
    } catch (e) {}
    Object? detail = body?["detail"];
    String? message = _string(body?["message"]) ??
        (detail is String ? _string(detail) : null) ??
        _string(reasonPhrase);
    return EbException(
      status: status,
      error: _string(body?["error"]),
      message: message ?? "HTTP $status",
      body: body,
    );
  }

  final int status;
  final String? error;
  final String message;
  final Map<String, dynamic>? body;

  String get _text => [
        message,
        error ?? "",
        if (body?["detail"] != null) jsonEncode(body!["detail"]),
      ].join(" ").toLowerCase();

  // The session ended before its valid_until: a newer session at a bank that allows one, a KYC
  // questionnaire at the bank, or a certificate change. The user has to log in to the bank again.
  bool get expiredSession => error == "EXPIRED_SESSION";

  // The session can no longer be used for any reason: expired, revoked, closed or unknown.
  bool get sessionEnded =>
      expiredSession ||
      error == "REVOKED_SESSION" ||
      error == "CLOSED_SESSION" ||
      error == "SESSION_DOES_NOT_EXIST";

  // The bank's limit on fetches without the user is used up. Enable Banking advises waiting 6 hours.
  bool get rateLimited => error == "ASPSP_RATE_LIMIT_EXCEEDED" || status == 429;

  // date_from lies further back than the bank serves, such as BT's 120 days.
  bool get wrongPeriod => error == "WRONG_TRANSACTIONS_PERIOD";

  // The redirect URL is not among the application's registered redirect URLs.
  bool get redirectNotAllowed => error == "REDIRECT_URI_NOT_ALLOWED";

  // No account is linked to the application in the Control Panel.
  bool get noAccountsLinked => error == "NO_ACCOUNTS_ADDED";

  // The application is registered but not activated: no account was linked in the Control Panel.
  bool get inactiveApplication =>
      status == 403 && (_text.contains("not active") || _text.contains("inactive"));

  // Enable Banking refused the token: a wrong application ID, a key it doesn't know, a bad signature
  // or an expired token. Any HTTP 401 counts, except a session that ended.
  bool get badJwt {
    if (sessionEnded || inactiveApplication) return false;
    return status == 401 ||
        error == "UNAUTHORIZED_ACCESS" ||
        error == "AUTHORIZATION_NOT_PROVIDED" ||
        RegExp(r'\bjwt\b|signature|\bkid\b|\btoken\b').hasMatch(_text);
  }

  @override
  String toString() => "EbException(HTTP $status${error == null ? "" : ", $error"}: $message)";
}

// Reduces a header name in any spelling (psu-ip-address, Psu-Ip-Address, psuIpAddress) to one key.
String _headerKey(String name) => name.toLowerCase().replaceAll(RegExp(r'[^a-z]'), "");

// Returns the PSU headers for a fetch the user started at `aspsp`. Enable Banking wants every header
// in the bank's required_psu_headers or none, so a required header Cashcaval cannot fill (the IP address
// when the echo failed, or one Cashcaval never sends) gives no headers, and the fetch counts as a
// background fetch. Without `aspsp`, every header Cashcaval can fill is sent.
Map<String, String> psuHeadersFor(
  EbAspsp? aspsp, {
  String? ipAddress,
  required String userAgent,
  required String acceptLanguage,
}) {
  Map<String, String> available = {
    if (_string(ipAddress) != null) "Psu-Ip-Address": ipAddress!.trim(),
    if (_string(userAgent) != null) "Psu-User-Agent": userAgent.trim(),
    if (_string(acceptLanguage) != null) "Psu-Accept-Language": acceptLanguage.trim(),
  };
  Set<String> have = {for (String name in available.keys) _headerKey(name)};
  for (String required in aspsp?.requiredPsuHeaders ?? const <String>[]) {
    if (!have.contains(_headerKey(required))) return {};
  }
  return available;
}

// Calls Enable Banking's API for one application. Throws EbException for any answer outside 2xx,
// and passes on network errors (http.ClientException) and timeouts (TimeoutException).
class EnableBankingClient {
  EnableBankingClient({
    required String appId,
    required EbSigner signer,
    http.Client? httpClient,
    this.baseUrl = "https://api.enablebanking.com",
    DateTime Function()? clock,
    this.timeout = const Duration(seconds: 90),
  })  : _http = httpClient ?? http.Client(),
        _ownsHttp = httpClient == null,
        jwt = EbJwtCache(appId: appId, signer: signer, clock: clock);

  final String baseUrl;
  final Duration timeout;
  final EbJwtCache jwt;
  final http.Client _http;
  final bool _ownsHttp;

  // Closes the HTTP client when the client made it.
  void close() {
    if (_ownsHttp) _http.close();
  }

  Uri _uri(String path, [Map<String, String?> query = const {}]) {
    Map<String, String> present = {
      for (MapEntry<String, String?> entry in query.entries)
        if (entry.value != null) entry.key: entry.value!,
    };
    Uri uri = Uri.parse(baseUrl.replaceFirst(RegExp(r'/+$'), "") + path);
    return present.isEmpty ? uri : uri.replace(queryParameters: present);
  }

  String _id(String value) => Uri.encodeComponent(value);

  Future<Object?> _send(
    String method,
    Uri uri, {
    Object? body,
    Map<String, String> headers = const {},
  }) async {
    String token = await jwt.token();
    http.Request request = http.Request(method, uri)
      ..headers.addAll({
        "Authorization": "Bearer $token",
        "Accept": "application/json",
        if (body != null) "Content-Type": "application/json",
        ...headers,
      });
    if (body != null) request.body = jsonEncode(body);
    http.Response response =
        await http.Response.fromStream(await _http.send(request).timeout(timeout))
            .timeout(timeout);
    String text = utf8.decode(response.bodyBytes, allowMalformed: true);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      EbException error =
          EbException.fromResponse(response.statusCode, text, reasonPhrase: response.reasonPhrase);
      if (error.badJwt) jwt.clear();
      throw error;
    }
    if (text.trim().isEmpty) return null;
    try {
      return jsonDecode(text);
    } catch (e) {
      throw EbException(
        status: response.statusCode,
        message: "Enable Banking answered with a body that is not JSON",
      );
    }
  }

  Future<Map<String, dynamic>> _json(
    String method,
    Uri uri, {
    Object? body,
    Map<String, String> headers = const {},
  }) async {
    Object? decoded = await _send(method, uri, body: body, headers: headers);
    Map<String, dynamic>? map = _map(decoded);
    if (map == null) {
      throw EbException(status: 200, message: "Enable Banking answered without a JSON object");
    }
    return map;
  }

  // Lists the banks that offer account information to personal users, in `country` or everywhere.
  Future<List<EbAspsp>> aspsps({String? country}) async {
    Map<String, dynamic> json = await _json(
      "GET",
      _uri("/aspsps", {"country": country, "psu_type": "personal", "service": "AIS"}),
    );
    return [
      for (Object? item in json["aspsps"] is List ? json["aspsps"] as List : [])
        if (_map(item) != null) EbAspsp.fromJson(_map(item)!),
    ];
  }

  // Starts a bank login for balances and transactions until `validUntil`. The user opens the
  // returned URL; the bank sends them to `redirectUrl` with `code` and `state`.
  Future<EbAuthStart> startAuth({
    required String aspspName,
    required String aspspCountry,
    required DateTime validUntil,
    required String redirectUrl,
    required String state,
    String language = "en",
  }) async {
    Map<String, dynamic> json = await _json("POST", _uri("/auth"), body: {
      "access": {
        "valid_until": validUntil.toUtc().toIso8601String(),
        "balances": true,
        "transactions": true,
      },
      "aspsp": {"name": aspspName, "country": aspspCountry},
      "state": state,
      "redirect_url": redirectUrl,
      "psu_type": "personal",
      "language": language,
    });
    return EbAuthStart(
      url: _string(json["url"]) ?? "",
      authorizationId: _string(json["authorization_id"]) ?? "",
    );
  }

  // Turns the `code` of the bank's redirect into a session with its accounts.
  Future<EbSession> createSession(String code) async =>
      EbSession.fromJson(await _json("POST", _uri("/sessions"), body: {"code": code}));

  Future<EbSession> getSession(String sessionId) async =>
      EbSession.fromJson(await _json("GET", _uri("/sessions/${_id(sessionId)}")));

  // Ends a session; Enable Banking also closes the bank consent where the bank allows it.
  Future<void> deleteSession(String sessionId) async {
    await _send("DELETE", _uri("/sessions/${_id(sessionId)}"));
  }

  Future<List<EbBalance>> balances(
    String accountUid, {
    Map<String, String> psuHeaders = const {},
  }) async {
    Map<String, dynamic> json = await _json(
      "GET",
      _uri("/accounts/${_id(accountUid)}/balances"),
      headers: psuHeaders,
    );
    return [
      for (Object? item in json["balances"] is List ? json["balances"] as List : [])
        if (_map(item) != null) EbBalance.fromJson(_map(item)!),
    ];
  }

  // Fetches one page of transactions. `strategy` is "default" or "longest"; "longest" asks for as
  // much history as the bank serves, which is often open only in the first hour after the login.
  Future<EbTransactionsPage> transactionsPage(
    String accountUid, {
    DateTime? dateFrom,
    DateTime? dateTo,
    String? strategy,
    String? continuationKey,
    Map<String, String> psuHeaders = const {},
  }) async {
    Map<String, dynamic> json = await _json(
      "GET",
      _uri("/accounts/${_id(accountUid)}/transactions", {
        "date_from": dateFrom == null ? null : ebDate(dateFrom),
        "date_to": dateTo == null ? null : ebDate(dateTo),
        "strategy": strategy,
        "continuation_key": continuationKey,
      }),
      headers: psuHeaders,
    );
    return EbTransactionsPage(
      transactions: [
        for (Object? item in json["transactions"] is List ? json["transactions"] as List : [])
          if (_map(item) != null) _map(item)!,
      ],
      continuationKey: _string(json["continuation_key"]),
    );
  }

  // Fetches every page from `dateFrom` on, following continuation keys until a page has none. Stops
  // after `maxPages` pages, or when the bank repeats a key it already gave.
  Future<List<Map<String, dynamic>>> allTransactions(
    String accountUid, {
    DateTime? dateFrom,
    String? strategy,
    Map<String, String> psuHeaders = const {},
    int maxPages = 500,
  }) async {
    List<Map<String, dynamic>> all = [];
    Set<String> seenKeys = {};
    String? key;
    for (int page = 0; page < maxPages; page++) {
      EbTransactionsPage result = await transactionsPage(
        accountUid,
        dateFrom: dateFrom,
        strategy: strategy,
        continuationKey: key,
        psuHeaders: psuHeaders,
      );
      all.addAll(result.transactions);
      key = result.continuationKey;
      if (key == null || !seenKeys.add(key)) break;
    }
    return all;
  }
}

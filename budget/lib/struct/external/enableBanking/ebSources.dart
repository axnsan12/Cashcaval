import 'dart:convert';

import 'package:budget/struct/external/enableBanking/client.dart';
import 'package:budget/struct/external/enableBanking/ebApp.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

// The state of a bank source (docs/features/external-accounts.md §6.6, §8.2): the bank account it
// reads, in the source's synced config; its session, in the secret store of the fetching device;
// and the per-bank fetch budget, in this device's SharedPreferences.

// What a bank source reads, as its synced config holds it. Nothing in it is secret.
class EbSourceConfig {
  const EbSourceConfig({
    required this.aspspName,
    required this.aspspCountry,
    this.identificationHash,
    this.accountName,
    this.maskedIban,
    this.requiredPsuHeaders = const [],
  });

  final String aspspName;
  final String aspspCountry;
  // Enable Banking's stable ID of the bank account, the same across sessions.
  final String? identificationHash;
  final String? accountName;
  final String? maskedIban;
  final List<String> requiredPsuHeaders;

  // The bank, as the fetch budget counts it.
  String get bankKey => ebBankKey(aspspCountry, aspspName);

  EbAspsp get aspsp =>
      EbAspsp(name: aspspName, country: aspspCountry, requiredPsuHeaders: requiredPsuHeaders);

  Map<String, Object?> toJson() => {
        "aspspName": aspspName,
        "aspspCountry": aspspCountry,
        if (identificationHash != null) "identificationHash": identificationHash,
        if (accountName != null) "accountName": accountName,
        if (maskedIban != null) "maskedIban": maskedIban,
        if (requiredPsuHeaders.isNotEmpty) "requiredPsuHeaders": requiredPsuHeaders,
      };

  static EbSourceConfig? of(Map<String, dynamic> config) {
    String? name = config["aspspName"]?.toString();
    String? country = config["aspspCountry"]?.toString();
    if (name == null || country == null) return null;
    return EbSourceConfig(
      aspspName: name,
      aspspCountry: country,
      identificationHash: config["identificationHash"]?.toString(),
      accountName: config["accountName"]?.toString(),
      maskedIban: config["maskedIban"]?.toString(),
      requiredPsuHeaders: [
        for (Object? h in (config["requiredPsuHeaders"] as List? ?? const [])) h.toString(),
      ],
    );
  }
}

String ebBankKey(String country, String name) => "$country/$name";

// Returns an IBAN with all but its country code and last four characters hidden.
String? maskIban(String? iban) {
  if (iban == null) return null;
  String compact = iban.replaceAll(" ", "");
  if (compact.length <= 8) return compact;
  return "${compact.substring(0, 2)}••${compact.substring(compact.length - 4)}";
}

// The session a bank source reads through, kept on the fetching device only.
class EbSourceSession {
  const EbSourceSession({required this.sessionId, required this.accountUid, this.validUntil});

  final String sessionId;
  final String accountUid;
  final DateTime? validUntil;

  Map<String, Object?> toJson() => {
        "sessionId": sessionId,
        "accountUid": accountUid,
        if (validUntil != null) "validUntil": validUntil!.toUtc().toIso8601String(),
      };

  static EbSourceSession? fromJson(Object? json) {
    if (json is! Map) return null;
    String? sessionId = json["sessionId"]?.toString();
    String? uid = json["accountUid"]?.toString();
    if (sessionId == null || uid == null) return null;
    return EbSourceSession(
      sessionId: sessionId,
      accountUid: uid,
      validUntil: DateTime.tryParse(json["validUntil"]?.toString() ?? "")?.toLocal(),
    );
  }
}

String ebSessionSecret(String sourcePk) => "eb.session.$sourcePk";

Future<EbSourceSession?> loadEbSession(String sourcePk) async {
  String? stored = await secretStore.read(ebSessionSecret(sourcePk));
  if (stored == null) return null;
  try {
    return EbSourceSession.fromJson(jsonDecode(stored));
  } catch (_) {
    return null;
  }
}

Future<void> saveEbSession(String sourcePk, EbSourceSession? session) => secretStore.write(
      ebSessionSecret(sourcePk),
      session == null ? null : jsonEncode(session.toJson()),
    );

// One bank's fetch budget on this device (§8.2): the runs that counted as unattended in the last 24
// hours, when Cashcaval may ask again after a rate limit, and the last fetch of any kind.
class EbBankBudget {
  EbBankBudget({List<DateTime>? unattendedRuns, this.backoffUntil, this.lastFetch})
      : unattendedRuns = unattendedRuns ?? [];

  final List<DateTime> unattendedRuns;
  DateTime? backoffUntil;
  DateTime? lastFetch;

  static const int maxBackgroundRuns = 3;
  static const int maxUnattendedRuns = 4;
  static const Duration backgroundGap = Duration(hours: 6);
  static const Duration rateLimitBackoff = Duration(hours: 6);

  List<DateTime> runsWithinDay(DateTime now) => [
        for (DateTime r in unattendedRuns)
          if (now.difference(r) < const Duration(hours: 24)) r,
      ];

  bool backingOff(DateTime now) => backoffUntil != null && now.isBefore(backoffUntil!);

  // Whether a background run may start: no backoff, fewer than three runs in a day, and six hours
  // since the last one.
  bool allowsBackgroundRun(DateTime now) {
    if (backingOff(now)) return false;
    List<DateTime> runs = runsWithinDay(now);
    if (runs.length >= maxBackgroundRuns) return false;
    return runs.every((r) => now.difference(r) >= backgroundGap);
  }

  // Whether a fetch the user asked for may go without PSU headers, which counts as unattended: the
  // bank allows four a day, and the background leaves one spare.
  bool allowsUnattendedUserRun(DateTime now) =>
      !backingOff(now) && runsWithinDay(now).length < maxUnattendedRuns;

  // The earliest time a background run may start.
  DateTime nextBackgroundRun(DateTime now) {
    DateTime next = now;
    if (backingOff(now)) next = backoffUntil!;
    List<DateTime> runs = runsWithinDay(now)..sort();
    if (runs.isNotEmpty) {
      DateTime gap = runs.last.add(backgroundGap);
      if (gap.isAfter(next)) next = gap;
    }
    if (runs.length >= maxBackgroundRuns) {
      DateTime freed = runs[runs.length - maxBackgroundRuns].add(const Duration(hours: 24));
      if (freed.isAfter(next)) next = freed;
    }
    return next;
  }

  Map<String, Object?> toJson() => {
        "runs": [for (DateTime r in unattendedRuns) r.millisecondsSinceEpoch],
        if (backoffUntil != null) "backoffUntil": backoffUntil!.millisecondsSinceEpoch,
        if (lastFetch != null) "lastFetch": lastFetch!.millisecondsSinceEpoch,
      };

  static EbBankBudget fromJson(Object? json) {
    if (json is! Map) return EbBankBudget();
    DateTime? at(Object? ms) =>
        ms is num ? DateTime.fromMillisecondsSinceEpoch(ms.toInt()) : null;
    return EbBankBudget(
      unattendedRuns: [
        for (Object? r in (json["runs"] as List? ?? const []))
          if (at(r) != null) at(r)!,
      ],
      backoffUntil: at(json["backoffUntil"]),
      lastFetch: at(json["lastFetch"]),
    );
  }
}

// The fetch budgets of every bank on this device, under SharedPreferences key
// `externalFetchState`, outside userSettings.
class EbFetchState {
  EbFetchState(this.prefs);

  final SharedPreferences prefs;
  static const String key = "externalFetchState";

  Map<String, EbBankBudget> _read() {
    try {
      Object? decoded = jsonDecode(prefs.getString(key) ?? "{}");
      if (decoded is! Map) return {};
      return {
        for (MapEntry<dynamic, dynamic> e in decoded.entries)
          e.key.toString(): EbBankBudget.fromJson(e.value),
      };
    } catch (_) {
      return {};
    }
  }

  EbBankBudget of(String bankKey) => _read()[bankKey] ?? EbBankBudget();

  Future<void> save(String bankKey, EbBankBudget budget, {DateTime? now}) async {
    Map<String, EbBankBudget> all = _read();
    DateTime at = now ?? DateTime.now();
    budget.unattendedRuns.removeWhere((r) => at.difference(r) >= const Duration(days: 2));
    all[bankKey] = budget;
    await prefs.setString(key, jsonEncode({
      for (MapEntry<String, EbBankBudget> e in all.entries) e.key: e.value.toJson(),
    }));
  }
}

// Returns this phone's public address from the IP echo, or null when it can't be read. An answer
// stays for 10 minutes (§8.2).
Future<String?> Function({http.Client? httpClient}) ebIpAddress = defaultEbIpAddress;

String? _cachedIp;
DateTime? _cachedIpAt;

Future<String?> defaultEbIpAddress({http.Client? httpClient}) async {
  DateTime now = DateTime.now();
  if (_cachedIp != null &&
      _cachedIpAt != null &&
      now.difference(_cachedIpAt!) < const Duration(minutes: 10)) {
    return _cachedIp;
  }
  http.Client client = httpClient ?? http.Client();
  try {
    http.Response response =
        await client.get(Uri.parse(ebIpEchoUrl)).timeout(const Duration(seconds: 10));
    String body = response.body.trim();
    bool looksLikeAddress = RegExp(r'^[0-9a-fA-F:.]{3,45}$').hasMatch(body);
    if (response.statusCode != 200 || !looksLikeAddress) return null;
    _cachedIp = body;
    _cachedIpAt = now;
    return body;
  } catch (_) {
    return null;
  } finally {
    if (httpClient == null) client.close();
  }
}

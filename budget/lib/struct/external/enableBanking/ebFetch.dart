import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/backgroundJobs.dart';
import 'package:budget/struct/external/enableBanking/client.dart';
import 'package:budget/struct/external/enableBanking/ebApp.dart';
import 'package:budget/struct/external/enableBanking/ebSources.dart';
import 'package:budget/struct/external/enableBanking/psd2Rows.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

// Fetches of the bank sources that read through Enable Banking (docs/features/external-accounts.md
// §8.1, §8.2, §5.9). One run fetches every linked account of a bank. A fetch the user is present
// for sends the PSU headers the bank asks for, so it doesn't count toward the bank's four unattended
// reads a day; a background run, or a user's fetch without the headers, counts. The first fetch of a
// source asks for the longest history; later ones start 10 days before the newest booked row.

// Error codes a source's state records besides Enable Banking's own.
const String ebErrorNoSession = "NO_SESSION";
const String ebErrorNoApp = "NO_APPLICATION";
const String ebErrorNetwork = "NETWORK";
const String ebErrorBudget = "BUDGET";

class EbFetchOutcome {
  const EbFetchOutcome({
    required this.sourcePk,
    this.newRows = 0,
    this.errorCode,
    this.skipped = false,
    this.nextTry,
    this.withoutPsuHeaders = false,
  });

  final String sourcePk;
  // External transactions the fetch started.
  final int newRows;
  final String? errorCode;
  // The budget or a backoff held the fetch back; `nextTry` says until when.
  final bool skipped;
  final DateTime? nextTry;
  // A fetch the user asked for that went without PSU headers, so it counted as unattended.
  final bool withoutPsuHeaders;

  bool get ok => errorCode == null && !skipped;
}

// Fetches this device's bank sources, or only `sourcePk`. `userPresent` marks a fetch the user
// started or watches, which may send PSU headers. Returns one outcome per source.
Future<List<EbFetchOutcome>> fetchBankSources(
  FinanceDatabase db, {
  required String deviceId,
  required bool userPresent,
  String? sourcePk,
  SharedPreferences? prefs,
  EnableBankingClient? client,
  String userAgent = "Cashcaval",
  String acceptLanguage = "en",
  DateTime Function()? clock,
  Future<bool> Function()? shouldStop,
}) async {
  DateTime now() => (clock ?? DateTime.now)();
  SharedPreferences preferences = prefs ?? await SharedPreferences.getInstance();
  EbFetchState state = EbFetchState(preferences);
  List<(ExternalSource, EbSourceConfig)> sources = [
    for (ExternalSource s in await db.externalAccountsDao.sourcesOfKind(ExternalSourceKind.psd2))
      if ((sourcePk == null || s.externalSourcePk == sourcePk) &&
          !s.paused &&
          s.deviceId == deviceId &&
          EbSourceConfig.of(db.externalAccountsDao.configOf(s)) != null)
        (s, EbSourceConfig.of(db.externalAccountsDao.configOf(s))!),
  ];
  if (sources.isEmpty) return const [];

  EnableBankingClient? api = client ?? await enableBankingClient();
  if (api == null) {
    for (var (s, _) in sources) {
      await db.externalAccountsDao.recordSourceRun(
        s.externalSourcePk,
        status: ExternalSourceStatus.needsSetup,
        errorCode: ebErrorNoApp,
        at: now(),
      );
    }
    return [for (var (s, _) in sources) EbFetchOutcome(sourcePk: s.externalSourcePk, errorCode: ebErrorNoApp)];
  }

  Map<String, List<(ExternalSource, EbSourceConfig)>> byBank = {};
  for (var entry in sources) {
    byBank.putIfAbsent(entry.$2.bankKey, () => []).add(entry);
  }
  String? ip;
  bool ipRead = false;
  List<EbFetchOutcome> outcomes = [];
  try {
    for (MapEntry<String, List<(ExternalSource, EbSourceConfig)>> bank in byBank.entries) {
      if (shouldStop != null && await shouldStop()) break;
      EbBankBudget budget = state.of(bank.key);
      DateTime at = now();
      Map<String, String> headers = const {};
      if (userPresent) {
        if (!ipRead) {
          ip = await ebIpAddress();
          ipRead = true;
        }
        headers = psuHeadersFor(
          bank.value.first.$2.aspsp,
          ipAddress: ip,
          userAgent: userAgent,
          acceptLanguage: acceptLanguage,
        );
      }
      bool unattended = headers.isEmpty;
      bool allowed = !unattended
          ? !budget.backingOff(at)
          : userPresent
          ? budget.allowsUnattendedUserRun(at)
          : budget.allowsBackgroundRun(at);
      if (!allowed) {
        DateTime next = budget.nextBackgroundRun(at);
        for (var (s, _) in bank.value) {
          outcomes.add(EbFetchOutcome(sourcePk: s.externalSourcePk, skipped: true, nextTry: next));
        }
        continue;
      }
      if (unattended) budget.unattendedRuns.add(at);
      budget.lastFetch = at;
      for (var (source, config) in bank.value) {
        EbFetchOutcome outcome = await _fetchSource(
          db,
          api,
          source,
          config,
          headers: headers,
          now: at,
          withoutPsuHeaders: userPresent && unattended,
        );
        outcomes.add(outcome);
        if (outcome.errorCode == "ASPSP_RATE_LIMIT_EXCEEDED") {
          budget.backoffUntil = at.add(EbBankBudget.rateLimitBackoff);
        }
      }
      await state.save(bank.key, budget, now: at);
    }
  } finally {
    if (client == null) api.close();
  }
  return outcomes;
}

Future<EbFetchOutcome> _fetchSource(
  FinanceDatabase db,
  EnableBankingClient api,
  ExternalSource source,
  EbSourceConfig config, {
  required Map<String, String> headers,
  required DateTime now,
  required bool withoutPsuHeaders,
}) async {
  String pk = source.externalSourcePk;
  Future<EbFetchOutcome> fail(ExternalSourceStatus status, String code) async {
    await db.externalAccountsDao.recordSourceRun(pk, status: status, errorCode: code, at: now);
    return EbFetchOutcome(sourcePk: pk, errorCode: code, withoutPsuHeaders: withoutPsuHeaders);
  }

  EbSourceSession? session = await loadEbSession(pk);
  if (session == null) return fail(ExternalSourceStatus.needsSetup, ebErrorNoSession);
  if (session.validUntil != null && !now.isBefore(session.validUntil!)) {
    return fail(ExternalSourceStatus.expired, "EXPIRED_SESSION");
  }
  ExternalAccount? account = await db.externalAccountsDao.getAccount(source.externalAccountFk);
  if (account == null) return EbFetchOutcome(sourcePk: pk, skipped: true);

  DateTime? newest = await newestBookedRow(db, pk);
  DateTime? dateFrom = newest?.subtract(const Duration(days: bankRereadDays));
  String? strategy = newest == null ? "longest" : null;
  List<Map<String, dynamic>> transactions;
  try {
    try {
      transactions = await api.allTransactions(
        session.accountUid,
        dateFrom: dateFrom,
        strategy: strategy,
        psuHeaders: headers,
      );
    } on EbException catch (e) {
      if (!e.wrongPeriod) rethrow;
      // The bank keeps less history than asked for: start inside its window.
      dateFrom = DateTime(now.year, now.month, now.day).subtract(const Duration(days: 89));
      if (newest != null && newest.subtract(const Duration(days: bankRereadDays)).isAfter(dateFrom)) {
        dateFrom = newest.subtract(const Duration(days: bankRereadDays));
      }
      transactions = await api.allTransactions(
        session.accountUid,
        dateFrom: dateFrom,
        psuHeaders: headers,
      );
    }
    List<EbBalance> balances = [];
    try {
      balances = await api.balances(session.accountUid, psuHeaders: headers);
    } on EbException catch (e) {
      if (e.sessionEnded || e.rateLimited) rethrow;
      // The rows count even when the bank doesn't report balances.
    }

    List<ParsedRow> rows = [
      for (Map<String, dynamic> t in transactions)
        psd2Row(t, aspspName: config.aspspName, accountCurrency: account.currency, fetchedAt: now),
    ];
    DateTime? periodStart = dateFrom ?? _earliest(rows);
    ExternalImportResult result = await ExternalImporter(db).apply(
      ExternalImportRequest(
        accountPk: account.externalAccountPk,
        sourcePk: pk,
        rows: rows,
        periodStart: periodStart,
        periodEnd: now,
        parserId: psd2ParserVersion,
      ),
    );
    for (EbBalance b in balances) {
      ExternalBalanceType type = externalBalanceTypeOf(b.type);
      if (type == ExternalBalanceType.other) continue;
      if (b.currency.toLowerCase() != account.currency.toLowerCase()) continue;
      await db.externalAccountsDao.saveSourceBalance(
        accountPk: account.externalAccountPk,
        sourcePk: pk,
        type: type,
        amount: b.amount,
        referenceDate: b.lastChangeDateTime?.toLocal() ?? b.referenceDate ?? now,
      );
    }
    await db.externalAccountsDao.recordSourceRun(
      pk,
      status: ExternalSourceStatus.active,
      at: now,
      consentValidUntil: session.validUntil,
    );
    if (result.importPk != null) await runMatchingForAccount(db, account.externalAccountPk);
    return EbFetchOutcome(
      sourcePk: pk,
      newRows: result.newTransactions,
      withoutPsuHeaders: withoutPsuHeaders,
    );
  } on EbException catch (e) {
    String code = e.error ?? "HTTP_${e.status}";
    if (e.sessionEnded) return fail(ExternalSourceStatus.expired, code);
    if (e.rateLimited) return fail(ExternalSourceStatus.needsAttention, "ASPSP_RATE_LIMIT_EXCEEDED");
    if (e.badJwt || e.inactiveApplication) return fail(ExternalSourceStatus.needsSetup, code);
    return fail(ExternalSourceStatus.needsAttention, code);
  } on http.ClientException {
    return fail(ExternalSourceStatus.active, ebErrorNetwork);
  } on TimeoutException {
    return fail(ExternalSourceStatus.active, ebErrorNetwork);
  } on EbKeyException catch (e) {
    return fail(ExternalSourceStatus.needsSetup, "KEY_${e.code}");
  }
}

DateTime? _earliest(List<ParsedRow> rows) => rows.isEmpty
    ? null
    : rows.map((r) => r.eventDate).reduce((a, b) => a.isBefore(b) ? a : b);

// How many days before the newest booked row a fetch starts, because banks change recent rows.
const int bankRereadDays = 10;

Future<DateTime?> newestBookedRow(FinanceDatabase db, String sourcePk) async {
  Expression<DateTime> newest = db.externalSourceRows.eventDate.max();
  return (await (db.selectOnly(db.externalSourceRows)
            ..addColumns([newest])
            ..where(db.externalSourceRows.externalSourceFk.equals(sourcePk) &
                db.externalSourceRows.status.equalsValue(ExternalRowStatus.booked)))
          .getSingle())
      .read(newest);
}

// Whether a fetch on opening Cashcaval is due: the last fetch of the bank of any of this device's bank
// sources is over 30 minutes old (§8.1).
Future<bool> bankFetchDue(
  FinanceDatabase db, {
  required String deviceId,
  required SharedPreferences prefs,
  DateTime? now,
}) async {
  DateTime at = now ?? DateTime.now();
  EbFetchState state = EbFetchState(prefs);
  for (ExternalSource s in await db.externalAccountsDao.sourcesOfKind(ExternalSourceKind.psd2)) {
    if (s.paused || s.deviceId != deviceId) continue;
    EbSourceConfig? config = EbSourceConfig.of(db.externalAccountsDao.configOf(s));
    if (config == null) continue;
    DateTime? last = state.of(config.bankKey).lastFetch;
    if (last == null || at.difference(last) > const Duration(minutes: 30)) return true;
  }
  return false;
}

// Asks Android to run the bank fetch every 8 hours with 2 hours of flex while this device fetches a
// bank source, and stops it otherwise (§8.1, §8.5).
Future<void> scheduleBankFetches(FinanceDatabase db, {required String deviceId}) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  bool any = (await db.externalAccountsDao.sourcesOfKind(ExternalSourceKind.psd2))
      .any((s) => !s.paused && s.deviceId == deviceId);
  const MethodChannel channel = MethodChannel("me.cvjd.cashcaval/backgroundSchedule");
  try {
    if (any) {
      await channel.invokeMethod("schedulePeriodic", {
        "name": "bankFetch",
        "task": backgroundTaskBank,
        "hours": 8,
        "flexHours": 2,
        "requiresNetwork": true,
        "batteryNotLow": true,
      });
    } else {
      await channel.invokeMethod("cancel", {"name": "bankFetch"});
    }
  } on MissingPluginException {
    // The UI engine of a test, or a platform without WorkManager.
  } on PlatformException catch (e) {
    debugPrint("Bank fetch schedule: $e");
  }
}

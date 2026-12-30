import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadDatedRates;
import 'package:budget/struct/external/enableBanking/client.dart';
import 'package:budget/struct/external/enableBanking/ebConsent.dart';
import 'package:budget/struct/external/enableBanking/ebFetch.dart';
import 'package:budget/struct/external/enableBanking/ebReminders.dart';
import 'package:budget/struct/external/enableBanking/ebSources.dart';
import 'package:budget/struct/external/enableBanking/jwt.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart' show appStateSettings;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz;

import 'fakes/memory_secret_store.dart';
import 'fakes/recording_notifications.dart';
import 'helpers/slate_fixture.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/settle_io.dart';

// The bank connection of EA8 against a fake Enable Banking: a login links the bank's accounts to
// external accounts; the first fetch asks for the longest history, later ones start 10 days before
// the newest booked row; pending rows that the bank stops returning go; bank balances are kept; the
// background keeps to three runs a day, 6 hours apart, while a user's fetch with PSU headers doesn't
// count; an ended session, a rate limit and a missing session each leave their state. Every account,
// name and amount is invented.

class _Signer implements EbSigner {
  @override
  Future<Uint8List> sign(Uint8List data) async => Uint8List.fromList(List.filled(32, 7));
}

// Answers like Enable Banking for one bank with one account.
class _FakeEnableBanking {
  List<Map<String, dynamic>> transactions = [];
  List<Map<String, dynamic>> balances = [];
  http.Response? failure;
  List<http.Request> requests = [];

  http.Response json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status, headers: {"content-type": "application/json"});

  late final MockClient client = MockClient((request) async {
    requests.add(request);
    String path = request.url.path;
    if (path == "/auth") {
      return json({"url": "https://bank.example/login?id=1", "authorization_id": "auth-1"});
    }
    if (path == "/sessions") {
      return json({
        "session_id": "session-1",
        "aspsp": {"name": "Northbank", "country": "RO"},
        "access": {"valid_until": "2027-06-10T10:00:00+00:00"},
        "accounts": [
          {
            "uid": "uid-card",
            "identification_hash": "hash-card",
            "account_id": {"iban": "RO00TEST0000000000004821"},
            "name": "Northbank Card",
            "currency": "RON",
            "cash_account_type": "CARD",
          },
          {
            "uid": "uid-savings",
            "identification_hash": "hash-savings",
            "account_id": {"iban": "RO00TEST0000000000007730"},
            "name": "Northbank Savings",
            "currency": "RON",
            "cash_account_type": "SVGS",
          },
        ],
      });
    }
    if (failure != null) return failure!;
    if (path.endsWith("/transactions")) {
      return json({"transactions": transactions, "continuation_key": null});
    }
    if (path.endsWith("/balances")) return json({"balances": balances});
    return json({"error": "NOT_FOUND", "message": "Unknown path"}, 404);
  });

  EnableBankingClient api() => EnableBankingClient(
        appId: "app-1",
        signer: _Signer(),
        httpClient: client,
      );

  List<http.Request> get transactionRequests =>
      [for (http.Request r in requests) if (r.url.path.endsWith("/transactions")) r];
}

Map<String, dynamic> _row(
  String ref,
  String day,
  String amount,
  String merchant, {
  String status = "BOOK",
  String indicator = "DBIT",
}) =>
    {
      "entry_reference": ref,
      "status": status,
      "booking_date": status == "BOOK" ? day : null,
      "transaction_date": day,
      "transaction_amount": {"amount": amount, "currency": "RON"},
      "credit_debit_indicator": indicator,
      "creditor": {"name": merchant},
      "remittance_information": [merchant],
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const String device = "phone-1";
  late MatchingFixture f;
  late _FakeEnableBanking bank;
  late SharedPreferences prefs;
  late DateTime now;

  Future<List<EbFetchOutcome>> fetch({bool userPresent = false, String? ip}) {
    ebIpAddress = ({http.Client? httpClient}) async => ip;
    return fetchBankSources(
      f.db,
      deviceId: device,
      userPresent: userPresent,
      prefs: prefs,
      client: bank.api(),
      clock: () => now,
    );
  }

  Future<ExternalSource> connect() async {
    EbAspsp aspsp = const EbAspsp(
      name: "Northbank",
      country: "RO",
      maximumConsentValidity: Duration(days: 180),
      requiredPsuHeaders: ["psu-ip-address", "psu-user-agent"],
    );
    await startBankConsent(bank.api(), aspsp, prefs: prefs, accountPk: f.accountPk, now: now);
    String state = loadPendingConsent(prefs)!.state;
    EbConsentResult result = await completeBankConsent(
      bank.api(),
      {"code": "code-1", "state": state},
      prefs: prefs,
    );
    Map<String, EbAccountChoice> choices = await proposeAccountChoices(f.db, result);
    List<ExternalSource> sources = await linkBankAccounts(
      f.db,
      result,
      choices,
      deviceId: device,
    );
    return sources.single;
  }

  Future<List<ExternalSourceRow>> rowsOf(String sourcePk) => f.db.externalAccountsDao.rowsOfSource(sourcePk);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    secretStore = MemorySecretStore();
    f = MatchingFixture();
    await f.setUp();
    bank = _FakeEnableBanking();
    now = DateTime(2026, 12, 10, 9);
  });
  tearDown(() => f.tearDown());

  test('a login links its account to the external account the user started from', () async {
    await expectLater(
      completeBankConsent(bank.api(), {"code": "x", "state": "unknown"}, prefs: prefs),
      throwsA(isA<EbConsentException>().having((e) => e.reason, "reason", "unknownState")),
    );
    ExternalSource source = await connect();

    Map<String, dynamic> auth = jsonDecode(bank.requests.firstWhere((r) => r.url.path == "/auth").body);
    expect(auth["redirect_url"], "https://cashcaval.cvjd.me/eb/callback");
    expect(auth["access"]["valid_until"], startsWith("2027-06-07"));
    expect(loadPendingConsent(prefs), isNull);

    expect(source.externalAccountFk, f.accountPk);
    expect(source.deviceId, device);
    EbSourceConfig config = EbSourceConfig.of(f.db.externalAccountsDao.configOf(source))!;
    expect(config.aspspName, "Northbank");
    expect(config.identificationHash, "hash-card");
    expect(config.maskedIban, "RO••4821");
    EbSourceSession session = (await loadEbSession(source.externalSourcePk))!;
    expect([session.sessionId, session.accountUid], ["session-1", "uid-card"]);
    ExternalAccount account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
    expect(account.identificationHash, "hash-card");
    ExternalSourceState state = (await f.db.externalAccountsDao.getSourceState(source.externalSourcePk))!;
    expect(state.consentValidUntil, DateTime.utc(2027, 6, 10, 10).toLocal());
    expect(state.lastSuccess, isNull);

    // A second login of the same bank finds the account by its identification hash.
    await startBankConsent(bank.api(), const EbAspsp(name: "Northbank", country: "RO"), prefs: prefs);
    EbConsentResult again = await completeBankConsent(
      bank.api(),
      {"code": "code-2", "state": loadPendingConsent(prefs)!.state},
      prefs: prefs,
    );
    Map<String, EbAccountChoice> choices = await proposeAccountChoices(f.db, again);
    expect(choices["uid-card"], EbAccountChoice.link(f.accountPk));
    expect(choices["uid-savings"]!.skips, isTrue);
  });

  test('a booking without the original amount joins the payment that a notification reported in euros', () async {
    // One euro is five lei. The bank took 2 % more.
    appStateSettings["cachedCurrencyExchange"] = {"eur": 1.0, "ron": 5.0};
    currentDatedRates = await loadDatedRates(f.db);
    addTearDown(() => currentDatedRates = DatedRates.empty());
    await connect();
    await f.notify([
      MatchingFixture.row(DateTime(2026, 12, 8, 19, 5), null, "BOOKNOOK LISBOA",
          originalAmount: -12, originalCurrency: "EUR"),
    ]);
    bank.transactions = [_row("r1", "2026-12-08", "61.20", "BOOKNOOK LISBOA")];
    await fetch(userPresent: true);
    ExternalTransaction x = (await f.db.select(f.db.externalTransactions).get()).single;
    expect([x.amount, x.originalAmount, x.originalCurrency], [-61.20, -12, "eur"]);
  });

  test('a login the bank ended returns its error', () async {
    await startBankConsent(bank.api(), const EbAspsp(name: "Northbank", country: "RO"), prefs: prefs);
    String state = loadPendingConsent(prefs)!.state;
    await expectLater(
      completeBankConsent(bank.api(), {"state": state, "error": "server_error"}, prefs: prefs),
      throwsA(isA<EbConsentException>().having((e) => e.reason, "reason", "bankError")),
    );
  });

  test('the first fetch takes the longest history, later ones start 10 days before', () async {
    ExternalSource source = await connect();
    bank.transactions = [
      _row("e1", "2026-12-01", "23.40", "ZIPRIDE TRIP"),
      _row("e2", "2026-12-05", "9.50", "CAFE LUNA"),
      _row("p1", "2026-12-09", "14.20", "PETRO PLUS", status: "PDNG"),
    ];
    bank.balances = [
      {
        "balance_type": "CLBD",
        "balance_amount": {"amount": "-412.30", "currency": "RON"},
        "reference_date": "2026-12-09",
      },
      {
        "balance_type": "ITAV",
        "balance_amount": {"amount": "1587.70", "currency": "RON"},
        "reference_date": "2026-12-10",
      },
    ];
    List<EbFetchOutcome> outcomes = await fetch();
    expect(outcomes.single.ok, isTrue);
    expect(outcomes.single.newRows, 3);
    expect(bank.transactionRequests.single.url.queryParameters["strategy"], "longest");
    List<ExternalSourceRow> rows = await rowsOf(source.externalSourcePk);
    expect(rows.map((r) => r.amount), unorderedEquals([-23.40, -9.50, -14.20]));
    expect(rows.where((r) => r.status == ExternalRowStatus.pending), hasLength(1));
    List<ExternalBalance> balances = await balancesWithoutSlates(f.db);
    expect(
      {for (ExternalBalance b in balances) b.type: b.amount},
      {ExternalBalanceType.closingBooked: -412.30, ExternalBalanceType.interimAvailable: 1587.70},
    );
    ExternalSourceState state = (await f.db.externalAccountsDao.getSourceState(source.externalSourcePk))!;
    expect(state.status, ExternalSourceStatus.active);
    expect(state.lastSuccess, now);

    // Seven hours later the pending fuel payment is gone and the bank booked it under a new
    // reference.
    now = now.add(const Duration(hours: 7));
    bank.transactions = [
      _row("e2", "2026-12-05", "9.50", "CAFE LUNA"),
      _row("e3", "2026-12-09", "14.20", "PETRO PLUS"),
    ];
    await fetch();
    Map<String, String> query = bank.transactionRequests.last.url.queryParameters;
    expect(query["date_from"], "2026-11-25");
    expect(query.containsKey("strategy"), isFalse);
    rows = await rowsOf(source.externalSourcePk);
    expect(rows.map((r) => r.sourceRef.split("|").first), unorderedEquals(["e1", "e2", "e3"]));
    expect(rows.every((r) => r.status == ExternalRowStatus.booked), isTrue);
  });

  test('the background keeps to 3 runs a day, 6 hours apart; a user with headers doesn\'t count', () async {
    await connect();
    expect((await fetch()).single.ok, isTrue);
    now = now.add(const Duration(hours: 2));
    EbFetchOutcome early = (await fetch()).single;
    expect(early.skipped, isTrue);
    expect(early.nextTry, DateTime(2026, 12, 10, 15));

    // The user is present and the IP echo answers, so the fetch sends the headers and doesn't count.
    expect((await fetch(userPresent: true, ip: "203.0.113.7")).single.ok, isTrue);
    Map<String, String> headers = bank.transactionRequests.last.headers;
    expect(headers["psu-ip-address"] ?? headers["Psu-Ip-Address"], "203.0.113.7");

    now = DateTime(2026, 12, 10, 15);
    expect((await fetch()).single.ok, isTrue);
    now = DateTime(2026, 12, 10, 21);
    expect((await fetch()).single.ok, isTrue);
    now = DateTime(2026, 12, 11, 3);
    EbFetchOutcome fourth = (await fetch()).single;
    expect(fourth.skipped, isTrue);
    expect(fourth.nextTry, DateTime(2026, 12, 11, 9));

    // Without the IP the bank requires, the user's fetch counts as the day's spare unattended read.
    EbFetchOutcome spare = (await fetch(userPresent: true)).single;
    expect(spare.ok, isTrue);
    expect(spare.withoutPsuHeaders, isTrue);
    expect((await fetch(userPresent: true)).single.skipped, isTrue);
  });

  test('an ended session, a rate limit and a missing session each leave their state', () async {
    ExternalSource source = await connect();
    String pk = source.externalSourcePk;

    bank.failure = bank.json({"error": "ASPSP_RATE_LIMIT_EXCEEDED", "message": "Too many requests"}, 429);
    EbFetchOutcome limited = (await fetch()).single;
    expect(limited.errorCode, "ASPSP_RATE_LIMIT_EXCEEDED");
    expect(EbFetchState(prefs).of("RO/Northbank").backoffUntil, now.add(const Duration(hours: 6)));
    now = now.add(const Duration(hours: 1));
    expect((await fetch(userPresent: true, ip: "203.0.113.7")).single.skipped, isTrue);

    now = now.add(const Duration(hours: 6));
    bank.failure = bank.json({"error": "EXPIRED_SESSION", "message": "Session expired"}, 401);
    expect((await fetch()).single.errorCode, "EXPIRED_SESSION");
    expect((await f.db.externalAccountsDao.getSourceState(pk))!.status, ExternalSourceStatus.expired);

    await saveEbSession(pk, null);
    bank.failure = null;
    now = now.add(const Duration(hours: 7));
    expect((await fetch()).single.errorCode, ebErrorNoSession);
    expect((await f.db.externalAccountsDao.getSourceState(pk))!.status, ExternalSourceStatus.needsSetup);
  });

  test('the budget says when the next background run may start', () {
    DateTime at = DateTime(2026, 12, 10, 12);
    EbBankBudget budget = EbBankBudget(unattendedRuns: [
      DateTime(2026, 12, 9, 13),
      DateTime(2026, 12, 9, 20),
      DateTime(2026, 12, 10, 6),
    ]);
    expect(budget.allowsBackgroundRun(at), isFalse);
    expect(budget.nextBackgroundRun(at), DateTime(2026, 12, 10, 13));
    expect(budget.allowsUnattendedUserRun(at), isTrue);
    expect(EbBankBudget.fromJson(jsonDecode(jsonEncode(budget.toJson()))).runsWithinDay(at), hasLength(3));
  });

  test('renewal reminders fall at 10:00, 14, 7 and 1 days before access ends', () {
    DateTime until = DateTime(2027, 6, 10, 12);
    expect(ebReminderTimes(until, DateTime(2027, 5, 1)), {
      14: DateTime(2027, 5, 27, 10),
      7: DateTime(2027, 6, 3, 10),
      1: DateTime(2027, 6, 9, 10),
    });
    expect(ebReminderTimes(until, DateTime(2027, 6, 5)).keys, [1]);
    expect(ebReminderTimes(until, DateTime(2027, 6, 9, 11)), isEmpty);
    expect(ebReminderId("s1", 14), isNot(ebReminderId("s1", 7)));
  });

  test('the renewal reminders of a removed source end', () async {
    tz.initializeTimeZones();
    RecordingNotifications notifications = RecordingNotifications();
    FlutterLocalNotificationsPlatform.instance = notifications;
    notifications.pending[101] = const PendingNotificationRequest(101, "", "Rent", "upcomingTransaction");
    ExternalSource source = await connect();
    await f.db.externalAccountsDao
        .setConsentValidUntil(source.externalSourcePk, DateTime.now().add(const Duration(days: 60)));
    StreamSubscription<Object?> watch = await keepBankRenewalReminders(f.db, deviceId: device);
    addTearDown(watch.cancel);
    expect(notifications.pending, hasLength(4));

    await f.db.externalAccountsDao.removeSource(source.externalSourcePk);
    await waitUntil(() => notifications.pending.length == 1);
    expect(notifications.pending.keys, [101]);
  });
}

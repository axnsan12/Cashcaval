import 'dart:async';
import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart' show currentDatedRates;
import 'package:budget/struct/dayRateFollow.dart';
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/settingsTables.dart' show dayOf;
import 'package:drift/drift.dart' show TableUpdate, TableUpdateQuery;
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;

// Keeps the exchange rates current without the user (docs/features/historical-exchange-rates.md,
// "When rates are fetched"): today's rates, and the dated snapshots that conversions need. Checks on
// start and on resume, when the rates in use age while the app stays open, and shortly after accounts,
// transactions or budgets change. A check that fails repeats later by itself.

// Today's rates are fetched again once they are this old, or were fetched on another day.
const Duration latestRatesMaxAge = Duration(hours: 6);

// The waits before the next attempt: after a failure, after a failed retry, and so on. The last one
// repeats. Checks that something else starts leave the wait as it is.
const List<Duration> rateRetryDelays = [
  Duration(minutes: 1),
  Duration(minutes: 5),
  Duration(minutes: 15),
  Duration(hours: 1),
];

// How long the accounts, transactions and budgets must rest before a check follows their change.
const Duration rateChangeDebounce = Duration(seconds: 3);

// Settings key, from Cashew, of the time today's rates were downloaded.
const String ratesRetrievedSetting = "cachedCurrencyExchangeRetrievedDate";

// Counts the changes of today's rates in the settings. WatchAllWallets hands out the accounts again when
// it grows, so every widget that converts with them rebuilds. Rebuilding the whole app would do the
// same, and hold up the UI for longer.
final ValueNotifier<int> latestRatesRevision = ValueNotifier(0);

// Returns when the rates in the settings were downloaded, or null when that is not known.
DateTime? latestRatesRetrieved(Map<String, dynamic> settings) =>
    DateTime.tryParse(settings[ratesRetrievedSetting]?.toString() ?? "");

// Returns whether the settings need new rates: they hold none, or theirs are older than `maxAge`,
// from another day, or from a time that has not come yet, as after a change of the clock.
bool latestRatesStale(
  Map<String, dynamic> settings, {
  required DateTime now,
  Duration maxAge = latestRatesMaxAge,
}) {
  DateTime? retrieved = latestRatesRetrieved(settings);
  if ((settings["cachedCurrencyExchange"] as Map?)?.isNotEmpty != true) return true;
  if (retrieved == null || retrieved.isAfter(now)) return true;
  return dayOf(retrieved) != dayOf(now) || now.difference(retrieved) >= maxAge;
}

class ExchangeRateUpdates extends ChangeNotifier with WidgetsBindingObserver {
  ExchangeRateUpdates(this.db, {this.client, DateTime Function()? now})
      : now = now ?? DateTime.now;

  final FinanceDatabase db;
  final http.Client? client;
  final DateTime Function() now;

  // The days downloaded and to download while a download of dated rates runs, otherwise null.
  final ValueNotifier<(int done, int total)?> progress = ValueNotifier(null);

  // Whether the last check could not get every rate it asked for.
  bool lastCheckFailed = false;

  // Whether the user cancelled the download of dated rates. It stays off until the next launch, or
  // until the user starts it.
  bool historyCancelled = false;

  StreamSubscription<Set<TableUpdate>>? _changes;
  Timer? _debounce;
  Timer? _nextCheck;
  Future<void>? _running;
  Duration? _queued;
  int _failedRetries = 0;
  // What the current check stored and the screen doesn't show yet.
  bool _newRows = false;
  bool _newLatestRates = false;
  bool _started = false;
  bool _stopped = false;

  // Starts the automatic checks with a first one.
  void start() {
    if (_started || _stopped) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    _changes = db
        .tableUpdates(TableUpdateQuery.onAllTables([db.wallets, db.transactions, db.budgets]))
        .listen((_) => checkSoon());
    check();
  }

  // Ends the automatic checks. A download in progress writes nothing more.
  void stop() {
    _stopped = true;
    if (_started) WidgetsBinding.instance.removeObserver(this);
    _changes?.cancel();
    _debounce?.cancel();
    _nextCheck?.cancel();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    _failedRetries = 0;
    check();
  }

  // Checks after a sync, which can bring currencies and dates, and when the user refreshes. Rates of
  // the last minute are recent enough, such as the ones this start fetched.
  void refresh() {
    if (_started) check(maxAge: const Duration(minutes: 1));
  }

  // Checks once the changes to the data have ended.
  void checkSoon() {
    if (!_started || _stopped) return;
    _debounce?.cancel();
    _debounce = Timer(rateChangeDebounce, check);
  }

  // Fetches today's rates when they are older than `maxAge`, then the dated rates that are missing.
  // A call while a check runs makes it run once more, so a change during a check is not missed.
  Future<void> check({Duration maxAge = latestRatesMaxAge}) {
    if (_stopped) return Future.value();
    if (_running != null) {
      _queued = _queued == null || maxAge < _queued! ? maxAge : _queued;
      return _running!;
    }
    return _running = _checkUntilDone(maxAge).whenComplete(() => _running = null);
  }

  // Downloads the missing dated rates because the user asked for it.
  Future<void> downloadHistory() {
    historyCancelled = false;
    return check();
  }

  void cancelHistory() {
    historyCancelled = true;
    notifyListeners();
  }

  Future<void> _checkUntilDone(Duration maxAge) async {
    Duration? next = maxAge;
    while (next != null && !_stopped) {
      _queued = null;
      _nextCheck?.cancel();
      bool succeeded = false;
      try {
        succeeded = await _checkOnce(next);
      } catch (e) {
        print("Error updating exchange rates: " + e.toString());
      }
      progress.value = null;
      if (_stopped) return;
      await _followDayRates();
      if (_stopped) return;
      _showNewRates();
      lastCheckFailed = !succeeded;
      _scheduleNextCheck(succeeded);
      notifyListeners();
      next = _queued;
    }
  }

  // Returns whether every rate that was due arrived.
  Future<bool> _checkOnce(Duration maxAge) async {
    if (latestRatesStale(appStateSettings, now: now(), maxAge: maxAge) &&
        !await _updateLatestRates()) {
      return false;
    }
    if (_stopped) return false;
    // Accounts in a new currency get their row of today from the rates at hand.
    if (await seedCachedRates(db, appStateSettings["cachedCurrencyExchange"],
        retrieved: latestRatesRetrieved(appStateSettings),
        now: now(),
        notify: false)) {
      _newRows = true;
    }
    if (!exchangeRatesByDateOn() || historyCancelled || _stopped) return true;
    String? primary = await primaryCurrencyOf(db);
    if (primary == null) return true;
    RateGaps gaps = loadRateGaps(now: now());
    BackfillResult result = await backfillExchangeRates(
      db,
      primary: primary,
      cachedCurrencyExchange: appStateSettings["cachedCurrencyExchange"],
      gaps: gaps,
      client: client,
      onProgress: (done, total) => progress.value = (done, total),
      shouldCancel: () => historyCancelled || !exchangeRatesByDateOn(),
      shouldAbandon: () => _stopped,
      now: now(),
    );
    if (_stopped) return false;
    if (gaps.changed) await saveRateGaps(gaps, now: now());
    if (result.stored > 0) {
      _newRows = true;
      print("Stored exchange rates for " + result.stored.toString() + " days");
    }
    return !result.failed;
  }

  // Fetches today's rates into the settings and stores them as today's row. Keeps the rates at hand
  // when no usable answer comes, and the last known rate of a currency in use that the answer lacks.
  Future<bool> _updateLatestRates() async {
    Map<String, dynamic>? fetched = (await fetchSnapshot("latest", client: client)).rates;
    if (fetched == null || _stopped) return false;
    Set<String> inUse = await currenciesInUse(db);
    if (_stopped) return false;
    Map<dynamic, dynamic> before = appStateSettings["cachedCurrencyExchange"] ?? {};
    Map<String, dynamic> rates = {
      ...fetched,
      for (String currency in inUse)
        if (!isRate(fetched[currency]) && isRate(before[currency]))
          currency: before[currency],
    };
    if (inUse.any((currency) => rates[currency] != before[currency])) {
      _newLatestRates = true;
    }
    appStateSettings[ratesRetrievedSetting] = now().toString();
    appStateSettings["cachedCurrencyExchange"] = rates;
    await storeSnapshot(db, dayOf(now()), fetched, inUse, notify: false);
    _newRows = true;
    if (_stopped) return false;
    await updateSettings("cachedCurrencyExchange", rates, updateGlobalState: false);
    notifyListeners();
    return true;
  }

  // Brings payments at the rate of their day to the rates that arrived. A check follows each change of the
  // transactions, so this also covers what was added or synced since.
  Future<void> _followDayRates() async {
    try {
      bool newRates = _newRows;
      int followed = await followDayRates(
        db,
        loadRates: () async => newRates ? await loadDatedRates(db) : currentDatedRates,
        now: now(),
      );
      if (followed > 0) print("Brought " + followed.toString() + " payments to the rate of their day");
    } catch (e) {
      print("Error bringing payments to the rate of their day: " + e.toString());
    }
  }

  // Refreshes what is on screen, once per check. Totals of past days follow the rows. Balances
  // convert with the settings' rates, and follow latestRatesRevision.
  void _showNewRates() {
    if (_newRows) notifyRatesChanged(db);
    if (_newLatestRates) latestRatesRevision.value++;
    _newRows = false;
    _newLatestRates = false;
  }

  void _scheduleNextCheck(bool succeeded) {
    if (!_started) return;
    Duration wait;
    if (succeeded) {
      _failedRetries = 0;
      DateTime time = now();
      DateTime retrieved = latestRatesRetrieved(appStateSettings) ?? time;
      Duration untilOld = latestRatesMaxAge - time.difference(retrieved);
      Duration untilTomorrow =
          DateTime(time.year, time.month, time.day + 1).difference(time);
      wait = untilOld < untilTomorrow ? untilOld : untilTomorrow;
      if (wait < rateRetryDelays.first) wait = rateRetryDelays.first;
    } else {
      wait = rateRetryDelays[min(_failedRetries, rateRetryDelays.length - 1)];
    }
    _nextCheck = Timer(wait, () {
      if (!succeeded) _failedRetries++;
      AppLifecycleState? state = WidgetsBinding.instance.lifecycleState;
      // Out of sight, the app waits for its next resume.
      if (state == null ||
          state == AppLifecycleState.resumed ||
          state == AppLifecycleState.inactive) {
        check();
      }
    });
  }
}

ExchangeRateUpdates? _updates;

// The rate updates of the app's database.
ExchangeRateUpdates get exchangeRateUpdates {
  if (_updates?.db != global.database) {
    _updates?.stop();
    _updates = ExchangeRateUpdates(global.database);
  }
  return _updates!;
}

@visibleForTesting
set exchangeRateUpdates(ExchangeRateUpdates updates) => _updates = updates;

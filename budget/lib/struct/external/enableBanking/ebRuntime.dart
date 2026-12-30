import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:budget/database/tables.dart';
import 'package:budget/pages/activityPage.dart' show loadRecentlyDeletedTransactions;
import 'package:budget/struct/backgroundJobs.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadDatedRates;
import 'package:budget/struct/external/balanceReminders.dart' show updateBalanceRemindersInBackground;
import 'package:budget/struct/external/enableBanking/ebApp.dart';
import 'package:budget/struct/external/enableBanking/ebFetch.dart';
import 'package:budget/struct/external/enableBanking/ebReminders.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:budget/struct/storage/storageConnection.dart' show loadStorageConnection;
import 'package:budget/struct/syncClient.dart' show noteUnsentChanges;
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Runs the bank sources in the app and in background jobs (EA8, docs/features/external-accounts.md
// §8.1). In the app, Cashcaval fetches on start and on resume when the last fetch of a bank is over 30
// minutes old, with the user present. While Cashcaval is closed, WorkManager runs the "bank" task every
// 8 hours, which fetches without PSU headers within the bank's budget.

String ebUserAgent() =>
    "Cashcaval/${packageInfoGlobal?.version ?? "1"} (Android)";

String ebAcceptLanguage() => PlatformDispatcher.instance.locale.toLanguageTag();

class _BankRuntime with WidgetsBindingObserver {
  _BankRuntime(this.db);

  final FinanceDatabase db;
  Future<List<EbFetchOutcome>>? _running;

  Future<void> start() async {
    WidgetsBinding.instance.addObserver(this);
    await scheduleBankFetches(db, deviceId: clientID);
    await fetchIfDue();
    // Runs after the first fetch, by which time the app has set the local time zone.
    await keepBankRenewalReminders(db, deviceId: clientID);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) fetchIfDue();
  }

  Future<void> fetchIfDue() async {
    if (appDataClosed) return;
    try {
      if (!await bankFetchDue(db, deviceId: clientID, prefs: sharedPreferences)) return;
      await fetch();
    } catch (e, stack) {
      print("Bank fetch failed: ${errorForLog(e)}\n$stack");
    }
  }

  // Fetches with the user present. A call while a fetch runs waits for that fetch, unless it asks
  // for one source, which then runs after it.
  Future<List<EbFetchOutcome>> fetch({String? sourcePk}) async {
    while (_running != null) {
      List<EbFetchOutcome> done = await _running!;
      if (sourcePk == null) return done;
    }
    Future<List<EbFetchOutcome>> run = fetchBankSources(
      db,
      deviceId: clientID,
      userPresent: true,
      sourcePk: sourcePk,
      prefs: sharedPreferences,
      userAgent: ebUserAgent(),
      acceptLanguage: ebAcceptLanguage(),
    );
    _running = run;
    try {
      return await run;
    } finally {
      _running = null;
    }
  }
}

_BankRuntime? _bankRuntime;

// Whether the app updates its bank sources now.
bool get isFetchingBanks => _bankRuntime?._running != null;

// Starts the bank sources in the app, on Android.
Future<void> startBankSources(FinanceDatabase db) async {
  if (!ebKeys.available || _bankRuntime != null) return;
  _bankRuntime = _BankRuntime(db);
  await _bankRuntime!.start();
}

// Fetches this device's bank sources now, or only `sourcePk`, with the user present.
Future<List<EbFetchOutcome>> fetchBanksNow({String? sourcePk}) async {
  if (_bankRuntime == null) {
    return fetchBankSources(
      database,
      deviceId: clientID,
      userPresent: true,
      sourcePk: sourcePk,
      prefs: sharedPreferences,
      userAgent: ebUserAgent(),
      acceptLanguage: ebAcceptLanguage(),
    );
  }
  return _bankRuntime!.fetch(sourcePk: sourcePk);
}

// The background job's task: fetches the banks while Cashcaval is closed (§8.4). It leaves the database
// to the UI when the UI is running, before it opens the database and before each bank.
Future<void> fetchBanksInBackground() async {
  if (await backgroundUiActive()) return;
  sharedPreferences = await SharedPreferences.getInstance();
  String? device = sharedPreferences.getString("clientID");
  if (device == null) return;
  clientID = device;
  appStateSettings = await getUserSettings();
  loadStorageConnection();
  // A deletion adds to the list and stores all of it.
  await loadRecentlyDeletedTransactions();
  if (await backgroundUiActive()) return;
  database = await constructDb('db');
  try {
    // A payment in another currency is compared at the rate of its day.
    currentDatedRates = await loadDatedRates(database);
    await fetchBankSources(
      database,
      deviceId: device,
      userPresent: false,
      prefs: sharedPreferences,
      userAgent: ebUserAgent(),
      acceptLanguage: ebAcceptLanguage(),
      shouldStop: backgroundUiActive,
    );
    await noteUnsentChanges(database);
    try {
      // The bank's balances start the time to the next checks over. The app does it itself when it starts.
      if (!await backgroundUiActive()) await updateBalanceRemindersInBackground();
    } catch (e) {
      print("Error updating the notifications about balance checks: " + e.toString());
    }
  } finally {
    await database.close();
  }
}

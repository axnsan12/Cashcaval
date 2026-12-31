import 'dart:async';
import 'dart:convert';
import 'dart:ui' show PlatformDispatcher;

import 'package:budget/database/tables.dart';
import 'package:budget/pages/activityPage.dart' show loadRecentlyDeletedTransactions;
import 'package:budget/pages/external/externalWidgets.dart' show bankRowAmountText;
import 'package:budget/pages/external/newRowPrompt.dart';
import 'package:budget/struct/backgroundJobs.dart';
import 'package:budget/struct/currencyFunctions.dart' show loadCurrencyJSON;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadDatedRates;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/matchRunner.dart' show runMatchingForAccount;
import 'package:budget/struct/external/newRowAsks.dart';
import 'package:budget/struct/external/notificationDiagnostics.dart';
import 'package:budget/struct/external/notificationFailures.dart';
import 'package:budget/struct/external/notificationLinks.dart';
import 'package:budget/struct/external/notificationSource.dart';
import 'package:budget/struct/notificationsGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:budget/struct/storage/storageConnection.dart' show loadStorageConnection;
import 'package:budget/struct/syncClient.dart' show noteUnsentChanges;
import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:easy_localization/easy_localization.dart';
// Loads translations without the EasyLocalization widget, for notifications posted in the
// background.
// ignore: implementation_imports
import 'package:easy_localization/src/localization.dart';
// ignore: implementation_imports
import 'package:easy_localization/src/translations.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Runs the notification source in the app and in background jobs (EA7). In the app, Cashcaval
// drains the listener's queue on start, on resume, and a moment after each notification the
// listener queues. The listener also has a background job enqueued, which drains what is left: in the app while its UI
// is in memory, and else with `drainNotificationsInBackground`. The new rows Cashcaval asks about (newRowAsks.dart) are
// posted as local notifications, whose buttons come back through the payloads that
// `runExternalNotificationPayload` handles, and the app asks about them on its home screen after each
// drain.

const String _channelId = "bankRows";

// The payload of the notifications that EA-17 posts. An action button adds "&action=<id>".
const String _rowPayload = "externalRow";

// Writes the apps of this device's notification sources into the listener's allow-list.
Future<void> syncNotificationAllowList(FinanceDatabase db, {NotificationBridge? bridge}) async {
  NotificationBridge b = bridge ?? notificationBridge;
  if (!b.available) return;
  await b.setAllowList(await notificationAllowList(db, clientID));
}

// Writes the allow-list again shortly after a change of a template, a source or an account, also one that a sync brings
// from another device.
StreamSubscription<Object?> followNotificationTemplates(
  FinanceDatabase db, {
  NotificationBridge? bridge,
  Duration delay = const Duration(milliseconds: 500),
}) {
  Timer? timer;
  return db
      .tableUpdates(TableUpdateQuery.onAllTables([
        db.externalParseTemplates,
        db.externalSources,
        db.externalAccounts,
      ]))
      .listen((_) {
    timer?.cancel();
    timer = Timer(delay, () async {
      if (!appDataClosed) await syncNotificationAllowList(db, bridge: bridge);
    });
  });
}

class _NotificationRuntime with WidgetsBindingObserver {
  _NotificationRuntime(this.db);

  final FinanceDatabase db;
  Future<void>? _running;
  bool _again = false;
  Timer? _debounce;

  Future<void> start() async {
    WidgetsBinding.instance.addObserver(this);
    notificationBridge.queued.listen((_) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(seconds: 1), drain);
    });
    runBackgroundTaskInUi(backgroundTaskNotifications, drain);
    withdrawSettledRows(db);
    followNotificationTemplates(db);
    try {
      await syncNotificationAllowList(db);
    } catch (e) {
      print("Telling the listener its apps failed: $e");
    }
    await drain();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) drain();
  }

  // Drains the queue. A call while a drain runs makes that drain run once more, and returns when it ends.
  Future<void> drain() {
    if (appDataClosed) return Future.value();
    if (_running != null) _again = true;
    return _running ??= _drain();
  }

  Future<void> _drain() async {
    try {
      do {
        _again = false;
        await drainNotifications(
          db,
          deviceId: clientID,
          bridge: notificationBridge,
          failures: notificationFailures,
          diagnostics: FileNotificationDiagnostics(),
          asks: newRowAsks,
        );
      } while (_again);
    } catch (e, stack) {
      print("Draining notifications failed: ${errorForLog(e)}\n$stack");
    } finally {
      _running = null;
    }
    newRowPrompts.schedule();
  }
}

_NotificationRuntime? _runtime;

// Starts the notification source in the app, on Android. Cashew's notification configurations
// become Cashcaval templates first, once per database.
Future<void> startNotificationSource(FinanceDatabase db) async {
  if (!notificationBridge.available || _runtime != null) return;
  await notificationFailures.moveOutOfPreferences(sharedPreferences);
  try {
    await db.externalAccountsDao.convertCashewScannerTemplates();
    await keepNotificationLinks(db);
  } catch (e) {
    print("Converting Cashew's notification configurations failed: $e");
  }
  _runtime = _NotificationRuntime(db);
  await _runtime!.start();
}

// Drains the queue now, for pages that just changed a source.
Future<void> drainNotificationsNow() async => _runtime?.drain();

String _rowName(ExternalTransaction x) => (x.displayName ?? x.counterparty ?? "").trim();

int _notificationId(String externalTransactionPk) =>
    externalTransactionPk.hashCode & 0x7fffffff;

Future<String?> _categoryName(FinanceDatabase db, String? categoryPk) async {
  if (categoryPk == null) return null;
  TransactionCategory? category = await db.getCategoryInstanceOrNull(categoryPk);
  return category?.name;
}

NotificationDetails _details(List<AndroidNotificationAction> actions) => NotificationDetails(
      android: AndroidNotificationDetails(
        _channelId,
        "external-notify-channel".tr(),
        channelDescription: "external-notify-channel-description".tr(),
        importance: Importance.high,
        priority: Priority.high,
        actions: actions,
      ),
    );

// The notifications of the rows Cashcaval asks about. Tests replace it with a recorder.
NewRowNotifier newRowNotifier = const LocalNewRowNotifier();

// The rows that wait for an answer on this device.
NewRowAsks get newRowAsks => NewRowAsks(sharedPreferences, newRowNotifier);

// Returns the text under the title of a row's notification: whether Cashcaval may have the payment
// already, else the category that Add gives it.
String newRowNotificationText(String? category, {required bool candidate}) {
  if (candidate) return "external-notify-candidate".tr();
  return category == null
      ? "external-notify-not-in-cashcaval".tr()
      : "external-notify-not-in-cashcaval-category".tr(args: [category]);
}

// Posts new bank rows as local notifications (EA-17).
class LocalNewRowNotifier implements NewRowNotifier {
  const LocalNewRowNotifier();

  @override
  Future<void> withdraw(String externalTransactionPk) async {
    if (!notificationBridge.available) return;
    await flutterLocalNotificationsPlugin.cancel(id: _notificationId(externalTransactionPk));
  }

  @override
  Future<void> post(
    ExternalAccount account,
    ExternalTransaction row, {
    required bool candidate,
  }) async {
    ExternalDraft? draft = await draftFromExternal(database, row.externalTransactionPk);
    String? category = await _categoryName(database, draft?.categoryPk);
    List<TransactionWallet> wallets = await database.getAllWallets();
    Map<String, TransactionWallet> walletsByPk = {for (TransactionWallet w in wallets) w.walletPk: w};
    String amount = bankRowAmountText(
      AllWallets(list: wallets, indexedByPk: walletsByPk).unhidden,
      row,
      account,
    );
    await flutterLocalNotificationsPlugin.show(
      id: _notificationId(row.externalTransactionPk),
      title: "${account.nameIn(walletsByPk)} · $amount ${_rowName(row)}",
      body: newRowNotificationText(category, candidate: candidate),
      notificationDetails: _details([
        AndroidNotificationAction("add", "add".tr(), showsUserInterface: true),
        AndroidNotificationAction("edit", "edit".tr(), showsUserInterface: true),
      ]),
      payload: "$_rowPayload?pk=${Uri.encodeQueryComponent(row.externalTransactionPk)}",
    );
  }
}

// Returns a notification's payload with the button the user tapped, for the payload of EA-17.
String? payloadWithAction(NotificationResponse response) {
  String? payload = response.payload;
  String? action = response.actionId;
  if (payload == null || action == null || action.isEmpty) return payload;
  if (!payload.startsWith(_rowPayload)) return payload;
  return "$payload&action=${Uri.encodeQueryComponent(action)}";
}

// Withdraws the notification of each waiting row that the user or the matching engine settles
// anywhere in the app. Runs shortly after the last change.
StreamSubscription<Object?> withdrawSettledRows(
  FinanceDatabase db, {
  Duration delay = const Duration(milliseconds: 500),
}) {
  Timer? timer;
  return db
      .tableUpdates(TableUpdateQuery.onAllTables([
        db.externalMatchDecisions,
        db.externalMatches,
        db.externalTransactions,
      ]))
      .listen((_) {
    timer?.cancel();
    timer = Timer(delay, () async {
      if (!appDataClosed) await newRowAsks.open(db);
    });
  });
}

// Handles the payload of an EA-17 notification. Returns false for any other payload. Add adds the
// transaction, and opens the add page when no category is known. Edit, or a tap on the notification,
// opens the add page on the row. Either one answers the question, so the home screen doesn't ask.
//
// The notification can be older than what the user did since. A payment that was settled meanwhile
// opens what became of it instead. When Cashcaval has a candidate for the payment, Add and a tap open the
// sheet that asks about it.
Future<bool> runExternalNotificationPayload(
  String payload, {
  required Future<void> Function(String externalTransactionPk) openAdd,
  required Future<void> Function(String externalTransactionPk, SettledRow settled) openSettled,
  required void Function(String message) show,
}) async {
  Uri uri = Uri.parse(payload);
  String? pk = uri.queryParameters["pk"];
  String? action = uri.queryParameters["action"];
  if (pk == null) return false;
  if (uri.path == _rowPayload) {
    await newRowAsks.answered(pk);
    newRowPrompts.closeFor(pk);
    ExternalTransaction? row = await database.externalAccountsDao.getTransaction(pk);
    if (row != null) await runMatchingForAccount(database, row.externalAccountFk);
    SettledRow? settled = await settledRowOf(database, pk);
    if (settled != null) {
      show((settled.entry == null ? "external-notify-ignored" : "external-notify-settled").tr());
      await openSettled(pk, settled);
      return true;
    }
    if (action != "edit" && await newRowPrompts.askAboutCandidate(pk)) return true;
    if (action == "add") {
      ExternalDraft? draft = await draftFromExternal(database, pk);
      String? added = await quickAddExternal(database, pk);
      if (added != null) {
        show("external-notify-added".tr(args: [draft?.title ?? ""]));
        return true;
      }
    }
    await openAdd(pk);
    return true;
  }
  return false;
}

// Loads the strings of the app's language for code that runs without the EasyLocalization widget.
Future<void> loadTranslationsInBackground() async {
  String code = appStateSettings["locale"]?.toString() ?? "System";
  if (code == "System") code = PlatformDispatcher.instance.locale.languageCode;
  Future<Map<String, dynamic>?> load(String c) async {
    try {
      return jsonDecode(
        await rootBundle.loadString("assets/translations/generated/${c.replaceAll("_", "-")}.json"),
      ) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic>? english = await load("en");
  Map<String, dynamic>? chosen = code == "en" ? english : await load(code) ?? await load(code.split("_").first);
  Localization.load(
    Locale(code),
    translations: Translations(chosen ?? english),
    fallbackTranslations: Translations(english),
  );
}

// The background job's task: drains the queue while Cashcaval is closed (§8.3, §8.4). It leaves the
// queue to the UI when the UI is running, both before it opens the database and before each
// account's write.
Future<void> drainNotificationsInBackground() async {
  if (await backgroundUiActive()) return;
  sharedPreferences = await SharedPreferences.getInstance();
  String? device = sharedPreferences.getString("clientID");
  if (device == null) return;
  clientID = device;
  appStateSettings = await getUserSettings();
  loadStorageConnection();
  // A deletion adds to the list and stores all of it.
  await loadRecentlyDeletedTransactions();
  await loadTranslationsInBackground();
  await loadCurrencyJSON();
  await flutterLocalNotificationsPlugin.initialize(
    settings: const InitializationSettings(
      android: AndroidInitializationSettings('ic_stat_cashcaval'),
    ),
  );
  if (await backgroundUiActive()) return;
  database = await constructDb('db');
  try {
    // A payment in another currency is compared at the rate of its day.
    currentDatedRates = await loadDatedRates(database);
    await drainNotifications(
      database,
      deviceId: device,
      bridge: notificationBridge,
      failures: notificationFailures,
      diagnostics: FileNotificationDiagnostics(),
      asks: newRowAsks,
      shouldStop: backgroundUiActive,
    );
    await noteUnsentChanges(database);
  } finally {
    await database.close();
  }
}

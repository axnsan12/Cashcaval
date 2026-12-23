import 'dart:async';
import 'dart:convert';
import 'dart:ui' show PlatformDispatcher;

import 'package:budget/database/tables.dart';
import 'package:budget/struct/backgroundJobs.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/notificationDiagnostics.dart';
import 'package:budget/struct/external/notificationSource.dart';
import 'package:budget/struct/notificationsGlobal.dart';
import 'package:budget/struct/settings.dart';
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
// listener queues. While Cashcaval is closed, the listener starts a background job, which drains the
// queue with `drainNotificationsInBackground`. New rows that matched nothing are posted as local
// notifications for accounts set to "Ask me" or "Add at once" (EA-17); their buttons come back
// through the payloads that `runExternalNotificationPayload` handles.

const String _channelId = "bankRows";

// Payloads of the notifications that EA-17 posts. An action button adds "&action=<id>".
const String _rowPayload = "externalRow";
const String _addedPayload = "externalAdded";

// Writes the apps of this device's notification sources into the listener's allow-list.
Future<void> syncNotificationAllowList(FinanceDatabase db, {NotificationBridge? bridge}) async {
  NotificationBridge b = bridge ?? notificationBridge;
  if (!b.available) return;
  await b.setAllowList(await notificationAllowList(db, clientID));
}

class _NotificationRuntime with WidgetsBindingObserver {
  _NotificationRuntime(this.db);

  final FinanceDatabase db;
  bool _running = false;
  bool _again = false;
  Timer? _debounce;

  Future<void> start() async {
    WidgetsBinding.instance.addObserver(this);
    notificationBridge.queued.listen((_) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(seconds: 1), drain);
    });
    await syncNotificationAllowList(db);
    await drain();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) drain();
  }

  // Drains the queue. A call while a drain runs makes that drain run once more.
  Future<void> drain() async {
    if (appDataClosed) return;
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    try {
      do {
        _again = false;
        await drainNotifications(
          db,
          deviceId: clientID,
          bridge: notificationBridge,
          failures: NotificationFailures(sharedPreferences),
          diagnostics: FileNotificationDiagnostics(),
          notifier: const LocalNewRowNotifier(),
        );
      } while (_again);
    } catch (e, stack) {
      print("Draining notifications failed: $e\n$stack");
    } finally {
      _running = false;
    }
  }
}

_NotificationRuntime? _runtime;

// Starts the notification source in the app, on Android. Cashew's notification configurations
// become Cashcaval templates first, once per database.
Future<void> startNotificationSource(FinanceDatabase db) async {
  if (!notificationBridge.available || _runtime != null) return;
  try {
    await db.externalAccountsDao.convertCashewScannerTemplates();
  } catch (e) {
    print("Converting Cashew's notification configurations failed: $e");
  }
  _runtime = _NotificationRuntime(db);
  await _runtime!.start();
}

// Drains the queue now, for pages that just changed a source.
Future<void> drainNotificationsNow() async => _runtime?.drain();

String _amountText(double amount) =>
    (amount < 0 ? "−" : "+") + amount.abs().toStringAsFixed(2);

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

// Posts new bank rows as local notifications (EA-17).
class LocalNewRowNotifier implements NewRowNotifier {
  const LocalNewRowNotifier();

  @override
  Future<void> ask(ExternalAccount account, ExternalTransaction row) async {
    ExternalDraft? draft = await draftFromExternal(database, row.externalTransactionPk);
    String? category = await _categoryName(database, draft?.categoryPk);
    await flutterLocalNotificationsPlugin.show(
      id: _notificationId(row.externalTransactionPk),
      title: "${account.name} · ${_amountText(row.amount ?? 0)} ${_rowName(row)}",
      body: category == null
          ? "external-notify-not-in-cashcaval".tr()
          : "external-notify-not-in-cashcaval-category".tr(args: [category]),
      notificationDetails: _details([
        AndroidNotificationAction("add", "add".tr(), showsUserInterface: true),
        AndroidNotificationAction("edit", "edit".tr(), showsUserInterface: true),
      ]),
      payload: "$_rowPayload?pk=${Uri.encodeQueryComponent(row.externalTransactionPk)}",
    );
  }

  @override
  Future<void> added(ExternalAccount account, ExternalTransaction row, String transactionPk) async {
    String? category = await _categoryName(
      database,
      (await database.getTransactionFromPk(transactionPk)).categoryFk,
    );
    await flutterLocalNotificationsPlugin.show(
      id: _notificationId(row.externalTransactionPk),
      title: "external-notify-added".tr(args: ["${_amountText(row.amount ?? 0)} ${_rowName(row)}"]),
      body: [account.name, if (category != null) category].join(" · "),
      notificationDetails: _details([
        AndroidNotificationAction("undo", "review-undo".tr(), showsUserInterface: true),
      ]),
      payload: "$_addedPayload?pk=${Uri.encodeQueryComponent(row.externalTransactionPk)}"
          "&transactionPk=${Uri.encodeQueryComponent(transactionPk)}",
    );
  }
}

// Returns a notification's payload with the button the user tapped, for the payloads of EA-17.
String? payloadWithAction(NotificationResponse response) {
  String? payload = response.payload;
  String? action = response.actionId;
  if (payload == null || action == null || action.isEmpty) return payload;
  if (!payload.startsWith(_rowPayload) && !payload.startsWith(_addedPayload)) return payload;
  return "$payload&action=${Uri.encodeQueryComponent(action)}";
}

// Handles the payload of an EA-17 notification. Returns false for any other payload.
//
// - A row's Add adds the transaction the way "Add at once" does, and opens the add page when no
//   category is known; its Edit, or a tap on it, opens the add page on the row.
// - An added row's Undo deletes the transaction and puts the row back under Unmatched; a tap opens
//   the transaction.
Future<bool> runExternalNotificationPayload(
  String payload, {
  required Future<void> Function(String externalTransactionPk) openAdd,
  required Future<void> Function(String transactionPk) openTransaction,
  required void Function(String message) show,
}) async {
  Uri uri = Uri.parse(payload);
  String? pk = uri.queryParameters["pk"];
  String? action = uri.queryParameters["action"];
  if (pk == null) return false;
  if (uri.path == _rowPayload) {
    await flutterLocalNotificationsPlugin.cancel(id: _notificationId(pk));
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
  if (uri.path == _addedPayload) {
    String? transactionPk = uri.queryParameters["transactionPk"];
    if (transactionPk == null) return false;
    if (action == "undo") {
      await flutterLocalNotificationsPlugin.cancel(id: _notificationId(pk));
      await database.deleteTransaction(transactionPk);
      await restoreDecision(database, pk, null);
      show("external-notify-undone".tr());
      return true;
    }
    await openTransaction(transactionPk);
    return true;
  }
  return false;
}

// Loads the strings of the app's language for code that runs without the EasyLocalization widget.
Future<void> _loadTranslations() async {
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
  await _loadTranslations();
  await flutterLocalNotificationsPlugin.initialize(
    settings: const InitializationSettings(
      android: AndroidInitializationSettings('ic_stat_cashcaval'),
    ),
  );
  if (await backgroundUiActive()) return;
  database = await constructDb('db');
  try {
    await drainNotifications(
      database,
      deviceId: device,
      bridge: notificationBridge,
      failures: NotificationFailures(sharedPreferences),
      diagnostics: FileNotificationDiagnostics(),
      notifier: const LocalNewRowNotifier(),
      shouldStop: backgroundUiActive,
    );
  } finally {
    await database.close();
  }
}

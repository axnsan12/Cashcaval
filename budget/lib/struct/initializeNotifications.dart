import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/openTransaction.dart' show openStoredTransaction;
import 'package:budget/pages/external/addFromExternal.dart';
import 'package:budget/pages/external/balanceChecksPage.dart';
import 'package:budget/pages/external/bankSourcePage.dart';
import 'package:budget/pages/upcomingOverdueTransactionsPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/balanceReminders.dart' show balanceReminderPayload;
import 'package:budget/struct/external/enableBanking/ebReminders.dart';
import 'package:budget/struct/external/notificationRuntime.dart';
import 'package:budget/struct/notificationsGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/notificationsSettings.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/util/debouncer.dart';
import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

Future<String?> initializeNotifications() async {
  // Since iOS cannot send scheduled notifications when the app is open
  // There is no need to listen to incoming notification payloads
  if (getPlatform(ignoreEmulation: true) != PlatformOS.isIOS) {
    const AndroidInitializationSettings initializationSettingsAndroid =
        AndroidInitializationSettings('ic_stat_cashcaval');
    final DarwinInitializationSettings initializationSettingsDarwin =
        DarwinInitializationSettings();

    final InitializationSettings initializationSettings =
        InitializationSettings(
      android: initializationSettingsAndroid,
      iOS: initializationSettingsDarwin,
    );
    await flutterLocalNotificationsPlugin.initialize(
      settings: initializationSettings,
      onDidReceiveBackgroundNotificationResponse: onSelectNotification,
      onDidReceiveNotificationResponse: onSelectNotification,
    );
  }

  final NotificationAppLaunchDetails? notificationAppLaunchDetails =
      await flutterLocalNotificationsPlugin.getNotificationAppLaunchDetails();
  NotificationResponse? payload =
      notificationAppLaunchDetails?.notificationResponse;
  return payload == null ? null : payloadWithAction(payload);
}

onSelectNotification(NotificationResponse notificationResponse) async {
  notificationPayload = payloadWithAction(notificationResponse);
  runNotificationPayLoadsNoContext();
}

runNotificationPayLoadsNoContext() {
  if (navigatorKey.currentContext == null) return;
  // If the upcoming transaction notification tapped when app opened, auto pay overdue transaction
  if (notificationPayload == "upcomingTransaction") {
    Future.delayed(Duration.zero, () async {
      await markSubscriptionsAsPaid(navigatorKey.currentContext!);
      await markUpcomingAsPaid();
      await setUpcomingNotifications(navigatorKey.currentContext);
    });
  }
  runNotificationPayLoads(navigatorKey.currentContext);
}

Future<bool> runNotificationPayLoads(context) async {
  print("Notification payload: " + notificationPayload.toString());
  if (kIsWeb) return false;
  if (notificationPayload == null) return false;
  if (notificationPayload == "addTransaction") {
    // Add a delay so the keyboard can focus
    await Future.delayed(Duration(milliseconds: 50), () async {
      pushRoute(
        context,
        AddTransactionPage(
          routesToPopAfterDelete: RoutesToPopAfterDelete.None,
        ),
      );
    });
    return true;
  } else if (notificationPayload == "upcomingTransaction") {
    // When the notification comes in, the transaction is past due!
    pushRoute(
      context,
      UpcomingOverdueTransactions(overdueTransactions: null),
    );
    return true;
  } else if (notificationPayload == balanceReminderPayload) {
    notificationPayload = "";
    pushRoute(context, const BalanceChecksPage());
    return true;
  } else if (await runExternalNotificationPayload(
    notificationPayload!,
    openAdd: (pk) => openAddFromExternal(context, pk),
    openSettled: (pk, settled) => openSettledRow(context, pk, settled),
    show: (message) => openSnackbar(SnackbarMessage(title: message)),
  )) {
    notificationPayload = "";
    return true;
  } else if (notificationPayload?.split("?")[0] == ebReminderPayload) {
    String? sourcePk = Uri.parse(notificationPayload!).queryParameters["pk"];
    if (sourcePk == null) return false;
    pushRoute(context, BankSourcePage(externalSourcePk: sourcePk));
    return true;
  } else if (notificationPayload?.split("?")[0] == "openTransaction") {
    Uri notificationPayloadUri = Uri.parse(notificationPayload ?? "");
    if (notificationPayloadUri.queryParameters["transactionPk"] == null)
      return false;
    String transactionPk =
        notificationPayloadUri.queryParameters["transactionPk"] ?? "";
    Transaction? transaction =
        await database.getTransactionFromPk(transactionPk);
    openStoredTransaction(context, transaction);
    return true;
  }
  notificationPayload = "";
  return false;
}

Future<void> setDailyNotifications(context) async {
  if (kIsWeb) return;
  bool notificationsEnabled = appStateSettings["notifications"] == true;

  if (notificationsEnabled) {
    try {
      TimeOfDay timeOfDay = TimeOfDay(
          hour: appStateSettings["notificationHour"],
          minute: appStateSettings["notificationMinute"]);
      if (ReminderNotificationType
              .values[appStateSettings["notificationsReminderType"]] ==
          ReminderNotificationType.DayFromOpen) {
        timeOfDay = TimeOfDay(
            hour: appStateSettings["appOpenedHour"],
            minute: appStateSettings["appOpenedMinute"]);
      }
      await scheduleDailyNotification(context, timeOfDay);
    } catch (e) {
      print(e.toString() +
          " Error setting up notifications for upcoming transactions");
    }
  }
}

bool get _upcomingNotificationsEnabled =>
    !kIsWeb && appStateSettings["notificationsUpcomingTransactions"] == true;

Future<void>? _upcomingNotificationsRun;
bool _upcomingNotificationsOutdated = false;
bool _checkUpcomingNotifications = false;

/// Schedules the notifications of upcoming transactions. Two runs never overlap: a call during a run
/// makes that run start over when it is done, and completes with it. With [afterChange], see
/// [scheduleUpcomingTransactionsNotification].
Future<void> setUpcomingNotifications(context, {bool afterChange = false}) {
  if (!_upcomingNotificationsEnabled) return Future.value();
  _upcomingNotificationsOutdated = true;
  if (!afterChange) _checkUpcomingNotifications = true;
  return _upcomingNotificationsRun ??= _runUpcomingNotifications(context);
}

Future<void> _runUpcomingNotifications(context) async {
  while (_upcomingNotificationsOutdated) {
    bool afterChange = !_checkUpcomingNotifications;
    _upcomingNotificationsOutdated = false;
    _checkUpcomingNotifications = false;
    try {
      await scheduleUpcomingTransactionsNotification(context,
          afterChange: afterChange);
    } catch (e) {
      print(e.toString() +
          " Error setting up notifications for upcoming transactions");
    }
  }
  _upcomingNotificationsRun = null;
}

StreamSubscription<Object?>? _upcomingNotificationsWatch;
final Debouncer _upcomingNotificationsDebounce = Debouncer(milliseconds: 500);

/// Brings the notifications of upcoming transactions up to date after every change to the transactions,
/// such as a payment, a deletion or a sync. No code that writes a transaction has to think of them.
///
/// Runs half a second after the last change. The platform calls run on Android's main thread, so they
/// wait until the popup has closed and the list shows the change.
void watchUpcomingNotifications(FinanceDatabase db) {
  if (kIsWeb) return;
  _upcomingNotificationsWatch?.cancel();
  _upcomingNotificationsWatch = db
      .tableUpdates(TableUpdateQuery.onAllTables([
        db.transactions,
        // The name of an itemized transaction, and of one without a name.
        db.compositeTransactions,
        db.categories,
      ]))
      .listen((_) {
    if (!_upcomingNotificationsEnabled) return;
    _upcomingNotificationsDebounce.run(() {
      BuildContext? context = navigatorKey.currentContext;
      if (context != null && !appDataClosed)
        setUpcomingNotifications(context, afterChange: true);
    });
  });
}

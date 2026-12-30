import 'dart:async';
import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/balanceDue.dart';
import 'package:budget/struct/external/notificationRuntime.dart' show loadTranslationsInBackground;
import 'package:budget/struct/notificationPlans.dart';
import 'package:budget/struct/notificationsGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/util/debouncer.dart';
import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

// The notifications about balances that are due to be checked (docs/features/balance-checks.md, BC-10). One covers all the
// checks that become due on a day, and each check is told of once. They share the plugin and the plan records with the
// reminders of notificationPlans.dart.

// SharedPreferences key of the notifications about balance checks on this device.
const String balanceRemindersPlanKey = "balanceRemindersPlan";

// SharedPreferences key of the checks that a notification of this device tells of, by account: the day that the check is due
// and the time of the notification, as text.
const String balanceRemindersToldKey = "balanceRemindersTold";

// What a tap on one hands to the app. It opens the Balance Checks page.
const String balanceReminderPayload = "balanceChecks";

// The id of the first one. The upcoming transactions count up from 101, and the bank access reminders start far above.
const int balanceReminderIdStart = 0x20000000;

// A check that a notification tells of: the day that it is due and the time of the notification.
typedef ToldCheck = ({DateTime due, DateTime at});

// Returns when each check is told of, by account. A check is told of at `hour`:`minute` on the day that it is due. One that
// was due before a notification could come is told of at the next such time, also after the update that brought the checks.
Map<String, ToldCheck> tellBalanceChecks(
  List<BalanceDue> dues,
  Map<String, ToldCheck> told, {
  required DateTime now,
  required int hour,
  required int minute,
}) {
  DateTime alertOn(DateTime day) => DateTime(day.year, day.month, day.day, hour, minute);
  DateTime next = alertOn(now);
  if (!next.isAfter(now)) next = alertOn(DateTime(now.year, now.month, now.day + 1));
  return {
    for (BalanceDue due in dues)
      if (due.due case DateTime day)
        due.accountPk: (
          due: day,
          at: switch (told[due.accountPk]) {
            ToldCheck before when before.due == day && !before.at.isAfter(now) => before.at,
            _ => alertOn(day).isAfter(now) ? alertOn(day) : next,
          },
        ),
  };
}

// Returns the notifications for the checks in `told`: one for each time, with the names of its accounts. One that came
// already stays as `scheduled` has it while one of its accounts is still due.
List<PlannedNotification> balanceReminderPlan(
  List<BalanceDue> dues,
  Map<String, ToldCheck> told,
  List<PlannedNotification> scheduled, {
  required DateTime now,
}) {
  Map<DateTime, List<String>> names = {};
  for (BalanceDue due in inDueOrder(dues, (due) => due.due)) {
    if (told[due.accountPk] case ToldCheck check) (names[check.at] ??= []).add(due.account.name);
  }
  return [
    for (MapEntry<DateTime, List<String>> entry in names.entries)
      if (entry.key.isAfter(now))
        PlannedNotification(
          id: balanceReminderIdStart,
          time: entry.key,
          title: entry.value.length == 1
              ? "balance-checks-reminder-one".tr()
              : "balance-checks-reminder".tr(args: [entry.value.length.toString()]),
          body: entry.value.join(", "),
        )
      else
        ...scheduled.where((n) => n.time == entry.key),
  ];
}

Map<String, ToldCheck> _readTold() {
  try {
    Map<String, dynamic> stored = jsonDecode(sharedPreferences.getString(balanceRemindersToldKey) ?? "{}");
    return {
      for (MapEntry<String, dynamic> entry in stored.entries)
        entry.key: (due: DateTime.parse(entry.value[0]), at: DateTime.parse(entry.value[1])),
    };
  } catch (e) {
    print("Error reading the balance checks that were told of: " + e.toString());
    return {};
  }
}

Future<void> _writeTold(Map<String, ToldCheck> told) => sharedPreferences.setString(
      balanceRemindersToldKey,
      jsonEncode({
        for (MapEntry<String, ToldCheck> entry in told.entries)
          entry.key: [entry.value.due.toIso8601String(), entry.value.at.toIso8601String()],
      }),
    );

bool get _enabled => !kIsWeb && appStateSettings["notificationsBalanceChecks"] == true;

Future<void>? _run;
bool _outdated = false;
bool _checkAlarms = false;

// Brings the notifications up to date. Two runs never overlap: a call during a run makes that run start over when it is
// done, and completes with it. With `afterChange`, only the data has changed since the app last scheduled them, and Android
// can't have lost an alarm.
Future<void> setBalanceReminders(BuildContext context, {bool afterChange = false}) {
  if (!_enabled) return Future.value();
  _outdated = true;
  if (!afterChange) _checkAlarms = true;
  int color = Theme.of(context).colorScheme.primary.toARGB32();
  return _run ??= _runReminders(color);
}

Future<void> _runReminders(int color) async {
  while (_outdated) {
    bool afterChange = !_checkAlarms;
    _outdated = false;
    _checkAlarms = false;
    try {
      await scheduleBalanceReminders(color: color, afterChange: afterChange);
    } catch (e) {
      print("Error setting up the notifications about balance checks: " + e.toString());
    }
  }
  _run = null;
}

StreamSubscription<Object?>? _watch;
final Debouncer _debounce = Debouncer(milliseconds: 500);

// Brings the notifications up to date after every change that can move a due day, such as a new balance, another choice of
// the user's or a sync. `context` returns the app's context, or null while there is none.
void watchBalanceReminders(FinanceDatabase db, BuildContext? Function() context) {
  if (kIsWeb) return;
  _watch?.cancel();
  _watch = db
      .tableUpdates(TableUpdateQuery.onAllTables([
        db.externalAccounts,
        db.externalBalances,
        db.externalImports,
        db.externalSources,
        // An archived account has no checks.
        db.wallets,
      ]))
      .listen((_) {
    if (!_enabled) return;
    _debounce.run(() {
      if (context() case BuildContext current when !appDataClosed) setBalanceReminders(current, afterChange: true);
    });
  });
}

// Brings the notifications up to date after a job in the background, with the colour and the time zone that the app last
// scheduled them with. Without a record, the next start schedules them.
Future<void> updateBalanceRemindersInBackground() async {
  if (!_enabled) return;
  if (scheduledSharedValues(balanceRemindersPlanKey) case [_, _, String timeZone, int color]) {
    tz.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation(timeZone));
    await loadTranslationsInBackground();
    await scheduleBalanceReminders(color: color, afterChange: true);
  }
}

// Schedules the notifications, and makes platform calls only for those that differ from the scheduled ones.
Future<void> scheduleBalanceReminders({
  required int color,
  required bool afterChange,
  DateTime? at,
}) async {
  DateTime now = at ?? DateTime.now();
  // The number is the plan's version.
  List<Object?> shared = ["balanceChecks", 1, tz.local.name, color];
  List<PlannedNotification>? scheduled = scheduledNotifications(balanceRemindersPlanKey, shared);
  List<BalanceDue> dues = await loadBalanceDues(database);
  Map<String, ToldCheck> told = tellBalanceChecks(
    dues,
    _readTold(),
    now: now,
    hour: appStateSettings["balanceChecksNotificationHour"],
    minute: appStateSettings["balanceChecksNotificationMinute"],
  );
  List<PlannedNotification> wanted = balanceReminderPlan(dues, told, scheduled ?? [], now: now);
  NotificationPlanChange change =
      changeNotificationPlan(scheduled ?? [], wanted, firstId: balanceReminderIdStart);
  Set<int> added = {for (PlannedNotification n in change.added) n.id};
  bool keepsScheduled = scheduled != null &&
      (afterChange ||
          await scheduledNotificationsIntact(balanceRemindersPlanKey, [
            for (PlannedNotification n in change.plan)
              if (!added.contains(n.id) && n.time.isAfter(now)) n.id,
          ]));
  if (keepsScheduled && change.isEmpty) {
    await _writeTold(told);
    return;
  }
  if (keepsScheduled) {
    // Without a record, a run that is cut off makes the next one schedule everything.
    await forgetNotificationPlan(balanceRemindersPlanKey);
    for (int id in change.removedIds) {
      await flutterLocalNotificationsPlugin.cancel(id: id);
    }
  } else {
    await _cancelScheduled();
    List<PlannedNotification> ahead = [
      for (var (int i, PlannedNotification n) in wanted.where((n) => n.time.isAfter(now)).indexed)
        n.withId(balanceReminderIdStart + i),
    ];
    change = NotificationPlanChange(plan: ahead, added: ahead, removedIds: []);
  }
  for (PlannedNotification notification in change.added) {
    DateTime time = notification.time;
    await flutterLocalNotificationsPlugin.zonedSchedule(
      id: notification.id,
      title: notification.title,
      body: notification.body,
      scheduledDate: tz.TZDateTime(tz.local, time.year, time.month, time.day, time.hour, time.minute),
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          "balanceChecks",
          "balance-checks".tr(),
          color: Color(color),
          styleInformation: BigTextStyleInformation(notification.body),
        ),
        iOS: const DarwinNotificationDetails(threadIdentifier: "balanceChecks"),
      ),
      payload: balanceReminderPayload,
      // An exact time needs permissions that are meant for calendar and reminder apps.
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
    );
    print("Balance check notification scheduled for " + time.toString() + " with id " + notification.id.toString());
  }
  await _writeTold(told);
  await rememberNotificationPlan(balanceRemindersPlanKey, describeNotificationPlan(shared, change.plan));
}

// Cancels every notification about balance checks, and clears one that is showing.
Future<void> cancelBalanceReminders() async {
  await _cancelScheduled();
  // Checks that nothing told of yet are told of when the user turns the notifications on again.
  DateTime now = DateTime.now();
  await _writeTold({
    for (MapEntry<String, ToldCheck> entry in _readTold().entries)
      if (!entry.value.at.isAfter(now)) entry.key: entry.value,
  });
}

Future<void> _cancelScheduled() async {
  Set<int> ids = {
    ...scheduledNotificationIds(balanceRemindersPlanKey),
    for (PendingNotificationRequest pending
        in await flutterLocalNotificationsPlugin.pendingNotificationRequests())
      if (pending.payload == balanceReminderPayload) pending.id,
  };
  await forgetNotificationPlan(balanceRemindersPlanKey);
  for (int id in ids) {
    await flutterLocalNotificationsPlugin.cancel(id: id);
  }
}

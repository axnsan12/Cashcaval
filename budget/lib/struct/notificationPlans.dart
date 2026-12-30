import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

// Cashcaval remembers each set of scheduled notifications it hands to flutter_local_notifications. On
// Android, every schedule and cancel call runs on the main thread and rewrites the plugin's whole
// saved list. A launch skips the calls when the set it would schedule is the one already scheduled,
// and a change to the upcoming transactions makes calls only for the notifications that differ.

// SharedPreferences key of the upcoming transaction notifications on this device.
const String upcomingNotificationsPlanKey = "upcomingNotificationsPlan";

// SharedPreferences key of the daily reminder notifications on this device.
const String dailyNotificationsPlanKey = "dailyNotificationsPlan";

// The id of the first upcoming transaction notification is one more than this.
const int upcomingNotificationIdStart = 100;

// One notification to schedule, with the values Cashcaval passes to the plugin for it.
class PlannedNotification {
  const PlannedNotification({
    required this.id,
    required this.time,
    required this.title,
    required this.body,
  });

  final int id;

  // The local date and time, to the minute.
  final DateTime time;
  final String title;
  final String body;

  PlannedNotification withId(int id) =>
      PlannedNotification(id: id, time: time, title: title, body: body);
}

// The calls that turn the scheduled notifications into the wanted ones.
class NotificationPlanChange {
  const NotificationPlanChange({
    required this.plan,
    required this.added,
    required this.removedIds,
  });

  // Every wanted notification, with the id it has after the change.
  final List<PlannedNotification> plan;

  // The part of [plan] that is not scheduled yet.
  final List<PlannedNotification> added;

  // The ids to cancel, before [added] is scheduled: an added notification may take over one of them.
  final List<int> removedIds;

  bool get isEmpty => added.isEmpty && removedIds.isEmpty;
}

// Compares the [wanted] notifications with the [scheduled] ones. A notification with the same time,
// title and body keeps the id it is scheduled under. The others get the lowest free ids from
// [firstId] up, whatever ids they come with.
NotificationPlanChange changeNotificationPlan(
  List<PlannedNotification> scheduled,
  List<PlannedNotification> wanted, {
  required int firstId,
}) {
  Map<(DateTime, String, String), List<int>> scheduledIds = {};
  for (PlannedNotification n in scheduled) {
    (scheduledIds[(n.time, n.title, n.body)] ??= []).add(n.id);
  }
  List<int?> keptIds = [
    for (PlannedNotification n in wanted)
      if (scheduledIds[(n.time, n.title, n.body)] case List<int> ids
          when ids.isNotEmpty)
        ids.removeAt(0)
      else
        null,
  ];
  Set<int> taken = {...keptIds.nonNulls};
  List<int> removedIds = [
    for (PlannedNotification n in scheduled)
      if (!taken.contains(n.id)) n.id,
  ];
  List<PlannedNotification> plan = [];
  List<PlannedNotification> added = [];
  int freeId = firstId;
  for (int i = 0; i < wanted.length; i++) {
    int? kept = keptIds[i];
    if (kept != null) {
      plan.add(wanted[i].withId(kept));
      continue;
    }
    while (taken.contains(freeId)) {
      freeId++;
    }
    taken.add(freeId);
    PlannedNotification notification = wanted[i].withId(freeId);
    plan.add(notification);
    added.add(notification);
  }
  return NotificationPlanChange(
    plan: plan,
    added: added,
    removedIds: removedIds,
  );
}

// Returns the upcoming transactions that get a notification at [now], paired with their ids. Ids
// follow the order of [upcomingTransactions] and count the transactions that get no notification
// too, so a transaction keeps its id when another one's notification is turned off.
List<(int, Transaction)> upcomingTransactionsToNotify(
  List<Transaction> upcomingTransactions,
  DateTime now,
) {
  List<(int, Transaction)> result = [];
  int id = upcomingNotificationIdStart;
  for (Transaction transaction in upcomingTransactions) {
    id++;
    // A null upcomingTransactionNotification means the notification is on.
    if (transaction.upcomingTransactionNotification == false) continue;
    DateTime date = transaction.dateCreated;
    bool sameDay =
        date.year == now.year && date.month == now.month && date.day == now.day;
    if (sameDay &&
        (date.hour < now.hour ||
            (date.hour == now.hour && date.minute <= now.minute))) {
      continue;
    }
    if (!date.isAfter(now)) continue;
    result.add((id, transaction));
  }
  return result;
}

// Returns the minute a notification for [date] fires at.
DateTime notificationMinute(DateTime date) =>
    DateTime(date.year, date.month, date.day, date.hour, date.minute);

// Describes the notifications [plan] schedules: [shared] holds the values they have in common, such
// as the time zone, colour and language. Equal descriptions schedule equal notifications.
String describeNotificationPlan(
  List<Object?> shared,
  Iterable<PlannedNotification> plan, {
  bool includeBodies = true,
}) {
  return jsonEncode([
    shared,
    for (PlannedNotification notification in plan)
      [
        notification.id,
        notification.time.toIso8601String(),
        notification.title,
        if (includeBodies) notification.body,
      ],
  ]);
}

// Reads the notifications last scheduled under [key] with the values in [shared]. Returns null without
// a record, and when the record holds other shared values: then everything has to be scheduled again.
List<PlannedNotification>? scheduledNotifications(
  String key,
  List<Object?> shared,
) {
  try {
    String? stored = sharedPreferences.getString(key);
    if (stored == null) return null;
    List<dynamic> plan = jsonDecode(jsonDecode(stored)["description"]);
    if (jsonEncode(plan.first) != jsonEncode(shared)) return null;
    return [
      for (List<dynamic> entry in plan.skip(1).cast<List<dynamic>>())
        PlannedNotification(
          id: entry[0],
          time: DateTime.parse(entry[1]),
          title: entry[2],
          body: entry[3],
        ),
    ];
  } catch (e) {
    print("Error reading the scheduled notifications: " + e.toString());
    return null;
  }
}

// Returns the shared values of the notifications last scheduled under [key], or null without a record.
List<Object?>? scheduledSharedValues(String key) {
  try {
    String? stored = sharedPreferences.getString(key);
    if (stored == null) return null;
    return (jsonDecode(jsonDecode(stored)["description"]) as List).first;
  } catch (e) {
    print("Error reading the scheduled notifications: " + e.toString());
    return null;
  }
}

// Returns the ids of the notifications last scheduled under [key], whatever their shared values.
List<int> scheduledNotificationIds(String key) {
  try {
    String? stored = sharedPreferences.getString(key);
    if (stored == null) return [];
    List<dynamic> plan = jsonDecode(jsonDecode(stored)["description"]);
    return [for (dynamic entry in plan.skip(1)) entry[0] as int];
  } catch (e) {
    print("Error reading the scheduled notifications: " + e.toString());
    return [];
  }
}

// Returns whether Android still holds the alarms of [ids] since the notifications under [key] were
// scheduled.
Future<bool> scheduledNotificationsIntact(String key, List<int> ids) async {
  try {
    Map<String, dynamic> record = jsonDecode(sharedPreferences.getString(key)!);
    return await notificationAlarmsIntact(
      ids,
      DateTime.fromMillisecondsSinceEpoch(record["scheduledAt"]),
    );
  } catch (e) {
    print("Error reading the scheduled notifications: " + e.toString());
    return false;
  }
}

// Returns whether the notifications under [key] were scheduled from [description], and Android
// still holds an alarm for each of [ids].
Future<bool> notificationPlanIsScheduled(
  String key,
  String description,
  List<int> ids,
) async {
  String? stored = sharedPreferences.getString(key);
  if (stored == null) return false;
  try {
    Map<String, dynamic> record = jsonDecode(stored);
    if (record["description"] != description) return false;
    return await scheduledNotificationsIntact(key, ids);
  } catch (e) {
    print("Error reading the scheduled notifications: " + e.toString());
    return false;
  }
}

// Records that the notifications under [key] are now scheduled from [description].
Future<void> rememberNotificationPlan(String key, String description) async {
  await sharedPreferences.setString(
    key,
    jsonEncode({
      "description": description,
      "scheduledAt": DateTime.now().millisecondsSinceEpoch,
    }),
  );
}

// Forgets the notifications under [key], so the next schedule call schedules them again.
Future<void> forgetNotificationPlan(String key) async {
  await sharedPreferences.remove(key);
}

const MethodChannel _alarmsChannel = MethodChannel("me.cvjd.cashcaval/alarms");

// Returns whether Android still holds the alarm of each scheduled notification in [ids], scheduled at
// [scheduledAt]. Returns false on other platforms, and when the check fails.
Future<bool> notificationAlarmsIntact(
  List<int> ids,
  DateTime scheduledAt,
) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
  try {
    return await _alarmsChannel.invokeMethod<bool>("intact", {
          "ids": ids,
          "since": scheduledAt.millisecondsSinceEpoch,
        }) ==
        true;
  } catch (e) {
    print("Error checking the notification alarms: " + e.toString());
    return false;
  }
}

import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

// Cashcaval remembers each set of scheduled notifications it hands to flutter_local_notifications. On
// Android, every schedule and cancel call runs on the main thread and rewrites the plugin's whole
// saved list, so a launch skips the calls when the set it would schedule is the one already
// scheduled.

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
    return await notificationAlarmsIntact(
      ids,
      DateTime.fromMillisecondsSinceEpoch(record["scheduledAt"]),
    );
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

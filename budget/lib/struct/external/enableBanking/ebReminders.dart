import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/external/enableBanking/ebSources.dart';
import 'package:budget/struct/notificationsGlobal.dart';
import 'package:drift/drift.dart' show TableUpdateQuery, UpdateKind;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;

// Renewal reminders of the bank sources (EA-33, docs/features/external-accounts.md §5.4, §8.1):
// local notifications at 10:00, 14, 7 and 1 days before a source's access ends, on the device that
// fetches it. A tap opens the source's page through the payload `bankSource?pk=<sourcePk>`.

const List<int> ebReminderDays = [14, 7, 1];
const String ebReminderPayload = "bankSource";
const String _channelId = "bankAccess";

int ebReminderId(String sourcePk, int days) =>
    0x40000000 | ("eb-renew|$sourcePk|$days".hashCode & 0x3fffffff);

// Returns the reminder times before `validUntil` that are still ahead of `now`, by days before.
Map<int, DateTime> ebReminderTimes(DateTime validUntil, DateTime now) => {
      for (int days in ebReminderDays)
        if (DateTime(validUntil.year, validUntil.month, validUntil.day - days, 10).isAfter(now))
          days: DateTime(validUntil.year, validUntil.month, validUntil.day - days, 10),
    };

// Schedules the reminders of this device's bank sources, and again each time a source goes: on its own page, with its
// account, or by a sync.
Future<StreamSubscription<Object?>> keepBankRenewalReminders(
  FinanceDatabase db, {
  required String deviceId,
}) async {
  StreamSubscription<Object?> removals = db
      .tableUpdates(TableUpdateQuery.onTable(db.externalSources, limitUpdateKind: UpdateKind.delete))
      .listen((_) => scheduleBankRenewalReminders(db, deviceId: deviceId));
  await scheduleBankRenewalReminders(db, deviceId: deviceId);
  return removals;
}

// Schedules the reminders of this device's bank sources again, from their access end dates. Those of a source that is
// gone end.
Future<void> scheduleBankRenewalReminders(
  FinanceDatabase db, {
  required String deviceId,
  DateTime? now,
}) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  DateTime at = now ?? DateTime.now();
  for (PendingNotificationRequest pending in await flutterLocalNotificationsPlugin.pendingNotificationRequests()) {
    if (pending.payload?.startsWith("$ebReminderPayload?") == true) {
      await flutterLocalNotificationsPlugin.cancel(id: pending.id);
    }
  }
  for (ExternalSource s in await db.externalAccountsDao.sourcesOfKind(ExternalSourceKind.psd2)) {
    for (int days in ebReminderDays) {
      await flutterLocalNotificationsPlugin.cancel(id: ebReminderId(s.externalSourcePk, days));
    }
    if (s.paused || s.deviceId != deviceId) continue;
    DateTime? until = (await db.externalAccountsDao.getSourceState(s.externalSourcePk))
        ?.consentValidUntil;
    if (until == null) continue;
    String bank =
        EbSourceConfig.of(db.externalAccountsDao.configOf(s))?.aspspName ?? s.label;
    for (MapEntry<int, DateTime> reminder in ebReminderTimes(until, at).entries) {
      try {
        await flutterLocalNotificationsPlugin.zonedSchedule(
          id: ebReminderId(s.externalSourcePk, reminder.key),
          title: "eb-reminder-title".tr(args: [bank]),
          body: "eb-reminder-body".tr(args: [
            getWordedDateShort(until, includeYear: false),
            reminder.key.toString(),
          ]),
          scheduledDate: tz.TZDateTime.from(reminder.value, tz.local),
          notificationDetails: NotificationDetails(
            android: AndroidNotificationDetails(
              _channelId,
              "eb-reminder-channel".tr(),
              channelDescription: "eb-reminder-channel-description".tr(),
            ),
          ),
          payload: "$ebReminderPayload?pk=${Uri.encodeQueryComponent(s.externalSourcePk)}",
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        );
      } catch (e) {
        debugPrint("Bank renewal reminder: $e");
      }
    }
  }
}

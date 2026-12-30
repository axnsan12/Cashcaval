import 'dart:io';
import 'dart:math';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/openTransaction.dart' show openStoredTransaction;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/notificationRuntime.dart' show loadTranslationsInBackground;
import 'package:budget/struct/initializeNotifications.dart';
import 'package:budget/struct/notificationPlans.dart';
import 'package:budget/struct/notificationsGlobal.dart';
import 'package:budget/struct/scheduledEntries.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/transactionEntry/transactionLabel.dart';
import 'package:budget/widgets/util/showTimePicker.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:budget/widgets/timeDigits.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

bool notificationsGlobalEnabled = kIsWeb == false;

enum ReminderNotificationType {
  IfAppNotOpened,
  DayFromOpen,
  Everyday,
}

class DailyNotificationsSettings extends StatefulWidget {
  const DailyNotificationsSettings({super.key});

  @override
  State<DailyNotificationsSettings> createState() =>
      _DailyNotificationsSettingsState();
}

class _DailyNotificationsSettingsState
    extends State<DailyNotificationsSettings> {
  bool notificationsEnabled = appStateSettings["notifications"];
  ReminderNotificationType selectedReminderType = ReminderNotificationType
      .values[appStateSettings["notificationsReminderType"]];
  TimeOfDay timeOfDay = TimeOfDay(
      hour: appStateSettings["notificationHour"],
      minute: appStateSettings["notificationMinute"]);

  @override
  Widget build(BuildContext context) {
    Map<ReminderNotificationType, String> reminderNotificationTypeTranslations =
        {
      ReminderNotificationType.IfAppNotOpened:
          "daily-notification-type-if-not-opened".tr().capitalizeFirst,
      ReminderNotificationType.DayFromOpen:
          "daily-notification-type-one-day-from-open".tr().capitalizeFirst,
      ReminderNotificationType.Everyday:
          "daily-notification-type-everyday".tr().toLowerCase().capitalizeFirst,
    };

    return Column(
      children: [
        SettingsContainerSwitch(
          title: "notifications-reminder".tr(),
          onSwitched: (value) async {
            await updateSettings("notifications", value,
                updateGlobalState: false);
            if (value == true) {
              await initializeNotificationsPlatform();
              await setDailyNotifications(context);
            } else {
              await cancelDailyNotification();
            }
            setState(() {
              notificationsEnabled = !notificationsEnabled;
            });
            return true;
          },
          initialValue: appStateSettings["notifications"],
          icon: notificationsEnabled
              ? appStateSettings["outlinedIcons"]
                  ? Icons.notifications_outlined
                  : Icons.notifications_rounded
              : appStateSettings["outlinedIcons"]
                  ? Icons.notifications_off_outlined
                  : Icons.notifications_off_rounded,
        ),
        AnimatedExpanded(
            expand: notificationsEnabled,
            child: Column(
              children: [
                SettingsContainer(
                  title: "notifications-reminder-type".tr(),
                  description: reminderNotificationTypeTranslations[
                      ReminderNotificationType.values[
                          appStateSettings["notificationsReminderType"]]],
                  onTap: () {
                    openBottomSheet(
                      context,
                      PopupFramework(
                        title: "notifications-reminder-type".tr(),
                        child: RadioItems(
                          items: ReminderNotificationType.values,
                          initial: ReminderNotificationType.values[
                              appStateSettings["notificationsReminderType"]],
                          displayFilter: (ReminderNotificationType value) {
                            return reminderNotificationTypeTranslations[
                                    value] ??
                                "";
                          },
                          onChanged: (ReminderNotificationType option) async {
                            await updateSettings(
                                "notificationsReminderType", option.index,
                                updateGlobalState: false);
                            setState(() {
                              selectedReminderType = option;
                            });
                            popRoute(context);
                          },
                        ),
                      ),
                    );
                  },
                  icon: appStateSettings["outlinedIcons"]
                      ? Icons.notification_important_outlined
                      : Icons.notification_important_rounded,
                ),
                AnimatedExpanded(
                  expand: selectedReminderType !=
                      ReminderNotificationType.DayFromOpen,
                  child: SettingsContainer(
                    key: ValueKey(1),
                    title: "alert-time".tr(),
                    icon: Icons.timer,
                    onTap: () async {
                      TimeOfDay? newTime =
                          await showCustomTimePicker(context, timeOfDay);
                      if (newTime != null) {
                        setState(() {
                          timeOfDay = newTime;
                        });
                        await updateSettings(
                          "notificationHour",
                          timeOfDay.hour,
                          pagesNeedingRefresh: [],
                          updateGlobalState: false,
                        );
                        await updateSettings(
                          "notificationMinute",
                          timeOfDay.minute,
                          pagesNeedingRefresh: [],
                          updateGlobalState: false,
                        );
                        await initializeNotificationsPlatform();
                        await setDailyNotifications(context);
                      }
                    },
                    afterWidget: TimeDigits(timeOfDay: timeOfDay),
                  ),
                ),
              ],
            )),
        Divider(
          indent: 20,
          endIndent: 20,
          thickness: 2,
          color: getColor(context, "dividerColor"),
        ),
      ],
    );
  }
}

class UpcomingTransactionsNotificationsSettings extends StatefulWidget {
  const UpcomingTransactionsNotificationsSettings({super.key});

  @override
  State<UpcomingTransactionsNotificationsSettings> createState() =>
      _UpcomingTransactionsNotificationsSettingsState();
}

class _UpcomingTransactionsNotificationsSettingsState
    extends State<UpcomingTransactionsNotificationsSettings> {
  bool notificationsEnabled =
      appStateSettings["notificationsUpcomingTransactions"];

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SettingsContainerSwitch(
          title: "upcoming-transactions".tr(),
          onSwitched: (value) async {
            updateSettings("notificationsUpcomingTransactions", value,
                updateGlobalState: false);
            if (value == true) {
              await initializeNotificationsPlatform();
              await setUpcomingNotifications(context);
            } else {
              await cancelUpcomingTransactionsNotification();
            }
            setState(() {
              notificationsEnabled = !notificationsEnabled;
            });
            return true;
          },
          initialValue: appStateSettings["notificationsUpcomingTransactions"],
          icon: appStateSettings["outlinedIcons"]
              ? Icons.calendar_month_outlined
              : Icons.calendar_month_rounded,
        ),
        IgnorePointer(
          ignoring: !notificationsEnabled,
          child: AnimatedOpacity(
            opacity: notificationsEnabled ? 1 : 0,
            duration: Duration(milliseconds: 300),
            child: Container(
              padding:
                  EdgeInsetsDirectional.symmetric(horizontal: 0, vertical: 0),
              margin:
                  EdgeInsetsDirectional.symmetric(horizontal: 20, vertical: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadiusDirectional.circular(
                    getPlatform() == PlatformOS.isIOS ? 10 : 15),
                color: appStateSettings["materialYou"]
                    ? dynamicPastel(context,
                        Theme.of(context).colorScheme.secondaryContainer,
                        amountLight: 0, amountDark: 0.6)
                    : getColor(context, "lightDarkAccent"),
              ),
              child: ClipRRect(
                borderRadius: BorderRadiusDirectional.circular(
                    getPlatform() == PlatformOS.isIOS ? 10 : 15),
                child: StreamBuilder<List<Transaction>>(
                  stream: database
                      .watchAllOverdueUpcomingTransactions(false)
                      .asyncMap((rows) => transactionsToRemind(database, rows)),
                  builder: (context, snapshot) {
                    if (snapshot.hasData) {
                      return Column(
                        children: [
                          for (Transaction transaction in snapshot.data!)
                            StreamBuilder<TransactionCategory>(
                              stream: database
                                  .getCategory(transaction.categoryFk)
                                  .$1,
                              builder: (context, snapshot) {
                                if (snapshot.hasData) {
                                  return SettingsContainerSwitch(
                                    onLongPress: () => openStoredTransaction(
                                        context, transaction),
                                    onTap: () => openStoredTransaction(
                                        context, transaction),
                                    icon: getTransactionTypeIcon(
                                        transaction.type),
                                    title: getTransactionLabelSync(
                                        transaction, snapshot.data!),
                                    description: getWordedDateShortMore(
                                            transaction.dateCreated) +
                                        ", " +
                                        getWordedTime(
                                            null, transaction.dateCreated),
                                    onSwitched: (value) async {
                                      await setReminder(
                                          database, transaction, value);
                                      await initializeNotificationsPlatform();
                                      await setUpcomingNotifications(context);
                                      return;
                                    },
                                    syncWithInitialValue: false,
                                    initialValue: transaction
                                            .upcomingTransactionNotification ??
                                        true,
                                  );
                                }
                                return Container();
                              },
                            )
                        ],
                      );
                    }
                    return SizedBox.shrink();
                  },
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

List<String> _reminderStrings = [
  for (int i = 1; i <= 26; i++) "notification-reminder-" + i.toString()
];

// Schedules two weeks of daily reminders, each with a message picked at random. Skips the platform
// calls when reminders for the same days and time are already scheduled: they keep their messages.
Future<bool> scheduleDailyNotification(
    BuildContext context, TimeOfDay timeOfDay,
    {bool scheduleNowDebug = false}) async {
  int firstDay = ReminderNotificationType
              .values[appStateSettings["notificationsReminderType"]] ==
          ReminderNotificationType.Everyday
      ? 0
      : 1;
  String title = 'notification-reminder-title'.tr();
  Color color = Theme.of(context).colorScheme.primary;
  tz.TZDateTime now = tz.TZDateTime.now(tz.local);
  List<PlannedNotification> plan = [
    for (int i = firstDay; i <= 14; i++)
      PlannedNotification(
        id: i,
        time: _nextInstanceOfSetTime(timeOfDay, dayOffset: i),
        title: title,
        body: "",
      ),
  ];
  // Which reminders have passed is part of the plan, so opening Cashcaval after one fires schedules
  // again, and the cancel calls clear it, as on the first opening of a day.
  String description = describeNotificationPlan([
    "dailyReminders",
    tz.local.name,
    color.toARGB32(),
    _reminderStrings.first.tr(),
    for (PlannedNotification notification in plan)
      notification.time.isAfter(now),
  ], plan, includeBodies: false);
  if (!scheduleNowDebug &&
      await notificationPlanIsScheduled(dailyNotificationsPlanKey,
          description, [for (PlannedNotification p in plan) p.id])) {
    print("Daily reminders unchanged");
    return true;
  }

  // If the app was opened on the day the notification was scheduled it will be
  // cancelled and set to the next day because of _nextInstanceOfSetTime
  // If ReminderNotificationType.Everyday is not true
  await cancelDailyNotification();

  AndroidNotificationDetails androidNotificationDetails =
      AndroidNotificationDetails(
    'transactionReminders',
    'Transaction Reminders',
    importance: Importance.max,
    priority: Priority.high,
    color: color,
  );

  DarwinNotificationDetails darwinNotificationDetails =
      DarwinNotificationDetails(threadIdentifier: 'transactionReminders');

  // schedule 2 weeks worth of notifications
  for (PlannedNotification notification in plan) {
    int i = notification.id;
    String chosenMessage =
        _reminderStrings[Random().nextInt(_reminderStrings.length)].tr();
    tz.TZDateTime dateTime = _nextInstanceOfSetTime(timeOfDay, dayOffset: i);
    if (scheduleNowDebug)
      dateTime = tz.TZDateTime.now(tz.local).add(Duration(seconds: i * 5));
    NotificationDetails notificationDetails = NotificationDetails(
      android: androidNotificationDetails,
      iOS: darwinNotificationDetails,
    );
    await flutterLocalNotificationsPlugin.zonedSchedule(
      id: i,
      title: notification.title,
      body: chosenMessage,
      scheduledDate: dateTime,
      notificationDetails: notificationDetails,
      payload: 'addTransaction',
      matchDateTimeComponents: DateTimeComponents.dateAndTime,

      // If exact time was used, need USE_EXACT_ALARM and SCHEDULE_EXACT_ALARM permissions
      // which are only meant for calendar/reminder based applications
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
    );
    print("Notification " +
        chosenMessage +
        " scheduled for " +
        dateTime.toString() +
        " with id " +
        i.toString());
  }

  // final List<PendingNotificationRequest> pendingNotificationRequests =
  //     await flutterLocalNotificationsPlugin.pendingNotificationRequests();

  if (!scheduleNowDebug) {
    await rememberNotificationPlan(dailyNotificationsPlanKey, description);
  }
  return true;
}

Future<bool> cancelDailyNotification() async {
  await forgetNotificationPlan(dailyNotificationsPlanKey);
  // Need to cancel all, including the one at 0 - even if it does not exist
  for (int i = 0; i <= 14; i++) {
    await flutterLocalNotificationsPlugin.cancel(id: i);
  }
  print("Cancelled notifications for daily reminder");
  return true;
}

// Marks the notifications of upcoming transactions among all pending ones.
const String _upcomingNotificationPayload = 'upcomingTransaction';

// Schedules a notification for each upcoming transaction of the next year that has one turned on.
// Makes platform calls only for the notifications that differ from the scheduled ones. Schedules all
// of them again when their shared values changed or Android lost an alarm.
//
// With `afterChange`, only the data has changed since the app last scheduled them. Android can't have
// lost an alarm while the app runs, so nothing asks for them. A notification that shows stays while
// its transaction is due, because the user may not have seen it. Without it, every notification that
// shows is cleared.
Future<bool> scheduleUpcomingTransactionsNotification(context,
        {bool afterChange = false}) =>
    _scheduleUpcomingTransactions(
      color: Theme.of(context).colorScheme.primary.toARGB32(),
      afterChange: afterChange,
    );

// Brings the notifications up to date after a sync in a background job, with the colour and the time
// zone that the app last scheduled them with. Without a record, the next start schedules them.
Future<void> updateUpcomingNotificationsInBackground() async {
  if (kIsWeb || appStateSettings["notificationsUpcomingTransactions"] != true)
    return;
  List<Object?>? shared = scheduledSharedValues(upcomingNotificationsPlanKey);
  if (shared case [_, _, String timeZone, int color]) {
    tz.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation(timeZone));
    await loadTranslationsInBackground();
    await _scheduleUpcomingTransactions(color: color, afterChange: true);
  }
}

Future<bool> _scheduleUpcomingTransactions(
    {required int color, required bool afterChange}) async {
  DateTime now = DateTime.now();
  // The number is the plan's version. The plans of 7.1.1 have none and can miss pending notifications,
  // so the first run after them cancels every pending one and schedules all again.
  List<Object?> shared = ["upcomingTransactions", 2, tz.local.name, color];
  List<PlannedNotification>? scheduled =
      scheduledNotifications(upcomingNotificationsPlanKey, shared);
  List<PlannedNotification> past = [
    if (afterChange)
      for (PlannedNotification n in scheduled ?? [])
        if (!n.time.isAfter(now)) n
  ];
  List<Transaction> upcomingTransactions = await transactionsToRemind(
    database,
    await database.getAllUpcomingTransactions(
      startDate: [
        now.justDay(dayOffset: -1),
        for (PlannedNotification n in past) n.time.justDay(dayOffset: -1),
      ].reduce((a, b) => a.isBefore(b) ? a : b),
      endDate: now.justDay(yearOffset: 1),
    ),
  );
  String title = 'notification-upcoming-transaction-title'.tr();
  Set<(DateTime, String)> due = {
    if (past.isNotEmpty)
      for (Transaction t in upcomingTransactions)
        if (t.upcomingTransactionNotification != false &&
            !notificationMinute(t.dateCreated).isAfter(now))
          (notificationMinute(t.dateCreated), await getTransactionLabel(t)),
  };
  List<PlannedNotification> wanted = [
    for (PlannedNotification n in past)
      if (due.contains((n.time, n.body))) n,
    for ((int, Transaction) entry
        in upcomingTransactionsToNotify(upcomingTransactions, now))
      PlannedNotification(
        id: entry.$1,
        time: notificationMinute(entry.$2.dateCreated),
        title: title,
        body: await getTransactionLabel(entry.$2),
      ),
  ];
  NotificationPlanChange change = changeNotificationPlan(
      scheduled ?? [], wanted,
      firstId: upcomingNotificationIdStart + 1);
  Set<int> addedIds = {for (PlannedNotification n in change.added) n.id};
  bool keepsScheduled = scheduled != null &&
      (afterChange ||
          await scheduledNotificationsIntact(upcomingNotificationsPlanKey, [
            for (PlannedNotification n in change.plan)
              if (!addedIds.contains(n.id)) n.id
          ]));
  if (keepsScheduled && change.isEmpty) {
    print("Upcoming notifications unchanged");
    return true;
  }

  if (keepsScheduled) {
    // Without a record, a run that is cut off makes the next one schedule everything.
    await forgetNotificationPlan(upcomingNotificationsPlanKey);
    for (int id in change.removedIds) {
      await flutterLocalNotificationsPlugin.cancel(id: id);
    }
  } else {
    await cancelUpcomingTransactionsNotification();
    change = NotificationPlanChange(plan: wanted, added: wanted, removedIds: []);
  }

  AndroidNotificationDetails androidNotificationDetails =
      AndroidNotificationDetails(
    'upcomingTransactions',
    'Upcoming Transactions',
    importance: Importance.max,
    priority: Priority.high,
    color: Color(color),
  );

  DarwinNotificationDetails darwinNotificationDetails =
      DarwinNotificationDetails(threadIdentifier: 'upcomingTransactions');

  NotificationDetails notificationDetails = NotificationDetails(
    android: androidNotificationDetails,
    iOS: darwinNotificationDetails,
  );
  for (PlannedNotification notification in change.added) {
    tz.TZDateTime dateTime = tz.TZDateTime(
      tz.local,
      notification.time.year,
      notification.time.month,
      notification.time.day,
      notification.time.hour,
      notification.time.minute,
    );
    await flutterLocalNotificationsPlugin.zonedSchedule(
      id: notification.id,
      title: notification.title,
      body: notification.body,
      scheduledDate: dateTime,
      notificationDetails: notificationDetails,
      payload: _upcomingNotificationPayload,

      // If exact time was used, need USE_EXACT_ALARM and SCHEDULE_EXACT_ALARM permissions
      // which are only meant for calendar/reminder based applications
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
    );
    print("Notification scheduled for " +
        dateTime.toString() +
        " with id " +
        notification.id.toString());
  }
  await rememberNotificationPlan(upcomingNotificationsPlanKey,
      describeNotificationPlan(shared, change.plan));

  return true;
}

// Cancels every pending notification of an upcoming transaction, and clears the ones of the last plan
// that are already showing.
Future<bool> cancelUpcomingTransactionsNotification() async {
  Set<int> ids = {
    ...scheduledNotificationIds(upcomingNotificationsPlanKey),
    for (PendingNotificationRequest pending
        in await flutterLocalNotificationsPlugin.pendingNotificationRequests())
      if (pending.payload == _upcomingNotificationPayload) pending.id,
  };
  await forgetNotificationPlan(upcomingNotificationsPlanKey);
  for (int id in ids) {
    await flutterLocalNotificationsPlugin.cancel(id: id);
  }
  print("Cancelled notifications for upcoming");
  return true;
}

tz.TZDateTime _nextInstanceOfSetTime(TimeOfDay timeOfDay, {int dayOffset = 0}) {
  final tz.TZDateTime now = tz.TZDateTime.now(tz.local);
  // tz.TZDateTime scheduledDate = tz.TZDateTime(
  //     tz.local, now.year, now.month, now.day, timeOfDay.hour, timeOfDay.minute);
  // if (scheduledDate.isBefore(now)) {
  //   scheduledDate = scheduledDate.add(const Duration(days: 1));
  // }

  // add one to current day (if app wasn't opened, it will notify)
  tz.TZDateTime scheduledDate = tz.TZDateTime(tz.local, now.year, now.month,
      now.day + dayOffset, timeOfDay.hour, timeOfDay.minute);

  return scheduledDate;
}

Future<bool> initializeNotificationsPlatform() async {
  if (kIsWeb || Platform.isLinux) {
    return false;
  }
  bool result = await checkNotificationsPermissionAll();
  if (result) {
    print("Notifications initialized");
    return true;
  } else {
    return false;
  }
}

Future<bool> checkNotificationsPermissionIOS() async {
  bool? result = await flutterLocalNotificationsPlugin
      .resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin>()
      ?.requestPermissions(
        alert: true,
        badge: true,
        sound: true,
      );
  if (result != true) return false;
  return true;
}

Future<bool> checkNotificationsPermissionAndroid() async {
  bool? result = await flutterLocalNotificationsPlugin
      .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>()
      ?.requestNotificationsPermission();
  if (result != true) return false;
  return true;
}

Future<bool> checkNotificationsPermissionAll() async {
  try {
    if (Platform.isAndroid) return await checkNotificationsPermissionAndroid();
    if (Platform.isIOS) return await checkNotificationsPermissionIOS();
  } catch (e) {
    print("Error setting up notifications: " + e.toString());
    return false;
  }
  return false;
}

import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/initializeNotifications.dart';
import 'package:budget/struct/notificationPlans.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/notificationsSettings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

import 'fakes/recording_notifications.dart';
import 'helpers/widget_harness.dart';

// Returns the same clock time in Cashcaval's time zone, which is how the scheduler reads a date.
tz.TZDateTime atLocalClock(DateTime date) => tz.TZDateTime(
  tz.local,
  date.year,
  date.month,
  date.day,
  date.hour,
  date.minute,
);

Transaction upcoming(String name, DateTime date, {bool? notification}) {
  return Transaction(
    transactionPk: name,
    name: name,
    amount: -10,
    note: "",
    categoryFk: "1",
    walletFk: "0",
    dateCreated: date,
    income: false,
    paid: false,
    skipPaid: false,
    type: TransactionSpecialType.upcoming,
    upcomingTransactionNotification: notification,
  );
}

const MethodChannel alarmsChannel = MethodChannel("me.cvjd.cashcaval/alarms");

void main() {
  group('upcomingTransactionsToNotify', () {
    DateTime now = DateTime(2026, 12, 19, 10, 30, 20);

    test(
      'numbers every transaction and skips the ones without a notification',
      () {
        List<(int, Transaction)> result = upcomingTransactionsToNotify([
          upcoming("past", DateTime(2026, 12, 18, 9, 0)),
          upcoming("off", DateTime(2026, 12, 20, 9, 0), notification: false),
          upcoming("on", DateTime(2026, 12, 21, 9, 0), notification: true),
          upcoming("default", DateTime(2026, 12, 22, 9, 0)),
        ], now);
        expect(
          [for ((int, Transaction) e in result) (e.$1, e.$2.name)],
          [(103, "on"), (104, "default")],
        );
      },
    );

    test('skips today up to the current minute', () {
      List<(int, Transaction)> result = upcomingTransactionsToNotify([
        upcoming("earlier", DateTime(2026, 12, 19, 9, 45)),
        upcoming("this minute", DateTime(2026, 12, 19, 10, 30, 50)),
        upcoming("next minute", DateTime(2026, 12, 19, 10, 31)),
      ], now);
      expect([for ((int, Transaction) e in result) e.$1], [103]);
    });
  });

  group('changeNotificationPlan', () {
    PlannedNotification planned(int id, String body, {int day = 20}) =>
        PlannedNotification(
          id: id,
          time: DateTime(2026, 12, day, 9),
          title: "Upcoming",
          body: body,
        );
    List<(int, String)> named(List<PlannedNotification> plan) =>
        [for (PlannedNotification n in plan) (n.id, n.body)];

    test('keeps ids, and gives free ones to what is new', () {
      NotificationPlanChange change = changeNotificationPlan(
        [planned(101, "Rent"), planned(102, "Gym"), planned(105, "Phone")],
        [planned(101, "Water"), planned(102, "Phone"), planned(103, "Rent")],
        firstId: 101,
      );
      expect(named(change.plan), [(102, "Water"), (105, "Phone"), (101, "Rent")]);
      expect(named(change.added), [(102, "Water")]);
      expect(change.removedIds, [102]);
    });

    test('two equal notifications keep one id each', () {
      NotificationPlanChange change = changeNotificationPlan(
        [planned(101, "Savings"), planned(102, "Savings")],
        [planned(101, "Savings"), planned(102, "Savings")],
        firstId: 101,
      );
      expect(named(change.plan), [(101, "Savings"), (102, "Savings")]);
      expect(change.isEmpty, isTrue);
    });
  });

  group('describeNotificationPlan', () {
    PlannedNotification planned({
      int id = 101,
      DateTime? time,
      String title = "Upcoming",
      String body = "Rent",
    }) => PlannedNotification(
      id: id,
      time: time ?? DateTime(2026, 12, 24, 9),
      title: title,
      body: body,
    );
    String describe(
      List<PlannedNotification> plan, {
      List<Object?> shared = const ["a"],
      bool bodies = true,
    }) => describeNotificationPlan(shared, plan, includeBodies: bodies);

    test('changes with any id, time, text or shared value', () {
      String base = describe([planned()]);
      expect(describe([planned()]), base);
      expect(describe([planned(id: 102)]), isNot(base));
      expect(
        describe([planned(time: DateTime(2026, 12, 24, 10))]),
        isNot(base),
      );
      expect(describe([planned(title: "Due")]), isNot(base));
      expect(describe([planned(body: "Gym")]), isNot(base));
      expect(describe([planned()], shared: ["b"]), isNot(base));
      expect(describe([planned(), planned(id: 102)]), isNot(base));
      expect(describe([]), isNot(base));
    });

    test('can leave the bodies out', () {
      expect(
        describe([planned(body: "Gym")], bodies: false),
        describe([planned(body: "Rent")], bodies: false),
      );
    });
  });

  group('scheduled notifications', () {
    late FinanceDatabase db;
    late RecordingNotifications notifications;
    bool alarmsIntact = true;
    List<MethodCall> alarmChecks = [];

    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      tz.initializeTimeZones();
      tz.setLocalLocation(tz.getLocation("Europe/Bucharest"));
    });

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      global.sharedPreferences = await SharedPreferences.getInstance();
      await loadTestSettings();
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      notifications = RecordingNotifications();
      FlutterLocalNotificationsPlatform.instance = notifications;
      alarmsIntact = true;
      alarmChecks = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(alarmsChannel, (call) async {
            alarmChecks.add(call);
            return alarmsIntact;
          });
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(alarmsChannel, null);
      await db.close();
    });

    // One day for a whole test, also when midnight passes while it runs.
    late DateTime today;
    setUp(() => today = DateTime.now());

    DateTime inDays(int days, {int hour = 9}) =>
        DateTime(today.year, today.month, today.day + days, hour);

    Future<void> insert(String name, DateTime date) async {
      await db
          .into(db.transactions)
          .insert(
            TransactionsCompanion.insert(
              transactionPk: Value(name),
              name: name,
              amount: -10,
              note: "",
              categoryFk: "1",
              income: Value(false),
              paid: Value(false),
              type: Value(TransactionSpecialType.upcoming),
              dateCreated: Value(date),
            ),
          );
    }

    Future<void> change(String name, TransactionsCompanion values) async {
      await (db.update(
        db.transactions,
      )..where((t) => t.transactionPk.equals(name))).write(values);
    }

    // Runs the scheduler with a context from a themed app, outside the fake clock, since the
    // database answers on real timers.
    Future<void> schedule(WidgetTester tester, {bool afterChange = false}) async {
      late BuildContext context;
      await tester.pumpWidget(
        cashcavalTestApp(
          Builder(
            builder: (c) {
              context = c;
              return SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.runAsync(() async {
        await scheduleUpcomingTransactionsNotification(context, afterChange: afterChange);
      });
    }

    Future<void> setUpThree(WidgetTester tester) async {
      await tester.runAsync(() async {
        await insert("rent", inDays(3));
        await insert("gym", inDays(5));
        await insert("insurance", inDays(40));
      });
      await schedule(tester);
      notifications.clear();
    }

    testWidgets('the first run schedules every notification', (tester) async {
      await tester.runAsync(() async {
        await insert("rent", inDays(3));
        await insert("gym", inDays(5));
      });
      await schedule(tester);
      expect(notifications.scheduled, [101, 102]);
      expect(notifications.bodies, {101: "Rent", 102: "Gym"});
      expect(notifications.times[101], atLocalClock(inDays(3)));
      expect(
        global.sharedPreferences.getString(upcomingNotificationsPlanKey),
        isNotNull,
      );
    });

    testWidgets('an unchanged plan makes no plugin calls', (tester) async {
      await setUpThree(tester);
      await schedule(tester);
      expect(notifications.scheduled, isEmpty);
      expect(notifications.cancelled, isEmpty);
      expect(alarmChecks.last.arguments["ids"], [101, 102, 103]);
    });

    testWidgets('lost alarms schedule again', (tester) async {
      await setUpThree(tester);
      alarmsIntact = false;
      await schedule(tester);
      expect(notifications.scheduled, [101, 102, 103]);
    });

    testWidgets('adding an upcoming transaction schedules only that one', (
      tester,
    ) async {
      await setUpThree(tester);
      await tester.runAsync(() => insert("phone", inDays(4)));
      await schedule(tester);
      expect(notifications.cancelled, isEmpty);
      expect(notifications.bodies, {104: "Phone"});
      notifications.clear();
      await schedule(tester);
      expect(notifications.scheduled, isEmpty);
      expect(alarmChecks.last.arguments["ids"], [101, 104, 102, 103]);
    });

    testWidgets('editing an upcoming transaction schedules it again', (
      tester,
    ) async {
      await setUpThree(tester);
      await tester.runAsync(
        () => change("gym", TransactionsCompanion(name: Value("Pool"))),
      );
      await schedule(tester);
      expect(notifications.cancelled, [102]);
      expect(notifications.bodies, {102: "Pool"});

      notifications.clear();
      await tester.runAsync(
        () => change(
          "rent",
          TransactionsCompanion(dateCreated: Value(inDays(3, hour: 18))),
        ),
      );
      await schedule(tester);
      expect(notifications.times, {101: atLocalClock(inDays(3, hour: 18))});
    });

    testWidgets('paying an upcoming transaction cancels only its notification', (
      tester,
    ) async {
      await setUpThree(tester);
      await tester.runAsync(
        () => change("rent", TransactionsCompanion(paid: Value(true))),
      );
      await schedule(tester);
      expect(notifications.scheduled, isEmpty);
      expect(notifications.cancelled, [101]);
      expect(notifications.pending.keys, [102, 103]);
    });

    testWidgets('deleting an upcoming transaction cancels only its notification', (
      tester,
    ) async {
      await setUpThree(tester);
      await tester.runAsync(
        () => (db.delete(
          db.transactions,
        )..where((t) => t.transactionPk.equals("gym"))).go(),
      );
      await schedule(tester);
      expect(notifications.scheduled, isEmpty);
      expect(notifications.cancelled, [102]);
      expect(notifications.pending.keys, [101, 103]);
    });

    testWidgets('turning one notification off cancels only that one', (
      tester,
    ) async {
      await setUpThree(tester);
      await tester.runAsync(
        () => change(
          "gym",
          TransactionsCompanion(upcomingTransactionNotification: Value(false)),
        ),
      );
      await schedule(tester);
      expect(notifications.scheduled, isEmpty);
      expect(notifications.cancelled, [102]);
      expect(notifications.pending.keys, [101, 103]);
    });

    // Moves the due day of "rent" into the past, in the database and in the plan, as if time had passed.
    Future<void> letRentFallDue(WidgetTester tester) async {
      DateTime past = inDays(-4);
      await tester.runAsync(() => change("rent", TransactionsCompanion(dateCreated: Value(past))));
      String stored = global.sharedPreferences.getString(upcomingNotificationsPlanKey)!;
      String moved = stored.replaceFirst(inDays(3).toIso8601String(), past.toIso8601String());
      expect(moved, isNot(stored));
      await global.sharedPreferences.setString(upcomingNotificationsPlanKey, moved);
    }

    testWidgets('a notification that shows stays through other changes while its transaction is due', (
      tester,
    ) async {
      await setUpThree(tester);
      await letRentFallDue(tester);
      alarmChecks.clear();
      await tester.runAsync(() => change("gym", TransactionsCompanion(paid: Value(true))));
      await schedule(tester, afterChange: true);
      expect(notifications.cancelled, [102]);
      await tester.runAsync(() => insert("phone", inDays(4)));
      await schedule(tester, afterChange: true);
      expect(notifications.cancelled, [102]);
      expect(notifications.bodies, {102: "Phone"});
      expect(alarmChecks, isEmpty);

      await tester.runAsync(() => change("rent", TransactionsCompanion(paid: Value(true))));
      await schedule(tester, afterChange: true);
      expect(notifications.cancelled, [102, 101]);
      expect(notifications.scheduled, [102]);
    });

    testWidgets('the start of the app clears a notification that shows', (tester) async {
      await setUpThree(tester);
      await letRentFallDue(tester);
      await schedule(tester);
      expect(notifications.cancelled, [101]);
      expect(notifications.scheduled, isEmpty);
    });

    testWidgets('a record of other shared values schedules everything again', (
      tester,
    ) async {
      await setUpThree(tester);
      String stored =
          global.sharedPreferences.getString(upcomingNotificationsPlanKey)!;
      await global.sharedPreferences.setString(upcomingNotificationsPlanKey,
          stored.replaceFirst(tz.local.name, "Europe/Other"));
      await schedule(tester);
      expect(notifications.cancelled, [101, 102, 103]);
      expect(notifications.scheduled, [101, 102, 103]);
    });

    testWidgets('cancelling forgets the plan', (tester) async {
      await setUpThree(tester);
      await tester.runAsync(() => cancelUpcomingTransactionsNotification());
      expect(notifications.cancelled, [101, 102, 103]);
      expect(notifications.pending, isEmpty);
      expect(
        global.sharedPreferences.getString(upcomingNotificationsPlanKey),
        isNull,
      );
      notifications.clear();
      await schedule(tester);
      expect(notifications.scheduled, [101, 102, 103]);
    });

    testWidgets('the first run after 7.1.1 clears what its plan misses', (
      tester,
    ) async {
      await tester.runAsync(() => insert("rent", inDays(3)));
      await tester.pumpWidget(cashcavalTestApp(SizedBox.shrink()));
      int color = Theme.of(
        tester.element(find.byType(SizedBox).first),
      ).colorScheme.primary.toARGB32();
      // What 7.1.1 stored: one planned notification. A deleted transaction left 102 pending.
      await global.sharedPreferences.setString(
        "upcomingNotificationsPlan",
        jsonEncode({
          "description":
              '[["upcomingTransactions","Europe/Bucharest",$color],'
              '[101,"${inDays(3).toIso8601String()}",'
              '"notification-upcoming-transaction-title","Rent"]]',
          "scheduledAt": DateTime.now().millisecondsSinceEpoch,
        }),
      );
      for ((int, String) entry in [(101, "Rent"), (102, "Deleted")]) {
        notifications.pending[entry.$1] = PendingNotificationRequest(
          entry.$1,
          "notification-upcoming-transaction-title",
          entry.$2,
          "upcomingTransaction",
        );
      }
      await schedule(tester);
      expect(
        {for (var p in notifications.pending.values) p.id: p.body},
        {101: "Rent"},
      );
      notifications.clear();
      await schedule(tester);
      expect(notifications.scheduled, isEmpty);
      expect(notifications.cancelled, isEmpty);
    });

    testWidgets('cancelling finds the pending ones without a record', (
      tester,
    ) async {
      await setUpThree(tester);
      await forgetNotificationPlan(upcomingNotificationsPlanKey);
      notifications.pending[7] =
          PendingNotificationRequest(7, "Reminder", "", "addTransaction");
      await tester.runAsync(() => cancelUpcomingTransactionsNotification());
      expect(notifications.pending.keys, [7]);
    });

    testWidgets('calls during a run share one more run', (tester) async {
      await tester.runAsync(() => insert("rent", inDays(3)));
      await tester.pumpWidget(cashcavalTestApp(SizedBox.shrink()));
      BuildContext context = tester.element(find.byType(SizedBox).first);
      await tester.runAsync(() async {
        Future<void> first = setUpcomingNotifications(context);
        await insert("gym", inDays(5));
        await Future.wait([
          first,
          setUpcomingNotifications(context),
          setUpcomingNotifications(context),
        ]);
      });
      expect(notifications.scheduled, [101, 102]);
      expect(notifications.pending.keys, [101, 102]);
    });

    Future<void> scheduleDaily(
      WidgetTester tester,
      TimeOfDay time, {
      bool debug = false,
    }) async {
      late BuildContext context;
      await tester.pumpWidget(
        cashcavalTestApp(
          Builder(
            builder: (c) {
              context = c;
              return SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.runAsync(() async {
        await scheduleDailyNotification(context, time, scheduleNowDebug: debug);
      });
    }

    testWidgets('daily reminders schedule once for the same days and time', (
      tester,
    ) async {
      await scheduleDaily(tester, TimeOfDay(hour: 20, minute: 0));
      expect(notifications.scheduled, [for (int i = 1; i <= 14; i++) i]);
      expect(notifications.cancelled, [for (int i = 0; i <= 14; i++) i]);
      notifications.clear();
      await scheduleDaily(tester, TimeOfDay(hour: 20, minute: 0));
      expect(notifications.scheduled, isEmpty);
      expect(notifications.cancelled, isEmpty);
    });

    testWidgets('daily reminders schedule again for a new time or type', (
      tester,
    ) async {
      await scheduleDaily(tester, TimeOfDay(hour: 20, minute: 0));
      notifications.clear();
      await scheduleDaily(tester, TimeOfDay(hour: 21, minute: 30));
      expect(notifications.scheduled, hasLength(14));
      expect(notifications.times[1]!.hour, 21);

      notifications.clear();
      appStateSettings["notificationsReminderType"] =
          ReminderNotificationType.Everyday.index;
      await scheduleDaily(tester, TimeOfDay(hour: 21, minute: 30));
      expect(notifications.scheduled, [for (int i = 0; i <= 14; i++) i]);
    });

    testWidgets('daily reminders schedule again when alarms are lost', (
      tester,
    ) async {
      await scheduleDaily(tester, TimeOfDay(hour: 20, minute: 0));
      notifications.clear();
      alarmsIntact = false;
      await scheduleDaily(tester, TimeOfDay(hour: 20, minute: 0));
      expect(notifications.scheduled, hasLength(14));
    });

    testWidgets('the debug reminders always schedule and leave no plan', (
      tester,
    ) async {
      await scheduleDaily(tester, TimeOfDay(hour: 20, minute: 0));
      notifications.clear();
      await scheduleDaily(tester, TimeOfDay(hour: 20, minute: 0), debug: true);
      expect(notifications.scheduled, hasLength(14));
      expect(
        global.sharedPreferences.getString(dailyNotificationsPlanKey),
        isNull,
      );
      notifications.clear();
      await scheduleDaily(tester, TimeOfDay(hour: 20, minute: 0));
      expect(notifications.scheduled, hasLength(14));
    });

    testWidgets('cancelling the daily reminders forgets their plan', (
      tester,
    ) async {
      await scheduleDaily(tester, TimeOfDay(hour: 20, minute: 0));
      await tester.runAsync(() => cancelDailyNotification());
      notifications.clear();
      await scheduleDaily(tester, TimeOfDay(hour: 20, minute: 0));
      expect(notifications.scheduled, hasLength(14));
    });
  });
}

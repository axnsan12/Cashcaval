import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/main.dart' show App;
import 'package:budget/pages/addTransactionPage.dart' show deleteTransactionPopup, deleteTransactionsPopup;
import 'package:budget/struct/compositeTransactions.dart' show restoreDeletedTransaction;
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/languageMap.dart';
import 'package:budget/struct/sharedSync.dart' show mergeSharedDatabase;
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz;

import 'fakes/recording_notifications.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/scheduled_rows.dart';
import 'helpers/widget_harness.dart';

// The reminders of scheduled transactions follow every change to them, whoever makes it. This opens the whole app,
// because the app itself watches the transactions. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late RecordingNotifications notifications;
  late int alarmChecks;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    tz.initializeTimeZones();
    await loadCurrencyJSON();
    await loadLanguageNamesJSON();
  });

  setUp(() async {
    await global.sharedPreferences.clear();
    notifications = RecordingNotifications();
    FlutterLocalNotificationsPlatform.instance = notifications;
    alarmChecks = 0;
    await loadTestSettings({
      "hasOnboarded": true,
      "locale": "System",
      "selectedWalletPk": "card",
      "notificationsUpcomingTransactions": true,
      "automaticallyPaySubscriptions": false,
      "automaticallyPayRepetitive": false,
      "automaticallyPayUpcoming": false,
    });
  });

  DateTime inDays(int days, {int hour = 9}) {
    DateTime now = DateTime.now();
    return DateTime(now.year, now.month, now.day + days, hour);
  }

  // Starts the app with one scheduled transaction for each of `bills`, by its name and day.
  Future<FinanceDatabase> openApp(WidgetTester tester, Map<String, DateTime> bills) async {
    entireAppLoaded = false;
    for (MethodChannel channel in const [
      MethodChannel("plugins.flutter.io/quick_actions"),
      MethodChannel("com.llfbandit.app_links/messages"),
      MethodChannel("com.llfbandit.app_links/events"),
      MethodChannel("me.cvjd.cashcaval/alarms"),
    ]) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != "intact") return null;
        alarmChecks++;
        return true;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    }
    phoneScreen(tester, height: 900);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: const Value("games"), name: "Games", order: 1));
      for (var MapEntry(key: name, value: date) in bills.entries) {
        await addRow(db, name, -10, date: date);
      }
    });
    await tester.pumpWidget(EasyLocalization(
      supportedLocales: const [Locale("en")],
      startLocale: const Locale("en"),
      fallbackLocale: const Locale("en"),
      saveLocale: false,
      path: "unused",
      assetLoader: const EnglishTranslations(),
      child: const App(),
    ));
    await settle(tester);
    // Lets the timeout of the loading bar pass, which the app shows for its work at the start.
    await tester.pump(const Duration(seconds: 6));
    await settle(tester, rounds: 12);
    expect(entireAppLoaded, true);
    return db;
  }

  // The reminders that wait, by the name they show. The daily ones have another payload.
  List<String?> reminders() => [
        for (var p in notifications.pending.values)
          if (p.payload == "upcomingTransaction") p.body
      ]..sort();

  // Changes the data in one step, as far as the app sees it. After a first write, the app would read the database on
  // the fake clock, and a second one would wait for it forever.
  Future<void> change(WidgetTester tester, FinanceDatabase db, Future<void> Function() work) async {
    await dbRun(tester, () => db.transaction(work));
    await settle(tester);
  }

  testWidgets('a deleted transaction takes its reminder with it', (tester) async {
    FinanceDatabase db = await openApp(tester, {
      "alone": inDays(3),
      "first": inDays(4),
      "second": inDays(5),
      "by sync": inDays(6),
      "in account": inDays(7),
      "in category": inDays(8),
      "kept": inDays(9),
    });
    await change(tester, db, () async {
      await (db.update(db.transactions)..where((t) => t.transactionPk.equals("in account")))
          .write(const TransactionsCompanion(walletFk: Value("cash")));
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: const Value("trips"), name: "Trips", order: 2));
      await (db.update(db.transactions)..where((t) => t.transactionPk.equals("in category")))
          .write(const TransactionsCompanion(categoryFk: Value("trips")));
    });
    expect(reminders(), ["Alone", "By sync", "First", "In account", "In category", "Kept", "Second"]);
    BuildContext context = navigatorKey.currentContext!;

    // On its page.
    Transaction alone = await dbRun(tester, () => db.getTransactionFromPk("alone"));
    unawaited(deleteTransactionPopup(context,
        transaction: alone, category: null, routesToPopAfterDelete: RoutesToPopAfterDelete.None));
    await settle(tester);
    await tester.tap(find.text("Delete").last);
    await settle(tester);
    await settle(tester);
    expect(reminders(), ["By sync", "First", "In account", "In category", "Kept", "Second"]);

    // In a selection.
    unawaited(deleteTransactionsPopup(context,
        transactionPks: ["first", "second"], routesToPopAfterDelete: RoutesToPopAfterDelete.None));
    await settle(tester);
    await tester.tap(find.text("Delete").last);
    await settle(tester);
    await settle(tester);
    expect(reminders(), ["By sync", "In account", "In category", "Kept"]);

    // On another device. Its database keeps the version of each row, which a merge goes by.
    FinanceDatabase other = FinanceDatabase(NativeDatabase.memory(), isMainDatabase: true);
    await dbRun(tester, () async {
      await mergeSharedDatabase(other, db);
      await other.deleteTransaction("by sync");
      await mergeSharedDatabase(db, other);
      await other.close();
    });
    await settle(tester);
    expect(reminders(), ["In account", "In category", "Kept"]);

    // With its account and with its category.
    await change(tester, db, () => db.deleteWallet("cash", 1));
    expect(reminders(), ["In category", "Kept"]);
    await change(tester, db, () => db.deleteCategory("trips", 2));
    expect(reminders(), ["Kept"]);

    // It comes back with a restored transaction.
    await change(tester, db, () => restoreDeletedTransaction(db, alone));
    expect(reminders(), ["Alone", "Kept"]);
    await dismissSnackbars(tester);
  });

  testWidgets('a reminder follows its transaction', (tester) async {
    FinanceDatabase db = await openApp(tester, {"rent": inDays(3), "music": inDays(4)});
    expect(reminders(), ["Music", "Rent"]);
    Future<void> write(TransactionsCompanion values) => change(
        tester,
        db,
        () => (db.update(db.transactions)..where((t) => t.transactionPk.equals("rent"))).write(values));
    DateTime timeOf(String body) {
      int id = notifications.pending.values.singleWhere((p) => p.body == body).id;
      return notifications.times[id]!;
    }

    void expectDay(DateTime day) => expect(
        [timeOf("Rent").year, timeOf("Rent").month, timeOf("Rent").day, timeOf("Rent").hour],
        [day.year, day.month, day.day, day.hour]);

    await write(TransactionsCompanion(dateCreated: Value(inDays(6, hour: 18))));
    expect(reminders(), ["Music", "Rent"]);
    expectDay(inDays(6, hour: 18));

    // Money that was lent has no due day to remind of.
    await write(const TransactionsCompanion(type: Value(TransactionSpecialType.credit)));
    expect(reminders(), ["Music"]);
    await write(const TransactionsCompanion(type: Value(TransactionSpecialType.repetitive)));
    expect(reminders(), ["Music", "Rent"]);

    // The next occurrence takes the place of a paid or skipped one, until the payment is taken back.
    for (bool skip in [false, true]) {
      late OccurrencePayment payment;
      await change(tester, db, () async {
        Transaction rent = await db.getTransactionFromPk("rent");
        payment = skip ? await markAsSkipped(transaction: rent) : await markAsPaid(transaction: rent);
      });
      expect(reminders(), ["Music", "Rent"]);
      Transaction next = await dbRun(tester, () => db.getTransactionFromPk("rent::predict::1"));
      expectDay(next.dateCreated);
      await change(tester, db, () => undoPayment(payment));
      expect(reminders(), ["Music", "Rent"]);
      expectDay(inDays(6, hour: 18));
    }

    // A transaction without a name reminds with the name of its category.
    await write(const TransactionsCompanion(name: Value("")));
    expect(reminders(), ["Games", "Music"]);
    await change(
        tester,
        db,
        () => (db.update(db.categories)..where((c) => c.categoryPk.equals("games")))
            .write(const CategoriesCompanion(name: Value("Arcade"))));
    expect(reminders(), ["Arcade", "Music"]);
    await dismissSnackbars(tester);
  });

  testWidgets('a change to other transactions asks nothing of the phone', (tester) async {
    FinanceDatabase db = await openApp(tester, {"rent": inDays(3)});
    expect(reminders(), ["Rent"]);
    notifications.clear();
    alarmChecks = 0;
    await change(tester, db, () => addRow(db, "lunch", -12, repeats: false, date: inDays(0)));
    expect(notifications.scheduled, isEmpty);
    expect(notifications.cancelled, isEmpty);
    expect(alarmChecks, 0);
  });
}

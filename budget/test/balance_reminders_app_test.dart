import 'package:budget/database/tables.dart';
import 'package:budget/main.dart' show App;
import 'package:budget/pages/external/balanceChecksPage.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/balanceReminders.dart';
import 'package:budget/struct/initializeNotifications.dart';
import 'package:budget/struct/languageMap.dart';
import 'package:budget/struct/notificationsGlobal.dart';
import 'package:budget/struct/sharedSync.dart' show mergeSharedDatabase;
import 'package:budget/widgets/navigationFramework.dart';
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
import 'helpers/widget_harness.dart';

// The notifications about balance checks follow every change that moves a due day, whoever makes it, and open the Balance
// Checks page (docs/features/balance-checks.md, BC-10). This opens the whole app, because the app itself watches the
// accounts. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late RecordingNotifications notifications;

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
    await loadTestSettings({
      "hasOnboarded": true,
      "locale": "System",
      "selectedWalletPk": "card",
      "notificationsUpcomingTransactions": false,
    });
  });

  DateTime day(int days, [int hour = 0]) {
    DateTime now = DateTime.now();
    return DateTime(now.year, now.month, now.day + days, hour);
  }

  // Starts the app with an account whose balance is of `days` ago.
  Future<(FinanceDatabase, String)> openApp(WidgetTester tester, int days) async {
    entireAppLoaded = false;
    for (MethodChannel channel in const [
      MethodChannel("plugins.flutter.io/quick_actions"),
      MethodChannel("com.llfbandit.app_links/messages"),
      MethodChannel("com.llfbandit.app_links/events"),
      MethodChannel("me.cvjd.cashcaval/alarms"),
    ]) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel, (call) async => call.method == "intact" ? true : null);
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    }
    phoneScreen(tester, height: 900);
    FinanceDatabase db = await openTestDatabase(tester);
    String accountPk = await dbRun(tester, () async {
      ExternalAccount account = await db.externalAccountsDao.createAccount(
          walletPk: "card", currency: "ron", name: "Meridian", kind: ExternalAccountKind.other);
      await db.externalAccountsDao
          .saveReading(accountPk: account.externalAccountPk, amount: 90, referenceDate: day(-days, 9));
      return account.externalAccountPk;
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
    return (db, accountPk);
  }

  // The day and the text of the notifications that wait. The daily reminders have another payload.
  List<(String?, DateTime)> waiting() => [
        for (var p in notifications.pending.values)
          if (p.payload == balanceReminderPayload)
            (
              p.body,
              DateTime(
                  notifications.times[p.id]!.year, notifications.times[p.id]!.month, notifications.times[p.id]!.day),
            ),
      ];

  // Changes the data in one step, as far as the app sees it.
  Future<void> change(WidgetTester tester, FinanceDatabase db, Future<void> Function() work) async {
    await dbRun(tester, () => db.transaction(work));
    await settle(tester);
  }

  testWidgets('follow an edit, a choice and a sync', (tester) async {
    var (FinanceDatabase db, String accountPk) = await openApp(tester, 3);
    ExternalAccountsDao dao = db.externalAccountsDao;
    expect(waiting(), [("Card", day(11))]);

    await change(tester, db, () => dao.saveReading(accountPk: accountPk, amount: 80, referenceDate: day(-1, 9)));
    expect(waiting(), [("Card", day(13))]);
    await change(tester, db, () => dao.setCheckDays(accountPk, 30));
    expect(waiting(), [("Card", day(29))]);

    // On another device. Its database keeps the version of each row, which a merge goes by.
    FinanceDatabase other = FinanceDatabase(NativeDatabase.memory(), isMainDatabase: true);
    await dbRun(tester, () async {
      await mergeSharedDatabase(other, db);
      await other.externalAccountsDao.setCheckDays(accountPk, 7);
      await mergeSharedDatabase(db, other);
      await other.close();
    });
    await settle(tester);
    expect(waiting(), [("Card", day(6))]);

    // What doesn't move a due day asks nothing of the phone.
    notifications.clear();
    await change(tester, db, () async {
      await dao.updateAccount((await dao.getAccount(accountPk))!.copyWith(institution: const Value("Meridian Broker")));
    });
    expect([...notifications.scheduled, ...notifications.cancelled], isEmpty);

    // The notification has the name that the Cashcaval account has now.
    await change(
        tester,
        db,
        () => (db.update(db.wallets)..where((w) => w.walletPk.equals("card")))
            .write(const WalletsCompanion(name: Value("Broker"))));
    expect(waiting(), [("Broker", day(6))]);

    await change(
        tester,
        db,
        () => (db.update(db.wallets)..where((w) => w.walletPk.equals("card")))
            .write(const WalletsCompanion(archived: Value(true))));
    expect(waiting(), isEmpty);
    await dismissSnackbars(tester);
  });

  testWidgets('a tap opens the Balance Checks page', (tester) async {
    await openApp(tester, 20);
    expect(waiting(), hasLength(1));
    notificationPayload = balanceReminderPayload;
    runNotificationPayLoads(navigatorKey.currentContext);
    await settle(tester, rounds: 12);
    expect(find.byType(BalanceChecksPage), findsOneWidget);
    expect(notificationPayload, "");
    await dismissSnackbars(tester);
  });
}

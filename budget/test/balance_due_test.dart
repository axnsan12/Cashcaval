import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/balanceDue.dart';
import 'package:budget/struct/external/balanceReminders.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/struct/notificationPlans.dart';
import 'package:budget/struct/sharedSync.dart' show mergeSharedDatabase;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz;

import 'fakes/recording_notifications.dart';
import 'generated_migrations/schema.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/throwaway_database.dart';
import 'helpers/widget_harness.dart' show loadTestSettings;

// When a balance is due to be checked (docs/features/balance-checks.md §5.4), how the frequency syncs with a version that
// doesn't know it, and the notifications (BC-10). Data is invented.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    tz.initializeTimeZones();
  });

  ExternalAccount account(String name, {int? every, DateTime? added}) => ExternalAccount(
        externalAccountPk: name,
        storedName: "Stored " + name,
        kind: ExternalAccountKind.other,
        currency: "ron",
        walletFk: "w-$name",
        matchFrom: DateTime(2026),
        autoLink: true,
        newRowAction: ExternalNewRowAction.values.first,
        shownBalanceMode: ExternalShownBalanceMode.balance,
        offsetAppliesTo: 0,
        shownIncludesPending: true,
        checkEveryDays: every,
        order: 0,
        dateCreated: added ?? DateTime(2026, 12, 1, 15),
      );
  BalanceDue due(String name, {int? every, DateTime? last, DateTime? added, bool archived = false}) => BalanceDue(
      account: account(name, every: every, added: added), name: name, lastBalance: last, archived: archived);

  group("the due day", () {
    test("counts from the day of the last balance", () {
      DateTime last = DateTime(2026, 11, 15, 21, 30);
      expect(due("a", last: last).due, DateTime(2026, 11, 29));
      expect(due("a", last: last, every: 1).due, DateTime(2026, 11, 16));
      expect(due("a", last: last, every: 30).due, DateTime(2026, 12, 15));
      // Over a change of the clocks and a year's end it is still the start of a day.
      expect(due("a", last: DateTime(2026, 10, 20, 9), every: 90).due, DateTime(2027, 1, 18));
    });

    test("is due from the start of the day", () {
      BalanceDue check = due("a", last: DateTime(2026, 12, 16, 23), every: 14);
      expect(check.isDue(DateTime(2026, 12, 29, 23, 59)), false);
      expect(check.isDue(DateTime(2026, 12, 30)), true);
    });

    test("of an account without a balance is the day it was added", () {
      expect(due("a", added: DateTime(2026, 12, 30, 15)).due, DateTime(2026, 12, 30));
      expect(due("a", added: DateTime(2026, 12, 30, 15)).isDue(DateTime(2026, 12, 30, 15, 1)), true);
    });

    test("is missing when the checks are off, or the Cashcaval account is archived", () {
      expect(due("a", every: 0, last: DateTime(2020)).due, isNull);
      expect(due("a", last: DateTime(2020), archived: true).due, isNull);
      expect(due("a", every: 0).isDue(DateTime(2030)), false);
    });

    test("orders the accounts, the longest due first", () {
      List<BalanceDue> dues = [
        due("off", every: 0, last: DateTime(2020)),
        due("later", last: DateTime(2026, 12, 27)),
        due("second", last: DateTime(2026, 12, 3)),
        due("first", last: DateTime(2026, 11, 15)),
        due("also second", last: DateTime(2026, 12, 3, 20)),
      ];
      expect([for (BalanceDue d in inDueOrder(dues, (d) => d.due)) d.accountPk],
          ["first", "second", "also second", "later", "off"]);
    });
  });

  group("the last balance", () {
    late MatchingFixture f;
    setUp(() async {
      f = MatchingFixture();
      await f.setUp();
    });
    tearDown(() => f.tearDown());

    Future<DateTime?> last() async => (await loadBalanceDues(f.db)).single.lastBalance;
    Future<void> source(ExternalBalanceType type, DateTime date) => f.db.externalAccountsDao.saveSourceBalance(
          accountPk: f.accountPk,
          sourcePk: f.notifications.externalSourcePk,
          type: type,
          amount: 100,
          referenceDate: date,
        );

    test("is that of any source, a reading or a clean slate", () async {
      ExternalAccountsDao dao = f.db.externalAccountsDao;
      expect(await last(), isNull);
      await source(ExternalBalanceType.expected, DateTime(2026, 11, 2, 8));
      expect(await last(), DateTime(2026, 11, 2, 8));
      await dao.saveReading(accountPk: f.accountPk, amount: 90, referenceDate: DateTime(2026, 11, 20, 9));
      expect(await last(), DateTime(2026, 11, 20, 9));
      await dao.saveSlate(
          accountPk: f.accountPk,
          type: ExternalBalanceType.reading,
          amount: 80,
          referenceDate: DateTime(2026, 11, 25, 10));
      expect(await last(), DateTime(2026, 11, 25, 10));
      await source(ExternalBalanceType.appScreen, DateTime(2026, 11, 22));
      expect(await last(), DateTime(2026, 11, 25, 10));
    });

    test("is no clean slate without a balance of the bank's", () async {
      ExternalAccountsDao dao = f.db.externalAccountsDao;
      await dao.saveReading(accountPk: f.accountPk, amount: 90, referenceDate: DateTime(2026, 11, 20, 9));
      await dao.saveSlate(
          accountPk: f.accountPk, type: ExternalBalanceType.cashcaval, referenceDate: DateTime(2026, 12, 1));
      await dao.saveSlate(
          balancePk: firstSlateKey(f.accountPk),
          accountPk: f.accountPk,
          type: ExternalBalanceType.other,
          referenceDate: DateTime(2026, 12, 5));
      expect(await last(), DateTime(2026, 11, 20, 9));
    });

    test("is the closing balance of a complete statement that was applied", () async {
      Future<void> statement(DateTime end,
              {bool complete = true,
              double? closing = 50,
              ExternalImportStatus status = ExternalImportStatus.applied,
              String? sourcePk}) =>
          f.db.into(f.db.externalImports).insert(ExternalImportsCompanion.insert(
                externalSourceFk: sourcePk ?? f.statements.externalSourcePk,
                externalAccountFk: f.accountPk,
                periodStart: DateTime(end.year, end.month),
                periodEnd: end,
                complete: complete,
                status: status,
                closingBalance: Value(closing),
                totalsCheck: ExternalTotalsCheck.passed,
                rowCount: 0,
              ));
      await statement(DateTime(2026, 11, 28), closing: null);
      await statement(DateTime(2026, 11, 29), complete: false);
      await statement(DateTime(2026, 11, 27), sourcePk: f.notifications.externalSourcePk);
      expect(await last(), isNull);
      await statement(DateTime(2026, 11, 26));
      expect(await last(), DateTime(2026, 11, 26));
      // The balance check starts from the same one.
      BalanceCheckData data = await loadBalanceCheck(f.db, f.account, now: DateTime(2026, 12, 30));
      expect(dayOf(data.check.basis!.time), DateTime(2026, 11, 26));
    });

    test("of the bank connection is as new as its last successful update", () async {
      ExternalAccountsDao dao = f.db.externalAccountsDao;
      String bank = (await dao.sourceOfKind(f.accountPk, ExternalSourceKind.psd2, label: "Bank")).externalSourcePk;
      Future<void> updated(DateTime at, {String? error}) =>
          dao.recordSourceRun(bank, status: ExternalSourceStatus.active, at: at, errorCode: error);
      // The bank reports no balance.
      await updated(DateTime(2026, 11, 28, 8));
      expect(await last(), isNull);
      // It dates the balance by the last movement.
      await dao.saveSourceBalance(
        accountPk: f.accountPk,
        sourcePk: bank,
        type: ExternalBalanceType.interimAvailable,
        amount: 1000,
        referenceDate: DateTime(2026, 11, 2, 8),
      );
      expect(await last(), DateTime(2026, 11, 28, 8));

      List<DateTime?> seen = [];
      var watch = watchBalanceDues(f.db).listen((dues) => seen.add(dues.single.lastBalance));
      addTearDown(watch.cancel);
      await pumpEventQueue();
      await updated(DateTime(2026, 12, 10, 8));
      await pumpEventQueue();
      expect(seen.last, DateTime(2026, 12, 10, 8));
      Future<bool> dueOn(DateTime day) async => (await loadBalanceDues(f.db)).single.isDue(day);
      expect(await dueOn(DateTime(2026, 12, 23, 23)), false);
      // An update that fails brings no balance, and two weeks after the last good one the check is due.
      await updated(DateTime(2026, 12, 20, 8), error: "HTTP_500");
      expect(await last(), DateTime(2026, 12, 10, 8));
      expect(await dueOn(DateTime(2026, 12, 24)), true);
      // A newer balance of the user's counts.
      await dao.saveReading(accountPk: f.accountPk, amount: 990, referenceDate: DateTime(2026, 12, 22, 9));
      expect(await last(), DateTime(2026, 12, 22, 9));
    });

    test("comes with whether the Cashcaval account is archived, and again after each change", () async {
      List<List<BalanceDue>> seen = [];
      var watch = watchBalanceDues(f.db).listen(seen.add);
      addTearDown(watch.cancel);
      await pumpEventQueue();
      await (f.db.update(f.db.wallets)..where((w) => w.walletPk.equals("card")))
          .write(const WalletsCompanion(archived: Value(true)));
      await pumpEventQueue();
      expect(seen.last.single.archived, true);
      await f.db.externalAccountsDao.setCheckDays(f.accountPk, 30);
      await pumpEventQueue();
      expect(checkDaysOf(seen.last.single.account), 30);
      expect(lastBalanceDues(f.db), same(seen.last));
    });
  });

  group("a version without the frequency", () {
    late Directory folder;
    setUp(() => folder = Directory.systemTemp.createTempSync("cashcaval-check-days"));
    tearDown(() {
      try {
        folder.deleteSync(recursive: true);
      } on FileSystemException catch (e) {
        print("Could not remove ${folder.path}: $e");
      }
    });

    int seconds(DateTime date) => date.millisecondsSinceEpoch ~/ 1000;

    // A file of schema 1018 with the account "x", last changed at `modified`.
    Future<FinanceDatabase> old(String name, DateTime modified) async {
      final schema = await SchemaVerifier(GeneratedHelper()).schemaAt(1018);
      schema.rawDatabase
        ..execute("INSERT INTO wallets (wallet_pk, name, date_created, \"order\", currency) VALUES "
            "('card', 'Card', 0, 0, 'ron')")
        ..execute(
          "INSERT INTO external_accounts (external_account_pk, name, kind, currency, wallet_fk, match_from, \"order\", "
          "date_created, date_time_modified) VALUES ('x', ?, 1, 'ron', 'card', 0, 0, 0, ?)",
          [name, seconds(modified)],
        )
        ..execute('PRAGMA user_version = 1018')
        ..execute('VACUUM INTO ?', ['${folder.path}/$name.sqlite']);
      schema.rawDatabase.close();
      return FinanceDatabase(throwawayDatabase(File('${folder.path}/$name.sqlite')), isMainDatabase: false);
    }

    test("gets the default with the upgrade", () async {
      FinanceDatabase db = await old("Card at 7.5.0", DateTime(2026, 12, 1));
      ExternalAccount x = (await db.externalAccountsDao.getAccounts()).single;
      expect((x.storedName, x.checkEveryDays, checkDaysOf(x)), ("Card at 7.5.0", null, 14));
      expect(x.dateTimeModified, DateTime(2026, 12, 1));
      await db.close();
    });

    for (int chosen in [30, 0, 14]) {
      test("keeps the user's $chosen days when it writes the account", () async {
        FinanceDatabase app = FinanceDatabase(throwawayDatabase(File('${folder.path}/app.sqlite')));
        FinanceDatabase first = await old("Before", DateTime(2026, 12, 1));
        await mergeSharedDatabase(app, first);
        await app.externalAccountsDao.setCheckDays("x", chosen);
        FinanceDatabase second = await old("Renamed there", DateTime.now().add(const Duration(minutes: 5)));
        await mergeSharedDatabase(app, second);
        ExternalAccount x = (await app.externalAccountsDao.getAccounts()).single;
        expect((x.storedName, x.checkEveryDays), ("Renamed there", chosen));
        for (FinanceDatabase db in [app, first, second]) {
          await db.close();
        }
      });
    }
  });

  group("the plan of the notifications", () {
    DateTime now = DateTime(2026, 12, 30, 14);
    Map<String, ToldCheck> tell(List<BalanceDue> dues, [Map<String, ToldCheck> told = const {}, DateTime? at]) =>
        tellBalanceChecks(dues, told, now: at ?? now, hour: 10, minute: 0);

    test("tells of a check on its day, at the time of the setting", () {
      expect(tell([due("a", last: DateTime(2026, 12, 27, 21))])["a"],
          (due: DateTime(2027, 1, 10), at: DateTime(2027, 1, 10, 10)));
      // The check becomes due later today.
      expect(tell([due("a", last: DateTime(2026, 12, 16))], const {}, DateTime(2026, 12, 30, 8))["a"]!.at,
          DateTime(2026, 12, 30, 10));
    });

    test("tells once of the checks that were due before, together with those of the next day", () {
      List<BalanceDue> dues = [
        due("old", last: DateTime(2026, 11, 15)),
        due("new"),
        due("tomorrow", last: DateTime(2026, 12, 17)),
        due("off", every: 0),
      ];
      Map<String, ToldCheck> told = tell(dues);
      DateTime tomorrow = DateTime(2026, 12, 31, 10);
      expect({for (var e in told.entries) e.key: e.value.at}, {"old": tomorrow, "new": tomorrow, "tomorrow": tomorrow});
      List<PlannedNotification> plan = balanceReminderPlan(dues, told, [], now: now);
      expect(plan.single.time, tomorrow);
      expect(plan.single.body, "old, new, tomorrow");

      // Afterwards, none of them is told of again, also when the time of day changes.
      DateTime after = DateTime(2027, 1, 2, 9);
      expect(tell(dues, told, after), told);
      expect(tellBalanceChecks(dues, told, now: after, hour: 20, minute: 0), told);
      // The one that shows stays while one of its accounts is due.
      expect(balanceReminderPlan(dues, told, plan, now: after), plan);
      List<BalanceDue> answered = [for (BalanceDue d in dues) due(d.accountPk, last: DateTime(2027, 1, 2))];
      List<PlannedNotification> next = balanceReminderPlan(answered, tell(answered, told, after), plan, now: after);
      expect([for (PlannedNotification n in next) n.time], [DateTime(2027, 1, 16, 10)]);
    });

    test("has one notification for each day", () {
      List<BalanceDue> dues = [
        due("a", last: DateTime(2026, 12, 27, 9)),
        due("b", last: DateTime(2026, 12, 27, 22)),
        due("c", last: DateTime(2026, 12, 28)),
      ];
      expect([for (PlannedNotification n in balanceReminderPlan(dues, tell(dues), [], now: now)) (n.time, n.body)],
          [(DateTime(2027, 1, 10, 10), "a, b"), (DateTime(2027, 1, 11, 10), "c")]);
    });
  });

  group("the notifications on the phone", () {
    late MatchingFixture f;
    late RecordingNotifications phone;
    DateTime now = DateTime(2027, 3, 10, 14);

    setUp(() async {
      await global.sharedPreferences.clear();
      phone = RecordingNotifications();
      FlutterLocalNotificationsPlatform.instance = phone;
      f = MatchingFixture();
      await f.setUp();
      await loadTestSettings({"selectedWalletPk": "card"});
      await f.db.externalAccountsDao
          .saveReading(accountPk: f.accountPk, amount: 90, referenceDate: DateTime(2027, 3, 8, 9));
    });
    tearDown(() => f.tearDown());

    Future<void> run([DateTime? at]) => scheduleBalanceReminders(color: 1, afterChange: true, at: at ?? now);
    List<(String?, DateTime)> waiting() => [
          for (var p in phone.pending.values)
            if (p.payload == balanceReminderPayload) (p.body, DateTime(phone.times[p.id]!.year, phone.times[p.id]!.month, phone.times[p.id]!.day)),
        ];

    test("follow the balances, and ask nothing of the phone without a change", () async {
      await run();
      expect(waiting(), [("Card", DateTime(2027, 3, 22))]);
      expect(phone.pending.values.single.payload, balanceReminderPayload);
      phone.clear();
      await run();
      expect([...phone.scheduled, ...phone.cancelled], isEmpty);
      // A new balance moves it.
      await f.db.externalAccountsDao
          .saveReading(accountPk: f.accountPk, amount: 80, referenceDate: DateTime(2027, 3, 10, 13));
      await run();
      expect(waiting(), [("Card", DateTime(2027, 3, 24))]);
      expect(phone.scheduled, hasLength(1));
      // Off, and nothing waits.
      await f.db.externalAccountsDao.setCheckDays(f.accountPk, 0);
      await run();
      expect(waiting(), isEmpty);
    });

    test("one that shows goes once the balance is recorded", () async {
      await run();
      int id = phone.pending.keys.single;
      phone
        ..pending.clear()
        ..clear();
      await run(DateTime(2027, 3, 23, 9));
      expect([...phone.scheduled, ...phone.cancelled], isEmpty);
      await f.db.externalAccountsDao
          .saveReading(accountPk: f.accountPk, amount: 80, referenceDate: DateTime(2027, 3, 23, 9));
      await run(DateTime(2027, 3, 23, 9, 1));
      expect(phone.cancelled, [id]);
      expect(waiting(), [("Card", DateTime(2027, 4, 6))]);
    });

    test("turning them off takes all of them away, and only those", () async {
      await run();
      phone.pending[7] = const PendingNotificationRequest(7, "", "", "addTransaction");
      await cancelBalanceReminders();
      expect(phone.pending.keys, [7]);
      await run();
      expect(waiting(), contains(("Card", DateTime(2027, 3, 22))));
    });
  });
}

import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/notificationBalances.dart';
import 'package:budget/struct/external/notificationFailures.dart';
import 'package:budget/struct/external/notificationMarks.dart';
import 'package:budget/struct/external/notificationSource.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/struct/external/notificationText.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'fakes/memory_notification_failures.dart';
import 'helpers/fake_notification_bridge.dart';
import 'helpers/matching_fixture.dart';

// The balances that notifications print (docs/features/external-accounts.md §7.1). Every notification is invented.
void main() {
  group('the last balance of a day', () {
    final DateTime day = DateTime(2026, 12, 3);
    int seq = 0;
    NotifiedBalance paid(double? amount, double balance, DateTime at, {String? text}) =>
        NotifiedBalance(ref: "n:${text ?? "t${seq++}"}@1", time: at, balance: balance, amount: amount);
    DateTime at(int hour, int minute, [int second = 0, int ms = 0]) => DateTime(2026, 12, 3, hour, minute, second, ms);

    test('is the newest one', () {
      expect(lastNotifiedBalance([paid(-20, 480, at(9, 0)), paid(-30, 410, at(18, 0))], day), (amount: 410.0, time: at(18, 0)));
      expect(lastNotifiedBalance([paid(-20, 480, at(9, 0))], DateTime(2026, 12, 4)), isNull);
      expect(lastNotifiedBalance(const [], day), isNull);
    });

    test('goes by the balances when two payments come in the wrong order', () {
      // 500 − 20 = 480, then 480 − 30 = 450. The second one was posted first.
      expect(lastNotifiedBalance([paid(-30, 450, at(9, 0)), paid(-20, 480, at(9, 0, 4))], day),
          (amount: 450.0, time: at(9, 0, 4)));
      // In the same moment, in either order.
      for (List<NotifiedBalance> both in [
        [paid(-30, 450, at(9, 0)), paid(-20, 480, at(9, 0))],
        [paid(-20, 480, at(9, 0)), paid(-30, 450, at(9, 0))],
      ]) {
        expect(lastNotifiedBalance(both, day)!.amount, 450);
      }
      // Hours apart, the later one is the last, whatever the sums say.
      expect(lastNotifiedBalance([paid(-30, 450, at(9, 0)), paid(-20, 480, at(12, 0))], day)!.amount, 480);
    });

    test('goes by the time when the balances tell no order', () {
      // A payment that no notification told of stands between them.
      expect(lastNotifiedBalance([paid(-20, 480, at(9, 0)), paid(-30, 400, at(9, 1))], day)!.amount, 400);
      // A purchase and its refund.
      expect(lastNotifiedBalance([paid(-20, 480, at(9, 0)), paid(20, 500, at(9, 1))], day)!.amount, 500);
      // A payment in another currency has no amount to go by.
      expect(lastNotifiedBalance([paid(-20, 480, at(9, 0)), paid(null, 460, at(9, 1))], day)!.amount, 460);
    });

    test('leaves out a text that was posted before', () {
      NotifiedBalance first = paid(-20, 480, at(9, 0), text: "a");
      NotifiedBalance second = paid(-30, 410, at(11, 0));
      expect(lastNotifiedBalance([first, second, paid(-20, 480, at(15, 0), text: "a")], day),
          (amount: 410.0, time: at(11, 0)));
      // The next day, nothing new was said.
      expect(lastNotifiedBalance([first, paid(-20, 480, DateTime(2026, 12, 4, 8), text: "a")], DateTime(2026, 12, 4)),
          isNull);
      // Months later, it is another payment.
      expect(
        lastNotifiedBalance([first, paid(-20, 480, DateTime(2027, 2, 4, 8), text: "a")], DateTime(2027, 2, 4))!.amount,
        480,
      );
    });
  });

  group('a drain', () {
    const String app = "com.northbank.app";
    const String sample = "Northbank\nPaid RON 20.00 at CAFE LUNA. Balance: RON 480.00";
    late MatchingFixture f;
    late FakeBridge bridge;
    late NotificationFailures failures;
    int seq = 0;

    CapturedNotification note(String text, DateTime at) => CapturedNotification(
          id: "k${seq++}@${at.millisecondsSinceEpoch}",
          key: "k$seq",
          package: app,
          postTime: at,
          title: "Northbank",
          text: text,
        );
    CapturedNotification paid(String amount, String? balance, DateTime at, {String shop = "CAFE LUNA"}) =>
        note("Paid RON $amount at $shop${balance == null ? "" : ". Balance: $balance"}", at);

    Future<void> drain(List<CapturedNotification> queue) async {
      bridge.queue = queue;
      await drainNotifications(f.db, deviceId: "phone-1", bridge: bridge, failures: failures);
    }

    // Without the clean slate that the account starts with.
    Future<List<ExternalBalance>> balances() => (f.db.select(f.db.externalBalances)
          ..where((b) => b.enteredByUser.equals(false))
          ..orderBy([(b) => OrderingTerm.asc(b.referenceDate)]))
        .get();
    Future<List<(double, DateTime)>> values() async => [for (ExternalBalance b in await balances()) (b.amount, b.referenceDate)];

    setUp(() async {
      failures = NotificationFailures(file: MemoryNotificationFailuresFile(), clock: () => DateTime(2026, 12, 5));
      f = MatchingFixture();
      await f.setUp();
      bridge = FakeBridge();
      List<NotificationToken> tokens = notificationTokens(sample);
      int of(String text) => tokens.indexWhere((t) => t.text == text);
      String template = await f.db.externalAccountsDao.saveNotificationTemplate(
        name: "Northbank payments",
        appPackage: app,
        definition: buildMarkedTemplate(
          sample,
          NotificationMarks(
            amount: of("RON 20.00"),
            balance: (of("RON 480.00"), of("RON 480.00")),
            merchant: (of("CAFE"), of("LUNA")),
          ),
        ).toDefinition(),
      );
      await f.db.externalAccountsDao.updateSource(f.notifications.copyWith(
        deviceId: const Value("phone-1"),
        config: jsonEncode({"package": app, "templatePk": template}),
      ));
    });
    tearDown(() => f.tearDown());

    test('stores one balance a day, which holds its own payment', () async {
      DateTime last = DateTime(2026, 12, 3, 18, 41, 7, 250);
      await drain([
        paid("20.00", "RON 480.00", DateTime(2026, 12, 3, 9)),
        paid("30.00", "RON 450.00", last),
        paid("10.00", null, DateTime(2026, 12, 3, 20)),
        paid("5.00", "RON 435.00", DateTime(2026, 12, 4, 8)),
      ]);
      ExternalBalance stored = (await balances()).first;
      expect((stored.type, stored.externalSourceFk, stored.enteredByUser),
          (ExternalBalanceType.notification, f.notifications.externalSourcePk, false));
      expect(await values(), [(450.0, DateTime(2026, 12, 3, 18, 41, 7)), (435.0, DateTime(2026, 12, 4, 8))]);
      BalanceRowInput row = BalanceRowInput(
          key: "b", type: stored.type, amount: stored.amount, referenceDate: stored.referenceDate);
      List<ExternalTransaction> payments = await f.db.select(f.db.externalTransactions).get();
      expect(row.includes(payments.firstWhere((x) => x.amount == -30).eventDate), isTrue);
      expect(row.includes(payments.firstWhere((x) => x.amount == -10).eventDate), isFalse);
    });

    test('takes a later one of the day over, and keeps it when an earlier one comes late', () async {
      await drain([paid("20.00", "RON 480.00", DateTime(2026, 12, 3, 9))]);
      await drain([paid("30.00", "RON 430.00", DateTime(2026, 12, 3, 18))]);
      expect(await values(), [(430.0, DateTime(2026, 12, 3, 18))]);
      await drain([paid("20.00", "RON 460.00", DateTime(2026, 12, 3, 12), shop: "KIOSK")]);
      expect(await values(), [(430.0, DateTime(2026, 12, 3, 18))]);
    });

    test('takes no second balance from a notification that is posted again', () async {
      await drain([
        paid("20.00", "RON 480.00", DateTime(2026, 12, 3, 9)),
        paid("30.00", "RON 450.00", DateTime(2026, 12, 3, 9, 5)),
      ]);
      ExternalBalance before = (await balances()).single;
      // Within the ten minutes, after them, and on the next day.
      await drain([paid("20.00", "RON 480.00", DateTime(2026, 12, 3, 9, 8))]);
      expect([for (ExternalBalance b in await balances()) b.amount], [450.0]);
      await drain([paid("20.00", "RON 480.00", DateTime(2026, 12, 3, 13))]);
      await drain([paid("20.00", "RON 480.00", DateTime(2026, 12, 4, 13))]);
      expect([for (ExternalBalance b in await balances()) b.amount], [450.0]);
      expect((await balances()).single.externalBalancePk, before.externalBalancePk);
    });

    test('stores none in another currency, for a paused account, or from a text that prints none', () async {
      await drain([
        paid("20.00", "€80.00", DateTime(2026, 12, 3, 9)),
        paid("21.00", null, DateTime(2026, 12, 3, 10)),
      ]);
      expect(await f.db.select(f.db.externalTransactions).get(), hasLength(2));
      expect(await balances(), isEmpty);
      ExternalSource source = (await f.db.externalAccountsDao.getSource(f.notifications.externalSourcePk))!;
      await f.db.externalAccountsDao.updateSource(source.copyWith(paused: true));
      await drain([paid("20.00", "RON 480.00", DateTime(2026, 12, 4, 9))]);
      expect(await balances(), isEmpty);
    });

    test('is what the check compares with, and a reading of the day goes first', () async {
      await f.db.externalAccountsDao.saveReading(
          accountPk: f.accountPk, amount: 500, referenceDate: DateTime(2026, 12, 2, 12));
      await drain([paid("20.00", "RON 480.00", DateTime(2026, 12, 3, 9))]);
      Future<ExternalBalanceType> newest() async {
        BalanceCheckData data = await loadBalanceCheck(f.db, f.account, now: DateTime(2026, 12, 3, 20));
        return BalanceReconciler(data.input, now: data.now).newestBalance()!.type;
      }

      expect(await newest(), ExternalBalanceType.notification);
      await f.db.externalAccountsDao.saveReading(
          accountPk: f.accountPk, amount: 480, referenceDate: DateTime(2026, 12, 3, 19));
      expect(await newest(), ExternalBalanceType.reading);
    });
  });
}

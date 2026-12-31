import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/cashcavalLines.dart';
import 'package:budget/struct/external/completeDays.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/postingDelay.dart' show longestBooking;
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/struct/external/typedRows.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';

// Payments that the bank books days after they were made (docs/features/balance-checks.md §5.6): the user pays a card off in
// three transfers on December 28, the bank books one of them on the 30th and the other two later that day, and the next
// statement lists all three. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const BalanceLineStatus matches = BalanceLineStatus.matches;
  const BalanceLineStatus differs = BalanceLineStatus.differs;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  DateTime dec(int d, [int hour = 0, int minute = 0]) => DateTime(2026, 12, d, hour, minute);

  CashcavalRowInput k(String key, double amount, DateTime date) =>
      CashcavalRowInput(key: key, entryKey: "t:$key", amount: amount, date: date);
  ExternalRowInput x(String key, double amount, DateTime date, {String? link, bool byHand = false}) => ExternalRowInput(
        key: key,
        amount: amount,
        eventDate: date,
        linkKey: link == null ? null : "t:$link",
        statusUnknown: true,
        byHand: byHand,
        timeKnown: date.hour != 0,
      );
  BalanceRowInput balance(String key, double amount, DateTime at) => BalanceRowInput(
      key: key, type: ExternalBalanceType.reading, amount: amount, referenceDate: at, enteredByUser: true);

  BalanceReconciler check({
    required List<BalanceRowInput> balances,
    required List<CashcavalRowInput> cashcaval,
    List<ExternalRowInput> externals = const [],
    CompleteDays complete = CompleteDays.none,
    bool includesPending = true,
    DateTime? now,
  }) =>
      BalanceReconciler(
        BalanceCheckInput(
          shown: ShownBalance(
            mode: ExternalShownBalanceMode.balance,
            appliesTo: defaultOffsetAppliesTo(card: true),
            includesPendingSetting: includesPending,
          ),
          balances: balances,
          cashcaval: cashcaval,
          externals: externals,
          complete: complete,
          hasSource: externals.isNotEmpty,
        ),
        now: now ?? dec(30, 21),
      );
  // Each line: its status, its gap, and what it doesn't have yet.
  List<(BalanceLineStatus, double, double)> linesOf(BalanceReconciler r) => [
        for (BalanceLine line in r.lines.lines)
          (line.status, r.ofMinor(r.minorOf(line.gap)), r.ofMinor(r.minorOf(line.notBookedSum))),
      ];

  // The card owed 5,000.00 on December 26, and four card payments since.
  List<CashcavalRowInput> payments = [
    k("opening", -5000, dec(20)),
    k("fuel", -60.20, dec(27, 10)),
    k("ride", -25.04, dec(29, 14)),
    k("market", -186.79, dec(29, 18)),
  ];
  List<CashcavalRowInput> repaid = [
    k("one", 2500, dec(28, 12)),
    k("two", 1800, dec(28, 12, 1)),
    k("three", 700, dec(28, 12, 2)),
  ];
  // What the notifications told, and what the user typed of the bank's.
  List<ExternalRowInput> told = [
    x("x-fuel", -60.20, dec(27, 10), link: "fuel"),
    x("x-ride", -25.04, dec(29, 14), link: "ride"),
    x("x-market", -186.79, dec(29, 18), link: "market"),
  ];
  List<ExternalRowInput> typed = [
    x("x-one", 2500, dec(28), link: "one", byHand: true),
    x("x-two", 1800, dec(28), link: "two", byHand: true),
    x("x-three", 700, dec(28), link: "three", byHand: true),
  ];
  List<BalanceRowInput> balances = [
    balance("start", -5000, dec(26, 12)),
    // None of the three.
    balance("night", -5060.20, dec(29, 0, 35)),
    // The first one.
    balance("evening", -2772.03, dec(30, 19, 59)),
    // All of them.
    balance("last", -272.03, dec(30, 20, 4)),
  ];

  for (bool byHand in [true, false]) {
    group(byHand ? "typed by hand as the bank's" : "that only Cashcaval has", () {
      BalanceReconciler of(int count, {DateTime? now, List<BalanceRowInput>? list}) => check(
            balances: (list ?? balances).take(count).toList(),
            cashcaval: [...payments, ...repaid],
            externals: !byHand
                ? const []
                : [
                    for (ExternalRowInput t in [...told, ...typed])
                      if (now == null || !t.eventDate.isAfter(now)) t,
                  ],
            now: now,
          );

      test("leave every balance green while the bank books them", () {
        BalanceReconciler r = of(4);
        expect(linesOf(r).skip(1), [(matches, 0, 5000), (matches, 0, 2500), (matches, 0, 0)]);
        expect(r.check().allMatch, true);
        // Each payment counts in the line where it came.
        BalanceLine evening = r.lines.lines[2], last = r.lines.lines[3];
        double moved(BalanceLine line) => line.byCashcaval
            ? line.entries.fold(0, (sum, e) => sum + e.amount)
            : line.rows.fold(0, (sum, x) => sum + x.sumAmount!);
        expect(moved(evening), closeTo(2288.17, 1e-6));
        expect(moved(last), closeTo(2500, 1e-6));
        expect(evening.addedUp, closeTo(evening.balance, 1e-6));
      });

      test("are no difference while they are on their way", () {
        for (var (int count, double late, double account) in [(2, 5000, -60.20), (3, 2500, -272.03)]) {
          BalanceReconciler r = of(count, now: count == 2 ? dec(29, 1) : null);
          BalanceCheck c = r.check();
          expect((c.kind, r.lines.notBooked.fold<double>(0, (sum, e) => sum + e.amount)), (BalanceCheckKind.ok, late));
          expect(c.bank, closeTo(account, 1e-6));
          // The bank's app still shows the balance without them.
          expect(c.expected, closeTo(account - late, 1e-6));
          expect(c.cashcaval, closeTo(account, 1e-6));
        }
      });

      test("are red once they should have come", () {
        List<BalanceRowInput> never = [
          ...balances.take(2),
          balance("still", -5272.03, dec(30, 19)),
          balance("tenth", -5272.03, DateTime(2027, 1, 7, 9)),
          balance("after", -5272.03, DateTime(2027, 1, 8, 9)),
        ];
        BalanceReconciler r = of(5, list: never, now: DateTime(2027, 1, 8, 10));
        expect(linesOf(r).skip(1),
            [(matches, 0, 5000), (matches, 0, 5000), (matches, 0, 5000), (differs, 5000, 0)]);
        expect(r.check().difference, closeTo(-5000, 1e-6));
      });

      test("leave another difference as it is", () {
        // Cashcaval lacks 48.00 since before the repayment.
        List<BalanceRowInput> off = [
          balances.first,
          balance("before", -5108.20, dec(27, 20)),
          balance("night", -5108.20, dec(29, 0, 35)),
        ];
        BalanceReconciler r = of(3, list: off, now: dec(29, 1));
        expect(linesOf(r).skip(1), [(differs, 48, 0), (matches, 0, 5000)]);
        expect(r.check().difference, closeTo(-48, 1e-6));
        // A gap that they don't explain is told whole.
        BalanceReconciler other = of(2, list: [balances.first, balance("night", -5108.20, dec(29, 0, 35))]);
        expect(linesOf(other).last, (differs, 5048, 0));
      });
    });
  }

  // Nobody told of the kiosk, so the bank's transactions don't explain the balance, and Cashcaval's do.
  test("one that the user typed for the bank isn't among the transactions of a line that waits for it", () {
    BalanceReconciler r = check(
      balances: [balance("start", -5000, dec(26, 12)), balance("night", -5012, dec(29, 0, 35))],
      cashcaval: [k("opening", -5000, dec(20)), k("one", 2500, dec(28, 12)), k("kiosk", -12, dec(28, 9))],
      externals: [x("x-one", 2500, dec(28), link: "one", byHand: true)],
    );
    BalanceLine line = r.lines.lines.last;
    expect((line.status, line.byCashcaval, line.notBookedSum), (matches, true, 2500.0));
    expect([for (CashcavalLineEntry e in line.entries) e.entryKey], ["t:kiosk"]);
  });

  test("a payment that the bank reported has its day", () {
    BalanceReconciler r = check(
      balances: balances.take(2).toList(),
      cashcaval: [...payments, ...repaid],
      externals: [
        ...told,
        for (ExternalRowInput t in typed) x(t.key, t.amount!, t.eventDate, link: t.linkKey!.substring(2)),
      ],
      now: dec(29, 1),
    );
    expect(linesOf(r).last, (differs, 5000, 0));
  });

  test("money that goes out is only late where the balance leaves out pending payments", () {
    BalanceReconciler of(bool includesPending) => check(
          balances: [balance("start", 100, dec(26, 12)), balance("next", 100, dec(29, 9))],
          cashcaval: [k("opening", 100, dec(20)), k("shoes", -40, dec(28, 12))],
          includesPending: includesPending,
        );
    expect(linesOf(of(true)).last, (differs, -40, 0));
    expect(linesOf(of(false)).last, (matches, 0, -40));
  });

  test("as few as possible are late, the newest first, and never more than three new ones", () {
    List<CashcavalLineEntry> late(List<double> amounts, double missing) {
      double total = amounts.fold(0, (a, b) => a + b);
      return check(
        balances: [balance("start", 0, dec(26, 12)), balance("next", total - missing, dec(29, 9))],
        cashcaval: [
          k("opening", 0.0, dec(20)),
          for (var (int i, double amount) in amounts.indexed) k("p$i", amount, dec(27, i + 1)),
        ],
      ).lines.last!.notBooked;
    }

    expect(late([30, 10, 20, 30], 30).map((e) => e.entryKey), ["t:p3"]);
    expect(late([10, 20, 40], 30).map((e) => e.entryKey), ["t:p1", "t:p0"]);
    expect(late([1, 2, 4, 8], 15), isEmpty);
  });

  test("a complete source decides without them, once their days are over", () {
    CompleteDays until(int day) => CompleteDays.of([(dec(1), dec(day))]);
    expect(longestBooking, 10);
    BalanceReconciler r = check(
      balances: [balances.first, balance("later", -5272.03, dec(30, 23))],
      cashcaval: [...payments, ...repaid],
      externals: [...told, ...typed],
      complete: until(31),
      now: dec(31, 12),
    );
    expect(linesOf(r).last, (matches, 0, 5000));
    expect(r.lines.last!.byCashcaval, false);
  });

  group("in the database", () {
    late MatchingFixture f;
    late ExternalAccount account;
    setUp(() async {
      f = MatchingFixture();
      await f.setUp(matchFrom: dec(1));
      ExternalAccountsDao dao = f.db.externalAccountsDao;
      await dao.deleteSlate(firstSlateKey(f.accountPk));
      await dao.updateAccount(f.account.copyWith(shownBalanceMode: ExternalShownBalanceMode.balance));
      account = (await dao.getAccount(f.accountPk))!;
      await f.cashcaval("opening", "Opening", -5000, dec(2));
      for (CashcavalRowInput p in payments.skip(1)) {
        await f.cashcaval(p.key, "Shop ${p.key}", p.amount, p.date);
        await f.notify([
          MatchingFixture.row(p.date, p.amount, "SHOP ${p.key.toUpperCase()}", status: ExternalRowStatus.pending)
            ..eventTimeKnown = true,
        ]);
      }
      for (CashcavalRowInput p in repaid) {
        await f.cashcaval(p.key, "Repayment", p.amount, p.date);
        await insertTypedTransaction(
            f.db, account, TypedTransaction(amount: p.amount, date: dec(28), name: "Paid from my other bank"),
            now: dec(28, 13));
      }
      for (BalanceRowInput b in balances) {
        await dao.saveReading(accountPk: f.accountPk, amount: b.amount, referenceDate: b.referenceDate);
      }
      await f.run();
    });
    tearDown(() => f.tearDown());

    List<BalanceLineStatus> statuses(BalanceCheckData data) =>
        [for (BalanceLine line in data.check.lines!.lines.skip(1)) if (line.row.enteredByUser) line.status];

    test("three repayments that the user inserted leave every balance green", () async {
      BalanceCheckData data = await loadBalanceCheck(f.db, account, now: dec(30, 21));
      expect(statuses(data), everyElement(matches));
      expect(data.check.allMatch, true);
      expect([for (BalanceLine line in data.check.lines!.lines.skip(1)) line.notBookedSum], [5000, 2500, 0]);
    });

    // The statement lists them by the day that the bank booked them, or by a day of its own.
    for (bool bookingOnly in [true, false]) {
      test("the statement joins them${bookingOnly ? ", by booking days" : ""}", () async {
        await f.statement([
          for (CashcavalRowInput p in payments.skip(1))
            MatchingFixture.row(DateTime(p.date.year, p.date.month, p.date.day), p.amount, "SHOP ${p.key.toUpperCase()}", booked: dec(p.date.day)),
          for (var (String who, double amount, DateTime day) in [
            ("REPAYMENT", 2500.0, dec(30)),
            ("REPAYMENT", 1800.0, dec(30)),
            ("REPAYMENT", 700.0, dec(30)),
          ])
            bookingOnly
                ? (MatchingFixture.row(day, amount, who, booked: day)..eventDateFromBooking = true)
                : MatchingFixture.row(day, amount, who, booked: day),
        ], dec(1), DateTime(2027, 1, 9));
        await f.run();
        List<ExternalTransaction> all = await f.db.select(f.db.externalTransactions).get();
        expect([for (ExternalTransaction t in all) if (typedOnly(t)) t.amount], isEmpty);
        expect(all.where((t) => t.amount! > 0), hasLength(3));
        AccountLinkState links = await loadLinkState(f.db, account);
        expect(links.links.length, 6);
        // From then on, the bank's days decide, and no payment waits.
        BalanceCheckData data = await loadBalanceCheck(f.db, account, now: DateTime(2027, 1, 9, 12));
        expect(data.check.kind, BalanceCheckKind.ok);
        expect(statuses(data), everyElement(matches));
        expect(data.check.lines!.lines.where((line) => line.notBooked.isNotEmpty), isEmpty);
      });
    }
  });
}

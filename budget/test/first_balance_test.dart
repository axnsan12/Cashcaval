import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/completeDays.dart';
import 'package:budget/struct/external/firstBalance.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/check_input.dart';

// The first balance of an account whose source lists every transaction of the bank's (docs/features/balance-checks.md
// §5.7), on the worked examples of §5.5. Data is invented.
void main() {
  const BalanceLineStatus matches = BalanceLineStatus.matches;
  const BalanceLineStatus differs = BalanceLineStatus.differs;

  DateTime dec(int d, [int hour = 0, int minute = 0]) => DateTime(2026, 12, d, hour, minute);
  DateTime nov(int d, [int hour = 0, int minute = 0]) => DateTime(2026, 11, d, hour, minute);

  ShownBalance plain = ShownBalance(
    mode: ExternalShownBalanceMode.balance,
    appliesTo: defaultOffsetAppliesTo(card: false),
    includesPendingSetting: true,
  );

  CashcavalRowInput k(String key, double amount, DateTime date) =>
      CashcavalRowInput(key: key, entryKey: "t:$key", amount: amount, date: date);
  // A transaction that the bank lists, by default as booked on its day. `told` is one that only a notification told of, and
  // `typed` one that only the user typed.
  ExternalRowInput x(String key, double? amount, DateTime date,
          {String? link,
          String? pair,
          DateTime? booked,
          bool pending = false,
          bool told = false,
          bool typed = false,
          double? estimate,
          List<String> proposed = const []}) =>
      ExternalRowInput(
        key: key,
        amount: amount,
        estimate: estimate,
        eventDate: date,
        linkKey: link == null ? null : "t:$link",
        pairKey: pair,
        proposedKeys: [for (String entry in proposed) "t:$entry"],
        bookingDate: pending || told || typed ? null : booked ?? dayOfTime(date),
        status: pending || told ? ExternalRowStatus.pending : ExternalRowStatus.booked,
        confirmed: !pending && !told && !typed,
        statusUnknown: told || typed,
        byHand: typed,
        timeKnown: date != dayOfTime(date),
      );
  // The bank's own balance for the end of a day.
  BalanceRowInput closing(double amount, DateTime day, {String key = "bank"}) => BalanceRowInput(
      key: key, type: ExternalBalanceType.closingBooked, amount: amount, referenceDate: dayOfTime(day));
  // What the bank's app showed, with the payments that aren't booked yet.
  BalanceRowInput reading(double amount, DateTime at, {String key = "typed"}) => BalanceRowInput(
      key: key, type: ExternalBalanceType.reading, amount: amount, referenceDate: at, enteredByUser: true);

  BalanceCheckData check({
    required List<BalanceRowInput> balances,
    List<ExternalRowInput> externals = const [],
    List<CashcavalRowInput> cashcaval = const [],
    CompleteDays? complete,
    DateTime? now,
  }) =>
      checkDataOf(
        BalanceCheckInput(
          shown: plain,
          balances: balances,
          externals: externals,
          cashcaval: cashcaval,
          complete: complete ?? CompleteDays.of([(DateTime(2026), dec(31))]),
        ),
        now: now ?? dec(31, 12),
      );
  BalanceLine firstOf(BalanceCheckData data) =>
      data.reconciler.lines.lines.firstWhere((line) => !line.row.cleanSlate);
  (BalanceLineStatus, double, int, DateTime?) of(BalanceLine line) =>
      (line.status, line.gap, line.rows.length, line.since);
  // What the sheet shows adds up: the start, the bank's transactions and the sum.
  void addsUp(BalanceLine line) => expect(
      (line.start?.balance ?? 0) + line.rows.fold<double>(0, (sum, x) => sum + line.effectOf(x)),
      closeTo(line.addedUp, 1e-6));

  // The account "Northbank current". The bank had nothing before the salary, and both sides have the same until Dec 14.
  List<ExternalRowInput> bank = [
    x("x1", 2400, nov(2), link: "salary"),
    x("x2", -800, nov(5), link: "rent"),
    x("x3", -120, nov(20), link: "market"),
    x("x4", -80, dec(10), link: "fuel"),
    x("x5", -25.50, dec(18), link: "books"),
  ];
  List<CashcavalRowInput> both = [
    k("salary", 2400, nov(2, 9)),
    k("rent", -800, nov(5, 10)),
    k("market", -120, nov(20, 18)),
    k("fuel", -80, dec(10, 8)),
    k("books", -25.50, dec(18, 17)),
  ];

  group("with a last match", () {
    test("starts there as from a balance, with the bank's transactions alone", () {
      // A dinner that the user typed on Dec 15. The bank never had it.
      BalanceCheckData data = check(
        balances: [closing(1374.50, dec(28))],
        externals: bank,
        cashcaval: [...both, k("dinner", -40, dec(15, 20))],
      );
      BalanceLine line = firstOf(data);
      expect(of(line), (matches, 0.0, 1, endOfDay(dec(14))));
      expect((line.byCashcaval, line.entries.length, line.rows.single.key), (false, 0, "x5"));
      expect((line.start!.agreed, line.start!.balance, line.start!.bank), (true, 1400.0, null));
      addsUp(line);
      // The card and Balance Check have the difference, since the same day.
      expect(data.check.anchor, endOfDay(dec(14)));
      expect(data.check.differenceToExplain, 40);
      expect([for (var c in data.check.explanations.single) c.entryKey], ["t:dinner"]);
      expect(data.check.lines!.differing, isEmpty);
      expect(data.check.transactionsMatch, isTrue);
      expect(data.check.lines!.showsTransactions, isTrue);
      expect(data.check.lines!.transactions, 1374.50);
    });

    test("a transaction that Cashcaval lacks starts it on the day before", () {
      BalanceCheckData data = check(
        balances: [closing(1362, dec(28))],
        externals: [...bank, x("fee", -12.50, dec(1))],
        cashcaval: both,
      );
      BalanceLine line = firstOf(data);
      expect(of(line), (matches, 0.0, 3, endOfDay(nov(30))));
      expect(line.rows.first.key, "fee");
      addsUp(line);
      expect(data.check.anchor, endOfDay(nov(30)));
    });

    test("a payment that the bank books days later doesn't hide it", () {
      // Paid on Dec 10 in Cashcaval and booked on Dec 17, with the mistake of Dec 15 in between.
      BalanceCheckData data = check(
        balances: [closing(1374.50, dec(28))],
        externals: [for (var row in bank) row.key == "x4" ? x("x4", -80, dec(17), link: "fuel") : row],
        cashcaval: [...both, k("dinner", -40, dec(15, 20))],
      );
      BalanceLine line = firstOf(data);
      expect(of(line), (matches, 0.0, 2, endOfDay(dec(14))));
      addsUp(line);
      expect(data.check.anchor, line.since);
    });

    test("a suggested payment counts as the bank's, as on the lines after it", () {
      BalanceCheckData data = check(
        balances: [closing(1374.50, dec(28))],
        externals: [for (var row in bank) row.key == "x4" ? x("x4", -80, dec(17), proposed: ["fuel"]) : row],
        cashcaval: [...both, k("dinner", -40, dec(15, 20))],
      );
      expect(of(firstOf(data)), (matches, 0.0, 2, endOfDay(dec(14))));
    });

    test("amounts at the day's rate match within their tolerance", () {
      // 20.00 EUR are 99.40 at the day's rate. The bank took 100.10 for them.
      BalanceLine line = firstOf(check(
        balances: [closing(1274.40, dec(28))],
        externals: [...bank, x("euro", null, dec(12), estimate: -99.40)],
        cashcaval: [...both, k("euro", -100.10, dec(12, 9)), k("dinner", -40, dec(11, 20))],
      ));
      expect((line.status, line.estimated, line.rows.length, line.since), (matches, true, 2, endOfDay(dec(10))));
      expect(line.gap, closeTo(0.70, 1e-9));
    });

    test("stops at a transaction whose worth nobody knows", () {
      BalanceCheckData data = check(
        balances: [closing(1274.40, dec(28))],
        externals: [...bank, x("yen", null, dec(12))],
        cashcaval: [...both, k("yen", -90, dec(12, 9))],
      );
      BalanceLine line = firstOf(data);
      expect((line.status, line.withoutAmount), (BalanceLineStatus.unchecked, 1));
      expect((line.start!.agreed, line.start!.bank, line.since), (false, null, nov(2)));
      expect(data.check.anchor, isNull);
    });
  });

  group("without a last match", () {
    // The bank had 200.00 when Cashcaval's account began.
    BalanceRowInput balance = closing(1574.50, dec(28));

    test("goes from the first transaction, and says what the bank had before", () {
      BalanceCheckData data = check(balances: [balance], externals: bank, cashcaval: both);
      BalanceLine line = firstOf(data);
      expect(of(line), (differs, -200.0, 5, nov(2)));
      expect((line.start!.agreed, line.start!.balance, line.start!.bank), (false, 0.0, 200.0));
      expect(line.start!.time, endOfDay(nov(1)));
      addsUp(line);
      expect(data.check.anchor, isNull);
      // It differs from what Cashcaval had, and not from the bank's transactions.
      expect(data.check.lines!.differing, isEmpty);
      expect(data.check.transactionsMatch, isTrue);
      // No transaction since then explains what the bank had before, not even one of that amount.
      expect(balanceLineCause(data.reconciler, line, confirmed: (_) => true), isNull);
      // The clean slate that it leads to settles it.
      BalanceCheckData then = check(
        balances: [
          BalanceRowInput(
            key: "slate",
            type: ExternalBalanceType.closingBooked,
            amount: 200,
            referenceDate: slateEndOf(nov(1)),
            enteredByUser: true,
            cleanSlate: true,
          ),
          balance,
        ],
        externals: bank,
        cashcaval: both,
      );
      expect(then.reconciler.slateDifferences()["slate"], 200);
    });

    test("the bank's older transactions count in what it had", () {
      BalanceCheckData data = check(
        balances: [balance],
        externals: [x("old1", 900, DateTime(2026, 8, 3)), x("old2", -650, DateTime(2026, 9, 9)), ...bank],
        cashcaval: both,
      );
      BalanceLine line = firstOf(data);
      expect((line.start!.bank, line.since, line.rows.length), (200.0, nov(2), 5));
      expect(line.gap, -200);
    });

    test("is no statement about days that no source lists", () {
      // The lists begin on Nov 2. A notification told of one more payment before.
      BalanceCheckData data = check(
        balances: [balance],
        externals: [x("told", -30, DateTime(2026, 10, 20), told: true), ...bank],
        cashcaval: both,
        complete: CompleteDays.of([(nov(2), dec(31))]),
      );
      expect((firstOf(data).start!.bank, firstOf(data).since), (200.0, nov(2)));
    });

    test("without anything in Cashcaval, goes from the bank's first transaction", () {
      BalanceCheckData data = check(balances: [balance], externals: bank);
      BalanceLine line = firstOf(data);
      expect(of(line), (differs, -200.0, 5, nov(2)));
      expect(line.start!.bank, 200);
      // An account that began with nothing agrees until its first transaction.
      line = firstOf(check(balances: [closing(1374.50, dec(28))], externals: bank));
      expect(of(line), (matches, 0.0, 5, endOfDay(nov(1))));
      // And one without any transaction has no start.
      line = firstOf(check(balances: [balance]));
      expect((line.status, line.gap, line.start, line.since, line.listed), (differs, -1574.5, null, null, true));
    });
  });

  group("that matches", () {
    test("goes from the first transaction", () {
      BalanceCheckData data = check(balances: [closing(1374.50, dec(28))], externals: bank, cashcaval: both);
      BalanceLine line = firstOf(data);
      expect(of(line), (matches, 0.0, 5, nov(2)));
      expect((line.start!.balance, line.start!.bank), (0.0, null));
      expect(data.check.anchor, isNull);
      expect(data.check.allMatch, isTrue);
      expect(data.check.lines!.showsTransactions, isTrue);
    });

    test("starts from what the bank had, also when Cashcaval had something else then", () {
      // Cashcaval got the 200.00 later, as a correction.
      BalanceLine line = firstOf(check(
        balances: [closing(1574.50, dec(28))],
        externals: bank,
        cashcaval: [...both, k("found", 200, dec(20, 9))],
      ));
      expect(of(line), (matches, 0.0, 5, nov(2)));
      expect((line.start!.balance, line.start!.bank), (200.0, null));
      addsUp(line);
    });

    test("what comes after it doesn't change it", () {
      BalanceCheckData data = check(
        balances: [closing(1374.50, dec(28))],
        externals: [...bank, x("x6", -60, dec(30), link: "shoes")],
        // Typed for a day before the balance. The bank says when the money moved.
        cashcaval: [...both, k("shoes", -60, dec(27, 12)), k("wrong", -5, dec(30, 9))],
        now: dec(31, 23),
      );
      expect(firstOf(data).status, matches);
      expect(data.check.kind, BalanceCheckKind.timing);
    });

    test("is the last match of what comes after it", () {
      BalanceCheckData data = check(
        balances: [closing(1374.50, dec(20))],
        externals: [...bank, x("fee", -12.50, dec(23))],
        cashcaval: both,
      );
      expect(firstOf(data).status, matches);
      expect(data.check.kind, BalanceCheckKind.difference);
      expect(data.check.anchor, endOfDay(dec(20)));
    });
  });

  group("payments on their way", () {
    test("one that the bank lists as pending isn't in a booked balance", () {
      BalanceCheckData of(BalanceRowInput balance) => check(
            balances: [balance],
            externals: [...bank, x("taxi", -31, dec(27), link: "taxi", pending: true)],
            cashcaval: [...both, k("taxi", -31, dec(27, 22))],
          );
      expect(firstOf(of(closing(1374.50, dec(28)))).status, matches);
      // What the app shows has it.
      expect(firstOf(of(reading(1343.50, dec(28, 20)))).status, matches);
      expect(firstOf(of(reading(1374.50, dec(28, 20)))).gap, -31);
    });

    // A repayment of 500.00 on Dec 24 that the bank hasn't booked by Dec 28.
    CashcavalRowInput repayment = k("repayment", 500, dec(24, 12));

    test("one that the user typed as the bank's waits", () {
      BalanceCheckData of(BalanceRowInput balance) => check(
            balances: [balance],
            externals: [...bank, x("sent", 500, dec(24), link: "repayment", typed: true)],
            cashcaval: [...both, repayment],
          );
      // A balance of booked payments leaves it out by itself.
      BalanceLine booked = firstOf(of(closing(1374.50, dec(28))));
      expect((booked.status, booked.notBooked.length), (matches, 0));
      BalanceCheckData data = of(reading(1374.50, dec(28, 20)));
      BalanceLine line = firstOf(data);
      expect((line.status, line.notBookedSum, line.rows.length, line.since), (matches, 500.0, 0, endOfDay(dec(23))));
      expect((data.check.kind, data.check.lines!.notBookedSum), (BalanceCheckKind.ok, 500.0));
    });

    test("one that only Cashcaval has is a difference, as on the card after the next balance", () {
      BalanceCheckData of(List<BalanceRowInput> balances) =>
          check(balances: balances, externals: bank, cashcaval: [...both, repayment]);
      BalanceCheckData first = of([closing(1374.50, dec(28))]);
      BalanceLine line = firstOf(first);
      expect((line.status, line.gap, line.rows.length, line.since), (matches, 0.0, 0, endOfDay(dec(23))));
      BalanceCheckData next = of([closing(1374.50, dec(28)), closing(1374.50, dec(30), key: "next")]);
      for (BalanceCheckData data in [first, next]) {
        expect((data.check.kind, data.check.differenceToExplain), (BalanceCheckKind.difference, -500));
        expect(data.check.anchor, endOfDay(dec(23)));
      }
    });

    test("one that never came doesn't hide the last match, nor what the bank had", () {
      // Typed for Nov 24, and still not at the bank more than a month later.
      List<ExternalRowInput> externals = [...bank, x("sent", 500, nov(24), link: "never", typed: true)];
      List<CashcavalRowInput> cashcaval = [...both, k("never", 500, nov(24, 12))];
      BalanceCheckData data = check(balances: [closing(1374.50, dec(28))], externals: externals, cashcaval: cashcaval);
      BalanceLine line = firstOf(data);
      expect(of(line), (differs, 500.0, 3, endOfDay(nov(23))));
      // The line is off by it, as a later one is.
      BalanceLineCause cause = balanceLineCause(data.reconciler, line, confirmed: (key) => key != "sent")!;
      expect((cause.kind, cause.row!.key), (BalanceLineCauseKind.extraRow, "sent"));
      line = firstOf(check(balances: [closing(1574.50, dec(28))], externals: externals, cashcaval: cashcaval));
      expect((line.start!.agreed, line.start!.bank), (false, 200.0));
    });

    test("one too new for the bank's list leaves open what the bank had", () {
      BalanceLine line = firstOf(check(
        balances: [reading(1524.50, dec(28, 20))],
        externals: [...bank, x("told", -50, dec(27), told: true, link: "told")],
        cashcaval: [...both, k("told", -50, dec(27, 9))],
      ));
      // Whether the app's balance had it already decides between 200.00 and 150.00.
      expect((line.start!.agreed, line.start!.bank), (false, null));
    });

    test("a payment that a refund cancels out counts on both sides", () {
      BalanceCheckData data = check(
        balances: [closing(1374.50 - 35, dec(28))],
        externals: [
          ...bank,
          x("shoes", -35, dec(16), pair: "back"),
          x("back", 35, dec(30), pair: "shoes"),
          x("hat", -15, nov(25), pair: "hatback"),
          x("hatback", 15, dec(12), pair: "hat"),
        ],
        cashcaval: [...both, k("dinner", -40, dec(5, 20))],
      );
      BalanceLine line = firstOf(data);
      expect(of(line), (matches, 0.0, 4, endOfDay(dec(4))));
      addsUp(line);
    });
  });

  test("a bank transaction too new to be in Cashcaval is on the line, and the card waits for it", () {
    BalanceCheckData data = check(
      balances: [closing(1365, dec(30))],
      externals: [...bank, x("cafe", -9.50, dec(30))],
      cashcaval: both,
    );
    expect(data.check.kind, BalanceCheckKind.timing);
    expect(of(firstOf(data)), (matches, 0.0, 1, endOfDay(dec(29))));
    expect(firstOf(data).rows.single.key, "cafe");
  });

  group("after a clean slate without a balance", () {
    test("starts at the clean slate at the latest", () {
      // Cashcaval was off by 60.00 before Nov 14, and nobody asked for a check of that time.
      BalanceCheckData data = check(
        balances: [startOn(nov(14)), closing(1374.50, dec(28))],
        externals: bank,
        cashcaval: [...both, k("odd", 60, DateTime(2026, 10, 1, 9))],
      );
      BalanceLine line = firstOf(data);
      expect(data.reconciler.lines.slate!.balance, 1600);
      expect(of(line), (differs, 60.0, 3, nov(14)));
      expect((line.start!.agreed, line.start!.balance, line.start!.bank), (false, 1660.0, 1600.0));
      addsUp(line);
      expect(data.check.anchor, isNull);
    });

    test("the start counts as a last match", () {
      BalanceCheckData data = check(
        balances: [startOn(nov(14)), closing(1374.50, dec(28))],
        externals: bank,
        cashcaval: [...both, k("odd", 60, nov(14, 9))],
      );
      expect(of(firstOf(data)), (matches, 0.0, 3, endOfDay(nov(13))));
      expect(firstOf(data).start!.balance, 1600);
      expect(data.check.anchor, endOfDay(nov(13)));
    });

    test("later days come first", () {
      BalanceCheckData data = check(
        balances: [startOn(nov(14)), closing(1374.50, dec(28))],
        externals: bank,
        cashcaval: [...both, k("dinner", -40, dec(15, 20))],
      );
      expect(of(firstOf(data)), (matches, 0.0, 1, endOfDay(dec(14))));
    });

    test("only the days since then have to be complete", () {
      BalanceLine line = firstOf(check(
        balances: [startOn(nov(14)), closing(1374.50, dec(28))],
        externals: bank,
        cashcaval: [...both, k("odd", 60, DateTime(2026, 10, 1, 9))],
        complete: CompleteDays.of([(nov(14), dec(31))]),
      ));
      expect((line.listed, line.since), (true, nov(14)));
      line = firstOf(check(
        balances: [startOn(nov(14)), closing(1374.50, dec(28))],
        externals: bank,
        cashcaval: [...both, k("odd", 60, DateTime(2026, 10, 1, 9))],
        complete: CompleteDays.of([(nov(15), dec(31))]),
      ));
      // As without a complete source: from Cashcaval's first transaction on.
      expect((line.listed, line.byCashcaval, line.start, line.since), (false, true, null, DateTime(2026, 10, 1, 9)));
    });
  });

  group("with later balances", () {
    test("the card's last match is never at odds with the first line", () {
      // Off by 40.00 since Dec 15.
      BalanceCheckData data = check(
        balances: [closing(1400, dec(17)), closing(1374.50, dec(28), key: "next")],
        externals: bank,
        cashcaval: [...both, k("dinner", -40, dec(15, 20))],
      );
      List<BalanceLine> lines = data.reconciler.lines.lines;
      expect(of(lines.first), (matches, 0.0, 0, endOfDay(dec(14))));
      expect((lines.last.status, lines.last.byCashcaval, lines.last.previous?.row.key), (matches, false, "bank"));
      expect(data.check.anchor, endOfDay(dec(14)));
    });

    test("a match after the first balance stays the last one", () {
      // The mistake of Dec 15 is gone by Dec 20, and another one comes on Dec 26.
      BalanceCheckData data = check(
        balances: [closing(1400, dec(17)), closing(1374.50, dec(28), key: "next")],
        externals: bank,
        cashcaval: [...both, k("a", -40, dec(15, 20)), k("b", 40, dec(20, 9)), k("c", -7, dec(26, 9))],
      );
      expect(firstOf(data).since, endOfDay(dec(14)));
      expect(data.check.anchor, endOfDay(dec(25)));
    });
  });

  // Compares the walk with one that works every day out from the start, on accounts with linked, suggested, cancelled and
  // missing transactions, and checks that the line and the card say the same.
  test("on random accounts, the start is the last day of agreement and the card says the same", () {
    Random random = Random(23);
    int agreed = 0, never = 0, same = 0, compared = 0;
    for (int round = 0; round < 400; round++) {
      double money() => (1 + random.nextInt(6)) * 5.0 * (random.nextBool() ? 1 : -1);
      DateTime day() => nov(1 + random.nextInt(55), random.nextInt(24), random.nextInt(60));
      double cents(double amount) => (amount * 100).round() / 100;
      BalanceRowInput? slate = random.nextInt(3) == 0 ? startOn(nov(5 + random.nextInt(30))) : null;
      DateTime at = dayOfTime(nov(35 + random.nextInt(20)));
      bool booked = random.nextBool();
      List<CashcavalRowInput> cashcaval = [];
      List<ExternalRowInput> externals = [];
      double amount = random.nextInt(4) == 0 ? 15 : 0;
      for (int i = 0; i < 18; i++) {
        DateTime on = day();
        double sum = money();
        int kind = random.nextInt(12);
        DateTime posted = addDays(dayOfTime(on), random.nextInt(4));
        if (kind == 0) {
          cashcaval.add(k("k$i", sum, on));
          continue;
        }
        if (kind == 1) {
          DateTime back = addDays(dayOfTime(on), 1 + random.nextInt(20));
          externals.add(x("x$i", sum, dayOfTime(on), pair: "y$i"));
          externals.add(x("y$i", -sum, back, pair: "x$i"));
          if (!dayOfTime(on).isAfter(at)) amount += sum;
          if (!back.isAfter(at)) amount -= sum;
          continue;
        }
        if (kind > 2) cashcaval.add(k("k$i", kind == 3 ? sum + 5 : sum, on));
        externals.add(x("x$i", sum, dayOfTime(on),
            booked: posted, link: kind > 4 ? "k$i" : null, proposed: [if (kind == 4) "k$i"]));
        if (!(booked ? posted : dayOfTime(on)).isAfter(at)) amount += sum;
      }
      BalanceRowInput balance = booked
          ? closing(cents(amount), at)
          : BalanceRowInput(
              key: "bank", type: ExternalBalanceType.interimAvailable, amount: cents(amount), referenceDate: at);
      BalanceCheckData data = check(
        balances: [?slate, balance],
        externals: externals,
        cashcaval: cashcaval,
        now: addDays(at, 1).subtract(const Duration(seconds: 1)),
      );
      BalanceReconciler r = data.reconciler;
      BalanceLine line = firstOf(data);
      String reason = "round $round";
      Set<String> held = {
        for (ExternalRowInput row in r.bankLines.lines.last.rows) row.key,
        ...r.bankLines.beforeSlate,
      };
      // Both sides at the end of a day, each worked out by itself: what the bank had, and what Cashcaval had.
      (double, double) sidesOn(DateTime d) {
        Set<String> then = {
          for (ExternalRowInput row in externals)
            if (held.contains(row.key) && (d == at || !r.postedIn(balance, row).isAfter(endOfDay(d)))) row.key,
        };
        return (
          externals.fold(
              balance.amount, (sum, row) => held.contains(row.key) && !then.contains(row.key) ? sum - row.amount! : sum),
          r
              .entriesBetween(null, closing(0, d), r.externalsOf(then), heldByFrom: const {}, heldByTo: then)
              .fold(0, (sum, e) => sum + e.amount),
        );
      }

      double now = sidesOn(at).$2;
      expect((line.listed, line.byCashcaval, line.entries.length), (true, false, 0), reason: reason);
      expect(line.cashcaval, closeTo(now, 1e-6), reason: reason);
      addsUp(line);
      if ((now - balance.amount).abs() < 0.001) {
        same++;
        expect(line.status, matches, reason: reason);
        continue;
      }
      DateTime first = [
        for (CashcavalRowInput entry in cashcaval) dayOfTime(entry.date),
        for (ExternalRowInput row in externals) dayOfTime(row.eventDate),
      ].reduce((a, b) => a.isBefore(b) ? a : b);
      DateTime? match;
      DateTime stop = slate == null ? addDays(first, -1) : slate.time;
      for (DateTime d = addDays(at, -1); match == null && !d.isBefore(stop); d = addDays(d, -1)) {
        var (double bank, double cashcaval) = sidesOn(d);
        if ((bank - cashcaval).abs() < 0.001) match = endOfDay(d);
      }
      FirstStart start = line.start!;
      // Before Cashcaval's first transaction, an agreement would only say that the bank had nothing.
      if (match != null && (start.agreed || slate != null)) {
        agreed++;
        expect((start.agreed, start.time), (true, match), reason: reason);
      } else {
        never++;
        if (match != null) expect(start.time.isAfter(match), isTrue, reason: reason);
      }
      if (start.agreed) {
        expect((line.status, line.gap), (matches, 0.0), reason: reason);
      } else {
        expect(line.status, differs, reason: reason);
        expect(line.gap, closeTo(start.balance - start.bank!, 1e-6), reason: reason);
        if (slate == null) expect((start.bank!, start.balance), sidesOn(dayOfTime(start.time)), reason: reason);
      }
      if (data.check.kind != BalanceCheckKind.difference) continue;
      compared++;
      expect(data.check.anchor, start.agreed ? start.time : isNull, reason: reason);
      if (data.check.rowsSince == 0) {
        expect(data.check.difference, closeTo(balance.amount - now, 1e-6), reason: reason);
      }
    }
    expect(agreed, greaterThan(150));
    expect(never, greaterThan(20));
    expect(same, greaterThan(20));
    expect(compared, greaterThan(150));
  });
}

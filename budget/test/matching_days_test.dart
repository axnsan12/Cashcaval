import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/completeDays.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/check_input.dart';

// The days at the end of which Cashcaval has the bank's balance (docs/features/external-accounts.md §7.9.10). Data is
// invented.
void main() {
  DateTime dec(int d, [int hour = 0, int minute = 0]) => DateTime(2026, 12, d, hour, minute);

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
          bool told = false,
          bool typed = false,
          ExternalRowStatus? status,
          double? estimate}) =>
      ExternalRowInput(
        key: key,
        amount: amount,
        estimate: estimate,
        eventDate: date,
        linkKey: link == null ? null : "t:$link",
        pairKey: pair,
        bookingDate: told || typed ? null : booked ?? dayOfTime(date),
        status: status ?? (told ? ExternalRowStatus.pending : ExternalRowStatus.booked),
        confirmed: !told && !typed,
        statusUnknown: told || typed,
        byHand: typed,
        timeKnown: date != dayOfTime(date),
      );
  BalanceRowInput closing(double amount, DateTime day, {String? key}) => BalanceRowInput(
      key: key ?? "bank-${day.day}",
      type: ExternalBalanceType.closingBooked,
      amount: amount,
      referenceDate: dayOfTime(day));
  BalanceRowInput reading(double amount, DateTime at, {String? key}) => BalanceRowInput(
      key: key ?? "typed-${at.day}",
      type: ExternalBalanceType.reading,
      amount: amount,
      referenceDate: at,
      enteredByUser: true);
  BalanceRowInput slate(double amount, DateTime at,
          {ExternalBalanceType type = ExternalBalanceType.closingBooked, String key = "slate"}) =>
      BalanceRowInput(
          key: key, type: type, amount: amount, referenceDate: at, enteredByUser: true, cleanSlate: true);

  CompleteDays all = CompleteDays.of([(DateTime(2026), dec(31))]);

  BalanceCheckInput input({
    List<BalanceRowInput> balances = const [],
    List<ExternalRowInput> externals = const [],
    List<CashcavalRowInput> cashcaval = const [],
    CompleteDays? complete,
  }) =>
      BalanceCheckInput(
        shown: plain,
        balances: balances,
        externals: externals,
        cashcaval: cashcaval,
        complete: complete ?? all,
      );

  // The days of December that match, up to the one of `now`.
  List<int> daysOf(BalanceCheckInput input, {DateTime? now}) {
    MatchesOn matches = checkDataOf(input, now: now ?? dec(20, 12)).reconciler.matchingDays.matches;
    return [
      for (int day = 1; day <= 31; day++)
        if (matches(dec(day))) day,
    ];
  }

  List<int> range(int from, int to) => [for (int day = from; day <= to; day++) day];

  // A salary, and two payments that both sides have.
  List<ExternalRowInput> bank = [
    x("x1", 1000, dec(2), link: "salary"),
    x("x2", -100, dec(5), link: "market"),
    x("x3", -50, dec(12), link: "fuel"),
  ];
  List<CashcavalRowInput> both = [
    k("salary", 1000, dec(2, 9)),
    k("market", -100, dec(5, 18)),
    k("fuel", -50, dec(12, 8)),
  ];

  group("without a clean slate", () {
    test("every day since Cashcaval's first transaction can match, but not today", () {
      expect(daysOf(input(balances: [closing(850, dec(15))], externals: bank, cashcaval: both)), range(2, 19));
    });

    test("a transaction that the bank never had ends the days that match", () {
      expect(
        daysOf(input(
          balances: [closing(850, dec(15))],
          externals: bank,
          cashcaval: [...both, k("dinner", -40, dec(8, 20))],
        )),
        range(2, 7),
      );
    });

    test("a transaction that Cashcaval lacks does the same", () {
      expect(
        daysOf(input(
          balances: [closing(843, dec(15))],
          externals: [...bank, x("fee", -7, dec(9))],
          cashcaval: both,
        )),
        range(2, 8),
      );
    });

    test("two mistakes that cancel each other out leave the days between them", () {
      expect(
        daysOf(input(
          balances: [closing(850, dec(15))],
          externals: bank,
          cashcaval: [...both, k("dinner", -40, dec(8, 20)), k("back", 40, dec(10, 9))],
        )),
        [...range(2, 7), ...range(10, 19)],
      );
    });

    test("no day matches without a balance, or while the balances differ throughout", () {
      expect(daysOf(input(externals: bank, cashcaval: both)), isEmpty);
      expect(daysOf(input(balances: [closing(900, dec(15))], externals: bank, cashcaval: both)), isEmpty);
      expect(daysOf(input(balances: [startOn(dec(3))], externals: bank, cashcaval: both)), isEmpty);
      expect(daysOf(input()), isEmpty);
    });

    test("no day matches before Cashcaval's first transaction", () {
      expect(daysOf(input(balances: [closing(0, dec(15))], externals: [x("a", 5, dec(3)), x("b", -5, dec(4))])),
          isEmpty);
    });
  });

  group("with a clean slate", () {
    test("the days after its own can match", () {
      expect(
        daysOf(input(balances: [slate(900, slateEndOf(dec(6)))], externals: bank, cashcaval: both)),
        range(7, 19),
      );
      // Also when it stands in the middle of its day.
      expect(
        daysOf(input(balances: [slate(900, dec(6, 9, 30))], externals: bank, cashcaval: both)),
        range(7, 19),
      );
    });

    test("one with a correction counts with it", () {
      expect(
        daysOf(input(
          balances: [slate(950, slateEndOf(dec(6))), closing(900, dec(15))],
          externals: bank,
          cashcaval: [
            ...both,
            CashcavalRowInput(
                key: "correction-slate", entryKey: "t:correction-slate", amount: 50, date: slateEndOf(dec(6))),
          ],
        )),
        range(7, 19),
      );
    });

    test("one that is as in Cashcaval holds an entry that the bank lists later", () {
      expect(
        daysOf(input(
          balances: [slate(0, slateEndOf(dec(11)), type: ExternalBalanceType.cashcaval)],
          externals: [bank[0], bank[1], x("x3", -50, dec(13), link: "fuel")],
          cashcaval: [both[0], both[1], k("fuel", -50, dec(11, 8))],
        )),
        range(12, 19),
      );
    });

    test("a start without a balance needs a balance after it", () {
      expect(
        daysOf(input(
            balances: [startOn(dec(4)), closing(850, dec(15))], externals: bank, cashcaval: both)),
        range(5, 19),
      );
    });
  });

  test("a pair moves both sides on the bank's day", () {
    // The user entered the fuel three days before the bank had it.
    expect(
      daysOf(input(
        balances: [closing(850, dec(15))],
        externals: bank,
        cashcaval: [both[0], both[1], k("fuel", -50, dec(9, 8))],
      )),
      range(2, 19),
    );
  });

  test("a payment that only the bank has counts from the day that the list has it under", () {
    // Booked two days later. A clean slate on Dec 9 or 10 would hold it by its date.
    expect(
      daysOf(input(
        balances: [closing(843, dec(15))],
        externals: [...bank, x("fee", -7, dec(9), booked: dec(11))],
        cashcaval: both,
      )),
      range(2, 8),
    );
  });

  test("a payment that a refund cancels out moves both sides", () {
    expect(
      daysOf(input(
        balances: [closing(850, dec(15))],
        externals: [...bank, x("out", -30, dec(7), pair: "in"), x("in", 30, dec(10), pair: "out")],
        cashcaval: both,
      )),
      range(2, 19),
    );
  });

  test("the days go no further back than a payment whose worth isn't known", () {
    expect(
      daysOf(input(
        balances: [closing(840, dec(15))],
        externals: [...bank, x("abroad", null, dec(8))],
        cashcaval: [...both, k("taxi", -10, dec(8, 9))],
      )),
      range(8, 19),
    );
  });

  test("an estimated amount may be a little off", () {
    expect(
      daysOf(input(
        balances: [closing(748, dec(15))],
        externals: [...bank, x("abroad", null, dec(8), estimate: -100)],
        cashcaval: [...both, k("hotel", -102, dec(8, 9))],
      )),
      range(2, 19),
    );
  });

  test("a voided transaction moves nothing", () {
    expect(
      daysOf(input(
        balances: [closing(850, dec(15))],
        externals: [...bank, x("void", -30, dec(7), status: ExternalRowStatus.voided)],
        cashcaval: both,
      )),
      range(2, 19),
    );
  });

  group("between several balances", () {
    test("a day goes by the balance after it", () {
      // The reading of Dec 10 was mistyped. The next one is right, so the days since are too, and the ones between the two
      // balances before it aren't confirmed by the one that follows them.
      BalanceCheckInput mistyped = input(
        balances: [closing(900, dec(5)), reading(800, dec(10, 12)), closing(850, dec(15))],
        externals: bank,
        cashcaval: both,
      );
      expect(daysOf(mistyped), [...range(2, 5), ...range(11, 19)]);
    });

    test("a balance that differs from Cashcaval has no flag on its day, whatever its line says", () {
      BalanceCheckInput off = input(
        balances: [closing(900, dec(5)), closing(890, dec(10)), closing(840, dec(15))],
        externals: [...bank, x("fee", -10, dec(9))],
        cashcaval: both,
      );
      BalanceReconciler reconciler = checkDataOf(off, now: dec(20)).reconciler;
      expect([for (BalanceLine line in reconciler.lines.lines.skip(1)) line.status],
          [BalanceLineStatus.matches, BalanceLineStatus.matches]);
      expect(daysOf(off), range(2, 8));
    });

    test("the day of a red line matches when Cashcaval has the balance and the bank's list lacks a payment", () {
      BalanceCheckInput lacks = input(
        balances: [closing(900, dec(5)), closing(890, dec(10))],
        externals: bank.take(2).toList(),
        cashcaval: [both[0], both[1], k("fee", -10, dec(8, 9))],
      );
      expect(checkDataOf(lacks, now: dec(20)).reconciler.lines.lines.last.status, BalanceLineStatus.differs);
      expect(daysOf(lacks), [2, 3, 4, 5, ...range(8, 19)]);
    });

    test("on the day of a balance, what came later that day counts", () {
      BalanceCheckInput later = input(
        balances: [reading(900, dec(12, 7))],
        externals: bank,
        cashcaval: both.take(2).toList(),
      );
      // The bank gave no time, so only Cashcaval's entry tells that the balance doesn't have it.
      expect(daysOf(later.copyWith(cashcaval: both)), range(2, 19));
      BalanceCheckInput timed = later.copyWith(externals: [bank[0], bank[1], x("x3", -50, dec(12, 8), link: "fuel")]);
      expect(daysOf(timed), range(2, 11));
      expect(daysOf(timed.copyWith(cashcaval: both)), range(2, 19));
    });
  });

  group("where no source lists everything", () {
    // A repayment that no notification told of.
    List<ExternalRowInput> told = [
      x("x2", -100, dec(5, 18), link: "market", told: true),
      x("x3", -50, dec(12, 8), link: "fuel", told: true),
    ];
    List<CashcavalRowInput> kept = [...both, k("repaid", 300, dec(9, 10))];

    test("an entry without a bank transaction contradicts nothing", () {
      expect(
        daysOf(input(
          balances: [reading(1150, dec(15, 9))],
          externals: told,
          cashcaval: kept,
          complete: CompleteDays.none,
        )),
        range(2, 19),
      );
      // A source that lists every day would have it.
      expect(
        daysOf(input(balances: [reading(1150, dec(15, 9))], externals: told, cashcaval: kept)),
        range(9, 19),
      );
    });

    test("a balance that differs still rules the days out", () {
      expect(
        daysOf(input(
          balances: [reading(1000, dec(4, 9)), reading(1100, dec(15, 9))],
          externals: told,
          cashcaval: kept,
          complete: CompleteDays.none,
        )),
        [2, 3, 4],
      );
    });

    test("after the last balance, only the bank's transactions count", () {
      BalanceCheckInput open = input(
        balances: [reading(900, dec(6, 9))],
        externals: [...told, x("new", -20, dec(14, 9), told: true)],
        cashcaval: both,
        complete: CompleteDays.none,
      );
      expect(daysOf(open), range(2, 13));
      // Nothing says yet that the bank has the repayment, until the next balance does.
      expect(daysOf(open.copyWith(cashcaval: kept)), range(2, 8));
      expect(
        daysOf(open.copyWith(cashcaval: kept, balances: [reading(900, dec(6, 9)), reading(1150, dec(13, 9))])),
        range(2, 13),
      );
    });

    test("an entry later on the day of a balance needs the next balance", () {
      BalanceCheckInput sameDay = input(
        balances: [reading(900, dec(9, 7))],
        externals: told,
        cashcaval: kept,
        complete: CompleteDays.none,
      );
      expect(daysOf(sameDay), range(2, 8));
      expect(daysOf(sameDay.copyWith(balances: [reading(900, dec(9, 7)), reading(1150, dec(13, 9))])), range(2, 19));
    });
  });

  test("a transaction that only a notification told of may not be in the balance after it", () {
    // The bank's list doesn't have it, and the balance doesn't either.
    expect(
      daysOf(input(
        balances: [closing(850, dec(15))],
        externals: [...bank, x("ghost", -12, dec(8, 9), told: true)],
        cashcaval: both,
      )),
      range(2, 19),
    );
  });

  test("while a balance waits for a payment that the bank books later, its day doesn't match", () {
    BalanceCheckInput waiting = input(
      balances: [reading(850, dec(15, 9))],
      externals: [
        x("x2", -100, dec(5, 18), link: "market", told: true),
        x("x3", -50, dec(12, 8), link: "fuel", told: true),
      ],
      cashcaval: [...both, k("transfer", 500, dec(14, 10))],
      complete: CompleteDays.none,
    );
    BalanceLine line = checkDataOf(waiting, now: dec(20)).reconciler.lines.lines.single;
    expect((line.status, line.notBookedSum), (BalanceLineStatus.matches, 500.0));
    expect(daysOf(waiting), range(2, 13));
  });

  // Random accounts whose truth is known: payments that both sides have, with up to three days in between, that Cashcaval
  // lacks, or that the bank never had. No two sets of amounts have the same sum.
  test("the days are those on which both sides truly agree", () {
    int matched = 0;
    int not = 0;
    for (int seed = 0; seed < 400; seed++) {
      Random random = Random(seed);
      bool complete = random.nextInt(3) > 0;
      List<CashcavalRowInput> cashcaval = [k("open", 5000, dec(1, 8))];
      List<ExternalRowInput> externals = [x("x-open", 5000, dec(1, 8), link: "open")];
      List<(DateTime, double)> money = [(dec(1, 8), 5000)];
      // When each payment happened that only one side has.
      List<DateTime> alone = [];
      for (int i = 0; i < 9; i++) {
        DateTime at = dec(2 + random.nextInt(24), 8 + random.nextInt(12));
        double amount = -(1 << i) - random.nextInt(2) / 100;
        int kind = random.nextInt(16);
        bool inCashcaval = kind != 0;
        bool atBank = kind != 1;
        if (!inCashcaval || !atBank) alone.add(at);
        if (inCashcaval) {
          DateTime entered = kind < 8 && atBank ? at.subtract(Duration(days: random.nextInt(4))) : at;
          cashcaval.add(k("e$i", amount, entered.isBefore(dec(2)) ? dec(2, 7) : entered));
        }
        if (atBank) {
          money.add((at, amount));
          // A source that doesn't list everything leaves some out.
          if (complete || random.nextInt(3) > 0) {
            externals.add(x("x$i", amount, at, link: inCashcaval ? "e$i" : null));
          }
        }
      }
      double had(DateTime at) => money.fold(0, (sum, m) => m.$1.isAfter(at) ? sum : sum + m.$2);
      Set<int> read = {5 + random.nextInt(5), 12 + random.nextInt(6), 20 + random.nextInt(6)};
      int mistyped = random.nextInt(4) == 0 ? read.elementAt(random.nextInt(3)) : 0;
      BalanceCheckInput account = input(
        balances: [
          for (int day in read)
            reading(had(dec(day, 12)) + (day == mistyped ? 0.55 : 0), dec(day, 12)),
        ],
        externals: externals,
        cashcaval: cashcaval,
        complete: complete ? all : CompleteDays.none,
      );
      MatchesOn matches = checkDataOf(account, now: dec(28, 12)).reconciler.matchingDays.matches;
      for (int day = 2; day < 28; day++) {
        bool agree = alone.every((at) => at.day > day);
        bool flag = matches(dec(day));
        // The balance that the day goes by.
        int by = read.where((d) => d >= day).firstOrNull ?? read.last;
        String reason = "seed $seed, complete $complete, Dec $day";
        if (complete) {
          expect(flag, agree && by != mistyped, reason: reason);
        } else {
          // What nobody knows of can hide a match, but never makes one.
          expect(flag && (!agree || by == mistyped), false, reason: reason);
        }
        flag ? matched++ : not++;
      }
    }
    expect((matched > 1000, not > 1000), (true, true), reason: "$matched matched, $not didn't");
  });

  test("a clean slate on such a day leaves the balance after it right", () {
    BalanceCheckInput account = input(
      balances: [closing(850, dec(15))],
      externals: [...bank.take(2), x("x3", -50, dec(12), link: "fuel")],
      cashcaval: [both[0], both[1], k("fuel", -50, dec(9, 8))],
    );
    for (int day in daysOf(account)) {
      if (day >= 15) continue;
      BalanceRowInput tried = slate(0, slateEndOf(dec(day)), type: ExternalBalanceType.cashcaval);
      BalanceLines then =
          checkDataOf(account.copyWith(balances: [...account.balances, tried]), now: dec(20)).reconciler.lines;
      expect(then.lines.last.status, BalanceLineStatus.matches, reason: "Dec $day");
    }
  });
}

typedef MatchesOn = bool Function(DateTime day);

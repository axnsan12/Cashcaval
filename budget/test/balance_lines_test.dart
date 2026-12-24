import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:flutter_test/flutter_test.dart';

// The balance lines and the sums of the balance card (docs/features/external-accounts.md §7.9), on the
// worked examples of §7.9.8. Match from lies before the first balance, which stands for the clean slate
// of the examples. Data is invented.
void main() {
  // Northbank card: available credit, with a limit of 3,000.00 and, from Mar 1 on, of 5,000.00.
  ShownBalance northbank({bool withMarchLimit = true, bool includesPending = true}) => ShownBalance(
        mode: ExternalShownBalanceMode.availableCredit,
        appliesTo: cardOffsetAppliesTo,
        includesPendingSetting: includesPending,
        offsets: [
          BalanceOffsetInput(DateTime(2025, 6, 1), 3000),
          if (withMarchLimit) BalanceOffsetInput(DateTime(2026, 3, 1), 5000),
        ],
      );
  ShownBalance plain = ShownBalance(
    mode: ExternalShownBalanceMode.balance,
    appliesTo: defaultOffsetAppliesTo(card: false),
    includesPendingSetting: true,
  );

  // A row whose date has a time of day counts as one with a known time.
  ExternalRowInput x(
    String key,
    double? amount,
    DateTime date, {
    String? link,
    DateTime? booked,
    ExternalRowStatus status = ExternalRowStatus.booked,
    bool dateFromBooking = false,
    double? estimate,
  }) =>
      ExternalRowInput(
        key: key,
        amount: amount,
        eventDate: date,
        bookingDate: booked,
        status: status,
        confirmed: booked != null,
        linkKey: link,
        estimate: estimate,
        timeKnown: date != dayOfTime(date),
        dateFromBooking: dateFromBooking,
      );

  CashcavalRowInput k(String key, double amount, DateTime date) =>
      CashcavalRowInput(key: key, entryKey: "t:$key", amount: amount, date: date);

  BalanceRowInput balance(String key, double amount, DateTime at,
          {ExternalBalanceType type = ExternalBalanceType.reading}) =>
      BalanceRowInput(
        key: key,
        type: type,
        amount: amount,
        referenceDate: at,
        enteredByUser: type == ExternalBalanceType.reading,
      );

  BalanceReconciler reconcile({
    ShownBalance? shown,
    List<BalanceRowInput> balances = const [],
    List<ExternalRowInput> externals = const [],
    List<CashcavalRowInput> cashcaval = const [],
    DateTime? matchFrom,
    int postingDelay = 5,
    DateTime? now,
  }) =>
      BalanceReconciler(
        BalanceCheckInput(
          shown: shown ?? plain,
          matchFrom: matchFrom ?? DateTime(2026, 1, 1),
          balances: balances,
          externals: externals,
          cashcaval: cashcaval,
          postingDelay: postingDelay,
        ),
        now: now ?? DateTime(2026, 12, 14, 10),
      );

  // The statuses, gaps and row counts, the oldest line first.
  List<(String, BalanceLineStatus, double, int)> of(BalanceLines lines) => [
        for (BalanceLine line in lines.lines)
          (line.row.key, line.status, line.gap, line.rows.length),
      ];

  const BalanceLineStatus matches = BalanceLineStatus.matches;
  const BalanceLineStatus differs = BalanceLineStatus.differs;
  const BalanceLineStatus unchecked = BalanceLineStatus.unchecked;

  // T − E is what the lines that don't match are off by.
  void expectSums(BalanceLines lines, double expected, double transactions) {
    expect(lines.expected, closeTo(expected, 1e-6));
    expect(lines.transactions, closeTo(transactions, 1e-6));
    expect(lines.offBy, closeTo(transactions - expected, 1e-6));
  }

  List<BalanceRowInput> example10Balances() => [
        balance("nov30", 3903.60, DateTime(2026, 11, 30, 20)),
        balance("dec10", 3812.30, DateTime(2026, 12, 10, 8)),
        balance("dec13", 3724.90, DateTime(2026, 12, 13, 20, 40),
            type: ExternalBalanceType.interimAvailable),
        balance("dec14", 3715.40, DateTime(2026, 12, 14, 9, 30)),
      ];
  List<ExternalRowInput> example10Rows({bool twice = true}) => [
        x("fee", -12.5, DateTime(2026, 12, 1), booked: DateTime(2026, 12, 1)),
        x("streambox", -39.99, DateTime(2026, 12, 1), link: "t:streambox"),
        x("phone", -38.81, DateTime(2026, 12, 3), link: "t:phone"),
        x("freshmart", -64, DateTime(2026, 12, 12), link: "t:freshmart"),
        x("zipride", -23.4, DateTime(2026, 12, 13, 18, 42), link: "t:zipride"),
        x("luna1", -9.5, DateTime(2026, 12, 14, 8, 12), link: "t:luna"),
        if (twice) x("luna2", -9.5, DateTime(2026, 12, 14, 8, 13)),
      ];
  List<CashcavalRowInput> example10Cashcaval() => [
        k("before", -1096.40, DateTime(2026, 11, 20)),
        k("streambox", -39.99, DateTime(2026, 12, 1, 12)),
        k("phone", -38.81, DateTime(2026, 12, 3, 12)),
        k("freshmart", -64, DateTime(2026, 12, 12, 12)),
        k("zipride", -23.4, DateTime(2026, 12, 13, 18, 42)),
        k("luna", -9.5, DateTime(2026, 12, 14, 8, 12)),
      ];

  group("the worked examples", () {
    test("Example 10: a payment reported twice makes one line differ, by its amount", () {
      BalanceReconciler r = reconcile(
        shown: northbank(),
        balances: example10Balances(),
        externals: example10Rows(),
        cashcaval: example10Cashcaval(),
      );
      expect(of(r.lines), [
        ("nov30", unchecked, 0, 0),
        ("dec10", matches, 0, 3),
        ("dec13", matches, 0, 2),
        ("dec14", differs, -9.5, 2),
      ]);
      expectSums(r.lines, -1284.60, -1294.10);
      BalanceCheck check = r.check();
      expect(check.kind, BalanceCheckKind.difference);
      expect(check.cashcaval, closeTo(-1272.10, 1e-9));
      expect(check.transactionsMatch, isFalse);
      expect(check.allMatch, isFalse);

      // Without the extra row only the Cashcaval account is off.
      r = reconcile(
        shown: northbank(),
        balances: example10Balances(),
        externals: example10Rows(twice: false),
        cashcaval: example10Cashcaval(),
      );
      expect(r.lines.lines.last.status, matches);
      expectSums(r.lines, -1284.60, -1284.60);
      check = r.check();
      expect(check.kind, BalanceCheckKind.difference);
      expect(check.difference, closeTo(-12.50, 1e-9));
      expect(check.transactionsMatch, isTrue);
      expect(check.explanations.single.single.externalKeys, ["fee"]);
    });

    test("Example 12: a limit change that wasn't recorded leaves a round gap", () {
      List<BalanceRowInput> balances = [
        balance("feb", 1840, DateTime(2026, 2, 28, 9)),
        balance("mar", 3815, DateTime(2026, 3, 2, 9)),
      ];
      List<ExternalRowInput> rows = [x("m", -25, DateTime(2026, 3, 1, 10))];
      expect(of(reconcile(shown: northbank(), balances: balances, externals: rows).lines), [
        ("feb", unchecked, 0, 0),
        ("mar", matches, 0, 1),
      ]);
      expect(
        of(reconcile(
          shown: northbank(withMarchLimit: false),
          balances: balances,
          externals: rows,
        ).lines).last,
        ("mar", differs, -2000, 1),
      );
    });

    test("Example 13: what the user entered after the balance waits for the next one", () {
      List<ExternalRowInput> rows = [
        for (ExternalRowInput row in example10Rows(twice: false))
          row.key == "fee" ? x("fee", -12.5, DateTime(2026, 12, 1), link: "t:fee") : row,
      ];
      BalanceCheck check = reconcile(
        shown: northbank(),
        balances: example10Balances(),
        externals: rows,
        cashcaval: [
          ...example10Cashcaval(),
          k("fee", -12.5, DateTime(2026, 12, 1, 12)),
          k("parking", -9.5, DateTime(2026, 12, 14, 14, 20)),
        ],
        now: DateTime(2026, 12, 14, 14, 30),
      ).check();
      expect(check.kind, BalanceCheckKind.timing);
      expect(check.difference, closeTo(9.5, 1e-9));
      expect(check.newerEntries.keys, ["t:parking"]);
      expect(check.timingRows, isEmpty);
    });

    test("Example 14: a row without a time goes to the side where both lines match", () {
      BalanceLines lines = reconcile(
        balances: [
          balance("dec4", -200, DateTime(2026, 12, 4, 9)),
          balance("dec5", -240, DateTime(2026, 12, 5, 12)),
          balance("dec6", -255, DateTime(2026, 12, 6, 12)),
        ],
        externals: [x("a", -40, DateTime(2026, 12, 5)), x("b", -15, DateTime(2026, 12, 5))],
      ).lines;
      expect(of(lines), [
        ("dec4", unchecked, 0, 0),
        ("dec5", matches, 0, 1),
        ("dec6", matches, 0, 1),
      ]);
      expect(lines.lines[1].moved.single.key, "b");
      expectSums(lines, -255, -255);
    });

    test("a row dated by its booking counts for a balance of the days before it", () {
      BalanceLines lines(ShownBalance shown) => reconcile(
            shown: shown,
            balances: [
              balance("dec4", -200, DateTime(2026, 12, 4, 9)),
              balance("dec8", -290, DateTime(2026, 12, 8, 20)),
              balance("dec11", -290, DateTime(2026, 12, 11, 20)),
            ],
            externals: [x("rent", -90, DateTime(2026, 12, 10), dateFromBooking: true)],
          ).lines;
      BalanceLines moved = lines(plain);
      expect(of(moved), [
        ("dec4", unchecked, 0, 0),
        ("dec8", matches, 0, 1),
        ("dec11", matches, 0, 0),
      ]);
      expect(moved.lines[1].moved.single.key, "rent");
      // A value without pending payments can't hold what the bank booked later.
      expect(
        lines(ShownBalance(
          mode: ExternalShownBalanceMode.balance,
          appliesTo: balanceTypeBit(ExternalBalanceType.reading),
          includesPendingSetting: false,
        )).lines[1].status,
        differs,
      );
    });

    test("Example 15: a reading holds the payments that the statement before it left out", () {
      BalanceLines lines = reconcile(
        balances: [
          balance("oct5", -884.30, DateTime(2026, 10, 5),
              type: ExternalBalanceType.statementClosing),
          balance("nov5", -1260.70, DateTime(2026, 11, 5),
              type: ExternalBalanceType.statementClosing),
          balance("nov6", -1332.20, DateTime(2026, 11, 6, 10)),
        ],
        externals: [
          x("october", -376.40, DateTime(2026, 10, 20), booked: DateTime(2026, 10, 21)),
          x("book", -41.30, DateTime(2026, 11, 3), booked: DateTime(2026, 11, 6)),
          x("zip", -18.20, DateTime(2026, 11, 4), booked: DateTime(2026, 11, 6)),
          x("luna", -12, DateTime(2026, 11, 5), booked: DateTime(2026, 11, 9)),
        ],
      ).lines;
      expect(of(lines), [
        ("oct5", unchecked, 0, 0),
        ("nov5", matches, 0, 1),
        ("nov6", matches, 0, 3),
      ]);
      expectSums(lines, -1332.20, -1332.20);
    });

    test("Example 16: an amount at the day's rate matches within its tolerance", () {
      BalanceLines lines(double reading) => reconcile(
            balances: [
              balance("a", -500, DateTime(2026, 11, 12, 9)),
              balance("b", reading, DateTime(2026, 11, 12, 21)),
            ],
            externals: [x("booknook", null, DateTime(2026, 11, 12, 19, 5), estimate: -59.64)],
          ).lines;
      BalanceLines close = lines(-561.18);
      expect(close.lines.last.status, matches);
      expect(close.lines.last.gap, closeTo(1.54, 1e-9));
      expect(close.lines.last.estimated, isTrue);
      expect(close.offBy, 0);
      expect(close.transactionsEstimated, isTrue);
      // 3 % of the amount is 1.789.
      expect(lines(-561.42).lines.last.status, matches);
      expect(lines(-561.43).lines.last.status, differs);
    });

    test("a row without a known amount leaves its line unchecked", () {
      BalanceLines lines = reconcile(
        balances: [
          balance("a", -500, DateTime(2026, 11, 12, 9)),
          balance("b", -561.18, DateTime(2026, 11, 12, 21)),
          balance("c", -571.18, DateTime(2026, 11, 13, 21)),
        ],
        externals: [
          x("abroad", null, DateTime(2026, 11, 12, 19, 5)),
          x("n", -10, DateTime(2026, 11, 13, 8)),
        ],
      ).lines;
      expect([for (BalanceLine line in lines.lines) line.status], [unchecked, unchecked, matches]);
      expect(lines.lines[1].withoutAmount, 1);
      expect(lines.offBy, 0);
    });

    test("Example 17: nothing checks the first balance after Match from", () {
      BalanceLines lines = reconcile(
        matchFrom: DateTime(2026, 11, 14),
        balances: [
          balance("oct", -900, DateTime(2026, 10, 31), type: ExternalBalanceType.closingBooked),
          balance("nov30", -1096.40, DateTime(2026, 11, 30),
              type: ExternalBalanceType.closingBooked),
          balance("dec10", -1100, DateTime(2026, 12, 10, 8)),
        ],
        externals: [
          x("n0", -500, DateTime(2026, 11, 5)),
          x("n1", -44.60, DateTime(2026, 11, 14)),
          x("n2", -30, DateTime(2026, 11, 20)),
          x("n3", -13.60, DateTime(2026, 12, 2)),
        ],
      ).lines;
      expect(of(lines), [
        ("oct", BalanceLineStatus.before, 0, 0),
        ("nov30", unchecked, 0, 2),
        ("dec10", differs, -10, 1),
      ]);
      expect(lines.lines[1].previous, isNull);
      expectSums(lines, -1100, -1110);
    });
  });

  group("which balances get a line", () {
    test("every typed one, and one a day from the sources", () {
      DateTime day = DateTime(2026, 12, 14);
      BalanceLines lines = reconcile(
        balances: [
          balance("first", -10, DateTime(2026, 12, 1, 9)),
          balance("typed1", -10, day.add(const Duration(hours: 9))),
          balance("typed2", -10, day.add(const Duration(hours: 10))),
          balance("scan", -10, day.add(const Duration(hours: 8)),
              type: ExternalBalanceType.appScreen),
          balance("bank", -10, day.add(const Duration(hours: 7)),
              type: ExternalBalanceType.expected),
        ],
        externals: [x("a", 5, DateTime(2026, 12, 14, 6)), x("b", -5, DateTime(2026, 12, 14, 6, 30))],
      ).lines;
      expect([for (BalanceLine line in lines.lines) line.row.key],
          ["first", "bank", "typed1", "typed2"]);
    });

    test("a reported one that says nothing new gets none, unless it is the newest", () {
      BalanceRowInput bank(int day, double amount) => balance(
          "bank$day", amount, DateTime(2026, 12, day, 20),
          type: ExternalBalanceType.expected);
      BalanceLines lines = reconcile(
        balances: [bank(1, -10), bank(2, -10), bank(3, -10), bank(4, -30), bank(5, -30), bank(6, -30)],
        externals: [x("a", -20, DateTime(2026, 12, 4, 9))],
      ).lines;
      expect(of(lines), [
        ("bank1", unchecked, 0, 0),
        ("bank4", matches, 0, 1),
        ("bank6", matches, 0, 0),
      ]);
    });

    test("a reading replaces a reported balance of the same moment", () {
      DateTime at = DateTime(2026, 12, 14, 9);
      expect(
        reconcile(balances: [
          balance("bank", -12, at, type: ExternalBalanceType.expected),
          balance("typed", -10, at),
        ]).lines.lines.single.row.key,
        "typed",
      );
    });

    test("a balance that a source gave without a time stands for the end of its day", () {
      BalanceRowInput bank =
          balance("bank", -60, DateTime(2026, 12, 14), type: ExternalBalanceType.expected);
      expect(bank.time, endOfDay(DateTime(2026, 12, 14)));
      BalanceLines lines = reconcile(
        balances: [balance("typed", -10, DateTime(2026, 12, 14, 9)), bank],
        externals: [x("a", -50, DateTime(2026, 12, 14, 18))],
        now: DateTime(2026, 12, 15, 8),
      ).lines;
      expect(of(lines).last, ("bank", matches, 0, 1));
    });
  });

  group("the check", () {
    test("starts from the later balance of a day", () {
      BalanceReconciler r = reconcile(balances: [
        balance("typed", -10, DateTime(2026, 12, 14, 9, 30)),
        balance("bank", -25, DateTime(2026, 12, 14, 14, 2), type: ExternalBalanceType.expected),
      ], externals: [
        x("a", -15, DateTime(2026, 12, 14, 12)),
      ]);
      expect(r.newestBalance()!.key, "bank");
    });

    test("tells what is newer than an old balance from what is wrong", () {
      BalanceCheck check = reconcile(
        balances: [
          balance("nov30", -1000, DateTime(2026, 11, 30),
              type: ExternalBalanceType.statementClosing),
        ],
        externals: [
          x("a", -987.50, DateTime(2026, 11, 10), link: "t:a", booked: DateTime(2026, 11, 11)),
          x("fee", -12.50, DateTime(2026, 11, 12), booked: DateTime(2026, 11, 12)),
        ],
        cashcaval: [
          k("a", -987.50, DateTime(2026, 11, 10)),
          k("dec1", -200, DateTime(2026, 12, 1, 9)),
          k("dec5", -40, DateTime(2026, 12, 5, 9)),
        ],
      ).check();
      expect(check.kind, BalanceCheckKind.difference);
      expect(check.difference, closeTo(227.50, 1e-9));
      expect(check.newerEntries.keys, ["t:dec1", "t:dec5"]);
      expect(check.differenceToExplain, closeTo(-12.50, 1e-9));
      expect(check.explanations.single.single.externalKeys, ["fee"]);
    });

    test("without a balance adds the transactions to Cashcaval's own of Match from", () {
      BalanceCheck check = reconcile(
        matchFrom: DateTime(2026, 12, 1),
        externals: [x("old", -7, DateTime(2026, 11, 2)), x("a", -50, DateTime(2026, 12, 3))],
        cashcaval: [k("before", 400, DateTime(2026, 11, 1)), k("a", -50, DateTime(2026, 12, 3))],
      ).check();
      expect(check.kind, BalanceCheckKind.cantCheck);
      expect(check.bank, isNull);
      expect(check.lines!.transactions, closeTo(350, 1e-9));
    });
  });

  test("on random data the sums differ by the gaps of the lines", () {
    Random random = Random(7);
    DateTime at(int days) => DateTime(2026, 11, 1).add(Duration(minutes: random.nextInt(days * 1440)));
    for (int round = 0; round < 300; round++) {
      List<ExternalRowInput> rows = [
        for (int i = 0; i < 25; i++)
          () {
            DateTime date = at(40);
            int kind = random.nextInt(5);
            return x(
              "r$i",
              (random.nextInt(20000) - 15000) / 100,
              kind == 0 ? dayOfTime(date) : date,
              booked: kind == 1 ? addDays(dayOfTime(date), random.nextInt(4)) : null,
              dateFromBooking: kind == 0 && random.nextBool(),
              status: kind == 2 ? ExternalRowStatus.pending : ExternalRowStatus.booked,
            );
          }(),
      ];
      const List<ExternalBalanceType> types = [
        ExternalBalanceType.reading,
        ExternalBalanceType.expected,
        ExternalBalanceType.closingBooked,
        ExternalBalanceType.statementClosing,
        ExternalBalanceType.appScreen,
      ];
      BalanceReconciler r = reconcile(
        matchFrom: DateTime(2026, 11, 8),
        balances: [
          for (int i = 0; i < 8; i++)
            balance("b$i", (random.nextInt(200000) - 100000) / 100, at(40),
                type: types[random.nextInt(types.length)]),
        ],
        externals: rows,
      );
      BalanceLines lines = r.lines;
      double gaps = 0;
      for (BalanceLine line in lines.lines) {
        if (line.status == matches || line.status == differs) gaps += line.gap;
        if (line.status == matches) expect(line.gap, 0);
      }
      expect(lines.transactions - lines.expected!, closeTo(gaps, 1e-6), reason: "round $round");
      // The sums don't depend on how the lines were reached: starting from the first line from Match
      // from on, with what it doesn't hold, gives the same.
      BalanceLine? start = lines.lines
          .where((line) => line.status != BalanceLineStatus.before)
          .firstOrNull;
      if (start != null && lines.lines.every((line) => line.moved.isEmpty)) {
        double since = 0;
        for (ExternalRowInput row in rows) {
          bool later = dayNumber(row.eventDate) > dayNumber(start.time) ||
              (dayNumber(row.eventDate) == dayNumber(start.time) &&
                  !start.row.wholeDay &&
                  row.timeKnown &&
                  row.eventDate.isAfter(start.time));
          if (later || r.notBookedBy(start.row, row)) since += row.amount!;
        }
        expect(lines.transactions, closeTo(start.balance + since, 1e-6), reason: "round $round");
      }
    }
  });

  test("a year of daily balances and 5,000 rows are lined up in under 300 ms", () {
    List<ExternalRowInput> rows = [
      for (int i = 0; i < 5000; i++)
        x("r$i", -1, DateTime(2026, 1, 1, 1).add(Duration(minutes: i * 100))),
    ];
    List<BalanceRowInput> balances = [
      for (int day = 0, held = 0; day < 345; day++)
        () {
          DateTime at = DateTime(2026, 1, 1 + day, 20);
          while (held < rows.length && !rows[held].eventDate.isAfter(at)) {
            held++;
          }
          return balance("b$day", -held.toDouble(), at, type: ExternalBalanceType.expected);
        }(),
    ];
    BalanceReconciler reconciler = reconcile(balances: balances, externals: rows);
    Stopwatch watch = Stopwatch()..start();
    BalanceLines lines = reconciler.lines;
    watch.stop();
    expect(lines.lines, hasLength(345));
    expect(lines.differing, isEmpty);
    expect(watch.elapsedMilliseconds, lessThan(300));
  });
}

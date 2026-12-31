import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/completeDays.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/struct/external/slateStretch.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/check_input.dart';

// Balances that Cashcaval's transactions check, because no source lists all of the bank's (docs/features/balance-checks.md
// §2 and §5), on the worked examples of §5.5. Data is invented.
void main() {
  const BalanceLineStatus matches = BalanceLineStatus.matches;
  const BalanceLineStatus differs = BalanceLineStatus.differs;
  const BalanceLineStatus unchecked = BalanceLineStatus.unchecked;

  DateTime dec(int d, [int hour = 0, int minute = 0]) => DateTime(2026, 12, d, hour, minute);
  DateTime nov(int d, [int hour = 0, int minute = 0]) => DateTime(2026, 11, d, hour, minute);

  ShownBalance plain = ShownBalance(
    mode: ExternalShownBalanceMode.balance,
    appliesTo: defaultOffsetAppliesTo(card: false),
    includesPendingSetting: true,
  );
  // A card whose app shows the available credit of a limit of 5,000.00.
  ShownBalance credit = ShownBalance(
    mode: ExternalShownBalanceMode.availableCredit,
    appliesTo: defaultOffsetAppliesTo(card: true),
    includesPendingSetting: true,
    offsets: [BalanceOffsetInput(DateTime(2026), 5000)],
  );

  CashcavalRowInput k(String key, double amount, DateTime date, {String? entry}) =>
      CashcavalRowInput(key: key, entryKey: "t:${entry ?? key}", amount: amount, date: date);
  ExternalRowInput x(String key, double? amount, DateTime date,
          {String? link, String? pair, DateTime? booked, List<String> proposed = const []}) =>
      ExternalRowInput(
        key: key,
        amount: amount,
        eventDate: date,
        linkKey: link == null ? null : "t:$link",
        pairKey: pair,
        proposedKeys: [for (String entry in proposed) "t:$entry"],
        bookingDate: booked,
        statusUnknown: booked == null,
        timeKnown: date != dayOfTime(date),
      );
  BalanceRowInput balance(String key, double amount, DateTime at,
          {ExternalBalanceType type = ExternalBalanceType.reading, bool slate = false, bool typed = true}) =>
      BalanceRowInput(
        key: key,
        type: type,
        amount: amount,
        referenceDate: at,
        enteredByUser: typed,
        cleanSlate: slate,
      );

  // The check of an account, by default one without a source. The corrections of its clean slates are written, as after a
  // match run.
  BalanceCheckData check({
    ShownBalance? shown,
    required List<BalanceRowInput> balances,
    List<ExternalRowInput> externals = const [],
    List<CashcavalRowInput> cashcaval = const [],
    CompleteDays complete = CompleteDays.none,
    bool hasSource = false,
    bool corrected = true,
    Map<String, List<(String, double)>> parts = const {},
    DateTime? now,
  }) {
    BalanceCheckData of(List<CashcavalRowInput> cashcaval) => checkDataOf(
          BalanceCheckInput(
            shown: shown ?? plain,
            balances: balances,
            externals: externals,
            cashcaval: cashcaval,
            complete: complete,
            hasSource: hasSource,
            linkedParts: parts,
            correcting: {
              if (corrected)
                for (BalanceRowInput b in balances)
                  if (b.cleanSlate && !b.ofCashcaval && !b.startOnly) b.key,
            },
          ),
          now: now ?? dec(30, 14, 5),
        );
    Map<String, double> corrections = of(cashcaval).corrections;
    return of([
      ...cashcaval,
      for (MapEntry<String, double> c in corrections.entries)
        if (c.value != 0)
          k(correctionKey(c.key), c.value, balances.firstWhere((b) => b.key == c.key).time),
    ]);
  }

  (BalanceLineStatus, double, bool, int) of(BalanceLine line) =>
      (line.status, line.gap, line.byCashcaval, line.byCashcaval ? line.entries.length : line.rows.length);

  group("Northbank card", () {
    // 179 transactions that come to 4,235.26, with 95 until June 30 and 53 more until September 30.
    List<CashcavalRowInput> old = [
      for (int i = 0; i < 94; i++) k("jan$i", 40, DateTime(2026, 1, 4 + i, 9)),
      k("jun", 4675.69 - 94 * 40, DateTime(2026, 6, 28, 9)),
      for (int i = 0; i < 52; i++) k("jul$i", -10, DateTime(2026, 7, 2 + i, 9)),
      k("sep", 4137.77 - 4675.69 + 52 * 10, DateTime(2026, 9, 28, 9)),
      for (int i = 0; i < 30; i++) k("oct$i", 3, DateTime(2026, 10, 1 + i, 9)),
      k("dec", 4235.26 - 4137.77 - 90, dec(10, 9)),
    ];
    List<CashcavalRowInput> since = [
      k("freshmart1", -84.20, dec(14, 18)),
      k("luna", -23.50, dec(15, 9)),
      k("tram", -5, dec(16, 8)),
      k("grill", -96.40, dec(18, 20)),
      k("freshmart2", -61.75, dec(21, 17)),
      k("booknook", -39.90, dec(23, 12)),
      k("bakery", -14.30, dec(28, 8)),
      k("freshmart3", -72.15, dec(29, 18)),
    ];
    List<BalanceRowInput> balances = [
      balance("slate", 3715.40, dec(12, 10), slate: true),
      balance("dec19", 3506.30, dec(19, 9)),
      balance("dec27", 3356.65, dec(27, 21)),
    ];
    BalanceCheckData card({List<ExternalRowInput> externals = const [], List<BalanceRowInput> more = const []}) =>
        check(
          shown: credit,
          balances: [...balances, ...more],
          cashcaval: [...old, ...since],
          externals: externals,
        );

    test("each balance is checked against what Cashcaval had in between", () {
      BalanceCheckData data = card();
      List<BalanceLine> lines = data.reconciler.lines.lines;
      expect(lines[0].status, BalanceLineStatus.start);
      expect(lines[0].entriesBefore, 179);
      expect(data.corrections["slate"], closeTo(-5519.86, 1e-9));
      expect(of(lines[1]), (matches, 0.0, true, 4));
      expect(lines[1].since, dec(12, 10));
      expect(of(lines[2]), (differs, 48.0, true, 2));
      expect(lines[2].since, dec(19, 9));
      expect([for (var e in lines[2].entries) (e.entryKey, e.amount)],
          [("t:freshmart2", -61.75), ("t:booknook", -39.90)]);
    });

    test("the three numbers of the card add up, with the newer transactions on both sides", () {
      BalanceCheckData data = card();
      BalanceCheck result = data.check;
      expect(result.kind, BalanceCheckKind.difference);
      expect(result.cashcaval, closeTo(-1681.80, 1e-9));
      expect(result.basisBalance, closeTo(-1643.35, 1e-9));
      expect(result.bank, closeTo(-1729.80, 1e-9));
      expect(result.rowsSince, 2);
      expect(result.newerEntries, isEmpty);
      expect(result.differenceToExplain.abs(), closeTo(48, 1e-9));
      // What the bank's app should show.
      expect(result.bank! + data.input.shown.offsetAt(data.now), closeTo(3270.20, 1e-9));
      // The bank's transactions decide nothing, so the card doesn't speak of them.
      expect(result.lines!.showsTransactions, isFalse);
      expect(result.transactionsMatch, isTrue);
      expect(result.lines!.differing, isEmpty);
      expect(result.lines!.allDiffering, hasLength(1));
    });

    test("Up to Date records what the bank should show, and the difference stays", () {
      BalanceCheckData data = card(more: [balance("dec30", 3270.20, dec(30, 14, 5))]);
      expect(of(data.reconciler.lines.lines.last), (matches, 0.0, true, 2));
      expect(data.check.kind, BalanceCheckKind.difference);
      expect(data.check.differenceToExplain.abs(), closeTo(48, 1e-9));
      expect(data.check.rowsSince, 0);
    });

    test("a bank transaction typed by hand counts in the expected balance", () {
      BalanceCheckData data = card(externals: [x("parking", -8, dec(29, 10))]);
      expect(data.check.bank, closeTo(-1737.80, 1e-9));
      expect(data.check.rowsSince, 3);
      expect(data.check.differenceToExplain.abs(), closeTo(56, 1e-9));
      // The lines stay as they were.
      expect(of(data.reconciler.lines.lines[2]), (differs, 48.0, true, 2));
      expect(data.check.lines!.showsTransactions, isFalse);
    });

    test("no transaction is suggested as missing at the bank while there is no source", () {
      // 48.00 less than Cashcaval has, which some of its transactions could come to by chance.
      BalanceCheckData data = check(
        balances: [balance("slate", 100, dec(12, 10), slate: true), balance("dec19", 100, dec(19, 9))],
        cashcaval: [k("open", 100, dec(1)), k("lunch", -48, dec(15, 12))],
      );
      expect(data.check.kind, BalanceCheckKind.difference);
      expect(data.check.explanations, isEmpty);
    });

    test("working back splits the correction", () {
      BalanceCheckData data = card(more: [
        balance("jun30", 4455.69, slateEndOf(DateTime(2026, 6, 30)), type: ExternalBalanceType.closingBooked),
        balance("sep30", 3917.77, slateEndOf(DateTime(2026, 9, 30)), type: ExternalBalanceType.closingBooked),
      ]);
      SlateStretch stretch = stretchBefore(data, "slate")!;
      List<BalanceLine> lines = stretch.data.reconciler.lines.lines;
      expect([for (BalanceLine line in lines) line.row.key], ["jun30", "sep30", "slate"]);
      expect(of(lines[0]), (differs, 220.0, true, 95));
      expect(lines[0].since, DateTime(2026, 1, 4, 9));
      expect(of(lines[1]), (matches, 0.0, true, 53));
      expect(of(lines[2]), (differs, 5299.86, true, 31));
      expect(lines.fold<double>(0, (sum, line) => sum + line.gap), closeTo(5519.86, 1e-9));
      expect(stretch.correction, closeTo(-5519.86, 1e-9));
      expect(stretch.data.check.cashcaval, closeTo(4235.26, 1e-9));
      // They are lines of Cashcaval's, so the row on the account's page counts none of them.
      expect(stretch.differing, 0);
    });
  });

  group("the first balance", () {
    List<CashcavalRowInput> cash = [
      k("machine", 500, nov(2, 10)),
      for (int i = 0; i < 9; i++) k("c$i", i.isEven ? -11.5 : -34, nov(5 + i * 3, 9)),
      k("market", -42, dec(19, 10)),
    ];

    test("is compared with Cashcaval's transactions from the first one on", () {
      BalanceCheckData data = check(balances: [balance("dec3", 295, dec(3, 19, 30))], cashcaval: cash);
      BalanceLine line = data.reconciler.lines.lines.single;
      expect(of(line), (differs, 11.5, true, 10));
      expect(line.previous, isNull);
      expect(line.since, nov(2, 10));
      expect(data.check.bank, 253.0);
      expect(data.check.differenceToExplain.abs(), 11.5);
    });

    test("matches when they agree", () {
      BalanceCheckData data = check(balances: [balance("dec3", 306.5, dec(3, 19, 30))], cashcaval: cash);
      expect(of(data.reconciler.lines.lines.single), (matches, 0.0, true, 10));
      expect(data.check.kind, BalanceCheckKind.ok);
      expect(data.check.allMatch, isTrue);
    });

    test("also after a start without a balance", () {
      BalanceCheckData data = check(
        balances: [startOn(nov(20)), balance("dec3", 295, dec(3, 19, 30))],
        cashcaval: cash,
      );
      BalanceLine line = data.reconciler.lines.lines.last;
      expect(of(line), (differs, 11.5, true, 10));
      expect(line.since, nov(2, 10));
    });

    // Cashcaval has a year of transactions, and the statements reach back to December 1.
    test("is checked when the sources don't reach back to the first transaction", () {
      BalanceCheckData of(DateTime from) => check(
            balances: [balance("dec31", 253, dec(31), type: ExternalBalanceType.statementClosing, typed: false)],
            externals: [x("market", -42, dec(19, 10), link: "market", booked: dec(19))],
            cashcaval: cash,
            complete: CompleteDays.of([(from, dec(31))]),
            hasSource: true,
            now: dec(31, 23, 59),
          );
      BalanceLine line = of(dec(1)).reconciler.lines.lines.single;
      expect((line.status, line.gap, line.entries.length, line.since), (differs, 11.5, 11, nov(2, 10)));
      // With all of them, the bank's transactions are on the line (first_balance_test.dart). It had 295.00 before Nov 2.
      BalanceLine listed = of(nov(2)).reconciler.lines.lines.single;
      expect((listed.status, listed.gap, listed.listed, listed.start!.bank), (differs, -295.0, true, 295.0));
    });

    test("is checked when all of Cashcaval's transactions came after it", () {
      BalanceCheckData data = check(balances: [balance("nov1", 20, nov(1, 9))], cashcaval: cash);
      expect(of(data.reconciler.lines.lines.single), (differs, -20.0, true, 0));
    });

    test("without any transaction, the whole balance is missing", () {
      BalanceCheckData data = check(balances: [balance("dec3", 295, dec(3, 19, 30))]);
      expect(of(data.reconciler.lines.lines.single), (differs, -295.0, true, 0));
      expect(data.reconciler.lines.lines.single.since, isNull);
    });

    test("without a balance there is nothing to show", () {
      BalanceCheckData data = check(balances: const [], cashcaval: cash);
      expect(data.check.kind, BalanceCheckKind.cantCheck);
      expect(data.check.lines!.showsTransactions, isFalse);
    });
  });

  group("an incomplete source", () {
    // A card with notifications: they tell of the payments, and not of the monthly repayment.
    List<BalanceRowInput> balances(double last) =>
        [balance("slate", -200, dec(1, 10), slate: true), balance("dec10", last, dec(10, 10))];
    List<ExternalRowInput> payments = [x("lunch", -40, dec(4, 13), link: "lunch"), x("fuel", -60, dec(6, 9))];
    CashcavalRowInput open = k("open", -200, nov(1));
    CashcavalRowInput lunch = k("lunch", -40, dec(4, 13));

    test("confirms a balance that it explains, whatever Cashcaval has", () {
      BalanceCheckData data = check(
          balances: balances(-300), externals: payments, cashcaval: [open, lunch], hasSource: true);
      BalanceLine line = data.reconciler.lines.lines.last;
      expect(of(line), (matches, 0.0, false, 2));
      expect(data.check.lines!.showsTransactions, isTrue);
      expect(data.check.lines!.transactions, -300);
    });

    test("can't contradict one that Cashcaval agrees with", () {
      BalanceCheckData data = check(
        balances: balances(0),
        externals: payments,
        cashcaval: [open, lunch, k("fuel", -60, dec(6, 9)), k("repayment", 300, dec(8))],
        hasSource: true,
      );
      expect(of(data.reconciler.lines.lines.last), (matches, 0.0, true, 3));
      expect(data.check.lines!.showsTransactions, isFalse);
    });

    test("leaves the rest to Cashcaval when neither agrees", () {
      BalanceCheckData data = check(
        balances: balances(0),
        externals: payments,
        cashcaval: [open, lunch, k("fuel", -60, dec(6, 9))],
        hasSource: true,
      );
      // Cashcaval lacks the repayment of 300.00.
      expect(of(data.reconciler.lines.lines.last), (differs, -300.0, true, 2));
      expect(data.check.transactionsMatch, isTrue);
    });

    test("a row whose worth isn't known doesn't keep Cashcaval from checking", () {
      BalanceCheckData data = check(
        balances: balances(-240),
        externals: [x("lunch", null, dec(4, 13), link: "lunch")],
        cashcaval: [open, lunch],
        hasSource: true,
      );
      expect(of(data.reconciler.lines.lines.last), (matches, 0.0, true, 1));
    });

    test("a payment that a later refund cancels out counts on both sides", () {
      // Paid on Dec 8 and refunded on Dec 12. Cashcaval has neither.
      BalanceCheckData data = check(
        balances: balances(-275),
        externals: [
          x("lunch", -40, dec(4, 13), link: "lunch"),
          x("shoes", -35, dec(8, 9), pair: "back"),
          x("back", 35, dec(12, 9), pair: "shoes"),
          x("gone", -5, dec(5, 9)),
        ],
        cashcaval: [open, lunch],
        hasSource: true,
      );
      BalanceLine line = data.reconciler.lines.lines.last;
      expect(of(line), (matches, 0.0, true, 2));
      expect([for (var e in line.entries) (e.entryKey, e.externalKey, e.amount)],
          [("t:lunch", null, -40.0), (null, "shoes", -35.0)]);
    });

    test("an entry that the bank listed after the clean slate counts after it", () {
      // Entered on Nov 30, before the clean slate, and listed on Dec 3.
      BalanceCheckData data = check(
        balances: balances(-250),
        externals: [x("late", -50, dec(3, 9), link: "late"), x("odd", -1, dec(4, 9))],
        cashcaval: [open, k("late", -50, nov(30, 20))],
        hasSource: true,
      );
      expect(of(data.reconciler.lines.lines.last), (matches, 0.0, true, 1));
    });
  });

  group("complete days", () {
    List<CashcavalRowInput> cashcaval = [k("open", -200, nov(1)), k("lunch", -40, dec(4, 13))];

    test("the bank's transactions decide alone where every day is complete", () {
      BalanceCheckData data = check(
        balances: [balance("slate", -200, slateEndOf(nov(30)), slate: true), balance("dec10", -240, dec(10, 10))],
        cashcaval: cashcaval,
        complete: CompleteDays.of([(dec(1), dec(10))]),
        hasSource: true,
      );
      // Cashcaval agrees, but the statement lacks the payment.
      expect(of(data.reconciler.lines.lines.last), (differs, 40.0, false, 0));
      expect(data.check.transactionsMatch, isFalse);
      expect(data.check.lines!.showsTransactions, isTrue);
    });

    test("one missing day leaves it to Cashcaval", () {
      for ((DateTime, DateTime) gap in [(dec(2), dec(10)), (dec(1), dec(9))]) {
        BalanceCheckData data = check(
          balances: [balance("slate", -200, slateEndOf(nov(30)), slate: true), balance("dec10", -240, dec(10, 10))],
          cashcaval: cashcaval,
          complete: CompleteDays.of([gap]),
          hasSource: true,
        );
        expect(of(data.reconciler.lines.lines.last), (matches, 0.0, true, 1));
      }
    });

    test("a balance during a day needs that day too", () {
      BalanceRowInput noon = balance("a", 0, nov(30, 12));
      BalanceRowInput end = balance("b", 0, nov(30), type: ExternalBalanceType.statementClosing);
      CompleteDays days = CompleteDays.of([(dec(1), dec(5)), (dec(6), dec(31))]);
      expect(days.covers(end, dec(31)), isTrue);
      expect(days.covers(noon, dec(31)), isFalse);
      expect(days.covers(null, dec(6)), isTrue);
      expect(days.covers(null, nov(30)), isFalse);
      expect(CompleteDays.none.covers(end, dec(1)), isFalse);
      expect(CompleteDays.always.covers(noon, dec(31)), isTrue);
    });

    test("the day of a scan counts up to what the app showed", () {
      BalanceRowInput start = balance("a", 0, slateEndOf(dec(1)), slate: true);
      CompleteDays days = CompleteDays.of([(dec(1), dec(9))], scannedUntil: dec(10, 14));
      expect(days.covers(start, dec(10, 13)), isTrue);
      expect(days.covers(start, dec(10, 15)), isFalse);
      // The scan's own balance, which it can read a moment later.
      expect(days.covers(start, dec(10, 14, 1), scanned: true), isTrue);
      expect(days.covers(start, dec(11)), isFalse);
    });

    test("newer transactions are left out of the difference while the bank's are complete", () {
      BalanceCheckData of(CompleteDays complete) => check(
            balances: [balance("slate", -200, slateEndOf(nov(30)), slate: true), balance("dec10", -200, dec(10, 10))],
            cashcaval: [k("open", -200, nov(1)), k("new", -30, dec(12, 9))],
            complete: complete,
            hasSource: true,
            now: dec(13, 12),
          );
      BalanceCheck complete = of(CompleteDays.of([(dec(1), dec(13))])).check;
      expect((complete.kind, complete.bank, complete.newerEntries.length), (BalanceCheckKind.timing, -200.0, 1));
      BalanceCheck incomplete = of(CompleteDays.of([(dec(1), dec(10))])).check;
      expect((incomplete.kind, incomplete.bank, incomplete.rowsSince), (BalanceCheckKind.ok, -230.0, 1));
      expect(incomplete.lines!.showsTransactions, isTrue);
      expect(incomplete.lines!.transactions, -230.0);
    });
  });

  // Every check of an account whose sources are complete is that of Cashcaval 7.5.0, where the bank's transactions always
  // decided. Only the first balance has a start there (first_balance_test.dart), and what it says about the time before it
  // replaces an older last match.
  test("with complete sources, every line but the first and every number is that of the bank's transactions alone", () {
    Random random = Random(11);
    int differing = 0;
    for (int round = 0; round < 300; round++) {
      double money() => (random.nextInt(4000) - 2500) / 100;
      List<CashcavalRowInput> cashcaval = [];
      List<ExternalRowInput> externals = [];
      double sum = 0;
      List<BalanceRowInput> balances = [
        if (random.nextBool()) startOn(nov(1 + random.nextInt(20))),
      ];
      for (int i = 0; i < 25; i++) {
        DateTime at = nov(1 + random.nextInt(58), random.nextInt(24), random.nextInt(60));
        double amount = money();
        bool known = random.nextInt(5) > 0;
        bool listed = random.nextInt(6) > 0;
        if (known) cashcaval.add(k("k$i", amount, at));
        if (listed) {
          externals.add(x("x$i", amount, random.nextBool() ? at : dayOfTime(at),
              link: known ? "k$i" : null, booked: random.nextBool() ? addDays(dayOfTime(at), 1) : null));
          sum += amount;
        }
        if (random.nextInt(4) == 0) {
          balances.add(balance("b$i", (sum * 100).round() / 100 + (random.nextInt(3) == 0 ? 5 : 0), at,
              typed: random.nextBool(),
              type: random.nextBool() ? ExternalBalanceType.reading : ExternalBalanceType.expected,
              slate: false));
        }
      }
      BalanceCheckData of(CompleteDays complete) =>
          check(balances: balances, externals: externals, cashcaval: cashcaval, complete: complete, hasSource: true);
      BalanceCheckData old = of(CompleteDays.always);
      BalanceCheckData now = of(CompleteDays.of([(DateTime(2026), DateTime(2027))]));
      List<Object?> all(BalanceCheckData data) {
        BalanceLines lines = data.reconciler.lines;
        BalanceCheck c = data.check;
        BalanceLine? first = lines.lines
            .where((line) => line.status != BalanceLineStatus.before && line.status != BalanceLineStatus.start)
            .where((line) => line.previous?.row.startOnly ?? true)
            .firstOrNull;
        DateTime? anchor = first != null && (c.anchor?.isAfter(first.time) ?? false) ? c.anchor : null;
        return [
          for (BalanceLine line in lines.lines)
            if (line == first)
              (line.row.key, line.balance)
            else
              (line.row.key, line.status, line.gap, line.balance, line.previous?.row.key, line.byCashcaval,
                [for (ExternalRowInput x in line.rows) x.key].join(), line.moved.length),
          (lines.expected, lines.transactions, lines.offBy, lines.showsTransactions, lines.since.length),
          (c.kind, c.bank, c.cashcaval, anchor, c.rowsSince, c.newerEntries.length),
          if (anchor != null) c.explanations.length,
        ];
      }

      expect(all(now).toString(), all(old).toString(), reason: "round $round");
      differing += old.reconciler.lines.differing.length;
    }
    expect(differing, greaterThan(100));
  });

  group("a payment that waits for review", () {
    // The balance of Dec 1, and Cashcaval with it.
    BalanceRowInput first = balance("first", 1000, dec(1, 9));
    CashcavalRowInput salary = k("salary", 1000, nov(20, 9));
    BalanceCheckData of(List<ExternalRowInput> externals, List<CashcavalRowInput> cashcaval,
            {List<BalanceRowInput> balances = const []}) =>
        check(
          balances: [first, ...balances],
          externals: externals,
          cashcaval: [salary, ...cashcaval],
          hasSource: true,
        );
    (BalanceCheckKind, double?, double, int) card(BalanceCheckData data) =>
        (data.check.kind, data.check.lines!.expected, data.check.difference, data.check.rowsSince);

    test("counts once", () {
      CashcavalRowInput lunch = k("lunch", -50, dec(10, 13));
      expect(card(of([x("bistro", -50, dec(10), proposed: ["lunch"])], [lunch])), (BalanceCheckKind.ok, 950, 0, 1));
      // Cash that no source tells of still counts on both sides.
      expect(card(of([x("bistro", -50, dec(10), proposed: ["lunch"])], [lunch, k("taxi", -20, dec(11))])),
          (BalanceCheckKind.ok, 930, 0, 2));
      // The bank's amount is the one that moved the bank's balance.
      BalanceCheckData tip = of([x("bistro", -55, dec(10), proposed: ["lunch"])], [lunch]);
      expect((tip.check.lines!.expected, tip.check.differenceToExplain), (945, -5));
    });

    test("counts once when several entries or several rows make it up", () {
      List<CashcavalRowInput> parts = [k("soup", -30, dec(10, 13)), k("cake", -20, dec(10, 14))];
      expect(card(of([x("bistro", -50, dec(10), proposed: ["soup", "cake"])], [...parts, k("taxi", -20, dec(11))])),
          (BalanceCheckKind.ok, 930, 0, 2));
      List<ExternalRowInput> rows = [
        x("one", -30, dec(8), proposed: ["trip"]),
        x("two", -20, dec(12), proposed: ["trip"]),
      ];
      CashcavalRowInput trip = k("trip", -50, dec(10, 9));
      expect(card(of(rows, [trip, k("taxi", -20, dec(11))])), (BalanceCheckKind.ok, 930, 0, 3));
      // A balance between the two rows holds the first one.
      BalanceCheckData between =
          of(rows, [trip, k("taxi", -20, dec(7))], balances: [balance("between", 950, dec(9, 9))]);
      BalanceLine line = between.reconciler.lines.lines.last;
      expect((line.status, line.byCashcaval, line.entries.length), (matches, true, 2));
      expect(card(between), (BalanceCheckKind.ok, 930, 0, 1));
    });

    test("is on the side of a balance that the bank says", () {
      BalanceRowInput typed(double amount) => balance("typed", amount, dec(9, 9));
      CashcavalRowInput taxi = k("taxi", -20, dec(7));
      // Paid before the balance and typed for a day after it, and the other way round.
      for (var (DateTime bank, DateTime user, double amount, int since) in [
        (dec(8), dec(10, 9), 930.0, 0),
        (dec(10), dec(8, 9), 980.0, 1),
      ]) {
        BalanceCheckData data = of([x("bistro", -50, bank, proposed: ["lunch"])], [k("lunch", -50, user), taxi],
            balances: [typed(amount)]);
        BalanceLine line = data.reconciler.lines.lines.last;
        expect((line.status, line.gap, line.byCashcaval), (matches, 0.0, true), reason: "$bank");
        expect(card(data), (BalanceCheckKind.ok, 930, 0, since), reason: "$bank");
        // As once it is linked.
        BalanceCheckData linked = of([x("bistro", -50, bank, link: "lunch")], [k("lunch", -50, user), taxi],
            balances: [typed(amount)]);
        expect(card(linked), card(data));
      }
    });

    test("without a time from the bank goes by its entry on the day of a balance", () {
      CashcavalRowInput taxi = k("taxi", -20, dec(7));
      for (bool linked in [true, false]) {
        // The bank's amount differs, and it is the one that moved the balance.
        ExternalRowInput bistro = linked
            ? x("bistro", -52, dec(9), link: "dinner")
            : x("bistro", -52, dec(9), proposed: ["dinner"]);
        for (var (int hour, double typed, int since) in [(20, 980.0, 1), (12, 930.0, 0)]) {
          BalanceCheckData data = of([bistro], [k("dinner", -50, dec(9, hour)), taxi],
              balances: [balance("typed", typed, dec(9, 14))]);
          expect(data.reconciler.lines.lines.last.status, matches, reason: "$linked $hour");
          expect((data.check.lines!.expected, data.check.rowsSince), (typed + (since == 1 ? -52 : 0), since),
              reason: "$linked $hour");
          // The next balance has it, once.
          BalanceCheckData later = of([bistro], [k("dinner", -50, dec(9, hour)), taxi],
              balances: [balance("typed", typed, dec(9, 14)), balance("next", 930, dec(12, 9))]);
          expect([for (BalanceLine line in later.reconciler.lines.lines.skip(1)) line.status], [matches, matches]);
        }
      }
    });

    test("doesn't look like money that is still on its way", () {
      // The bank booked the repayment a day after the balance, and nobody confirmed yet that it is the user's.
      BalanceCheckData data = of(
        [x("arrived", 400, dec(10), proposed: ["repayment"])],
        [k("repayment", 400, dec(8, 9)), k("taxi", -20, dec(7))],
        balances: [balance("typed", 980, dec(9, 9))],
      );
      expect(data.reconciler.lines.lines.last.notBooked, isEmpty);
      expect(card(data), (BalanceCheckKind.ok, 1380, 0, 1));
      // Once the bank told of it, a balance without it is wrong, linked or not.
      for (bool linked in [true, false]) {
        BalanceLine line = of(
          [
            linked
                ? x("arrived", 400, dec(8), link: "repayment")
                : x("arrived", 400, dec(8), proposed: ["repayment"]),
          ],
          [k("repayment", 400, dec(8, 9)), k("taxi", -20, dec(7))],
          balances: [balance("typed", 980, dec(9, 9))],
        ).reconciler.lines.lines.last;
        expect((line.status, line.gap, line.notBooked.length), (differs, 400.0, 0), reason: "$linked");
      }
    });

    test("without a suggestion, the bank's transactions alone can confirm Cashcaval's balance", () {
      CashcavalRowInput lunch = k("lunch", -50, dec(10, 13));
      expect(card(of([x("bistro", -50, dec(10))], [lunch])), (BalanceCheckKind.ok, 950, 0, 1));
      // Otherwise each one counts by itself.
      expect(card(of([x("bistro", -50, dec(10))], [])), (BalanceCheckKind.difference, 950, -50, 1));
      expect(card(of([], [lunch])), (BalanceCheckKind.ok, 950, 0, 1));
      expect(card(of([x("bistro", -45, dec(10))], [lunch])), (BalanceCheckKind.difference, 905, -45, 2));
    });

    test("whose entry is gone, or that is linked otherwise, counts by itself", () {
      expect(card(of([x("bistro", -50, dec(10), proposed: ["gone"])], [])),
          (BalanceCheckKind.difference, 950, -50, 1));
      // The entry has its own bank transaction, so this one is another payment.
      expect(
          card(of([
            x("bistro", -50, dec(10), link: "lunch"),
            x("again", -50, dec(11), proposed: ["lunch"]),
          ], [k("lunch", -50, dec(10, 13))])),
          (BalanceCheckKind.difference, 900, -50, 2));
    });
  });

  // A transfer of 1,200.00 with a fee of 1.50, and a taxi paid in cash that no source tells of.
  group("a fee in the bank transaction of its payment", () {
    CashcavalRowInput out(int day) => k("out", -1200, dec(day, 12));
    CashcavalRowInput fee(int day) => k("fee", -1.5, dec(day, 12));
    CashcavalRowInput taxi = k("taxi", -20, dec(7));
    BalanceCheckData of(
      List<ExternalRowInput> externals,
      List<CashcavalRowInput> cashcaval, {
      List<BalanceRowInput> balances = const [],
      Map<String, List<(String, double)>> parts = const {
        "t:out": [("t:fee", -1.5)],
      },
    }) =>
        check(
          balances: [balance("first", 5000, dec(1, 9)), ...balances],
          externals: externals,
          cashcaval: [k("salary", 5000, nov(20, 9)), taxi, ...cashcaval],
          parts: parts,
          hasSource: true,
        );
    (BalanceCheckKind, double?, int) card(BalanceCheckData data) =>
        (data.check.kind, data.check.lines!.expected, data.check.rowsSince);
    (BalanceLineStatus, double, bool, int) last(BalanceCheckData data) {
      BalanceLine line = data.reconciler.lines.lines.last;
      return (line.status, line.gap, line.byCashcaval, line.entries.length);
    }

    for (bool linked in [true, false]) {
      ExternalRowInput row(String key, double amount, DateTime at) =>
          x(key, amount, at, link: linked ? "out" : null, proposed: linked ? const [] : ["out"]);

      test("counts once, ${linked ? "linked" : "suggested"}", () {
        BalanceCheckData data = of([row("net", -1201.5, dec(8))], [out(8), fee(8)]);
        expect(card(data), (BalanceCheckKind.ok, 3778.5, 2));
        data = of([row("net", -1201.5, dec(8))], [out(8), fee(8)], balances: [balance("typed", 3778.5, dec(9, 9))]);
        expect(last(data), (matches, 0.0, true, 3));
        expect(card(data), (BalanceCheckKind.ok, 3778.5, 0));
      });

      test("is on the side of a balance that the bank says, ${linked ? "linked" : "suggested"}", () {
        BalanceCheckData data =
            of([row("net", -1201.5, dec(10))], [out(8), fee(8)], balances: [balance("typed", 4980, dec(9, 9))]);
        expect(last(data), (matches, 0.0, true, 1));
        expect(card(data), (BalanceCheckKind.ok, 3778.5, 1));
        data = of([row("net", -1201.5, dec(8))], [out(10), fee(10)],
            balances: [balance("typed", 3778.5, dec(9, 9))]);
        expect(last(data), (matches, 0.0, true, 3));
        expect(card(data), (BalanceCheckKind.ok, 3778.5, 0));
      });

      test("counts once in two bank transactions around a balance, ${linked ? "linked" : "suggested"}", () {
        for (var (double before, double after) in [(-600.0, -601.5), (-601.5, -600.0)]) {
          BalanceCheckData data = of([row("one", before, dec(8)), row("two", after, dec(10))], [out(8), fee(8)],
              balances: [balance("typed", 4980 + before, dec(9, 9))]);
          expect(last(data), (matches, 0.0, true, 3), reason: "$before");
          expect(card(data), (BalanceCheckKind.ok, 3778.5, 1), reason: "$before");
        }
      });
    }

    test("counts once with what came back that day", () {
      expect(
        card(of([x("net", -1199.5, dec(8), link: "out")], [out(8), fee(8), k("back", 2, dec(8, 12))],
            parts: {
              "t:out": [("t:fee", -1.5), ("t:back", 2)],
            })),
        (BalanceCheckKind.ok, 3780.5, 2),
      );
    });

    test("counts by itself when the bank transaction is the payment alone", () {
      expect(card(of([x("alone", -1200, dec(8), link: "out")], [out(8), fee(8)])),
          (BalanceCheckKind.ok, 3778.5, 3));
      // With a bank transaction of its own.
      expect(
          card(of([x("alone", -1200, dec(8), link: "out"), x("own", -1.5, dec(8), link: "fee")], [out(8), fee(8)])),
          (BalanceCheckKind.ok, 3778.5, 3));
      // The amount says nothing about the fee.
      BalanceCheckData data = of([x("other", -1210, dec(8), link: "out")], [out(8), fee(8)]);
      expect((data.check.lines!.expected, data.check.difference), (3768.5, -10));
    });

    test("that is an item of a receipt counts with its receipt", () {
      CashcavalRowInput item(String key, double amount) =>
          CashcavalRowInput(key: key, entryKey: "c:receipt", amount: amount, date: dec(8, 12));
      BalanceCheckData data = of(
        [x("net", -1201.5, dec(8), link: "out")],
        [out(8), item("paper", -30), item("fee", -1.5)],
        parts: {
          "t:out": [("c:receipt", -1.5)],
        },
      );
      expect((data.check.lines!.expected, data.check.difference), (3747, -1.5));
    });
  });

  // The gap of a line is how far the difference moves from one balance to the next.
  test("the gaps of the lines add up to the difference of the card", () {
    Random random = Random(5);
    for (int round = 0; round < 300; round++) {
      List<CashcavalRowInput> cashcaval = [
        for (int i = 0; i < 20; i++)
          k("k$i", (random.nextInt(4000) - 2500) / 100, nov(1 + random.nextInt(58), random.nextInt(24))),
      ];
      List<BalanceRowInput> balances = [
        for (int i = 0; i < 5; i++)
          balance("b$i", (random.nextInt(20000) - 10000) / 100, nov(1 + random.nextInt(58), 1 + random.nextInt(22))),
      ];
      BalanceCheckData data = check(balances: balances, cashcaval: cashcaval);
      double gaps = data.reconciler.lines.lines.fold(0, (sum, line) => sum + line.gap);
      expect(gaps, closeTo(-data.check.difference, 1e-6), reason: "round $round");
      for (BalanceLine line in data.reconciler.lines.lines) {
        expect(line.status, line.gap == 0 ? matches : differs);
        expect(line.status, isNot(unchecked));
      }
    }
  });
}

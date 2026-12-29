import 'dart:math';

import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/slateKeys.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/check_input.dart';

// Clean slates (docs/features/external-accounts.md §7.9.5): what they hold, the lines and sums that start
// from them, and the balance corrections, with the worked examples 11, 17, 20 and 21. Data is invented.
void main() {
  ShownBalance plain = ShownBalance(
    mode: ExternalShownBalanceMode.balance,
    appliesTo: defaultOffsetAppliesTo(card: false),
    includesPendingSetting: true,
  );
  DateTime dec(int d, [int hour = 0, int minute = 0]) => DateTime(2026, 12, d, hour, minute);
  DateTime nov(int d, [int hour = 0, int minute = 0]) => DateTime(2026, 11, d, hour, minute);
  DateTime endOf(DateTime day) => DateTime(day.year, day.month, day.day, 23, 59, 59);

  // A row whose date has a time of day counts as one with a known time.
  ExternalRowInput x(String key, double amount, DateTime date,
          {String? link, bool dateFromBooking = false}) =>
      ExternalRowInput(
        key: key,
        amount: amount,
        eventDate: date,
        linkKey: link,
        timeKnown: date != dayOfTime(date),
        dateFromBooking: dateFromBooking,
      );
  CashcavalRowInput k(String key, double amount, DateTime date) =>
      CashcavalRowInput(key: key, entryKey: "t:$key", amount: amount, date: date);
  BalanceRowInput reading(String key, double amount, DateTime at,
          {ExternalBalanceType type = ExternalBalanceType.reading}) =>
      BalanceRowInput(
        key: key,
        type: type,
        amount: amount,
        referenceDate: at,
        enteredByUser: type == ExternalBalanceType.reading,
      );
  BalanceRowInput slate(String key, double amount, DateTime at,
          {ExternalBalanceType type = ExternalBalanceType.reading}) =>
      BalanceRowInput(
        key: key,
        type: type,
        amount: amount,
        referenceDate: at,
        enteredByUser: true,
        cleanSlate: true,
      );

  // The check with the balance corrections written, as after a match run. The user corrected the account to the clean
  // slates in `correcting`, or else to every one with a balance of the bank's.
  BalanceReconciler settled(List<BalanceRowInput> balances, List<ExternalRowInput> externals,
      List<CashcavalRowInput> cashcaval,
      {DateTime? now, Set<String>? correcting}) {
    BalanceReconciler of(List<CashcavalRowInput> cashcaval) => BalanceReconciler(
          BalanceCheckInput(
            shown: plain,
            balances: balances,
            externals: externals,
            cashcaval: cashcaval,
            correcting: correcting ?? {for (BalanceRowInput b in balances) if (b.cleanSlate && !b.ofCashcaval) b.key},
          ),
          now: now ?? dec(31, 12),
        );
    Map<String, double> corrections = of(cashcaval).slateCorrections();
    BalanceReconciler written = of([
      ...cashcaval,
      for (MapEntry<String, double> c in corrections.entries)
        if (c.value != 0)
          k(correctionKey(c.key), c.value, balances.firstWhere((b) => b.key == c.key).time),
    ]);
    // Writing the corrections changes none of them.
    expect(written.slateCorrections(), corrections);
    return written;
  }

  List<(String, BalanceLineStatus, double, int)> of(BalanceReconciler r) => [
        for (BalanceLine line in r.lines.lines) (line.row.key, line.status, line.gap, line.rows.length),
      ];
  // Account, Expected balance and Transactions ±.
  void expectNumbers(BalanceReconciler r, double account, double expected, double transactions) {
    expect(r.cashcavalAt(r.now), closeTo(account, 1e-6), reason: "account");
    expect(r.lines.expected, closeTo(expected, 1e-6), reason: "expected balance");
    expect(r.lines.transactions, closeTo(transactions, 1e-6), reason: "transactions");
  }

  const BalanceLineStatus matches = BalanceLineStatus.matches;
  const BalanceLineStatus differs = BalanceLineStatus.differs;
  const BalanceLineStatus unchecked = BalanceLineStatus.unchecked;
  const BalanceLineStatus start = BalanceLineStatus.start;
  const BalanceLineStatus before = BalanceLineStatus.before;

  group("the worked examples", () {
    // Example 10: a fee that Cashcaval lacks, and a payment that its notification reported twice.
    List<BalanceRowInput> balances({bool newest = true, bool older = true}) => [
          if (older) slate("nov30", -1096.40, nov(30, 20)) else reading("nov30", -1096.40, nov(30, 20)),
          reading("dec10", -1187.70, dec(10, 8)),
          reading("dec13", -1275.10, dec(13, 20, 40), type: ExternalBalanceType.interimAvailable),
          reading("dec14", -1284.60, dec(14, 9, 30)),
          if (newest) slate("slate14", -1284.60, dec(14, 9, 30)),
        ];
    List<ExternalRowInput> rows() => [
          x("fee", -12.5, dec(1)),
          x("streambox", -39.99, dec(1), link: "t:streambox"),
          x("phone", -38.81, dec(3), link: "t:phone"),
          x("freshmart", -64, dec(12), link: "t:freshmart"),
          x("zipride", -23.4, dec(13, 18, 42), link: "t:zipride"),
          x("luna1", -9.5, dec(14, 8, 12), link: "t:luna"),
          x("luna2", -9.5, dec(14, 8, 13)),
        ];
    List<CashcavalRowInput> entries() => [
          k("before", -1096.40, nov(20)),
          k("streambox", -39.99, dec(1, 12)),
          k("phone", -38.81, dec(3, 12)),
          k("freshmart", -64, dec(12, 12)),
          k("zipride", -23.4, dec(13, 18, 42)),
          k("luna", -9.5, dec(14, 8, 12)),
        ];
    ExternalRowInput late1 = x("late", -18, dec(14, 19), link: "t:late");
    CashcavalRowInput late2 = k("late", -18, dec(14, 19, 5));

    test("Example 11: a clean slate on the line that doesn't match makes all three agree", () {
      BalanceReconciler r = settled(balances(), rows(), entries());
      expect(r.slateCorrections(), {"nov30": 0, "slate14": -12.50});
      expectNumbers(r, -1284.60, -1284.60, -1284.60);
      expect(r.check().kind, BalanceCheckKind.ok);
      // The reading of the same moment gives its place to the clean slate.
      expect(of(r), [
        ("nov30", before, 0, 0),
        ("dec10", before, 0, 3),
        ("dec13", before, 0, 2),
        ("slate14", start, 0, 0),
      ]);
      expect(r.lines.beforeSlate, {for (ExternalRowInput row in rows()) row.key});

      r = settled(balances(), [...rows(), late1], [...entries(), late2]);
      expectNumbers(r, -1302.60, -1302.60, -1302.60);
      // The older one has no say.
      expect(settled(balances(older: false), rows(), entries()).slateCorrections(), {"slate14": -12.50});
    });

    test("Example 11: deleting the newest brings back the one before it", () {
      BalanceReconciler r = settled(balances(newest: false), [...rows(), late1], [...entries(), late2]);
      expect(r.slateCorrections(), {"nov30": 0});
      expectNumbers(r, -1290.10, -1302.60, -1312.10);
      expect(of(r).last, ("dec14", differs, -9.5, 2));
      expect(r.lines.offBy, closeTo(-9.5, 1e-9));
      BalanceCheck check = r.check();
      expect(check.difference, closeTo(-12.5, 1e-9));
      expect(check.explanations.single.single.externalKeys, ["fee"]);
      expect(r.lines.beforeSlate, isEmpty);
    });

    test("Example 17: a start without a balance is worked back from the first one after it", () {
      BalanceReconciler r = settled(
        [
          startOn(nov(14)),
          reading("nov30", -1096.40, nov(30), type: ExternalBalanceType.closingBooked),
        ],
        [x("old", -8, nov(13)), x("a", -44.60, nov(14)), x("b", -30, nov(20))],
        const [],
      );
      expect(of(r), [(startKey, start, 0, 0), ("nov30", unchecked, 0, 2)]);
      BalanceLine line = r.lines.slate!;
      expect(line.balance, closeTo(-1021.80, 1e-9));
      expect(line.workedBackFrom?.row.key, "nov30");
      expect(r.slateCorrections(), isEmpty);
      expect(r.lines.beforeSlate, {"old"});
      expectNumbers(r, 0, -1096.40, -1096.40);
      // A row that arrives late doesn't turn the first line red.
      r = settled([
        startOn(nov(14)),
        reading("nov30", -1096.40, nov(30), type: ExternalBalanceType.closingBooked),
      ], [
        x("a", -44.60, nov(14)),
        x("b", -30, nov(20)),
        x("late", -5, nov(25)),
      ], const []);
      expect(r.lines.slate!.balance, closeTo(-1016.80, 1e-9));
      expect(of(r).last, ("nov30", unchecked, 0, 3));
    });

    test("Example 20: a backlog is left for later in small steps", () {
      List<BalanceRowInput> balances = [
        slate("nov1", 2650, nov(1)),
        slate("dec14", 1900, dec(14, 9)),
      ];
      List<ExternalRowInput> bank = [
        x("a", -400, nov(8)),
        x("b", -230, nov(19)),
        x("c", -120, dec(2)),
      ];
      List<CashcavalRowInput> own = [k("before", 2650, DateTime(2026, 10, 1))];
      BalanceReconciler r = settled(balances, bank, own);
      expect(r.slateCorrections(), {"nov1": 0, "dec14": -750});
      expectNumbers(r, 1900, 1900, 1900);

      // A new payment counts on both sides.
      List<ExternalRowInput> linked = [...bank, x("new", -35, dec(15), link: "t:new")];
      own = [...own, k("new", -35, dec(15, 10))];
      expectNumbers(settled(balances, linked, own), 1865, 1865, 1865);

      // Entering one of the backlog leaves the account where it is.
      linked = [
        for (ExternalRowInput row in linked)
          row.key == "c" ? x("c", -120, dec(2), link: "t:c") : row,
      ];
      own = [...own, k("c", -120, dec(2, 12))];
      r = settled(balances, linked, own);
      expect(r.slateCorrections()["dec14"], -630);
      expectNumbers(r, 1865, 1865, 1865);

      // Without the clean slate, the rest of the backlog is what separates the two.
      r = settled(balances.sublist(0, 1), linked, own);
      expectNumbers(r, 2495, 1865, 1865);
      BalanceCheck check = r.check();
      expect(check.difference, -630);
      expect(check.unmatchedExternals, 2);
    });

    List<CashcavalRowInput> cashew() => [
          k("before", 2163.70, dec(1)),
          k("ride", -18.40, dec(12, 14)),
          k("market", -60, dec(13, 9)),
          k("books", -35.50, dec(16, 9)),
        ];
    List<ExternalRowInput> scanned() => [
          x("market", -60, dec(13), link: "t:market"),
          x("ride", -18.40, dec(14), link: "t:ride"),
          x("books", -35.50, dec(16), link: "t:books"),
          x("fuel", -120, dec(18)),
          x("shoes", -99, dec(20)),
        ];
    BalanceRowInput dec12(double amount) =>
        slate("dec12", amount, endOf(dec(12)), type: ExternalBalanceType.cashcaval);

    test("Example 21: the last day that was right in Cashcaval, checked by a scan", () {
      BalanceRowInput scan =
          reading("dec23", 1830.80, dec(23, 10), type: ExternalBalanceType.appScreen);
      BalanceReconciler r = settled([dec12(2145.30), scan], scanned(), cashew());
      // The bank lists the ride of Dec 12 two days later. It is in Cashcaval's balance of Dec 12 already.
      expect(r.lines.beforeSlate, {"ride"});
      expect(of(r), [("dec12", start, 0, 0), ("dec23", matches, 0, 4)]);
      expect(r.slateCorrections(), isEmpty);
      expectNumbers(r, 2049.80, 1830.80, 1830.80);
      BalanceCheck check = r.check();
      expect(check.unmatchedExternals, 2);
      expect(check.explanations.single.map((c) => c.externalKeys.single).toSet(), {"fuel", "shoes"});

      // Cashcaval was 50.00 too high on that day: the line says so, and moving the clean slate corrects it.
      scan = reading("dec23", 1780.80, dec(23, 10), type: ExternalBalanceType.appScreen);
      r = settled([dec12(2145.30), scan], scanned(), cashew());
      expect(of(r).last, ("dec23", differs, 50, 4));
      r = settled([dec12(2095.30), scan], scanned(), cashew(), correcting: {"dec12"});
      expect(of(r).last, ("dec23", matches, 0, 4));
      expect(r.slateCorrections(), {"dec12": -50});

      // Or the user finds the payment that was missing by then. The clean slate goes with the account.
      r = settled([dec12(2145.30), scan], scanned(), [...cashew(), k("missing", -50, dec(3))]);
      expect(r.lines.slate!.balance, closeTo(2095.30, 1e-9));
      expect(of(r).last, ("dec23", matches, 0, 4));
      expect(r.slateCorrections(), isEmpty);
    });

    test("Example 21: a balance from before the bank listed the ride matches too", () {
      BalanceReconciler r = settled([
        dec12(2145.30),
        // On Dec 13 the bank has the market's 60.00, and not yet the ride.
        reading("dec13", 2103.70, dec(13, 20), type: ExternalBalanceType.interimAvailable),
        reading("dec15", 2085.30, dec(15, 20), type: ExternalBalanceType.interimAvailable),
      ], scanned(), cashew());
      expect([for (var l in of(r)) l.$2], [start, matches, matches]);
      expect(r.lines.beforeSlate, {"ride"});
    });

    test("Example 21: setting it later gives the same numbers", () {
      BalanceRowInput scan =
          reading("dec23", 1830.80, dec(23, 10), type: ExternalBalanceType.appScreen);
      BalanceReconciler r = settled([startOn(nov(23)), scan], scanned(), cashew());
      expect(of(r), [(startKey, start, 0, 0), ("dec23", unchecked, 0, 5)]);
      r = settled([startOn(nov(23)), dec12(2145.30), scan], scanned(), cashew());
      expect(of(r).skip(1).toList(), [("dec12", start, 0, 0), ("dec23", matches, 0, 4)]);
      expectNumbers(r, 2049.80, 1830.80, 1830.80);
    });
  });

  test("without a clean slate, Transactions ± adds up every row, and nothing is before it", () {
    BalanceReconciler r = settled(
      [reading("r1", 500, dec(10, 9)), reading("r2", 480, dec(12, 9))],
      [x("a", -8, dec(1)), x("b", -20, dec(11))],
      [k("before", 500, dec(1))],
    );
    expect(of(r), [("r1", unchecked, 0, 1), ("r2", matches, 0, 1)]);
    expect(r.lines.slate, isNull);
    expect(r.lines.beforeSlate, isEmpty);
    expectNumbers(r, 500, 480, -28);
    // Only the lines tell whether a balance is off.
    expect(r.lines.offBy, 0);
  });

  test("a clean slate alone starts at its balance, and one without a balance at Cashcaval's", () {
    List<ExternalRowInput> bank = [x("a", -8, dec(1)), x("b", -20, dec(11))];
    BalanceReconciler r = settled([slate("s", 100, dec(5, 12))], bank, const []);
    expect(r.newestBalance()?.key, "s");
    expectNumbers(r, 100, 80, 80);
    r = settled([startOn(dec(5))], bank, [k("before", 70, dec(1))]);
    expect(r.newestBalance(), isNull);
    expect(r.lines.expected, isNull);
    expect(r.lines.transactions, 50);
    expect(r.check().kind, BalanceCheckKind.cantCheck);
  });

  test("a clean slate at midnight holds nothing of its day, and one later in the day what came before", () {
    List<ExternalRowInput> bank = [
      x("untimed", -1, dec(5)),
      x("morning", -2, dec(5, 8)),
      x("evening", -3, dec(5, 20)),
      x("yesterday", -4, dec(4, 23)),
      // One that never happened counts nowhere, but it lies before the clean slate all the same.
      ExternalRowInput(
          key: "void", amount: -5, eventDate: dec(4), status: ExternalRowStatus.voided),
    ];
    Set<String> held(BalanceRowInput s) => settled([s], bank, const []).lines.beforeSlate;
    expect(held(startOn(dec(5))), {"yesterday", "void"});
    expect(held(slate("s", 0, dec(5, 12))), {"yesterday", "void", "untimed", "morning"});
    expect(held(slate("s", 0, endOf(dec(5)))), {"yesterday", "void", "untimed", "morning", "evening"});
  });

  test("the first line after a clean slate puts a row without a time on the side that matches", () {
    // The payment of Dec 5 happened after the clean slate of that noon, but the bank gives no time.
    List<ExternalRowInput> bank = [x("a", -30, dec(5)), x("b", -5, dec(6))];
    BalanceReconciler r = settled(
      [slate("s", 100, dec(5, 12)), reading("r", 65, dec(7, 9))],
      bank,
      [k("before", 100, dec(1))],
    );
    expect(of(r).last, ("r", matches, 0, 2));
    expect(r.lines.lines.last.moved.map((m) => m.key), ["a"]);
    expect(r.lines.beforeSlate, isEmpty);
    // And a payment that the bank booked days after it happened, on the side before it.
    r = settled(
      [slate("s", 100, dec(5, 12)), reading("r", 95, dec(9, 9))],
      [x("a", -30, dec(7), dateFromBooking: true), x("b", -5, dec(6))],
      [k("before", 100, dec(1))],
    );
    expect(of(r).last, ("r", matches, 0, 1));
    expect(r.lines.beforeSlate, {"a"});
  });

  test("a payment entered before the clean slate and booked after it counts once its row links", () {
    List<BalanceRowInput> balances = [slate("s", 100, dec(5, 12))];
    List<CashcavalRowInput> own = [k("before", 100, dec(1)), k("card", -40, dec(5, 9))];
    BalanceReconciler r = settled(balances, const [], own);
    expect(r.slateCorrections(), {"s": 40});
    expectNumbers(r, 100, 100, 100);
    r = settled(balances, [x("card", -40, dec(6, 10), link: "t:card")], own);
    expect(r.slateCorrections(), {"s": 0});
    expectNumbers(r, 60, 60, 60);
  });

  test("the entries that explain a difference come after the clean slate", () {
    BalanceReconciler r = settled(
      [startOn(dec(5)), reading("r", 90, dec(10, 9))],
      [x("old", -5, dec(2))],
      [k("before", 90, dec(1)), k("old2", -7, dec(3)), k("extra", -5, dec(8))],
    );
    BalanceCheck check = r.check();
    expect(check.difference, closeTo(12, 1e-9));
    expect(check.unmatchedExternals, 0);
    expect(check.unmatchedCashcaval, 1);
  });

  test("the user alone makes a correction: without one, an edit before a clean slate shows as a difference", () {
    List<BalanceRowInput> balances = [slate("s", 100, dec(5, 12)), reading("r", 80, dec(12, 9))];
    List<ExternalRowInput> bank = [x("a", -20, dec(8), link: "t:a")];
    List<CashcavalRowInput> own = [k("before", 100, dec(1)), k("a", -20, dec(8, 10))];
    BalanceReconciler r = settled(balances, bank, own, correcting: const {});
    expect([r.slateCorrections(), r.slateDifferences()], [isEmpty, {"s": 0}]);
    expect(r.check().kind, BalanceCheckKind.ok);

    r = settled(balances, bank, [...own, k("fee", -2, dec(2))], correcting: const {});
    expect(r.slateCorrections(), isEmpty);
    expectNumbers(r, 78, 80, 80);
    BalanceCheck check = r.check();
    expect(check.kind, BalanceCheckKind.difference);
    expect((check.earlier!.slate, check.earlier!.amount, check.earlier!.bank), ("s", 2, 100));
    expect(r.minorOf(check.differenceSinceEarlier), 0);

    // What came after the clean slate stays apart from it.
    check = settled(balances, bank, [...own, k("fee", -2, dec(2)), k("twice", -20, dec(9))], correcting: const {})
        .check();
    expect((check.earlier!.amount, check.differenceSinceEarlier), (2, 20));
    expect(check.explanations.single.single.entryKey, "t:twice");

    // Two mistakes that cancel out leave the account right, and a correction would only move it away.
    r = settled(balances, bank, [...own, k("fee", -2, dec(2)), k("found", 2, dec(9))], correcting: const {});
    expect(r.slateDifferences(), {"s": 2});
    expect([r.check().kind, r.check().earlier], [BalanceCheckKind.ok, null]);
  });

  test("a clean slate in Cashcaval's balance goes with the account, and a corrected one stays", () {
    List<BalanceRowInput> balances = [slate("s", 100, dec(5, 12), type: ExternalBalanceType.cashcaval)];
    List<CashcavalRowInput> own = [k("before", 100, dec(1)), k("fee", -2, dec(2))];
    BalanceReconciler r = settled(balances, const [], own);
    expect([r.lines.slate!.balance, r.slateCorrections(), r.slateDifferences()], [98, isEmpty, {"s": 0}]);
    expectNumbers(r, 98, 98, 98);
    expect(r.check().kind, BalanceCheckKind.ok);
    r = settled(balances, const [], own, correcting: {"s"});
    expect([r.lines.slate!.balance, r.slateCorrections()], [100, {"s": 2}]);
    expectNumbers(r, 100, 100, 100);
  });

  test("on random data, nothing before the newest clean slate changes how far the account is from the bank", () {
    Random random = Random(7);
    for (int run = 0; run < 200; run++) {
      double money() => (random.nextInt(20000) - 12000) / 100;
      DateTime at() => nov(1).add(Duration(minutes: random.nextInt(50 * 1440)));
      List<CashcavalRowInput> own = [
        for (int i = 0; i < 25; i++) k("e$i", money(), at()),
      ];
      List<ExternalRowInput> bank = [
        for (int i = 0; i < 25; i++)
          if (random.nextInt(4) > 0)
            // The bank lists most of them a little later.
            x("x$i", own[i].amount, own[i].date.add(Duration(minutes: random.nextInt(2 * 1440))),
                link: random.nextInt(5) > 0 ? "t:e$i" : null),
      ];
      List<BalanceRowInput> balances = [
        for (int i = 0; i < 3; i++)
          slate("s$i", money() * 10, at(),
              type: random.nextInt(3) == 0
                  ? ExternalBalanceType.cashcaval
                  : ExternalBalanceType.reading),
        for (int i = 0; i < 4; i++) reading("r$i", money() * 10, at()),
      ];
      BalanceReconciler r = settled(balances, bank, own);
      BalanceRowInput newest = r.lines.slate!.row;
      double account = r.cashcavalAt(r.now);
      double apart = account - r.lines.transactions;
      // An entry from before it that nothing links: added, changed or deleted.
      CashcavalRowInput? old = own
          .where((e) => newest.includes(e.date) && !bank.any((row) => row.linkKey == e.entryKey))
          .firstOrNull;
      for (List<CashcavalRowInput> changed in [
        [...own, k("added", 12.34, newest.time.subtract(const Duration(days: 1)))],
        if (old != null) [for (CashcavalRowInput e in own) if (e != old) e],
        if (old != null) [for (CashcavalRowInput e in own) e == old ? k(e.key, 99, e.date) : e],
      ]) {
        BalanceReconciler then = settled(balances, bank, changed);
        expect(then.cashcavalAt(then.now) - then.lines.transactions, closeTo(apart, 0.005), reason: "run $run");
        // A correction takes up the change.
        if (!newest.ofCashcaval) {
          expect(then.cashcavalAt(then.now), closeTo(account, 0.005), reason: "run $run");
        }
      }
      // An older clean slate that goes changes nothing about it either, unless it moved a row.
      BalanceRowInput oldest = balances.where((b) => b.cleanSlate).reduce((a, b) => compareSlates(a, b) < 0 ? a : b);
      BalanceReconciler without =
          settled([for (BalanceRowInput b in balances) if (b.key != oldest.key) b], bank, own);
      expect(without.cashcavalAt(without.now) - without.lines.transactions, closeTo(apart, 0.005), reason: "run $run");
      if (!newest.ofCashcaval) {
        expect(without.cashcavalAt(without.now), closeTo(account, 0.005), reason: "run $run");
      }
    }
  });

  test("without its clean slate, a balance of any type leaves the other lines as they are", () {
    Random random = Random(5);
    for (int run = 0; run < 300; run++) {
      ShownBalance shown = ShownBalance(
        mode: ExternalShownBalanceMode.balance,
        appliesTo: defaultOffsetAppliesTo(card: false),
        includesPendingSetting: random.nextBool(),
      );
      List<ExternalRowInput> bank = [];
      for (int i = 0; i < 14; i++) {
        DateTime date = dec(1).add(Duration(minutes: 1 + random.nextInt(20 * 1440 - 1)));
        bank.add(ExternalRowInput(
          key: "x$i",
          amount: -(random.nextInt(9000) + 100) / 100,
          eventDate: date,
          bookingDate: dec(date.day + random.nextInt(4)),
          timeKnown: true,
        ));
      }
      // A balance that the bank had at `at`: one with the payments that it booked later, or without them.
      BalanceRowInput balance(String key, ExternalBalanceType type, DateTime at,
          {bool cleanSlate = false, double off = 0}) {
        BalanceRowInput of(double amount) => BalanceRowInput(
              key: key,
              type: type,
              amount: amount,
              referenceDate: at,
              enteredByUser: true,
              cleanSlate: cleanSlate,
            );
        double amount = 1000 + off;
        for (ExternalRowInput row in bank) {
          if (row.eventDate.isAfter(of(0).time)) continue;
          if (!shown.includesPending(of(0)) && row.bookingDate!.isAfter(at)) continue;
          amount += row.amount!;
        }
        return of((amount * 100).round() / 100);
      }

      DateTime at() => dec(2 + random.nextInt(18), 8 + random.nextInt(12), random.nextInt(60));
      ExternalBalanceType type = const [
        ExternalBalanceType.reading,
        ExternalBalanceType.closingBooked,
        ExternalBalanceType.statementClosing,
        ExternalBalanceType.interimAvailable,
        ExternalBalanceType.expected,
      ][random.nextInt(5)];
      DateTime day = at();
      DateTime when = [day, dayOfTime(day), endOf(day)][random.nextInt(3)];
      List<BalanceRowInput> others = [
        balance("first", ExternalBalanceType.reading, dec(1), off: random.nextInt(2) * 77.77),
        for (int i = 0; i < 3; i++) balance("r$i", ExternalBalanceType.reading, at()),
      ];
      Map<String, double> gaps({required bool cleanSlate}) => {
            for (BalanceLine line in BalanceReconciler(
              BalanceCheckInput(
                shown: shown,
                balances: [...others, balance("s", type, when, cleanSlate: cleanSlate)],
                externals: bank,
                cashcaval: const [],
              ),
              now: dec(31),
            ).lines.lines)
              if (line.row.key != "s") line.row.key: line.gap,
          };
      expect(gaps(cleanSlate: false), gaps(cleanSlate: true), reason: "run $run, ${type.name} at $when");
    }
  });
}

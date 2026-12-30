import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/cleanSlates.dart' show SlateOutcome, previewSlateDelete, previewSlateRemoval;
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/struct/external/slateStretch.dart';
import 'package:budget/struct/external/typedRows.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/check_input.dart';

// The stretch before a clean slate (docs/features/external-accounts.md §7.9.9): what it holds, the balance
// check as of the clean slate, and the correction as what is still unexplained. Data is invented.
void main() {
  ShownBalance plain = ShownBalance(
    mode: ExternalShownBalanceMode.balance,
    appliesTo: defaultOffsetAppliesTo(card: false),
    includesPendingSetting: true,
  );
  DateTime dec(int d, [int hour = 0, int minute = 0]) => DateTime(2026, 12, d, hour, minute);
  DateTime nov(int d, [int hour = 0, int minute = 0]) => DateTime(2026, 11, d, hour, minute);
  DateTime endOf(DateTime day) => DateTime(day.year, day.month, day.day, 23, 59, 59);

  ExternalRowInput x(String key, double amount, DateTime date, {String? link}) => ExternalRowInput(
        key: key,
        amount: amount,
        eventDate: date,
        linkKey: link,
        timeKnown: date != dayOfTime(date),
      );
  CashcavalRowInput k(String key, double amount, DateTime date) =>
      CashcavalRowInput(key: key, entryKey: "t:$key", amount: amount, date: date);
  BalanceRowInput balance(String key, double amount, DateTime at,
          {ExternalBalanceType type = ExternalBalanceType.reading, bool slate = false}) =>
      BalanceRowInput(
        key: key,
        type: type,
        amount: amount,
        referenceDate: at,
        enteredByUser: true,
        cleanSlate: slate,
      );

  // The account's data with the balance corrections written, as after a match run. The user corrected the account to every
  // clean slate with a balance of the bank's, unless `corrected` is false.
  BalanceCheckData dataOf(List<BalanceRowInput> balances, List<ExternalRowInput> externals,
      List<CashcavalRowInput> cashcaval,
      {DateTime? now, bool corrected = true, ShownBalance? shown}) {
    BalanceCheckData of(List<CashcavalRowInput> cashcaval) => checkDataOf(
          BalanceCheckInput(
            shown: shown ?? plain,
            balances: balances,
            externals: externals,
            cashcaval: cashcaval,
            correcting: {
              if (corrected)
                for (BalanceRowInput b in balances)
                  if (b.cleanSlate && !b.ofCashcaval) b.key,
            },
          ),
          now: now ?? dec(20, 12),
        );
    Map<String, double> corrections = of(cashcaval).corrections;
    return of([
      ...cashcaval,
      for (MapEntry<String, double> c in corrections.entries)
        if (c.value != 0)
          k(correctionKey(c.key), c.value, balances.firstWhere((b) => b.key == c.key).time),
    ]);
  }

  // Example 10 with a second clean slate on Dec 14: a fee that Cashcaval lacks, and a payment that its
  // notification reported twice.
  List<BalanceRowInput> balances() => [
        balance("nov30", -1096.40, nov(30, 20), slate: true),
        balance("dec10", -1187.70, dec(10, 8)),
        balance("dec13", -1275.10, dec(13, 20, 40)),
        balance("dec14", -1284.60, dec(14, 9, 30)),
        balance("slate14", -1284.60, dec(14, 9, 30), slate: true),
      ];
  List<ExternalRowInput> rows() => [
        x("old", -210, nov(10)),
        x("fee", -12.5, dec(1)),
        x("streambox", -39.99, dec(1), link: "t:streambox"),
        x("phone", -38.81, dec(3), link: "t:phone"),
        x("freshmart", -64, dec(12), link: "t:freshmart"),
        x("zipride", -23.4, dec(13, 18, 42), link: "t:zipride"),
        x("luna1", -9.5, dec(14, 8, 12), link: "t:luna"),
        x("luna2", -9.5, dec(14, 8, 13)),
        x("late", -18, dec(14, 19), link: "t:late"),
      ];
  List<CashcavalRowInput> entries() => [
        k("before", -1096.40, nov(20)),
        k("streambox", -39.99, dec(1, 12)),
        k("phone", -38.81, dec(3, 12)),
        k("freshmart", -64, dec(12, 12)),
        k("zipride", -23.4, dec(13, 18, 42)),
        k("luna", -9.5, dec(14, 8, 12)),
        k("late", -18, dec(14, 19, 5)),
      ];

  // Account, Expected balance and Transactions ±, all as of the clean slate.
  void expectNumbers(SlateStretch s, double account, double expected, double transactions) {
    expect(s.check.cashcaval, closeTo(account, 1e-6), reason: "account");
    expect(s.check.bank, closeTo(expected, 1e-6), reason: "expected balance");
    expect(s.check.lines!.transactions, closeTo(transactions, 1e-6), reason: "transactions");
  }

  test("compares the three numbers as of the clean slate, and the correction is the difference", () {
    SlateStretch s = newestStretch(dataOf(balances(), rows(), entries()))!;
    expect(s.key, "slate14");
    expect(s.start!.row.key, "nov30");
    expect(s.rows, {"fee", "streambox", "phone", "freshmart", "zipride", "luna1", "luna2"});
    expectNumbers(s, -1272.10, -1284.60, -1294.10);
    expect(s.correction, -12.5);
    expect(s.beforeStart, 0);
    expect(s.check.kind, BalanceCheckKind.difference);
    expect(s.check.difference, closeTo(-12.5, 1e-9));
    expect(s.check.explanations.single.single.externalKeys, ["fee"]);
    expect(s.explained, false);
    // The clean slate counts as a balance like any other, so its own line shows the payment that is there
    // twice.
    expect([for (BalanceLine l in s.data.reconciler.lines.lines) (l.row.key, l.status, l.gap)], [
      ("nov30", BalanceLineStatus.start, 0),
      ("dec10", BalanceLineStatus.matches, 0),
      ("dec13", BalanceLineStatus.matches, 0),
      ("slate14", BalanceLineStatus.differs, -9.5),
    ]);
    expect(s.differing, 1);
  });

  test("what the user adds shrinks the correction and leaves today's balance alone", () {
    BalanceCheckData before = dataOf(balances(), rows(), entries());
    List<ExternalRowInput> linked = [
      for (ExternalRowInput row in rows())
        row.key == "fee" ? x("fee", -12.5, dec(1), link: "t:fee") : row,
    ];
    BalanceCheckData added = dataOf(balances(), linked, [...entries(), k("fee", -12.5, dec(1, 12))]);
    expect(added.check.cashcaval, before.check.cashcaval);
    SlateStretch s = newestStretch(added)!;
    expect(s.correction, 0);
    expect(s.check.kind, BalanceCheckKind.ok);
    // The payment that is there twice is left.
    expect(s.explained, false);
    expectNumbers(s, -1284.60, -1284.60, -1294.10);

    s = newestStretch(dataOf(balances(), [
      for (ExternalRowInput row in linked)
        if (row.key != "luna2") row,
    ], [
      ...entries(),
      k("fee", -12.5, dec(1, 12)),
    ]))!;
    expect(s.explained, true);
    expect(s.check.allMatch, true);
    expectNumbers(s, -1284.60, -1284.60, -1284.60);
  });

  test("without a correction, the stretch tells how far the account is from the clean slate", () {
    SlateStretch s = newestStretch(dataOf(balances(), rows(), entries(), corrected: false))!;
    expect([s.correction, s.corrected, s.reported, s.explained], [-12.5, false, true, false]);
    expectNumbers(s, -1272.10, -1284.60, -1294.10);
  });

  test("a clean slate from a statement ends the stretch at its converted balance", () {
    // The statement prints 100.00 less than the balance, like the app.
    ShownBalance lessInTheApp = ShownBalance(
      mode: ExternalShownBalanceMode.balancePlusAmount,
      appliesTo: balanceTypeBit(ExternalBalanceType.statementClosing),
      includesPendingSetting: true,
      offsets: [BalanceOffsetInput(nov(1), -100)],
    );
    SlateStretch s = newestStretch(dataOf(
      [balance("slate", 380, endOf(dec(5)), slate: true, type: ExternalBalanceType.statementClosing)],
      [x("a", -20, nov(20), link: "t:a")],
      [k("opening", 500, nov(1)), k("a", -20, nov(20))],
      shown: lessInTheApp,
    ))!;
    expect([s.slate.balance, s.correction, s.check.bank, s.check.cashcaval], [480, 0, 480, 480]);
  });

  test("an older pair of clean slates has a stretch of its own", () {
    List<BalanceRowInput> three = [
      balance("nov15", -900, endOf(nov(15)), slate: true, type: ExternalBalanceType.closingBooked),
      ...balances(),
    ];
    BalanceCheckData data = dataOf(three, rows(), entries());
    SlateStretch older = stretchBefore(data, "nov30")!;
    expect(older.start!.row.key, "nov15");
    expect(older.rows, isEmpty);
    // Cashcaval had nothing by Nov 15, so that clean slate got −900, and this one the other way.
    expect(data.corrections, {"nov15": -900, "nov30": 900, "slate14": -12.5});
    expect(older.correction, 900);
    expect(older.check.difference, closeTo(900, 1e-9));
    // The first one reaches back to the first external transaction.
    SlateStretch first = stretchBefore(data, "nov15")!;
    expect(first.start, isNull);
    expect(first.rows, {"old"});
    // No stretch for a reading, or for a clean slate that is gone.
    expect(stretchBefore(data, "dec10"), isNull);
    expect(stretchBefore(data, "gone"), isNull);
  });

  test("after a start without a balance, the part from before it stands apart", () {
    // The bank had 50.00 less than Cashcaval when the account was linked.
    List<BalanceRowInput> balances = [
      startOn(nov(20)),
      balance("slate", 380, endOf(dec(5)), slate: true, type: ExternalBalanceType.closingBooked),
    ];
    List<CashcavalRowInput> had = [k("opening", 500, nov(1))];
    SlateStretch s = newestStretch(dataOf(balances, [x("a", -50, dec(1)), x("b", -20, dec(2))], had))!;
    expect(s.start!.row.startOnly, true);
    expect(s.start!.balance, 450);
    expect([s.correction, s.beforeStart, s.explained], [-120, -50, false]);

    s = newestStretch(dataOf(balances, [
      x("a", -50, dec(1), link: "t:a"),
      x("b", -20, dec(2), link: "t:b"),
    ], [
      ...had,
      k("a", -50, dec(1)),
      k("b", -20, dec(2)),
    ]))!;
    expect([s.correction, s.beforeStart, s.explained], [-50, -50, true]);
  });

  test("an opening balance after the start makes up for the part from before it", () {
    // A new account, linked from before Cashcaval's first transaction. The bank lists none of them.
    List<CashcavalRowInput> own = [
      k("opening", 3000, nov(1)),
      k("shop", -120, nov(10)),
      k("fuel", -45, nov(20)),
    ];
    SlateStretch stretch(double amount) => newestStretch(dataOf([
          startOn(DateTime(2026, 10, 22)),
          balance("slate", amount, dec(6, 9), slate: true),
        ], const [], own))!;
    SlateStretch s = stretch(2835);
    expect([s.correction, s.beforeStart, s.explained], [0, 2835, true]);
    expect(s.check.kind, BalanceCheckKind.ok);
    // What is still missing leaves it open.
    s = stretch(2800);
    expect([s.correction, s.beforeStart, s.explained], [-35, 2800, false]);
  });

  test("what the user inserts without a hint starts on a day of the stretch", () {
    (DateTime, bool, double?) startOf(List<BalanceRowInput> balances) {
      TypedTransaction typed = insertedInto(newestStretch(dataOf(balances, const [], const []))!);
      return (typed.date, typed.timeKnown, typed.amount);
    }

    BalanceRowInput end = balance("b", 80, dec(14, 9), slate: true);
    expect(startOf([balance("a", 100, dec(1, 9), slate: true), end]), (dec(13), false, 0));
    expect(startOf([end]), (dec(13), false, 0));
    // Without a whole day in between, halfway.
    expect(startOf([balance("a", 100, dec(13, 21), slate: true), end]), (dec(14, 3), true, 0));
  });

  test("a start without a balance leaves out what older clean slates corrected", () {
    // Everything after the start matches. The correction before it is no part of this stretch.
    SlateStretch s = newestStretch(dataOf([
      balance("nov10", 987.5, nov(10, 9), slate: true),
      startOn(nov(30)),
      balance("dec14", 937.5, dec(14, 9), slate: true),
    ], [
      x("shop", -50, dec(5), link: "t:shop"),
    ], [
      k("opening", 1000, nov(1)),
      k("shop", -50, dec(5)),
    ]))!;
    expect([s.correction, s.beforeStart, s.explained], [0, 0, true]);

    // Sums of cents that a double can't hold still come to exactly 0, so the card has no part from before.
    s = newestStretch(dataOf([
      balance("nov10", 630.68, nov(10, 9), slate: true),
      startOn(nov(30)),
      balance("dec14", 530.68, dec(14, 9), slate: true),
    ], [
      x("shop", -100, dec(5)),
    ], [
      k("opening", 655.95, nov(1)),
    ]))!;
    expect([s.correction, s.beforeStart, s.explained], [-100, 0, false]);
  });

  test("a start without a balance alone has no stretch", () {
    expect(newestStretch(dataOf([startOn(nov(20))], [x("a", -50, dec(1))], const [])), isNull);
    expect(newestStretch(dataOf(const [], [x("a", -50, dec(1))], const [])), isNull);
  });

  test("nothing in it waits for a newer balance", () {
    // An unlinked payment just before the clean slate would count as recent in a check up to now.
    SlateStretch s = newestStretch(dataOf([
      balance("a", 100, dec(1, 9), slate: true),
      balance("b", 80, dec(5, 9), slate: true),
    ], [
      x("shop", -20, dec(5, 8)),
    ], [
      k("opening", 100, nov(1)),
    ]))!;
    expect(s.check.kind, BalanceCheckKind.difference);
    expect(s.check.timingRows, isEmpty);
    expect(s.correction, -20);
  });

  test("a payment that the clean slate holds by its entry counts in it, whatever the bank's date", () {
    // Cashcaval's own balance of Dec 12 already has a payment that the bank lists on Dec 14.
    SlateStretch s = newestStretch(dataOf([
      balance("a", 100, dec(1, 9), slate: true),
      balance("b", 80, endOf(dec(12)), slate: true, type: ExternalBalanceType.cashcaval),
    ], [
      x("shop", -20, dec(14), link: "t:shop"),
    ], [
      k("opening", 100, nov(1)),
      k("shop", -20, dec(12, 18)),
    ]))!;
    expect(s.rows, {"shop"});
    expect(s.explained, true);
    expectNumbers(s, 80, 80, 80);
  });

  // The stretches of an account by their clean slates, and the rows after the newest one.
  Map<String, Set<String>> placesOf(BalanceCheckData data) => {
        for (BalanceLine line in data.reconciler.lines.lines)
          if (line.row.cleanSlate && !line.row.startOnly)
            line.row.key: stretchBefore(data, line.row.key)!.rows,
        "after": {
          for (ExternalRowInput row in data.input.externals)
            if (!data.reconciler.lines.beforeSlate.contains(row.key)) row.key,
        },
      };

  test("a row without a time on a clean slate's day goes to the stretch that needs it", () {
    // The bank's balance of 10:00 doesn't have the taxi of that evening, but its day alone can't tell.
    List<BalanceRowInput> balances = [
      balance("nov30", 1000, nov(30, 10), slate: true),
      balance("dec14", 930, dec(14, 9), slate: true),
    ];
    BalanceCheckData open = dataOf(balances, [x("taxi", -20, nov(30)), x("shop", -50, dec(5))],
        [k("opening", 1000, nov(1))]);
    expect(placesOf(open), {
      "nov30": <String>{},
      "dec14": {"taxi", "shop"},
      "after": <String>{},
    });
    expect(open.corrections, {"nov30": 0, "dec14": -70});
    expect([for (ExternalRowInput row in newestStretch(open)!.check.lines!.last!.moved) row.key], ["taxi"]);

    BalanceCheckData added = dataOf(balances, [
      x("taxi", -20, nov(30), link: "t:taxi"),
      x("shop", -50, dec(5), link: "t:shop"),
    ], [
      k("opening", 1000, nov(1)),
      k("taxi", -20, nov(30, 12)),
      k("shop", -50, dec(5, 12)),
    ]);
    expect(added.corrections, {"nov30": 0, "dec14": 0});
    // Without the later balance, nothing tells that the taxi came after the first one.
    SlateOutcome removed = previewSlateDelete(added, "dec14");
    expect([removed.accountBefore, removed.accountAfter, removed.changesAccount(added)], [930, 950, true]);
    // So it stays when the user removes the clean slate from its review.
    expect(previewSlateRemoval(added, "dec14").changesAccount(added), false);
    expect(stretchBefore(added, "nov30")!.explained, true);
    expect(newestStretch(added)!.explained, true);
  });

  test("a payment that only the older clean slate holds leaves the balances after it matching", () {
    // Cashcaval's own balance has a payment that the bank listed after the next two balances.
    BalanceCheckData data = dataOf([
      balance("a", 80, endOf(dec(1)), slate: true, type: ExternalBalanceType.cashcaval),
      balance("reading", 100, dec(3, 9)),
      balance("b", 100, dec(5, 9), slate: true),
    ], [
      x("shop", -20, dec(6), link: "t:shop"),
    ], [
      k("opening", 100, nov(1)),
      k("shop", -20, dec(1, 18)),
    ]);
    SlateStretch s = stretchBefore(data, "b")!;
    expect(s.rows, isEmpty);
    expect(s.differing, 0);
    expect(placesOf(data)["after"], {"shop"});
  });

  test("with the bank's true balances, adding every row leaves nothing to correct", () {
    Random random = Random(11);
    for (int run = 0; run < 400; run++) {
      int slates = 2 + run % 3;
      List<(DateTime, double)> payments = [
        for (int i = 0; i < 10; i++)
          (
            nov(1 + random.nextInt(slates * 8 + 4), 8 + random.nextInt(12), random.nextInt(60)),
            -(1 + random.nextInt(9000)) / 100,
          ),
      ];
      double at(DateTime time) => payments
          .where((p) => !p.$1.isAfter(time))
          .fold(1000.0, (sum, p) => ((sum + p.$2) * 100).roundToDouble() / 100);
      BalanceRowInput read(String key, DateTime time, {bool slate = false}) =>
          balance(key, at(time), time, slate: slate);
      List<BalanceRowInput> balances = [
        for (int s = 0; s < slates; s++)
          read("s$s", nov(4 + 8 * s + random.nextInt(3), 8 + random.nextInt(12)), slate: true),
        for (int s = 0; s < slates - 1; s++)
          if (random.nextInt(4) == 0) read("r$s", nov(8 + 8 * s, 8 + random.nextInt(12))),
        // A later balance settles the rows of the newest clean slate's day.
        read("last", nov(60)),
      ];
      // The bank gives the days alone, so a row of a clean slate's day may be on either side of it.
      List<ExternalRowInput> bank({required bool linked}) => [
            for (int i = 0; i < payments.length; i++)
              x("p$i", payments[i].$2, dayOfTime(payments[i].$1), link: linked ? "t:p$i" : null),
          ];
      List<CashcavalRowInput> opening = [k("opening", 1000, nov(-5))];
      for (bool linked in [false, true]) {
        BalanceCheckData data = dataOf(balances, bank(linked: linked), [
          ...opening,
          if (linked)
            for (int i = 0; i < payments.length; i++) k("p$i", payments[i].$2, payments[i].$1),
        ], now: nov(70));
        List<String> placed = [for (Set<String> rows in placesOf(data).values) ...rows]..sort();
        expect(placed, [for (int i = 0; i < 10; i++) "p$i"], reason: "run $run");
        if (!linked) continue;
        for (int s = 0; s < slates; s++) {
          expect(data.corrections["s$s"], closeTo(0, 1e-6), reason: "run $run, s$s");
          expect(stretchBefore(data, "s$s")!.explained, true, reason: "run $run, s$s");
        }
      }
    }
  });

  test("the check's difference is the correction, for any account", () {
    Random random = Random(7);
    double money() => (random.nextInt(20000) - 12000) / 100;
    for (int run = 0; run < 300; run++) {
      DateTime day() => nov(1 + random.nextInt(48), random.nextInt(24), random.nextInt(60));
      List<ExternalRowInput> externals = [];
      List<CashcavalRowInput> cashcaval = [k("opening", 500, nov(1))];
      for (int i = 0; i < 12; i++) {
        double amount = money();
        DateTime at = day();
        bool linked = random.nextBool();
        if (linked || random.nextBool()) {
          cashcaval.add(k("k$i", amount, at.add(Duration(hours: random.nextInt(60) - 30))));
        }
        externals.add(x("x$i", amount, random.nextBool() ? at : dayOfTime(at),
            link: linked ? "t:k$i" : null));
      }
      const List<ExternalBalanceType> types = [
        ExternalBalanceType.reading,
        ExternalBalanceType.closingBooked,
        ExternalBalanceType.cashcaval,
      ];
      List<BalanceRowInput> balances = [
        for (int i = 0; i < 5; i++)
          if (random.nextBool())
            balance("s$i", money() * 5, random.nextBool() ? day() : endOf(day()),
                slate: true, type: types[random.nextInt(3)])
          else
            balance("r$i", money() * 5, day()),
      ];
      // Rows without a time on the days of the clean slates, which may be on either side.
      for (BalanceRowInput b in balances) {
        if (b.cleanSlate) externals.add(x("on ${b.key}", money(), dayOfTime(b.time)));
      }
      BalanceCheckData data = dataOf(balances, externals, cashcaval, now: dec(31, 12));
      for (BalanceLine line in data.reconciler.lines.lines) {
        if (!line.row.cleanSlate) continue;
        SlateStretch s = stretchBefore(data, line.row.key)!;
        String reason = "run $run, ${line.row.key}";
        expect(s.check.bank, closeTo(line.balance, 1e-6), reason: reason);
        expect(s.check.difference, closeTo(s.correction, 1e-6), reason: reason);
        expect(s.check.kind == BalanceCheckKind.ok, s.correction.abs() < 0.005, reason: reason);
      }
      // Each row is in one stretch, or after the newest clean slate.
      List<String> placed = [for (Set<String> rows in placesOf(data).values) ...rows]..sort();
      expect(placed, [for (ExternalRowInput row in externals) row.key]..sort(), reason: "run $run");
    }
  });
}

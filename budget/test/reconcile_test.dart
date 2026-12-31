import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/postingDelay.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/check_input.dart';
import 'helpers/widget_harness.dart';

// The balance check (docs/features/external-accounts.md §7.5): shown values and offsets, the check
// with its anchor and explanation search, and the statement checkpoints, on the worked examples 7, 8
// and 9 of §7.6. Data is invented.
void main() {
  ShownBalance plain() => ShownBalance(
        mode: ExternalShownBalanceMode.balance,
        appliesTo: 0,
        includesPendingSetting: true,
      );

  // Northbank card: available credit, the limit 3,000.00 from Jun 1, 2025 and 5,000.00 from Mar 1,
  // 2026.
  ShownBalance northbank({bool includesPending = true, bool withMarchLimit = true}) =>
      ShownBalance(
        mode: ExternalShownBalanceMode.availableCredit,
        appliesTo: cardOffsetAppliesTo,
        includesPendingSetting: includesPending,
        offsets: [
          BalanceOffsetInput(DateTime(2025, 6, 1), 3000),
          if (withMarchLimit) BalanceOffsetInput(DateTime(2026, 3, 1), 5000),
        ],
      );

  ExternalRowInput x(
    String key,
    double amount,
    DateTime date, {
    String? link,
    String? pending,
    ExternalRowStatus status = ExternalRowStatus.booked,
    DateTime? booked,
    bool confirmed = false,
    bool statusUnknown = false,
  }) =>
      ExternalRowInput(
        key: key,
        amount: amount,
        eventDate: date,
        bookingDate: booked,
        status: status,
        confirmed: confirmed,
        statusUnknown: statusUnknown,
        linkKey: link,
        pendingKey: pending == null ? null : "t:$pending",
        timeKnown: date.hour != 0 || date.minute != 0,
      );

  CashcavalRowInput k(
    String key,
    double amount,
    DateTime date, {
    bool paid = true,
    bool recurring = false,
    String? entry,
  }) =>
      CashcavalRowInput(
        key: key,
        entryKey: entry ?? "t:$key",
        amount: amount,
        date: date,
        paid: paid,
        recurring: recurring,
      );

  BalanceRowInput balance(
    String key,
    ExternalBalanceType type,
    double amount,
    DateTime at,
  ) =>
      BalanceRowInput(
        key: key,
        type: type,
        amount: amount,
        referenceDate: at,
        enteredByUser: type == ExternalBalanceType.reading,
      );

  // The Northbank card's rows up to Dec 14 (Example 7): both sides agree on Nov 30 at −1,096.40.
  // After it, a card fee of −12.50 on Dec 1 is missing in Cashcaval, "Café Luna" −9.50 (Dec 13, pending)
  // is only at the bank, and "Parking" −9.50 (Dec 13) only in Cashcaval.
  List<ExternalRowInput> example7Externals() => [
        x("x0", -1000, DateTime(2026, 11, 3), link: "t:t0", booked: DateTime(2026, 11, 4)),
        x("x1", -96.4, DateTime(2026, 11, 20), link: "t:t1", booked: DateTime(2026, 11, 21)),
        x("x5", -12.5, DateTime(2026, 12, 1), booked: DateTime(2026, 12, 1)),
        x("x6", -166.2, DateTime(2026, 12, 5), link: "t:t6", booked: DateTime(2026, 12, 6)),
        x("x7", -9.5, DateTime(2026, 12, 13, 8, 12), status: ExternalRowStatus.pending),
      ];
  List<CashcavalRowInput> example7Cashcaval() => [
        k("t0", -1000, DateTime(2026, 11, 3, 10)),
        k("t1", -96.4, DateTime(2026, 11, 20, 12)),
        k("t6", -166.2, DateTime(2026, 12, 5, 18)),
        k("t5", -9.5, DateTime(2026, 12, 13, 17)),
      ];
  // A bank connection that covers every day from Jun 1 to Dec 14.
  List<CompletePeriod> bankCoverage() => [
        CompletePeriod(DateTime(2026, 6, 1), DateTime(2026, 12, 14), ExternalSourceKind.psd2),
      ];

  // An account without a clean slate, with a statement for December and Cashcaval's own transactions from before it.
  group('what is older than the first statement', () {
    DateTime dec(int day) => DateTime(2026, 12, day);
    final DateTime now = DateTime(2026, 12, 20, 12);
    BalanceCheck check({
      double before = -100,
      double closing = -130,
      List<CashcavalRowInput> cashcaval = const [],
      List<ExternalRowInput> externals = const [],
      bool statement = true,
      BalanceRowInput? slate,
    }) =>
        BalanceReconciler(
          BalanceCheckInput(
            shown: plain(),
            decimals: 2,
            card: false,
            balances: [
              ?slate,
              // The bank had -100.00 before the statement, and has -130.00 after it.
              BalanceRowInput(
                key: "import:1",
                type: statement ? ExternalBalanceType.statementClosing : ExternalBalanceType.closingBooked,
                amount: closing,
                referenceDate: dec(18),
                periodStart: statement ? dec(1) : null,
              ),
            ],
            externals: [
              x("a", -20, dec(3), link: "t:a", booked: dec(3), confirmed: true),
              x("b", -10, dec(9), link: "t:b", booked: dec(9), confirmed: true),
              ...externals,
            ],
            cashcaval: [
              k("old", before, DateTime(2026, 5, 4)),
              k("a", -20, dec(3)),
              k("b", -10, dec(9)),
              ...cashcaval,
            ],
            periods: [if (statement) CompletePeriod(dec(1), dec(18), ExternalSourceKind.statement)],
            postingDelay: 5,
          ),
          now: now,
        ).check();

    test('is named, and no transaction from then is suspected', () {
      // The November payment is exactly the difference, but no bank row can say whether it is wrong.
      BalanceCheck c = check(cashcaval: [k("nov", -40, DateTime(2026, 11, 28))]);
      expect(c.kind, BalanceCheckKind.difference);
      expect(c.differenceToExplain, closeTo(40, 1e-9));
      expect([c.earlier?.from, c.earlier?.amount, c.earlier?.bank], [dec(1), 40, -100]);
      expect(c.differenceSinceEarlier, closeTo(0, 1e-9));
      expect(c.explanations, isEmpty);
      expect(c.unmatchedCashcaval, 0);
    });

    test('is taken out of what the later transactions have to explain', () {
      BalanceCheck c = check(before: -150, cashcaval: [k("extra", -7.5, dec(5))]);
      expect(c.differenceToExplain, closeTo(57.5, 1e-9));
      expect(c.earlier?.amount, 50);
      expect([for (BalanceCandidate b in c.explanations.single) b.transactionKey ?? b.entryKey], ["t:extra"]);
    });

    test('is nothing when both sides agreed before it, and with a clean slate what is off there', () {
      BalanceCheck agreed = check(cashcaval: [k("extra", -7.5, dec(5))]);
      expect([agreed.earlier, agreed.anchor == null], [null, false]);
      expect([for (BalanceCandidate b in agreed.explanations.single) b.entryKey], ["t:extra"]);
      BalanceRowInput slate = BalanceRowInput(
        key: "slate",
        type: ExternalBalanceType.closingBooked,
        amount: -100,
        referenceDate: DateTime(2026, 11, 30),
        enteredByUser: true,
        cleanSlate: true,
      );
      EarlierDifference? off = check(before: -150, slate: slate).earlier;
      expect([off?.slate, off?.amount, off?.bank], ["slate", 50, -100]);
      // One without a balance hides the older transactions, and what they are off by stays.
      BalanceCheck c = check(before: -150, slate: startOn(dec(1)));
      expect([c.earlier?.amount, c.earlier?.bank], [50, -100]);
      expect(c.explanations, isEmpty);
    });

    final DateTime nov30 = DateTime(2026, 11, 30);
    List<String?> suspects(BalanceCheck c) =>
        [for (BalanceCandidate b in c.explanationCandidates) b.externalKeys.firstOrNull ?? b.entryKey];

    test('keeps the bank rows that were posted then', () {
      // Adding the November row changes the older part, and not what came after it.
      CashcavalRowInput extra = k("extra", -7.5, dec(5));
      BalanceCheck c =
          check(before: -150, cashcaval: [extra], externals: [x("n", 7.5, DateTime(2026, 11, 28))]);
      expect([c.earlier?.amount, suspects(c)], [50, ["t:extra"]]);
      // So does a linked pair of November whose amounts differ.
      c = check(
        before: -120,
        cashcaval: [k("p", -30, DateTime(2026, 11, 20)), extra],
        externals: [x("p", -22.5, DateTime(2026, 11, 20), link: "t:p", booked: DateTime(2026, 11, 21))],
      );
      expect([c.earlier?.amount, suspects(c)], [50, ["t:extra"]]);
    });

    test('leaves a payment that the statement posted to the later part', () {
      // Made on Nov 30 and posted on Dec 2, so the bank's balance before the statement doesn't hold it.
      ExternalRowInput late({String? link, double amount = -40}) =>
          x("late", amount, nov30, link: link, booked: dec(2), confirmed: true);
      BalanceCheck c = check(before: -150, closing: -137.5, externals: [late(amount: -7.5)]);
      expect([c.earlier?.amount, suspects(c)], [50, ["late"]]);
      // Its Cashcaval transaction goes with it, although that one is dated before the statement.
      c = check(before: -150, closing: -170, cashcaval: [k("s", -40, nov30)], externals: [late(link: "t:s")]);
      expect([c.differenceToExplain, c.earlier?.amount, suspects(c)], [50, 50, []]);
      c = check(before: -150, closing: -170, cashcaval: [k("s", -32.5, nov30)], externals: [late(link: "t:s")]);
      expect([c.earlier?.amount, suspects(c)], [50, ["late"]]);
    });

    test('holds a transaction that was dated after the bank posted it', () {
      BalanceCheck c = check(
        before: -110,
        cashcaval: [k("r", -40, dec(2))],
        externals: [x("r", -40, nov30, link: "t:r", booked: nov30, confirmed: true)],
      );
      expect([c.differenceToExplain, c.earlier?.amount, suspects(c)], [50, 50, []]);
    });

    test('stays unknown without a statement, and is suspected no more', () {
      BalanceCheck c = check(statement: false, cashcaval: [k("nov", -40, DateTime(2026, 11, 28))]);
      expect([c.kind, c.earlier], [BalanceCheckKind.difference, null]);
      expect(c.explanations, isEmpty);
    });
  });

  group('shown values and offsets', () {
    test('a card converts what the app shows with the limit of each value\'s day', () {
      ShownBalance shown = northbank();
      BalanceRowInput dec = balance(
          "dec", ExternalBalanceType.reading, 3715.40, DateTime(2026, 12, 14, 9, 30));
      BalanceRowInput feb = balance(
          "feb", ExternalBalanceType.reading, 1840.00, DateTime(2026, 2, 10, 8));
      expect(shown.offsetAt(DateTime(2026, 12, 14)), 5000);
      expect(shown.balanceOf(dec), closeTo(-1284.60, 1e-9));
      expect(shown.balanceOf(feb), closeTo(-1160.00, 1e-9));
      // A booked balance isn't a shown value: it is the balance as it is.
      BalanceRowInput booked = balance(
          "nov", ExternalBalanceType.closingBooked, -1096.40, DateTime(2026, 11, 30));
      expect(shown.balanceOf(booked), -1096.40);
      // Above the limit, the card holds money: the balance is positive.
      expect(shown.balanceOf(balance(
              "over", ExternalBalanceType.reading, 5200, DateTime(2026, 12, 14))),
          closeTo(200, 1e-9));
      // Before the first limit, and in the balance mode, nothing is added.
      expect(shown.offsetAt(DateTime(2025, 1, 1)), 0);
      expect(plain().balanceOf(dec), 3715.40);
    });

    test('a limit change between two readings leaves the older reading as it was', () {
      BalanceRowInput feb = balance(
          "feb", ExternalBalanceType.reading, 1840.00, DateTime(2026, 2, 10, 8));
      BalanceRowInput dec = balance(
          "dec", ExternalBalanceType.reading, 3715.40, DateTime(2026, 12, 14, 9, 30));
      ShownBalance before = northbank(withMarchLimit: false);
      ShownBalance after = northbank();
      expect(before.balanceOf(feb), closeTo(-1160.00, 1e-9));
      expect(after.balanceOf(feb), closeTo(-1160.00, 1e-9));
      expect(before.balanceOf(dec), closeTo(715.40, 1e-9));
      expect(after.balanceOf(dec), closeTo(-1284.60, 1e-9));
    });

    // An app that shows 750.00 less than the balance, from Mar 1 on.
    const Set<ExternalBalanceType> bankTypes = {
      ExternalBalanceType.interimAvailable,
      ExternalBalanceType.expected,
      ExternalBalanceType.closingBooked,
    };
    ShownBalance lessInTheApp({
      ExternalShownBalanceMode mode = ExternalShownBalanceMode.balancePlusAmount,
      bool forBank = true,
      List<BalanceRowInput> bank = const [],
      double amount = -750,
    }) =>
        ShownBalance(
          mode: mode,
          appliesTo: balanceTypeBit(ExternalBalanceType.reading) |
              (forBank ? balanceTypeBit(ExternalBalanceType.interimAvailable) : 0),
          includesPendingSetting: true,
          bankBalances: bank,
          offsets: [BalanceOffsetInput(DateTime(2026, 3, 1), amount)],
        );

    test('another amount applies to what the user types and to the one kind of balance that the bank reports', () {
      DateTime at = DateTime(2026, 12, 14, 9, 30);
      ShownBalance shown = lessInTheApp();
      expect(shown.balanceOf(balance("typed", ExternalBalanceType.reading, 4250, at)), 5000);
      for (ExternalBalanceType type in bankTypes) {
        BalanceRowInput row = balance("bank", type, 4250, at);
        expect(shown.balanceOf(row), 5000, reason: type.name);
        // Before the first amount, and with the bank's box off, the value is the balance.
        expect(shown.balanceOf(balance("old", type, 4250, DateTime(2026, 2, 28))), 4250, reason: type.name);
        expect(lessInTheApp(forBank: false).balanceOf(row), 4250, reason: type.name);
        expect(lessInTheApp(mode: ExternalShownBalanceMode.balance).balanceOf(row), 4250, reason: type.name);
      }
    });

    test('beside an available balance, the other balances of the bank hold no other amount', () {
      DateTime at = DateTime(2026, 12, 14, 9, 30);
      ShownBalance shown = lessInTheApp(bank: [
        balance("i", ExternalBalanceType.interimAvailable, 4250, at),
        balance("e", ExternalBalanceType.expected, 5000, at),
        balance("c", ExternalBalanceType.closingBooked, 4990, at),
      ]);
      double balanceOf(ExternalBalanceType type, double amount) => shown.balanceOf(balance("b", type, amount, at));
      expect(balanceOf(ExternalBalanceType.interimAvailable, 4250), 5000);
      expect(balanceOf(ExternalBalanceType.expected, 5000), 5000);
      expect(balanceOf(ExternalBalanceType.closingBooked, 5000), 5000);
      expect(balanceOf(ExternalBalanceType.reading, 4250), 5000);
      // Another amount leaves that as it is, as in the preview of the amount's sheet.
      ShownBalance other = shown.withOffsets([BalanceOffsetInput(DateTime(2026, 3, 1), -100)]);
      expect(other.balanceOf(balance("b", ExternalBalanceType.expected, 5000, at)), 5000);
      expect(other.balanceOf(balance("b", ExternalBalanceType.interimAvailable, 4900, at)), 5000);
    });

    // What each of the bank's balances stands for with a limit of 5,000.00, in their order. The number is the day.
    List<double> withLimit(List<(ExternalBalanceType, double, int)> reported,
        {ExternalShownBalanceMode mode = ExternalShownBalanceMode.availableCredit, bool forBank = true}) {
      List<BalanceRowInput> bank = [
        for ((ExternalBalanceType, double, int) b in reported)
          balance("b${reported.indexOf(b)}", b.$1, b.$2, DateTime(2026, 12, b.$3, 9, 30)),
      ];
      ShownBalance shown = lessInTheApp(mode: mode, amount: 5000, forBank: forBank, bank: bank);
      return bank.map(shown.balanceOf).toList();
    }

    test('with available credit, the limit applies to the balances that hold the credit left', () {
      for (ExternalBalanceType type in bankTypes) {
        expect(withLimit([(type, 3800, 14)]), [-1200], reason: type.name);
        expect(withLimit([(type, 3800, 14)], forBank: false), [3800], reason: type.name);
      }
      for (ExternalBalanceType type in [ExternalBalanceType.expected, ExternalBalanceType.closingBooked]) {
        expect(withLimit([(type, -1200, 14)]), [-1200], reason: type.name);
        expect(withLimit([(type, 0, 14)]), [0], reason: type.name);
      }
      expect(
        withLimit([(ExternalBalanceType.closingBooked, -1200, 14), (ExternalBalanceType.expected, 3750, 14)]),
        [-1200, -1250],
      );
    });

    test('a day over the limit or overpaid doesn\'t change what the bank reports', () {
      const ExternalBalanceType type = ExternalBalanceType.expected;
      expect(withLimit([(type, -1200, 12), (type, 50, 13), (type, -30, 14)]), [-1200, 50, -30]);
      expect(withLimit([(type, 900, 12), (type, -50, 13), (type, 4000, 14)]), [-4100, -5050, -1000]);
    });

    test('beside an available balance, one that says the same holds the amount too', () {
      const ExternalBalanceType available = ExternalBalanceType.interimAvailable;
      const ExternalBalanceType expected = ExternalBalanceType.expected;
      const ExternalBalanceType booked = ExternalBalanceType.closingBooked;
      for (ExternalShownBalanceMode mode in [
        ExternalShownBalanceMode.availableCredit,
        ExternalShownBalanceMode.balancePlusAmount,
      ]) {
        expect(withLimit([(available, 3800, 14), (expected, 3800, 14), (booked, 3850, 14)], mode: mode),
            [-1200, -1200, -1150]);
        expect(withLimit([(available, 3800, 14), (expected, -1200, 14), (booked, -1150, 14)], mode: mode),
            [-1200, -1200, -1150]);
        // An account above zero with an overdraft of 5,000.00.
        expect(withLimit([(available, 6200, 14), (booked, 1200, 14)], mode: mode), [1200, 1200]);
        // Nothing to compare with on its day.
        expect(withLimit([(available, 6200, 14), (booked, 1200, 13)], mode: mode), [1200, 1200]);
      }
    });

    test('an expected or a booked balance of the user\'s holds no other amount', () {
      BalanceRowInput entered(ExternalBalanceType type, {bool slate = false}) => BalanceRowInput(
            key: "b",
            type: type,
            amount: 4250,
            referenceDate: slateEndOf(DateTime(2026, 12, 14)),
            enteredByUser: true,
            cleanSlate: slate,
          );
      ShownBalance shown = lessInTheApp();
      for (bool slate in [true, false]) {
        expect(shown.balanceOf(entered(ExternalBalanceType.closingBooked, slate: slate)), 4250);
        expect(shown.balanceOf(entered(ExternalBalanceType.expected, slate: slate)), 4250);
        expect(shown.balanceOf(entered(ExternalBalanceType.interimAvailable, slate: slate)), 5000);
      }
    });

    test('a booked balance leaves out pending payments, also when another amount applies to it', () {
      DateTime day = DateTime(2026, 12, 14);
      expect(lessInTheApp().includesPending(balance("b", ExternalBalanceType.closingBooked, 4250, day)), isFalse);
      expect(lessInTheApp().includesPending(balance("e", ExternalBalanceType.expected, 4250, day)), isTrue);
    });

    test('pending payments count for bank balances, and for shown values when the setting says so',
        () {
      BalanceRowInput reading = balance(
          "r", ExternalBalanceType.reading, 3715.40, DateTime(2026, 12, 14, 9, 30));
      BalanceRowInput expected = balance(
          "e", ExternalBalanceType.expected, -1284.60, DateTime(2026, 12, 14, 9, 30));
      BalanceRowInput booked = balance(
          "b", ExternalBalanceType.closingBooked, -1096.40, DateTime(2026, 11, 30));
      expect(northbank().includesPending(reading), isTrue);
      expect(northbank(includesPending: false).includesPending(reading), isFalse);
      expect(northbank(includesPending: false).includesPending(expected), isTrue);
      expect(northbank().includesPending(booked), isFalse);
    });

    test('a card with two bank balances of opposite sign starts from the negative one', () {
      DateTime day = DateTime(2026, 12, 14, 7);
      BalanceReconciler reconciler = BalanceReconciler(
        checkInput(
          shown: plain(),
          from: DateTime(2026, 11, 1),
          card: true,
          balances: [
            balance("available", ExternalBalanceType.interimAvailable, 3715.40, day),
            balance("expected", ExternalBalanceType.expected, -1284.60, day),
            balance("older", ExternalBalanceType.reading, -1000, DateTime(2026, 12, 1)),
          ],
        ),
        now: DateTime(2026, 12, 14, 8),
      );
      expect(reconciler.newestBalance()!.key, "expected");
    });

    test('on the newest day a booked closing comes before a reading, and a reading before a scan',
        () {
      BalanceReconciler reconciler = BalanceReconciler(
        checkInput(
          shown: plain(),
          from: DateTime(2026, 11, 1),
          balances: [
            balance("scan", ExternalBalanceType.appScreen, -10, DateTime(2026, 12, 14, 20)),
            balance("reading", ExternalBalanceType.reading, -10, DateTime(2026, 12, 14, 9)),
            balance("booked", ExternalBalanceType.closingBooked, -10, DateTime(2026, 12, 14)),
          ],
        ),
      );
      expect(reconciler.newestBalance()!.key, "booked");
    });

    test('of the reported balances of a day, a notification\'s comes last', () {
      String newest(Map<String, ExternalBalanceType> types) => BalanceReconciler(
            checkInput(
              shown: plain(),
              from: DateTime(2026, 11, 1),
              balances: [
                balance("notification", ExternalBalanceType.notification, -10, DateTime(2026, 12, 14, 21)),
                for (var MapEntry(key: name, value: type) in types.entries)
                  balance(name, type, -10, DateTime(2026, 12, 14, 20)),
              ],
            ),
          ).newestBalance()!.key;
      expect(newest({"scan": ExternalBalanceType.appScreen}), "scan");
      expect(newest({"available": ExternalBalanceType.interimAvailable}), "available");
      expect(newest(const {}), "notification");
    });

    test('a notification\'s balance has a time, also at midnight, and holds pending payments', () {
      BalanceRowInput row = balance("n", ExternalBalanceType.notification, -10, DateTime(2026, 12, 14));
      expect((row.wholeDay, row.time), (false, DateTime(2026, 12, 14)));
      expect(row.includes(DateTime(2026, 12, 14)), isTrue);
      expect(row.includes(DateTime(2026, 12, 14, 0, 0, 1)), isFalse);
      expect(plain().includesPending(row), isTrue);
    });
  });

  group('the check', () {
    test('Example 7: the card fee explains the difference, after the agreement of Nov 30', () {
      BalanceReconciler reconciler = BalanceReconciler(
        checkInput(
          shown: northbank(),
          from: DateTime(2026, 11, 1),
          card: true,
          balances: [
            balance("x", ExternalBalanceType.expected, -1284.60, DateTime(2026, 12, 14, 14, 2)),
          ],
          externals: example7Externals(),
          cashcaval: example7Cashcaval(),
          periods: bankCoverage(),
        ),
        now: DateTime(2026, 12, 14, 14, 2),
      );
      BalanceCheck check = reconciler.check();
      expect(check.kind, BalanceCheckKind.difference);
      expect(check.carried, isTrue);
      expect(check.bank, closeTo(-1284.60, 1e-9));
      expect(check.cashcaval, closeTo(-1272.10, 1e-9));
      expect(check.difference, closeTo(-12.50, 1e-9));
      expect(check.anchor, endOfDay(DateTime(2026, 11, 30)));
      expect(check.explanations, hasLength(1));
      expect(check.explanations.single.single.kind, BalanceCandidateKind.missingInCashcaval);
      expect(check.explanations.single.single.externalKeys, ["x5"]);
      expect(check.mayMissRows, isFalse);
      // X5, X7 and T5 are the candidates after the anchor; X6 and T6 agree.
      expect(check.unmatchedExternals, 2);
      expect(check.unmatchedCashcaval, 1);
    });

    test('Example 8: a reading of available credit, carried forward with a row since', () {
      List<ExternalRowInput> externals = [
        x("x0", -1000, DateTime(2026, 11, 3), link: "t:t0"),
        x("x1", -96.4, DateTime(2026, 11, 20), link: "t:t1"),
        x("x5", -12.5, DateTime(2026, 12, 1)),
        x("x6", -166.2, DateTime(2026, 12, 5), link: "t:t6"),
        x("x8", -9.5, DateTime(2026, 12, 13), link: "t:t8"),
      ];
      List<CashcavalRowInput> cashcaval = [
        k("t0", -1000, DateTime(2026, 11, 3, 10)),
        k("t1", -96.4, DateTime(2026, 11, 20, 12)),
        k("t6", -166.2, DateTime(2026, 12, 5, 18)),
        k("t8", -9.5, DateTime(2026, 12, 13, 17)),
      ];
      BalanceRowInput reading = balance(
          "r", ExternalBalanceType.reading, 3715.40, DateTime(2026, 12, 14, 9, 30));
      BalanceCheckInput input = checkInput(
        shown: northbank(),
        from: DateTime(2026, 11, 1),
        card: true,
        balances: [reading],
        externals: externals,
        cashcaval: cashcaval,
      );
      BalanceCheck atReading =
          BalanceReconciler(input, now: DateTime(2026, 12, 14, 9, 31)).check();
      expect(atReading.basisBalance, closeTo(-1284.60, 1e-9));
      expect(atReading.cashcaval, closeTo(-1272.10, 1e-9));
      expect(atReading.difference, closeTo(-12.50, 1e-9));
      expect(atReading.explanations.single.single.externalKeys, ["x5"]);
      // Only a reading covers the days after Nov 30.
      expect(atReading.mayMissRows, isTrue);

      // At 18:00 a notification brings "Café Luna" −9.50, and the user enters it.
      BalanceCheckInput evening = checkInput(
        shown: northbank(),
        from: DateTime(2026, 11, 1),
        card: true,
        balances: [reading],
        externals: [
          ...externals,
          x("x9", -9.5, DateTime(2026, 12, 14, 18), link: "t:t9", status: ExternalRowStatus.pending),
        ],
        cashcaval: [...cashcaval, k("t9", -9.5, DateTime(2026, 12, 14, 18, 1))],
      );
      BalanceCheck carried = BalanceReconciler(evening, now: DateTime(2026, 12, 14, 18, 5)).check();
      expect(carried.carried, isTrue);
      expect(carried.rowsSince, 1);
      expect(carried.bank, closeTo(-1294.10, 1e-9));
      expect(carried.cashcaval, closeTo(-1281.60, 1e-9));
      expect(carried.difference, closeTo(-12.50, 1e-9));
      expect(carried.explanations.single.single.externalKeys, ["x5"]);
      // The reading agreed with nothing, so the anchor is still Nov 30.
      expect(carried.anchor, endOfDay(DateTime(2026, 11, 30)));
    });

    test('a reading that agrees is an agreement point for later checks', () {
      List<ExternalRowInput> externals = example7Externals();
      // On Dec 2 at 09:00 the fee is in Cashcaval too: −1,108.90, shown as 3,891.10.
      BalanceRowInput agreed = balance(
          "agreed", ExternalBalanceType.reading, 3891.10, DateTime(2026, 12, 2, 9));
      // 20.00 more spent than Cashcaval's −1,284.60, which no day before agrees with.
      BalanceRowInput latest = balance(
          "latest", ExternalBalanceType.reading, 3695.40, DateTime(2026, 12, 14, 9, 30));
      BalanceCheck check = BalanceReconciler(
        checkInput(
          shown: northbank(),
          from: DateTime(2026, 11, 1),
          card: true,
          balances: [agreed, latest],
          externals: externals,
          cashcaval: [...example7Cashcaval(), k("fee", -12.5, DateTime(2026, 12, 1, 9))],
        ),
        now: DateTime(2026, 12, 14, 10),
      ).check();
      expect(check.difference, closeTo(-20, 1e-9));
      expect(check.anchor, DateTime(2026, 12, 2, 9));
    });

    test('recent bank rows that make up the whole difference are timing', () {
      BalanceCheck check = BalanceReconciler(
        checkInput(
          shown: northbank(),
          from: DateTime(2026, 11, 1),
          card: true,
          balances: [
            balance("x", ExternalBalanceType.expected, -1284.60, DateTime(2026, 12, 14, 14, 2)),
          ],
          externals: [
            x("x0", -1000, DateTime(2026, 11, 3), link: "t:t0"),
            x("x1", -96.4, DateTime(2026, 11, 20), link: "t:t1"),
            x("x6", -166.2, DateTime(2026, 12, 5), link: "t:t6"),
            x("x8", -9.5, DateTime(2026, 12, 12), link: "t:t8"),
            x("fee", -12.5, DateTime(2026, 12, 13, 22)),
          ],
          cashcaval: [
            k("t0", -1000, DateTime(2026, 11, 3)),
            k("t1", -96.4, DateTime(2026, 11, 20)),
            k("t6", -166.2, DateTime(2026, 12, 5)),
            k("t8", -9.5, DateTime(2026, 12, 12)),
          ],
          periods: bankCoverage(),
        ),
        now: DateTime(2026, 12, 14, 14, 2),
      ).check();
      expect(check.kind, BalanceCheckKind.timing);
      expect(check.timingRows, ["fee"]);
      expect(check.difference, closeTo(-12.50, 1e-9));
    });

    test('equal balances are OK', () {
      BalanceCheck check = BalanceReconciler(
        checkInput(
          shown: northbank(),
          from: DateTime(2026, 11, 1),
          card: true,
          balances: [
            balance("r", ExternalBalanceType.reading, 3727.90, DateTime(2026, 12, 14, 9)),
          ],
          externals: example7Externals(),
          cashcaval: example7Cashcaval(),
        ),
        now: DateTime(2026, 12, 14, 9, 5),
      ).check();
      expect(check.kind, BalanceCheckKind.ok);
    });

    test('a difference that no small set explains lists none, with the unmatched counts', () {
      BalanceCheck check = BalanceReconciler(
        checkInput(
          shown: plain(),
          from: DateTime(2026, 11, 1),
          balances: [
            balance("r", ExternalBalanceType.reading, -531.80, DateTime(2026, 12, 14, 9)),
          ],
          externals: [
            x("a", -400, DateTime(2026, 11, 10), link: "t:a"),
            x("b", -7, DateTime(2026, 12, 2)),
            x("c", -11, DateTime(2026, 12, 3)),
          ],
          cashcaval: [
            k("a", -400, DateTime(2026, 11, 10)),
            k("d", -100, DateTime(2026, 12, 4)),
          ],
        ),
        now: DateTime(2026, 12, 14, 10),
      ).check();
      expect(check.kind, BalanceCheckKind.difference);
      expect(check.difference, closeTo(-31.80, 1e-9));
      expect(check.explanations, isEmpty);
      expect(check.unmatchedExternals, 2);
      expect(check.unmatchedCashcaval, 1);
    });

    test('two sets of the same size are both listed, without picking one', () {
      BalanceCheck check = BalanceReconciler(
        checkInput(
          shown: plain(),
          from: DateTime(2026, 11, 1),
          balances: [
            balance("r", ExternalBalanceType.reading, -1025, DateTime(2026, 12, 14, 9)),
          ],
          externals: [
            x("a", -1000, DateTime(2026, 11, 10), link: "t:a"),
            x("fee1", -12.5, DateTime(2026, 12, 1)),
            x("fee2", -12.5, DateTime(2026, 12, 8)),
          ],
          cashcaval: [
            k("a", -1000, DateTime(2026, 11, 10)),
            k("parking", -12.5, DateTime(2026, 12, 9)),
          ],
        ),
        now: DateTime(2026, 12, 14, 10),
      ).check();
      expect(check.kind, BalanceCheckKind.difference);
      expect(check.difference, closeTo(-12.50, 1e-9));
      expect(check.explanations, hasLength(2));
      expect(
        check.explanations.map((set) => set.single.externalKeys.single).toSet(),
        {"fee1", "fee2"},
      );
    });

    test('more than three sets of the same size explain nothing', () {
      BalanceCheck check = BalanceReconciler(
        checkInput(
          shown: plain(),
          from: DateTime(2026, 11, 1),
          balances: [
            balance("r", ExternalBalanceType.reading, -1025, DateTime(2026, 12, 14, 9)),
          ],
          externals: [
            x("a", -1000, DateTime(2026, 11, 10), link: "t:a"),
            // Four equal fees on one day leave no day on which both sides agree, and any two of
            // them make the 25.00.
            for (int i = 1; i <= 4; i++) x("fee$i", -12.5, DateTime(2026, 12, 1, 8 + i)),
          ],
          cashcaval: [k("a", -1000, DateTime(2026, 11, 10))],
        ),
        now: DateTime(2026, 12, 14, 10),
      ).check();
      expect(check.kind, BalanceCheckKind.difference);
      expect(check.explanations, isEmpty);
    });

    test('Cashcaval entries, linked pairs and unpaid recurring entries are candidates', () {
      BalanceCheck check = BalanceReconciler(
        checkInput(
          shown: plain(),
          from: DateTime(2026, 11, 1),
          balances: [
            balance("r", ExternalBalanceType.reading, -1060, DateTime(2026, 12, 14, 9)),
          ],
          externals: [
            x("a", -1000, DateTime(2026, 11, 10), link: "t:a"),
            x("b", -24, DateTime(2026, 12, 2), link: "c:comp"),
            x("rent", -36, DateTime(2026, 12, 3), link: "t:rent"),
          ],
          cashcaval: [
            k("a", -1000, DateTime(2026, 11, 10)),
            // A composite of two items counts once.
            k("i1", -15, DateTime(2026, 12, 2), entry: "c:comp"),
            k("i2", -8, DateTime(2026, 12, 2), entry: "c:comp"),
            k("rent", -36, DateTime(2026, 12, 3), paid: false, recurring: true),
            k("gym", -40, DateTime(2026, 12, 5), paid: false, recurring: true),
            k("dup", -5, DateTime(2026, 12, 6)),
          ],
        ),
        now: DateTime(2026, 12, 14, 10),
      ).check();
      // Cashcaval: −1,000 − 23 − 5 = −1,028; the bank: −1,060. Marking "rent" paid (−36) and dropping
      // the composite's difference (−1) and "dup" (+5) explain −32.
      expect(check.difference, closeTo(-32, 1e-9));
      expect(check.explanations, hasLength(1));
      Map<BalanceCandidateKind, double> effects = {
        for (BalanceCandidate c in check.explanations.single) c.kind: c.effect,
      };
      expect(effects, {
        BalanceCandidateKind.unpaid: -36,
        BalanceCandidateKind.amountDiffers: -1,
        BalanceCandidateKind.notAtBank: 5,
      });
    });

    BalanceCheck withPending(List<ExternalRowInput> externals, List<CashcavalRowInput> pending) =>
        BalanceReconciler(
          checkInput(
            shown: plain(),
            from: DateTime(2026, 11, 1),
            balances: [
              balance("r", ExternalBalanceType.reading, -1060, DateTime(2026, 12, 14, 9)),
            ],
            externals: [x("a", -1000, DateTime(2026, 11, 10), link: "t:a"), ...externals],
            cashcaval: [k("a", -1000, DateTime(2026, 11, 10)), ...pending],
          ),
          now: DateTime(2026, 12, 14, 10),
        ).check();

    test('a bank row and the pending entry it pays are one change', () {
      List<CashcavalRowInput> bill = [
        k("bill", -60, DateTime(2026, 12, 15), paid: false, recurring: true),
      ];
      BalanceCheck check =
          withPending([x("x", -60, DateTime(2026, 12, 8), pending: "bill")], bill);
      BalanceCandidate c = check.explanations.single.single;
      expect(c.kind, BalanceCandidateKind.unpaid);
      expect((c.externalKeys.single, c.transactionKey, c.effect), ("x", "bill", -60));
      expect(c.date, DateTime(2026, 12, 15));
      expect(check.unmatchedExternals, 1);
      // Without the pair, either of them explains the amount.
      check = withPending([x("x", -60, DateTime(2026, 12, 8))], bill);
      expect(check.explanations, hasLength(2));
    });

    test('an entry due within the next seven days may have been paid already', () {
      List<BalanceCandidate> due(DateTime day, {bool skipped = false}) => withPending([], [
            CashcavalRowInput(
              key: "bill",
              entryKey: "t:bill",
              amount: -60,
              date: day,
              paid: false,
              recurring: true,
              skipPaid: skipped,
            ),
          ]).explanationCandidates;
      expect(due(DateTime(2026, 12, 5)).single.kind, BalanceCandidateKind.unpaid);
      expect(due(DateTime(2026, 12, 21, 18)).single.kind, BalanceCandidateKind.unpaid);
      expect(due(DateTime(2026, 12, 22, 8)), isEmpty);
      expect(due(DateTime(2026, 12, 21, 18), skipped: true), isEmpty);
    });

    test('pending payments a reading leaves out count when the setting is off', () {
      BalanceCheckInput input(bool includesPending) => checkInput(
            shown: northbank(includesPending: includesPending),
            from: DateTime(2026, 11, 1),
            card: true,
            balances: [
              balance("r", ExternalBalanceType.reading, 3715.40, DateTime(2026, 12, 14, 9, 30)),
            ],
            externals: [
              x("x0", -1275.10, DateTime(2026, 11, 3), link: "t:t0"),
              x("x7", -9.5, DateTime(2026, 12, 13), link: "t:t7", status: ExternalRowStatus.pending),
            ],
            cashcaval: [
              k("t0", -1275.10, DateTime(2026, 11, 3)),
              k("t7", -9.5, DateTime(2026, 12, 13)),
            ],
          );
      BalanceCheck on = BalanceReconciler(input(true), now: DateTime(2026, 12, 14, 10)).check();
      expect(on.kind, BalanceCheckKind.ok);
      BalanceCheck off = BalanceReconciler(input(false), now: DateTime(2026, 12, 14, 10)).check();
      expect(off.kind, BalanceCheckKind.difference);
      expect(off.bank, closeTo(-1294.10, 1e-9));
      expect(off.difference, closeTo(-9.50, 1e-9));
    });

    test('a payment that only notifications reported counts as booked after the posting delay', () {
      BalanceCheck on(DateTime paidOn) => BalanceReconciler(
            checkInput(
              shown: northbank(includesPending: false),
              from: DateTime(2026, 11, 1),
              card: true,
              postingDelay: 5,
              balances: [
                balance("r", ExternalBalanceType.reading, 3715.40, DateTime(2026, 12, 14, 9, 30)),
              ],
              externals: [
                x("x0", -1275.10, DateTime(2026, 11, 3), link: "t:t0"),
                x("n1", -9.5, paidOn,
                    link: "t:t1", status: ExternalRowStatus.pending, statusUnknown: true),
              ],
              cashcaval: [k("t0", -1275.10, DateTime(2026, 11, 3)), k("t1", -9.5, paidOn)],
            ),
            now: DateTime(2026, 12, 14, 10),
          ).check();
      // The reading of Dec 14 can't hold the payment of the day before, but it holds the one of Dec 9.
      expect(on(DateTime(2026, 12, 13)).bank, closeTo(-1294.10, 1e-9));
      expect(on(DateTime(2026, 12, 10)).bank, closeTo(-1294.10, 1e-9));
      expect(on(DateTime(2026, 12, 9)).kind, BalanceCheckKind.ok);
      expect(on(DateTime(2026, 11, 20)).kind, BalanceCheckKind.ok);
    });

    test('an old balance is carried forward, and what the user entered since waits', () {
      BalanceCheck check(List<CashcavalRowInput> cashcaval) => BalanceReconciler(
            checkInput(
              shown: plain(),
              from: DateTime(2026, 11, 1),
              balances: [
                balance("b", ExternalBalanceType.closingBooked, -1096.40, DateTime(2026, 11, 30)),
              ],
              cashcaval: cashcaval,
            ),
            now: DateTime(2026, 12, 14, 10),
          ).check();
      CashcavalRowInput until = k("a", -1096.40, DateTime(2026, 11, 20));
      expect(check([until]).kind, BalanceCheckKind.ok);
      BalanceCheck waiting = check([until, k("new", -40, DateTime(2026, 12, 3))]);
      expect(waiting.kind, BalanceCheckKind.timing);
      expect(waiting.newerEntries.keys, ["t:new"]);
      expect(waiting.bank, closeTo(-1096.40, 1e-9));
    });

    test('an account without a balance has nothing to compare with', () {
      expect(
        BalanceReconciler(
          checkInput(shown: plain(), from: DateTime(2026, 11, 1)),
        ).check().kind,
        BalanceCheckKind.cantCheck,
      );
    });

    // Trying every combination of them would never finish.
    test('150 candidates are searched', () {
      // 400 unlinked bank rows of whole amounts can't make up a difference of 0.37.
      List<ExternalRowInput> externals = [
        for (int i = 0; i < 400; i++)
          x("r$i", -(1 + (i * 7919) % 500).toDouble(), DateTime(2026, 11, 2).add(Duration(hours: i))),
      ];
      double total = externals.fold(0, (sum, r) => sum + r.amount!);
      BalanceReconciler reconciler = BalanceReconciler(
        checkInput(
          shown: plain(),
          from: DateTime(2026, 11, 1),
          balances: [
            balance("r", ExternalBalanceType.reading, total - 0.37, DateTime(2026, 12, 14, 9)),
          ],
          externals: externals,
        ),
        now: DateTime(2026, 12, 14, 10),
      );
      BalanceCheck check = reconciler.check();
      expect(check.kind, BalanceCheckKind.difference);
      expect(check.explanations, isEmpty);
    });

    test('the search finds sets of three and four through pair sums', () {
      expect(smallestExplanations([100, 200, 400, 800, 1600], 1300), [
        [0, 2, 3],
      ]);
      expect(smallestExplanations([100, 200, 400, 800, 1600], 2700), [
        [0, 1, 3, 4],
      ]);
      expect(smallestExplanations([100, 200], 999), isEmpty);
    });
  });

  group('statement checkpoints', () {
    // Meridian Card, posting delay 3 days (Example 9). The Oct 6 – Nov 5 statement closes at
    // −1,260.70; the scan saw three payments of Nov 3–5 that the statement doesn't list.
    List<ExternalRowInput> scanned({bool nextStatement = false}) => [
          x("open", -1260.70, DateTime(2026, 10, 10),
              link: "t:open", booked: DateTime(2026, 10, 10), confirmed: true),
          x("cafe", -12.00, DateTime(2026, 11, 5), link: "t:cafe"),
          x("zip", -18.20, DateTime(2026, 11, 4),
              link: "t:zip",
              booked: nextStatement ? DateTime(2026, 11, 6) : null,
              confirmed: nextStatement),
          x("book", -41.30, DateTime(2026, 11, 3),
              link: "t:book",
              booked: nextStatement ? DateTime(2026, 11, 6) : null,
              confirmed: nextStatement),
        ];
    List<CashcavalRowInput> cashcaval() => [
          k("open", -1260.70, DateTime(2026, 10, 10)),
          k("cafe", -12.00, DateTime(2026, 11, 5, 9)),
          k("zip", -18.20, DateTime(2026, 11, 4, 18)),
          k("book", -41.30, DateTime(2026, 11, 3, 12)),
        ];
    BalanceRowInput closing(String key, double amount, DateTime start, DateTime end) =>
        BalanceRowInput(
          key: key,
          type: ExternalBalanceType.statementClosing,
          amount: amount,
          referenceDate: end,
          periodStart: start,
        );

    test('Example 9: payments waiting for the next statement are left out of Cashcaval\'s side', () {
      BalanceReconciler reconciler = BalanceReconciler(
        checkInput(
          shown: plain(),
          from: DateTime(2026, 10, 1),
          card: true,
          balances: [closing("nov", -1260.70, DateTime(2026, 10, 6), DateTime(2026, 11, 5))],
          externals: scanned(),
          cashcaval: cashcaval(),
          postingDelay: 3,
        ),
        now: DateTime(2026, 11, 8),
      );
      StatementCheckpoint checkpoint = reconciler.statementCheckpoints().single;
      expect(checkpoint.point.cashcavalWithAll, closeTo(-1332.20, 1e-9));
      expect(checkpoint.point.leftOut, closeTo(-71.50, 1e-9));
      expect(checkpoint.point.cashcaval, closeTo(-1260.70, 1e-9));
      expect(checkpoint.point.waiting.toSet(), {"cafe", "zip", "book"});
      expect(checkpoint.agrees, isTrue);
    });

    test('the next statement keeps the older checkpoint and shows the payment it lacks', () {
      BalanceReconciler reconciler = BalanceReconciler(
        checkInput(
          shown: plain(),
          from: DateTime(2026, 10, 1),
          card: true,
          balances: [
            closing("nov", -1260.70, DateTime(2026, 10, 6), DateTime(2026, 11, 5)),
            closing("dec", -1320.20, DateTime(2026, 11, 6), DateTime(2026, 12, 5)),
          ],
          externals: scanned(nextStatement: true),
          cashcaval: cashcaval(),
          postingDelay: 3,
        ),
        now: DateTime(2026, 12, 8),
      );
      List<StatementCheckpoint> checkpoints = reconciler.statementCheckpoints();
      expect(checkpoints.map((c) => c.row.key), ["dec", "nov"]);
      // Nov 5: ZipRide and BookNook posted on Nov 6, Café Luna's window runs past Nov 5.
      expect(checkpoints[1].agrees, isTrue);
      // Dec 5: Café Luna should have posted by Nov 8 and isn't on the statement.
      expect(checkpoints[0].agrees, isFalse);
      expect(checkpoints[0].point.difference, closeTo(12.00, 1e-9));
      expect(checkpoints[0].point.waiting, isEmpty);
    });
  });

  group('loading', () {
    late FinanceDatabase db;

    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      global.sharedPreferences = await SharedPreferences.getInstance();
    });

    setUp(() async {
      await loadTestSettings({"selectedWalletPk": "card"});
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value("card"), name: "Card", order: 0, currency: Value("ron")));
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value("current"), name: "Current", order: 1, currency: Value("ron")));
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value("food"), name: "Food", order: 0));
    });
    tearDown(() => db.close());

    test('linking sets the card defaults, and a bank account shows the balance', () async {
      ExternalAccount card = await db.externalAccountsDao.createAccount(
        walletPk: "card",
        currency: "ron",
        name: "Northbank card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 11, 1),
      );
      ExternalAccount current = await db.externalAccountsDao.createAccount(
        walletPk: "current",
        currency: "ron",
        name: "Northbank current",
        kind: ExternalAccountKind.bankAccount,
        matchFrom: DateTime(2026, 11, 1),
      );
      expect(card.shownBalanceMode, ExternalShownBalanceMode.availableCredit);
      expect(card.offsetAppliesTo, cardOffsetAppliesTo);
      expect(card.shownIncludesPending, isTrue);
      expect(current.shownBalanceMode, ExternalShownBalanceMode.balance);
      expect(current.offsetAppliesTo, defaultOffsetAppliesTo(card: false));
    });

    test('a statement\'s closing balance and a reading load as balances', () async {
      ExternalAccountsDao dao = db.externalAccountsDao;
      ExternalAccount account = await dao.createAccount(
        walletPk: "card",
        currency: "ron",
        name: "Meridian Card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      );
      ExternalSource source = await dao.sourceOfKind(
        account.externalAccountPk,
        ExternalSourceKind.statement,
        label: "Statements",
      );
      await db.into(db.externalImports).insert(ExternalImportsCompanion.insert(
            externalImportPk: Value("imp"),
            externalSourceFk: source.externalSourcePk,
            externalAccountFk: account.externalAccountPk,
            periodStart: DateTime(2026, 10, 6),
            periodEnd: DateTime(2026, 11, 5),
            complete: true,
            status: ExternalImportStatus.applied,
            closingBalance: Value(-1260.70),
            totalsCheck: ExternalTotalsCheck.passed,
            rowCount: 0,
          ));
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value("t1"),
            name: "Opening",
            amount: -1260.70,
            note: "",
            categoryFk: "food",
            walletFk: Value("card"),
            dateCreated: Value(DateTime(2026, 10, 10)),
            paid: Value(true),
          ));
      await dao.saveOffset(
        accountPk: account.externalAccountPk,
        effectiveFrom: DateTime(2026, 3, 1),
        amount: 5000,
      );
      String readingPk = await dao.saveReading(
        accountPk: account.externalAccountPk,
        amount: 3739.30,
        referenceDate: DateTime(2026, 11, 7, 9),
      );
      BalanceCheckData data = await loadBalanceCheck(
        db,
        (await dao.getAccount(account.externalAccountPk))!,
        now: DateTime(2026, 11, 7, 10),
      );
      expect(data.checkpoints.single.importPk, "imp");
      expect(data.checkpoints.single.agrees, isTrue);
      expect(data.check.basis!.key, readingPk);
      expect(data.check.kind, BalanceCheckKind.ok);
      expect((await dao.getBalance(readingPk))!.enteredByUser, isTrue);

      await dao.deleteReading(readingPk);
      expect(await dao.getBalance(readingPk), isNull);
      List<DeleteLog> logs = await db.select(db.deleteLogs).get();
      expect(logs.map((l) => (l.type, l.entryPk)), [(DeleteLogType.ExternalBalance, readingPk)]);
    });
  });
}

import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/matching.dart';
import 'package:flutter_test/flutter_test.dart';

// Bank rows that fit an unpaid upcoming, subscription or repeating entry, on plain inputs
// (docs/features/external-accounts.md §7.4.2). Data is invented.
void main() {
  const MatchAccount current =
      MatchAccount(pk: "a", walletPk: "w", currency: "ron", autoLink: true, decimals: 2);

  MatchExternal x(String pk, int day, double amount, String name, {Set<String> rejected = const {}}) =>
      MatchExternal(
        pk: pk,
        eventDate: DateTime(2026, 12, day),
        amount: amount,
        displayName: name,
        rejected: rejected,
      );

  MatchEntry t(String pk, int day, double total, String name, {int month = 12, String wallet = "w"}) =>
      MatchEntry(
        key: "t:" + pk,
        walletPk: wallet,
        date: DateTime(2026, month, day, 12),
        total: total,
        name: name,
      );

  MatchDue due(String pk, int day, double amount, String name,
          {bool transfer = false, bool? income}) =>
      MatchDue(
        key: "t:" + pk,
        date: DateTime(2026, 12, day, 9),
        amount: amount,
        name: name,
        transfer: transfer,
        income: income,
      );

  Map<String, MatchOutcome> run(
    List<MatchExternal> externals,
    List<MatchDue> dues, {
    List<MatchEntry> entries = const [],
    List<MatchEntry> otherEntries = const [],
    List<MatchOtherExternal> otherExternals = const [],
    Map<String, MatchPrevious> previous = const {},
  }) =>
      runMatching(MatchInput(
        account: current,
        externals: externals,
        entries: entries,
        otherEntries: otherEntries,
        otherExternals: otherExternals,
        dues: dues,
        previous: previous,
      ));

  void expectPaid(MatchOutcome? outcome, String key) {
    expect(outcome!.kind, ExternalMatchKind.markPaidSuggested);
    expect(outcome.entryKey, key);
  }

  group("a pending entry that fits better goes before", () {
    test("the same amount ten days away", () {
      Map<String, MatchOutcome> result = run(
        [x("X", 13, -49, "Streamly")],
        [due("D", 14, -49, "Streamly")],
        entries: [t("T", 3, -49, "Lunch")],
      );
      expectPaid(result["X"], "t:D");
    });

    test("the same amount in another account", () {
      Map<String, MatchOutcome> result = run(
        [x("X", 13, -49, "Streamly")],
        [due("D", 13, -49, "Streamly")],
        otherEntries: [t("T", 12, -49, "Lunch", wallet: "cash")],
      );
      expectPaid(result["X"], "t:D");
    });

    test("an entry whose amount differs", () {
      Map<String, MatchOutcome> result = run(
        [x("X", 13, -49, "Streamly")],
        [due("D", 13, -49, "Streamly")],
        entries: [t("T", 12, -48.5, "Lunch")],
      );
      expectPaid(result["X"], "t:D");
    });

    test("the same amount under another name", () {
      Map<String, MatchOutcome> result = run(
        [x("X", 13, -49, "Streamly")],
        [due("D", 13, -49, "Streamly")],
        entries: [t("T", 12, -49, "Lunch")],
      );
      expectPaid(result["X"], "t:D");
    });
  });

  test("a pending entry that fits several rows goes to the closest one", () {
    Map<String, MatchOutcome> result = run(
      [x("A", 11, -20, "Streamly Shop"), x("B", 13, -49, "Streamly")],
      [due("D", 13, -49, "Streamly")],
    );
    expectPaid(result["B"], "t:D");
    expect(result["A"]!.kind, ExternalMatchKind.none);
  });

  group("an ordinary proposal that fits as well or better stays", () {
    test("the same amount a day away, with the pending entry four days away", () {
      Map<String, MatchOutcome> result = run(
        [x("X", 13, -49, "Corner Shop")],
        [due("D", 17, -49, "Streamly")],
        entries: [t("T", 14, -49, "Lunch")],
      );
      expect(result["X"]!.kind, ExternalMatchKind.suggested);
      expect(result["X"]!.entryKey, "t:T");
    });

    test("the exact amount near by, when the pending entry has another amount and no name in common", () {
      Map<String, MatchOutcome> result = run(
        [x("X", 13, -49, "Corner Shop")],
        [due("D", 13, -50, "Phone bill")],
        entries: [t("T", 11, -49, "Lunch")],
      );
      expect(result["X"]!.entryKey, "t:T");
      // With the name on the pending entry's side, it is the better one.
      result = run(
        [x("X", 13, -49, "Phone Shop")],
        [due("D", 13, -50, "Phone bill")],
        entries: [t("T", 11, -49, "Lunch")],
      );
      expectPaid(result["X"], "t:D");
    });

    test("a transfer between linked accounts, unless the pending entry is one or has the name", () {
      List<MatchOtherExternal> other = [
        MatchOtherExternal(
            pk: "Y", accountPk: "b", currency: "ron", eventDate: DateTime(2026, 12, 13), amount: 500),
      ];
      Map<String, MatchOutcome> transfer(MatchDue pending) =>
          run([x("X", 13, -500, "Own Savings")], [pending], otherExternals: other);
      expect(transfer(due("D", 13, -500, "Rent"))["X"]!.kind, ExternalMatchKind.transferSuggested);
      expectPaid(transfer(due("D", 13, -500, "Monthly", transfer: true))["X"], "t:D");
      expectPaid(transfer(due("D", 13, -500, "Savings plan"))["X"], "t:D");
    });
  });

  test("an automatic link never gives way, and a pending entry never gets one", () {
    List<MatchEntry> entries = [t("T", 11, -49, "Streamly")];
    Map<String, MatchOutcome> result =
        run([x("X", 13, -49, "Streamly")], [due("D", 13, -49, "Streamly")], entries: entries);
    expect(result["X"]!.kind, ExternalMatchKind.autoLinked);
    expect(result["X"]!.entryKey, "t:T");
    result = run(
      [x("X", 13, -49, "Streamly")],
      [due("D", 13, -49, "Streamly")],
      previous: {"X": const MatchPrevious(kind: ExternalMatchKind.autoLinked, entryKey: "t:D")},
    );
    expectPaid(result["X"], "t:D");
  });

  test("the entry a row leaves goes to another row, as a suggestion", () {
    List<MatchExternal> rows = [x("X", 13, -49, "Streamly"), x("Y", 9, -49, "Lunch Bar")];
    List<MatchEntry> entries = [t("T", 13, -49, "Bar")];
    // Without the pending entry, the two rows compete for one entry, so neither links.
    expect(run(rows, [], entries: entries).values.map((o) => o.kind),
        isNot(contains(ExternalMatchKind.autoLinked)));
    Map<String, MatchOutcome> result =
        run(rows, [due("D", 13, -49, "Streamly")], entries: entries);
    expectPaid(result["X"], "t:D");
    expect(result["Y"]!.kind, ExternalMatchKind.suggested);
    expect(result["Y"]!.entryKey, "t:T");
  });

  test("a row of a group goes to a pending entry of its exact amount, and the group falls apart", () {
    List<MatchExternal> rows = [x("X", 13, -49, "Streamly"), x("Y", 13, -1.5, "Fee")];
    List<MatchEntry> entries = [t("T", 13, -50.5, "Payments")];
    expect(run(rows, [], entries: entries)["X"]!.kind, ExternalMatchKind.groupSuggested);
    Map<String, MatchOutcome> result =
        run(rows, [due("D", 14, -49, "Streamly")], entries: entries);
    expectPaid(result["X"], "t:D");
    expect(result["Y"]!.kind, ExternalMatchKind.none);
    // Another amount doesn't break a group that adds up.
    result = run(rows, [due("D", 14, -48, "Streamly")], entries: entries);
    expect(result["X"]!.kind, ExternalMatchKind.groupSuggested);
  });

  test("of several pending entries, the row gets the best one, then the next one", () {
    List<MatchDue> dues = [due("A", 10, -49, "Phone bill"), due("B", 15, -49, "Streamly")];
    expectPaid(run([x("X", 13, -49, "Streamly")], dues)["X"], "t:B");
    expectPaid(run([x("X", 13, -49, "Streamly", rejected: {"t:B"})], dues)["X"], "t:A");
  });

  test("reaches seven days with a close amount and three with a shared word, on both sides", () {
    ExternalMatchKind kind(int day, double amount, String name) =>
        run([x("X", 13, -49, "Streamly")], [due("D", day, amount, name)])["X"]!.kind;
    for (int side in [-1, 1]) {
      expect(kind(13 + 7 * side, -50, "Phone bill"), ExternalMatchKind.markPaidSuggested);
      expect(kind(13 + 8 * side, -49, "Streamly"), ExternalMatchKind.none);
      expect(kind(13 + 3 * side, -80, "Streamly"), ExternalMatchKind.markPaidSuggested);
      expect(kind(13 + 4 * side, -80, "Streamly"), ExternalMatchKind.none);
    }
    expect(kind(13, 49, "Streamly"), ExternalMatchKind.none);
  });

  test("a pending entry without an amount yet goes by its name and direction", () {
    ExternalMatchKind kind(bool income) => run(
          [x("X", 13, -49, "Voltix Energy")],
          [due("D", 14, 0, "Voltix", income: income)],
        )["X"]!.kind;
    expect(kind(false), ExternalMatchKind.markPaidSuggested);
    expect(kind(true), ExternalMatchKind.none);
  });

  test("the reason has the days, the names and the amounts", () {
    MatchReason reason = MatchReason.decode(
        run([x("X", 13, -52.1, "Phone Shop")], [due("D", 15, -50, "Phone bill")])["X"]!.reason);
    expect(reason.gap, 2);
    expect(reason.similarity, 0.5);
    expect(reason.amountDifference, closeTo(-2.1, 1e-9));
  });
}

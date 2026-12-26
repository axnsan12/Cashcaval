import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/matching.dart';
import 'package:flutter_test/flutter_test.dart';

// When the engine proposes a payment and the refund that cancels it out as a pair
// (docs/features/cancelled-pairs.md §3). Data is invented.
void main() {
  const MatchAccount account =
      MatchAccount(pk: "a", walletPk: "w", currency: "ron", autoLink: true, decimals: 2);

  MatchExternal x(
    String pk,
    int day,
    double amount, {
    (int, int)? time,
    String merchant = "ZIPRIDE*TRIP",
    String? name = "ZipRide",
    String? kindHint,
    Set<String> rejected = const {},
    bool suggestOnly = false,
  }) =>
      MatchExternal(
        pk: pk,
        eventDate: DateTime(2026, 12, day, time?.$1 ?? 0, time?.$2 ?? 0),
        timeKnown: time != null,
        amount: amount,
        displayName: name,
        counterparty: merchant,
        merchantKey: merchant,
        kindHint: kindHint,
        rejected: rejected,
        suggestOnly: suggestOnly,
      );

  MatchEntry t(String pk, int day, double total, {String name = "ZipRide"}) => MatchEntry(
      key: "t:" + pk, walletPk: "w", date: DateTime(2026, 12, day, 12), total: total, name: name);

  final MatchExternal payment = x("pay", 3, -14.12, time: (18, 2));
  final MatchExternal refund = x("back", 3, 14.12, time: (18, 31));
  final MatchExternal fare = x("fare", 3, -14.99, time: (18, 31));

  Map<String, MatchOutcome> run(
    List<MatchExternal> externals, {
    List<MatchEntry> entries = const [],
    List<MatchDue> dues = const [],
    List<MatchLinkedPayment> linked = const [],
    Set<String> pairable = const {},
    List<MatchPastDebit> pastDebits = const [],
    Map<String, MatchPrevious> previous = const {},
  }) =>
      runMatching(MatchInput(
        account: account,
        externals: externals,
        entries: entries,
        dues: dues,
        linkedPayments: linked,
        pairableEntries: pairable,
        pastDebits: pastDebits,
        previous: previous,
      ));

  // The other half that the engine proposes for a row, or null.
  String? otherHalf(Map<String, MatchOutcome> result, String pk) =>
      result[pk]?.kind == ExternalMatchKind.pairSuggested
          ? MatchReason.decode(result[pk]!.reason).otherExternal
          : null;

  test("a payment and its refund name each other, and the final fare stays out", () {
    Map<String, MatchOutcome> result = run([payment, refund, fare]);
    expect(otherHalf(result, "pay"), "back");
    expect(otherHalf(result, "back"), "pay");
    expect(result["back"]!.entryKey, isNull);
    expect(result["fare"]!.kind, ExternalMatchKind.none);
    MatchReason reason = MatchReason.decode(result["back"]!.reason);
    expect((reason.gap, reason.namesEqual, reason.amountDifference), (0, true, null));
  });

  test("a cancelled payment takes no transaction of another purchase", () {
    // The next evening's ride at the same price, typed before the bank lists it, and a bakery's.
    for (MatchEntry entry in [t("next", 4, -14.12), t("bakery", 1, -14.12, name: "Bakery")]) {
      Map<String, MatchOutcome> result = run([payment, refund], entries: [entry]);
      expect(otherHalf(result, "back"), "pay", reason: entry.key);
    }
    Map<String, MatchOutcome> later =
        run([payment, refund, x("ride", 4, -14.12, time: (18, 10))], entries: [t("next", 4, -14.12)]);
    expect(otherHalf(later, "back"), "pay");
    expect((later["ride"]!.kind, later["ride"]!.entryKey), (ExternalMatchKind.autoLinked, "t:next"));
  });

  test("the first amount that the user typed is free for the final fare", () {
    Map<String, MatchOutcome> result =
        run([payment, refund, fare], entries: [t("typed", 3, -14.12)]);
    expect(otherHalf(result, "pay"), "back");
    expect((result["fare"]!.kind, result["fare"]!.entryKey), (ExternalMatchKind.suggested, "t:typed"));
  });

  test("rows that the user typed both of keep their automatic links", () {
    Map<String, MatchOutcome> result =
        run([payment, refund], entries: [t("out", 3, -14.12), t("in", 3, 14.12)]);
    expect((result["pay"]!.kind, result["pay"]!.entryKey), (ExternalMatchKind.autoLinked, "t:out"));
    expect((result["back"]!.kind, result["back"]!.entryKey), (ExternalMatchKind.autoLinked, "t:in"));
  });

  test("the refund comes on the payment's day or up to three days later", () {
    bool pairs(MatchExternal a, MatchExternal b) => otherHalf(run([a, b]), b.pk) == a.pk;
    MatchExternal paid = x("a", 10, -14.12);
    expect(pairs(paid, x("b", 10, 14.12)), isTrue);
    expect(pairs(paid, x("b", 13, 14.12)), isTrue);
    expect(pairs(paid, x("b", 14, 14.12)), isFalse);
    expect(pairs(paid, x("b", 9, 14.12)), isFalse);
    // Both times are known, and the money came first.
    expect(pairs(x("a", 10, -14.12, time: (18, 0)), x("b", 10, 14.12, time: (17, 0))), isFalse);
    expect(pairs(x("a", 10, -14.12, time: (18, 0)), x("b", 10, 14.12)), isTrue);
    // Any other amount is part of a purchase or another one.
    expect(pairs(paid, x("b", 10, 14.11)), isFalse);
  });

  test("the merchants agree, and neither row is from a person or a movement of money", () {
    String? of(MatchExternal b, {MatchExternal? a}) => otherHalf(run([a ?? payment, b]), "b");
    expect(of(x("b", 3, 14.12, merchant: "ZIPRIDE REFUND", name: "Zipride Refund")), "pay");
    expect(of(x("b", 3, 14.12, merchant: "BOOKNOOK", name: "BookNook")), isNull);
    expect(of(x("b", 3, 14.12, merchant: "", name: null)), isNull);
    expect(of(x("b", 3, 14.12, kindHint: "transfer")), isNull);
    expect(of(x("b", 3, 14.12), a: x("pay", 3, -14.12, kindHint: "atm")), isNull);
    MatchExternal friend(String pk, double amount) =>
        x(pk, 3, amount, merchant: "TUDOR SAVA", name: "Tudor Sava", kindHint: "transfer");
    expect(otherHalf(run([friend("a", -60), friend("b", 60)]), "b"), isNull);
  });

  test("two payments and one refund make one pair, with the nearest payment before the refund", () {
    MatchExternal earlier = x("early", 3, -14.12, time: (9, 0));
    Map<String, MatchOutcome> result = run([earlier, payment, refund]);
    expect(otherHalf(result, "back"), "pay");
    expect(result["early"]!.kind, ExternalMatchKind.none);
    // Two refunds take one payment each.
    result = run([earlier, payment, refund, x("back2", 3, 14.12, time: (19, 0))]);
    expect(otherHalf(result, "back"), "pay");
    expect(otherHalf(result, "back2"), "early");
  });

  test("a linked payment keeps its link, and only the refund names it", () {
    Map<String, MatchOutcome> result =
        run([refund, fare], linked: [MatchLinkedPayment(payment, "t:added")]);
    expect((otherHalf(result, "back"), result["back"]!.entryKey), ("pay", "t:added"));
    expect(result.containsKey("pay"), isFalse);

    // An open payment goes first, however near the linked one is.
    result = run([x("open", 2, -14.12), refund], linked: [MatchLinkedPayment(payment, "t:added")]);
    expect(otherHalf(result, "back"), "open");

    // An automatic link stays until the user decides.
    MatchInput auto(Set<String> pairable) => MatchInput(
          account: account,
          externals: [payment, refund],
          entries: [t("typed", 3, -14.12)],
          pairableEntries: pairable,
          previous: {
            "pay": const MatchPrevious(kind: ExternalMatchKind.autoLinked, entryKey: "t:typed"),
          },
          pastDebits: [
            MatchPastDebit(
                merchantKey: "ZIPRIDE*TRIP",
                eventDate: payment.eventDate,
                amount: -14.12,
                entryKey: "t:typed"),
          ],
        );
    result = runMatching(auto({"t:typed"}));
    expect(result["pay"]!.kind, ExternalMatchKind.autoLinked);
    expect((otherHalf(result, "back"), result["back"]!.entryKey), ("pay", "t:typed"));
    // A receipt or a transfer can't let go of its bank row, so the refund card stays.
    result = runMatching(auto({}));
    expect(result["pay"]!.kind, ExternalMatchKind.autoLinked);
    expect(result["back"]!.kind, ExternalMatchKind.refundSuggested);
  });

  test("a pair that the user turned down isn't proposed again", () {
    expect(
        otherHalf(run([payment, x("back", 3, 14.12, rejected: {pairRejectionKey("pay")})]), "back"),
        isNull);
    expect(otherHalf(run([x("pay", 3, -14.12, rejected: {pairRejectionKey("back")}), refund]), "back"),
        isNull);
  });

  test("a bill that is due doesn't take a cancelled payment", () {
    Map<String, MatchOutcome> result = run([payment, refund], dues: [
      MatchDue(key: "t:bill", date: DateTime(2026, 12, 3), amount: -14.12, name: "ZipRide pass"),
    ]);
    expect(otherHalf(result, "pay"), "back");
  });

  test("a row whose pair no longer holds is never linked without asking", () {
    MatchExternal half = x("pay", 3, -14.12, time: (18, 2), suggestOnly: true);
    for (Map<String, MatchPrevious> previous in [
      const <String, MatchPrevious>{},
      {"pay": const MatchPrevious(kind: ExternalMatchKind.autoLinked, entryKey: "t:typed")},
    ]) {
      Map<String, MatchOutcome> result =
          run([half], entries: [t("typed", 3, -14.12)], previous: previous);
      expect((result["pay"]!.kind, result["pay"]!.entryKey), (ExternalMatchKind.suggested, "t:typed"));
    }
  });
}

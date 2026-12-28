import 'package:budget/struct/external/aiReconcile.dart';
import 'package:budget/struct/external/reconcilePairs.dart';
import 'package:flutter_test/flutter_test.dart';

// What the suggestions of a reconciliation explain (EA10, docs/features/external-accounts.md §7.8), and the stored form
// of a suggestion. Data is invented.

ReconcileRow _row(ReconcileSide side, String key, int day, double amount, String text) => ReconcileRow(
      side: side,
      key: key,
      date: DateTime(2026, 11, 5 + day),
      amount: amount,
      text: text,
    );
ReconcileRow x(String key, int day, double amount, [String text = "SHOP"]) =>
    _row(ReconcileSide.bank, key, day, amount, text);
ReconcileRow c(String key, int day, double amount, [String text = "Shop"]) =>
    _row(ReconcileSide.cashcaval, key, day, amount, text);
ReconcileRow linked(String key, int day, double amount, [String text = "Shop"]) =>
    _row(ReconcileSide.linked, key, day, amount, text);
ReconcileRow o(String key, int day, double amount, [String text = "Shop"]) =>
    _row(ReconcileSide.other, key, day, amount, text);

ReconcileInput input({
  List<ReconcileRow> banks = const [],
  List<ReconcileRow> own = const [],
  double? difference,
  Map<String, double> newer = const {},
  int decimals = 2,
}) =>
    ReconcileInput(
      accountPk: "acc",
      currency: "ron",
      decimals: decimals,
      difference: difference,
      newer: newer,
      banks: banks,
      cashcaval: own,
      maskSeed: 7,
    );

// A combination that the model is sure of.
JudgedCandidate sure(ReconcileKind kind, List<ReconcileRow> rows) =>
    (candidate: ReconcileCandidate(kind, rows), certainty: 0.94);

void main() {
  group("the outcome", () {
    ReconcileInput i = input(
      difference: -100.00,
      banks: [
        x("pair", 4, -30.00),
        x("fee", 5, -12.50),
        x("twin", 6, -19.30),
        x("moved", 7, -84.00),
      ],
      own: [
        c("c-pair", 4, -30.00),
        c("c-twin1", 6, -19.30),
        c("c-twin2", 6, -19.30),
        c("c-extra", 9, -40.00),
      ],
    );

    // Everything that belongs together in `i`.
    List<JudgedCandidate> picked = [
      sure(ReconcileKind.link, [i.banks[0], i.cashcaval[0]]),
      sure(ReconcileKind.duplicate, [i.banks[2], i.cashcaval[1], i.cashcaval[2]]),
      sure(ReconcileKind.wrongAccount, [i.banks[3], o("o-moved", 7, -84.00)]),
    ];

    test("explains the difference with exact sums", () {
      ReconcileOutcome outcome = reconcileOutcome(picked, i, now: DateTime(2026, 12, 1));
      expect(outcome.suggestions.map((s) => s.kind).toSet(),
          {ReconcileKind.link, ReconcileKind.duplicate, ReconcileKind.wrongAccount});
      expect(outcome.missing, ["fee"]);
      ReconcileBreakdown b = outcome.breakdown;
      expect([b.duplicates.count, b.duplicates.amount], [1, 19.30]);
      expect([b.wrongAccount.count, b.wrongAccount.amount], [1, -84.00]);
      expect([b.missing.count, b.missing.amount], [1, -12.50]);
      expect([b.extra.count, b.extra.amount], [1, 40.00]);
      expect(b.unexplained(-100.00), closeTo(-62.80, 1e-9));
      AiSuggestion twins = outcome.suggestions.firstWhere((s) => s.kind == ReconcileKind.duplicate);
      expect(twins.externalPks, ["twin"]);
      expect(twins.entryKeys, ["c-twin1", "c-twin2"]);
    });

    test("the shares add up to the difference when nothing else is wrong", () {
      // The bank's rows less Cashcaval's: what the balances differ by when the rest agrees.
      double sum(List<ReconcileRow> rows) => rows.fold(0.0, (total, r) => total + r.amount);
      for (List<JudgedCandidate> found in [const <JudgedCandidate>[], picked]) {
        expect(reconcileOutcome(found, i).breakdown.unexplained(sum(i.banks) - sum(i.cashcaval)), closeTo(0, 1e-9),
            reason: "${found.length} found");
      }
    });

    test("an entry after the last balance waits, unless a suggestion uses it", () {
      // The bank has a fee that Cashcaval lacks, and Cashcaval an old entry of 7.00 too many. After the
      // last balance come the coffee, which the bank has too, 40.00 that it doesn't have yet, 9.00 that the
      // request leaves out, and the second half of the rent.
      ReconcileInput i = input(
        difference: -12.50 + 7.00 + 40.00 + 9.00 + 300.00 + 200.00,
        banks: [x("coffee", 8, -5.00), x("fee", 3, -12.50)],
        own: [
          c("c-coffee", 8, -5.00),
          c("c-new", 9, -40.00),
          c("c-rent", 9, -500.00),
          c("c-old", 2, -7.00),
        ],
        newer: {"c-coffee": -5.00, "c-new": -40.00, "c-cut": -9.00, "c-rent": -300.00},
      );
      ReconcileOutcome paired = reconcileOutcome([sure(ReconcileKind.link, [i.banks[0], i.cashcaval[0]])], i);
      expect(paired.suggestions.single.entryKeys, ["c-coffee"]);
      // The headline and the shares: 12.50 is missing, the old entry and the rent's first half are extra.
      expect(paired.difference, closeTo(194.50, 1e-9));
      expect([paired.breakdown.missing.count, paired.breakdown.missing.amount], [1, -12.50]);
      expect([paired.breakdown.extra.count, paired.breakdown.extra.amount], [2, 207.00]);
      expect(paired.breakdown.unexplained(paired.difference!), closeTo(0, 1e-9));

      // Without the suggestion the coffee waits too, and its bank row is missing.
      ReconcileOutcome alone = reconcileOutcome(const [], i);
      expect(alone.difference, closeTo(189.50, 1e-9));
      expect([alone.breakdown.missing.count, alone.breakdown.missing.amount], [2, -17.50]);
      expect([alone.breakdown.extra.count, alone.breakdown.extra.amount], [2, 207.00]);
      expect(alone.breakdown.unexplained(alone.difference!), closeTo(0, 1e-9));
    });

    test("no difference is left when only waiting entries make it up", () {
      ReconcileInput i = input(
        difference: 40.00,
        banks: [x("coffee", 8, -5.00)],
        own: [c("c-coffee", 8, -5.00), c("c-new", 9, -40.00)],
        newer: {"c-coffee": -5.00, "c-new": -40.00},
      );
      expect(reconcileOutcome([sure(ReconcileKind.link, [i.banks[0], i.cashcaval[0]])], i).difference, isNull);
    });

    test("the twin of a linked entry takes no bank row, and leaves none unexplained", () {
      ReconcileInput i = input(own: [c("extra", 4, -5.00)], difference: 5.00);
      ReconcileOutcome outcome = reconcileOutcome([
        sure(ReconcileKind.duplicate, [linked("kept", 4, -5.00), i.cashcaval.single]),
      ], i);
      AiSuggestion s = outcome.suggestions.single;
      expect([s.linkedKey, s.entryKeys, s.externalPks], ["kept", ["extra"], []]);
      expect(s.fingerprint, "duplicate:extra,kept");
      expect(AiSuggestion.fromJson(s.toJson())!.linkedKey, "kept");
      expect(outcome.breakdown.extra.count, 0);
      expect(outcome.breakdown.unexplained(5.00), 0);
    });

    test("the stored form reads back, and a percentage never says certain", () {
      ReconcileBreakdown b = reconcileBreakdown(i, const []);
      expect(ReconcileBreakdown.fromJson(b.toJson())!.toJson(), b.toJson());
      AiSuggestion made(double certainty) => AiSuggestion(
          kind: ReconcileKind.link, accountPk: "acc", certainty: certainty, daysApart: 2,
          createdAt: DateTime(2026, 12, 1), externalPks: ["x"], entryKeys: ["c"]);
      AiSuggestion back = AiSuggestion.fromJson(made(0.947).toJson())!;
      expect([back.percent, back.daysApart, back.fingerprint], [94, 2, "link:c,x"]);
      expect(made(0.9999).percent, 99);
      // A suggestion with Gemini's own reason comes from an earlier version.
      expect(
        AiSuggestion.fromJson({"kind": "link", "account": "acc", "reason": "Same.", "at": 1}),
        isNull,
      );
    });
  });
}

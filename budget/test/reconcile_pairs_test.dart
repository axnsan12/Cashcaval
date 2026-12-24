import 'package:budget/struct/external/geminiReconcile.dart';
import 'package:budget/struct/external/reconcilePairs.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:flutter_test/flutter_test.dart';

// Which rows of a reconciliation can belong together (EA10, docs/features/external-accounts.md §7.8):
// the combinations that the amounts and dates allow, the question about each, the ones that become
// suggestions, and what they explain. Data is invented.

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
  List<ReconcileRow> settled = const [],
  List<ReconcileRow> others = const [],
  List<String> people = const [],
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
      linked: settled,
      others: others,
      knownNames: people,
      maskSeed: 7,
    );

List<String> described(Iterable<ReconcileCandidate> candidates) =>
    [for (ReconcileCandidate k in candidates) "${k.kind.wireName} ${k.rows.map((r) => r.key).join("+")}"];

void main() {
  group("combinations", () {
    List<String> found(ReconcileInput i, {Set<String> rejected = const {}}) =>
        described(reconcileCandidates(i, rejected: rejected));

    test("a bank row and an entry need the same amount and at most twelve days between them", () {
      expect(
        found(input(
          banks: [x("x1", 14, -5.00)],
          own: [c("near", 2, -5.00), c("far", 0, -5.00), c("cent", 14, -5.01), c("in", 14, 5.00)],
          others: [o("other", 26, -5.00), o("late", 27, -5.00)],
        )),
        ["link x1+near", "wrong_account x1+other"],
      );
    });

    test("amounts are compared in minor units, whatever the floating point sum is", () {
      expect(
        found(input(banks: [x("x1", 1, -0.1), x("x2", 1, -0.2)], own: [c("c1", 1, -0.3)])),
        ["group x1+x2+c1"],
      );
      expect(found(input(banks: [x("x1", 1, -1200)], own: [c("c1", 1, -1200)], decimals: 0)), ["link x1+c1"]);
    });

    test("two entries are a duplicate only when the bank has fewer rows of the amount", () {
      List<ReconcileRow> own = [c("c1", 3, -5.00), c("c2", 4, -5.00), c("c3", 6, -5.00)];
      expect(found(input(own: own)), ["duplicate c1+c2"], reason: "a day apart at most");
      expect(
        found(input(banks: [x("x1", 4, -5.00)], own: own.take(2).toList())),
        ["link x1+c1", "link x1+c2", "duplicate c1+c2"],
      );
      expect(
        found(input(banks: [x("x1", 4, -5.00), x("x2", 4, -5.00)], own: own.take(2).toList())),
        isNot(contains("duplicate c1+c2")),
      );
    });

    test("an entry can be a duplicate of a linked one, unless a bank row is left for it", () {
      ReconcileInput twin({List<ReconcileRow> banks = const []}) => input(
            banks: banks,
            own: [c("extra", 4, -5.00)],
            settled: [linked("kept", 4, -5.00), linked("old", 1, -5.00)],
          );
      expect(found(twin()), ["duplicate kept+extra"]);
      expect(found(twin(banks: [x("x1", 4, -5.00)])), ["link x1+extra"]);
    });

    test("a group has two or three bank rows, at most three days apart", () {
      ReconcileInput i = input(
        banks: [x("x1", 5, -10.00), x("x2", 6, -1.50), x("x3", 8, -0.50), x("x4", 9, -1.50)],
        own: [c("two", 6, -11.50), c("three", 6, -12.00)],
      );
      expect(found(i), ["group x1+x2+two", "group x1+x2+x3+three"], reason: "x4 is four days after x1");
    });

    test("a combination that the user rejected is not asked about again", () {
      ReconcileInput i = input(banks: [x("x1", 4, -5.00)], own: [c("c1", 3, -5.00), c("c2", 4, -5.00)]);
      String link = reconcileFingerprint(ReconcileKind.link, ["c1", "x1"]);
      expect(found(i, rejected: {link}), ["link x1+c2", "duplicate c1+c2"]);
      // The duplicate was rejected together with its bank row.
      String twins = reconcileFingerprint(ReconcileKind.duplicate, ["x1", "c1", "c2"]);
      expect(found(i, rejected: {twins}), ["link x1+c1", "link x1+c2"]);
    });

    test("a hundred rows on each side are compared quickly", () {
      Stopwatch watch = Stopwatch()..start();
      reconcileCandidates(input(
        banks: [for (int i = 0; i < 100; i++) x("x$i", i % 3, -1.0 * (i % 9 + 1))],
        own: [for (int i = 0; i < 100; i++) c("c$i", i % 3, -1.0 * (i % 27 + 1))],
      ));
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    });
  });

  group("the request", () {
    List<ReconcileCandidate> all(ReconcileInput i) => reconcileCandidates(i);

    test("asks about the texts alone, without amounts, dates or rows that fit nothing", () {
      ReconcileInput i = input(
        banks: [x("x1", 4, -61.37, 'CAFE "LUNA"'), x("x2", 4, -99.99, "NOTHING LIKE IT")],
        own: [c("c1", 4, -61.37, "Coffee | cake"), c("c2", 4, -12.34, "Unrelated")],
      );
      GeminiRequest request = buildReconcileRequest(all(i), i, model: "m", hidden: false);
      expect(request.modelKind, GeminiModelKind.decision);
      expect(request.data, isEmpty);
      GeminiQuestion question = request.questions!.single;
      expect(question.text,
          "The bank printed \"CAFE 'LUNA'\". The user's title is \"Coffee cake\". Can both be the same payment?");
      String sent = "${request.instructions} ${question.text} ${question.yes} ${question.no}";
      for (String absent in ["61.37", "2026", "x1", "NOTHING", "Unrelated"]) {
        expect(sent, isNot(contains(absent)));
      }
    });

    test("hides names and long numbers alike in every question, unless the user turned that off", () {
      ReconcileInput i = input(
        banks: [x("x1", 4, -5.00, "Tudor Sava · invoice 90314477"), x("x2", 4, -7.00, "Tudor Sava")],
        own: [c("c1", 4, -5.00, "Tudor invoice 90314477"), c("c2", 4, -7.00, "Pizza")],
        people: ["Tudor Sava"],
      );
      GeminiRequest hidden = buildReconcileRequest(all(i), i, model: "m");
      String texts = hidden.questions!.map((q) => q.text).join("\n");
      expect(texts, isNot(contains("Tudor")));
      expect(texts, isNot(contains("90314477")));
      expect("Person 1".allMatches(texts), hasLength(3));
      Set<String> numbers = {for (RegExpMatch m in RegExp(r"\d{8}").allMatches(texts)) m[0]!};
      expect(numbers, hasLength(1), reason: "the invoice has one replacement");
      expect(hidden.instructions, endsWith(reconcileHiddenContext));
      expect(reconcileRequestLeaks(hidden, i.knownNames), isEmpty);

      GeminiRequest shown = buildReconcileRequest(all(i), i, model: "m", hidden: false);
      expect(shown.questions!.first.text, contains("Tudor Sava · invoice 90314477"));
      expect(shown.instructions, reconcileQuestionContext);
      expect(reconcileRequestLeaks(shown, i.knownNames), ["Tudor Sava"]);
    });

    test("the app's own words are no leak", () {
      ReconcileInput i = input(
        banks: [x("x1", 4, -5.00, "Will Bank · transfer")],
        own: [c("c1", 4, -5.00, "lunch")],
        people: ["Will Bank", "Ana Person"],
      );
      GeminiRequest request = buildReconcileRequest(all(i), i, model: "m");
      expect(request.questions!.single.text, startsWith("The bank printed"));
      expect(reconcileRequestLeaks(request, i.knownNames), isEmpty);
    });

    test("an entry without a title says so", () {
      ReconcileInput i = input(banks: [x("x1", 4, -5.00)], own: [c("c1", 4, -5.00, "  ")]);
      expect(buildReconcileRequest(all(i), i, model: "m").questions!.single.text, contains('"(no title)"'));
    });

    test("asks at most the limit, from the first bank row on", () {
      ReconcileInput i = input(
        banks: [for (int n = 0; n < 30; n++) x("x$n", 4, -5.00, "BANK $n.")],
        own: [for (int n = 0; n < 30; n++) c("c$n", 4, -5.00)],
      );
      List<ReconcileCandidate> candidates = all(i);
      expect(candidates, hasLength(900));
      GeminiRequest request = buildReconcileRequest(candidates, i, model: "m");
      expect(request.questions, hasLength(reconcileQuestionLimit));
      expect(request.questions!.first.text, contains("BANK 0."));
      expect(request.questions!.map((q) => q.id).toSet(), hasLength(reconcileQuestionLimit));
    });
  });

  group("suggestions", () {
    // Judges each combination by its description, and returns what is suggested.
    List<String> suggested(ReconcileInput i, Map<String, double> certainty) => described([
          for (JudgedCandidate j in pickReconcileCandidates([
            for (ReconcileCandidate k in reconcileCandidates(i))
              (candidate: k, certainty: certainty[described([k]).single] ?? 0.01),
          ]))
            j.candidate,
        ])
          ..sort();

    test("two payments of one amount go to the texts that fit them", () {
      ReconcileInput i = input(
        banks: [x("bob", 4, -5.00), x("elena", 4, -5.00)],
        own: [c("c1", 4, -5.00), c("c2", 4, -5.00)],
      );
      expect(
        suggested(i, {"link bob+c1": 0.6, "link bob+c2": 0.97, "link elena+c1": 0.9, "link elena+c2": 0.7}),
        ["link bob+c2", "link elena+c1"],
      );
    });

    test("equal payments pair by the closest day", () {
      ReconcileInput i = input(
        banks: [x("x1", 1, -5.00), x("x2", 5, -5.00)],
        own: [c("c1", 5, -5.00), c("c2", 1, -5.00)],
      );
      Map<String, double> same = {for (String k in described(reconcileCandidates(i))) k: 0.95};
      expect(suggested(i, same), ["link x1+c2", "link x2+c1"]);
    });

    test("a pair that Gemini isn't sure enough of is not suggested", () {
      ReconcileInput i = input(banks: [x("x1", 4, -5.00)], own: [c("c1", 4, -5.00)]);
      expect(suggested(i, {"link x1+c1": 0.49}), isEmpty);
      expect(suggested(i, {"link x1+c1": 0.5}), ["link x1+c1"]);
    });

    test("a duplicate takes the bank row that fits one of its entries", () {
      ReconcileInput i = input(banks: [x("x1", 4, -5.00)], own: [c("c1", 4, -5.00), c("c2", 4, -5.00)]);
      expect(
        suggested(i, {"link x1+c1": 0.98, "link x1+c2": 0.4, "duplicate c1+c2": 0.8}),
        ["duplicate x1+c1+c2"],
      );
      expect(suggested(i, {"link x1+c1": 0.98, "duplicate c1+c2": 0.1}), ["link x1+c1"]);
      expect(suggested(i, {"duplicate c1+c2": 0.8}), ["duplicate c1+c2"]);
    });

    test("the twin of a linked entry takes no bank row, and leaves none unexplained", () {
      ReconcileInput i = input(own: [c("extra", 4, -5.00)], settled: [linked("kept", 4, -5.00)], difference: 5.00);
      List<ReconcileCandidate> candidates = reconcileCandidates(i);
      ReconcileOutcome outcome = reconcileOutcome(candidates, {reconcileQuestionId(0): 0.9}, i);
      GeminiSuggestion s = outcome.suggestions.single;
      expect([s.linkedKey, s.entryKeys, s.externalPks], ["kept", ["extra"], []]);
      expect(s.fingerprint, "duplicate:extra,kept");
      expect(GeminiSuggestion.fromJson(s.toJson())!.linkedKey, "kept");
      expect(outcome.breakdown.extra.count, 0);
      expect(outcome.breakdown.unexplained(5.00), 0);
      expect(reconcileCandidates(i, rejected: {s.fingerprint}), isEmpty);
    });

    test("no row is in two suggestions, also when many payments have one amount", () {
      ReconcileInput i = input(
        banks: [for (int n = 0; n < 9; n++) x("x$n", n, -5.00)],
        own: [for (int n = 0; n < 9; n++) c("c$n", n, -5.00)],
      );
      Map<String, double> same = {for (String k in described(reconcileCandidates(i))) k: 0.95};
      expect(suggested(i, same), [for (int n = 0; n < 9; n++) "link x$n+c$n"]);
    });
  });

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
      others: [o("o-moved", 7, -84.00)],
    );

    test("explains the difference with exact sums", () {
      List<ReconcileCandidate> candidates = reconcileCandidates(i);
      ReconcileOutcome outcome = reconcileOutcome(
        candidates,
        {for (int n = 0; n < candidates.length; n++) reconcileQuestionId(n): 0.94},
        i,
        now: DateTime(2026, 12, 1),
      );
      expect(outcome.suggestions.map((s) => s.kind).toSet(),
          {ReconcileKind.link, ReconcileKind.duplicate, ReconcileKind.wrongAccount});
      expect(outcome.missing, ["fee"]);
      ReconcileBreakdown b = outcome.breakdown;
      expect([b.duplicates.count, b.duplicates.amount], [1, 19.30]);
      expect([b.wrongAccount.count, b.wrongAccount.amount], [1, -84.00]);
      expect([b.missing.count, b.missing.amount], [1, -12.50]);
      expect([b.extra.count, b.extra.amount], [1, 40.00]);
      expect(b.unexplained(-100.00), closeTo(-62.80, 1e-9));
      GeminiSuggestion twins = outcome.suggestions.firstWhere((s) => s.kind == ReconcileKind.duplicate);
      expect(twins.externalPks, ["twin"]);
      expect(twins.entryKeys, ["c-twin1", "c-twin2"]);
    });

    test("the shares add up to the difference when nothing else is wrong", () {
      // The bank's rows less Cashcaval's: what the balances differ by when the rest agrees.
      double sum(List<ReconcileRow> rows) => rows.fold(0.0, (total, r) => total + r.amount);
      List<ReconcileCandidate> candidates = reconcileCandidates(i);
      for (double certainty in [0.0, 0.94]) {
        ReconcileOutcome outcome = reconcileOutcome(
            candidates, {for (int n = 0; n < candidates.length; n++) reconcileQuestionId(n): certainty}, i);
        expect(outcome.breakdown.unexplained(sum(i.banks) - sum(i.cashcaval)), closeTo(0, 1e-9),
            reason: "certainty $certainty");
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
      List<ReconcileCandidate> candidates = reconcileCandidates(i);
      ReconcileOutcome paired = reconcileOutcome(candidates, {reconcileQuestionId(0): 0.9}, i);
      expect(paired.suggestions.single.entryKeys, ["c-coffee"]);
      // The headline and the shares: 12.50 is missing, the old entry and the rent's first half are extra.
      expect(paired.difference, closeTo(194.50, 1e-9));
      expect([paired.breakdown.missing.count, paired.breakdown.missing.amount], [1, -12.50]);
      expect([paired.breakdown.extra.count, paired.breakdown.extra.amount], [2, 207.00]);
      expect(paired.breakdown.unexplained(paired.difference!), closeTo(0, 1e-9));

      // Without the suggestion the coffee waits too, and its bank row is missing.
      ReconcileOutcome alone = reconcileOutcome(candidates, const {}, i);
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
      expect(reconcileOutcome(reconcileCandidates(i), {reconcileQuestionId(0): 0.9}, i).difference, isNull);
    });

    test("the stored form reads back, and a percentage never says certain", () {
      ReconcileBreakdown b = reconcileBreakdown(i, const []);
      expect(ReconcileBreakdown.fromJson(b.toJson())!.toJson(), b.toJson());
      GeminiSuggestion made(double certainty) => GeminiSuggestion(
          kind: ReconcileKind.link, accountPk: "acc", certainty: certainty, daysApart: 2,
          createdAt: DateTime(2026, 12, 1), externalPks: ["x"], entryKeys: ["c"]);
      GeminiSuggestion back = GeminiSuggestion.fromJson(made(0.947).toJson())!;
      expect([back.percent, back.daysApart, back.fingerprint], [94, 2, "link:c,x"]);
      expect(made(0.9999).percent, 99);
      // A suggestion with Gemini's own reason comes from an earlier version.
      expect(
        GeminiSuggestion.fromJson({"kind": "link", "account": "acc", "reason": "Same.", "at": 1}),
        isNull,
      );
    });
  });
}

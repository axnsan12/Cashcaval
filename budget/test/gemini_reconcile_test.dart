import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/diagnostics/diagnosticsBundle.dart';
import 'package:budget/struct/external/geminiReconcileDiagnostics.dart';
import 'package:budget/struct/compositeTransactions.dart' show combineIntoComposite;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/geminiReconcile.dart';
import 'package:budget/struct/external/geminiSuggestionActions.dart';
import 'package:budget/struct/external/geminiSuggestionStore.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/matching.dart' show amountDiffersPass;
import 'package:budget/struct/external/reconcile.dart' show BalanceCheck, loadBalanceCheck;
import 'package:budget/struct/external/reconcilePairs.dart';
import 'package:budget/pages/external/geminiReconcileFlow.dart';
import 'package:budget/struct/gemini/digitMask.dart';
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'helpers/decision_fixture.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart' show daysAgo;
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart';

// Gemini's suggestions for unmatched rows (EA10, docs/features/external-accounts.md §5.6, §7.8): the
// pseudonymisation and the leak check, asking and storing, the device-local store, and what a
// confirmation writes. reconcile_pairs_test.dart covers which rows can belong together. Data is invented,
// and a fake HTTP client stands in for Gemini.

final DateTime anchor = DateTime(2026, 11, 5);

ReconcileRow bank(String token, int day, double amount, String text, {String? key}) => ReconcileRow(
      side: ReconcileSide.bank,
      key: key ?? "e-$token",
      date: anchor.add(Duration(days: day)),
      amount: amount,
      text: text,
    );

ReconcileRow own(String token, int day, double amount, String text, {String? key}) => ReconcileRow(
      side: ReconcileSide.cashcaval,
      key: key ?? "t:$token",
      date: anchor.add(Duration(days: day)),
      amount: amount,
      text: text,
    );

ReconcileRow other(String token, int day, double amount, String text) => ReconcileRow(
      side: ReconcileSide.other,
      key: "t:$token",
      date: anchor.add(Duration(days: day)),
      amount: amount,
      text: text,
    );

ReconcileInput sampleInput({double? difference = -31.80}) => ReconcileInput(
      accountPk: "acc",
      currency: "ron",
      decimals: 2,
      difference: difference,
      banks: [
        bank("x1", 3, -49.90, "GadgetHub"),
        bank("x2", 5, -19.30, "City Parking"),
        bank("x3", 6, 60.00, "Tudor Sava · pizza friday"),
        bank("x4", 7, -12.50, "Card fee IBAN RO49AAAA1B31007593840000"),
        bank("x5", 8, -10.00, "Interest"),
        bank("x6", 8, -1.50, "Interest tax"),
        bank("x7", 9, -84.00, "FreshMart"),
      ],
      cashcaval: [
        own("c1", 5, -49.90, "Headphones"),
        own("c2", 5, -19.30, "Parking"),
        own("c3", 5, -19.30, "Parking"),
        own("c4", 9, -11.50, "Interest"),
        own("c5", 6, 60.00, "Tudor pizza"),
      ],
      others: [other("o1", 7, -84.00, "FreshMart")],
      knownNames: ["Tudor Sava"],
    );

// What the device makes of the sample rows when Gemini says yes to every question.
ReconcileOutcome sampleOutcome({DateTime? now}) {
  ReconcileInput input = sampleInput();
  List<ReconcileCandidate> candidates = reconcileCandidates(input);
  return reconcileOutcome(
    candidates,
    {for (int i = 0; i < candidates.length; i++) reconcileQuestionId(i): 0.94},
    input,
    now: now,
  );
}

GeminiSuggestion sample(ReconcileKind kind, {DateTime? now}) =>
    sampleOutcome(now: now).suggestions.firstWhere((s) => s.kind == kind);

ReconcileRun sampleRun(DateTime at) => ReconcileRun(
      at: at,
      bankRows: 6,
      cashcavalRows: 5,
      asked: 7,
      missing: ["e-x4"],
      breakdown: sampleOutcome().breakdown,
      difference: -31.80,
    );

class FakeSecretStore implements SecretStore {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (value == null || value.isEmpty) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(setUpStatementTests);

  group('long numbers', () {
    NumberMask mask({int seed = 3}) =>
        NumberMask(seed: seed, minRun: reconcileMaskedRun, minGrouped: reconcileMaskedGrouped);

    test('changes every digit of a long run and keeps the rest', () {
      String text = "RO49AAAA1B31007593840000";
      String masked = mask().apply(text);
      expect(masked.length, text.length);
      // The short digit runs stay; the long run of 14 digits changes digit by digit.
      expect(masked.substring(0, 10), text.substring(0, 10));
      for (int i = 10; i < text.length; i++) {
        expect(masked[i], isNot(text[i]));
        expect(RegExp(r"\d").hasMatch(masked[i]), isTrue);
      }
    });

    test('keeps short numbers, separators and signs, and is repeatable', () {
      String text = "pos 4821 -1,284.60 ref 123456789";
      String masked = mask().apply(text);
      expect(masked.substring(0, text.length - 9), text.substring(0, text.length - 9));
      expect(masked.length, text.length);
      expect(masked.substring(text.length - 9), isNot(text.substring(text.length - 9)));
      expect(mask().apply(text), masked);
      expect(mask(seed: 4).apply(text), isNot(masked));
    });

    test('a number has one replacement in every text, whatever stands around it', () {
      NumberMask one = mask();
      String number = one.apply("invoice 90314477").split(" ").last;
      expect(number, isNot("90314477"));
      for (String text in [
        "PlumbFix auth 55182201 invoice 90314477",
        "90314477 paid",
        "invoice 90314477 12",
        "invoice 2026 90314477",
        "INV90314477",
      ]) {
        expect(one.apply(text), contains(number), reason: text);
      }
      expect(one.apply("invoice 90314478"), isNot(contains(number)));
    });

    test('the grouping of a number does not matter', () {
      NumberMask one = mask();
      String digits(String text) => text.replaceAll(RegExp(r"\D"), "");
      String plain = one.apply("RO 1234567890123456");
      expect(digits(one.apply("1234 5678 9012 3456")), digits(plain));
      expect(digits(one.apply("1234-5678-9012-3456")), digits(plain));
    });

    test('different numbers have different replacements', () {
      NumberMask one = mask();
      Set<String> replaced = {for (int i = 10000; i < 11000; i++) one.apply("$i")};
      expect(replaced, hasLength(1000));
    });

    test('each request draws its own replacements', () {
      ReconcileInput input() => ReconcileInput(
            accountPk: "acc", currency: "ron", decimals: 2, difference: null,
            banks: [bank("x1", 3, -5.00, "invoice 90314477 ref 7712345678901234")],
            cashcaval: [own("c1", 3, -5.00, "Invoice")]);
      ReconcileInput first = input();
      List<String> sent(ReconcileInput input) => [
            for (GeminiQuestion q
                in buildReconcileRequest(reconcileCandidates(input), input, model: "m").questions!)
              q.text,
          ];
      expect(sent(first), sent(first), reason: "the sheet and the send path show the same text");
      expect(sent(first), isNot(sent(input())));
    });
  });

  group('numbers printed in groups', () {
    String hidden(String text, [List<String> names = const []]) =>
        reconcileText(text, ReconcileHiding(names, seed: 7));
    String digits(String text) => text.replaceAll(RegExp(r"\D"), "");

    for (String number in [
      "1234 5678 9012 3456",
      "1234-5678-9012-3456",
      "0722 123 456",
      "0722-123-456",
      "0722\u2011123\u2011456",
      "+40 722 123 456",
    ]) {
      test('every digit of $number changes', () {
        String text = "card $number rent";
        String masked = hidden(text);
        expect(masked.length, text.length);
        expect(masked.replaceAll(RegExp(r"\d"), "0"), text.replaceAll(RegExp(r"\d"), "0"));
        for (int i = 0; i < digits(text).length; i++) {
          expect(digits(masked)[i], isNot(digits(text)[i]));
        }
        expect(hidden(text), masked, reason: "the preview and the request show the same text");
      });
    }

    test('a spaced IBAN keeps only its country, check digits and bank', () {
      String masked = hidden("IBAN RO49 AAAA 1B31 0075 9384 0000");
      expect(masked, startsWith("IBAN RO49 AAAA 1B"));
      for (String group in ["31 0075", "0075", "9384", "0000"]) {
        expect(masked, isNot(contains(group)));
      }
    });

    test('dates, times, amounts and short numbers stay readable', () {
      for (String text in [
        "2026-11-05",
        "05-11-2026 14:30",
        "05 11 2026 at 9:05",
        "pos 4821 -1,284.60",
        "order 12 345 678",
        "4821 - 1234 - 5678",
      ]) {
        expect(hidden(text), text);
      }
    });

    test('a number after a name leaves the name\'s placeholder alone', () {
      String masked = hidden("Tudor Sava 0722 123 456", ["Ana Pop", "Tudor Sava"]);
      expect(masked, startsWith("Person 2 "));
      expect(masked, isNot(contains("123 456")));
      expect(digits(masked), hasLength(11));
    });

    test('a number that the bank prints in a name is masked and is no leak', () {
      String name = "Tudor Sava 0722 123 456";
      ReconcileInput input = ReconcileInput(
        accountPk: "acc",
        currency: "ron",
        decimals: 2,
        difference: null,
        banks: [bank("x1", 3, -5.00, name), bank("x2", 4, -6.00, "ref 123")],
        cashcaval: [own("c1", 3, -5.00, "Pizza"), own("c2", 4, -6.00, "Fee")],
        knownNames: [name],
      );
      GeminiRequest request = buildReconcileRequest(reconcileCandidates(input), input, model: "m");
      String all = request.questions!.map((q) => q.text).join("\n");
      expect(all, contains("Person 1 "));
      expect(all, isNot(contains("0722")));
      expect(all, contains("ref 123"));
      expect(reconcileRequestLeaks(request, input.knownNames), isEmpty);
      expect(findNameLeaks(["Sava 0722"], [name]), [name]);
    });
  });

  group('names', () {
    test('a full name, its parts and accented forms are replaced', () {
      NamePseudonymiser names = NamePseudonymiser(["Tudor Sava", "Ștefan Țurcanu"]);
      expect(names.apply("TUDOR SAVA pizza"), "Person 1 pizza");
      expect(names.apply("from sava, thanks"), "from Person 1, thanks");
      expect(names.apply("stefan turcanu"), "Person 2");
      expect(names.apply("GadgetHub"), "GadgetHub");
      expect(names.apply("Sava Tudor"), "Person 1", reason: "the order of the words does not matter");
      expect(names.apply("Tudor, Stefan"), "Person 1, Person 2");
    });

    test('people who share a name keep their own placeholders', () {
      List<String> family = ["Vasile Munteanu", "Ioana Munteanu", "Andrei Popa", "Andrei Stancu"];
      NamePseudonymiser names = NamePseudonymiser(family);
      for (int i = 0; i < family.length; i++) {
        String person = "Person ${i + 1}";
        expect(names.apply("${family[i]} · transfer"), "$person · transfer");
        expect(names.apply("${family[i].split(" ").reversed.join(" ")} pizza"), "$person pizza");
      }
      // The shared part alone can be either of them.
      expect(names.apply("Munteanu rent"), "Person 1 or Person 2 rent");
      expect(names.apply("andrei"), "Person 3 or Person 4");
      expect(names.apply("Ioana"), "Person 2");
    });

    test('a name inside a longer name is its own person', () {
      NamePseudonymiser names = NamePseudonymiser(["Ana Maria Pop", "Ana Pop"]);
      expect(names.apply("Ana Pop"), "Person 2");
      expect(names.apply("Ana Maria Pop"), "Person 1");
      expect(names.apply("Pop Maria"), "Person 1");
      expect(names.apply("Ana"), "Person 1 or Person 2");
    });

    test('one person printed in two word orders is one person', () {
      NamePseudonymiser names = NamePseudonymiser(["TUDOR SAVA", "Sava Tudor", "Ana Pop"]);
      expect(names.apply("Tudor"), "Person 1");
      expect(names.apply("Ana"), "Person 2");
    });

    test('a name that many people share becomes "a person"', () {
      NamePseudonymiser names =
          NamePseudonymiser(["Maria Pop", "Maria Dinu", "Maria Lazar", "Maria Toma"]);
      expect(names.apply("Maria gift"), "a person gift");
      expect(names.apply("Maria Toma gift"), "Person 4 gift");
    });

    test('the leak check finds a name that remains, ignoring case and accents', () {
      expect(findNameLeaks(["x1 | 3 | -5.00 | Tudor paid"], ["Tudor Sava"]), ["Tudor Sava"]);
      expect(findNameLeaks(["TURCANU"], ["Ștefan Țurcanu"]), ["Ștefan Țurcanu"]);
      expect(findNameLeaks(["Tudorache"], ["Tudor Sava"]), isEmpty);
      expect(findNameLeaks(["Person 1 paid"], ["Tudor Sava"]), isEmpty);
    });

  });

  group('store', () {
    test('keeps suggestions for 30 days and drops them after that', () async {
      DateTime now = DateTime(2026, 12, 1);
      MemorySuggestionStorage storage = MemorySuggestionStorage();
      GeminiSuggestionStore store = GeminiSuggestionStore(storage: storage, clock: () => now);
      await store.replacePending("acc", [sample(ReconcileKind.link, now: now)], sampleRun(now));
      expect((await store.pending("acc")).single.percent, 94);
      ReconcileRun run = (await store.runOf("acc"))!;
      expect(run.toJson(), sampleRun(now).toJson());
      expect(run.breakdown.missing.amount, -12.50);
      expect(await store.pending("other"), isEmpty);
      GeminiSuggestionStore later = GeminiSuggestionStore(
          storage: storage, clock: () => now.add(const Duration(days: 29)));
      expect(await later.pending("acc"), hasLength(1));
      GeminiSuggestionStore expired = GeminiSuggestionStore(
          storage: storage, clock: () => now.add(const Duration(days: 31)));
      expect(await expired.pending("acc"), isEmpty);
    });

    test('a rejected suggestion leaves the list and never comes back', () async {
      DateTime now = DateTime(2026, 12, 1);
      GeminiSuggestionStore store =
          GeminiSuggestionStore(storage: MemorySuggestionStorage(), clock: () => now);
      GeminiSuggestion link = sample(ReconcileKind.link, now: now);
      GeminiSuggestion group = sample(ReconcileKind.group, now: now);
      ReconcileRun run = sampleRun(now);
      await store.replacePending("acc", [link, group], run);
      await store.reject(link);
      expect((await store.pending("acc")).map((s) => s.kind), [ReconcileKind.group]);
      expect(await store.rejected(), {link.fingerprint});
      await store.confirm(group);
      expect(await store.pending("acc"), isEmpty);
      // The rejected fingerprint outlives a new request for the account.
      await store.replacePending("acc", [], run);
      expect(await store.rejected(), {link.fingerprint});
    });

    test('forgetting an account removes all it holds and keeps the other accounts', () async {
      DateTime now = DateTime(2026, 12, 1);
      MemorySuggestionStorage storage = MemorySuggestionStorage();
      GeminiSuggestionStore store = GeminiSuggestionStore(storage: storage, clock: () => now);
      ReconcileRun run = sampleRun(now);
      GeminiSuggestion of(String account, String row) => GeminiSuggestion(
          kind: ReconcileKind.link,
          accountPk: account,
          certainty: 0.9,
          daysApart: 0,
          createdAt: now,
          externalPks: [row],
          entryKeys: ["t:$row"]);
      for (String account in ["acc", "other"]) {
        await store.replacePending(
            account, [of(account, "e-$account-1"), of(account, "e-$account-2")], run);
        await store.reject(of(account, "e-$account-1"));
      }
      await store.forgetAccount("acc");
      expect(await store.pending("acc"), isEmpty);
      expect(await store.runOf("acc"), isNull);
      expect(await store.rejected(), {of("other", "e-other-1").fingerprint});
      expect(await store.pending("other"), hasLength(1));
      expect(await store.runOf("other"), isNotNull);
      expect(storage.json, isNot(contains("e-acc")));
    });

    test('forgetting an account that the store does not know writes nothing', () async {
      MemorySuggestionStorage storage = MemorySuggestionStorage();
      await GeminiSuggestionStore(storage: storage).forgetAccount("acc");
      expect(storage.json, isNull);
    });

    test('what an earlier version stored is left out, and its rejections stay', () async {
      MemorySuggestionStorage storage = MemorySuggestionStorage()
        ..json = jsonEncode({
          "version": 1,
          "suggestions": [
            {"kind": "missing", "account": "acc", "reason": "A fee.", "at": 1796000000000, "external": ["e"]},
            {"kind": "link", "account": "acc", "reason": "Same.", "at": 1796000000000, "external": ["e"], "entries": ["t"]},
          ],
          "rejected": [{"account": "acc", "fingerprint": "link:a,b"}],
          "runs": {"acc": {"at": 1796000000000, "bank": 1, "cashcaval": 1, "dropped": 0, "summary": "A fee."}},
        });
      GeminiSuggestionStore store =
          GeminiSuggestionStore(storage: storage, clock: () => DateTime(2026, 12, 1));
      expect(await store.pending("acc"), isEmpty);
      expect(await store.runOf("acc"), isNull);
      expect(await store.rejected(), {"link:a,b"});
    });

    test('a damaged file reads as empty', () async {
      MemorySuggestionStorage storage = MemorySuggestionStorage()..json = "{not json";
      GeminiSuggestionStore store = GeminiSuggestionStore(storage: storage);
      expect(await store.pending("acc"), isEmpty);
      expect(await store.rejected(), isEmpty);
    });
  });

  group('asking', () {
    late List<http.Request> sent;
    late GeminiSuggestionStore store;
    late double Function(String question) yes;

    setUp(() async {
      await loadTestSettings();
      secretStore = FakeSecretStore()..values[geminiApiKeySecret] = "fake-key";
      sent = [];
      yes = (_) => 0.94;
      store = GeminiSuggestionStore(storage: MemorySuggestionStorage());
    });

    GeminiClient client() => GeminiClient(
        httpClient: () => MockClient((request) async {
              sent.add(request);
              return decisionResponse(request, yes);
            }));

    test('a request that holds a name is sent only with hiding off', () async {
      ReconcileInput input = sampleInput();
      List<ReconcileCandidate> candidates = reconcileCandidates(input);
      GeminiRequest shown = buildReconcileRequest(candidates, input, model: "m", hidden: false);
      await expectLater(
        sendReconcileRequest(shown, candidates, input, client: client(), store: store),
        throwsA(isA<ReconcileLeakException>()),
        reason: "hiding is on unless the caller turns it off",
      );
      expect(sent, isEmpty);
      await sendReconcileRequest(shown, candidates, input, client: client(), store: store, hidden: false);
      expect(sent.single.body, contains("Tudor Sava"));
      await sendReconcileRequest(
          buildReconcileRequest(candidates, input, model: "m"), candidates, input,
          client: client(), store: store);
      expect(sent.last.body, isNot(contains("Tudor")));
    });

    test('the suggestions, the difference and the rows left over are stored', () async {
      ReconcileInput input = sampleInput();
      List<ReconcileCandidate> candidates = reconcileCandidates(input);
      GeminiRequest request = buildReconcileRequest(candidates, input, model: "m");
      // Gemini doesn't believe that the interest and its tax belong to the entry.
      yes = (question) => question.contains("Interest tax") ? 0.2 : 0.94;
      ReconcileOutcome outcome =
          await sendReconcileRequest(request, candidates, input, client: client(), store: store);
      expect(outcome.suggestions.map((s) => s.kind), isNot(contains(ReconcileKind.group)));
      expect((await store.pending("acc")).map((s) => s.fingerprint).toSet(),
          outcome.suggestions.map((s) => s.fingerprint).toSet());
      ReconcileRun run = (await store.runOf("acc"))!;
      expect([run.asked, run.difference], [candidates.length, -31.80]);
      expect(run.missing, ["e-x4", "e-x5", "e-x6"]);

      // A rejected pair is not asked about again.
      GeminiSuggestion link = outcome.suggestions.firstWhere((s) => s.kind == ReconcileKind.link);
      await store.reject(link);
      List<ReconcileCandidate> left = reconcileCandidates(input, rejected: await store.rejected());
      expect(left, hasLength(candidates.length - 1));
    });
  });

  group('a cancelled request', () {
    late GeminiSuggestionStore store;

    setUp(() async {
      await loadTestSettings();
      secretStore = FakeSecretStore()..values[geminiApiKeySecret] = "fake-key";
      store = GeminiSuggestionStore(storage: MemorySuggestionStorage());
      reconcileAttempts = ReconcileAttempts();
    });

    GeminiClient client() => GeminiClient(
        httpClient: () => MockClient((request) async => decisionResponse(request, (_) => 0.94)));

    test('keeps the suggestions and the attempt of the earlier one', () async {
      ReconcileInput input = sampleInput();
      List<ReconcileCandidate> candidates = reconcileCandidates(input);
      GeminiRequest request = buildReconcileRequest(candidates, input, model: "m");
      await sendReconcileRequest(request, candidates, input, client: client(), store: store);
      ReconcileAttempt attempt = reconcileAttempts.of("acc")!;
      int kept = (await store.pending("acc")).length;

      // Cancelling while the answer is on its way ends the request, whatever the answer holds.
      for (bool readable in [true, false]) {
        GeminiCancellation cancellation = GeminiCancellation();
        await expectLater(
          sendReconcileRequest(request, candidates, input,
              client: GeminiClient(
                  httpClient: () => MockClient((request) async {
                        cancellation.cancel();
                        return readable ? decisionResponse(request, (_) => 0.0) : http.Response("{}", 200);
                      })),
              store: store,
              cancellation: cancellation),
          throwsA(isA<GeminiCancelledException>()),
        );
        expect(await store.pending("acc"), hasLength(kept));
        expect(reconcileAttempts.of("acc"), same(attempt));
      }
    });
  });

  group('diagnostics', () {
    late String? unreadable;
    late GeminiSuggestionStore store;

    setUp(() async {
      await loadTestSettings();
      secretStore = FakeSecretStore()..values[geminiApiKeySecret] = "fake-key";
      unreadable = null;
      store = GeminiSuggestionStore(storage: MemorySuggestionStorage());
      reconcileAttempts = ReconcileAttempts();
    });

    GeminiClient client() => GeminiClient(
        httpClient: () => MockClient((request) async {
              return unreadable == null
                  ? decisionResponse(request, (_) => 0.94)
                  : http.Response(unreadable!, 200);
            }));

    Map<String, String> unzip(DiagnosticsBundle bundle) => {
          for (ArchiveFile f in ZipDecoder().decodeBytes(bundle.toZip()))
            f.name: utf8.decode(f.content as List<int>),
        };

    late ReconcileInput input;
    late List<ReconcileCandidate> candidates;
    setUp(() {
      input = sampleInput();
      candidates = reconcileCandidates(input);
    });

    Future<ReconcileOutcome> ask({GeminiClient? through, bool hidden = true}) => sendReconcileRequest(
        buildReconcileRequest(candidates, input, model: "m", hidden: hidden), candidates, input,
        client: through ?? client(), store: store, hidden: hidden);

    test('an answer that can\'t be read is a problem that can be sent, with the answer', () async {
      unreadable = jsonEncode({
        "answers": {
          "q1": {"type": "noul", "noul": 0.5}
        }
      });
      await expectLater(ask(), throwsA(isA<GeminiException>()));
      ReconcileAttempt attempt = reconcileAttempts.of("acc")!;
      expect(attempt.hasProblem, isTrue);
      DiagnosticsBundle bundle = buildReconcileDiagnostics(attempt);
      Map<String, String> files = unzip(bundle);
      expect(files.keys, containsAll(["report.json", "request.txt", "answer.json"]));
      expect(files["request.txt"], reconcileRequestText(attempt.request));
      expect(files["request.txt"], contains("q1: The bank printed"));
      expect(files["answer.json"], contains('"q1"'));
      // The sheet describes the report in the words of this feature, not the statement's.
      expect(bundle.files.first.description, "diagnostics-file-reconcile-report");
      expect(bundle.files.map((f) => f.description), everyElement(startsWith("diagnostics-file-")));
      Map<String, Object?> report = jsonDecode(files["report.json"]!) as Map<String, Object?>;
      expect(report["kind"], "reconcile");
      expect((report["facts"] as Map)["questions"], candidates.length);
      Map answerStage = (report["stages"] as List).firstWhere((s) => s["stage"] == "answer") as Map;
      expect(answerStage["ok"], isFalse);
      expect(answerStage["detail"], "malformedAnswer");
      expect(bundle.reportHasSecret(["fake-key"]), isFalse);
      expect(bundle.encryptedFileName, startsWith("cashcaval-reconcile-"));
    });

    test('the bundle says whether names and numbers were hidden', () async {
      for (bool hidden in [true, false]) {
        await ask(hidden: hidden);
        ReconcileAttempt attempt = reconcileAttempts.of("acc")!;
        expect(attempt.hidden, hidden);
        DiagnosticsBundle bundle = buildReconcileDiagnostics(attempt);
        Map<String, String> files = unzip(bundle);
        expect(files["request.txt"]!.contains("Tudor Sava"), !hidden);
        expect(jsonDecode(files["report.json"]!)["facts"]["hidden"], hidden);
        expect(
          bundle.files.firstWhere((f) => f.name == "request.txt").description,
          "diagnostics-file-reconcile-request${hidden ? "" : "-shown"}",
        );
      }
    });

    test('a readable answer and a failed call are not offered for sending', () async {
      await ask();
      expect(reconcileAttempts.of("acc")!.hasProblem, isFalse);
      GeminiClient failing = GeminiClient(
          httpClient: () => MockClient((request) async => http.Response("{}", 429)));
      await expectLater(ask(through: failing), throwsA(isA<GeminiException>()));
      expect(reconcileAttempts.of("acc")!.hasProblem, isFalse);
    });
  });

  group('with the database', () {
    late MatchingFixture f;
    late GeminiSuggestionStore store;

    setUp(() async {
      f = MatchingFixture();
      await f.setUp(matchFrom: daysAgo(60), autoLink: false);
      await loadTestSettings({"selectedWalletPk": "card"});
      secretStore = FakeSecretStore()..values[geminiApiKeySecret] = "fake-key";
      store = GeminiSuggestionStore(storage: MemorySuggestionStorage());
    });

    tearDown(() => f.db.close());

    // Asks a Gemini that says yes to every question about `input`.
    Future<ReconcileOutcome> ask(ReconcileInput input) {
      List<ReconcileCandidate> candidates = reconcileCandidates(input);
      return sendReconcileRequest(buildReconcileRequest(candidates, input, model: "m"), candidates, input,
          client: GeminiClient(
              httpClient: () =>
                  MockClient((request) async => decisionResponse(request, (_) => 0.94))),
          store: store);
    }

    Future<void> seed() async {
      await f.notify([
        MatchingFixture.row(daysAgo(20), -49.90, "GADGETHUB", note: "headphones order 7731204455"),
        MatchingFixture.row(daysAgo(9), -12.50, "MONTHLY CARD FEE"),
        MatchingFixture.row(daysAgo(8), 60.00, "Tudor Sava", kindHint: "transfer", note: "pizza friday"),
        MatchingFixture.row(daysAgo(3), -84.00, "FRESHMART"),
      ]);
      await f.cashcaval("headphones", "Headphones", -49.90, daysAgo(14));
      await f.cashcaval("parking-a", "Parking", -19.30, daysAgo(6));
      await f.cashcaval("parking-b", "Parking", -19.30, daysAgo(6));
      await f.cashcaval("fresh", "FreshMart", -84.00, daysAgo(3), wallet: "cash");
    }

    Future<List<ExternalMatchDecision>> decisions() => f.db.select(f.db.externalMatchDecisions).get();

    test('the rows of both sides are compared, and only texts that can match go out', () async {
      await seed();
      ExternalAccount account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      ReconcileInput input = await loadReconcileInput(f.db, account);
      expect(input.banks.map((r) => r.text.toLowerCase()),
          containsAll(["gadgethub · headphones order 7731204455", "tudor sava · pizza friday"]));
      expect(input.cashcaval.map((r) => r.text), containsAll(["Headphones", "Parking"]));
      expect(input.others.map((r) => r.text), ["FreshMart"]);
      expect(input.knownNames, contains("Tudor Sava"));
      GeminiRequest request = buildReconcileRequest(reconcileCandidates(input), input, model: "m");
      String all = request.questions!.map((q) => q.text).join("\n");
      // The pizza has no entry with its amount, so nothing about it goes out.
      expect(all.toLowerCase(), isNot(contains("pizza")));
      expect(all, isNot(contains("7731204455")));
      expect(all, isNot(contains(DateTime.now().year.toString())));
      expect(all, isNot(contains("49.90")));
      expect(reconcileRequestLeaks(request, input.knownNames), isEmpty);
    });

    test('the difference leaves out what the user entered after the last balance', () async {
      await f.notify([MatchingFixture.row(daysAgo(20), -12.50, "MONTHLY CARD FEE")]);
      await f.db.externalAccountsDao.saveReading(
          accountPk: f.accountPk, amount: -12.50, referenceDate: daysAgo(10));
      await f.cashcaval("later", "Parking", -40, daysAgo(5));
      ExternalAccount account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      ReconcileInput input = await loadReconcileInput(f.db, account);
      expect(input.difference, closeTo(27.50, 1e-9));
      expect(input.newer, {"t:later": -40});
      BalanceCheck check = (await loadBalanceCheck(f.db, account)).check;
      ReconcileOutcome outcome = reconcileOutcome(reconcileCandidates(input), const {}, input);
      expect(outcome.difference, closeTo(-12.50, 1e-9));
      expect(outcome.difference, closeTo(check.differenceToExplain, 1e-9));
      expect([outcome.breakdown.missing.amount, outcome.breakdown.extra.count], [-12.50, 0]);
    });

    test('nothing is written before a confirmation, and a confirmed link writes the decision with the note', () async {
      await seed();
      ExternalAccount account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      ReconcileInput input = await loadReconcileInput(f.db, account);
      ReconcileRow x = input.banks.firstWhere((r) => r.text.toLowerCase().startsWith("gadgethub"));
      ReconcileRow c = input.cashcaval.firstWhere((r) => r.text == "Headphones");
      ReconcileOutcome outcome = await ask(input);
      expect(await decisions(), isEmpty, reason: "asking and showing write no decision");

      GeminiSuggestion s = outcome.suggestions.firstWhere((s) => s.kind == ReconcileKind.link);
      expect(await applicableSuggestions(f.db, account, [s]), [s]);
      await confirmLinkSuggestion(f.db, s);
      ExternalMatchDecision d = (await decisions()).single;
      expect(d.externalTransactionFk, x.key);
      expect(d.kind, ExternalDecisionKind.confirmed);
      expect(entryKey(d.entryRef!), c.key);
      expect(d.note, "Suggested by Gemini");
      // The row no longer fits a second suggestion.
      expect(await applicableSuggestions(f.db, account, [s]), isEmpty);
    });

    test('a confirmed row in the wrong account moves, and the rows left over are counted while open', () async {
      await seed();
      ExternalAccount account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      ReconcileInput input = await loadReconcileInput(f.db, account);
      ReconcileRow fresh = input.banks.firstWhere((r) => r.text.toLowerCase() == "freshmart");
      ReconcileOutcome outcome = await ask(input);
      await confirmWrongAccountSuggestion(
          f.db, outcome.suggestions.firstWhere((s) => s.kind == ReconcileKind.wrongAccount));
      Transaction moved = (await f.db.tryGetTransactionFromPk("fresh"))!;
      expect(moved.walletFk, "card");
      ExternalMatchDecision linked =
          (await decisions()).firstWhere((d) => d.externalTransactionFk == fresh.key);
      expect(linked.kind, ExternalDecisionKind.confirmed);
      expect(linked.note, "Suggested by Gemini");

      // The fee and the pizza have no entry. Adding one from the queue leaves the other.
      expect(outcome.missing, hasLength(2));
      expect(await countOpenBankRows(f.db, account, outcome.missing), 2);
      await quickAddExternal(f.db, outcome.missing.first, categoryPk: "fees");
      expect(await countOpenBankRows(f.db, account, outcome.missing), 1);
      expect(await countOpenBankRows(f.db, account, ["gone"]), 0);
    });

    // Runs the app's own matcher, as an import does.
    Future<ExternalAccount> matched({bool autoLink = false}) async {
      ExternalAccount account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      if (account.autoLink != autoLink) {
        await f.db.externalAccountsDao.updateAccount(account.copyWith(autoLink: autoLink));
      }
      await runMatchingForAccount(f.db, f.accountPk);
      return (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
    }

    test('Gemini judges the pairs that the matcher suggests from the amount alone', () async {
      await f.notify([
        MatchingFixture.row(daysAgo(6), -45.00, "GYM TITAN"),
        MatchingFixture.row(daysAgo(5), -30.00, "Robert Hill", kindHint: "transfer"),
        MatchingFixture.row(daysAgo(4), -30.00, "Elena Marin", kindHint: "transfer"),
      ]);
      await f.cashcaval("dentist", "Dentist checkup", -45.00, daysAgo(6));
      // The days alone pair these with the wrong person.
      await f.cashcaval("lenuta", "Lenuta pizza", -30.00, daysAgo(5));
      await f.cashcaval("bob", "Bob cinema", -30.00, daysAgo(4));
      ExternalAccount account = await matched();
      List<ExternalMatch> proposals = await f.db.select(f.db.externalMatches).get();
      expect(proposals.map((m) => m.kind), everyElement(ExternalMatchKind.suggested));
      expect(proposals, hasLength(3));

      ReconcileInput input = await loadReconcileInput(f.db, account);
      List<ReconcileCandidate> candidates = reconcileCandidates(input);
      expect(candidates, hasLength(5));
      Map<String, double> yes = {
        for (var (int i, ReconcileCandidate c) in candidates.indexed)
          reconcileQuestionId(i): {
                ("robert hill", "Bob cinema"),
                ("elena marin", "Lenuta pizza"),
              }.contains((c.rows.first.text.toLowerCase(), c.rows.last.text))
              ? 0.96
              : 0.05,
      };
      ReconcileOutcome outcome = reconcileOutcome(candidates, yes, input);
      expect(outcome.suggestions.map((s) => s.entryKeys.single).toSet(), {"t:bob", "t:lenuta"});
      expect(outcome.missing, hasLength(1), reason: "the gym has no sure match");
      // Confirming one of them replaces what the matcher suggested.
      expect(await applicableSuggestions(f.db, account, outcome.suggestions), hasLength(2));
      GeminiSuggestion bob = outcome.suggestions.firstWhere((s) => s.entryKeys.single == "t:bob");
      await confirmLinkSuggestion(f.db, bob);
      ExternalMatchDecision d = (await decisions()).single;
      expect([d.externalTransactionFk, entryKey(d.entryRef!)], [bob.externalPks.single, "t:bob"]);
    });

    test('a second entry is a duplicate of the one that the matcher linked by itself', () async {
      await f.notify([MatchingFixture.row(daysAgo(6), -19.30, "Parking")]);
      await f.cashcaval("parking-a", "Parking", -19.30, daysAgo(6));
      await f.cashcaval("parking-b", "Parking", -19.30, daysAgo(6));
      ExternalAccount account = await matched(autoLink: true);
      ReconcileInput input = await loadReconcileInput(f.db, account);
      expect(input.banks, isEmpty);
      expect([input.cashcaval.length, input.linked.length], [1, 1]);

      GeminiSuggestion s = (await ask(input)).suggestions.single;
      expect(s.kind, ReconcileKind.duplicate);
      expect(s.linkedKey, input.linked.single.key);
      expect(s.entryKeys, [input.cashcaval.single.key]);
      expect(await applicableSuggestions(f.db, account, [s]), [s]);
      // Without its link, the first entry is no proof that the second one is spare.
      await f.db.externalAccountsDao.updateAccount(account.copyWith(autoLink: false));
      await f.db.delete(f.db.externalMatches).go();
      expect(await applicableSuggestions(f.db, account, [s]), isEmpty);
    });

    test('rows that the matcher suggests something else for stay out', () async {
      await f.notify([MatchingFixture.row(daysAgo(6), -50.50, "RESTAURANT")]);
      await f.cashcaval("dinner", "Dinner", -50.00, daysAgo(6));
      ExternalAccount account = await matched();
      expect((await f.db.select(f.db.externalMatches).get()).single.pass, amountDiffersPass);
      ReconcileInput input = await loadReconcileInput(f.db, account);
      expect(input.isEmpty, isTrue);
    });

    test('an unpaid entry stays out, and a suggestion for one goes stale', () async {
      await f.notify([
        MatchingFixture.row(daysAgo(2), -49, "Streamly"),
        MatchingFixture.row(daysAgo(6), -19.30, "Garage"),
      ]);
      await f.cashcaval("bill", "Streamly", -49, daysAgo(-4),
          paid: false, type: TransactionSpecialType.subscription);
      await f.cashcaval("parking", "Parking", -19.30, daysAgo(6),
          type: TransactionSpecialType.upcoming);
      ExternalAccount account = await matched();
      ReconcileInput input = await loadReconcileInput(f.db, account);
      expect([for (ReconcileRow r in input.banks) r.text.toLowerCase()], ["garage"]);
      expect([for (ReconcileRow r in input.cashcaval) r.key], ["t:parking"]);
      GeminiSuggestion s = (await ask(input)).suggestions.single;
      expect(await applicableSuggestions(f.db, account, [s]), [s]);
      // Its payment is removed before the user confirms the card.
      await (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals("parking")))
          .write(const TransactionsCompanion(paid: Value(false)));
      expect(await applicableSuggestions(f.db, account, [s]), isEmpty);
    });

    test('a suggestion goes stale when its row is linked meanwhile', () async {
      await seed();
      ExternalAccount account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      ReconcileInput input = await loadReconcileInput(f.db, account);
      ReconcileRow x = input.banks.firstWhere((r) => r.text.toLowerCase().startsWith("gadgethub"));
      ReconcileRow c = input.cashcaval.firstWhere((r) => r.text == "Headphones");
      GeminiSuggestion s =
          (await ask(input)).suggestions.firstWhere((s) => s.kind == ReconcileKind.link);
      await linkExternal(f.db, x.key, entryRefOfKey(c.key));
      expect(await applicableSuggestions(f.db, account, [s]), isEmpty);
    });

    // Returns the "wrong account" suggestion for the FreshMart row, whose entry is in Cash.
    Future<(ExternalAccount, GeminiSuggestion)> wrongAccount() async {
      await seed();
      ExternalAccount account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      ReconcileInput input = await loadReconcileInput(f.db, account);
      GeminiSuggestion s = GeminiSuggestion(
        kind: ReconcileKind.wrongAccount,
        accountPk: f.accountPk,
        certainty: 0.9,
        daysApart: 0,
        createdAt: DateTime.now(),
        externalPks: [input.banks.firstWhere((r) => r.text.toLowerCase() == "freshmart").key],
        otherKeys: [input.others.single.key],
      );
      expect(await applicableSuggestions(f.db, account, [s]), [s]);
      return (account, s);
    }

    // Links Cash to an external account of its own, with a bank row that equals the entry.
    Future<ExternalTransaction> cashRow({required bool autoLink}) async {
      ExternalAccount cash = await f.db.externalAccountsDao.createAccount(
        walletPk: "cash",
        currency: "ron",
        name: "Southbank cash",
        kind: ExternalAccountKind.card,
        matchFrom: daysAgo(60),
      );
      await f.db.externalAccountsDao.updateAccount(cash.copyWith(autoLink: autoLink));
      ExternalSource source = await f.db.externalAccountsDao.sourceOfKind(
          cash.externalAccountPk, ExternalSourceKind.notification, label: "Notifications");
      await ExternalImporter(f.db).apply(ExternalImportRequest(
        accountPk: cash.externalAccountPk,
        sourcePk: source.externalSourcePk,
        rows: [MatchingFixture.row(daysAgo(3), -84.00, "FRESHMART")],
      ));
      await runMatchingForAccount(f.db, cash.externalAccountPk);
      return (f.db.select(f.db.externalTransactions)
            ..where((x) => x.externalAccountFk.equals(cash.externalAccountPk)))
          .getSingle();
    }

    test('a wrong account suggestion goes stale when its own account\'s bank row links the entry',
        () async {
      (ExternalAccount, GeminiSuggestion) made = await wrongAccount();
      ExternalTransaction row = await cashRow(autoLink: false);
      expect(await applicableSuggestions(f.db, made.$1, [made.$2]), [made.$2]);
      await linkExternal(f.db, row.externalTransactionPk, entryRefOfKey(made.$2.otherKeys.single));
      expect(await applicableSuggestions(f.db, made.$1, [made.$2]), isEmpty);
      expect((await loadReconcileInput(f.db, made.$1)).others, isEmpty);

      // The entry is free again after the user undoes the link.
      await unlinkExternal(f.db, row.externalTransactionPk);
      expect(await applicableSuggestions(f.db, made.$1, [made.$2]), [made.$2]);
    });

    test('a wrong account suggestion goes stale when the entry is linked automatically', () async {
      (ExternalAccount, GeminiSuggestion) made = await wrongAccount();
      ExternalTransaction row = await cashRow(autoLink: true);
      ExternalMatch match = await (f.db.select(f.db.externalMatches)
            ..where((m) => m.externalTransactionFk.equals(row.externalTransactionPk)))
          .getSingle();
      expect(match.kind, ExternalMatchKind.autoLinked);
      expect(await decisions(), isEmpty);
      expect(await applicableSuggestions(f.db, made.$1, [made.$2]), isEmpty);
    });

    // Changes the currency of a Cashcaval account.
    Future<void> setCurrency(String walletPk, String currency) =>
        (f.db.update(f.db.wallets)..where((w) => w.walletPk.equals(walletPk)))
            .write(WalletsCompanion(currency: Value(currency)));

    test('an equal number in another currency is not sent', () async {
      await seed();
      await f.cashcaval("fresh-euro", "Frischmarkt", -84.00, daysAgo(3), wallet: "euro");
      ExternalAccount account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      // The case of the currency code does not matter.
      await setCurrency("cash", "RON");
      ReconcileInput input = await loadReconcileInput(f.db, account);
      expect(input.others.map((r) => r.key), ["t:fresh"]);
      GeminiRequest request = buildReconcileRequest(reconcileCandidates(input), input, model: "m");
      expect(request.questions!.map((q) => q.text).join("\n"), isNot(contains("Frischmarkt")));
      await setCurrency("cash", "eur");
      expect((await loadReconcileInput(f.db, account)).others, isEmpty);
    });

    test('a stored wrong account suggestion in another currency does not fit', () async {
      (ExternalAccount, GeminiSuggestion) made = await wrongAccount();
      await setCurrency("cash", "RON");
      expect(await applicableSuggestions(f.db, made.$1, [made.$2]), [made.$2]);
      await setCurrency("cash", "eur");
      expect(await applicableSuggestions(f.db, made.$1, [made.$2]), isEmpty);
    });

    test('a wrong account suggestion goes stale when the entry joins a composite', () async {
      (ExternalAccount, GeminiSuggestion) made = await wrongAccount();
      await f.cashcaval("bag", "Bag", -1.00, daysAgo(3), wallet: "cash");
      await combineIntoComposite(f.db, ["fresh", "bag"]);
      expect((await f.db.tryGetTransactionFromPk("fresh"))!.compositeFk, isNotNull);
      expect(await applicableSuggestions(f.db, made.$1, [made.$2]), isEmpty);
    });
  });
}

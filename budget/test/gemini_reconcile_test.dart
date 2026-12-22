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
import 'package:budget/pages/external/geminiReconcileFlow.dart';
import 'package:budget/struct/gemini/digitMask.dart';
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/gemini/geminiPrompts.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart' show daysAgo;
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart';

// Gemini's suggestions for unmatched rows (EA10, docs/features/external-accounts.md §5.6, §7.8): the
// request, the pseudonymisation and the leak check, the on-device validation, the device-local store,
// and what a confirmation writes. Data is invented, and a fake HTTP client stands in for Gemini.

final DateTime anchor = DateTime(2026, 11, 5);

ReconcileRow bank(String token, int day, double amount, String text, {String? key}) => ReconcileRow(
      token: token,
      side: ReconcileSide.bank,
      key: key ?? "e-$token",
      date: anchor.add(Duration(days: day)),
      amount: amount,
      text: text,
    );

ReconcileRow own(String token, int day, double amount, String text, {String? key}) => ReconcileRow(
      token: token,
      side: ReconcileSide.cashcaval,
      key: key ?? "t:$token",
      date: anchor.add(Duration(days: day)),
      amount: amount,
      text: text,
    );

ReconcileRow other(String token, int day, double amount, String text) => ReconcileRow(
      token: token,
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
      anchorDay: anchor,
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

Map<String, Object?> answer(List<Map<String, Object?>> suggestions) => {"suggestions": suggestions};

Map<String, Object?> suggestion(
  String kind,
  List<String> rows, {
  String reason = "Same payment",
  Object? explains,
}) =>
    {"kind": kind, "rows": rows, "reason": reason, "explains": explains};

ReconcileOutcome validate(Object? json, {ReconcileInput? input, Set<String> rejected = const {}}) =>
    validateReconcileAnswer(json, input ?? sampleInput(), rejected: rejected, now: DateTime(2026, 12, 1));

String geminiBody(Object answer) => jsonEncode({
      "candidates": [
        {
          "content": {
            "parts": [
              {"text": jsonEncode(answer)}
            ]
          },
          "finishReason": "STOP",
        }
      ]
    });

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
            accountPk: "acc", currency: "ron", decimals: 2, anchorDay: anchor, difference: null,
            banks: [bank("x1", 3, -5.00, "invoice 90314477 ref 7712345678901234")]);
      ReconcileInput first = input();
      List<String> sent(ReconcileInput input) => buildReconcileRequest(input, model: "m").data;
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
        anchorDay: anchor,
        difference: null,
        banks: [bank("x1", 3, -5.00, name), bank("x2", 4, -6.00, "ref 123")],
        knownNames: [name],
      );
      GeminiRequest request = buildReconcileRequest(input, model: "m");
      String all = request.data.join("\n");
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
        expect(names.restore("$person paid."), "${family[i]} paid.");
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

    test('placeholders in a text are replaced by the names again', () {
      NamePseudonymiser names = NamePseudonymiser(["Tudor Sava", "Ștefan Țurcanu"]);
      expect(names.restore("Person 1 and Person 2 paid"), "Tudor Sava and Ștefan Țurcanu paid");
      expect(names.restore("Person 3 and Person 10"), "Person 3 and Person 10");
      expect(NamePseudonymiser([]).restore("Person 1"), "Person 1");
    });

    test('a suggestion\'s reason shows the real names, which stay on the device', () {
      ReconcileOutcome outcome = validate(answer([
        suggestion("link", ["x3", "c5"], reason: "Person 1 sent the pizza money."),
      ]));
      expect(outcome.suggestions.single.reason, "Tudor Sava sent the pizza money.");
    });

    test('the leak check finds a name that remains, ignoring case and accents', () {
      expect(findNameLeaks(["x1 | 3 | -5.00 | Tudor paid"], ["Tudor Sava"]), ["Tudor Sava"]);
      expect(findNameLeaks(["TURCANU"], ["Ștefan Țurcanu"]), ["Ștefan Țurcanu"]);
      expect(findNameLeaks(["Tudorache"], ["Tudor Sava"]), isEmpty);
      expect(findNameLeaks(["Person 1 paid"], ["Tudor Sava"]), isEmpty);
    });

    test('Cashcaval\'s own words in a request are no leak', () {
      List<String> people = ["Ron Long", "Bank Rows", "Ana Person"];
      ReconcileInput input = ReconcileInput(
        accountPk: "acc", currency: "ron", decimals: 2, anchorDay: anchor, difference: null,
        banks: [bank("x1", 3, -5.00, "Ron Long · transfer"), bank("x2", 3, -6.00, "Ana Person")],
        cashcaval: [own("c1", 3, -5.00, "Ron lunch")],
        knownNames: people,
      );
      GeminiRequest request = buildReconcileRequest(input, model: "m");
      expect(request.data.first, contains("Currency: RON"));
      expect(request.data.join("\n"), contains("Person 1 · transfer"));
      expect(reconcileRequestLeaks(request, people), isEmpty);
      GeminiRequest leaking = request.copyWith(data: [...request.data, "c2 | 9 | -5.00 | for ron"]);
      expect(reconcileRequestLeaks(leaking, people), ["Ron Long"]);
    });
  });

  group('request', () {
    test('holds tokens, day numbers and amounts, and hides names and long numbers', () {
      GeminiRequest request = buildReconcileRequest(sampleInput(), model: "gemini-test");
      expect(request.purpose, GeminiPurpose.reconcile);
      expect(request.instructions, geminiPrompt(GeminiPurpose.reconcile));
      String all = request.data.join("\n");
      expect(request.data.first, startsWith("Difference to explain: -31.80"));
      expect(request.data.first, contains("Hidden in the texts: names of people and long numbers"));
      expect(all, contains("x1 | 3 | -49.90 | GadgetHub"));
      expect(all, contains("c4 | 9 | -11.50 | Interest"));
      expect(all, contains("o1 | 7 | -84.00 | FreshMart"));
      // Names become placeholders, in the text and the note alike.
      expect(all, isNot(contains("Tudor")));
      expect(all, isNot(contains("Sava")));
      expect(all, contains("Person 1"));
      // A number of five digits or more is masked; the rest of the text is kept.
      expect(all, isNot(contains("31007593840000")));
      expect(all, contains("Card fee IBAN RO49AAAA"));
      // No date goes out: day numbers only.
      expect(all, isNot(contains("2026")));
      expect(reconcileRequestLeaks(request, sampleInput().knownNames), isEmpty);
    });

    test('with hiding off, the texts go out as they are and the request says so', () {
      ReconcileInput input = sampleInput();
      GeminiRequest request = buildReconcileRequest(input, model: "m", hidden: false);
      String all = request.data.join("\n");
      expect(request.data.first, contains("Hidden in the texts: nothing"));
      expect(all, contains("x3 | 6 | 60.00 | Tudor Sava · pizza friday"));
      expect(all, contains("Card fee IBAN RO49AAAA1B31007593840000"));
      expect(all, isNot(contains("Person ")));
      // The tokens and the day numbers do not depend on the switch.
      GeminiRequest hidden = buildReconcileRequest(input, model: "m");
      List<String> starts(GeminiRequest r) => [
            for (String line in r.data.skip(1).join("\n").split("\n"))
              line.split(" | ").take(3).join(" | "),
          ];
      expect(starts(request), starts(hidden));
      expect(all, isNot(contains("2026")));
      expect(request.instructions, hidden.instructions);
    });

    test('without a difference, the request says so', () {
      GeminiRequest request = buildReconcileRequest(sampleInput(difference: null), model: "m");
      expect(request.data.first, startsWith("Difference to explain: none given"));
    });

    test('the encoded body holds the instructions and the data parts, and nothing else', () {
      GeminiRequest request = buildReconcileRequest(sampleInput(), model: "m");
      Map<String, Object?> body = GeminiClient.encodeBody(request);
      List<String> texts = [
        for (Map part in (body["systemInstruction"] as Map)["parts"] as List) part["text"] as String,
        for (Map content in body["contents"] as List)
          for (Map part in content["parts"] as List) part["text"] as String,
      ];
      expect(texts, [request.instructions, ...request.data]);
      expect((body["generationConfig"] as Map)["responseSchema"], request.responseSchema);
    });

    test('the response schema lists the kinds and only the request\'s tokens', () {
      ReconcileInput input = sampleInput();
      Map schema = reconcileResponseSchema(input.byToken.keys)["properties"] as Map;
      Map item = (schema["suggestions"] as Map)["items"] as Map;
      Map properties = item["properties"] as Map;
      expect((properties["kind"] as Map)["enum"],
          ["link", "group", "duplicate", "missing", "wrong_account"]);
      expect(((properties["rows"] as Map)["items"] as Map)["enum"], input.byToken.keys.toList());
    });

    test('the response schema has a summary that Gemini writes after the suggestions', () {
      Map schema = reconcileResponseSchema(sampleInput().byToken.keys);
      expect((schema["properties"] as Map)["summary"], {"type": "STRING"});
      expect(schema["required"], containsAll(["suggestions", "summary"]));
      expect(schema["propertyOrdering"], ["suggestions", "summary"]);
      expect(reconcileInstructions, contains("summary:"));
    });

    test('the prompt is registered with a title and a description', () {
      expect(builtInGeminiPrompt(GeminiPurpose.reconcile)?.text, reconcileInstructions);
    });
  });

  group('summary', () {
    Map<String, Object?> withSummary(Object? summary) =>
        {...answer([suggestion("link", ["x1", "c1"])]), "summary": summary};

    test('is kept, trimmed, and is not a suggestion', () {
      ReconcileOutcome outcome = validate(withSummary("  The card fee is missing.\n"));
      expect(outcome.summary, "The card fee is missing.");
      expect(outcome.suggestions, hasLength(1));
      expect(outcome.dropped, 0);
    });

    test('shows the real names in place of the placeholders', () {
      ReconcileOutcome outcome = validate(withSummary("Person 1 paid for the pizza."));
      expect(outcome.summary, "Tudor Sava paid for the pizza.");
    });

    test('is cut at the limit', () {
      ReconcileOutcome outcome = validate(withSummary("a" * (reconcileSummaryLimit + 50)));
      expect(outcome.summary!.length, reconcileSummaryLimit);
    });

    test('is null when it is missing, empty, blank or not text', () {
      expect(validate(answer([suggestion("link", ["x1", "c1"])])).summary, isNull);
      expect(validate(withSummary("")).summary, isNull);
      expect(validate(withSummary("  \n ")).summary, isNull);
      expect(validate(withSummary(42)).summary, isNull);
      expect(validate(withSummary(42)).suggestions, hasLength(1));
    });
  });

  group('validation', () {
    test('keeps links, groups, duplicates, missing rows and rows in the wrong account', () {
      ReconcileOutcome outcome = validate(answer([
        suggestion("link", ["x1", "c1"]),
        suggestion("group", ["x5", "x6", "c4"], reason: "Interest and tax"),
        suggestion("duplicate", ["c2", "c3", "x2"], explains: 19.30),
        suggestion("missing", ["x4"], explains: -12.50),
        suggestion("wrong_account", ["x7", "o1"]),
      ]));
      expect(outcome.dropped, 0);
      expect(outcome.suggestions.map((s) => s.kind), ReconcileKind.values);
    });

    test('a link or a group whose amounts do not add up is dropped', () {
      ReconcileOutcome outcome = validate(answer([
        suggestion("link", ["x1", "c2"]),
        suggestion("group", ["x5", "x6", "c1"]),
      ]));
      expect(outcome.suggestions, isEmpty);
      expect(outcome.dropped, 2);
    });

    test('a group that adds up within half a minor unit is kept', () {
      ReconcileOutcome outcome = validate(answer([
        suggestion("group", ["x5", "x6", "c4"]),
      ]));
      expect(outcome.dropped, 0);
      expect(outcome.suggestions.single.kind, ReconcileKind.group);
      expect(outcome.suggestions.single.externalPks, ["e-x5", "e-x6"]);
      expect(outcome.suggestions.single.entryKeys, ["t:c4"]);
    });

    test('an unknown token is dropped', () {
      ReconcileOutcome outcome = validate(answer([
        suggestion("link", ["x1", "c99"]),
        suggestion("missing", ["x99"]),
      ]));
      expect(outcome.suggestions, isEmpty);
      expect(outcome.dropped, 2);
    });

    test('a token used in two suggestions counts once: the second suggestion is dropped', () {
      ReconcileOutcome outcome = validate(answer([
        suggestion("link", ["x1", "c1"]),
        suggestion("missing", ["x1"]),
      ]));
      expect(outcome.suggestions, hasLength(1));
      expect(outcome.suggestions.single.kind, ReconcileKind.link);
      expect(outcome.dropped, 1);
    });

    test('a token that repeats inside one suggestion is dropped', () {
      ReconcileOutcome outcome = validate(answer([
        suggestion("duplicate", ["c2", "c2"]),
      ]));
      expect(outcome.dropped, 1);
    });

    test('a duplicate needs equal amounts and dates at most a day apart', () {
      ReconcileInput input = ReconcileInput(
        accountPk: "acc",
        currency: "ron",
        decimals: 2,
        anchorDay: anchor,
        difference: -19.30,
        cashcaval: [
          own("c1", 5, -19.30, "Parking"),
          own("c2", 6, -19.30, "Parking"),
          own("c3", 8, -19.30, "Parking"),
          own("c4", 5, -19.00, "Parking"),
        ],
      );
      expect(validate(answer([suggestion("duplicate", ["c1", "c2"])]), input: input).dropped, 0);
      expect(validate(answer([suggestion("duplicate", ["c1", "c3"])]), input: input).dropped, 1);
      expect(validate(answer([suggestion("duplicate", ["c1", "c4"])]), input: input).dropped, 1);
    });

    test('a claimed explanation of the difference must equal the effect', () {
      ReconcileOutcome right = validate(answer([suggestion("missing", ["x4"], explains: -12.50)]));
      expect(right.suggestions.single.explains, -12.50);
      ReconcileOutcome wrong = validate(answer([suggestion("missing", ["x4"], explains: -12.00)]));
      expect(wrong.suggestions, isEmpty);
      expect(wrong.dropped, 1);
      // A suggestion that claims nothing gets the effect Cashcaval computed.
      ReconcileOutcome none = validate(answer([suggestion("missing", ["x4"])]));
      expect(none.suggestions.single.explains, -12.50);
      // A duplicate removes one entry: its effect is the entry's amount with the sign flipped.
      ReconcileOutcome duplicate = validate(answer([suggestion("duplicate", ["c2", "c3"])]));
      expect(duplicate.suggestions.single.explains, 19.30);
    });

    test('a malformed answer throws, a missing reason drops the suggestion', () {
      expect(() => validate({"nothing": []}), throwsA(isA<GeminiException>()));
      expect(() => validate("text"), throwsA(isA<GeminiException>()));
      ReconcileOutcome outcome = validate(answer([
        suggestion("link", ["x1", "c1"], reason: "  "),
        {"kind": "link", "rows": ["x1", "c1"]},
        {"kind": "teleport", "rows": [], "reason": "x"},
      ]));
      expect(outcome.dropped, 3);
    });

    test('a rejected suggestion is left out and counted apart', () {
      GeminiSuggestion first = validate(answer([suggestion("link", ["x1", "c1"])])).suggestions.single;
      ReconcileOutcome again = validate(
        answer([suggestion("link", ["c1", "x1"])]),
        rejected: {first.fingerprint},
      );
      expect(again.suggestions, isEmpty);
      expect(again.repeated, 1);
      expect(again.dropped, 0);
    });
  });

  group('store', () {
    GeminiSuggestion made(String kind, List<String> rows, DateTime at) =>
        validateReconcileAnswer(answer([suggestion(kind, rows)]), sampleInput(), now: at).suggestions.single;

    test('keeps suggestions for 30 days and drops them after that', () async {
      DateTime now = DateTime(2026, 12, 1);
      MemorySuggestionStorage storage = MemorySuggestionStorage();
      GeminiSuggestionStore store = GeminiSuggestionStore(storage: storage, clock: () => now);
      ReconcileRun run = ReconcileRun(
          at: now, bankRows: 6, cashcavalRows: 5, dropped: 0, summary: "The fee is missing.");
      await store.replacePending("acc", [made("link", ["x1", "c1"], now)], run);
      expect(await store.pending("acc"), hasLength(1));
      expect((await store.runOf("acc"))?.summary, "The fee is missing.");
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
      GeminiSuggestion link = made("link", ["x1", "c1"], now);
      GeminiSuggestion missing = made("missing", ["x4"], now);
      ReconcileRun run = ReconcileRun(at: now, bankRows: 6, cashcavalRows: 5, dropped: 0);
      await store.replacePending("acc", [link, missing], run);
      await store.reject(link);
      expect((await store.pending("acc")).map((s) => s.kind), [ReconcileKind.missing]);
      expect(await store.rejected(), {link.fingerprint});
      await store.confirm(missing);
      expect(await store.pending("acc"), isEmpty);
      // The rejected fingerprint outlives a new request for the account.
      await store.replacePending("acc", [], run);
      expect(await store.rejected(), {link.fingerprint});
    });

    test('forgetting an account removes all it holds and keeps the other accounts', () async {
      DateTime now = DateTime(2026, 12, 1);
      MemorySuggestionStorage storage = MemorySuggestionStorage();
      GeminiSuggestionStore store = GeminiSuggestionStore(storage: storage, clock: () => now);
      ReconcileRun run = ReconcileRun(
          at: now, bankRows: 1, cashcavalRows: 1, dropped: 0, summary: "The fee is missing.");
      GeminiSuggestion of(String account, String row) => GeminiSuggestion(
          kind: ReconcileKind.missing,
          accountPk: account,
          reason: "A fee of $account",
          createdAt: now,
          externalPks: [row]);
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

    test('a damaged file reads as empty', () async {
      MemorySuggestionStorage storage = MemorySuggestionStorage()..json = "{not json";
      GeminiSuggestionStore store = GeminiSuggestionStore(storage: storage);
      expect(await store.pending("acc"), isEmpty);
      expect(await store.rejected(), isEmpty);
    });
  });

  group('asking', () {
    late FakeSecretStore secrets;
    late List<http.Request> sent;
    late GeminiSuggestionStore store;
    late String reply;

    setUp(() async {
      await loadTestSettings();
      secrets = FakeSecretStore()..values[geminiApiKeySecret] = "fake-key";
      secretStore = secrets;
      sent = [];
      reply = geminiBody(answer([]));
      store = GeminiSuggestionStore(storage: MemorySuggestionStorage());
    });

    GeminiClient client() => GeminiClient(
        httpClient: () => MockClient((request) async {
              sent.add(request);
              return http.Response(reply, 200);
            }));

    test('a request that still holds a name is not sent', () async {
      ReconcileInput input = sampleInput();
      GeminiRequest request = buildReconcileRequest(input, model: "m");
      GeminiRequest leaking = request.copyWith(data: [...request.data, "x7 | 9 | -5.00 | Tudor Sava"]);
      await expectLater(
        sendReconcileRequest(leaking, input, client: client(), store: store),
        throwsA(isA<ReconcileLeakException>()),
      );
      expect(sent, isEmpty);
    });

    test('with hiding off, a request with a name is sent and the reason stays as it is', () async {
      ReconcileInput input = sampleInput();
      GeminiRequest request = buildReconcileRequest(input, model: "m", hidden: false);
      await expectLater(
        sendReconcileRequest(request, input, client: client(), store: store),
        throwsA(isA<ReconcileLeakException>()),
        reason: "hiding is on unless the caller turns it off",
      );
      expect(sent, isEmpty);
      reply = geminiBody({
        ...answer([suggestion("link", ["x3", "c5"], reason: "Tudor Sava sent it. Person 1 stays.")]),
        "summary": "Tudor Sava paid.",
      });
      ReconcileOutcome outcome =
          await sendReconcileRequest(request, input, client: client(), store: store, hidden: false);
      expect(sent, hasLength(1));
      expect(outcome.suggestions.single.reason, "Tudor Sava sent it. Person 1 stays.");
      expect(outcome.summary, "Tudor Sava paid.");
    });

    test('the answer is validated and stored; a rejected suggestion does not return', () async {
      ReconcileInput input = sampleInput();
      GeminiRequest request = buildReconcileRequest(input, model: "m");
      reply = geminiBody(answer([
        suggestion("link", ["x1", "c1"]),
        suggestion("link", ["x2", "c1"]),
      ]));
      ReconcileOutcome first =
          await sendReconcileRequest(request, input, client: client(), store: store);
      expect(sent, hasLength(1));
      expect(first.suggestions, hasLength(1));
      expect(first.dropped, 1);
      expect((await store.pending("acc")).single.fingerprint, first.suggestions.single.fingerprint);
      expect((await store.runOf("acc"))!.dropped, 1);

      await store.reject(first.suggestions.single);
      ReconcileOutcome second =
          await sendReconcileRequest(request, input, client: client(), store: store);
      expect(second.suggestions, isEmpty);
      expect(second.repeated, 1);
      expect(await store.pending("acc"), isEmpty);
    });
  });

  group('a cancelled request', () {
    late GeminiSuggestionStore store;
    late String reply;

    setUp(() async {
      await loadTestSettings();
      secretStore = FakeSecretStore()..values[geminiApiKeySecret] = "fake-key";
      store = GeminiSuggestionStore(storage: MemorySuggestionStorage());
      reconcileAttempts = ReconcileAttempts();
      reply = geminiBody(answer([suggestion("link", ["x1", "c1"])]));
    });

    GeminiClient client() => GeminiClient(
        httpClient: () => MockClient((request) async => http.Response(reply, 200)));

    test('keeps the suggestions and the attempt of the earlier one', () async {
      ReconcileInput input = sampleInput();
      GeminiRequest request = buildReconcileRequest(input, model: "m");
      await sendReconcileRequest(request, input, client: client(), store: store);
      ReconcileAttempt attempt = reconcileAttempts.of("acc")!;

      // Cancelling while the answer is on its way ends the request, whatever the answer holds.
      for (String late in [
        geminiBody(answer([suggestion("missing", ["x4"])])),
        geminiBody({"other": 1}),
      ]) {
        GeminiCancellation cancellation = GeminiCancellation();
        await expectLater(
          sendReconcileRequest(request, input,
              client: GeminiClient(
                  httpClient: () => MockClient((request) async {
                        cancellation.cancel();
                        return http.Response(late, 200);
                      })),
              store: store,
              cancellation: cancellation),
          throwsA(isA<GeminiCancelledException>()),
        );
        expect((await store.pending("acc")).single.kind, ReconcileKind.link);
        expect(reconcileAttempts.of("acc"), same(attempt));
      }
    });
  });

  group('diagnostics', () {
    late List<String> sent;
    late String reply;
    late GeminiSuggestionStore store;

    setUp(() async {
      await loadTestSettings();
      secretStore = FakeSecretStore()..values[geminiApiKeySecret] = "fake-key";
      sent = [];
      reply = geminiBody(answer([]));
      store = GeminiSuggestionStore(storage: MemorySuggestionStorage());
      reconcileAttempts = ReconcileAttempts();
    });

    GeminiClient client() => GeminiClient(
        httpClient: () => MockClient((request) async {
              sent.add(request.body);
              return http.Response(reply, 200);
            }));

    Map<String, String> unzip(DiagnosticsBundle bundle) => {
          for (ArchiveFile f in ZipDecoder().decodeBytes(bundle.toZip()))
            f.name: utf8.decode(f.content as List<int>),
        };

    test('a request whose answer drops suggestions keeps the request and the answer', () async {
      ReconcileInput input = sampleInput();
      GeminiRequest request = buildReconcileRequest(input, model: "m");
      reply = geminiBody(answer([
        suggestion("link", ["x1", "c1"]),
        suggestion("link", ["x2", "c1"]),
      ]));
      await sendReconcileRequest(request, input, client: client(), store: store);

      ReconcileAttempt attempt = reconcileAttempts.of("acc")!;
      expect(attempt.hasProblem, isTrue);
      DiagnosticsBundle bundle = buildReconcileDiagnostics(attempt);
      Map<String, String> files = unzip(bundle);
      expect(files.keys, containsAll(["report.json", "request.txt", "answer.json"]));
      expect(files["request.txt"], reconcileRequestText(request));
      expect(files["answer.json"], contains('"suggestions"'));
      // The sheet describes the report in the words of this feature, not the statement's.
      expect(bundle.files.first.description, "diagnostics-file-reconcile-report");
      expect(bundle.files.map((f) => f.description), everyElement(startsWith("diagnostics-file-")));
      Map<String, Object?> report = jsonDecode(files["report.json"]!) as Map<String, Object?>;
      expect(report["kind"], "reconcile");
      List stages = report["stages"] as List;
      Map checks = stages.firstWhere((s) => s["stage"] == "checks") as Map;
      expect(checks["data"], {"kept": 1, "dropped": 1, "repeated": 0, "summary": false});
      expect(bundle.reportHasSecret(["fake-key"]), isFalse);
      expect(bundle.encryptedFileName, startsWith("cashcaval-reconcile-"));
    });

    test('the bundle says whether names and numbers were hidden', () async {
      ReconcileInput input = sampleInput();
      for (bool hidden in [true, false]) {
        await sendReconcileRequest(
            buildReconcileRequest(input, model: "m", hidden: hidden), input,
            client: client(), store: store, hidden: hidden);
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

    test('an answer without a suggestions list is a problem that can be sent', () async {
      ReconcileInput input = sampleInput();
      GeminiRequest request = buildReconcileRequest(input, model: "m");
      reply = geminiBody({"other": 1});
      await expectLater(
        sendReconcileRequest(request, input, client: client(), store: store),
        throwsA(isA<GeminiException>()),
      );
      ReconcileAttempt attempt = reconcileAttempts.of("acc")!;
      expect(attempt.hasProblem, isTrue);
      Map<String, String> files = unzip(buildReconcileDiagnostics(attempt));
      expect(files["answer.json"], contains('"other"'));
      Map<String, Object?> report = jsonDecode(files["report.json"]!) as Map<String, Object?>;
      Map answerStage = (report["stages"] as List).firstWhere((s) => s["stage"] == "answer") as Map;
      expect(answerStage["ok"], isFalse);
      expect(answerStage["detail"], "malformedAnswer");
    });

    test('a clean answer and a failed call are not offered for sending', () async {
      ReconcileInput input = sampleInput();
      GeminiRequest request = buildReconcileRequest(input, model: "m");
      reply = geminiBody(answer([suggestion("link", ["x1", "c1"])]));
      await sendReconcileRequest(request, input, client: client(), store: store);
      expect(reconcileAttempts.of("acc")!.hasProblem, isFalse);

      GeminiClient failing = GeminiClient(
          httpClient: () => MockClient((request) async => http.Response("{}", 429)));
      await expectLater(
        sendReconcileRequest(request, input, client: failing, store: store),
        throwsA(isA<GeminiException>()),
      );
      expect(reconcileAttempts.of("acc")!.hasProblem, isFalse);
    });
  });

  group('with the database', () {
    late MatchingFixture f;
    late GeminiSuggestionStore store;
    late String reply;
    late List<http.Request> sent;

    setUp(() async {
      f = MatchingFixture();
      await f.setUp(matchFrom: daysAgo(60), autoLink: false);
      await loadTestSettings({"selectedWalletPk": "card"});
      secretStore = FakeSecretStore()..values[geminiApiKeySecret] = "fake-key";
      sent = [];
      reply = geminiBody(answer([]));
      store = GeminiSuggestionStore(storage: MemorySuggestionStorage());
    });

    tearDown(() => f.db.close());

    GeminiClient client() => GeminiClient(
        httpClient: () => MockClient((request) async {
              sent.add(request);
              return http.Response(reply, 200);
            }));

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

    test('the request holds the unmatched rows of both sides and no real date or name', () async {
      await seed();
      ExternalAccount account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      ReconcileInput input = await loadReconcileInput(f.db, account);
      expect(input.banks.map((r) => r.text.toLowerCase()),
          containsAll(["gadgethub · headphones order 7731204455", "tudor sava · pizza friday"]));
      expect(input.cashcaval.map((r) => r.text), containsAll(["Headphones", "Parking"]));
      expect(input.others.map((r) => r.text), ["FreshMart"]);
      expect(input.knownNames, contains("Tudor Sava"));
      GeminiRequest request = buildReconcileRequest(input, model: "m");
      String all = request.data.join("\n");
      expect(all, isNot(contains("Tudor")));
      expect(all, isNot(contains("7731204455")));
      expect(all, isNot(contains(DateTime.now().year.toString())));
      expect(reconcileRequestLeaks(request, input.knownNames), isEmpty);
    });

    test('nothing is written before a confirmation, and a confirmed link writes the decision with the note', () async {
      await seed();
      ExternalAccount account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      ReconcileInput input = await loadReconcileInput(f.db, account);
      ReconcileRow x = input.banks.firstWhere((r) => r.text.toLowerCase().startsWith("gadgethub"));
      ReconcileRow c = input.cashcaval.firstWhere((r) => r.text == "Headphones");
      reply = geminiBody(answer([suggestion("link", [x.token, c.token])]));
      GeminiRequest request = buildReconcileRequest(input, model: "m");
      ReconcileOutcome outcome =
          await sendReconcileRequest(request, input, client: client(), store: store);
      expect(outcome.suggestions, hasLength(1));
      expect(await decisions(), isEmpty, reason: "asking and showing write no decision");

      GeminiSuggestion s = outcome.suggestions.single;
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

    test('a confirmed missing row is added with the note, and a row in the wrong account moves', () async {
      await seed();
      ExternalAccount account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      ReconcileInput input = await loadReconcileInput(f.db, account);
      ReconcileRow fee = input.banks.firstWhere((r) => r.text.toLowerCase() == "monthly card fee");
      ReconcileRow fresh = input.banks.firstWhere((r) => r.text.toLowerCase() == "freshmart");
      ReconcileRow freshOther = input.others.single;
      reply = geminiBody(answer([
        suggestion("missing", [fee.token]),
        suggestion("wrong_account", [fresh.token, freshOther.token]),
      ]));
      ReconcileOutcome outcome = await sendReconcileRequest(
          buildReconcileRequest(input, model: "m"), input,
          client: client(), store: store);
      expect(outcome.suggestions, hasLength(2));
      GeminiSuggestion missing =
          outcome.suggestions.firstWhere((s) => s.kind == ReconcileKind.missing);
      GeminiSuggestion wrong =
          outcome.suggestions.firstWhere((s) => s.kind == ReconcileKind.wrongAccount);

      // The fee has no known category yet, so nothing is added and nothing is written.
      expect(await confirmMissingSuggestion(f.db, missing), isFalse);
      expect(await decisions(), isEmpty);
      expect(await confirmMissingSuggestion(f.db, missing, categoryPk: "fees"), isTrue);
      ExternalMatchDecision added = (await decisions()).single;
      expect(added.kind, ExternalDecisionKind.created);
      expect(added.note, "Suggested by Gemini");

      await confirmWrongAccountSuggestion(f.db, wrong);
      Transaction moved = (await f.db.tryGetTransactionFromPk("fresh"))!;
      expect(moved.walletFk, "card");
      ExternalMatchDecision linked =
          (await decisions()).firstWhere((d) => d.externalTransactionFk == fresh.key);
      expect(linked.kind, ExternalDecisionKind.confirmed);
      expect(linked.note, "Suggested by Gemini");
    });

    test('a suggestion goes stale when its row is linked meanwhile', () async {
      await seed();
      ExternalAccount account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
      ReconcileInput input = await loadReconcileInput(f.db, account);
      ReconcileRow x = input.banks.firstWhere((r) => r.text.toLowerCase().startsWith("gadgethub"));
      ReconcileRow c = input.cashcaval.firstWhere((r) => r.text == "Headphones");
      reply = geminiBody(answer([suggestion("link", [x.token, c.token])]));
      GeminiSuggestion s = (await sendReconcileRequest(
              buildReconcileRequest(input, model: "m"), input,
              client: client(), store: store))
          .suggestions
          .single;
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
        reason: "The card paid it.",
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
      GeminiRequest request = buildReconcileRequest(input, model: "m");
      expect(request.data.join("\n"), isNot(contains("Frischmarkt")));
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

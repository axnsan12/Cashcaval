import 'dart:convert';

import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// Stands in for Gemini in the tests that ask for a scan template. All rows and answers are invented.

// Keeps secrets in memory.
class FakeSecretStore implements SecretStore {
  final Map<String, String> values = {};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

// Answers as Gemini would for rows of the form "Name | -9,50 RON": from the rows in the request.
Map<String, Object?> answerFromRequest(String body) {
  Map request = jsonDecode(body) as Map;
  String data = (((request["contents"] as List).first as Map)["parts"] as List).first["text"] as String;
  List<Map<String, Object?>> rows = [];
  for (String line in data.split("\n")) {
    RegExpMatch? m = RegExp(r"^\[(\d+)\] (.*)$").firstMatch(line);
    if (m == null) continue;
    int number = int.parse(m.group(1)!);
    String text = m.group(2)!;
    RegExpMatch? amount = RegExp(r"(?<sign>[-+])?(?<amount>[\d.,]+) (?<currency>[A-Z]{3})").firstMatch(text);
    if (text == "Azi" || text == "Ieri") {
      rows.add({"row": number, "kind": "heading", "date_text": text});
    } else if (amount == null) {
      rows.add({"row": number, "kind": "noise"});
    } else {
      double value = double.parse(amount.namedGroup("amount")!.replaceAll(".", "").replaceAll(",", "."));
      rows.add({
        "row": number,
        "kind": "transaction",
        "amount": amount.namedGroup("sign") == "+" ? value : -value,
        "currency": amount.namedGroup("currency"),
        "merchant": text.split(" | ").first,
        "status": "booked",
      });
    }
  }
  return {
    "template": {
      "amount_pattern": r"(?<sign>[-+])?(?<amount>[\d.,]+) (?<currency>[A-Z]{3})",
      "original_amount_pattern": null,
      "date_pattern": null,
      "merchant_pattern": r"^(?<merchant>[^|]+?) \|",
      "note_pattern": null,
      "status_pattern": null,
      "mcc_pattern": null,
      "balance_after_pattern": null,
      "heading_pattern": r"^(?<date>Azi|Ieri)$",
      "ignore_patterns": [r"^Plata "],
      "decimal_separator": ",",
      "debit_words": <String>[],
      "credit_words": <String>[],
      "pending_words": <String>[],
      "void_words": <String>[],
      "unsigned_is_credit": false,
    },
    "rows": rows,
  };
}

// Returns a client whose requests go to `sent`, and that answers each with the JSON of `answer`.
GeminiClient fakeTemplateClient(List<http.Request> sent, Map<String, Object?> Function(String body) answer) => GeminiClient(
      httpClient: () => MockClient((request) async {
        sent.add(request);
        return http.Response(
          jsonEncode({
            "candidates": [
              {
                "content": {
                  "parts": [
                    {"text": jsonEncode(answer(request.body))}
                  ]
                },
                "finishReason": "STOP",
              }
            ]
          }),
          200,
        );
      }),
    );

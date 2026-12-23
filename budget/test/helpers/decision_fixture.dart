import 'dart:convert';

import 'package:http/http.dart' as http;

// Answers a request to Gemini's decision models as Gemini does. `yes` returns how likely a yes to a
// question is, from the question's text.
http.Response decisionResponse(http.Request request, double Function(String question) yes) {
  Map questions = (jsonDecode(request.body) as Map)["questions"] as Map;
  return http.Response(
    jsonEncode({
      "answers": {
        for (MapEntry q in questions.entries)
          q.key: {"type": "noul", "noul": yes((q.value as Map)["instructions"] as String), "confidence": 0.9},
      },
      "usage": {"total_tokens": 100 * questions.length, "total_output_tokens": 0},
    }),
    200,
  );
}

// Returns every text that the model reads in the encoded body of a decision request.
List<String> decisionTexts(Map body) => [
      body["input"] as String,
      for (Map question in (body["questions"] as Map).values) question["instructions"] as String,
    ];

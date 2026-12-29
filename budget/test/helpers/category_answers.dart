import 'dart:async';
import 'dart:convert';

import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/ai/categoryRequestLimits.dart';
import 'package:budget/struct/ai/categoryRequestStore.dart';
import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/databaseGlobal.dart' show sharedPreferences;
import 'package:budget/struct/external/aiSuggestionStore.dart' show MemorySuggestionStorage;
import 'package:budget/struct/secureSecrets.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../fakes/memory_secret_store.dart';

/// Stands in for Gemini's decision model and answers which category a title
/// belongs to. Everything it is asked is kept in [asked].
class CategoryAnswers {
  /// The name of the category and how likely it is, by title. A title that is
  /// not here gets no category.
  final Map<String, (String, double)> answers = {};

  /// The bodies of the requests that arrived.
  final List<Map<String, dynamic>> asked = [];

  /// Holds back every answer until it completes, when it is set.
  Completer<void>? hold;

  /// Answers with this status in place of an answer.
  int? failsWith;
  String failure = "";

  /// Turns the suggestions on, with a key and the user's consent, and takes the
  /// place of Gemini.
  Future<void> install({bool on = true}) async {
    await sharedPreferences.remove(categoryPausePreference);
    secretStore = MemorySecretStore()..values[geminiApiKeySecret] = "fake-key";
    await loadLinkedAiProviders();
    if (on) await setCategorySuggestions(true);
    categoryRequestStore = CategoryRequestStore(storage: MemorySuggestionStorage());
    categoryRequestLimits = CategoryRequestLimits();
    geminiClient = GeminiClient(httpClient: () => MockClient(_answer));
  }

  /// The question about each title, as it was sent.
  List<String> get questions => [
        for (Map<String, dynamic> body in asked)
          for (dynamic question in (body["questions"] as Map).values) question["instructions"] as String,
      ];

  /// What the last request says about each category, by key.
  Map<String, String> get lastOptions =>
      Map<String, String>.from((asked.last["questions"] as Map).values.first["criteria"] as Map);

  Future<http.Response> _answer(http.Request request) async {
    Map<String, dynamic> body = jsonDecode(request.body);
    asked.add(body);
    await hold?.future;
    if (failsWith != null) {
      return http.Response(jsonEncode({"error": {"message": failure}}), failsWith!);
    }
    return http.Response.bytes(
      utf8.encode(jsonEncode({
        "answers": {
          for (MapEntry<String, dynamic> question in (body["questions"] as Map<String, dynamic>).entries)
            question.key: _choose(question.value as Map<String, dynamic>),
        },
      })),
      200,
    );
  }

  Map<String, Object?> _choose(Map<String, dynamic> question) {
    String text = question["instructions"] as String;
    Map<String, dynamic> options = question["criteria"] as Map<String, dynamic>;
    for (MapEntry<String, (String, double)> answer in answers.entries) {
      if (!text.contains('"${answer.key}"')) continue;
      for (MapEntry<String, dynamic> option in options.entries) {
        String described = option.value as String;
        if (described != answer.value.$1 && !described.startsWith(answer.value.$1 + ": ")) continue;
        return {
          "type": "choice",
          "choice": option.key,
          "confidence": answer.value.$2,
          "probabilities": {option.key: answer.value.$2, "other": 0.01},
        };
      }
    }
    return {
      "type": "choice",
      "choice": "other",
      "confidence": 0.9,
      "probabilities": {"other": 0.9},
    };
  }
}

/// A decision request about [title], for tests of the store.
AiRequest categoryRequestAbout(String title) => AiRequest(
      purpose: AiPurpose.categorySuggestion,
      instructions: "About the user.",
      model: defaultDecisionModel,
      questions: [
        AiQuestion.choice(
          id: "t00",
          text: 'Which category does "$title" belong to?',
          options: const {"c000": "Food", "other": "None"},
        ),
      ],
    );

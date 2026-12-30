import 'dart:convert';

import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:http/http.dart' as http;

const String geminiApiBase = "https://generativelanguage.googleapis.com/v1beta";

// Finish reasons that mean Gemini withheld the answer.
const Set<String> _blockedFinishReasons = {
  "SAFETY",
  "RECITATION",
  "BLOCKLIST",
  "PROHIBITED_CONTENT",
  "SPII",
  "IMAGE_SAFETY",
};

// Error codes of the decision models that mean the same.
const Set<String> _blockedCodes = {
  "safety",
  "prohibited_content",
  "blocklist",
  "image_safety",
  "content_blocked",
};

// Sends Gemini requests with the user's own key. GeminiClient.encodeBody is the only code that turns
// an AiRequest into an HTTP body. The client sends nothing by itself (AiClient).
class GeminiClient implements AiClient {
  GeminiClient({
    http.Client Function()? httpClient,
    Future<String?> Function()? readKey,
    this.timeout = const Duration(seconds: 120),
  })  : _httpClient = httpClient ?? http.Client.new,
        _readKey = readKey ?? (() => secretStore.read(geminiApiKeySecret));

  final http.Client Function() _httpClient;
  final Future<String?> Function() _readKey;
  final Duration timeout;

  // Returns the model ID without the "models/" prefix that Gemini's model list puts on it.
  static String modelId(String model) {
    String trimmed = model.trim();
    return trimmed.startsWith("models/")
        ? trimmed.substring("models/".length)
        : trimmed;
  }

  static Uri generateContentUri(String model) => Uri.parse(
      geminiApiBase + "/models/" + modelId(model) + ":generateContent");

  static final Uri decisionsUri = Uri.parse(geminiApiBase + "/decisions");

  // Returns the JSON body of the call for `request`. For a text model: the instructions as the system
  // instruction, then each data part and each attachment as one part of the user turn, in order, then the follow-ups
  // as turns of the model and the user. For a
  // decision model: the instructions as the input, and the questions.
  static Map<String, Object?> encodeBody(AiRequest request) {
    List<AiQuestion>? questions = request.questions;
    if (questions != null) {
      return {
        "model": modelId(request.model),
        "input": request.instructions,
        "questions": {
          for (AiQuestion question in questions)
            question.id: {
              "type": question.options == null ? "noul" : "choice",
              "instructions": question.text,
              "criteria": question.options ??
                  {
                    "true_description": question.yes,
                    "false_description": question.no,
                  },
            },
        },
      };
    }
    return {
      "systemInstruction": {
        "parts": [
          {"text": request.instructions}
        ],
      },
      "contents": [
        {
          "role": "user",
          "parts": [
            for (String text in request.data) {"text": text},
            for (AiAttachment attachment in request.attachments)
              {
                "inlineData": {
                  "mimeType": attachment.mimeType,
                  "data": base64Encode(attachment.bytes),
                }
              },
          ],
        },
        for (AiFollowUp followUp in request.followUps) ...[
          {
            "role": "model",
            "parts": [
              {"text": followUp.answer}
            ],
          },
          {
            "role": "user",
            "parts": [
              {"text": followUp.message}
            ],
          },
        ],
      ],
      if (request.functions.isNotEmpty)
        "tools": [
          {
            "functionDeclarations": [
              for (AiFunction function in request.functions)
                {
                  "name": function.name,
                  "description": function.description,
                  "parameters": function.parameters,
                },
            ],
          },
        ],
      "generationConfig": {
        "temperature": request.temperature,
        if (request.functions.isNotEmpty && _takesThinkingLevel(request.model))
          "thinkingConfig": {"thinkingLevel": "medium"},
        if (request.responseSchema != null) ...{
          "responseMimeType": "application/json",
          "responseSchema": request.responseSchema,
        },
      },
    };
  }

  // Whether a model takes a thinking level. The Gemini 2 models refuse a request that has one.
  static bool _takesThinkingLevel(String model) {
    String id = modelId(model);
    return id.startsWith("gemini-") && !id.startsWith("gemini-2");
  }

  // Returns the JSON body of the next request of the conversation that `request` opens: the first message, then
  // each turn of the model with the results of its calls. With `only`, the model has to call that function.
  static Map<String, Object?> encodeConversation(
    AiRequest request,
    List<(AiTurn, AiFunctionResults)> turns, {
    String? only,
  }) {
    Map<String, Object?> body = encodeBody(request);
    return {
      ...body,
      "contents": [
        ...body["contents"] as List<Object?>,
        for (var (AiTurn turn, AiFunctionResults results) in turns) ...[
          turn.content,
          {
            "role": "user",
            "parts": [
              if (results.isEmpty) {"text": "Call a function to go on."},
              for (var (AiFunctionCall call, Map<String, Object?> result) in results)
                {
                  "functionResponse": {
                    if (call.id != null) "id": call.id,
                    "name": call.name,
                    "response": result,
                  },
                },
            ],
          },
        ],
      ],
      "toolConfig": {
        "functionCallingConfig": only == null
            ? {"mode": "VALIDATED"}
            : {
                "mode": "ANY",
                "allowedFunctionNames": [only],
              },
      },
    };
  }

  Future<String> _key() async {
    String? key = (await _readKey())?.trim();
    if (key == null || key.isEmpty) {
      throw const AiException(AiErrorKind.noKey);
    }
    return key;
  }

  Map<String, String> _headers(String key) => {
        "Content-Type": "application/json",
        // The key goes in a header, not the URL, so it stays out of URLs that reach logs.
        "x-goog-api-key": key,
      };

  Future<http.Response> _call(Future<http.Response> Function(http.Client client) call,
          {AiCancellation? cancellation}) =>
      callAiProvider(_httpClient, call,
          provider: AiProvider.gemini, timeout: timeout, cancellation: cancellation);

  // Sends `request` and returns the answer. Throws an AiException for a missing key, a refusal,
  // a network failure or an answer that doesn't parse, and an AiCancelledException once
  // `cancellation` is cancelled.
  @override
  Future<AiResponse> send(AiRequest request,
      {AiCancellation? cancellation}) async {
    if (request.data.isEmpty && request.attachments.isEmpty) {
      throw ArgumentError("A Gemini request needs a data part or an attachment");
    }
    String key = await _key();
    http.Response response = await _call(
      (client) => client.post(
        generateContentUri(request.model),
        headers: _headers(key),
        body: jsonEncode(encodeBody(request)),
      ),
      cancellation: cancellation,
    );
    if (response.statusCode != 200) throw errorFor(response);
    return parseAnswer(response.body,
        expectJson: request.responseSchema != null);
  }

  @override
  Future<AiTurn> converse(
    AiRequest request,
    List<(AiTurn, AiFunctionResults)> turns, {
    String? only,
    AiCancellation? cancellation,
  }) async {
    String key = await _key();
    http.Response response = await _call(
      (client) => client.post(
        generateContentUri(request.model),
        headers: _headers(key),
        body: jsonEncode(encodeConversation(request, turns, only: only)),
      ),
      cancellation: cancellation,
    );
    if (response.statusCode != 200) throw errorFor(response);
    return parseTurn(response.body);
  }

  // Asks a decision model the questions of `request` and returns its answers. Throws as `send` does. An
  // answer that leaves out a question is malformed.
  @override
  Future<AiDecisions> decide(AiRequest request,
      {AiCancellation? cancellation}) async {
    List<AiQuestion> questions = request.questions ?? const [];
    if (questions.isEmpty) {
      throw ArgumentError("A decision request needs a question");
    }
    String key = await _key();
    http.Response response = await _call(
      (client) => client.post(
        decisionsUri,
        headers: _headers(key),
        body: jsonEncode(encodeBody(request)),
      ),
      cancellation: cancellation,
    );
    if (response.statusCode != 200) throw errorFor(response);
    return parseDecisions(response.body, questions);
  }

  // Checks the saved key, or `key`, against `model` without generating anything. Returns the model's
  // description.
  Future<AiModelInfo> checkKey({required String model, String? key}) async {
    String usedKey = key?.trim() ?? await _key();
    if (usedKey.isEmpty) throw const AiException(AiErrorKind.noKey);
    http.Response response = await _call((client) => client.get(
          Uri.parse(geminiApiBase + "/models/" + modelId(model)),
          headers: _headers(usedKey),
        ));
    if (response.statusCode != 200) throw errorFor(response);
    try {
      Map<String, dynamic> body = jsonDecode(response.body);
      return AiModelInfo(
        id: modelId(body["name"] as String? ?? model),
        displayName: body["displayName"] as String?,
      );
    } catch (e) {
      throw const AiException(AiErrorKind.malformedAnswer);
    }
  }

  // Reads the answers to `questions`.
  static AiDecisions parseDecisions(
      String body, List<AiQuestion> questions) {
    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } catch (e) {
      throw AiException(AiErrorKind.malformedAnswer,
          detail: "not JSON", answer: body);
    }
    if (decoded case {"prompt_feedback": {"block_reason": String reason}}) {
      throw AiException(AiErrorKind.blocked, detail: reason);
    }
    Object? answers = decoded is Map ? decoded["answers"] : null;
    Map<String, double> yes = {};
    Map<String, Map<String, double>> picks = {};
    for (AiQuestion question in questions) {
      Object? answer = answers is Map ? answers[question.id] : null;
      if (question.options != null) {
        picks[question.id] = readAiChoice(question, answer) ??
            (throw AiException(AiErrorKind.malformedAnswer,
                detail: "no answer to question " + question.id, answer: body));
        continue;
      }
      Object? value = answer is Map ? answer["noul"] : null;
      if (value is! num || value < 0 || value > 1) {
        throw AiException(AiErrorKind.malformedAnswer,
            detail: "no answer to question " + question.id, answer: body);
      }
      yes[question.id] = value.toDouble();
    }
    return AiDecisions(text: body, yes: yes, picks: picks);
  }

  // Lists the models the saved key can use to generate content or to answer questions.
  Future<List<AiModelInfo>> listModels() async {
    String key = await _key();
    http.Response response = await _call((client) => client.get(
          Uri.parse(geminiApiBase + "/models?pageSize=1000"),
          headers: _headers(key),
        ));
    if (response.statusCode != 200) throw errorFor(response);
    try {
      Map<String, dynamic> body = jsonDecode(response.body);
      List<dynamic> models = body["models"] as List<dynamic>? ?? [];
      return [
        for (Map<String, dynamic> model in models.cast<Map<String, dynamic>>())
          if (_kindOf(model) case AiModelKind kind)
            AiModelInfo(
              id: modelId(model["name"] as String),
              displayName: model["displayName"] as String?,
              kind: kind,
            ),
      ];
    } catch (e) {
      throw const AiException(AiErrorKind.malformedAnswer);
    }
  }

  // Returns the kind of a model in Gemini's list, or null for one that Cashcaval can't use.
  static AiModelKind? _kindOf(Map<String, dynamic> model) {
    List<dynamic> methods =
        model["supportedGenerationMethods"] as List<dynamic>? ?? [];
    if (methods.contains("generateContent")) return AiModelKind.text;
    if (methods.contains("createDecision")) return AiModelKind.decision;
    return null;
  }

  // Returns the error for a response other than HTTP 200. `now` is for tests.
  static AiException errorFor(http.Response response, {DateTime? now}) {
    int status = response.statusCode;
    String? message;
    String? reason;
    Object? code;
    // The limits that a refusal names, such as "GenerateRequestsPerDayPerProjectPerModel-FreeTier".
    List<String> limits = [];
    try {
      Map<String, dynamic> error = jsonDecode(response.body)["error"];
      message = error["message"] as String?;
      code = error["code"];
      for (dynamic detail in error["details"] as List<dynamic>? ?? []) {
        if (detail is Map && detail["reason"] is String) {
          reason ??= detail["reason"] as String;
        }
        if (detail case {"violations": List violations}) {
          limits.addAll([for (Object? v in violations) if (v case {"quotaId": String id}) id]);
        }
      }
    } catch (e) {}
    if (reason == "API_KEY_INVALID" ||
        reason == "API_KEY_EXPIRED" ||
        status == 401 ||
        status == 403) {
      return AiException(AiErrorKind.keyRejected,
          statusCode: status, detail: message);
    }
    if (status == 402) {
      return AiException(AiErrorKind.billing,
          statusCode: status, detail: message);
    }
    if (status == 429) {
      bool names(String id, String words) =>
          limits.any((limit) => limit.contains(id)) || message?.contains(words) == true;
      // A used-up day counts first: another minute doesn't help then.
      bool day = names("PerDay", "per day");
      return AiException(
          !day && names("PerMinute", "per minute") ? AiErrorKind.minuteLimit : AiErrorKind.quota,
          statusCode: status,
          detail: message,
          limitEnds: day ? nextAiDay(AiProvider.gemini, now ?? DateTime.now()) : null);
    }
    if (_blockedCodes.contains(code)) {
      return AiException(AiErrorKind.blocked,
          statusCode: status, detail: message);
    }
    if (status == 404) {
      return AiException(AiErrorKind.modelNotFound,
          statusCode: status, detail: message);
    }
    if (status >= 500) {
      return AiException(AiErrorKind.unavailable,
          statusCode: status,
          detail: message,
          retryAfter: aiRetryAfter(response),
          // Gemini answers 503 when its servers are overloaded, before any model works on the request.
          canRetry: status == 503);
    }
    return AiException(AiErrorKind.rejected,
        statusCode: status, detail: message);
  }

  // Reads the model's turn in a conversation.
  static AiTurn parseTurn(String body) {
    var (Map<String, dynamic> candidate, List<dynamic> parts) = _readCandidate(body);
    List<AiFunctionCall> calls = [
      for (dynamic part in parts)
        if (part case {"functionCall": {"name": String name} && Map call})
          AiFunctionCall(
            id: call["id"] is String ? call["id"] as String : null,
            name: name,
            arguments: call["args"] is Map ? Map<String, Object?>.from(call["args"] as Map) : const {},
          ),
    ];
    String text = _textOf(parts);
    if (calls.isEmpty && text.isEmpty) {
      throw AiException(AiErrorKind.malformedAnswer,
          detail: "empty answer (${candidate["finishReason"]})", answer: body);
    }
    return AiTurn(
      content: Map<String, Object?>.from(candidate["content"] as Map),
      calls: calls,
      text: text,
    );
  }

  static String _textOf(List<dynamic> parts) => [
        for (dynamic part in parts)
          if (part is Map && part["thought"] != true && part["text"] is String)
            part["text"] as String,
      ].join();

  // Reads a generateContent answer. With `expectJson`, the text must decode as JSON.
  static AiResponse parseAnswer(String body, {required bool expectJson}) {
    var (Map<String, dynamic> candidate, List<dynamic> parts) = _readCandidate(body);
    String? finishReason = candidate["finishReason"] as String?;
    String text = _textOf(parts);
    if (text.isEmpty) {
      throw AiException(AiErrorKind.malformedAnswer,
          detail: "empty answer" +
              (finishReason == null ? "" : " (" + finishReason + ")"));
    }
    if (!expectJson) {
      return AiResponse(text: text, finishReason: finishReason);
    }
    try {
      return AiResponse(
          text: text, json: jsonDecode(text), finishReason: finishReason);
    } catch (e) {
      throw AiException(AiErrorKind.malformedAnswer,
          detail: "answer is not JSON" +
              (finishReason == "MAX_TOKENS" ? " (cut off)" : ""),
          answer: text);
    }
  }

  // Returns the first candidate of a generateContent answer and its parts. Throws when there is none, or when
  // Gemini withheld it.
  static (Map<String, dynamic>, List<dynamic>) _readCandidate(String body) {
    Map<String, dynamic> decoded;
    try {
      decoded = jsonDecode(body) as Map<String, dynamic>;
    } catch (e) {
      throw const AiException(AiErrorKind.malformedAnswer,
          detail: "not JSON");
    }
    Object? blockReason = decoded["promptFeedback"] is Map
        ? decoded["promptFeedback"]["blockReason"]
        : null;
    if (blockReason != null) {
      throw AiException(AiErrorKind.blocked,
          detail: blockReason.toString());
    }
    List<dynamic>? candidates = decoded["candidates"] as List<dynamic>?;
    if (candidates == null || candidates.isEmpty) {
      throw const AiException(AiErrorKind.malformedAnswer,
          detail: "no candidates");
    }
    Map<String, dynamic> candidate = candidates.first as Map<String, dynamic>;
    String? finishReason = candidate["finishReason"] as String?;
    if (_blockedFinishReasons.contains(finishReason)) {
      throw AiException(AiErrorKind.blocked, detail: finishReason);
    }
    List<dynamic> parts =
        (candidate["content"] as Map<String, dynamic>?)?["parts"]
                as List<dynamic>? ??
            [];
    return (candidate, parts);
  }
}

// The client the app uses. Tests replace it with one on a fake HTTP client.
GeminiClient geminiClient = GeminiClient();

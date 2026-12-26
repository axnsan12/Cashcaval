import 'dart:async';
import 'dart:convert';

import 'package:budget/struct/ai/aiClient.dart';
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
// an AiRequest into an HTTP body. The client sends nothing by itself: each call comes from a
// button the user pressed.
class GeminiClient {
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
  // instruction, then each data part and each attachment as one part of the user turn, in order. For a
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
              "type": "noul",
              "instructions": question.text,
              "criteria": {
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
        }
      ],
      "generationConfig": {
        "temperature": request.temperature,
        if (request.responseSchema != null) ...{
          "responseMimeType": "application/json",
          "responseSchema": request.responseSchema,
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

  Future<http.Response> _call(
      Future<http.Response> Function(http.Client client) call,
      {AiCancellation? cancellation}) async {
    if (cancellation?.isCancelled == true) {
      throw const AiCancelledException();
    }
    http.Client client = _httpClient();
    try {
      return await Future.any([
        call(client).timeout(timeout),
        if (cancellation != null)
          cancellation.whenCancelled
              .then((_) => throw const AiCancelledException()),
      ]);
    } on TimeoutException {
      throw const AiException(AiErrorKind.network);
    } on AiException {
      rethrow;
    } on AiCancelledException {
      rethrow;
    } catch (e) {
      throw AiException(AiErrorKind.network,
          detail: e.runtimeType.toString());
    } finally {
      client.close();
    }
  }

  // Sends `request` and returns the answer. Throws an AiException for a missing key, a refusal,
  // a network failure or an answer that doesn't parse, and an AiCancelledException once
  // `cancellation` is cancelled.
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

  // Asks a decision model the questions of `request` and returns its answers. Throws as `send` does. An
  // answer that leaves out a question is malformed.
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
    for (AiQuestion question in questions) {
      Object? answer = answers is Map ? answers[question.id] : null;
      Object? value = answer is Map ? answer["noul"] : null;
      if (value is! num || value < 0 || value > 1) {
        throw AiException(AiErrorKind.malformedAnswer,
            detail: "no answer to question " + question.id, answer: body);
      }
      yes[question.id] = value.toDouble();
    }
    return AiDecisions(text: body, yes: yes);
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

  // Returns the error for a response other than HTTP 200.
  static AiException errorFor(http.Response response) {
    int status = response.statusCode;
    String? message;
    String? reason;
    Object? code;
    try {
      Map<String, dynamic> error = jsonDecode(response.body)["error"];
      message = error["message"] as String?;
      code = error["code"];
      for (dynamic detail in error["details"] as List<dynamic>? ?? []) {
        if (detail is Map && detail["reason"] is String) {
          reason ??= detail["reason"] as String;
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
      return AiException(
          message?.contains("per minute") == true
              ? AiErrorKind.minuteLimit
              : AiErrorKind.quota,
          statusCode: status,
          detail: message);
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
          statusCode: status, detail: message);
    }
    return AiException(AiErrorKind.rejected,
        statusCode: status, detail: message);
  }

  // Reads a generateContent answer. With `expectJson`, the text must decode as JSON.
  static AiResponse parseAnswer(String body, {required bool expectJson}) {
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
    String text = [
      for (dynamic part in parts)
        if (part is Map && part["thought"] != true && part["text"] is String)
          part["text"] as String,
    ].join();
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
              (finishReason == "MAX_TOKENS" ? " (cut off)" : ""));
    }
  }
}

// The client the app uses. Tests replace it with one on a fake HTTP client.
GeminiClient geminiClient = GeminiClient();

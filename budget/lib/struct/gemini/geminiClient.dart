import 'dart:async';
import 'dart:convert';

import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:http/http.dart' as http;

const String geminiApiBase = "https://generativelanguage.googleapis.com/v1beta";

enum GeminiErrorKind {
  // No key is saved on this device. Nothing was sent.
  noKey,
  // Gemini refused the key: not valid, restricted or for a project without the API.
  keyRejected,
  // HTTP 402: a project on prepaid billing with no credit left.
  billing,
  // HTTP 429: the key's rate limit or quota is used up.
  quota,
  // HTTP 429 of a limit per minute, which is free again by itself soon.
  minuteLimit,
  // HTTP 404: the model ID doesn't name a model the key can use.
  modelNotFound,
  // HTTP 5xx: Gemini failed or is overloaded.
  unavailable,
  // The request didn't reach Gemini, or no answer came back in time.
  network,
  // Gemini answered, but not in the shape asked for.
  malformedAnswer,
  // Gemini declined to answer, for example on safety grounds.
  blocked,
  // Any other refusal, with Gemini's own message.
  rejected,
}

class GeminiException implements Exception {
  const GeminiException(this.kind, {this.statusCode, this.detail, this.answer});

  final GeminiErrorKind kind;
  final int? statusCode;
  // Gemini's own message for a refusal, or what was wrong with an answer. Never holds the key.
  final String? detail;
  // What Gemini returned, when it is an answer that can't be read.
  final String? answer;

  // Whether the fix is in the Gemini settings, so the error can offer to open them.
  bool get fixInSettings =>
      kind == GeminiErrorKind.noKey ||
      kind == GeminiErrorKind.keyRejected ||
      kind == GeminiErrorKind.billing ||
      kind == GeminiErrorKind.quota ||
      kind == GeminiErrorKind.modelNotFound;

  // Returns the sentence shown where Gemini was asked.
  String message({String? model}) {
    switch (kind) {
      case GeminiErrorKind.noKey:
        return "gemini-error-no-key".tr();
      case GeminiErrorKind.keyRejected:
        return "gemini-error-key-rejected".tr();
      case GeminiErrorKind.billing:
        return "gemini-error-billing".tr();
      case GeminiErrorKind.quota:
        return "gemini-error-quota".tr();
      case GeminiErrorKind.minuteLimit:
        return "gemini-error-minute-limit".tr();
      case GeminiErrorKind.modelNotFound:
        return "gemini-error-model-not-found".tr(args: [model ?? ""]);
      case GeminiErrorKind.unavailable:
        return "gemini-error-unavailable".tr();
      case GeminiErrorKind.network:
        return "gemini-error-network".tr();
      case GeminiErrorKind.malformedAnswer:
        return "gemini-error-malformed".tr();
      case GeminiErrorKind.blocked:
        return "gemini-error-blocked".tr();
      case GeminiErrorKind.rejected:
        return "gemini-error-rejected"
            .tr(args: [detail ?? "HTTP " + (statusCode ?? 0).toString()]);
    }
  }

  @override
  String toString() =>
      "GeminiException(" +
      kind.name +
      (statusCode == null ? "" : ", HTTP " + statusCode.toString()) +
      ")";
}

// Lets the user stop a request that is on its way. Cancelling closes the connection, and the call ends
// with a GeminiCancelledException.
class GeminiCancellation {
  final Completer<void> _cancelled = Completer<void>();

  bool get isCancelled => _cancelled.isCompleted;
  Future<void> get whenCancelled => _cancelled.future;

  void cancel() {
    if (!isCancelled) _cancelled.complete();
  }
}

// Thrown by a request that the user cancelled.
class GeminiCancelledException implements Exception {
  const GeminiCancelledException();

  @override
  String toString() => "GeminiCancelledException";
}

// Gemini's answer to a request.
class GeminiResponse {
  const GeminiResponse({required this.text, this.json, this.finishReason});

  // The answer's text parts, joined.
  final String text;
  // The decoded answer, when the request had a response schema.
  final Object? json;
  final String? finishReason;
}

// A model the key can use, as Gemini's model list describes it.
class GeminiModelInfo {
  const GeminiModelInfo({
    required this.id,
    this.displayName,
    this.kind = GeminiModelKind.text,
  });

  final String id;
  final String? displayName;
  final GeminiModelKind kind;
}

// A decision model's answers.
class GeminiDecisions {
  const GeminiDecisions({required this.text, required this.yes});

  // The answer as Gemini returned it.
  final String text;
  // How likely a yes is, from 0 to 1, by the question's ID.
  final Map<String, double> yes;
}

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
// a GeminiRequest into an HTTP body. The client sends nothing by itself: each call comes from a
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
  static Map<String, Object?> encodeBody(GeminiRequest request) {
    List<GeminiQuestion>? questions = request.questions;
    if (questions != null) {
      return {
        "model": modelId(request.model),
        "input": request.instructions,
        "questions": {
          for (GeminiQuestion question in questions)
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
            for (GeminiAttachment attachment in request.attachments)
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
      throw const GeminiException(GeminiErrorKind.noKey);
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
      {GeminiCancellation? cancellation}) async {
    if (cancellation?.isCancelled == true) {
      throw const GeminiCancelledException();
    }
    http.Client client = _httpClient();
    try {
      return await Future.any([
        call(client).timeout(timeout),
        if (cancellation != null)
          cancellation.whenCancelled
              .then((_) => throw const GeminiCancelledException()),
      ]);
    } on TimeoutException {
      throw const GeminiException(GeminiErrorKind.network);
    } on GeminiException {
      rethrow;
    } on GeminiCancelledException {
      rethrow;
    } catch (e) {
      throw GeminiException(GeminiErrorKind.network,
          detail: e.runtimeType.toString());
    } finally {
      client.close();
    }
  }

  // Sends `request` and returns the answer. Throws a GeminiException for a missing key, a refusal,
  // a network failure or an answer that doesn't parse, and a GeminiCancelledException once
  // `cancellation` is cancelled.
  Future<GeminiResponse> send(GeminiRequest request,
      {GeminiCancellation? cancellation}) async {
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
  Future<GeminiDecisions> decide(GeminiRequest request,
      {GeminiCancellation? cancellation}) async {
    List<GeminiQuestion> questions = request.questions ?? const [];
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
  Future<GeminiModelInfo> checkKey({required String model, String? key}) async {
    String usedKey = key?.trim() ?? await _key();
    if (usedKey.isEmpty) throw const GeminiException(GeminiErrorKind.noKey);
    http.Response response = await _call((client) => client.get(
          Uri.parse(geminiApiBase + "/models/" + modelId(model)),
          headers: _headers(usedKey),
        ));
    if (response.statusCode != 200) throw errorFor(response);
    try {
      Map<String, dynamic> body = jsonDecode(response.body);
      return GeminiModelInfo(
        id: modelId(body["name"] as String? ?? model),
        displayName: body["displayName"] as String?,
      );
    } catch (e) {
      throw const GeminiException(GeminiErrorKind.malformedAnswer);
    }
  }

  // Reads the answers to `questions`.
  static GeminiDecisions parseDecisions(
      String body, List<GeminiQuestion> questions) {
    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } catch (e) {
      throw GeminiException(GeminiErrorKind.malformedAnswer,
          detail: "not JSON", answer: body);
    }
    if (decoded case {"prompt_feedback": {"block_reason": String reason}}) {
      throw GeminiException(GeminiErrorKind.blocked, detail: reason);
    }
    Object? answers = decoded is Map ? decoded["answers"] : null;
    Map<String, double> yes = {};
    for (GeminiQuestion question in questions) {
      Object? answer = answers is Map ? answers[question.id] : null;
      Object? value = answer is Map ? answer["noul"] : null;
      if (value is! num || value < 0 || value > 1) {
        throw GeminiException(GeminiErrorKind.malformedAnswer,
            detail: "no answer to question " + question.id, answer: body);
      }
      yes[question.id] = value.toDouble();
    }
    return GeminiDecisions(text: body, yes: yes);
  }

  // Lists the models the saved key can use to generate content or to answer questions.
  Future<List<GeminiModelInfo>> listModels() async {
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
          if (_kindOf(model) case GeminiModelKind kind)
            GeminiModelInfo(
              id: modelId(model["name"] as String),
              displayName: model["displayName"] as String?,
              kind: kind,
            ),
      ];
    } catch (e) {
      throw const GeminiException(GeminiErrorKind.malformedAnswer);
    }
  }

  // Returns the kind of a model in Gemini's list, or null for one that Cashcaval can't use.
  static GeminiModelKind? _kindOf(Map<String, dynamic> model) {
    List<dynamic> methods =
        model["supportedGenerationMethods"] as List<dynamic>? ?? [];
    if (methods.contains("generateContent")) return GeminiModelKind.text;
    if (methods.contains("createDecision")) return GeminiModelKind.decision;
    return null;
  }

  // Returns the error for a response other than HTTP 200.
  static GeminiException errorFor(http.Response response) {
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
      return GeminiException(GeminiErrorKind.keyRejected,
          statusCode: status, detail: message);
    }
    if (status == 402) {
      return GeminiException(GeminiErrorKind.billing,
          statusCode: status, detail: message);
    }
    if (status == 429) {
      return GeminiException(
          message?.contains("per minute") == true
              ? GeminiErrorKind.minuteLimit
              : GeminiErrorKind.quota,
          statusCode: status,
          detail: message);
    }
    if (_blockedCodes.contains(code)) {
      return GeminiException(GeminiErrorKind.blocked,
          statusCode: status, detail: message);
    }
    if (status == 404) {
      return GeminiException(GeminiErrorKind.modelNotFound,
          statusCode: status, detail: message);
    }
    if (status >= 500) {
      return GeminiException(GeminiErrorKind.unavailable,
          statusCode: status, detail: message);
    }
    return GeminiException(GeminiErrorKind.rejected,
        statusCode: status, detail: message);
  }

  // Reads a generateContent answer. With `expectJson`, the text must decode as JSON.
  static GeminiResponse parseAnswer(String body, {required bool expectJson}) {
    Map<String, dynamic> decoded;
    try {
      decoded = jsonDecode(body) as Map<String, dynamic>;
    } catch (e) {
      throw const GeminiException(GeminiErrorKind.malformedAnswer,
          detail: "not JSON");
    }
    Object? blockReason = decoded["promptFeedback"] is Map
        ? decoded["promptFeedback"]["blockReason"]
        : null;
    if (blockReason != null) {
      throw GeminiException(GeminiErrorKind.blocked,
          detail: blockReason.toString());
    }
    List<dynamic>? candidates = decoded["candidates"] as List<dynamic>?;
    if (candidates == null || candidates.isEmpty) {
      throw const GeminiException(GeminiErrorKind.malformedAnswer,
          detail: "no candidates");
    }
    Map<String, dynamic> candidate = candidates.first as Map<String, dynamic>;
    String? finishReason = candidate["finishReason"] as String?;
    if (_blockedFinishReasons.contains(finishReason)) {
      throw GeminiException(GeminiErrorKind.blocked, detail: finishReason);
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
      throw GeminiException(GeminiErrorKind.malformedAnswer,
          detail: "empty answer" +
              (finishReason == null ? "" : " (" + finishReason + ")"));
    }
    if (!expectJson) {
      return GeminiResponse(text: text, finishReason: finishReason);
    }
    try {
      return GeminiResponse(
          text: text, json: jsonDecode(text), finishReason: finishReason);
    } catch (e) {
      throw GeminiException(GeminiErrorKind.malformedAnswer,
          detail: "answer is not JSON" +
              (finishReason == "MAX_TOKENS" ? " (cut off)" : ""));
    }
  }
}

// The client the app uses. Tests replace it with one on a fake HTTP client.
GeminiClient geminiClient = GeminiClient();

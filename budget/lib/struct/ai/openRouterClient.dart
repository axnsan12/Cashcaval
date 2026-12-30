import 'dart:convert';

import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiRetry.dart';
import 'package:budget/struct/ai/jsonSchema.dart';
import 'package:budget/struct/ai/openRouterModels.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:http/http.dart' as http;

const String openRouterApiBase = "https://openrouter.ai/api/v1";

// The statuses of a provider that is down or overloaded, before any model worked on the request.
const Set<int> _overloaded = {502, 503, 504, 529};

// What OpenRouter says about a key.
class OpenRouterKeyInfo {
  const OpenRouterKeyInfo({
    this.freeRequestsUsed,
    this.freeRequestsLimit,
    this.spentThisMonth,
    this.spendingLimit,
  });

  // The answered requests to free models since midnight UTC, and how many are allowed in a day.
  final int? freeRequestsUsed;
  final int? freeRequestsLimit;
  // In US dollars.
  final double? spentThisMonth;
  // What the key may spend in all, or null without a limit.
  final double? spendingLimit;

  bool get freeRequestsUsedUp =>
      freeRequestsUsed != null &&
      freeRequestsLimit != null &&
      freeRequestsUsed! >= freeRequestsLimit!;
}

// Sends requests to OpenRouter with the user's own key (docs/features/ai-providers.md §5.2). encodeBody is
// the only code that turns an AiRequest into the body of a call to it.
class OpenRouterClient implements AiClient {
  OpenRouterClient({
    http.Client Function()? httpClient,
    Future<String?> Function()? readKey,
    bool Function()? allowTraining,
    bool Function(String id)? takesTemperature,
    this.answerTimeout = const Duration(minutes: 3),
    this.turnTimeout = const Duration(minutes: 8),
    this.timeout = const Duration(seconds: 30),
  })  : _httpClient = httpClient ?? http.Client.new,
        _readKey = readKey ?? (() => secretStore.read(openRouterApiKeySecret)),
        _allowTraining = allowTraining ?? (() => false),
        _takesTemperature = takesTemperature ?? ((id) => false);

  final http.Client Function() _httpClient;
  final Future<String?> Function() _readKey;
  // Whether the user lets providers train on what is sent.
  final bool Function() _allowTraining;
  // Whether a model takes a temperature. A model that doesn't would refuse the whole request.
  final bool Function(String id) _takesTemperature;
  // How long a model has to answer. The free text model can need almost two minutes for a long receipt, and a
  // request that is given up can still count as one of the day's free requests.
  final Duration answerTimeout;
  // How long a model has for one turn of a conversation, over many rows. The free text model can need almost four
  // minutes for one.
  final Duration turnTimeout;
  // How long OpenRouter itself has to answer, about the key or the models.
  final Duration timeout;

  static final Uri chatUri = Uri.parse(openRouterApiBase + "/chat/completions");
  static final Uri decisionsUri = Uri.parse(openRouterApiBase + "/decisions");
  static final Uri keyUri = Uri.parse(openRouterApiBase + "/key");

  // Returns the JSON body of the call for `request`. For a text model: the instructions as the system
  // message, then each data part and each attachment as one part of the user message, in order, then the follow-ups
  // as messages of the assistant and the user. For a
  // decision model: the instructions as the state, and the questions.
  Map<String, Object?> encodeBody(AiRequest request) {
    String id = aiModelId(request.model);
    List<AiQuestion>? questions = request.questions;
    if (questions != null) {
      return {
        "model": id,
        "state": request.instructions,
        "questions": {
          for (AiQuestion question in questions)
            question.id: {
              "type": question.options == null ? "noul" : "choice",
              "instructions": question.text,
              "criteria": question.options ?? {"true": question.yes, "false": question.no},
            },
        },
        if (!_allowTraining()) "provider": {"data_collection": "deny"},
      };
    }
    return {
      "model": id,
      "messages": [
        {"role": "system", "content": request.instructions},
        {
          "role": "user",
          "content": [
            for (String text in request.data) {"type": "text", "text": text},
            for (AiAttachment attachment in request.attachments) _attachment(attachment),
          ],
        },
        for (AiFollowUp followUp in request.followUps) ...[
          {"role": "assistant", "content": followUp.answer},
          {"role": "user", "content": followUp.message},
        ],
      ],
      if (_takesTemperature(id)) "temperature": request.temperature,
      if (request.responseSchema != null)
        "response_format": {
          "type": "json_schema",
          "json_schema": {
            "name": request.purpose.name,
            "strict": true,
            "schema": standardJsonSchema(request.responseSchema!),
          },
        },
      // Without this, OpenRouter gives a PDF to another company to read when the model can't, at a price.
      if (request.attachments.any((attachment) => !attachment.isImage))
        "plugins": [
          {
            "id": "file-parser",
            "pdf": {"engine": "native"},
          },
        ],
      "provider": {
        "require_parameters": true,
        if (!_allowTraining()) "data_collection": "deny",
      },
    };
  }

  // Returns the JSON body of the next request of the conversation that `request` opens.
  Map<String, Object?> encodeConversation(
    AiRequest request,
    List<(AiTurn, AiFunctionResults)> turns, {
    String? only,
  }) {
    Map<String, Object?> body = encodeBody(request);
    return {
      ...body,
      "messages": [
        ...body["messages"] as List<Object?>,
        for (var (AiTurn turn, AiFunctionResults results) in turns) ...[
          turn.content,
          if (results.isEmpty) {"role": "user", "content": "Call a function to go on."},
          for (var (AiFunctionCall call, Map<String, Object?> result) in results)
            {"role": "tool", "tool_call_id": call.id, "content": jsonEncode(result)},
        ],
      ],
      "tools": [
        for (AiFunction function in request.functions)
          {
            "type": "function",
            "function": {
              "name": function.name,
              "description": function.description,
              "parameters": plainJsonSchema(function.parameters),
            },
          },
      ],
      "tool_choice": only == null
          ? "auto"
          : {
              "type": "function",
              "function": {"name": only},
            },
    };
  }

  static Map<String, Object?> _attachment(AiAttachment attachment) {
    String url = "data:" + attachment.mimeType + ";base64," + base64Encode(attachment.bytes);
    return attachment.isImage
        ? {
            "type": "image_url",
            "image_url": {"url": url},
          }
        : {
            "type": "file",
            "file": {"filename": attachment.name, "file_data": url},
          };
  }

  Future<String> _key() async {
    String? key = (await _readKey())?.trim();
    if (key == null || key.isEmpty) {
      throw const AiException(AiErrorKind.noKey, provider: AiProvider.openRouter);
    }
    return key;
  }

  Map<String, String> _headers(String key) => {
        "Content-Type": "application/json",
        "Authorization": "Bearer " + key,
      };

  @override
  Future<AiResponse> send(AiRequest request, {AiCancellation? cancellation}) async {
    if (request.data.isEmpty && request.attachments.isEmpty) {
      throw ArgumentError("A request needs a data part or an attachment");
    }
    String body = await _post(chatUri, request, cancellation);
    return parseAnswer(body, expectJson: request.responseSchema != null);
  }

  @override
  Future<AiTurn> converse(
    AiRequest request,
    List<(AiTurn, AiFunctionResults)> turns, {
    String? only,
    AiCancellation? cancellation,
  }) async =>
      parseTurn(await _post(chatUri, request, cancellation, body: encodeConversation(request, turns, only: only)));

  @override
  Future<AiDecisions> decide(AiRequest request, {AiCancellation? cancellation}) async {
    List<AiQuestion> questions = request.questions ?? const [];
    if (questions.isEmpty) throw ArgumentError("A decision request needs a question");
    return parseDecisions(await _post(decisionsUri, request, cancellation), questions);
  }

  Future<String> _post(Uri uri, AiRequest request, AiCancellation? cancellation,
      {Map<String, Object?>? body}) async {
    String key = await _key();
    http.Response response = await callAiProvider(
      _httpClient,
      (client) => client.post(uri, headers: _headers(key), body: jsonEncode(body ?? encodeBody(request))),
      provider: AiProvider.openRouter,
      timeout: body == null ? answerTimeout : turnTimeout,
      cancellation: cancellation,
    );
    if (response.statusCode == 200) return response.body;
    AiException error = errorFor(response);
    if (error.kind == AiErrorKind.busy &&
        aiModelId(request.model).endsWith(":free") &&
        await _freeRequestsUsedUp(cancellation)) {
      throw AiException(AiErrorKind.quota,
          provider: AiProvider.openRouter,
          statusCode: error.statusCode,
          detail: error.detail,
          limitEnds: nextAiDay(AiProvider.openRouter, DateTime.now()));
    }
    throw error;
  }

  // Whether today's free requests are used up. A refusal for that can look like the one of a busy
  // provider, and only the busy one is worth another try.
  Future<bool> _freeRequestsUsedUp(AiCancellation? cancellation) async {
    try {
      return (await checkKey(cancellation: cancellation)).freeRequestsUsedUp;
    } on AiException {
      return false;
    }
  }

  // Checks the saved key, or `key`, without asking a model anything. Returns what OpenRouter says about it.
  Future<OpenRouterKeyInfo> checkKey({String? key, AiCancellation? cancellation}) async {
    String usedKey = key?.trim() ?? await _key();
    if (usedKey.isEmpty) {
      throw const AiException(AiErrorKind.noKey, provider: AiProvider.openRouter);
    }
    http.Response response = await callAiProvider(
      _httpClient,
      (client) => client.get(keyUri, headers: _headers(usedKey)),
      provider: AiProvider.openRouter,
      timeout: timeout,
      cancellation: cancellation,
    );
    if (response.statusCode != 200) throw errorFor(response);
    if (_decode(response.body) case {"data": Map data}) {
      Object? free = data["free_model_daily_requests"];
      return OpenRouterKeyInfo(
        freeRequestsUsed: free is Map ? _number(free["used"])?.toInt() : null,
        freeRequestsLimit: free is Map ? _number(free["limit"])?.toInt() : null,
        spentThisMonth: _number(data["usage_monthly"])?.toDouble(),
        spendingLimit: _number(data["limit"])?.toDouble(),
      );
    }
    throw const AiException(AiErrorKind.malformedAnswer, provider: AiProvider.openRouter);
  }

  static num? _number(Object? value) => value is num ? value : null;

  // Returns the models that can answer the app's requests.
  Future<List<OpenRouterModel>> listModels() async {
    String key = await _key();
    Future<List<OpenRouterModel>> load(AiModelKind kind, String query) async {
      http.Response response = await callAiProvider(
        _httpClient,
        (client) =>
            client.get(Uri.parse(openRouterApiBase + "/models" + query), headers: _headers(key)),
        provider: AiProvider.openRouter,
        timeout: timeout,
      );
      if (response.statusCode != 200) throw errorFor(response);
      List<OpenRouterModel> models = readOpenRouterModels(_decode(response.body), kind);
      if (models.isEmpty) throw _malformed("no models");
      return models;
    }

    return [
      ...await load(AiModelKind.text, ""),
      ...await load(AiModelKind.decision, "?output_modalities=decisions"),
    ];
  }

  static Object? _decode(String body) {
    try {
      return jsonDecode(body);
    } catch (e) {
      return null;
    }
  }

  static AiException _malformed(String detail, {String? answer}) =>
      AiException(AiErrorKind.malformedAnswer,
          provider: AiProvider.openRouter, detail: detail, answer: answer);

  // Reads the model's turn in a conversation.
  static AiTurn parseTurn(String body) {
    var (Map message, String text, String? finishReason) = _readMessage(body);
    Object? tools = message["tool_calls"];
    List<AiFunctionCall> calls = [
      if (tools is List)
        for (Object? tool in tools)
          if (tool case {"function": {"name": String name} && Map function})
            AiFunctionCall(
              id: tool["id"] is String ? tool["id"] as String : null,
              name: name,
              arguments: switch (function["arguments"]) {
                String written => switch (_decode(written)) {
                    Map arguments => arguments.cast<String, Object?>(),
                    _ => const {},
                  },
                _ => const {},
              },
            ),
    ];
    if (calls.isEmpty && text.trim().isEmpty) {
      throw _malformed("empty answer" + (finishReason == null ? "" : " (" + finishReason + ")"), answer: body);
    }
    return AiTurn(
      content: {
        "role": "assistant",
        "content": message["content"],
        // The signed thoughts of a model, which some providers check.
        for (String key in ["tool_calls", "reasoning_details"])
          if (message[key] != null) key: message[key],
      },
      calls: calls,
      text: text,
    );
  }

  // Reads the answer of a text model. With `expectJson`, the text must decode as JSON.
  static AiResponse parseAnswer(String body, {required bool expectJson}) {
    var (_, String text, String? finishReason) = _readMessage(body);
    String cutOff = finishReason == "length" ? " (cut off)" : "";
    if (text.trim().isEmpty) throw _malformed("empty answer" + cutOff);
    if (!expectJson) return AiResponse(text: text, finishReason: finishReason);
    try {
      return AiResponse(text: text, json: jsonDecode(text), finishReason: finishReason);
    } catch (e) {
      throw _malformed("answer is not JSON" + cutOff, answer: text);
    }
  }

  // Returns the message of an answer, its text and why it ended. Throws for an error in place of an answer, and for one
  // that the model withheld.
  static (Map, String, String?) _readMessage(String body) {
    Object? decoded = _decode(body);
    if (decoded is! Map) throw _malformed("not JSON");
    if (decoded["error"] case Map error) throw _errorOf(error, answered: true);
    Object? choice = switch (decoded["choices"]) {
      [Object? first, ...] => first,
      _ => null,
    };
    if (choice is! Map) throw _malformed("no choices");
    if (choice["error"] case Map error) throw _errorOf(error, answered: true);
    Object? finish = choice["finish_reason"];
    String? finishReason = finish is String ? finish : null;
    Object? message = choice["message"];
    Object? refusal = message is Map ? message["refusal"] : null;
    if (finishReason == "content_filter" || (refusal is String && refusal.isNotEmpty)) {
      throw AiException(AiErrorKind.blocked,
          provider: AiProvider.openRouter, detail: refusal is String ? refusal : finishReason);
    }
    Object? content = message is Map ? message["content"] : null;
    String text = switch (content) {
      String text => text,
      List parts => [
          for (Object? part in parts)
            if (part case {"text": String text}) text,
        ].join(),
      _ => "",
    };
    return (message is Map ? message : const {}, text, finishReason);
  }

  // Reads the answers of a decision model to `questions`.
  static AiDecisions parseDecisions(String body, List<AiQuestion> questions) {
    Object? decoded = _decode(body);
    if (decoded is! Map) throw _malformed("not JSON", answer: body);
    if (decoded["error"] case Map error) throw _errorOf(error, answered: true);
    Object? answers = decoded["answers"];
    Map<String, double> yes = {};
    Map<String, Map<String, double>> picks = {};
    for (AiQuestion question in questions) {
      Object? answer = answers is Map ? answers[question.id] : null;
      if (answer case {"type": "refusal"}) {
        throw const AiException(AiErrorKind.blocked, provider: AiProvider.openRouter);
      }
      if (question.options != null) {
        picks[question.id] = readAiChoice(question, answer) ??
            (throw _malformed("no answer to question " + question.id, answer: body));
        continue;
      }
      Object? value = answer is Map ? answer["noul"] : null;
      if (value is! num || value < 0 || value > 1) {
        throw _malformed("no answer to question " + question.id, answer: body);
      }
      yes[question.id] = value.toDouble();
    }
    return AiDecisions(text: body, yes: yes, picks: picks);
  }

  // Returns the error for a response other than HTTP 200. `now` is for tests.
  static AiException errorFor(http.Response response, {DateTime? now}) {
    Object? decoded = _decode(response.body);
    Object? error = decoded is Map ? decoded["error"] : null;
    now ??= DateTime.now();
    Duration? ownLimitEnds = _ownLimitEnds(response, now);
    return _errorOf(
      error is Map ? error : const {},
      status: response.statusCode,
      retryAfter: aiRetryAfter(response),
      ownLimitEnds: ownLimitEnds,
      limitEnds: ownLimitEnds == null ? null : now.add(ownLimitEnds),
    );
  }

  // Returns how long until a limit of OpenRouter's own ends, or null for another refusal. Only these limits
  // say when they end, in milliseconds since the epoch; a busy provider doesn't.
  static Duration? _ownLimitEnds(http.Response response, DateTime now) {
    int? reset = int.tryParse(response.headers["x-ratelimit-reset"]?.trim() ?? "");
    if (reset == null) return null;
    Duration left = DateTime.fromMillisecondsSinceEpoch(reset).difference(now);
    return left.isNegative ? Duration.zero : left;
  }

  // `answered` is true for an error that came in place of an answer. The model may have worked on that
  // request already, so it isn't sent again.
  static AiException _errorOf(
    Map error, {
    int? status,
    Duration? retryAfter,
    Duration? ownLimitEnds,
    DateTime? limitEnds,
    bool answered = false,
  }) {
    Object? code = error["code"];
    int? statusCode = status ?? (code is int ? code : null);
    Object? text = error["message"];
    String? message = text is String && text.trim().isNotEmpty ? text : null;
    Object? metadata = error["metadata"];
    Object? step = metadata is Map ? metadata["failed_routing_step"] : null;
    AiErrorKind kind = switch (statusCode) {
      401 => AiErrorKind.keyRejected,
      402 when message?.contains("balance for files") == true => AiErrorKind.filesNeedCredit,
      402 => AiErrorKind.billing,
      404 when step == "Filter by Data Policy" => AiErrorKind.trainingNotAllowed,
      404 when step == "Filter by Image Support" => AiErrorKind.imagesNotRead,
      404 => AiErrorKind.modelNotFound,
      400 when message?.contains("is not a valid model ID") == true => AiErrorKind.modelNotFound,
      408 => AiErrorKind.tooSlow,
      // Free models have a limit per minute and one per day. The first ends while the request can wait.
      429 when ownLimitEnds != null && ownLimitEnds <= aiLongestWait => AiErrorKind.minuteLimit,
      429 when ownLimitEnds != null => AiErrorKind.quota,
      429 => AiErrorKind.busy,
      int status when status >= 500 => AiErrorKind.unavailable,
      _ => AiErrorKind.rejected,
    };
    return AiException(
      kind,
      provider: AiProvider.openRouter,
      statusCode: statusCode,
      detail: message,
      retryAfter: kind == AiErrorKind.minuteLimit ? ownLimitEnds : retryAfter,
      limitEnds: kind == AiErrorKind.quota ? limitEnds : null,
      canRetry: !answered &&
          (kind == AiErrorKind.busy ||
              kind == AiErrorKind.minuteLimit ||
              _overloaded.contains(statusCode)),
    );
  }
}

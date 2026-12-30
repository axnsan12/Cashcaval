import 'dart:async';

import 'package:budget/functions.dart' show getWordedTime;
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiTestedModels.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

// What every client of a provider shares: its errors, its answers and the way to cancel a request.

// Sends requests to one provider with the user's own key. It sends nothing by itself: each call comes from
// a button the user pressed, or from the category suggestions, which the user turned on for that
// (docs/features/ai-categories.md).
abstract class AiClient {
  // Sends `request` to a text model and returns the answer. Throws an AiException for a missing key, a
  // refusal, a network failure or an answer that can't be read, and an AiCancelledException once
  // `cancellation` is cancelled.
  Future<AiResponse> send(AiRequest request, {AiCancellation? cancellation});

  // Sends the next request of the conversation that `request` opens: the first message, then each turn of the model with
  // the results of its calls. With `only`, the model has to call that function. Throws as `send` does. A turn that
  // neither calls a function nor says anything can't be read.
  Future<AiTurn> converse(
    AiRequest request,
    List<(AiTurn, AiFunctionResults)> turns, {
    String? only,
    AiCancellation? cancellation,
  });

  // Asks a decision model the questions of `request`. Throws as `send` does. An answer that leaves out a
  // question can't be read.
  Future<AiDecisions> decide(AiRequest request, {AiCancellation? cancellation});
}

// Runs `call` on a connection of its own and returns the response, whatever its status. Throws an
// AiException when no response comes within `timeout`, and an AiCancelledException once `cancellation` is
// cancelled, which closes the connection.
Future<http.Response> callAiProvider(
  http.Client Function() httpClient,
  Future<http.Response> Function(http.Client client) call, {
  required AiProvider provider,
  required Duration timeout,
  AiCancellation? cancellation,
}) async {
  if (cancellation?.isCancelled == true) throw const AiCancelledException();
  http.Client client = _AbortingClient(httpClient());
  try {
    return await Future.any([
      call(client).timeout(timeout),
      if (cancellation != null)
        cancellation.whenCancelled.then((_) => throw const AiCancelledException()),
    ]);
  } on TimeoutException {
    throw AiException(AiErrorKind.tooSlow, provider: provider);
  } on AiException {
    rethrow;
  } on AiCancelledException {
    rethrow;
  } catch (e) {
    throw AiException(AiErrorKind.network, provider: provider, detail: e.runtimeType.toString());
  } finally {
    client.close();
  }
}

// Ends its requests when it is closed, also while an answer is still arriving. A browser's client ends only the
// requests that have no status yet, and OpenRouter sends the status long before the answer.
class _AbortingClient extends http.BaseClient {
  _AbortingClient(this._client);

  final http.Client _client;
  final Completer<void> _closed = Completer();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    http.AbortableRequest sent =
        http.AbortableRequest(request.method, request.url, abortTrigger: _closed.future)
          ..headers.addAll(request.headers)
          ..bodyBytes = await request.finalize().toBytes();
    return _client.send(sent);
  }

  @override
  void close() {
    if (!_closed.isCompleted) _closed.complete();
    _client.close();
  }
}

// Returns how long a refusal asks to wait, or null when it doesn't say it in seconds.
Duration? aiRetryAfter(http.Response response) {
  int? seconds = int.tryParse(response.headers["retry-after"]?.trim() ?? "");
  return seconds == null || seconds < 0 ? null : Duration(seconds: seconds);
}

// Returns when the next day of a provider's daily limits starts. Google counts from midnight in California, where this
// takes winter time all year, and OpenRouter from midnight in UTC.
DateTime nextAiDay(AiProvider provider, DateTime now) {
  Duration behind = Duration(hours: provider == AiProvider.gemini ? 8 : 0);
  DateTime there = now.toUtc().subtract(behind);
  return DateTime.utc(there.year, there.month, there.day + 1).add(behind);
}

enum AiErrorKind {
  // No key is saved on this device. Nothing was sent.
  noKey,
  // The provider refused the key: not valid, or not allowed to use the API.
  keyRejected,
  // HTTP 402: a project on prepaid billing with no credit left.
  billing,
  // HTTP 429: the key's rate limit or quota is used up.
  quota,
  // HTTP 429 of a limit per minute, which is free again by itself soon.
  minuteLimit,
  // HTTP 429 of a model whose provider has too many requests from everyone.
  busy,
  // The model ID doesn't name a model the key can use.
  modelNotFound,
  // The model's provider may train on what is sent, and the user or their account doesn't allow that.
  trainingNotAllowed,
  // The request has images, and the model reads only text.
  imagesNotRead,
  // The request has a PDF file, which the provider takes only from an account with credit.
  filesNeedCredit,
  // HTTP 5xx: the provider failed or is overloaded.
  unavailable,
  // The request didn't reach the provider, or the connection broke off.
  network,
  // No answer came back in time.
  tooSlow,
  // The model answered, but not in the shape asked for.
  malformedAnswer,
  // The model declined to answer, for example on safety grounds.
  blocked,
  // Any other refusal, with the provider's own message.
  rejected,
}

class AiException implements Exception {
  const AiException(
    this.kind, {
    this.provider = AiProvider.gemini,
    this.statusCode,
    this.detail,
    this.answer,
    this.retryAfter,
    this.canRetry = false,
    this.limitEnds,
  });

  final AiErrorKind kind;
  final AiProvider provider;
  final int? statusCode;
  // The provider's own message for a refusal, or what was wrong with an answer. Never holds the key.
  final String? detail;
  // What the model returned, when it is an answer that can't be read.
  final String? answer;

  // How long the provider asks to wait before another try.
  final Duration? retryAfter;
  // Whether the provider refused the request before any model worked on it, so that the same request can
  // be answered later.
  final bool canRetry;
  // When a used-up quota is free again. Null when the provider doesn't say that it is one of the day.
  final DateTime? limitEnds;

  // Whether the fix is in the AI settings, so the error can offer to open them.
  bool get fixInSettings =>
      kind == AiErrorKind.noKey ||
      kind == AiErrorKind.keyRejected ||
      kind == AiErrorKind.billing ||
      kind == AiErrorKind.quota ||
      kind == AiErrorKind.modelNotFound;

  // Returns the sentence shown where the request was made. `model` is the request's model.
  String message({String? model}) =>
      provider == AiProvider.gemini ? _geminiMessage(model) : _message(model);

  static String _time(DateTime at) => getWordedTime(null, at.toLocal());

  String _message(String? model) {
    String name = provider.label;
    String shownModel = model == null ? name : testedAiModel(model)?.name ?? aiModelId(model);
    return switch (kind) {
      AiErrorKind.noKey => "ai-error-no-key".tr(args: [name]),
      AiErrorKind.keyRejected => "ai-error-key-rejected".tr(args: [name]),
      AiErrorKind.billing => "ai-error-billing".tr(args: [name]),
      AiErrorKind.quota => "ai-error-quota".tr(args: [name, _time(limitEnds ?? nextAiDay(provider, DateTime.now()))]),
      AiErrorKind.minuteLimit => "ai-error-minute-limit".tr(args: [name]),
      AiErrorKind.busy => "ai-error-busy".tr(args: [shownModel]),
      AiErrorKind.modelNotFound => "ai-error-model-not-found".tr(args: [name, shownModel]),
      AiErrorKind.trainingNotAllowed => "ai-error-training-not-allowed".tr(),
      AiErrorKind.imagesNotRead => "ai-error-images-not-read".tr(),
      AiErrorKind.filesNeedCredit => "ai-error-files-need-credit".tr(args: [name]),
      AiErrorKind.unavailable => "ai-error-unavailable".tr(args: [name]),
      AiErrorKind.network => "ai-error-network".tr(args: [name]),
      AiErrorKind.tooSlow => "ai-error-too-slow".tr(args: [shownModel]),
      AiErrorKind.malformedAnswer => "ai-error-malformed".tr(),
      AiErrorKind.blocked => "ai-error-blocked".tr(),
      AiErrorKind.rejected =>
        "ai-error-rejected".tr(args: [name, detail ?? "HTTP " + (statusCode ?? 0).toString()]),
    };
  }

  String _geminiMessage(String? model) {
    switch (kind) {
      case AiErrorKind.noKey:
        return "gemini-error-no-key".tr();
      case AiErrorKind.keyRejected:
        return "gemini-error-key-rejected".tr();
      case AiErrorKind.billing:
        return "gemini-error-billing".tr();
      case AiErrorKind.quota:
        return limitEnds == null ? "gemini-error-quota".tr() : "gemini-error-day-limit".tr(args: [_time(limitEnds!)]);
      case AiErrorKind.minuteLimit:
        return "gemini-error-minute-limit".tr();
      case AiErrorKind.modelNotFound:
        return "gemini-error-model-not-found".tr(args: [model ?? ""]);
      case AiErrorKind.busy:
      case AiErrorKind.unavailable:
        return "gemini-error-unavailable".tr();
      case AiErrorKind.network:
        return "gemini-error-network".tr();
      case AiErrorKind.tooSlow:
        return "ai-error-too-slow".tr(args: [provider.label]);
      case AiErrorKind.malformedAnswer:
        return "gemini-error-malformed".tr();
      case AiErrorKind.blocked:
        return "gemini-error-blocked".tr();
      case AiErrorKind.trainingNotAllowed:
      case AiErrorKind.imagesNotRead:
      case AiErrorKind.filesNeedCredit:
      case AiErrorKind.rejected:
        return "gemini-error-rejected"
            .tr(args: [detail ?? "HTTP " + (statusCode ?? 0).toString()]);
    }
  }

  @override
  String toString() =>
      "AiException(" +
      kind.name +
      (statusCode == null ? "" : ", HTTP " + statusCode.toString()) +
      ")";
}

// A function that the model calls in a conversation.
class AiFunctionCall {
  const AiFunctionCall({required this.name, required this.arguments, this.id});

  // Names the call, so that its result can be matched to it. Null when the provider gives none.
  final String? id;
  final String name;
  // Empty when the model wrote something that is no JSON object.
  final Map<String, Object?> arguments;
}

// One answer of the model in a conversation.
class AiTurn {
  const AiTurn({required this.content, required this.calls, required this.text});

  // The answer in the provider's own format. The next request sends it back unchanged, because it can hold
  // signatures that the provider checks.
  final Map<String, Object?> content;
  final List<AiFunctionCall> calls;
  final String text;
}

// What the app answered to the calls of a turn: each call with its result.
typedef AiFunctionResults = List<(AiFunctionCall, Map<String, Object?>)>;

// Lets the user stop a request that is on its way. Cancelling closes the connection, and the call ends
// with an AiCancelledException. One tap has one of these for all the requests that follow from it.
class AiCancellation {
  // A request that `earlier` led to passes it, so that both count the same waits.
  AiCancellation({AiCancellation? earlier, this.mostWaiting}) : waitsUsed = earlier?.waitsUsed ?? {};

  // How many waits the last request to each model needed, by model (withAiRetries).
  final Map<String, int> waitsUsed;
  // The longest that a request may wait for a busy model, all its waits together. Null when only the number of tries
  // ends it.
  final Duration? mostWaiting;

  // What the request waits for before its next try, or null while a try runs.
  final ValueNotifier<AiWait?> waiting = ValueNotifier(null);
  // What a conversation is doing, or null for the sheet's own description.
  final ValueNotifier<String?> progress = ValueNotifier(null);

  final Completer<void> _cancelled = Completer<void>();

  bool get isCancelled => _cancelled.isCompleted;
  Future<void> get whenCancelled => _cancelled.future;

  // Whether the app gave up on a slow answer, and not the user.
  bool get wasTooSlow => _wasTooSlow;
  bool _wasTooSlow = false;

  void cancel({bool tooSlow = false}) {
    if (isCancelled) return;
    _wasTooSlow = tooSlow;
    _cancelled.complete();
  }
}

// A pause before a request is sent again.
class AiWait {
  const AiWait({required this.length, required this.nextTry, required this.tries});

  final Duration length;
  // Which try comes next, from 2 up to `tries`.
  final int nextTry;
  final int tries;
}

// Thrown by a request that the user cancelled.
class AiCancelledException implements Exception {
  const AiCancelledException();

  @override
  String toString() => "AiCancelledException";
}

// The answer of a text model.
class AiResponse {
  const AiResponse({required this.text, this.json, this.finishReason});

  // The answer's text parts, joined.
  final String text;
  // The decoded answer, when the request had a response schema.
  final Object? json;
  final String? finishReason;
}

// A model the key can use, as the provider's model list describes it.
class AiModelInfo {
  const AiModelInfo({
    required this.id,
    this.displayName,
    this.kind = AiModelKind.text,
  });

  final String id;
  final String? displayName;
  final AiModelKind kind;
}

// A decision model's answers.
class AiDecisions {
  const AiDecisions({required this.text, required this.yes, this.picks = const {}});

  // The answer as the model returned it.
  final String text;
  // How likely a yes is, from 0 to 1, by the question's ID.
  final Map<String, double> yes;
  // How likely each answer of a choice is, from 0 to 1, by the question's ID and the answer's key.
  final Map<String, Map<String, double>> picks;
}

// Returns how likely each answer of the choice `question` is, from the provider's `answer` to it. Null when it can't be
// read. The picked answer is always in it.
Map<String, double>? readAiChoice(AiQuestion question, Object? answer) {
  if (answer is! Map) return null;
  Object? picked = answer["choice"];
  if (picked is! String || !question.options!.containsKey(picked)) return null;
  Object? likely = answer["probabilities"];
  Map<String, double> read = {
    if (likely is Map)
      for (MapEntry entry in likely.entries)
        if (entry.value case num value when question.options!.containsKey(entry.key) && value >= 0 && value <= 1)
          entry.key as String: value.toDouble(),
  };
  if (!read.containsKey(picked)) {
    Object? confidence = answer["confidence"];
    if (confidence is! num || confidence < 0 || confidence > 1) return null;
    read[picked] = confidence.toDouble();
  }
  return read;
}

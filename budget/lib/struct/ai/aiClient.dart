import 'dart:async';

import 'package:budget/struct/ai/aiRequest.dart';
import 'package:easy_localization/easy_localization.dart';

// What every client of a provider shares: its errors, its answers and the way to cancel a request.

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
  // HTTP 404: the model ID doesn't name a model the key can use.
  modelNotFound,
  // HTTP 5xx: the provider failed or is overloaded.
  unavailable,
  // The request didn't reach the provider, or no answer came back in time.
  network,
  // The model answered, but not in the shape asked for.
  malformedAnswer,
  // The model declined to answer, for example on safety grounds.
  blocked,
  // Any other refusal, with the provider's own message.
  rejected,
}

class AiException implements Exception {
  const AiException(this.kind, {this.statusCode, this.detail, this.answer});

  final AiErrorKind kind;
  final int? statusCode;
  // The provider's own message for a refusal, or what was wrong with an answer. Never holds the key.
  final String? detail;
  // What the model returned, when it is an answer that can't be read.
  final String? answer;

  // Whether the fix is in the AI settings, so the error can offer to open them.
  bool get fixInSettings =>
      kind == AiErrorKind.noKey ||
      kind == AiErrorKind.keyRejected ||
      kind == AiErrorKind.billing ||
      kind == AiErrorKind.quota ||
      kind == AiErrorKind.modelNotFound;

  // Returns the sentence shown where the request was made.
  String message({String? model}) {
    switch (kind) {
      case AiErrorKind.noKey:
        return "gemini-error-no-key".tr();
      case AiErrorKind.keyRejected:
        return "gemini-error-key-rejected".tr();
      case AiErrorKind.billing:
        return "gemini-error-billing".tr();
      case AiErrorKind.quota:
        return "gemini-error-quota".tr();
      case AiErrorKind.minuteLimit:
        return "gemini-error-minute-limit".tr();
      case AiErrorKind.modelNotFound:
        return "gemini-error-model-not-found".tr(args: [model ?? ""]);
      case AiErrorKind.unavailable:
        return "gemini-error-unavailable".tr();
      case AiErrorKind.network:
        return "gemini-error-network".tr();
      case AiErrorKind.malformedAnswer:
        return "gemini-error-malformed".tr();
      case AiErrorKind.blocked:
        return "gemini-error-blocked".tr();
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

// Lets the user stop a request that is on its way. Cancelling closes the connection, and the call ends
// with an AiCancelledException.
class AiCancellation {
  final Completer<void> _cancelled = Completer<void>();

  bool get isCancelled => _cancelled.isCompleted;
  Future<void> get whenCancelled => _cancelled.future;

  void cancel() {
    if (!isCancelled) _cancelled.complete();
  }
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
  const AiDecisions({required this.text, required this.yes});

  // The answer as the model returned it.
  final String text;
  // How likely a yes is, from 0 to 1, by the question's ID.
  final Map<String, double> yes;
}

import 'dart:convert';

import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/external/aiSuggestionStore.dart';
import 'package:flutter/foundation.dart';

// The requests of all AI features that failed on this device (docs/features/ai-providers.md §5.5). Some fail without a
// word where they were made, such as a category suggestion, so the AI settings list them. None of it is synced, backed
// up or exported. The request and its answer aren't in it.

const String aiErrorsFileName = "aiErrors.json";

// What the list keeps.
const int maxAiErrors = 100;
const Duration aiErrorsKept = Duration(days: 30);
// The most characters of a provider's own message.
const int _longestDetail = 300;

class LoggedAiError {
  const LoggedAiError({
    required this.at,
    required this.purpose,
    required this.model,
    required this.kind,
    this.statusCode,
    this.detail,
    this.tries = 1,
  });

  final DateTime at;
  final AiPurpose purpose;
  final String model;
  final AiErrorKind kind;
  final int? statusCode;
  // The provider's own message, or what was wrong with an answer.
  final String? detail;
  // How many times the request was sent.
  final int tries;

  Map<String, Object?> toJson() => {
        "at": at.millisecondsSinceEpoch,
        "purpose": purpose.name,
        "model": model,
        "kind": kind.name,
        if (statusCode != null) "status": statusCode,
        if (detail != null) "detail": detail,
        "tries": tries,
      };

  static LoggedAiError? fromJson(Object? json) {
    if (json case {"at": int at, "purpose": String purpose, "model": String model, "kind": String kind, "tries": int tries}) {
      AiPurpose? of = AiPurpose.values.asNameMap()[purpose];
      AiErrorKind? what = AiErrorKind.values.asNameMap()[kind];
      if (of == null || what == null) return null;
      return LoggedAiError(
        at: DateTime.fromMillisecondsSinceEpoch(at),
        purpose: of,
        model: model,
        kind: what,
        statusCode: json["status"] is int ? json["status"] as int : null,
        detail: json["detail"] is String ? json["detail"] as String : null,
        tries: tries,
      );
    }
    return null;
  }
}

class AiErrorLog {
  AiErrorLog({SuggestionStorage? storage, DateTime Function()? now})
      : storage = storage ??
            (kIsWeb ? PreferencesSuggestionStorage("aiErrors") : FileSuggestionStorage(aiErrorsFileName)),
        _now = now ?? DateTime.now;

  final SuggestionStorage storage;
  final DateTime Function() _now;
  // Counts the changes, so that a page can follow them.
  final ValueNotifier<int> changes = ValueNotifier(0);
  // The errors, oldest first, once they are read.
  List<LoggedAiError>? _errors;
  bool _writing = false;
  // Whether an error came or went since the last write began.
  bool _changed = false;

  Future<List<LoggedAiError>> _all() async {
    if (_errors == null) {
      List<LoggedAiError> read = await _load();
      _errors ??= read;
    }
    return _errors!;
  }

  Future<List<LoggedAiError>> _load() async {
    try {
      return [
        for (Object? one in jsonDecode(await storage.read() ?? "[]") as List)
          if (LoggedAiError.fromJson(one) case LoggedAiError error) error,
      ];
    } catch (_) {
      // A damaged file can't be shown, and nothing else needs it.
      return [];
    }
  }

  void _trim(List<LoggedAiError> errors) {
    DateTime oldest = _now().subtract(aiErrorsKept);
    errors.removeWhere((error) => error.at.isBefore(oldest));
    if (errors.length > maxAiErrors) errors.removeRange(0, errors.length - maxAiErrors);
  }

  // Returns the errors, newest first.
  Future<List<LoggedAiError>> all() async {
    List<LoggedAiError> errors = await _all();
    _trim(errors);
    return errors.reversed.toList();
  }

  // Adds the error that `request` ended with after `tries` tries. A request without a key was never sent, so it isn't
  // listed.
  Future<void> add(AiRequest request, AiException error, {int tries = 1}) async {
    if (error.kind == AiErrorKind.noKey) return;
    String? detail = error.detail?.trim();
    LoggedAiError logged = LoggedAiError(
      at: _now(),
      purpose: request.purpose,
      model: request.model,
      kind: error.kind,
      statusCode: error.statusCode,
      detail: detail == null || detail.isEmpty
          ? null
          : detail.length > _longestDetail
              ? detail.substring(0, _longestDetail) + "…"
              : detail,
      tries: tries,
    );
    await _change((errors) => errors.add(logged));
  }

  // Adds that the app gave up on `request`, because the answer took too long.
  Future<void> addTooSlow(AiRequest request, {int tries = 1}) =>
      add(request, AiException(AiErrorKind.tooSlow, provider: aiProviderOf(request.model)), tries: tries);

  Future<void> clear() => _change((errors) => errors.clear());

  // Applies `change` and writes the list. A write that runs already takes up the change after it.
  Future<void> _change(void Function(List<LoggedAiError> errors) change) async {
    List<LoggedAiError> errors = await _all();
    change(errors);
    _trim(errors);
    changes.value++;
    _changed = true;
    if (_writing) return;
    _writing = true;
    try {
      while (_changed) {
        _changed = false;
        await storage.write(jsonEncode([for (LoggedAiError error in errors) error.toJson()]));
      }
    } catch (_) {
      // A list that can't be written must not change how a request ends.
    } finally {
      _writing = false;
    }
  }
}

// The log the app uses. Tests replace it with one in memory.
AiErrorLog aiErrorLog = AiErrorLog();

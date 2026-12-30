import 'dart:convert';
import 'dart:math';

import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/ai/aiTestedModels.dart';
import 'package:budget/struct/databaseGlobal.dart';

// When the category suggestions may send a request (docs/features/ai-categories.md §5.9). They stop at a part of what
// the provider allows, so that a receipt scan always goes through, and pause after a refusal. Nothing of this is
// synced or backed up.

// SharedPreferences key: {provider: {"day", "used", "until", "reason", "errors", "refusals", "busyUntil"}}.
const String categoryPausePreference = "aiCategoryPause";

// The most requests in a minute and in a day. OpenRouter answers 50 a day from all free models together.
const int categoryRequestsPerMinute = 10;
const int categoryRequestsPerDay = 300;
const int categoryRequestsPerDayFree = 20;

// How long to wait after three errors in a row.
const Duration _errorPause = Duration(minutes: 10);

// How long to wait after each refusal of a busy model in a row. The last one repeats. Every refusal counts against the
// limit per day, here and at Gemini.
const List<Duration> categoryBusyPauses = [Duration(minutes: 2), Duration(minutes: 10), Duration(minutes: 30)];
// How long after such a pause a refusal still counts as one in a row.
const Duration _busySpell = Duration(hours: 1);

// Why the suggestions pause for longer than a moment. The AI settings say so.
enum CategoryPause {
  // The limit of the day is used up, the provider's or the app's own.
  day,
  // The provider refused the key.
  key,
  // No credit is left.
  credit,
  // The model is gone.
  model,
  // The model's provider may train on what is sent, and the user doesn't allow that.
  training,
}

class CategoryRequestLimits {
  CategoryRequestLimits({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  // When the requests of the last minute went out.
  final List<DateTime> _recent = [];
  // The end of a short pause, which only this run of the app knows.
  DateTime? _briefly;

  Map<String, Object?> _read(AiProvider provider) {
    try {
      Object? all = jsonDecode(sharedPreferences.getString(categoryPausePreference) ?? "{}");
      Object? one = all is Map ? all[provider.name] : null;
      if (one is Map) return Map<String, Object?>.from(one);
    } catch (_) {}
    return {};
  }

  Future<void> _write(AiProvider provider, Map<String, Object?> value) async {
    Map<String, Object?> all = {
      for (AiProvider other in AiProvider.values) other.name: other == provider ? value : _read(other),
    };
    await sharedPreferences.setString(categoryPausePreference, jsonEncode(all));
  }

  DateTime _nextDay(AiProvider provider) => nextAiDay(provider, _now());

  String _day(AiProvider provider) => _nextDay(provider).toIso8601String();

  int _used(AiProvider provider) {
    Map<String, Object?> state = _read(provider);
    Object? used = state["used"];
    return state["day"] == _day(provider) && used is int ? used : 0;
  }

  static int perDay(String model) {
    bool free = aiProviderOf(model) == AiProvider.openRouter &&
        (testedAiModel(model)?.free ?? aiModelId(model).endsWith(":free"));
    return free ? categoryRequestsPerDayFree : categoryRequestsPerDay;
  }

  // Why the suggestions of `model` pause for longer than a moment, or null while they don't.
  CategoryPause? pauseOf(String model) {
    AiProvider provider = aiProviderOf(model);
    Map<String, Object?> state = _read(provider);
    Object? until = state["until"];
    CategoryPause? reason = CategoryPause.values.asNameMap()[state["reason"]];
    if (reason != null && (until is! int || _now().millisecondsSinceEpoch < until)) return reason;
    return _used(provider) >= perDay(model) ? CategoryPause.day : null;
  }

  // Whether a request may go to `model` now.
  bool mayAsk(String model) {
    DateTime now = _now();
    if (aiModelNeedsTraining(model) || pauseOf(model) != null) return false;
    if (_briefly != null && now.isBefore(_briefly!)) return false;
    if (_busyUntil(_read(aiProviderOf(model))) case DateTime until when now.isBefore(until)) return false;
    _recent.removeWhere((at) => now.difference(at) >= const Duration(minutes: 1));
    return _recent.length < categoryRequestsPerMinute;
  }

  // Returns when the last pause for a busy model ends or ended, or null when the model has answered since.
  static DateTime? _busyUntil(Map<String, Object?> state) =>
      state["busyUntil"] is int ? DateTime.fromMillisecondsSinceEpoch(state["busyUntil"] as int) : null;

  // Counts a request that goes out now.
  Future<void> asked(String model) async {
    AiProvider provider = aiProviderOf(model);
    _recent.add(_now());
    await _write(provider, {
      ..._read(provider),
      "day": _day(provider),
      "used": _used(provider) + 1,
    });
  }

  // Forgets the errors and refusals before an answer.
  Future<void> answered(String model) async {
    AiProvider provider = aiProviderOf(model);
    Map<String, Object?> state = _read(provider);
    int before = state.length;
    state.removeWhere((key, _) => const {"errors", "refusals", "busyUntil"}.contains(key));
    if (state.length < before) await _write(provider, state);
  }

  // Pauses as long as `error` asks for.
  Future<void> failed(String model, AiException error) async {
    AiProvider provider = aiProviderOf(model);
    Map<String, Object?> state = _read(provider);
    CategoryPause? reason = switch (error.kind) {
      AiErrorKind.quota => CategoryPause.day,
      AiErrorKind.noKey || AiErrorKind.keyRejected => CategoryPause.key,
      AiErrorKind.billing => CategoryPause.credit,
      AiErrorKind.modelNotFound => CategoryPause.model,
      AiErrorKind.trainingNotAllowed => CategoryPause.training,
      _ => null,
    };
    if (reason != null) {
      await _write(provider, {
        ...state..remove("errors"),
        "reason": reason.name,
        "until": reason == CategoryPause.day ? _nextDay(provider).millisecondsSinceEpoch : null,
      });
      return;
    }
    if (error.kind == AiErrorKind.minuteLimit) {
      _briefly = _now().add(error.retryAfter ?? const Duration(minutes: 1));
      return;
    }
    // Nothing reached the provider, so nothing was used up.
    if (error.kind == AiErrorKind.network) return;
    if (error.kind == AiErrorKind.busy || error.kind == AiErrorKind.unavailable) {
      await _refused(provider, state, error.retryAfter ?? Duration.zero);
      return;
    }
    Object? before = state["errors"];
    int errors = (before is int ? before : 0) + 1;
    if (errors >= 3) {
      _briefly = _now().add(_errorPause);
      errors = 0;
    }
    await _write(provider, {...state, "errors": errors});
  }

  // Pauses for a busy model, for longer after each refusal and at least for `asked`.
  Future<void> _refused(AiProvider provider, Map<String, Object?> state, Duration asked) async {
    DateTime now = _now();
    DateTime? last = _busyUntil(state);
    // This request went out before the pause began.
    if (last != null && now.isBefore(last)) return;
    Object? counted = state["refusals"];
    int before = counted is int && last != null && now.difference(last) < _busySpell ? counted : 0;
    Duration pause = categoryBusyPauses[min(before, categoryBusyPauses.length - 1)];
    await _write(provider, {
      ...state,
      "refusals": before + 1,
      "busyUntil": now.add(asked > pause ? asked : pause).millisecondsSinceEpoch,
    });
  }

  // Ends a pause that waits for the user, such as one for a refused key, and a short one. A used up day stays used up,
  // and the next pause for a busy model is still a longer one.
  Future<void> tryAgain() async {
    _briefly = null;
    for (AiProvider provider in AiProvider.values) {
      Map<String, Object?> state = _read(provider);
      if (_busyUntil(state) case DateTime until when _now().isBefore(until)) {
        state["busyUntil"] = _now().millisecondsSinceEpoch;
        await _write(provider, state);
      }
      if (state["reason"] == null || state["reason"] == CategoryPause.day.name) continue;
      await _write(provider, state
        ..remove("reason")
        ..remove("until"));
    }
  }
}

// The limits the app uses. Tests replace them with ones on a fixed clock.
CategoryRequestLimits categoryRequestLimits = CategoryRequestLimits();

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

// SharedPreferences key: {provider: {"day", "used", "until", "reason", "errors", "refusals"}}.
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

// Why the suggestions pause. The AI settings say so, and the user can end every pause there.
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
  // The provider's limit per minute is used up.
  minute,
  // The provider refused the request, because the model is busy or down.
  busy,
  // Three requests in a row got no answer that can be read.
  errors,
}

// The pauses that an answer ends.
const Set<CategoryPause> _briefPauses = {CategoryPause.minute, CategoryPause.busy, CategoryPause.errors};

// A pause that goes on now. Without an end, it waits for the user.
typedef ActiveCategoryPause = ({CategoryPause reason, DateTime? until});

class CategoryRequestLimits {
  CategoryRequestLimits({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  // When the requests of the last minute went out.
  final List<DateTime> _recent = [];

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

  static DateTime? _until(Map<String, Object?> state) =>
      state["until"] is int ? DateTime.fromMillisecondsSinceEpoch(state["until"] as int) : null;

  static CategoryPause? _reason(Map<String, Object?> state) => CategoryPause.values.asNameMap()[state["reason"]];

  // Returns the pause of the suggestions of `model`, or null while there is none.
  ActiveCategoryPause? pauseOf(String model) {
    AiProvider provider = aiProviderOf(model);
    Map<String, Object?> state = _read(provider);
    CategoryPause? reason = _reason(state);
    DateTime? until = _until(state);
    if (reason != null && (until == null || _now().isBefore(until))) return (reason: reason, until: until);
    return _used(provider) >= perDay(model) ? (reason: CategoryPause.day, until: _nextDay(provider)) : null;
  }

  // Whether a request may go to `model` now.
  bool mayAsk(String model) {
    DateTime now = _now();
    if (aiModelNeedsTraining(model) || pauseOf(model) != null) return false;
    _recent.removeWhere((at) => now.difference(at) >= const Duration(minutes: 1));
    return _recent.length < categoryRequestsPerMinute;
  }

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
    Set<String> over = {"errors", "refusals", if (_briefPauses.contains(_reason(state))) ...{"reason", "until"}};
    if (over.any(state.containsKey)) await _write(provider, state..removeWhere((key, _) => over.contains(key)));
  }

  // Pauses as long as `error` asks for.
  Future<void> failed(String model, AiException error) async {
    // Nothing reached the provider, so nothing was used up.
    if (error.kind == AiErrorKind.network) return;
    AiProvider provider = aiProviderOf(model);
    Map<String, Object?> state = _read(provider);
    DateTime now = _now();
    Future<void> pause(CategoryPause reason, DateTime? until, {int? refusals}) => _write(provider, {
          ...state..remove("errors"),
          "reason": reason.name,
          "until": until?.millisecondsSinceEpoch,
          if (refusals != null) "refusals": refusals,
        });
    CategoryPause? lasting = switch (error.kind) {
      AiErrorKind.quota => CategoryPause.day,
      AiErrorKind.noKey || AiErrorKind.keyRejected => CategoryPause.key,
      AiErrorKind.billing => CategoryPause.credit,
      AiErrorKind.modelNotFound => CategoryPause.model,
      AiErrorKind.trainingNotAllowed => CategoryPause.training,
      _ => null,
    };
    if (lasting != null) return pause(lasting, lasting == CategoryPause.day ? _nextDay(provider) : null);
    // This request went out before the pause began.
    if (pauseOf(model) != null) return;
    if (error.kind == AiErrorKind.minuteLimit) {
      return pause(CategoryPause.minute, now.add(error.retryAfter ?? const Duration(minutes: 1)));
    }
    if (error.kind == AiErrorKind.busy || error.kind == AiErrorKind.unavailable) {
      DateTime? last = _until(state);
      Object? counted = state["refusals"];
      int before = counted is int && last != null && now.difference(last) < _busySpell ? counted : 0;
      Duration length = categoryBusyPauses[min(before, categoryBusyPauses.length - 1)];
      Duration? asked = error.retryAfter;
      if (asked != null && asked > length) length = asked;
      return pause(CategoryPause.busy, now.add(length), refusals: before + 1);
    }
    Object? before = state["errors"];
    int errors = (before is int ? before : 0) + 1;
    if (errors >= 3) return pause(CategoryPause.errors, now.add(_errorPause));
    await _write(provider, {...state, "errors": errors});
  }

  // Ends the pause of `model`, because the user asked for it or changed what it waited for. The next refusal of a busy
  // model then pauses for the shortest time again, and after a used-up day the requests count from zero.
  Future<void> resume(String model) async {
    AiProvider provider = aiProviderOf(model);
    ActiveCategoryPause? pause = pauseOf(model);
    if (pause == null) return;
    Set<String> over = {"reason", "until", "errors", "refusals", if (pause.reason == CategoryPause.day) "used"};
    await _write(provider, _read(provider)..removeWhere((key, _) => over.contains(key)));
  }

  // Forgets everything about `provider`, whose key is another one now.
  Future<void> forget(AiProvider provider) async {
    if (_read(provider).isNotEmpty) await _write(provider, {});
  }
}

// The limits the app uses. Tests replace them with ones on a fixed clock.
CategoryRequestLimits categoryRequestLimits = CategoryRequestLimits();

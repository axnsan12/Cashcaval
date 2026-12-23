import 'dart:convert';
import 'dart:io';
import 'dart:math' show max;

import 'package:budget/struct/external/geminiReconcile.dart';
import 'package:budget/struct/external/reconcilePairs.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The device-local store of Gemini's suggestions (docs/features/external-accounts.md §6.6): the
// suggestions that nobody confirmed or rejected yet, and the fingerprints of the rejected ones. Gemini's
// output is not deterministic, so none of this is synced, backed up or exported.

// Where the store's JSON lives.
abstract class SuggestionStorage {
  Future<String?> read();
  Future<void> write(String json);
}

// The app-private file `externalGeminiSuggestions.json`.
class FileSuggestionStorage implements SuggestionStorage {
  static const String fileName = "externalGeminiSuggestions.json";

  Future<File> _file() async =>
      File("${(await getApplicationSupportDirectory()).path}/$fileName");

  @override
  Future<String?> read() async {
    File file = await _file();
    return await file.exists() ? file.readAsString() : null;
  }

  @override
  Future<void> write(String json) async {
    File file = await _file();
    await file.parent.create(recursive: true);
    await file.writeAsString(json, flush: true);
  }
}

// The web build has no app-private files, so the browser's local storage holds the same JSON.
class PreferencesSuggestionStorage implements SuggestionStorage {
  static const String key = "externalGeminiSuggestions";

  @override
  Future<String?> read() async => (await SharedPreferences.getInstance()).getString(key);

  @override
  Future<void> write(String json) async =>
      (await SharedPreferences.getInstance()).setString(key, json);
}

// Keeps the JSON in memory, for tests.
class MemorySuggestionStorage implements SuggestionStorage {
  String? json;

  @override
  Future<String?> read() async => json;

  @override
  Future<void> write(String value) async => json = value;
}

// What one request asked about and what the rows explain, for the head of the suggestions page.
class ReconcileRun {
  const ReconcileRun({
    required this.at,
    required this.bankRows,
    required this.cashcavalRows,
    required this.asked,
    required this.missing,
    required this.breakdown,
    this.difference,
  });

  final DateTime at;
  final int bankRows;
  final int cashcavalRows;
  // How many questions Gemini answered. 0 when no amounts fit, and Gemini wasn't asked.
  final int asked;
  // The keys of the bank rows that no suggestion found an entry for.
  final List<String> missing;
  final ReconcileBreakdown breakdown;
  // The bank's balance minus Cashcaval's, or null when no difference was known.
  final double? difference;

  Map<String, Object?> toJson() => {
        "at": at.millisecondsSinceEpoch,
        "bank": bankRows,
        "cashcaval": cashcavalRows,
        "asked": asked,
        "missing": missing,
        "breakdown": breakdown.toJson(),
        if (difference != null) "difference": difference,
      };

  // Reads what `toJson` wrote. Returns null for anything else.
  static ReconcileRun? fromJson(Object? json) {
    if (json is! Map) return null;
    ReconcileBreakdown? breakdown = ReconcileBreakdown.fromJson(json["breakdown"]);
    if (breakdown == null || json["at"] is! int) return null;
    return ReconcileRun(
      at: DateTime.fromMillisecondsSinceEpoch(json["at"] as int),
      bankRows: json["bank"] is int ? json["bank"] as int : 0,
      cashcavalRows: json["cashcaval"] is int ? json["cashcaval"] as int : 0,
      asked: json["asked"] is int ? json["asked"] as int : 0,
      missing: [
        if (json["missing"] is List)
          for (Object? key in json["missing"] as List)
            if (key is String) key,
      ],
      breakdown: breakdown,
      difference: json["difference"] is num ? (json["difference"] as num).toDouble() : null,
    );
  }
}

// The most rejected fingerprints the store keeps. The oldest go first.
const int maxRejectedSuggestions = 2000;

class GeminiSuggestionStore {
  GeminiSuggestionStore({SuggestionStorage? storage, DateTime Function()? clock})
      : _storage = storage ?? (kIsWeb ? PreferencesSuggestionStorage() : FileSuggestionStorage()),
        _clock = clock ?? DateTime.now;

  final SuggestionStorage _storage;
  final DateTime Function() _clock;
  // Runs reads and writes one after another, so two taps never overwrite each other.
  Future<void> _queue = Future.value();

  Future<T> _locked<T>(Future<T> Function() work) {
    Future<T> result = _queue.then((_) => work());
    _queue = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  Future<_State> _load() async {
    try {
      String? text = await _storage.read();
      if (text == null || text.isEmpty) return _State();
      Object? json = jsonDecode(text);
      if (json is! Map) return _State();
      DateTime cutoff = _clock().subtract(geminiSuggestionLifetime);
      return _State(
        suggestions: [
          for (Object? s in json["suggestions"] is List ? json["suggestions"] as List : const [])
            if (GeminiSuggestion.fromJson(s) case GeminiSuggestion suggestion)
              if (suggestion.createdAt.isAfter(cutoff)) suggestion,
        ],
        rejected: [
          if (json["rejected"] is List)
            for (Object? r in json["rejected"] as List)
              if (r case {"account": String account, "fingerprint": String fingerprint})
                (account: account, fingerprint: fingerprint),
        ],
        runs: {
          if (json["runs"] is Map)
            for (MapEntry e in (json["runs"] as Map).entries)
              if (ReconcileRun.fromJson(e.value) case ReconcileRun run) e.key.toString(): run,
        },
      );
    } catch (e) {
      // A damaged file holds nothing worth keeping: its suggestions are cheap to ask for again.
      return _State();
    }
  }

  Future<void> _save(_State state) => _storage.write(jsonEncode({
        "version": 1,
        "suggestions": [for (GeminiSuggestion s in state.suggestions) s.toJson()],
        "rejected": [
          for (_Rejected r in state.rejected.skip(max(0, state.rejected.length - maxRejectedSuggestions)))
            {"account": r.account, "fingerprint": r.fingerprint},
        ],
        "runs": {for (MapEntry<String, ReconcileRun> e in state.runs.entries) e.key: e.value.toJson()},
      }));

  // Returns the suggestions of `accountPk` that wait for the user, newest first.
  Future<List<GeminiSuggestion>> pending(String accountPk) => _locked(() async {
        _State state = await _load();
        return [
          for (GeminiSuggestion s in state.suggestions)
            if (s.accountPk == accountPk) s,
        ]..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      });

  Future<Set<String>> rejected() =>
      _locked(() async => {for (_Rejected r in (await _load()).rejected) r.fingerprint});

  Future<ReconcileRun?> runOf(String accountPk) =>
      _locked(() async => (await _load()).runs[accountPk]);

  // Stores the suggestions of a new request for `accountPk`. Earlier ones of the account that are
  // neither confirmed nor rejected give way to the new answer.
  Future<void> replacePending(
    String accountPk,
    List<GeminiSuggestion> suggestions,
    ReconcileRun run,
  ) =>
      _locked(() async {
        _State state = await _load();
        state.suggestions
          ..removeWhere((s) => s.accountPk == accountPk)
          ..addAll(suggestions);
        state.runs[accountPk] = run;
        await _save(state);
      });

  // Removes a suggestion that the user confirmed.
  Future<void> confirm(GeminiSuggestion suggestion) => _locked(() async {
        _State state = await _load();
        state.suggestions.removeWhere((s) => s.fingerprint == suggestion.fingerprint);
        await _save(state);
      });

  // Removes a suggestion and keeps its fingerprint, so it is never shown again.
  Future<void> reject(GeminiSuggestion suggestion) => _locked(() async {
        _State state = await _load();
        state.suggestions.removeWhere((s) => s.fingerprint == suggestion.fingerprint);
        if (!state.rejected.any((r) => r.fingerprint == suggestion.fingerprint)) {
          state.rejected.add((account: suggestion.accountPk, fingerprint: suggestion.fingerprint));
        }
        await _save(state);
      });

  // Takes a rejected suggestion back, so Gemini may propose it again.
  Future<void> unreject(String fingerprint) => _locked(() async {
        _State state = await _load();
        state.rejected.removeWhere((r) => r.fingerprint == fingerprint);
        await _save(state);
      });

  // Forgets everything of one account, when it is unlinked. The fingerprints of its rejected
  // suggestions go too: they hold row keys, and the key of a statement row holds the bank's text.
  // Writes only when the store holds something of the account. A store that can't be written does not
  // fail the unlink.
  Future<void> forgetAccount(String accountPk) => _locked(() async {
        _State state = await _load();
        bool held = state.runs.containsKey(accountPk) ||
            state.suggestions.any((s) => s.accountPk == accountPk) ||
            state.rejected.any((r) => r.account == accountPk);
        if (!held) return;
        state.runs.remove(accountPk);
        state.suggestions.removeWhere((s) => s.accountPk == accountPk);
        state.rejected.removeWhere((r) => r.account == accountPk);
        try {
          await _save(state);
        } catch (_) {}
      });
}

// A rejected suggestion: its external account and its fingerprint.
typedef _Rejected = ({String account, String fingerprint});

class _State {
  _State({
    List<GeminiSuggestion>? suggestions,
    List<_Rejected>? rejected,
    Map<String, ReconcileRun>? runs,
  })  : suggestions = suggestions ?? [],
        rejected = rejected ?? [],
        runs = runs ?? {};

  final List<GeminiSuggestion> suggestions;
  final List<_Rejected> rejected;
  final Map<String, ReconcileRun> runs;
}

// The store the app uses. Tests replace it with one on memory storage.
GeminiSuggestionStore geminiSuggestionStore = GeminiSuggestionStore();

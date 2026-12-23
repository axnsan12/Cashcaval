import 'dart:convert';

import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/gemini/geminiSettings.dart';

// The models the user can pick from: their order, and the list that Gemini gave for the saved key. The
// device keeps that list until the key changes (saveGeminiKey). It is stored in SharedPreferences under
// geminiModelListPreference, outside the settings, so it stays out of backups and sync:
// {"loadedAt": ISO date, "models": [{"id": …, "name": …, "kind": …}]}. A text model has no kind there.

// The model list of the saved key, as Gemini gave it at loadedAt.
class GeminiModelList {
  const GeminiModelList({required this.models, required this.loadedAt});

  final List<GeminiModelInfo> models;
  final DateTime loadedAt;

  // Returns the models of one kind.
  List<GeminiModelInfo> of(GeminiModelKind kind) => [
        for (GeminiModelInfo model in models)
          if (model.kind == kind) model,
      ];
}

final RegExp _numberedModel = RegExp(r"^gemini-(\d+(?:\.\d+)*)(?=-|$)");

// Returns the version in an ID such as gemini-3.8-flash, as [3, 8], or null when the ID doesn't start
// with a number after "gemini-".
List<int>? _versionOf(String id) => _numberedModel
    .firstMatch(id)
    ?.group(1)!
    .split(".")
    .map(int.parse)
    .toList();

int _compareVersions(List<int> a, List<int> b) {
  for (int i = 0; i < a.length || i < b.length; i++) {
    int difference =
        (i < a.length ? a[i] : 0).compareTo(i < b.length ? b[i] : 0);
    if (difference != 0) return difference;
  }
  return 0;
}

// Orders models for the model sheet: the default model first, then gemini-<number> from the highest
// number down, then the others. Models with the same number, and the others, go by ID. Gemini's list
// has no release dates to sort by. The default model of `kind` is there even when `models` lacks it.
List<GeminiModelInfo> sortGeminiModels(Iterable<GeminiModelInfo> models,
    {GeminiModelKind kind = GeminiModelKind.text}) {
  String standard = defaultModelOf(kind);
  int rank(GeminiModelInfo model) => model.id == standard
      ? 0
      : _versionOf(model.id) != null
          ? 1
          : 2;
  Map<String, GeminiModelInfo> byId = {
    standard: GeminiModelInfo(id: standard, kind: kind),
    for (GeminiModelInfo model in models) model.id: model,
  };
  return byId.values.toList()
    ..sort((a, b) {
      int order = rank(a).compareTo(rank(b));
      if (order == 0 && rank(a) == 1) {
        order = _compareVersions(_versionOf(b.id)!, _versionOf(a.id)!);
      }
      return order != 0 ? order : a.id.compareTo(b.id);
    });
}

// Returns the list this device keeps, or null when none was loaded for the saved key.
GeminiModelList? savedGeminiModels() {
  String? stored = sharedPreferences.getString(geminiModelListPreference);
  if (stored == null) return null;
  try {
    Map<String, dynamic> json = jsonDecode(stored);
    return GeminiModelList(
      loadedAt: DateTime.parse(json["loadedAt"] as String),
      models: [
        for (Map<String, dynamic> model
            in (json["models"] as List).cast<Map<String, dynamic>>())
          GeminiModelInfo(
            id: model["id"] as String,
            displayName: model["name"] as String?,
            kind: model["kind"] == GeminiModelKind.decision.name
                ? GeminiModelKind.decision
                : GeminiModelKind.text,
          ),
      ],
    );
  } catch (e) {
    return null;
  }
}

// Asks Gemini for the models the saved key can use and keeps the list on this device. Throws a
// GeminiException when that fails; the list kept before then stays.
Future<GeminiModelList> loadGeminiModels({DateTime? now}) async {
  String? key = await readGeminiKey();
  GeminiModelList list = GeminiModelList(
    models: await geminiClient.listModels(),
    loadedAt: now ?? DateTime.now(),
  );
  // The user can replace the key while the list is on its way.
  if (await readGeminiKey() == key) {
    await sharedPreferences.setString(
      geminiModelListPreference,
      jsonEncode({
        "loadedAt": list.loadedAt.toIso8601String(),
        "models": [
          for (GeminiModelInfo model in list.models)
            {
              "id": model.id,
              if (model.displayName != null) "name": model.displayName,
              if (model.kind != GeminiModelKind.text) "kind": model.kind.name,
            },
        ],
      }),
    );
  }
  return list;
}

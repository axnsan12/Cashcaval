import 'dart:convert';

import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiProviders.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/ai/aiTestedModels.dart';
import 'package:budget/struct/databaseGlobal.dart';

// OpenRouter's models that can answer the app's requests. The device keeps the list until the key changes.
// It is stored in SharedPreferences under openRouterModelListPreference, outside the settings, so it stays
// out of backups and sync.

// A model as OpenRouter's list describes it.
class OpenRouterModel {
  const OpenRouterModel({
    required this.id,
    required this.name,
    required this.kind,
    required this.inputPrice,
    required this.outputPrice,
    this.takesTemperature = false,
  });

  final String id;
  final String name;
  final AiModelKind kind;
  // US dollars for a million tokens.
  final double inputPrice;
  final double outputPrice;
  final bool takesTemperature;

  bool get free => inputPrice == 0 && outputPrice == 0;

  Map<String, Object?> toJson() => {
        "id": id,
        "name": name,
        if (kind != AiModelKind.text) "kind": kind.name,
        "in": inputPrice,
        "out": outputPrice,
        if (takesTemperature) "temperature": true,
      };

  factory OpenRouterModel.fromJson(Map<String, dynamic> json) => OpenRouterModel(
        id: json["id"] as String,
        name: json["name"] as String,
        kind: json["kind"] == AiModelKind.decision.name ? AiModelKind.decision : AiModelKind.text,
        inputPrice: (json["in"] as num).toDouble(),
        outputPrice: (json["out"] as num).toDouble(),
        takesTemperature: json["temperature"] == true,
      );
}

class OpenRouterModelList {
  const OpenRouterModelList({required this.models, required this.loadedAt});

  final List<OpenRouterModel> models;
  final DateTime loadedAt;

  List<OpenRouterModel> of(AiModelKind kind) =>
      [for (OpenRouterModel model in models) if (model.kind == kind) model];
}

// What a text model must take: a schema for its answer, and functions.
const Set<String> _textModelParameters = {"structured_outputs", "tools", "tool_choice"};

// Returns the models of one kind in `body`, OpenRouter's own list. A text model must read images, follow
// a JSON schema and call functions. Batch variants are left out, because they answer hours later, and so are the routers that
// pick a model themselves: their price is -1, because it isn't known before.
List<OpenRouterModel> readOpenRouterModels(Object? body, AiModelKind kind) {
  List<Object?> strings(Object? value) => value is List ? value : const [];
  Map<Object?, Object?> map(Object? value) => value is Map ? value : const {};
  double price(Object? value) => (double.tryParse(value?.toString() ?? "") ?? 0) * 1000000;
  return [
    if (body case {"data": List data})
      for (Object? model in data)
        if (model case {"id": String id})
          if (!id.endsWith(":batch") &&
              price(map(model["pricing"])["prompt"]) >= 0 &&
              (kind == AiModelKind.decision ||
                  (strings(map(model["architecture"])["input_modalities"]).contains("image") &&
                      strings(model["supported_parameters"]).toSet().containsAll(_textModelParameters))))
            OpenRouterModel(
              id: id,
              name: _shortName(switch (model["name"]) { String name => name, _ => id }),
              kind: kind,
              inputPrice: price(map(model["pricing"])["prompt"]),
              outputPrice: price(map(model["pricing"])["completion"]),
              takesTemperature: strings(model["supported_parameters"]).contains("temperature"),
            ),
  ];
}

// "Google: Gemini 3.5 Flash Lite" without the company, which the ID already says.
String _shortName(String name) {
  int colon = name.indexOf(": ");
  return colon < 0 ? name : name.substring(colon + 2);
}

// Returns the list this device keeps, or null when none was loaded for the saved key.
OpenRouterModelList? savedOpenRouterModels() {
  String? stored = sharedPreferences.getString(openRouterModelListPreference);
  if (stored == null) return null;
  try {
    Map<String, dynamic> json = jsonDecode(stored);
    return OpenRouterModelList(
      loadedAt: DateTime.parse(json["loadedAt"] as String),
      models: [
        for (Map<String, dynamic> model in (json["models"] as List).cast<Map<String, dynamic>>())
          OpenRouterModel.fromJson(model),
      ],
    );
  } catch (e) {
    return null;
  }
}

// Asks OpenRouter for its models and keeps the list on this device. Throws an AiException when that fails;
// the list kept before then stays.
Future<OpenRouterModelList> loadOpenRouterModels({DateTime? now}) async {
  String? key = await readAiKey(AiProvider.openRouter);
  OpenRouterModelList list = OpenRouterModelList(
    models: await openRouterClient.listModels(),
    loadedAt: now ?? DateTime.now(),
  );
  // The user can replace the key while the list is on its way.
  if (await readAiKey(AiProvider.openRouter) == key) {
    await sharedPreferences.setString(
      openRouterModelListPreference,
      jsonEncode({
        "loadedAt": list.loadedAt.toIso8601String(),
        "models": [for (OpenRouterModel model in list.models) model.toJson()],
      }),
    );
  }
  return list;
}

// Whether OpenRouter's model `id` takes a temperature. A model that is neither tested nor on the kept list
// gets none, because one that doesn't take it refuses the request.
bool openRouterModelTakesTemperature(String id) {
  if (testedAiModel(openRouterModel(id)) != null) return true;
  return savedOpenRouterModels()?.models.any((model) => model.id == id && model.takesTemperature) ?? false;
}

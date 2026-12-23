import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:easy_localization/easy_localization.dart';

// Gemini's alias for its newest Flash-Lite model, so the default keeps working when models are
// retired. The free tier allows Flash-Lite hundreds of requests a day and Flash only a few dozen.
const String defaultGeminiModel = "gemini-flash-lite-latest";

// Models offered in the model sheet before the user loads the list for their key.
const List<String> suggestedGeminiModels = [
  "gemini-flash-lite-latest",
  "gemini-flash-latest",
];

// The decision model that answers yes/no questions, and the others offered before the list is loaded.
const String defaultDecisionModel = "gemini-decision-2";
const List<String> suggestedDecisionModels = [
  "gemini-decision-2",
  "gemini-decision-1",
];

// Settings keys. Consent and the skipped sheets belong to this device: restores and sync keep this
// device's values (settings.dart lists them as device settings). They also keep the models that were
// picked on this device (keepGeminiModel).
const String geminiModelSetting = "geminiModel";
const String geminiDecisionModelSetting = "geminiDecisionModel";
const String geminiConsentSetting = "geminiConsent";
const String geminiSheetSkippedSetting = "geminiSheetSkipped";

// Returns the name of a kind of use, as the sheet and the Gemini settings show it.
String geminiPurposeName(GeminiPurpose purpose) {
  switch (purpose) {
    case GeminiPurpose.receipt:
      return "gemini-purpose-receipt".tr();
    case GeminiPurpose.statementTemplate:
      return "gemini-purpose-statement-template".tr();
    case GeminiPurpose.statementRows:
      return "gemini-purpose-statement-rows".tr();
    case GeminiPurpose.scanTemplate:
      return "gemini-purpose-scan-template".tr();
    case GeminiPurpose.reconcile:
      return "gemini-purpose-reconcile".tr();
  }
}

String _modelSettingOf(GeminiModelKind kind) => switch (kind) {
      GeminiModelKind.text => geminiModelSetting,
      GeminiModelKind.decision => geminiDecisionModelSetting,
    };

String defaultModelOf(GeminiModelKind kind) => switch (kind) {
      GeminiModelKind.text => defaultGeminiModel,
      GeminiModelKind.decision => defaultDecisionModel,
    };

List<String> suggestedModelsOf(GeminiModelKind kind) => switch (kind) {
      GeminiModelKind.text => suggestedGeminiModels,
      GeminiModelKind.decision => suggestedDecisionModels,
    };

// Returns the model of `kind` in the Gemini settings.
String currentModelOf(GeminiModelKind kind, [Map<String, dynamic>? settings]) {
  Object? model = (settings ?? appStateSettings)[_modelSettingOf(kind)];
  return model is String && model.trim().isNotEmpty
      ? model.trim()
      : defaultModelOf(kind);
}

Future<void> setModelOf(GeminiModelKind kind, String model) =>
    updateSettings(_modelSettingOf(kind), model.trim(),
        updateGlobalState: false);

String currentGeminiModel([Map<String, dynamic>? settings]) =>
    currentModelOf(GeminiModelKind.text, settings);

Future<void> setGeminiModel(String model) =>
    setModelOf(GeminiModelKind.text, model);

Future<String?> readGeminiKey() async {
  String? key = await secretStore.read(geminiApiKeySecret);
  return key == null || key.trim().isEmpty ? null : key;
}

// SharedPreferences key of the model list that Gemini gave for the saved key (geminiModels.dart).
const String geminiModelListPreference = "geminiModelList";

// Saves `key` in the secret store, or removes the saved key when it is null or empty. Another key drops
// the model list of the one before.
Future<void> saveGeminiKey(String? key) async {
  String? before = await readGeminiKey();
  await secretStore.write(geminiApiKeySecret, key?.trim());
  if (await readGeminiKey() != before) {
    await sharedPreferences.remove(geminiModelListPreference);
  }
}

// Returns the key with every character hidden except the last four.
String maskGeminiKey(String key) {
  String trimmed = key.trim();
  if (trimmed.length <= 4) return "•" * trimmed.length;
  return "•" * 8 + trimmed.substring(trimmed.length - 4);
}

Map<String, String> _consents([Map<String, dynamic>? settings]) {
  Object? value = (settings ?? appStateSettings)[geminiConsentSetting];
  if (value is! Map) return {};
  return {
    for (MapEntry entry in value.entries)
      if (entry.value is String) entry.key.toString(): entry.value as String,
  };
}

// Returns when the user agreed to send requests of this kind on this device, or null.
DateTime? geminiConsentDate(GeminiPurpose purpose,
    [Map<String, dynamic>? settings]) {
  String? date = _consents(settings)[purpose.name];
  return date == null ? null : DateTime.tryParse(date);
}

bool hasGeminiConsent(GeminiPurpose purpose,
        [Map<String, dynamic>? settings]) =>
    geminiConsentDate(purpose, settings) != null;

// Records consent for `purpose` on this device, or withdraws it.
Future<void> setGeminiConsent(GeminiPurpose purpose, bool given,
    {DateTime? now}) async {
  Map<String, String> consents = _consents();
  if (given) {
    consents[purpose.name] = (now ?? DateTime.now()).toIso8601String();
  } else {
    consents.remove(purpose.name);
  }
  await updateSettings(geminiConsentSetting, consents,
      updateGlobalState: false);
}

List<GeminiPurpose> geminiConsentedPurposes(
        [Map<String, dynamic>? settings]) =>
    [
      for (GeminiPurpose purpose in GeminiPurpose.values)
        if (hasGeminiConsent(purpose, settings)) purpose
    ];

List<String> _skipped([Map<String, dynamic>? settings]) {
  Object? value = (settings ?? appStateSettings)[geminiSheetSkippedSetting];
  return value is List ? value.map((e) => e.toString()).toList() : [];
}

// Whether the user chose "Don't ask again" for this kind, so its requests skip the Ask Gemini sheet.
bool isGeminiSheetSkipped(GeminiPurpose purpose,
        [Map<String, dynamic>? settings]) =>
    _skipped(settings).contains(purpose.name);

Future<void> setGeminiSheetSkipped(GeminiPurpose purpose, bool skipped) async {
  List<String> list = _skipped()..remove(purpose.name);
  if (skipped) list.add(purpose.name);
  await updateSettings(geminiSheetSkippedSetting, list,
      updateGlobalState: false);
}

List<GeminiPurpose> geminiSkippedPurposes([Map<String, dynamic>? settings]) => [
      for (GeminiPurpose purpose in GeminiPurpose.values)
        if (isGeminiSheetSkipped(purpose, settings)) purpose
    ];

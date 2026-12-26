import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/ai/aiRequest.dart';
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
String aiPurposeName(AiPurpose purpose) {
  switch (purpose) {
    case AiPurpose.receipt:
      return "gemini-purpose-receipt".tr();
    case AiPurpose.statementTemplate:
      return "gemini-purpose-statement-template".tr();
    case AiPurpose.statementRows:
      return "gemini-purpose-statement-rows".tr();
    case AiPurpose.scanTemplate:
      return "gemini-purpose-scan-template".tr();
    case AiPurpose.reconcile:
      return "gemini-purpose-reconcile".tr();
  }
}

String _modelSettingOf(AiModelKind kind) => switch (kind) {
      AiModelKind.text => geminiModelSetting,
      AiModelKind.decision => geminiDecisionModelSetting,
    };

String defaultModelOf(AiModelKind kind) => switch (kind) {
      AiModelKind.text => defaultGeminiModel,
      AiModelKind.decision => defaultDecisionModel,
    };

List<String> suggestedModelsOf(AiModelKind kind) => switch (kind) {
      AiModelKind.text => suggestedGeminiModels,
      AiModelKind.decision => suggestedDecisionModels,
    };

// Returns the model of `kind` in the Gemini settings.
String currentModelOf(AiModelKind kind, [Map<String, dynamic>? settings]) {
  Object? model = (settings ?? appStateSettings)[_modelSettingOf(kind)];
  return model is String && model.trim().isNotEmpty
      ? model.trim()
      : defaultModelOf(kind);
}

Future<void> setModelOf(AiModelKind kind, String model) =>
    updateSettings(_modelSettingOf(kind), model.trim(),
        updateGlobalState: false);

String currentGeminiModel([Map<String, dynamic>? settings]) =>
    currentModelOf(AiModelKind.text, settings);

Future<void> setGeminiModel(String model) =>
    setModelOf(AiModelKind.text, model);

Future<String?> readGeminiKey() async {
  String? key = await secretStore.read(geminiApiKeySecret);
  return key == null || key.trim().isEmpty ? null : key;
}

// SharedPreferences key of the model list that Gemini gave for the saved key (aiModels.dart).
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
String maskAiKey(String key) {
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
DateTime? aiConsentDate(AiPurpose purpose,
    [Map<String, dynamic>? settings]) {
  String? date = _consents(settings)[purpose.name];
  return date == null ? null : DateTime.tryParse(date);
}

bool hasAiConsent(AiPurpose purpose,
        [Map<String, dynamic>? settings]) =>
    aiConsentDate(purpose, settings) != null;

// Records consent for `purpose` on this device, or withdraws it.
Future<void> setAiConsent(AiPurpose purpose, bool given,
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

List<AiPurpose> aiConsentedPurposes(
        [Map<String, dynamic>? settings]) =>
    [
      for (AiPurpose purpose in AiPurpose.values)
        if (hasAiConsent(purpose, settings)) purpose
    ];

List<String> _skipped([Map<String, dynamic>? settings]) {
  Object? value = (settings ?? appStateSettings)[geminiSheetSkippedSetting];
  return value is List ? value.map((e) => e.toString()).toList() : [];
}

// Whether the user chose "Don't ask again" for this kind, so its requests skip the Ask Gemini sheet.
bool isAiSheetSkipped(AiPurpose purpose,
        [Map<String, dynamic>? settings]) =>
    _skipped(settings).contains(purpose.name);

Future<void> setAiSheetSkipped(AiPurpose purpose, bool skipped) async {
  List<String> list = _skipped()..remove(purpose.name);
  if (skipped) list.add(purpose.name);
  await updateSettings(geminiSheetSkippedSetting, list,
      updateGlobalState: false);
}

List<AiPurpose> aiSkippedPurposes([Map<String, dynamic>? settings]) => [
      for (AiPurpose purpose in AiPurpose.values)
        if (isAiSheetSkipped(purpose, settings)) purpose
    ];

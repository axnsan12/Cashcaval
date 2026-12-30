import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/addTransactionPrompts.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiTestedModels.dart';
import 'package:budget/struct/ai/categoryRequestLimits.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';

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

// Settings keys. Consent, the skipped sheets and the features belong to this device: restores and sync keep this
// device's values (settings.dart lists them as device settings). They also keep the models that were
// picked on this device (keepGeminiModel).
const String geminiModelSetting = "geminiModel";
const String geminiDecisionModelSetting = "geminiDecisionModel";
const String geminiConsentSetting = "geminiConsent";
const String geminiSheetSkippedSetting = "geminiSheetSkipped";
const String openRouterAllowTrainingSetting = "openRouterAllowTraining";
const String aiFeaturesSetting = "aiFeatures";

// What AI does in Cashcaval (docs/features/ai-providers.md §5.8). The setting holds {name: on} for the switches that the
// user moved, and belongs to this device, as the keys do. A feature that was turned off has no buttons. One that the user
// never decided about is off too, but shows them, and they explain it first. Without a key, every feature is off.
enum AiFeature {
  receiptScan("ai-feature-receipt-scan"),
  statementScan("ai-feature-statement-scan"),
  appScan("ai-feature-app-scan"),
  reconcile("ai-feature-reconcile"),
  // Runs by itself, so it has no buttons, and its switch asks for consent (docs/features/ai-categories.md).
  categorySuggestions("ai-feature-category-suggestions");

  const AiFeature(this.titleKey);
  final String titleKey;
  String get descriptionKey => titleKey + "-description";
}

// Counts the changes of the features, so that the pages with their buttons build again.
final ValueNotifier<int> aiFeaturesChanged = ValueNotifier(0);

// Returns what the user decided about `feature`, or null.
bool? _aiFeature(AiFeature feature) {
  Object? moved = appStateSettings[aiFeaturesSetting];
  Object? on = moved is Map ? moved[feature.name] : null;
  return on is bool ? on : null;
}

// Whether the user turned `feature` on, and a provider has a key, as loadLinkedAiProviders last found it.
bool isAiFeatureOn(AiFeature feature) => linkedAiProviders.isNotEmpty && _aiFeature(feature) == true;

// Whether the buttons of `feature` are there.
bool showsAiFeature(AiFeature feature) => _aiFeature(feature) != false;

Future<void> setAiFeature(AiFeature feature, bool on) async {
  Object? moved = appStateSettings[aiFeaturesSetting];
  await updateSettings(aiFeaturesSetting, {if (moved is Map) ...moved, feature.name: on}, updateGlobalState: false);
  aiFeaturesChanged.value++;
}

// Returns the name of a kind of use, as the sheet and the AI settings show it.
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
    case AiPurpose.reconcileRows:
      return "gemini-purpose-reconcile-rows".tr();
    case AiPurpose.categorySuggestion:
      return "ai-purpose-category-suggestion".tr();
  }
}

String _modelSettingOf(AiModelKind kind) => switch (kind) {
      AiModelKind.text => geminiModelSetting,
      AiModelKind.decision => geminiDecisionModelSetting,
    };

String defaultModelOf(AiModelKind kind, [AiProvider provider = AiProvider.gemini]) =>
    switch (provider) {
      AiProvider.gemini => switch (kind) {
          AiModelKind.text => defaultGeminiModel,
          AiModelKind.decision => defaultDecisionModel,
        },
      AiProvider.openRouter => openRouterModel(testedAiModelsOf(kind).first.id),
    };

List<String> suggestedModelsOf(AiModelKind kind) => switch (kind) {
      AiModelKind.text => suggestedGeminiModels,
      AiModelKind.decision => suggestedDecisionModels,
    };

// The providers that have a key on this device, as loadLinkedAiProviders last found them.
Set<AiProvider> linkedAiProviders = {};

// Reads which providers have a key. The secret store answers only later, while the pages need to know at
// once which model answers.
Future<Set<AiProvider>> loadLinkedAiProviders() async => linkedAiProviders = {
      for (AiProvider provider in AiProvider.values)
        if (await readAiKey(provider) != null) provider,
    };

// Returns the model of `kind` that the user picked, whether its provider is linked or not, or null.
String? pickedModelOf(AiModelKind kind, [Map<String, dynamic>? settings]) {
  Object? model = (settings ?? appStateSettings)[_modelSettingOf(kind)];
  return model is String && model.trim().isNotEmpty ? model.trim() : null;
}

// Returns the model that answers requests of `kind`: the picked one while its provider is linked, and
// otherwise the default of the first linked provider (docs/features/ai-providers.md §5.1).
String currentModelOf(AiModelKind kind, [Map<String, dynamic>? settings]) {
  String? picked = pickedModelOf(kind, settings);
  if (picked != null &&
      (linkedAiProviders.isEmpty || linkedAiProviders.contains(aiProviderOf(picked)))) {
    return picked;
  }
  for (AiProvider provider in AiProvider.values) {
    if (linkedAiProviders.contains(provider)) return defaultModelOf(kind, provider);
  }
  return defaultModelOf(kind);
}

// Returns the decision model that helps the text model `model`: `picked`, or else the one of the AI settings, when it is
// of the same provider, and else the default of that provider. So what one use sends goes to one provider, which the user
// agreed to.
String decisionModelBeside(String model, {String? picked}) {
  AiProvider provider = aiProviderOf(model);
  return [?picked, currentModelOf(AiModelKind.decision)].firstWhere((each) => aiProviderOf(each) == provider,
      orElse: () => defaultModelOf(AiModelKind.decision, provider));
}

// Names a model with its provider, as the settings and the sheet show it.
String aiModelLabel(String model) => aiProviderOf(model).label + " · " + aiModelId(model);

// Returns who answers for `model`, as a sentence about a busy one names it: Gemini, or OpenRouter's model.
String aiAnswererName(String model) => aiProviderOf(model) == AiProvider.gemini
    ? AiProvider.gemini.label
    : testedAiModel(model)?.name ?? aiModelId(model);

// Whether the user lets the companies behind OpenRouter's models train on what is sent. Off by default.
bool openRouterTrainingAllowed([Map<String, dynamic>? settings]) =>
    (settings ?? appStateSettings)[openRouterAllowTrainingSetting] == true;

Future<void> setOpenRouterTrainingAllowed(bool allowed) async {
  await updateSettings(openRouterAllowTrainingSetting, allowed, updateGlobalState: false);
  String model = currentModelOf(AiModelKind.decision);
  if (allowed && categoryRequestLimits.pauseOf(model)?.reason == CategoryPause.training) {
    await categoryRequestLimits.resume(model);
  }
}

// Whether `model` can't answer because its provider may train on what is sent and the user doesn't allow
// that. Only the tested models are known to need it; OpenRouter refuses the others itself.
bool aiModelNeedsTraining(String model) =>
    testedAiModel(model)?.needsTraining == true && !openRouterTrainingAllowed();

Future<void> setModelOf(AiModelKind kind, String model) async {
  String before = currentModelOf(kind);
  await updateSettings(_modelSettingOf(kind), model.trim(), updateGlobalState: false);
  // A pause of the category suggestions was about the decision model before.
  if (kind == AiModelKind.decision && currentModelOf(kind) != before) {
    await categoryRequestLimits.resume(currentModelOf(kind));
  }
}

String currentGeminiModel([Map<String, dynamic>? settings]) =>
    currentModelOf(AiModelKind.text, settings);

Future<void> setGeminiModel(String model) =>
    setModelOf(AiModelKind.text, model);

String _keySecretOf(AiProvider provider) => switch (provider) {
      AiProvider.gemini => geminiApiKeySecret,
      AiProvider.openRouter => openRouterApiKeySecret,
    };

// SharedPreferences keys of the model lists that the providers gave (aiModels.dart, openRouterModels.dart).
const String geminiModelListPreference = "geminiModelList";
const String openRouterModelListPreference = "openRouterModelList";

String _modelListPreferenceOf(AiProvider provider) => switch (provider) {
      AiProvider.gemini => geminiModelListPreference,
      AiProvider.openRouter => openRouterModelListPreference,
    };

Future<String?> readAiKey(AiProvider provider) async {
  String? key = await secretStore.read(_keySecretOf(provider));
  return key == null || key.trim().isEmpty ? null : key;
}

// Saves the key of `provider` in the secret store, or removes the saved one when `key` is null or empty.
// Another key drops the model list of the one before.
Future<void> saveAiKey(AiProvider provider, String? key) async {
  String? before = await readAiKey(provider);
  await secretStore.write(_keySecretOf(provider), key?.trim());
  if (await readAiKey(provider) != before) {
    await sharedPreferences.remove(_modelListPreferenceOf(provider));
    await categoryRequestLimits.forget(provider);
  }
  await loadLinkedAiProviders();
}

Future<String?> readGeminiKey() => readAiKey(AiProvider.gemini);

Future<void> saveGeminiKey(String? key) => saveAiKey(AiProvider.gemini, key);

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

// Names a kind of use and its provider in the consent and the skipped sheets. Gemini's have no prefix, as in
// the settings of earlier versions.
String _useName(AiPurpose purpose, AiProvider provider) => switch (provider) {
      AiProvider.gemini => purpose.name,
      AiProvider.openRouter => "openrouter." + purpose.name,
    };

// A kind of use with the provider that the user agreed to for it.
typedef AiUse = ({AiPurpose purpose, AiProvider provider});

List<AiUse> _usesWhere(bool Function(AiPurpose purpose, AiProvider provider) matches) => [
      for (AiPurpose purpose in AiPurpose.values)
        for (AiProvider provider in AiProvider.values)
          if (matches(purpose, provider)) (purpose: purpose, provider: provider),
    ];

// Returns when the user agreed to send requests of this kind to `provider` on this device, or null.
DateTime? aiConsentDate(AiPurpose purpose,
    {AiProvider provider = AiProvider.gemini, Map<String, dynamic>? settings}) {
  String? date = _consents(settings)[_useName(purpose, provider)];
  return date == null ? null : DateTime.tryParse(date);
}

bool hasAiConsent(AiPurpose purpose,
        {AiProvider provider = AiProvider.gemini, Map<String, dynamic>? settings}) =>
    aiConsentDate(purpose, provider: provider, settings: settings) != null;

// Records consent for `purpose` and `provider` on this device, or withdraws it.
Future<void> setAiConsent(AiPurpose purpose, bool given,
    {AiProvider provider = AiProvider.gemini, DateTime? now}) async {
  Map<String, String> consents = _consents();
  if (given) {
    consents[_useName(purpose, provider)] = (now ?? DateTime.now()).toIso8601String();
  } else {
    consents.remove(_useName(purpose, provider));
  }
  await updateSettings(geminiConsentSetting, consents, updateGlobalState: false);
}

// The provider that the category suggestions go to: the one of the decision model.
AiProvider get categorySuggestionProvider => aiProviderOf(currentModelOf(AiModelKind.decision));

// Whether Cashcaval may ask for a category by itself: the switch is on, and the user agreed to the provider that would
// get the request. Whether that one has a key shows when a request is made.
bool get categorySuggestionsAllowed =>
    _aiFeature(AiFeature.categorySuggestions) == true &&
    hasAiConsent(AiPurpose.categorySuggestion, provider: categorySuggestionProvider);

// SharedPreferences key: whether the switch of the category suggestions put the amount before the category.
const String _stepsMovedPreference = "aiCategoryStepsMoved";

// Whether turning the category suggestions on puts the amount before the category in the steps of the add page. It does
// for a user who has the steps of the app, because the amount helps to suggest a category.
bool get categorySuggestionsMoveSteps =>
    orderInstead(appStateSettings, from: defaultEnabledPrompts, to: amountFirstPrompts) != null;

// Puts the amount before the category, or back after it when the switch had moved it and the user left it there.
Future<void> _moveSteps(bool on) async {
  if (!on && sharedPreferences.getBool(_stepsMovedPreference) != true) return;
  List<String>? order = on
      ? orderInstead(appStateSettings, from: defaultEnabledPrompts, to: amountFirstPrompts)
      : orderInstead(appStateSettings, from: amountFirstPrompts, to: defaultEnabledPrompts);
  // The switch can be turned on once more for another provider, with the steps moved already.
  if (on && order == null) return;
  await sharedPreferences.setBool(_stepsMovedPreference, on);
  if (order != null) await updateSettings("addTransactionOrder", order, updateGlobalState: false);
}

// Turns the category suggestions on for `provider`, with the user's consent, or off for every provider.
Future<void> setCategorySuggestions(bool on, {AiProvider? provider}) async {
  if (on) {
    await setAiConsent(AiPurpose.categorySuggestion, true, provider: provider ?? categorySuggestionProvider);
  } else {
    for (AiProvider provider in AiProvider.values) {
      if (hasAiConsent(AiPurpose.categorySuggestion, provider: provider)) {
        await setAiConsent(AiPurpose.categorySuggestion, false, provider: provider);
      }
    }
  }
  await _moveSteps(on);
  await setAiFeature(AiFeature.categorySuggestions, on);
}

List<AiUse> aiConsentedUses() =>
    _usesWhere((purpose, provider) => hasAiConsent(purpose, provider: provider));

List<String> _skipped([Map<String, dynamic>? settings]) {
  Object? value = (settings ?? appStateSettings)[geminiSheetSkippedSetting];
  return value is List ? value.map((e) => e.toString()).toList() : [];
}

// Whether the user chose "Don't ask again" for this kind and provider, so its requests skip the sheet that
// lists what is sent.
bool isAiSheetSkipped(AiPurpose purpose,
        {AiProvider provider = AiProvider.gemini, Map<String, dynamic>? settings}) =>
    _skipped(settings).contains(_useName(purpose, provider));

Future<void> setAiSheetSkipped(AiPurpose purpose, bool skipped,
    {AiProvider provider = AiProvider.gemini}) async {
  String name = _useName(purpose, provider);
  List<String> list = _skipped()..remove(name);
  if (skipped) list.add(name);
  await updateSettings(geminiSheetSkippedSetting, list, updateGlobalState: false);
}

List<AiUse> aiSkippedUses() =>
    _usesWhere((purpose, provider) => isAiSheetSkipped(purpose, provider: provider));

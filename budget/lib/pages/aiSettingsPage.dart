import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiTestedModels.dart';
import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/ai/aiModels.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/ai/categoryRequestLimits.dart';
import 'package:budget/pages/categoryRequestsPage.dart';
import 'package:budget/widgets/categoryConsentSheet.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/pages/aiPromptsPage.dart';
import 'package:budget/pages/aiProviderPage.dart';
import 'package:budget/pages/openRouterModelsPage.dart';
import 'package:budget/pages/promptPreviewPage.dart';
import 'package:budget/pages/receiptReviewPage.dart'
    show receiptScanAttachPhotoSetting;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/settingHighlight.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

class AiSettingsPage extends StatelessWidget {
  const AiSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return PageFramework(
      title: "gemini".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [AiSettings()],
    );
  }
}

IconData _icon(IconData outlined, IconData rounded) =>
    appStateSettings["outlinedIcons"] == true ? outlined : rounded;

// The providers with their keys, the features to turn on, the model of each kind, the prompts, and the consent given on this device for
// each kind of use and provider (AP-01).
class AiSettings extends StatefulWidget {
  const AiSettings({super.key});

  @override
  State<AiSettings> createState() => _AiSettingsState();
}

class _AiSettingsState extends State<AiSettings> {
  // The saved key of each linked provider, or null until they are read.
  Map<AiProvider, String>? keys;
  // Why the category suggestions pause, as it was when the page opened. Opening it ends a pause that waits for the user.
  CategoryPause? categoryPause;

  @override
  void initState() {
    super.initState();
    reload().then((_) async {
      if (!categorySuggestionsAllowed) return;
      CategoryPause? pause = categoryRequestLimits.pauseOf(currentModelOf(AiModelKind.decision));
      await categoryRequestLimits.tryAgain();
      if (mounted) setState(() => categoryPause = pause);
    });
  }

  // The switch of the category suggestions, which asks for consent (CS-01).
  Widget categorySuggestionsRow() {
    AiFeature feature = AiFeature.categorySuggestions;
    bool agreed = categorySuggestionsAllowed;
    // The switch was on for another provider.
    bool asksAgain = isAiFeatureOn(feature) && !agreed;
    return SettingsContainerSwitch(
      key: ValueKey("ai-feature-" + feature.name),
      title: feature.titleKey.tr(),
      description: asksAgain
          ? "category-suggestions-agree".tr(args: [categorySuggestionProvider.label])
          : !agreed || categoryPause == null
              ? feature.descriptionKey.tr()
              : ("category-suggestions-pause-" + categoryPause!.name).tr(args: [categorySuggestionProvider.label]),
      descriptionColor: asksAgain || agreed && categoryPause != null ? getColor(context, "warningOrange") : null,
      initialValue: isAiFeatureOn(feature) && agreed,
      icon: _icon(Icons.category_outlined, Icons.category_rounded),
      onSwitched: (value) async {
        if (!value) {
          await setCategorySuggestions(false);
        } else if (!await askForCategoryConsent(context)) {
          return false;
        }
        if (mounted) setState(() {});
      },
    );
  }

  Future<void> reload() async {
    await loadLinkedAiProviders();
    Map<AiProvider, String> read = {};
    for (AiProvider provider in linkedAiProviders) {
      if (await readAiKey(provider) case String key) read[provider] = key;
    }
    if (mounted) setState(() => keys = read);
  }

  Future<void> chooseModel(AiModelKind kind) async {
    dynamic picked = await openBottomSheet(
      context,
      fullSnap: true,
      AiModelSheet(
        hasKey: linkedAiProviders.contains(AiProvider.gemini),
        hasOpenRouterKey: linkedAiProviders.contains(AiProvider.openRouter),
        current: currentModelOf(kind),
        kind: kind,
      ),
    );
    if (picked is! String) return;
    await setModelOf(kind, picked);
    if (mounted) setState(() {});
  }

  Widget modelRow(AiModelKind kind) {
    String model = currentModelOf(kind);
    bool text = kind == AiModelKind.text;
    return SettingsContainer(
      key: ValueKey(text ? "gemini-model-row" : "gemini-decision-model-row"),
      title: (text ? "ai-text-model" : "gemini-decision-model").tr(),
      description: aiModelLabel(model) +
          (aiModelNeedsTraining(model) ? "\n" + "ai-off-until-training".tr() : ""),
      icon: text
          ? _icon(Icons.auto_awesome_outlined, Icons.auto_awesome_rounded)
          : _icon(Icons.rule_outlined, Icons.rule_rounded),
      onTap: () => chooseModel(kind),
    );
  }

  @override
  Widget build(BuildContext context) {
    List<AiUse> consented = aiConsentedUses();
    List<AiUse> skipped = aiSkippedUses();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          child: TextFont(
            text: "ai-settings-intro".tr(),
            fontSize: 14,
            maxLines: 10,
            textColor: aiSecondaryText(context),
          ),
        ),
        SettingsHeader(title: "ai-providers".tr()),
        for (AiProvider provider in AiProvider.values)
          SettingsContainerOpenPage(
            key: ValueKey("ai-provider-" + provider.name),
            openPage: AiProviderPage(provider: provider),
            onClosed: reload,
            title: provider.label,
            description: keys == null
                ? ""
                : keys![provider] == null
                    ? "gemini-key-not-set".tr()
                    : maskAiKey(keys![provider]!),
            icon: _icon(Icons.key_outlined, Icons.key_rounded),
          ),
        SettingsHeader(title: "ai-features".tr()),
        if (keys?.isEmpty ?? false)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
            child: TextFont(
              key: const ValueKey("ai-features-need-key"),
              text: "ai-features-need-key".tr(),
              fontSize: 14,
              maxLines: 5,
              textColor: aiSecondaryText(context),
            ),
          ),
        for (AiFeature feature in AiFeature.values)
          // Without a key, a feature is off and can't be turned on.
          IgnorePointer(
            ignoring: linkedAiProviders.isEmpty,
            child: Opacity(
              opacity: linkedAiProviders.isEmpty ? 0.5 : 1,
              child: feature == AiFeature.categorySuggestions ? categorySuggestionsRow() : SettingsContainerSwitch(
                key: ValueKey("ai-feature-" + feature.name),
                title: feature.titleKey.tr(),
                description: feature.descriptionKey.tr(),
                initialValue: isAiFeatureOn(feature),
                icon: switch (feature) {
                  AiFeature.receiptScan =>
                    _icon(Icons.document_scanner_outlined, Icons.document_scanner_rounded),
                  AiFeature.statementScan => _icon(Icons.description_outlined, Icons.description_rounded),
                  AiFeature.appScan => _icon(Icons.phone_android_outlined, Icons.phone_android_rounded),
                  AiFeature.reconcile => _icon(Icons.balance_outlined, Icons.balance_rounded),
                  AiFeature.categorySuggestions => _icon(Icons.category_outlined, Icons.category_rounded),
                },
                onSwitched: (value) => setAiFeature(feature, value),
              ),
            ),
          ),
        SettingsContainerOpenPage(
          key: const ValueKey("category-requests-row"),
          openPage: const CategoryRequestsPage(),
          title: "category-requests".tr(),
          description: "category-requests-description".tr(),
          icon: _icon(Icons.history_outlined, Icons.history_rounded),
        ),
        SettingsHeader(title: "ai-models".tr()),
        if (keys != null && aiModelNeedsTraining(currentModelOf(AiModelKind.text)))
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
            child: AiNeedsTrainingCard(
              title: "ai-text-requests-off".tr(),
              message: "ai-text-requests-off-description".tr(args: [
                testedAiModel(currentModelOf(AiModelKind.text))!.name,
              ]),
              onAllowed: () => setState(() {}),
              onPickModel: () => chooseModel(AiModelKind.text),
            ),
          ),
        modelRow(AiModelKind.text),
        modelRow(AiModelKind.decision),
        SettingsContainerOpenPage(
          key: ValueKey("gemini-prompts-row"),
          openPage: AiPromptsPage(),
          onClosed: () {
            if (mounted) setState(() {});
          },
          title: "gemini-prompts".tr(),
          description: aiPromptsSummary(),
          icon: _icon(Icons.edit_note_outlined, Icons.edit_note_rounded),
        ),
        SettingsHeader(title: "gemini-receipt-scan".tr()),
        SettingsContainerSwitch(
          key: ValueKey("gemini-attach-receipt-photos"),
          title: "attach-receipt-photos".tr(),
          descriptionWithValue: (value) => (value
                  ? "attach-receipt-photos-on"
                  : "attach-receipt-photos-off")
              .tr(),
          initialValue: appStateSettings[receiptScanAttachPhotoSetting] != false,
          icon: _icon(Icons.attachment_outlined, Icons.attachment_rounded),
          onSwitched: (value) => updateSettings(
              receiptScanAttachPhotoSetting, value,
              updateGlobalState: false),
        ),
        SettingHighlightTarget(
          title: "gemini-consent".tr(),
          child: SettingsHeader(title: "gemini-consent".tr()),
        ),
        if (consented.isEmpty)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 18, vertical: 6),
            child: TextFont(
              text: "gemini-consent-none".tr(),
              fontSize: 14,
              maxLines: 5,
              textColor: aiSecondaryText(context),
            ),
          ),
        for (var (:purpose, :provider) in consented)
          SettingsContainer(
            key: ValueKey("ai-consent-${provider.name}-${purpose.name}"),
            title: aiPurposeName(purpose).capitalizeFirst + " · " + provider.label,
            description: "gemini-agreed-on".tr(args: [
              getWordedDateShort(aiConsentDate(purpose, provider: provider)!,
                  includeYear: true, showTodayTomorrow: false),
            ]),
            icon: _icon(Icons.verified_user_outlined,
                Icons.verified_user_rounded),
            afterWidget: Button(
              label: "gemini-withdraw".tr(),
              padding: const EdgeInsetsDirectional.symmetric(
                  horizontal: 14, vertical: 10),
              onTap: () async {
                if (purpose == AiPurpose.categorySuggestion) {
                  await setCategorySuggestions(false);
                } else {
                  await setAiConsent(purpose, false, provider: provider);
                }
                await setAiSheetSkipped(purpose, false, provider: provider);
                if (mounted) setState(() {});
              },
            ),
          ),
        for (var (:purpose, :provider) in skipped)
          SettingsContainerSwitch(
            title: "gemini-show-sheet-for"
                .tr(args: [aiPurposeName(purpose) + " · " + provider.label]),
            description: "gemini-sheet-skipped-description".tr(),
            initialValue: false,
            icon: _icon(Icons.fact_check_outlined, Icons.fact_check_rounded),
            onSwitched: (value) async {
              if (value) await setAiSheetSkipped(purpose, false, provider: provider);
              if (mounted) setState(() {});
            },
          ),
        SizedBox(height: 20),
      ],
    );
  }
}

// Says that a free model is off until the user allows training on what is sent, with the ways out (AP-10,
// AP-11).
class AiNeedsTrainingCard extends StatelessWidget {
  const AiNeedsTrainingCard({
    required this.title,
    required this.message,
    required this.onAllowed,
    this.onPickModel,
    super.key,
  });

  final String title;
  final String message;
  final VoidCallback onAllowed;
  // Without it, the user picks another model on the row below.
  final VoidCallback? onPickModel;

  @override
  Widget build(BuildContext context) {
    Color color = getColor(context, "warningOrange");
    // Large text makes a label wider than the card, so each button then has a line of its own to wrap in.
    bool large = MediaQuery.textScalerOf(context).scale(14) / 14 > 1.35;
    Widget button(String label, VoidCallback onTap) => Button(
          label: label,
          fontSize: 14,
          expandedLayout: large,
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 14, vertical: 10),
          onTap: onTap,
        );
    return Container(
      key: const ValueKey("ai-needs-training"),
      padding: const EdgeInsetsDirectional.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 28,
            child: Icon(_icon(Icons.error_outline, Icons.error_rounded), size: 21, color: color),
          ),
          SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFont(text: title, fontSize: 15, fontWeight: FontWeight.bold, maxLines: 3),
                SizedBox(height: 2),
                TextFont(text: message, fontSize: 14, maxLines: 10),
                SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    button("ai-allow-training-button".tr(), () async {
                      if (await askToAllowTraining(context)) onAllowed();
                    }),
                    if (onPickModel != null) button("gemini-pick-model".tr(), onPickModel!),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// Asks for the key and saves it in the secret store. Pops true after a save.
class AiKeySheet extends StatefulWidget {
  const AiKeySheet({required this.provider, this.replacing = false, super.key});

  final AiProvider provider;
  final bool replacing;

  @override
  State<AiKeySheet> createState() => _AiKeySheetState();
}

class _AiKeySheetState extends State<AiKeySheet> {
  final TextEditingController controller = TextEditingController();

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  Future<void> save() async {
    String key = controller.text.trim();
    if (key.isEmpty) return;
    await saveAiKey(widget.provider, key);
    if (mounted) popRoute(context, true);
  }

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: widget.replacing
          ? "gemini-replace-key".tr()
          : "gemini-add-key".tr(),
      subtitle: switch (widget.provider) {
        AiProvider.gemini => "gemini-key-sheet-subtitle".tr(),
        AiProvider.openRouter => "openrouter-key-sheet-subtitle".tr(),
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextInput(
            key: ValueKey("gemini-key-input"),
            labelText: "gemini-paste-key".tr(),
            controller: controller,
            obscureText: true,
            autoFocus: true,
            autocorrect: false,
            padding: EdgeInsetsDirectional.zero,
            onSubmitted: (_) => save(),
            onChanged: (_) => setState(() {}),
          ),
          if (widget.provider == AiProvider.openRouter) ...[
            SizedBox(height: 8),
            TextFont(
              text: "openrouter-key-limit-hint".tr(),
              fontSize: 13,
              maxLines: 4,
              textColor: aiSecondaryText(context),
            ),
          ],
          SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Button(
                  label: "gemini-paste".tr(),
                  expandedLayout: true,
                  color: Theme.of(context).colorScheme.tertiaryContainer,
                  textColor: Theme.of(context).colorScheme.onTertiaryContainer,
                  onTap: () async {
                    String? text = await readClipboard(showSnackbar: false);
                    if (text == null) return;
                    controller.text = text.trim();
                    setState(() {});
                  },
                ),
              ),
              SizedBox(width: 10),
              Expanded(
                child: Button(
                  label: "save".tr(),
                  expandedLayout: true,
                  disabled: controller.text.trim().isEmpty,
                  onTap: save,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// Lets the user pick a model: the suggested ones, the models of the saved key once loaded, or any model
// ID. Pops the ID.
class AiModelSheet extends StatefulWidget {
  const AiModelSheet({
    required this.hasKey,
    this.hasOpenRouterKey = false,
    required this.current,
    this.kind = AiModelKind.text,
    this.subtitle,
    super.key,
  });

  // Whether a Gemini key is saved. Gemini's models are offered with it, or while no provider is linked.
  final bool hasKey;
  final bool hasOpenRouterKey;
  // The kind of the models to pick from.
  final AiModelKind kind;
  // The model that is ticked.
  final String current;
  final String? subtitle;

  @override
  State<AiModelSheet> createState() => _AiModelSheetState();
}

class _AiModelSheetState extends State<AiModelSheet> {
  final TextEditingController controller = TextEditingController();
  late AiModelList? list = widget.hasKey ? savedGeminiModels() : null;
  bool loading = false;
  String? loadError;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  Future<void> loadModels() async {
    if (loading) return;
    setState(() {
      loading = true;
      loadError = null;
    });
    try {
      AiModelList loaded = await loadGeminiModels();
      if (!mounted) return;
      setState(() => list = loaded);
    } on AiException catch (e) {
      if (!mounted) return;
      setState(() => loadError = e.message());
    }
    setState(() => loading = false);
    updateBottomSheet(context);
  }

  void pick(String model) {
    if (model.trim().isEmpty) return;
    popRoute(context, GeminiClient.modelId(model));
  }

  Future<void> openAllModels() async {
    dynamic picked =
        await pushRoute(context, OpenRouterModelsPage(kind: widget.kind, current: widget.current));
    if (picked is String && mounted) popRoute(context, picked);
  }

  // Whether Gemini's models are listed.
  bool get showsGemini => widget.hasKey || !widget.hasOpenRouterKey;

  @override
  Widget build(BuildContext context) {
    bool decision = widget.kind == AiModelKind.decision;
    // A list that an earlier version of the app kept has no decision models.
    List<AiModelInfo> offered = list?.of(widget.kind) ?? const [];
    List<AiModelInfo> models = sortGeminiModels(
      offered.isNotEmpty
          ? offered
          : [for (String id in suggestedModelsOf(widget.kind)) AiModelInfo(id: id)],
      kind: widget.kind,
    );
    if (aiProviderOf(widget.current) == AiProvider.gemini &&
        !models.any((model) => model.id == widget.current)) {
      models = [AiModelInfo(id: widget.current), ...models];
    }
    return PopupFramework(
      title: decision ? "gemini-decision-model".tr() : "ai-text-model".tr(),
      subtitle: widget.subtitle ??
          (decision
              ? "gemini-decision-model-subtitle".tr()
              : "gemini-model-sheet-subtitle".tr()),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showsGemini) ...[
            if (widget.hasOpenRouterKey) _GroupTitle(AiProvider.gemini.label),
            if (list != null)
              Padding(
                padding: const EdgeInsetsDirectional.only(bottom: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: TextFont(
                        text: loading
                            ? "gemini-loading-models".tr()
                            : "gemini-models-loaded-on".tr(args: [
                                getWordedDateShort(list!.loadedAt,
                                    includeYear: true, showTodayTomorrow: false)
                              ]),
                        fontSize: 13,
                        maxLines: 3,
                        textColor: aiSecondaryText(context),
                      ),
                    ),
                    SizedBox(width: 10),
                    Button(
                      key: ValueKey("gemini-refresh-models"),
                      label: "gemini-refresh-models".tr(),
                      fontSize: 13,
                      padding: const EdgeInsetsDirectional.symmetric(
                          horizontal: 14, vertical: 8),
                      disabled: loading,
                      onTap: loadModels,
                    ),
                  ],
                ),
              ),
            if (loadError != null)
              Padding(
                padding: const EdgeInsetsDirectional.only(bottom: 10),
                child: TextFont(
                  key: ValueKey("gemini-models-error"),
                  text: loadError!,
                  fontSize: 14,
                  maxLines: 5,
                  textColor: getColor(context, "warningOrange"),
                ),
              ),
            for (AiModelInfo model in models)
              Padding(
                padding: const EdgeInsetsDirectional.only(bottom: 6),
                child: Tappable(
                  key: ValueKey("gemini-model-" + model.id),
                  onTap: () => pick(model.id),
                  borderRadius: 12,
                  color: model.id == widget.current
                      ? Theme.of(context).colorScheme.secondaryContainer
                      : getColor(context, "lightDarkAccentHeavyLight"),
                  child: Padding(
                    padding: const EdgeInsetsDirectional.symmetric(
                        horizontal: 14, vertical: 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              TextFont(text: model.id, fontSize: 15, maxLines: 2),
                              if (model.displayName != null)
                                TextFont(
                                  text: model.displayName!,
                                  fontSize: 13,
                                  maxLines: 2,
                                  textColor: aiSecondaryText(context),
                                ),
                            ],
                          ),
                        ),
                        if (model.id == widget.current)
                          Icon(Icons.check_rounded,
                              color: Theme.of(context).colorScheme.primary),
                      ],
                    ),
                  ),
                ),
              ),
            if (widget.hasKey && list == null) ...[
              SizedBox(height: 4),
              Button(
                label: loading
                    ? "gemini-loading-models".tr()
                    : "gemini-load-models".tr(),
                expandedLayout: true,
                disabled: loading,
                onTap: loadModels,
              ),
            ],
            SizedBox(height: 14),
            TextInput(
              key: ValueKey("gemini-model-input"),
              labelText: "gemini-other-model".tr(),
              controller: controller,
              autocorrect: false,
              padding: EdgeInsetsDirectional.zero,
              onSubmitted: pick,
              onChanged: (_) => setState(() {}),
            ),
            SizedBox(height: 10),
            Button(
              label: "gemini-use-model".tr(),
              disabled: controller.text.trim().isEmpty,
              onTap: () => pick(controller.text),
            ),
          ],
          if (widget.hasOpenRouterKey) ...[
            if (showsGemini) SizedBox(height: 18),
            _GroupTitle("ai-tested-models".tr(args: [AiProvider.openRouter.label])),
            for (TestedAiModel model in testedAiModelsOf(widget.kind))
              OpenRouterModelRow(
                id: model.id,
                name: model.name,
                inputPrice: model.inputPrice,
                outputPrice: model.outputPrice,
                note: [
                  if (model.needsTraining) "ai-may-train".tr(),
                  if (model.oftenBusy) "ai-often-busy".tr(),
                ].join(" · "),
                selected: openRouterModel(model.id) == widget.current,
                onTap: () => popRoute(context, openRouterModel(model.id)),
              ),
            if (aiProviderOf(widget.current) == AiProvider.openRouter &&
                testedAiModel(widget.current) == null)
              OpenRouterModelRow(
                id: aiModelId(widget.current),
                selected: true,
                onTap: () => popRoute(context, widget.current),
              ),
            TextFont(
              text: "ai-prices-note".tr(),
              fontSize: 12,
              maxLines: 2,
              textColor: aiSecondaryText(context),
            ),
            SizedBox(height: 10),
            Button(
              key: const ValueKey("openrouter-all-models"),
              label: "openrouter-all-models".tr(),
              expandedLayout: true,
              onTap: openAllModels,
            ),
          ],
        ],
      ),
    );
  }
}

class _GroupTitle extends StatelessWidget {
  const _GroupTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 8),
      child: TextFont(
        text: text,
        fontSize: 14,
        fontWeight: FontWeight.bold,
        maxLines: 2,
        textColor: Theme.of(context).colorScheme.primary,
      ),
    );
  }
}

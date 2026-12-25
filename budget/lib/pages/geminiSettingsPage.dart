import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/gemini/geminiModels.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/gemini/geminiSettings.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/pages/geminiPromptsPage.dart';
import 'package:budget/pages/promptPreviewPage.dart';
import 'package:budget/pages/receiptReviewPage.dart'
    show receiptScanAttachPhotoSetting;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/settingHighlight.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

const String geminiKeyPageUrl = "https://aistudio.google.com/apikey";

class GeminiSettingsPage extends StatelessWidget {
  const GeminiSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return PageFramework(
      title: "gemini".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [GeminiSettings()],
    );
  }
}

const EdgeInsetsDirectional _keyButtonPadding =
    EdgeInsetsDirectional.symmetric(horizontal: 8, vertical: 13);

IconData _icon(IconData outlined, IconData rounded) =>
    appStateSettings["outlinedIcons"] == true ? outlined : rounded;

// The result of the last Test Key on the page.
class _KeyCheck {
  const _KeyCheck({required this.ok, required this.message});
  final bool ok;
  final String message;
}

// The user's own Gemini key (masked, with Replace, Test Key and Clear), the model, the prompts, and the
// consent given on this device for each kind of use.
class GeminiSettings extends StatefulWidget {
  const GeminiSettings({super.key});

  @override
  State<GeminiSettings> createState() => _GeminiSettingsState();
}

class _GeminiSettingsState extends State<GeminiSettings> {
  String? savedKey;
  bool loaded = false;
  bool testing = false;
  _KeyCheck? lastCheck;
  late final TapGestureRecognizer keyLinkRecognizer = TapGestureRecognizer()
    ..onTap = () => openUrl(geminiKeyPageUrl);

  @override
  void initState() {
    super.initState();
    reloadKey();
  }

  @override
  void dispose() {
    keyLinkRecognizer.dispose();
    super.dispose();
  }

  Future<void> reloadKey() async {
    String? key = await readGeminiKey();
    if (!mounted) return;
    setState(() {
      savedKey = key;
      loaded = true;
    });
  }

  Future<void> enterKey() async {
    dynamic saved = await openBottomSheet(
      context,
      popupWithKeyboard: true,
      GeminiKeySheet(replacing: savedKey != null),
    );
    if (saved == true) {
      lastCheck = null;
      await reloadKey();
    }
  }

  Future<void> clearKey() async {
    dynamic result = await openPopup(
      context,
      title: "gemini-clear-key-title".tr(),
      description: "gemini-clear-key-description".tr(),
      icon: _icon(Icons.key_off_outlined, Icons.key_off_rounded),
      onCancel: () => popRoute(context, false),
      onCancelLabel: "cancel".tr(),
      onSubmit: () => popRoute(context, true),
      onSubmitLabel: "gemini-clear-key".tr(),
    );
    if (result != true) return;
    await saveGeminiKey(null);
    lastCheck = null;
    await reloadKey();
  }

  Future<void> testKey() async {
    String model = currentGeminiModel();
    setState(() {
      testing = true;
      lastCheck = null;
    });
    _KeyCheck check;
    try {
      await geminiClient.checkKey(model: model);
      check = _KeyCheck(
          ok: true, message: "gemini-key-works".tr(args: [model]));
    } on GeminiException catch (e) {
      check = _KeyCheck(ok: false, message: e.message(model: model));
    }
    if (!mounted) return;
    setState(() {
      testing = false;
      lastCheck = check;
    });
  }

  Future<void> chooseModel(GeminiModelKind kind) async {
    dynamic picked = await openBottomSheet(
      context,
      fullSnap: true,
      GeminiModelSheet(
          hasKey: savedKey != null, current: currentModelOf(kind), kind: kind),
    );
    if (picked is! String) return;
    await setModelOf(kind, picked);
    if (mounted) setState(() => lastCheck = null);
  }

  @override
  Widget build(BuildContext context) {
    List<GeminiPurpose> consented = geminiConsentedPurposes();
    List<GeminiPurpose> skipped = geminiSkippedPurposes();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          child: TextFont(
            text: "",
            fontSize: 14,
            maxLines: 10,
            richTextSpan: [
              TextSpan(
                text: "gemini-settings-intro".tr() + " ",
                style: TextStyle(
                  color: geminiSecondaryText(context),
                  fontFamily: textFontFamily(),
                  fontFamilyFallback: ['Inter'],
                ),
              ),
              TextSpan(
                text: "gemini-get-key-link".tr(),
                style: TextStyle(
                  color: Theme.of(context).colorScheme.primary,
                  fontWeight: FontWeight.bold,
                  fontFamily: textFontFamily(),
                  fontFamilyFallback: ['Inter'],
                ),
                recognizer: keyLinkRecognizer,
              ),
            ],
          ),
        ),
        SizedBox(height: 6),
        SettingsContainer(
          key: ValueKey("gemini-key-row"),
          title: "gemini-api-key".tr(),
          description: !loaded
              ? ""
              : savedKey == null
                  ? "gemini-key-not-set".tr()
                  : maskGeminiKey(savedKey!),
          icon: _icon(Icons.key_outlined, Icons.key_rounded),
          onTap: enterKey,
        ),
        if (loaded)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 18, vertical: 4),
            child: savedKey == null
                ? Button(label: "gemini-add-key".tr(), onTap: enterKey)
                : _KeyActions(
                    children: [
                      Button(
                        label: "gemini-replace-key".tr(),
                        expandedLayout: true,
                        padding: _keyButtonPadding,
                        onTap: enterKey,
                      ),
                      Button(
                        label: "gemini-test-key".tr(),
                        expandedLayout: true,
                        padding: _keyButtonPadding,
                        disabled: testing,
                        onTap: testKey,
                      ),
                      Button(
                        label: "gemini-clear-key".tr(),
                        expandedLayout: true,
                        padding: _keyButtonPadding,
                        textColor: Theme.of(context).colorScheme.error,
                        onTap: clearKey,
                      ),
                    ],
                  ),
          ),
        if (testing || lastCheck != null)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 18, vertical: 6),
            child: TextFont(
              key: ValueKey("gemini-key-check"),
              text: testing ? "gemini-testing-key".tr() : lastCheck!.message,
              fontSize: 14,
              maxLines: 5,
              textColor: testing
                  ? geminiSecondaryText(context)
                  : lastCheck!.ok
                      ? getColor(context, "incomeAmount")
                      : getColor(context, "warningOrange"),
            ),
          ),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 18, vertical: 6),
          child: TextFont(
            text: "gemini-key-stays-here".tr(),
            fontSize: 13,
            maxLines: 5,
            textColor: geminiSecondaryText(context),
          ),
        ),
        SizedBox(height: 4),
        SettingsContainer(
          key: ValueKey("gemini-model-row"),
          title: "gemini-model".tr(),
          description: currentGeminiModel(),
          icon: _icon(Icons.auto_awesome_outlined, Icons.auto_awesome_rounded),
          onTap: () => chooseModel(GeminiModelKind.text),
        ),
        SettingsContainer(
          key: ValueKey("gemini-decision-model-row"),
          title: "gemini-decision-model".tr(),
          description: currentModelOf(GeminiModelKind.decision),
          icon: _icon(Icons.rule_outlined, Icons.rule_rounded),
          onTap: () => chooseModel(GeminiModelKind.decision),
        ),
        SettingsContainerOpenPage(
          key: ValueKey("gemini-prompts-row"),
          openPage: GeminiPromptsPage(),
          onClosed: () {
            if (mounted) setState(() {});
          },
          title: "gemini-prompts".tr(),
          description: geminiPromptsSummary(),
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
              textColor: geminiSecondaryText(context),
            ),
          ),
        for (GeminiPurpose purpose in consented)
          SettingsContainer(
            title: geminiPurposeName(purpose).capitalizeFirst,
            description: "gemini-agreed-on".tr(args: [
              getWordedDateShort(geminiConsentDate(purpose)!,
                  includeYear: true, showTodayTomorrow: false),
            ]),
            icon: _icon(Icons.verified_user_outlined,
                Icons.verified_user_rounded),
            afterWidget: Button(
              label: "gemini-withdraw".tr(),
              padding: const EdgeInsetsDirectional.symmetric(
                  horizontal: 14, vertical: 10),
              onTap: () async {
                await setGeminiConsent(purpose, false);
                await setGeminiSheetSkipped(purpose, false);
                if (mounted) setState(() {});
              },
            ),
          ),
        for (GeminiPurpose purpose in skipped)
          SettingsContainerSwitch(
            title: "gemini-show-sheet-for"
                .tr(args: [geminiPurposeName(purpose)]),
            description: "gemini-sheet-skipped-description".tr(),
            initialValue: false,
            icon: _icon(Icons.fact_check_outlined, Icons.fact_check_rounded),
            onSwitched: (value) async {
              if (value) await setGeminiSheetSkipped(purpose, false);
              if (mounted) setState(() {});
            },
          ),
        SizedBox(height: 20),
      ],
    );
  }
}

// The key's buttons: one row of equal height, or a column once large text would squeeze three
// labels into one row.
class _KeyActions extends StatelessWidget {
  const _KeyActions({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.textScalerOf(context).scale(14) / 14 > 1.35) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (int i = 0; i < children.length; i++) ...[
            if (i > 0) SizedBox(height: 8),
            children[i],
          ],
        ],
      );
    }
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (int i = 0; i < children.length; i++) ...[
            if (i > 0) SizedBox(width: 8),
            Expanded(child: children[i]),
          ],
        ],
      ),
    );
  }
}

// Asks for the key and saves it in the secret store. Pops true after a save.
class GeminiKeySheet extends StatefulWidget {
  const GeminiKeySheet({this.replacing = false, super.key});

  final bool replacing;

  @override
  State<GeminiKeySheet> createState() => _GeminiKeySheetState();
}

class _GeminiKeySheetState extends State<GeminiKeySheet> {
  final TextEditingController controller = TextEditingController();

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  Future<void> save() async {
    String key = controller.text.trim();
    if (key.isEmpty) return;
    await saveGeminiKey(key);
    if (mounted) popRoute(context, true);
  }

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: widget.replacing
          ? "gemini-replace-key".tr()
          : "gemini-add-key".tr(),
      subtitle: "gemini-key-sheet-subtitle".tr(),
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
class GeminiModelSheet extends StatefulWidget {
  const GeminiModelSheet({
    required this.hasKey,
    required this.current,
    this.kind = GeminiModelKind.text,
    this.subtitle,
    super.key,
  });

  final bool hasKey;
  // The kind of the models to pick from.
  final GeminiModelKind kind;
  // The model that is ticked.
  final String current;
  final String? subtitle;

  @override
  State<GeminiModelSheet> createState() => _GeminiModelSheetState();
}

class _GeminiModelSheetState extends State<GeminiModelSheet> {
  final TextEditingController controller = TextEditingController();
  late GeminiModelList? list = widget.hasKey ? savedGeminiModels() : null;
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
      GeminiModelList loaded = await loadGeminiModels();
      if (!mounted) return;
      setState(() => list = loaded);
    } on GeminiException catch (e) {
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

  @override
  Widget build(BuildContext context) {
    bool decision = widget.kind == GeminiModelKind.decision;
    // A list that an earlier version of the app kept has no decision models.
    List<GeminiModelInfo> offered = list?.of(widget.kind) ?? const [];
    List<GeminiModelInfo> models = sortGeminiModels(
      offered.isNotEmpty
          ? offered
          : [for (String id in suggestedModelsOf(widget.kind)) GeminiModelInfo(id: id)],
      kind: widget.kind,
    );
    if (!models.any((model) => model.id == widget.current)) {
      models = [GeminiModelInfo(id: widget.current), ...models];
    }
    return PopupFramework(
      title: decision ? "gemini-decision-model".tr() : "gemini-model".tr(),
      subtitle: widget.subtitle ??
          (decision
              ? "gemini-decision-model-subtitle".tr()
              : "gemini-model-sheet-subtitle".tr()),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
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
                      textColor: geminiSecondaryText(context),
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
          for (GeminiModelInfo model in models)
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
                                textColor: geminiSecondaryText(context),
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
      ),
    );
  }
}

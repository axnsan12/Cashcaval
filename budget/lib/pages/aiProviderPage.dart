import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/aiSettingsPage.dart' show AiKeySheet;
import 'package:budget/pages/promptPreviewPage.dart' show aiSecondaryText;
import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiProviders.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/ai/openRouterClient.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

// The page of one provider (AP-02): its key, what the provider says about it, and for OpenRouter whether
// companies may train on what is sent.
class AiProviderPage extends StatelessWidget {
  const AiProviderPage({required this.provider, super.key});

  final AiProvider provider;

  @override
  Widget build(BuildContext context) {
    return PageFramework(
      title: provider.label,
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [AiProviderSettings(provider: provider)],
    );
  }
}

// Where a key of the provider is made.
String aiKeyPageUrl(AiProvider provider) => switch (provider) {
      AiProvider.gemini => "https://aistudio.google.com/apikey",
      AiProvider.openRouter => "https://openrouter.ai/settings/keys",
    };

// Asks whether companies may train on what is sent to OpenRouter (AP-12), and turns that on when the user
// agrees. Returns whether they did.
Future<bool> askToAllowTraining(BuildContext context) async {
  dynamic result = await openPopup(
    context,
    title: "ai-allow-training-title".tr(),
    description: "ai-allow-training-question".tr(),
    icon: _icon(Icons.model_training_outlined, Icons.model_training_rounded),
    onCancel: () => popRoute(context, false),
    onCancelLabel: "cancel".tr(),
    onSubmit: () => popRoute(context, true),
    onSubmitLabel: "ai-allow".tr(),
  );
  if (result != true) return false;
  await setOpenRouterTrainingAllowed(true);
  return true;
}

const EdgeInsetsDirectional _keyButtonPadding =
    EdgeInsetsDirectional.symmetric(horizontal: 8, vertical: 13);

IconData _icon(IconData outlined, IconData rounded) =>
    appStateSettings["outlinedIcons"] == true ? outlined : rounded;

// The result of the last Test Key on the page.
class _KeyCheck {
  const _KeyCheck({required this.ok, required this.message, this.info});
  final bool ok;
  final String message;
  final OpenRouterKeyInfo? info;
}

class AiProviderSettings extends StatefulWidget {
  const AiProviderSettings({required this.provider, super.key});

  final AiProvider provider;

  @override
  State<AiProviderSettings> createState() => _AiProviderSettingsState();
}

class _AiProviderSettingsState extends State<AiProviderSettings> {
  String? savedKey;
  bool loaded = false;
  bool testing = false;
  _KeyCheck? lastCheck;
  late final TapGestureRecognizer keyLinkRecognizer = TapGestureRecognizer()
    ..onTap = () => openUrl(aiKeyPageUrl(widget.provider));

  AiProvider get provider => widget.provider;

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
    String? key = await readAiKey(provider);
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
      AiKeySheet(provider: provider, replacing: savedKey != null),
    );
    if (saved == true) {
      lastCheck = null;
      await reloadKey();
    }
  }

  Future<void> clearKey() async {
    dynamic result = await openPopup(
      context,
      title: "ai-clear-key-title".tr(args: [provider.label]),
      description: "ai-clear-key-description".tr(args: [provider.label]),
      icon: _icon(Icons.key_off_outlined, Icons.key_off_rounded),
      onCancel: () => popRoute(context, false),
      onCancelLabel: "cancel".tr(),
      onSubmit: () => popRoute(context, true),
      onSubmitLabel: "gemini-clear-key".tr(),
    );
    if (result != true) return;
    await saveAiKey(provider, null);
    lastCheck = null;
    await reloadKey();
  }

  Future<void> testKey() async {
    setState(() {
      testing = true;
      lastCheck = null;
    });
    _KeyCheck check;
    // Gemini has no way to check a key alone, so it is checked against the model that requests use.
    String picked = pickedModelOf(AiModelKind.text) ?? defaultGeminiModel;
    String model = aiProviderOf(picked) == AiProvider.gemini ? picked : defaultGeminiModel;
    try {
      switch (provider) {
        case AiProvider.gemini:
          await geminiClient.checkKey(model: model);
          check = _KeyCheck(ok: true, message: "gemini-key-works".tr(args: [model]));
        case AiProvider.openRouter:
          OpenRouterKeyInfo info = await openRouterClient.checkKey();
          check = _KeyCheck(ok: true, message: "ai-key-works".tr(), info: info);
      }
    } on AiException catch (e) {
      check = _KeyCheck(
        ok: false,
        message: e.message(model: provider == AiProvider.gemini ? model : null),
      );
    }
    if (!mounted) return;
    setState(() {
      testing = false;
      lastCheck = check;
    });
  }

  @override
  Widget build(BuildContext context) {
    OpenRouterKeyInfo? info = lastCheck?.info;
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
              if (provider == AiProvider.openRouter)
                TextSpan(
                  text: "openrouter-intro".tr() + " ",
                  style: TextStyle(
                    color: aiSecondaryText(context),
                    fontFamily: textFontFamily(),
                    fontFamilyFallback: ['Inter'],
                  ),
                ),
              TextSpan(
                text: switch (provider) {
                  AiProvider.gemini => "gemini-get-key-link".tr(),
                  AiProvider.openRouter => "openrouter-get-key-link".tr(),
                },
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
          key: ValueKey("ai-key-row"),
          title: "gemini-api-key".tr(),
          description: !loaded
              ? ""
              : savedKey == null
                  ? "gemini-key-not-set".tr()
                  : maskAiKey(savedKey!),
          icon: _icon(Icons.key_outlined, Icons.key_rounded),
          onTap: enterKey,
        ),
        if (loaded)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 4),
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
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
            child: TextFont(
              key: ValueKey("gemini-key-check"),
              text: testing ? "gemini-testing-key".tr() : lastCheck!.message,
              fontSize: 14,
              maxLines: 5,
              textColor: testing
                  ? aiSecondaryText(context)
                  : lastCheck!.ok
                      ? getColor(context, "incomeAmount")
                      : getColor(context, "warningOrange"),
            ),
          ),
        if (info != null)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
            child: Column(
              key: ValueKey("openrouter-key-info"),
              children: [
                if (info.freeRequestsUsed != null && info.freeRequestsLimit != null)
                  _InfoLine(
                    label: "openrouter-free-today".tr(),
                    value: "openrouter-free-of".tr(args: [
                      info.freeRequestsUsed.toString(),
                      info.freeRequestsLimit.toString(),
                    ]),
                  ),
                if (info.spentThisMonth != null)
                  _InfoLine(label: "openrouter-spent".tr(), value: _dollars(info.spentThisMonth!)),
                if (info.spendingLimit != null)
                  _InfoLine(label: "openrouter-limit".tr(), value: _dollars(info.spendingLimit!)),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
          child: TextFont(
            text: "gemini-key-stays-here".tr(),
            fontSize: 13,
            maxLines: 5,
            textColor: aiSecondaryText(context),
          ),
        ),
        if (provider == AiProvider.openRouter) ...[
          SettingsHeader(title: "privacy".tr()),
          SettingsContainerSwitch(
            key: ValueKey("ai-allow-training"),
            title: "ai-allow-training".tr(),
            description: "ai-allow-training-description".tr(),
            initialValue: openRouterTrainingAllowed(),
            icon: _icon(Icons.model_training_outlined, Icons.model_training_rounded),
            onSwitched: (value) async {
              if (value) return await askToAllowTraining(context);
              await setOpenRouterTrainingAllowed(false);
            },
          ),
        ],
        SizedBox(height: 20),
      ],
    );
  }
}

// An amount of money at OpenRouter, which counts in US dollars. Small sums keep the digits that count.
String _dollars(double amount) =>
    "\$" + amount.toStringAsFixed(amount == 0 || amount >= 0.01 ? 2 : 5);

class _InfoLine extends StatelessWidget {
  const _InfoLine({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: TextFont(
              text: label,
              fontSize: 14,
              maxLines: 3,
              textColor: aiSecondaryText(context),
            ),
          ),
          SizedBox(width: 10),
          TextFont(text: value, fontSize: 14),
        ],
      ),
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

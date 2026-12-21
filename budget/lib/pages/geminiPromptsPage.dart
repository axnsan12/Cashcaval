import 'package:budget/functions.dart';
import 'package:budget/pages/promptPreviewPage.dart' show geminiSecondaryText;
import 'package:budget/struct/gemini/geminiPrompts.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/saveBottomButton.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

IconData _icon(IconData outlined, IconData rounded) =>
    appStateSettings["outlinedIcons"] == true ? outlined : rounded;

// Returns the Gemini settings row's description: what the page holds, or which prompts are the
// user's own.
String geminiPromptsSummary() {
  List<String> custom = [
    for (BuiltInGeminiPrompt prompt in builtInGeminiPrompts)
      if (isGeminiPromptCustom(prompt.purpose)) prompt.title
  ];
  return custom.isEmpty
      ? "gemini-prompts-description".tr()
      : "gemini-prompts-changed".tr(args: [custom.join(", ")]);
}

// Lists the system prompt of every kind of Gemini request. Each row opens the prompt's editor.
class GeminiPromptsPage extends StatelessWidget {
  const GeminiPromptsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return PageFramework(
      title: "gemini-prompts".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [GeminiPromptsList()],
    );
  }
}

class GeminiPromptsList extends StatefulWidget {
  const GeminiPromptsList({super.key});

  @override
  State<GeminiPromptsList> createState() => _GeminiPromptsListState();
}

class _GeminiPromptsListState extends State<GeminiPromptsList> {
  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          child: TextFont(
            text: "gemini-prompts-intro".tr(),
            fontSize: 14,
            maxLines: 10,
            textColor: geminiSecondaryText(context),
          ),
        ),
        SizedBox(height: 6),
        for (BuiltInGeminiPrompt prompt in builtInGeminiPrompts)
          SettingsContainerOpenPage(
            key: ValueKey("gemini-prompt-" + prompt.purpose.name),
            openPage: GeminiPromptPage(purpose: prompt.purpose),
            onClosed: () {
              if (mounted) setState(() {});
            },
            title: prompt.title,
            description: prompt.description +
                "\n" +
                (isGeminiPromptCustom(prompt.purpose)
                    ? "gemini-prompt-custom"
                    : "gemini-prompt-built-in")
                    .tr(),
            icon: _icon(Icons.edit_note_outlined, Icons.edit_note_rounded),
          ),
        SizedBox(height: 20),
      ],
    );
  }
}

// Edits the system prompt of one kind of request. Save keeps the text as the user's own prompt, and
// Reset to Built-in deletes the user's own prompt after asking.
class GeminiPromptPage extends StatefulWidget {
  const GeminiPromptPage({required this.purpose, super.key});

  final GeminiPurpose purpose;

  @override
  State<GeminiPromptPage> createState() => _GeminiPromptPageState();
}

class _GeminiPromptPageState extends State<GeminiPromptPage> {
  late final BuiltInGeminiPrompt builtIn =
      builtInGeminiPrompt(widget.purpose)!;
  late final TextEditingController controller =
      TextEditingController(text: geminiPrompt(widget.purpose));

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  // The prompt that requests would send if the field were saved as it is.
  String get fieldPrompt => differsFromBuiltInPrompt(widget.purpose, controller.text)
      ? controller.text.trim()
      : builtIn.text.trim();

  bool get unsaved => fieldPrompt != geminiPrompt(widget.purpose).trim();

  bool get canReset =>
      isGeminiPromptCustom(widget.purpose) ||
      differsFromBuiltInPrompt(widget.purpose, controller.text);

  Future<void> save() async {
    await setGeminiPrompt(widget.purpose, controller.text);
    if (mounted) popRoute(context);
  }

  Future<void> reset() async {
    dynamic result = await openPopup(
      context,
      title: "gemini-prompt-reset-title".tr(),
      description: "gemini-prompt-reset-description".tr(),
      icon: _icon(Icons.restore_outlined, Icons.restore_rounded),
      onCancel: () => popRoute(context, false),
      onCancelLabel: "cancel".tr(),
      onSubmit: () => popRoute(context, true),
      onSubmitLabel: "reset".tr(),
    );
    if (result != true) return;
    await resetGeminiPrompt(widget.purpose);
    if (!mounted) return;
    setState(() => controller.text = builtIn.text);
  }

  @override
  Widget build(BuildContext context) {
    bool custom = isGeminiPromptCustom(widget.purpose);
    return PopScope(
      canPop: !unsaved,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) discardChangesPopup(context, forceShow: true);
      },
      child: PageFramework(
        title: builtIn.title,
        dragDownToDismiss: true,
        horizontalPaddingConstrained: true,
        resizeToAvoidBottomInset: true,
        staticOverlay: Align(
          alignment: AlignmentDirectional.bottomCenter,
          child: SaveBottomButton(
            key: const ValueKey("gemini-prompt-save"),
            label: "save".tr(),
            disabled: !unsaved,
            onTap: save,
          ),
        ),
        listWidgets: [
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
            child: TextFont(
              text: builtIn.description +
                  " " +
                  (custom
                          ? "gemini-prompt-sends-custom"
                          : "gemini-prompt-sends-built-in")
                      .tr(),
              fontSize: 14,
              maxLines: 10,
              textColor: geminiSecondaryText(context),
            ),
          ),
          SizedBox(height: 12),
          TextInput(
            key: const ValueKey("gemini-prompt-input"),
            labelText: "gemini-prompt".tr(),
            controller: controller,
            keyboardType: TextInputType.multiline,
            textCapitalization: TextCapitalization.none,
            autocorrect: false,
            // The field scrolls inside a fixed height, so the note and Reset stay close below it.
            minLines: 6,
            maxLines: 14,
            fontSize: 14,
            topContentPadding: 14,
            handleOnTapOutside: false,
            onChanged: (_) => setState(() {}),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 18, vertical: 8),
            child: TextFont(
              text: "gemini-prompt-note".tr(),
              fontSize: 13,
              maxLines: 10,
              textColor: geminiSecondaryText(context),
            ),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
            child: Button(
              key: const ValueKey("gemini-prompt-reset"),
              label: "gemini-prompt-reset".tr(),
              disabled: !canReset,
              color: Theme.of(context).colorScheme.tertiaryContainer,
              textColor: Theme.of(context).colorScheme.onTertiaryContainer,
              onTap: reset,
            ),
          ),
          SizedBox(height: 90 * MediaQuery.textScalerOf(context).scale(1)),
        ],
      ),
    );
  }
}

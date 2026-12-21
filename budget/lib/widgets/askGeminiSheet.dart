import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/geminiSettingsPage.dart';
import 'package:budget/pages/promptPreviewPage.dart';
import 'package:budget/struct/gemini/geminiPrompts.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/gemini/geminiSettings.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

// A switch on the Ask Gemini sheet that changes what is sent, such as sharing category names.
class GeminiSendOption {
  const GeminiSendOption({
    required this.key,
    required this.title,
    this.description,
    this.initialValue = true,
  });

  final String key;
  final String title;
  final String? description;
  final bool initialValue;
}

Map<String, bool> _initialOptions(List<GeminiSendOption> options) =>
    {for (GeminiSendOption option in options) option.key: option.initialValue};

// Shows the Ask Gemini sheet for the request that `buildRequest` returns, and rebuilds it when the
// user flips an option. Returns the request to send once the user presses Send, or null when the
// user cancels. The first Send of a kind on this device records consent for that kind.
//
// When the user earlier chose "Don't ask again" for this kind (only offered with
// `offerDontAskAgain`), returns the request without showing the sheet: the button that started the
// request is then the user's go-ahead.
Future<GeminiRequest?> confirmGeminiRequest(
  BuildContext context, {
  required GeminiRequest Function(Map<String, bool> options) buildRequest,
  String? subtitle,
  String? instructionsSummary,
  String? attachmentsNote,
  List<GeminiSendOption> options = const [],
  bool offerDontAskAgain = false,
  Widget Function(BuildContext context, GeminiRequest request)? detailsBuilder,
}) async {
  GeminiRequest initial = buildRequest(_initialOptions(options));
  if (offerDontAskAgain &&
      isGeminiSheetSkipped(initial.purpose) &&
      hasGeminiConsent(initial.purpose) &&
      await readGeminiKey() != null) {
    return initial;
  }
  dynamic result = await openBottomSheet(
    context,
    AskGeminiSheet(
      buildRequest: buildRequest,
      subtitle: subtitle,
      instructionsSummary: instructionsSummary,
      attachmentsNote: attachmentsNote,
      options: options,
      offerDontAskAgain: offerDontAskAgain,
      detailsBuilder: detailsBuilder,
    ),
  );
  return result is GeminiRequest ? result : null;
}

// Lists what a Gemini request sends, with the terms, a "See prompt" link to the Prompt Preview and
// the Send button. Pops the request when the user presses Send, and nothing on Cancel.
class AskGeminiSheet extends StatefulWidget {
  const AskGeminiSheet({
    required this.buildRequest,
    this.subtitle,
    this.instructionsSummary,
    this.attachmentsNote,
    this.options = const [],
    this.offerDontAskAgain = false,
    this.detailsBuilder,
    super.key,
  });

  final GeminiRequest Function(Map<String, bool> options) buildRequest;
  final String? subtitle;
  // What the instructions ask for, in a few words. The row shows their length without it.
  final String? instructionsSummary;
  // How the attachments were prepared, such as "Resized to 1600 px, no location data".
  final String? attachmentsNote;
  final List<GeminiSendOption> options;
  final bool offerDontAskAgain;
  // Shows what the request carries in more detail than its one-line rows, such as the sample rows.
  // Called again when an option changes the request.
  final Widget Function(BuildContext context, GeminiRequest request)? detailsBuilder;

  @override
  State<AskGeminiSheet> createState() => _AskGeminiSheetState();
}

class _AskGeminiSheetState extends State<AskGeminiSheet> {
  late Map<String, bool> optionValues = _initialOptions(widget.options);
  late Future<String?> keyFuture = readGeminiKey();
  bool dontAskAgain = false;
  late final TapGestureRecognizer seePromptRecognizer = TapGestureRecognizer()
    ..onTap = openPreview;

  // The request as the options stand. It is rebuilt only when an option changes.
  late GeminiRequest request = widget.buildRequest(optionValues);

  bool get consented => hasGeminiConsent(request.purpose);

  String get sendLabel =>
      consented ? "gemini-send".tr() : "gemini-agree-and-send".tr();

  @override
  void dispose() {
    seePromptRecognizer.dispose();
    super.dispose();
  }

  Future<void> send(GeminiRequest sent) async {
    if (!hasGeminiConsent(sent.purpose)) {
      await setGeminiConsent(sent.purpose, true);
    }
    if (widget.offerDontAskAgain && dontAskAgain) {
      await setGeminiSheetSkipped(sent.purpose, true);
    }
    if (mounted) popRoute(context, sent);
  }

  Future<void> openPreview() async {
    GeminiRequest shown = request;
    bool hasKey = await keyFuture != null;
    if (!mounted) return;
    dynamic result = await pushRoute(
      context,
      PromptPreviewPage(request: shown, sendLabel: hasKey ? sendLabel : null),
    );
    if (result == true && mounted) await send(shown);
  }

  Future<void> addKey() async {
    await pushRoute(context, GeminiSettingsPage());
    if (!mounted) return;
    setState(() => keyFuture = readGeminiKey());
  }

  @override
  Widget build(BuildContext context) {
    GeminiRequest current = request;
    return PopupFramework(
      title: "ask-gemini".tr(),
      subtitle: widget.subtitle,
      child: FutureBuilder<String?>(
        future: keyFuture,
        builder: (context, snapshot) {
          bool checked = snapshot.connectionState == ConnectionState.done;
          bool hasKey = snapshot.data != null;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              GeminiSendList(
                request: current,
                instructionsSummary: widget.instructionsSummary,
                attachmentsNote: widget.attachmentsNote,
              ),
              if (widget.detailsBuilder != null) widget.detailsBuilder!(context, current),
              for (GeminiSendOption option in widget.options)
                _OptionRow(
                  option: option,
                  value: optionValues[option.key] ?? option.initialValue,
                  onChanged: (value) => setState(() {
                    optionValues[option.key] = value;
                    request = widget.buildRequest(optionValues);
                  }),
                ),
              SizedBox(height: 12),
              TextFont(
                text: "",
                fontSize: 14,
                maxLines: 10,
                richTextSpan: [
                  TextSpan(
                    text: "gemini-privacy-line".tr() + " ",
                    style: TextStyle(
                      color: geminiSecondaryText(context),
                      fontFamily: textFontFamily(),
                      fontFamilyFallback: ['Inter'],
                    ),
                  ),
                  TextSpan(
                    text: "gemini-see-prompt".tr(),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.primary,
                      fontWeight: FontWeight.bold,
                      fontFamily: textFontFamily(),
                      fontFamilyFallback: ['Inter'],
                    ),
                    recognizer: seePromptRecognizer,
                  ),
                ],
              ),
              if (checked && hasKey && !consented) ...[
                SizedBox(height: 8),
                TextFont(
                  text: "gemini-consent-once".tr(
                      args: [geminiPurposeName(current.purpose)]),
                  fontSize: 13,
                  maxLines: 5,
                  textColor: geminiSecondaryText(context),
                ),
              ],
              if (checked && !hasKey) ...[
                SizedBox(height: 10),
                TextFont(
                  key: ValueKey("gemini-no-key"),
                  text: "gemini-error-no-key".tr(),
                  fontSize: 14,
                  maxLines: 5,
                  textColor: getColor(context, "warningOrange"),
                ),
              ],
              if (widget.offerDontAskAgain && hasKey)
                Padding(
                  padding: const EdgeInsetsDirectional.only(top: 6),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => setState(() => dontAskAgain = !dontAskAgain),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 24,
                          height: 40,
                          child: Checkbox(
                            value: dontAskAgain,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            visualDensity: VisualDensity.compact,
                            onChanged: (value) =>
                                setState(() => dontAskAgain = value ?? false),
                          ),
                        ),
                        SizedBox(width: 10),
                        Expanded(
                          child: TextFont(
                            text: "gemini-dont-ask-again".tr(
                                args: [geminiPurposeName(current.purpose)]),
                            fontSize: 14,
                            maxLines: 3,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: Button(
                      label: "cancel".tr(),
                      expandedLayout: true,
                      color: Theme.of(context).colorScheme.tertiaryContainer,
                      textColor:
                          Theme.of(context).colorScheme.onTertiaryContainer,
                      onTap: () => popRoute(context),
                    ),
                  ),
                  SizedBox(width: 10),
                  Expanded(
                    child: hasKey || !checked
                        ? Button(
                            label: sendLabel,
                            expandedLayout: true,
                            disabled: !checked,
                            onTap: () => send(current),
                          )
                        : Button(
                            label: "gemini-add-key".tr(),
                            expandedLayout: true,
                            onTap: addKey,
                          ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

// The parts of a request, one row each: attachments, instructions, each data part and the model.
class GeminiSendList extends StatelessWidget {
  const GeminiSendList({
    required this.request,
    this.instructionsSummary,
    this.attachmentsNote,
    super.key,
  });

  final GeminiRequest request;
  final String? instructionsSummary;
  final String? attachmentsNote;

  @override
  Widget build(BuildContext context) {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    List<GeminiAttachment> images =
        request.attachments.where((a) => a.isImage).toList();
    List<GeminiAttachment> files =
        request.attachments.where((a) => !a.isImage).toList();
    String sizeOf(List<GeminiAttachment> list) => "gemini-size-as-sent".tr(
        args: [formatByteSize(list.fold(0, (sum, a) => sum + a.size))]);
    List<Widget> rows = [
      if (images.isNotEmpty)
        GeminiSendRow(
          icon: outlined ? Icons.photo_camera_outlined : Icons.photo_camera_rounded,
          title: geminiImageCount(images.length),
          description: [
            if (attachmentsNote != null) attachmentsNote!,
            sizeOf(images),
          ].join(" · "),
        ),
      if (files.isNotEmpty)
        GeminiSendRow(
          icon: outlined
              ? Icons.insert_drive_file_outlined
              : Icons.insert_drive_file_rounded,
          title: geminiFileCount(files.length),
          description: [
            files.map((file) => file.name).join(", "),
            sizeOf(files),
          ].join(" · "),
        ),
      // A prompt the user changed is named as theirs, with its length, because the summary describes
      // the built-in prompt.
      if (isGeminiPromptCustom(request.purpose))
        GeminiSendRow(
          icon: outlined ? Icons.edit_note_outlined : Icons.edit_note_rounded,
          title: "gemini-your-instructions".tr(),
          description: "gemini-characters"
              .tr(args: [request.instructions.length.toString()]),
        )
      else
        GeminiSendRow(
          icon:
              outlined ? Icons.description_outlined : Icons.description_rounded,
          title: "gemini-cashcaval-instructions".tr(),
          description: instructionsSummary ??
              "gemini-characters"
                  .tr(args: [request.instructions.length.toString()]),
        ),
      for (int i = 0; i < request.data.length; i++)
        GeminiSendRow(
          icon: outlined ? Icons.notes_outlined : Icons.notes_rounded,
          title: request.dataLabel(i) ?? "gemini-text-part".tr(),
          description: request.data[i].split("\n").first,
        ),
      GeminiSendRow(
        icon: outlined ? Icons.auto_awesome_outlined : Icons.auto_awesome_rounded,
        title: "gemini-model".tr(),
        description: request.model,
      ),
    ];
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 12, vertical: 2),
      decoration: BoxDecoration(
        color: getColor(context, "lightDarkAccentHeavyLight"),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        children: [
          for (int i = 0; i < rows.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                thickness: 1,
                color: Theme.of(context)
                    .colorScheme
                    .secondary
                    .withValues(alpha: 0.12),
              ),
            rows[i],
          ],
        ],
      ),
    );
  }
}

class GeminiSendRow extends StatelessWidget {
  const GeminiSendRow({
    required this.icon,
    required this.title,
    required this.description,
    super.key,
  });

  final IconData icon;
  final String title;
  final String description;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 10),
      child: Row(
        children: [
          SizedBox(
            width: 28,
            child: Icon(icon,
                size: 21, color: Theme.of(context).colorScheme.secondary),
          ),
          SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFont(text: title, fontSize: 15, maxLines: 3),
                SizedBox(height: 2),
                TextFont(
                  text: description,
                  fontSize: 13,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textColor: geminiSecondaryText(context),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _OptionRow extends StatelessWidget {
  const _OptionRow({
    required this.option,
    required this.value,
    required this.onChanged,
  });

  final GeminiSendOption option;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: 4, top: 8, bottom: 4),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(text: option.title, fontSize: 15, maxLines: 3),
                  if (option.description != null)
                    TextFont(
                      text: option.description!,
                      fontSize: 13,
                      maxLines: 3,
                      textColor: geminiSecondaryText(context),
                    ),
                ],
              ),
            ),
            SizedBox(width: 10),
            PlatformSwitch(value: value, onTap: () => onChanged(!value)),
          ],
        ),
      ),
    );
  }
}

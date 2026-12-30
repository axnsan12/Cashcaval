import 'dart:convert';

import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/bottomButtonBar.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Returns the colour of secondary text on the Gemini screens.
Color aiSecondaryText(BuildContext context) => getColor(context, "textLight");

// Returns a file size as people read it: "980 B", "412 KB", "1.2 MB". A no-break space keeps the
// number and the unit on one line.
String formatByteSize(int bytes) {
  if (bytes < 1024) return bytes.toString() + "\u00A0B";
  if (bytes < 1024 * 1024) {
    return (bytes / 1024).round().toString() + "\u00A0KB";
  }
  return (bytes / (1024 * 1024)).toStringAsFixed(1) + "\u00A0MB";
}

// Returns an attachment's description: its type, its size as sent and, for an image, its pixel size.
String attachmentDescription(AiAttachment attachment) {
  List<String> parts = [attachment.mimeType];
  if (attachment.width != null && attachment.height != null) {
    parts.add(attachment.width.toString() +
        " × " +
        attachment.height.toString() +
        " px");
  }
  parts.add("gemini-size-as-sent".tr(args: [formatByteSize(attachment.size)]));
  return parts.join(" · ");
}

String aiImageCount(int count) => count == 1
    ? "gemini-image-one".tr()
    : "gemini-images".tr(args: [count.toString()]);

String aiFileCount(int count) => count == 1
    ? "gemini-file-one".tr()
    : "gemini-files".tr(args: [count.toString()]);

String aiQuestionCount(int count) => count == 1
    ? "ai-questions-one".tr()
    : "ai-questions".tr(args: [count.toString()]);

String _modelLine(AiRequest request) =>
    request.modelKind == AiModelKind.decision
        ? "gemini-decision-model-line".tr(args: [request.model])
        : "gemini-model-line".tr(args: [
            request.model,
            request.temperature.toString(),
          ]);

// The questions of a request that share what a yes and a no mean, or a choice alone. Each question goes out with its
// answers.
class _QuestionGroup {
  _QuestionGroup(this.yes, this.no, {this.options});

  final String yes;
  final String no;
  // The answers of a choice, by key. Null for yes/no questions.
  final Map<String, String>? options;
  final List<String> texts = [];

  // The answers with their titles, as the page and the copied text show them.
  List<(String, String)> get answers => options == null
      ? [("gemini-question-yes".tr(), yes), ("gemini-question-no".tr(), no)]
      : [
          (
            "gemini-question-answers".tr(),
            [for (MapEntry<String, String> option in options!.entries) option.key + "  " + option.value].join("\n"),
          ),
        ];

  // What the request sends for the group: the questions, then the meaning of the answers.
  String get sent => texts.join("\n\n");
}

List<_QuestionGroup> _questionGroups(List<AiQuestion> questions) {
  Map<Object, _QuestionGroup> groups = {};
  for (AiQuestion question in questions) {
    if (question.options != null) {
      groups[question] = _QuestionGroup("", "", options: question.options)..texts.add(question.text);
      continue;
    }
    (groups[(question.yes, question.no)] ??= _QuestionGroup(question.yes, question.no))
        .texts
        .add(question.text);
  }
  return groups.values.toList();
}

String _prettySchema(Map<String, Object?> schema) =>
    JsonEncoder.withIndent("  ").convert(schema);

// Returns what the request says about a function.
String _functionText(AiFunction function) =>
    function.name + "\n" + function.description + "\n" + _prettySchema(function.parameters);

// Returns the whole request as plain text, for Copy Text.
String promptPreviewText(AiRequest request) => [
      _previewText(request),
      if (request.first case AiRequest first) _previewText(first),
    ].join("\n\n");

String _previewText(AiRequest request) {
  StringBuffer text = StringBuffer();
  text.writeln(_modelLine(request));
  text.writeln();
  text.writeln("gemini-instructions".tr());
  text.writeln(request.instructions);
  text.writeln();
  if (request.questions != null) {
    text.writeln("gemini-questions".tr());
    for (_QuestionGroup group in _questionGroups(request.questions!)) {
      text.writeln(group.sent);
      text.writeln();
      for (var (String title, String answer) in group.answers) {
        text.writeln(title + (group.options == null ? " " : "\n") + answer);
      }
      text.writeln();
    }
    text.writeln("gemini-response-format".tr());
    text.write("gemini-answer-probability".tr());
    return text.toString();
  }
  text.writeln("gemini-data".tr());
  if (request.data.isEmpty) text.writeln("gemini-none".tr());
  for (int i = 0; i < request.data.length; i++) {
    String? label = request.dataLabel(i);
    if (label != null) text.writeln(label + ":");
    text.writeln(request.data[i]);
    text.writeln();
  }
  if (request.data.isEmpty) text.writeln();
  text.writeln("gemini-attachments".tr());
  if (request.attachments.isEmpty) text.writeln("gemini-none".tr());
  for (AiAttachment attachment in request.attachments) {
    text.writeln(attachment.name + " · " + attachmentDescription(attachment));
  }
  text.writeln();
  if (request.functions.isNotEmpty) {
    text.writeln("gemini-functions".tr());
    text.write(request.functions.map(_functionText).join("\n\n"));
    return text.toString();
  }
  text.writeln("gemini-response-format".tr());
  text.write(request.responseSchema == null
      ? "gemini-plain-text".tr()
      : _prettySchema(request.responseSchema!));
  return text.toString();
}

// The exact request a Gemini call sends: Instructions, Data, Attachments and the response format. For a
// decision model, Instructions and Questions.
// It renders the same AiRequest object that GeminiClient encodes.
class PromptPreviewPage extends StatelessWidget {
  const PromptPreviewPage({required this.request, this.sendLabel, super.key});

  final AiRequest request;
  // The send button's label when the page opens from the Ask AI sheet. The page then pops true
  // when the user presses it. Without a label the page only shows the request.
  final String? sendLabel;

  @override
  Widget build(BuildContext context) {
    BottomButton copyButton = BottomButton(
      label: "gemini-copy-text".tr(),
      color: sendLabel == null
          ? null
          : Theme.of(context).colorScheme.tertiaryContainer,
      textColor: sendLabel == null
          ? null
          : Theme.of(context).colorScheme.onTertiaryContainer,
      onTap: () => copyToClipboard(promptPreviewText(request),
          customSnackbarDescription: "prompt-preview".tr()),
    );
    return PageFramework(
      title: "prompt-preview".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      staticOverlay: Align(
        alignment: AlignmentDirectional.bottomCenter,
        child: sendLabel == null
            ? BottomButtonBar(main: copyButton)
            : BottomButtonPair(
                other: copyButton,
                main: BottomButton(
                  label: sendLabel!,
                  onTap: () => popRoute(context, true),
                ),
              ),
      ),
      listWidgets: [
        PromptPreviewContent(request: request),
        if (request.first case AiRequest first) ...[
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 18, end: 18, top: 26, bottom: 4),
            child: TextFont(
              key: const ValueKey("prompt-preview-first"),
              text: "gemini-yes-no-questions".tr(),
              fontSize: 22,
              fontWeight: FontWeight.bold,
              maxLines: 3,
            ),
          ),
          PromptPreviewContent(request: first),
        ],
        SizedBox(height: 110 * MediaQuery.textScalerOf(context).scale(1)),
      ],
    );
  }
}

class PromptPreviewContent extends StatelessWidget {
  const PromptPreviewContent({required this.request, super.key});

  final AiRequest request;

  @override
  Widget build(BuildContext context) {
    int imageCount = request.attachments.where((a) => a.isImage).length;
    int fileCount = request.attachments.length - imageCount;
    List<String> attachmentCounts = [
      if (imageCount > 0) aiImageCount(imageCount),
      if (fileCount > 0) aiFileCount(fileCount),
    ];
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            text: _modelLine(request),
            fontSize: 14,
            maxLines: 3,
            textColor: aiSecondaryText(context),
          ),
          _SectionHeader(
            title: "gemini-instructions".tr(),
            note: "gemini-characters"
                .tr(args: [request.instructions.length.toString()]),
          ),
          PromptSentText(text: request.instructions),
          if (request.questions != null) ...[
            _SectionHeader(
              title: "gemini-questions".tr(),
              note: request.questions!.length.toString(),
            ),
            for (_QuestionGroup group in _questionGroups(request.questions!)) ...[
              PromptSentText(text: group.sent),
              for ((String, String) answer in group.answers) ...[
                Padding(
                  padding: const EdgeInsetsDirectional.only(bottom: 4, top: 6),
                  child: TextFont(
                    text: answer.$1,
                    fontSize: 13,
                    maxLines: 3,
                    textColor: aiSecondaryText(context),
                  ),
                ),
                PromptSentText(text: answer.$2),
              ],
              SizedBox(height: 14),
            ],
            _SectionHeader(
              title: "gemini-response-format".tr(),
              note: "gemini-answer-probability".tr(),
            ),
          ] else ...[
            _SectionHeader(
              title: "gemini-data".tr(),
              note: request.data.isEmpty
                  ? "gemini-none".tr()
                  : "gemini-sent-as-text".tr(),
            ),
            for (int i = 0; i < request.data.length; i++) ...[
              if (request.dataLabel(i) != null)
                Padding(
                  padding: const EdgeInsetsDirectional.only(bottom: 4, top: 2),
                  child: TextFont(
                    text: request.dataLabel(i)!,
                    fontSize: 13,
                    maxLines: 3,
                    textColor: aiSecondaryText(context),
                  ),
                ),
              PromptSentText(text: request.data[i]),
              SizedBox(height: 8),
            ],
            _SectionHeader(
              title: "gemini-attachments".tr(),
              note: request.attachments.isEmpty
                  ? "gemini-none".tr()
                  : attachmentCounts.join(", "),
            ),
            for (AiAttachment attachment in request.attachments)
              PromptPreviewAttachmentRow(attachment: attachment),
            if (request.functions.isNotEmpty) ...[
              _SectionHeader(
                title: "gemini-functions".tr(),
                note: request.functions.length.toString(),
              ),
              for (AiFunction function in request.functions) ...[
                PromptSentText(text: _functionText(function)),
                SizedBox(height: 8),
              ],
            ] else _SectionHeader(
              title: "gemini-response-format".tr(),
              note: request.responseSchema == null
                  ? "gemini-plain-text".tr()
                  : "gemini-json-schema".tr(),
            ),
            if (request.responseSchema != null)
              _SchemaBlock(schema: request.responseSchema!),
          ],
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, required this.note});

  final String title;
  final String note;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 18, bottom: 6),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.end,
        spacing: 12,
        children: [
          TextFont(
            text: title,
            fontSize: 16,
            fontWeight: FontWeight.bold,
            textColor: Theme.of(context).colorScheme.primary,
          ),
          TextFont(
            text: note,
            fontSize: 13,
            textColor: aiSecondaryText(context),
          ),
        ],
      ),
    );
  }
}

// A block of text that the request sends exactly as shown.
class PromptSentText extends StatelessWidget {
  const PromptSentText({required this.text, super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: getColor(context, "lightDarkAccentHeavyLight"),
        borderRadius: BorderRadius.circular(10),
      ),
      child: SelectableText(
        text,
        style: TextStyle(
          fontFamily: "monospace",
          fontFamilyFallback: ["Courier New", "Courier"],
          fontSize: 13,
          height: 1.45,
          color: getColor(context, "black"),
        ),
      ),
    );
  }
}

// One attachment as it is sent: name, type, size and, for an image, its pixel size.
class PromptPreviewAttachmentRow extends StatelessWidget {
  const PromptPreviewAttachmentRow({required this.attachment, super.key});

  final AiAttachment attachment;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsetsDirectional.only(bottom: 8),
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: getColor(context, "lightDarkAccentHeavyLight"),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 28,
            child: Icon(
              attachment.isImage
                  ? (appStateSettings["outlinedIcons"]
                      ? Icons.image_outlined
                      : Icons.image_rounded)
                  : (appStateSettings["outlinedIcons"]
                      ? Icons.insert_drive_file_outlined
                      : Icons.insert_drive_file_rounded),
              size: 22,
              color: Theme.of(context).colorScheme.secondary,
            ),
          ),
          SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFont(text: attachment.name, fontSize: 15, maxLines: 3),
                SizedBox(height: 2),
                TextFont(
                  text: attachmentDescription(attachment),
                  fontSize: 13,
                  maxLines: 3,
                  textColor: aiSecondaryText(context),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// The answer's JSON schema, folded until the user opens it.
class _SchemaBlock extends StatefulWidget {
  const _SchemaBlock({required this.schema});

  final Map<String, Object?> schema;

  @override
  State<_SchemaBlock> createState() => _SchemaBlockState();
}

class _SchemaBlockState extends State<_SchemaBlock> {
  bool open = false;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Tappable(
          onTap: () => setState(() => open = !open),
          borderRadius: 10,
          color: getColor(context, "lightDarkAccentHeavyLight"),
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 12, vertical: 12),
            child: Row(
              children: [
                Expanded(
                  child: TextFont(
                    text: open
                        ? "gemini-hide-schema".tr()
                        : "gemini-show-schema".tr(),
                    fontSize: 15,
                    maxLines: 2,
                  ),
                ),
                Icon(
                  open
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  color: Theme.of(context).colorScheme.secondary,
                ),
              ],
            ),
          ),
        ),
        if (open) ...[
          SizedBox(height: 8),
          Container(
            padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: getColor(context, "lightDarkAccentHeavyLight"),
              borderRadius: BorderRadius.circular(10),
            ),
            child: SelectableText(
              _prettySchema(widget.schema),
              style: TextStyle(
                fontFamily: "monospace",
                fontFamilyFallback: ["Courier New", "Courier"],
                fontSize: 12,
                height: 1.4,
                color: getColor(context, "black"),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

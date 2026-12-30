import 'package:budget/functions.dart';
import 'package:budget/pages/promptPreviewPage.dart' show aiSecondaryText;
import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiErrorLog.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/dateDivider.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Returns what went wrong, in a word or two. An overloaded provider counts as a busy one.
String aiErrorName(LoggedAiError error) => ("ai-error-name-" +
        switch (error.kind) {
          AiErrorKind.unavailable when error.statusCode == 503 || error.statusCode == 529 => AiErrorKind.busy,
          AiErrorKind kind => kind,
        }
            .name)
    .tr();

// Returns the last error for its row in the AI settings, such as "Gemini · Busy · Today 14:05".
String aiErrorSummary(LoggedAiError error) => [
      aiAnswererName(error.model),
      aiErrorName(error),
      getWordedDateShort(error.at) + " " + getWordedTime(null, error.at),
    ].join(" · ");

// The requests of all AI features that failed on this device (AP-16), newest first.
class AiErrorsPage extends StatefulWidget {
  const AiErrorsPage({super.key});

  @override
  State<AiErrorsPage> createState() => _AiErrorsPageState();
}

class _AiErrorsPageState extends State<AiErrorsPage> {
  // Null until they are read.
  List<LoggedAiError>? errors;

  @override
  void initState() {
    super.initState();
    aiErrorLog.changes.addListener(load);
    load();
  }

  @override
  void dispose() {
    aiErrorLog.changes.removeListener(load);
    super.dispose();
  }

  Future<void> load() async {
    List<LoggedAiError> read = await aiErrorLog.all();
    if (mounted) setState(() => errors = read);
  }

  @override
  Widget build(BuildContext context) {
    // A day before its errors.
    List<Object> rows = [];
    DateTime? day;
    for (LoggedAiError error in errors ?? const <LoggedAiError>[]) {
      DateTime of = DateTime(error.at.year, error.at.month, error.at.day);
      if (of != day) rows.add(day = of);
      rows.add(error);
    }
    return PageFramework(
      title: "errors".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      actions: [
        if (rows.isNotEmpty)
          CustomPopupMenuButton(
            showButtons: false,
            keepOutFirst: false,
            items: [
              DropdownItemMenu(
                id: "clear-list",
                label: "clear-list".tr(),
                icon: appStateSettings["outlinedIcons"] == true
                    ? Icons.delete_sweep_outlined
                    : Icons.delete_sweep_rounded,
                action: aiErrorLog.clear,
              ),
            ],
          ),
      ],
      slivers: [
        if (errors != null && rows.isEmpty) SliverToBoxAdapter(child: NoResults(message: "ai-errors-none".tr())),
        SliverList.builder(
          itemCount: rows.length,
          itemBuilder: (context, index) => switch (rows[index]) {
            DateTime day => DateDivider(date: day, useHorizontalPaddingConstrained: false),
            LoggedAiError error => _ErrorRow(error),
            _ => const SizedBox.shrink(),
          },
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 40)),
      ],
    );
  }
}

class _ErrorRow extends StatelessWidget {
  const _ErrorRow(this.error);

  final LoggedAiError error;

  @override
  Widget build(BuildContext context) {
    Color secondary = aiSecondaryText(context);
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(child: TextFont(text: aiErrorName(error), fontSize: 16, maxLines: 2)),
              const SizedBox(width: 10),
              TextFont(text: getWordedTime(null, error.at), fontSize: 12, textColor: secondary),
            ],
          ),
          TextFont(
            text: [
              aiPurposeName(error.purpose).capitalizeFirst,
              if (error.statusCode != null) "HTTP\u00A0" + error.statusCode.toString(),
              if (error.tries > 1) "ai-error-tries".tr(args: [error.tries.toString()]),
            ].join(" · "),
            fontSize: 14,
            maxLines: 3,
            textColor: secondary,
          ),
          TextFont(text: aiModelLabel(error.model), fontSize: 14, maxLines: 2, textColor: secondary),
          if (error.detail != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 3),
              child: TextFont(text: error.detail!, fontSize: 13, maxLines: 6, textColor: secondary),
            ),
        ],
      ),
    );
  }
}

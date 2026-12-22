import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/geminiSettingsPage.dart';
import 'package:budget/struct/diagnostics/diagnosticsBundle.dart';
import 'package:budget/struct/external/issuers/issuers.dart';
import 'package:budget/struct/external/statementDiagnostics.dart';
import 'package:budget/struct/external/statementTemplateSession.dart';
import 'package:budget/struct/external/statementTextTemplate.dart';
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/gemini/geminiSettings.dart';
import 'package:budget/widgets/askGeminiSheet.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/diagnosticsSheet.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// What the upload does with a PDF statement that no parser reads (docs/features/external-accounts.md
// §5.4 item 4, EA-10): offer Gemini, which drafts a template from the statement's masked text, and
// offer to send the statement to the developers. Nothing goes anywhere until the user presses a
// button: every Gemini request starts from the Ask Gemini sheet, and the statement leaves the app
// only through the confirmation sheet of diagnosticsSheet.dart.
//
// The preview offers the same two for a statement that a stored template misreads.

// What the flow produced for the upload.
class StatementLayoutResult {
  const StatementLayoutResult({
    this.parse,
    this.template,
    this.pickAnother = false,
  });

  // The statement read with Gemini's template, when it passed.
  final PdfStatementParse? parse;
  // The template, not stored yet: the import stores it after the user confirms the preview.
  final StatementTextTemplate? template;
  // The user wants to pick another file.
  final bool pickAnother;
}

// A button of a problem sheet.
class StatementProblemAction<T> {
  const StatementProblemAction(
    this.value,
    this.label, {
    this.primary = false,
    this.keyName,
  });

  final T value;
  final String label;
  final bool primary;
  final String? keyName;
}

// A sheet that says what went wrong with a statement and lists what the user can do. Pops the value
// of the pressed action, and null when the sheet is dismissed.
class StatementProblemSheet<T> extends StatelessWidget {
  const StatementProblemSheet({
    required this.title,
    required this.description,
    required this.actions,
    this.subtitle,
    super.key,
  });

  final String title;
  final String? subtitle;
  final String description;
  final List<StatementProblemAction<T>> actions;

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: title,
      subtitle: subtitle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            key: const ValueKey("statement-problem-description"),
            text: description,
            fontSize: 15,
            maxLines: 14,
          ),
          const SizedBox(height: 16),
          for (StatementProblemAction<T> action in actions) ...[
            Button(
              key: action.keyName == null ? null : ValueKey(action.keyName!),
              label: action.label,
              expandedLayout: true,
              color: action.primary
                  ? null
                  : Theme.of(context).colorScheme.secondaryContainer,
              textColor: action.primary
                  ? null
                  : Theme.of(context).colorScheme.onSecondaryContainer,
              onTap: () => popRoute(context, action.value),
            ),
            const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }
}

enum _LayoutChoice { askGemini, sendToDevelopers, pickAnother }

enum _RejectedChoice { askAgain, sendToDevelopers, back }

// Builds the confirmation sheet for `attempt` and opens it. Shows a short message when the bundle
// can't be prepared, for example when a protected PDF no longer decrypts.
Future<void> sendStatementToDevelopers(
  BuildContext context,
  StatementReadAttempt attempt,
) async {
  DiagnosticsBundle bundle;
  try {
    bundle = await buildStatementDiagnostics(attempt);
  } catch (e) {
    if (!context.mounted) return;
    await openPopup(
      context,
      icon: externalIcon(Icons.error_outline, Icons.error_rounded),
      title: "diagnostics-prepare-failed".tr(),
      description: "diagnostics-prepare-failed-description".tr(),
      onSubmitLabel: "ok".tr(),
      onSubmit: () => popRoute(context),
    );
    return;
  }
  if (!context.mounted) return;
  await openSendToDevelopers(
    context,
    bundle: bundle,
    warning: attempt.text == null
        ? "diagnostics-warning-statement-as-is".tr()
        : "diagnostics-warning-statement".tr(),
    acknowledgement: "diagnostics-understood-statement".tr(),
  );
}

// Tells the user a PDF could not be opened at all, and offers to send it to the developers. Returns
// whether the user wants to pick another file.
Future<bool> offerUnreadableStatement(
  BuildContext context,
  StatementReadAttempt attempt,
) async {
  while (true) {
    dynamic choice = await openBottomSheet(
      context,
      StatementProblemSheet<_LayoutChoice>(
        title: "statement-upload-refused-title".tr(),
        subtitle: attempt.file.name,
        description: "statement-pdf-unreadable".tr(),
        actions: [
          StatementProblemAction(
            _LayoutChoice.pickAnother,
            "statement-upload-pick-another".tr(),
            primary: true,
            keyName: "statement-pick-another",
          ),
          StatementProblemAction(
            _LayoutChoice.sendToDevelopers,
            "diagnostics-send-to-developers".tr(),
            keyName: "statement-send-to-developers",
          ),
        ],
      ),
    );
    if (choice == _LayoutChoice.sendToDevelopers && context.mounted) {
      await sendStatementToDevelopers(context, attempt);
      if (!context.mounted) return false;
      continue;
    }
    return choice == _LayoutChoice.pickAnother;
  }
}

// Handles a PDF whose layout no parser knows. Returns the result of Gemini's template, a request to
// pick another file, or null when the user leaves.
Future<StatementLayoutResult?> resolveUnknownStatementLayout(
  BuildContext context,
  StatementReadAttempt attempt,
) async {
  StatementTemplateSession session = _newSession(attempt);
  while (true) {
    dynamic choice = await openBottomSheet(
      context,
      StatementProblemSheet<_LayoutChoice>(
        title: "statement-unknown-layout-title".tr(),
        subtitle: attempt.file.name,
        description: "statement-unknown-layout-description".tr(),
        actions: [
          StatementProblemAction(
            _LayoutChoice.askGemini,
            "ask-gemini".tr(),
            primary: true,
            keyName: "statement-ask-gemini",
          ),
          StatementProblemAction(
            _LayoutChoice.sendToDevelopers,
            "diagnostics-send-to-developers".tr(),
            keyName: "statement-send-to-developers",
          ),
          StatementProblemAction(
            _LayoutChoice.pickAnother,
            "statement-upload-pick-another".tr(),
            keyName: "statement-pick-another",
          ),
        ],
      ),
    );
    if (!context.mounted || choice == null) return null;
    switch (choice as _LayoutChoice) {
      case _LayoutChoice.pickAnother:
        return const StatementLayoutResult(pickAnother: true);
      case _LayoutChoice.sendToDevelopers:
        await sendStatementToDevelopers(context, attempt);
        if (!context.mounted) return null;
      case _LayoutChoice.askGemini:
        StatementLayoutResult? result = await _askGemini(
          context,
          attempt,
          session,
        );
        if (result != null) return result;
        if (!context.mounted) return null;
    }
  }
}

StatementTemplateSession _newSession(StatementReadAttempt attempt) =>
    StatementTemplateSession(
      attempt.text!,
      decimals: attempt.decimals,
      maskSeed: DateTime.now().microsecondsSinceEpoch,
    );

// Asks Gemini for a template in place of the stored one that misread `attempt`, with the Ask Gemini
// sheet before each request. Returns null when the user stopped or no template passed.
Future<StatementLayoutResult?> askGeminiForNewLayout(
  BuildContext context,
  StatementReadAttempt attempt,
) => _askGemini(context, attempt, _newSession(attempt));

const String _maskOption = "mask-digits";

// Asks Gemini for a template, once and then once more after a rejection, with the Ask Gemini sheet
// before each request. Returns the accepted template, or null when the user stopped or no template
// passed.
Future<StatementLayoutResult?> _askGemini(
  BuildContext context,
  StatementReadAttempt attempt,
  StatementTemplateSession session,
) async {
  while (true) {
    GeminiRequest? request = await confirmGeminiRequest(
      context,
      subtitle: session.repairing
          ? "statement-template-second-try".tr()
          : "statement-template-subtitle".tr(),
      instructionsSummary: "statement-template-instructions-summary".tr(),
      options: [
        GeminiSendOption(
          key: _maskOption,
          title: "gemini-mask-digits".tr(),
          description: "gemini-mask-digits-description".tr(),
        ),
      ],
      buildRequest: (options) => session.buildRequest(
        model: currentGeminiModel(),
        mask: options[_maskOption] != false,
      ),
    );
    if (request == null || !context.mounted) return null;

    Stopwatch watch = Stopwatch()..start();
    _Outcome? sent = await openBottomSheet(
      context,
      _AskingSheet(response: geminiClient.send(request)),
    );
    if (sent == null || !context.mounted) return null;
    int number = session.attempts.length + 1;
    if (sent.error != null) {
      attempt.report.add(
        DiagnosticsStage(
          "gemini-request-$number",
          ok: false,
          detail: sent.error.toString(),
          elapsed: watch.elapsed,
        ),
      );
      Object error = sent.error!;
      await _showGeminiError(context, error, request);
      return null;
    }
    StatementTemplateAttempt evaluated = session.evaluate(sent.response!.json);
    attempt.report.add(
      DiagnosticsStage(
        "gemini-template-$number",
        ok: evaluated.accepted,
        detail: evaluated.rejection?.kind.name,
        elapsed: watch.elapsed,
        data: evaluated.toJson(),
      ),
    );
    if (evaluated.accepted) {
      return StatementLayoutResult(
        parse: evaluated.parse,
        template: evaluated.template,
      );
    }
    if (!context.mounted) return null;
    _RejectedChoice? next = await _showRejected(
      context,
      evaluated,
      canAskAgain: session.canRepair,
    );
    if (next == _RejectedChoice.sendToDevelopers && context.mounted) {
      await sendStatementToDevelopers(context, attempt);
      return null;
    }
    if (next != _RejectedChoice.askAgain || !session.canRepair) return null;
  }
}

Future<_RejectedChoice?> _showRejected(
  BuildContext context,
  StatementTemplateAttempt attempt, {
  required bool canAskAgain,
}) async {
  bool totals =
      attempt.rejection?.kind == StatementTemplateRejectionKind.totalsFailed;
  dynamic choice = await openBottomSheet(
    context,
    StatementProblemSheet<_RejectedChoice>(
      title: "statement-template-rejected-title".tr(),
      description: [
        totals
            ? "statement-template-rejected-totals".tr()
            : "statement-template-rejected-other".tr(),
        canAskAgain
            ? "statement-template-rejected-again".tr()
            : "statement-template-rejected-final".tr(),
      ].join(" "),
      actions: [
        if (canAskAgain)
          StatementProblemAction(
            _RejectedChoice.askAgain,
            "statement-template-ask-again".tr(),
            primary: true,
            keyName: "statement-template-ask-again",
          ),
        StatementProblemAction(
          _RejectedChoice.sendToDevelopers,
          "diagnostics-send-to-developers".tr(),
          primary: !canAskAgain,
          keyName: "statement-send-to-developers",
        ),
        StatementProblemAction(
          _RejectedChoice.back,
          "statement-template-back".tr(),
          keyName: "statement-template-back",
        ),
      ],
    ),
  );
  return choice is _RejectedChoice ? choice : null;
}

Future<void> _showGeminiError(
  BuildContext context,
  Object error,
  GeminiRequest request,
) {
  GeminiException? gemini = error is GeminiException ? error : null;
  return openPopup(
    context,
    icon: externalIcon(Icons.error_outline, Icons.error_rounded),
    title: "statement-template-failed".tr(),
    description: gemini?.message(model: request.model) ?? error.toString(),
    onSubmitLabel: gemini?.fixInSettings == true
        ? "open-gemini-settings".tr()
        : "ok".tr(),
    onSubmit: () {
      popRoute(context);
      if (gemini?.fixInSettings == true)
        pushRoute(context, GeminiSettingsPage());
    },
    onCancelLabel: gemini?.fixInSettings == true ? "cancel".tr() : null,
    onCancel: gemini?.fixInSettings == true ? () => popRoute(context) : null,
  );
}

class _Outcome {
  const _Outcome({this.response, this.error});

  final GeminiResponse? response;
  final Object? error;
}

// "Asking Gemini…" while the answer comes. Pops the answer or the error. Cancel pops nothing, and
// the answer that arrives later is dropped.
class _AskingSheet extends StatefulWidget {
  const _AskingSheet({required this.response});

  final Future<GeminiResponse> response;

  @override
  State<_AskingSheet> createState() => _AskingSheetState();
}

class _AskingSheetState extends State<_AskingSheet> {
  @override
  void initState() {
    super.initState();
    widget.response.then(
      (response) {
        if (mounted) popRoute(context, _Outcome(response: response));
      },
      onError: (Object error) {
        if (mounted) popRoute(context, _Outcome(error: error));
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "statement-template-asking".tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: const LinearProgressIndicator(minHeight: 6),
          ),
          const SizedBox(height: 12),
          TextFont(
            text: "statement-template-asking-description".tr(),
            fontSize: 14,
            maxLines: 4,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 15),
          Button(
            key: const ValueKey("statement-template-cancel-asking"),
            label: "cancel".tr(),
            expandedLayout: true,
            color: Theme.of(context).colorScheme.tertiaryContainer,
            textColor: Theme.of(context).colorScheme.onTertiaryContainer,
            onTap: () => popRoute(context),
          ),
        ],
      ),
    );
  }
}

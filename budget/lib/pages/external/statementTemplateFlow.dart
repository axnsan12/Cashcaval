import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/struct/diagnostics/diagnosticsBundle.dart';
import 'package:budget/struct/external/issuers/issuers.dart';
import 'package:budget/struct/external/statementDiagnostics.dart';
import 'package:budget/struct/external/statementTemplateSession.dart';
import 'package:budget/struct/external/statementTextTemplate.dart';
import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiProviders.dart';
import 'package:budget/struct/ai/aiSettings.dart' show AiFeature, showsAiFeature;
import 'package:budget/struct/dateWords.dart';
import 'package:budget/struct/external/pdfText.dart';
import 'package:budget/struct/recognizedLanguages.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/aiFeatureGate.dart';
import 'package:budget/widgets/askAiSheet.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/diagnosticsSheet.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/recognizedLanguagesSetting.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// What the upload does with a PDF statement that no parser reads (docs/features/external-accounts.md
// §5.4 item 4, EA-10): offer Gemini, which drafts a template from the statement's masked text, and
// offer to send the statement to the developers. Nothing goes anywhere until the user presses a
// button: every AI request starts from the Ask AI sheet, and the statement leaves the app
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

enum _LayoutChoice { askAi, languages, sendToDevelopers, pickAnother }

enum _RejectedChoice { askAgain, useAnyway, sendToDevelopers, back }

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
      fullSnap: true,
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
  StatementTemplateSession session = _newSession(context, attempt);
  while (true) {
    // The languages of dates that the recognized languages don't read.
    List<String> others = languagesOfUnreadDays([for (PdfTextRow row in attempt.text!.rows) row.text], session.words);
    bool offersAi = showsAiFeature(AiFeature.statementScan);
    dynamic choice = await openBottomSheet(
      context,
      fullSnap: true,
      StatementProblemSheet<_LayoutChoice>(
        title: "statement-unknown-layout-title".tr(),
        subtitle: attempt.file.name,
        description: [
          (offersAi ? "statement-unknown-layout-description" : "statement-unknown-layout-description-no-ai").tr(),
          if (others.isNotEmpty)
            "${"dates-in-another-language".tr()}: ${others.map(languageDisplayFilter).join(", ")}",
        ].join("\n\n"),
        actions: [
          if (offersAi)
            StatementProblemAction(
              _LayoutChoice.askAi,
              "ask-gemini".tr(),
              primary: true,
              keyName: "statement-ask-gemini",
            ),
          StatementProblemAction(
            _LayoutChoice.languages,
            "recognized-languages".tr(),
            keyName: "statement-recognized-languages",
          ),
          StatementProblemAction(
            _LayoutChoice.sendToDevelopers,
            "diagnostics-send-to-developers".tr(),
            primary: !offersAi,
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
      case _LayoutChoice.languages:
        List<String>? picked = await pickRecognizedLanguages(context, suggested: others);
        if (!context.mounted) return null;
        if (picked != null) session = _newSession(context, attempt);
      case _LayoutChoice.sendToDevelopers:
        await sendStatementToDevelopers(context, attempt);
        if (!context.mounted) return null;
      case _LayoutChoice.askAi:
        StatementLayoutResult? result = await _askAi(
          context,
          attempt,
          session,
        );
        if (result != null) return result;
        if (!context.mounted) return null;
    }
  }
}

StatementTemplateSession _newSession(BuildContext context, StatementReadAttempt attempt) =>
    StatementTemplateSession(
      attempt.text!,
      decimals: attempt.decimals,
      maskSeed: DateTime.now().microsecondsSinceEpoch,
      words: DateWords.of(recognizedLanguages(context)),
    );

// Asks Gemini for a template in place of the stored one that misread `attempt`, with the Ask AI
// sheet before each request. Returns null when the user stopped or no template passed.
Future<StatementLayoutResult?> askAiForNewLayout(
  BuildContext context,
  StatementReadAttempt attempt,
) => _askAi(context, attempt, _newSession(context, attempt));

const String _maskOption = "mask-digits";

// Asks Gemini for a template, once and then once more after a rejection, with the Ask AI sheet
// before each request. Returns the accepted template, or null when the user stopped, the feature is off
// or no template passed.
Future<StatementLayoutResult?> _askAi(
  BuildContext context,
  StatementReadAttempt attempt,
  StatementTemplateSession session,
) async {
  if (!await checkAiFeature(context, AiFeature.statementScan) || !context.mounted) return null;
  while (true) {
    int number = session.attempts.length + 1;
    Stopwatch watch = Stopwatch();
    AiAnswer<AiResponse>? answer = await askAi(
      context,
      subtitle: session.repairing
          ? "statement-template-second-try".tr()
          : "statement-template-subtitle".tr(),
      askingTitle: "statement-template-asking".tr(),
      askingDescription: "statement-template-asking-description".tr(),
      failedTitle: "statement-template-failed".tr(),
      instructionsSummary: "statement-template-instructions-summary".tr(),
      initialModel: session.lastModel,
      options: [
        AiSendOption(
          key: _maskOption,
          title: "gemini-mask-digits".tr(),
          description: "gemini-mask-digits-description".tr(),
        ),
      ],
      buildRequest: (options, model) => session.buildRequest(
        model: model,
        mask: options[_maskOption] != false,
      ),
      send: (request, cancellation) async {
        session.lastModel = request.model;
        watch
          ..reset()
          ..start();
        try {
          return await sendAi(request, cancellation: cancellation);
        } catch (error) {
          if (!cancellation.isCancelled) {
            attempt.report.add(
              DiagnosticsStage(
                "gemini-request-$number",
                ok: false,
                detail: error.toString(),
                elapsed: watch.elapsed,
              ),
            );
          }
          rethrow;
        }
      },
    );
    if (answer == null || !context.mounted) return null;
    StatementTemplateAttempt evaluated = session.evaluate(answer.value.json);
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
      canUse: session.usable != null,
    );
    if (next == _RejectedChoice.useAnyway) {
      return StatementLayoutResult(
        parse: session.usable!.parse,
        template: session.usable!.template,
      );
    }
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
  required bool canUse,
}) async {
  var (String title, String reason) = switch (attempt.rejection?.kind) {
    StatementTemplateRejectionKind.totalsFailed => (
      "statement-template-rejected-title",
      "statement-template-rejected-totals",
    ),
    StatementTemplateRejectionKind.unchecked => (
      "statement-template-unchecked-title",
      "statement-template-rejected-unchecked",
    ),
    _ => ("statement-template-rejected-title", "statement-template-rejected-other"),
  };
  dynamic choice = await openBottomSheet(
    context,
    fullSnap: true,
    StatementProblemSheet<_RejectedChoice>(
      title: title.tr(),
      description: [
        reason.tr(),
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
        if (canUse)
          StatementProblemAction(
            _RejectedChoice.useAnyway,
            "statement-template-use-anyway".tr(),
            primary: !canAskAgain,
            keyName: "statement-template-use-anyway",
          ),
        StatementProblemAction(
          _RejectedChoice.sendToDevelopers,
          "diagnostics-send-to-developers".tr(),
          primary: !canAskAgain && !canUse,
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

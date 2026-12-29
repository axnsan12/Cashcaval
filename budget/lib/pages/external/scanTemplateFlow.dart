import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanDiagnostics.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/external/scan/scanTemplateSession.dart';
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiProviders.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/functions.dart';
import 'package:budget/widgets/askAiSheet.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Asking Gemini for a scan template from the scan preview or a recorded scan (EA-44, EA-45). Every request goes through
// the Ask AI sheet, which shows the sample rows and has the "See prompt" link, so each call to
// Gemini, the repair round included, starts with the user's tap on Send.

const String _maskOption = "mask-digits";
const String _structureOption = "include-structure";

// What came of asking.
class ScanTemplateResult {
  const ScanTemplateResult({required this.session, this.template, this.cancelled = false, this.error});

  final ScanTemplateSession session;
  // The template that passed the self-check, null otherwise.
  final ScanTemplate? template;
  // The user closed a sheet or a prompt on the way.
  final bool cancelled;
  // The error of the last request, when the user closed the sheet after it.
  final String? error;

  bool get failed => template == null && !cancelled;
  // The latest template that the model wrote, also one that failed the self-check.
  ScanTemplate? get drafted => template ?? session.drafted;
}

// What a request asks about: the sample rows of the screen of a scan that parsed worst, and that screen.
class ScanTemplateQuestion {
  const ScanTemplateQuestion({required this.samples, this.structure});

  final List<List<String>> samples;
  final ScanSnapshot? structure;
}

// Returns the question about a scan with these `readings` of its `snapshots`. Returns null, and says so in a
// snackbar, when the scan has no unread rows to ask about.
ScanTemplateQuestion? scanTemplateQuestion(List<ScreenReading> readings, List<ScanSnapshot> snapshots) {
  List<List<String>> samples = pickScanSamples(readings);
  if (samples.isEmpty) {
    openSnackbar(SnackbarMessage(title: "scan-template-no-samples".tr(), icon: Icons.info_outline));
    return null;
  }
  int? screen = pickWorstScanScreen(readings)?.sequence;
  return ScanTemplateQuestion(
    samples: samples,
    structure: snapshots.where((s) => s.sequence == screen).firstOrNull,
  );
}

// Asks the user and Gemini for a template for the samples of `question`, once and, when the self-check finds
// disagreements and the user agrees, once more. Records each attempt in the session `sessionId` of
// `store` when both are given. Returns null when the user cancels the first sheet.
Future<ScanTemplateResult?> askAiForScanTemplate(
  BuildContext context, {
  required ScanTemplateQuestion question,
  required ScanContext scanContext,
  required String accountCurrency,
  required int seed,
  ScanDiagnosticsStore? store,
  String? sessionId,
}) async {
  ScanSnapshot? structure = question.structure;
  ScanTemplateSession? session;
  bool mask = true;
  bool withStructure = structure != null;
  // The model of the last request, which the repair starts from.
  String? lastModel;
  while (context.mounted) {
    bool repairing = session?.canRepair == true;
    ScanTemplateSession build(bool masked, bool structured) => repairing
        ? session!
        : ScanTemplateSession(
            samples: question.samples,
            context: scanContext,
            accountCurrency: accountCurrency,
            maskSeed: seed,
            mask: masked,
            structure: structured ? structure : null,
          );
    bool chosenMask = mask;
    bool chosenStructure = withStructure;
    Object? failure;
    AiAnswer<AiResponse>? answer = await askAi(
      context,
      subtitle: repairing ? "scan-template-repair".tr() : "scan-template-ask".tr(),
      askingTitle: "scan-template-asking".tr(),
      askingDescription: "scan-template-asking-description".tr(),
      failedTitle: "scan-template-error".tr(),
      instructionsSummary: "scan-template-instructions-summary".tr(),
      initialModel: lastModel,
      options: repairing
          ? const []
          : [
              AiSendOption(
                key: _maskOption,
                title: "scan-template-mask".tr(),
                description: "scan-template-mask-description".tr(),
              ),
              if (structure != null)
                AiSendOption(
                  key: _structureOption,
                  title: "scan-template-structure".tr(),
                  description: "scan-template-structure-description".tr(),
                ),
            ],
      detailsBuilder: (context, request) => _SampleRows(request: request),
      buildRequest: (options, model) {
        chosenMask = options[_maskOption] ?? mask;
        chosenStructure = options[_structureOption] ?? withStructure;
        return build(chosenMask, chosenStructure).buildRequest(
          model: model,
          labels: [
            "scan-template-sample-label".tr(),
            "scan-template-rules-label".tr(),
            "scan-template-structure-label".tr(),
            "scan-template-previous-label".tr(),
            "scan-template-wrong-label".tr(),
          ],
        );
      },
      send: (request, cancellation) async {
        lastModel = request.model;
        ScanTemplateSession asked = build(chosenMask, chosenStructure);
        try {
          return await sendAi(request, cancellation: cancellation);
        } catch (error) {
          if (!cancellation.isCancelled) {
            failure = error;
            await _record(store, sessionId, asked, error: error);
          }
          rethrow;
        }
      },
    );
    mask = chosenMask;
    withStructure = chosenStructure;
    if (answer == null || !context.mounted) {
      if (session == null && failure == null) return null;
      return ScanTemplateResult(
        session: session ?? build(mask, withStructure),
        cancelled: true,
        error: failure?.toString(),
      );
    }
    session = build(mask, withStructure);
    ScanTemplateAttempt attempt = session.evaluate(answer.value.json);
    await _record(store, sessionId, session, attempt: attempt);
    if (attempt.accepted) return ScanTemplateResult(session: session, template: attempt.template);
    if (!session.canRepair || !context.mounted) return ScanTemplateResult(session: session);
    bool again = await _askToRepair(context, attempt);
    if (!again) return ScanTemplateResult(session: session);
  }
  return session == null ? null : ScanTemplateResult(session: session, cancelled: true);
}

Future<void> _record(
  ScanDiagnosticsStore? store,
  String? sessionId,
  ScanTemplateSession session, {
  ScanTemplateAttempt? attempt,
  Object? error,
}) async {
  if (store == null || sessionId == null) return;
  if (attempt != null) {
    ScanTemplateRejection? rejection = attempt.rejection;
    await store.appendEvent(
      sessionId,
      "gemini",
      {
        "attempt": attempt.number,
        "passed": attempt.accepted,
        "masked": session.mask,
        if (rejection != null) "rejection": rejection.toJson(),
        "answer": attempt.answer,
        if (attempt.template != null) "template": attempt.template!.toJson(),
      },
      templateFailed: !attempt.accepted && !session.canRepair,
    );
  } else {
    await store.appendEvent(
      sessionId,
      "gemini",
      {"attempt": session.attempts.length + 1, "passed": false, "problem": error.toString()},
    );
  }
}

Future<bool> _askToRepair(BuildContext context, ScanTemplateAttempt attempt) async {
  ScanTemplateRejection rejection = attempt.rejection!;
  String description = rejection.kind == ScanTemplateRejectionKind.disagrees
      ? "scan-template-repair-disagrees".tr(args: [rejection.disagreements.length.toString()])
      : "scan-template-repair-format".tr();
  bool again = false;
  await openPopup(
    context,
    icon: Icons.rule_outlined,
    title: "scan-template-repair-title".tr(),
    description: description,
    onSubmitLabel: "scan-template-repair-button".tr(),
    onSubmit: () {
      again = true;
      popRoute(context);
    },
    onCancelLabel: "cancel".tr(),
    onCancel: () => popRoute(context),
  );
  return again;
}

// The sample rows of a request as text, one per line, as they are sent.
class _SampleRows extends StatelessWidget {
  const _SampleRows({required this.request});

  final AiRequest request;

  @override
  Widget build(BuildContext context) {
    List<String> lines = request.data.first.split("\n");
    return Padding(
      key: const ValueKey("scan-template-sample-rows"),
      padding: const EdgeInsetsDirectional.only(top: 10),
      child: Container(
        padding: const EdgeInsetsDirectional.all(10),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.secondaryContainer.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (String line in lines) TextFont(text: line, fontSize: 12.5, maxLines: 3),
          ],
        ),
      ),
    );
  }
}

import 'package:budget/pages/geminiSettingsPage.dart';
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanDiagnostics.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/external/scan/scanTemplateSession.dart';
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/gemini/geminiSettings.dart';
import 'package:budget/functions.dart';
import 'package:budget/widgets/askGeminiSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Asking Gemini for a scan template from the scan preview (EA-44, EA-45). Every request goes through
// the Ask Gemini sheet, which shows the sample rows and has the "See prompt" link, so each call to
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
  // The error that stopped the asking, for the diagnostics.
  final String? error;

  bool get failed => template == null && !cancelled;
}

// Asks the user and Gemini for a template for `samples`, once and, when the self-check finds
// disagreements and the user agrees, once more. Records each attempt in the session `sessionId` of
// `store` when both are given. Returns null when the user cancels the first sheet.
Future<ScanTemplateResult?> askGeminiForScanTemplate(
  BuildContext context, {
  required List<List<String>> samples,
  required ScanContext scanContext,
  required String accountCurrency,
  required int seed,
  ScanSnapshot? structure,
  ScanDiagnosticsStore? store,
  String? sessionId,
}) async {
  ScanTemplateSession? session;
  bool mask = true;
  bool withStructure = structure != null;
  while (context.mounted) {
    bool repairing = session?.canRepair == true;
    ScanTemplateSession build(bool masked, bool structured) => repairing
        ? session!
        : ScanTemplateSession(
            samples: samples,
            context: scanContext,
            accountCurrency: accountCurrency,
            maskSeed: seed,
            mask: masked,
            structure: structured ? structure : null,
          );
    bool chosenMask = mask;
    bool chosenStructure = withStructure;
    GeminiRequest? request = await confirmGeminiRequest(
      context,
      subtitle: repairing ? "scan-template-repair".tr() : "scan-template-ask".tr(),
      instructionsSummary: "scan-template-instructions-summary".tr(),
      options: repairing
          ? const []
          : [
              GeminiSendOption(
                key: _maskOption,
                title: "scan-template-mask".tr(),
                description: "scan-template-mask-description".tr(),
              ),
              if (structure != null)
                GeminiSendOption(
                  key: _structureOption,
                  title: "scan-template-structure".tr(),
                  description: "scan-template-structure-description".tr(),
                ),
            ],
      detailsBuilder: (context, request) => _SampleRows(request: request),
      buildRequest: (options) {
        chosenMask = options[_maskOption] ?? mask;
        chosenStructure = options[_structureOption] ?? withStructure;
        return build(chosenMask, chosenStructure).buildRequest(
          model: currentGeminiModel(),
          labels: [
            "scan-template-sample-label".tr(),
            "scan-template-structure-label".tr(),
            "scan-template-previous-label".tr(),
            "scan-template-wrong-label".tr(),
          ],
        );
      },
    );
    if (request == null) {
      return session == null
          ? null
          : ScanTemplateResult(session: session, cancelled: true);
    }
    mask = chosenMask;
    withStructure = chosenStructure;
    session = build(mask, withStructure);
    if (!context.mounted) return ScanTemplateResult(session: session, cancelled: true);

    Object? failure;
    dynamic answered = await openLoadingPopupTryCatch(
      () async => (await geminiClient.send(request)).json,
      context: context,
      onError: (e) => failure = e,
    );
    if (failure != null) {
      await _record(store, sessionId, session, error: failure);
      if (context.mounted) await _showError(context, failure!, request);
      return ScanTemplateResult(session: session, error: failure.toString());
    }
    ScanTemplateAttempt attempt = session.evaluate(answered);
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

Future<void> _showError(BuildContext context, Object error, GeminiRequest request) {
  bool settings = error is GeminiException && error.fixInSettings;
  return openPopup(
    context,
    icon: Icons.error_outline,
    title: "scan-template-error".tr(),
    description: error is GeminiException ? error.message(model: request.model) : error.toString(),
    onSubmitLabel: settings ? "open-gemini-settings".tr() : "ok".tr(),
    onSubmit: () {
      popRoute(context);
      if (settings) pushRoute(context, GeminiSettingsPage());
    },
    onCancelLabel: settings ? "cancel".tr() : null,
    onCancel: settings ? () => popRoute(context) : null,
  );
}

// The sample rows of a request as text, one per line, as they are sent.
class _SampleRows extends StatelessWidget {
  const _SampleRows({required this.request});

  final GeminiRequest request;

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

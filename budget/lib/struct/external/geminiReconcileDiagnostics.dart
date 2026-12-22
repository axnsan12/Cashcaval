import 'dart:convert';

import 'package:budget/struct/diagnostics/diagnosticsBundle.dart';
import 'package:budget/struct/external/geminiReconcile.dart';
import 'package:budget/struct/external/statementDiagnostics.dart' show currentDiagnosticsEnvironment;
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';

// The diagnostics of a reconciliation request (docs/diagnostics.md, docs/features/external-accounts.md
// §7.8). An attempt keeps what was sent to Gemini and what came back, so that a request whose answer
// fails the checks again and again can be sent to the developers. The bundle is built only for the
// confirmation sheet and sent only when the user confirms.
//
// An attempt lives in memory, for the latest request of each account. It is never written to disk,
// and it holds no key: the request is the text that the Ask Gemini sheet showed, with people's names and
// long numbers hidden unless the user turned that off.

// One request to Gemini, with its answer or its failure.
class ReconcileAttempt {
  ReconcileAttempt({
    required this.request,
    required this.bankRows,
    required this.cashcavalRows,
    required this.otherRows,
    required this.hadDifference,
    this.hidden = true,
    required this.at,
    this.answerText,
    this.outcome,
    this.error,
  });

  final GeminiRequest request;
  final int bankRows;
  final int cashcavalRows;
  final int otherRows;
  // Whether the request carried a balance difference to explain. The amount is in the request text.
  final bool hadDifference;
  // Whether the request hid people's names and long numbers. The user can turn that off.
  final bool hidden;
  final DateTime at;
  // The answer as Gemini returned it. Null when no answer came.
  final String? answerText;
  // What the checks made of the answer. Null when the call or the reading of the answer failed.
  final ReconcileOutcome? outcome;
  // The failure of the call or of the reading of the answer.
  final Object? error;

  // Whether this attempt is worth sending: the call failed on the answer's shape, or the checks
  // dropped suggestions.
  bool get hasProblem {
    Object? e = error;
    if (e is GeminiException) return e.kind == GeminiErrorKind.malformedAnswer;
    if (e != null) return false;
    return (outcome?.dropped ?? 0) > 0;
  }
}

// The latest attempt of each account.
class ReconcileAttempts {
  final Map<String, ReconcileAttempt> _latest = {};

  ReconcileAttempt? of(String accountPk) => _latest[accountPk];

  void record(String accountPk, ReconcileAttempt attempt) => _latest[accountPk] = attempt;

  void forget(String accountPk) => _latest.remove(accountPk);
}

ReconcileAttempts reconcileAttempts = ReconcileAttempts();

// The text of `request` as it was sent: the instructions, then each data part.
String reconcileRequestText(GeminiRequest request) => [request.instructions, ...request.data].join("\n\n");

// Builds the bundle of `attempt`: a report with the counts and the outcome of each check, the request
// as sent, and the answer as received.
DiagnosticsBundle buildReconcileDiagnostics(ReconcileAttempt attempt, {DiagnosticsEnvironment? environment}) {
  DiagnosticsReport report = DiagnosticsReport(
    kind: "reconcile",
    environment: environment ?? currentDiagnosticsEnvironment(),
    createdAt: attempt.at,
  );
  report.facts["model"] = attempt.request.model;
  report.facts["bankRows"] = attempt.bankRows;
  report.facts["cashcavalRows"] = attempt.cashcavalRows;
  report.facts["otherRows"] = attempt.otherRows;
  report.facts["hadDifference"] = attempt.hadDifference;
  report.facts["hidden"] = attempt.hidden;
  report.add(DiagnosticsStage("request", ok: true, data: {"characters": reconcileRequestText(attempt.request).length}));
  Object? error = attempt.error;
  if (error != null) {
    report.add(DiagnosticsStage(
      "answer",
      ok: false,
      detail: error is GeminiException ? error.kind.name : error.runtimeType.toString(),
      data: {if (error is GeminiException && error.detail != null) "detail": error.detail},
    ));
  } else {
    report.add(DiagnosticsStage("answer", ok: true, data: {"characters": attempt.answerText?.length ?? 0}));
    ReconcileOutcome? outcome = attempt.outcome;
    if (outcome != null) {
      report.add(DiagnosticsStage(
        "checks",
        ok: outcome.dropped == 0,
        detail: outcome.dropped == 0 ? null : "${outcome.dropped} suggestions failed a check.",
        data: {
          "kept": outcome.suggestions.length,
          "dropped": outcome.dropped,
          "repeated": outcome.repeated,
          "summary": outcome.summary != null,
        },
      ));
    }
  }
  String? answer = attempt.answerText;
  return DiagnosticsBundle(
    kind: "reconcile",
    environment: report.environment,
    report: report,
    reportDescription: "diagnostics-file-reconcile-report",
    files: [
      DiagnosticsFile.text(
        name: "request.txt",
        text: reconcileRequestText(attempt.request),
        description: attempt.hidden
            ? "diagnostics-file-reconcile-request"
            : "diagnostics-file-reconcile-request-shown",
      ),
      if (answer != null)
        DiagnosticsFile.text(
          name: "answer.json",
          text: _pretty(answer),
          description: "diagnostics-file-reconcile-answer",
        ),
    ],
  );
}

String _pretty(String answer) {
  try {
    return const JsonEncoder.withIndent("  ").convert(jsonDecode(answer));
  } catch (_) {
    return answer;
  }
}

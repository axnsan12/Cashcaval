import 'dart:convert';
import 'dart:io' show Platform;

import 'package:budget/struct/diagnostics/diagnosticsBundle.dart';
import 'package:budget/struct/settings.dart';
import 'package:flutter/foundation.dart';

// The diagnostics bundle of one scan session (docs/diagnostics.md). It holds the session as the
// store keeps it: the raw accessibility snapshots, the classifier's decisions, the aligner's
// decisions, the template results and the Gemini attempts. Those snapshots hold what the bank's app
// showed, so the bundle is built for the confirmation sheet and leaves the phone only when the user
// confirms there.

const String scanBundleKind = "scan";
const String scanSessionFileName = "scan-session.json";

DiagnosticsEnvironment scanDiagnosticsEnvironment() => DiagnosticsEnvironment(
      appVersion: packageInfoGlobal?.version ?? "unknown",
      buildNumber: packageInfoGlobal?.buildNumber ?? "0",
      platform: kIsWeb ? "web" : Platform.operatingSystem,
    );

// Builds the bundle for a stored `session`. The report names the app and its version, the verdict
// and the counts, so the developers see what failed before they open the session file.
DiagnosticsBundle scanDiagnosticsBundle(Map<String, Object?> session, {DiagnosticsEnvironment? environment}) {
  DiagnosticsEnvironment env = environment ?? scanDiagnosticsEnvironment();
  DiagnosticsReport report = DiagnosticsReport(kind: scanBundleKind, environment: env);
  Map summary = (session["summary"] as Map?) ?? const {};
  report.facts
    ..["package"] = session["package"]
    ..["appVersion"] = session["appVersion"]
    ..["cashcavalVersion"] = session["cashcavalVersion"]
    ..["verdict"] = session["verdict"]
    ..["flagged"] = session["flagged"] == true
    ..["usedTemplate"] = session["usedTemplate"] == true
    ..["rows"] = summary["rows"]
    ..["rejected"] = summary["rejected"]
    ..["snapshots"] = summary["snapshots"]
    ..["gaps"] = summary["gaps"];
  report.add(DiagnosticsStage(
    "scan",
    ok: session["verdict"] == "ok",
    detail: session["verdict"] as String?,
    data: {
      "rows": summary["rows"],
      "rejected": summary["rejected"],
      "transactionScreens": summary["transactionScreens"],
      "otherScreens": summary["otherScreens"],
    },
  ));
  for (Object? event in (session["events"] as List?) ?? const []) {
    if (event is! Map || event["type"] != "gemini") continue;
    Map data = (event["data"] as Map?) ?? const {};
    report.add(DiagnosticsStage(
      "gemini-attempt-${data["attempt"]}",
      ok: data["passed"] == true,
      detail: (data["problem"] ?? (data["rejection"] as Map?)?["kind"]) as String?,
    ));
  }
  return DiagnosticsBundle(
    kind: scanBundleKind,
    environment: env,
    report: report,
    files: [
      DiagnosticsFile.text(
        name: scanSessionFileName,
        text: jsonEncode(session),
        description: "diagnostics-file-scan-session",
      ),
    ],
  );
}

// Returns the session as plain, indented JSON for the user's own inspection.
String scanSessionPlainJson(Map<String, Object?> session) => const JsonEncoder.withIndent("  ").convert(session);

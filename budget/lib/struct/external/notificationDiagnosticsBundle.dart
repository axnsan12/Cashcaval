import 'dart:convert';

import 'package:budget/struct/diagnostics/diagnosticsBundle.dart';
import 'package:budget/struct/external/statementDiagnostics.dart' show currentDiagnosticsEnvironment;

// The diagnostics bundle of this phone's notification sources (docs/diagnostics.md). It holds the
// report that notificationDiagnosticsReport builds, with the full text of the notifications, so it is
// built for the confirmation sheet and leaves the phone only when the user confirms there.

const String notificationsBundleKind = "notifications";
const String notificationsFileName = "notifications.json";

// Builds the bundle for `log`, the report of the notification sources. The bundle's own report holds
// only the counts, so the developers see the size of the problem before they open the log.
DiagnosticsBundle notificationDiagnosticsBundle(
  Map<String, Object?> log, {
  DiagnosticsEnvironment? environment,
}) {
  DiagnosticsEnvironment env = environment ?? currentDiagnosticsEnvironment();
  DiagnosticsReport report = DiagnosticsReport(kind: notificationsBundleKind, environment: env);
  for (MapEntry<String, Object?> part in log.entries) {
    if (part.value case List items) report.facts[part.key] = items.length;
  }
  return DiagnosticsBundle(
    kind: notificationsBundleKind,
    environment: env,
    report: report,
    reportDescription: "diagnostics-file-notifications-report",
    files: [
      DiagnosticsFile.text(
        name: notificationsFileName,
        text: jsonEncode(log),
        description: "diagnostics-file-notifications",
      ),
    ],
  );
}

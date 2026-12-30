import 'dart:io';

import 'package:budget/struct/ai/aiErrorLog.dart' show aiErrorsFileName;
import 'package:budget/struct/ai/categoryRequestStore.dart' show categoryRequestsFileName;
import 'package:budget/struct/external/notificationFailures.dart';
import 'package:flutter_test/flutter_test.dart';

// The recordings of bank screens, the notifications that the app keeps and Gemini's suggestions stay on the
// phone, so Android's own backup and its phone-to-phone transfer leave them out
// (docs/features/external-accounts.md §5.4, §6.6).

const String _main = "android/app/src/main";
const List<(String, String)> _private = [
  ("file", "scan_diagnostics/"),
  ("file", "diagnostics/"),
  ("file", "externalGeminiSuggestions.json"),
  ("file", categoryRequestsFileName),
  ("file", aiErrorsFileName),
  ("file", NotificationFailuresFile.fileName),
  ("sharedpref", "CashcavalNotificationQueue.xml"),
];

String _section(String xml, String tag) => RegExp("<$tag>(.*?)</$tag>", dotAll: true).firstMatch(xml)![1]!;

void main() {
  test("the manifest names both sets of backup rules", () {
    String manifest = File("$_main/AndroidManifest.xml").readAsStringSync();
    expect(manifest, contains('android:dataExtractionRules="@xml/data_extraction_rules"'));
    expect(manifest, contains('android:fullBackupContent="@xml/backup_rules"'));
  });

  test("the diagnostics, the notifications and Gemini's suggestions are excluded everywhere, and nothing is limited to a list", () {
    String rules = File("$_main/res/xml/data_extraction_rules.xml").readAsStringSync();
    String older = File("$_main/res/xml/backup_rules.xml").readAsStringSync();
    for (String section in [
      _section(rules, "cloud-backup"),
      _section(rules, "device-transfer"),
      _section(older, "full-backup-content"),
    ]) {
      for (var (String domain, String path) in _private) {
        expect(section, contains('<exclude domain="$domain" path="$path" />'));
      }
      expect(section, isNot(contains("<include")));
    }
  });

  test("the rules name the paths that the code writes to", () {
    expect(File("lib/struct/external/scan/scanDiagnostics.dart").readAsStringSync(),
        contains(r'"${support.path}/scan_diagnostics"'));
    expect(File("lib/struct/external/notificationDiagnostics.dart").readAsStringSync(),
        contains(r'getApplicationSupportDirectory()).path}/diagnostics"'));
    expect(File("lib/struct/external/aiSuggestionStore.dart").readAsStringSync(),
        contains('this.fileName = "externalGeminiSuggestions.json"'));
    for (String store in ["aiSuggestionStore", "notificationFailures"]) {
      expect(File("lib/struct/external/$store.dart").readAsStringSync(),
          contains(r'getApplicationSupportDirectory()).path}/$fileName"'));
    }
    String store = File("$_main/kotlin/me/cvjd/cashcaval/NotificationStore.kt").readAsStringSync();
    // Android leaves this folder out by itself.
    expect(store, contains('File(app.noBackupFilesDir, "notifications")'));
    // The file of versions up to 7.3.0, until the app has moved it there.
    expect(store, contains('const val PREFS = "CashcavalNotificationQueue"'));
  });
}

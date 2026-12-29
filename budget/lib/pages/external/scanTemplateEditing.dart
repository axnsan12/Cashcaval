import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/scanTemplateEditorPage.dart';
import 'package:budget/pages/external/scanTemplateFlow.dart';
import 'package:budget/struct/ai/aiSettings.dart' show AiFeature;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/dateFormats.dart';
import 'package:budget/struct/dateWords.dart';
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanDiagnostics.dart';
import 'package:budget/struct/external/scan/scanRun.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/external/scan/scanSource.dart';
import 'package:budget/struct/external/scan/scanTemplateSession.dart' show scanTemplateAttempts, scanTemplateOfAttempt;
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:budget/struct/recognizedLanguages.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/aiFeatureGate.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/recognizedLanguagesSetting.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Editing the template of a scan source on its saved scans (docs/features/external-accounts.md §5.4), from
// the source's page and from a recording on the diagnostics page, where AI can write it too.

// Returns what a reader needs to know to read a scan of `account` that runs today.
ScanContext scanContextOfAccount(BuildContext context, ExternalAccount account) => ScanContext(
      today: DateTime.now(),
      words: DateWords.of(recognizedLanguages(context)),
      dayFirst: prefersDayFirst(appStateSettings, context.locale.toString()),
      accountCurrency: account.currency.toLowerCase(),
    );

// What the editor and AI work on: a source as it is stored now, and a saved scan of its app.
class _SourceScan {
  const _SourceScan({
    required this.source,
    this.stored,
    this.sessions = const [],
    this.session,
    this.snapshots,
    this.attempts = const [],
  });

  final ExternalSource source;
  final StoredScanTemplate? stored;
  // The saved scans of the app, and the one to read.
  final List<ScanSessionMeta> sessions;
  final ScanSessionMeta? session;
  // The screens of `session`. Null when its recording can't be read.
  final List<ScanSnapshot>? snapshots;
  // AI's attempts at a template that the recording holds, the oldest first.
  final List<Map> attempts;
}

// Loads the saved scan `sessionId` for `source`, or the latest one of its app when that is null or gone.
// Returns null when the source is gone.
Future<_SourceScan?> _loadSourceScan(
  ExternalSource source, {
  required ScanDiagnosticsStore store,
  String? sessionId,
}) async {
  ExternalAccountsDao dao = database.externalAccountsDao;
  ExternalSource? current = await dao.getSource(source.externalSourcePk);
  if (current == null) return null;
  String? package = ScanSourceConfig.of(dao.configOf(current)).package;
  StoredScanTemplate? stored = await scanTemplateOfSource(database, current);
  List<ScanSessionMeta> sessions = [
    for (ScanSessionMeta s in await store.list())
      if (s.package == package) s,
  ];
  ScanSessionMeta? session = sessions.where((s) => s.id == sessionId).firstOrNull ?? sessions.firstOrNull;
  Map<String, Object?>? recorded = session == null ? null : await store.read(session.id);
  return _SourceScan(
    source: current,
    stored: stored,
    sessions: sessions,
    session: session,
    snapshots: session == null
        ? const []
        : recorded == null
            ? null
            : scanSnapshotsOfSession(recorded),
    attempts: recorded == null ? const [] : scanTemplateAttempts(recorded),
  );
}

// Opens the template editor for `source` on the saved scan `sessionId`, or on the latest one of its app when
// that is null. A source without a template starts from the latest one that AI wrote for that scan, also one
// that failed the check. A saved template becomes the one the source reads with, stored for the app version of the
// newest scan it was tried on.
Future<void> editScanTemplateOfSource(
  BuildContext context, {
  required ExternalAccount account,
  required ExternalSource source,
  required ScanDiagnosticsStore store,
  String? sessionId,
}) async {
  _SourceScan? scan = await _loadSourceScan(source, store: store, sessionId: sessionId);
  if (scan == null || !context.mounted) return;
  Map? attempt = scan.stored != null
      ? null
      : scan.attempts.where((attempt) => scanTemplateOfAttempt(attempt) != null).lastOrNull;
  await _editTemplate(
    context,
    account: account,
    scan: scan,
    store: store,
    fromAi: attempt == null ? null : scanTemplateOfAttempt(attempt),
    passed: attempt?["passed"] == true,
  );
}

// Asks AI for a template of `source` for the rows of the saved scan `sessionId` that the source leaves unread
// today, and opens the answer in the editor. Nothing is stored until the user saves it there.
Future<void> askAiForTemplateOfSource(
  BuildContext context, {
  required ExternalAccount account,
  required ExternalSource source,
  required ScanDiagnosticsStore store,
  required String sessionId,
}) async {
  if (!await checkAiFeature(context, AiFeature.appScan)) return;
  _SourceScan? scan = await _loadSourceScan(source, store: store, sessionId: sessionId);
  if (scan == null || !context.mounted) return;
  ScanSessionMeta? session = scan.session;
  List<ScanSnapshot>? snapshots = scan.snapshots;
  if (session == null || session.id != sessionId || snapshots == null) {
    openSnackbar(SnackbarMessage(title: "scan-diagnostics-unreadable".tr(), icon: Icons.warning_outlined));
    return;
  }
  // "Today" on the screens is the day of the scan.
  ScanContext scanContext = scanContextOfAccount(context, account).on(session.startedAt);
  ScanReadback read = readScanDetailed(snapshots, scanContext, scan.stored?.template);
  // A template can't read a date in a language that isn't on, so the languages come first.
  List<String> languages = read.outcome.dateLanguages;
  if (languages.isNotEmpty) {
    openSnackbar(SnackbarMessage(
      title: "dates-in-another-language".tr(),
      description: languages.map(languageDisplayFilter).join(", "),
      icon: Icons.translate_rounded,
      onTap: () {
        if (context.mounted) pickRecognizedLanguages(context, suggested: languages);
      },
    ));
    return;
  }
  ScanTemplateQuestion? question = scanTemplateQuestion(read.readings, snapshots);
  if (question == null) return;
  ScanTemplateResult? asked = await askAiForScanTemplate(
    context,
    question: question,
    scanContext: scanContext,
    accountCurrency: account.currency,
    seed: session.id.hashCode,
    store: store,
    sessionId: session.id,
  );
  if (asked == null || !context.mounted) return;
  if (asked.drafted == null) {
    if (asked.failed) {
      openSnackbar(SnackbarMessage(title: "scan-template-failed-title".tr(), icon: Icons.warning_outlined));
    }
    return;
  }
  await _editTemplate(
    context,
    account: account,
    scan: scan,
    store: store,
    fromAi: asked.drafted,
    passed: asked.template != null,
    samples: asked.session.samples,
  );
}

// Opens a template that AI wrote earlier for the saved scan `sessionId` in the editor, for `source`.
Future<void> editAiTemplateOfSource(
  BuildContext context, {
  required ExternalAccount account,
  required ExternalSource source,
  required ScanDiagnosticsStore store,
  required String sessionId,
  required ScanTemplate template,
  required bool passed,
}) async {
  _SourceScan? scan = await _loadSourceScan(source, store: store, sessionId: sessionId);
  if (scan == null || !context.mounted) return;
  await _editTemplate(context, account: account, scan: scan, store: store, fromAi: template, passed: passed);
}

// Opens the editor with the source's template, or with `fromAi`, and stores what the user saves. `passed` is
// whether the template from AI passed the self-check, and `samples` are the rows it was checked on.
Future<void> _editTemplate(
  BuildContext context, {
  required ExternalAccount account,
  required _SourceScan scan,
  required ScanDiagnosticsStore store,
  ScanTemplate? fromAi,
  bool passed = false,
  List<List<String>> samples = const [],
}) async {
  StoredScanTemplate? stored = scan.stored;
  EditedScanTemplate? edited = await openScanTemplateEditor(
    context,
    scanContext: scanContextOfAccount(context, account),
    snapshots: scan.snapshots,
    session: scan.session,
    sessions: scan.sessions,
    store: store,
    template: fromAi ?? stored?.template,
    drafted: fromAi == null ? null : DraftedScanTemplate(passed: passed, replacesSaved: stored != null),
    // Beside a template from AI, the button would remove the saved one, which isn't on the page.
    onRemove: stored == null || fromAi != null ? null : () => removeScanTemplate(database, scan.source),
  );
  if (edited == null) return;
  // A template that the user saves as AI wrote it stays one from AI, with the rows it was checked on.
  bool unchanged = fromAi != null && !edited.changed;
  await useScanTemplate(
    database,
    scan.source,
    template: edited.template,
    appVersion: edited.session?.appVersion ?? stored?.appVersion,
    samples: unchanged ? samples : const [],
    origin: unchanged ? ExternalTemplateOrigin.gemini : ExternalTemplateOrigin.user,
  );
}

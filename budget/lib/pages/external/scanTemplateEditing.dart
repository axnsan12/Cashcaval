import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/scanTemplateEditorPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/dateFormats.dart';
import 'package:budget/struct/dateWords.dart';
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanDiagnostics.dart';
import 'package:budget/struct/external/scan/scanSource.dart';
import 'package:budget/struct/recognizedLanguages.dart';
import 'package:budget/struct/settings.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Editing the template of a scan source on its saved scans (docs/features/external-accounts.md §5.4), from
// the source's page and from a recording on the diagnostics page.

// Returns what a reader needs to know to read a scan of `account` that runs today.
ScanContext scanContextOfAccount(BuildContext context, ExternalAccount account) => ScanContext(
      today: DateTime.now(),
      words: DateWords.of(recognizedLanguages(context)),
      dayFirst: prefersDayFirst(appStateSettings, context.locale.toString()),
      accountCurrency: account.currency.toLowerCase(),
    );

// Opens the template editor for `source` on the saved scan `sessionId`, or on the latest one of its app when
// that is null. A saved template becomes the one the source reads with, stored for the app version of the
// newest scan it was tried on.
Future<void> editScanTemplateOfSource(
  BuildContext context, {
  required ExternalAccount account,
  required ExternalSource source,
  required ScanDiagnosticsStore store,
  String? sessionId,
}) async {
  ExternalAccountsDao dao = database.externalAccountsDao;
  ExternalSource? current = await dao.getSource(source.externalSourcePk);
  if (current == null) return;
  String? package = ScanSourceConfig.of(dao.configOf(current)).package;
  StoredScanTemplate? stored = await scanTemplateOfSource(database, current);
  List<ScanSessionMeta> sessions = [
    for (ScanSessionMeta s in await store.list())
      if (s.package == package) s,
  ];
  ScanSessionMeta? session = sessions.where((s) => s.id == sessionId).firstOrNull ?? sessions.firstOrNull;
  Map<String, Object?>? recorded = session == null ? null : await store.read(session.id);
  if (!context.mounted) return;
  EditedScanTemplate? edited = await openScanTemplateEditor(
    context,
    scanContext: scanContextOfAccount(context, account),
    snapshots: session == null
        ? const []
        : recorded == null
            ? null
            : scanSnapshotsOfSession(recorded),
    session: session,
    sessions: sessions,
    store: store,
    template: stored?.template,
    onRemove: stored == null ? null : () => removeScanTemplate(database, current),
  );
  if (edited == null) return;
  await useScanTemplate(
    database,
    current,
    template: edited.template,
    appVersion: edited.session?.appVersion ?? stored?.appVersion,
    samples: const [],
    origin: ExternalTemplateOrigin.user,
  );
}

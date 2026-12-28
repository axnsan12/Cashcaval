import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/scan/scanRows.dart' show ScanBalance;
import 'package:budget/struct/external/scan/scanSession.dart';
import 'package:budget/struct/external/scan/templateInterpreter.dart';

// The scan source of an external account (docs/features/external-accounts.md §5.4): which app it
// reads, which template that app's rows use, and how a finished scan becomes rows.
//
// A scan source's config: {"package": "<app>", "appLabel": "<name>", "templatePk": "<template>"}.
// Without a template the generic rules read the app's rows. The key is empty after the user removed the
// template.

class ScanSourceConfig {
  const ScanSourceConfig({this.package, this.appLabel, this.templatePk});

  factory ScanSourceConfig.of(Map<String, dynamic> config) => ScanSourceConfig(
        package: config["package"] as String?,
        appLabel: config["appLabel"] as String?,
        templatePk: config["templatePk"] as String?,
      );

  final String? package;
  final String? appLabel;
  final String? templatePk;

  bool get hasApp => package != null && package!.isNotEmpty;
}

// A stored scan template with the app version it was built for.
class StoredScanTemplate {
  const StoredScanTemplate({required this.pk, required this.template, this.appVersion, this.origin});

  final String pk;
  final ScanTemplate template;
  final String? appVersion;
  final ExternalTemplateOrigin? origin;
}

const String _versionKey = "appVersion";

// Returns the definition to store for `template`: its JSON with the app version.
Map<String, Object?> scanTemplateDefinition(ScanTemplate template, {String? appVersion}) => {
      ...template.toJson(),
      if (appVersion != null) _versionKey: appVersion,
    };

// Reads a stored scan template. Returns null when its definition is not a usable scan template.
StoredScanTemplate? storedScanTemplate(ExternalParseTemplate row) {
  try {
    Object? json = jsonDecode(row.definition);
    ScanTemplate? template = ScanTemplate.fromJson(json);
    if (template == null || !template.isValid) return null;
    return StoredScanTemplate(
      pk: row.externalParseTemplatePk,
      template: template,
      appVersion: (json as Map)[_versionKey] as String?,
      origin: row.origin,
    );
  } catch (_) {
    return null;
  }
}

// Returns the template a scan of `source` uses: the one its config names, or the newest stored for the app
// when it never had one of its own. Returns null when there is none, so the generic rules apply. A config that
// names a template which is gone stays without one, because the user removed it here or on another device.
Future<StoredScanTemplate?> scanTemplateOfSource(FinanceDatabase db, ExternalSource source) async {
  Map<String, dynamic> config = db.externalAccountsDao.configOf(source);
  ScanSourceConfig scan = ScanSourceConfig.of(config);
  if (scan.templatePk != null) {
    ExternalParseTemplate? row = await db.externalAccountsDao.getTemplate(scan.templatePk!);
    return row == null ? null : storedScanTemplate(row);
  }
  if (!scan.hasApp) return null;
  for (ExternalParseTemplate row in await db.externalAccountsDao.scanTemplatesOf(scan.package!)) {
    StoredScanTemplate? stored = storedScanTemplate(row);
    if (stored != null) return stored;
  }
  return null;
}

// Returns the scan sources that read `package`, each with its account.
Future<List<(ExternalSource, ExternalAccount)>> scanSourcesOfApp(FinanceDatabase db, String package) async {
  List<(ExternalSource, ExternalAccount)> out = [];
  for (ExternalSource source in await db.externalAccountsDao.sourcesOfKind(ExternalSourceKind.scan)) {
    if (ScanSourceConfig.of(db.externalAccountsDao.configOf(source)).package != package) continue;
    ExternalAccount? account = await db.externalAccountsDao.getAccount(source.externalAccountFk);
    if (account != null) out.add((source, account));
  }
  return out;
}

// Saves a confirmed template for the source's app and makes the source use it, in place of the one its config
// names. Returns its key.
Future<String> useScanTemplate(
  FinanceDatabase db,
  ExternalSource source, {
  required ScanTemplate template,
  required String? appVersion,
  required List<List<String>> samples,
  ExternalTemplateOrigin origin = ExternalTemplateOrigin.gemini,
}) async {
  ExternalAccountsDao dao = db.externalAccountsDao;
  return db.transaction(() async {
    ExternalSource current = await dao.getSource(source.externalSourcePk) ?? source;
    ScanSourceConfig scan = ScanSourceConfig.of(dao.configOf(current));
    ExternalParseTemplate? own = scan.templatePk == null ? null : await dao.getTemplate(scan.templatePk!);
    String pk = await dao.saveScanTemplate(
      templatePk: own?.externalParseTemplatePk,
      name: scan.appLabel ?? scan.package ?? "",
      appPackage: scan.package ?? "",
      definition: scanTemplateDefinition(template, appVersion: appVersion),
      samples: [for (List<String> row in samples) row.join(scanRowSeparator)],
      origin: origin,
    );
    await dao.setSourceConfig(source.externalSourcePk, "templatePk", pk);
    if (scan.hasApp) await _deleteUnusedScanTemplates(db, scan.package!);
    return pk;
  });
}

// Makes the source read with the generic rules until the user saves a template again. The template goes, unless
// another source reads with it.
Future<void> removeScanTemplate(FinanceDatabase db, ExternalSource source) async {
  ExternalAccountsDao dao = db.externalAccountsDao;
  String? package = ScanSourceConfig.of(dao.configOf(source)).package;
  await db.transaction(() async {
    await dao.setSourceConfig(source.externalSourcePk, "templatePk", "");
    if (package != null) await _deleteUnusedScanTemplates(db, package);
  });
}

// Deletes the templates of an app that no source reads with. The user can't reach them.
Future<void> _deleteUnusedScanTemplates(FinanceDatabase db, String package) async {
  ExternalAccountsDao dao = db.externalAccountsDao;
  Set<String?> used = {};
  for (ExternalSource source in await dao.sourcesOfKind(ExternalSourceKind.scan)) {
    ScanSourceConfig scan = ScanSourceConfig.of(dao.configOf(source));
    if (scan.package != package) continue;
    // A named template counts even when this version of the app can't use it.
    used.add(scan.templatePk ?? (await scanTemplateOfSource(db, source))?.pk);
  }
  for (ExternalParseTemplate row in await dao.scanTemplatesOf(package)) {
    if (!used.contains(row.externalParseTemplatePk)) await dao.deleteTemplate(row.externalParseTemplatePk);
  }
}

// Whether the preview offers to ask AI again: more than 20 % of the rows did not parse, and the
// app is not at the version its template was built for.
bool offerScanTemplateRefresh(ScanOutcome outcome, StoredScanTemplate? template, String? appVersion) =>
    template != null &&
    template.appVersion != null &&
    appVersion != null &&
    template.appVersion != appVersion &&
    outcome.unparsedShare > 0.2;

// Whether the preview offers a template from Gemini: more than 20 % of the rows of the transaction
// lists did not parse, or the scan got no row and saw a screen that looks like a list. Such a screen has
// two rows that may be payments, as many as the classifier wants of a transaction list.
bool offerScanTemplate(ScanOutcome outcome) => outcome.transactions.isEmpty
    ? outcome.rejected.isNotEmpty || outcome.unreadListRows >= 2
    : outcome.unparsedShare > 0.2;

// What the preview shows of a finished scan.
class ScanPreview {
  const ScanPreview({
    required this.outcome,
    required this.rows,
    required this.effect,
    this.template,
  });

  final ScanOutcome outcome;
  final List<ParsedRow> rows;
  // What the import does to the account's external transactions, with one entry per row in `rows`.
  final ImportEffect effect;
  final StoredScanTemplate? template;
}

// Returns the import of a scan's `rows`: they replace the source's rows on the days the scan read in full.
ExternalImportRequest _scanRequest(
  ExternalAccount account,
  ExternalSource source,
  ScanOutcome outcome,
  List<ParsedRow> rows,
  StoredScanTemplate? template,
  ImportChoices choices,
) =>
    ExternalImportRequest(
      accountPk: account.externalAccountPk,
      sourcePk: source.externalSourcePk,
      rows: rows,
      periodStart: outcome.firstDay,
      periodEnd: outcome.lastDay,
      readDays: outcome.readDays,
      fullDays: outcome.fullDays,
      shownUntil: outcome.shownUntil,
      parserId: template?.pk ?? scanClassifierVersion,
      choices: choices,
    );

// Builds the preview of a scan for the account, without what the user left out. Nothing is written.
Future<ScanPreview> previewScan(
  FinanceDatabase db, {
  required ExternalAccount account,
  required ExternalSource source,
  required ScanOutcome outcome,
  StoredScanTemplate? template,
  ImportChoices choices = ImportChoices.all,
}) async {
  List<ParsedRow> rows = scanParsedRows(
    outcome,
    accountCurrency: account.currency,
    parserVersion: template?.pk ?? scanClassifierVersion,
  );
  // A scan without rows can't be imported.
  ImportEffect effect = rows.isEmpty
      ? const ImportEffect(rows: [], others: [])
      : await ExternalImporter(db)
          .tryOut(_scanRequest(account, source, outcome, rows, template, choices),
              linkedAfter: () => linkedByMatching(db, account.externalAccountPk));
  return ScanPreview(outcome: outcome, rows: rows, effect: effect, template: template);
}

// Imports a previewed scan: the rows replace the source's rows on the days the scan read in full, and
// are added to the source's rows on the other days. The account's balance that the screens showed is saved as an app-screen
// balance. Matching runs with it, so that no page shows the new rows as unmatched in between.
Future<ExternalImportResult> importScan(
  FinanceDatabase db, {
  required ExternalAccount account,
  required ExternalSource source,
  required ScanPreview preview,
  ImportChoices choices = ImportChoices.all,
  ExternalImporter? importer,
}) {
  ScanOutcome outcome = preview.outcome;
  return db.transaction(() async {
    ExternalImportResult result = await (importer ?? ExternalImporter(db))
        .apply(_scanRequest(account, source, outcome, preview.rows, preview.template, choices));
    ScanBalance? balance = outcome.balance;
    if (balance != null && balance.currency == account.currency.toLowerCase()) {
      await db.externalAccountsDao.saveSourceBalance(
        accountPk: account.externalAccountPk,
        sourcePk: source.externalSourcePk,
        type: ExternalBalanceType.appScreen,
        amount: balance.amount,
        referenceDate: outcome.balanceAt ?? DateTime.now(),
      );
    }
    if (!result.changedNothing) await runMatchingForAccount(db, account.externalAccountPk);
    return result;
  });
}

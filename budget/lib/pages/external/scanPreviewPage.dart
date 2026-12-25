import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalTransactionPage.dart' show externalDateText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/recordBalanceSheet.dart' show openRecordBalanceSheet;
import 'package:budget/pages/external/scanDiagnosticsPage.dart';
import 'package:budget/pages/external/scanTemplateEditorPage.dart';
import 'package:budget/pages/external/scanTemplateFlow.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanDiagnostics.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanRun.dart';
import 'package:budget/struct/external/scan/scanSession.dart';
import 'package:budget/struct/external/scan/scanSource.dart';
import 'package:budget/struct/external/scan/scanTemplateSession.dart' show pickScanSamples, pickWorstScanScreen;
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The scan preview (EA-19): the days the scan covered, the rows it read, what the import replaces and
// the rows that did not parse. It offers a template from Gemini when the shape rules fail (EA-44),
// and a way to send the scan's diagnostics when rows are missing or wrong. Pops true after an import.

// How many rows the preview lists before it says how many more there are.
const int scanPreviewRowLimit = 60;

class ScanPreviewPage extends StatefulWidget {
  const ScanPreviewPage({
    required this.account,
    required this.source,
    required this.result,
    required this.scanContext,
    required this.store,
    this.template,
    this.appVersion,
    this.scanBackTo,
    super.key,
  });

  final ExternalAccount account;
  final ExternalSource source;
  final ScanRunResult result;
  final ScanContext scanContext;
  final ScanDiagnosticsStore store;
  // The template the scan was read with, when the app has one.
  final StoredScanTemplate? template;
  final String? appVersion;
  // The day that the scan had to scroll back to, for the clean slate.
  final DateTime? scanBackTo;

  @override
  State<ScanPreviewPage> createState() => _ScanPreviewPageState();
}

class _ScanPreviewPageState extends State<ScanPreviewPage> {
  late ScanOutcome outcome = widget.result.outcome;
  ScanPreview? preview;
  // A template from Gemini that passed the self-check and that the user has not confirmed yet.
  ScanTemplate? candidate;
  // The sample rows the candidate was checked on, as they were sent.
  List<List<String>> candidateSamples = const [];
  StoredScanTemplate? template;
  // The last asking ended in a template that failed the self-check.
  bool askFailed = false;
  bool busy = false;
  bool imported = false;

  String get sessionId => widget.result.recorder.id;

  @override
  void initState() {
    super.initState();
    template = widget.template;
    loadPreview();
  }

  Future<void> loadPreview() async {
    ScanPreview built = await previewScan(
      database,
      account: widget.account,
      source: widget.source,
      outcome: outcome,
      template: template,
    );
    if (mounted) setState(() => preview = built);
  }

  bool get offerAsk =>
      candidate == null &&
      (offerScanTemplate(outcome) || offerScanTemplateRefresh(outcome, template, widget.appVersion));

  Future<void> askGemini() async {
    if (busy) return;
    List<List<String>> samples = pickScanSamples(widget.result.readings);
    if (samples.isEmpty) {
      openSnackbar(SnackbarMessage(title: "scan-template-no-samples".tr(), icon: Icons.info_outline));
      return;
    }
    setState(() => busy = true);
    int? screen = pickWorstScanScreen(widget.result.readings)?.sequence;
    ScanTemplateResult? asked = await askGeminiForScanTemplate(
      context,
      structure: widget.result.snapshots.where((s) => s.sequence == screen).firstOrNull,
      samples: samples,
      scanContext: widget.scanContext,
      accountCurrency: widget.account.currency,
      seed: sessionId.hashCode,
      store: widget.store,
      sessionId: sessionId,
    );
    if (!mounted) return;
    setState(() => busy = false);
    if (asked == null || asked.cancelled) return;
    if (asked.template == null) {
      setState(() => askFailed = true);
      return;
    }
    ScanOutcome again = readScanAgain(widget.result, widget.scanContext, asked.template!);
    ScanPreview built = await previewScan(
      database,
      account: widget.account,
      source: widget.source,
      outcome: again,
    );
    if (!mounted) return;
    setState(() {
      askFailed = false;
      candidate = asked.template;
      candidateSamples = asked.session.samples;
      outcome = again;
      preview = built;
    });
  }

  // Stores the candidate for the app and version, and reads the preview with it.
  Future<void> confirmTemplate() async {
    ScanTemplate? chosen = candidate;
    if (chosen == null || busy) return;
    setState(() => busy = true);
    String pk = await useScanTemplate(
      database,
      widget.source,
      template: chosen,
      appVersion: widget.appVersion,
      samples: candidateSamples,
    );
    ExternalParseTemplate? row = await database.externalAccountsDao.getTemplate(pk);
    StoredScanTemplate? stored = row == null ? null : storedScanTemplate(row);
    await widget.store.appendEvent(sessionId, "template-confirmed", {"template": pk});
    if (!mounted) return;
    setState(() {
      template = stored;
      candidate = null;
      busy = false;
    });
    await loadPreview();
  }

  // Opens the template editor on this scan's screens. The saved template is stored for the app at
  // once and the scan is read with it.
  Future<void> editTemplate() async {
    if (busy) return;
    List<ScanSessionMeta> sessions = [
      for (ScanSessionMeta s in await widget.store.list())
        if (s.package == widget.result.recorder.package) s,
    ];
    if (!mounted) return;
    EditedScanTemplate? saved = await openScanTemplateEditor(
      context,
      scanContext: widget.scanContext,
      snapshots: widget.result.snapshots,
      session: sessions.where((s) => s.id == sessionId).firstOrNull,
      sessions: sessions,
      store: widget.store,
      template: template?.template,
      saveLabel: "scan-preview-use-template".tr(),
    );
    if (saved == null || !mounted) return;
    ScanTemplate edited = saved.template;
    setState(() => busy = true);
    String pk = await useScanTemplate(
      database,
      widget.source,
      template: edited,
      appVersion: saved.session?.appVersion ?? widget.appVersion,
      samples: const [],
      origin: ExternalTemplateOrigin.user,
    );
    ExternalParseTemplate? row = await database.externalAccountsDao.getTemplate(pk);
    StoredScanTemplate? stored = row == null ? null : storedScanTemplate(row);
    await widget.store.appendEvent(sessionId, "template-written", {"template": pk});
    if (!mounted) return;
    setState(() {
      template = stored;
      candidate = null;
      askFailed = false;
      outcome = readScanAgain(widget.result, widget.scanContext, edited);
      busy = false;
    });
    await loadPreview();
  }

  void discardTemplate() {
    setState(() {
      candidate = null;
      outcome = widget.result.outcome;
    });
    loadPreview();
  }

  Future<void> import() async {
    ScanPreview? ready = preview;
    if (ready == null || busy || candidate != null) return;
    setState(() => busy = true);
    ExternalImportResult result = await importScan(
      database,
      account: widget.account,
      source: widget.source,
      preview: ready,
    );
    if (!mounted) return;
    setState(() {
      busy = false;
      imported = true;
    });
    openSnackbar(SnackbarMessage(
      title: result.changedNothing
          ? "scan-import-nothing-new".tr()
          : "scan-import-done".tr(args: [result.inserted.toString()]),
      icon: Icons.check_circle_outline,
    ));
    popRoute(context, true);
  }

  // Opens the recorded scans. The template can change there, and the scan is then read with the new one.
  Future<void> openDiagnostics() async {
    await pushRoute(context, ScanDiagnosticsPage(store: widget.store, source: widget.source));
    ExternalSource? source = await database.externalAccountsDao.getSource(widget.source.externalSourcePk);
    StoredScanTemplate? stored = source == null ? null : await scanTemplateOfSource(database, source);
    if (!mounted || source == null || stored?.pk == template?.pk) return;
    setState(() {
      template = stored;
      candidate = null;
      askFailed = false;
      outcome = readScanSnapshots(widget.result.snapshots, widget.scanContext, stored?.template);
    });
    await loadPreview();
  }

  // The days between the clean slate and the oldest day of the scan, which it read only in part. Null when the
  // scan reaches back to the clean slate.
  String? get missingDays {
    DateTime? back = widget.scanBackTo;
    DateTime? first = outcome.firstDay;
    if (back == null || first == null || !first.isAfter(back)) return null;
    DateTime from = DateTime(back.year, back.month, back.day + 1);
    return from == first ? externalDateText(first) : formatExternalPeriod(from, first);
  }

  Widget summaryCard(BuildContext context) {
    ScanPreview? ready = preview;
    String period = outcome.firstDay == null
        ? ""
        : formatExternalPeriod(outcome.firstDay!, outcome.lastDay!);
    bool empty = outcome.transactions.isEmpty;
    return ExternalCard(
      key: const ValueKey("scan-preview-summary"),
      borderColor: empty ? Theme.of(context).colorScheme.error : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            text: empty
                ? "scan-preview-no-rows".tr()
                : "scan-preview-rows".tr(args: [outcome.transactions.length.toString(), period]),
            fontSize: 17,
            fontWeight: FontWeight.bold,
            maxLines: 4,
          ),
          if (empty)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 4),
              child: TextFont(
                text: outcome.hidden
                    ? "scan-preview-hidden".tr(args: [widget.source.label])
                    : "scan-preview-no-rows-description".tr(),
                fontSize: 13,
                maxLines: 8,
                textColor: externalSecondaryText(context),
              ),
            ),
          if (ready != null && ready.replacedRows > 0)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 4),
              child: TextFont(
                key: const ValueKey("scan-preview-replaces"),
                text: "scan-preview-replaces".tr(args: [
                  ready.replacedRows.toString(),
                  formatExternalPeriod(ready.outcome.readDays.first, ready.outcome.readDays.last),
                ]),
                fontSize: 13,
                maxLines: 4,
                textColor: externalSecondaryText(context),
              ),
            ),
          if (!empty && outcome.gaps > 0)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 4),
              child: TextFont(
                key: const ValueKey("scan-preview-gaps"),
                text: "scan-preview-gaps".tr(args: [outcome.gaps.toString()]),
                fontSize: 13,
                maxLines: 6,
                textColor: getColor(context, "warningOrange"),
              ),
            ),
          if (missingDays case String days)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 4),
              child: TextFont(
                key: const ValueKey("scan-preview-missing"),
                text: "scan-preview-missing".tr(args: [days]),
                fontSize: 13,
                maxLines: 4,
                textColor: getColor(context, "warningOrange"),
              ),
            ),
          if (outcome.balance != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 6),
              child: TextFont(
                key: const ValueKey("scan-preview-balance"),
                text: "scan-preview-balance".tr(args: [
                  outcome.balance!.label,
                  outcome.balance!.amount.toStringAsFixed(2) + " " + outcome.balance!.currency.toUpperCase(),
                ]),
                fontSize: 13,
                maxLines: 3,
                textColor: externalSecondaryText(context),
              ),
            ),
        ],
      ),
    );
  }

  Widget candidateCard(BuildContext context) {
    return ExternalCard(
      key: const ValueKey("scan-preview-candidate"),
      borderColor: Theme.of(context).colorScheme.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            text: "scan-preview-candidate".tr(args: [outcome.transactions.length.toString()]),
            fontSize: 16,
            fontWeight: FontWeight.bold,
            maxLines: 4,
          ),
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 4, bottom: 10),
            child: TextFont(
              text: "scan-preview-candidate-description".tr(args: [widget.source.label, widget.appVersion ?? "?"]),
              fontSize: 13,
              maxLines: 6,
              textColor: externalSecondaryText(context),
            ),
          ),
          Button(
            key: const ValueKey("scan-preview-use-template"),
            label: "scan-preview-use-template".tr(),
            expandedLayout: true,
            disabled: busy,
            onTap: confirmTemplate,
          ),
          SizedBox(height: 8),
          Button(
            key: const ValueKey("scan-preview-discard-template"),
            label: "scan-preview-discard-template".tr(),
            expandedLayout: true,
            color: Theme.of(context).colorScheme.tertiaryContainer,
            textColor: Theme.of(context).colorScheme.onTertiaryContainer,
            onTap: discardTemplate,
          ),
        ],
      ),
    );
  }

  Widget failedCard(BuildContext context) {
    return ExternalCard(
      key: const ValueKey("scan-preview-template-failed"),
      borderColor: Theme.of(context).colorScheme.error,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(text: "scan-template-failed-title".tr(), fontSize: 16, fontWeight: FontWeight.bold, maxLines: 3),
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 4),
            child: TextFont(
              text: "scan-template-failed-description".tr(),
              fontSize: 13,
              maxLines: 6,
              textColor: externalSecondaryText(context),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> rowTiles(BuildContext context) {
    List<ScanRow> rows = outcome.transactions;
    return [
      SettingsHeader(title: "scan-preview-rows-title".tr()),
      for (ScanRow row in rows.take(scanPreviewRowLimit)) _PreviewRow(row: row),
      if (rows.length > scanPreviewRowLimit)
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
          child: TextFont(
            text: "scan-preview-more-rows".tr(args: [(rows.length - scanPreviewRowLimit).toString()]),
            fontSize: 13,
            textColor: externalSecondaryText(context),
          ),
        ),
    ];
  }

  List<Widget> unparsed(BuildContext context) {
    if (outcome.rejected.isEmpty) return const [];
    Map<ScanRejectReason, List<ScanRow>> by = {};
    for (ScanRow row in outcome.rejected) {
      by.putIfAbsent(row.reason ?? ScanRejectReason.noAmount, () => []).add(row);
    }
    return [
      SettingsHeader(title: "scan-preview-unparsed".tr(args: [outcome.rejected.length.toString()])),
      for (MapEntry<ScanRejectReason, List<ScanRow>> entry in by.entries)
        ExternalCard(
          key: ValueKey("scan-preview-unparsed-" + entry.key.name),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFont(
                text: "${entry.value.length} × ${scanRejectReasonText(entry.key)}",
                fontSize: 14,
                fontWeight: FontWeight.bold,
                maxLines: 3,
              ),
              for (ScanRow row in entry.value.take(3))
                Padding(
                  padding: const EdgeInsetsDirectional.only(top: 3),
                  child: TextFont(
                    text: row.texts.join(" | "),
                    fontSize: 12.5,
                    maxLines: 2,
                    textColor: externalSecondaryText(context),
                  ),
                ),
            ],
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    bool noRows = outcome.transactions.isEmpty;
    return PageFramework(
      title: "scan-preview".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [
        summaryCard(context),
        if (candidate != null) candidateCard(context),
        if (askFailed && candidate == null) failedCard(context),
        if (offerAsk)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
            child: Button(
              key: const ValueKey("scan-preview-ask-gemini"),
              label: template != null && offerScanTemplateRefresh(outcome, template, widget.appVersion)
                  ? "scan-preview-ask-again".tr()
                  : "scan-template-ask".tr(),
              expandedLayout: true,
              disabled: busy,
              onTap: askGemini,
            ),
          ),
        if (candidate == null && (offerAsk || template != null || noRows || outcome.rejected.isNotEmpty))
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
            child: Button(
              key: const ValueKey("scan-preview-edit-template"),
              label: template == null ? "scan-preview-write-template".tr() : "scan-preview-edit-template".tr(),
              expandedLayout: true,
              color: Theme.of(context).colorScheme.secondaryContainer,
              textColor: Theme.of(context).colorScheme.onSecondaryContainer,
              disabled: busy,
              onTap: editTemplate,
            ),
          ),
        if (noRows || askFailed)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
            child: Button(
              key: const ValueKey("scan-preview-send-diagnostics"),
              label: "scan-preview-send-diagnostics".tr(),
              expandedLayout: true,
              color: Theme.of(context).colorScheme.secondaryContainer,
              textColor: Theme.of(context).colorScheme.onSecondaryContainer,
              onTap: () => sendScanDiagnostics(context, widget.store, sessionId),
            ),
          ),
        // The balance is what shows whether something is missing.
        if (!noRows && outcome.balance == null)
          SettingsContainer(
            key: const ValueKey("scan-preview-record-balance"),
            title: "balance-record".tr(),
            description: "scan-preview-no-balance".tr(),
            icon: externalIcon(Icons.balance_outlined, Icons.balance_rounded),
            onTap: () => openRecordBalanceSheet(context, widget.account),
          ),
        if (!noRows) ...rowTiles(context),
        ...unparsed(context),
        SettingsContainer(
          key: const ValueKey("scan-preview-diagnostics"),
          title: "scan-preview-wrong".tr(),
          description: "scan-preview-wrong-description".tr(),
          icon: Icons.bug_report_outlined,
          onTap: openDiagnostics,
        ),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(18, 14, 18, 30),
          child: Button(
            key: const ValueKey("scan-preview-import"),
            label: "scan-preview-import".tr(),
            expandedLayout: true,
            disabled: busy || noRows || candidate != null || preview == null || imported,
            onTap: import,
          ),
        ),
      ],
    );
  }
}

// A row of the preview: its day, merchant and amount in its income or expense color.
class _PreviewRow extends StatelessWidget {
  const _PreviewRow({required this.row});

  final ScanRow row;

  @override
  Widget build(BuildContext context) {
    ScanFields f = row.fields!;
    double amount = f.amount ?? 0;
    String sign = amount < 0 ? "\u2212" : "+";
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 5),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFont(text: f.merchant ?? row.texts.join(" | "), fontSize: 15, maxLines: 2),
                TextFont(
                  text: getWordedDateShort(f.date!, includeYear: false) +
                      (f.status == ExternalRowStatus.booked ? "" : " · " + "scan-preview-pending".tr()),
                  fontSize: 12.5,
                  maxLines: 1,
                  textColor: externalSecondaryText(context),
                ),
              ],
            ),
          ),
          SizedBox(width: 8),
          TextFont(
            text: "$sign${amount.abs().toStringAsFixed(2)}" + (f.currency == null ? "" : " ${f.currency!.toUpperCase()}"),
            fontSize: 15,
            fontWeight: FontWeight.bold,
            textColor: getColor(context, amount < 0 ? "expenseAmount" : "incomeAmount"),
          ),
        ],
      ),
    );
  }
}

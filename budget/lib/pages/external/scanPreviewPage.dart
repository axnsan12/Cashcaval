import 'dart:math';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalTransactionPage.dart' show externalDateText, externalStatusName;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/recordBalanceSheet.dart' show openRecordBalanceSheet;
import 'package:budget/pages/external/scanDiagnosticsPage.dart';
import 'package:budget/pages/external/scanScreensPage.dart' show scanAmountText;
import 'package:budget/pages/external/scanTemplateEditorPage.dart';
import 'package:budget/pages/external/scanTemplateFlow.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/merge.dart' show dayGap;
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

// The scan preview (EA-19): the days the scan covered, how many transactions the import adds, matches,
// changes and deletes, the rows it read and the rows that did not parse. It offers a template from Gemini when the shape rules fail (EA-44),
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
  // The import could not be tried out, so nothing says what it would do.
  bool previewFailed = false;

  String get sessionId => widget.result.recorder.id;

  // What the import does with the rows on the page. Null while the preview of another reading is replaced.
  ImportEffect? get effect => identical(preview?.outcome, outcome) ? preview!.effect : null;

  @override
  void initState() {
    super.initState();
    template = widget.template;
    loadPreview();
  }

  Future<void> loadPreview() async {
    ScanPreview? built;
    try {
      built = await previewScan(
        database,
        account: widget.account,
        source: widget.source,
        outcome: outcome,
        template: template,
      );
    } catch (e) {
      debugPrint("Scan preview: ${e.runtimeType}");
    }
    if (!mounted) return;
    setState(() {
      preview = built;
      previewFailed = built == null;
    });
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
      title: (result.changedNothing ? "scan-import-nothing-new" : "scan-import-done").tr(),
      description: result.changedNothing
          ? null
          : [
              for (ImportChange change in ImportChange.values) "${_changeName(change)} ${ready.effect.count(change)}",
            ].join(" · "),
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
          if (!empty && !previewFailed) _ChangeCounts(effect: effect),
          if (!empty && previewFailed) ...[
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 6, bottom: 8),
              child: TextFont(
                key: const ValueKey("scan-preview-failed"),
                text: "scan-preview-failed".tr(),
                fontSize: 14,
                maxLines: 4,
                textColor: Theme.of(context).colorScheme.error,
              ),
            ),
            Button(
              key: const ValueKey("scan-preview-try-again"),
              label: "scan-template-repair-button".tr(),
              expandedLayout: true,
              onTap: loadPreview,
            ),
          ],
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
    List<ImportedTransaction>? changes = effect?.rows;
    return [
      SettingsHeader(title: "scan-preview-rows-title".tr()),
      for (int i = 0; i < min(rows.length, scanPreviewRowLimit); i++)
        _PreviewRow.scanned(rows[i], change: changes?[i]),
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

  // The transactions that the scan doesn't list and the import deletes, and those that it changes because the
  // app no longer lists them.
  List<Widget> others(BuildContext context) => [
        for (var (ImportChange change, String title, String reason) in const [
          (ImportChange.deleted, "scan-count-deleted", "scan-preview-deleted-reason"),
          (ImportChange.changed, "scan-count-changed", "scan-preview-changed-reason"),
        ])
          ...othersOf(context, change, title, reason),
      ];

  List<Widget> othersOf(BuildContext context, ImportChange change, String title, String reason) {
    List<ImportedTransaction> others = [
      for (ImportedTransaction t in effect?.others ?? const [])
        if (t.change == change) t,
    ];
    if (others.isEmpty) return const [];
    return [
      SettingsHeader(title: title.tr()),
      Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(18, 0, 18, 4),
        child: TextFont(
          key: ValueKey("scan-preview-others-" + change.name),
          text: reason.tr(),
          fontSize: 13,
          maxLines: 3,
          textColor: externalSecondaryText(context),
        ),
      ),
      for (ImportedTransaction other in others.take(scanPreviewRowLimit))
        _PreviewRow.stored(other, widget.account.currency),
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
        if (!noRows) ...others(context),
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
            disabled: busy || noRows || candidate != null || effect == null || imported,
            onTap: import,
          ),
        ),
      ],
    );
  }
}

String _changeName(ImportChange change) => switch (change) {
      ImportChange.added => "scan-count-added".tr(),
      ImportChange.matched => "scan-count-matched".tr(),
      ImportChange.changed => "scan-count-changed".tr(),
      ImportChange.deleted => "scan-count-deleted".tr(),
    };

Color _changeColor(BuildContext context, ImportChange change) => switch (change) {
      ImportChange.added => Theme.of(context).colorScheme.primary,
      ImportChange.matched => externalSecondaryText(context),
      ImportChange.changed => getColor(context, "warningOrange"),
      ImportChange.deleted => Theme.of(context).colorScheme.error,
    };

// How many external transactions the import adds, matches, changes and deletes. Shows dashes until `effect` is
// known.
class _ChangeCounts extends StatelessWidget {
  const _ChangeCounts({required this.effect});

  final ImportEffect? effect;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 10, bottom: 4),
      child: Row(
        children: [
          for (ImportChange change in ImportChange.values)
            Expanded(
              child: Column(
                key: ValueKey("scan-preview-count-" + change.name),
                children: [
                  TextFont(
                    text: effect == null ? "\u2013" : effect!.count(change).toString(),
                    fontSize: 21,
                    fontWeight: FontWeight.bold,
                    textColor: effect == null || effect!.count(change) == 0
                        ? externalSecondaryText(context)
                        : _changeColor(context, change),
                  ),
                  // Four labels share the width, so a long one in large text gets smaller.
                  Padding(
                    padding: const EdgeInsetsDirectional.symmetric(horizontal: 4),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: TextFont(
                        text: _changeName(change),
                        fontSize: 13,
                        maxLines: 1,
                        textColor: externalSecondaryText(context),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

// Returns what a changed transaction showed before, for each value that is another now.
String _before(BuildContext context, ExternalTransaction before, ExternalTransaction after) => [
      if (before.displayName != after.displayName) before.displayName ?? before.counterparty ?? "\u2013",
      if (dayGap(before.eventDate, after.eventDate) != 0) getWordedDateShort(before.eventDate, includeYear: false),
      if (before.amount != after.amount && before.amount != null) scanAmountText(before.amount!, null),
      if (before.originalAmount != after.originalAmount && before.originalAmount != null)
        scanAmountText(before.originalAmount!, before.originalCurrency),
      if (before.status != after.status) externalStatusName(before.status),
    ].join(" · ");

// How visible a row is that the import only matches.
const double _matchedOpacity = 0.55;

// A row of the preview: a transaction's name, its day and what the import does to it, and its amount in the
// income or expense color. A matched one is faded, so the rows that the import does something to stand out.
class _PreviewRow extends StatelessWidget {
  const _PreviewRow({
    required this.name,
    required this.day,
    required this.amount,
    required this.currency,
    required this.status,
    required this.change,
  });

  // A row that the scan read.
  factory _PreviewRow.scanned(ScanRow row, {ImportedTransaction? change}) {
    ScanFields f = row.fields!;
    return _PreviewRow(
      name: f.merchant ?? row.texts.join(" | "),
      day: f.date!,
      amount: f.amount ?? 0,
      currency: f.currency,
      status: f.status,
      change: change,
    );
  }

  // A stored transaction that the scan doesn't list.
  factory _PreviewRow.stored(ImportedTransaction change, String accountCurrency) {
    ExternalTransaction t = change.after ?? change.before!;
    return _PreviewRow(
      name: t.displayName ?? t.counterparty ?? "\u2013",
      day: t.eventDate,
      amount: t.amount ?? t.originalAmount ?? 0,
      currency: t.amount == null ? t.originalCurrency : accountCurrency,
      status: t.status,
      change: change,
    );
  }

  final String name;
  final DateTime day;
  final double amount;
  final String? currency;
  final ExternalRowStatus status;
  final ImportedTransaction? change;

  @override
  Widget build(BuildContext context) {
    ImportedTransaction? c = change;
    String? label = switch (c?.change) {
      ImportChange.added => "scan-preview-new".tr(),
      ImportChange.changed => "scan-preview-changed".tr(args: [_before(context, c!.before!, c.after!)]),
      // Its section says that it is deleted.
      ImportChange.deleted || ImportChange.matched || null => null,
    };
    Widget row = Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 5),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFont(text: name, fontSize: 15, maxLines: 2),
                TextFont(
                  text: getWordedDateShort(day, includeYear: false) +
                      (status == ExternalRowStatus.booked ? "" : " · " + externalStatusName(status)),
                  fontSize: 12.5,
                  maxLines: 1,
                  textColor: externalSecondaryText(context),
                ),
                if (label != null)
                  TextFont(
                    text: label,
                    fontSize: 12.5,
                    maxLines: 3,
                    textColor: _changeColor(context, c!.change),
                  ),
              ],
            ),
          ),
          SizedBox(width: 10),
          TextFont(
            text: scanAmountText(amount, currency),
            fontSize: 15,
            fontWeight: FontWeight.bold,
            textColor: getColor(context, amount < 0 ? "expenseAmount" : "incomeAmount"),
          ),
        ],
      ),
    );
    return c?.change == ImportChange.matched ? Opacity(opacity: _matchedOpacity, child: row) : row;
  }
}

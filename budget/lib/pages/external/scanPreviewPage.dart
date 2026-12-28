import 'dart:convert';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalTransactionPage.dart' show externalDateText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/importPreview.dart';
import 'package:budget/pages/external/recordBalanceSheet.dart' show openRecordBalanceSheet;
import 'package:budget/pages/external/scanDiagnosticsPage.dart';
import 'package:budget/pages/external/scanScreensPage.dart' show scanAmountText;
import 'package:budget/pages/external/scanTemplateEditorPage.dart';
import 'package:budget/pages/external/scanTemplateFlow.dart';
import 'package:budget/struct/ai/aiSettings.dart' show AiFeature;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/dateWords.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanDiagnostics.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanRun.dart';
import 'package:budget/struct/external/scan/scanSession.dart';
import 'package:budget/struct/external/scan/scanSource.dart';
import 'package:budget/struct/external/scan/scanTemplateSession.dart' show pickScanSamples, pickWorstScanScreen;
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:budget/widgets/aiFeatureGate.dart';
import 'package:budget/widgets/bottomButtonBar.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/recognizedLanguagesSetting.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The scan preview (EA-19): the days the scan covered, how many transactions the import adds, matches,
// changes and deletes, the rows it read and the rows that did not parse. It offers a template from Gemini when the shape rules fail (EA-44),
// and a way to send the scan's diagnostics when rows are missing or wrong. Pops true after an import.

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
  // Replaced when the user picks other languages, together with what the scan reads with them.
  late ScanContext scanContext = widget.scanContext;
  late ScanReadback read = ScanReadback(outcome: widget.result.outcome, readings: widget.result.readings);
  late ScanOutcome outcome = read.outcome;
  ScanPreview? preview;
  // A template from Gemini that passed the self-check and that the user has not confirmed yet.
  ScanTemplate? candidate;
  // The sample rows the candidate was checked on, as they were sent.
  List<List<String>> candidateSamples = const [];
  StoredScanTemplate? template;
  // The last template that Gemini wrote, also one that failed the self-check, until the user saves a template
  // or turns it down.
  ScanTemplate? drafted;
  // The last asking ended in a template that failed the self-check.
  bool askFailed = false;
  bool busy = false;
  bool imported = false;
  // The import could not be tried out, so nothing says what it would do.
  bool previewFailed = false;
  final ImportPicks picks = ImportPicks();
  late final ImportTries tries = ImportTries(() {
    if (mounted) setState(() {});
  });

  String get sessionId => widget.result.recorder.id;

  // What the import does with the rows on the page. Null while the preview of another reading is replaced.
  ImportEffect? get effect => identical(preview?.outcome, outcome) ? preview!.effect : null;

  // Leaving a row out can change what the import does to the others, so the import is tried out again.
  void pick(VoidCallback change) {
    if (busy || imported) return;
    setState(change);
    loadPreview();
  }

  @override
  void initState() {
    super.initState();
    template = widget.template;
    loadPreview();
  }

  @override
  void dispose() {
    tries.dispose();
    super.dispose();
  }

  Future<void> loadPreview() => tries.add(tryScan);

  Future<void> tryScan() async {
    if (!identical(preview?.outcome, outcome)) picks.clear();
    ScanPreview? built;
    try {
      built = await previewScan(
        database,
        account: widget.account,
        source: widget.source,
        outcome: outcome,
        template: template,
        choices: picks.choices,
      );
    } catch (e) {
      debugPrint("Scan preview: ${e.runtimeType}");
    }
    if (!mounted || tries.overtaken) return;
    setState(() {
      preview = built;
      previewFailed = built == null;
    });
  }

  // A template can't read a date in a language that isn't on, so the languages come first.
  bool get offerAsk =>
      candidate == null &&
      outcome.dateLanguages.isEmpty &&
      (offerScanTemplate(outcome) || offerScanTemplateRefresh(outcome, template, widget.appVersion));

  // The template that the editor opens with.
  ScanTemplate? get inEditor => drafted ?? template?.template;

  // Asks before Gemini's template takes the place of the one in the editor.
  Future<bool> confirmReplace() async {
    dynamic confirmed = await openPopup(
      context,
      title: "scan-template-replace".tr(),
      description: [
        "scan-template-replace-description".tr(),
        if (template != null) "scan-template-replace-saved".tr(),
      ].join(" "),
      icon: externalIcon(Icons.warning_amber_outlined, Icons.warning_amber_rounded),
      onCancel: () => popRoute(context, false),
      onCancelLabel: "cancel".tr(),
      onSubmit: () => popRoute(context, true),
      onSubmitLabel: "replace".tr(),
    );
    return confirmed == true;
  }

  Future<void> askAi() async {
    if (busy || !await checkAiFeature(context, AiFeature.appScan) || !mounted) return;
    List<List<String>> samples = pickScanSamples(read.readings);
    if (samples.isEmpty) {
      openSnackbar(SnackbarMessage(title: "scan-template-no-samples".tr(), icon: Icons.info_outline));
      return;
    }
    if (inEditor != null && !await confirmReplace()) return;
    if (!mounted || busy) return;
    setState(() => busy = true);
    int? screen = pickWorstScanScreen(read.readings)?.sequence;
    ScanTemplateResult? asked = await askAiForScanTemplate(
      context,
      structure: widget.result.snapshots.where((s) => s.sequence == screen).firstOrNull,
      samples: samples,
      scanContext: scanContext,
      accountCurrency: widget.account.currency,
      seed: sessionId.hashCode,
      store: widget.store,
      sessionId: sessionId,
    );
    if (!mounted) return;
    setState(() => busy = false);
    if (asked == null || (asked.cancelled && asked.drafted == null)) return;
    if (asked.template == null) {
      setState(() {
        drafted = asked.drafted ?? drafted;
        askFailed = true;
      });
      return;
    }
    ScanOutcome again = readScanAgain(widget.result, scanContext, asked.template!);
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
      drafted = asked.template;
      candidateSamples = asked.session.samples;
      outcome = again;
      preview = built;
      picks.clear();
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
      drafted = null;
      busy = false;
    });
    await loadPreview();
  }

  // Opens the template editor on this scan's screens, with Gemini's template when there is one. The saved
  // template is stored for the app at once and the scan is read with it.
  Future<void> editTemplate() async {
    if (busy) return;
    List<ScanSessionMeta> sessions = [
      for (ScanSessionMeta s in await widget.store.list())
        if (s.package == widget.result.recorder.package) s,
    ];
    if (!mounted) return;
    EditedScanTemplate? saved = await openScanTemplateEditor(
      context,
      scanContext: scanContext,
      snapshots: widget.result.snapshots,
      session: sessions.where((s) => s.id == sessionId).firstOrNull,
      sessions: sessions,
      store: widget.store,
      template: inEditor,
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
      drafted = null;
      askFailed = false;
      outcome = readScanAgain(widget.result, scanContext, edited);
      busy = false;
    });
    await loadPreview();
  }

  // Reads the scan again with the dates of other languages.
  void setLanguages(List<String> picked) {
    if (!mounted) return;
    setState(() {
      scanContext = scanContext.reading(DateWords.of(picked));
      read = readScanDetailed(widget.result.snapshots, scanContext, template?.template);
      outcome = candidate == null ? read.outcome : readScanAgain(widget.result, scanContext, candidate!);
    });
    loadPreview();
  }

  void discardTemplate() {
    setState(() {
      candidate = null;
      drafted = null;
      outcome = read.outcome;
    });
    loadPreview();
  }

  Future<void> import() async {
    if (preview == null || busy || candidate != null) return;
    setState(() => busy = true);
    // The message afterwards names what the last try found.
    await tries.done;
    if (!mounted) return;
    ScanPreview? ready = preview;
    if (ready == null) return setState(() => busy = false);
    ExternalImportResult result = await importScan(
      database,
      account: widget.account,
      source: widget.source,
      preview: ready,
      choices: picks.choices,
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
              for (ImportChange change in ImportChange.values) "${importChangeName(change)} ${ready.effect.count(change)}",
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
    // A changed template keeps its key.
    String? definition(StoredScanTemplate? t) =>
        t == null ? null : jsonEncode(scanTemplateDefinition(t.template, appVersion: t.appVersion));
    if (!mounted || source == null || definition(stored) == definition(template)) return;
    setState(() {
      template = stored;
      candidate = null;
      drafted = null;
      askFailed = false;
      outcome = readScanSnapshots(widget.result.snapshots, scanContext, stored?.template);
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
          if (!empty && !previewFailed) ImportChangeCounts(effect: effect, outdated: tries.slow),
          if (!empty && previewFailed) ImportPreviewFailed(onRetry: loadPreview),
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
                  signedMoneyText(
                    Provider.of<AllWallets>(context, listen: false),
                    outcome.balance!.amount,
                    currency: outcome.balance!.currency,
                    plus: false,
                  ),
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
              text: [
                "scan-template-failed-description".tr(),
                if (drafted != null) "scan-template-failed-edit".tr(),
              ].join(" "),
              fontSize: 13,
              maxLines: 10,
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
      ExternalSectionHeader(title: "scan-preview-rows-title".tr()),
      for (int i = 0; i < rows.length; i++) scannedRow(i, rows[i]),
    ];
  }

  Widget scannedRow(int index, ScanRow row) {
    ScanFields f = row.fields!;
    ImportedTransaction? change = picks.changeOf(index, effect);
    return ImportPreviewRow(
      key: ValueKey("scan-preview-row-$index"),
      taken: picks.takesRow(index),
      onToggle: () => pick(() => picks.toggleRow(index, change!)),
      name: f.merchant ?? row.texts.join(" | "),
      day: f.date!,
      amount: f.amount ?? 0,
      amountText: scanAmountText(context, f.amount ?? 0, f.currency),
      status: f.status,
      change: change,
    );
  }

  Widget storedRow(ImportedTransaction other) {
    ExternalTransaction t = other.after ?? other.before!;
    double amount = t.amount ?? t.originalAmount ?? 0;
    return ImportPreviewRow(
      key: ValueKey("scan-preview-other-" + t.externalTransactionPk),
      taken: picks.takesOther(other),
      onToggle: () => pick(() => picks.toggleOther(other)),
      name: t.displayName ?? t.counterparty ?? "\u2013",
      day: t.eventDate,
      amount: amount,
      amountText: scanAmountText(context, amount, t.amount == null ? t.originalCurrency : widget.account.currency),
      status: t.status,
      change: other,
    );
  }

  // The transactions that the scan doesn't list and the import deletes, and those that it changes because the
  // app no longer lists them.
  List<Widget> others(BuildContext context) => [
        for (var (ImportChange change, String reason) in const [
          (ImportChange.deleted, "scan-preview-deleted-reason"),
          (ImportChange.changed, "scan-preview-changed-reason"),
        ])
          ...importOthers(
            context,
            picks.others(effect),
            change,
            reason: reason.tr(),
            row: storedRow,
          ),
      ];

  List<Widget> unparsed(BuildContext context) {
    if (outcome.rejected.isEmpty) return const [];
    Map<ScanRejectReason, List<ScanRow>> by = {};
    for (ScanRow row in outcome.rejected) {
      by.putIfAbsent(row.reason ?? ScanRejectReason.noAmount, () => []).add(row);
    }
    return [
      ExternalSectionHeader(title: "scan-preview-unparsed".tr(args: [outcome.rejected.length.toString()])),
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
    bool nothingTaken = picks.rowsLeftOut == outcome.transactions.length;
    return PageFramework(
      title: "scan-preview".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      staticOverlay: Align(
        alignment: AlignmentDirectional.bottomCenter,
        child: BottomButtonBar(
          main: BottomButton(
            key: const ValueKey("scan-preview-import"),
            label: "scan-preview-import".tr(),
            disabled: busy || noRows || candidate != null || effect == null || imported || nothingTaken,
            loading: tries.slow && effect != null,
            onTap: import,
          ),
        ),
      ),
      listWidgets: [
        summaryCard(context),
        if (outcome.dateLanguages.isNotEmpty)
          RecognizedLanguagesSetting(
            key: const ValueKey("scan-preview-date-languages"),
            suggested: outcome.dateLanguages,
            onChanged: setLanguages,
          ),
        if (candidate != null) candidateCard(context),
        if (askFailed && candidate == null) failedCard(context),
        if (offerAsk)
          AiFeatureBuilder(
            feature: AiFeature.appScan,
            builder: (context, shown) => !shown
                ? SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
                    child: Button(
                      key: const ValueKey("scan-preview-ask-gemini"),
                      label: template != null && offerScanTemplateRefresh(outcome, template, widget.appVersion)
                          ? "scan-preview-ask-again".tr()
                          : "scan-template-ask".tr(),
                      expandedLayout: true,
                      disabled: busy,
                      onTap: askAi,
                    ),
                  ),
          ),
        if (offerAsk || inEditor != null || noRows || outcome.rejected.isNotEmpty)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
            child: Button(
              key: const ValueKey("scan-preview-edit-template"),
              label: (inEditor == null ? "scan-preview-write-template" : "scan-preview-edit-template").tr(),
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
        SizedBox(height: 130 * MediaQuery.textScalerOf(context).scale(1)),
      ],
    );
  }
}

import 'dart:async';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart'
    show externalTransactionName;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/importPreview.dart';
import 'package:budget/pages/external/statementPasswordSheet.dart'
    show StatementKeepChoice;
import 'package:budget/pages/external/statementTemplateFlow.dart';
import 'package:budget/pages/external/statementUploadPage.dart';
import 'package:budget/pages/sharedFiles/statementAccountSheet.dart';
import 'package:budget/pages/storage/storageChoices.dart' show ensureStorageForFiles;
import 'package:budget/struct/ai/aiSettings.dart' show AiFeature;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/issuers/issuers.dart'
    show PdfStatementParse, StatementIssuerParser, statementIssuerParsers;
import 'package:budget/struct/external/merge.dart' show merchantKeyOf;
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/pdfText.dart' show PdfStatementText;
import 'package:budget/struct/external/statementDiagnostics.dart';
import 'package:budget/struct/external/statementFiles.dart';
import 'package:budget/struct/external/statementImport.dart';
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/aiFeatureGate.dart';
import 'package:budget/widgets/externalMatchCard.dart' show reviewDateRange;
import 'package:budget/struct/external/statementTableParser.dart';
import 'package:budget/struct/external/statementTextTemplate.dart';
import 'package:budget/struct/external/statementTotals.dart';
import 'package:budget/struct/external/xlsxRows.dart' show SheetCell;
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/merchantNames.dart' show fallbackMerchantName;
import 'package:budget/struct/renameRules.dart' show RenameRule, winningRule;
import 'package:budget/widgets/bottomButtonBar.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/openAttachment.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Where the statement file stands after the import. Without a storage, the file would have nowhere to go.
enum _FileState { idle, saving, saved, noStorage, failed }

// The statement preview (EA-08, EA-09): how many transactions the import adds, matches, changes and deletes,
// the period, how the file was read, the totals check, the notices, the rows with what the import does to
// each, then Import. After the import the page keeps showing what it did, and keeps the file. Pops a
// StatementPreviewExit.
class StatementPreviewPage extends StatefulWidget {
  const StatementPreviewPage({required this.flow, super.key});

  final StatementUploadFlow flow;

  @override
  State<StatementPreviewPage> createState() => _StatementPreviewPageState();
}

class _StatementPreviewPageState extends State<StatementPreviewPage> {
  StatementPreview? preview;
  // The period the user chose. Null: the period the rows set.
  DateTime? periodStart;
  DateTime? periodEnd;
  List<RenameRule> rules = [];
  // Whether the source has no keepFiles setting yet, so the import sets it.
  bool firstUpload = false;
  // The password prompt may have asked for the copy to keep already.
  late ExternalKeptCopy keep = flow.keepChoice ?? suggestedKeptCopy;
  bool importing = false;
  // What the import does, and the payments that wait for the next statement (EA-08, EA-42). Null when the
  // import could not be tried out.
  StatementEffect? effect;
  final ImportPicks picks = ImportPicks();
  late final ImportTries tries = ImportTries(() {
    if (mounted) setState(() {});
  });
  // Whether the statement itself is read again, for another period. The rows can't be picked meanwhile.
  bool reading = false;
  String? importError;
  ExternalImportResult? result;
  _FileState fileState = _FileState.idle;
  // The key of the file that the import kept.
  String? keptFile;
  final GlobalKey rowsKey = GlobalKey();
  // PageFramework disposes it with the page.
  final ScrollController scroll = ScrollController();

  StatementUploadFlow get flow => widget.flow;
  ExternalAccount get account => flow.account;
  ExternalAccountsDao get dao => database.externalAccountsDao;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    tries.dispose();
    super.dispose();
  }

  Future<void> load() {
    reading = true;
    return tries.add(read).whenComplete(() => reading = false);
  }

  Future<void> read() async {
    StatementPreview next = await previewStatement(
      database,
      account: account,
      source: flow.source,
      file: flow.file,
      setup: flow.setup,
      periodStart: periodStart,
      periodEnd: periodEnd,
      preferDayFirst: flow.preferDayFirst,
      locale: flow.locale,
      words: flow.words,
    );
    List<RenameRule> loadedRules = (await dao.getRules())
        .map(renameRuleOf)
        .toList();
    ExternalSource source =
        await dao.getSource(flow.source.externalSourcePk) ?? flow.source;
    // The period decides which stored transactions the import changes, so the choice of those starts again.
    if (preview != null) picks.keepRowsOnly();
    StatementEffect? nextEffect = await tryImport(source, next);
    if (!mounted || tries.overtaken) return;
    setState(() {
      preview = next;
      effect = nextEffect;
      rules = loadedRules;
      firstUpload = !dao.configOf(source).containsKey("keepFiles");
    });
  }

  Future<StatementEffect?> tryImport(ExternalSource source, StatementPreview statement) async {
    try {
      return await tryStatement(database,
          account: account, source: source, preview: statement, choices: picks.choices);
    } catch (e) {
      debugPrint("Statement preview: ${e.runtimeType}");
      return null;
    }
  }

  // Leaving a row out can change what the import does to the others, so the import is tried out again.
  void pick(VoidCallback change) {
    StatementPreview? current = preview;
    if (current == null || reading || importing || result != null) return;
    setState(change);
    tries.add(() async {
      StatementEffect? next = await tryImport(flow.source, current);
      if (mounted && !tries.overtaken) setState(() => effect = next);
    });
  }

  Future<void> pickPeriod() async {
    StatementPreview? current = preview;
    if (current == null || result != null) return;
    DateTimeRangeOrAllTime picked = await showCustomDateRangePicker(
      context,
      DateTimeRangeOrAllTime.fromRange(current.periodStart, current.periodEnd),
    );
    DateTimeRange? range = picked.dateTimeRange;
    if (picked.allTime || range == null || !mounted) return;
    DateTime start = DateTime(
      range.start.year,
      range.start.month,
      range.start.day,
    );
    DateTime end = DateTime(range.end.year, range.end.month, range.end.day);
    if (start == current.periodStart && end == current.periodEnd) return;
    periodStart = start;
    periodEnd = end;
    await load();
  }

  Future<void> runImport({bool accepted = false}) async {
    StatementPreview? current = preview;
    if (current == null || importing || result != null) return;
    setState(() {
      importing = true;
      importError = null;
    });
    // The page shows afterwards what the last try found.
    await tries.done;
    if (!mounted) return;
    ExternalImportResult imported;
    try {
      // Without a storage, Don't Keep is no choice of the user's, so the first upload with one asks.
      if (firstUpload && (storageConnection != null || keep != ExternalKeptCopy.none)) {
        await dao.setSourceConfig(
          flow.source.externalSourcePk,
          "keepFiles",
          keep.name,
        );
      }
      imported = await importStatement(
        database,
        account: account,
        source: flow.source,
        file: flow.file,
        setup: flow.setup,
        preview: current,
        saveTemplate: flow.saveTemplate,
        totalsAccepted: accepted,
        choices: picks.choices,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          importing = false;
          importError = e.toString();
        });
      }
      return;
    }
    flow.imported = true;
    if (!mounted) return;
    setState(() {
      importing = false;
      result = imported;
    });
    // The result card sits at the top of the list.
    if (scroll.hasClients) {
      scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeOut,
      );
    }
    if (imported.importPk != null) await saveFile(imported.importPk!);
  }

  // Keeps the statement file when the source keeps files. A failure leaves the import in place and offers Try Again.
  // Without a storage, only a user who has just asked to keep the file hears of it.
  Future<void> saveFile(String importPk) async {
    ExternalSource source =
        await dao.getSource(flow.source.externalSourcePk) ?? flow.source;
    if (keptCopyOf(dao.configOf(source)) == ExternalKeptCopy.none || !mounted)
      return;
    if (storageConnection == null) {
      if (firstUpload && keep != ExternalKeptCopy.none) {
        setState(() => fileState = _FileState.noStorage);
      }
      return;
    }
    setState(() => fileState = _FileState.saving);
    try {
      String? saved = await keepStatementFile(
        database,
        account: account,
        source: source,
        importPk: importPk,
        file: flow.file,
        periodEnd: preview!.periodEnd,
      );
      unawaited(fileUploads.run(interactive: true));
      if (!mounted) return;
      setState(() {
        keptFile = saved;
        fileState = saved == null ? _FileState.idle : _FileState.saved;
      });
    } catch (e) {
      debugPrint("Keeping the statement file failed: ${errorForLog(e)}");
      if (mounted) setState(() => fileState = _FileState.failed);
    }
  }

  Future<void> connectStorage() async {
    if (await ensureStorageForFiles(context) && mounted) await saveFile(result!.importPk!);
  }

  // Returns the stored template that read this PDF statement when its rows don't add up to the
  // totals. Null for a built-in parser, a template that is not stored yet, and totals that pass.
  TemplateStatementParser? misreadBy(StatementPreview current) {
    StatementIssuerParser? parser = flow.setup.pdf?.parser;
    return current.totalsFailed &&
            flow.pdfText != null &&
            parser is TemplateStatementParser &&
            parser.templatePk != null
        ? parser
        : null;
  }

  // Describes the failed read for Gemini's sheets and for the developers. It is kept, so what is
  // sent to the developers also reports the answers Gemini gave.
  Future<StatementReadAttempt> misreadAttempt(
    StatementPreview current,
    TemplateStatementParser stored,
    PdfStatementText text,
  ) async => _misread ??= StatementReadAttempt.savedLayoutFailed(
    file: flow.file,
    text: text,
    builtInParsers: [for (var parser in statementIssuerParsers) parser.id],
    template: stored.template,
    parse: flow.setup.pdf!,
    totals: current.totals,
    decimals:
        (await database.getWalletInstanceOrNull(account.walletFk))?.decimals ??
        2,
  );
  StatementReadAttempt? _misread;

  // Asks Gemini for a new layout and previews the statement as it reads it. The import then puts
  // it in place of the stored template.
  Future<void> askForNewLayout() async {
    StatementPreview? current = preview;
    if (current == null || importing || result != null) return;
    TemplateStatementParser? stored = misreadBy(current);
    if (stored == null) return;
    StatementReadAttempt attempt = await misreadAttempt(
      current,
      stored,
      flow.pdfText!,
    );
    if (!mounted) return;
    StatementLayoutResult? layout = await askAiForNewLayout(
      context,
      attempt,
    );
    if (layout == null || !mounted) return;
    setState(() {
      flow.setup = StatementSetup.pdf(
        layout.parse!,
        pendingTemplate: layout.template,
        replacesTemplatePk: stored.templatePk,
      );
      // The new layout's totals passed for the period it read, so the preview starts from that.
      periodStart = null;
      periodEnd = null;
      preview = null;
      effect = null;
    });
    await load();
  }

  Future<void> sendMisreadStatement() async {
    StatementPreview? current = preview;
    if (current == null || importing || result != null) return;
    TemplateStatementParser? stored = misreadBy(current);
    if (stored == null) return;
    StatementReadAttempt attempt = await misreadAttempt(
      current,
      stored,
      flow.pdfText!,
    );
    if (mounted) await sendStatementToDevelopers(context, attempt);
  }

  void reviewRows() {
    BuildContext? rows = rowsKey.currentContext;
    if (rows == null) return;
    Scrollable.ensureVisible(
      rows,
      duration: const Duration(milliseconds: 400),
      curve: Curves.easeInOutCubicEmphasized,
    );
  }

  String money(double amount, {bool plus = false}) =>
      externalAmountText(context, amount, account: account, plus: plus);

  // The merchant name the import will give the row: a rename rule's name, else the cleaned
  // counterparty.
  String rowName(ParsedRow row) {
    String counterparty = (row.counterparty ?? "").trim();
    if (counterparty.isEmpty) return (row.note ?? "").trim();
    RenameRule? rule = winningRule(
      merchantKeyOf(counterparty) ?? "",
      account.externalAccountPk,
      renameRuleAppliesToExternalRows,
      rules,
    );
    return rule?.displayName ?? fallbackMerchantName(counterparty);
  }

  @override
  Widget build(BuildContext context) {
    StatementPreview? current = preview;
    bool done = result != null;
    return PopScope(
      canPop: !done,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) popRoute(context, StatementPreviewExit.closed);
      },
      child: PageFramework(
        title: (flow.shared?.count ?? 1) > 1
            ? "shared-statement-of".tr(
                args: [
                  flow.shared!.number.toString(),
                  flow.shared!.count.toString(),
                ],
              )
            : "statement-preview-title".tr(),
        scrollController: scroll,
        dragDownToDismiss: true,
        horizontalPaddingConstrained: true,
        staticOverlay: current == null ? null : bottomActions(current),
        listWidgets: current == null
            ? [
                Padding(
                  padding: const EdgeInsetsDirectional.all(40),
                  child: Center(child: CircularProgressIndicator()),
                ),
              ]
            : [
                if (flow.shared != null) accountTile(),
                summaryCard(current),
                periodTile(current),
                parserTile(),
                totalsCard(current),
                ...notices(current),
                if (firstUpload && flow.keepChoice == null && !done)
                  keepFileCard(),
                if (current.hasRows)
                  ExternalSectionHeader(key: rowsKey, title: "statement-preview-rows".tr()),
                for (int i = 0; i < current.parse.rows.length; i++)
                  statementRow(i, current.parse.rows[i]),
                ...others(),
                SizedBox(
                  height: 130 * MediaQuery.textScalerOf(context).scale(1),
                ),
              ],
      ),
    );
  }

  // Imports a shared statement into another account. The upload starts again there, because the format, the
  // password and what the import would do belong to an account.
  Future<void> changeAccount() async {
    if (importing || result != null) return;
    ExternalAccount? picked = await pickStatementAccount(
      context,
      fileName: flow.file.name,
      sameFormat: flow.shared?.sameFormat ?? const {},
      currentPk: account.externalAccountPk,
    );
    if (picked == null || !mounted || importing || result != null) return;
    if (picked.externalAccountPk == account.externalAccountPk) return;
    flow.changeTo = picked;
    popRoute(context, StatementPreviewExit.changeAccount);
  }

  Widget accountTile() {
    return SettingsContainer(
      key: const ValueKey("statement-preview-account"),
      title: shadowAccountName(context, account),
      description: "external-account".tr(),
      icon: externalIcon(
        Icons.account_balance_outlined,
        Icons.account_balance_rounded,
      ),
      afterWidget: result != null
          ? null
          : Tooltip(
              message: "change".tr(),
              child: Icon(
                externalIcon(Icons.edit_outlined, Icons.edit_rounded),
                color: Theme.of(context).colorScheme.secondary,
              ),
            ),
      onTap: result != null ? null : changeAccount,
    );
  }

  Widget periodTile(StatementPreview current) {
    return SettingsContainer(
      key: ValueKey("statement-preview-period"),
      title: formatExternalPeriod(current.periodStart, current.periodEnd),
      description: periodStart == null
          ? "statement-preview-period-from-rows".tr()
          : "statement-preview-period-chosen".tr(),
      icon: externalIcon(Icons.date_range_outlined, Icons.date_range_rounded),
      onTap: result == null ? pickPeriod : null,
    );
  }

  Widget parserTile() {
    // A PDF statement is read by its issuer's built-in parser, which has no columns to change.
    if (flow.setup.pdf case PdfStatementParse pdf) {
      return SettingsContainer(
        key: ValueKey("statement-preview-parser"),
        title: flow.file.name,
        description: flow.setup.replacesTemplatePk != null
            ? "statement-pdf-read-by-new-gemini".tr(args: [pdf.parser.name])
            : flow.setup.pendingTemplate != null
            ? "statement-pdf-read-by-gemini".tr(args: [pdf.parser.name])
            : pdf.parser is TemplateStatementParser
            ? "statement-pdf-read-by-template".tr(args: [pdf.parser.name])
            : "statement-pdf-read-by".tr(args: [pdf.parser.name]),
        icon: externalSourceKindIcon(ExternalSourceKind.statement),
      );
    }
    return SettingsContainer(
      key: ValueKey("statement-preview-parser"),
      title: flow.file.name,
      description: flow.setup.fromSavedTemplate && !flow.columnsShown
          ? "statement-preview-saved-format".tr()
          : "statement-preview-chosen-columns".tr(),
      icon: externalSourceKindIcon(ExternalSourceKind.statement),
      afterWidget: result != null
          ? null
          : Tooltip(
              message: "statement-preview-change-columns".tr(),
              child: Icon(
                externalIcon(Icons.edit_outlined, Icons.edit_rounded),
                color: Theme.of(context).colorScheme.secondary,
              ),
            ),
      onTap: result != null
          ? null
          : () => popRoute(context, StatementPreviewExit.editColumns),
    );
  }

  String totalLabel(StatementTotalKind kind) => switch (kind) {
    StatementTotalKind.opening => "statement-preview-opening".tr(),
    StatementTotalKind.debits => "statement-preview-debits".tr(),
    StatementTotalKind.credits => "statement-preview-credits".tr(),
    StatementTotalKind.closing => "statement-preview-closing".tr(),
  };

  // The figures of the totals check, each ✓ or ✗ when it can be checked, and the verdict.
  Widget totalsCard(StatementPreview current) {
    StatementTotalsResult totals = current.totals;
    StatementTotalLine? failure = totals.firstFailure;
    String verdict = switch (totals.check) {
      ExternalTotalsCheck.passed => "statement-preview-totals-pass".tr(),
      ExternalTotalsCheck.notApplicable => "statement-preview-totals-none".tr(),
      _ => "statement-preview-totals-failed".tr(
        namedArgs: {
          "line": totalLabel(failure!.kind),
          "statement": money(failure.statement!),
          "rows": money(failure.rows!),
          "missing": money(totals.missing!),
        },
      ),
    };
    StatementChain? chain = current.chain;
    return ExternalCard(
      key: ValueKey("statement-preview-totals"),
      borderColor: current.totalsFailed
          ? getColor(context, "warningOrange")
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // The previous statement's closing balance, which this one's opening continues.
          if (chain != null)
            StatementTotalRow(
              key: ValueKey("statement-total-previous"),
              label: "statement-pdf-previous-closing".tr(),
              value: chain.previousClosing,
              rows: null,
              passed: chain.chained,
              format: money,
            ),
          for (StatementTotalLine line in totals.lines)
            StatementTotalRow(
              key: ValueKey("statement-total-${line.kind.name}"),
              label: totalLabel(line.kind),
              value: line.statement ?? line.rows,
              rows: line.passed == false ? line.rows : null,
              passed: line.passed,
              format: money,
            ),
          SizedBox(height: 6),
          TextFont(
            key: ValueKey("statement-preview-verdict"),
            text: verdict,
            fontSize: 14,
            maxLines: 6,
            textColor: switch (totals.check) {
              ExternalTotalsCheck.passed => getColor(context, "incomeAmount"),
              ExternalTotalsCheck.notApplicable => getColor(
                context,
                "textLight",
              ),
              _ => getColor(context, "warningOrange"),
            },
          ),
          if (chain != null) chainLine(current, chain),
          if (current.totalsFailed && result == null) ...[
            if (misreadBy(current) case TemplateStatementParser stored)
              newLayoutActions(stored),
            failedActions(),
          ],
        ],
      ),
    );
  }

  // Whether this statement continues the previous one: which statement it continues, or the
  // warning that a statement may be missing in between.
  Widget chainLine(StatementPreview current, StatementChain chain) {
    ExternalImport previous = chain.previous;
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 4),
      child: TextFont(
        key: ValueKey("statement-preview-chained"),
        text: chain.chained
            ? "statement-pdf-chain-ok".tr(
                namedArgs: {
                  "period": formatExternalPeriod(
                    previous.periodStart,
                    previous.periodEnd,
                  ),
                },
              )
            : "statement-preview-chained".tr(
                namedArgs: {
                  "closing": money(chain.previousClosing),
                  "opening": money(current.totals.openingBalance!),
                },
              ),
        fontSize: 13,
        maxLines: 5,
        textColor: chain.chained
            ? getColor(context, "textLight")
            : getColor(context, "warningOrange"),
      ),
    );
  }

  // Asking for a new layout and sending the statement to the developers, for a stored layout whose
  // rows don't add up.
  Widget newLayoutActions(TemplateStatementParser stored) => AiFeatureBuilder(
        feature: AiFeature.statementScan,
        builder: (context, shown) => _newLayoutActions(stored, offersAi: shown),
      );

  Widget _newLayoutActions(TemplateStatementParser stored, {required bool offersAi}) {
    return Padding(
      key: ValueKey("statement-preview-new-layout"),
      padding: const EdgeInsetsDirectional.only(top: 8, bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            text: (offersAi
                    ? "statement-preview-new-layout-description"
                    : "statement-preview-new-layout-description-no-ai")
                .tr(args: [stored.name]),
            fontSize: 13,
            maxLines: 8,
            textColor: getColor(context, "textLight"),
          ),
          SizedBox(height: 8),
          if (offersAi) ...[
            Button(
              key: ValueKey("statement-preview-ask-gemini"),
              expandedLayout: true,
              label: "statement-preview-ask-new-format".tr(),
              onTap: askForNewLayout,
            ),
            SizedBox(height: 8),
          ],
          Button(
            key: ValueKey("statement-preview-send-to-developers"),
            expandedLayout: true,
            label: "diagnostics-send-to-developers".tr(),
            color: Theme.of(context).colorScheme.secondaryContainer,
            textColor: Theme.of(context).colorScheme.onSecondaryContainer,
            onTap: sendMisreadStatement,
          ),
        ],
      ),
    );
  }

  // Review Rows and Cancel, under a failed totals check. Import Anyway sits at the bottom.
  Widget failedActions() {
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            text: "statement-preview-import-anyway-description".tr(),
            fontSize: 13,
            maxLines: 4,
            textColor: getColor(context, "textLight"),
          ),
          SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              Button(
                key: ValueKey("statement-preview-review-rows"),
                flexibleLayout: true,
                label: "statement-preview-review-rows".tr(),
                onTap: reviewRows,
              ),
              Button(
                key: ValueKey("statement-preview-cancel"),
                flexibleLayout: true,
                label: "cancel".tr(),
                color: Theme.of(context).colorScheme.tertiaryContainer,
                textColor: Theme.of(context).colorScheme.onTertiaryContainer,
                onTap: () => popRoute(context, StatementPreviewExit.closed),
              ),
            ],
          ),
        ],
      ),
    );
  }

  List<Widget> notices(StatementPreview current) {
    Color warning = getColor(context, "warningOrange");
    Color faint = getColor(context, "textLight");
    return [
      if (current.sameFile != null)
        StatementNotice(
          key: ValueKey("statement-preview-same-file"),
          text: (effect?.effect.changesNothing ?? true
                  ? "statement-preview-same-file"
                  : "statement-preview-same-file-changes")
              .tr(
            namedArgs: {
              "date": getWordedDateShort(
                current.sameFile!.dateCreated,
                includeYear:
                    current.sameFile!.dateCreated.year != DateTime.now().year,
                showTodayTomorrow: false,
              ),
            },
          ),
          color: faint,
        ),
      if (current.parse.issues.isNotEmpty) skippedCard(current.parse.issues),
      if (current.pdfIssues.isNotEmpty) skippedPdfLines(current.pdfIssues),
      if (!current.hasRows)
        StatementNotice(
          key: ValueKey("statement-preview-no-rows"),
          text: "statement-preview-no-rows".tr(),
          color: warning,
        ),
      if (result == null && (effect?.awaiting.isNotEmpty ?? false))
        StatementNotice(
          key: ValueKey("statement-preview-awaiting"),
          text: (effect!.awaiting.length == 1
                  ? "statement-preview-awaiting-one"
                  : "statement-preview-awaiting")
              .tr(namedArgs: {
            "count": effect!.awaiting.length.toString(),
            "days": reviewDateRange(effect!.awaiting.map((x) => x.eventDate)),
            "amount": externalRowsTotal(
                  context,
                  [for (ExternalTransaction x in effect!.awaiting) (x, account)],
                )?.text ??
                "–",
          }),
          color: faint,
        ),
      if (importError != null)
        StatementNotice(
          text: importError!,
          color: getColor(context, "expenseAmount"),
        ),
    ];
  }

  String issueReason(StatementRowProblem problem) => switch (problem) {
    StatementRowProblem.noDate => "statement-preview-issue-no-date".tr(),
    StatementRowProblem.unreadableDate =>
      "statement-preview-issue-unreadable-date".tr(),
    StatementRowProblem.noAmount => "statement-preview-issue-no-amount".tr(),
    StatementRowProblem.unreadableAmount =>
      "statement-preview-issue-unreadable-amount".tr(),
  };

  // The lines the parser left out: how many, and the first few with their reasons and cells.
  Widget skippedCard(List<StatementRowIssue> issues) {
    const int shown = 5;
    StatementTable table = flow.setup.table;
    return ExternalCard(
      key: ValueKey("statement-preview-skipped"),
      borderColor: getColor(context, "warningOrange"),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFont(
            text: issues.length == 1
                ? "statement-preview-skipped-one".tr()
                : "statement-preview-skipped".tr(
                    namedArgs: {"count": issues.length.toString()},
                  ),
            fontSize: 14,
            fontWeight: FontWeight.bold,
            maxLines: 3,
            textColor: getColor(context, "warningOrange"),
          ),
          for (StatementRowIssue issue in issues.take(shown))
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 4),
              child: TextFont(
                text:
                    "statement-preview-issue-line".tr(
                      namedArgs: {
                        "line": (issue.row + 1).toString(),
                        "reason": issueReason(issue.problem),
                      },
                    ) +
                    " · " +
                    [
                      for (SheetCell cell in table.rows[issue.row])
                        if (!cell.isBlank)
                          cell.text.replaceAll(RegExp(r'\s+'), " ").trim(),
                    ].join("; "),
                fontSize: 13,
                maxLines: 3,
                textColor: getColor(context, "textLight"),
              ),
            ),
          if (issues.length > shown)
            TextFont(
              text: "…",
              fontSize: 13,
              textColor: getColor(context, "textLight"),
            ),
        ],
      ),
    );
  }

  // The lines of a PDF statement that look like transactions but couldn't be read, as printed.
  Widget skippedPdfLines(List<String> lines) {
    const int shown = 5;
    return ExternalCard(
      key: ValueKey("statement-preview-skipped"),
      borderColor: getColor(context, "warningOrange"),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFont(
            text: lines.length == 1
                ? "statement-preview-skipped-one".tr()
                : "statement-preview-skipped".tr(
                    namedArgs: {"count": lines.length.toString()},
                  ),
            fontSize: 14,
            fontWeight: FontWeight.bold,
            maxLines: 3,
            textColor: getColor(context, "warningOrange"),
          ),
          for (String line in lines.take(shown))
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 4),
              child: TextFont(
                text: line.replaceAll(RegExp(r'\s+'), " ").trim(),
                fontSize: 13,
                maxLines: 3,
                textColor: getColor(context, "textLight"),
              ),
            ),
          if (lines.length > shown)
            TextFont(
              text: "…",
              fontSize: 13,
              textColor: getColor(context, "textLight"),
            ),
        ],
      ),
    );
  }

  // The choice of the copy to keep, offered at the source's first upload. A protected
  // PDF also offers the decrypted copy.
  Widget keepFileCard() {
    return ExternalCard(
      key: ValueKey("statement-preview-keep-file"),
      child: StatementKeepChoice(
        accountName: shadowAccountName(context, account),
        selected: keep,
        offerDecrypted: flow.file.protected,
        onChanged: (value) => setState(() => keep = value),
      ),
    );
  }

  // What the import does, or what it did once it ran, and then where the file stands.
  Widget summaryCard(StatementPreview current) {
    ExternalImportResult? imported = result;
    return ExternalCard(
      key: ValueKey(imported == null ? "statement-preview-summary" : "statement-preview-result"),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            text: imported == null
                ? externalCount("statement-source-rows", current.parse.rows.length)
                : "statement-preview-imported".tr(),
            fontSize: 17,
            fontWeight: FontWeight.bold,
            maxLines: 2,
          ),
          if (effect == null)
            ImportPreviewFailed(onRetry: load)
          else
            ImportChangeCounts(effect: effect!.effect, outdated: tries.slow),
          if (imported != null) fileStatus(),
        ],
      ),
    );
  }

  Widget statementRow(int index, ParsedRow row) => ImportPreviewRow(
        key: ValueKey("statement-preview-row-$index"),
        name: rowName(row),
        printed: [
          row.counterparty,
          row.note,
        ].whereType<String>().where((text) => text.trim().isNotEmpty).join(" · "),
        day: statementRowDay(row),
        amount: row.amount ?? row.originalAmount ?? 0,
        amountText: row.amount != null
            ? money(row.amount!, plus: true)
            : row.originalAmount == null || row.originalCurrency == null
            ? "–"
            : externalOriginalAmountText(context, row.originalAmount!, row.originalCurrency!),
        change: picks.changeOf(index, effect?.effect),
        taken: picks.takesRow(index),
        onToggle: result != null
            ? null
            : () => pick(() => picks.toggleRow(index, picks.changeOf(index, effect?.effect)!)),
      );

  // The transactions that only earlier statements listed and the import deletes, and those that it changes
  // because this one doesn't list them.
  List<Widget> others() => [
        for (var (ImportChange change, String reason) in const [
          (ImportChange.deleted, "statement-preview-deleted-reason"),
          (ImportChange.changed, "statement-preview-changed-reason"),
        ])
          ...importOthers(
            context,
            picks.others(effect?.effect),
            change,
            reason: reason.tr(),
            row: storedRow,
          ),
      ];

  Widget storedRow(ImportedTransaction other) {
    ExternalTransaction x = other.after ?? other.before!;
    return ImportPreviewRow(
      key: ValueKey("statement-preview-other-" + x.externalTransactionPk),
      taken: picks.takesOther(other),
      onToggle: result != null ? null : () => pick(() => picks.toggleOther(other)),
      name: externalTransactionName(x),
      day: x.eventDate,
      amount: x.amount ?? x.originalAmount ?? 0,
      amountText: externalRowAmountText(context, x, account: account),
      status: x.status,
      change: other,
    );
  }

  Widget fileStatus() {
    Color faint = getColor(context, "textLight");
    switch (fileState) {
      case _FileState.idle:
        return SizedBox.shrink();
      case _FileState.saving:
        return Padding(
          padding: const EdgeInsetsDirectional.only(top: 6),
          child: TextFont(
            key: ValueKey("statement-preview-file-saving"),
            text: "statement-preview-saving-file".tr(),
            fontSize: 13,
            maxLines: 2,
            textColor: faint,
          ),
        );
      case _FileState.saved:
        return Padding(
          padding: const EdgeInsetsDirectional.only(top: 6),
          child: ListenableBuilder(
            listenable: fileUploads,
            builder: (context, _) => TextFont(
              key: ValueKey("statement-preview-file-saved"),
              text: [
                "statement-preview-file-kept".tr(args: [storageConnection?.place ?? ""]),
                fileStatusText(keptFile!),
              ].nonNulls.join(" · "),
              fontSize: 13,
              maxLines: 4,
              textColor: faint,
            ),
          ),
        );
      case _FileState.noStorage:
        return fileProblem(
          "statement-preview-file-no-storage".tr(),
          key: "statement-preview-connect-storage",
          label: "connect-storage".tr(),
          onTap: connectStorage,
        );
      case _FileState.failed:
        return fileProblem(
          "statement-preview-file-not-kept".tr(),
          key: "statement-preview-retry-upload",
          label: "statement-preview-try-again".tr(),
          onTap: () => saveFile(result!.importPk!),
        );
    }
  }

  // Why the file isn't kept, and the button that helps.
  Widget fileProblem(String text, {required String key, required String label, required VoidCallback onTap}) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFont(
            key: ValueKey("statement-preview-file-failed"),
            text: text,
            fontSize: 13,
            maxLines: 4,
            textColor: getColor(context, "warningOrange"),
          ),
          SizedBox(height: 6),
          Button(
            key: ValueKey(key),
            flexibleLayout: true,
            label: label,
            onTap: onTap,
          ),
        ],
      ),
    );
  }

  // The bottom buttons: Import, or Import Anyway when the totals failed, and after the import, See
  // Transactions and Done.
  Widget bottomActions(StatementPreview current) {
    Widget actions;
    if (result != null) {
      actions = BottomButtonPair(
        other: BottomButton(
          key: ValueKey("statement-preview-see-transactions"),
          label: "statement-preview-see-transactions".tr(),
          color: Theme.of(context).colorScheme.tertiaryContainer,
          textColor: Theme.of(context).colorScheme.onTertiaryContainer,
          onTap: () => popRoute(context, StatementPreviewExit.showTransactions),
        ),
        main: BottomButton(
          key: ValueKey("statement-preview-done"),
          label: "done".tr(),
          onTap: () => popRoute(context, StatementPreviewExit.closed),
        ),
      );
    } else if (current.totalsFailed) {
      actions = BottomButtonBar(
        main: BottomButton(
          key: ValueKey("statement-preview-import-anyway"),
          label: "statement-preview-import-anyway".tr(),
          disabled: importing ||
              !current.hasRows ||
              effect == null ||
              picks.rowsLeftOut == current.parse.rows.length,
          loading: tries.slow,
          onTap: () => runImport(accepted: true),
        ),
      );
    } else {
      int count = current.parse.rows.length - picks.rowsLeftOut;
      actions = BottomButtonBar(
        main: BottomButton(
          key: ValueKey("statement-preview-import"),
          label: count == 1
              ? "statement-preview-import-one".tr()
              : "statement-preview-import".tr(
                  namedArgs: {"count": count.toString()},
                ),
          disabled: importing || !current.hasRows || effect == null || count == 0,
          loading: tries.slow,
          onTap: runImport,
        ),
      );
    }
    return Align(
      alignment: AlignmentDirectional.bottomCenter,
      child: actions,
    );
  }
}

// One figure of the totals check: its label, the value, and ✓ or ✗. A failed figure shows what
// the rows give below it.
class StatementTotalRow extends StatelessWidget {
  const StatementTotalRow({
    required this.label,
    required this.value,
    required this.rows,
    required this.passed,
    required this.format,
    super.key,
  });

  final String label;
  final double? value;
  // What the rows give, shown under a failed figure.
  final double? rows;
  final bool? passed;
  final String Function(double amount) format;

  @override
  Widget build(BuildContext context) {
    Color? markColor = passed == null
        ? null
        : passed!
        ? getColor(context, "incomeAmount")
        : getColor(context, "expenseAmount");
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: TextFont(text: label, fontSize: 15, maxLines: 2)),
              SizedBox(width: 8),
              Expanded(
                child: TextFont(
                  text: value == null ? "–" : format(value!),
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  textAlign: TextAlign.end,
                  maxLines: 2,
                ),
              ),
              SizedBox(
                width: 24,
                child: TextFont(
                  text: passed == null ? "" : (passed! ? "✓" : "✗"),
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  textAlign: TextAlign.end,
                  textColor: markColor,
                ),
              ),
            ],
          ),
          if (rows != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 24),
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextFont(
                  text: "statement-preview-in-rows".tr(
                    namedArgs: {"amount": format(rows!)},
                  ),
                  fontSize: 13,
                  maxLines: 2,
                  textAlign: TextAlign.end,
                  textColor: getColor(context, "expenseAmount"),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// A line of the preview that says something about the whole statement.
class StatementNotice extends StatelessWidget {
  const StatementNotice({required this.text, required this.color, super.key});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 18,
        vertical: 6,
      ),
      child: TextFont(text: text, fontSize: 14, maxLines: 8, textColor: color),
    );
  }
}

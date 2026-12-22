import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/statementPasswordSheet.dart'
    show StatementKeepChoice;
import 'package:budget/pages/external/statementTemplateFlow.dart';
import 'package:budget/pages/external/statementUploadPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/driveFolders.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/issuers/issuers.dart'
    show PdfStatementParse, StatementIssuerParser, statementIssuerParsers;
import 'package:budget/struct/external/merge.dart' show merchantKeyOf;
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/pdfText.dart' show PdfStatementText;
import 'package:budget/struct/external/statementDiagnostics.dart';
import 'package:budget/struct/external/statementFiles.dart';
import 'package:budget/struct/external/previewMatches.dart';
import 'package:budget/struct/external/statementImport.dart';
import 'package:budget/widgets/externalMatchCard.dart' show reviewDateRange;
import 'package:budget/struct/external/statementTableParser.dart';
import 'package:budget/struct/external/statementTextTemplate.dart';
import 'package:budget/struct/external/statementTotals.dart';
import 'package:budget/struct/external/xlsxRows.dart' show SheetCell;
import 'package:budget/struct/merchantNames.dart' show fallbackMerchantName;
import 'package:budget/struct/renameRules.dart' show RenameRule, winningRule;
import 'package:budget/struct/uploadAttachment.dart' show driveFileApi;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/saveBottomButton.dart' show AddGradientOnTop;
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Returns the Drive that statement files go to, signing in with Drive access when needed. Tests
// replace it with a fake.
Future<DriveFiles> Function() statementDriveFiles = () async =>
    DriveApiFiles(await driveFileApi());

// Where the statement file stands after the import.
enum _FileState { idle, saving, saved, failed }

// The statement preview (EA-08, EA-09): the period, how the file was read, the totals check, the
// notices, the rows and the rows left out, then Import. After the import the page shows the result
// line and saves the file to Drive. Pops a StatementPreviewExit.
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
  late ExternalKeptCopy keep = flow.keepChoice ?? ExternalKeptCopy.original;
  bool importing = false;
  // What the rows would match, and the payments that wait for the next statement (EA-08, EA-42).
  StatementPreviewMatches? matches;
  String? importError;
  ExternalImportResult? result;
  _FileState fileState = _FileState.idle;
  StatementUpload? upload;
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

  Future<void> load() async {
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
    );
    List<RenameRule> loadedRules = (await dao.getRules())
        .map(renameRuleOf)
        .toList();
    ExternalSource source =
        await dao.getSource(flow.source.externalSourcePk) ?? flow.source;
    StatementPreviewMatches nextMatches = await previewMatches(
      database,
      account,
      next.parse.rows,
      next.periodEnd,
    );
    if (!mounted) return;
    setState(() {
      preview = next;
      matches = nextMatches;
      rules = loadedRules;
      firstUpload = !dao.configOf(source).containsKey("keepFiles");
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
    ExternalImportResult imported;
    try {
      if (firstUpload) {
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

  // Saves the statement file in Drive when the source keeps files. A failure leaves the import in
  // place and offers Try Again.
  Future<void> saveFile(String importPk) async {
    ExternalSource source =
        await dao.getSource(flow.source.externalSourcePk) ?? flow.source;
    if (keptCopyOf(dao.configOf(source)) == ExternalKeptCopy.none || !mounted)
      return;
    setState(() => fileState = _FileState.saving);
    try {
      StatementUpload? saved = await keepStatementFile(
        database,
        await statementDriveFiles(),
        account: account,
        source: source,
        importPk: importPk,
        file: flow.file,
        periodEnd: preview!.periodEnd,
      );
      if (!mounted) return;
      setState(() {
        upload = saved;
        fileState = saved == null ? _FileState.idle : _FileState.saved;
      });
    } catch (e) {
      if (mounted) setState(() => fileState = _FileState.failed);
    }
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
    StatementLayoutResult? layout = await askGeminiForNewLayout(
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
      matches = null;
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
        title: "statement-preview-title".tr(),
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
                if (result != null) resultCard(current, result!),
                periodTile(current),
                parserTile(),
                totalsCard(current),
                ...notices(current),
                if (firstUpload && flow.keepChoice == null && !done)
                  keepFileCard(),
                rowsHeader(current),
                for (int i = 0; i < current.parse.rows.length; i++)
                  StatementPreviewRow(
                    key: ValueKey("statement-preview-row-$i"),
                    state: result == null ? matches?.states.elementAtOrNull(i) : null,
                    row: current.parse.rows[i],
                    name: rowName(current.parse.rows[i]),
                    amount: current.parse.rows[i].amount == null
                        ? null
                        : money(current.parse.rows[i].amount!, plus: true),
                  ),
                SizedBox(
                  height: 130 * MediaQuery.textScalerOf(context).scale(1),
                ),
              ],
      ),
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
  Widget newLayoutActions(TemplateStatementParser stored) {
    return Padding(
      key: ValueKey("statement-preview-new-layout"),
      padding: const EdgeInsetsDirectional.only(top: 8, bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            text: "statement-preview-new-layout-description".tr(
              args: [stored.name],
            ),
            fontSize: 13,
            maxLines: 8,
            textColor: getColor(context, "textLight"),
          ),
          SizedBox(height: 8),
          Button(
            key: ValueKey("statement-preview-ask-gemini"),
            expandedLayout: true,
            label: "statement-preview-ask-new-format".tr(),
            onTap: askForNewLayout,
          ),
          SizedBox(height: 8),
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
          text: "statement-preview-same-file".tr(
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
      if (result == null && (matches?.awaiting.isNotEmpty ?? false))
        StatementNotice(
          key: ValueKey("statement-preview-awaiting"),
          text: (matches!.awaiting.length == 1
                  ? "statement-preview-awaiting-one"
                  : "statement-preview-awaiting")
              .tr(namedArgs: {
            "count": matches!.awaiting.length.toString(),
            "days": reviewDateRange(matches!.awaiting.map((x) => x.eventDate)),
            "amount": money(matches!.awaitingTotal),
          }),
          color: faint,
        ),
      if (current.replacedRows > 0 && result == null)
        StatementNotice(
          key: ValueKey("statement-preview-replaces"),
          text:
              (current.replacedRows == 1
                      ? "statement-preview-replaces-one"
                      : "statement-preview-replaces")
                  .tr(
                    namedArgs: {
                      "count": current.replacedRows.toString(),
                      "period": formatExternalPeriod(
                        current.periodStart,
                        current.periodEnd,
                      ),
                    },
                  ),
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

  // The choice of the copy to keep in Drive, offered at the source's first upload. A protected
  // PDF also offers the decrypted copy.
  Widget keepFileCard() {
    return ExternalCard(
      key: ValueKey("statement-preview-keep-file"),
      child: StatementKeepChoice(
        accountName: account.name,
        selected: keep,
        offerDecrypted: flow.file.protected,
        onChanged: (value) => setState(() => keep = value),
      ),
    );
  }

  Widget rowsHeader(StatementPreview current) {
    return Padding(
      key: rowsKey,
      padding: const EdgeInsetsDirectional.only(
        start: 18,
        end: 18,
        top: 14,
        bottom: 4,
      ),
      child: TextFont(
        text: [
          "statement-preview-rows".tr(),
          current.parse.rows.length.toString(),
          if (result == null && matches != null) ...[
            "statement-preview-count-in-cashcaval".tr(
                args: [matches!.count(PreviewMatchState.inCashcaval).toString()]),
            "statement-preview-count-new".tr(
                args: [matches!.count(PreviewMatchState.newRow).toString()]),
            if (matches!.count(PreviewMatchState.check) > 0)
              "statement-preview-count-check".tr(
                  args: [matches!.count(PreviewMatchState.check).toString()]),
          ],
        ].join(" · "),
        maxLines: 3,
        fontSize: 15,
        fontWeight: FontWeight.bold,
        textColor: Theme.of(context).colorScheme.primary,
      ),
    );
  }

  // The result of the import: "31 rows · 5 new", and where the file stands in Drive.
  Widget resultCard(StatementPreview current, ExternalImportResult imported) {
    int rows = current.parse.rows.length;
    String newCount = imported.newTransactions.toString();
    return ExternalCard(
      key: ValueKey("statement-preview-result"),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFont(
            text: "statement-preview-imported".tr(),
            fontSize: 17,
            fontWeight: FontWeight.bold,
            maxLines: 2,
          ),
          SizedBox(height: 2),
          TextFont(
            key: ValueKey("statement-preview-result-line"),
            text: rows == 1
                ? "statement-preview-result-one".tr(
                    namedArgs: {"new": newCount},
                  )
                : "statement-preview-result".tr(
                    namedArgs: {"rows": rows.toString(), "new": newCount},
                  ),
            fontSize: 15,
            maxLines: 2,
          ),
          if (imported.changedNothing)
            TextFont(
              text: "statement-preview-nothing-changed".tr(),
              fontSize: 13,
              maxLines: 3,
              textColor: getColor(context, "textLight"),
            ),
          fileStatus(),
        ],
      ),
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
          child: TextFont(
            key: ValueKey("statement-preview-file-saved"),
            text: "statement-preview-file-saved".tr(
              namedArgs: {"name": upload?.fileName ?? ""},
            ),
            fontSize: 13,
            maxLines: 3,
            textColor: faint,
          ),
        );
      case _FileState.failed:
        return Padding(
          padding: const EdgeInsetsDirectional.only(top: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFont(
                key: ValueKey("statement-preview-file-failed"),
                text: "statement-preview-file-failed".tr(),
                fontSize: 13,
                maxLines: 4,
                textColor: getColor(context, "warningOrange"),
              ),
              SizedBox(height: 6),
              Button(
                key: ValueKey("statement-preview-retry-upload"),
                flexibleLayout: true,
                label: "statement-preview-try-again".tr(),
                onTap: () => saveFile(result!.importPk!),
              ),
            ],
          ),
        );
    }
  }

  // The bottom buttons: Import, or Import Anyway when the totals failed, and after the import, See
  // Transactions and Done.
  Widget bottomActions(StatementPreview current) {
    List<Widget> buttons;
    if (result != null) {
      buttons = [
        Button(
          key: ValueKey("statement-preview-see-transactions"),
          label: "statement-preview-see-transactions".tr(),
          expandedLayout: true,
          color: Theme.of(context).colorScheme.tertiaryContainer,
          textColor: Theme.of(context).colorScheme.onTertiaryContainer,
          onTap: () => popRoute(context, StatementPreviewExit.showTransactions),
        ),
        Button(
          key: ValueKey("statement-preview-done"),
          label: "done".tr(),
          expandedLayout: true,
          onTap: () => popRoute(context, StatementPreviewExit.closed),
        ),
      ];
    } else if (current.totalsFailed) {
      buttons = [
        Button(
          key: ValueKey("statement-preview-import-anyway"),
          label: "statement-preview-import-anyway".tr(),
          expandedLayout: true,
          disabled: importing || !current.hasRows,
          onTap: () => runImport(accepted: true),
        ),
      ];
    } else {
      int count = current.parse.rows.length;
      buttons = [
        Button(
          key: ValueKey("statement-preview-import"),
          label: count == 1
              ? "statement-preview-import-one".tr()
              : "statement-preview-import".tr(
                  namedArgs: {"count": count.toString()},
                ),
          expandedLayout: true,
          disabled: importing || !current.hasRows,
          onTap: runImport,
        ),
      ];
    }
    bool stacked = MediaQuery.textScalerOf(context).scale(14) / 14 > 1.35;
    return Align(
      alignment: AlignmentDirectional.bottomCenter,
      child: AddGradientOnTop(
        child: Padding(
          padding: EdgeInsetsDirectional.only(
            start: 13,
            end: 13,
            bottom: 10 + MediaQuery.viewPaddingOf(context).bottom,
          ),
          child: stacked || buttons.length == 1
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (int i = 0; i < buttons.length; i++) ...[
                      if (i > 0) SizedBox(height: 8),
                      buttons[i],
                    ],
                  ],
                )
              : Row(
                  children: [
                    for (int i = 0; i < buttons.length; i++) ...[
                      if (i > 0) SizedBox(width: 10),
                      Expanded(child: buttons[i]),
                    ],
                  ],
                ),
        ),
      ),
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
              Flexible(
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

// One row of the statement as the import will read it: the merchant name, the text the statement
// printed when it differs, the posting day, and the amount.
class StatementPreviewRow extends StatelessWidget {
  const StatementPreviewRow({
    required this.row,
    required this.name,
    required this.amount,
    this.state,
    super.key,
  });

  // What the row would match before the import, or null.
  final PreviewMatchState? state;
  final ParsedRow row;
  final String name;
  // The amount in the account's currency. Null for a row in another currency.
  final String? amount;

  @override
  Widget build(BuildContext context) {
    Color faint = getColor(context, "textLight");
    String raw = [
      row.counterparty,
      row.note,
    ].whereType<String>().where((text) => text.trim().isNotEmpty).join(" · ");
    double value = row.amount ?? row.originalAmount ?? 0;
    String amountText =
        amount ??
        (row.originalAmount == null || row.originalCurrency == null
            ? "–"
            : externalOriginalAmountText(
                context,
                row.originalAmount!,
                row.originalCurrency!,
              ));
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 18,
        vertical: 5,
      ),
      child: ExternalAmountRow(
        leading: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextFont(text: name, fontSize: 15, maxLines: 2),
            if (raw.isNotEmpty && raw != name)
              TextFont(text: raw, fontSize: 12, maxLines: 2, textColor: faint),
            TextFont(
              text: getWordedDateShort(
                statementRowDay(row),
                includeYear: statementRowDay(row).year != DateTime.now().year,
                showTodayTomorrow: false,
              ),
              fontSize: 12,
              textColor: faint,
            ),
          ],
        ),
        trailing: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            TextFont(
              text: amountText,
              fontSize: 15,
              fontWeight: FontWeight.bold,
              textAlign: TextAlign.end,
              maxLines: 2,
              textColor: value < 0
                  ? getColor(context, "expenseAmount")
                  : getColor(context, "incomeAmount"),
            ),
            if (state != null)
              TextFont(
                key: ValueKey("statement-preview-state-" + state!.name),
                text: switch (state!) {
                  PreviewMatchState.inCashcaval => "statement-preview-state-in-cashcaval".tr(),
                  PreviewMatchState.newRow => "statement-preview-state-new".tr(),
                  PreviewMatchState.check => "statement-preview-state-check".tr(),
                },
                fontSize: 12,
                textAlign: TextAlign.end,
                textColor: state == PreviewMatchState.check
                    ? getColor(context, "warningOrange")
                    : faint,
              ),
          ],
        ),
      ),
    );
  }
}

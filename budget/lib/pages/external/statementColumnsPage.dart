import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/statementPreviewPage.dart';
import 'package:budget/pages/external/statementUploadPage.dart';
import 'package:budget/struct/dateWords.dart';
import 'package:budget/struct/external/statementImport.dart';
import 'package:budget/struct/external/statementTableParser.dart';
import 'package:budget/struct/external/xlsxRows.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/importCSVDateFormat.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/recognizedLanguagesSetting.dart';
import 'package:budget/widgets/saveBottomButton.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The column mapping of a CSV or XLSX statement (EA-11): the sheet, a sample of the table, which
// column holds the date, the amounts, the description and the balance, the date format of text
// dates, the sign convention, and whether to save the mapping as the account's format. Edits go into
// the flow's StatementSetup. Continue opens the preview; the page pops the preview's exit once the
// upload is over.
class StatementColumnsPage extends StatefulWidget {
  const StatementColumnsPage({required this.flow, super.key});

  final StatementUploadFlow flow;

  @override
  State<StatementColumnsPage> createState() => _StatementColumnsPageState();
}

class _StatementColumnsPageState extends State<StatementColumnsPage> {
  StatementSetup get setup => widget.flow.setup;
  StatementTable get table => setup.table;
  StatementTableTemplate get template => setup.template;
  StatementColumns get columns => template.columns;

  late bool debitAndCredit = columns.usesDebitAndCredit;
  // The amount columns of the mode the user left, so switching back restores them.
  final Map<StatementColumn, int> leftAmounts = {};
  late final CsvDateFormatController dateFormat;

  @override
  void initState() {
    super.initState();
    widget.flow.saveTemplate = true;
    widget.flow.columnsShown = true;
    dateFormat = CsvDateFormatController(
      values: dateTexts(),
      preferDayFirst: widget.flow.preferDayFirst,
      locale: widget.flow.locale,
      words: widget.flow.words,
    );
    applyTemplateDateFormat();
    dateFormat.addListener(onDateFormatChanged);
  }

  @override
  void dispose() {
    dateFormat.removeListener(onDateFormatChanged);
    dateFormat.dispose();
    super.dispose();
  }

  int get headerRow {
    int? found = findTemplateHeaderRow(table, template);
    if (found != null) return found;
    return template.headerRow.clamp(
      0,
      table.rows.isEmpty ? 0 : table.rows.length - 1,
    );
  }

  int get width => table.rows.isEmpty ? 0 : table.rows.first.length;

  // The cells of `column` below the header row that hold something.
  List<SheetCell> valuesOf(int? column) => [
    for (int row = headerRow + 1; row < table.rows.length; row++)
      if (!table.cell(row, column).isBlank) table.cell(row, column),
  ];

  List<String> dateTexts() => [
    for (SheetCell cell in valuesOf(columns[StatementColumn.date]))
      if (cell.kind == SheetCellKind.text) cell.text,
  ];

  // What `otherLanguages` found, and the sheet, the date column and the words that it looked at.
  (int, int?, DateWords)? _checkedDates;
  List<String> _otherLanguages = const [];

  // The languages of dates that the recognized languages don't read, from the date column or, without one, from
  // the first rows of the table.
  List<String> get otherLanguages {
    int? column = columns[StatementColumn.date];
    (int, int?, DateWords) now = (setup.tableIndex, column, widget.flow.words);
    if (now != _checkedDates) {
      _checkedDates = now;
      _otherLanguages = languagesOfUnreadDays(
        column != null
            ? dateTexts().take(200)
            : [
                for (List<SheetCell> row in table.rows.skip(headerRow + 1).take(20))
                  for (SheetCell cell in row)
                    if (cell.kind == SheetCellKind.text && cell.text.length <= 40) cell.text,
              ],
        widget.flow.words,
      );
    }
    return _otherLanguages;
  }

  // The header names, with "Column 3" for a column whose header cell is blank.
  List<String> get headerLabels {
    List<SheetCell> header = headerRow < table.rows.length
        ? table.rows[headerRow]
        : const [];
    return [
      for (int i = 0; i < width; i++)
        i < header.length && !header[i].isBlank
            ? header[i].text.trim()
            : "statement-columns-column-n".tr(namedArgs: {"n": "${i + 1}"}),
    ];
  }

  // Shows the template's date format as the user's pattern when it differs from Cashcaval's guess, so a
  // guessed format still asks to be checked.
  void applyTemplateDateFormat() {
    String pattern = template.dateFormat.trim();
    dateFormat.setUserPattern(
      pattern.isNotEmpty && pattern != dateFormat.guess?.pattern ? pattern : "",
    );
  }

  void onDateFormatChanged() {
    String pattern = dateFormat.userPattern.trim();
    template.dateFormat = pattern.isNotEmpty
        ? pattern
        : dateFormat.guess?.pattern ?? "";
    if (mounted) setState(() {});
  }

  // Puts `field` in `index`, and takes the column away from any other field: a column holds one
  // thing.
  void assign(StatementColumn field, int? index) {
    setState(() {
      if (index != null) {
        for (StatementColumn other in StatementColumn.values) {
          if (other != field && columns[other] == index) columns[other] = null;
        }
      }
      columns[field] = index;
    });
    dateFormat.setValues(dateTexts());
  }

  void setDebitAndCredit(bool value) {
    if (value == debitAndCredit) return;
    List<StatementColumn> leaving = value
        ? [StatementColumn.amount]
        : [StatementColumn.debit, StatementColumn.credit];
    List<StatementColumn> coming = value
        ? [StatementColumn.debit, StatementColumn.credit]
        : [StatementColumn.amount];
    setState(() {
      debitAndCredit = value;
      for (StatementColumn field in leaving) {
        int? index = columns[field];
        if (index != null) leftAmounts[field] = index;
        columns[field] = null;
      }
      for (StatementColumn field in coming) {
        int? index = leftAmounts[field];
        if (index != null && !columns.indexes.containsValue(index))
          columns[field] = index;
      }
    });
  }

  void chooseSheet(int index) {
    if (index != setup.tableIndex) suggestColumns(index);
  }

  // Reads the dates in other languages. Columns are suggested again when no column was taken for the date,
  // because the languages before may be why.
  void setLanguages(List<String> languages) {
    widget.flow.words = DateWords.of(languages);
    if (columns[StatementColumn.date] == null) {
      suggestColumns(setup.tableIndex);
    } else {
      setState(() => dateFormat.setWords(widget.flow.words));
    }
  }

  // Takes a sheet of the file for the statement, with the columns that it seems to have.
  void suggestColumns(int index) {
    setState(() {
      setup.tableIndex = index;
      setup.template = suggestStatementTemplate(
        setup.tables[index],
        preferDayFirst: widget.flow.preferDayFirst,
        locale: widget.flow.locale,
        words: widget.flow.words,
      );
      debitAndCredit = columns.usesDebitAndCredit;
      leftAmounts.clear();
    });
    dateFormat.removeListener(onDateFormatChanged);
    dateFormat.setWords(widget.flow.words);
    dateFormat.setValues(dateTexts());
    applyTemplateDateFormat();
    dateFormat.addListener(onDateFormatChanged);
  }

  Future<void> pickColumn(
    StatementColumn field,
    String title, {
    bool optional = false,
  }) async {
    List<String> labels = headerLabels;
    await openBottomSheet(
      context,
      PopupFramework(
        title: title,
        child: RadioItems<int>(
          key: ValueKey("statement-column-choices"),
          initial: columns[field] ?? -1,
          items: [if (optional) -1, for (int i = 0; i < width; i++) i],
          displayFilter: (index) =>
              index < 0 ? "statement-columns-none".tr() : labels[index],
          getDescription: (index) {
            if (index < 0) return "";
            List<SheetCell> values = valuesOf(index);
            return values.isEmpty ? "" : values.first.text;
          },
          onChanged: (index) {
            assign(field, index < 0 ? null : index);
            popRoute(context);
          },
        ),
      ),
    );
  }

  Future<void> pickSheet() async {
    await openBottomSheet(
      context,
      PopupFramework(
        title: "statement-columns-sheet".tr(),
        child: RadioItems<int>(
          initial: setup.tableIndex,
          items: [for (int i = 0; i < setup.tables.length; i++) i],
          displayFilter: (index) => setup.tables[index].sheet ?? "",
          onChanged: (index) {
            chooseSheet(index);
            popRoute(context);
          },
        ),
      ),
    );
  }

  Future<void> pickSign() async {
    await openBottomSheet(
      context,
      PopupFramework(
        title: "statement-columns-sign".tr(),
        subtitle: "statement-columns-sign-description".tr(),
        child: RadioItems<StatementSignConvention>(
          initial: template.sign,
          items: StatementSignConvention.values,
          displayFilter: signLabel,
          onChanged: (sign) {
            setState(() => template.sign = sign);
            popRoute(context);
          },
        ),
      ),
    );
  }

  String signLabel(StatementSignConvention sign) => switch (sign) {
    StatementSignConvention.expensesNegative =>
      "statement-columns-expenses-negative".tr(),
    StatementSignConvention.expensesPositive =>
      "statement-columns-expenses-positive".tr(),
  };

  String problemField(StatementMappingProblem problem) => switch (problem) {
    StatementMappingProblem.noDate => "statement-columns-date".tr(),
    StatementMappingProblem.noAmount =>
      debitAndCredit
          ? "statement-columns-debit-credit".tr()
          : "statement-columns-amount".tr(),
    StatementMappingProblem.noDescription =>
      "statement-columns-description".tr(),
  };

  Future<void> proceed() async {
    StatementPreviewExit? exit = await pushRoute(
      context,
      StatementPreviewPage(flow: widget.flow),
    );
    if (!mounted) return;
    if (exit == StatementPreviewExit.closed ||
        exit == StatementPreviewExit.changeAccount ||
        exit == StatementPreviewExit.showTransactions) {
      popRoute(context, exit);
      return;
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    List<StatementMappingProblem> problems = columns.problems;
    return PageFramework(
      title: "statement-columns-title".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      staticOverlay: Align(
        alignment: AlignmentDirectional.bottomCenter,
        child: SaveBottomButton(
          key: ValueKey("statement-columns-continue"),
          label: "continue".tr(),
          disabled: problems.isNotEmpty,
          onTap: proceed,
        ),
      ),
      listWidgets: [
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          child: TextFont(
            text: "statement-columns-intro".tr(),
            fontSize: 14,
            maxLines: 5,
            textColor: getColor(context, "textLight"),
          ),
        ),
        SizedBox(height: 8),
        if (setup.tables.length > 1)
          SettingsContainer(
            key: ValueKey("statement-columns-sheet"),
            title: "statement-columns-sheet".tr(),
            description: table.sheet ?? "",
            icon: externalIcon(
              Icons.table_chart_outlined,
              Icons.table_chart_rounded,
            ),
            onTap: pickSheet,
          ),
        StatementSampleTable(
          rows: [
            for (
              int row = headerRow;
              row < table.rows.length && row <= headerRow + 3;
              row++
            )
              [for (SheetCell cell in table.rows[row]) cell.text],
          ],
        ),
        SizedBox(height: 6),
        ...dateFields(),
        amountModeSelector(),
        if (debitAndCredit) ...[
          columnField(
            StatementColumn.debit,
            "statement-columns-debit".tr(),
            icon: externalIcon(
              Icons.remove_circle_outline,
              Icons.remove_circle_rounded,
            ),
          ),
          columnField(
            StatementColumn.credit,
            "statement-columns-credit".tr(),
            icon: externalIcon(
              Icons.add_circle_outline,
              Icons.add_circle_rounded,
            ),
          ),
        ] else
          columnField(
            StatementColumn.amount,
            "statement-columns-amount".tr(),
            icon: externalIcon(Icons.payments_outlined, Icons.payments_rounded),
          ),
        columnField(
          StatementColumn.description,
          "statement-columns-description".tr(),
          icon: externalIcon(Icons.notes_outlined, Icons.notes_rounded),
        ),
        columnField(
          StatementColumn.balance,
          "statement-columns-balance".tr(),
          optional: true,
          icon: externalIcon(
            Icons.account_balance_wallet_outlined,
            Icons.account_balance_wallet_rounded,
          ),
        ),
        if (!debitAndCredit || columns[StatementColumn.balance] != null)
          SettingsContainer(
            key: ValueKey("statement-columns-sign"),
            title: "statement-columns-sign".tr(),
            description: signLabel(template.sign),
            icon: externalIcon(Icons.exposure_outlined, Icons.exposure_rounded),
            onTap: pickSign,
          ),
        SettingsContainerSwitch(
          key: ValueKey("statement-columns-save"),
          title: "statement-columns-save-format".tr(),
          description: "statement-columns-save-format-description".tr(),
          initialValue: widget.flow.saveTemplate,
          icon: externalIcon(Icons.bookmark_outline, Icons.bookmark_rounded),
          onSwitched: (value) => widget.flow.saveTemplate = value,
        ),
        if (problems.isNotEmpty)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 18,
              vertical: 6,
            ),
            child: TextFont(
              key: ValueKey("statement-columns-missing"),
              text: "statement-columns-missing".tr(
                namedArgs: {"fields": problems.map(problemField).join(", ")},
              ),
              fontSize: 14,
              maxLines: 4,
              textColor: getColor(context, "warningOrange"),
            ),
          ),
        SizedBox(height: 110),
      ],
    );
  }

  // The date column, then its date format: the CSV import's card for text dates, or a line saying
  // that date cells need none.
  List<Widget> dateFields() {
    List<SheetCell> values = valuesOf(columns[StatementColumn.date]);
    bool textDates = values.any((cell) => cell.kind == SheetCellKind.text);
    DateTime? firstDate = values.isEmpty
        ? null
        : readStatementDate(values.first);
    return [
      columnField(
        StatementColumn.date,
        "statement-columns-date".tr(),
        icon: externalIcon(
          Icons.calendar_today_outlined,
          Icons.calendar_today_rounded,
        ),
      ),
      if (textDates)
        Padding(
          padding: const EdgeInsetsDirectional.only(
            start: 18,
            end: 18,
            bottom: 6,
          ),
          child: CsvDateFormatCard(
            controller: dateFormat,
            color: appStateSettings["materialYou"]
                ? Theme.of(context).colorScheme.secondaryContainer
                      .withValues(alpha: 0.5)
                : getColor(context, "canvasContainer"),
          ),
        )
      else if (firstDate != null)
        Padding(
          padding: const EdgeInsetsDirectional.only(
            start: 18,
            end: 18,
            bottom: 6,
          ),
          child: TextFont(
            key: ValueKey("statement-columns-date-cells"),
            text: "statement-columns-date-cells".tr(
              namedArgs: {
                "date": getWordedDateShort(
                  firstDate,
                  includeYear: true,
                  showTodayTomorrow: false,
                ),
              },
            ),
            fontSize: 14,
            maxLines: 3,
            textColor: getColor(context, "textLight"),
          ),
        ),
      if (textDates || values.isEmpty)
        RecognizedLanguagesSetting(
          key: const ValueKey("statement-recognized-languages"),
          suggested: otherLanguages,
          onChanged: setLanguages,
        ),
    ];
  }

  Widget amountModeSelector() {
    Widget label(String text) =>
        Text(text, textAlign: TextAlign.center, maxLines: 2);
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 18,
        vertical: 8,
      ),
      child: SizedBox(
        width: double.infinity,
        child: SegmentedButton<bool>(
          key: ValueKey("statement-columns-amount-mode"),
          showSelectedIcon: false,
          segments: [
            ButtonSegment(
              value: false,
              label: label("statement-columns-one-amount".tr()),
            ),
            ButtonSegment(
              value: true,
              label: label("statement-columns-debit-credit".tr()),
            ),
          ],
          selected: {debitAndCredit},
          onSelectionChanged: (values) => setDebitAndCredit(values.first),
        ),
      ),
    );
  }

  Widget columnField(
    StatementColumn field,
    String title, {
    bool optional = false,
    required IconData icon,
  }) {
    int? index = columns[field];
    bool missing = index == null && !optional;
    return SettingsContainer(
      key: ValueKey("statement-column-${field.name}"),
      title: title,
      description: index != null && index < width
          ? headerLabels[index]
          : optional
          ? "statement-columns-none".tr()
          : "statement-columns-choose".tr(),
      descriptionColor: missing ? getColor(context, "warningOrange") : null,
      icon: icon,
      onTap: () => pickColumn(field, title, optional: optional),
    );
  }
}

// The first lines of a statement table, the header line first, scrolling sideways when wide.
class StatementSampleTable extends StatelessWidget {
  const StatementSampleTable({required this.rows, super.key});

  final List<List<String>> rows;

  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty) return SizedBox.shrink();
    Widget cell(String text, {bool header = false}) => Padding(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 9,
        vertical: 5,
      ),
      child: Text(
        text,
        maxLines: 1,
        style: TextStyle(
          fontSize: 13,
          fontFamily: "monospace",
          fontWeight: header ? FontWeight.bold : FontWeight.normal,
          color: header
              ? Theme.of(context).colorScheme.onSecondaryContainer
              : getColor(context, "black"),
        ),
      ),
    );
    return SingleChildScrollView(
      key: ValueKey("statement-sample-table"),
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 18,
        vertical: 6,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Table(
          defaultColumnWidth: IntrinsicColumnWidth(),
          children: [
            for (int i = 0; i < rows.length; i++)
              TableRow(
                decoration: BoxDecoration(
                  color: i == 0
                      ? Theme.of(context).colorScheme.secondaryContainer
                      : getColor(context, "canvasContainer"),
                ),
                children: [
                  for (String text in rows[i]) cell(text, header: i == 0),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

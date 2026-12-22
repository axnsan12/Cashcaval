import 'dart:async';

import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/scanDiagnosticsPage.dart' show scanRejectReasonText, scanScreenVerdictText;
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanRun.dart';
import 'package:budget/struct/external/scan/scanSession.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The template editor (docs/features/external-accounts.md §5.4): the fields of a scan template as
// text, and under them the latest scan read again with the template as it stands, so the user can
// change a pattern and watch rows turn up or drop out. Nothing leaves the phone: the scan is the
// recording the diagnostics keep, or the scan on the preview.

// The pattern fields of a template, in the order the editor lists them.
const List<String> _patternFields = [
  "amount",
  "originalAmount",
  "date",
  "merchant",
  "note",
  "status",
  "mcc",
  "balanceAfter",
];

// How many rows of each kind the result shows.
const int _shownRows = 6;

// Opens the editor and returns the template the user saved, or null when they leave. `snapshots` are
// the screens to test on: an empty list leaves the result out. `onRemove`, when given, adds a button
// that removes the stored template; the editor closes after it.
Future<ScanTemplate?> openScanTemplateEditor(
  BuildContext context, {
  required ScanContext scanContext,
  required List<ScanSnapshot> snapshots,
  ScanTemplate? template,
  String? saveLabel,
  Future<void> Function()? onRemove,
}) async {
  dynamic saved = await pushRoute(
    context,
    ScanTemplateEditorPage(
      scanContext: scanContext,
      snapshots: snapshots,
      template: template,
      saveLabel: saveLabel,
      onRemove: onRemove,
    ),
  );
  return saved is ScanTemplate ? saved : null;
}

class ScanTemplateEditorPage extends StatefulWidget {
  const ScanTemplateEditorPage({
    required this.scanContext,
    this.snapshots = const [],
    this.template,
    this.saveLabel,
    this.onRemove,
    super.key,
  });

  final ScanContext scanContext;
  final List<ScanSnapshot> snapshots;
  final ScanTemplate? template;
  final String? saveLabel;
  final Future<void> Function()? onRemove;

  @override
  State<ScanTemplateEditorPage> createState() => _ScanTemplateEditorPageState();
}

class _ScanTemplateEditorPageState extends State<ScanTemplateEditorPage> {
  late final Map<String, TextEditingController> patterns;
  late final TextEditingController heading;
  late final TextEditingController ignore;
  late final TextEditingController listViewId;
  late final TextEditingController listClass;
  late final TextEditingController debitWords;
  late final TextEditingController creditWords;
  late final TextEditingController pendingWords;
  late final TextEditingController voidWords;
  late String decimal;
  late bool unsignedIsCredit;
  Timer? timer;
  List<String> problems = const [];
  ScanOutcome? outcome;
  List<ScreenReading> readings = const [];

  @override
  void initState() {
    super.initState();
    ScanTemplate? t = widget.template;
    patterns = {for (String key in _patternFields) key: TextEditingController(text: t?.fields[key] ?? "")};
    heading = TextEditingController(text: t?.headingPattern ?? "");
    ignore = TextEditingController(text: (t?.ignorePatterns ?? const []).join("\n"));
    listViewId = TextEditingController(text: t?.listViewId ?? "");
    listClass = TextEditingController(text: t?.listClass ?? "");
    debitWords = TextEditingController(text: (t?.debitWords ?? const []).join(", "));
    creditWords = TextEditingController(text: (t?.creditWords ?? const []).join(", "));
    pendingWords = TextEditingController(text: (t?.pendingWords ?? const []).join(", "));
    voidWords = TextEditingController(text: (t?.voidWords ?? const []).join(", "));
    decimal = t?.decimalSeparator ?? "auto";
    unsignedIsCredit = t?.unsignedIsCredit ?? false;
    read();
  }

  @override
  void dispose() {
    timer?.cancel();
    for (TextEditingController c in [
      ...patterns.values,
      heading,
      ignore,
      listViewId,
      listClass,
      debitWords,
      creditWords,
      pendingWords,
      voidWords,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  static List<String> _split(String text, Pattern separator) => [
    for (String part in text.split(separator))
      if (part.trim().isNotEmpty) part.trim(),
  ];

  // The template as the fields stand.
  ScanTemplate draft() => ScanTemplate(
    fields: {
      for (MapEntry<String, TextEditingController> e in patterns.entries)
        if (e.value.text.trim().isNotEmpty) e.key: e.value.text.trim(),
    },
    headingPattern: heading.text.trim().isEmpty ? null : heading.text.trim(),
    ignorePatterns: _split(ignore.text, "\n"),
    decimalSeparator: decimal,
    debitWords: _split(debitWords.text, RegExp(r'[,\n]')),
    creditWords: _split(creditWords.text, RegExp(r'[,\n]')),
    pendingWords: _split(pendingWords.text, RegExp(r'[,\n]')),
    voidWords: _split(voidWords.text, RegExp(r'[,\n]')),
    unsignedIsCredit: unsignedIsCredit,
    listViewId: listViewId.text.trim().isEmpty ? null : listViewId.text.trim(),
    listClass: listClass.text.trim().isEmpty ? null : listClass.text.trim(),
  );

  // Reads the scan again soon after the last change.
  void changed() {
    timer?.cancel();
    timer = Timer(const Duration(milliseconds: 350), () {
      if (mounted) setState(read);
    });
  }

  void read() {
    ScanTemplate template = draft();
    problems = template.problems();
    ScanReadback? readback = problems.isEmpty && widget.snapshots.isNotEmpty
        ? readScanDetailed(widget.snapshots, widget.scanContext, template)
        : null;
    outcome = readback?.outcome;
    readings = readback?.readings ?? const [];
  }

  // Checks the template as typed, which the delayed read may not have seen yet, and returns it.
  void save() {
    timer?.cancel();
    setState(read);
    if (problems.isEmpty) popRoute(context, draft());
  }

  Widget input(TextEditingController controller, String labelKey, {int lines = 1}) => TextInput(
    key: ValueKey("scan-editor-$labelKey"),
    labelText: labelKey.tr(),
    controller: controller,
    onChanged: (_) => changed(),
    minLines: lines,
    maxLines: lines == 1 ? 1 : lines + 2,
    autocorrect: false,
    padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 4),
  );

  // Returns the rows the result lists. When no screen of the scan was taken for a transaction list,
  // the screen with the most rows that the template read or left out stands in, under a line that
  // says what that screen reads as.
  List<Widget> rowsOf(BuildContext context, {required List<ScanRow> read, required List<ScanRow> leftOut}) {
    String? why;
    if (read.isEmpty && leftOut.isEmpty) {
      ScreenReading? closest;
      int most = 0;
      for (ScreenReading reading in readings) {
        int count = reading.rows
            .where((r) => r.kind == ScanRowKind.transaction || r.kind == ScanRowKind.rejected)
            .length;
        if (count > most) {
          closest = reading;
          most = count;
        }
      }
      why = scanScreenVerdictText(closest?.verdict.name ?? ScanScreenVerdict.noList.name);
      read = closest?.transactions.toList() ?? const [];
      leftOut = closest?.rejected.toList() ?? const [];
    }
    return [
      if (why != null)
        Padding(
          padding: const EdgeInsetsDirectional.only(top: 4),
          child: TextFont(
            key: const ValueKey("scan-editor-nothing"),
            text: "scan-editor-nothing".tr(args: [why]),
            fontSize: 13,
            maxLines: 10,
            textColor: externalSecondaryText(context),
          ),
        ),
      for (ScanRow row in read.take(_shownRows)) _ReadRow(row: row),
      if (leftOut.isNotEmpty) ...[
        SizedBox(height: 10),
        TextFont(text: "scan-editor-left-out".tr(), fontSize: 14, fontWeight: FontWeight.bold, maxLines: 2),
        for (ScanRow row in leftOut.take(_shownRows))
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFont(text: row.texts.join(scanRowSeparator), fontSize: 13, maxLines: 2),
                if (row.reason != null)
                  TextFont(
                    text: scanRejectReasonText(row.reason!),
                    fontSize: 12.5,
                    maxLines: 2,
                    textColor: externalSecondaryText(context),
                  ),
              ],
            ),
          ),
      ],
    ];
  }

  Widget result(BuildContext context) {
    ScanOutcome? scanned = outcome;
    return ExternalCard(
      key: const ValueKey("scan-editor-result"),
      borderColor: problems.isEmpty ? null : Theme.of(context).colorScheme.error,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (problems.isNotEmpty) ...[
            TextFont(text: "scan-editor-problems".tr(), fontSize: 15, fontWeight: FontWeight.bold, maxLines: 2),
            for (String problem in problems.take(4))
              Padding(
                padding: const EdgeInsetsDirectional.only(top: 3),
                child: TextFont(text: problem, fontSize: 13, maxLines: 3, textColor: externalSecondaryText(context)),
              ),
          ] else if (widget.snapshots.isEmpty)
            TextFont(
              key: const ValueKey("scan-editor-no-scan"),
              text: "scan-editor-no-scan".tr(),
              fontSize: 14,
              maxLines: 6,
              textColor: externalSecondaryText(context),
            )
          else if (scanned != null) ...[
            TextFont(
              key: const ValueKey("scan-editor-counts"),
              text: "scan-editor-counts".tr(
                args: [scanned.transactions.length.toString(), scanned.rejected.length.toString()],
              ),
              fontSize: 16,
              fontWeight: FontWeight.bold,
              maxLines: 3,
            ),
            ...rowsOf(context, read: scanned.transactions, leftOut: scanned.rejected),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PageFramework(
      title: "scan-editor".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 4),
          child: TextFont(
            key: const ValueKey("scan-editor-intro"),
            text: "scan-editor-intro".tr(),
            fontSize: 14,
            maxLines: 8,
            textColor: externalSecondaryText(context),
          ),
        ),
        result(context),
        SettingsHeader(title: "scan-editor-fields".tr()),
        input(patterns["amount"]!, "scan-editor-amount"),
        input(patterns["originalAmount"]!, "scan-editor-original-amount"),
        input(patterns["date"]!, "scan-editor-date"),
        input(patterns["merchant"]!, "scan-editor-merchant"),
        input(patterns["note"]!, "scan-editor-note"),
        input(patterns["status"]!, "scan-editor-status"),
        input(patterns["mcc"]!, "scan-editor-mcc"),
        input(patterns["balanceAfter"]!, "scan-editor-balance-after"),
        SettingsHeader(title: "scan-editor-rows".tr()),
        input(heading, "scan-editor-heading"),
        input(ignore, "scan-editor-ignore", lines: 2),
        input(listViewId, "scan-editor-list-id"),
        input(listClass, "scan-editor-list-class"),
        SettingsHeader(title: "scan-editor-words".tr()),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 4),
          child: Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextFont(text: "scan-editor-decimal".tr(), fontSize: 14, maxLines: 2),
              for (String option in const ["auto", ".", ","])
                ChoiceChip(
                  key: ValueKey("scan-editor-decimal-$option"),
                  label: Text(option == "auto" ? "scan-editor-decimal-auto".tr() : option),
                  selected: decimal == option,
                  onSelected: (_) => setState(() {
                    decimal = option;
                    read();
                  }),
                ),
            ],
          ),
        ),
        input(debitWords, "scan-editor-debit-words"),
        input(creditWords, "scan-editor-credit-words"),
        input(pendingWords, "scan-editor-pending-words"),
        input(voidWords, "scan-editor-void-words"),
        SettingsContainerSwitch(
          key: const ValueKey("scan-editor-unsigned"),
          title: "scan-editor-unsigned".tr(),
          icon: Icons.add_circle_outline,
          initialValue: unsignedIsCredit,
          syncWithInitialValue: false,
          onSwitched: (value) => setState(() {
            unsignedIsCredit = value;
            read();
          }),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(18, 14, 18, 6),
          child: Button(
            key: const ValueKey("scan-editor-save"),
            label: widget.saveLabel ?? "scan-editor-save".tr(),
            expandedLayout: true,
            disabled: problems.isNotEmpty,
            onTap: save,
          ),
        ),
        if (widget.onRemove != null)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 20, vertical: 6),
            child: SettingsContainer(
              key: const ValueKey("scan-editor-remove"),
              title: "scan-editor-remove".tr(),
              icon: Icons.delete_outline,
              isOutlined: true,
              onTap: () async {
                await widget.onRemove!();
                if (context.mounted) popRoute(context);
              },
            ),
          ),
        SizedBox(height: 30),
      ],
    );
  }
}

// One row the template read: merchant, day and amount.
class _ReadRow extends StatelessWidget {
  const _ReadRow({required this.row});

  final ScanRow row;

  @override
  Widget build(BuildContext context) {
    ScanFields? f = row.fields;
    if (f == null) return const SizedBox.shrink();
    double amount = f.amount ?? 0;
    DateTime? day = row.date;
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 5),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFont(text: f.merchant ?? row.texts.join(scanRowSeparator), fontSize: 14, maxLines: 2),
                if (day != null)
                  TextFont(
                    text: getWordedDateShort(day, includeYear: false),
                    fontSize: 12.5,
                    maxLines: 1,
                    textColor: externalSecondaryText(context),
                  ),
              ],
            ),
          ),
          SizedBox(width: 8),
          TextFont(
            text:
                "${amount < 0 ? "\u2212" : "+"}${amount.abs().toStringAsFixed(2)}" +
                (f.currency == null ? "" : " ${f.currency!.toUpperCase()}"),
            fontSize: 14,
            fontWeight: FontWeight.bold,
            textColor: getColor(context, amount < 0 ? "expenseAmount" : "incomeAmount"),
          ),
        ],
      ),
    );
  }
}

import 'dart:async';
import 'dart:convert';

import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/scanDiagnosticsPage.dart'
    show scanRejectReasonText, scanScreenVerdictText, scanSessionTime, scanVerdictLine;
import 'package:budget/pages/external/scanScreensPage.dart';
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanDiagnostics.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanRun.dart';
import 'package:budget/struct/external/scan/scanSession.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The template editor (docs/features/external-accounts.md §5.4): the fields of a scan template as
// text, and above them a saved scan read again with the template as it stands, so the user can
// change a pattern and watch rows turn up or drop out. A field without a pattern is read by the built-in
// rules, so an empty template shows what they read. The user picks which saved scan of the app that is
// (EA-68) and can open its screens (EA-69). Nothing leaves the phone: the scan is the recording the
// diagnostics keep, or the scan on the preview.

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

// A template that the user saved, and the newest saved scan it was tried on, whose app version it is for. The
// scan is null when there was none. `changed` is whether the user changed the template that the editor opened with.
class EditedScanTemplate {
  const EditedScanTemplate({required this.template, this.session, this.changed = true});

  final ScanTemplate template;
  final ScanSessionMeta? session;
  final bool changed;
}

// What the editor says about a template that AI wrote and that isn't saved yet.
class DraftedScanTemplate {
  const DraftedScanTemplate({required this.passed, required this.replacesSaved});

  // It passed the self-check on the sample rows.
  final bool passed;
  // The source has a saved template, which it reads with until this one is saved.
  final bool replacesSaved;
}

// Opens the editor and returns the template the user saved, or null when they leave. `snapshots` are
// the screens to test on, null when their recording can't be read, and `session` is the saved scan they come
// from. `sessions` are the saved scans of the app, which the user can pick from when there is a `store` to
// read them. `onRemove`, when given, adds a button that removes the stored template; the editor closes after
// it. `drafted` marks `template` as one that AI wrote.
Future<EditedScanTemplate?> openScanTemplateEditor(
  BuildContext context, {
  required ScanContext scanContext,
  required List<ScanSnapshot>? snapshots,
  ScanSessionMeta? session,
  List<ScanSessionMeta> sessions = const [],
  ScanDiagnosticsStore? store,
  ScanTemplate? template,
  DraftedScanTemplate? drafted,
  String? saveLabel,
  Future<void> Function()? onRemove,
}) async {
  dynamic saved = await pushRoute(
    context,
    ScanTemplateEditorPage(
      scanContext: scanContext,
      snapshots: snapshots,
      session: session,
      sessions: sessions,
      store: store,
      template: template,
      drafted: drafted,
      saveLabel: saveLabel,
      onRemove: onRemove,
    ),
  );
  return saved is EditedScanTemplate ? saved : null;
}

class ScanTemplateEditorPage extends StatefulWidget {
  const ScanTemplateEditorPage({
    required this.scanContext,
    this.snapshots = const [],
    this.session,
    this.sessions = const [],
    this.store,
    this.template,
    this.drafted,
    this.saveLabel,
    this.onRemove,
    super.key,
  });

  final ScanContext scanContext;
  final List<ScanSnapshot>? snapshots;
  final ScanSessionMeta? session;
  final List<ScanSessionMeta> sessions;
  final ScanDiagnosticsStore? store;
  final ScanTemplate? template;
  final DraftedScanTemplate? drafted;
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
  // The saved scan that the template is tried on, and its screens. The screens are null when the recording
  // can't be read.
  late ScanSessionMeta? session = widget.session;
  // The newest of the scans that the template was tried on.
  late ScanSessionMeta? newest = widget.session;
  late List<ScanSnapshot>? snapshots = widget.snapshots;
  List<String> problems = const [];
  ScanOutcome? outcome;
  List<ScreenReading> readings = const [];
  // The template as the fields held it when the editor opened.
  late final String opened;
  // Whether leaving asks first, as the page was last built.
  bool asksToLeave = false;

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
    opened = jsonEncode(draft());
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

  // Whether the fields differ from what the editor opened with.
  bool get unsaved => jsonEncode(draft()) != opened;

  // Reads the scan again soon after the last change. Leaving asks from the first keystroke on.
  void changed() {
    if (unsaved != asksToLeave) setState(() {});
    timer?.cancel();
    timer = Timer(const Duration(milliseconds: 350), () {
      if (mounted) setState(read);
    });
  }

  // The context of the scan's own day, so that "Today" on its screens isn't the day of the edit.
  ScanContext get scanContext =>
      session == null ? widget.scanContext : widget.scanContext.on(session!.startedAt);

  void read() {
    ScanTemplate template = draft();
    problems = template.problems();
    ScanReadback? readback = problems.isEmpty && (snapshots ?? const []).isNotEmpty
        ? readScanDetailed(snapshots!, scanContext, template)
        : null;
    outcome = readback?.outcome;
    readings = readback?.readings ?? const [];
  }

  // Checks the template as typed, which the delayed read may not have seen yet, and returns it.
  void save() {
    timer?.cancel();
    setState(read);
    if (problems.isEmpty) {
      popRoute(context, EditedScanTemplate(template: draft(), session: newest, changed: unsaved));
    }
  }

  // Removes the stored template once the user confirms, and closes the editor.
  Future<void> remove() async {
    dynamic confirmed = await openPopup(
      context,
      title: "scan-editor-remove-question".tr(),
      description: "scan-editor-remove-description".tr(),
      icon: externalIcon(Icons.delete_outlined, Icons.delete_rounded),
      onCancel: () => popRoute(context, false),
      onCancelLabel: "cancel".tr(),
      onSubmit: () => popRoute(context, true),
      onSubmitLabel: "remove".tr(),
    );
    if (confirmed != true) return;
    await widget.onRemove!();
    if (mounted) popRoute(context);
  }

  // Lets the user pick the saved scan to try the template on, and reads that one with the fields as typed.
  Future<void> chooseScan() async {
    dynamic picked = await openBottomSheet(context, _SavedScanSheet(sessions: widget.sessions, selected: session));
    if (picked is! ScanSessionMeta || picked.id == session?.id) return;
    List<ScanSnapshot>? screens;
    // The page may hold more screens of its own scan than the recording kept.
    if (picked.id == widget.session?.id) {
      screens = widget.snapshots;
    } else {
      Map<String, Object?>? recorded = await widget.store?.read(picked.id);
      screens = recorded == null ? null : scanSnapshotsOfSession(recorded);
    }
    if (!mounted) return;
    timer?.cancel();
    setState(() {
      session = picked;
      snapshots = screens;
      bool tried = (screens ?? const []).isNotEmpty;
      if (tried && (newest == null || picked.startedAt.isAfter(newest!.startedAt))) newest = picked;
      read();
    });
  }

  // Opens the screens of the scan with what the template made of them. While the template can't be used or has
  // nothing set, they show what the built-in rules make of them.
  Future<void> openScreens() async {
    timer?.cancel();
    setState(read);
    bool usable = problems.isEmpty && !draft().isEmpty;
    List<ScreenReading> made = usable ? readings : readScanDetailed(snapshots!, scanContext).readings;
    ScanListHint? picked = await openScanScreens(
      context,
      snapshots: snapshots!,
      readings: {for (ScreenReading reading in made) reading.sequence: reading},
      source: [
        if (session != null) scanSessionTime(context, session!.startedAt),
        (usable ? "scan-screens-by-template" : "scan-screens-by-rules").tr(),
      ].join(" · "),
      pickList: true,
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (picked.viewId != null) listViewId.text = picked.viewId!;
      if (picked.cls != null) listClass.text = picked.cls!;
      read();
    });
    openSnackbar(SnackbarMessage(
      title: (picked.viewId != null ? "scan-editor-list-id-set" : "scan-editor-list-class-set").tr(),
      icon: externalIcon(Icons.list_alt_outlined, Icons.list_alt_rounded),
    ));
  }

  // Which saved scan the template is tried on, and the way to its screens.
  List<Widget> scanRows(BuildContext context) {
    ScanSessionMeta? current = session;
    bool several = widget.store != null && widget.sessions.length > 1;
    int screens = snapshots?.length ?? 0;
    return [
      if (current != null)
        SettingsContainer(
          key: const ValueKey("scan-editor-scan"),
          title: "scan-editor-scan".tr(),
          description: scanSessionTime(context, current.startedAt) + " · " + scanVerdictLine(current),
          icon: externalIcon(Icons.history_outlined, Icons.history_rounded),
          onTap: several ? chooseScan : null,
          afterWidget: several
              ? Icon(
                  externalIcon(Icons.unfold_more_outlined, Icons.unfold_more_rounded),
                  size: 20,
                  color: externalSecondaryText(context),
                )
              : null,
        ),
      if (screens > 0)
        SettingsContainer(
          key: const ValueKey("scan-editor-screens"),
          title: "scan-screens".tr(),
          description: externalCount("scan-screens-count", screens),
          icon: externalIcon(Icons.account_tree_outlined, Icons.account_tree_rounded),
          onTap: openScreens,
        ),
    ];
  }

  // Says that the template comes from AI, whether it passed the self-check, and that it isn't saved.
  Widget draftedCard(BuildContext context, DraftedScanTemplate drafted) => ExternalCard(
    key: ValueKey(drafted.passed ? "scan-editor-drafted" : "scan-editor-drafted-failed"),
    borderColor: drafted.passed ? Theme.of(context).colorScheme.primary : Theme.of(context).colorScheme.error,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextFont(text: "scan-editor-drafted".tr(), fontSize: 16, fontWeight: FontWeight.bold, maxLines: 3),
        for (String line in [
          (drafted.passed ? "scan-editor-drafted-passed" : "scan-editor-drafted-failed").tr(),
          if (drafted.replacesSaved) "scan-template-replace-saved".tr(),
        ])
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 4),
            child: TextFont(text: line, fontSize: 13, maxLines: 6, textColor: externalSecondaryText(context)),
          ),
      ],
    ),
  );

  // Why there is nothing to try the template on.
  String get noScanText => snapshots == null
      ? "scan-diagnostics-unreadable".tr()
      : (session == null ? "scan-editor-no-scan" : "scan-screens-none").tr();

  // Returns a field under its label, which stays readable when the field is filled in. An empty field that the
  // built-in rules read instead says so.
  Widget input(TextEditingController controller, String labelKey, {int lines = 1, bool automatic = false}) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(22, 8, 22, 5),
        child: TextFont(
          text: labelKey.tr(),
          fontSize: 14,
          maxLines: 4,
          textColor: externalSecondaryText(context),
        ),
      ),
      TextInput(
        key: ValueKey("scan-editor-$labelKey"),
        labelText: automatic ? "scan-editor-automatic".tr() : "",
        controller: controller,
        onChanged: (_) => changed(),
        minLines: lines,
        maxLines: lines == 1 ? 1 : lines + 2,
        autocorrect: false,
        padding: const EdgeInsetsDirectional.fromSTEB(18, 0, 18, 4),
      ),
    ],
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
          ] else if ((snapshots ?? const []).isEmpty)
            TextFont(
              key: const ValueKey("scan-editor-no-scan"),
              text: noScanText,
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
    asksToLeave = unsaved;
    return PopScope(
      canPop: !asksToLeave,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) discardChangesPopup(context, forceShow: true);
      },
      child: page(context),
    );
  }

  Widget page(BuildContext context) {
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
        if (widget.drafted case DraftedScanTemplate drafted) draftedCard(context, drafted),
        ...scanRows(context),
        result(context),
        ExternalSectionHeader(title: "scan-editor-fields".tr()),
        input(patterns["amount"]!, "scan-editor-amount", automatic: true),
        input(patterns["originalAmount"]!, "scan-editor-original-amount", automatic: true),
        input(patterns["date"]!, "scan-editor-date", automatic: true),
        input(patterns["merchant"]!, "scan-editor-merchant", automatic: true),
        input(patterns["note"]!, "scan-editor-note", automatic: true),
        input(patterns["status"]!, "scan-editor-status", automatic: true),
        input(patterns["mcc"]!, "scan-editor-mcc", automatic: true),
        input(patterns["balanceAfter"]!, "scan-editor-balance-after", automatic: true),
        ExternalSectionHeader(title: "scan-editor-rows".tr()),
        input(heading, "scan-editor-heading", automatic: true),
        input(ignore, "scan-editor-ignore", lines: 2),
        input(listViewId, "scan-editor-list-id", automatic: true),
        input(listClass, "scan-editor-list-class", automatic: true),
        ExternalSectionHeader(title: "scan-editor-words".tr()),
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
            // A template with nothing set would only stand for the built-in rules.
            disabled: problems.isNotEmpty || draft().isEmpty,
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
              onTap: remove,
            ),
          ),
        SizedBox(height: 30),
      ],
    );
  }
}

// Lists the saved scans of the app (EA-68), the newest first, each with its verdict. Pops the chosen one.
class _SavedScanSheet extends StatelessWidget {
  const _SavedScanSheet({required this.sessions, required this.selected});

  final List<ScanSessionMeta> sessions;
  final ScanSessionMeta? selected;

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "scan-editor-scan".tr(),
      child: RadioItems<String>(
        key: const ValueKey("scan-editor-scans"),
        initial: selected?.id ?? "",
        items: [for (ScanSessionMeta s in sessions) s.id],
        displayFilter: (id) => scanSessionTime(context, _of(id).startedAt),
        getDescription: (id) => [
          scanVerdictLine(_of(id)),
          if (_of(id).appVersion != null) _of(id).appVersion!,
        ].join(" · "),
        onChanged: (id) => popRoute(context, _of(id)),
      ),
    );
  }

  ScanSessionMeta _of(String id) => sessions.firstWhere((s) => s.id == id);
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
            text: scanAmountText(context, amount, f.currency),
            fontSize: 14,
            fontWeight: FontWeight.bold,
            textColor: getColor(context, amount < 0 ? "expenseAmount" : "incomeAmount"),
          ),
        ],
      ),
    );
  }
}

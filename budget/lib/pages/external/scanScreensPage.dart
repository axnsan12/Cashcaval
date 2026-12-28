import 'dart:math';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart' show AllWallets;
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/scanDiagnosticsPage.dart' show scanRejectReasonText, scanScreenVerdictText;
import 'package:budget/struct/external/scan/classifier.dart' show ScanListHint;
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanScreenTree.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/external/scan/templateInterpreter.dart' show scanRowSeparator;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

// The recorded screens of a scan (EA-69): one screen at a time as a tree of its nodes, with the rows that
// were read or left out, and a sheet per node with the values a template needs (EA-70). The screens hold what
// the bank's app showed. They stay on the phone, and a value is copied only when the user taps it.

// Opens the viewer on `snapshots`. `readings` holds what a reading made of each screen, by its sequence, and
// `source` says in a few words which scan and which reading these are. `dropped` counts the screens that the
// recording no longer holds.
//
// With `pickList`, a node that can be the list offers its view ID and its class for the template. The viewer
// then closes and returns the one that the user chose.
Future<ScanListHint?> openScanScreens(
  BuildContext context, {
  required List<ScanSnapshot> snapshots,
  required Map<int, ScreenReading> readings,
  required String source,
  int dropped = 0,
  bool pickList = false,
}) async {
  dynamic picked = await pushRoute(
    context,
    ScanScreensPage(
      snapshots: snapshots,
      readings: readings,
      source: source,
      dropped: dropped,
      pickList: pickList,
    ),
  );
  return picked is ScanListHint ? picked : null;
}

// Returns an amount that a scan read: "−lei9.50".
String scanAmountText(BuildContext context, double amount, String? currency) =>
    signedMoneyText(Provider.of<AllWallets>(context, listen: false), amount, currency: currency);

String _dayText(DateTime day) => getWordedDateShort(day, includeYear: false, showTodayTomorrow: false);

// Returns what a reading made of a row, in one line.
String _rowText(BuildContext context, ScanRow row) {
  ScanFields? fields = row.fields;
  DateTime? day = row.date;
  return switch (row.kind) {
    ScanRowKind.transaction => [
        if (fields?.amount != null) scanAmountText(context, fields!.amount!, fields.currency),
        if (day != null) _dayText(day),
        if (fields?.merchant != null) fields!.merchant!,
      ].join(" · "),
    ScanRowKind.rejected => row.reason == null ? "scan-editor-left-out".tr() : scanRejectReasonText(row.reason!),
    ScanRowKind.heading => ["scan-screens-heading".tr(), if (day != null) _dayText(day)].join(" · "),
    ScanRowKind.noise when row.unsteady => "scan-screens-unsteady".tr(),
    ScanRowKind.noise => (row.cut ? "scan-screens-cut" : "scan-screens-noise").tr(),
  };
}

IconData _rowIcon(ScanRowKind kind) => switch (kind) {
      ScanRowKind.transaction => externalIcon(Icons.check_circle_outline, Icons.check_circle_rounded),
      ScanRowKind.rejected => externalIcon(Icons.cancel_outlined, Icons.cancel_rounded),
      ScanRowKind.heading => externalIcon(Icons.calendar_today_outlined, Icons.calendar_today_rounded),
      ScanRowKind.noise => externalIcon(Icons.remove_circle_outline, Icons.remove_circle_outline_rounded),
    };

Color _rowColor(BuildContext context, ScanRowKind kind) => switch (kind) {
      ScanRowKind.transaction => getColor(context, "incomeAmount"),
      ScanRowKind.rejected => Theme.of(context).colorScheme.error,
      ScanRowKind.heading => Theme.of(context).colorScheme.primary,
      ScanRowKind.noise => externalSecondaryText(context),
    };

// Returns what a screen was taken for, with the counts of its rows.
String _screenText(ScreenReading? reading) {
  if (reading == null) return "scan-screens-not-read".tr();
  int read = reading.transactions.length;
  int leftOut = reading.rejected.length;
  return [
    scanScreenVerdictText(reading.verdict.name).capitalizeFirst,
    if (read + leftOut > 0) "scan-editor-counts".tr(args: ["$read", "$leftOut"]),
  ].join(" · ");
}

class ScanScreensPage extends StatefulWidget {
  const ScanScreensPage({
    required this.snapshots,
    required this.readings,
    required this.source,
    this.dropped = 0,
    this.pickList = false,
    super.key,
  });

  final List<ScanSnapshot> snapshots;
  final Map<int, ScreenReading> readings;
  final String source;
  final int dropped;
  final bool pickList;

  @override
  State<ScanScreensPage> createState() => _ScanScreensPageState();
}

class _ScanScreensPageState extends State<ScanScreensPage> {
  late int index = closestScanScreen(widget.snapshots, widget.readings);
  bool textOnly = true;
  String query = "";
  // The nodes the user closed, on every screen.
  final Set<ScanNode> closed = Set.identity();
  ScanScreenMarks marks = const ScanScreenMarks();
  List<ScanTreeLine> lines = const [];

  @override
  void initState() {
    super.initState();
    if (widget.snapshots.isNotEmpty) showScreen(index);
  }

  ScreenReading? readingOf(int at) => widget.readings[widget.snapshots[at].sequence];

  void showScreen(int at) {
    index = at;
    marks = markScanScreen(widget.snapshots[at], readingOf(at));
    listLines();
  }

  void listLines() {
    lines = scanTreeLines(
      widget.snapshots[index].root,
      marks: marks,
      textOnly: textOnly,
      query: query,
      closed: closed,
    );
  }

  void toggle(ScanNode node) => setState(() {
        if (!closed.remove(node)) closed.add(node);
        listLines();
      });

  Future<void> chooseScreen() async {
    dynamic picked = await openBottomSheet(
      context,
      _ScreenPickerSheet(snapshots: widget.snapshots, readings: widget.readings, selected: index),
    );
    if (picked is int && mounted) setState(() => showScreen(picked));
  }

  Future<void> openNode(ScanNode node) async {
    dynamic picked = await openBottomSheet(
      context,
      ScanNodeSheet(node: node, marks: marks, pickList: widget.pickList),
      fullSnap: true,
    );
    if (picked is ScanListHint && mounted) popRoute(context, picked);
  }

  Widget screenBar(BuildContext context) {
    int count = widget.snapshots.length;
    return ExternalCard(
      key: const ValueKey("scan-screens-bar"),
      child: Row(
        children: [
          IconButton(
            key: const ValueKey("scan-screens-previous"),
            tooltip: MaterialLocalizations.of(context).previousPageTooltip,
            icon: Icon(externalIcon(Icons.chevron_left_outlined, Icons.chevron_left_rounded)),
            onPressed: index == 0 ? null : () => setState(() => showScreen(index - 1)),
          ),
          Expanded(
            child: Tappable(
              key: const ValueKey("scan-screens-choose"),
              color: Colors.transparent,
              borderRadius: 10,
              onTap: count > 1 ? chooseScreen : null,
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(horizontal: 6, vertical: 4),
                child: Column(
                  children: [
                    TextFont(
                      key: const ValueKey("scan-screens-title"),
                      text: "scan-screens-of".tr(args: ["${index + 1}", "$count"]),
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                    ),
                    TextFont(
                      key: const ValueKey("scan-screens-verdict"),
                      text: _screenText(readingOf(index)),
                      fontSize: 13,
                      textAlign: TextAlign.center,
                      maxLines: 4,
                      textColor: externalSecondaryText(context),
                    ),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            key: const ValueKey("scan-screens-next"),
            tooltip: MaterialLocalizations.of(context).nextPageTooltip,
            icon: Icon(externalIcon(Icons.chevron_right_outlined, Icons.chevron_right_rounded)),
            onPressed: index == count - 1 ? null : () => setState(() => showScreen(index + 1)),
          ),
        ],
      ),
    );
  }

  Widget note(BuildContext context, String key, String text) => Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 4),
        child: TextFont(
          key: ValueKey(key),
          text: text,
          fontSize: 13,
          maxLines: 4,
          textColor: externalSecondaryText(context),
        ),
      );

  @override
  Widget build(BuildContext context) {
    bool empty = widget.snapshots.isEmpty;
    int deepest = lines.fold(0, (most, line) => max(most, line.depth));
    // The deepest line keeps most of the width for its text, however deep the tree is.
    double step = deepest == 0 ? 0 : min(14, min(MediaQuery.sizeOf(context).width, 500) * 0.28 / deepest);
    double nameMiddle =
        textFontCapTop(context, _nameSize) + 0.355 * MediaQuery.textScalerOf(context).scale(_nameSize);
    return PageFramework(
      title: "scan-screens".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              note(context, "scan-screens-source", widget.source),
              if (widget.dropped > 0)
                note(context, "scan-screens-dropped", externalCount("scan-screens-dropped", widget.dropped)),
              if (empty) note(context, "scan-screens-none", "scan-screens-none".tr()),
              if (!empty) ...[
                screenBar(context),
                if (widget.snapshots[index].truncated)
                  note(context, "scan-screens-truncated", "scan-screens-truncated".tr()),
                Padding(
                  padding: const EdgeInsetsDirectional.only(top: 6, bottom: 8),
                  child: TextInput(
                    key: const ValueKey("scan-screens-search"),
                    labelText: "scan-screens-search".tr(),
                    icon: externalIcon(Icons.search_outlined, Icons.search_rounded),
                    autocorrect: false,
                    onChanged: (value) => setState(() {
                      query = value;
                      listLines();
                    }),
                  ),
                ),
                // A search looks at every node.
                if (query.trim().isEmpty)
                  SelectChips<bool>(
                    key: const ValueKey("scan-screens-filter"),
                    items: const [true, false],
                    wrapped: true,
                    allowMultipleSelected: false,
                    getSelected: (item) => item == textOnly,
                    onSelected: (item) => setState(() {
                      textOnly = item;
                      listLines();
                    }),
                    getLabel: (item) => (item ? "scan-screens-with-text" : "scan-screens-all").tr(),
                  ),
                if (lines.isEmpty)
                  note(
                    context,
                    "scan-screens-no-nodes",
                    (query.trim().isEmpty ? "scan-screens-no-text" : "scan-screens-no-match").tr(),
                  ),
              ],
            ],
          ),
        ),
        SliverList.builder(
          itemCount: lines.length,
          itemBuilder: (context, i) => _TreeRow(
            key: ObjectKey(lines[i].node),
            line: lines[i],
            indent: lines[i].depth * step,
            nameMiddle: nameMiddle,
            marks: marks,
            onToggle: () => toggle(lines[i].node),
            onTap: () => openNode(lines[i].node),
          ),
        ),
      ],
    );
  }
}

// The font size of a node's name in the tree.
const double _nameSize = 14.5;

// One node of the tree: its text or its class, its view ID, and what the reading made of it. The arrow that
// closes and opens the node is level with its name, and its tap target is as tall as the row.
class _TreeRow extends StatelessWidget {
  const _TreeRow({
    required this.line,
    required this.indent,
    required this.nameMiddle,
    required this.marks,
    required this.onToggle,
    required this.onTap,
    super.key,
  });

  final ScanTreeLine line;
  final double indent;
  // How far the middle of the capitals in the name is below the top of the name's line.
  final double nameMiddle;
  final ScanScreenMarks marks;
  final VoidCallback onToggle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    ScanNode node = line.node;
    String? label = node.label;
    String cls = scanShortClass(node) ?? "scan-node-no-class".tr();
    String? id = scanShortViewId(node);
    String details = [
      if (label != null) cls,
      if (id != null) "#$id",
      if (!node.visible) "scan-node-hidden".tr(),
    ].join(" · ");
    ScanRow? row = marks.rows[node];
    bool list = node == marks.list;
    Color secondary = externalSecondaryText(context);
    double arrowSize = MediaQuery.textScalerOf(context).scale(20);
    double arrowWidth = arrowSize + 16;
    const double padding = 7;
    return Stack(
      children: [
        Tappable(
          color: Colors.transparent,
          onTap: onTap,
          child: Padding(
            padding: EdgeInsetsDirectional.fromSTEB(8 + indent + arrowWidth, padding, 18, padding),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextFont(
                        text: label ?? cls,
                        fontSize: _nameSize,
                        fontWeight: label == null ? FontWeight.normal : FontWeight.bold,
                        maxLines: 3,
                        textColor: node.visible ? null : secondary,
                      ),
                      if (details.isNotEmpty)
                        TextFont(text: details, fontSize: 12, maxLines: 2, textColor: secondary),
                      if (list || row != null)
                        _Mark(
                          icon: row != null
                              ? _rowIcon(row.kind)
                              : externalIcon(Icons.list_alt_outlined, Icons.list_alt_rounded),
                          color: row != null
                              ? _rowColor(context, row.kind)
                              : Theme.of(context).colorScheme.primary,
                          text: row != null ? _rowText(context, row) : "scan-screens-list".tr(),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (line.hasMore)
          PositionedDirectional(
            start: 8 + indent,
            top: 0,
            bottom: 0,
            width: arrowWidth,
            child: Tappable(
              color: Colors.transparent,
              borderRadius: 10,
              onTap: onToggle,
              child: Align(
                alignment: Alignment.topCenter,
                child: Padding(
                  padding: EdgeInsetsDirectional.only(top: max(0, padding + nameMiddle - arrowSize / 2)),
                  child: Icon(
                    line.open
                        ? externalIcon(Icons.expand_more_outlined, Icons.expand_more_rounded)
                        : externalIcon(Icons.chevron_right_outlined, Icons.chevron_right_rounded),
                    size: arrowSize,
                    color: secondary,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

// What the reading made of a node, beside an icon that is level with the first line of the text.
class _Mark extends StatelessWidget {
  const _Mark({required this.icon, required this.color, required this.text});

  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.only(top: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 1),
              child: Icon(icon, size: MediaQuery.textScalerOf(context).scale(15), color: color),
            ),
            SizedBox(width: 5),
            Expanded(child: TextFont(text: text, fontSize: 12.5, maxLines: 3, textColor: color)),
          ],
        ),
      );
}

// Lists the screens of the scan, each with what it was taken for. Pops the index of the chosen one.
class _ScreenPickerSheet extends StatelessWidget {
  const _ScreenPickerSheet({required this.snapshots, required this.readings, required this.selected});

  final List<ScanSnapshot> snapshots;
  final Map<int, ScreenReading> readings;
  final int selected;

  @override
  Widget build(BuildContext context) {
    // A short list sizes itself. A long one fills the box, builds only the rows in view and opens at the
    // chosen screen.
    bool short = snapshots.length <= 6;
    return PopupFramework(
      title: "scan-screens".tr(),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.5),
        child: ScrollablePositionedList.builder(
          padding: EdgeInsets.zero,
          shrinkWrap: short,
          initialScrollIndex: short ? 0 : selected,
          itemCount: snapshots.length,
          itemBuilder: (context, i) => Tappable(
            key: ValueKey("scan-screen-$i"),
            color: i == selected ? Theme.of(context).colorScheme.secondaryContainer : Colors.transparent,
            borderRadius: 15,
            onTap: () => popRoute(context, i),
            child: Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextFont(text: "scan-screens-one".tr(args: ["${i + 1}"]), fontSize: 16, maxLines: 2),
                  TextFont(
                    text: _screenText(readings[snapshots[i].sequence]),
                    fontSize: 13,
                    maxLines: 3,
                    textColor: externalSecondaryText(context),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// The values of one node (EA-70). A tap on a value copies it. For a row, the first value is the text that the
// patterns of a template read. With `pickList`, a node with children pops its view ID or its class as the
// list of the template.
class ScanNodeSheet extends StatelessWidget {
  const ScanNodeSheet({required this.node, required this.marks, this.pickList = false, super.key});

  final ScanNode node;
  final ScanScreenMarks marks;
  final bool pickList;

  @override
  Widget build(BuildContext context) {
    ScanRow? row = marks.rows[node];
    List<int> b = node.bounds;
    String properties = [
      if (!node.visible) "scan-node-hidden".tr(),
      if (node.scrollable) "scan-node-scrollable".tr(),
      if (node.clickable) "scan-node-clickable".tr(),
      if (node.children.isNotEmpty) externalCount("scan-node-children", node.children.length),
      if ((node.collectionRows ?? 0) > 0) "scan-node-collection".tr(args: ["${node.collectionRows}"]),
      if (node.scrollY != null) "scan-node-scrolled".tr(args: ["${node.scrollY}"]),
    ].join(" · ");
    String? id = node.viewId;
    String? cls = node.cls;
    bool canBeList = pickList && node.children.isNotEmpty;
    return PopupFramework(
      title: node == marks.list ? "scan-screens-list".tr() : scanShortClass(node) ?? "scan-node-no-class".tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (row != null) ...[
            Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 6),
              child: _Mark(icon: _rowIcon(row.kind), color: _rowColor(context, row.kind), text: _rowText(context, row)),
            ),
            _NodeValue(name: "row", label: "scan-node-row".tr(), value: row.texts.join(scanRowSeparator)),
          ],
          if ((node.text ?? "").isNotEmpty)
            _NodeValue(name: "text", label: "scan-node-text".tr(), value: node.text!),
          if ((node.description ?? "").isNotEmpty)
            _NodeValue(name: "description", label: "scan-node-description".tr(), value: node.description!),
          if ((id ?? "").isNotEmpty) _NodeValue(name: "id", label: "scan-node-id".tr(), value: id!),
          if ((cls ?? "").isNotEmpty) _NodeValue(name: "class", label: "scan-node-class".tr(), value: cls!),
          _NodeValue(
            name: "position",
            label: "scan-node-position".tr(),
            value: "${b[0]}, ${b[1]} · ${b[2] - b[0]} × ${b[3] - b[1]}",
          ),
          if (properties.isNotEmpty)
            _NodeValue(name: "properties", label: "scan-node-properties".tr(), value: properties.capitalizeFirst),
          if (canBeList && (id ?? "").isNotEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 10),
              child: Button(
                key: const ValueKey("scan-node-use-id"),
                label: "scan-node-use-id".tr(),
                expandedLayout: true,
                onTap: () => popRoute(context, ScanListHint(viewId: id)),
              ),
            ),
          if (canBeList && (cls ?? "").isNotEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 8),
              child: Button(
                key: const ValueKey("scan-node-use-class"),
                label: "scan-node-use-class".tr(),
                expandedLayout: true,
                color: Theme.of(context).colorScheme.tertiaryContainer,
                textColor: Theme.of(context).colorScheme.onTertiaryContainer,
                onTap: () => popRoute(context, ScanListHint(cls: cls)),
              ),
            ),
        ],
      ),
    );
  }
}

// One value of a node with its name above it. A tap copies the value.
class _NodeValue extends StatelessWidget {
  const _NodeValue({required this.name, required this.label, required this.value});

  final String name;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Tappable(
        key: ValueKey("scan-node-$name"),
        color: Colors.transparent,
        borderRadius: 10,
        onTap: () => copyToClipboard(value),
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 4, vertical: 7),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFont(text: label, fontSize: 12.5, maxLines: 2, textColor: externalSecondaryText(context)),
                    TextFont(text: value, fontSize: 15, maxLines: 20),
                  ],
                ),
              ),
              SizedBox(width: 10),
              Icon(
                externalIcon(Icons.copy_outlined, Icons.copy_rounded),
                size: 18,
                color: externalSecondaryText(context),
              ),
            ],
          ),
        ),
      );
}

import 'dart:ui' show FlutterView;

import 'package:budget/colors.dart';
import 'package:budget/pages/editLabelsPage.dart';
import 'package:budget/struct/hashtags.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/noteLabels.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/browsableChips.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderEditable;

// Returns the labels A–Z by name, ignoring case, the order the sheet lists them in under its letter
// headers.
List<Label> alphabetical(Iterable<Label> labels) => [...labels]
  ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

// The header a label is listed under in the sheet: its first letter, "0–9" for numbers, and "#" for
// an old name that starts with a symbol.
String labelGroupOf(Label label) {
  String name = label.name.trim();
  if (name.isEmpty) return "#";
  String first = name.substring(0, 1);
  if (RegExp(r'^\d').hasMatch(first)) return "0–9";
  if (!isValidLabelName(name)) return "#";
  return first.toUpperCase();
}

// The row of the tags or of the people of a transaction (§4.1): the selected labels, then the suggested
// ones, then a chip that makes a new label. The box at its left opens the list of every label.
class NoteLabelRow extends StatelessWidget {
  const NoteLabelRow({required this.labels, required this.kind, super.key});

  final NoteLabels labels;
  final LabelKind kind;

  // The chips the row shows: the selected labels in the order they were selected, then up to
  // `maxSuggestedLabels` that are not selected, the most recently used first. Labels that no
  // transaction uses follow in their own order.
  List<Label> chipsOf(List<Label> active, List<String> selected) {
    Map<String, Label> byPk = {for (Label label in active) label.pk: label};
    List<Label> chips = [
      for (String pk in selected)
        if (byPk[pk] != null) byPk[pk]!,
    ];
    List<Label> others = [];
    for (String pk in labels.suggestedOf(kind)) {
      Label? label = byPk[pk];
      if (label != null && !label.archived && !selected.contains(pk)) {
        others.add(label);
      }
    }
    for (Label label in active) {
      if (!label.archived &&
          !selected.contains(label.pk) &&
          !others.contains(label)) {
        others.add(label);
      }
    }
    return [...chips, ...others.take(maxSuggestedLabels)];
  }

  @override
  Widget build(BuildContext context) {
    LabelKindSpec spec = labelSpecOf(kind);
    return ListenableBuilder(
      listenable: labels,
      builder: (context, _) {
        if (!labels.loaded) return const SizedBox.shrink();
        List<String> selected = labels.selectedPks(kind);
        List<Label> all = labels.labelsOf(kind);
        List<Label> active = [
          for (Label label in all)
            if (!label.archived || selected.contains(label.pk)) label,
        ];
        List<Label> sheet = [
          ...alphabetical(active),
          ...alphabetical([
            for (Label label in all)
              if (label.archived && !selected.contains(label.pk)) label,
          ]),
        ];
        List<Label> suggested = [
          for (String pk in labels.suggestedOf(kind))
            if (labels.labelOf(kind, pk) != null &&
                !labels.labelOf(kind, pk)!.archived)
              labels.labelOf(kind, pk)!,
        ].take(maxSuggestedLabels).toList();
        Map<String, int> usage = labels.usageOf(kind);
        bool outlined = appStateSettings["outlinedIcons"] == true;
        bool isEmpty = all.isEmpty && selected.isEmpty;
        return KeyedSubtree(
          key: ValueKey("labels-row-${kind.name}"),
          child: BrowsableChips<Label>(
            title: spec.titleKey.tr(),
            items: chipsOf(active, selected),
            sheetItems: sheet,
            alwaysBrowse: true,
            leadingIcon: outlined ? spec.outlinedIcon : spec.icon,
            allowMultipleSelected: true,
            compact: true,
            getLabel: (label) => spec.sigil + label.name,
            getSearchText: (label) => label.name,
            getGroup: labelGroupOf,
            isArchived: (label) => label.archived,
            getSelected: (label) => labels.isSelected(kind, label.pk),
            onSelected: (label) => labels.toggle(kind, label.pk),
            onLongPress: (label) => _openEditor(context, label: label),
            getEndInfo: (label) =>
                usage[label.pk] == null ? null : usage[label.pk].toString(),
            onCreate: (text) async => labels.createAndSelect(kind, text),
            createLabel: (text) => "create-label-named".tr(
              args: [spec.sigil + text],
            ),
            getCreateProblem: (text) => _createProblem(kind, text, all),
            onClear: () => labels.clear(kind),
            suggested: suggested,
            suggestedTitle: "picker-suggested".tr(),
            listTitle: (kind == LabelKind.tag ? "all-tags" : "all-people").tr(),
            maxLabelWidth: MediaQuery.sizeOf(context).width * 0.6,
            extraWidgetAfter: NewLabelChip(
              key: ValueKey("new-label-${kind.name}"),
              kind: kind,
              empty: isEmpty,
              onTap: () => _openEditor(context),
            ),
          ),
        );
      },
    );
  }

  // Opens the editor of a label, or of a new one. A new label, and the changes of an unsaved one, stay
  // on the page until the transaction is saved.
  Future<void> _openEditor(BuildContext context, {Label? label}) async {
    Label? saved = await openEditLabelPopup(context, kind, label: label, page: labels);
    if (saved == null) return;
    if (label == null) {
      labels.addLabel(kind, saved);
    } else if (labels.isUnsaved(kind, label.pk)) {
      labels.unsaved.put(kind, saved);
    }
  }

  String? _createProblem(LabelKind kind, String text, List<Label> all) {
    switch (labelNameProblem(text, all)) {
      case null:
        return null;
      case LabelNameProblem.empty:
        return "";
      case LabelNameProblem.startsWithSymbol:
        return "label-name-needs-letter".tr();
      case LabelNameProblem.duplicate:
        return (kind == LabelKind.tag ? "tag-name-exists" : "person-name-exists")
            .tr();
    }
  }
}

// The row of the tags or of the people in the filter sheet. It looks like the row of a transaction
// (`NoteLabelRow`): the same chips, the same box that opens the list, and no chip that makes a label.
class LabelFilterRow extends StatelessWidget {
  const LabelFilterRow({
    required this.kind,
    required this.labels,
    required this.selectedPks,
    required this.onToggle,
    super.key,
  });

  final LabelKind kind;
  final List<Label> labels;
  final List<String> selectedPks;
  final void Function(String pk) onToggle;

  @override
  Widget build(BuildContext context) {
    LabelKindSpec spec = labelSpecOf(kind);
    bool outlined = appStateSettings["outlinedIcons"] == true;
    List<Label> shown = [
      for (Label label in labels)
        if (!label.archived || selectedPks.contains(label.pk)) label,
    ];
    return KeyedSubtree(
      key: ValueKey("filter-row-${kind.name}"),
      child: BrowsableChips<Label>(
        title: spec.titleKey.tr(),
        items: shown,
        sheetItems: [
          ...alphabetical(shown),
          ...alphabetical([
            for (Label label in labels)
              if (!shown.contains(label)) label,
          ]),
        ],
        alwaysBrowse: true,
        compact: true,
        leadingIcon: outlined ? spec.outlinedIcon : spec.icon,
        getLabel: (label) => spec.sigil + label.name,
        getSearchText: (label) => label.name,
        getGroup: labelGroupOf,
        isArchived: (label) => label.archived,
        getSelected: (label) => selectedPks.contains(label.pk),
        onSelected: (label) => onToggle(label.pk),
        listTitle: (kind == LabelKind.tag ? "all-tags" : "all-people").tr(),
        maxLabelWidth: MediaQuery.sizeOf(context).width * 0.6,
      ),
    );
  }
}

// The chip at the end of a row that makes a new label. A kind with no label yet shows it as the line
// "Add a tag".
class NewLabelChip extends StatelessWidget {
  const NewLabelChip({
    required this.kind,
    required this.empty,
    required this.onTap,
    super.key,
  });

  final LabelKind kind;
  final bool empty;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    Color color = appStateSettings["materialYou"]
        ? Theme.of(context).colorScheme.secondary.withOpacity(0.5)
        : getColor(context, "lightDarkAccentHeavy");
    String text = kind == LabelKind.tag
        ? (empty ? "add-a-tag" : "new-tag").tr()
        : (empty ? "add-a-person" : "new-person").tr();
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 5),
      child: Tappable(
        color: Colors.transparent,
        borderRadius: 8,
        onTap: onTap,
        child: Container(
          height: compactChipRowHeight,
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            border: Border.all(width: 1.5, color: color),
            borderRadius: BorderRadiusDirectional.circular(8),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                outlined ? Icons.add_outlined : Icons.add_rounded,
                size: 18,
                color: color,
              ),
              const SizedBox(width: 4),
              TextFont(
                text: text,
                fontSize: 13,
                textColor: getColor(context, "textLight"),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// Wraps the text field of a note, and tells `labels` when the field gets or loses the focus and when the
// keyboard opens or closes under it. The keyboard's own hide button and Android's back gesture close
// it and leave the focus in the field.
class NoteLabelsFocus extends StatefulWidget {
  const NoteLabelsFocus({
    required this.labels,
    required this.child,
    this.onFocusChange,
    super.key,
  });

  final NoteLabels? labels;
  final ValueChanged<bool>? onFocusChange;
  final Widget child;

  @override
  State<NoteLabelsFocus> createState() => _NoteLabelsFocusState();
}

class _NoteLabelsFocusState extends State<NoteLabelsFocus>
    with WidgetsBindingObserver {
  late FlutterView view;
  bool focused = false;
  bool keyboardShown = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    view = View.of(context);
    keyboardShown = view.viewInsets.bottom > 0;
  }

  // A floating or hardware keyboard leaves no inset, so nothing changes here while the user types on it.
  @override
  void didChangeMetrics() {
    bool shown = view.viewInsets.bottom > 0;
    if (shown == keyboardShown) return;
    keyboardShown = shown;
    if (focused) widget.labels?.setKeyboardShown(shown);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Focus(
    onFocusChange: (hasFocus) {
      focused = hasFocus;
      widget.labels?.setNoteFocused(hasFocus);
      widget.onFocusChange?.call(hasFocus);
    },
    child: widget.child,
  );
}

// The chips under the note (§4.3): a dashed one for a word that can become a new tag or person, an
// outlined one for a label that was unselected here, and one for an archived label. Nothing shows
// when the note has none.
class NoteHashtagChips extends StatelessWidget {
  const NoteHashtagChips({required this.labels, super.key});

  final NoteLabels labels;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: labels,
      builder: (context, _) {
        List<Widget> chips = [];
        for (LabelKind kind in LabelKind.values) {
          LabelKindSpec spec = labelSpecOf(kind);
          HashtagReadout readout = labels.readoutOf(kind);
          for (HashtagHit hit in readout.createChips) {
            chips.add(
              _HashtagChip(
                key: ValueKey("create-chip-${kind.name}-${hit.key}"),
                text: "+ ${spec.sigil}${hit.token.name}",
                dashed: true,
                onTap: () =>
                    labels.createAndSelect(kind, hit.token.name, fromNote: true),
                onDismiss: () => labels.dismiss(kind, hit.key),
              ),
            );
          }
          for (HashtagHit hit in readout.archivedChips) {
            chips.add(
              _HashtagChip(
                key: ValueKey("archived-chip-${kind.name}-${hit.key}"),
                text:
                    "${spec.sigil}${hit.label!.name} (${"picker-archived-label".tr()})",
                onTap: () => labels.select(kind, hit.label!.id),
              ),
            );
          }
          for (HashtagHit hit in readout.dismissedChips) {
            chips.add(
              _HashtagChip(
                key: ValueKey("off-chip-${kind.name}-${hit.key}"),
                text:
                    "${spec.sigil}${hit.label!.name} · ${"label-chip-off".tr()}",
                onTap: () => labels.select(kind, hit.label!.id),
              ),
            );
          }
        }
        if (chips.isEmpty) return const SizedBox.shrink();
        return Align(
          alignment: AlignmentDirectional.centerStart,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(
              start: 2,
              end: 12,
              top: 8,
              bottom: 4,
            ),
            child: Wrap(spacing: 6, runSpacing: 6, children: chips),
          ),
        );
      },
    );
  }
}

class _HashtagChip extends StatelessWidget {
  const _HashtagChip({
    required this.text,
    required this.onTap,
    this.dashed = false,
    this.onDismiss,
    super.key,
  });

  final String text;
  final bool dashed;
  final VoidCallback onTap;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    Color color = Theme.of(context).colorScheme.primary;
    double maxWidth = MediaQuery.sizeOf(context).width * 0.8;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: CustomPaint(
        painter: _ChipBorderPainter(color: color, dashed: dashed),
        child: SizedBox(
          height: compactChipRowHeight,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Tappable(
                  color: Colors.transparent,
                  borderRadius: 10,
                  onTap: onTap,
                  child: Padding(
                    padding: EdgeInsetsDirectional.only(
                      start: 10,
                      end: onDismiss == null ? 10 : 4,
                    ),
                    child: TextFont(
                      text: text,
                      fontSize: 13,
                      textColor: color,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
              if (onDismiss != null)
                Tappable(
                  key: const ValueKey("dismiss-chip"),
                  color: Colors.transparent,
                  borderRadius: 10,
                  onTap: onDismiss,
                  child: const Padding(
                    padding: EdgeInsetsDirectional.only(start: 2, end: 8),
                    child: _CloseIcon(),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CloseIcon extends StatelessWidget {
  const _CloseIcon();

  @override
  Widget build(BuildContext context) => Icon(
    Icons.close_rounded,
    size: 16,
    color: Theme.of(context).colorScheme.primary,
  );
}

class _ChipBorderPainter extends CustomPainter {
  _ChipBorderPainter({required this.color, required this.dashed});

  final Color color;
  final bool dashed;

  @override
  void paint(Canvas canvas, Size size) {
    Paint paint = Paint()
      ..color = color.withOpacity(0.7)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    Path path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          (Offset.zero & size).deflate(0.6),
          const Radius.circular(10),
        ),
      );
    if (!dashed) {
      canvas.drawPath(path, paint);
      return;
    }
    for (var metric in path.computeMetrics()) {
      double distance = 0;
      while (distance < metric.length) {
        canvas.drawPath(metric.extractPath(distance, distance + 4), paint);
        distance += 7;
      }
    }
  }

  @override
  bool shouldRepaint(_ChipBorderPainter old) =>
      old.color != color || old.dashed != dashed;
}

// The bar of the labels that match the word after a `#` or `@` under the caret (§4.3). A tap puts the name in
// the note, and `onReplaced` receives the new text.
class HashtagSuggestionBar extends StatelessWidget {
  const HashtagSuggestionBar({
    required this.labels,
    required this.onReplaced,
    this.start = 12,
    this.top = 4,
    super.key,
  });

  final NoteLabels labels;
  final void Function(String text) onReplaced;
  // The room before the first chip and above the chips.
  final double start;
  final double top;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: labels,
      builder: (context, _) {
        CaretQuery? query = labels.caretQuery;
        List<Label> suggestions = query == null
            ? const []
            : labels.suggestionsFor(query);
        if (query == null || suggestions.isEmpty) {
          return const SizedBox.shrink();
        }
        String sigil = labelSpecOf(query.kind).sigil;
        Color color = Theme.of(context).colorScheme.primary;
        return _ShownWithCaret(
          caret: query.end,
          child: Container(
            key: const ValueKey("hashtag-suggestion-bar"),
            height: 40 + top,
            alignment: AlignmentDirectional.centerStart,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsetsDirectional.only(
                start: start,
                end: 12,
                top: top,
                bottom: 4,
              ),
              children: [
                for (Label label in suggestions)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 6),
                    child: Tappable(
                      key: ValueKey("suggestion-${label.pk}"),
                      color: color.withOpacity(0.12),
                      borderRadius: 10,
                      onTap: () =>
                          onReplaced(labels.applySuggestion(query, label)),
                      child: Padding(
                        padding: const EdgeInsetsDirectional.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        child: Center(
                          widthFactor: 1,
                          child: TextFont(
                            text: sigil + label.name,
                            fontSize: 14,
                            textColor: color,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// Scrolls the page around `child`, which stands below the text field that is being typed in, until `child`
// and the line of the caret are above the keyboard. It does so when `child` appears, when the caret moves
// and while the keyboard opens. Flutter itself only keeps the caret in sight, with little room below it, so on a
// short screen the keyboard would cover what stands under a field of several lines. When the page has no
// room for both, the line of the caret stays in sight.
class _ShownWithCaret extends StatefulWidget {
  const _ShownWithCaret({required this.caret, required this.child});

  // The index of the caret in the text.
  final int caret;
  final Widget child;

  @override
  State<_ShownWithCaret> createState() => _ShownWithCaretState();
}

class _ShownWithCaretState extends State<_ShownWithCaret>
    with WidgetsBindingObserver {
  // Keeps clear of the button that closes the keyboard, which stands over the end of the page.
  static const double _roomBelow = 64;

  bool scheduled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    scheduleReveal(const Duration(milliseconds: 100));
  }

  @override
  void didUpdateWidget(_ShownWithCaret oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.caret != widget.caret) {
      scheduleReveal(const Duration(milliseconds: 100));
    }
  }

  // Runs on every frame of the keyboard's animation, so each step needs no animation of its own.
  @override
  void didChangeMetrics() => scheduleReveal(Duration.zero);

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void scheduleReveal(Duration duration) {
    if (scheduled) return;
    scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      scheduled = false;
      if (mounted) reveal(duration);
    });
  }

  void reveal(Duration duration) {
    RenderObject? child = context.findRenderObject();
    if (child is! RenderBox || !child.hasSize) return;
    RenderEditable? field = FocusManager.instance.primaryFocus?.context
        ?.findAncestorStateOfType<EditableTextState>()
        ?.renderEditable;
    TextPosition? caret = field?.selection?.extent;
    double top = field == null || caret == null
        ? 0
        : child
            .globalToLocal(
              field.localToGlobal(field.getLocalRectForCaret(caret).topLeft),
            )
            .dy;
    child.showOnScreen(
      rect: Rect.fromLTRB(
        0,
        top < 0 ? top : 0,
        child.size.width,
        child.size.height + _roomBelow,
      ),
      duration: duration,
      curve: Curves.fastOutSlowIn,
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

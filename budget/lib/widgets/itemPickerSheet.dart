import 'dart:async';

import 'package:budget/colors.dart';
import 'package:budget/struct/hashtags.dart' show SearchHit, searchItems;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/functions.dart' show PlatformOS, getPlatform, popRoute;
import 'package:budget/widgets/radioItems.dart' show RadioMark;
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// A list of items shows its searchable sheet from this many items on.
const int browseChipsFrom = 4;
const int browseCategoriesFrom = 8;

// Whether a list of `itemCount` items offers the chevron box.
bool showsBrowseBox(
  int itemCount, {
  int from = browseChipsFrom,
  bool always = false,
}) => always || itemCount >= from;

// What an `ItemPickerSheet` shows and does. The owner of the selection builds a new configuration on
// every call, so the sheet and the chips behind it read one state.
class ItemPickerConfig<T> {
  const ItemPickerConfig({
    required this.title,
    required this.items,
    required this.getLabel,
    required this.getSelected,
    required this.onSelect,
    this.subtitle,
    this.multiSelect = true,
    this.getPartly,
    this.showsSelection = true,
    this.getMarkColor,
    this.getAvatar,
    this.getEndInfo,
    this.getDescription,
    this.getSearchText,
    this.getGroup,
    this.isArchived,
    this.standsForNone,
    this.onLongPress,
    this.onCreate,
    this.createLabel,
    this.getCreateProblem,
    this.onClear,
    this.onSelectAll,
    this.suggested = const [],
    this.suggestedTitle,
    this.listTitle,
    this.autofocusSearch = false,
    this.emptyMessage,
    this.control,
  });

  final String title;
  final String? subtitle;
  final List<T> items;
  final String Function(T item) getLabel;
  final bool Function(T item) getSelected;
  // Toggles the item of a multi-select list, or picks the item of a single-select list.
  final void Function(T item) onSelect;
  final bool multiSelect;
  // Whether some but not all of what a multi-select list stands for has the item. Its box shows a dash.
  final bool Function(T item)? getPartly;
  // Whether a multi-select list has Done and the chips of the selected items. Without them, the caller has a button of its
  // own.
  final bool showsSelection;
  // The color of a row's radio button or checkbox. Null draws it in the theme's colors.
  final Color? Function(T item)? getMarkColor;
  final Widget? Function(T item)? getAvatar;
  // The text at the right of a row, such as a total or a usage count.
  final String? Function(T item)? getEndInfo;
  // A second, smaller line under the label.
  final String? Function(T item)? getDescription;
  // The text a search matches, when it is not the label.
  final String Function(T item)? getSearchText;
  // The header a row is listed under, for lists that run A to Z.
  final String? Function(T item)? getGroup;
  // Archived items go to a collapsed section at the end.
  final bool Function(T item)? isArchived;
  // Tells the row that stands for an empty selection, such as "All". "Selected" and "Select all shown" of a
  // multi-select list leave it out.
  final bool Function(T item)? standsForNone;
  // The sheet reads its items again once the returned future completes, so a long press can change or
  // remove the item.
  final FutureOr<void> Function(T item)? onLongPress;
  // Creates an item from the text of the search field. Null hides the create row.
  final Future<void> Function(String text)? onCreate;
  final String Function(String text)? createLabel;
  // The reason a text cannot make an item, or null when it can.
  final String? Function(String text)? getCreateProblem;
  // Clears the selection of a multi-select list.
  final VoidCallback? onClear;
  // Selects several items in one change, for an owner that builds each new selection from the one it last
  // showed. Null passes the items to `onSelect` one by one.
  final void Function(List<T> items)? onSelectAll;
  final List<T> suggested;
  final String? suggestedTitle;
  final String? listTitle;
  final bool autofocusSearch;
  final String? emptyMessage;
  // Something else to set, above the search field.
  final Widget? control;
}

// Opens the sheet. Returns the item that a single-select list picked, or null.
Future<T?> openItemPickerSheet<T>(
  BuildContext context,
  ItemPickerConfig<T> Function() config,
) async {
  dynamic result = await openBottomSheet(
    context,
    popupWithKeyboard: true,
    showScrollbar: false,
    ItemPickerSheet<T>(config: config),
  );
  return result is T ? result : null;
}

// A searchable list of items. A single-select list closes at a tap. A multi-select list applies each tap at
// once, stays open, and closes with Done.
class ItemPickerSheet<T> extends StatefulWidget {
  const ItemPickerSheet({required this.config, this.embedded = false, super.key});
  final ItemPickerConfig<T> Function() config;
  // Leaves out the sheet's own frame and title, for a sheet that the caller frames.
  final bool embedded;

  @override
  State<ItemPickerSheet<T>> createState() => _ItemPickerSheetState<T>();
}

class _ItemPickerSheetState<T> extends State<ItemPickerSheet<T>> {
  String query = "";
  bool archivedOpen = false;

  final TextEditingController _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  // What is below the search field, and its height when the search began.
  final GlobalKey _belowSearch = GlobalKey();
  double _heightBeforeSearch = 0;

  void setQuery(String text) {
    if (query.trim().isEmpty && text.trim().isNotEmpty) {
      _heightBeforeSearch = _belowSearch.currentContext?.size?.height ?? 0;
    }
    setState(() => query = text);
  }

  ItemPickerConfig<T> get config => widget.config();

  // The owner updates its state in the callback, and the sheet reads it again once that has rebuilt. The
  // sheet then takes up its new height, so that the selected items don't push the last rows off the screen.
  // It stays where the user has scrolled it, so that the next row to tap doesn't move away.
  void refreshAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {});
      updateBottomSheet(context, keepScroll: true);
    });
  }

  void select(ItemPickerConfig<T> c, T item) {
    c.onSelect(item);
    if (c.multiSelect) {
      setState(() {});
      refreshAfterFrame();
    } else {
      popRoute(context, item);
    }
  }

  Future<void> longPress(ItemPickerConfig<T> c, T item) async {
    await c.onLongPress!(item);
    refreshAfterFrame();
  }

  @override
  Widget build(BuildContext context) {
    ItemPickerConfig<T> c = config;
    bool searching = query.trim().isNotEmpty;
    List<SearchHit<T>> hits = searchItems<T>(
      c.items,
      query,
      c.getSearchText ?? c.getLabel,
    ).where((hit) => !searching || hit.score > 0).toList();
    bool Function(T) archived = c.isArchived ?? (_) => false;
    List<SearchHit<T>> active = [for (SearchHit<T> h in hits) if (!archived(h.item)) h];
    List<SearchHit<T>> archivedHits = [for (SearchHit<T> h in hits) if (archived(h.item)) h];
    bool Function(T) standsForNone = c.standsForNone ?? (_) => false;
    List<T> selected = [
      for (T item in c.items) if (c.getSelected(item) && !standsForNone(item)) item,
    ];
    String? createProblem = searching ? c.getCreateProblem?.call(query.trim()) : null;
    bool canCreate = searching && c.onCreate != null && createProblem == null;

    // The rows: headers and items, flattened so that a long list builds only what shows.
    List<Widget> rows = [];
    String? lastGroup;
    for (SearchHit<T> hit in active) {
      String? group = c.getGroup?.call(hit.item);
      if (group != null && group != lastGroup && !searching) {
        rows.add(_header(context, group));
      }
      lastGroup = group;
      rows.add(_row(context, c, hit, selected));
    }
    if (archivedHits.isNotEmpty) {
      bool open = archivedOpen || searching;
      rows.add(
        Tappable(
          key: const ValueKey("picker-archived"),
          onTap: searching
              ? null
              : () {
                  setState(() => archivedOpen = !archivedOpen);
                  refreshAfterFrame();
                },
          color: Colors.transparent,
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(vertical: 10, horizontal: _inset),
            child: Row(
              children: [
                Expanded(
                  child: TextFont(
                    text: "picker-archived".tr(args: [archivedHits.length.toString()]),
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    textColor: getColor(context, "textLight"),
                  ),
                ),
                if (!searching)
                  _drawnPart(
                    Icon(
                      open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                      size: 20,
                    ),
                    emptySides: 5,
                  ),
              ],
            ),
          ),
        ),
      );
      if (open) {
        for (SearchHit<T> hit in archivedHits) {
          rows.add(_row(context, c, hit, selected, faint: true, archivedLabel: searching));
        }
      }
    }

    double maxListHeight = MediaQuery.sizeOf(context).height * 0.4;
    // Shrinking results don't shrink the sheet while the on-screen keyboard is up. The search field stays
    // where it is, and a sheet that fills the screen keeps its title below the status bar.
    double minHeight =
        searching && MediaQuery.viewInsetsOf(context).bottom > 0 ? _heightBeforeSearch : 0;
    Widget belowSearch = ConstrainedBox(
      key: _belowSearch,
      constraints: BoxConstraints(minHeight: minHeight),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (c.multiSelect && c.showsSelection && selected.isNotEmpty) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextFont(
                    key: const ValueKey("picker-selected"),
                    text: "picker-selected".tr(args: [selected.length.toString()]),
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                if (c.onClear != null)
                  GestureDetector(
                    key: const ValueKey("picker-clear"),
                    onTap: () {
                      c.onClear!();
                      setState(() {});
                      refreshAfterFrame();
                    },
                    child: TextFont(
                      text: "clear".tr(),
                      fontSize: 14,
                      textColor: Theme.of(context).colorScheme.primary,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (T item in selected)
                  InputChip(
                    label: TextFont(text: c.getLabel(item), fontSize: 13),
                    visualDensity: VisualDensity.compact,
                    onDeleted: () => select(c, item),
                  ),
              ],
            ),
          ],
          if (c.multiSelect && c.showsSelection && searching && active.isNotEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 8, start: _inset),
              child: GestureDetector(
                key: const ValueKey("picker-select-shown"),
                onTap: () {
                  List<T> shown = [
                    for (SearchHit<T> hit in [...active, ...archivedHits])
                      if (!c.getSelected(hit.item) && !standsForNone(hit.item)) hit.item,
                  ];
                  if (c.onSelectAll != null) {
                    if (shown.isNotEmpty) c.onSelectAll!(shown);
                  } else {
                    shown.forEach(c.onSelect);
                  }
                  setState(() {});
                  refreshAfterFrame();
                },
                child: TextFont(
                  text: "select-all-shown".tr(),
                  fontSize: 14,
                  textColor: Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
          if (!searching && c.suggested.isNotEmpty) ...[
            const SizedBox(height: 10),
            TextFont(
              text: c.suggestedTitle ?? "picker-suggested".tr(),
              fontSize: 14,
              fontWeight: FontWeight.bold,
            ),
            const SizedBox(height: 6),
            Wrap(
              key: const ValueKey("picker-suggested"),
              spacing: 6,
              runSpacing: 4,
              children: [
                for (T item in c.suggested)
                  FilterChip(
                    label: TextFont(text: c.getLabel(item), fontSize: 13),
                    visualDensity: VisualDensity.compact,
                    selected: c.getSelected(item),
                    onSelected: (_) => select(c, item),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsetsDirectional.only(bottom: 4, start: _inset),
            child: TextFont(
              key: const ValueKey("picker-count"),
              text: searching
                  ? "labels-count-of".tr(args: [
                      (active.length + archivedHits.length).toString(),
                      c.items.length.toString(),
                    ])
                  : (c.listTitle == null
                      ? c.items.length.toString()
                      : "picker-list-title".tr(args: [c.listTitle!, c.items.length.toString()])),
              fontSize: 13,
              textColor: getColor(context, "textLight"),
            ),
          ),
          if (canCreate)
            Tappable(
              key: const ValueKey("picker-create"),
              onTap: () async {
                String text = query.trim();
                await c.onCreate!(text);
                if (!mounted) return;
                _searchController.clear();
                setState(() => query = "");
                refreshAfterFrame();
              },
              color: Colors.transparent,
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(vertical: 10, horizontal: _inset),
                child: Row(
                  children: [
                    // As wide as a checkbox, so that the text starts where the labels do.
                    _drawnPart(
                      Icon(Icons.add_rounded, size: 20, color: Theme.of(context).colorScheme.primary),
                      emptySides: 1,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextFont(
                        text: (c.createLabel ?? (text) => text)(query.trim()),
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        textColor: Theme.of(context).colorScheme.primary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (createProblem != null)
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(vertical: 8, horizontal: _inset),
              child: TextFont(
                key: const ValueKey("picker-create-problem"),
                text: createProblem,
                fontSize: 13,
                textColor: Theme.of(context).colorScheme.error,
                maxLines: 3,
              ),
            ),
          if (rows.isEmpty && !canCreate)
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(vertical: 16),
              child: NoResults(
                message: searching
                    ? "picker-no-match".tr(args: [query.trim()])
                    : (c.emptyMessage ?? "picker-no-match".tr(args: [""])),
                noSearchResultsVariation: true,
                padding: EdgeInsetsDirectional.zero,
              ),
            )
          else
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxListHeight),
              child: ListView.builder(
                key: const ValueKey("picker-list"),
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                itemCount: rows.length,
                itemBuilder: (context, index) => rows[index],
              ),
            ),
        ],
      ),
    );
    Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (c.control != null) ...[
          c.control!,
          const SizedBox(height: 6),
        ],
        Row(
          children: [
            Expanded(
              child: TextInput(
                key: const ValueKey("picker-search"),
                controller: _searchController,
                labelText: "search".tr(),
                icon: appStateSettings["outlinedIcons"]
                    ? Icons.search_outlined
                    : Icons.search_rounded,
                autoFocus: c.autofocusSearch,
                onChanged: setQuery,
                padding: EdgeInsetsDirectional.zero,
              ),
            ),
            if (c.multiSelect && c.showsSelection) ...[
              const SizedBox(width: 10),
              Button(
                key: const ValueKey("picker-done"),
                label: "done".tr(),
                onTap: () => popRoute(context),
              ),
            ],
          ],
        ),
        belowSearch,
      ],
    );
    if (widget.embedded) return content;
    return PopupFramework(title: c.title, subtitle: c.subtitle, child: content);
  }

  // The space at both sides of a row, inside the fill of a selected one. Radio buttons, checkboxes, the count
  // and the headings of the list all start here.
  static const double _inset = 12;

  // Takes up only the width of what an icon draws, without the empty space at each of its sides, so that
  // the drawing itself lines up with what is above and below it.
  Widget _drawnPart(Icon icon, {required double emptySides}) => SizedBox(
    width: icon.size! - 2 * emptySides,
    height: icon.size,
    child: OverflowBox(
      minWidth: icon.size,
      maxWidth: icon.size,
      child: icon,
    ),
  );

  Widget _header(BuildContext context, String text) => Padding(
    padding: const EdgeInsetsDirectional.only(top: 10, bottom: 2, start: _inset),
    child: TextFont(
      text: text,
      fontSize: 13,
      fontWeight: FontWeight.bold,
      textColor: getColor(context, "textLight"),
    ),
  );

  // The label of a search result, with the match in bold.
  List<TextSpan> _boldMatch(
    BuildContext context,
    String label,
    SearchHit<T> hit,
    double fontSize,
  ) {
    TextStyle style = TextStyle(
      fontFamily: textFontFamily(),
      fontFamilyFallback: const ['Inter'],
      fontSize: fontSize,
      color: getColor(context, "black"),
    );
    return [
      TextSpan(text: label.substring(0, hit.matchStart), style: style),
      TextSpan(
        text: label.substring(hit.matchStart, hit.matchEnd),
        style: style.copyWith(fontWeight: FontWeight.bold),
      ),
      TextSpan(text: label.substring(hit.matchEnd), style: style),
    ];
  }

  Widget _row(
    BuildContext context,
    ItemPickerConfig<T> c,
    SearchHit<T> hit,
    List<T> selected, {
    bool faint = false,
    bool archivedLabel = false,
  }) {
    T item = hit.item;
    bool isSelected = c.getSelected(item);
    bool isPartly = !isSelected && c.getPartly?.call(item) == true;
    String label = c.getLabel(item);
    String? end = c.getEndInfo?.call(item);
    String? description = c.getDescription?.call(item);
    Color? markColor = c.getMarkColor?.call(item);
    Widget? avatar = c.getAvatar?.call(item);
    ColorScheme scheme = Theme.of(context).colorScheme;
    // The selected row of a single-select list is filled with a tint of its color.
    bool filled = !c.multiSelect && isSelected;
    const double labelSize = 16;
    // Moves what sits beside a one-line label level with it: a mark to the middle of the label's
    // capitals, and a smaller text to the label's baseline.
    Widget besideLabel(Widget child, {double? textSize}) => Transform.translate(
      offset: Offset(
        0,
        description != null
            ? 0
            : textSize == null
            ? textFontCapOffset(context, labelSize)
            : textFontBaselineOffset(context, labelSize) - textFontBaselineOffset(context, textSize),
      ),
      child: child,
    );
    // The match is bold when it is in the label, which a longer search text may start with.
    bool highlight = hit.matchStart >= 0 &&
        hit.matchEnd <= label.length &&
        (c.getSearchText?.call(item).startsWith(label) ?? true);
    Widget row = Tappable(
      key: ValueKey("picker-row-" + label),
      onTap: () => select(c, item),
      onLongPress: c.onLongPress == null ? null : () => longPress(c, item),
      borderRadius: getPlatform() == PlatformOS.isIOS ? 10 : 15,
      color: filled
          ? markColor?.withValues(alpha: 0.25) ?? scheme.secondaryContainer
          : Colors.transparent,
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        alignment: AlignmentDirectional.centerStart,
        padding: const EdgeInsetsDirectional.symmetric(vertical: 4, horizontal: _inset),
        child: Row(
          children: [
            if (c.multiSelect)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 12),
                child: besideLabel(
                  _drawnPart(
                    Icon(
                      isPartly
                          ? Icons.indeterminate_check_box_rounded
                          : isSelected
                              ? Icons.check_box_rounded
                              : Icons.check_box_outline_blank_rounded,
                      // Draws a box as wide as a radio button.
                      size: 24,
                      color: markColor ??
                          (isSelected || isPartly
                              ? scheme.primary
                              : getColor(context, "textLight")),
                    ),
                    emptySides: 3,
                  ),
                ),
              )
            else
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 12),
                child: besideLabel(RadioMark(selected: isSelected, color: markColor)),
              ),
            if (avatar != null)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 10),
                child: avatar,
              ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(
                    text: highlight ? "" : label,
                    fontSize: labelSize,
                    maxLines: 1,
                    richTextSpan: highlight ? _boldMatch(context, label, hit, labelSize) : null,
                  ),
                  if (description != null)
                    TextFont(
                      text: description,
                      fontSize: 13,
                      maxLines: 2,
                      textColor: getColor(context, "textLight"),
                    ),
                ],
              ),
            ),
            if (archivedLabel)
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 8),
                child: besideLabel(
                  textSize: 12,
                  TextFont(
                    text: "picker-archived-label".tr(),
                    fontSize: 12,
                    textColor: getColor(context, "textLight"),
                  ),
                ),
              ),
            if (end != null)
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 10),
                child: besideLabel(
                  textSize: 14,
                  TextFont(
                    text: end,
                    fontSize: 14,
                    textColor: getColor(context, "black").withValues(alpha: filled ? 1 : 0.7),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    return Opacity(
      opacity: faint ? 0.6 : 1,
      child: Semantics(
        inMutuallyExclusiveGroup: !c.multiSelect,
        checked: isSelected,
        child: row,
      ),
    );
  }
}

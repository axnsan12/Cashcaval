import 'package:budget/colors.dart';
import 'package:budget/struct/hashtags.dart' show SearchHit, searchItems;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/functions.dart' show popRoute;
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// A list of items shows its searchable sheet from this many items on.
const int browseChipsFrom = 4;
const int browseCategoriesFrom = 8;
// "Select account" shows its search field from this many accounts on.
const int accountSearchFrom = 6;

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
    this.getAvatar,
    this.getEndInfo,
    this.getSearchText,
    this.getGroup,
    this.isArchived,
    this.onLongPress,
    this.onCreate,
    this.createLabel,
    this.getCreateProblem,
    this.onClear,
    this.suggested = const [],
    this.suggestedTitle,
    this.listTitle,
    this.autofocusSearch = false,
    this.searchFrom = 0,
    this.emptyMessage,
  });

  final String title;
  final String? subtitle;
  final List<T> items;
  final String Function(T item) getLabel;
  final bool Function(T item) getSelected;
  // Toggles the item of a multi-select list, or picks the item of a single-select list.
  final void Function(T item) onSelect;
  final bool multiSelect;
  final Widget? Function(T item)? getAvatar;
  // The text at the right of a row, such as a total or a usage count.
  final String? Function(T item)? getEndInfo;
  // The text a search matches, when it is not the label.
  final String Function(T item)? getSearchText;
  // The header a row is listed under, for lists that run A to Z.
  final String? Function(T item)? getGroup;
  // Archived items go to a collapsed section at the end.
  final bool Function(T item)? isArchived;
  final void Function(T item)? onLongPress;
  // Creates an item from the text of the search field. Null hides the create row.
  final Future<void> Function(String text)? onCreate;
  final String Function(String text)? createLabel;
  // The reason a text cannot make an item, or null when it can.
  final String? Function(String text)? getCreateProblem;
  // Clears the selection of a multi-select list.
  final VoidCallback? onClear;
  final List<T> suggested;
  final String? suggestedTitle;
  final String? listTitle;
  final bool autofocusSearch;
  // The search field shows from this many items on.
  final int searchFrom;
  final String? emptyMessage;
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

  ItemPickerConfig<T> get config => widget.config();

  // The owner updates its state in the callback, and the sheet reads it again once that has rebuilt.
  void refreshAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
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

  @override
  Widget build(BuildContext context) {
    ItemPickerConfig<T> c = config;
    bool searching = query.trim().isNotEmpty;
    bool hasSearch = c.items.length >= c.searchFrom;
    List<SearchHit<T>> hits = searchItems<T>(
      c.items,
      query,
      c.getSearchText ?? c.getLabel,
    ).where((hit) => !searching || hit.score > 0).toList();
    bool Function(T) archived = c.isArchived ?? (_) => false;
    List<SearchHit<T>> active = [for (SearchHit<T> h in hits) if (!archived(h.item)) h];
    List<SearchHit<T>> archivedHits = [for (SearchHit<T> h in hits) if (archived(h.item)) h];
    List<T> selected = [for (T item in c.items) if (c.getSelected(item)) item];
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
          onTap: searching ? null : () => setState(() => archivedOpen = !archivedOpen),
          color: Colors.transparent,
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(vertical: 10, horizontal: 4),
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
                  Icon(
                    open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                    size: 20,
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
    Widget content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (hasSearch || c.multiSelect)
            Row(
              children: [
                if (hasSearch)
                  Expanded(
                    child: TextInput(
                      key: const ValueKey("picker-search"),
                      labelText: "search".tr(),
                      icon: appStateSettings["outlinedIcons"]
                          ? Icons.search_outlined
                          : Icons.search_rounded,
                      autoFocus: c.autofocusSearch,
                      onChanged: (text) => setState(() => query = text),
                      padding: EdgeInsetsDirectional.zero,
                    ),
                  )
                else
                  const Spacer(),
                if (c.multiSelect) ...[
                  const SizedBox(width: 10),
                  Button(
                    key: const ValueKey("picker-done"),
                    label: "done".tr(),
                    onTap: () => popRoute(context),
                  ),
                ],
              ],
            ),
          if (c.multiSelect && selected.isNotEmpty) ...[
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
          if (c.multiSelect && searching && active.isNotEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 8),
              child: GestureDetector(
                key: const ValueKey("picker-select-shown"),
                onTap: () {
                  for (SearchHit<T> hit in [...active, ...archivedHits]) {
                    if (!c.getSelected(hit.item)) c.onSelect(hit.item);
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
            padding: const EdgeInsetsDirectional.only(bottom: 4),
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
                setState(() => query = "");
                refreshAfterFrame();
              },
              color: Colors.transparent,
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(vertical: 10, horizontal: 4),
                child: Row(
                  children: [
                    Icon(Icons.add_rounded, size: 20, color: Theme.of(context).colorScheme.primary),
                    const SizedBox(width: 10),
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
              padding: const EdgeInsetsDirectional.symmetric(vertical: 8, horizontal: 4),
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
      );
    if (widget.embedded) return content;
    return PopupFramework(title: c.title, subtitle: c.subtitle, child: content);
  }

  Widget _header(BuildContext context, String text) => Padding(
    padding: const EdgeInsetsDirectional.only(top: 10, bottom: 2, start: 4),
    child: TextFont(
      text: text,
      fontSize: 13,
      fontWeight: FontWeight.bold,
      textColor: getColor(context, "textLight"),
    ),
  );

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
    String label = c.getLabel(item);
    String? end = c.getEndInfo?.call(item);
    Widget? avatar = c.getAvatar?.call(item);
    TextStyle base = TextStyle(
      fontFamily: textFontFamily(),
      fontFamilyFallback: const ['Inter'],
      fontSize: 16,
      color: getColor(context, "black"),
    );
    // The match is bold when the search text is the label.
    bool highlight = hit.matchStart >= 0 &&
        c.getSearchText == null &&
        hit.matchEnd <= label.length;
    return Opacity(
      opacity: faint ? 0.6 : 1,
      child: Tappable(
        key: ValueKey("picker-row-" + label),
        onTap: () => select(c, item),
        onLongPress: c.onLongPress == null ? null : () => c.onLongPress!(item),
        color: Colors.transparent,
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(vertical: 9, horizontal: 4),
          child: Row(
            children: [
              if (c.multiSelect)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 10),
                  child: Icon(
                    isSelected ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
                    size: 22,
                    color: isSelected
                        ? Theme.of(context).colorScheme.primary
                        : getColor(context, "textLight"),
                  ),
                ),
              if (avatar != null)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 10),
                  child: avatar,
                ),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    style: base.copyWith(
                      fontWeight: !c.multiSelect && isSelected ? FontWeight.bold : null,
                    ),
                    children: highlight
                        ? [
                            TextSpan(text: label.substring(0, hit.matchStart)),
                            TextSpan(
                              text: label.substring(hit.matchStart, hit.matchEnd),
                              style: const TextStyle(fontWeight: FontWeight.bold),
                            ),
                            TextSpan(text: label.substring(hit.matchEnd)),
                          ]
                        : [TextSpan(text: label)],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (archivedLabel)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 8),
                  child: TextFont(
                    text: "picker-archived-label".tr(),
                    fontSize: 12,
                    textColor: getColor(context, "textLight"),
                  ),
                ),
              if (end != null)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 10),
                  child: TextFont(
                    text: end,
                    fontSize: 14,
                    textColor: getColor(context, "textLight"),
                  ),
                ),
              if (!c.multiSelect && isSelected)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 8),
                  child: Icon(Icons.check_rounded, size: 20, color: Theme.of(context).colorScheme.primary),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

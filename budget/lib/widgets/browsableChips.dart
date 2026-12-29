import 'dart:async';

import 'package:budget/colors.dart';
import 'package:budget/widgets/itemPickerSheet.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/struct/settings.dart';
import 'package:flutter/material.dart';

export 'package:budget/widgets/itemPickerSheet.dart'
    show browseChipsFrom, browseCategoriesFrom, showsBrowseBox;

// A horizontal chip list that offers a searchable sheet of the same items. The chevron box at the left of the list
// opens the sheet when the list has `browseFrom` items or more, or always when `alwaysBrowse` is set. It
// takes the arguments of `SelectChips` and keeps its behaviour. The row and the sheet read and write the
// same state through `getSelected` and `onSelected`.
class BrowsableChips<T> extends StatefulWidget {
  const BrowsableChips({
    required this.items,
    required this.getLabel,
    required this.getSelected,
    required this.onSelected,
    this.title,
    this.subtitle,
    this.browseFrom = browseChipsFrom,
    this.alwaysBrowse = false,
    this.allowMultipleSelected = true,
    this.getCustomBorderColor,
    this.getCustomSelectedColor,
    this.getAvatar,
    this.getLabelIcon,
    this.getEndInfo,
    this.getSearchText,
    this.getGroup,
    this.isArchived,
    this.onLongPress,
    this.onCreate,
    this.createLabel,
    this.getCreateProblem,
    this.onClear,
    this.onBrowse,
    this.sheetItems,
    this.suggested = const [],
    this.suggestedTitle,
    this.listTitle,
    this.autofocusSearch = false,
    this.leadingIcon,
    this.extraWidgetAfter,
    this.wrapped = false,
    this.padding,
    this.extraHorizontalPadding,
    this.maxLabelWidth,
    this.compact = false,
    super.key,
  });

  final List<T> items;
  // The items of the sheet when it lists more than the chips do. Null lists `items`.
  final List<T>? sheetItems;
  final String Function(T item) getLabel;
  final bool Function(T item) getSelected;
  final void Function(T item) onSelected;
  final String? title;
  final String? subtitle;
  final int browseFrom;
  final bool alwaysBrowse;
  final bool allowMultipleSelected;
  final Color? Function(T item)? getCustomBorderColor;
  final Color? Function(T item)? getCustomSelectedColor;
  final Widget Function(T item)? getAvatar;
  // A small icon before the text of a chip.
  final IconData? Function(T item)? getLabelIcon;
  final String? Function(T item)? getEndInfo;
  final String Function(T item)? getSearchText;
  final String? Function(T item)? getGroup;
  final bool Function(T item)? isArchived;
  final FutureOr<void> Function(T item)? onLongPress;
  final Future<void> Function(String text)? onCreate;
  final String Function(String text)? createLabel;
  final String? Function(String text)? getCreateProblem;
  final VoidCallback? onClear;
  // Opens the list of the chevron box, in place of the sheet of these items. The future completes when the
  // list closes.
  final Future<void> Function()? onBrowse;
  final List<T> suggested;
  final String? suggestedTitle;
  final String? listTitle;
  final bool autofocusSearch;
  // The kind's icon, shown in the box before the chevron.
  final IconData? leadingIcon;
  final Widget? extraWidgetAfter;
  final bool wrapped;
  final EdgeInsetsDirectional? padding;
  final double? extraHorizontalPadding;
  final double? maxLabelWidth;
  // Draws the smaller chips of the tags and people rows. See `SelectChips.compact`.
  final bool compact;

  @override
  State<BrowsableChips<T>> createState() => _BrowsableChipsState<T>();
}

class _BrowsableChipsState<T> extends State<BrowsableChips<T>> {
  // Reads the current widget, so the sheet follows what the owner passes after each tap.
  ItemPickerConfig<T> config() => ItemPickerConfig<T>(
    title: widget.title ?? "",
    subtitle: widget.subtitle,
    items: widget.sheetItems ?? widget.items,
    getLabel: widget.getLabel,
    getSelected: widget.getSelected,
    onSelect: widget.onSelected,
    multiSelect: widget.allowMultipleSelected,
    getAvatar: widget.getAvatar,
    getEndInfo: widget.getEndInfo,
    getSearchText: widget.getSearchText,
    getGroup: widget.getGroup,
    isArchived: widget.isArchived,
    onLongPress: widget.onLongPress,
    onCreate: widget.onCreate,
    createLabel: widget.createLabel,
    getCreateProblem: widget.getCreateProblem,
    onClear: widget.onClear,
    suggested: widget.suggested,
    suggestedTitle: widget.suggestedTitle,
    listTitle: widget.listTitle,
    autofocusSearch: widget.autofocusSearch,
  );

  final GlobalKey<SelectChipsState<T>> _chips = GlobalKey();

  // Opens the list. The row stays in place while the list is open, and shows the first selected chip once it
  // has closed.
  Future<void> openList() async {
    await (widget.onBrowse?.call() ?? openItemPickerSheet<T>(context, config));
    // The row has the chips of the new selection after the next frame.
    await WidgetsBinding.instance.endOfFrame;
    _chips.currentState?.showSelected();
  }

  @override
  Widget build(BuildContext context) {
    bool browse = showsBrowseBox(
      widget.items.length,
      from: widget.browseFrom,
      always: widget.alwaysBrowse,
    );
    bool outlined = appStateSettings["outlinedIcons"] == true;
    return SelectChips<T>(
      key: _chips,
      items: widget.items,
      getLabel: widget.getLabel,
      getSelected: widget.getSelected,
      onSelected: widget.onSelected,
      allowMultipleSelected: widget.allowMultipleSelected,
      getCustomBorderColor: widget.getCustomBorderColor,
      getCustomSelectedColor: widget.getCustomSelectedColor,
      getAvatar: widget.getAvatar,
      getLabelIcon: widget.getLabelIcon,
      onLongPress: widget.onLongPress,
      wrapped: widget.wrapped,
      padding: widget.padding,
      extraHorizontalPadding: widget.extraHorizontalPadding,
      maxLabelWidth: widget.maxLabelWidth,
      compact: widget.compact,
      extraWidgetAfter: widget.extraWidgetAfter,
      extraWidgetBeforeSticky: browse,
      extraWidgetBefore: browse
          ? BrowseBox(
              key: const ValueKey("browse-box"),
              leadingIcon: widget.leadingIcon,
              height: widget.compact ? compactChipRowHeight : 52,
              // The list starts at the box and holds the gap itself, so the chips fade out in it.
              margin: const EdgeInsetsDirectional.only(start: 5),
              expandIcon:
                  outlined ? Icons.expand_more_outlined : Icons.expand_more_rounded,
              onTap: openList,
            )
          : null,
    );
  }
}

// The height of a row of compact chips: the chip and its box.
const double compactChipRowHeight = 28;

// The 40 dp box at the left of a chip list that opens the searchable sheet. A kind's icon, such as a tag's, shows
// before the chevron and widens the box.
class BrowseBox extends StatelessWidget {
  const BrowseBox({
    required this.onTap,
    required this.expandIcon,
    this.leadingIcon,
    this.height = 52,
    this.margin = const EdgeInsetsDirectional.symmetric(horizontal: 5),
    super.key,
  });
  final VoidCallback onTap;
  final IconData expandIcon;
  final IconData? leadingIcon;
  final double height;
  final EdgeInsetsDirectional margin;

  @override
  Widget build(BuildContext context) {
    if (leadingIcon == null) {
      return SelectChipsAddButtonExtraWidget(
        openPage: null,
        onTap: onTap,
        iconData: expandIcon,
        margin: margin,
      );
    }
    Color color = appStateSettings["materialYou"]
        ? Theme.of(context).colorScheme.secondary.withOpacity(0.3)
        : getColor(context, "lightDarkAccentHeavy");
    return Padding(
      padding: margin,
      child: Tappable(
        color: Colors.transparent,
        borderRadius: 8,
        onTap: onTap,
        child: Container(
          width: 62,
          height: height,
          decoration: BoxDecoration(
            border: Border.all(width: 1.5, color: color),
            borderRadius: BorderRadiusDirectional.circular(8),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(leadingIcon, size: 20, color: color),
              Icon(expandIcon, size: 22, color: color),
            ],
          ),
        ),
      ),
    );
  }
}

import 'package:budget/functions.dart';
import 'package:budget/struct/fonts.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/longColumn.dart';
import 'package:flutter/material.dart';

class RadioItems<T> extends StatefulWidget {
  final T initial;
  final List<T> items;
  final String Function(T item)? getDescription;
  final String Function(T item)? getEndInfo;
  // Builds a widget at the end of a row, after any end info; null leaves the
  // row without one.
  final Widget? Function(T item)? getEndWidget;
  final Function(T item) onChanged;
  final String Function(T item)? displayFilter;
  final Color? Function(T item)? colorFilter;
  final Function(T item)? onLongPress;
  final bool ifNullSelectNone;
  final bool itemsAreFonts;
  final bool Function(T item)? getSelected;

  const RadioItems({
    Key? key,
    required this.initial,
    required this.items,
    this.getDescription,
    this.getEndInfo,
    this.getEndWidget,
    required this.onChanged,
    this.onLongPress,
    this.displayFilter,
    this.colorFilter,
    this.getSelected,
    this.ifNullSelectNone = false,
    this.itemsAreFonts = false,
  }) : super(key: key);

  @override
  State<RadioItems<T>> createState() => _RadioItemsState<T>();
}

class _RadioItemsState<T> extends State<RadioItems<T>> {
  T? currentValue;

  @override
  void initState() {
    super.initState();
    currentValue = widget.initial;
  }

  // The page can change the choice itself, such as when the user types into a field that belongs to one.
  @override
  void didUpdateWidget(RadioItems<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initial != oldWidget.initial) currentValue = widget.initial;
  }

  @override
  Widget build(BuildContext context) {
    List<Widget> children = [];
    for (T item in widget.items) {
      bool selected = false;
      if (currentValue == item ||
          (widget.getSelected != null && widget.getSelected!(item)))
        selected = true;
      if (item == null && widget.ifNullSelectNone == true) selected = false;
      bool noDescription =
          widget.getDescription == null || widget.getDescription!(item) == "";
      Widget? endWidget =
          widget.getEndWidget == null ? null : widget.getEndWidget!(item);
      children.add(
        AnimatedSwitcher(
          duration: Duration(milliseconds: 150),
          child: Tappable(
            key: ValueKey((currentValue == item).toString()),
            onLongPress: widget.onLongPress != null
                ? () => widget.onLongPress!(item)
                : null,
            borderRadius: getPlatform() == PlatformOS.isIOS ? 10 : 15,
            color: selected
                ? Theme.of(context).colorScheme.secondaryContainer
                : Colors.transparent,
            onTap: () {
              setState(() {
                currentValue = item;
              });
              widget.onChanged(item);
            },
            // The row is the tap target, so the radio needs none of its own. It sits 12 from the
            // row's edge, and it's level with the capitals of a one-line name.
            child: Semantics(
              inMutuallyExclusiveGroup: true,
              checked: selected,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: EdgeInsetsDirectional.only(
                    start: 12,
                    end: widget.getEndInfo == null && widget.getEndWidget == null
                        ? 16
                        : 7,
                    top: 4,
                    bottom: 4,
                  ),
                  child: Row(
                    children: [
                      Transform.translate(
                        offset: Offset(
                            0,
                            noDescription
                                ? textFontCapOffset(context, 18)
                                : 0),
                        child: RadioMark(
                          selected: selected,
                          color: widget.colorFilter == null
                              ? null
                              : widget.colorFilter!(item),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (widget.itemsAreFonts == true &&
                                (item != defaultFontSetting ||
                                    appStateSettings["font"] !=
                                        defaultFontSetting))
                              Text(
                                widget.displayFilter == null
                                    ? item.toString()
                                    : widget.displayFilter!(item),
                                style: TextStyle(
                                  fontSize: noDescription ? 18 : 16,
                                  fontFamily:
                                      fontFamilyOfSetting(item.toString()),
                                ),
                              ),
                            if (widget.itemsAreFonts == false ||
                                (item == defaultFontSetting &&
                                    appStateSettings["font"] ==
                                        defaultFontSetting))
                              TextFont(
                                fontSize: noDescription ? 18 : 16,
                                text: widget.displayFilter == null
                                    ? item.toString()
                                    : widget.displayFilter!(item),
                                maxLines: 3,
                              ),
                            noDescription
                                ? SizedBox.shrink()
                                : TextFont(
                                    fontSize: 14,
                                    text: widget.getDescription == null
                                        ? ""
                                        : widget.getDescription!(item),
                                    maxLines: 3,
                                  ),
                          ],
                        ),
                      ),
                      if (widget.getEndInfo != null)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(start: 3),
                          child: TextFont(
                            fontSize: noDescription ? 18 : 16,
                            text: widget.getEndInfo == null
                                ? ""
                                : widget.getEndInfo!(item),
                            maxLines: 3,
                            textAlign: TextAlign.end,
                          ),
                        ),
                      if (endWidget != null)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(start: 3),
                          child: endWidget,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return LongColumn(children: children);
  }
}

class CheckItems<T> extends StatefulWidget {
  final List<T>? initial;
  final List<T> items;
  final Function(List<T> currentValues) onChanged;
  final String Function(T item, int itemIndex)? displayFilter;
  final Color? Function(T item)? colorFilter;
  final Function(T item)? onLongPress;
  final Widget Function(
      List<T> currentValues,
      T item,
      bool selected,
      void Function(T item) addItem,
      void Function(T item) removeItem)? buildSuffix;
  final double? minVerticalPadding;
  final bool allSelected;
  final bool syncWithInitial;
  final bool triggerInitialOnChanged;
  final IconData? selectedIcon;
  final IconData? unSelectedIcon;

  const CheckItems({
    Key? key,
    this.initial,
    required this.items,
    required this.onChanged,
    this.onLongPress,
    this.displayFilter,
    this.colorFilter,
    this.buildSuffix,
    this.minVerticalPadding,
    this.allSelected = false,
    this.syncWithInitial = false,
    this.triggerInitialOnChanged = true,
    this.selectedIcon,
    this.unSelectedIcon,
  }) : super(key: key);

  @override
  State<CheckItems<T>> createState() => _CheckItemsState<T>();
}

class _CheckItemsState<T> extends State<CheckItems<T>> {
  List<T> currentValues = [];

  @override
  void initState() {
    super.initState();
    currentValues = widget.initial ?? [];
    Future.delayed(Duration.zero, () {
      if (widget.triggerInitialOnChanged) widget.onChanged(currentValues);
    });
  }

  @override
  void didUpdateWidget(covariant CheckItems<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget != widget && widget.syncWithInitial) {
      setState(() {
        currentValues = widget.initial ?? [];
      });
    }
  }

  void addEntry(T item) {
    int index = currentValues.indexOf(item);
    if (index == -1) {
      currentValues.add(item);
    }
    widget.onChanged(currentValues);
  }

  void removeEntry(T item) {
    int index = currentValues.indexOf(item);
    if (index != -1) {
      currentValues.removeAt(index);
    }
    widget.onChanged(currentValues);
  }

  @override
  Widget build(BuildContext context) {
    List<Widget> children = [];
    double borderRadius = getPlatform() == PlatformOS.isIOS ? 10 : 15;
    for (int itemIndex = 0; itemIndex < widget.items.length; itemIndex++) {
      T item = widget.items[itemIndex];
      bool selected = false;
      if (currentValues.contains(item) || widget.allSelected) selected = true;
      bool isAfterSelected =
          widget.allSelected && itemIndex != widget.items.length - 1 ||
              nullIfIndexOutOfRange(widget.items, itemIndex + 1) != null &&
                  currentValues.contains(widget.items[itemIndex + 1]);
      bool isBeforeSelected = widget.allSelected && itemIndex != 0 ||
          nullIfIndexOutOfRange(widget.items, itemIndex - 1) != null &&
              currentValues.contains(widget.items[itemIndex - 1]);
      children.add(
        AnimatedSwitcher(
          duration: Duration(milliseconds: 150),
          child: Tappable(
            customBorderRadius: BorderRadius.vertical(
              top: Radius.circular(
                isBeforeSelected ? 0 : borderRadius,
              ),
              bottom: Radius.circular(
                isAfterSelected ? 0 : borderRadius,
              ),
            ),
            key: ValueKey(selected.toString()),
            onLongPress: widget.onLongPress != null
                ? () => widget.onLongPress!(item)
                : null,
            borderRadius: borderRadius,
            color: selected
                ? Theme.of(context).colorScheme.secondaryContainer
                : Colors.transparent,
            onTap: () {
              setState(() {
                int index = currentValues.indexOf(item);
                if (index != -1) {
                  currentValues.removeAt(index);
                } else {
                  currentValues.add(item);
                }
              });
              widget.onChanged(currentValues);
            },
            child: ListTile(
              minVerticalPadding: widget.minVerticalPadding,
              title: Transform.translate(
                offset: Offset(-12, 0).withDirectionality(context),
                child: Row(
                  children: [
                    Expanded(
                      child: TextFont(
                        fontSize: 18,
                        text: widget.displayFilter == null
                            ? item.toString()
                            : widget.displayFilter!(item, itemIndex),
                        maxLines: 3,
                      ),
                    ),
                    widget.buildSuffix != null
                        ? widget.buildSuffix!(currentValues, item, selected,
                            addEntry, removeEntry)
                        : SizedBox.shrink()
                  ],
                ),
              ),
              dense: true,
              contentPadding: EdgeInsetsDirectional.only(end: 0, start: 16),
              leading: Padding(
                padding: const EdgeInsetsDirectional.only(end: 5),
                child: selected
                    ? Icon(
                        widget.selectedIcon ?? Icons.check_box,
                        color: widget.colorFilter != null
                            ? widget.colorFilter!(item)
                            : null,
                      )
                    : Icon(
                        widget.unSelectedIcon ?? Icons.check_box_outline_blank,
                        color: widget.colorFilter != null
                            ? widget.colorFilter!(item)
                            : null,
                      ),
              ),
            ),
          ),
        ),
      );
    }
    return LongColumn(children: children);
  }
}

// Draws a radio button the size Material draws one, without the tap target around it. `color`
// draws both states; without it, the radio is the primary color when selected and the
// secondary text color when not.
class RadioMark extends StatelessWidget {
  const RadioMark({required this.selected, this.color, super.key});

  final bool selected;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    ColorScheme scheme = Theme.of(context).colorScheme;
    Color ring = color ?? (selected ? scheme.primary : scheme.onSurfaceVariant);
    return Container(
      width: 18,
      height: 18,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: ring, width: 2),
      ),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        width: selected ? 9 : 0,
        height: selected ? 9 : 0,
        decoration: BoxDecoration(shape: BoxShape.circle, color: ring),
      ),
    );
  }
}

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/linearGradientFadedEdges.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'dart:async';
import 'package:budget/colors.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import 'package:budget/pages/addButton.dart';
import 'util/widgetSize.dart';

class SelectChips<T> extends StatefulWidget {
  const SelectChips({
    super.key,
    required this.items,
    required this.getSelected,
    required this.onSelected,
    required this.getLabel,
    this.getCustomBorderColor,
    this.getCustomSelectedColor,
    this.extraWidgetBefore,
    this.extraWidgetAfter,
    this.onLongPress,
    this.wrapped = false,
    this.extraHorizontalPadding,
    this.getAvatar,
    this.getLabelIcon,
    this.selectedColor,
    this.scrollablePositionedList = true,
    this.padding,
    // If allowMultipleSelected, we use check marks
    this.allowMultipleSelected = true,
    this.extraWidgetBeforeSticky = false,
    this.backgroundColor,
    this.maxLabelWidth,
    this.compact = false,
    this.fittingChips = 1,
  });
  final List<T> items;
  final bool Function(T) getSelected;
  final Function(T) onSelected;
  final String Function(T) getLabel;
  final Color? Function(T)? getCustomBorderColor;
  final Color? Function(T)? getCustomSelectedColor;
  final Widget? extraWidgetBefore;
  final Widget? extraWidgetAfter;
  final Function(T)? onLongPress;
  final bool wrapped;
  final double? extraHorizontalPadding;
  final Widget Function(T)? getAvatar;
  // Cashcaval: a small icon before the text of a chip, which keeps its check mark.
  final IconData? Function(T)? getLabelIcon;
  final Color? selectedColor;
  final scrollablePositionedList;
  final EdgeInsetsDirectional? padding;
  final bool allowMultipleSelected;
  final bool extraWidgetBeforeSticky;
  final Color? backgroundColor;
  // Keeps each label on one line, cut with an ellipsis past this width.
  final double? maxLabelWidth;
  // Draws smaller chips, 28 dp tall with a 13 pt label instead of 15 pt.
  final bool compact;
  // How many of the first chips fit beside each other. The row opens at its start when one of them is selected.
  final int fittingChips;

  @override
  State<SelectChips<T>> createState() => SelectChipsState<T>();
}

class SelectChipsState<T> extends State<SelectChips<T>> {
  // The height of a chip with an icon, until the first frame has measured the row's own chips. A chip can't be laid out
  // without any height.
  double heightOfScroll = 38;
  final ItemScrollController itemScrollController = ItemScrollController();
  final ScrollOffsetController scrollOffsetController =
      ScrollOffsetController();
  bool isDoneAnimation = false;
  final GlobalKey _listKey = GlobalKey();

  // Whether a widget stays at the start of the row while the chips scroll under it.
  bool get _hasStickyBox =>
      widget.extraWidgetBeforeSticky && widget.extraWidgetBefore != null;

  @override
  void initState() {
    if (widget.wrapped == false) {
      Future.delayed(Duration(milliseconds: 0), () {
        int index = _firstSelected;
        if (index < widget.fittingChips || !itemScrollController.isAttached) return;
        itemScrollController.scrollTo(
          index: _listIndexOf(index),
          duration: Duration(milliseconds: 500),
          curve: Curves.easeInOutCubicEmphasized,
          alignment: _alignmentOf(index),
        );
      });
      Future.delayed(Duration(milliseconds: 1000), () {
        if (mounted)
          setState(() {
            isDoneAnimation = true;
          });
      });
    }
    super.initState();
  }

  int get _firstSelected => widget.items.indexWhere(widget.getSelected);

  // The place of the chip at `index` in the list. A non-sticky leading widget is the first item of the list.
  int _listIndexOf(int index) =>
      index > 0 && widget.extraWidgetBefore != null && !_hasStickyBox
          ? index + 1
          : index;

  // Where the chip at `index` stops, as a part of the list's width. A sticky leading widget sits outside the
  // list, and the chip stops as far from it as the first chip does before any scroll. The first chip holds
  // that space itself.
  double _alignmentOf(int index) => index == 0
      ? 0
      : _hasStickyBox
          ? selectChipMargin / (_listKey.currentContext?.size?.width ?? 330)
          : 0.06;

  // Moves the row to its first selected chip. A row without one stays where it is, and so does a wrapped row.
  // This jumps, because an animated scroll stops at the wrong place after the user has dragged the row: the
  // list then reports wrong positions for the chips before those in view.
  void showSelected() {
    int index = _firstSelected;
    if (index < 0 || !itemScrollController.isAttached) return;
    itemScrollController.jumpTo(
      index: _listIndexOf(index),
      alignment: _alignmentOf(index),
    );
  }

  Widget _withIcon(IconData? icon, Widget label) => icon == null
      ? label
      : Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: widget.compact ? 14 : 16),
            const SizedBox(width: 4),
            Flexible(child: label),
          ],
        );

  @override
  Widget build(BuildContext context) {
    List<Widget> children = [
      if (widget.extraWidgetBefore != null &&
          widget.extraWidgetBeforeSticky == false)
        widget.extraWidgetBefore ?? SizedBox.shrink(),
      ...List<Widget>.generate(
        widget.items.length,
        (int index) {
          T item = widget.items[index];
          bool selected = widget.getSelected(item);
          String label = widget.getLabel(item);
          Widget? avatar =
              widget.getAvatar == null ? null : widget.getAvatar!(item);
          double opacity = 1;
          if (item is Budget && item.archived == true ||
              item is Objective && item.archived == true) {
            if (selected) {
              opacity = 0.6;
            } else {
              opacity = 0.3;
            }
          }
          return Opacity(
            opacity: opacity,
            child: Padding(
              padding: const EdgeInsetsDirectional.symmetric(
                  horizontal: selectChipMargin),
              child: Material(
                color: Colors.transparent,
                child: _ChipLongPress(
                  onLongPress: () {
                    if (widget.onLongPress != null) widget.onLongPress!(item);
                  },
                  child: Theme(
                    data: Theme.of(context)
                        .copyWith(canvasColor: Colors.transparent),
                    child: ChoiceChip(
                      avatar: avatar == null
                          ? null
                          : Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              mainAxisSize: MainAxisSize.max,
                              children: [
                                avatar,
                              ],
                            ),
                      labelPadding: avatar == null
                          ? (widget.compact
                              // Sets how far the text sits from the side borders. A selected chip
                              // has the check mark at its start.
                              ? EdgeInsetsDirectional.only(
                                  start: selected ? 4 : 10, end: 10)
                              : null)
                          : EdgeInsetsDirectional.only(
                              start: 5, end: 10, top: 1, bottom: 1),
                      padding: avatar == null
                          ? (widget.compact
                              ? EdgeInsetsDirectional.only(
                                  start: selected ? 4 : 0,
                                  top: 5.5,
                                  bottom: 5.5)
                              : null)
                          : EdgeInsetsDirectional.only(
                              start: 10, top: 7, bottom: 7),
                      showCheckmark: widget.allowMultipleSelected == true &&
                          avatar == null,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      // The row clips at the height of its chips, so a shadow would be cut off.
                      pressElevation: 0,
                      visualDensity: widget.compact
                          ? const VisualDensity(horizontal: 0, vertical: -3)
                          : null,
                      backgroundColor: widget.backgroundColor,
                      selectedColor: widget.getCustomSelectedColor != null &&
                              widget.getCustomSelectedColor!(item) != null
                          ? widget.getCustomSelectedColor!(item)
                          : widget.selectedColor ??
                              (appStateSettings["materialYou"]
                                  ? null
                                  : (Theme.of(context).brightness ==
                                          Brightness.light
                                      ? dynamicPastel(
                                          context,
                                          getColor(
                                              context, "lightDarkAccentHeavy"),
                                          inverse: true,
                                          amount: 0.05)
                                      : getColor(
                                          context, "lightDarkAccentHeavy"))),
                      side: widget.getCustomBorderColor == null ||
                              widget.getCustomBorderColor!(item) == null ||
                              widget.getCustomBorderColor!(item) == null
                          ? null
                          : BorderSide(
                              color: widget.getCustomBorderColor!(item)!,
                            ),
                      label: _withIcon(
                        widget.getLabelIcon?.call(item),
                        widget.maxLabelWidth == null
                            ? TextFont(
                                text: label,
                                fontSize: widget.compact ? 13 : 15,
                              )
                            : ConstrainedBox(
                                constraints: BoxConstraints(
                                    maxWidth: widget.maxLabelWidth!),
                                child: TextFont(
                                  text: label,
                                  fontSize: widget.compact ? 13 : 15,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                      ),
                      selected: selected,
                      onSelected: (bool selected) {
                        widget.onSelected(item);
                      },
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ).toList(),
      if (widget.extraWidgetAfter != null)
        widget.extraWidgetAfter ?? SizedBox.shrink(),
    ];

    // The first chip is as far from a sticky box as the chips are from each other. The space belongs to the
    // chip, because the list has no padding in a right-to-left language.
    const EdgeInsetsDirectional afterBox =
        EdgeInsetsDirectional.only(start: selectChipMargin);
    if (_hasStickyBox && widget.wrapped == false && children.isNotEmpty) {
      children[0] = Padding(padding: afterBox, child: children[0]);
    }

    // The chip that sizes the row. A sticky leading widget is outside the list, so the list starts with a chip.
    int firstChipIndex =
        widget.extraWidgetBefore != null && widget.extraWidgetBeforeSticky == false
            ? 1
            : 0;

    EdgeInsetsDirectional scrollPadding = widget.padding ??
        EdgeInsetsDirectional.only(
          start: _hasStickyBox ? 0 : (widget.extraHorizontalPadding ?? 0) + 18,
          end: (widget.extraHorizontalPadding ?? 0) + 18,
        );

    return Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 8),
      child: Stack(
        children: [
          children.length > firstChipIndex
              ? IgnorePointer(
                  child: Visibility(
                    maintainSize: true,
                    maintainAnimation: true,
                    maintainState: true,
                    child: Opacity(
                      opacity: 0,
                      child: WidgetSize(
                        onChange: (Size size) {
                          setState(() {
                            heightOfScroll = size.height;
                          });
                        },
                        child: children[firstChipIndex],
                      ),
                    ),
                  ),
                )
              : SizedBox.shrink(),
          ConstrainedBox(
            constraints: BoxConstraints(
                maxHeight: widget.wrapped ? double.infinity : heightOfScroll),
            child: Row(
              children: [
                if (widget.extraWidgetBefore != null &&
                    widget.extraWidgetBeforeSticky)
                  SizedBox(
                    height: heightOfScroll,
                    child: Padding(
                      padding: EdgeInsetsDirectional.only(
                          start: (widget.extraHorizontalPadding ?? 0) + 18),
                      child: widget.extraWidgetBefore ?? SizedBox.shrink(),
                    ),
                  ),
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: widget.wrapped
                        ? Padding(
                            padding: _hasStickyBox
                                ? scrollPadding.add(afterBox)
                                : scrollPadding,
                            child: Wrap(
                              runSpacing: 10,
                              children: [
                                for (Widget child in children)
                                  SizedBox(height: heightOfScroll, child: child)
                              ],
                            ),
                          )
                        : LinearGradientFadedEdges(
                            enableBottom: false,
                            enableEnd: false,
                            enableTop: false,
                            enableStart: _hasStickyBox,
                            // Fades the chips in the gap after the box, so that the
                            // first chip in view is whole.
                            gradientSize: 2 * selectChipMargin,
                            child: SizedBox(
                              key: _listKey,
                              height: heightOfScroll,
                              child: widget.scrollablePositionedList == false
                                  ? SingleChildScrollView(
                                      child: Row(
                                        children: children,
                                        mainAxisAlignment:
                                            MainAxisAlignment.start,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                      ),
                                      padding: scrollPadding,
                                      scrollDirection: Axis.horizontal,
                                    )
                                  : ScrollablePositionedList.builder(
                                      itemCount: children.length,
                                      itemBuilder: (context, index) =>
                                          children[index],
                                      itemScrollController:
                                          itemScrollController,
                                      scrollOffsetController:
                                          scrollOffsetController,
                                      padding: directionalityReverse(context) ==
                                              -1
                                          ? EdgeInsets.zero
                                          : convertEdgeInsetsDirectionalToEdgeInsets(
                                              context, scrollPadding),
                                      scrollDirection: Axis.horizontal,
                                      shrinkWrap: true,
                                      // physics:
                                      //     isDoneAnimation ? ScrollPhysics() : BouncingScrollPhysics(),
                                    ),
                            ),
                          ),
                  ),
                ),
              ],
            ),
          )
        ],
      ),
    );
  }
}

// The space on each side of a chip, half of the gap between two chips.
const double selectChipMargin = 5;

// Adds a long press to a chip, and a right click with a mouse. It draws no ink of its own: the chip
// draws its highlight in its rounded shape, and a second one behind it would show at the corners.
class _ChipLongPress extends StatelessWidget {
  const _ChipLongPress({required this.onLongPress, required this.child});
  final VoidCallback onLongPress;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // On iOS a pressed chip fades, like every other button.
    if (getPlatform() == PlatformOS.isIOS) {
      return Tappable(
        onLongPress: onLongPress,
        color: Colors.transparent,
        child: child,
      );
    }
    return Listener(
      onPointerDown: (event) {
        if (event.kind == PointerDeviceKind.mouse &&
            event.buttons == kSecondaryMouseButton) {
          onLongPress();
        }
      },
      child: GestureDetector(
        onLongPress: Feedback.wrapForLongPress(onLongPress, context),
        child: child,
      ),
    );
  }
}

class SelectChipsAddButtonExtraWidget extends StatelessWidget {
  const SelectChipsAddButtonExtraWidget({
    required this.openPage,
    this.onTap,
    this.iconData,
    this.margin = const EdgeInsetsDirectional.symmetric(horizontal: selectChipMargin),
    super.key,
  });
  final Widget? openPage;
  final IconData? iconData;
  final VoidCallback? onTap;
  final EdgeInsetsDirectional margin;

  @override
  Widget build(BuildContext context) {
    return AddButton(
      icon: iconData,
      onTap: onTap ?? () {},
      width: 40,
      margin: margin,
      openPage: openPage,
      borderRadius: 8,
    );
  }
}

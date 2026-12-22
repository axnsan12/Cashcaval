import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/linearGradientFadedEdges.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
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
    this.selectedColor,
    this.scrollablePositionedList = true,
    this.padding,
    // If allowMultipleSelected, we use check marks
    this.allowMultipleSelected = true,
    this.extraWidgetBeforeSticky = false,
    this.backgroundColor,
    this.maxLabelWidth,
    this.compact = false,
    this.fadeColor,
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
  // The colour of the fade beside a sticky leading widget. Null takes the page background, so a row on a
  // sheet passes the sheet's colour.
  final Color? fadeColor;

  @override
  State<SelectChips<T>> createState() => _SelectChipsState<T>();
}

class _SelectChipsState<T> extends State<SelectChips<T>> {
  double heightOfScroll = 0;
  final ItemScrollController itemScrollController = ItemScrollController();
  final ScrollOffsetController scrollOffsetController =
      ScrollOffsetController();
  bool isDoneAnimation = false;

  @override
  void initState() {
    if (widget.wrapped == false) {
      Future.delayed(Duration(milliseconds: 0), () {
        int? scrollToIndex = null;
        int currentIndex = 0;
        for (T item in widget.items) {
          if (widget.getSelected(item)) {
            scrollToIndex = currentIndex;
            break;
          }
          currentIndex++;
        }
        // A non-sticky leading widget is the first item of the list.
        if (widget.extraWidgetBefore != null &&
            widget.extraWidgetBeforeSticky == false &&
            scrollToIndex != null &&
            scrollToIndex > 0) {
          scrollToIndex = scrollToIndex + 1;
        }
        if (scrollToIndex != null && scrollToIndex != 0) {
          itemScrollController.scrollTo(
            index: scrollToIndex,
            duration: Duration(milliseconds: 500),
            curve: Curves.easeInOutCubicEmphasized,
            // A sticky leading widget sits outside the list, so the selected
            // chip can start right at the list's leading edge.
            alignment: widget.extraWidgetBeforeSticky &&
                    widget.extraWidgetBefore != null
                ? 0.03
                : 0.06,
          );
        }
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
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 5),
              child: Material(
                color: Colors.transparent,
                child: Tappable(
                  onLongPress: () {
                    if (widget.onLongPress != null) widget.onLongPress!(item);
                  },
                  color: Colors.transparent,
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
                      label: widget.maxLabelWidth == null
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

    // The chip that sizes the row. A sticky leading widget is outside the list, so the list starts with a chip.
    int firstChipIndex =
        widget.extraWidgetBefore != null && widget.extraWidgetBeforeSticky == false
            ? 1
            : 0;

    EdgeInsetsDirectional scrollPadding = widget.padding ??
        EdgeInsetsDirectional.only(
          start: widget.extraWidgetBeforeSticky == true &&
                  widget.extraWidgetBefore != null
              ? (widget.extraHorizontalPadding ?? 0) + 3
              : (widget.extraHorizontalPadding ?? 0) + 18,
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
                            padding: widget.padding ??
                                EdgeInsetsDirectional.symmetric(
                                    horizontal:
                                        (widget.extraHorizontalPadding ?? 0) +
                                            18),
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
                            gradientColor: widget.fadeColor,
                            enableStart: widget.extraWidgetBeforeSticky &&
                                widget.extraWidgetBefore != null,
                            child: SizedBox(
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

class SelectChipsAddButtonExtraWidget extends StatelessWidget {
  const SelectChipsAddButtonExtraWidget({
    required this.openPage,
    this.onTap,
    this.iconData,
    super.key,
  });
  final Widget? openPage;
  final IconData? iconData;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return AddButton(
      icon: iconData,
      onTap: onTap ?? () {},
      width: 40,
      margin: EdgeInsetsDirectional.symmetric(horizontal: 5, vertical: 0),
      openPage: openPage,
      borderRadius: 8,
    );
  }
}

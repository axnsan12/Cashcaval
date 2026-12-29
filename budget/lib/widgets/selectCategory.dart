import 'dart:math';

import 'package:budget/struct/ai/categorySuggester.dart';
import 'package:budget/widgets/categorySuggestion.dart';
import 'package:budget/widgets/linearGradientFadedEdges.dart';
import 'package:budget/widgets/browsableChips.dart';
import 'package:budget/widgets/itemPickerSheet.dart';
import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addCategoryPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart'
    hide SliverReorderableList, ReorderableDelayedDragStartListener;
import 'package:flutter/services.dart';
import 'package:reorderable_grid_view/reorderable_grid_view.dart';

import 'package:budget/pages/addButton.dart';

class SelectCategory extends StatefulWidget {
  SelectCategory({
    Key? key,
    this.setSelectedCategory,
    this.setSelectedCategories,
    this.selectedCategory,
    this.selectedCategories,
    this.next,
    this.nextWithCategory,
    this.skipIfSet,
    this.nextLabel,
    this.horizontalList = false,
    this.popRoute = true,
    this.showSelectedAllCategoriesIfNoneSelected = false,
    this.labelIcon = true,
    this.addButton = true,
    this.scaleWhenSelected = false,
    this.categoryFks,
    this.hideCategoryFks,
    // Only allow rearrange if all categories are being watched!
    this.allowRearrange = true,
    this.fadeOutWhenSelected = false,
    this.mainCategoryPks,
    this.header,
    this.horizontalListViewHeight = 100,
    this.forceSelectAllToFalse = false,
    this.listPadding = const EdgeInsetsDirectional.symmetric(horizontal: 20),
    this.selectedIncome,
    this.suggester,
  }) : super(key: key);
  final Function(TransactionCategory)? setSelectedCategory;
  final Function(List<String>?)? setSelectedCategories;
  final TransactionCategory? selectedCategory;
  final List<String>? selectedCategories;
  final VoidCallback? next;
  final Function(TransactionCategory)? nextWithCategory;
  final bool? skipIfSet;
  final String? nextLabel;
  final bool horizontalList;
  final bool popRoute;
  final bool showSelectedAllCategoriesIfNoneSelected;
  final bool labelIcon;
  final bool addButton;
  final bool scaleWhenSelected;
  final List<String>? categoryFks;
  final List<String>? hideCategoryFks;
  final bool allowRearrange;
  final bool? fadeOutWhenSelected;
  final List<String>? mainCategoryPks;
  final List<Widget>? header;
  final double horizontalListViewHeight;
  final bool forceSelectAllToFalse;
  final EdgeInsetsDirectional listPadding;
  final bool? selectedIncome;
  // Cashcaval: suggests a category at the end of the grid. A tap on it closes the sheet with the CategorySuggestion.
  final CategorySuggester? suggester;

  @override
  _SelectCategoryState createState() => _SelectCategoryState();
}

class _SelectCategoryState extends State<SelectCategory> {
  // Returns the height that the labels under the icons gain at a larger text size, so that the
  // strip keeps room for them. It is 0 at the default text size and without labels.
  double _labelGrowth(BuildContext context) => widget.labelIcon
      ? (MediaQuery.textScalerOf(context).scale(10) - 10) * 2
      : 0;

  List<String> selectedCategories = [];
  bool updatedInitial = false;
  late ScrollController _scrollController;
  // Cashcaval: whether the grid opened with a place for a suggestion. The grid then keeps its height without one.
  late final bool _hadSuggestionPlace = widget.suggester?.hasPlace ?? false;

  void _suggestionChanged() {
    if (mounted) setState(() {});
  }

  // Whether the grid has a place for a suggestion now. One of the other direction than the listed categories has none.
  bool get _hasSuggestionPlace {
    CategorySuggester? suggester = widget.suggester;
    if (suggester == null || !suggester.hasPlace) return false;
    CategorySuggestion? found = suggester.suggestion;
    return found == null || widget.selectedIncome == null || found.option.main.income == widget.selectedIncome;
  }


  @override
  void initState() {
    super.initState();
    Future.delayed(Duration(milliseconds: 0), () {
      if (widget.selectedCategory != null && widget.skipIfSet == true) {
        if (widget.popRoute) popRoute(context, widget.selectedCategory);
        if (widget.next != null) {
          widget.next!();
        }
      }
      if (widget.selectedCategory != null) {
        setState(() {
          selectedCategories.add(widget.selectedCategory!.categoryPk);
        });
      }
    });
    setInitialCategories();
    _scrollController = ScrollController();
    widget.suggester?.addListener(_suggestionChanged);
  }

  @override
  void dispose() {
    widget.suggester?.removeListener(_suggestionChanged);
    super.dispose();
  }

  void didUpdateWidget(oldWidget) {
    if (widget.selectedCategories != oldWidget.selectedCategories) {
      setState(() {
        selectedCategories = widget.selectedCategories ?? [];
      });
    }
  }

  setInitialCategories() {
    if (widget.selectedCategories != null) {
      setState(() {
        selectedCategories = widget.selectedCategories ?? [];
      });
    } else if (widget.selectedCategory != null) {
      setState(() {
        selectedCategories.add("-1");
      });
    }
  }

  // Selects a category the way a tap on its icon does, for the icons and for the sheet of all of them.
  void tapCategory(TransactionCategory category) {
    if (widget.nextWithCategory != null) {
      widget.nextWithCategory!(category);
    }
    if (widget.setSelectedCategory != null) {
      widget.setSelectedCategory!(category);
      setState(() {
        selectedCategories = [];
        selectedCategories.add(category.categoryPk);
      });
      Future.delayed(Duration(milliseconds: 70), () {
        if (widget.popRoute) popRoute(context, category);
        if (widget.next != null) {
          widget.next!();
        }
      });
    } else if (widget.setSelectedCategories != null) {
      // print(selectedCategories);
      if (selectedCategories
          .contains(category.categoryPk)) {
        setState(() {
          selectedCategories.remove(category.categoryPk);
        });
        widget.setSelectedCategories!(selectedCategories);
      } else {
        setState(() {
          selectedCategories.add(category.categoryPk);
        });
        widget.setSelectedCategories!(selectedCategories);
      }
    }
  }

  // The sheet of all the categories of the strip. It selects the way a tap on an icon does.
  ItemPickerConfig<TransactionCategory> categorySheetConfig(
    List<TransactionCategory> categories,
  ) {
    return ItemPickerConfig<TransactionCategory>(
      title: "categories".tr(),
      items: categories,
      multiSelect: widget.setSelectedCategory == null,
      getLabel: (TransactionCategory category) => category.name,
      getSelected: (TransactionCategory category) =>
          selectedCategories.contains(category.categoryPk),
      onSelect: tapCategory,
      getAvatar: (TransactionCategory category) => CategoryIcon(
        categoryPk: category.categoryPk,
        category: category,
        size: 22,
        sizePadding: 8,
        noBackground: true,
        canEditByLongPress: false,
        margin: EdgeInsetsDirectional.zero,
      ),
    );
  }

  // Opens the sheet of `categories`, the categories of the strip. The strip stays in place while the sheet is
  // open, and shows the first selected icon once it has closed.
  Future<void> openList(List<TransactionCategory> categories) async {
    await openItemPickerSheet<TransactionCategory>(
        context, () => categorySheetConfig(categories));
    if (!mounted || _scrollController.positions.length != 1) return;
    int category = categories
        .indexWhere((c) => selectedCategories.contains(c.categoryPk));
    bool hasAll = widget.showSelectedAllCategoriesIfNoneSelected;
    // "All" is the first icon, and is selected when no category is.
    if (category < 0 && !hasAll) return;
    int icon = category < 0
        ? 0
        : category + (hasAll ? 1 : 0) + (widget.header?.length ?? 0);
    _scrollController.jumpTo(
        min(icon * _iconExtent, _scrollController.position.maxScrollExtent));
  }

  //find the selected category using selectedCategory
  @override
  Widget build(BuildContext context) {
    bool dragEnabled = widget.selectedIncome == null &&
        widget.categoryFks == null &&
        widget.hideCategoryFks == null &&
        widget.allowRearrange == true;

    if (updatedInitial == false &&
        (widget.selectedCategory != null ||
            widget.selectedCategories != null)) {
      setInitialCategories();
      setState(() {
        updatedInitial = true;
      });
    }

    return StreamBuilder<List<TransactionCategory>>(
      stream: database.watchAllCategories(
        mainCategoryPks: widget.mainCategoryPks,
        selectedIncome: widget.selectedIncome,
        hideArchived: true,
      ),
      builder: (context, snapshot) {
        if (snapshot.hasData) {
          if (widget.horizontalList) {
            List<Widget> children = [];
            for (TransactionCategory category in snapshot.data!) {
              if (widget.categoryFks != null &&
                  !widget.categoryFks!.contains(category.categoryPk)) {
                continue;
              } else if (widget.hideCategoryFks != null &&
                  widget.hideCategoryFks!.contains(category.categoryPk)) {
                continue;
              }

              children.add(AnimatedScale(
                key: ValueKey(category.categoryPk.toString()),
                duration: Duration(milliseconds: 1500),
                curve: Curves.elasticOut,
                scale: widget.scaleWhenSelected == true &&
                        selectedCategories.contains(category.categoryPk) ==
                            false
                    ? 0.86
                    : 1,
                child: Builder(builder: (context) {
                  return AnimatedOpacity(
                    duration: Duration(milliseconds: 500),
                    opacity: widget.fadeOutWhenSelected == true &&
                            selectedCategories.contains(category.categoryPk)
                        ? 0.3
                        : 1,
                    child: CategoryIcon(
                      enableTooltip: category.name.length > 10,
                      categoryPk: category.categoryPk,
                      size: 42,
                      sizePadding: 28,
                      correctionEmojiPaddingBottom: 5,
                      label: widget.labelIcon,
                      onTap: () => tapCategory(category),
                      outline: selectedCategories.contains(category.categoryPk),
                    ),
                  );
                }),
              ));
            }
            bool hasBox =
                showsBrowseBox(children.length, from: browseCategoriesFrom);
            return IgnorePointer(
              ignoring: children.length <= 0,
              child: AnimatedSizeSwitcher(
                child: Container(
                  key: ValueKey(children.length <= 0),
                  height: children.length <= 0
                      ? 0
                      : widget.horizontalListViewHeight +
                          _labelGrowth(context),
                  child: Row(
                    children: [
                      if (hasBox)
                        BrowseBox(
                          key: const ValueKey("browse-box"),
                          // Lines up with the boxes of the chip rows.
                          margin: EdgeInsetsDirectional.only(
                              start: widget.listPadding.start + 3),
                          expandIcon: appStateSettings["outlinedIcons"]
                              ? Icons.expand_more_outlined
                              : Icons.expand_more_rounded,
                          onTap: () => openList(
                            [
                              for (TransactionCategory category
                                  in snapshot.data!)
                                if ((widget.categoryFks == null ||
                                        widget.categoryFks!
                                            .contains(category.categoryPk)) &&
                                    (widget.hideCategoryFks == null ||
                                        !widget.hideCategoryFks!
                                            .contains(category.categoryPk)))
                                  category,
                            ],
                          ),
                        ),
                      Expanded(
                        child: _FadeAfterBox(
                          enabled: hasBox,
                          child: ListView(
                    controller: _scrollController,
                    addAutomaticKeepAlives: true,
                    clipBehavior: Clip.none,
                    scrollDirection: Axis.horizontal,
                    // The first icon is as far from the box as the icons are from
                    // each other.
                    padding: hasBox
                        ? EdgeInsetsDirectional.only(
                            start: _iconMargin, end: widget.listPadding.end)
                        : widget.listPadding,
                    children: [
                      if (widget.showSelectedAllCategoriesIfNoneSelected)
                        SelectedCategoryHorizontalExtraButton(
                          label: "all".tr(),
                          onTap: () {
                            if (widget.setSelectedCategories != null) {
                              widget.setSelectedCategories!(null);
                            }
                            setState(() {
                              selectedCategories = [];
                            });
                          },
                          isOutlined: widget.forceSelectAllToFalse == true
                              ? false
                              : selectedCategories.isEmpty,
                          icon: appStateSettings["outlinedIcons"]
                              ? Icons.category_outlined
                              : Icons.category_rounded,
                        ),
                      if (widget.header != null) ...widget.header!,
                      ...children,
                      widget.addButton == false
                          ? SizedBox.shrink()
                          : Padding(
                              key: ValueKey(2),
                              padding: const EdgeInsetsDirectional.only(
                                bottom: 21,
                                top: 8,
                              ),
                              child: AddButton(
                                onTap: () {},
                                margin: EdgeInsetsDirectional.symmetric(
                                    horizontal: 7),
                                openPage: AddCategoryPage(
                                    routesToPopAfterDelete:
                                        RoutesToPopAfterDelete.None,
                                    mainCategoryPkWhenSubCategory:
                                        widget.mainCategoryPks?[0],
                                    initiallyIsExpense:
                                        widget.selectedIncome != true),
                                width: 70,
                              ),
                            ),
                    ],
                  ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }
          double size = getWidthBottomSheet(context) <= 400
              ? (getWidthBottomSheet(context) - 20) / 4 - 50
              : 45;
          int columns = getWidthBottomSheet(context) <= 400
              ? 4
              : ((getWidthBottomSheet(context)) ~/ size ~/ 2.1).toInt();
          // print(size);
          // print(snapshot.data);
          // print(size);
          List<Widget> categoryIcons = [];
          for (TransactionCategory category in snapshot.data!) {
            if (widget.categoryFks != null &&
                !widget.categoryFks!.contains(category.categoryPk)) {
              continue;
            } else if (widget.hideCategoryFks != null &&
                widget.hideCategoryFks!.contains(category.categoryPk)) {
              continue;
            }
            categoryIcons.add(
              AnimatedScale(
                key: ValueKey(category.categoryPk),
                duration: Duration(milliseconds: 1500),
                curve: Curves.elasticOut,
                scale: widget.scaleWhenSelected == true &&
                        selectedCategories.contains(category.categoryPk) ==
                            false
                    ? 0.86
                    : 1,
                child: AnimatedOpacity(
                  duration: Duration(milliseconds: 500),
                  opacity: widget.fadeOutWhenSelected == true &&
                          selectedCategories.contains(category.categoryPk)
                      ? 0.3
                      : 1,
                  child: CategoryIcon(
                    enableTooltip: category.name.length > 10,
                    canEditByLongPress: dragEnabled == false,
                    categoryPk: category.categoryPk,
                    size: size,
                    sizePadding: 24,
                    margin: EdgeInsetsDirectional.zero,
                    label: widget.labelIcon,
                    onTap: () {
                if (widget.nextWithCategory != null) {
                        widget.nextWithCategory!(category);
                      }
                      if (widget.setSelectedCategory != null) {
                        widget.setSelectedCategory!(category);
                        setState(() {
                          selectedCategories = [];
                          selectedCategories.add(category.categoryPk);
                        });
                        Future.delayed(Duration(milliseconds: 70), () {
                          if (widget.popRoute) popRoute(context, category);
                          if (widget.next != null) {
                            widget.next!();
                          }
                        });
                      } else if (widget.setSelectedCategories != null) {
                        if (selectedCategories.contains(category.categoryPk)) {
                          setState(() {
                            selectedCategories.remove(category.categoryPk);
                          });
                          widget.setSelectedCategories!(selectedCategories);
                        } else {
                          setState(() {
                            selectedCategories.add(category.categoryPk);
                          });
                          widget.setSelectedCategories!(selectedCategories);
                        }
                      }
                    },
                    outline: selectedCategories.contains(category.categoryPk),
                  ),
                ),
              ),
            );
          }
          return Padding(
            padding: const EdgeInsetsDirectional.only(
                bottom: 8.0, start: 10, end: 10),
            child: Column(
              children: [
                AnimatedSizeSwitcher(
                  sizeDuration: Duration(milliseconds: 250),
                  switcherDuration: Duration(milliseconds: 150),
                  child: ReorderableGridView.count(
                    key: ValueKey(snapshot.data!.length),
                    dragEnabled: dragEnabled,
                    dragWidgetBuilder: (index, child) {
                      return Opacity(opacity: 0.5, child: child);
                    },
                    placeholderBuilder: (dropIndex, dropInddex, dragWidget) {
                      return Opacity(
                        opacity: 0.2,
                        child: dragWidget,
                      );
                    },
                    childAspectRatio: 0.96,
                    padding: EdgeInsetsDirectional.only(top: 5),
                    controller: _scrollController,
                    crossAxisSpacing: 0,
                    mainAxisSpacing: 5,
                    crossAxisCount: columns,
                    shrinkWrap: true,
                    children: categoryIcons,
                    header: widget.header ?? [],
                    footer: [
                      if (_hasSuggestionPlace)
                        Padding(
                          padding: const EdgeInsetsDirectional.symmetric(horizontal: 5),
                          // A grid that is longer than the screen opens at its end, where the suggestion is.
                          child: ShownFromTheStart(
                            child: SuggestedCategoryTile(
                              suggestion: widget.suggester!.suggestion,
                              size: size,
                              sizePadding: 24,
                              onTap: (suggestion) => popRoute(context, suggestion),
                            ),
                          ),
                        ),
                      if (widget.addButton != false)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(
                              start: 7.5, end: 7.5),
                          child: Column(
                            children: [
                              LayoutBuilder(
                                builder: (context, BoxConstraints constraints) {
                                  return AddButton(
                                    onTap: () {},
                                    height: constraints.maxWidth < 70
                                        ? constraints.maxWidth
                                        : 70,
                                    width: constraints.maxWidth < 70
                                        ? constraints.maxWidth
                                        : 70,
                                    openPage: AddCategoryPage(
                                      routesToPopAfterDelete:
                                          RoutesToPopAfterDelete.None,
                                      mainCategoryPkWhenSubCategory:
                                          widget.mainCategoryPks?[0],
                                      initiallyIsExpense:
                                          widget.selectedIncome != true,
                                    ),
                                  );
                                },
                              ),
                            ],
                          ),
                        ),
                      // Without a suggestion, the "+" goes back to its place and leaves its row.
                      if (_hadSuggestionPlace && !_hasSuggestionPlace)
                        const SizedBox.shrink(),
                    ],
                    onReorder: (_intPrevious, _intNew) async {
                      TransactionCategory oldCategory =
                          snapshot.data![_intPrevious];

                      if (_intNew > _intPrevious) {
                        await database.moveCategory(
                            oldCategory.categoryPk, _intNew, oldCategory.order);
                      } else {
                        await database.moveCategory(
                            oldCategory.categoryPk, _intNew, oldCategory.order);
                      }
                    },
                    onDragStart: (_) {
                      database.fixOrderCategories();
                      HapticFeedback.heavyImpact();
                    },
                  ),
                ),
                // The name of a suggestion in the last row can reach below the grid. In the last column, the "+" has
                // the last row to itself.
                if (_hadSuggestionPlace && (categoryIcons.length + 1) % columns != 0)
                  SizedBox(
                    height: suggestedNameOverhang(
                      context,
                      cell: (getWidthBottomSheet(context) - 56) / columns / 0.96,
                      side: size + 24,
                    ),
                  ),
                // Center(
                //   child: Wrap(
                //     alignment: WrapAlignment.center,
                //     children: [
                //       ...snapshot.data!
                //           .asMap()
                //           .map(
                //             (index, category) => MapEntry(
                //               index,
                //               CategoryIcon(
                //                 categoryPk: category.categoryPk,
                //                 size: size,
                //                 label: true,
                //                 onTap: () {
                //                   if (widget.setSelectedCategory != null) {
                //                     widget.setSelectedCategory!(category);
                //                     setState(() {
                //                       selectedCategories = [];
                //                       selectedCategories
                //                           .add(category.categoryPk);
                //                     });
                //                     Future.delayed(Duration(milliseconds: 70),
                //                         () {
                //                       if (widget.popRoute)
                //                         popRoute(context);
                //                       if (widget.next != null) {
                //                         widget.next!();
                //                       }
                //                     });
                //                   } else if (widget.setSelectedCategories !=
                //                       null) {
                //                     if (selectedCategories
                //                         .contains(category.categoryPk)) {
                //                       setState(() {
                //                         selectedCategories
                //                             .remove(category.categoryPk);
                //                       });
                //                       widget.setSelectedCategories!(
                //                           selectedCategories);
                //                     } else {
                //                       setState(() {
                //                         selectedCategories
                //                             .add(category.categoryPk);
                //                       });
                //                       widget.setSelectedCategories!(
                //                           selectedCategories);
                //                     }
                //                   }
                //                 },
                //                 outline: selectedCategories
                //                     .contains(category.categoryPk),
                //               ),
                //             ),
                //           )
                //           .values
                //           .toList(),
                //       Padding(
                //         key: ValueKey(2),
                //         padding: const EdgeInsetsDirectional.only(
                //           top: 8,
                //           end: 8,
                //           start: 8,
                //         ),
                //         child: AddButton(
                //           onTap: () {},
                //           padding: EdgeInsetsDirectional.zero,
                //           openPage: AddCategoryPage(
                //           ),
                //           width: size + 20,
                //           height: size + 20,
                //         ),
                //       ),
                //     ],
                //   ),
                // ),
                if (widget.nextLabel != null)
                  Column(
                    children: [
                      Container(height: 15),
                      AnimatedSwitcher(
                        duration: Duration(milliseconds: 500),
                        child: selectedCategories.length > 0
                            ? Button(
                                key: Key("addSuccess"),
                                label: widget.nextLabel ?? "",
                                width: MediaQuery.sizeOf(context).width,
                                onTap: () {
                                  if (widget.next != null) {
                                    widget.next!();
                                  }
                                },
                              )
                            : Button(
                                key: Key("addNoSuccess"),
                                label: widget.nextLabel ?? "",
                                width: MediaQuery.sizeOf(context).width,
                                onTap: () {},
                                color: Colors.grey,
                              ),
                      )
                    ],
                  )
              ],
            ),
          );
        } else {
          return Container();
        }
      },
    );
  }
}

// The space on each side of a category's icon, half of the gap between two icons.
const double _iconMargin = 8;

// The width that an icon of the strip takes up. "All" and the buttons of the header are as wide.
const double _iconExtent = 70 + 2 * _iconMargin;

// Fades the icons out in the gap after the chevron box, so that they don't slide over it. Their outlines
// and labels may still reach past the top and the bottom.
class _FadeAfterBox extends StatelessWidget {
  const _FadeAfterBox({required this.enabled, required this.child});
  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    return ClipRect(
      clipper: _HorizontalClipper(),
      child: LinearGradientFadedEdges(
        enableEnd: false,
        enableTop: false,
        enableBottom: false,
        gradientSize: 2 * _iconMargin,
        child: child,
      ),
    );
  }
}

class _HorizontalClipper extends CustomClipper<Rect> {
  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(0, -size.height, size.width, 2 * size.height);

  @override
  bool shouldReclip(_HorizontalClipper oldClipper) => false;
}

class SelectedCategoryHorizontalExtraButton extends StatelessWidget {
  const SelectedCategoryHorizontalExtraButton(
      {required this.label,
      required this.onTap,
      required this.isOutlined,
      required this.icon,
      super.key});
  final String label;
  final VoidCallback onTap;
  final bool isOutlined;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Padding(
      key: ValueKey(1),
      padding: EdgeInsetsDirectional.only(
        top: 8,
        start: 8,
        end: 8,
      ),
      child: Column(
        children: [
          Tappable(
            color: Theme.of(context).colorScheme.secondaryContainer,
            onTap: onTap,
            borderRadius: 18,
            child: AnimatedContainer(
              duration: Duration(milliseconds: 250),
              decoration: isOutlined
                  ? BoxDecoration(
                      border: Border.all(
                        color: dynamicPastel(
                            context, Theme.of(context).colorScheme.primary,
                            amountLight: 0.5, amountDark: 0.4, inverse: true),
                        width: 3,
                      ),
                      borderRadius:
                          BorderRadiusDirectional.all(Radius.circular(18)),
                    )
                  : BoxDecoration(
                      border: Border.all(
                        color: Colors.transparent,
                        width: 0,
                      ),
                      borderRadius:
                          BorderRadiusDirectional.all(Radius.circular(15)),
                    ),
              width: 70,
              height: 70,
              child: Center(
                child: Icon(
                  icon,
                  size: 35,
                ),
              ),
            ),
          ),
          Container(
            margin: EdgeInsetsDirectional.only(top: 4),
            width: 60,
            child: Center(
              child: TextFont(
                textAlign: TextAlign.center,
                text: label,
                fontSize: 10,
                maxLines: 1,
              ),
            ),
          )
        ],
      ),
    );
  }
}

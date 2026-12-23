import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Returns the colour that the header of the add page, of the receipt editor and of an item's sheet
// takes from a category, or the app's own tint without one.
Color categoryHeaderColor(BuildContext context, TransactionCategory? category) =>
    dynamicPastel(
      context,
      HexColor(
        category?.colour,
        defaultColor: dynamicPastel(
          context,
          Theme.of(context).colorScheme.primary,
          amount: appStateSettings["materialYou"] ? 0.55 : 0.2,
        ),
      ),
      amount: 0.35,
    );

// Stands in for the category of a receipt that has none, such as one with only transfer items: a
// receipt icon without a colour of its own.
TransactionCategory receiptWithoutCategory() => TransactionCategory(
      categoryPk: "-1",
      name: "",
      iconName: "bill.png",
      dateCreated: DateTime(0),
      order: 0,
      income: false,
      archived: false,
    );

// The heading of a sheet that edits something with a category: the title at the start, the name of
// the category under it, and the category's icon at the end, on the category's colour. A tap runs
// `onTap`, which opens the category picker. `bottom` goes under them, on the same colour.
class CategoryHeading extends StatelessWidget {
  const CategoryHeading({
    required this.title,
    required this.category,
    this.label,
    this.onTap,
    this.bottom,
    super.key,
  });

  final String title;
  final TransactionCategory? category;
  // The text under the title. The category's name, or a prompt to pick one, by default.
  final String? label;
  final VoidCallback? onTap;
  final Widget? bottom;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
      width: double.infinity,
      color: categoryHeaderColor(context, category),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Tappable(
            key: const ValueKey("category-heading"),
            color: Colors.transparent,
            onTap: onTap,
            child: Padding(
              // On wide screens the close button of the sheet takes the corner.
              padding: EdgeInsetsDirectional.only(
                start: 18,
                end: getIsFullScreen(context) ? 65 : 14,
                top: 12,
                bottom: 8,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextFont(
                          text: title.capitalizeFirstofEach,
                          fontSize: 26,
                          fontWeight: FontWeight.bold,
                          maxLines: 2,
                        ),
                        SizedBox(height: 2),
                        CategoryPickerLabel(
                          text: label ??
                              category?.name ??
                              "select-category".tr(),
                          fontSize: 17,
                          showArrow: onTap != null,
                        ),
                      ],
                    ),
                  ),
                  SizedBox(width: 10),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 300),
                    child: CategoryIcon(
                      key: ValueKey(category?.categoryPk ?? ""),
                      category: category,
                      size: 46,
                      sizePadding: 14,
                      margin: EdgeInsetsDirectional.zero,
                      noBackground: true,
                      tintEnabled: false,
                      canEditByLongPress: false,
                      onTap: onTap,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (bottom != null) bottom!,
        ],
      ),
    );
  }
}

// The name of a category with a small arrow after it, which says that a tap opens the picker.
class CategoryPickerLabel extends StatelessWidget {
  const CategoryPickerLabel({
    required this.text,
    required this.fontSize,
    this.showArrow = true,
    super.key,
  });

  final String text;
  final double fontSize;
  final bool showArrow;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: TextFont(text: text, fontSize: fontSize, maxLines: 1),
        ),
        if (showArrow)
          Icon(
            appStateSettings["outlinedIcons"]
                ? Icons.expand_more_outlined
                : Icons.expand_more_rounded,
            size: fontSize + 3,
            color: getColor(context, "black").withValues(alpha: 0.6),
          ),
      ],
    );
  }
}

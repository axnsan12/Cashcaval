import 'dart:math';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/budgetTransactionTypes.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/listItem.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

/// Returns the translation key of [filter]'s label. On a savings budget the
/// include-income filter adds expenses, so it reads "Expense".
String budgetTransactionFilterLabelKey(BudgetTransactionFilters filter,
    {required bool isIncomeBudget}) {
  switch (filter) {
    case BudgetTransactionFilters.defaultBudgetTransactionFilters:
      return "default";
    case BudgetTransactionFilters.includeIncome:
      return isIncomeBudget ? "include-expense" : "include-income";
    case BudgetTransactionFilters.includeDebtAndCredit:
      return "include-debt-and-credit";
    case BudgetTransactionFilters.addedToOtherBudget:
      return "added-to-other-budgets";
    case BudgetTransactionFilters.sharedToOtherBudget:
      return "shared-to-other-budgets";
    case BudgetTransactionFilters.addedToObjective:
      return "added-to-goal";
    case BudgetTransactionFilters.includeBalanceCorrection:
      return "balance-correction";
  }
}

/// The chips under "Included Transaction Types": Default, the opposite type
/// (Income on an expense budget, Expense on a savings budget) and Lent and
/// Borrowed, after an ⓘ button that opens [onInfo].
class IncludedTransactionTypeChips extends StatelessWidget {
  const IncludedTransactionTypeChips({
    required this.isIncomeBudget,
    required this.filters,
    required this.onChanged,
    required this.onInfo,
    super.key,
  });

  final bool isIncomeBudget;
  final List<BudgetTransactionFilters>? filters;
  final ValueChanged<List<BudgetTransactionFilters>> onChanged;
  final VoidCallback onInfo;

  static const List<BudgetTransactionFilters> chipFilters = [
    BudgetTransactionFilters.defaultBudgetTransactionFilters,
    BudgetTransactionFilters.includeIncome,
    BudgetTransactionFilters.includeDebtAndCredit,
  ];

  @override
  Widget build(BuildContext context) {
    return SelectChips<BudgetTransactionFilters>(
      extraWidgetBefore: Transform.scale(
        scale: 1.3,
        child: IconButton(
          tooltip: "info".tr(),
          padding: EdgeInsetsDirectional.zero,
          visualDensity: VisualDensity.compact,
          icon: Icon(
            appStateSettings["outlinedIcons"]
                ? Icons.info_outlined
                : Icons.info_outline_rounded,
            size: 19,
          ),
          onPressed: onInfo,
        ),
      ),
      onLongPress: (_) => onInfo(),
      items: chipFilters,
      getLabel: (BudgetTransactionFilters filter) =>
          budgetTransactionFilterLabelKey(filter,
                  isIncomeBudget: isIncomeBudget)
              .tr(),
      onSelected: (BudgetTransactionFilters filter) =>
          onChanged(toggleBudgetTransactionFilter(filters, filter)),
      getSelected: (BudgetTransactionFilters filter) =>
          isBudgetTransactionFilterShownSelected(filters, filter),
    );
  }
}

/// The sheet behind the ⓘ of "Included Transaction Types". It lists Default,
/// the budget's own type (always counted, so greyed and ticked), then every
/// type the budget can add. Each tap hands the new filters to [onChanged].
class IncludedTransactionTypesSheet extends StatefulWidget {
  const IncludedTransactionTypesSheet({
    required this.isIncomeBudget,
    required this.filters,
    required this.onChanged,
    this.showBalanceCorrection = false,
    super.key,
  });

  final bool isIncomeBudget;
  final List<BudgetTransactionFilters>? filters;
  final ValueChanged<List<BudgetTransactionFilters>> onChanged;
  // Shows the Balance Correction row, for databases that have that category.
  final bool showBalanceCorrection;

  @override
  State<IncludedTransactionTypesSheet> createState() =>
      _IncludedTransactionTypesSheetState();
}

class _IncludedTransactionTypesSheetState
    extends State<IncludedTransactionTypesSheet> {
  late List<BudgetTransactionFilters>? filters = widget.filters;

  void onTap(BudgetTransactionFilters filter) {
    setState(() {
      filters = toggleBudgetTransactionFilter(filters, filter);
    });
    widget.onChanged(filters!);
  }

  Widget typeCard({
    required BudgetTransactionFilters filter,
    required IconData icon,
    String? description,
  }) {
    return OutlinedButtonStacked(
      filled: isBudgetTransactionFilterShownSelected(filters, filter),
      alignStart: true,
      alignBeside: true,
      padding: EdgeInsetsDirectional.symmetric(horizontal: 20, vertical: 20),
      text: budgetTransactionFilterLabelKey(filter,
              isIncomeBudget: widget.isIncomeBudget)
          .tr(),
      iconData: icon,
      onTap: () => onTap(filter),
      afterWidget: description == null ? null : ListItem(description),
    );
  }

  @override
  Widget build(BuildContext context) {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    bool isIncomeBudget = widget.isIncomeBudget;
    return PopupFramework(
      title: "included-transaction-types".tr(),
      subtitle: isIncomeBudget
          ? "included-transaction-types-savings".tr()
          : "included-transaction-types-expense".tr(),
      child: Column(
        children: [
          typeCard(
            filter: BudgetTransactionFilters.defaultBudgetTransactionFilters,
            icon: outlined
                ? Icons.check_circle_outlined
                : Icons.check_circle_rounded,
          ),
          HorizontalBreak(
              padding: EdgeInsetsDirectional.symmetric(vertical: 15)),
          // The budget's own type is always counted.
          Opacity(
            opacity: 0.5,
            child: OutlinedButtonStacked(
              filled: true,
              alignStart: true,
              alignBeside: true,
              padding:
                  EdgeInsetsDirectional.symmetric(horizontal: 20, vertical: 20),
              text: isIncomeBudget ? "income".tr() : "expense".tr(),
              iconData: isIncomeBudget
                  ? (outlined
                      ? Icons.arrow_circle_up_outlined
                      : Icons.arrow_circle_up_rounded)
                  : (outlined
                      ? Icons.arrow_circle_down_outlined
                      : Icons.arrow_circle_down_rounded),
              onTap: null,
              infoButton: Icon(
                outlined ? Icons.check_box_outlined : Icons.check_box_rounded,
                color: Theme.of(context).colorScheme.secondary,
              ),
              afterWidget: ListItem(isIncomeBudget
                  ? "income-always-included".tr()
                  : "expense-always-included".tr()),
            ),
          ),
          SizedBox(height: 13),
          typeCard(
            filter: BudgetTransactionFilters.includeIncome,
            icon: isIncomeBudget
                ? (outlined
                    ? Icons.arrow_circle_down_outlined
                    : Icons.arrow_circle_down_rounded)
                : (outlined
                    ? Icons.arrow_circle_up_outlined
                    : Icons.arrow_circle_up_rounded),
            description: isIncomeBudget
                ? "expenses-offset-savings".tr()
                : "income-offsets-expenses".tr(),
          ),
          SizedBox(height: 13),
          typeCard(
            filter: BudgetTransactionFilters.includeDebtAndCredit,
            icon: outlined ? Icons.archive_outlined : Icons.archive_rounded,
            description: "include-loans-description".tr(),
          ),
          SizedBox(height: 13),
          typeCard(
            filter: BudgetTransactionFilters.addedToOtherBudget,
            icon: outlined ? Icons.post_add_outlined : Icons.post_add_rounded,
            description: "added-to-other-budgets-description-1".tr(),
          ),
          SizedBox(height: 13),
          typeCard(
            filter: BudgetTransactionFilters.addedToObjective,
            icon: outlined ? Icons.savings_outlined : Icons.savings_rounded,
            description: "added-to-goal-description-1".tr(),
          ),
          if (widget.showBalanceCorrection) ...[
            SizedBox(height: 13),
            typeCard(
              filter: BudgetTransactionFilters.includeBalanceCorrection,
              icon:
                  outlined ? Icons.bar_chart_outlined : Icons.bar_chart_rounded,
              description: "balance-correction-description-1".tr(),
            ),
          ],
        ],
      ),
    );
  }
}

/// The Manual tab's explanation: a dashed box saying that only the
/// transactions added to the budget count.
class ManualBudgetInfoBox extends StatelessWidget {
  const ManualBudgetInfoBox({super.key});

  @override
  Widget build(BuildContext context) {
    Color borderColor = appStateSettings["materialYou"]
        ? Theme.of(context).colorScheme.secondary.withOpacity(0.5)
        : getColor(context, "lightDarkAccentHeavy");
    return Padding(
      padding: EdgeInsetsDirectional.symmetric(
        horizontal: 20 + getHorizontalPaddingConstrained(context),
        vertical: 10,
      ),
      child: CustomPaint(
        painter: DashedRoundedBorderPainter(color: borderColor),
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 25, vertical: 22),
          child: Column(
            children: [
              Container(
                padding: EdgeInsetsDirectional.all(8),
                decoration: BoxDecoration(
                  color: appStateSettings["materialYou"]
                      ? Theme.of(context).colorScheme.secondaryContainer
                      : getColor(context, "lightDarkAccentHeavyLight"),
                  borderRadius: BorderRadiusDirectional.circular(12),
                ),
                child: Icon(
                  appStateSettings["outlinedIcons"]
                      ? Icons.add_outlined
                      : Icons.add_rounded,
                  size: 30,
                ),
              ),
              SizedBox(height: 15),
              TextFont(
                text: "added-only-description-1".tr(),
                fontSize: 16,
                maxLines: 3,
                textAlign: TextAlign.center,
              ),
              SizedBox(height: 8),
              TextFont(
                text: "manual-budget-box-description".tr(),
                fontSize: 14,
                maxLines: 5,
                textAlign: TextAlign.center,
                textColor: getColor(context, "textLight"),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Paints a dashed outline with rounded corners around its child.
class DashedRoundedBorderPainter extends CustomPainter {
  DashedRoundedBorderPainter({
    required this.color,
    this.radius = 15,
    this.strokeWidth = 2,
    this.dashLength = 7,
    this.gapLength = 5,
  });

  final Color color;
  final double radius;
  final double strokeWidth;
  final double dashLength;
  final double gapLength;

  @override
  void paint(Canvas canvas, Size size) {
    Paint paint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke;
    Rect rect = (Offset.zero & size).deflate(strokeWidth / 2);
    Path outline = Path()
      ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));
    for (final metric in outline.computeMetrics()) {
      double distance = 0;
      while (distance < metric.length) {
        double end = min(distance + dashLength, metric.length);
        canvas.drawPath(metric.extractPath(distance, end), paint);
        distance += dashLength + gapLength;
      }
    }
  }

  @override
  bool shouldRepaint(DashedRoundedBorderPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.radius != radius ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.dashLength != dashLength ||
      oldDelegate.gapLength != gapLength;
}

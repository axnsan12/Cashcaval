import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/categoryLimits.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/colors.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

class EditBudgetLimitsPage extends StatefulWidget {
  const EditBudgetLimitsPage(
      {required this.budget, this.currentIsAbsoluteSpendingLimit, Key? key})
      : super(key: key);
  final Budget budget;
  final bool? currentIsAbsoluteSpendingLimit;

  @override
  State<EditBudgetLimitsPage> createState() => _EditBudgetLimitsPageState();
}

class _EditBudgetLimitsPageState extends State<EditBudgetLimitsPage> {
  late bool selectedIsAbsoluteSpendingLimit =
      widget.currentIsAbsoluteSpendingLimit ??
          widget.budget.isAbsoluteSpendingLimit;

  @override
  void initState() {
    Future.delayed(Duration(milliseconds: 0), () async {
      await database.fixWanderingCategoryLimitsInBudget(
        allWallets: Provider.of<AllWallets>(context, listen: false),
      );
    });
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    double budgetAmount = widget.budget.amount;

    return PageFramework(
      dragDownToDismiss: true,
      title: widget.budget.income == true
          ? "saving-goals".tr()
          : "spending-goals".tr(),
      slivers: [
        // The explanation and the two options, in one card above the list.
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsetsDirectional.only(
              start: 13 + getHorizontalPaddingConstrained(context),
              end: 13 + getHorizontalPaddingConstrained(context),
              bottom: 10,
            ),
            child: ClipRRect(
              borderRadius: BorderRadiusDirectional.circular(15),
              child: Container(
                color: appStateSettings["materialYou"]
                    ? dynamicPastel(context,
                        Theme.of(context).colorScheme.secondaryContainer,
                        amount: 0.5)
                    : getColor(context, "lightDarkAccentHeavyLight"),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsetsDirectional.symmetric(
                          horizontal: 18, vertical: 15),
                      child: TextFont(
                        text: "category-limits-info".tr(),
                        fontSize: 15,
                        maxLines: 10,
                      ),
                    ),
                    HorizontalBreak(padding: EdgeInsetsDirectional.zero),
                    CategoryLimitTotalTypeSetting(
                      isIncomeBudget: widget.budget.income,
                    ),
                    SettingsContainerDropdown(
                      title: widget.budget.income == true
                          ? "saving-goal-type".tr()
                          : "spending-limit-type".tr(),
                      icon: appStateSettings["outlinedIcons"]
                          ? Icons.confirmation_num_outlined
                          : Icons.confirmation_num_rounded,
                      initial: selectedIsAbsoluteSpendingLimit.toString(),
                      items: ["true", "false"],
                      onChanged: (value) async {
                        bool result = value == "true";
                        if (result != selectedIsAbsoluteSpendingLimit) {
                          await database
                              .toggleAbsolutePercentSpendingCategoryBudgetLimits(
                            Provider.of<AllWallets>(context, listen: false),
                            widget.budget.budgetPk,
                            budgetAmount,
                            !result,
                            toCurrency:
                                budgetCurrencyOf(context, widget.budget),
                          );
                          await database.createOrUpdateBudget(widget.budget
                              .copyWith(isAbsoluteSpendingLimit: result));
                          setState(() {
                            selectedIsAbsoluteSpendingLimit = result;
                          });
                        }
                      },
                      getLabel: (item) {
                        if (item == "true")
                          return "amount".tr().capitalizeFirst;
                        if (item == "false")
                          return "percent".tr().capitalizeFirst;
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        CategoryLimits(
                currencyKey: budgetCurrencyOf(context, widget.budget),
          isIncomeBudget: widget.budget.income,
          isAbsoluteSpendingLimit: selectedIsAbsoluteSpendingLimit,
          categoryFks: widget.budget.categoryFks,
          categoryFksExclude: widget.budget.categoryFksExclude,
          budgetPk: widget.budget.budgetPk,
          budgetLimit: budgetAmount,
          showAddCategoryButton: (widget.budget.categoryFks == null ||
              widget.budget.categoryFks?.isEmpty == true),
        ),
      ],
    );
  }
}

/// The Limit Total Type row: whether rows with a category limit on the budget
/// page show the amount spent (saved on a savings budget) or the amount left.
/// It writes `showTotalSpentForCategoryLimits`, Cashew's key.
class CategoryLimitTotalTypeSetting extends StatefulWidget {
  const CategoryLimitTotalTypeSetting(
      {required this.isIncomeBudget, super.key});
  final bool isIncomeBudget;

  @override
  State<CategoryLimitTotalTypeSetting> createState() =>
      _CategoryLimitTotalTypeSettingState();
}

class _CategoryLimitTotalTypeSettingState
    extends State<CategoryLimitTotalTypeSetting> {
  static const String settingsKey = "showTotalSpentForCategoryLimits";

  String labelKey(bool showSpent) => showSpent
      ? widget.isIncomeBudget
          ? "limit-total-saved"
          : "limit-total-spent"
      : "limit-total-remaining";

  String exampleKey(bool showSpent) => showSpent
      ? widget.isIncomeBudget
          ? "total-saved-example"
          : "total-spent-example"
      : "total-remaining-example";

  void openOptions() {
    bool showSpent = appStateSettings[settingsKey] != false;
    openBottomSheet(
      context,
      PopupFramework(
        title: "limit-total-type".tr(),
        child: RadioItems<bool>(
          items: [true, false],
          initial: showSpent,
          displayFilter: (bool item) => labelKey(item).tr(),
          getDescription: (bool item) => exampleKey(item).tr(),
          onChanged: (bool item) async {
            await updateSettings(settingsKey, item, updateGlobalState: true);
            if (mounted) setState(() {});
            popRoute(context);
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    bool showSpent = appStateSettings[settingsKey] != false;
    return SettingsContainer(
      title: "limit-total-type".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.center_focus_weak_outlined
          : Icons.center_focus_weak_rounded,
      onTap: openOptions,
      afterWidget: Container(
        padding:
            const EdgeInsetsDirectional.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.secondaryContainer,
          borderRadius: BorderRadiusDirectional.circular(10),
        ),
        child: TextFont(
          text: labelKey(showSpent).tr(),
          fontSize: 14,
          textColor: Theme.of(context).colorScheme.onSecondaryContainer,
        ),
      ),
    );
  }
}

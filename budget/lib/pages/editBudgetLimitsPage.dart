import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/budgetHistory.dart';
import 'package:budget/struct/budgetHistoryStorage.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/budgetHistory/budgetAppliesTo.dart';
import 'package:budget/widgets/categoryLimits.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/colors.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

class EditBudgetLimitsPage extends StatelessWidget {
  const EditBudgetLimitsPage({
    required this.budget,
    this.periodDay,
    this.unsaved,
    this.appliesTo,
    super.key,
  });

  final Budget budget;
  // A day of the period whose limits the page shows. Null is the current period.
  final DateTime? periodDay;
  // The budget as the edit page has it, with changes that aren't saved yet.
  final Budget? unsaved;
  // The choice of the edit page. Null starts with the preselected one.
  final BudgetAppliesToChoice? appliesTo;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Budget>(
      stream: database.getBudget(budget.budgetPk),
      initialData: budget,
      builder: (context, snapshot) => _EditBudgetLimitsPageContent(
        budget: snapshot.data ?? budget,
        periodDay: periodDay,
        unsaved: unsaved,
        appliesTo: appliesTo,
      ),
    );
  }
}

class _EditBudgetLimitsPageContent extends StatefulWidget {
  const _EditBudgetLimitsPageContent({
    required this.budget,
    required this.periodDay,
    required this.unsaved,
    required this.appliesTo,
  });

  // The budget's row.
  final Budget budget;
  final DateTime? periodDay;
  final Budget? unsaved;
  final BudgetAppliesToChoice? appliesTo;

  @override
  State<_EditBudgetLimitsPageContent> createState() =>
      _EditBudgetLimitsPageContentState();
}

class _EditBudgetLimitsPageContentState
    extends State<_EditBudgetLimitsPageContent> {
  // Picked by the user, or preselected on the first build. A saved limit doesn't change it.
  BudgetAppliesToChoice? choice;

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
    BudgetHistory history = budgetHistoryOf(context, widget.budget);
    if (choice == null) {
      BudgetPeriod page = history.periodAt(widget.periodDay ?? DateTime.now());
      choice = widget.appliesTo ??
          BudgetAppliesToChoice(defaultAppliesTo(history, page), page);
    }
    BudgetPeriod period = history.periodAt(choice!.shown.range.start);
    // The changes of the edit page count for the periods picked there, so the limits of these are a
    // share of the budget with them.
    bool sameAsEditPage =
        !history.repeats || choice!.range == widget.appliesTo?.range;
    Budget? unsaved = sameAsEditPage ? widget.unsaved : null;
    Budget budget = unsaved?.copyWith(
            isAbsoluteSpendingLimit: period.values.isAbsoluteSpendingLimit) ??
        period.values;
    double budgetAmount = budget.amount;

    return PageFramework(
      dragDownToDismiss: true,
      title: budget.income == true
          ? "saving-goals".tr()
          : "spending-goals".tr(),
      slivers: [
        // The explanation and the options, in one card above the list.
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
                    if (history.repeats)
                      BudgetAppliesToRow(
                        outlined: false,
                        history: history,
                        choice: choice!,
                        onChanged: (changed) =>
                            setState(() => choice = changed),
                      ),
                    CategoryLimitTotalTypeSetting(
                      isIncomeBudget: budget.income,
                    ),
                    SettingsContainerDropdown(
                      key: ValueKey(budget.isAbsoluteSpendingLimit),
                      title: budget.income == true
                          ? "saving-goal-type".tr()
                          : "spending-limit-type".tr(),
                      icon: appStateSettings["outlinedIcons"]
                          ? Icons.confirmation_num_outlined
                          : Icons.confirmation_num_rounded,
                      initial: budget.isAbsoluteSpendingLimit.toString(),
                      items: ["true", "false"],
                      onChanged: (value) async {
                        bool result = value == "true";
                        if (result == budget.isAbsoluteSpendingLimit) return;
                        await saveCategoryLimitType(
                          database,
                          budgetPk: budget.budgetPk,
                          absolute: result,
                          allWallets: Provider.of<AllWallets>(context,
                              listen: false),
                          range: choice!.range,
                          unsaved: unsaved,
                        );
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
          currencyKey: budgetCurrencyOf(context, budget),
          isIncomeBudget: budget.income,
          isAbsoluteSpendingLimit: budget.isAbsoluteSpendingLimit,
          categoryFks: budget.categoryFks,
          categoryFksExclude: budget.categoryFksExclude,
          budgetPk: budget.budgetPk,
          budgetLimit: budgetAmount,
          ownLimits: period.ownCategoryLimits,
          appliesTo: history.repeats ? choice : null,
          showAddCategoryButton: (budget.categoryFks == null ||
              budget.categoryFks?.isEmpty == true),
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

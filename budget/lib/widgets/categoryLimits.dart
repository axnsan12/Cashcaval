import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addBudgetPage.dart';
import 'package:budget/pages/addCategoryPage.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/budgetHistory.dart';
import 'package:budget/struct/budgetHistoryStorage.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/budgetHistory/budgetAppliesTo.dart';
import 'package:budget/widgets/categoryEntry.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/countNumber.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:budget/colors.dart';
import 'package:provider/provider.dart';
import 'package:budget/widgets/framework/popupFramework.dart';

import 'package:budget/pages/addButton.dart';
import 'package:budget/widgets/util/longColumn.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';
import 'sliverStickyLabelDivider.dart';
import 'tappableTextEntry.dart';

class CategoryLimits extends StatefulWidget {
  const CategoryLimits({
    required this.isIncomeBudget,
    required this.budgetPk,
    required this.budgetLimit,
    required this.categoryFks,
    required this.categoryFksExclude,
    required this.showAddCategoryButton,
    required this.isAbsoluteSpendingLimit,
    this.currencyKey,
    this.ownLimits,
    this.appliesTo,
    super.key,
  });
  final bool isIncomeBudget;
  final String budgetPk;
  final List<String>? categoryFks;
  final List<String>? categoryFksExclude;
  final double budgetLimit;
  final bool showAddCategoryButton;
  final bool isAbsoluteSpendingLimit;
  // The currency of the budget's amounts: the budget's own currency. Null is the primary currency.
  final String? currencyKey;
  // The limits of a period with values of its own. Null shows the ones of the budget's row.
  final List<CategoryBudgetLimit>? ownLimits;
  // The periods that a changed limit counts for. Null for a budget with a single period.
  final BudgetAppliesToChoice? appliesTo;

  @override
  State<CategoryLimits> createState() => _CategoryLimitsState();
}

class _CategoryLimitsState extends State<CategoryLimits> {
  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: EdgeInsetsDirectional.symmetric(
          horizontal: getHorizontalPaddingConstrained(context)),
      sliver: TabStreamBuilder<List<TransactionCategory>>(
        stream: database.watchAllCategories(),
        builder: (context, snapshot) {
          if (snapshot.hasData && snapshot.data != null) {
            return SliverStickyLabelDivider(
              info: widget.isIncomeBudget
                  ? "category-saving-goals".tr()
                  : "category-spending-goals".tr(),
              extraInfoWidget: _TotalOfLimits(
                stream: () =>
                    database.watchTotalOfCategoryLimitsInBudgetWithCategories(
                  allWallets: Provider.of<AllWallets>(context),
                  budgetPk: widget.budgetPk,
                  categoryPks: widget.categoryFks,
                  categoryPksExclude: widget.categoryFksExclude,
                  isAbsoluteSpendingLimit: widget.isAbsoluteSpendingLimit,
                  toCurrency: widget.currencyKey,
                ),
                ownLimits: widget.ownLimits,
                categories: snapshot.data!,
                categoryFks: widget.categoryFks,
                categoryFksExclude: widget.categoryFksExclude,
                isAbsoluteSpendingLimit: widget.isAbsoluteSpendingLimit,
                currencyKey: widget.currencyKey,
                builder: (context, snapshot) {
                  bool isOver = widget.isAbsoluteSpendingLimit
                      ? (snapshot.data ?? 0) > widget.budgetLimit
                      : (snapshot.data ?? 0) > 100;
                  return CountNumber(
                    count: snapshot.data ?? 0,
                    duration: Duration(milliseconds: 700),
                    initialCount: 0,
                    textBuilder: (number) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          TextFont(
                            fontSize: 15,
                            textColor: isOver
                                ? getColor(context, "expenseAmount")
                                : getColor(context, "black").withOpacity(
                                    appStateSettings["increaseTextContrast"] ==
                                            true
                                        ? 0.7
                                        : 0.5),
                            text: widget.isAbsoluteSpendingLimit
                                ? (convertToMoney(
                                    currencyKey: widget.currencyKey,
                                    Provider.of<AllWallets>(context),
                                        number,
                                        finalNumber: number) +
                                    " / " +
                                    convertToMoney(
                                        currencyKey: widget.currencyKey,
                                        Provider.of<AllWallets>(context),
                                        widget.budgetLimit))
                                : (convertToPercent(number,
                                        numberDecimals: 2,
                                        shouldRemoveTrailingZeroes: true,
                                        finalNumber: number) +
                                    " / " +
                                    "100%"),
                          ),
                          Opacity(
                            opacity: appStateSettings["increaseTextContrast"] ==
                                        false &&
                                    isOver
                                ? 0.6
                                : 1,
                            child: TextFont(
                              fontSize: 15,
                              textColor: isOver
                                  ? getColor(context, "expenseAmount")
                                  : getColor(context, "textLight"),
                              text: (widget.isAbsoluteSpendingLimit
                                      ? (convertToMoney(
                                          currencyKey: widget.currencyKey,
                                          Provider.of<AllWallets>(context),
                                          (widget.budgetLimit - number).abs(),
                                          finalNumber:
                                              (widget.budgetLimit - number)
                                                  .abs()))
                                      : (convertToPercent((100 - number).abs(),
                                          numberDecimals: 2,
                                          shouldRemoveTrailingZeroes: true,
                                          finalNumber: (100 - number).abs()))) +
                                  " " +
                                  (isOver
                                      ? "over".tr().toLowerCase()
                                      : "remaining".tr().toLowerCase()),
                            ),
                          ),
                        ],
                      );
                    },
                  );
                },
              ),
              sliver: ColumnSliver(
                children: [
                  SizedBox(height: 5),
                  LongColumn(
                    children: [
                      for (TransactionCategory category in snapshot.data!)
                        if (database.isInCategoryCheck(category.categoryPk,
                            widget.categoryFks, widget.categoryFksExclude))
                          _LimitOfCategory(
                            key: ValueKey(category.categoryPk),
                            budgetPk: widget.budgetPk,
                            categoryPk: category.categoryPk,
                            ownLimits: widget.ownLimits,
                            builder: (context, categoryLimit) {
                              return CategoryLimitEntry(
                                ownLimits: widget.ownLimits,
                                appliesTo: widget.appliesTo,
                                currencyKey: widget.currencyKey,
                                category: category,
                                key: ValueKey(category.categoryPk),
                                budgetLimit: widget.budgetLimit,
                                categoryLimit: categoryLimit,
                                budgetPk: widget.budgetPk,
                                categoryFks: widget.categoryFks,
                                categoryFksExclude: widget.categoryFksExclude,
                                isAbsoluteSpendingLimit:
                                    widget.isAbsoluteSpendingLimit,
                              );
                            },
                          ),
                    ],
                  ),
                  widget.showAddCategoryButton == false
                      ? SizedBox.shrink()
                      : Padding(
                          padding: const EdgeInsetsDirectional.symmetric(
                            horizontal: 15,
                            vertical: 10,
                          ),
                          child: AddButton(
                            onTap: () {},
                            margin: EdgeInsetsDirectional.zero,
                            openPage: AddCategoryPage(
                              routesToPopAfterDelete:
                                  RoutesToPopAfterDelete.None,
                            ),
                            width: null,
                          ),
                        ),
                  SizedBox(height: 5),
                ],
              ),
            );
          }
          return SliverToBoxAdapter(child: SizedBox.shrink());
        },
      ),
    );
  }
}

class CategoryLimitEntry extends StatelessWidget {
  const CategoryLimitEntry({
    required this.category,
    required this.budgetLimit,
    required this.categoryLimit,
    required this.budgetPk,
    required this.categoryFks,
    required this.categoryFksExclude,
    required this.isAbsoluteSpendingLimit,
    this.currencyKey,
    this.isSubCategory = false,
    this.ownLimits,
    this.appliesTo,
    super.key,
  });

  final TransactionCategory category;
  final double budgetLimit;
  final CategoryBudgetLimit? categoryLimit;
  final String budgetPk;
  final List<String>? categoryFks;
  final List<String>? categoryFksExclude;
  final bool isAbsoluteSpendingLimit;
  // The currency of the budget's amounts: the budget's own currency. Null is the primary currency.
  final String? currencyKey;
  final bool isSubCategory;
  // As in CategoryLimits.
  final List<CategoryBudgetLimit>? ownLimits;
  final BudgetAppliesToChoice? appliesTo;

  @override
  Widget build(BuildContext context) {
    double categoryLimitAmount = categoryLimit == null
        ? 0
        : isAbsoluteSpendingLimit
            ? categoryLimit!.amount *
                amountRatioToPrimaryCurrencyGivenPk(
                  Provider.of<AllWallets>(context, listen: true),
                  categoryLimit!.walletFk,
                  to: currencyKey,
                )
            : categoryLimit!.amount;
    return TabStreamBuilder<List<TransactionCategory>>(
      stream: database.watchAllSubCategoriesOfMainCategory(category.categoryPk),
      builder: (context, snapshot) {
        List<TransactionCategory> subCategories = snapshot.data ?? [];
        bool hasSubCategories = subCategories.length > 0;

        Widget mainCategory = Tappable(
          color: Colors.transparent,
          onTap: () async {
            enterCategoryLimitPopup(
              context,
              category,
              categoryLimit,
              budgetPk,
              (_) {},
              isAbsoluteSpendingLimit,
              appliesTo,
            );
          },
          onLongPress: () {
            pushRoute(
              context,
              AddCategoryPage(
                category: category,
                routesToPopAfterDelete: RoutesToPopAfterDelete.One,
              ),
            );
          },
          child: Padding(
            padding: EdgeInsetsDirectional.symmetric(
              horizontal: isSubCategory || hasSubCategories ? 16 : 25,
              vertical: 3,
            ),
            child: Row(
              children: [
                CategoryIconPercent(
                  percentageOffset: 0,
                  category: category,
                  percent: isAbsoluteSpendingLimit
                      ? (budgetLimit == 0
                          ? 0
                          : (categoryLimitAmount / budgetLimit) * 100)
                      : categoryLimitAmount,
                  progressBackgroundColor:
                      getColor(context, "lightDarkAccentHeavy"),
                  size: 28,
                  insetPadding: 18,
                ),
                SizedBox(
                  width: 13,
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextFont(
                        text: category.name,
                        fontSize: 17,
                      ),
                      SizedBox(
                        height: 1,
                      ),
                      TextFont(
                        text: isAbsoluteSpendingLimit
                            ? convertToPercent(
                                  budgetLimit == 0
                                      ? 0
                                      : categoryLimitAmount / budgetLimit * 100,
                                  numberDecimals: 2,
                                  shouldRemoveTrailingZeroes: true,
                                ) +
                                " " +
                                (isSubCategory == true
                                    ? "of-category".tr().toLowerCase()
                                    : "of-budget".tr().toLowerCase())
                            : (convertToMoney(
                                currencyKey: currencyKey,
                                Provider.of<AllWallets>(context),
                                    budgetLimit * categoryLimitAmount / 100) +
                                " " +
                                (isSubCategory == true
                                    ? "of-category".tr().toLowerCase()
                                    : "of-budget".tr().toLowerCase())),
                        fontSize: 14,
                        textColor: getColor(context, "textLight"),
                      ),
                    ],
                  ),
                ),
                SizedBox(width: 10),
                TappableTextEntry(
                  title: isAbsoluteSpendingLimit
                      ? convertToMoney(Provider.of<AllWallets>(context),
                          categoryLimit?.amount ?? 0,
                          currencyKey:
                              Provider.of<AllWallets>(context, listen: true)
                                  .indexedByPk[categoryLimit?.walletFk ??
                                      appStateSettings["selectedWalletPk"]]
                                  ?.currency)
                      : convertToPercent(
                          categoryLimit?.amount ?? 0,
                          numberDecimals: 2,
                          shouldRemoveTrailingZeroes: true,
                        ),
                  placeholder: isAbsoluteSpendingLimit
                      ? convertToMoney(Provider.of<AllWallets>(context), 0,
                          currencyKey:
                              Provider.of<AllWallets>(context, listen: true)
                                  .indexedByPk[categoryLimit?.walletFk ??
                                      appStateSettings["selectedWalletPk"]]
                                  ?.currency)
                      : convertToPercent(0),
                  showPlaceHolderWhenTextEquals: isAbsoluteSpendingLimit
                      ? convertToMoney(Provider.of<AllWallets>(context), 0,
                          currencyKey:
                              Provider.of<AllWallets>(context, listen: true)
                                  .indexedByPk[categoryLimit?.walletFk ??
                                      appStateSettings["selectedWalletPk"]]
                                  ?.currency)
                      : convertToPercent(0),
                  onTap: () {
                    enterCategoryLimitPopup(
                      context,
                      category,
                      categoryLimit,
                      budgetPk,
                      (_) {},
                      isAbsoluteSpendingLimit,
                      appliesTo,
                    );
                  },
                  fontSize: 23,
                  fontWeight: FontWeight.bold,
                  internalPadding: EdgeInsetsDirectional.symmetric(
                      vertical: 2, horizontal: 4),
                  padding: EdgeInsetsDirectional.symmetric(
                      vertical: 10, horizontal: 3),
                ),
              ],
            ),
          ),
        );
        if (hasSubCategories) {
          double subCategoryBudgetLimit = isAbsoluteSpendingLimit
              ? categoryLimitAmount
              : categoryLimitAmount / 100 * budgetLimit;
          return SubCategoriesContainer(
            mainCategory: mainCategory,
            separatorBanner: Column(
              children: [
                HorizontalBreak(padding: EdgeInsetsDirectional.zero),
                StickyLabelDivider(
                  color: Theme.of(context)
                      .colorScheme
                      .secondaryContainer
                      .withOpacity(0.3),
                  info: "category-total"
                      .tr(namedArgs: {"category": category.name}),
                  extraInfoWidget: _TotalOfLimits(
                    ownLimits: ownLimits,
                    categories: subCategories,
                    categoryFks: categoryFks,
                    categoryFksExclude: categoryFksExclude,
                    isAbsoluteSpendingLimit: isAbsoluteSpendingLimit,
                    currencyKey: currencyKey,
                    stream: () => database
                        .watchTotalOfCategoryLimitsInBudgetWithSubCategories(
                      allWallets:
                          Provider.of<AllWallets>(context, listen: true),
                      mainCategoryPk: category.categoryPk,
                      budgetPk: budgetPk,
                      categoryPks: categoryFks,
                      categoryPksExclude: categoryFksExclude,
                      isAbsoluteSpendingLimit: isAbsoluteSpendingLimit,
                      toCurrency: currencyKey,
                    ),
                    builder: (context, snapshot) {
                      bool isOver = isAbsoluteSpendingLimit
                          ? (snapshot.data ?? 0) > subCategoryBudgetLimit
                          : (snapshot.data ?? 0) > 100;
                      return CountNumber(
                        count: snapshot.data ?? 0,
                        duration: Duration(milliseconds: 700),
                        initialCount: (0),
                        textBuilder: (number) {
                          return TextFont(
                            fontSize: 15,
                            textColor: isOver
                                ? getColor(context, "expenseAmount")
                                : getColor(context, "textLight"),
                            text: isAbsoluteSpendingLimit
                                ? (convertToMoney(
                                    currencyKey: currencyKey,
                                    Provider.of<AllWallets>(context),
                                        number,
                                        finalNumber: snapshot.data ?? 0) +
                                    " / " +
                                    convertToMoney(
                                        currencyKey: currencyKey,
                                        Provider.of<AllWallets>(context),
                                        subCategoryBudgetLimit))
                                : (convertToPercent(number,
                                        numberDecimals: 2,
                                        shouldRemoveTrailingZeroes: true,
                                        finalNumber: snapshot.data ?? 0) +
                                    " / " +
                                    "100%"),
                          );
                        },
                      );
                    },
                  ),
                ),
                HorizontalBreak(padding: EdgeInsetsDirectional.only(bottom: 5)),
              ],
            ),
            subCategoryEntries: Column(
              children: [
                for (TransactionCategory category in subCategories)
                  _LimitOfCategory(
                    budgetPk: budgetPk,
                    categoryPk: category.categoryPk,
                    ownLimits: ownLimits,
                    builder: (context, categoryLimit) {
                      return CategoryLimitEntry(
                        ownLimits: ownLimits,
                        appliesTo: appliesTo,
                        currencyKey: currencyKey,
                        category: category,
                        key: ValueKey(category.categoryPk),
                        budgetLimit: subCategoryBudgetLimit,
                        categoryLimit: categoryLimit,
                        budgetPk: budgetPk,
                        isSubCategory: true,
                        isAbsoluteSpendingLimit: isAbsoluteSpendingLimit,
                        categoryFks: categoryFks,
                        categoryFksExclude: categoryFksExclude,
                      );
                    },
                  ),
              ],
            ),
            extraButtonEnd: Padding(
              padding: EdgeInsetsDirectional.only(top: 5, bottom: 7),
              child: AddButton(
                onTap: () {},
                margin: EdgeInsetsDirectional.symmetric(horizontal: 7),
                openPage: AddCategoryPage(
                  routesToPopAfterDelete: RoutesToPopAfterDelete.None,
                  mainCategoryPkWhenSubCategory: category.categoryPk,
                ),
                width: null,
              ),
            ),
          );
        } else {
          return mainCategory;
        }
      },
    );
  }
}

class SubCategoriesContainer extends StatelessWidget {
  const SubCategoriesContainer({
    super.key,
    required this.mainCategory,
    this.separatorBanner,
    required this.subCategoryEntries,
    this.extraButtonEnd,
    this.onTap,
  });

  final Widget mainCategory;
  final Widget? separatorBanner;
  final Widget subCategoryEntries;
  final Widget? extraButtonEnd;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    Widget content = Column(
      children: [
        Container(
          decoration: BoxDecoration(
            color: Theme.of(context)
                .colorScheme
                .secondaryContainer
                .withOpacity(getPlatform() == PlatformOS.isIOS ? 0.15 : 0.5),
            borderRadius: BorderRadiusDirectional.vertical(
              top: Radius.circular(
                getPlatform() == PlatformOS.isIOS ? 0 : 14,
              ),
            ),
          ),
          padding: EdgeInsetsDirectional.symmetric(
              vertical: getPlatform() == PlatformOS.isIOS ? 2 : 7),
          child: mainCategory,
        ),
        separatorBanner ?? SizedBox.shrink(),
        subCategoryEntries,
        SizedBox(height: 5),
        extraButtonEnd ?? SizedBox.shrink(),
      ],
    );
    if (getPlatform() == PlatformOS.isIOS)
      return Column(
        children: [
          HorizontalBreak(padding: EdgeInsetsDirectional.zero),
          Container(
            child: content,
            color: Theme.of(context)
                .colorScheme
                .secondaryContainer
                .withOpacity(0.3),
          ),
          HorizontalBreak(padding: EdgeInsetsDirectional.zero),
          SizedBox(height: 6),
        ],
      );
    return Padding(
      padding: EdgeInsetsDirectional.symmetric(horizontal: 10, vertical: 3),
      child: ClipRRect(
        borderRadius: BorderRadiusDirectional.circular(15),
        child: Tappable(
          onTap: onTap,
          color: Colors.transparent,
          child: Container(
            decoration: BoxDecoration(
              border: Border.all(
                color: (appStateSettings["materialYou"]
                    ? Theme.of(context).colorScheme.secondary.withOpacity(0.5)
                    : getColor(context, "lightDarkAccentHeavy")),
                width: 2,
              ),
              borderRadius: BorderRadiusDirectional.circular(15),
            ),
            child: content,
          ),
        ),
      ),
    );
  }
}

void enterCategoryLimitPopup(
  context,
  TransactionCategory category,
  CategoryBudgetLimit? categoryLimit,
  String budgetPk,
  Function(double) setSelectedAmount,
  bool isAbsoluteSpendingLimit,
  // The periods that the limit counts for. Null for a budget with a single period.
  BudgetAppliesToChoice? appliesTo,
) async {
  double amount = categoryLimit != null ? categoryLimit.amount : 0;
  String selectedWalletPk =
      categoryLimit?.walletFk ?? appStateSettings["selectedWalletPk"];
  await openBottomSheet(
    context,
    fullSnap: true,
    PopupFramework(
      title: "enter-limit".tr(),
      subtitle: [category.name, if (appliesTo != null) appliesTo.label].join(" · "),
      hasPadding: isAbsoluteSpendingLimit == false,
      icon: CategoryIcon(
        categoryPk: category.categoryPk,
        size: 35,
        borderRadius: 500,
        margin: EdgeInsetsDirectional.zero,
        canEditByLongPress: true,
        onLongPress: () {
          popRoute(context);
        },
        onTap: () {
          popRoute(context);
          pushRoute(
            context,
            AddCategoryPage(
              category: category,
              routesToPopAfterDelete: RoutesToPopAfterDelete.One,
            ),
          );
        },
      ),
      underTitleSpace: false,
      child: isAbsoluteSpendingLimit == false
          ? SelectAmountValue(
              setSelectedAmount: (selectedAmountPassed, _) async {
                if (selectedAmountPassed > 1000) {
                  selectedAmountPassed = 1000;
                }
                selectedAmountPassed = selectedAmountPassed.abs();
                amount = selectedAmountPassed;
              },
              // Keep all the decimals, so don't use convertToPercent(amount)
              amountPassed: removeTrailingZeroes(amount.toString()),
              next: () async {
                popRoute(context);
              },
              nextLabel: "set-limit".tr(),
              allowZero: true,
              suffix: "%",
            )
          : SelectAmount(
              amountPassed: amount.toString(),
              allowZero: true,
              setSelectedAmount: (selectedAmountPassed, _) async {
                selectedAmountPassed = selectedAmountPassed.abs();
                amount = selectedAmountPassed;
              },
              next: () async {
                popRoute(context);
              },
              nextLabel: "set-limit".tr(),
              onlyShowCurrencyIcon: true,
              enableWalletPicker: true,
              hideWalletPickerIfOneCurrency: true,
              padding: EdgeInsetsDirectional.symmetric(horizontal: 18),
              selectedWalletPk: selectedWalletPk,
              walletPkForCurrency: selectedWalletPk,
              setSelectedWalletPk: (walletPkPassed) {
                selectedWalletPk = walletPkPassed;
              },
            ),
    ),
  );
  setSelectedAmount(amount);
  if (amount == (categoryLimit?.amount ?? 0) &&
      (categoryLimit == null || selectedWalletPk == categoryLimit.walletFk)) return;
  await saveCategoryLimit(
    database,
    budgetPk: budgetPk,
    categoryFk: category.categoryPk,
    amount: amount,
    walletFk: selectedWalletPk,
    range: appliesTo?.range ?? BudgetChangeRange.all,
  );
}

// Builds with the limit of a category: the one of `ownLimits`, or the one of the budget's row.
class _LimitOfCategory extends StatelessWidget {
  const _LimitOfCategory({
    required this.budgetPk,
    required this.categoryPk,
    required this.ownLimits,
    required this.builder,
    super.key,
  });
  final String budgetPk;
  final String categoryPk;
  final List<CategoryBudgetLimit>? ownLimits;
  final Widget Function(BuildContext context, CategoryBudgetLimit? limit) builder;

  @override
  Widget build(BuildContext context) {
    if (ownLimits != null) {
      return builder(
        context,
        ownLimits!.where((limit) => limit.categoryFk == categoryPk).firstOrNull,
      );
    }
    return TabStreamBuilder<CategoryBudgetLimit?>(
      stream: database.getCategoryLimit(budgetPk, categoryPk).$1,
      builder: (context, snapshot) => builder(context, snapshot.data),
    );
  }
}

// Builds with the total of the limits of `categories`: of `ownLimits`, or of the budget's row, which
// `stream` watches.
class _TotalOfLimits extends StatelessWidget {
  const _TotalOfLimits({
    required this.stream,
    required this.ownLimits,
    required this.categories,
    required this.categoryFks,
    required this.categoryFksExclude,
    required this.isAbsoluteSpendingLimit,
    required this.currencyKey,
    required this.builder,
  });
  final Stream<double?> Function() stream;
  final List<CategoryBudgetLimit>? ownLimits;
  final List<TransactionCategory> categories;
  final List<String>? categoryFks;
  final List<String>? categoryFksExclude;
  final bool isAbsoluteSpendingLimit;
  final String? currencyKey;
  final AsyncWidgetBuilder<double?> builder;

  @override
  Widget build(BuildContext context) {
    if (ownLimits == null) return TabStreamBuilder<double?>(stream: stream(), builder: builder);
    AllWallets allWallets = Provider.of<AllWallets>(context);
    Set<String> counted = {
      for (TransactionCategory category in categories)
        if (database.isInCategoryCheck(category.categoryPk, categoryFks, categoryFksExclude))
          category.categoryPk,
    };
    double total = 0;
    for (CategoryBudgetLimit limit in ownLimits!) {
      if (!counted.contains(limit.categoryFk)) continue;
      total += limit.amount *
          (isAbsoluteSpendingLimit
              ? amountRatioToPrimaryCurrencyGivenPk(allWallets, limit.walletFk, to: currencyKey)
              : 1);
    }
    return builder(context, AsyncSnapshot.withData(ConnectionState.active, total));
  }
}

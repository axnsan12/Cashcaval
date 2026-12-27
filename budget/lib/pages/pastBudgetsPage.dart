import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addBudgetPage.dart';
import 'package:budget/pages/addCategoryPage.dart';
import 'package:budget/struct/budgetHistory.dart';
import 'package:budget/struct/budgetHistoryStorage.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/budgetHistoryLineGraph.dart';
import 'package:budget/pages/budgetPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/widgets/animatedCircularProgress.dart';
import 'package:budget/widgets/budgetContainer.dart';
import 'package:budget/widgets/budgetHistory/budgetChange.dart';
import 'package:budget/widgets/budgetHistory/budgetPeriodText.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/editRowEntry.dart';
import 'package:budget/widgets/fadeIn.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openContainerNavigation.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/selectCategory.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/debouncer.dart';
import 'package:budget/widgets/viewAllTransactionsButton.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:budget/colors.dart';
import 'package:budget/struct/newestOfEach.dart';
import 'package:flutter_sticky_header/flutter_sticky_header.dart';
import 'package:provider/provider.dart';
import 'package:budget/widgets/countNumber.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:sliver_tools/sliver_tools.dart';

class PastBudgetsPage extends StatelessWidget {
  const PastBudgetsPage({super.key, required String this.budgetPk});
  final String budgetPk;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Budget>(
        stream: database.getBudget(budgetPk),
        builder: (context, snapshot) {
          if (snapshot.hasData) {
            Color? accentColor = HexColor(snapshot.data?.colour);
            return CustomColorTheme(
              accentColor: snapshot.data?.colour == null ? null : accentColor,
              child: _PastBudgetsPageContent(
                budget: snapshot.data!,
              ),
            );
          }
          return SizedBox.shrink();
        });
  }
}

class _PastBudgetsPageContent extends StatefulWidget {
  const _PastBudgetsPageContent({Key? key, required Budget this.budget})
      : super(key: key);
  // The budget's row. Each period of the page has its own values.
  final Budget budget;

  @override
  State<_PastBudgetsPageContent> createState() =>
      __PastBudgetsPageContentState();
}

class __PastBudgetsPageContentState extends State<_PastBudgetsPageContent> {
  Stream<List<double?>>? mergedStreamsBudgetTotal;
  Stream<List<double?>>? mergedStreamsCategoriesTotal;
  // The periods that the graph shows, newest first.
  List<BudgetPeriod> graphPeriods = [];
  BudgetHistories? histories;
  BudgetHistory get history => histories!.of(widget.budget);
  // The budget with the values of the current period.
  Budget get currentValues => history.current().values;
  int amountLoaded = 8;
  bool amountLoadedPressedOnce = false;
  late List<String> selectedCategoryFks =
      getSelectedCategoryFksConsideringBudget(currentValues);
  GlobalKey<_PastBudgetContainerListState>
      _pastBudgetContainerListStateStateKey = GlobalKey();
  GlobalKey<PageFrameworkState> budgetHistoryKey = GlobalKey();

  initState() {
    Future.delayed(Duration.zero, () async {
      loadLines(amountLoaded);
    });
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    BudgetHistories? shown = histories;
    histories = budgetHistoriesOf(context);
    if (shown != null && !identical(shown, histories)) loadLines(amountLoaded);
  }

  @override
  void didUpdateWidget(covariant _PastBudgetsPageContent oldWidget) {
    if (oldWidget.budget != widget.budget) loadLines(amountLoaded);
    super.didUpdateWidget(oldWidget);
  }

  List<String> getSelectedCategoryFksConsideringBudget(Budget budget) {
    List<String> selectedCategoryFks =
        (appStateSettings["watchedCategoriesOnBudget"]
                    [widget.budget.budgetPk.toString()] ??
                [])
            .map<String>((value) => value.toString())
            .toList();
    selectedCategoryFks.removeWhere((categoryFk) =>
        (budget.categoryFksExclude ?? []).contains(categoryFk));
    if (budget.categoryFks != null || budget.categoryFks?.isNotEmpty == true) {
      selectedCategoryFks.retainWhere((categoryFk) =>
          (budget.categoryFks ?? []).contains(categoryFk));
    }
    return selectedCategoryFks;
  }

  // Counts the calls of loadLines, so that a slower earlier one doesn't replace the lines of a later one.
  int linesLoading = 0;

  void loadLines(amountLoaded) async {
    int loading = ++linesLoading;
    List<BudgetPeriod> periods = history.lastPeriods(amountLoaded);
    String? currency = budgetCurrencyOf(context, currentValues);
    AllWallets allWallets = Provider.of<AllWallets>(context, listen: false);
    List<Stream<double?>> watchedBudgetTotals = [];
    List<Stream<double?>> watchedCategoryTotals = [];
    for (BudgetPeriod period in periods) {
      DateTimeRange budgetRange = period.range;
      Budget values = period.values;
      watchedBudgetTotals.add(database.watchTotalSpentInTimeRangeFromCategories(
        allWallets: allWallets,
        start: budgetRange.start,
        end: budgetRange.end,
        categoryFks: values.categoryFks,
        categoryFksExclude: values.categoryFksExclude,
        budgetTransactionFilters: values.budgetTransactionFilters,
        memberTransactionFilters: values.memberTransactionFilters,
        onlyShowTransactionsBelongingToBudgetPk:
            values.sharedKey != null ||
                    values.addedTransactionsOnly == true
                ? values.budgetPk
                : null,
        budget: values,
        toCurrency: budgetCurrency(allWallets, values),
      ));
      for (String categoryFk in [...(selectedCategoryFks)]) {
        try {
          await database.getCategory(categoryFk).$2;
        } catch (e) {
          // print("Category No Longer Exists!");
          (selectedCategoryFks).remove(categoryFk);
          updateSetting(selectedCategoryFks);
          continue;
        }
        watchedCategoryTotals
            .add(database.watchTotalSpentInTimeRangeFromCategories(
          allWallets: allWallets,
          start: budgetRange.start,
          end: budgetRange.end,
          categoryFks: [categoryFk],
          categoryFksExclude: null,
          budgetTransactionFilters: values.budgetTransactionFilters,
          memberTransactionFilters: values.memberTransactionFilters,
          onlyShowTransactionsBelongingToBudgetPk:
              values.sharedKey != null ||
                      values.addedTransactionsOnly == true
                  ? values.budgetPk
                  : null,
          budget: values,
          toCurrency: currency,
        ));
      }
    }

    if (!mounted || loading != linesLoading) return;
    setState(() {
      graphPeriods = periods;
      mergedStreamsBudgetTotal = newestOfEach(watchedBudgetTotals);
      mergedStreamsCategoriesTotal = newestOfEach(watchedCategoryTotals);
    });
    // mergedStreams.listen(
    //   (event) {
    //     print("EVENT");
    //     print(event.length);
    //   },
    // );
  }

  void updateSetting(List<String> selectedCategoryFks) {
    if (appStateSettings["watchedCategoriesOnBudget"]
            [widget.budget.budgetPk.toString()] ==
        null) {
      appStateSettings["watchedCategoriesOnBudget"]
          [widget.budget.budgetPk.toString()] = {};
    }
    Map<dynamic, dynamic> newSetting =
        appStateSettings["watchedCategoriesOnBudget"];
    Map<String, dynamic> convertedMap = {};
    newSetting.forEach((key, value) {
      convertedMap[key.toString()] = value;
    });
    convertedMap[widget.budget.budgetPk.toString()] = selectedCategoryFks;
    updateSettings("watchedCategoriesOnBudget", convertedMap,
        pagesNeedingRefresh: [], updateGlobalState: false);
  }

  void openWatchCategoriesBottomSheet() {
    openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "select-categories-to-watch".tr(),
        child: Column(
          children: [
            SelectCategory(
              labelIcon: true,
              addButton: false,
              selectedCategories: selectedCategoryFks,
              setSelectedCategories: (List<String>? selectedCategoryFks) {
                setState(() {
                  this.selectedCategoryFks = selectedCategoryFks ?? [];
                  updateSetting(selectedCategoryFks ?? []);
                });
                loadLines(amountLoaded);
              },
              scaleWhenSelected: false,
              categoryFks: currentValues.categoryFks,
              hideCategoryFks: currentValues.categoryFksExclude,
              allowRearrange: false,
            ),
            Row(
              children: [
                Expanded(
                  child: Button(
                    expandedLayout: true,
                    label: "clear".tr(),
                    onTap: () {
                      setState(() {
                        selectedCategoryFks = [];
                        updateSetting([]);
                      });
                      popRoute(context);
                    },
                    color: Theme.of(context).colorScheme.tertiaryContainer,
                    textColor:
                        Theme.of(context).colorScheme.onTertiaryContainer,
                  ),
                ),
                SizedBox(width: 13),
                Expanded(
                  child: Button(
                    expandedLayout: true,
                    label: "done".tr(),
                    onTap: () {
                      popRoute(context);
                    },
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    BudgetHistory history = this.history;
    Budget currentBudget = currentValues;
    String? currency = budgetCurrencyOf(context, currentBudget);
    DateTimeRange budgetRange = history.current().range;
    Color pageBackgroundColor =
        Theme.of(context).brightness == Brightness.dark &&
                appStateSettings["forceFullDarkBackground"]
            ? Colors.black
            : appStateSettings["materialYou"]
                ? dynamicPastel(context, Theme.of(context).colorScheme.primary,
                    amount: 0.92)
                : Theme.of(context).colorScheme.background;

    // What one unit of a period's currency is worth in the currency of the graph, on the period's last
    // day or today.
    double ratioOf(BudgetPeriod period) {
      AllWallets allWallets = Provider.of<AllWallets>(context);
      DateTime now = DateTime.now();
      return amountRatioToPrimaryCurrency(
        allWallets,
        budgetCurrency(allWallets, period.values),
        on: period.range.end.isBefore(now) ? period.range.end : now,
        to: currency,
      );
    }

    return PageFramework(
      backgroundColor: pageBackgroundColor,
      appBarBackgroundColor: Theme.of(context).colorScheme.secondaryContainer,
      appBarBackgroundColorStart: pageBackgroundColor,
      key: budgetHistoryKey,
      title: "history".tr(),
      subtitle: TextFont(
        text: widget.budget.name,
        fontSize: getCenteredTitle(context: context, backButtonEnabled: true) ==
                    true &&
                getCenteredTitleSmall(
                        context: context, backButtonEnabled: true) ==
                    false
            ? 30
            : 22,
        maxLines: 5,
        fontWeight: FontWeight.bold,
      ),
      actions: [
        IconButton(
          tooltip: "watch-categories".tr(),
          onPressed: () {
            openWatchCategoriesBottomSheet();
          },
          padding: EdgeInsetsDirectional.all(15 - 8),
          icon: SelectedIconForIconButton(
            iconData: appStateSettings["outlinedIcons"]
                ? Icons.category_outlined
                : Icons.category_rounded,
            isSelected: selectedCategoryFks.length > 0,
          ),
        ),
        IconButton(
          padding: EdgeInsetsDirectional.all(15),
          tooltip: "edit-budget".tr(),
          onPressed: () {
            pushRoute(
              context,
              AddBudgetPage(
                budget: widget.budget,
                routesToPopAfterDelete: RoutesToPopAfterDelete.All,
              ),
            );
          },
          icon: Icon(
            appStateSettings["outlinedIcons"]
                ? Icons.edit_outlined
                : Icons.edit_rounded,
            color: Theme.of(context).colorScheme.onSecondaryContainer,
          ),
        ),
      ],
      subtitleSize: 10,
      subtitleAlignment: AlignmentDirectional.bottomStart,
      textColor: getColor(context, "black"),
      dragDownToDismiss: true,
      slivers: [
        SliverStickyHeader(
          header: Transform.translate(
            offset: Offset(0, -1),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Stack(
                  children: [
                    Container(
                      padding: const EdgeInsetsDirectional.symmetric(
                          vertical: 7, horizontal: 0),
                      color: pageBackgroundColor,
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(end: 5),
                        child: StreamBuilder<Map<String, TransactionCategory>>(
                            stream: database.watchAllCategoriesMapped(),
                            builder: (context, snapshotCategoriesMapped) {
                              if (snapshotCategoriesMapped.hasData) {
                                return StreamBuilder<List<double?>>(
                                  stream: mergedStreamsBudgetTotal,
                                  builder: (context, snapshot) {
                                    if (snapshot.hasData) {
                                      double maxY = 0.1;
                                      double minY = -0.00000000000001;
                                      List<FlSpot> spots = [];

                                      for (int i = snapshot.data!.length - 1;
                                          i >= 0;
                                          i--) {
                                        // The periods belong to the streams before
                                        // these while new ones load.
                                        BudgetPeriod? period =
                                            i < graphPeriods.length
                                                ? graphPeriods[i]
                                                : null;
                                        double total =
                                            (snapshot.data![i] ?? 0) *
                                                determineBudgetPolarity(
                                                    period?.values ??
                                                        currentBudget) *
                                                (period == null
                                                    ? 1
                                                    : ratioOf(period));
                                        if (total < minY) minY = total;
                                        if (total > maxY) maxY = total;
                                        spots.add(FlSpot(
                                          snapshot.data!.length -
                                              1 -
                                              i.toDouble(),
                                          total == 0 ? 0.00000000001 : total,
                                        ));
                                      }
                                      // print(minY);
                                      // print(maxY);
                                      return StreamBuilder<List<double?>>(
                                        stream: mergedStreamsCategoriesTotal,
                                        builder: (context,
                                            snapshotMergedStreamsCategoriesTotal) {
                                          Map<String, List<FlSpot>>
                                              categorySpentPoints = {};
                                          if (snapshotMergedStreamsCategoriesTotal
                                                  .hasData &&
                                              (selectedCategoryFks).length >
                                                  0) {
                                            maxY = 0.1;
                                            // separate each into a map of their own
                                            int i =
                                                snapshotMergedStreamsCategoriesTotal
                                                        .data!.length -
                                                    1;
                                            for (int day = 0;
                                                day <
                                                    snapshotMergedStreamsCategoriesTotal
                                                            .data!.length /
                                                        selectedCategoryFks
                                                            .length;
                                                day++) {
                                              for (String categoryFk
                                                  in selectedCategoryFks
                                                      .reversed) {
                                                if (categorySpentPoints[
                                                        categoryFk] ==
                                                    null) {
                                                  categorySpentPoints[
                                                      categoryFk] = [];
                                                }
                                                if (i <
                                                        snapshotMergedStreamsCategoriesTotal
                                                            .data!.length &&
                                                    i >= 0) {
                                                  categorySpentPoints[
                                                          categoryFk]!
                                                      .add(
                                                    FlSpot(
                                                      (snapshotMergedStreamsCategoriesTotal
                                                                  .data!
                                                                  .length -
                                                              day.toDouble() -
                                                              snapshotMergedStreamsCategoriesTotal
                                                                  .data!.length)
                                                          .abs(),
                                                      (snapshotMergedStreamsCategoriesTotal
                                                                              .data?[
                                                                          i] ??
                                                                      0)
                                                                  .abs() ==
                                                              0
                                                          ? 0.00000000001
                                                          : (snapshotMergedStreamsCategoriesTotal
                                                                          .data![
                                                                      i] ??
                                                                  0)
                                                              .abs(),
                                                    ),
                                                  );
                                                  if ((snapshotMergedStreamsCategoriesTotal
                                                                  .data?[i] ??
                                                              0)
                                                          .abs() >
                                                      maxY) {
                                                    maxY =
                                                        (snapshotMergedStreamsCategoriesTotal
                                                                    .data?[i] ??
                                                                0)
                                                            .abs();
                                                  }
                                                }
                                                i--;
                                              }
                                            }
                                          }
                                          // print(categorySpentPoints);
                                          Widget graph = BudgetHistoryLineGraph(
                                            onTouchedIndex: (index) {
                                              // debounce to avoid duplicate key on AnimatedSwitcher
                                              _pastBudgetContainerListStateStateKey
                                                  .currentState
                                                  ?.setTouchedBudgetIndex(
                                                      index);
                                            },
                                            color: dynamicPastel(
                                              context,
                                              Theme.of(context)
                                                  .colorScheme
                                                  .primary,
                                              amountLight: 0.4,
                                              amountDark: 0.2,
                                            ),
                                            dateRanges: [
                                              for (BudgetPeriod period
                                                  in graphPeriods)
                                                period.range
                                            ],
                                            spots: [spots],
                                            horizontalLineAt:
                                                currentBudget.amount,
                                            limits: [
                                              for (BudgetPeriod period
                                                  in graphPeriods)
                                                period.values.amount *
                                                    ratioOf(period)
                                            ],
                                            currencyKey: currency,
                                            labelsWithDay: graphPeriods.any(
                                                (period) => !sameBudgetSchedule(
                                                    period.values,
                                                    currentBudget)),
                                            budget: currentBudget,
                                            extraCategorySpots:
                                                categorySpentPoints,
                                            categoriesMapped:
                                                snapshotCategoriesMapped.data!,
                                            loadAllEvenIfZero:
                                                amountLoadedPressedOnce,
                                            setNoPastRegionsAreZero:
                                                (bool value) {
                                              amountLoadedPressedOnce = true;
                                            },
                                            forceMaxY: maxY,
                                            forceMinYIfPositive: 0,
                                          );
                                          if (getCenteredTitle(
                                              context: context,
                                              backButtonEnabled: true)) {
                                            return ClipRRect(
                                              child: graph,
                                            );
                                          }
                                          return graph;
                                        },
                                      );
                                    } else {
                                      return SizedBox.shrink();
                                    }
                                  },
                                );
                              }
                              return SizedBox.shrink();
                            }),
                      ),
                    ),
                    Transform.translate(
                      offset: Offset(0, -1),
                      child: Container(
                        height: 12,
                        foregroundDecoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              pageBackgroundColor,
                              pageBackgroundColor.withOpacity(0.0),
                            ],
                            begin: AlignmentDirectional.topCenter,
                            end: AlignmentDirectional.bottomCenter,
                            stops: [0.1, 1],
                          ),
                        ),
                      ),
                    ),
                    LoadMorePeriodsButton(
                      onPressed: () {
                        if (amountLoadedPressedOnce == false) {
                          setState(() {
                            amountLoadedPressedOnce = true;
                          });
                        } else {
                          int amountMoreToLoad =
                              getIsFullScreen(context) == false ? 3 : 5;
                          loadLines(amountLoaded + amountMoreToLoad);
                          setState(() {
                            amountLoaded = amountLoaded + amountMoreToLoad;
                          });
                        }
                      },
                    ),
                  ],
                ),
                Transform.translate(
                  offset: Offset(0, -1),
                  child: Container(
                    height: 12,
                    foregroundDecoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          pageBackgroundColor,
                          pageBackgroundColor.withOpacity(0.0),
                        ],
                        begin: AlignmentDirectional.topCenter,
                        end: AlignmentDirectional.bottomCenter,
                        stops: [0.1, 1],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          sliver: MultiSliver(
            children: [
              SliverToBoxAdapter(
                child: appStateSettings["sharedBudgets"]
                    ? BudgetSpenderSummary(
                        budget: widget.budget,
                        budgetRange: budgetRange,
                        setSelectedMember: (member) {},
                        disableMemberSelection: true,
                        allTime: true,
                        isLarge: true,
                      )
                    : SizedBox.shrink(),
              ),
              selectedCategoryFks.length > 0
                  ? SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(bottom: 10),
                        child: StreamBuilder<List<double?>>(
                            stream: mergedStreamsBudgetTotal,
                            builder:
                                (context, snapshotMergedStreamsBudgetTotal) {
                              int totalNonZeroPeriods = 0;
                              for (double? periodTotal
                                  in (snapshotMergedStreamsBudgetTotal.data ??
                                      [])) {
                                if (periodTotal != null && periodTotal != 0) {
                                  totalNonZeroPeriods++;
                                }
                              }

                              return StreamBuilder<
                                  Map<String, TransactionCategory>>(
                                stream: database.watchAllCategoriesMapped(),
                                builder: (context, snapshotCategoriesMapped) {
                                  if (snapshotCategoriesMapped.hasData) {
                                    return StreamBuilder<List<double?>>(
                                      stream: mergedStreamsCategoriesTotal,
                                      builder:
                                          (context, snapshotCategoriesTotal) {
                                        if (snapshotCategoriesTotal.hasData) {
                                          List<Widget> children = [];
                                          Map<String, double> categoryTotals =
                                              {};
                                          for (int period = 0;
                                              period <
                                                  amountLoaded *
                                                      selectedCategoryFks
                                                          .length;
                                              period++) {
                                            int categoryIndex = period %
                                                (selectedCategoryFks).length;
                                            TransactionCategory? category =
                                                snapshotCategoriesMapped.data![
                                                    selectedCategoryFks[
                                                        categoryIndex]];
                                            if (category != null &&
                                                period <
                                                    snapshotCategoriesTotal
                                                        .data!.length) {
                                              categoryTotals[
                                                      category.categoryPk] =
                                                  (categoryTotals[category
                                                              .categoryPk] ??
                                                          0) +
                                                      (snapshotCategoriesTotal
                                                              .data?[period] ??
                                                          0);
                                            }
                                          }
                                          for (String categoryPk
                                              in categoryTotals.keys) {
                                            TransactionCategory? category =
                                                snapshotCategoriesMapped
                                                    .data![categoryPk];
                                            if (category != null) {
                                              children.add(
                                                CategoryAverageSpent(
                                                  currencyKey: currency,
                                                  category: category,
                                                  amountPeriods:
                                                      totalNonZeroPeriods,
                                                  amountSpent: categoryTotals[
                                                          categoryPk] ??
                                                      0,
                                                  onTap: () {
                                                    openWatchCategoriesBottomSheet();
                                                  },
                                                  isSavingsBudget:
                                                      currentBudget.income,
                                                ),
                                              );
                                            }
                                          }

                                          return Column(
                                            children: children,
                                          );
                                        } else {
                                          return SizedBox.shrink();
                                        }
                                      },
                                    );
                                  } else {
                                    return SizedBox.shrink();
                                  }
                                },
                              );
                            }),
                      ),
                    )
                  : SliverToBoxAdapter(child: SizedBox.shrink()),
              PastBudgetContainerList(
                key: _pastBudgetContainerListStateStateKey,
                history: history,
                amountLoaded: amountLoaded,
                setAmountLoaded: (int amountLoaded) {
                  if (amountLoadedPressedOnce == false) {
                    setState(() {
                      amountLoadedPressedOnce = true;
                    });
                  } else {
                    setState(() {
                      this.amountLoaded = amountLoaded;
                    });
                  }
                },
                loadLines: (amountLoaded) {
                  if (amountLoadedPressedOnce == false) {
                    // This is set insetAmountLoaded
                  } else {
                    loadLines(amountLoaded);
                    Future.delayed(Duration(milliseconds: 150), () {
                      budgetHistoryKey.currentState!
                          .scrollToBottom(duration: 4000);
                    });
                  }
                },
                backgroundColor: pageBackgroundColor,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class LoadMorePeriodsButton extends StatelessWidget {
  const LoadMorePeriodsButton({required this.onPressed, super.key});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return PositionedDirectional(
      end: 0,
      top: 0,
      child: Transform.translate(
        offset: Offset(2, -2),
        child: Tooltip(
          message: "view-more".tr(),
          child: IconButton(
            color: Theme.of(context).colorScheme.primary,
            icon: Icon(
              appStateSettings["outlinedIcons"]
                  ? Icons.history_outlined
                  : Icons.history_rounded,
              size: 22,
              color: Theme.of(context).colorScheme.primary.withOpacity(0.8),
            ),
            onPressed: onPressed,
          ),
        ),
      ),
    );
  }
}

class PastBudgetContainerList extends StatefulWidget {
  const PastBudgetContainerList({
    required this.history,
    required this.amountLoaded,
    required this.setAmountLoaded,
    required this.loadLines,
    required this.backgroundColor,
    super.key,
  });

  final BudgetHistory history;
  final int amountLoaded;
  final Function(int) setAmountLoaded;
  final Function(int amountLoaded) loadLines;
  final Color backgroundColor;

  @override
  State<PastBudgetContainerList> createState() =>
      _PastBudgetContainerListState();
}

class _PastBudgetContainerListState extends State<PastBudgetContainerList> {
  int? touchedBudgetIndex = null;

  final _debouncer = Debouncer(milliseconds: 50);

  Widget changeLine(BudgetPeriod earlier, BudgetPeriod later) =>
      widget.history.differences(earlier, later).isEmpty
          ? const SizedBox.shrink()
          : StreamBuilder<Map<String, TransactionCategory>>(
              stream: database.watchAllCategoriesMapped(),
              builder: (context, snapshot) => snapshot.data == null
                  ? const SizedBox.shrink()
                  : BudgetChangeLine(
                      history: widget.history,
                      earlier: earlier,
                      later: later,
                      categories: snapshot.data!,
                    ),
            );

  setTouchedBudgetIndex(int? touchedBudgetIndexPassed) {
    _debouncer.run(() {
      setState(() {
        touchedBudgetIndex = touchedBudgetIndexPassed;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    // One period more than there are cards, for the line under the last one.
    List<BudgetPeriod> periods =
        widget.history.lastPeriods(widget.amountLoaded + 1);
    List<(BudgetPeriod, BudgetPeriod)> planned = widget.history.plannedChanges();
    bool fullScreen = getIsFullScreen(context);
    double sidePadding = getPlatform() == PlatformOS.isIOS ? 0 : 13;
    return MultiSliver(
      children: [
        // The planned changes come before the first card. A grid has no room between two cards, so all the
        // changes come before it.
        SliverPadding(
          padding: EdgeInsetsDirectional.symmetric(horizontal: sidePadding),
          sliver: SliverToBoxAdapter(
            child: AnimatedExpanded(
              expand: touchedBudgetIndex == null,
              child: Column(
                children: [
                  for ((BudgetPeriod, BudgetPeriod) change in planned)
                    changeLine(change.$1, change.$2),
                  if (fullScreen)
                    for (int index = 0; index < widget.amountLoaded; index++)
                      changeLine(periods[index + 1], periods[index]),
                ],
              ),
            ),
          ),
        ),
        getIsFullScreen(context) == false
            ? SliverPadding(
                padding: EdgeInsetsDirectional.only(
                  bottom: 15,
                  start: getPlatform() == PlatformOS.isIOS ? 0 : 13,
                  end: getPlatform() == PlatformOS.isIOS ? 0 : 13,
                ),
                sliver: SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (BuildContext context, int index) {
                      BudgetPeriod period = periods[index];
                      Widget card = FadeIn(
                        duration: Duration(milliseconds: 400),
                        child: AnimatedContainer(
                          duration: Duration(milliseconds: 200),
                          decoration: BoxDecoration(
                            boxShadow: getPlatform() == PlatformOS.isIOS ||
                                    appStateSettings["materialYou"]
                                ? []
                                : touchedBudgetIndex == null ||
                                        widget.amountLoaded -
                                                touchedBudgetIndex! -
                                                1 ==
                                            index
                                    ? boxShadowCheck(boxShadowGeneral(context))
                                    : [BoxShadow(color: Colors.transparent)],
                          ),
                          padding: getPlatform() == PlatformOS.isIOS
                              ? EdgeInsetsDirectional.zero
                              : EdgeInsetsDirectional.only(
                                  bottom: touchedBudgetIndex != null ||
                                          index == widget.amountLoaded - 1
                                      ? 0
                                      : 10,
                                ),
                          child: AnimatedExpanded(
                            expand: touchedBudgetIndex == null ||
                                widget.amountLoaded - touchedBudgetIndex! - 1 ==
                                    index,
                            child: AddTopAndBottomBorderIfIOS(
                              enabled: getPlatform() == PlatformOS.isIOS,
                              child: PastBudgetContainer(
                                budget: widget.history.budget,
                                period: period,
                                backgroundColor: widget.backgroundColor,
                              ),
                            ),
                          ),
                        ),
                      );
                      return Column(
                        children: [
                          card,
                          AnimatedExpanded(
                            expand: touchedBudgetIndex == null,
                            child: changeLine(periods[index + 1], period),
                          ),
                        ],
                      );
                    },
                    childCount: widget.amountLoaded, //snapshot.data?.length
                  ),
                ),
              )
            : SliverPadding(
                padding: getPlatform() == PlatformOS.isIOS
                    ? EdgeInsetsDirectional.zero
                    : EdgeInsetsDirectional.only(
                        bottom: 15, start: 13, end: 13),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 600,
                    mainAxisExtent: 95,
                    crossAxisSpacing:
                        getPlatform() == PlatformOS.isIOS ? 0 : 10,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (BuildContext context, int index) {
                      BudgetPeriod period = periods[index];
                      return FadeIn(
                        duration: Duration(milliseconds: 400),
                        child: AnimatedOpacity(
                          duration: Duration(milliseconds: 200),
                          opacity: touchedBudgetIndex == null ||
                                  widget.amountLoaded -
                                          touchedBudgetIndex! -
                                          1 ==
                                      index
                              ? 1
                              : 0.5,
                          child: Container(
                            decoration: BoxDecoration(
                              boxShadow: getPlatform() == PlatformOS.isIOS ||
                                      appStateSettings["materialYou"]
                                  ? []
                                  : boxShadowCheck(boxShadowGeneral(context)),
                            ),
                            child: AddTopAndBottomBorderIfIOS(
                              enabled: getPlatform() == PlatformOS.isIOS,
                              child: Padding(
                                padding: getPlatform() == PlatformOS.isIOS
                                    ? EdgeInsetsDirectional.symmetric(
                                        vertical: 13.0 / 2)
                                    : EdgeInsetsDirectional.only(bottom: 13.0),
                                child: PastBudgetContainer(
                                  budget: widget.history.budget,
                                  period: period,
                                  backgroundColor: widget.backgroundColor,
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                    childCount: widget.amountLoaded,
                  ),
                ),
              ),
        SliverToBoxAdapter(
          child: Center(
            child: Padding(
              padding: EdgeInsetsDirectional.only(
                bottom: 30,
                top: getIsFullScreen(context) == true &&
                        getPlatform() == PlatformOS.isIOS
                    ? 10
                    : 0,
              ),
              child: LowKeyButton(
                onTap: () {
                  int amountMoreToLoad =
                      getIsFullScreen(context) == false ? 3 : 5;
                  widget.loadLines(widget.amountLoaded + amountMoreToLoad);
                  widget
                      .setAmountLoaded(widget.amountLoaded + amountMoreToLoad);
                },
                text: "view-more".tr(),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class PastBudgetContainer extends StatelessWidget {
  PastBudgetContainer({
    Key? key,
    required this.budget,
    required this.period,
    required this.backgroundColor,
  }) : super(key: key);

  // The budget's row. The card shows the values of the period.
  final Budget budget;
  final BudgetPeriod period;
  final Color backgroundColor;

  @override
  Widget build(BuildContext context) {
    Color progressForegroundColor = dynamicPastel(
        context, Theme.of(context).colorScheme.primary,
        amountLight: 0.4, amountDark: 0.2);
    Color progressBackgroundColor =
        Theme.of(context).colorScheme.secondaryContainer;
    Color progressOverageColor = Theme.of(context).colorScheme.tertiary;
    Budget budget = period.values;
    double budgetAmount = budget.amount;
    DateTimeRange budgetRange = period.range;
    bool isCurrent = period.contains(DateTime.now());
    var widget = StreamBuilder<List<CategoryWithTotal>>(
      stream: database.watchTotalSpentInEachCategoryInTimeRangeFromCategories(
        allWallets: Provider.of<AllWallets>(context),
        start: budgetRange.start,
        end: budgetRange.end,
        categoryFks: budget.categoryFks,
        categoryFksExclude: budget.categoryFksExclude,
        budgetTransactionFilters: budget.budgetTransactionFilters,
        memberTransactionFilters: budget.memberTransactionFilters,
        onlyShowTransactionsBelongingToBudgetPk:
            budget.sharedKey != null || budget.addedTransactionsOnly == true
                ? budget.budgetPk
                : null,
        budget: budget,
        toCurrency: budgetCurrencyOf(context, budget),
      ),
      builder: (context, snapshot) {
        if (snapshot.hasData) {
          double totalSpent = 0;
          snapshot.data!.forEach((category) {
            totalSpent = totalSpent + category.total;
          });
          totalSpent = totalSpent * determineBudgetPolarity(budget);
          totalSpent = absoluteZero(totalSpent);

          return Padding(
            padding:
                EdgeInsetsDirectional.symmetric(horizontal: 20, vertical: 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(
                  child: Padding(
                    padding: const EdgeInsetsDirectional.only(start: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      mainAxisSize: MainAxisSize.max,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Flexible(
                              child: TextFont(
                                text: isCurrent
                                    ? "current-period".tr()
                                    : budgetPeriodCardTitle(period),
                                fontSize: 20,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsetsDirectional.only(
                                bottom: 2,
                                start: 5,
                              ),
                              child: TextFont(
                                text: budgetRange.start.year !=
                                        DateTime.now().year
                                    ? budgetRange.start.year.toString()
                                    : "",
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                        SizedBox(height: 2),
                        budgetAmount - totalSpent >= 0
                            // The limit moves under the amount when both
                            // don't fit on one line.
                            ? Wrap(
                                crossAxisAlignment: WrapCrossAlignment.end,
                                children: [
                                      Container(
                                        child: CountNumber(
                                          count: appStateSettings[
                                                  "showTotalSpentForBudget"]
                                              ? totalSpent
                                              : budgetAmount - totalSpent,
                                          duration: Duration(milliseconds: 700),
                                          initialCount: (0),
                                          textBuilder: (number) {
                                            return TextFont(
                                              text: convertToMoney(
                                                  currencyKey: budgetCurrencyOf(context, budget),
                                                  Provider.of<AllWallets>(
                                                      context),
                                                  number,
                                                  finalNumber: appStateSettings[
                                                          "showTotalSpentForBudget"]
                                                      ? totalSpent
                                                      : budgetAmount -
                                                          totalSpent),
                                              fontSize: 16,
                                              textAlign: TextAlign.start,
                                              fontWeight: FontWeight.bold,
                                            );
                                          },
                                        ),
                                      ),
                                      Padding(
                                        padding:
                                            const EdgeInsetsDirectional.only(
                                                bottom: 0.5),
                                        child: Container(
                                          child: TextFont(
                                            text: getBudgetSpentText(
                                                    budget.income) +
                                                convertToMoney(
                                                    currencyKey: budgetCurrencyOf(context, budget),
                                                    Provider.of<AllWallets>(
                                                        context),
                                                    budgetAmount),
                                            fontSize: 12,
                                            textAlign: TextAlign.start,
                                          ),
                                        ),
                                      ),
                                ],
                              )
                            : Wrap(
                                crossAxisAlignment: WrapCrossAlignment.end,
                                children: [
                                  Container(
                                    child: CountNumber(
                                      count: appStateSettings[
                                              "showTotalSpentForBudget"]
                                          ? totalSpent
                                          : totalSpent - budgetAmount,
                                      duration: Duration(milliseconds: 700),
                                      initialCount: (0),
                                      textBuilder: (number) {
                                        return TextFont(
                                          text: convertToMoney(
                                              currencyKey: budgetCurrencyOf(context, budget),
                                              Provider.of<AllWallets>(context),
                                              number,
                                              finalNumber: appStateSettings[
                                                      "showTotalSpentForBudget"]
                                                  ? totalSpent
                                                  : totalSpent - budgetAmount),
                                          fontSize: 16,
                                          textAlign: TextAlign.start,
                                          fontWeight: FontWeight.bold,
                                        );
                                      },
                                    ),
                                  ),
                                  Container(
                                      padding: const EdgeInsetsDirectional.only(
                                          bottom: 0.5),
                                      child: TextFont(
                                        text: getBudgetOverSpentText(
                                                budget.income) +
                                            convertToMoney(
                                                currencyKey: budgetCurrencyOf(context, budget),
                                                Provider.of<AllWallets>(
                                                    context),
                                                budgetAmount),
                                        fontSize: 12,
                                        textAlign: TextAlign.start,
                                      ),
                                  ),
                                ],
                              ),
                      ],
                    ),
                  ),
                ),
                SizedBox(width: 20),
                Stack(
                  alignment: AlignmentDirectional.center,
                  children: [
                    Padding(
                      padding: EdgeInsetsDirectional.all(5 / 2),
                      child: Container(
                        width: 50,
                        child: CountNumber(
                          count: budgetAmount == 0
                              ? 0
                              : (totalSpent / budgetAmount * 100),
                          duration: Duration(milliseconds: 1000),
                          initialCount: (0),
                          textBuilder: (value) {
                            return TextFont(
                              autoSizeText: true,
                              text: convertToPercent(value,
                                  numberDecimals: 0, useLessThanZero: true),
                              fontSize: 16,
                              textAlign: TextAlign.center,
                              fontWeight: FontWeight.bold,
                              overflow: TextOverflow.fade,
                              softWrap: false,
                              maxLines: 1,
                            );
                          },
                        ),
                      ),
                    ),
                    Container(
                      height: 60,
                      width: 60,
                      child: AnimatedCircularProgress(
                        percent: (totalSpent / budgetAmount).abs(),
                        backgroundColor: progressBackgroundColor,
                        foregroundColor: progressForegroundColor,
                        overageColor: progressOverageColor,
                        overageShadowColor: getColor(context, "white"),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        } else {
          return Container(height: 80, width: double.infinity);
        }
      },
    );
    return Container(
      child: OpenContainerNavigation(
        borderRadius: getPlatform() == PlatformOS.isIOS ? 0 : 18,
        closedColor: getPlatform() == PlatformOS.isIOS
            ? backgroundColor
            : appStateSettings["materialYou"]
                ? dynamicPastel(
                    context,
                    Theme.of(context).colorScheme.secondaryContainer,
                    amount: 0.5,
                  )
                : getColor(context, "lightDarkAccentHeavyLight"),
        button: (openContainer) {
          return Tappable(
            onTap: () {
              openContainer();
            },
            onLongPress: () {
              pushRoute(
                context,
                AddBudgetPage(
                  budget: this.budget,
                  pastPeriodDay: isCurrent ? null : budgetRange.start,
                  routesToPopAfterDelete: RoutesToPopAfterDelete.All,
                ),
              );
            },
            borderRadius: getPlatform() == PlatformOS.isIOS ? 0 : 15,
            child: widget,
            color: getPlatform() == PlatformOS.isIOS
                ? backgroundColor
                : appStateSettings["materialYou"]
                    ? dynamicPastel(
                        context,
                        Theme.of(context).colorScheme.secondaryContainer,
                        amount: 0.3,
                      )
                    : getColor(context, "lightDarkAccentHeavyLight"),
          );
        },
        openPage: BudgetPage(
          budgetPk: budget.budgetPk,
          dateForRange: isCurrent ? DateTime.now() : budgetRange.start,
          openedFromHistory: true,
        ),
      ),
    );
  }
}

class CategoryAverageSpent extends StatelessWidget {
  const CategoryAverageSpent({
    required this.category,
    required this.amountPeriods,
    required this.amountSpent,
    required this.onTap,
    required this.isSavingsBudget,
    this.currencyKey,
    super.key,
  });
  final TransactionCategory category;
  final int amountPeriods;
  final double amountSpent;
  final VoidCallback onTap;
  final bool isSavingsBudget;
  // The currency of the amounts: the budget's own currency.
  final String? currencyKey;

  @override
  Widget build(BuildContext context) {
    return Tappable(
      onLongPress: () {
        pushRoute(
          context,
          AddCategoryPage(
            category: category,
            routesToPopAfterDelete: RoutesToPopAfterDelete.One,
          ),
        );
      },
      onTap: onTap,
      color: Colors.transparent,
      child: Padding(
        padding: EdgeInsetsDirectional.symmetric(
          horizontal: getHorizontalPaddingConstrained(context),
        ),
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 16, vertical: 4),
          child: Row(
            children: [
              CategoryIcon(
                category: category,
                size: 30,
                margin: EdgeInsetsDirectional.zero,
                borderRadius: 1000,
              ),
              SizedBox(
                width: 12,
              ),
              Expanded(
                child: Container(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextFont(
                        text: category.name,
                        fontSize: 17,
                        maxLines: 1,
                      ),
                      SizedBox(
                        height: 1,
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: CountNumber(
                              count: amountPeriods == 0
                                  ? 0
                                  : (amountSpent / amountPeriods).abs(),
                              duration: Duration(milliseconds: 400),
                              initialCount: amountPeriods == 0
                                  ? 0
                                  : (amountSpent / amountPeriods).abs(),
                              textBuilder: (number) {
                                return TextFont(
                                  text: convertToMoney(
                                      currencyKey: currencyKey,
                                      Provider.of<AllWallets>(context),
                                          number,
                                          finalNumber: amountPeriods == 0
                                              ? 0
                                              : (amountSpent / amountPeriods)
                                                  .abs()) +
                                      " " +
                                      (isSavingsBudget
                                          ? "average-saved".tr().toLowerCase()
                                          : "average-spent".tr().toLowerCase()),
                                  fontSize: 14,
                                  textColor: getColor(context, "textLight"),
                                );
                              },
                            ),
                          ),
                          // TextFont(
                          //   text: transactionCount.toString() +
                          //       " " +
                          //       (transactionCount == 1
                          //           ? "transaction".tr().toLowerCase()
                          //           : "transactions".tr().toLowerCase()),
                          //   fontSize: 13,
                          //   textColor: selected
                          //       ? getColor(context, "black").withOpacity(0.4)
                          //       : getColor(context, "textLight"),
                          // ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(width: 10),
              CountNumber(
                count: amountSpent.abs(),
                duration: Duration(milliseconds: 400),
                initialCount: amountSpent.abs(),
                textBuilder: (number) {
                  return TextFont(
                    fontWeight: FontWeight.bold,
                    text: convertToMoney(
                        currencyKey: currencyKey,
                        Provider.of<AllWallets>(context), number,
                        finalNumber: amountSpent.abs()),
                    fontSize: 20,
                    textColor: getColor(context, "black"),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

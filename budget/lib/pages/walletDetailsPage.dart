import 'package:budget/pages/correctBalancePage.dart';
import 'package:budget/pages/transferBalancePage.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addBudgetPage.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/addWalletPage.dart';
import 'package:budget/pages/creditDebtTransactionsPage.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/pages/homePage/homePageLineGraph.dart';
import 'package:budget/pages/homePage/homePageNetWorth.dart';
import 'package:budget/pages/pastBudgetsPage.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/pages/transactionsSearchPage.dart';
import 'package:budget/pages/upcomingOverdueTransactionsPage.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/defaultPreferences.dart' show AppAnimations;
import 'package:budget/widgets/totalConversionSheet.dart';
import 'package:budget/struct/navBarIconsData.dart';
import 'package:budget/struct/periodHistory.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/styleSettings.dart';
import 'package:budget/struct/spendingSummaryHelper.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/budgetHistoryLineGraph.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/countNumber.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/editRowEntry.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/iconButtonScaled.dart';
import 'package:budget/widgets/incomeExpenseTabSelector.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/navigationSidebar.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openContainerNavigation.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/periodCyclePicker.dart';
import 'package:budget/widgets/periodHistoryCard.dart';
import 'package:budget/widgets/scrollbarWrap.dart';
import 'package:budget/widgets/selectedTransactionsAppBar.dart';
import 'package:budget/widgets/categoryEntry.dart';
import 'package:budget/widgets/collapsibleBar.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/pieChart.dart';
import 'package:budget/widgets/stackedBarGraph.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntries.dart';
import 'package:budget/widgets/transactionEntry/futureRows.dart';
import 'package:budget/widgets/transactionEntry/incomeAmountArrow.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionsAmountBox.dart';
import 'package:budget/widgets/transactionsDateRange.dart';
import 'package:budget/widgets/util/longColumn.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:budget/widgets/util/sliverPinnedOverlapInjector.dart';
import 'package:budget/widgets/util/widgetSize.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:budget/colors.dart';
import 'package:budget/struct/newestOfEach.dart';
import 'package:budget/widgets/viewAllTransactionsButton.dart';
import 'package:flutter_sticky_header/flutter_sticky_header.dart';
import 'package:provider/provider.dart';
import 'package:budget/widgets/fab.dart';
import 'package:budget/widgets/fadeIn.dart';
import 'package:sliver_tools/sliver_tools.dart';
import 'package:budget/widgets/util/fullPageDoubleColumnLayout.dart';
import 'package:budget/widgets/util/contextMenu.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';

// Also known as the all spending page

DateTimeRange? createSafeDateTimeRange({DateTime? start, DateTime? end}) {
  if (start == null || end == null) {
    return null;
  } else if (start.isAfter(end)) {
    return DateTimeRange(start: end, end: start);
  } else if (start.isBefore(end)) {
    return DateTimeRange(start: start, end: end);
  } else if (start.isAtSameMomentAs(end) || start == end) {
    return DateTimeRange(start: start, end: start);
  }
  return null;
}

DateTimeRange? getDateTimeRangeForPassedSearchFilters(
    {required String cycleSettingsExtension,
    DateTimeRange? selectedDateTimeRange}) {
  if (selectedDateTimeRange != null) return selectedDateTimeRange;
  if (getStartDateOfSelectedCustomPeriod(cycleSettingsExtension) == null)
    return null;
  return createSafeDateTimeRange(
    start: getStartDateOfSelectedCustomPeriod(cycleSettingsExtension) ??
        DateTime.now().justDay(),
    end: getEndDateOfSelectedCustomPeriod(cycleSettingsExtension) ??
        DateTime.now().justDay(yearOffset: 100),
  );
}

class WatchedWalletDetailsPage extends StatelessWidget {
  const WatchedWalletDetailsPage({required this.walletPk, super.key});
  final String walletPk;
  @override
  Widget build(BuildContext context) {
    return TabStreamBuilder<TransactionWallet>(
      stream: database.getWallet(walletPk),
      builder: (context, snapshot) {
        if (snapshot.hasData) {
          Color? accentColor = HexColor(snapshot.data?.colour);
          return CustomColorTheme(
            accentColor: snapshot.data?.colour == null ? null : accentColor,
            child: WalletDetailsPage(
              wallet: snapshot.data,
            ),
          );
        }
        return SizedBox.shrink();
      },
    );
  }
}

const String summaryStackedBarOutgoingKey = "outgoing";
const String summaryStackedBarIncomingKey = "incoming";

/// Returns the key of the stacked bar segment that stands for [selected] among
/// [shownKeys]: the category itself, or its main category when the bar draws
/// main categories only. Returns null when no category is selected.
String? stackedBarSelectionKey(
    TransactionCategory? selected, Iterable<String> shownKeys) {
  if (selected == null) return null;
  if (shownKeys.contains(selected.categoryPk)) return selected.categoryPk;
  return selected.mainCategoryPk;
}

class WalletDetailsPage extends StatefulWidget {
  final TransactionWallet? wallet;
  final SearchFilters? initialSearchFilters;
  const WalletDetailsPage(
      {required this.wallet, this.initialSearchFilters, Key? key})
      : super(key: key);

  @override
  State<WalletDetailsPage> createState() => WalletDetailsPageState();
}

class WalletDetailsPageState extends State<WalletDetailsPage>
    with SingleTickerProviderStateMixin {
  late String listID = widget.wallet == null
      ? "All Spending Summary"
      : widget.wallet!.walletPk.toString() + " Wallet Summary";
  GlobalKey<PageFrameworkState> pageState = GlobalKey();
  SearchFilters? searchFilters;
  late ScrollController _scrollController = ScrollController();
  late TabController _tabController = TabController(
    length: widget.wallet == null ? 2 : 1,
    vsync: this,
    initialIndex: widget.wallet == null
        ? (appStateSettings["allSpendingLastPage"] == 1 ? 1 : 0)
        : 0,
  );

  DateTimeRange? selectedDateTimeRange;
  int? selectedDateTimeRangeIndex;
  // The user picked all time for an account's page, in place of a range.
  bool selectedAllTime = false;

  bool get hasSelectedPeriod => selectedAllTime || selectedDateTimeRange != null;

  // The period that the page shows. Null is all time.
  DateTimeRange? get shownPeriod => selectedAllTime
      ? null
      : getDateTimeRangeForPassedSearchFilters(
          cycleSettingsExtension: "",
          selectedDateTimeRange: selectedDateTimeRange,
        );

  void clearSelectedPeriod() {
    setState(() {
      selectedDateTimeRange = null;
      selectedAllTime = false;
    });
  }

  // Picks another period for an account's page, until the page closes. Picking the period of the settings goes back to it.
  Future<void> selectAccountPeriod() async {
    DateTimeRange? before = shownPeriod;
    DateTimeRangeOrAllTime picked = await showCustomDateRangePicker(
      context,
      DateTimeRangeOrAllTime(allTime: before == null, dateTimeRange: before),
      initialEntryMode: DatePickerEntryMode.input,
      allTimeButton: true,
    );
    bool sameDays(DateTimeRange? a, DateTimeRange? b) =>
        a?.start.justDay() == b?.start.justDay() &&
        a?.end.justDay() == b?.end.justDay();
    if (!mounted || sameDays(picked.dateTimeRange, before)) return;
    DateTimeRange? ofSettings =
        getDateTimeRangeForPassedSearchFilters(cycleSettingsExtension: "");
    setState(() {
      bool other = sameDays(picked.dateTimeRange, ofSettings) == false;
      selectedDateTimeRange = other ? picked.dateTimeRange : null;
      selectedAllTime = other && picked.dateTimeRange == null;
    });
  }

  bool appStateSettingsNetAllSpendingTotal =
      appStateSettings["netAllSpendingTotal"] == true;

  // The History tab's number of periods that the user picked, kept while the
  // page stays open. No setting stores it.
  int? pickedHistoryPeriods;
  // The date of the first transaction that the History tab counts. The number
  // of periods follows it until the user picks one.
  DateTime? firstHistoryTransaction;
  bool firstHistoryTransactionLoaded = false;
  int get historyPeriodsLoaded =>
      pickedHistoryPeriods ?? defaultHistoryPeriods(firstHistoryTransaction);
  Stream<EarliestLatestDateTime?>? historyDates;
  String? historyDatesFilters;
  bool showHistoryAverageStats =
      appStateSettings["allSpendingAverageHistoryStats"] != false;

  // Returns the dates of the first and last transaction that the filters match.
  // The stream stays the same until the filters change, because each new one
  // makes the History tab read all of its totals again.
  Stream<EarliestLatestDateTime?> watchHistoryDates() {
    SearchFilters? filters = searchFilters?.copyWith(
        forceSetDateTimeRange: true, dateTimeRange: null);
    String? filterString = filters?.getFilterString();
    if (historyDates == null || filterString != historyDatesFilters) {
      historyDatesFilters = filterString;
      historyDates = database.watchEarliestLatestTransactionDateTime(
          searchFilters: filters);
    }
    return historyDates!;
  }

  void setHistoryPeriodsLoaded(int periodsLoaded) {
    setState(() {
      pickedHistoryPeriods = clampHistoryPeriodsLoaded(periodsLoaded);
    });
  }

  void openHistorySettings() {
    openBottomSheet(
      context,
      PopupFramework(
        title: "history-settings".tr(),
        hasPadding: false,
        child: PeriodHistorySettings(
          cumulative: appStateSettingsNetAllSpendingTotal,
          onCumulativeChanged: (bool cumulative) {
            updateSettings("netAllSpendingTotal", cumulative,
                updateGlobalState: false);
            setState(() {
              appStateSettingsNetAllSpendingTotal = cumulative;
            });
          },
          showStats: showHistoryAverageStats,
          onShowStatsChanged: (bool showStats) {
            updateSettings("allSpendingAverageHistoryStats", showStats,
                updateGlobalState: false);
            setState(() {
              showHistoryAverageStats = showStats;
            });
          },
          periodsLoaded: historyPeriodsLoaded,
          onPeriodsLoadedChanged: setHistoryPeriodsLoaded,
        ),
      ),
    );
  }

  // Opens Search with the page's filters and the period the Current tab shows.
  void openSummarySearch() {
    pushRoute(
      context,
      TransactionsSearchPage(
        initialFilters: (searchFilters ?? SearchFilters()).copyWith(
          dateTimeRange: getDateTimeRangeForPassedSearchFilters(
            cycleSettingsExtension: "",
            selectedDateTimeRange: selectedDateTimeRange,
          ),
          forceSetDateTimeRange: true,
        ),
      ),
    );
  }

  void scrollToTop() {
    pageState.currentState?.scrollToTop();
  }

  @override
  void initState() {
    _tabController.addListener(onTabController);
    searchFilters = SearchFilters();
    if (widget.initialSearchFilters != null) {
      searchFilters = widget.initialSearchFilters;
      selectedDateTimeRange = widget.initialSearchFilters?.dateTimeRange;
    } else if (widget.wallet == null) {
      searchFilters?.loadFilterString(
        appStateSettings["allSpendingSetFiltersString"],
        skipDateTimeRange: true,
        skipSearchQuery: true,
      );
    }
    super.initState();
  }

  void onTabController() {
    updateSettings(
      "allSpendingLastPage",
      _tabController.index == 1 ? 1 : 0,
      updateGlobalState: false,
    );
  }

  @override
  void dispose() {
    _tabController.removeListener(onTabController);
    _tabController.dispose();
    // PageFramework takes care of the dispose lifecycle
    // _scrollController.dispose();
    super.dispose();
  }

  void selectAllSpendingPeriod({bool onlyShowCycleOption = false}) async {
    await openBottomSheet(
      context,
      PopupFramework(
        title: "select-period".tr(),
        child: WalletPickerPeriodCycle(
          allWalletsSettingKey: null,
          cycleSettingsExtension: "",
          homePageWidgetDisplay: null,
          onlyShowCycleOption: onlyShowCycleOption,
        ),
      ),
    );
    setState(() {
      selectedDateTimeRange = null;
    });
    homePageStateKey.currentState?.refreshState();
    // The Summary tab shares the period with a Summary opened from another page.
    WalletDetailsPageState? tab =
        walletDetailsAllSpendingPageStateKey.currentState;
    if (tab != this) tab?.refreshState();
  }

  void refreshState() {
    setState(() {});
  }

  void selectAllSpendingFilters() async {
    if (widget.wallet == null && searchFilters != null) {
      await openBottomSheet(
        context,
        fullSnap: true,
        PopupFramework(
          title: "filters".tr(),
          hasPadding: false,
          child: TransactionFiltersSelection(
            setSearchFilters: setSearchFilters,
            searchFilters: searchFilters!,
            clearSearchFilters: clearSearchFilters,
          ),
        ),
      );
      Future.delayed(Duration(milliseconds: 250), () {
        updateSettings(
          "allSpendingSetFiltersString",
          searchFilters?.getFilterString(),
          updateGlobalState: false,
        );
        setState(() {});
      });
      setState(() {});
      homePageStateKey.currentState?.refreshState();
    }
  }

  void clearSearchFilters() {
    searchFilters?.clearSearchFilters();
    updateSettings("allSpendingSetFiltersString", null,
        updateGlobalState: false);
    setState(() {});
  }

  void setSearchFilters(SearchFilters searchFilters) {
    this.searchFilters = searchFilters;
  }

  void changeSelectedDateRange(int delta) {
    int index = (selectedDateTimeRangeIndex ?? 0) - delta;
    if (selectedDateTimeRangeIndex != null && index >= 0) {
      setState(() {
        selectedDateTimeRangeIndex = index;
        selectedDateTimeRange = getCycleDateTimeRange(
          "",
          currentDate: getDatePastToDetermineBudgetDate(
            index,
            getCustomCycleTempBudget(""),
          ),
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // Make the information displayed follow the date range of search filters
    // Force set date time range in case its set back to null we want to override its original value
    searchFilters = searchFilters?.copyWith(
      dateTimeRange: shownPeriod,
      forceSetDateTimeRange: true,
    );

    List<String>? walletPks =
        widget.wallet == null ? null : [widget.wallet?.walletPk ?? ""];

    // An account's page counts in the account's own currency, whatever account is selected. The Summary counts
    // in the primary currency.
    String? toCurrency = widget.wallet?.currency;

    // if (widget.wallet == null &&
    //     appStateSettings["allSpendingAllWallets"] == false) {
    //   walletPks = [];
    //   for (TransactionWallet wallet in Provider.of<AllWallets>(context).list) {
    //     if ((wallet.homePageWidgetDisplay ?? [])
    //         .contains(HomePageWidgetDisplay.AllSpending)) {
    //       walletPks.add(wallet.walletPk);
    //     }
    //   }
    // }

    List<Widget> historyTabPage = [
      if (widget.wallet == null)
        TabStreamBuilder<EarliestLatestDateTime?>(
          stream: watchHistoryDates(),
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.active) {
              firstHistoryTransaction = snapshot.data?.earliest;
              firstHistoryTransactionLoaded = true;
            }
            // Waits for the date, so that the chart doesn't change its number
            // of periods right after it appears.
            if (!firstHistoryTransactionLoaded)
              return SliverToBoxAdapter(child: SizedBox.shrink());
            return AllSpendingPastSpendingGraph(
              appStateSettingsNetAllSpendingTotal:
                  appStateSettingsNetAllSpendingTotal,
              periodsLoaded: historyPeriodsLoaded,
              onPeriodsLoadedChanged: setHistoryPeriodsLoaded,
              showAverageStats: showHistoryAverageStats,
              searchFilters: searchFilters,
              onEntryTapped: (DateTimeRange tappedRange, int tappedRangeIndex) {
                setState(() {
                  // Clear selection is tapped again when full split screen
                  if (enableDoubleColumn(context) &&
                      tappedRange == selectedDateTimeRange) {
                    selectedDateTimeRange = null;
                    selectedDateTimeRangeIndex = null;
                  } else {
                    selectedDateTimeRange = tappedRange;
                    selectedDateTimeRangeIndex = tappedRangeIndex;
                  }
                });
                Future.delayed(Duration(milliseconds: 100), () {
                  _tabController.animateTo(0);
                });
              },
              selectedDateTimeRange: selectedDateTimeRange,
            );
          },
        ),
      SliverToBoxAdapter(
        // Ends above the action button.
        child: PageBottomPadding(space: 90),
      ),
    ];

    Widget selectedTabCurrent = SelectedPeriodHeaderLabel(
      color: Theme.of(context).colorScheme.secondaryContainer,
      textColor: Theme.of(context).colorScheme.onSecondaryContainer,
      text: getLabelOfSelectedCustomPeriod(""),
      onTap: () {
        selectAllSpendingPeriod();
      },
      iconData: appStateSettings["outlinedIcons"]
          ? Icons.timelapse_outlined
          : Icons.timelapse_rounded,
    );

    Widget selectedTabHistory = Builder(builder: (context) {
      String selectedRecurrenceDisplay = "";
      Budget tempBudget = getCustomCycleTempBudget("");
      if (tempBudget.periodLength == 1) {
        selectedRecurrenceDisplay = tempBudget.periodLength.toString() +
            " " +
            nameRecurrence[tempBudget.reoccurrence]
                .toString()
                .toLowerCase()
                .tr()
                .toLowerCase();
      } else {
        selectedRecurrenceDisplay = tempBudget.periodLength.toString() +
            " " +
            namesRecurrence[tempBudget.reoccurrence]
                .toString()
                .toLowerCase()
                .tr()
                .toLowerCase();
      }
      return SelectedPeriodHeaderLabel(
        color: Theme.of(context).colorScheme.secondaryContainer,
        textColor: Theme.of(context).colorScheme.onSecondaryContainer,
        text: selectedRecurrenceDisplay,
        onTap: () {
          selectAllSpendingPeriod(onlyShowCycleOption: true);
        },
        iconData: appStateSettings["outlinedIcons"]
            ? Icons.restart_alt_outlined
            : Icons.restart_alt_rounded,
      );
    });

    String timeRangeString = selectedAllTime ? "all-time".tr() : "";
    if (selectedDateTimeRange != null) {
      String startDateString = getWordedDateShort(selectedDateTimeRange!.start);
      String endDateString = getWordedDateShort(selectedDateTimeRange!.end);
      timeRangeString = startDateString == endDateString
          ? startDateString
          : startDateString + " – " + endDateString;
    }

    Widget Function(VoidCallback onTap) selectedTabPeriodSelected =
        (VoidCallback onTap) => AnimatedSwitcher(
              duration: Duration(milliseconds: 500),
              child: hasSelectedPeriod == false
                  ? Container(
                      key: ValueKey(timeRangeString),
                    )
                  : SelectedPeriodHeaderLabel(
                      key: ValueKey(timeRangeString),
                      color: Theme.of(context).colorScheme.tertiaryContainer,
                      textColor:
                          Theme.of(context).colorScheme.onTertiaryContainer,
                      text: timeRangeString,
                      onTap: onTap,
                      iconData: appStateSettings["outlinedIcons"]
                          ? Icons.timelapse_outlined
                          : Icons.timelapse_rounded,
                    ),
            );

    Widget clearSelectedPeriodButton = AnimatedSizeSwitcher(
      child: hasSelectedPeriod == false
          ? Container(
              key: ValueKey(1),
            )
          : Padding(
              padding: const EdgeInsetsDirectional.only(start: 7),
              child: ButtonIcon(
                key: ValueKey(2),
                onTap: clearSelectedPeriod,
                icon: appStateSettings["outlinedIcons"]
                    ? Icons.close_outlined
                    : Icons.close_rounded,
                color: Theme.of(context).colorScheme.tertiaryContainer,
                iconColor: Theme.of(context).colorScheme.onTertiaryContainer,
              ),
            ),
    );

    Widget historySettingsButtonAlwaysShow = Padding(
      padding: const EdgeInsetsDirectional.only(start: 7),
      child: ButtonIcon(
        key: ValueKey(2),
        onTap: openHistorySettings,
        icon: appStateSettings["outlinedIcons"]
            ? Icons.tune_outlined
            : Icons.tune_rounded,
      ),
    );

    Widget historySettingsButton = AnimatedBuilder(
      animation: _tabController.animation!,
      builder: (BuildContext context, Widget? child) {
        return ClipRRect(
          borderRadius: BorderRadiusDirectional.circular(
              getPlatform() == PlatformOS.isIOS ? 10 : 15),
          child: SizeTransition(
            sizeFactor: _tabController.animation!,
            axis: Axis.horizontal,
            child: FadeTransition(
              opacity: _tabController.animation!,
              child: historySettingsButtonAlwaysShow,
            ),
          ),
        );
      },
    );

    Widget selectFiltersButton = AnimatedSwitcher(
      duration: Duration(milliseconds: 500),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: 7),
        child: ButtonIcon(
          key: ValueKey(
            searchFilters?.isClear(ignoreDateTimeRange: true),
          ),
          color: searchFilters?.isClear(ignoreDateTimeRange: true) == true
              ? null
              : Theme.of(context).colorScheme.tertiaryContainer,
          iconColor: searchFilters?.isClear(ignoreDateTimeRange: true) == true
              ? null
              : Theme.of(context).colorScheme.onTertiaryContainer,
          onTap: () {
            selectAllSpendingFilters();
          },
          icon: appStateSettings["outlinedIcons"]
              ? Icons.filter_alt_outlined
              : Icons.filter_alt_rounded,
        ),
      ),
    );

    Widget tabDateFilterSelectorHeader = Padding(
      padding: EdgeInsetsDirectional.symmetric(
          horizontal: getHorizontalPaddingConstrained(
                context,
                enabled: enableDoubleColumn(context) == false &&
                    widget.wallet == null,
              ) +
              13),
      child: IncomeExpenseTabSelector(
        hasBorderRadius: true,
        onTabChanged: (_) {},
        initialTabIsIncome: appStateSettings["allSpendingLastPage"] == 1,
        showIcons: false,
        tabController: _tabController,
        expenseLabel: "current".tr(),
        incomeLabel: "history".tr(),
        expenseCustomIcon: Icon(
          appStateSettings["outlinedIcons"]
              ? Icons.event_note_outlined
              : Icons.event_note_rounded,
        ),
        incomeCustomIcon: Icon(
          appStateSettings["outlinedIcons"]
              ? Icons.history_outlined
              : Icons.history_rounded,
        ),
        belowWidgetBuilder: (bool selectedHistoryTab) {
          return Padding(
            padding: EdgeInsetsDirectional.only(top: 10),
            child: Row(
              children: [
                // Expanded(
                //   child: AnimatedSwitcher(
                //     duration: Duration(milliseconds: 500),
                //     child: OutlinedButtonStacked(
                //       key: ValueKey(getLabelOfSelectedCustomPeriod("")),
                //       fontSize: 18.5,
                //       borderRadius: 10,
                //       padding: EdgeInsetsDirectional.symmetric(
                //           horizontal: 10, vertical: 5),
                //       text: getLabelOfSelectedCustomPeriod(""),
                //       iconData: appStateSettings["outlinedIcons"]
                //           ? Icons.timelapse_outlined
                //           : Icons.timelapse_rounded,
                //       onTap: () {
                //         selectAllSpendingPeriod();
                //       },
                //       alignBeside: true,
                //     ),
                //   ),
                // ),
                Expanded(
                  child: AnimatedBuilder(
                    animation: _tabController.animation!,
                    builder: (BuildContext context, Widget? child) {
                      double animationProgress =
                          _tabController.animation?.value ?? 0;
                      return ClipRRect(
                        borderRadius: BorderRadiusDirectional.circular(
                            getPlatform() == PlatformOS.isIOS ? 10 : 15),
                        child: Stack(
                          alignment: AlignmentDirectional.center,
                          children: [
                            IgnorePointer(
                              ignoring: animationProgress > 0.5,
                              child: Transform.translate(
                                offset: Offset(-animationProgress * 100, 0),
                                child: Opacity(
                                  opacity: 1 - animationProgress,
                                  child: selectedTabCurrent,
                                ),
                              ),
                            ),
                            IgnorePointer(
                              ignoring: animationProgress < 0.5,
                              child: Transform.translate(
                                offset:
                                    Offset((1 - animationProgress) * 100, 0),
                                child: Opacity(
                                  opacity: animationProgress,
                                  child: selectedTabHistory,
                                ),
                              ),
                            ),
                            selectedTabPeriodSelected(() {
                              if (animationProgress > 0.5) {
                                selectAllSpendingPeriod(
                                    onlyShowCycleOption: true);
                              } else {
                                selectAllSpendingPeriod(
                                    onlyShowCycleOption: false);
                              }
                            }),
                          ],
                        ),
                      );
                    },
                  ),
                ),
                Stack(
                  alignment: AlignmentDirectional.center,
                  children: [
                    historySettingsButton,
                    clearSelectedPeriodButton,
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );

    Widget appliedFilterChipsWidget =
        searchFilters != null && widget.wallet == null
            ? Padding(
                padding: EdgeInsetsDirectional.symmetric(
                  horizontal: getHorizontalPaddingConstrained(
                    context,
                    enabled: enableDoubleColumn(context) == false &&
                        widget.wallet == null,
                  ),
                ),
                child: AppliedFilterChips(
                  padding: EdgeInsetsDirectional.only(top: 10),
                  searchFilters: searchFilters!,
                  openFiltersSelection: () {
                    selectAllSpendingFilters();
                  },
                  clearSearchFilters: clearSearchFilters,
                ),
              )
            : SizedBox.shrink();

    Widget totalNetContainer = Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 13),
      child: Padding(
        padding: EdgeInsetsDirectional.symmetric(
            horizontal: getHorizontalPaddingConstrained(
          context,
          enabled:
              enableDoubleColumn(context) == false && widget.wallet == null,
        )),
        child: TransactionsAmountBox(
          onLongPress: () {
            if (widget.wallet == null) {
              selectAllSpendingPeriod();
            }
          },
          label:
              widget.wallet != null ? "account-total".tr() : "net-total".tr(),
          getTextColor: !colorfulTotals()
              ? null
              : (double amount) {
                  double? roundedWalletWithTotal = (double.tryParse(
                      absoluteZero(amount)
                          .toStringAsFixed(widget.wallet?.decimals ?? 2)));
                  return colorfulTotals()
                      ? (roundedWalletWithTotal == 0
                          ? getColor(context, "black")
                          : amount > 0
                              ? getColor(context, "incomeAmount")
                              : getColor(context, "expenseAmount"))
                      : getColor(context, "black");
                },
          absolute: false,
          currencyKey:
              toCurrency ?? primaryCurrency(Provider.of<AllWallets>(context)),
          decimals: widget.wallet?.decimals,
          convertTo: toCurrency == null
              ? null
              : primaryCurrency(Provider.of<AllWallets>(context)),
          // Summary shows the currency as every other amount does.
          addCurrencyName: widget.wallet != null,
          corner: widget.wallet != null
              ? null
              : TotalConversionInfoButton(
                  to: primaryCurrency(Provider.of<AllWallets>(context)) ?? "",
                  // The period's rows, with the filters of the net total.
                  rows: TotalRows(
                    start: DateTime(1900),
                    end: DateTime(3000),
                    walletPks: walletPks,
                    followCustomPeriodCycle: true,
                    searchFilters: searchFilters ?? SearchFilters(),
                    forcedDateTimeRange: selectedDateTimeRange,
                  ),
                ),
          totalWithCountStream: database.watchTotalWithCountOfWallet(
            isIncome: null,
            toCurrency: toCurrency,
            // An account's own page shows its balance.
            asBalance: widget.wallet != null,
            allWallets: Provider.of<AllWallets>(context),
            attributeLinked: widget.wallet == null && linkedCountsWithOriginal(),
            itemsOnCategorySide: widget.wallet == null,
            cycleSettingsExtension: "",
            // When wallet type is normal, forcefully show all time for net-spending
            followCustomPeriodCycle: widget.wallet == null ? true : false,
            searchFilters: widget.wallet != null
                ? SearchFilters().copyWith(walletPks: walletPks)
                : (searchFilters ?? SearchFilters())
                    .copyWith(walletPks: walletPks),
            forcedDateTimeRange:
                widget.wallet == null ? selectedDateTimeRange : null,
          ),
          textColor: getColor(context, "black"),
          openPage: TransactionsSearchPage(
            initialFilters: widget.wallet != null
                ? SearchFilters().copyWith(walletPks: walletPks)
                : (searchFilters == null ? SearchFilters() : searchFilters)
                    ?.copyWith(
                    dateTimeRange: shownPeriod,
                    walletPks: walletPks,
                  ),
          ),
        ),
      ),
    );

    // print(getDateTimeRangeForPassedSearchFilters(
    //     cycleSettingsExtension: "",
    //     selectedDateTimeRange: selectedDateTimeRange));

    List<Widget> currentTabPage = [
      SliverToBoxAdapter(
        child: Column(
          children: [
            SizedBox(height: 10),
            if (widget.wallet == null)
              Padding(
                padding: const EdgeInsetsDirectional.only(bottom: 13),
                child: Row(children: [Expanded(child: totalNetContainer)]),
              ),
            if (widget.wallet != null)
              Padding(
                padding: EdgeInsetsDirectional.symmetric(
                    horizontal: 13 + getHorizontalPaddingConstrained(context)),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsetsDirectional.only(bottom: 13),
                      child: Row(
                        children: [
                          Expanded(
                            child: Stack(
                              alignment: AlignmentDirectional.center,
                              children: [
                                selectedTabCurrent,
                                selectedTabPeriodSelected(selectAccountPeriod),
                              ],
                            ),
                          ),
                          clearSelectedPeriodButton,
                        ],
                      ),
                    ),
                    // TipBox(
                    //   padding: const EdgeInsetsDirectional.only(bottom: 13),
                    //   onTap: () {
                    //     pushRoute(
                    //       context,
                    //       WalletDetailsPage(
                    //         wallet: null,
                    //       ),
                    //     );
                    //   },
                    //   text: "view-all-spending-page-tip".tr(),
                    //   settingsString: "allSpendingPageTip",
                    // ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsetsDirectional.only(
                  bottom: 13, start: 13, end: 13),
              child: Padding(
                padding: EdgeInsetsDirectional.symmetric(
                    horizontal: getHorizontalPaddingConstrained(
                  context,
                  enabled: (enableDoubleColumn(context) == false &&
                          widget.wallet == null) ||
                      widget.wallet != null,
                )),
                child: Container(
                  decoration: BoxDecoration(
                    color: getColor(context, "lightDarkAccentHeavyLight"),
                    boxShadow: boxShadowCheck(boxShadowGeneral(context)),
                    borderRadius: BorderRadiusDirectional.circular(15),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadiusDirectional.circular(15),
                    child: Column(
                      mainAxisSize: MainAxisSize.max,
                      children: [
                        SizedBox(height: 10),
                        if (widget.wallet != null)
                          AmountSpentEntryRow(
                            account: widget.wallet,
                            hide: shownPeriod == null,
                            openPage: TransactionsSearchPage(
                              initialFilters: (searchFilters == null
                                      ? SearchFilters()
                                      : searchFilters)
                                  ?.copyWith(
                                dateTimeRange: shownPeriod,
                                walletPks: walletPks,
                              ),
                            ),
                            absolute: false,
                            textColor: getColor(context, "black"),
                            label: "net-total".tr(),
                            totalWithCountStream:
                                database.watchTotalWithCountOfWallet(
                              isIncome: null,
                              // An account's own page shows its balance.
                              asBalance: widget.wallet != null,
                              allWallets: Provider.of<AllWallets>(context),
                              toCurrency: toCurrency,
                              attributeLinked: widget.wallet == null && linkedCountsWithOriginal(),
                              itemsOnCategorySide: widget.wallet == null,
                              cycleSettingsExtension: "",
                              followCustomPeriodCycle: true,
                              searchFilters: widget.wallet != null
                                  ? SearchFilters()
                                      .copyWith(walletPks: walletPks)
                                  : (searchFilters ?? SearchFilters())
                                      .copyWith(walletPks: walletPks),
                              forcedDateTimeRange: selectedDateTimeRange,
                            ),
                          ),
                        AmountSpentEntryRow(
                          account: widget.wallet,
                          forceShow: true,
                          openPage: TransactionsSearchPage(
                            initialFilters: (searchFilters == null
                                    ? SearchFilters()
                                    : searchFilters)
                                ?.copyWith(
                              dateTimeRange: shownPeriod,
                              walletPks: walletPks,
                              expenseIncome: [ExpenseIncome.expense],
                            ),
                          ),
                          textColor: getColor(context, "expenseAmount"),
                          label: "expense".tr(),
                          totalWithCountStream:
                              database.watchTotalWithCountOfWallet(
                            isIncome: false,
                            allWallets: Provider.of<AllWallets>(context),
                            toCurrency: toCurrency,
                            attributeLinked: widget.wallet == null && linkedCountsWithOriginal(),
                            itemsOnCategorySide: widget.wallet == null,
                            followCustomPeriodCycle: widget.wallet == null,
                            cycleSettingsExtension: "",
                            searchFilters: (searchFilters ?? SearchFilters())
                                .copyWith(walletPks: walletPks),
                            forcedDateTimeRange: selectedDateTimeRange,
                            onlyIncomeAndExpense: true,
                          ),
                        ),
                        AmountSpentEntryRow(
                          account: widget.wallet,
                          forceShow: true,
                          openPage: TransactionsSearchPage(
                            initialFilters: (searchFilters == null
                                    ? SearchFilters()
                                    : searchFilters)
                                ?.copyWith(
                              dateTimeRange: shownPeriod,
                              walletPks: walletPks,
                              expenseIncome: [ExpenseIncome.income],
                            ),
                          ),
                          textColor: getColor(context, "incomeAmount"),
                          label: "income".tr(),
                          totalWithCountStream:
                              database.watchTotalWithCountOfWallet(
                            isIncome: true,
                            allWallets: Provider.of<AllWallets>(context),
                            toCurrency: toCurrency,
                            attributeLinked: widget.wallet == null && linkedCountsWithOriginal(),
                            itemsOnCategorySide: widget.wallet == null,
                            followCustomPeriodCycle: widget.wallet == null,
                            cycleSettingsExtension: "",
                            searchFilters: (searchFilters ?? SearchFilters())
                                .copyWith(walletPks: walletPks),
                            forcedDateTimeRange: selectedDateTimeRange,
                            onlyIncomeAndExpense: true,
                          ),
                        ),
                        TabStreamBuilder<TransactionCategory?>(
                            stream: database.watchBalanceCorrectionCategory(),
                            builder: (context, snapshot) {
                              TransactionCategory? category = snapshot.data;
                              SearchFilters rowFilters =
                                  (searchFilters ?? SearchFilters()).copyWith(
                                categoryPks: ["0"],
                                dateTimeRange: shownPeriod,
                                walletPks: walletPks,
                                objectiveLoanPks: [null],
                              );
                              return AmountSpentEntryRow(
                                account: widget.wallet,
                                hide: category == null,
                                openPage: TransactionsSearchPage(
                                  initialFilters: rowFilters,
                                ),
                                textColor: getColor(context, "black"),
                                label: category?.name ?? "",
                                absolute: false,
                                totalWithCountStream: database
                                    .watchTotalCountOfTransactionsWithSearchFilters(
                                  allWallets: Provider.of<AllWallets>(context),
                                  toCurrency: toCurrency,
                                  followCustomPeriodCycle:
                                      widget.wallet == null,
                                  cycleSettingsExtension: "",
                                  searchFilters: rowFilters,
                                  forcedDateTimeRange: selectedDateTimeRange,
                                ),
                              );
                            }),
                        AmountSpentEntryRow(
                          account: widget.wallet,
                          openPage: widget.wallet == null &&
                                  searchFilters?.isClear() == true &&
                                  selectedDateTimeRange == null
                              ? CreditDebtTransactions(isCredit: true)
                              : TransactionsSearchPage(
                                  initialFilters: (searchFilters == null
                                          ? SearchFilters()
                                          : searchFilters)
                                      ?.copyWith(
                                    dateTimeRange: shownPeriod,
                                    walletPks: walletPks,
                                    transactionTypes: [
                                      TransactionSpecialType.credit
                                    ],
                                  ),
                                ),
                          textColor: getColor(context, "unPaidUpcoming"),
                          label: "lent".tr(),
                          absolute: false,
                          invertSign: true,
                          totalWithCountStream:
                              database.watchTotalWithCountOfCreditDebt(
                            isCredit: true,
                            allWallets: Provider.of<AllWallets>(context),
                            toCurrency: toCurrency,
                            followCustomPeriodCycle: widget.wallet == null,
                            cycleSettingsExtension: "",
                            searchFilters: (searchFilters ?? SearchFilters())
                                .copyWith(walletPks: walletPks),
                            forcedDateTimeRange: selectedDateTimeRange,
                            selectedTab: null,
                          ),
                          totalWithCountStream2: database
                              .watchTotalWithCountOfCreditDebtLongTermLoansOffset(
                            isCredit: true,
                            allWallets: Provider.of<AllWallets>(context),
                            toCurrency: toCurrency,
                            followCustomPeriodCycle: widget.wallet == null,
                            cycleSettingsExtension: "",
                            searchFilters: (searchFilters ?? SearchFilters())
                                .copyWith(walletPks: walletPks),
                            forcedDateTimeRange: selectedDateTimeRange,
                            selectedTab: null,
                          ),
                        ),
                        AmountSpentEntryRow(
                          account: widget.wallet,
                          openPage: widget.wallet == null &&
                                  searchFilters?.isClear() == true &&
                                  selectedDateTimeRange == null
                              ? CreditDebtTransactions(isCredit: false)
                              : TransactionsSearchPage(
                                  initialFilters: (searchFilters == null
                                          ? SearchFilters()
                                          : searchFilters)
                                      ?.copyWith(
                                    dateTimeRange: shownPeriod,
                                    walletPks: walletPks,
                                    transactionTypes: [
                                      TransactionSpecialType.debt
                                    ],
                                  ),
                                ),
                          textColor: getColor(context, "unPaidOverdue"),
                          label: "borrowed".tr(),
                          absolute: false,
                          invertSign: false,
                          totalWithCountStream:
                              database.watchTotalWithCountOfCreditDebt(
                            isCredit: false,
                            allWallets: Provider.of<AllWallets>(context),
                            toCurrency: toCurrency,
                            followCustomPeriodCycle: widget.wallet == null,
                            cycleSettingsExtension: "",
                            searchFilters: (searchFilters ?? SearchFilters())
                                .copyWith(walletPks: walletPks),
                            forcedDateTimeRange: selectedDateTimeRange,
                            selectedTab: null,
                          ),
                          totalWithCountStream2: database
                              .watchTotalWithCountOfCreditDebtLongTermLoansOffset(
                            isCredit: false,
                            allWallets: Provider.of<AllWallets>(context),
                            toCurrency: toCurrency,
                            followCustomPeriodCycle: widget.wallet == null,
                            cycleSettingsExtension: "",
                            searchFilters: (searchFilters ?? SearchFilters())
                                .copyWith(walletPks: walletPks),
                            forcedDateTimeRange: selectedDateTimeRange,
                            selectedTab: null,
                          ),
                        ),
                        AmountSpentEntryRow(
                          account: widget.wallet,
                          openPage: widget.wallet == null &&
                                  searchFilters?.isClear() == true &&
                                  selectedDateTimeRange == null
                              ? UpcomingOverdueTransactions(
                                  overdueTransactions: false)
                              : TransactionsSearchPage(
                                  initialFilters: (searchFilters == null
                                          ? SearchFilters()
                                          : searchFilters)
                                      ?.copyWith(
                                    dateTimeRange: shownPeriod == null
                                            ? null
                                            : createSafeDateTimeRange(
                                                start: DateTime.now(),
                                                end: shownPeriod?.end,
                                              ),
                                    walletPks: walletPks,
                                    transactionTypes: [
                                      TransactionSpecialType.upcoming,
                                      TransactionSpecialType.repetitive,
                                      TransactionSpecialType.subscription,
                                    ],
                                    paidStatus: [PaidStatus.notPaid],
                                  ),
                                ),
                          textColor: getColor(context, "textLight"),
                          label: "upcoming".tr(),
                          absolute: false,
                          totalWithCountStream:
                              database.watchTotalWithCountOfUpcomingOverdue(
                            isOverdueTransactions: false,
                            allWallets: Provider.of<AllWallets>(context),
                            toCurrency: toCurrency,
                            followCustomPeriodCycle: widget.wallet == null,
                            cycleSettingsExtension: "",
                            searchFilters: searchFilters?.copyWith(
                              walletPks: walletPks,
                            ),
                            forcedDateTimeRange: selectedDateTimeRange,
                          ),
                        ),
                        AmountSpentEntryRow(
                          account: widget.wallet,
                          openPage: widget.wallet == null &&
                                  searchFilters?.isClear() == true &&
                                  selectedDateTimeRange == null
                              ? UpcomingOverdueTransactions(
                                  overdueTransactions: true)
                              : TransactionsSearchPage(
                                  initialFilters: (searchFilters == null
                                          ? SearchFilters()
                                          : searchFilters)
                                      ?.copyWith(
                                    dateTimeRange: shownPeriod == null
                                            ? null
                                            : createSafeDateTimeRange(
                                                start: shownPeriod?.start,
                                                end: DateTime.now(),
                                              ),
                                    walletPks: walletPks,
                                    transactionTypes: [
                                      TransactionSpecialType.upcoming,
                                      TransactionSpecialType.repetitive,
                                      TransactionSpecialType.subscription,
                                    ],
                                    paidStatus: [PaidStatus.notPaid],
                                  ),
                                ),
                          textColor: getColor(context, "textLight"),
                          label: "overdue".tr(),
                          absolute: false,
                          totalWithCountStream:
                              database.watchTotalWithCountOfUpcomingOverdue(
                            isOverdueTransactions: true,
                            allWallets: Provider.of<AllWallets>(context),
                            toCurrency: toCurrency,
                            followCustomPeriodCycle: widget.wallet == null,
                            cycleSettingsExtension: "",
                            searchFilters: searchFilters?.copyWith(
                              walletPks: walletPks,
                            ),
                            forcedDateTimeRange: selectedDateTimeRange,
                          ),
                        ),
                        SizedBox(height: 10),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            // Padding(
            //   padding: const EdgeInsetsDirectional.only(bottom: 13, start: 13, end: 13),
            //   child: Padding(
            //     padding: EdgeInsetsDirectional.symmetric(
            //       horizontal: getHorizontalPaddingConstrained(context),
            //     ),
            //     child: Row(
            //       crossAxisAlignment: CrossAxisAlignment.center,
            //       mainAxisAlignment: MainAxisAlignment.center,
            //       children: [
            //         Expanded(
            //           child: TransactionsAmountBox(
            //             onLongPress: () {
            //               selectAllSpendingPeriod();
            //             },
            //             label: "expense".tr(),
            //             textColor: getColor(context, "expenseAmount"),
            //             totalWithCountStream:
            //                 database.watchTotalWithCountOfWallet(
            //               isIncome: false,
            //               allWallets: Provider.of<AllWallets>(context),
            //               followCustomPeriodCycle: widget.wallet == null,
            //               cycleSettingsExtension: "",
            //               searchFilters: (searchFilters ?? SearchFilters())
            //                   .copyWith(walletPks: walletPks),
            //               forcedDateTimeRange: selectedDateTimeRange,
            //               onlyIncomeAndExpense: true,
            //             ),
            //             openPage: TransactionsSearchPage(
            //               initialFilters: (searchFilters == null
            //                       ? SearchFilters()
            //                       : searchFilters)
            //                   ?.copyWith(
            //                 dateTimeRange:
            //                     getDateTimeRangeForPassedSearchFilters(
            //                         cycleSettingsExtension: "",
            //                         selectedDateTimeRange:
            //                             selectedDateTimeRange),
            //                 walletPks: walletPks,
            //                 expenseIncome: [ExpenseIncome.expense],
            //               ),
            //             ),
            //           ),
            //         ),
            //         SizedBox(width: 13),
            //         Expanded(
            //           child: TransactionsAmountBox(
            //             onLongPress: () {
            //               selectAllSpendingPeriod();
            //             },
            //             label: "income".tr(),
            //             textColor: getColor(context, "incomeAmount"),
            //             totalWithCountStream:
            //                 database.watchTotalWithCountOfWallet(
            //               isIncome: true,
            //               allWallets: Provider.of<AllWallets>(context),
            //               followCustomPeriodCycle: widget.wallet == null,
            //               cycleSettingsExtension: "",
            //               searchFilters: (searchFilters ?? SearchFilters())
            //                   .copyWith(walletPks: walletPks),
            //               forcedDateTimeRange: selectedDateTimeRange,
            //               onlyIncomeAndExpense: true,
            //             ),
            //             openPage: TransactionsSearchPage(
            //               initialFilters: (searchFilters == null
            //                       ? SearchFilters()
            //                       : searchFilters)
            //                   ?.copyWith(
            //                 dateTimeRange:
            //                     getDateTimeRangeForPassedSearchFilters(
            //                         cycleSettingsExtension: "",
            //                         selectedDateTimeRange:
            //                             selectedDateTimeRange),
            //                 walletPks: walletPks,
            //                 expenseIncome: [ExpenseIncome.income],
            //               ),
            //             ),
            //           ),
            //         ),
            //       ],
            //     ),
            //   ),
            // ),
            WalletDetailsLineGraph(
              walletPks: walletPks,
              followCustomPeriodCycle: selectedAllTime == false,
              cycleSettingsExtension: "",
              searchFilters: (searchFilters ?? SearchFilters())
                  .copyWith(walletPks: walletPks),
              selectedDateTimeRange: selectedDateTimeRange,
              account: widget.wallet,
            ),
          ],
        ),
      ),
      WalletDetailsCategorySelection(
        walletPks: walletPks,
        searchFilters: searchFilters,
        selectedDateTimeRange: selectedDateTimeRange,
        wallet: widget.wallet,
        listID: listID,
        onSelectPeriod: selectAccountPeriod,
        onClearPeriod: hasSelectedPeriod ? clearSelectedPeriod : null,
        getDateTimeRangeForPassedSearchFilters: () => shownPeriod,
      ),
      SliverToBoxAdapter(
        // The dates of an account's transactions end above the action button.
        child: PageBottomPadding(space: widget.wallet == null ? 40 : 90),
      ),
    ];

    return WillPopScope(
      onWillPop: () async {
        if ((globalSelectedID.value[listID] ?? []).length > 0) {
          globalSelectedID.value[listID] = [];
          globalSelectedID.notifyListeners();
          return false;
        } else {
          return true;
        }
      },
      child: PageFramework(
        appBarBackgroundColor:
            enableDoubleColumn(context) == true && widget.wallet == null
                ? Theme.of(context).colorScheme.secondaryContainer
                : null,
        appBarBackgroundColorStart:
            enableDoubleColumn(context) == true && widget.wallet == null
                ? Theme.of(context).colorScheme.secondaryContainer
                : null,
        dragDownToDismiss: true,
        dragDownToDismissEnabled:
            enableDoubleColumn(context) && widget.wallet == null ? false : true,
        expandedHeight:
            enableDoubleColumn(context) && widget.wallet == null ? 56 : null,
        backgroundColor: Theme.of(context).colorScheme.background,
        scrollController: _scrollController,
        key: pageState,
        listID: listID,
        floatingActionButton: AnimateFABDelayed(
          fab: AddFAB(
            tooltip: "add-transaction".tr(),
            openPage: AddTransactionPage(
              routesToPopAfterDelete: RoutesToPopAfterDelete.One,
            ),
          ),
        ),
        title: widget.wallet == null
            ? (navBarIconsData["allSpending"]?.labelShort ?? "summary").tr()
            : widget.wallet!.name,
        capitalizeTitle: widget.wallet == null,
        actions: enableDoubleColumn(context) && widget.wallet == null
            ? [
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 7),
                  child: ButtonIcon(
                    onTap: openSummarySearch,
                    icon: appStateSettings["outlinedIcons"]
                        ? Icons.search_outlined
                        : Icons.search_rounded,
                  ),
                ),
                historySettingsButtonAlwaysShow,
                selectFiltersButton,
                SizedBox(width: 20),
              ]
            : [
                if (widget.wallet != null)
                  CustomPopupMenuButton(
                    showButtons: enableDoubleColumn(context),
                    keepOutFirst: true,
                    items: [
                      DropdownItemMenu(
                        id: "edit-account",
                        label: "edit-account".tr(),
                        icon: appStateSettings["outlinedIcons"]
                            ? Icons.edit_outlined
                            : Icons.edit_rounded,
                        action: () {
                          pushRoute(
                            context,
                            AddWalletPage(
                              wallet: widget.wallet,
                              routesToPopAfterDelete:
                                  RoutesToPopAfterDelete.All,
                            ),
                          );
                        },
                      ),
                      DropdownItemMenu(
                        id: "correct-total-balance",
                        label: "correct-total-balance".tr(),
                        icon: appStateSettings["outlinedIcons"]
                            ? Icons.library_add_outlined
                            : Icons.library_add_rounded,
                        action: () {
                          openCorrectBalancePage(context, widget.wallet!);
                        },
                      ),
                      DropdownItemMenu(
                        id: "transfer-balance",
                        label: "transfer-balance".tr(),
                        icon: appStateSettings["outlinedIcons"]
                            ? Icons.compare_arrows_outlined
                            : Icons.compare_arrows_rounded,
                        action: () {
                          openTransferBalancePage(context,
                              walletFrom: widget.wallet!);
                        },
                      ),
                    ],
                  ),
                if (widget.wallet == null)
                  CustomPopupMenuButton(
                    showButtons: true,
                    keepOutFirst: true,
                    items: [
                      DropdownItemMenu(
                        id: "search",
                        label: "search-transactions".tr(),
                        icon: appStateSettings["outlinedIcons"]
                            ? Icons.search_outlined
                            : Icons.search_rounded,
                        action: openSummarySearch,
                      ),
                      DropdownItemMenu(
                        id: "filters",
                        label: "filters".tr(),
                        icon: appStateSettings["outlinedIcons"]
                            ? Icons.filter_alt_outlined
                            : Icons.filter_alt_rounded,
                        action: () async {
                          selectAllSpendingFilters();
                        },
                        selected:
                            searchFilters?.isClear(ignoreDateTimeRange: true) ==
                                false,
                      ),
                    ],
                  ),
              ],
        bodyBuilder: (scrollController, scrollPhysics, sliverAppBar) {
          if (widget.wallet == null && enableDoubleColumn(context)) {
            return FullPageDoubleColumnLayout(
              heightOfBanner: 56,
              sliverAppBar: sliverAppBar,
              leftWidget: ScrollbarWrap(
                child: CustomScrollView(
                  controller: _scrollController,
                  slivers: [
                    SliverToBoxAdapter(child: SizedBox(height: 20)),
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsetsDirectional.symmetric(
                            horizontal: 13),
                        child: Stack(
                          alignment: AlignmentDirectional.center,
                          children: [
                            selectedTabCurrent,
                            selectedTabPeriodSelected(
                              () {
                                selectAllSpendingPeriod(
                                    onlyShowCycleOption: false);
                              },
                            ),
                            PositionedDirectional(
                              end: 0,
                              child: clearSelectedPeriodButton,
                            )
                          ],
                        ),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: appliedFilterChipsWidget,
                    ),
                    ...currentTabPage,
                  ],
                ),
              ),
              rightWidget: ScrollbarWrap(
                child: CustomScrollView(
                  slivers: [
                    SliverToBoxAdapter(child: SizedBox(height: 20)),
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsetsDirectional.symmetric(
                            horizontal: 13),
                        child: selectedTabHistory,
                      ),
                    ),
                    ...historyTabPage,
                  ],
                ),
              ),
            );
          }
          return Stack(
            children: [
              NestedScrollView(
                controller: _scrollController,
                headerSliverBuilder:
                    (BuildContext contextHeader, bool innerBoxIsScrolled) {
                  return <Widget>[
                    SliverOverlapAbsorber(
                      handle: NestedScrollView.sliverOverlapAbsorberHandleFor(
                          contextHeader),
                      sliver: MultiSliver(
                        children: [
                          sliverAppBar,
                          if (widget.wallet != null)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: EdgeInsetsDirectional.symmetric(
                                  horizontal:
                                      getHorizontalPaddingConstrained(context),
                                ),
                                child: Padding(
                                  padding:
                                      const EdgeInsetsDirectional.only(top: 8),
                                  child: totalNetContainer,
                                ),
                              ),
                            ),
                          // Cashcaval: the external account's status card, or the offer to link one (EA-01).
                          if (widget.wallet != null)
                            SliverToBoxAdapter(
                              child: ExternalAccountStatusCard(
                                  wallet: widget.wallet!),
                            ),
                          // Cashcaval: the linked external account's review count (EA-01).
                          if (widget.wallet != null)
                            SliverToBoxAdapter(
                              child: ExternalReviewCountButton(
                                  walletPk: widget.wallet!.walletPk),
                            ),
                          if (widget.wallet == null)
                            SliverToBoxAdapter(
                                child: tabDateFilterSelectorHeader),
                          if (searchFilters != null && widget.wallet == null)
                            SliverToBoxAdapter(child: appliedFilterChipsWidget),
                        ],
                      ),
                    ),
                  ];
                },
                body: Builder(
                  builder: (contextPageView) {
                    return TabBarView(
                      controller: _tabController,
                      children: [
                        ScrollbarWrap(
                          child: CustomScrollView(
                            slivers: [
                              SliverPinnedOverlapInjector(
                                handle: NestedScrollView
                                    .sliverOverlapAbsorberHandleFor(
                                        contextPageView),
                              ),
                              ...currentTabPage,
                            ],
                          ),
                        ),
                        if (widget.wallet == null)
                          ScrollbarWrap(
                            child: CustomScrollView(
                              slivers: [
                                SliverPinnedOverlapInjector(
                                  handle: NestedScrollView
                                      .sliverOverlapAbsorberHandleFor(
                                          contextPageView),
                                ),
                                ...historyTabPage,
                              ],
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
              // Selected period dropdown switcher
              AnimatedBuilder(
                animation: _tabController.animation!,
                builder: (BuildContext context, Widget? child) {
                  double animationProgress = _tabController.animation!.value;
                  return SelectedPeriodAppBar(
                    scrollController: _scrollController,
                    // It would cover the day headings of an account's transactions.
                    forceHide:
                        selectedDateTimeRange == null || widget.wallet != null,
                    animationProgress: animationProgress,
                    selectPeriodContent: Padding(
                      padding:
                          const EdgeInsetsDirectional.only(bottom: 3, top: 3),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Padding(
                            padding: const EdgeInsetsDirectional.symmetric(
                                horizontal: 10),
                            child: DisabledButton(
                              disabled: selectedDateTimeRangeIndex == null,
                              child: IconButtonScaled(
                                iconData: appStateSettings["outlinedIcons"]
                                    ? Icons.chevron_left_outlined
                                    : Icons.chevron_left_rounded,
                                iconSize: 18,
                                scale: 1,
                                onTap: () {
                                  changeSelectedDateRange(-1);
                                },
                              ),
                            ),
                          ),
                          Flexible(
                            child: AnimatedSizeSwitcher(
                              child: TextFont(
                                key: ValueKey(timeRangeString),
                                text: timeRangeString,
                                fontWeight: FontWeight.bold,
                                fontSize: 18,
                                textAlign: TextAlign.center,
                                textColor: Theme.of(context)
                                    .colorScheme
                                    .onSecondaryContainer,
                                maxLines: 2,
                              ),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsetsDirectional.symmetric(
                                horizontal: 10),
                            child: DisabledButton(
                              disabled: selectedDateTimeRangeIndex == null ||
                                  selectedDateTimeRangeIndex == 0,
                              child: IconButtonScaled(
                                iconData: appStateSettings["outlinedIcons"]
                                    ? Icons.chevron_right_outlined
                                    : Icons.chevron_right_rounded,
                                iconSize: 18,
                                scale: 1,
                                onTap: () {
                                  changeSelectedDateRange(1);
                                },
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ],
          );
        },
        selectedTransactionsAppBar: SelectedTransactionsAppBar(
          pageID: listID,
          account: widget.wallet,
        ),
      ),
    );
  }
}

class DisabledButton extends StatelessWidget {
  const DisabledButton(
      {required this.child, required this.disabled, super.key});
  final Widget child;
  final bool disabled;
  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      ignoring: disabled,
      child: AnimatedOpacity(
        duration: Duration(milliseconds: 200),
        opacity: disabled ? 0.3 : 1,
        child: child,
      ),
    );
  }
}

class SelectedPeriodAppBar extends StatefulWidget {
  const SelectedPeriodAppBar({
    required this.scrollController,
    required this.forceHide,
    required this.selectPeriodContent,
    required this.animationProgress,
    Key? key,
  }) : super(key: key);

  final ScrollController scrollController;
  final bool forceHide;
  final Widget selectPeriodContent;
  final double animationProgress;

  @override
  _SelectedPeriodAppBarState createState() => _SelectedPeriodAppBarState();
}

class _SelectedPeriodAppBarState extends State<SelectedPeriodAppBar> {
  bool dropdown = false;

  @override
  void initState() {
    super.initState();
    widget.scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    widget.scrollController.removeListener(_onScroll);
    super.dispose();
  }

  void _onScroll() {
    bool tempDropdown;
    if (widget.scrollController.offset /
            widget.scrollController.position.maxScrollExtent >=
        0.99)
      tempDropdown = true;
    else
      tempDropdown = false;

    if (tempDropdown != dropdown) {
      setState(() {
        dropdown = tempDropdown;
      });
    }
  }

  Size bannerSize = Size(0, 0);

  @override
  Widget build(BuildContext context) {
    double totalTranslation = 56 + MediaQuery.paddingOf(context).top;
    return Transform.translate(
      offset: Offset(0, -1),
      child: ClipRRect(
        clipper: TopSideClipper(totalTranslation),
        child: Stack(
          children: [
            AnimatedPositionedDirectional(
              curve: Curves.easeInOutCubicEmphasized,
              duration: Duration(milliseconds: 650),
              top: (dropdown &&
                      widget.animationProgress < 0.5 &&
                      widget.forceHide == false)
                  ? totalTranslation
                  : (-bannerSize.height),
              start: 0,
              end: 0,
              child: WidgetSize(
                onChange: (size) {
                  bannerSize = size;
                },
                child: Container(
                  child: widget.selectPeriodContent,
                  decoration: BoxDecoration(
                    boxShadow: boxShadowCheck(boxShadowSharp(context)),
                    color: dynamicPastel(
                      context,
                      Theme.of(context).colorScheme.secondaryContainer,
                      amountDark: 0.15,
                      amountLight: 0.3,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class TopSideClipper extends CustomClipper<RRect> {
  final double customAmount;

  TopSideClipper(this.customAmount);

  @override
  RRect getClip(Size size) {
    final radius = Radius.circular(0);
    final topRect = RRect.fromRectAndRadius(
      Rect.fromPoints(Offset(0, customAmount), Offset(size.width, size.height)),
      radius,
    );
    return topRect;
  }

  @override
  bool shouldReclip(CustomClipper<RRect> oldClipper) {
    return false;
  }
}

class SizeOut extends StatefulWidget {
  const SizeOut({super.key});

  @override
  State<SizeOut> createState() => _SizeOutState();
}

class _SizeOutState extends State<SizeOut> {
  bool expanded = true;
  @override
  void initState() {
    super.initState();
    Future.delayed(Duration.zero, () {
      setState(() {
        expanded = false;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: Duration(milliseconds: 700),
      curve: Curves.easeInOutCubicEmphasized,
      child: Container(
        height: expanded ? 1000 : 0,
      ),
    );
  }
}

class WalletDetailsCategorySelection extends StatefulWidget {
  const WalletDetailsCategorySelection({
    required this.walletPks,
    required this.searchFilters,
    required this.selectedDateTimeRange,
    required this.wallet,
    required this.listID,
    required this.onSelectPeriod,
    required this.onClearPeriod,
    required this.getDateTimeRangeForPassedSearchFilters,
    super.key,
  });

  final List<String>? walletPks;
  final SearchFilters? searchFilters;
  final DateTimeRange? selectedDateTimeRange;
  final TransactionWallet? wallet;
  final String listID;
  // A tap on the dates below an account's transactions, and on the cross after them.
  final VoidCallback onSelectPeriod;
  final VoidCallback? onClearPeriod;
  final DateTimeRange? Function() getDateTimeRangeForPassedSearchFilters;

  @override
  State<WalletDetailsCategorySelection> createState() =>
      _WalletDetailsCategorySelectionState();
}

class _WalletDetailsCategorySelectionState
    extends State<WalletDetailsCategorySelection> {
  TransactionCategory? selectedCategory;
  bool isIncome = false;
  bool categoriesCollapsed = true;

  Widget buildPieChart() => WalletCategoryPieChart(
      cycleSettingsExtension: "",
      selectedDateTimeRange: widget.selectedDateTimeRange,
      searchFilters: widget.searchFilters,
      isAllSpending: widget.wallet == null,
      walletPks: widget.walletPks,
      account: widget.wallet,
      onSelectedCategory: (TransactionCategory? category) {
        // pageState.currentState?.scrollTo(500);
        setState(() {
          selectedCategory = category;
        });
      },
      onSelectedIncome: (bool isIncome) {
        setState(() {
          this.isIncome = isIncome;
        });
      },
    );

  // The categories of an account under a bar that opens them, and its transactions.
  Widget buildAccountTransactions(BuildContext context) {
    SearchFilters filters = widget.searchFilters ?? SearchFilters();
    Widget dates = TransactionsDateRange(
      range: filters.dateTimeRange,
      onTap: widget.onSelectPeriod,
      onClear: widget.onClearPeriod,
    );
    return MultiSliver(children: [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsetsDirectional.only(bottom: 3),
          child: CollapsibleBar(
            collapsed: categoriesCollapsed,
            onTap: () {
              setState(() {
                categoriesCollapsed = !categoriesCollapsed;
              });
            },
            child: Row(
              children: [
                TextFont(text: "categories".tr(), maxLines: 1, fontSize: 15),
                SizedBox(width: 10),
                // Says why the list is short while the chart that shows it is hidden.
                Expanded(
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 425),
                    opacity:
                        categoriesCollapsed && selectedCategory != null ? 1 : 0,
                    child: TextFont(
                      text: selectedCategory?.name ?? "",
                      maxLines: 1,
                      textAlign: TextAlign.end,
                      fontSize: 14,
                      textColor: getColor(context, "textLight"),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      SliverToBoxAdapter(
        // Builds the chart when it is opened for the first time.
        child: AnimatedExpanded(
          expand: categoriesCollapsed == false,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(top: 10),
            child: buildPieChart(),
          ),
        ),
      ),
      TransactionEntries(
        null,
        null,
        renderType: appStateSettings["appAnimations"] != AppAnimations.all.index
            ? TransactionEntriesRenderType.sliversNotSticky
            : TransactionEntriesRenderType.slivers,
        futureRowsStart: FutureRowsStart.collapsed,
        limit: null,
        categoryFks:
            selectedCategory == null ? null : [selectedCategory!.categoryPk],
        walletFks: widget.walletPks ?? [],
        account: widget.wallet,
        listID: widget.listID,
        // isIncome should be treated like outgoing/incoming
        searchFilters: filters.copyWith(
          positiveCashFlow: selectedCategory == null ? null : isIncome,
        ),
        noResultsExtraWidget: dates,
        totalCashFlowExtraWidget:
            Transform.translate(offset: Offset(0, -15), child: dates),
        showTotalCashFlow: true,
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.wallet != null) return buildAccountTransactions(context);
    return MultiSliver(children: [
      SliverToBoxAdapter(
        child: buildPieChart(),
      ),
      if (selectedCategory != null)
        TransactionEntries(
          enableFutureTransactionsCollapse: false,
          getStartDateOfSelectedCustomPeriod("",
              forcedDateTimeRange: widget.selectedDateTimeRange),
          getEndDateOfSelectedCustomPeriod("",
              forcedDateTimeRange: widget.selectedDateTimeRange),
          categoryFks:
              selectedCategory != null ? [selectedCategory!.categoryPk] : [],
          walletFks: widget.walletPks ?? [],
          limit: selectedCategory == null ? 0 : 10,
          listID: widget.listID,
          showNoResults: false,
          // isIncome should be treated like outgoing/incoming
          searchFilters: widget.searchFilters?.copyWith(
            positiveCashFlow: isIncome,
          ),
          useHorizontalPaddingConstrained:
              enableDoubleColumn(context) == false,
        ),
      // Animates the size when a category is deselected
      if (selectedCategory == null) SliverToBoxAdapter(child: SizeOut()),
      SliverToBoxAdapter(
        child: Center(
          child: Padding(
            padding: const EdgeInsetsDirectional.only(top: 8.0),
            child: ViewAllTransactionsButton(
              onPress: () {
                pushRoute(
                  context,
                  TransactionsSearchPage(
                    initialFilters: (widget.searchFilters == null
                            ? SearchFilters()
                            : widget.searchFilters)
                        ?.copyWith(
                      dateTimeRange:
                          widget.getDateTimeRangeForPassedSearchFilters(),
                      forceSetDateTimeRange: true,
                      categoryPks: selectedCategory?.mainCategoryPk != null
                          ? [selectedCategory!.mainCategoryPk ?? ""]
                          : selectedCategory == null
                              ? null
                              : [selectedCategory!.categoryPk],
                      subcategoryPks: selectedCategory != null &&
                              selectedCategory?.mainCategoryPk != null
                          ? [selectedCategory!.categoryPk]
                          : null,
                      positiveCashFlow:
                          selectedCategory == null ? null : isIncome,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    ]);
  }
}

class WalletCategoryPieChart extends StatefulWidget {
  const WalletCategoryPieChart({
    required this.walletPks,
    required this.onSelectedCategory,
    required this.onSelectedIncome,
    required this.cycleSettingsExtension,
    required this.isAllSpending,
    this.account,
    this.searchFilters,
    this.selectedDateTimeRange,
    super.key,
  });

  final List<String>? walletPks;
  final Function(TransactionCategory?) onSelectedCategory;
  final Function(bool) onSelectedIncome;
  final String cycleSettingsExtension;
  final bool isAllSpending;
  // The account whose page shows the categories, in the account's own currency. Null is the primary currency.
  final TransactionWallet? account;
  final SearchFilters? searchFilters;
  final DateTimeRange? selectedDateTimeRange;

  @override
  State<WalletCategoryPieChart> createState() => _WalletCategoryPieChartState();
}

class _WalletCategoryPieChartState extends State<WalletCategoryPieChart> {
  TransactionCategory? selectedCategory = null;
  bool isIncome = false;
  GlobalKey<PieChartDisplayState> _pieChartDisplayStateKey = GlobalKey();
  bool showAllSubcategories = appStateSettings["showAllSubcategories"];

  void toggleAllSubcategories() {
    setState(() {
      showAllSubcategories = !showAllSubcategories;
    });
    Future.delayed(Duration(milliseconds: 10), () {
      _pieChartDisplayStateKey.currentState
          ?.setTouchedCategoryPk(selectedCategory?.categoryPk);
    });

    updateSettings("showAllSubcategories", showAllSubcategories,
        updateGlobalState: false);
  }

  Stream<List<CategoryWithTotal>> watchCategoryTotals(
      BuildContext context, bool isIncome) {
    return database.watchTotalSpentInEachCategoryInTimeRangeFromCategories(
      allWallets: Provider.of<AllWallets>(context),
      toCurrency: widget.account?.currency,
      start: DateTime.now(),
      end: DateTime.now(),
      categoryFks: null,
      categoryFksExclude: null,
      budgetTransactionFilters: null,
      memberTransactionFilters: null,
      allTime: true,
      walletPks: widget.walletPks,
      isIncome: isIncome,
      followCustomPeriodCycle: widget.isAllSpending,
      cycleSettingsExtension: widget.cycleSettingsExtension,
      forcedDateTimeRange: widget.selectedDateTimeRange,
      countUnassignedTransactions: true,
      includeAllSubCategories: true,
      searchFilters: widget.searchFilters,
    );
  }

  // Selects the category of a tapped stacked bar segment, the way a tap on its
  // pie section does. The pie first switches to the bar's side when needed. A
  // tap on the selected segment clears the selection.
  void selectStackedBarSegment(bool segmentIsIncome,
      TransactionCategory category, String? selectedSegmentKey) {
    if (segmentIsIncome == isIncome &&
        selectedSegmentKey == category.categoryPk) {
      setState(() {
        selectedCategory = null;
      });
      _pieChartDisplayStateKey.currentState?.setTouchedIndex(-1);
      widget.onSelectedCategory(null);
      return;
    }
    bool switchesSide = segmentIsIncome != isIncome;
    setState(() {
      isIncome = segmentIsIncome;
      selectedCategory = category;
    });
    if (switchesSide) widget.onSelectedIncome(segmentIsIncome);
    widget.onSelectedCategory(category);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pieChartDisplayStateKey.currentState
          ?.setTouchedCategoryPk(category.categoryPk);
    });
  }

  Widget buildStackedBarCard(BuildContext context,
      List<CategoryWithTotal>? expenseData, List<CategoryWithTotal>? incomeData) {
    List<CategoryWithTotal> sectionsOf(List<CategoryWithTotal>? data) {
      if (data == null) return [];
      return watchTotalSpentInTimeRangeHelper(
        dataInput: data,
        showAllSubcategories: showAllSubcategories,
        multiplyTotalBy: -1,
      ).dataFilterUnassignedTransactions;
    }

    List<CategoryWithTotal> expenseSections = sectionsOf(expenseData);
    List<CategoryWithTotal> incomeSections = sectionsOf(incomeData);
    List<StackedBarRow> rows = [
      StackedBarRow(
        key: summaryStackedBarOutgoingKey,
        leading: IncomeOutcomeArrow(
            isIncome: false, iconSize: 28, scaleWithText: false),
        segments: categoryStackedBarSegments(context, expenseSections),
      ),
      StackedBarRow(
        key: summaryStackedBarIncomingKey,
        leading: IncomeOutcomeArrow(
            isIncome: true, iconSize: 28, scaleWithText: false),
        segments: categoryStackedBarSegments(context, incomeSections),
      ),
    ];
    if (rows.every((StackedBarRow row) => row.total == 0))
      return SizedBox.shrink();

    AllWallets allWallets = Provider.of<AllWallets>(context);
    String? selectedSegmentKey = stackedBarSelectionKey(
      selectedCategory,
      (isIncome ? incomeSections : expenseSections)
          .map((CategoryWithTotal c) => c.category.categoryPk),
    );
    double horizontalPadding = getHorizontalPaddingConstrained(
          context,
          enabled: enableDoubleColumn(context) == false ||
              widget.isAllSpending == false,
        ) +
        13;
    return Padding(
      padding: EdgeInsetsDirectional.only(
        start: horizontalPadding,
        end: horizontalPadding,
        bottom: 13,
      ),
      child: Container(
        padding: const EdgeInsetsDirectional.only(
            start: 8, end: 22, top: 18, bottom: 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadiusDirectional.all(Radius.circular(15)),
          color: getColor(context, "lightDarkAccentHeavyLight"),
          boxShadow: boxShadowCheck(boxShadowGeneral(context)),
        ),
        child: StackedBarGraph(
          rows: rows,
          axisLabel: (double value) =>
              getWordedNumber(context, allWallets, value,
                  peak: stackedBarPeak(rows)),
          selectedRowKey: isIncome
              ? summaryStackedBarIncomingKey
              : summaryStackedBarOutgoingKey,
          selectedSegmentKey: selectedSegmentKey,
          onSegmentTap: (StackedBarRow row, StackedBarSegment segment) {
            bool segmentIsIncome = row.key == summaryStackedBarIncomingKey;
            for (CategoryWithTotal section
                in segmentIsIncome ? incomeSections : expenseSections) {
              if (section.category.categoryPk != segment.key) continue;
              selectStackedBarSegment(
                segmentIsIncome,
                section.category,
                segmentIsIncome == isIncome ? selectedSegmentKey : null,
              );
              return;
            }
          },
        ),
      ),
    );
  }

  // Watches the category totals for the pie and the stacked bar. The Summary
  // page watches both sides, because its stacked bar draws both. Other pages
  // watch only the side the pie shows.
  Widget buildWithCategoryTotals(
      BuildContext context,
      Widget Function(BuildContext context, List<CategoryWithTotal>? expenseData,
              List<CategoryWithTotal>? incomeData)
          builder) {
    if (widget.isAllSpending == false) {
      return TabStreamBuilder<List<CategoryWithTotal>>(
        stream: watchCategoryTotals(context, isIncome),
        builder: (context, snapshot) => isIncome
            ? builder(context, null, snapshot.data)
            : builder(context, snapshot.data, null),
      );
    }
    return TabStreamBuilder<List<CategoryWithTotal>>(
      stream: watchCategoryTotals(context, false),
      builder: (context, expenseSnapshot) =>
          TabStreamBuilder<List<CategoryWithTotal>>(
        stream: watchCategoryTotals(context, true),
        builder: (context, incomeSnapshot) =>
            builder(context, expenseSnapshot.data, incomeSnapshot.data),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return buildWithCategoryTotals(context, buildWithTotals);
  }

  Widget buildWithTotals(BuildContext context,
      List<CategoryWithTotal>? expenseData, List<CategoryWithTotal>? incomeData) {
    List<CategoryWithTotal>? shownData = isIncome ? incomeData : expenseData;
    return Column(
      children: [
        if (widget.isAllSpending)
          buildStackedBarCard(context, expenseData, incomeData),
        Padding(
          padding: EdgeInsetsDirectional.symmetric(
              horizontal: getHorizontalPaddingConstrained(
            context,
            enabled: enableDoubleColumn(context) == false ||
                widget.isAllSpending == false,
          )),
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 13),
            child: IncomeExpenseTabSelector(
              hasBorderRadius: true,
              onTabChanged: (income) {
                setState(() {
                  isIncome = income;
                  selectedCategory = null;
                });
                _pieChartDisplayStateKey.currentState?.setTouchedIndex(-1);
                widget.onSelectedIncome(income);
                widget.onSelectedCategory(selectedCategory);
              },
              initialTabIsIncome: isIncome,
              syncWithInitial: true,
              incomeLabel: "incoming".tr(),
              expenseLabel: "outgoing".tr(),
            ),
          ),
        ),
        SizedBox(height: 10),
        Builder(
          builder: (context) {
            AsyncSnapshot<List<CategoryWithTotal>> snapshot = shownData == null
                ? AsyncSnapshot.nothing()
                : AsyncSnapshot.withData(ConnectionState.active, shownData);
            if (snapshot.hasData) {
              TotalSpentCategoriesSummary s = watchTotalSpentInTimeRangeHelper(
                dataInput: snapshot.data ?? [],
                showAllSubcategories: showAllSubcategories,
                multiplyTotalBy: -1,
              );
              List<Widget> categoryEntries = [];
              double totalSpentPercent = 45 / 360;
              snapshot.data!.asMap().forEach((index, category) {
                categoryEntries.add(
                  CategoryEntry(
                    currencyKey: widget.account?.currency,
                    decimals: widget.account?.decimals,
                    percentageOffset: totalSpentPercent,
                    useHorizontalPaddingConstrained:
                        enableDoubleColumn(context) == false ||
                            widget.isAllSpending == false,
                    selectedSubCategoryPk: selectedCategory?.categoryPk,
                    expandSubcategories: showAllSubcategories ||
                        category.category.categoryPk ==
                            selectedCategory?.categoryPk ||
                        category.category.categoryPk ==
                            selectedCategory?.mainCategoryPk,
                    subcategoriesWithTotalMap:
                        s.subCategorySpendingIndexedByMainCategoryPk,
                    extraText: isIncome
                        ? "of-income".tr().toLowerCase()
                        : "of-expense".tr().toLowerCase(),
                    category: category.category,
                    totalSpent: s.totalSpent,
                    transactionCount: category.transactionCount,
                    categorySpent: category.total,
                    onTap: (TransactionCategory tappedCategory, _) {
                      if (selectedCategory?.categoryPk ==
                          tappedCategory.categoryPk) {
                        setState(() {
                          selectedCategory = null;
                        });
                        _pieChartDisplayStateKey.currentState
                            ?.setTouchedIndex(-1);
                      } else {
                        if (showAllSubcategories ||
                            tappedCategory.mainCategoryPk == null) {
                          setState(() {
                            selectedCategory = tappedCategory;
                          });
                          _pieChartDisplayStateKey.currentState
                              ?.setTouchedCategoryPk(tappedCategory.categoryPk);
                        } else {
                          // We are tapping a subcategoryEntry and it is not in the pie chart
                          // because showAllSubcategories is false and mainCategoryPk is not null
                          setState(() {
                            selectedCategory = tappedCategory;
                          });
                          _pieChartDisplayStateKey.currentState
                              ?.setTouchedCategoryPk(
                                  tappedCategory.mainCategoryPk);
                        }
                      }
                      widget.onSelectedCategory(selectedCategory);
                    },
                    selected: category.category.categoryPk ==
                            selectedCategory?.mainCategoryPk ||
                        selectedCategory?.categoryPk ==
                            category.category.categoryPk,
                    allSelected: selectedCategory == null,
                    showIncomeExpenseIcons: true,
                    getPercentageAfterText: (double categorySpent) {
                      return categorySpent > 0
                          ? "of-incoming".tr().toLowerCase()
                          : "of-outgoing".tr().toLowerCase();
                    },
                  ),
                );
                if (s.totalSpent != 0)
                  totalSpentPercent += category.total.abs() / s.totalSpent;
              });
              return Column(
                children: [
                  SizedBox(height: 30),
                  PieChartWrapper(
                    pieChartDisplayStateKey: _pieChartDisplayStateKey,
                    data: s.dataFilterUnassignedTransactions,
                    totalSpent: s.totalSpent,
                    setSelectedCategory: (categoryPk, category) async {
                      setState(() {
                        selectedCategory = category;
                      });
                      widget.onSelectedCategory(selectedCategory);
                    },
                  ),
                  PieChartOptions(
                    isIncomeBudget: false,
                    hasSubCategories: s.hasSubCategories,
                    selectedCategory: selectedCategory,
                    onClearSelection: () {
                      setState(() {
                        selectedCategory = null;
                      });
                      _pieChartDisplayStateKey.currentState
                          ?.setTouchedIndex(-1);
                      widget.onSelectedCategory(selectedCategory);
                    },
                    onEditSpendingGoals: null,
                    toggleAllSubCategories: toggleAllSubcategories,
                    showAllSubcategories: showAllSubcategories,
                    useHorizontalPaddingConstrained:
                        enableDoubleColumn(context) == false &&
                            widget.isAllSpending == true,
                  ),
                  LongColumn(children: categoryEntries),
                  SizedBox(height: 10),
                ],
              );
            }
            return SizedBox.shrink();
          },
        ),
      ],
    );
  }
}

class WalletDetailsLineGraph extends StatelessWidget {
  const WalletDetailsLineGraph({
    super.key,
    required this.walletPks,
    required this.followCustomPeriodCycle,
    required this.cycleSettingsExtension,
    this.searchFilters,
    this.selectedDateTimeRange,
    this.account,
  });
  // The account whose page shows the graph, in the account's own currency. Null is the primary currency.
  final TransactionWallet? account;
  final List<String>? walletPks;
  final bool followCustomPeriodCycle;
  final String cycleSettingsExtension;
  final SearchFilters? searchFilters;
  final DateTimeRange? selectedDateTimeRange;

  @override
  Widget build(BuildContext context) {
    DateTime? customPeriodStartDate = getStartDateOfSelectedCustomPeriod("",
        forcedDateTimeRange: selectedDateTimeRange);
    DateTime? customPeriodEndDate = getEndDateOfSelectedCustomPeriod("",
        forcedDateTimeRange: selectedDateTimeRange);
    return PastSpendingGraph(
      account: account,
      allTimeUpToFirstTransaction: selectedDateTimeRange == null,
      isIncome: null,
      walletPks: walletPks,
      followCustomPeriodCycle: followCustomPeriodCycle,
      cycleSettingsExtension: cycleSettingsExtension,
      forcedDateTimeRange: selectedDateTimeRange,
      // If all spending, earliestDateTime is used
      customStartDate:
          followCustomPeriodCycle == true ? customPeriodStartDate : null,
      customEndDate:
          followCustomPeriodCycle == true ? customPeriodEndDate : null,
      searchFilters: searchFilters,
      hideIfOnlyOneEntry: true,
      // extraLeftPaddingIfSmall:
      //     10, //we want this because the corner has the load more dates button
      builder: (Widget spendingGraph) {
        return Padding(
          padding: const EdgeInsetsDirectional.only(bottom: 13),
          child: Container(
            margin: EdgeInsetsDirectional.symmetric(horizontal: 13),
            decoration: BoxDecoration(
              borderRadius: BorderRadiusDirectional.all(Radius.circular(15)),
              color: getColor(context, "lightDarkAccentHeavyLight"),
              boxShadow: boxShadowCheck(boxShadowGeneral(context)),
            ),
            child: spendingGraph,
          ),
        );
      },
    );
  }
}

class AllSpendingPastSpendingGraph extends StatefulWidget {
  const AllSpendingPastSpendingGraph({
    required this.searchFilters,
    required this.onEntryTapped,
    required this.selectedDateTimeRange,
    required this.appStateSettingsNetAllSpendingTotal,
    required this.periodsLoaded,
    required this.onPeriodsLoadedChanged,
    required this.showAverageStats,
    super.key,
  });
  final SearchFilters? searchFilters;
  final Function(DateTimeRange tappedRange, int tappedRangeIndex) onEntryTapped;
  final DateTimeRange? selectedDateTimeRange;
  final bool appStateSettingsNetAllSpendingTotal;
  final int periodsLoaded;
  final ValueChanged<int> onPeriodsLoadedChanged;
  final bool showAverageStats;

  @override
  State<AllSpendingPastSpendingGraph> createState() =>
      _AllSpendingPastSpendingGraphState();
}

class _AllSpendingPastSpendingGraphState
    extends State<AllSpendingPastSpendingGraph> {
  Stream<List<TotalWithCount?>>? mergedStreamsIncome;
  Stream<List<TotalWithCount?>>? mergedStreamsExpense;
  Stream<List<TotalWithCount?>>? mergedStreamsNet;
  List<DateTimeRange> dateTimeRanges = [];
  initState() {
    Future.delayed(Duration.zero, () async {
      loadLines(widget.periodsLoaded);
    });
    super.initState();
  }

  @override
  void didUpdateWidget(covariant AllSpendingPastSpendingGraph oldWidget) {
    loadLines(widget.periodsLoaded);
    super.didUpdateWidget(oldWidget);
  }

  void loadMorePeriods() {
    widget.onPeriodsLoadedChanged(widget.periodsLoaded +
        historyPeriodsLoadStep(fullScreen: getIsFullScreen(context)));
  }

  void loadLines(int amountLoaded) async {
    dateTimeRanges = historyPeriodRanges(amountLoaded);
    List<Stream<TotalWithCount?>> watchedStreamsIncome = [];
    List<Stream<TotalWithCount?>> watchedStreamsExpense = [];
    List<Stream<TotalWithCount?>> watchedStreamsNet = [];

    for (DateTimeRange budgetRange in dateTimeRanges) {
      watchedStreamsIncome.add(
        database.watchTotalWithCountOfWallet(
          isIncome: true,
          includeBalanceCorrection: false,
          allWallets: Provider.of<AllWallets>(context, listen: false),
          attributeLinked: linkedCountsWithOriginal(),
          itemsOnCategorySide: true,
          followCustomPeriodCycle: false,
          cycleSettingsExtension: "",
          searchFilters:
              widget.searchFilters?.copyWith(dateTimeRange: budgetRange),
        ),
      );
      watchedStreamsExpense.add(
        database.watchTotalWithCountOfWallet(
          isIncome: false,
          includeBalanceCorrection: false,
          allWallets: Provider.of<AllWallets>(context, listen: false),
          attributeLinked: linkedCountsWithOriginal(),
          itemsOnCategorySide: true,
          followCustomPeriodCycle: false,
          cycleSettingsExtension: "",
          searchFilters:
              widget.searchFilters?.copyWith(dateTimeRange: budgetRange),
        ),
      );
      watchedStreamsNet.add(
        database.watchTotalWithCountOfWallet(
          isIncome: null,
          includeBalanceCorrection: true,
          allWallets: Provider.of<AllWallets>(context, listen: false),
          attributeLinked: linkedCountsWithOriginal(),
          itemsOnCategorySide: true,
          followCustomPeriodCycle: false,
          cycleSettingsExtension: "",
          searchFilters:
              widget.searchFilters?.copyWith(dateTimeRange: budgetRange),
        ),
      );
    }

    setState(() {
      mergedStreamsIncome = newestOfEach(watchedStreamsIncome);
      mergedStreamsExpense = newestOfEach(watchedStreamsExpense);
      mergedStreamsNet = newestOfEach(watchedStreamsNet);
    });
  }

  Widget buildSpendingHistorySummaryContainer({
    required int index,
    required Color containerColor,
    required DateTimeRange budgetRange,
    required double netSpending,
    required double incomeSpending,
    required double expenseSpending,
  }) {
    return FadeIn(
      duration: Duration(milliseconds: 400),
      child: Container(
        decoration: BoxDecoration(
          boxShadow: getPlatform() == PlatformOS.isIOS ||
                  appStateSettings["materialYou"]
              ? []
              : boxShadowCheck(boxShadowGeneral(context)),
        ),
        margin: getPlatform() == PlatformOS.isIOS
            ? EdgeInsetsDirectional.zero
            : EdgeInsetsDirectional.only(
                start: getHorizontalPaddingConstrained(
                      context,
                      enabled: enableDoubleColumn(context) == false,
                    ) +
                    13,
                end: getHorizontalPaddingConstrained(
                      context,
                      enabled: enableDoubleColumn(context) == false,
                    ) +
                    13,
                bottom: 10,
              ),
        child: AddTopAndBottomBorderIfIOS(
          enabled: getPlatform() == PlatformOS.isIOS,
          child: ClipRRect(
            borderRadius: BorderRadiusDirectional.circular(
                getPlatform() == PlatformOS.isIOS ? 0 : 18),
            child: Stack(
              children: [
                Tappable(
                  color: containerColor,
                  onTap: () {
                    widget.onEntryTapped(budgetRange, index);
                  },
                  child: Padding(
                    padding: EdgeInsetsDirectional.symmetric(
                        horizontal: (getPlatform() == PlatformOS.isIOS
                                ? getHorizontalPaddingConstrained(
                                    context,
                                    enabled:
                                        enableDoubleColumn(context) == false,
                                  )
                                : 0) +
                            30,
                        vertical: 15),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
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
                                      text: getPercentBetweenDates(budgetRange,
                                                  DateTime.now()) <=
                                              100
                                          ? "current-period".tr()
                                          : getWordedDateShortMore(
                                              budgetRange.start),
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
                              TextFont(
                                text: convertToMoney(
                                  Provider.of<AllWallets>(context),
                                  netSpending,
                                ),
                                fontSize: 16,
                                textAlign: TextAlign.start,
                                fontWeight: FontWeight.bold,
                                textColor:
                                    colorfulTotals()
                                        ? (netSpending == 0
                                            ? getColor(context, "black")
                                            : netSpending > 0
                                                ? getColor(
                                                    context, "incomeAmount")
                                                : getColor(
                                                    context, "expenseAmount"))
                                        : getColor(context, "black"),
                              ),
                            ],
                          ),
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            AmountWithColorAndArrow(
                              showIncomeArrow: true,
                              alwaysShowArrow: true,
                              totalSpent: expenseSpending.abs(),
                              isIncome: false,
                              fontSize: 16,
                              iconSize: 20,
                              iconWidth: 17,
                              textColor: getColor(context, "expenseAmount"),
                              bold: false,
                              countNumber: false,
                            ),
                            SizedBox(height: 3),
                            AmountWithColorAndArrow(
                              showIncomeArrow: true,
                              alwaysShowArrow: true,
                              totalSpent: incomeSpending.abs(),
                              isIncome: true,
                              fontSize: 16,
                              iconSize: 20,
                              iconWidth: 17,
                              textColor: getColor(context, "incomeAmount"),
                              bold: false,
                              countNumber: false,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                if (getPlatform() != PlatformOS.isIOS)
                  PositionedDirectional(
                    top: 0,
                    bottom: 0,
                    child: AnimatedExpanded(
                      expand: widget.selectedDateTimeRange == budgetRange,
                      axis: Axis.horizontal,
                      child: Container(
                        width: 5,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget setupStreamBuilders(
    Widget builder({
      required double totalNetBefore,
      required double totalIncomeBefore,
      required double totalExpenseBefore,
      required List<TotalWithCount?> netData,
      required List<TotalWithCount?> incomeData,
      required List<TotalWithCount?> expenseData,
    }),
  ) {
    if (mergedStreamsIncome == null && mergedStreamsExpense == null)
      return SliverToBoxAdapter(child: SizedBox.shrink());
    return TabStreamBuilder<double?>(
      stream: database.watchTotalNetBeforeStartDate(
        searchFilters: widget.searchFilters
            ?.copyWith(forceSetDateTimeRange: true, dateTimeRange: null),
        allWallets: Provider.of<AllWallets>(context, listen: true),
        startDate:
            nullIfIndexOutOfRange(dateTimeRanges, dateTimeRanges.length - 1)
                    ?.start ??
                DateTime.now(),
        isIncome: false,
      ),
      builder: (context, snapshotTotalExpenseBefore) {
        return TabStreamBuilder<double?>(
          stream: database.watchTotalNetBeforeStartDate(
            searchFilters: widget.searchFilters
                ?.copyWith(forceSetDateTimeRange: true, dateTimeRange: null),
            allWallets: Provider.of<AllWallets>(context, listen: true),
            startDate:
                nullIfIndexOutOfRange(dateTimeRanges, dateTimeRanges.length - 1)
                        ?.start ??
                    DateTime.now(),
            isIncome: true,
          ),
          builder: (context, snapshotTotalIncomeBefore) {
            double totalNetBefore = (snapshotTotalIncomeBefore.data ?? 0) +
                (snapshotTotalExpenseBefore.data ?? 0);
            double totalIncomeBefore = snapshotTotalIncomeBefore.data ?? 0;
            double totalExpenseBefore = snapshotTotalExpenseBefore.data ?? 0;
            return TabStreamBuilder<List<TotalWithCount?>>(
              stream: mergedStreamsNet,
              builder: (context, snapshotNet) {
                List<TotalWithCount?> netData = snapshotNet.data ?? [];
                return TabStreamBuilder<List<TotalWithCount?>>(
                  stream: mergedStreamsIncome,
                  builder: (context, snapshotIncome) {
                    List<TotalWithCount?> incomeData =
                        snapshotIncome.data ?? [];
                    return TabStreamBuilder<List<TotalWithCount?>>(
                      stream: mergedStreamsExpense,
                      builder: (context, snapshotExpense) {
                        List<TotalWithCount?> expenseData =
                            snapshotExpense.data ?? [];
                        if (expenseData.length <= 0 && incomeData.length <= 0)
                          return SliverToBoxAdapter(
                            child: SizedBox.shrink(),
                          );
                        return builder(
                          totalNetBefore: totalNetBefore,
                          totalIncomeBefore: totalIncomeBefore,
                          totalExpenseBefore: totalExpenseBefore,
                          netData: netData,
                          incomeData: incomeData,
                          expenseData: expenseData,
                        );
                      },
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return setupStreamBuilders((
        {required expenseData,
        required incomeData,
        required netData,
        required totalExpenseBefore,
        required totalIncomeBefore,
        required totalNetBefore}) {
      double totalOfPeriod(List<TotalWithCount?> data, int index) =>
          nullIfIndexOutOfRange(data, index)?.total ?? 0;
      List<double> netPerPeriod = [
        for (int i = 0; i < widget.periodsLoaded; i++) totalOfPeriod(netData, i)
      ];
      List<double> incomePerPeriod = [
        for (int i = 0; i < widget.periodsLoaded; i++)
          totalOfPeriod(incomeData, i)
      ];
      List<double> expensePerPeriod = [
        for (int i = 0; i < widget.periodsLoaded; i++)
          totalOfPeriod(expenseData, i)
      ];
      PeriodHistoryStats stats = computePeriodHistoryStats(
        periods: dateTimeRanges,
        netTotals: netPerPeriod,
        now: DateTime.now(),
      );
      double horizontalPadding = getHorizontalPaddingConstrained(
            context,
            enabled: enableDoubleColumn(context) == false,
          ) +
          13;

      double minimumYValue = 0.00000000001;
      List<List<FlSpot>> allSpots = [];
      if (widget.appStateSettingsNetAllSpendingTotal) {
        List<FlSpot> spots = [];
        double total = totalNetBefore;
        for (int i = netData.length - 1; i >= 0; i--) {
          double netSpending = (nullIfIndexOutOfRange(netData, i) ??
                  TotalWithCount(total: 0, count: 0))
              .total;

          total = total + netSpending;
          spots.add(FlSpot(
            netData.length - 1 - i.toDouble(),
            (total).abs() == 0 ? minimumYValue : total,
          ));
        }
        allSpots.add(spots);
      } else {
        List<FlSpot> spots = [];

        if ((expenseData.every((item) => item?.total == 0.0)) == false) {
          if (expenseData.toSet().length > 1) {
            for (int i = expenseData.length - 1; i >= 0; i--) {
              double expenseSpending = (nullIfIndexOutOfRange(expenseData, i) ??
                      TotalWithCount(total: 0, count: 0))
                  .total;

              spots.add(FlSpot(
                expenseData.length - 1 - i.toDouble(),
                expenseSpending.abs() == 0
                    ? minimumYValue
                    : expenseSpending.abs(),
              ));
            }
            allSpots.add(spots);
          }
        }

        if ((incomeData.every((item) => item?.total == 0.0)) == false) {
          spots = [];
          for (int i = incomeData.length - 1; i >= 0; i--) {
            if (incomeData[i] == null) continue;
            double incomeSpending = (nullIfIndexOutOfRange(incomeData, i) ??
                    TotalWithCount(total: 0, count: 0))
                .total;
            spots.add(FlSpot(
              incomeData.length - 1 - i.toDouble(),
              incomeSpending.abs() == 0 ? minimumYValue : incomeSpending.abs(),
            ));
          }
          allSpots.add(spots);
        }
      }

      Widget statsCard = Padding(
        padding: EdgeInsetsDirectional.only(
          start: horizontalPadding,
          end: horizontalPadding,
          top: 10,
          bottom: 6,
        ),
        child: PeriodHistoryStatsCard(
          range: loadedPeriodsRange(dateTimeRanges),
          periodsLoaded: widget.periodsLoaded,
          onPeriodsLoadedChanged: widget.onPeriodsLoadedChanged,
          stats: stats,
          showStats: widget.showAverageStats,
        ),
      );

      Widget graphAndPeriods = SliverStickyHeader(
        header: Transform.translate(
          offset: Offset(0, -1),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                color: Theme.of(context).colorScheme.background,
                child: Stack(
                    children: [
                      Padding(
                        padding: const EdgeInsetsDirectional.symmetric(
                            vertical: 7, horizontal: 0),
                        child: Padding(
                          padding: const EdgeInsetsDirectional.only(end: 5),
                          child: ClipRRect(
                            child: BudgetHistoryLineGraph(
                              forceMinYIfPositive:
                                  widget.appStateSettingsNetAllSpendingTotal
                                      ? null
                                      : 0,
                              showDateOnHover: true,
                              onTouchedIndex: (index) {},
                              color: dynamicPastel(
                                context,
                                Theme.of(context).colorScheme.primary,
                                amountLight: 0.4,
                                amountDark: 0.2,
                              ),
                              dateRanges: dateTimeRanges,
                              lineColors: allSpots.length > 1
                                  ? [
                                      getColor(context, "expenseAmount"),
                                      getColor(context, "incomeAmount"),
                                    ]
                                  : null,
                              spots: allSpots,
                              horizontalLineAt: null,
                              budget: getCustomCycleTempBudget(""),
                              extraCategorySpots: {},
                              categoriesMapped: {},
                              loadAllEvenIfZero: true,
                              setNoPastRegionsAreZero: (bool value) {},
                            ),
                          ),
                        ),
                      ),
                      LoadMorePeriodsButton(
                        key: ValueKey("history-load-more"),
                        onPressed: loadMorePeriods,
                      ),
                    ],
                  ),
              ),
              Transform.translate(
                offset: Offset(0, -1),
                child: Container(
                  height: 12,
                  foregroundDecoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        Theme.of(context).colorScheme.background,
                        Theme.of(context)
                            .colorScheme
                            .background
                            .withOpacity(0.0),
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
            Builder(builder: (context) {
              bool cumulative = widget.appStateSettingsNetAllSpendingTotal;
              List<double> netShown = cumulative
                  ? cumulativePeriodTotals(
                      netPerPeriod, totalExpenseBefore + totalIncomeBefore)
                  : netPerPeriod;
              List<double> incomeShown = cumulative
                  ? cumulativePeriodTotals(incomePerPeriod, totalIncomeBefore)
                  : incomePerPeriod;
              List<double> expenseShown = cumulative
                  ? cumulativePeriodTotals(expensePerPeriod, totalExpenseBefore)
                  : expensePerPeriod;

              return SliverList(
                delegate: SliverChildBuilderDelegate(
                  (BuildContext context, int index) {
                    DateTime datePast = getDatePastToDetermineBudgetDate(
                        index, getCustomCycleTempBudget(""));
                    DateTimeRange budgetRange =
                        getCycleDateTimeRange("", currentDate: datePast);
                    Color containerColor = getPlatform() == PlatformOS.isIOS
                        ? widget.selectedDateTimeRange == budgetRange
                            ? Theme.of(context)
                                .colorScheme
                                .secondaryContainer
                                .withOpacity(0.3)
                            : Colors.transparent
                        : getColor(context, "standardContainerColor");

                    return buildSpendingHistorySummaryContainer(
                      index: index,
                      containerColor: containerColor,
                      budgetRange: budgetRange,
                      netSpending: netShown[index],
                      incomeSpending: incomeShown[index],
                      expenseSpending: expenseShown[index],
                    );
                  },
                  childCount: widget.periodsLoaded,
                ),
              );
            }),
            SliverToBoxAdapter(
              child: Center(
                child: Padding(
                  padding: EdgeInsetsDirectional.only(
                    bottom: 45,
                    top: getPlatform() == PlatformOS.isIOS ? 10 : 0,
                  ),
                  child: LowKeyButton(
                    onTap: loadMorePeriods,
                    text: "view-more".tr(),
                  ),
                ),
              ),
            ),
          ],
        ),
      );

      return MultiSliver(children: [
        SliverToBoxAdapter(child: statsCard),
        graphAndPeriods,
      ]);
    });
  }
}

class SelectedPeriodHeaderLabel extends StatelessWidget {
  const SelectedPeriodHeaderLabel(
      {required this.color,
      required this.textColor,
      required this.text,
      required this.onTap,
      required this.iconData,
      super.key});
  final Color color;
  final Color textColor;
  final String text;
  final VoidCallback onTap;
  final IconData iconData;
  @override
  Widget build(BuildContext context) {
    return Tappable(
      color: color,
      child: Padding(
        padding: EdgeInsetsDirectional.symmetric(horizontal: 10, vertical: 5),
        child: Row(
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.all(5),
              child: Icon(
                iconData,
                size: 24,
                color: textColor,
              ),
            ),
            SizedBox(
              width: 3,
            ),
            Flexible(
              child: TextFont(
                text: text,
                fontSize: 18.5,
                textColor: textColor,
                fontWeight: FontWeight.bold,
                maxLines: 2,
              ),
            )
          ],
        ),
      ),
      borderRadius: getPlatform() == PlatformOS.isIOS ? 10 : 15,
      onTap: onTap,
    );
  }
}

class AmountSpentEntryRow extends StatelessWidget {
  const AmountSpentEntryRow({
    super.key,
    required this.openPage,
    required this.textColor,
    required this.label,
    required this.totalWithCountStream,
    this.totalWithCountStream2,
    this.hide = false,
    this.forceShow = false,
    this.extraText,
    this.absolute = true,
    this.invertSign = false,
    this.account,
  });
  // The account whose page shows the row, in the account's own currency. Null is the primary currency.
  final TransactionWallet? account;
  final Color textColor;
  final String label;
  final Widget openPage;
  final Stream<TotalWithCount?> totalWithCountStream;
  final Stream<TotalWithCount?>? totalWithCountStream2;
  final bool hide;
  final bool forceShow;
  final String? extraText;
  final bool absolute;
  final bool invertSign;

  @override
  Widget build(BuildContext context) {
    return DoubleTotalWithCountStreamBuilder(
      totalWithCountStream: totalWithCountStream,
      totalWithCountStream2: totalWithCountStream2,
      builder: (context, snapshot) {
        double totalSpent = absolute
            ? (snapshot.data?.total ?? 0).abs()
            : (snapshot.data?.total ?? 0) * (invertSign == true ? -1 : 1);
        int totalCount = snapshot.data?.count ?? 0;
        return CustomContextMenu(
          buttonItems: [
            ContextMenuButtonItem(
              type: ContextMenuButtonType.copy,
              onPressed: () {
                ContextMenuController.removeAny();
                copyAmount(
                    Provider.of<AllWallets>(context, listen: false),
                    (wallets) => label +
                    addAmountToString("", totalCount, extraText: extraText) +
                    " • " +
                    convertToMoney(
                      wallets,
                      totalSpent,
                      currencyKey: account?.currency,
                      decimals: account?.decimals,
                      finalNumber: totalSpent.abs(),
                    ));
              },
            ),
          ],
          tappableBuilder: (onLongPress) => AnimatedExpanded(
            axis: Axis.vertical,
            expand: forceShow ||
                ((totalCount > 0 || totalSpent != 0) && hide == false),
            child: OpenContainerNavigation(
              borderRadius: 0,
              openPage: openPage,
              closedColor: getColor(context, "lightDarkAccentHeavyLight"),
              button: (openContainer) {
                return Tappable(
                  color: getColor(context, "lightDarkAccentHeavyLight"),
                  borderRadius: 0,
                  child: Padding(
                    padding: const EdgeInsetsDirectional.symmetric(
                        horizontal: 20, vertical: 6),
                    child: Container(
                      child: Row(
                        mainAxisSize: MainAxisSize.max,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: LayoutBuilder(
                              builder: (context, constraints) {
                                return Row(
                                  children: [
                                    // Constrained box allows us to achieve a full width expander
                                    // Constrained box allows for text wrapping/cut-off since we set a maxWidth
                                    // We can get a layout that is more dynamic and looks like:
                                    // [-----------------------Full Width-------------------------]
                                    // [---Label----] [-------------------------------------------]
                                    // [--------------------Label--------------------] [----------]
                                    // Compared to
                                    // [-----------------------Full Width-------------------------]
                                    // [---------Expanded---------][--Flexible--]
                                    // Where expanded is limited to 50%
                                    // Can see this issue: https://stackoverflow.com/a/74310309
                                    ConstrainedBox(
                                      constraints: BoxConstraints(
                                          maxWidth: constraints.maxWidth - 10),
                                      child: TextFont(
                                        text: "",
                                        maxLines: 1,
                                        textAlign: TextAlign.start,
                                        richTextSpan: [
                                          TextSpan(
                                            text: label,
                                            style: TextStyle(
                                              fontSize: 18,
                                              color: getColor(context, "black"),
                                              fontFamily: textFontFamily(),
                                              fontFamilyFallback: ['Inter'],
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                          TextSpan(
                                            text: addAmountToString(
                                                " ", totalCount,
                                                extraText: extraText),
                                            style: TextStyle(
                                              fontSize: 15,
                                              color: getColor(
                                                  context, "textLight"),
                                              fontFamily: textFontFamily(),
                                              fontFamilyFallback: ['Inter'],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Expanded(
                                      child: Container(
                                        margin: EdgeInsetsDirectional.only(
                                            start: 10, end: 10, top: 1),
                                        height: 2,
                                        color: Theme.of(context)
                                            .colorScheme
                                            .secondaryContainer
                                            .withOpacity(0.5),
                                      ),
                                    ),
                                  ],
                                );
                              },
                            ),
                          ),
                          CountNumber(
                            lazyFirstRender: false,
                            count: totalSpent,
                            duration: Duration(milliseconds: 1000),
                            decimals: account?.decimals,
                            initialCount: 0,
                            textBuilder: (number) {
                              return TextFont(
                                textAlign: TextAlign.end,
                                text: convertToMoney(
                                  Provider.of<AllWallets>(context),
                                  number,
                                  currencyKey: account?.currency,
                                  decimals: account?.decimals,
                                  finalNumber: totalSpent.abs(),
                                ),
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                textColor: textColor,
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                  onTap: () async {
                    openContainer();
                  },
                  onLongPress: onLongPress,
                );
              },
            ),
          ),
        );
      },
    );
  }
}

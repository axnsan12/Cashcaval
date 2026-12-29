import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/settingsPage.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/pages/transactionsSearchPage.dart';
import 'package:budget/struct/calendarGrid.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/changePagesArrows.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/fab.dart';
import 'package:budget/widgets/fadeIn.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/monthSelector.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/navigationSidebar.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/scrollbarWrap.dart';
import 'package:budget/widgets/selectedTransactionsAppBar.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/sliverStickyHeaderIfTall.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntries.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/util/multiDirectionalInfiniteScroll.dart';
import 'package:budget/widgets/util/sliverPinnedOverlapInjector.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:sliver_tools/sliver_tools.dart';

/// The height of one row of the Calendar grid.
const double calendarCellHeight = 64;

/// Returns the horizontal padding of the Calendar's weekday header and grid.
/// It matches the padding of the cash flow banner.
double calendarHorizontalPadding(BuildContext context) =>
    getHorizontalPaddingConstrained(context) + 13;

/// Opens Add Transaction dated on [day] at the current time.
void openAddTransactionOnDay(BuildContext context, DateTime day) {
  DateTime now = DateTime.now();
  pushRoute(
    context,
    AddTransactionPage(
      selectedDate:
          DateTime(day.year, day.month, day.day, now.hour, now.minute),
      routesToPopAfterDelete: RoutesToPopAfterDelete.None,
    ),
  );
}

/// Shows a grid of days per month with their totals, and the transactions of
/// the selected day under it.
class CalendarPage extends StatefulWidget {
  const CalendarPage({super.key});

  @override
  State<CalendarPage> createState() => CalendarPageState();
}

class CalendarPageState extends State<CalendarPage> {
  final String pageId = "Calendar";
  final ScrollController _scrollController = ScrollController();
  final PageController _pageController = PageController(initialPage: 1000000);
  final GlobalKey<MonthSelectorState> monthSelectorStateKey = GlobalKey();
  SearchFilters searchFilters = SearchFilters();
  DateTime selectedDay = DateTime.now().justDay();

  @override
  void initState() {
    super.initState();
    searchFilters.loadFilterString(
      appStateSettings["calendarPageSetFiltersString"],
      skipDateTimeRange: true,
      skipSearchQuery: true,
    );
  }

  @override
  void dispose() {
    // PageFramework disposes _scrollController.
    _pageController.dispose();
    super.dispose();
  }

  Future<void> selectFilters(BuildContext context) async {
    await openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "filters".tr(),
        hasPadding: false,
        child: TransactionFiltersSelection(
          setSearchFilters: setSearchFilters,
          searchFilters: searchFilters,
          clearSearchFilters: clearSearchFilters,
        ),
      ),
    );
    Future.delayed(Duration(milliseconds: 250), () {
      updateSettings(
        "calendarPageSetFiltersString",
        searchFilters.getFilterString(),
        updateGlobalState: false,
      );
      if (mounted) setState(() {});
    });
  }

  void setSearchFilters(SearchFilters searchFilters) {
    this.searchFilters = searchFilters;
  }

  void clearSearchFilters() {
    searchFilters.clearSearchFilters();
    updateSettings("calendarPageSetFiltersString", null,
        updateGlobalState: false);
    setState(() {});
  }

  Future<void> openPageSettings(BuildContext context) async {
    await openBottomSheet(
      context,
      PopupFramework(
        title: "calendar".tr(),
        hasPadding: false,
        child: CalendarSettingsSheet(),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> openMonthlySummarySetting(BuildContext context) async {
    await openBottomSheet(
      context,
      PopupFramework(
        hasPadding: false,
        child: CalendarMonthlySummarySetting(),
      ),
    );
    if (mounted) setState(() {});
  }

  void selectDay(DateTime day) {
    setState(() {
      selectedDay = day.justDay();
    });
  }

  void changePage(int difference) {
    _pageController.animateToPage(
      (_pageController.page ?? _pageController.initialPage).round() +
          difference,
      duration: Duration(milliseconds: 1000),
      curve: Curves.easeInOutCubicEmphasized,
    );
  }

  DateTime monthOfPage(int index) {
    return DateTime.now()
        .firstDayOfMonth()
        .justDay(monthOffset: index - _pageController.initialPage);
  }

  @override
  Widget build(BuildContext context) {
    // Back first clears a selection of transactions, then leaves the page.
    return ValueListenableBuilder<Map<String, List<String>>>(
      valueListenable: globalSelectedID,
      builder: (context, selected, child) {
        return PopScope(
          canPop: (selected[pageId] ?? []).isEmpty,
          onPopInvokedWithResult: (bool didPop, Object? result) {
            if (didPop) return;
            globalSelectedID.value = {...globalSelectedID.value, pageId: []};
          },
          child: child!,
        );
      },
      child: PageFramework(
        title: "calendar".tr(),
        listID: pageId,
        scrollController: _scrollController,
        selectedTransactionsAppBar: SelectedTransactionsAppBar(pageID: pageId),
        scrollbar: false,
        floatingActionButton: AnimateFABDelayed(
          fab: AddFAB(
            tooltip: "add-transaction".tr(),
            openPage: AddTransactionPage(
              routesToPopAfterDelete: RoutesToPopAfterDelete.None,
            ),
          ),
        ),
        actions: [
          IconButton(
            padding: EdgeInsetsDirectional.all(15),
            tooltip: "search-transactions".tr(),
            onPressed: () {
              pushRoute(context, TransactionsSearchPage());
            },
            icon: Icon(
              appStateSettings["outlinedIcons"]
                  ? Icons.search_outlined
                  : Icons.search_rounded,
            ),
          ),
          CustomPopupMenuButton(
            showButtons: false,
            keepOutFirst: false,
            items: [
              DropdownItemMenu(
                id: "filters",
                label: "filters".tr(),
                icon: appStateSettings["outlinedIcons"]
                    ? Icons.filter_alt_outlined
                    : Icons.filter_alt_rounded,
                selected: searchFilters.isClear() == false,
                action: () {
                  selectFilters(context);
                },
              ),
              DropdownItemMenu(
                id: "settings",
                label: "settings".tr(),
                icon: appStateSettings["outlinedIcons"]
                    ? Icons.settings_outlined
                    : Icons.settings_rounded,
                action: () {
                  openPageSettings(context);
                },
              ),
            ],
          ),
        ],
        customScrollViewBuilder: (_, scrollPhysics, sliverAppBar) {
          return ValueListenableBuilder(
            valueListenable: cancelParentScroll,
            builder: (context, value, widget) {
              return NestedScrollView(
                controller: _scrollController,
                physics: value ? NeverScrollableScrollPhysics() : scrollPhysics,
                headerSliverBuilder:
                    (BuildContext contextHeader, bool innerBoxIsScrolled) {
                  return <Widget>[
                    SliverOverlapAbsorber(
                      handle: NestedScrollView.sliverOverlapAbsorberHandleFor(
                          contextHeader),
                      sliver: MultiSliver(
                        children: [
                          sliverAppBar,
                          SliverStickyHeaderIfTall(
                            child: MonthSelector(
                              key: monthSelectorStateKey,
                              setSelectedDateStart:
                                  (DateTime currentDateTime, int index) {
                                if (((_pageController.page ?? 0) -
                                            index -
                                            _pageController.initialPage)
                                        .abs() ==
                                    1) {
                                  _pageController.animateToPage(
                                    _pageController.initialPage + index,
                                    duration: Duration(milliseconds: 1000),
                                    curve: Curves.easeInOutCubicEmphasized,
                                  );
                                } else {
                                  _pageController.jumpToPage(
                                    _pageController.initialPage + index,
                                  );
                                }
                              },
                            ),
                          ),
                          SliverToBoxAdapter(child: SizedBox(height: 5)),
                          SliverToBoxAdapter(
                            child: AppliedFilterChips(
                              searchFilters: searchFilters,
                              openFiltersSelection: () {
                                selectFilters(context);
                              },
                              clearSearchFilters: clearSearchFilters,
                              padding:
                                  EdgeInsetsDirectional.symmetric(vertical: 5),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ];
                },
                body: ChangePagesArrows(
                  onArrowLeft: () => changePage(-1),
                  onArrowRight: () => changePage(1),
                  child: Builder(
                    builder: (contextPageView) {
                      return PageView.builder(
                        controller: _pageController,
                        onPageChanged: (int index) {
                          final int pageOffset =
                              index - _pageController.initialPage;
                          monthSelectorStateKey.currentState
                              ?.setSelectedDateStart(
                                  monthOfPage(index), pageOffset);
                          double middle = -(MediaQuery.sizeOf(context).width -
                                      getWidthNavigationSidebar(context)) /
                                  2 +
                              100 / 2;
                          monthSelectorStateKey.currentState
                              ?.scrollTo(middle + (pageOffset - 1) * 100 + 100);
                        },
                        itemBuilder: (BuildContext context, int index) {
                          DateTime month = monthOfPage(index);
                          bool selectedInMonth =
                              selectedDay.year == month.year &&
                                  selectedDay.month == month.month;
                          return ScrollbarWrap(
                            child: CustomScrollView(
                              slivers: [
                                SliverPinnedOverlapInjector(
                                  handle: NestedScrollView
                                      .sliverOverlapAbsorberHandleFor(
                                          contextPageView),
                                ),
                                SliverToBoxAdapter(
                                  child: CalendarMonth(
                                    month: month,
                                    searchFilters: searchFilters,
                                    selectedDay:
                                        selectedInMonth ? selectedDay : null,
                                    onSelectDay: selectDay,
                                    onAddOnDay: (DateTime day) {
                                      openAddTransactionOnDay(context, day);
                                    },
                                    onLongPressSummary: () {
                                      openMonthlySummarySetting(context);
                                    },
                                  ),
                                ),
                                if (selectedInMonth)
                                  TransactionEntries(
                                    selectedDay,
                                    selectedDay,
                                    key: ValueKey(selectedDay),
                                    searchFilters: searchFilters,
                                    listID: pageId,
                                    renderType:
                                        appStateSettings["appAnimations"] !=
                                                AppAnimations.all.index
                                            ? TransactionEntriesRenderType
                                                .sliversNotSticky
                                            : TransactionEntriesRenderType
                                                .implicitlyAnimatedSlivers,
                                    showNoResults: false,
                                    enableFutureTransactionsCollapse: false,
                                  ),
                                SliverToBoxAdapter(
                                  // Ends above the action button.
                                  child: PageBottomPadding(space: 90),
                                ),
                              ],
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// Draws one month of the Calendar: the cash flow banner, the weekday header
/// and the grid, all following [searchFilters].
class CalendarMonth extends StatefulWidget {
  const CalendarMonth({
    required this.month,
    required this.searchFilters,
    required this.selectedDay,
    required this.onSelectDay,
    required this.onAddOnDay,
    this.onLongPressSummary,
    super.key,
  });

  /// Any day of the month to draw.
  final DateTime month;
  final SearchFilters searchFilters;

  /// The selected day, or null when it lies in another month.
  final DateTime? selectedDay;
  final ValueChanged<DateTime> onSelectDay;
  final ValueChanged<DateTime> onAddOnDay;
  final VoidCallback? onLongPressSummary;

  @override
  State<CalendarMonth> createState() => _CalendarMonthState();
}

class _CalendarMonthState extends State<CalendarMonth> {
  String? streamsKey;
  late Stream<Map<DateTime, CalendarDayTotal>> dayTotals;
  late Stream<double?> netBefore;

  DateTime get start => DateTime(widget.month.year, widget.month.month);
  DateTime get end => DateTime(widget.month.year, widget.month.month + 1, 0);

  // Builds the streams again only when the month, the filters, the accounts
  // or the need for the running total change, so a rebuild keeps the data.
  void updateStreams(AllWallets allWallets, bool needsNetBefore) {
    String key = [
      start.toString(),
      widget.searchFilters.getFilterString(),
      identityHashCode(allWallets),
      needsNetBefore,
    ].join("|");
    if (key == streamsKey) return;
    streamsKey = key;
    dayTotals = database.watchCalendarDayTotals(
      allWallets: allWallets,
      start: start,
      end: end,
      searchFilters: widget.searchFilters,
    );
    netBefore = needsNetBefore
        ? database.watchTotalNetBeforeStartDateTransactionCategoryWithDay(
            allWallets: allWallets,
            end: start.subtract(Duration(seconds: 1)),
            searchFilters: widget.searchFilters,
            budgetTransactionFilters: null,
            memberTransactionFilters: null,
          )
        : Stream<double?>.value(null);
  }

  @override
  Widget build(BuildContext context) {
    AllWallets allWallets = Provider.of<AllWallets>(context);
    CalendarDayTotalType dayTotalType =
        calendarDayTotalTypeOf(appStateSettings);
    updateStreams(allWallets, dayTotalType == CalendarDayTotalType.netTotal);
    int firstWeekday = calendarFirstWeekday(appStateSettings["firstDayOfWeek"],
        MaterialLocalizations.of(context).firstDayOfWeekIndex);
    return StreamBuilder<double?>(
      stream: netBefore,
      builder: (context, netBeforeSnapshot) {
        return StreamBuilder<Map<DateTime, CalendarDayTotal>>(
          stream: dayTotals,
          builder: (context, snapshot) {
            Map<DateTime, CalendarDayTotal> days = snapshot.data ?? {};
            CalendarMonthTotals totals = calendarMonthTotals(days.values);
            return Column(
              children: [
                TransactionsEntriesSpendingSummary(
                  show: showCalendarMonthlySummary(appStateSettings),
                  netSpending: totals.net,
                  income: totals.income,
                  expense: totals.expense,
                  dateTimeRange: DateTimeRange(start: start, end: end),
                  onLongPress: widget.onLongPressSummary,
                ),
                SizedBox(height: 8),
                CalendarWeekdayHeader(firstWeekday: firstWeekday),
                CalendarGrid(
                  month: start,
                  firstWeekday: firstWeekday,
                  days: days,
                  runningNet: dayTotalType == CalendarDayTotalType.netTotal
                      ? calendarRunningNet(
                          start, days, netBeforeSnapshot.data ?? 0)
                      : null,
                  dayTotalType: dayTotalType,
                  today: DateTime.now().justDay(),
                  selectedDay: widget.selectedDay,
                  onSelectDay: widget.onSelectDay,
                  onAddOnDay: widget.onAddOnDay,
                ),
                SizedBox(height: 10),
              ],
            );
          },
        );
      },
    );
  }
}

/// Shows the short weekday names in the order of the grid's columns.
class CalendarWeekdayHeader extends StatelessWidget {
  const CalendarWeekdayHeader({required this.firstWeekday, super.key});

  /// The weekday of the first column, 0 for Sunday to 6 for Saturday.
  final int firstWeekday;

  @override
  Widget build(BuildContext context) {
    String? locale = navigatorKey.currentContext?.locale.toString();
    return Padding(
      padding: EdgeInsetsDirectional.symmetric(
          horizontal: calendarHorizontalPadding(context)),
      child: Row(
        children: [
          for (int weekday in calendarWeekdayColumns(firstWeekday))
            Expanded(
              child: TextFont(
                // January 7, 2024 is a Sunday.
                text:
                    DateFormat.E(locale).format(DateTime(2024, 1, 7 + weekday)),
                fontSize: 14,
                fontWeight: FontWeight.bold,
                textAlign: TextAlign.center,
                textColor: getColor(context, "textLight"),
                maxLines: 1,
              ),
            ),
        ],
      ),
    );
  }
}

/// Draws the days of [month] in seven columns inside a rounded box. The
/// outline of [selectedDay] and its + badge sit in a layer above the cells,
/// so the badge can overlap the neighbouring cells.
class CalendarGrid extends StatelessWidget {
  const CalendarGrid({
    required this.month,
    required this.firstWeekday,
    required this.days,
    required this.dayTotalType,
    required this.today,
    required this.onSelectDay,
    required this.onAddOnDay,
    this.runningNet,
    this.selectedDay,
    super.key,
  });

  final DateTime month;

  /// The weekday of the first column, 0 for Sunday to 6 for Saturday.
  final int firstWeekday;

  /// The totals of the days with transactions.
  final Map<DateTime, CalendarDayTotal> days;

  /// The running total of each day; only Net Total reads it.
  final Map<DateTime, double>? runningNet;
  final CalendarDayTotalType dayTotalType;
  final DateTime today;
  final DateTime? selectedDay;
  final ValueChanged<DateTime> onSelectDay;
  final ValueChanged<DateTime> onAddOnDay;

  static const double badgeSize = 18;
  static const double badgeTapSize = 34;
  static const double borderRadius = 14;

  /// The space above the grid that keeps the badge of the first row inside
  /// the area that receives taps.
  static const double topMargin = badgeSize / 2 + 2;

  @override
  Widget build(BuildContext context) {
    List<DateTime?> cells = calendarMonthCells(month, firstWeekday);
    int rows = cells.length ~/ 7;
    double maxSpent = calendarMaxSpent(days.values);
    double padding = calendarHorizontalPadding(context);
    Color lineColor = getColor(context, "dividerColor");
    int selectedIndex = selectedDay == null ? -1 : cells.indexOf(selectedDay);
    bool showBadge = selectedIndex != -1 && selectedDay != today;

    return LayoutBuilder(builder: (context, constraints) {
      double gridWidth = constraints.maxWidth - padding * 2;
      double cellWidth = gridWidth / 7;
      double gridHeight = rows * calendarCellHeight;
      int selectedRow = selectedIndex ~/ 7;
      int selectedColumn = selectedIndex % 7;

      List<Widget> rowWidgets = [];
      for (int row = 0; row < rows; row++) {
        rowWidgets.add(Row(
          children: [
            for (int column = 0; column < 7; column++)
              Expanded(
                // The lines draw over the cell, so they take no space from it.
                child: Container(
                  foregroundDecoration: BoxDecoration(
                    border: BorderDirectional(
                      end: column < 6
                          ? BorderSide(color: lineColor)
                          : BorderSide.none,
                      bottom: row < rows - 1
                          ? BorderSide(color: lineColor)
                          : BorderSide.none,
                    ),
                  ),
                  child: buildCell(context, cells[row * 7 + column], maxSpent),
                ),
              ),
          ],
        ));
      }

      return SizedBox(
        width: constraints.maxWidth,
        height: gridHeight + topMargin,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            PositionedDirectional(
              start: padding,
              top: topMargin,
              width: gridWidth,
              height: gridHeight,
              child: Container(
                foregroundDecoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(borderRadius),
                  border: Border.all(color: lineColor),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(borderRadius),
                  child: Column(children: rowWidgets),
                ),
              ),
            ),
            if (selectedIndex != -1)
              PositionedDirectional(
                start: padding + selectedColumn * cellWidth,
                top: topMargin + selectedRow * calendarCellHeight,
                width: cellWidth,
                height: calendarCellHeight,
                child: IgnorePointer(
                  child: Container(
                    key: const ValueKey("calendar-selection"),
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: Theme.of(context).colorScheme.primary,
                        width: 2,
                      ),
                    ),
                  ),
                ),
              ),
            if (showBadge)
              PositionedDirectional(
                start: padding +
                    (selectedColumn + 1) * cellWidth -
                    badgeTapSize / 2,
                top: topMargin +
                    selectedRow * calendarCellHeight -
                    badgeTapSize / 2,
                width: badgeTapSize,
                height: badgeTapSize,
                child: CalendarAddBadge(
                  onTap: () => onAddOnDay(selectedDay!),
                ),
              ),
          ],
        ),
      );
    });
  }

  Widget buildCell(BuildContext context, DateTime? day, double maxSpent) {
    if (day == null) return SizedBox(height: calendarCellHeight);
    CalendarDayTotal? total = days[day];
    return CalendarDayCell(
      key: ValueKey(day),
      day: day,
      total: total,
      amounts: calendarCellAmounts(dayTotalType, total, runningNet?[day]),
      tintOpacity: calendarTintOpacity(total?.spent ?? 0, maxSpent),
      isToday: day == today,
      onTap: () => onSelectDay(day),
    );
  }
}

/// One day of the Calendar grid: the number, a dot when the day has
/// transactions, and its amount lines.
class CalendarDayCell extends StatelessWidget {
  const CalendarDayCell({
    required this.day,
    required this.total,
    required this.amounts,
    required this.tintOpacity,
    required this.isToday,
    required this.onTap,
    super.key,
  });

  final DateTime day;
  final CalendarDayTotal? total;
  final List<CalendarAmountLine> amounts;

  /// The opacity of the expense colour behind the cell.
  final double tintOpacity;
  final bool isToday;
  final VoidCallback onTap;

  Color amountColor(BuildContext context, double amount) {
    if (amount.round() == 0) return getColor(context, "textInactive");
    return amount < 0
        ? getColor(context, "expenseAmount")
        : getColor(context, "incomeAmount");
  }

  Color dotColor(BuildContext context) {
    double dayTotal = total?.total ?? 0;
    if (dayTotal < 0) return getColor(context, "expenseAmount");
    if (dayTotal > 0) return getColor(context, "incomeAmount");
    return getColor(context, "textInactive");
  }

  @override
  Widget build(BuildContext context) {
    AllWallets allWallets = Provider.of<AllWallets>(context);
    bool hasTransactions = (total?.count ?? 0) > 0;
    ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Tappable(
      color: tintOpacity > 0
          ? getColor(context, "expenseAmount").withValues(alpha: tintOpacity)
          : Colors.transparent,
      onTap: onTap,
      child: SizedBox(
        height: calendarCellHeight,
        child: Padding(
          padding:
              const EdgeInsetsDirectional.symmetric(horizontal: 2, vertical: 5),
          child: Column(
            children: [
              Container(
                width: 28,
                height: 28,
                alignment: Alignment.center,
                decoration: isToday
                    ? BoxDecoration(
                        shape: BoxShape.circle,
                        color: colorScheme.secondaryContainer,
                      )
                    : null,
                child: TextFont(
                  text: day.day.toString(),
                  fontSize: 16,
                  fontWeight: isToday ? FontWeight.bold : FontWeight.normal,
                  textColor: isToday
                      ? colorScheme.onSecondaryContainer
                      : getColor(context, "black"),
                  maxLines: 1,
                ),
              ),
              SizedBox(
                height: 8,
                child: hasTransactions
                    ? Center(
                        child: Container(
                          key: const ValueKey("calendar-day-dot"),
                          width: 5,
                          height: 5,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: dotColor(context),
                          ),
                        ),
                      )
                    : null,
              ),
              Expanded(
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (CalendarAmountLine line in amounts)
                          TextFont(
                            text: convertToMoney(
                              allWallets,
                              line.signed ? line.amount : line.amount.abs(),
                              decimals: 0,
                            ),
                            fontSize: amounts.length > 1 ? 11 : 12.5,
                            textColor: amountColor(context, line.amount),
                            maxLines: 1,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The round + badge on the selected day. A tap adds a transaction on that
/// day.
class CalendarAddBadge extends StatelessWidget {
  const CalendarAddBadge({required this.onTap, super.key});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: "add-transaction".tr(),
      child: Tappable(
        color: Colors.transparent,
        borderRadius: CalendarGrid.badgeTapSize / 2,
        onTap: onTap,
        child: Center(
          child: Container(
            width: CalendarGrid.badgeSize,
            height: CalendarGrid.badgeSize,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: colorScheme.primary,
            ),
            child: Icon(
              appStateSettings["outlinedIcons"]
                  ? Icons.add_outlined
                  : Icons.add_rounded,
              size: 14,
              color: colorScheme.onPrimary,
            ),
          ),
        ),
      ),
    );
  }
}

/// The settings of the Calendar page, opened from its ⋮ menu.
class CalendarSettingsSheet extends StatelessWidget {
  const CalendarSettingsSheet({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FirstDayOfWeekSetting(updateHomePage: true),
        CalendarDayTotalSetting(),
        CalendarMonthlySummarySetting(),
      ],
    );
  }
}

/// Picks the amounts each Calendar cell shows (`calendarDayTotalType`).
class CalendarDayTotalSetting extends StatelessWidget {
  const CalendarDayTotalSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainerDropdown(
      title: "calendar-day-amount".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.insert_chart_outlined
          : Icons.insert_chart_rounded,
      initial: calendarDayTotalTypeOf(appStateSettings).index.toString(),
      items: [
        for (CalendarDayTotalType type in CalendarDayTotalType.values)
          type.index.toString()
      ],
      onChanged: (String value) {
        updateSettings("calendarDayTotalType", int.parse(value),
            updateGlobalState: false);
      },
      getLabel: (String value) {
        switch (CalendarDayTotalType.values[int.parse(value)]) {
          case CalendarDayTotalType.hide:
            return "hide".tr();
          case CalendarDayTotalType.dayTotal:
            return "day-total".tr();
          case CalendarDayTotalType.incomeAndExpenses:
            return "income-and-expenses".tr();
          case CalendarDayTotalType.netTotal:
            return "net-total".tr();
        }
      },
    );
  }
}

/// Shows or hides the Calendar's cash flow banner
/// (`calendarMonthlySpendingSummary`).
class CalendarMonthlySummarySetting extends StatelessWidget {
  const CalendarMonthlySummarySetting({super.key});

  @override
  Widget build(BuildContext context) {
    String cashFlow = calendarMonthlySummaryCashFlow.toString();
    String hidden = calendarMonthlySummaryHidden.toString();
    return SettingsContainerDropdown(
      title: "monthly-totals".tr(),
      description: "calendar-monthly-totals-description".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.balance_outlined
          : Icons.balance_rounded,
      initial: showCalendarMonthlySummary(appStateSettings) ? cashFlow : hidden,
      items: [cashFlow, hidden],
      onChanged: (String value) {
        updateSettings("calendarMonthlySpendingSummary", int.parse(value),
            updateGlobalState: false);
      },
      getLabel: (String value) =>
          value == hidden ? "hide".tr() : "cash-flow".tr(),
    );
  }
}

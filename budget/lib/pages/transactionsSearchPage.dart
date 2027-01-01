import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionLinks.dart' show wholeCompositeKey;
import 'package:budget/widgets/fab.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/widgets/fadeIn.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/selectedTransactionsAppBar.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntries.dart';
import 'package:budget/widgets/transactionEntry/futureRows.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/util/debouncer.dart';
import 'package:budget/widgets/util/longColumn.dart';
import 'package:budget/widgets/util/scrollToRow.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:budget/colors.dart';
import 'package:budget/widgets/framework/popupFramework.dart';

int roundToNearestNextFifthYear(int year) {
  return (((year + 5) / 5).ceil()) * 5;
}

// A transaction that the search page opens at.
class SearchPageTarget {
  const SearchPageTarget({
    required this.date,
    required this.transactionPks,
    required this.newerRows,
    this.compositePk,
  });

  final DateTime date;
  // The transaction, or the items of a composite, which the list shows as one row.
  final List<String> transactionPks;
  // How many transactions the page's filters list on its day and after it.
  final int newerRows;
  // The composite that the transactions are the items of.
  final String? compositePk;

  // What flashes: the header of a composite, or the row of a transaction.
  String get flashKey => compositePk == null ? transactionPks.first : wholeCompositeKey(compositePk!);
}

class TransactionsSearchPage extends StatefulWidget {
  const TransactionsSearchPage(
      {this.initialFilters, this.initialSearchQuery, this.scrollTo, Key? key})
      : super(key: key);

  final SearchFilters? initialFilters;
  // Text to search for when the page opens, from an app link.
  final String? initialSearchQuery;
  // The row the page opens at and highlights. Without it, the page opens at the newest row with the
  // keyboard up.
  final SearchPageTarget? scrollTo;

  @override
  State<TransactionsSearchPage> createState() => TransactionsSearchPageState();
}

class TransactionsSearchPageState extends State<TransactionsSearchPage>
    with TickerProviderStateMixin {
  void refreshState() {
    setState(() {});
  }

  late AnimationController _animationControllerSearch;
  final _debouncer = Debouncer(milliseconds: 500);
  late SearchFilters searchFilters;
  TextEditingController searchInputController = new TextEditingController();
  // PageFramework disposes it.
  final ScrollController _scrollController = ScrollController();
  late final DaysAbove? _daysAbove =
      widget.scrollTo == null ? null : DaysAbove(widget.scrollTo!.date);

  // Scrolls to the row the page opens at, then flashes it.
  Future<void> _goToTarget(SearchPageTarget target) async {
    bool found = await scrollToRow(
      page: context,
      controller: _scrollController,
      date: target.date,
      isRow: (key) =>
          key is ValueKey<String> && target.transactionPks.contains(key.value),
      daysAbove: _daysAbove,
    );
    if (found && mounted) flashTransaction(target.flashKey, flashCount: 3);
  }

  @override
  void initState() {
    searchFilters = widget.initialFilters != null
        ? widget.initialFilters!
        : SearchFilters();
    if (widget.initialFilters == null) {
      searchFilters.loadFilterString(
        appStateSettings["searchTransactionsSetFiltersString"],
        skipDateTimeRange: false,
        skipSearchQuery: true,
      );
    }
    String query = widget.initialSearchQuery?.trim() ?? "";
    if (query != "") {
      searchFilters.searchQuery = query;
      searchInputController.text = query;
    }

    _animationControllerSearch = AnimationController(vsync: this, value: 1);
    super.initState();
    if (widget.scrollTo != null) _goToTarget(widget.scrollTo!);
  }

  @override
  void dispose() {
    searchInputController.dispose();
    _daysAbove?.dispose();
    super.dispose();
  }

  _scrollListener(position) {
    double percent = position / (MediaQuery.paddingOf(context).top + 65 + 50);
    if (percent >= 0 && percent <= 1) {
      _animationControllerSearch.value = 1 - percent;
    }
  }

  // Whether the page looks for a title. It may be the title of a future row.
  bool get searchesTitle =>
      (searchFilters.searchQuery ?? "").trim() != "" ||
      (searchFilters.titleContains ?? "").trim() != "";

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
        "searchTransactionsSetFiltersString",
        searchFilters.getFilterString(),
        updateGlobalState: false,
      );
      setState(() {});
    });
  }

  void setSearchFilters(SearchFilters searchFilters) {
    this.searchFilters = searchFilters;
  }

  void clearSearchFilters() {
    // Don't change the DateTime selected, as its handles separately
    DateTimeRange? dateTimeRange = searchFilters.dateTimeRange;
    // Only clear the search query if there are special filters
    // identified within the search query
    String? savedSearchQuery;
    ParsedDateTimeQuery? parsedDateTimeQuery = searchFilters.searchQuery == null
        ? null
        : parseSearchQueryForDateTimeText(searchFilters.searchQuery ?? "");
    (double, double)? bounds = searchFilters.searchQuery == null
        ? null
        : parseSearchQueryForAmountText(searchFilters.searchQuery ?? "");
    if (parsedDateTimeQuery != null || bounds != null) {
      savedSearchQuery = null;
      setTextInput(searchInputController, "");
    } else {
      savedSearchQuery = searchFilters.searchQuery;
    }
    searchFilters.clearSearchFilters();
    searchFilters.dateTimeRange = dateTimeRange;
    searchFilters.searchQuery = savedSearchQuery;
    updateSettings("searchTransactionsSetFiltersString", null,
        updateGlobalState: false);
    setState(() {});
  }

  Future<void> selectDateRange(BuildContext context) async {
    final DateTimeRangeOrAllTime? picked = await showCustomDateRangePicker(
      context,
      DateTimeRangeOrAllTime(
        allTime: searchFilters.dateTimeRange == null,
        dateTimeRange: searchFilters.dateTimeRange,
      ),
      initialEntryMode: DatePickerEntryMode.input,
      allTimeButton: true,
    );
    if (picked != null) {
      if (searchFilters.dateTimeRange != picked.dateTimeRange)
        Future.delayed(Duration(milliseconds: 175), () {
          setState(() {
            searchFilters.dateTimeRange = picked.dateTimeRange;
          });
          updateSettings(
            "searchTransactionsSetFiltersString",
            searchFilters.getFilterString(),
            updateGlobalState: false,
          );
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    return WillPopScope(
      onWillPop: () async {
        if ((globalSelectedID.value["TransactionsSearch"] ?? []).length > 0) {
          globalSelectedID.value["TransactionsSearch"] = [];
          globalSelectedID.notifyListeners();
          return false;
        } else {
          return true;
        }
      },
      child: PageFramework(
        scrollToTopButton: true,
        scrollToBottomButton: true,
        listID: "TransactionsSearch",
        scrollController: _scrollController,
        dragDownToDismiss: true,
        onScroll: _scrollListener,
        title: "search".tr(),
        floatingActionButton: AnimateFABDelayed(
          fab: AddFAB(
            tooltip: "add-transaction".tr(),
            openPage: AddTransactionPage(
              routesToPopAfterDelete: RoutesToPopAfterDelete.None,
            ),
          ),
        ),
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsetsDirectional.symmetric(
                  horizontal: getHorizontalPaddingConstrained(context)),
              child: AnimatedBuilder(
                animation: _animationControllerSearch,
                builder: (_, child) {
                  return Transform.translate(
                    offset: Offset(
                        0, 6.5 - 6.5 * (_animationControllerSearch.value)),
                    child: child,
                  );
                },
                child: Row(
                  children: [
                    SizedBox(width: 20),
                    Expanded(
                      child: TextInput(
                        controller: searchInputController,
                        autoFocus: widget.scrollTo == null,
                        labelText: "search-placeholder".tr(),
                        icon: appStateSettings["outlinedIcons"]
                            ? Icons.search_outlined
                            : Icons.search_rounded,
                        onSubmitted: (value) {
                          setState(() {
                            searchFilters.searchQuery = value;
                          });
                        },
                        onChanged: (value) {
                          _debouncer.run(() {
                            if (searchFilters.searchQuery != value)
                              setState(() {
                                searchFilters.searchQuery = value;
                              });
                          });
                        },
                        padding: EdgeInsetsDirectional.all(0),
                      ),
                    ),
                    SizedBox(width: 7),
                    Builder(builder: (context) {
                      // Wrap in a builder to prevent entire page from reloading with popup
                      return AnimatedSwitcher(
                        duration: Duration(milliseconds: 500),
                        child: ButtonIcon(
                          key: ValueKey(
                            (searchFilters.dateTimeRange == null).toString(),
                          ),
                          color: searchFilters.dateTimeRange == null
                              ? null
                              : Theme.of(context).colorScheme.tertiaryContainer,
                          iconColor: searchFilters.dateTimeRange == null
                              ? null
                              : Theme.of(context)
                                  .colorScheme
                                  .onTertiaryContainer,
                          onTap: () {
                            selectDateRange(context);
                          },
                          icon: appStateSettings["outlinedIcons"]
                              ? Icons.calendar_month_outlined
                              : Icons.calendar_month_rounded,
                        ),
                      );
                    }),
                    SizedBox(width: 7),
                    AnimatedSwitcher(
                      duration: Duration(milliseconds: 500),
                      child: ButtonIcon(
                        key: ValueKey(
                          searchFilters.isClear(
                            ignoreDateTimeRange: true,
                            ignoreSearchQuery: true,
                          ),
                        ),
                        color: searchFilters.isClear(
                          ignoreDateTimeRange: true,
                          ignoreSearchQuery: true,
                        )
                            ? null
                            : Theme.of(context).colorScheme.tertiaryContainer,
                        iconColor: searchFilters.isClear(
                          ignoreDateTimeRange: true,
                          ignoreSearchQuery: true,
                        )
                            ? null
                            : Theme.of(context).colorScheme.onTertiaryContainer,
                        onTap: () {
                          selectFilters(context);
                        },
                        icon: appStateSettings["outlinedIcons"]
                            ? Icons.filter_alt_outlined
                            : Icons.filter_alt_rounded,
                      ),
                    ),
                    SizedBox(width: 20),
                  ],
                ),
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: SizedBox(height: 13),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsetsDirectional.symmetric(
                  horizontal: getHorizontalPaddingConstrained(context)),
              child: AppliedFilterChips(
                searchFilters: searchFilters,
                openFiltersSelection: () {
                  selectFilters(context);
                },
                clearSearchFilters: clearSearchFilters,
                //openSelectDate: () => selectDateRange(context),
              ),
            ),
          ),
          Builder(builder: (context) {
            Widget dateRangeWidget = Tappable(
              borderRadius: 10,
              onTap: () {
                selectDateRange(context);
              },
              color: Colors.transparent,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(
                  start: 10,
                  end: 10,
                  top: 10,
                  bottom: 8,
                ),
                child: TextFont(
                  text: searchFilters.dateTimeRange == null
                      ? "all-time".tr()
                      : getWordedDateShortMore(
                              searchFilters.dateTimeRange?.start ??
                                  DateTime.now(),
                              includeYear: true) +
                          " – " +
                          getWordedDateShortMore(
                              searchFilters.dateTimeRange?.end ??
                                  DateTime.now(),
                              includeYear: true),
                  fontSize: 13,
                  textAlign: TextAlign.center,
                  textColor: getColor(context, "textLight"),
                ),
              ),
            );
            return TransactionEntries(
              renderType:
                  appStateSettings["appAnimations"] != AppAnimations.all.index
                      ? TransactionEntriesRenderType.sliversNotSticky
                      : TransactionEntriesRenderType.slivers,
              null, null,
              listID: "TransactionsSearch",
              noResultsMessage: "no-transactions-found".tr(),
              noSearchResultsVariation: true,
              searchFilters: searchFilters,
              // Lists the target however far back it is, and keeps upcoming
              // rows open, because it may be one of them.
              limit: max(2500, (widget.scrollTo?.newerRows ?? 0) + 100),
              enableFutureTransactionsCollapse: widget.scrollTo == null,
              futureRowsStart: searchesTitle ? FutureRowsStart.open : FutureRowsStart.collapsed,
              daysAbove: _daysAbove,
              noResultsExtraWidget: dateRangeWidget,
              totalCashFlowExtraWidget: Transform.translate(
                  offset: Offset(0, -15), child: dateRangeWidget),
              showTotalCashFlow: true,
            );
          }),
          // TransactionEntries(
          //   simpleListRender: true,
          //   null, null,
          //   listID: "TransactionsSearch",
          //   noResultsMessage: "no-transactions-found".tr(),
          //   noSearchResultsVariation: true,
          //   searchFilters: searchFilters,
          //   // limit: 250,
          //   showTotalCashFlow: true,
          //   extraCashFlowInformation: getWordedDateShortMore(
          //           searchFilters.dateTimeRange?.start ?? DateTime.now(),
          //           includeYear: true) +
          //       " - " +
          //       getWordedDateShortMore(
          //           searchFilters.dateTimeRange?.end ?? DateTime.now(),
          //           includeYear: true),
          //   onTapCashFlow: () {
          //     selectDateRange(context);
          //   },
          // ),
          SliverToBoxAdapter(
            child: SizedBox(height: 50),
          ),
        ],
        selectedTransactionsAppBar: SelectedTransactionsAppBar(
          pageID: "TransactionsSearch",
        ),
      ),
    );
  }
}

class AppliedFilterChip extends StatelessWidget {
  const AppliedFilterChip({
    required this.label,
    required this.openFiltersSelection,
    this.icon,
    this.customBorderColor,
    super.key,
  });
  final Color? customBorderColor;
  final String label;
  final IconData? icon;
  final Function openFiltersSelection;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 4),
      child: Tappable(
        onTap: () {
          openFiltersSelection();
        },
        borderRadius: 8,
        color: (appStateSettings["materialYou"]
            ? Theme.of(context).colorScheme.secondaryContainer.withOpacity(0.5)
            : null),
        child: Container(
          padding:
              EdgeInsetsDirectional.only(start: 14, end: 14, top: 7, bottom: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadiusDirectional.circular(8),
            border: Border.all(
              color: customBorderColor == null
                  ? Theme.of(context).colorScheme.secondaryContainer
                  : customBorderColor!.withOpacity(0.4),
            ),
          ),
          child: Row(
            children: [
              icon == null
                  ? SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsetsDirectional.only(end: 5),
                      child: Icon(icon, size: 23),
                    ),
              TextFont(
                text: label,
                fontSize: 14,
              ),
              // Padding(
              //   padding: EdgeInsetsDirectional.only(start: 4.5),
              //   child: Opacity(
              //     opacity: 0.6,
              //     child: Icon(
              //       Icons.close,
              //       size: 14,
              //     ),
              //   ),
              // ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Opens a sheet with a search field and the latest transactions. Returns the
/// tapped transaction, or null when the sheet is closed.
Future<Transaction?> selectTransactionPopup(BuildContext context) async {
  dynamic result = await openBottomSheet(
    context,
    fullSnap: true,
    SelectTransactionPopup(),
  );
  return result is Transaction ? result : null;
}

class SelectTransactionPopup extends StatefulWidget {
  const SelectTransactionPopup({super.key});

  @override
  State<SelectTransactionPopup> createState() => _SelectTransactionPopupState();
}

class _SelectTransactionPopupState extends State<SelectTransactionPopup> {
  final Debouncer _debouncer = Debouncer(milliseconds: 300);
  late final Stream<Map<String, TransactionCategory>> categoriesStream =
      database.watchAllCategoriesIndexed();
  late Stream<List<Transaction>> transactionsStream =
      database.watchRecentTransactions();

  void setSearch(String search) {
    _debouncer.run(() {
      if (!mounted) return;
      setState(() {
        transactionsStream = database.watchRecentTransactions(search: search);
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "choose-transaction".tr(),
      child: Column(
        children: [
          TextInput(
            labelText: "search-transactions".tr(),
            icon: appStateSettings["outlinedIcons"]
                ? Icons.search_outlined
                : Icons.search_rounded,
            padding: EdgeInsetsDirectional.zero,
            onChanged: setSearch,
          ),
          SizedBox(height: 10),
          StreamBuilder<Map<String, TransactionCategory>>(
            stream: categoriesStream,
            builder: (context, categoriesSnapshot) {
              return StreamBuilder<List<Transaction>>(
                stream: transactionsStream,
                builder: (context, snapshot) {
                  if (snapshot.hasData && snapshot.data!.isEmpty) {
                    return NoResults(message: "no-transactions-found".tr());
                  }
                  return LongColumn(
                    children: [
                      for (Transaction transaction in snapshot.data ?? [])
                        TransactionEntry(
                          key: ValueKey(transaction.transactionPk),
                          openPage: Container(),
                          transaction: transaction,
                          category: categoriesSnapshot
                              .data?[transaction.categoryFk],
                          listID: "selectTransaction",
                          allowSelect: false,
                          useHorizontalPaddingConstrained: false,
                          containerColor: Colors.transparent,
                          customPadding: EdgeInsetsDirectional.zero,
                          onTap: () => popRoute(context, transaction),
                          onLongPress: () => popRoute(context, transaction),
                        ),
                    ],
                  );
                },
              );
            },
          ),
        ],
      ),
    );
  }
}

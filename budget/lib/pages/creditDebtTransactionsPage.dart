import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addObjectivePage.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/editObjectivesPage.dart';
import 'package:budget/pages/objectivesListPage.dart';
import 'package:budget/pages/upcomingOverdueTransactionsPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/loansPage.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/fab.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/incomeExpenseTabSelector.dart';
import 'package:budget/widgets/listItem.dart';
import 'package:budget/widgets/navigationSidebar.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/selectedTransactionsAppBar.dart';
import 'package:budget/widgets/fadeIn.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/slidingSelectorIncomeExpense.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/util/keptRows.dart';
import 'package:budget/widgets/util/sliverPinnedOverlapInjector.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:implicitly_animated_reorderable_list/implicitly_animated_reorderable_list.dart';
import 'package:implicitly_animated_reorderable_list/transitions.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';
import 'package:sliver_tools/sliver_tools.dart';

/// The Loans page: One Time and Long Term tabs under one total, with the All /
/// Lent / Borrowed toggle and a search field above both lists. The page opens
/// on the tab it showed last (`loansLastPage`).
class CreditDebtTransactions extends StatefulWidget {
  const CreditDebtTransactions({required this.isCredit, super.key});

  /// Presets the All / Lent / Borrowed toggle: true for lent, false for
  /// borrowed and null for all.
  final bool? isCredit;

  @override
  State<CreditDebtTransactions> createState() => CreditDebtTransactionsState();
}

class CreditDebtTransactionsState extends State<CreditDebtTransactions>
    with SingleTickerProviderStateMixin {
  String pageId = "CreditDebt";
  late ScrollController _scrollController = ScrollController();
  late TabController _tabController = TabController(
    length: 2,
    vsync: this,
    initialIndex: appStateSettings["loansLastPage"] == 1 ? 1 : 0,
  );
  // The tab the app bar and the settings follow.
  late int shownTab = _tabController.index;

  late LoanFilter filter = LoanFilter.ofIsCredit(widget.isCredit);
  // Null while the search field is closed. The field stays open once the
  // search button opens it, even when emptied.
  String? searchValue;
  LoanSort sort = LoanSort.ofLoansPage();
  FocusNode _searchFocusNode = FocusNode();
  GlobalKey<PageFrameworkState> pageState = GlobalKey();

  Stream<TotalWithCount>? _totalStream;
  AllWallets? _totalStreamWallets;
  LoanFilter? _totalStreamFilter;
  String? _totalStreamSearch;

  void scrollToTop() {
    pageState.currentState?.scrollToTop();
  }

  @override
  void initState() {
    _tabController.addListener(onTabController);
    super.initState();
  }

  void onTabController() {
    if (_tabController.index == shownTab) return;
    shownTab = _tabController.index;
    updateSettings("loansLastPage", shownTab, updateGlobalState: false);
    setState(() {});
  }

  @override
  void dispose() {
    _tabController.removeListener(onTabController);
    _tabController.dispose();
    _searchFocusNode.dispose();
    // PageFramework takes care of the dispose lifecycle
    // _scrollController.dispose();
    super.dispose();
  }

  /// Returns the stream of the total above the tabs. The stream is rebuilt
  /// only when the accounts, the filter or the search change.
  Stream<TotalWithCount> totalStream(AllWallets allWallets) {
    String? search = loanSearchQuery(searchValue);
    if (_totalStream == null ||
        _totalStreamWallets != allWallets ||
        _totalStreamFilter != filter ||
        _totalStreamSearch != search) {
      _totalStreamWallets = allWallets;
      _totalStreamFilter = filter;
      _totalStreamSearch = search;
      _totalStream = database.watchLoansPageTotal(
        allWallets: allWallets,
        filter: filter,
        search: search,
      );
    }
    return _totalStream!;
  }

  Future<void> openSortSheet(BuildContext context) async {
    await openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "sort-loans".tr(),
        hasPadding: false,
        child: LoanSortSheet(
          initial: sort,
          onApply: (LoanSort picked) {
            updateSettings(LoanSort.settingsKey, picked.encode(),
                updateGlobalState: false);
            setState(() {
              sort = picked;
            });
          },
        ),
      ),
    );
  }

  final KeptRows _keptRows = KeptRows();

  List<Widget> oneTimeLoanList() {
    _keptRows.clear();
    return [
      TabStreamBuilder<List<Transaction>>(
        stream: database.watchAllCreditDebtTransactions(
            filter.isCredit, loanSearchQuery(searchValue)),
        builder: (context, snapshot) {
          if (snapshot.hasData) {
            if (snapshot.data!.length <= 0) {
              return SliverToBoxAdapter(
                child: NoResults(
                  message: "no-transactions-found".tr(),
                ),
              );
            }

            List<Transaction> loans = snapshot.data!;
            Map<String, int> places = {
              for (int i = 0; i < loans.length; i++) loans[i].transactionPk: i
            };
            _keptRows.keepOnly(places.keys);
            return SliverImplicitlyAnimatedList<Transaction>(
              spawnIsolate: false,
              items: loans,
              itemKey: (item) => ValueKey(item.transactionPk),
              areItemsTheSame: (a, b) => a.transactionPk == b.transactionPk,
              insertDuration: Duration(milliseconds: 500),
              removeDuration: Duration(milliseconds: 500),
              updateDuration: Duration(milliseconds: 500),
              itemBuilder: (BuildContext context, Animation<double> animation,
                  Transaction item, int _) {
                // A row that was just deleted has no place.
                int place = places[item.transactionPk] ?? -2;
                Transaction? before = nullIfIndexOutOfRange(loans, place - 1);
                Transaction? after = nullIfIndexOutOfRange(loans, place + 1);
                return SizeFadeTransition(
                  sizeFraction: 0.7,
                  key: ValueKey(item.transactionPk),
                  curve: Curves.easeInOut,
                  animation: animation,
                  child: _keptRows.row(
                    item.transactionPk,
                    (item, before, after),
                    () => TransactionEntry(
                      openPage: AddTransactionPage(
                        transaction: item,
                        routesToPopAfterDelete: RoutesToPopAfterDelete.One,
                      ),
                      transaction: item,
                      listID: "CreditDebt",
                      key: ValueKey(item.transactionPk),
                      transactionAfter: after,
                      transactionBefore: before,
                    ),
                  ),
                );
              },
            );
          } else {
            return SliverToBoxAdapter();
          }
        },
      ),
      SliverToBoxAdapter(
        // Ends above the action button.
        child: PageBottomPadding(space: 90),
      ),
    ];
  }

  List<Widget> longTermLoanList() {
    String? search = loanSearchQuery(searchValue);
    return [
      ObjectiveListDifferenceLoan(
        searchFor: search,
      ),
      ObjectiveList(
        showExamplesIfEmpty: false,
        objectiveType: ObjectiveType.loan,
        showAddButton: true,
        isIncome: filter.isCredit,
        arrange: (List<Objective> loans) => arrangeLongTermLoans(
          loans,
          filter: filter,
          search: search,
          sort: sort,
        ),
      ),
      SliverToBoxAdapter(
        // Ends above the action button.
        child: PageBottomPadding(space: 90),
      ),
    ];
  }

  List<Widget> loanInfoSlivers(AllWallets allWallets) {
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsetsDirectional.only(bottom: 8.0),
          child: CenteredAmountAndNumTransactions(
            totalWithCountStream: totalStream(allWallets),
            showIncomeArrow: false,
            getInitialText: (totalAmount) {
              return loansTotalLabelKey(totalAmount)?.tr();
            },
            getTextColor: (totalAmount) {
              bool? isCredit = filter.isCredit;
              return isCredit == null
                  ? totalAmount == 0
                      ? getColor(context, "black")
                      : totalAmount < 0
                          ? getColor(context, "unPaidUpcoming")
                          : getColor(context, "unPaidOverdue")
                  : isCredit == true
                      ? getColor(context, "unPaidUpcoming")
                      : getColor(context, "unPaidOverdue");
            },
            textColor: Colors.black,
          ),
        ),
      ),
      SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsetsDirectional.symmetric(
              horizontal: getHorizontalPaddingConstrained(context)),
          child: Row(
            children: [
              SizedBox(width: 13),
              Flexible(
                child: AnimatedSize(
                  clipBehavior: Clip.none,
                  duration: Duration(milliseconds: 500),
                  child: SlidingSelectorIncomeExpense(
                    useHorizontalPaddingConstrained: false,
                    initialIndex: filter.index,
                    onSelected: (int index) {
                      setState(() {
                        filter = LoanFilter.values[index - 1];
                      });
                    },
                    options: [
                      "all",
                      "loans-filter-lent",
                      "loans-filter-borrowed",
                    ],
                    customPadding: EdgeInsetsDirectional.zero,
                  ),
                ),
              ),
              AnimatedSizeSwitcher(
                child: searchValue == null
                    ? Padding(
                        key: ValueKey(1),
                        padding: const EdgeInsetsDirectional.only(start: 7.0),
                        child: Tooltip(
                          message: "search".tr(),
                          child: ButtonIcon(
                            onTap: () {
                              setState(() {
                                searchValue = "";
                              });
                              _searchFocusNode.requestFocus();
                            },
                            icon: Icons.search,
                          ),
                        ),
                      )
                    : Container(
                        key: ValueKey(2),
                      ),
              ),
              SizedBox(width: 13),
            ],
          ),
        ),
      ),
      SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsetsDirectional.symmetric(
              horizontal: getHorizontalPaddingConstrained(context)),
          child: AnimatedExpanded(
            expand: searchValue != null,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(top: 8),
              child: TextInput(
                labelText: "search-loans-placeholder".tr(),
                icon: appStateSettings["outlinedIcons"]
                    ? Icons.search_outlined
                    : Icons.search_rounded,
                focusNode: _searchFocusNode,
                onSubmitted: (value) {
                  setState(() {
                    searchValue = value;
                  });
                },
                onChanged: (value) {
                  setState(() {
                    searchValue = value;
                  });
                },
                autoFocus: false,
              ),
            ),
          ),
        ),
      ),
      SliverToBoxAdapter(
        child: SizedBox(height: 10),
      ),
    ];
  }

  Widget tabSelector() {
    return SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsetsDirectional.only(bottom: 13),
        child: Padding(
          padding: EdgeInsetsDirectional.symmetric(
            horizontal: getHorizontalPaddingConstrained(
                  context,
                  enabled: enableDoubleColumn(context) == false,
                ) +
                13,
          ),
          child: Padding(
            padding: EdgeInsetsDirectional.symmetric(
              horizontal: getHorizontalPaddingConstrained(context),
            ),
            child: IncomeExpenseTabSelector(
              hasBorderRadius: true,
              onTabChanged: (_) {},
              initialTabIsIncome: shownTab == 1,
              showIcons: false,
              tabController: _tabController,
              expenseLabel: "one-time".tr(),
              expenseCustomIcon: Icon(
                appStateSettings["outlinedIcons"]
                    ? Icons.event_available_outlined
                    : Icons.event_available_rounded,
              ),
              incomeLabel: "long-term".tr(),
              incomeCustomIcon: Icon(
                appStateSettings["outlinedIcons"]
                    ? Icons.av_timer_outlined
                    : Icons.av_timer_rounded,
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    AllWallets allWallets = Provider.of<AllWallets>(context);
    return WillPopScope(
      onWillPop: () async {
        if ((globalSelectedID.value[pageId] ?? []).length > 0) {
          globalSelectedID.value[pageId] = [];
          globalSelectedID.notifyListeners();
          return false;
        } else {
          return true;
        }
      },
      child: PageFramework(
        key: pageState,
        scrollController: _scrollController,
        resizeToAvoidBottomInset: true,
        // Sorting and editing apply to long-term loans, so their buttons show
        // only on the Long Term tab.
        actions: [
          if (shownTab == 1)
            IconButton(
              padding: EdgeInsetsDirectional.all(15),
              tooltip: "sort-loans".tr(),
              onPressed: () {
                openSortSheet(context);
              },
              icon: Icon(
                appStateSettings["outlinedIcons"]
                    ? Icons.sort_outlined
                    : Icons.sort_rounded,
                color: Theme.of(context).colorScheme.onSecondaryContainer,
              ),
            ),
          if (shownTab == 1)
            IconButton(
              padding: EdgeInsetsDirectional.all(15),
              tooltip: "edit-loans".tr(),
              onPressed: () {
                pushRoute(
                  context,
                  EditObjectivesPage(objectiveType: ObjectiveType.loan),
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
        floatingActionButton: AnimateFABDelayed(
          fab: AddFAB(
            tooltip: filter != LoanFilter.borrowed
                ? "add-credit".tr()
                : "add-debt".tr(),
            onTap: () {
              openBottomSheet(
                context,
                AddLoanPopup(
                  selectedTransactionType: filter != LoanFilter.borrowed
                      ? TransactionSpecialType.credit
                      : TransactionSpecialType.debt,
                  onPicked: (bool longTerm) {
                    _tabController.animateTo(longTerm ? 1 : 0);
                  },
                ),
              );
            },
          ),
        ),
        listID: pageId,
        title: "loans".tr(),
        dragDownToDismiss: true,
        bodyBuilder: (scrollController, scrollPhysics, sliverAppBar) {
          return NestedScrollView(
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
                      tabSelector(),
                      ...loanInfoSlivers(allWallets),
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
                    CustomScrollView(
                      slivers: [
                        SliverPinnedOverlapInjector(
                          handle:
                              NestedScrollView.sliverOverlapAbsorberHandleFor(
                            contextPageView,
                          ),
                        ),
                        ...oneTimeLoanList(),
                      ],
                    ),
                    CustomScrollView(
                      slivers: [
                        SliverPinnedOverlapInjector(
                          handle:
                              NestedScrollView.sliverOverlapAbsorberHandleFor(
                            contextPageView,
                          ),
                        ),
                        ...longTermLoanList(),
                      ],
                    ),
                  ],
                );
              },
            ),
          );
        },
        selectedTransactionsAppBar: SelectedTransactionsAppBar(
          pageID: pageId,
          enableSettleAllButton: true,
        ),
      ),
    );
  }
}

/// Picks the order of the Long Term tab. "Reset" hands back the default order
/// and "Apply" the picked one, each through [onApply], then the sheet closes.
class LoanSortSheet extends StatefulWidget {
  const LoanSortSheet({
    required this.initial,
    required this.onApply,
    super.key,
  });

  final LoanSort initial;
  final void Function(LoanSort sort) onApply;

  @override
  State<LoanSortSheet> createState() => _LoanSortSheetState();
}

class _LoanSortSheetState extends State<LoanSortSheet> {
  late LoanSort sort = widget.initial;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          child: RadioItems<LoanSort>(
            initial: sort,
            items: LoanSort.values,
            displayFilter: (LoanSort item) => item.labelKey.tr(),
            onChanged: (LoanSort item) {
              setState(() {
                sort = item;
              });
            },
          ),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 20, vertical: 10),
          child: Row(
            children: [
              Flexible(
                child: Button(
                  expandedLayout: true,
                  label: "reset".tr(),
                  onTap: () {
                    widget.onApply(LoanSort.defaultOrder);
                    popRoute(context);
                  },
                  color: Theme.of(context).colorScheme.tertiaryContainer,
                  textColor: Theme.of(context).colorScheme.onTertiaryContainer,
                ),
              ),
              SizedBox(width: 13),
              Flexible(
                child: Button(
                  expandedLayout: true,
                  label: "apply".tr(),
                  onTap: () {
                    widget.onApply(sort);
                    popRoute(context);
                  },
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class AddLoanPopup extends StatelessWidget {
  const AddLoanPopup({
    required this.selectedTransactionType,
    this.onPicked,
    super.key,
  });
  final TransactionSpecialType selectedTransactionType;

  /// Runs when a kind of loan is picked, with true for a long-term loan,
  /// before its add page opens.
  final void Function(bool longTerm)? onPicked;

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "add-loan".tr(),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: OutlinedButtonStacked(
                  alignStart: true,
                  alignBeside: true,
                  padding: EdgeInsetsDirectional.symmetric(
                      horizontal: 20, vertical: 20),
                  text: "long-term-loan".tr(),
                  iconData: appStateSettings["outlinedIcons"]
                      ? Icons.av_timer_outlined
                      : Icons.av_timer_rounded,
                  onTap: () {
                    popRoute(context);
                    onPicked?.call(true);
                    pushRoute(
                      context,
                      AddObjectivePage(
                        routesToPopAfterDelete: RoutesToPopAfterDelete.None,
                        objectiveType: ObjectiveType.loan,
                        selectedIncome: selectedTransactionType ==
                            TransactionSpecialType.credit,
                      ),
                    );
                  },
                  afterWidget: Column(
                    mainAxisAlignment: MainAxisAlignment.start,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ListItem(
                        "long-term-loan-description-1".tr(),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 13),
          Row(
            children: [
              Expanded(
                child: OutlinedButtonStacked(
                  alignStart: true,
                  alignBeside: true,
                  padding: EdgeInsetsDirectional.symmetric(
                      horizontal: 20, vertical: 20),
                  text: "one-time-loan".tr(),
                  iconData: appStateSettings["outlinedIcons"]
                      ? Icons.event_available_outlined
                      : Icons.event_available_rounded,
                  onTap: () {
                    popRoute(context);
                    onPicked?.call(false);
                    pushRoute(
                      context,
                      AddTransactionPage(
                        routesToPopAfterDelete: RoutesToPopAfterDelete.None,
                        selectedType: selectedTransactionType,
                      ),
                    );
                  },
                  afterWidget: Column(
                    mainAxisAlignment: MainAxisAlignment.start,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ListItem(
                        "one-time-loan-description-1".tr(),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

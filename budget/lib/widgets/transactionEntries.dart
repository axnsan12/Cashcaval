import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/pages/walletDetailsPage.dart';
import 'package:budget/struct/listenableSelector.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/countNumber.dart';
import 'package:budget/widgets/dateDivider.dart';
import 'package:budget/widgets/openContainerNavigation.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/futureRows.dart';
import 'package:budget/widgets/transactionEntry/incomeAmountArrow.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/util/sliverWhenNear.dart';
import 'package:budget/widgets/viewAllTransactionsButton.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/pages/openTransaction.dart';
import 'package:budget/struct/listGrouping.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart';
import 'package:budget/widgets/transactionEntry/connectorLine.dart';
import 'package:budget/widgets/transactionEntry/swipeToSplit.dart';
import 'package:budget/struct/transactionSort.dart';
import 'package:budget/widgets/transactionEntry/transferPairHeader.dart';
import 'package:flutter/material.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/widgets/ghostTransactions.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter_sticky_header/flutter_sticky_header.dart';
import 'package:implicitly_animated_reorderable_list/implicitly_animated_reorderable_list.dart';
import 'package:implicitly_animated_reorderable_list/transitions.dart';
import 'package:provider/provider.dart';
import 'package:sliver_tools/sliver_tools.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:budget/struct/randomConstants.dart';
import 'package:sticky_and_expandable_list/sticky_and_expandable_list.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/util/keptRows.dart';
import 'package:budget/widgets/util/scrollToRow.dart' show DaysAbove, PassedDays, dayExtent;
import 'package:budget/widgets/util/tabStreamBuilder.dart';

enum TransactionEntriesRenderType {
  slivers,
  sliversNotSticky,
  implicitlyAnimatedSlivers,
  nonSlivers,
  implicitlyAnimatedNonSlivers,
}

class TransactionEntries extends StatefulWidget {
  const TransactionEntries(
    this.startDay,
    this.endDay, {
    this.renderType = TransactionEntriesRenderType.implicitlyAnimatedSlivers,
    this.search = "",
    this.categoryFks,
    this.categoryFksExclude,
    this.walletFks = const [],
    this.onSelected,
    this.listID,
    this.budgetTransactionFilters,
    this.memberTransactionFilters,
    this.member,
    this.onlyShowTransactionsBelongingToBudgetPk,
    this.budget,
    this.account,
    this.dateDividerColor,
    this.transactionBackgroundColor,
    this.categoryTintColor,
    this.useHorizontalPaddingConstrained = true,
    this.showNoResults = true,
    this.noSearchResultsVariation = false,
    this.noResultsMessage,
    this.searchFilters,
    this.limit = 2500,
    this.limitPerDay = 250,
    this.pastDaysLimitToShow,
    this.includeDateDivider = true,
    this.allowSelect = true,
    this.showObjectivePercentage = true,
    this.noResultsPadding,
    this.noResultsExtraWidget,
    this.totalCashFlowExtraWidget,
    this.showTotalCashFlow = false,
    this.enableSpendingSummary = false,
    this.showSpendingSummary = false,
    this.onLongPressSpendingSummary,
    this.allowOpenIntoObjectiveLoanPage = true,
    this.showNumberOfDaysUntilForFutureDates = false,
    this.showExcludedBudgetTag,
    this.enableFutureTransactionsCollapse = true,
    this.futureRowsStart = FutureRowsStart.asLeft,
    this.initialLoadLimit,
    this.sort,
    this.daysAbove,
    super.key,
  });
  final TransactionEntriesRenderType renderType;
  final DateTime? startDay;
  final DateTime? endDay;
  final String search;
  final List<String>? categoryFks;
  final List<String>? categoryFksExclude;
  final List<String> walletFks;
  final Function(Transaction, bool)? onSelected;
  final String? listID;
  final List<BudgetTransactionFilters>? budgetTransactionFilters;
  final List<String>? memberTransactionFilters;
  final String? member;
  final String? onlyShowTransactionsBelongingToBudgetPk;
  final Budget? budget;
  // The account whose page holds the list. Its totals are in the account's currency, and its rows have no
  // line in the main currency.
  final TransactionWallet? account;
  final Color? dateDividerColor;
  final Color? transactionBackgroundColor;
  final Color? categoryTintColor;
  final bool useHorizontalPaddingConstrained;
  final int limit;
  final bool showNoResults;
  final bool noSearchResultsVariation;
  final String? noResultsMessage;
  final SearchFilters? searchFilters;
  final int? pastDaysLimitToShow;
  final bool includeDateDivider;
  final bool allowSelect;
  final bool showObjectivePercentage;
  final EdgeInsetsDirectional? noResultsPadding;
  final Widget? noResultsExtraWidget;
  final Widget? totalCashFlowExtraWidget;
  final int limitPerDay;
  final bool showTotalCashFlow;
  final bool enableSpendingSummary;
  final bool showSpendingSummary;
  final VoidCallback? onLongPressSpendingSummary;
  final bool allowOpenIntoObjectiveLoanPage;
  final bool showNumberOfDaysUntilForFutureDates;
  final bool Function(Transaction transaction)? showExcludedBudgetTag;
  final bool enableFutureTransactionsCollapse;
  final FutureRowsStart futureRowsStart;
  // Note this limit restricts the net total calculation for the list!
  final int? initialLoadLimit;
  // Orders the list; null keeps date created, newest first. Orders other than
  // date created draw one flat list without date banners or day totals.
  final TransactionSort? sort;
  // The days that the page passes on its way to the row it opens at (scrollToRow), in a list of the render types slivers
  // and sliversNotSticky.
  final DaysAbove? daysAbove;

  @override
  State<TransactionEntries> createState() => _TransactionEntriesState();
}

class _TransactionEntriesState extends State<TransactionEntries> {
  late bool loadAll =
      appStateSettings["restrictAmountOfInitiallyLoadedTransactions"] == true
          ? widget.initialLoadLimit == null
              ? true
              : false
          : true;

  // How each entry of the lists being built renders, by transaction key: as a
  // transfer leg, a composite's header or item, or a single row.
  Map<String, ListGroupedEntry<TransactionWithCategory>> groupedRoles = {};
  // The single rows with linked rows under them, by transaction key.
  Map<String, ListGroupedEntry<TransactionWithCategory>> rowsWithLinked = {};
  AllComposites composites = const AllComposites.empty();

  // The rows by transaction key.
  final KeptRows _keptRows = KeptRows();
  // The transactions listed right before and after each one in its day, by transaction key. The animated lists build a
  // row at its old place once more before they move it, so its place doesn't tell its neighbours.
  Map<String, (Transaction?, Transaction?)> _neighbours = {};

  bool get groupsByDay => widget.sort?.groupsByDay ?? true;

  // How the future rows of the data on the screen start. It follows the widget once the data of the new filters is there,
  // so that the old rows don't open or collapse right before they go.
  late FutureRowsStart _futureRowsStart = widget.futureRowsStart;
  Object get _futureRowsKey => ("futureRows", widget.listID, widget.startDay);

  // Lists the neighbours of the transactions of one day, or of a whole flat list.
  void _noteNeighbours(List<TransactionWithCategory> entries) {
    for (int i = 0; i < entries.length; i++) {
      _neighbours[entries[i].transaction.transactionPk] = (
        nullIfIndexOutOfRange(entries, i - 1)?.transaction,
        nullIfIndexOutOfRange(entries, i + 1)?.transaction,
      );
    }
  }

  Widget createTransactionEntry(
    TransactionWithCategory item,
    bool enableFutureTransactionsDivider,
  ) {
    String pk = item.transaction.transactionPk;
    // Everything that _buildTransactionEntry reads apart from the widget and the composites.
    Object from = (
      item,
      _neighbours[pk],
      groupedRoles[pk],
      rowsWithLinked[pk],
      enableFutureTransactionsDivider,
    );
    return _keptRows.row(
        pk, from, () => _buildTransactionEntry(item, enableFutureTransactionsDivider));
  }

  Widget _buildTransactionEntry(
    TransactionWithCategory item,
    bool enableFutureTransactionsDivider,
  ) {
    ListGroupedEntry<TransactionWithCategory>? grouped =
        groupedRoles[item.transaction.transactionPk];
    if (grouped != null && grouped.isCompositeRow) {
      return CompositeListEntry(
        key: ValueKey(item.transaction.transactionPk),
        entry: grouped,
        composites: composites,
        listID: widget.listID,
        allowSelect: widget.allowSelect,
        onSelected: (Transaction transaction, bool selected) {
          widget.onSelected?.call(transaction, selected);
        },
        useHorizontalPaddingConstrained: widget.useHorizontalPaddingConstrained,
        enableFutureTransactionsDivider: enableFutureTransactionsDivider,
        containerColor: widget.transactionBackgroundColor,
        showMainCurrency: widget.account == null,
        onHeaderTap: () => openCompositeEditor(context, grouped.compositePk!),
        openItem: (TransactionWithCategory entry) => openCompositeEditor(
            context, grouped.compositePk!,
            itemPk: entry.transaction.transactionPk),
      );
    }
    // A lone item opens its composite's editor with its sheet, and a leg with its item's sheet.
    String? compositePk = grouped?.compositePk;
    String? itemPk = item.transaction.compositeFk != null
        ? item.transaction.transactionPk
        : composites.itemByLegPk[item.transaction.transactionPk]?.transactionPk;
    bool transferLeg = grouped?.isTransferRow ?? false;
    bool linkedChild = grouped?.role == ListEntryRole.linkedChild;
    Widget row = TransactionEntry(
      nestedUnderTarget: linkedChild,
      namesItem: grouped?.namesItem ?? false,
      transferLinkedRow: grouped?.role == ListEntryRole.transferLinked,
      linkedPks: (grouped ?? rowsWithLinked[item.transaction.transactionPk])?.linkedPks ?? const [],
      showMainCurrency: widget.account == null,
      customPadding: linkedChild
          ? const EdgeInsetsDirectional.only(
              start: 13 + compositeLeadingWidth, end: 13)
          : null,
      transferLegRow: transferLeg,
      transferPairEnd: transferLeg && grouped!.lastItem,
      transferPartner: transferLeg ? grouped?.partner?.transaction : null,
      aboveWidget: grouped?.role == ListEntryRole.transferFirst
          ? TransferPairHeader(
              outgoing: item.transaction,
              incoming: grouped!.partner!.transaction,
              category: item.category,
              showIcon: false,
            )
          : null,
      aboveLeading: grouped?.role == ListEntryRole.transferFirst
          ? transferPairIcon(item.transaction, item.category)
          : null,
      receiptChip: grouped == null
          ? null
          : receiptChipLabel(context, grouped, composites, item.transaction),
      onOpen: compositePk == null
          ? null
          : () => openCompositeEditor(context, compositePk, itemPk: itemPk),
      transactionBefore: _neighbours[item.transaction.transactionPk]?.$1,
      transactionAfter: _neighbours[item.transaction.transactionPk]?.$2,
      categoryTintColor: widget.categoryTintColor,
      useHorizontalPaddingConstrained: widget.useHorizontalPaddingConstrained,
      containerColor: widget.transactionBackgroundColor,
      key: ValueKey(item.transaction.transactionPk),
      category: item.category,
      subCategory: item.subCategory,
      budget: item.budget,
      objective: item.objective,
      objectiveLoan: item.objectiveLoan,
      openPage: AddTransactionPage(
        transaction: item.transaction,
        routesToPopAfterDelete: RoutesToPopAfterDelete.One,
      ),
      transaction: item.transaction,
      onSelected: (Transaction transaction, bool selected) {
        widget.onSelected?.call(transaction, selected);
      },
      listID: widget.listID,
      allowSelect: widget.allowSelect,
      showObjectivePercentage: widget.showObjectivePercentage,
      allowOpenIntoObjectiveLoanPage: widget.allowOpenIntoObjectiveLoanPage,
      showExcludedBudgetTag: widget.showExcludedBudgetTag,
      enableFutureTransactionsDivider: enableFutureTransactionsDivider,
    );
    // Draws the line of linked rows in the column under the icon of a plain row: the row's 13 of padding, the 8
    // inside it and the middle of the icon.
    Widget withLine(String key, LinkedRowPart part) => LinkedRowLine(
          key: ValueKey(key + item.transaction.transactionPk),
          part: part,
          start: getHorizontalPaddingConstrained(context,
                  enabled: widget.useHorizontalPaddingConstrained) +
              13 +
              8 +
              compositeLeadingWidth / 2,
          child: row,
        );
    // A linked row hangs from the row it is linked to, right above it.
    if (linkedChild) {
      return withLine("linked-child-",
          grouped!.lastItem ? LinkedRowPart.lastLinked : LinkedRowPart.linked);
    }
    if (rowsWithLinked.containsKey(item.transaction.transactionPk)) {
      row = withLine("linked-main-", LinkedRowPart.main);
    }
    // A plain row slides towards its start edge to reveal Split.
    if (grouped == null && canSplit(item.transaction)) {
      return SwipeToSplit(
        key: ValueKey("split-" + item.transaction.transactionPk),
        listID: widget.listID,
        enabled: widget.allowSelect,
        horizontalPadding: getHorizontalPaddingConstrained(context,
                enabled: widget.useHorizontalPaddingConstrained) +
            13,
        onSplit: () => openSplitEditor(context, item.transaction),
        child: row,
      );
    }
    return row;
  }

  // Lists days with sticky headings. The places of the headings start anew with each call, so days of another height need
  // one.
  Widget expandableDays(List<Section> days) => SliverExpandableList(
        builder: SliverExpandableChildDelegate<Widget, Section>(
          sectionList: days,
          headerBuilder: (context, sectionIndex, index) => days[sectionIndex].header,
          itemBuilder: (context, sectionIndex, itemIndex, index) => days[sectionIndex].items[itemIndex],
        ),
      );

  Widget transactionEntryListBuilder(double? initialNetValue) {
    return TabStreamBuilder<List<TransactionWithCategory>>(
      stream: database.getTransactionCategoryWithDay(
        widget.startDay,
        widget.endDay,
        search: widget.search,
        categoryFks: widget.categoryFks,
        categoryFksExclude: widget.categoryFksExclude,
        walletFks: widget.walletFks,
        budgetTransactionFilters: widget.budgetTransactionFilters,
        memberTransactionFilters: widget.memberTransactionFilters,
        member: widget.member,
        onlyShowTransactionsBelongingToBudgetPk:
            widget.onlyShowTransactionsBelongingToBudgetPk,
        searchFilters: widget.searchFilters,
        limit: widget.limit,
        budget: widget.budget,
        sort: widget.sort,
      ),
      builder: (context, snapshot) {
        if (snapshot.data != null && snapshot.hasData) {
          if (_futureRowsStart != widget.futureRowsStart &&
              snapshot.connectionState != ConnectionState.waiting) {
            _futureRowsStart = widget.futureRowsStart;
            FutureRows.forget(context, _futureRowsKey);
          }
          List<TransactionWithCategory> data = snapshot.data ?? [];
          int totalNumberTransactionsAll = data.length;
          if (loadAll == false)
            data = data.take(widget.initialLoadLimit ?? 30).toList();
          globalTransactionsListedOnPageID[widget.listID ?? ""] = data
              .map((t) => t.transaction.transactionPk)
              .take(maxSelectableTransactionsListedOnPage)
              .toList();
          List<Section> sectionsOut = [];
          List<Widget> widgetsOut = [];
          Widget totalCashFlowWidget = SizedBox.shrink();
          Widget viewAllTransactionsWidget = SizedBox.shrink();
          double netSpent = initialNetValue ?? 0;
          // Day totals convert each row at its day's rate, in the budget's currency on a budget
          // page and in the account's on an account's page. Reading the rates here rebuilds the
          // list when they change.
          DatedRates rates = watchDatedRatesOf(context);
          String? totalsCurrency = widget.budget == null
              ? widget.account?.currency
              : budgetCurrency(Provider.of<AllWallets>(context), widget.budget!);
          // Oldest-first date order walks the days forwards, so the running
          // net starts before the first day and each banner adds its day.
          bool oldestFirst = groupsByDay && widget.sort?.descending == false;
          if (oldestFirst) {
            for (TransactionWithCategory entry in snapshot.data ?? []) {
              if (entry.transaction.paid == false) continue;
              netSpent -= transactionAmountInTotal(Provider.of<AllWallets>(context),
                    entry.transaction,
                    to: totalsCurrency, rates: rates);
            }
          }
          double totalSpent = 0;
          double totalIncome = 0;
          double totalExpense = 0;
          int totalNumberTransactions = data.length;
          Set<String> futureTransactionPks = (data
              .where((transactionWithCategory) => transactionWithCategory
                  .transaction.dateCreated
                  .justDay()
                  .isAfter(DateTime.now().justDay()))
              .map((transactionWithCategory) =>
                  transactionWithCategory.transaction.transactionPk)
              .toSet());

          // The future header sits at the top, so only newest-first date
          // order collapses future transactions under it.
          bool enableFutureTransactionsDivider =
              widget.enableFutureTransactionsCollapse &&
                  (widget.sort?.newestFirst ?? true) &&
                  _futureRowsStart.showsHeader(
                      future: futureTransactionPks.length,
                      past: totalNumberTransactions - futureTransactionPks.length);
          Widget withFutureRows(Widget list) => FutureRows(
                start: _futureRowsStart,
                listID: widget.listID,
                storageKey: _futureRowsKey,
                futurePks: futureTransactionPks,
                hasPastRows: totalNumberTransactions > futureTransactionPks.length,
                child: list,
              );
          bool notYetAddedPastTransactionsDivider = true;

          if (totalNumberTransactions <= 0 &&
              (widget.showNoResults || widget.noResultsExtraWidget != null)) {
            Widget noResults = Column(
              children: [
                if (widget.showNoResults)
                  NoResults(
                    message: widget.noResultsMessage ??
                        "no-transactions-within-time-range".tr() +
                            "." +
                            (widget.budget != null
                                ? ("\n" +
                                    "(" +
                                    getWordedDateShortMore(
                                        widget.startDay ?? DateTime.now()) +
                                    " – " +
                                    getWordedDateShortMore(
                                        widget.endDay ?? DateTime.now()) +
                                    ")")
                                : ""),
                    tintColor:
                        Theme.of(context).colorScheme.primary.withOpacity(0.6),
                    noSearchResultsVariation: widget.noSearchResultsVariation,
                    padding: widget.noResultsPadding,
                  ),
                if (widget.noResultsExtraWidget != null)
                  widget.noResultsExtraWidget!,
              ],
            );
            if (widget.renderType == TransactionEntriesRenderType.slivers ||
                widget.renderType ==
                    TransactionEntriesRenderType.implicitlyAnimatedSlivers ||
                widget.renderType ==
                    TransactionEntriesRenderType.sliversNotSticky) {
              return SliverToBoxAdapter(child: noResults);
              // return SliverFillRemaining(
              //   hasScrollBody: false,
              //   child: Column(
              //     mainAxisAlignment: MainAxisAlignment.center,
              //     children: [
              //       noResults,
              //     ],
              //   ),
              // );
            } else if (widget.renderType ==
                    TransactionEntriesRenderType.nonSlivers ||
                widget.renderType ==
                    TransactionEntriesRenderType.implicitlyAnimatedNonSlivers) {
              return noResults;
            }
          }
          int currentTotalIndex = 0;

          groupedRoles = {};
          rowsWithLinked = {};
          _neighbours = {};
          AllComposites newComposites = allCompositesOf(context);
          if (!identical(newComposites, composites)) _keptRows.clear();
          composites = newComposites;
          _keptRows.keepOnly(data.map((entry) => entry.transaction.transactionPk));
          List<TransactionWithCategory> transactionListForDay = [];
          double totalSpentForDay = 0;
          double totalSpentForDayWithBalanceCorrection = 0;
          DateTime? currentDate;
          int totalPastUniqueDays = 0;
          DaysAbove? daysAbove = widget.daysAbove;
          PassedDays passedDays = PassedDays();

          // Returns the group of an entry: its day, or one shared group for
          // the whole flat list.
          DateTime groupOf(TransactionWithCategory entry) => groupsByDay
              ? entry.transaction.dateCreated.justDay()
              : DateTime(0);

          for (TransactionWithCategory transactionWithCategory in data) {
            if (widget.pastDaysLimitToShow != null &&
                totalPastUniqueDays > widget.pastDaysLimitToShow!) break;

            DateTime currentTransactionDate = groupOf(transactionWithCategory);
            if (currentDate == null) {
              currentDate = currentTransactionDate;
              if (currentDate.millisecondsSinceEpoch <
                  DateTime.now().millisecondsSinceEpoch) totalPastUniqueDays++;
            }
            if (currentDate == currentTransactionDate) {
              transactionListForDay.add(transactionWithCategory);
              if (transactionWithCategory.transaction.paid) {
                // Include balance correction when calculating the net
                totalSpentForDayWithBalanceCorrection +=
                    transactionAmountInTotal(Provider.of<AllWallets>(context),
                    transactionWithCategory.transaction,
                    to: totalsCurrency, rates: rates);
              }
              if (transactionWithCategory.transaction.paid &&
                  transactionWithCategory.transaction.categoryFk != "0") {
                double amountForDay =
                    transactionAmountInTotal(Provider.of<AllWallets>(context),
                    transactionWithCategory.transaction,
                    to: totalsCurrency, rates: rates);
                totalSpentForDay += amountForDay;
                if (amountForDay < 0) {
                  totalExpense += amountForDay;
                }
                if (amountForDay > 0) {
                  totalIncome += amountForDay;
                }
              }
            }

            DateTime? nextTransactionDate =
                totalNumberTransactions == currentTotalIndex + 1
                    ? null
                    : groupOf(data[currentTotalIndex + 1]);

            if (nextTransactionDate == null ||
                nextTransactionDate != currentTransactionDate) {
              // A flat list is one group, so the two legs of a transfer, and
              // the items of a composite, stay together in every order, at the
              // place of the entry that sorts first.
              if (transactionListForDay.length > 0) {
                List<ListGroupedEntry<TransactionWithCategory>> grouped =
                    groupListEntries<TransactionWithCategory>(
                  transactionListForDay,
                  (item) => item.transaction,
                  composites,
                  groupTransfers:
                      appStateSettings["balanceTransferGroupTransfers"] != false,
                );
                transactionListForDay = [
                  for (ListGroupedEntry<TransactionWithCategory> entry
                      in grouped)
                    entry.item
                ];
                for (ListGroupedEntry<TransactionWithCategory> entry
                    in grouped) {
                  if (entry.role != ListEntryRole.single ||
                      entry.compositePk != null)
                    groupedRoles[entry.item.transaction.transactionPk] = entry;
                  if (entry.role == ListEntryRole.single && entry.linkedBelow)
                    rowsWithLinked[entry.item.transaction.transactionPk] = entry;
                }
              }
              if (transactionListForDay.length > 0) {
                _noteNeighbours(transactionListForDay);
                if (oldestFirst) {
                  netSpent += totalSpentForDayWithBalanceCorrection;
                }
                int daysDifference = calendarDayDifference(
                    currentTransactionDate, DateTime.now());

                Widget? pastTransactionsDivider =
                    enableFutureTransactionsDivider &&
                            notYetAddedPastTransactionsDivider &&
                            currentTransactionDate
                                    .justDay()
                                    .isAfter(DateTime.now().justDay()) ==
                                false
                        ? PastTransactionsDivider(
                            useHorizontalPaddingConstrained:
                                widget.useHorizontalPaddingConstrained,
                          )
                        : null;

                if (pastTransactionsDivider != null)
                  notYetAddedPastTransactionsDivider = false;

                Widget dateDividerWidget = widget.includeDateDivider == false ||
                        groupsByDay == false
                    ? SizedBox.shrink()
                    : CollapseFutureTransactions(
                        alwaysExpanded:
                            enableFutureTransactionsDivider == false,
                        dateToCompare: currentTransactionDate,
                        child: DateDivider(
                            useHorizontalPaddingConstrained:
                                widget.useHorizontalPaddingConstrained,
                            color: widget.dateDividerColor,
                            date: currentTransactionDate,
                            afterDate: daysDifference >= 0 ||
                                    widget.showNumberOfDaysUntilForFutureDates ==
                                        false
                                ? ""
                                : " • " +
                                    (daysDifference * -1).toString() +
                                    " " +
                                    (daysDifference * -1 == 1
                                        ? "day".tr()
                                        : "days".tr()),
                            info:
                                appStateSettings["netSpendingDayTotal"] == true
                                    ? convertToMoney(
                                        currencyKey: totalsCurrency,
                                        decimals: widget.account?.decimals,
                                        Provider.of<AllWallets>(context),
                                        netSpent,
                                      )
                                    : transactionListForDay.length > 1
                                        ? convertToMoney(
                                            currencyKey: totalsCurrency,
                                            decimals: widget.account?.decimals,
                                            Provider.of<AllWallets>(context),
                                            totalSpentForDay)
                                        : ""),
                      );

                bool isAbove = daysAbove?.contains(currentTransactionDate) ?? false;
                List<TransactionWithCategory> entriesOfDay = transactionListForDay;
                List<Widget> rowsOfDay() => [
                      for (TransactionWithCategory item in entriesOfDay)
                        createTransactionEntry(item, enableFutureTransactionsDivider),
                    ];
                // The rows of a day above are only created when the day is built.
                late final List<Widget> items = isAbove
                    ? [Builder(builder: (context) => Column(children: rowsOfDay()))]
                    : rowsOfDay();

                if (widget.renderType == TransactionEntriesRenderType.slivers) {
                  if (pastTransactionsDivider != null) {
                    sectionsOut.add(
                      Section()
                        ..expanded = true
                        ..header = SizedBox()
                        ..items = [pastTransactionsDivider],
                    );
                  }
                  sectionsOut.add(
                    Section()
                      ..expanded = true
                      ..header = Transform.translate(
                        offset: Offset(0, -1),
                        child: dateDividerWidget,
                      )
                      ..items = items
                      ..passed = isAbove
                          ? (Section()
                            ..expanded = true
                            ..header = SizedBox.shrink()
                            ..items = [passedDays.next(transactionListForDay.length)])
                          : null,
                  );
                } else if (widget.renderType ==
                    TransactionEntriesRenderType.sliversNotSticky) {
                  if (pastTransactionsDivider != null) {
                    widgetsOut.add(pastTransactionsDivider);
                  }
                  // A day above is one child of the list, also once it is built, so that the others keep their index.
                  if (isAbove) {
                    Widget passed = passedDays.next(transactionListForDay.length);
                    widgetsOut.add(ValueListenableBuilder(
                      valueListenable: daysAbove!,
                      builder: (context, passing, child) => passing ? passed : child!,
                      child: Column(children: [dateDividerWidget, ...items]),
                    ));
                  } else {
                    widgetsOut.addAll([dateDividerWidget, ...items]);
                  }
                } else if (widget.renderType ==
                    TransactionEntriesRenderType.implicitlyAnimatedSlivers) {
                  if (pastTransactionsDivider != null)
                    widgetsOut.add(
                        SliverToBoxAdapter(child: pastTransactionsDivider));
                  widgetsOut.add(
                    SliverWhenNear(
                      key: ValueKey(currentTransactionDate),
                      extent: dayExtent(transactionListForDay.length),
                      sliver: SliverStickyHeader(
                        header: Transform.translate(
                            offset: Offset(0, -1),
                            child: transactionListForDay.length > 0
                                ? widget.includeDateDivider == false
                                    ? SizedBox.shrink()
                                    : dateDividerWidget
                                : SizedBox.shrink()),
                        sticky: true,
                        sliver:
                            SliverImplicitlyAnimatedList<TransactionWithCategory>(
                          spawnIsolate: false,
                          items: transactionListForDay,
                          itemKey: (item) => ValueKey(item.transaction.transactionPk),
                          areItemsTheSame: (a, b) =>
                              a.transaction.transactionPk ==
                              b.transaction.transactionPk,
                          insertDuration: Duration(milliseconds: 500),
                          removeDuration: Duration(milliseconds: 500),
                          updateDuration: Duration(milliseconds: 500),
                          itemBuilder: (BuildContext context,
                              Animation<double> animation,
                              TransactionWithCategory item,
                              int index) {
                            return SizeFadeTransition(
                              sizeFraction: 0.7,
                              curve: Curves.easeInOut,
                              animation: animation,
                              child: createTransactionEntry(item, enableFutureTransactionsDivider),
                            );
                          },
                        ),
                      ),
                    ),
                  );
                } else if (widget.renderType ==
                        TransactionEntriesRenderType.nonSlivers ||
                    widget.renderType ==
                        TransactionEntriesRenderType
                            .implicitlyAnimatedNonSlivers) {
                  if (pastTransactionsDivider != null)
                    widgetsOut.add(pastTransactionsDivider);
                  widgetsOut.add(dateDividerWidget);
                  for (TransactionWithCategory item in transactionListForDay) {
                    widgetsOut.add(
                        createTransactionEntry(item, enableFutureTransactionsDivider));
                  }
                }

                currentDate = null;
                transactionListForDay = [];
                totalSpent += totalSpentForDayWithBalanceCorrection;
                if (oldestFirst == false) {
                  netSpent = netSpent - totalSpentForDayWithBalanceCorrection;
                }
                totalSpentForDay = 0;
                totalSpentForDayWithBalanceCorrection = 0;
              }
            }
            currentTotalIndex++;
          }

          if (widget.showTotalCashFlow) {
            totalCashFlowWidget = Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Column(
                  children: [
                    Padding(
                      padding: const EdgeInsetsDirectional.only(
                        start: 10,
                        end: 10,
                        top: 13,
                        bottom: 8,
                      ),
                      child: TextFont(
                        text: "total-cash-flow".tr() +
                            ": " +
                            convertToMoney(
                                currencyKey: totalsCurrency,
                                decimals: widget.account?.decimals,
                                Provider.of<AllWallets>(context), totalSpent) +
                            "\n" +
                            totalNumberTransactions.toString() +
                            " " +
                            (totalNumberTransactions == 1
                                ? "transaction".tr().toLowerCase()
                                : "transactions".tr().toLowerCase()),
                        fontSize: 13,
                        textAlign: TextAlign.center,
                        textColor: getColor(context, "textLight"),
                      ),
                    ),
                    if (widget.totalCashFlowExtraWidget != null)
                      widget.totalCashFlowExtraWidget!,
                  ],
                ),
              ],
            );
            if (widget.renderType != TransactionEntriesRenderType.slivers) {
              widgetsOut.add(totalCashFlowWidget);
            }
          }

          if (totalNumberTransactionsAll > totalNumberTransactions)
            viewAllTransactionsWidget = Padding(
              padding: EdgeInsetsDirectional.only(top: 7),
              child: Center(
                child: ViewAllTransactionsButton(
                  onPress: () {
                    setState(() {
                      loadAll = true;
                    });
                  },
                ),
              ),
            );
          if (widget.renderType != TransactionEntriesRenderType.slivers) {
            widgetsOut.add(viewAllTransactionsWidget);
          }

          Widget futureTransactionsDivider = enableFutureTransactionsDivider
              ? Padding(
                  padding: widget.enableSpendingSummary
                      ? const EdgeInsetsDirectional.only(top: 5)
                      : EdgeInsetsDirectional.zero,
                  child: FutureTransactionsDivider(
                    listID: widget.listID,
                    futureTransactionPks: futureTransactionPks,
                    useHorizontalPaddingConstrained:
                        widget.useHorizontalPaddingConstrained,
                  ),
                )
              : SizedBox.shrink();

          widgetsOut.insert(0, futureTransactionsDivider);

          if (widget.enableSpendingSummary)
            widgetsOut.insert(
              0,
              TransactionsEntriesSpendingSummary(
                show: widget.showSpendingSummary,
                netSpending: totalIncome + totalExpense,
                income: totalIncome,
                expense: totalExpense,
                onLongPress: widget.onLongPressSpendingSummary,
                dateTimeRange: widget.startDay != null && widget.endDay != null
                    ? DateTimeRange(
                        start: widget.startDay!, end: widget.endDay!)
                    : null,
              ),
            );

          if (widget.renderType == TransactionEntriesRenderType.slivers) {
            return withFutureRows(MultiSliver(
              children: [
                SliverToBoxAdapter(child: futureTransactionsDivider),
                if (daysAbove == null)
                  expandableDays(sectionsOut)
                else
                  ValueListenableBuilder(
                    valueListenable: daysAbove,
                    builder: (context, passing, _) => expandableDays(
                        passing ? [for (Section day in sectionsOut) day.passed ?? day] : sectionsOut),
                  ),
                SliverToBoxAdapter(
                  child: totalCashFlowWidget,
                ),
                SliverToBoxAdapter(
                  child: viewAllTransactionsWidget,
                ),
              ],
            ));
          } else if (widget.renderType ==
              TransactionEntriesRenderType.sliversNotSticky) {
            return withFutureRows(SliverList(
              delegate: SliverChildBuilderDelegate(
                (BuildContext context, int index) {
                  return widgetsOut[index];
                },
                childCount: widgetsOut.length,
                addAutomaticKeepAlives: false,
              ),
            ));
          } else if (widget.renderType ==
              TransactionEntriesRenderType.implicitlyAnimatedSlivers) {
            return withFutureRows(MultiSliver(children: widgetsOut));
          } else if (widget.renderType ==
              TransactionEntriesRenderType.implicitlyAnimatedNonSlivers) {
            return withFutureRows(ImplicitlyAnimatedList<Widget>(
              spawnIsolate: false,
              items: widgetsOut,
              itemKey: (item) => item.key,
              areItemsTheSame: (a, b) => a.key.toString() == b.key.toString(),
              insertDuration: Duration(milliseconds: 500),
              removeDuration: Duration(milliseconds: 500),
              updateDuration: Duration(milliseconds: 500),
              itemBuilder: (BuildContext context, Animation<double> animation,
                  Widget item, int index) {
                return SizeFadeTransition(
                  sizeFraction: 0.7,
                  curve: Curves.easeInOut,
                  animation: animation,
                  child: item,
                );
              },
              physics: ClampingScrollPhysics(),
              shrinkWrap: true,
            ));
          } else if (widget.renderType ==
              TransactionEntriesRenderType.nonSlivers) {
            return withFutureRows(ListView(
              scrollDirection: Axis.vertical,
              children: widgetsOut,
              shrinkWrap: true,
              physics: ClampingScrollPhysics(),
              padding: EdgeInsetsDirectional.zero,
            ));
          }
        } else {
          Widget ghostTransactions = Column(
            children: [
              for (int i = 0; i < 5 + random.nextInt(5); i++)
                GhostTransactions(
                  i: random.nextInt(100),
                  useHorizontalPaddingConstrained:
                      widget.useHorizontalPaddingConstrained,
                ),
            ],
          );
          if (widget.renderType == TransactionEntriesRenderType.slivers ||
              widget.renderType ==
                  TransactionEntriesRenderType.implicitlyAnimatedSlivers ||
              widget.renderType ==
                  TransactionEntriesRenderType.sliversNotSticky) {
            return SliverToBoxAdapter(child: ghostTransactions);
          } else if (widget.renderType ==
                  TransactionEntriesRenderType.nonSlivers ||
              widget.renderType ==
                  TransactionEntriesRenderType.implicitlyAnimatedNonSlivers) {
            return ghostTransactions;
          }
        }
        return SizedBox.shrink();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    _keptRows.clear();
    if (appStateSettings["netSpendingDayTotal"] == false ||
        groupsByDay == false) return transactionEntryListBuilder(null);
    return TabStreamBuilder<double?>(
      // Use a reference point and subtract the totals of the transactions from this reference point to
      // get the net at that point in time
      //
      // Ideally we refactor all the queries so they only rely on the search filters!

      stream: database.watchTotalNetBeforeStartDateTransactionCategoryWithDay(
        end: widget.endDay == null &&
                widget.searchFilters?.dateTimeRange?.end == null
            ? null
            : (widget.endDay ??
                    widget.searchFilters?.dateTimeRange?.end ??
                    DateTime.now())
                //Add one because want the total from the start of the next day because we get everything BEFORE this date,
                // Only add one if not a budget! because a different query is used if it is a budget
                .justDay(dayOffset: widget.budget == null ? 1 : 0),
        start: widget.startDay,
        allWallets: Provider.of<AllWallets>(context),
        search: widget.search,
        categoryFks: widget.categoryFks,
        categoryFksExclude: widget.categoryFksExclude,
        walletFks: widget.walletFks,
        budgetTransactionFilters: widget.budgetTransactionFilters,
        memberTransactionFilters: widget.memberTransactionFilters,
        member: widget.member,
        onlyShowTransactionsBelongingToBudgetPk:
            widget.onlyShowTransactionsBelongingToBudgetPk,
        searchFilters: widget.searchFilters,
        limit: widget.limit,
        budget: widget.budget,
      ),
      builder: (context, snapshotNetTotal) {
        if (snapshotNetTotal.hasData == false) if (widget.renderType ==
                TransactionEntriesRenderType.slivers ||
            widget.renderType ==
                TransactionEntriesRenderType.implicitlyAnimatedSlivers ||
            widget.renderType == TransactionEntriesRenderType.sliversNotSticky)
          return SliverToBoxAdapter(
            child: SizedBox.shrink(),
          );
        else
          return SizedBox.shrink();
        return transactionEntryListBuilder(snapshotNetTotal.data);
      },
    );
  }
}

class PastTransactionsDivider extends StatelessWidget {
  const PastTransactionsDivider(
      {required this.useHorizontalPaddingConstrained, super.key});
  final bool useHorizontalPaddingConstrained;

  @override
  Widget build(BuildContext context) {
    Color color = appStateSettings["materialYou"]
        ? dynamicPastel(
            context, Theme.of(context).colorScheme.secondaryContainer,
            amountDark: 0.5, amountLight: 0)
        : getColor(context, "canvasContainer");
    return AnimatedPadding(
      duration: const Duration(milliseconds: 425),
      curve: Curves.fastOutSlowIn,
      padding: EdgeInsetsDirectional.only(
        top: FutureRows.collapsedOf(context) ? 0 : 8,
      ),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(bottom: 3),
        child: Tappable(
          color: color,
          child: Padding(
            padding: EdgeInsetsDirectional.symmetric(
              horizontal: useHorizontalPaddingConstrained == false
                  ? 0
                  : getHorizontalPaddingConstrained(context),
            ),
            child: Padding(
              padding: EdgeInsetsDirectional.symmetric(
                  horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextFont(
                      text: "past-transactions".tr(),
                      maxLines: 1,
                      textAlign: TextAlign.start,
                      fontSize: 15,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class FutureTransactionsDivider extends StatelessWidget {
  const FutureTransactionsDivider(
      {required this.listID,
      required this.futureTransactionPks,
      required this.useHorizontalPaddingConstrained,
      super.key});
  final String? listID;
  final Set<String> futureTransactionPks;
  final bool useHorizontalPaddingConstrained;

  @override
  Widget build(BuildContext context) {
    Color color = appStateSettings["materialYou"]
        ? dynamicPastel(
            context, Theme.of(context).colorScheme.secondaryContainer,
            amountDark: 0.5, amountLight: 0)
        : getColor(context, "canvasContainer");
    return Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 3),
      child: Tappable(
        onTap: () {
          FutureRows.toggle(context);
        },
        color: color,
        child: Padding(
          padding: EdgeInsetsDirectional.symmetric(
            horizontal: useHorizontalPaddingConstrained == false
                ? 0
                : getHorizontalPaddingConstrained(context),
          ),
          child: Padding(
            padding: EdgeInsetsDirectional.only(start: 16),
            child: Builder(
                builder: (context) {
                  bool collapsed = FutureRows.collapsedOf(context);
                  return Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            Expanded(
                              child: TextFont(
                                text: "future-transactions".tr(),
                                maxLines: 1,
                                textAlign: TextAlign.start,
                                fontSize: 15,
                              ),
                            ),
                            ValueListenableBuilder(
                                valueListenable: globalSelectedID.select(
                                    (controller) =>
                                        (controller.value[listID] ?? [])
                                            .length),
                                builder: (context, _, __) {
                                  int count = (globalSelectedID.value[listID] ??
                                          [])
                                      .where((item) =>
                                          futureTransactionPks.contains(item))
                                      .length;

                                  return AnimatedOpacity(
                                    key: ValueKey("HiddenText"),
                                    duration: const Duration(milliseconds: 425),
                                    opacity: collapsed ? 1 : 0,
                                    child: AnimatedSizeSwitcher(
                                      child: count > 0
                                          ? TextFont(
                                              key: ValueKey("SelectedText"),
                                              text: addAmountToString(
                                                "",
                                                count,
                                                extraText: "selected".tr(),
                                                addCommaWithExtraText: false,
                                              ),
                                              maxLines: 1,
                                              textAlign: TextAlign.start,
                                              fontSize: 14,
                                              textColor:
                                                  getColor(context, "black"),
                                            )
                                          : TextFont(
                                              text: addAmountToString(
                                                "",
                                                futureTransactionPks.length,
                                                extraText: "hidden".tr(),
                                                addCommaWithExtraText: false,
                                              ),
                                              maxLines: 1,
                                              textAlign: TextAlign.start,
                                              fontSize: 14,
                                              textColor: getColor(
                                                  context, "textLight"),
                                            ),
                                    ),
                                  );
                                }),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsetsDirectional.only(
                            top: 2, bottom: 2, start: 8, end: 2),
                        child: Tappable(
                          onTap: () {
                            FutureRows.toggle(context);
                          },
                          color: Theme.of(context)
                              .colorScheme
                              .secondary
                              .withOpacity(Theme.of(context).brightness ==
                                      Brightness.dark
                                  ? 0.1
                                  : 0.2),
                          borderRadius: 5,
                          child: Padding(
                            padding: const EdgeInsetsDirectional.symmetric(
                                horizontal: 10),
                            child: AnimatedRotation(
                              turns: collapsed ? 0 : 0.5,
                              duration: const Duration(milliseconds: 425),
                              curve: Curves.fastOutSlowIn,
                              child: Icon(
                                appStateSettings["outlinedIcons"]
                                    ? Icons.arrow_drop_down_outlined
                                    : Icons.arrow_drop_down_rounded,
                                size: 30,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                }),
          ),
        ),
      ),
    );
  }
}

class Section implements ExpandableListSection<Widget> {
  late bool expanded;
  late List<Widget> items;
  late Widget header;
  // What stands in the place of the section while the list passes it (DaysAbove).
  Section? passed;

  @override
  List<Widget> getItems() {
    return items;
  }

  @override
  bool isSectionExpanded() {
    return expanded;
  }

  @override
  void setSectionExpanded(bool expanded) {
    this.expanded = expanded;
  }
}

class TransactionsEntriesSpendingSummary extends StatelessWidget {
  const TransactionsEntriesSpendingSummary({
    required this.show,
    required this.netSpending,
    required this.income,
    required this.expense,
    required this.dateTimeRange,
    this.onLongPress,
    super.key,
  });

  final bool show;
  final double netSpending;
  final double income;
  final double expense;
  final DateTimeRange? dateTimeRange;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    double borderRadius = getPlatform() == PlatformOS.isIOS ? 5 : 10;
    return AnimatedExpanded(
      axis: Axis.vertical,
      expand: show,
      child: Padding(
        padding: EdgeInsetsDirectional.symmetric(
          horizontal: getHorizontalPaddingConstrained(context) + 13,
          vertical: 5,
        ),
        child: OpenContainerNavigation(
          borderRadius: borderRadius,
          openPage: WalletDetailsPage(
            wallet: null,
            initialSearchFilters: SearchFilters(
              dateTimeRange: dateTimeRange,
            ),
          ),
          button: (openContainer) {
            return Tappable(
              borderRadius: borderRadius,
              color: appStateSettings["materialYou"]
                  ? dynamicPastel(
                      context, Theme.of(context).colorScheme.secondaryContainer,
                      amountDark: 0.5, amountLight: 0)
                  : getColor(context, "canvasContainer"),
              onTap: () {
                // setState(() {
                //   isExpanded = !isExpanded;
                // });
                openContainer();
              },
              onLongPress: onLongPress,
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(
                    vertical: 5, horizontal: 5),
                child: Row(
                  children: [
                    Expanded(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          IncomeOutcomeArrow(
                            color: getColor(context, "expenseAmount"),
                            isIncome: false,
                            iconSize: 20,
                            width: 17,
                          ),
                          Flexible(
                            child: CountNumber(
                              count: expense.abs(),
                              duration: Duration(milliseconds: 450),
                              initialCount: (0),
                              textBuilder: (number) {
                                return TextFont(
                                  text: convertToMoney(
                                      Provider.of<AllWallets>(context), number,
                                      finalNumber: expense.abs()),
                                  fontSize: 15,
                                  textColor: getColor(context, "expenseAmount"),
                                  autoSizeText: true,
                                  minFontSize: 9,
                                  maxLines: 1,
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          IncomeOutcomeArrow(
                            color: getColor(context, "incomeAmount"),
                            isIncome: true,
                            iconSize: 20,
                            width: 17,
                          ),
                          Flexible(
                            child: CountNumber(
                              count: income.abs(),
                              duration: Duration(milliseconds: 450),
                              initialCount: (0),
                              textBuilder: (number) {
                                return TextFont(
                                  text: convertToMoney(
                                      Provider.of<AllWallets>(context), number,
                                      finalNumber: income.abs()),
                                  fontSize: 15,
                                  textColor: getColor(context, "incomeAmount"),
                                  autoSizeText: true,
                                  minFontSize: 9,
                                  maxLines: 1,
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Flexible(
                            child: CountNumber(
                              count: netSpending,
                              duration: Duration(milliseconds: 450),
                              initialCount: (0),
                              textBuilder: (number) {
                                return TextFont(
                                  text: "=" +
                                      " " +
                                      convertToMoney(
                                          Provider.of<AllWallets>(context),
                                          number,
                                          finalNumber: netSpending.abs()),
                                  fontSize: 15,
                                  textColor: getColor(context, "black"),
                                  autoSizeText: true,
                                  minFontSize: 9,
                                  maxLines: 1,
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/openTransaction.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/listGrouping.dart';
import 'package:budget/struct/randomConstants.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/ghostTransactions.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntries.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart';
import 'package:budget/widgets/transactionEntry/connectorLine.dart';
import 'package:budget/widgets/transactionEntry/swipeToSplit.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionEntry/transferPairHeader.dart';
import 'package:budget/widgets/util/keptRows.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// Builds the rows of a list of transactions: groups the transactions of a day, and keeps the rows whose data stays the same.
mixin TransactionRows<T extends StatefulWidget> on State<T> {
  /// What the rows look like, and what they do.
  TransactionEntries get list;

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

  /// Forgets all rows, because something changed that they read by themselves.
  void forgetRows() => _keptRows.clear();

  /// Starts a list with the rows of [entries]. Each day of it then goes through [groupDay].
  void startRows(Iterable<TransactionWithCategory> entries) {
    groupedRoles = {};
    rowsWithLinked = {};
    _neighbours = {};
    AllComposites newComposites = allCompositesOf(context);
    if (!identical(newComposites, composites)) _keptRows.clear();
    composites = newComposites;
    _keptRows.keepOnly(entries.map((entry) => entry.transaction.transactionPk));
  }

  /// Forgets the rows that aren't among [entries] once there are many of them, for a list that drops what is far from the
  /// screen.
  void forgetFarRows(Iterable<TransactionWithCategory> entries) {
    if (_neighbours.length < _mostFarRows) return;
    Set<String> pks = {for (TransactionWithCategory entry in entries) entry.transaction.transactionPk};
    _keptRows.keepOnly(pks);
    for (Map<String, Object> rows in [groupedRoles, rowsWithLinked, _neighbours]) {
      rows.removeWhere((pk, _) => !pks.contains(pk));
    }
  }

  static const int _mostFarRows = 4000;

  /// Returns the transactions of one day, or of a whole flat list, in the order of their rows. A flat list is one group,
  /// so the two legs of a transfer, and the items of a composite, stay together in every order, at the place of the entry
  /// that sorts first.
  List<TransactionWithCategory> groupDay(List<TransactionWithCategory> entries) {
    List<ListGroupedEntry<TransactionWithCategory>> grouped = groupListEntries<TransactionWithCategory>(
      entries,
      (item) => item.transaction,
      composites,
      groupTransfers: appStateSettings["balanceTransferGroupTransfers"] != false,
    );
    for (ListGroupedEntry<TransactionWithCategory> entry in grouped) {
      String pk = entry.item.transaction.transactionPk;
      if (entry.role != ListEntryRole.single || entry.compositePk != null) groupedRoles[pk] = entry;
      if (entry.role == ListEntryRole.single && entry.linkedBelow) rowsWithLinked[pk] = entry;
    }
    List<TransactionWithCategory> ordered = [for (ListGroupedEntry<TransactionWithCategory> entry in grouped) entry.item];
    _noteNeighbours(ordered);
    return ordered;
  }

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
        listID: list.listID,
        allowSelect: list.allowSelect,
        onSelected: (Transaction transaction, bool selected) {
          list.onSelected?.call(transaction, selected);
        },
        useHorizontalPaddingConstrained: list.useHorizontalPaddingConstrained,
        enableFutureTransactionsDivider: enableFutureTransactionsDivider,
        containerColor: list.transactionBackgroundColor,
        showMainCurrency: list.account == null,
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
      showMainCurrency: list.account == null,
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
      categoryTintColor: list.categoryTintColor,
      useHorizontalPaddingConstrained: list.useHorizontalPaddingConstrained,
      containerColor: list.transactionBackgroundColor,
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
        list.onSelected?.call(transaction, selected);
      },
      listID: list.listID,
      allowSelect: list.allowSelect,
      showObjectivePercentage: list.showObjectivePercentage,
      allowOpenIntoObjectiveLoanPage: list.allowOpenIntoObjectiveLoanPage,
      showExcludedBudgetTag: list.showExcludedBudgetTag,
      enableFutureTransactionsDivider: enableFutureTransactionsDivider,
    );
    // Draws the line of linked rows in the column under the icon of a plain row: the row's 13 of padding, the 8
    // inside it and the middle of the icon.
    Widget withLine(String key, LinkedRowPart part) => LinkedRowLine(
          key: ValueKey(key + item.transaction.transactionPk),
          part: part,
          start: getHorizontalPaddingConstrained(context,
                  enabled: list.useHorizontalPaddingConstrained) +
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
        listID: list.listID,
        enabled: list.allowSelect,
        horizontalPadding: getHorizontalPaddingConstrained(context,
                enabled: list.useHorizontalPaddingConstrained) +
            13,
        onSplit: () => openSplitEditor(context, item.transaction),
        child: row,
      );
    }
    return row;
  }

  /// What stands in the place of a list without rows.
  Widget noRows() {
    return Column(
      children: [
        if (list.showNoResults)
          NoResults(
            message: list.noResultsMessage ??
                "no-transactions-within-time-range".tr() +
                    "." +
                    (list.budget != null
                        ? ("\n" +
                            "(" +
                            getWordedDateShortMore(
                                list.startDay ?? DateTime.now()) +
                            " – " +
                            getWordedDateShortMore(
                                list.endDay ?? DateTime.now()) +
                            ")")
                        : ""),
            tintColor:
                Theme.of(context).colorScheme.primary.withOpacity(0.6),
            noSearchResultsVariation: list.noSearchResultsVariation,
            padding: list.noResultsPadding,
          ),
        if (list.noResultsExtraWidget != null)
          list.noResultsExtraWidget!,
      ],
    );
  }

  /// The total of [count] transactions, below the last of them.
  Widget totalCashFlow(double total, int count, String? currency) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Flexible(
          child: Column(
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
                          currencyKey: currency,
                          decimals: list.account?.decimals,
                          Provider.of<AllWallets>(context), total) +
                      "\n" +
                      count.toString() +
                      " " +
                      (count == 1
                          ? "transaction".tr().toLowerCase()
                          : "transactions".tr().toLowerCase()),
                  fontSize: 13,
                  textAlign: TextAlign.center,
                  textColor: getColor(context, "textLight"),
                ),
              ),
              if (list.totalCashFlowExtraWidget != null)
                list.totalCashFlowExtraWidget!,
            ],
          ),
        ),
      ],
    );
  }

  /// What stands in the place of the rows while they load.
  Widget loadingRows() {
    return Column(
      children: [
        for (int i = 0; i < 5 + random.nextInt(5); i++)
          GhostTransactions(
            i: random.nextInt(100),
            useHorizontalPaddingConstrained:
                list.useHorizontalPaddingConstrained,
          ),
      ],
    );
  }
}

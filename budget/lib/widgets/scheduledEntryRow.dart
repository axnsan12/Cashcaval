import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/openTransaction.dart' show openCompositeEditor;
import 'package:budget/pages/subscriptionsPage.dart'
    show SelectedSubscriptionsType, UpcomingTransactionDateHeader;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/listGrouping.dart';
import 'package:budget/struct/scheduledEntries.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/transactionEntry/compositeRows.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';
import 'package:budget/widgets/watchAllWallets.dart' show allCompositesOf;
import 'package:flutter/material.dart';

// One entry of the Scheduled and Subscriptions pages under its due date: a transaction, or an itemized one with its
// items and the rows that its transfer items name.
class ScheduledEntryRow extends StatelessWidget {
  const ScheduledEntryRow({
    required this.entry,
    required this.selectedType,
    required this.listID,
    super.key,
  });
  final ScheduledEntry entry;
  final SelectedSubscriptionsType? selectedType;
  final String listID;

  Widget plainRow(BuildContext context, Transaction transaction, {Widget? aboveWidget}) =>
      TransactionEntry(
        aboveWidget: aboveWidget,
        openPage: AddTransactionPage(
          transaction: transaction,
          routesToPopAfterDelete: RoutesToPopAfterDelete.One,
        ),
        transaction: transaction,
        otherSideChip: otherSideChipLabel(context, allCompositesOf(context), transaction),
        listID: listID,
      );

  @override
  Widget build(BuildContext context) {
    Widget heading = UpcomingTransactionDateHeader(
      selectedType: selectedType,
      transaction: entry.summed,
    );
    String? compositePk = entry.compositePk;
    if (compositePk == null) return plainRow(context, entry.first, aboveWidget: heading);
    return TabStreamBuilder<Map<String, TransactionCategory>>(
      stream: database.watchAllCategoriesIndexed(),
      builder: (context, snapshot) {
        Map<String, TransactionCategory>? categories = snapshot.data;
        if (categories == null) return const SizedBox.shrink();
        List<TransactionWithCategory> items = [
          for (Transaction t in entry.rows)
            if (categories[t.categoryFk] != null)
              TransactionWithCategory(
                  category: categories[t.categoryFk]!,
                  subCategory: categories[t.subCategoryFk],
                  transaction: t,
                  objectiveLoan: null)
        ];
        return Column(
          children: [
            for (int i = 0; i < items.length; i++)
              CompositeListEntry(
                key: ValueKey(items[i].transaction.transactionPk),
                entry: ListGroupedEntry(
                  items[i],
                  i == 0 ? ListEntryRole.compositeHeader : ListEntryRole.compositeItem,
                  compositePk: compositePk,
                  listedItems: items,
                  lastItem: i == items.length - 1,
                ),
                composites: allCompositesOf(context),
                aboveHeader: i == 0 ? heading : null,
                listID: listID,
                onHeaderTap: () => openCompositeEditor(context, compositePk),
                openItem: (item) => openCompositeEditor(context, compositePk,
                    itemPk: item.transaction.transactionPk),
              ),
            for (Transaction leg in entry.legs) plainRow(context, leg),
          ],
        );
      },
    );
  }
}

import 'dart:convert';
import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart' hide AppSettings;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/openTransaction.dart' show openStoredTransaction;
import 'package:budget/struct/compositeTransactions.dart' 
    show balanceCorrectionCategoryPk, restoreDeletedTransaction;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/dateDivider.dart';
import 'package:budget/widgets/fab.dart';
import 'package:budget/widgets/fadeIn.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/selectedTransactionsAppBar.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionEntry/transactionLabel.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/storage/errorForLog.dart';

List<MapEntry<String, Transaction>> recentlyDeletedTransactions = [];

// Cashcaval: for each deleted item of a receipt, the key of the row that took up its amount, or null when
// the receipt's total changed by it. Restoring the item takes the amount back from there. An item that
// Cashcaval 7.1.0 or an earlier version deleted has no entry.
Map<String, String?> deletedAmountHolders = {};

void rememberDeletedAmounts(Iterable<String> transactionPks, String? holderPk) {
  for (String pk in transactionPks) {
    deletedAmountHolders[pk] = holderPk;
  }
  saveRecentlyDeletedTransactions();
}

// Cashcaval: the words that were turned off in the note of each deleted transaction, with their sigil. Restoring it
// turns them off again. A transaction that an older version deleted has no entry.
Map<String, Set<String>> deletedOffWords = {};

// Cashcaval: the tags and people of each deleted item of a receipt, as their links. It can have them by the note of the
// receipt, so restoring it without the receipt writes their words into its own note.
Map<String, Set<String>> deletedLinks = {};

// Cashcaval: the deleted transactions that the activity log leaves out, because the app deleted them on its
// own: the Not itemized amount of a receipt whose items make up the total.
Set<String> hiddenDeletions = {};

// Cashcaval: what the activity log calls a deleted row without a title of its own: the name of its receipt.
Map<String, String> deletedTitles = {};

// Cashcaval: for the deleted row of an account that paid a part of a purchase, what brings the part back.
Map<String, DeletedPart> deletedParts = {};

// The item that stood for the part, and what the part was: of the price, in its currency. `survivorPk` is the plain
// transaction that the purchase became, when no other part was left. `offPrice` says that the part came off the price, and
// not that the purchase's own account paid it as well.
typedef DeletedPart = ({String itemPk, String compositePk, double amount, String? survivorPk, bool offPrice});

void rememberDeletedPart(String transactionPk, DeletedPart part) {
  deletedParts[transactionPk] = part;
  saveRecentlyDeletedTransactions();
}

void hideDeletedTransaction(String transactionPk) {
  hiddenDeletions.add(transactionPk);
  saveRecentlyDeletedTransactions();
}

void addTransactionToRecentlyDeleted(Transaction transaction,
    {bool save = true, Set<String> offWords = const {}, Set<String> links = const {}, String? title}) {
  // Cashcaval: a transaction that was restored and deleted again comes back as it was last.
  recentlyDeletedTransactions
      .removeWhere((entry) => entry.key == transaction.transactionPk);
  deletedAmountHolders.remove(transaction.transactionPk);
  hiddenDeletions.remove(transaction.transactionPk);
  deletedParts.remove(transaction.transactionPk);
  deletedTitles.remove(transaction.transactionPk);
  if (title != null) deletedTitles[transaction.transactionPk] = title;
  deletedOffWords[transaction.transactionPk] = offWords;
  deletedLinks[transaction.transactionPk] = transaction.compositeFk == null ? const {} : links;
  while (recentlyDeletedTransactions.length >= 50) {
    recentlyDeletedTransactions.removeAt(0);
  }
  recentlyDeletedTransactions
      .add(MapEntry(transaction.transactionPk, transaction));
  if (save) saveRecentlyDeletedTransactions();
}

Transaction? getTransactionFromRecentlyDeleted(String transactionPk) {
  for (final entry in recentlyDeletedTransactions) {
    if (entry.key == transactionPk) {
      return entry.value;
    }
  }
  return null;
}

Future<void> saveRecentlyDeletedTransactions() async {
  List<Map<String, dynamic>> encodedData = recentlyDeletedTransactions
      .map((entry) => {
            'key': entry.key,
            'value': entry.value.toJson(),
            if (deletedAmountHolders.containsKey(entry.key))
              'amountHolder': deletedAmountHolders[entry.key],
            if (hiddenDeletions.contains(entry.key)) 'hidden': true,
            if (deletedOffWords[entry.key]?.isNotEmpty == true)
              'offWords': deletedOffWords[entry.key]!.toList(),
            if (deletedLinks[entry.key]?.isNotEmpty == true)
              'links': deletedLinks[entry.key]!.toList(),
            if (deletedTitles[entry.key] case String title) 'title': title,
            if (deletedParts[entry.key] case DeletedPart part)
              'part': {
                'item': part.itemPk,
                'composite': part.compositePk,
                'amount': part.amount,
                'survivor': part.survivorPk,
                'offPrice': part.offPrice,
              },
          })
      .toList();
  String jsonString = jsonEncode(encodedData);
  await sharedPreferences.setString("recentlyDeletedTransactions", jsonString);
}

Future<void> loadRecentlyDeletedTransactions() async {
  String? jsonString =
      sharedPreferences.getString("recentlyDeletedTransactions");

  if (jsonString != null) {
    try {
      List<dynamic> decodedData = jsonDecode(jsonString);
      recentlyDeletedTransactions = decodedData
          .map((entry) => MapEntry<String, Transaction>(
                entry['key'] as String,
                Transaction.fromJson(entry['value'] as Map<String, dynamic>),
              ))
          .toList();
      deletedAmountHolders = {
        for (dynamic entry in decodedData)
          if ((entry as Map).containsKey('amountHolder'))
            entry['key'] as String: entry['amountHolder'] as String?,
      };
      hiddenDeletions = {
        for (dynamic entry in decodedData)
          if ((entry as Map)['hidden'] == true) entry['key'] as String,
      };
      deletedOffWords = {
        for (dynamic entry in decodedData)
          if ((entry as Map)['offWords'] case List words)
            entry['key'] as String: {for (Object? word in words) word.toString()},
      };
      deletedLinks = {
        for (dynamic entry in decodedData)
          if ((entry as Map)['links'] case List links)
            entry['key'] as String: {for (Object? link in links) link.toString()},
      };
      deletedTitles = {
        for (dynamic entry in decodedData)
          if ((entry as Map)['title'] case String title) entry['key'] as String: title,
      };
      deletedParts = {
        for (dynamic entry in decodedData)
          if ((entry as Map)['part'] case Map part)
            entry['key'] as String: (
              itemPk: part['item'] as String,
              compositePk: part['composite'] as String,
              amount: (part['amount'] as num).toDouble(),
              survivorPk: part['survivor'] as String?,
              offPrice: part['offPrice'] == true,
            ),
      };
    } catch (e) {
      print("Error loading recently deleted transactions: " + errorForLog(e));
    }
  }
}

void restoreTransaction(
    BuildContext context, DeleteLog deleteLog, Transaction transaction) async {
  if (await database.getCategoryInstanceOrNull(transaction.categoryFk) ==
      null) {
    openPopup(
      context,
      title: "category-not-available".tr(),
      description: "the-original-category-has-been-deleted".tr(),
      onSubmitLabel: "ok".tr(),
      onSubmit: () async {
        popRoute(context);
      },
      icon: appStateSettings["outlinedIcons"]
          ? Icons.search_off_outlined
          : Icons.search_off_rounded,
    );
  } else {
    String transactionLabel =
        deletedTitles[transaction.transactionPk] ?? await getTransactionLabel(transaction);
    openPopup(
      context,
      title: "restore-transaction".tr(),
      subtitle: transactionLabel,
      onCancelLabel: "cancel".tr(),
      onCancel: () => popRoute(context),
      onSubmitLabel: "restore".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.restore_page_outlined
          : Icons.restore_page_rounded,
      onSubmit: () async {
        try {
          await restoreDeletedTransaction(database, transaction);
          await database.deleteDeleteLog(deleteLog.deleteLogPk);
          openSnackbar(
            SnackbarMessage(
              title: "transaction-restored".tr(),
              description: transactionLabel,
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.restore_page_outlined
                  : Icons.restore_page_rounded,
            ),
          );
        } catch (e) {
          openSnackbar(
            SnackbarMessage(
              title: "error-restoring".tr(),
              description: e.toString(),
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.warning_outlined
                  : Icons.warning_rounded,
            ),
          );
        }

        popRoute(context);
      },
    );
  }
}

class ActivityPage extends StatefulWidget {
  const ActivityPage({super.key});

  @override
  State<ActivityPage> createState() => ActivityPageState();
}

class ActivityPageState extends State<ActivityPage> {
  GlobalKey<PageFrameworkState> pageState = GlobalKey();
  String pageId = "ActivityLog";

  void scrollToTop() {
    pageState.currentState?.scrollToTop();
  }

  @override
  Widget build(BuildContext context) {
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
        dragDownToDismiss: true,
        title: "activity-log".tr(),
        listID: pageId,
        floatingActionButton: AnimateFABDelayed(
          fab: AddFAB(
            tooltip: "add-transaction".tr(),
            openPage: AddTransactionPage(
              routesToPopAfterDelete: RoutesToPopAfterDelete.None,
            ),
          ),
        ),
        slivers: [
          StreamBuilder<List<TransactionActivityLog>>(
            stream: database.watchAllTransactionActivityLog(limit: 30),
            builder: (context, snapshot1) {
              return Container(
                child: StreamBuilder<List<TransactionActivityLog>>(
                  stream:
                      database.watchAllTransactionDeleteActivityLog(limit: 30),
                  builder: (context, snapshot2) {
                    // print(snapshot1.data);
                    // print(snapshot2.data);
                    if (snapshot1.hasData == false &&
                        snapshot2.hasData == false) {
                      return SliverToBoxAdapter();
                    }
                    List<TransactionActivityLog> activityLogList = [
                      ...(snapshot1.data ?? []),
                      ...(snapshot2.data ?? [])
                    ]..sort((a, b) => b.dateTime.compareTo(a.dateTime));
                    if (activityLogList.length <= 0) {
                      return SliverToBoxAdapter(
                        child: Center(
                          child:
                              NoResults(message: "no-transactions-found".tr()),
                        ),
                      );
                    }
                    return SliverList(
                      delegate: SliverChildBuilderDelegate(
                        childCount: activityLogList.length,
                        (BuildContext context, int index) {
                          TransactionActivityLog item = activityLogList[index];
                          bool wasADeletedTransaction = item.deleteLog != null;
                          // Cashcaval: a row of a receipt has the receipt's name here.
                          final Transaction? transaction = wasADeletedTransaction
                              ? item.transaction?.copyWith(
                                  name: deletedTitles[item.transaction?.transactionPk])
                              : item.transaction;
                          TransactionCategory? category =
                              item.transactionWithCategory?.category;
                          TransactionCategory? subCategory =
                              item.transactionWithCategory?.subCategory;
                          Budget? budget = item.transactionWithCategory?.budget;
                          Objective? objective =
                              item.transactionWithCategory?.objective;
                          Objective? objectiveLoan =
                              item.transactionWithCategory?.objectiveLoan;
                          Widget noTransactionFound = Padding(
                            padding: EdgeInsetsDirectional.symmetric(
                                horizontal:
                                    getHorizontalPaddingConstrained(context) +
                                        16,
                                vertical: 5),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Tappable(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .secondaryContainer
                                        .withOpacity(0.2),
                                    borderRadius: 5,
                                    child: Padding(
                                      padding:
                                          const EdgeInsetsDirectional.symmetric(
                                              vertical: 8.0, horizontal: 10),
                                      child: TextFont(
                                        text: "transaction-no-longer-available"
                                            .tr(),
                                        textColor:
                                            getColor(context, "textLight"),
                                        fontSize: 15,
                                        maxLines: 2,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                          Widget transactionEntry = transaction != null
                              ? Tappable(
                                  color: Colors.transparent,
                                  // Disable required for iOS so we can still use the pointer
                                  disable: wasADeletedTransaction == false,
                                  onTap: wasADeletedTransaction
                                      ? () {
                                          if (wasADeletedTransaction &&
                                              item.deleteLog != null &&
                                              item.transaction != null)
                                            restoreTransaction(
                                              context,
                                              item.deleteLog!,
                                              item.transaction!,
                                            );
                                        }
                                      : null,

                                  child: Opacity(
                                    opacity: wasADeletedTransaction ? 0.4 : 1,
                                    child: IgnorePointer(
                                      ignoring: wasADeletedTransaction,
                                      child: TransactionEntry(
                                        containerColor: wasADeletedTransaction
                                            ? Colors.transparent
                                            : null,
                                        openPage: AddTransactionPage(
                                          transaction: transaction,
                                          routesToPopAfterDelete:
                                              RoutesToPopAfterDelete.One,
                                        ),
                                        onOpen: transaction.compositeFk == null &&
                                                transaction.categoryFk !=
                                                    balanceCorrectionCategoryPk
                                            ? null
                                            : () => openStoredTransaction(
                                                context, transaction),
                                        transaction: transaction,
                                        category: category,
                                        subCategory: subCategory,
                                        budget: budget,
                                        objective: objective,
                                        objectiveLoan: objectiveLoan,
                                        listID: pageId,
                                      ),
                                    ),
                                  ),
                                )
                              : SizedBox.shrink();
                          return Column(
                            key: ValueKey(
                                (item.transaction?.transactionPk ?? "") +
                                    (item.deleteLog?.deleteLogPk ?? "")),
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              DateDivider(
                                date: transaction?.dateCreated ?? item.dateTime,
                                maxLines: 2,
                                afterDate: " • " +
                                    (wasADeletedTransaction
                                            ? "deleted"
                                            : "modified")
                                        .tr()
                                        .capitalizeFirst +
                                    " " +
                                    getTimeAgo(item.dateTime),
                              ),
                              transaction == null
                                  ? noTransactionFound
                                  : transactionEntry,
                            ],
                          );
                        },
                      ),
                    );
                  },
                ),
              );
            },
          ),
          SliverToBoxAdapter(
            child: SizedBox(height: 75),
          ),
        ],
        selectedTransactionsAppBar: SelectedTransactionsAppBar(
          pageID: pageId,
        ),
      ),
    );
  }
}

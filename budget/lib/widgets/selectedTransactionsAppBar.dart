import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/editBudgetPage.dart';
import 'package:budget/pages/editObjectivesPage.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/struct/localBackups.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/bulkEdit.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/listenableSelector.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/widgets/setNoteSheet.dart';
import 'package:budget/widgets/bulkLabelsSheet.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/moreIcons.dart';
import 'package:budget/widgets/navigationSidebar.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionEntry/transactionLabel.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:drift/drift.dart' hide Column;
import 'package:budget/widgets/watchAllWallets.dart' show allCompositesOf;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:budget/widgets/countNumber.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/pages/openTransaction.dart';
import 'package:budget/struct/compositeSelection.dart';
import 'package:budget/struct/compositeTransactions.dart'
    show canSplit, repairComposites;
import 'package:budget/struct/transactionLinks.dart' show canHaveLinked, isLinked, linkCopies;
import 'package:budget/widgets/linkPickerSheet.dart' show linkTypeIcon;
import 'package:budget/widgets/transactionLinksSection.dart'
    show changeWithLinked, openAddFee, openAddRefund, offerToMoveLinkedRows;

class SelectedTransactionsAppBar extends StatelessWidget {
  const SelectedTransactionsAppBar(
      {Key? key,
      required this.pageID,
      this.enableSettleAllButton = false,
      this.account})
      : super(key: key);

  Future shareSelectedTransactions(
      {required BuildContext context,
      required List<String> selectedTransactionPks,
      required double totalAmount,
      bool shareInsteadOfCopy = false}) async {
    AllWallets allWallets =
        Provider.of<AllWallets>(context, listen: false).unhidden;
    List<Transaction> transactions =
        await database.getTransactionsSortedFromPk(selectedTransactionPks);
    List<String> transactionOutput = [];
    for (Transaction transaction in transactions) {
      String name = await getTransactionLabel(transaction);
      String amount = convertToMoney(
          allWallets,
          transactionAmountInTotal(allWallets, transaction,
                      to: account?.currency)
                  .abs() *
              (transaction.income ? 1 : -1),
          currencyKey: account?.currency,
          decimals: account?.decimals);
      transactionOutput.add(name + "  •  " + amount);
    }
    String outString = "";
    outString += "**" +
        "total".tr() +
        "**  •  " +
        convertToMoney(allWallets, totalAmount,
            currencyKey: account?.currency, decimals: account?.decimals);
    outString += "\n" + transactionOutput.join("\n");

    if (shareInsteadOfCopy == false || kIsWeb) {
      copyToClipboard(
        outString,
        customSnackbarDescription: "transaction-details".tr(),
      );
    } else {
      shareToClipboard(outString, context: context);
    }
  }

  final String pageID;
  final bool enableSettleAllButton;
  // The account whose page shows the bar, in the account's currency. Null is the primary currency.
  final TransactionWallet? account;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: globalSelectedID
          .select((controller) => (controller.value[pageID] ?? []).length),
      builder: (context, _, __) {
        List<String> listOfIDs = globalSelectedID.value[pageID] ?? [];
        bool animateIn =
            globalSelectedID.value[pageID] != null && listOfIDs.length > 0;
        return AnimatedPositionedDirectional(
          start: 0,
          end: 0,
          duration: Duration(milliseconds: 500),
          top: animateIn ? 0 : -(MediaQuery.paddingOf(context).top + 80),
          curve: Curves.easeInOutCubic,
          child: Align(
            alignment: AlignmentDirectional.topCenter,
            child: Column(
              children: [
                Container(
                  padding: EdgeInsetsDirectional.only(
                      top: MediaQuery.paddingOf(context).top + 2),
                  decoration: BoxDecoration(
                    // borderRadius: BorderRadiusDirectional.only(
                    //   bottomstart: Radius.circular(
                    //       getIsFullScreen(context) ? 20 : 10),
                    //   bottomend: Radius.circular(
                    //       getIsFullScreen(context) ? 20 : 10),
                    // ),
                    boxShadow: boxShadowCheck(boxShadowSharp(context)),
                    color: Theme.of(context).colorScheme.secondaryContainer,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      IconButton(
                        padding: EdgeInsetsDirectional.all(15),
                        color: Theme.of(context).colorScheme.secondary,
                        icon: Icon(
                          getPlatform() == PlatformOS.isIOS
                              ? appStateSettings["outlinedIcons"]
                                  ? Icons.chevron_left_outlined
                                  : Icons.chevron_left_rounded
                              : appStateSettings["outlinedIcons"]
                                  ? Icons.arrow_back_outlined
                                  : Icons.arrow_back_rounded,
                          color: Theme.of(context).colorScheme.secondary,
                        ),
                        onPressed: () {
                          clearSelectedTransactions(pageID);
                        },
                      ),
                      Expanded(
                        child: StreamBuilder<double?>(
                          stream: database.watchTotalSpentGivenList(
                            Provider.of<AllWallets>(context),
                            listOfIDs,
                            toCurrency: account?.currency,
                          ),
                          builder: (context, snapshot) {
                            return Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Flexible(
                                  child: Builder(
                                    builder: (context) {
                                      return Transform.translate(
                                        offset: Offset(-10, 0)
                                            .withDirectionality(context),
                                        child: Tappable(
                                          color: Colors.transparent,
                                          borderRadius: 15,
                                          onTap: () =>
                                              shareSelectedTransactions(
                                            context: context,
                                            selectedTransactionPks: listOfIDs,
                                            totalAmount: snapshot.data ?? 0,
                                            shareInsteadOfCopy: true,
                                          ),
                                          onLongPress: () =>
                                              shareSelectedTransactions(
                                            context: context,
                                            selectedTransactionPks: listOfIDs,
                                            totalAmount: snapshot.data ?? 0,
                                            shareInsteadOfCopy: false,
                                          ),
                                          child: Padding(
                                            padding:
                                                const EdgeInsetsDirectional.all(
                                                    10),
                                            child: TextFont(
                                              text:
                                                  allCompositesOf(context).rowsAmong(listOfIDs).toString() +
                                                      " " +
                                                      "selected".tr(),
                                              fontSize: 17.5,
                                              textAlign: TextAlign.start,
                                              maxLines: 1,
                                              overflow: TextOverflow.fade,
                                              softWrap: false,
                                            ),
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                                CountNumber(
                                  count: snapshot.hasData ? snapshot.data! : 0,
                                  duration: Duration(milliseconds: 250),
                                  decimals: account?.decimals,
                                  initialCount: (0),
                                  textBuilder: (number) {
                                    return Transform.translate(
                                      offset: Offset(10, 0)
                                          .withDirectionality(context),
                                      child: Tappable(
                                        color: Colors.transparent,
                                        borderRadius: 15,
                                        onLongPress: () {
                                          copyAmount(
                                            Provider.of<AllWallets>(context,
                                                listen: false),
                                            (wallets) => convertToMoney(
                                              wallets,
                                              number,
                                              currencyKey: account?.currency,
                                              decimals: account?.decimals,
                                              finalNumber: snapshot.hasData
                                                  ? snapshot.data!
                                                  : 0,
                                            ),
                                          );
                                        },
                                        child: Padding(
                                          padding:
                                              const EdgeInsetsDirectional.all(
                                                  10),
                                          child: TextFont(
                                            text: convertToMoney(
                                                Provider.of<AllWallets>(
                                                    context),
                                                number,
                                                currencyKey: account?.currency,
                                                decimals: account?.decimals,
                                                finalNumber: snapshot.hasData
                                                    ? snapshot.data!
                                                    : 0),
                                            fontSize: 17.5,
                                            textAlign: TextAlign.start,
                                            maxLines: 1,
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                      SelectedTransactionsAppBarMenu(
                        pageID: pageID,
                        selectedTransactionPks: listOfIDs,
                        enableSettleAllButton: enableSettleAllButton,
                      )
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class SelectedTransactionsAppBarMenu extends StatelessWidget {
  const SelectedTransactionsAppBarMenu(
      {Key? key,
      required this.pageID,
      required this.enableSettleAllButton,
      required this.selectedTransactionPks})
      : super(key: key);

  final String pageID;
  final bool enableSettleAllButton;
  final List<String> selectedTransactionPks;

  // Copies the selection. Items copy through their composites; the other rows copy as before.
  Future duplicateTransactions(BuildContext context,
      {bool duplicateForNow = false}) async {
    List<String> others = selectedTransactionPks;
    CompositeSelection selection = await readSelection(
        database, await database.getTransactionsFromPk(selectedTransactionPks));
    Map<String, String> copies = {};
    if (selection.itemsByComposite.isNotEmpty) {
      var result = await duplicateCompositesOfSelection(database, selection,
          date: duplicateForNow ? DateTime.now() : null);
      others = result.rest;
      copies = result.copies;
    }
    if (others.isNotEmpty && context.mounted) {
      await duplicateTransactionsWithSnackbar(
        context,
        others,
        duplicateForNow: duplicateForNow,
        otherCopies: copies,
      );
    } else {
      await linkCopies(database, copies);
      openSnackbar(SnackbarMessage(
        title: duplicateForNow
            ? "created-copy-for-current-time".tr()
            : "created-copy".tr(),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.file_copy_outlined
            : Icons.file_copy_rounded,
      ));
    }
    clearSelectedTransactions(pageID);
  }

  @override
  Widget build(BuildContext context) {
    bool enableDuplicate = selectedTransactionPks.length <= 10;
    return CustomPopupMenuButton(
      showButtons: enableDoubleColumn(context),
      keepOutFirst: true,
      // There is no header taking up space, we can always keep out the delete button
      forceKeepOutFirst: true,
      items: [
        DropdownItemMenu(
          id: "delete-transactions",
          label: "delete-transactions".tr(),
          icon: Icons.delete,
          action: () async {
            dynamic result = await deleteTransactionsPopup(
              context,
              transactionPks: selectedTransactionPks,
              routesToPopAfterDelete: RoutesToPopAfterDelete.None,
            );
            if (result == DeletePopupAction.Delete) {
              clearSelectedTransactions(pageID);
            }
          },
        ),
        DropdownItemMenu(
          id: "edit",
          label: "edit".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.edit_outlined
              : Icons.edit_rounded,
          action: () => openEditSelectedTransactions(
              context, pageID, selectedTransactionPks),
        ),
        if (globalTransactionsListedOnPageID[pageID] != null)
          DropdownItemMenu(
            id: "select-all",
            label: "select-all".tr(),
            icon: appStateSettings["outlinedIcons"]
                ? Icons.select_all_outlined
                : Icons.select_all_rounded,
            action: () async {
              if ((globalTransactionsListedOnPageID[pageID] ?? []).length >=
                  maxSelectableTransactionsListedOnPage) {
                openSnackbar(
                  SnackbarMessage(
                    icon: appStateSettings["outlinedIcons"]
                        ? Icons.rule_outlined
                        : Icons.rule_rounded,
                    title: "maximum-transactions".tr(),
                    description: "only-the-first".tr() +
                        " " +
                        maxSelectableTransactionsListedOnPage.toString() +
                        " " +
                        "selected".tr().toLowerCase(),
                  ),
                );
              }
              // Copies the list, so a change to the selection leaves the page's list as it is.
              setSelectedTransactions(pageID,
                  List.of(globalTransactionsListedOnPageID[pageID] ?? []));
            },
          ),
        if (selectedTransactionPks.length == 1)
          DropdownItemMenu(
            id: "split-into-items",
            label: "split-into-items".tr(),
            icon: appStateSettings["outlinedIcons"]
                ? Icons.call_split_outlined
                : Icons.call_split_rounded,
            action: () async {
              Transaction? transaction = await database
                  .tryGetTransactionFromPk(selectedTransactionPks.first);
              if (transaction == null) return;
              if (!canSplit(transaction)) {
                openSnackbar(SnackbarMessage(
                  title: "cannot-split".tr(),
                  icon: appStateSettings["outlinedIcons"]
                      ? Icons.call_split_outlined
                      : Icons.call_split_rounded,
                ));
                return;
              }
              clearSelectedTransactions(pageID);
              await openSplitEditor(context, transaction);
            },
          ),
        if (selectedTransactionPks.length == 1)
          DropdownItemMenu(
            id: "add-refund",
            label: "add-refund".tr(),
            icon: appStateSettings["outlinedIcons"]
                ? Icons.undo_outlined
                : Icons.undo_rounded,
            action: () async {
              Transaction? transaction = await database
                  .tryGetTransactionFromPk(selectedTransactionPks.first);
              if (transaction == null) return;
              if (!canHaveLinked(transaction)) {
                openSnackbar(SnackbarMessage(
                  title: "cannot-add-refund".tr(),
                  icon: appStateSettings["outlinedIcons"]
                      ? Icons.undo_outlined
                      : Icons.undo_rounded,
                ));
                return;
              }
              clearSelectedTransactions(pageID);
              await openAddRefund(context, transaction);
            },
          ),
        if (selectedTransactionPks.length == 1)
          DropdownItemMenu(
            id: "add-fee",
            label: "add-fee".tr(),
            icon: linkTypeIcon(TransactionLinkType.fee),
            action: () async {
              Transaction? transaction = await database
                  .tryGetTransactionFromPk(selectedTransactionPks.first);
              if (transaction == null) return;
              if (!canHaveLinked(transaction)) {
                openSnackbar(SnackbarMessage(
                  title: "cannot-add-fee".tr(),
                  icon: linkTypeIcon(TransactionLinkType.fee),
                ));
                return;
              }
              clearSelectedTransactions(pageID);
              await openAddFee(context, transaction);
            },
          ),
        if (enableDuplicate)
          DropdownItemMenu(
            id: "create-copy",
            label: "duplicate".tr(),
            icon: appStateSettings["outlinedIcons"]
                ? Icons.file_copy_outlined
                : Icons.file_copy_rounded,
            iconScale: 0.97,
            actionOnLongPress: () async => duplicateTransactions(
              context,
              duplicateForNow: true,
            ),
            action: () async => duplicateTransactions(
              context,
              duplicateForNow: false,
            ),
          ),
        if (enableSettleAllButton)
          DropdownItemMenu(
            id: "settle-all",
            label: "settle-and-collect-all".tr(),
            icon: appStateSettings["outlinedIcons"]
                ? Icons.check_circle_outline
                : Icons.check_circle_rounded,
            action: () async {
              for (int i = 0; i < selectedTransactionPks.length; i++) {
                await settleTransactions(
                  selectedTransactionPks[i],
                );
              }
              openSnackbar(
                SnackbarMessage(
                  icon: appStateSettings["outlinedIcons"]
                      ? Icons.check_circle_outline
                      : Icons.check_circle_rounded,
                  title: "settled-and-collected".tr(),
                  description: selectedTransactionPks.length.toString() +
                      " " +
                      "transactions".tr().toLowerCase(),
                ),
              );
              clearSelectedTransactions(pageID);
            },
          ),
      ],
    );
  }
}

// Replaces the selection of a page. Assigning a new map notifies the listeners of globalSelectedID.
void setSelectedTransactions(String pageID, List<String> transactionPks) {
  globalSelectedID.value = {...globalSelectedID.value, pageID: transactionPks};
}

void clearSelectedTransactions(String pageID) {
  setSelectedTransactions(pageID, <String>[]);
}

// The actions of the Edit Transactions sheet, in the order of its tiles.
enum EditSelectedTransactionsAction {
  date,
  title,
  note,
  tags,
  people,
  category,
  amount,
  account,
  budget,
  goal,
  loan,
}

// Opens the Edit Transactions sheet for the selected transactions. The Account tile shows with
// more than one account. The Budget, Goal and Loan tiles show when there is one to add to.
Future openEditSelectedTransactions(BuildContext context, String pageID,
    List<String> selectedTransactionPks) async {
  List<String> transactionPks = List.of(selectedTransactionPks);
  bool enableWalletSelection =
      Provider.of<AllWallets>(context, listen: false).indexedByPk.length > 1;
  bool enableAddableBudgetSelection =
      (await database.watchAllAddableBudgets().first).isNotEmpty;
  bool enableObjectiveSelection = (await database
          .watchAllObjectives(objectiveType: ObjectiveType.goal)
          .first)
      .isNotEmpty;
  bool enableObjectiveLoansSection = (await database
          .watchAllObjectives(objectiveType: ObjectiveType.loan)
          .first)
      .isNotEmpty;
  CompositeSelection selection = await readSelection(
      database, await database.getTransactionsFromPk(transactionPks));
  String? notice;
  if (selection.partialComposites.isNotEmpty || selection.legs.isNotEmpty) {
    int items = 0;
    for (String compositePk in selection.composites) {
      items += selection.itemCounts[compositePk] ?? 0;
    }
    notice = selection.composites.length == 1
        ? "shared-changes-whole-receipt".tr(args: [items.toString()])
        : "shared-changes-whole-receipts".tr(
            args: [selection.composites.length.toString(), items.toString()]);
  }
  if (context.mounted == false) return;
  await openBottomSheet(
    context,
    EditSelectedTransactionsPopup(
      notice: notice,
      numTransactions: allCompositesOf(context, listen: false).rowsAmong(transactionPks),
      showAccount: enableWalletSelection,
      showBudget: enableAddableBudgetSelection,
      showGoal: enableObjectiveSelection,
      showLoan: enableObjectiveLoansSection,
      onSelected: (action) =>
          editSelectedTransactions(context, pageID, transactionPks, action),
    ),
  );
}

// Runs one action of the Edit Transactions sheet on the given transactions. The action opens its
// own pickers on context, so context must stay mounted after the sheet closes.
Future editSelectedTransactions(BuildContext context, String pageID,
    List<String> transactionPks, EditSelectedTransactionsAction action) {
  switch (action) {
    case EditSelectedTransactionsAction.date:
      return editSelectedTransactionsDate(context, pageID, transactionPks);
    case EditSelectedTransactionsAction.title:
      return editSelectedTransactionsTitle(context, pageID, transactionPks);
    case EditSelectedTransactionsAction.note:
      return editSelectedTransactionsNote(context, pageID, transactionPks);
    case EditSelectedTransactionsAction.tags:
      return editSelectedTransactionsLabels(context, pageID, transactionPks, LabelKind.tag);
    case EditSelectedTransactionsAction.people:
      return editSelectedTransactionsLabels(context, pageID, transactionPks, LabelKind.person);
    case EditSelectedTransactionsAction.category:
      return editSelectedTransactionsCategory(context, pageID, transactionPks);
    case EditSelectedTransactionsAction.amount:
      return editSelectedTransactionsAmount(context, pageID, transactionPks);
    case EditSelectedTransactionsAction.account:
      return editSelectedTransactionsAccount(context, pageID, transactionPks);
    case EditSelectedTransactionsAction.budget:
      return editSelectedTransactionsBudget(context, pageID, transactionPks);
    case EditSelectedTransactionsAction.goal:
      return editSelectedTransactionsObjective(
          context, pageID, transactionPks, ObjectiveType.goal);
    case EditSelectedTransactionsAction.loan:
      return editSelectedTransactionsObjective(
          context, pageID, transactionPks, ObjectiveType.loan);
  }
}

// Leaves out transfer items of composites and their legs, which carry no category, budget or goal.
Future<List<Transaction>> withoutTransferParts(List<Transaction> transactions) async {
  CompositeSelection selection = await readSelection(database, transactions);
  return transactions.where((t) => !selection.isTransferPart(t)).toList();
}

// Shows the snackbar of a bulk edit of count transactions, then clears the page's selection. `note`
// follows the count on a line of its own.
void finishEditSelectedTransactions(
  String pageID, {
  required IconData icon,
  required String title,
  required int count,
  String? note,
}) {
  openSnackbar(
    SnackbarMessage(
      icon: icon,
      title: title,
      description: "for".tr().capitalizeFirst +
          " " +
          count.toString() +
          " " +
          (count == 1
              ? "transaction".tr().toLowerCase()
              : "transactions".tr().toLowerCase()) +
          (note == null ? "" : "\n" + note),
    ),
  );
  clearSelectedTransactions(pageID);
}

Future editSelectedTransactionsDate(BuildContext context, String pageID,
    List<String> transactionPks) async {
  List<Transaction> transactions =
      await database.getTransactionsFromPk(transactionPks);
  if (transactions.length <= 0) return;
  ({DateTime date, bool keepTime})? selected =
      await selectDateForTransactions(context, transactions.first.dateCreated);
  if (selected == null) return;
  // A date is shared by the items of a composite, so it changes for whole composites.
  CompositeSelection selection = await readSelection(database, transactions);
  if (!context.mounted) return;
  await changeWithLinked(context, transactions, () async {
    await database.updateDateTimeCreatedOfTransactions(
      selection.touchesComposites
          ? await rowsForSharedChange(database, selection)
          : transactions,
      selected.date,
      keepTime: selected.keepTime,
    );
    if (selection.touchesComposites) await repairComposites(database);
  });
  finishEditSelectedTransactions(
    pageID,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.calendar_month_outlined
        : Icons.calendar_month_rounded,
    title: "changed-date".tr(),
    count: transactions.length,
  );
}

Future editSelectedTransactionsTitle(BuildContext context, String pageID,
    List<String> transactionPks) async {
  String setText = "";

  dynamic result = await openBottomSheet(
    context,
    popupWithKeyboard: true,
    PopupFramework(
      title: "set-title".tr(),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: TitleInput(
                  resizePopupWhenChanged: true,
                  padding: EdgeInsetsDirectional.zero,
                  setSelectedCategory: (_) {},
                  setSelectedSubCategory: (_) {},
                  alsoSearchCategories: false,
                  setSelectedTitle: (title) {
                    setText = title;
                  },
                  showCategoryIconForRecommendedTitles: false,
                  unfocusWhenRecommendedTapped: false,
                  onSubmitted: (_) {
                    popRoute(context, true);
                  },
                  autoFocus: true,
                ),
              ),
            ],
          ),
          SizedBox(
            height: 15,
          ),
          Button(
            label: "set-title".tr(),
            onTap: () {
              popRoute(context, true);
            },
          ),
        ],
      ),
    ),
  );

  if (result != true || setText.trim() == "") return;

  List<Transaction> transactions =
      await database.getTransactionsFromPk(transactionPks);
  await database.changeTransactionsTitle(transactions, setText);

  finishEditSelectedTransactions(
    pageID,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.title_outlined
        : Icons.title_rounded,
    title: "changed-title".tr(),
    count: transactions.length,
  );
}

// Replaces the note of every transaction, with its tags and people. An empty note changes nothing.
Future editSelectedTransactionsNote(BuildContext context, String pageID,
    List<String> transactionPks) async {
  List<Transaction> transactions =
      await database.getTransactionsFromPk(transactionPks);
  if (transactions.length <= 0) return;
  String? sharedNote = sharedValue(transactions.map((t) => t.note));
  Set<String> offWords = {};
  if (sharedNote != null) {
    for (String pk in transactionPks) {
      offWords.addAll(await offWordsOfRow(database, pk));
    }
  }
  // What all of them have, for a box that starts without their notes.
  Future<List<String>> sharedPks(LabelKind kind) async => sharedNote != null
      ? []
      : [
          for (MapEntry<String, int> label
              in (await countLabelsOf(kind, transactionPks)).entries)
            if (label.value == transactions.length) label.key,
        ];
  List<String> tagPks = await sharedPks(LabelKind.tag);
  List<String> personPks = await sharedPks(LabelKind.person);
  if (!context.mounted) return;

  dynamic result = await openBottomSheet(
    context,
    popupWithKeyboard: true,
    SetNoteSheet(
      transactions: transactions,
      sharedNote: sharedNote,
      sharedOffWords: offWords,
      sharedTagPks: tagPks,
      sharedPersonPks: personPks,
    ),
  );
  if (result != true) return;

  finishEditSelectedTransactions(
    pageID,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.sticky_note_2_outlined
        : Icons.sticky_note_2_rounded,
    title: "changed-note".tr(),
    count: transactions.length,
  );
}

// Adds tags or people to every transaction and takes others off, in their notes.
Future editSelectedTransactionsLabels(BuildContext context, String pageID,
    List<String> transactionPks, LabelKind kind) async {
  List<String> pks = [
    for (Transaction t in await database.getTransactionsFromPk(transactionPks))
      t.transactionPk
  ];
  if (pks.isEmpty) return;
  List<Label> labels = await labelSpecOf(kind).store.getAll();
  Map<String, int> counts = await countLabelsOf(kind, pks);
  Map<String, ({int receipts, int items})> receipts =
      await receiptsWithLabels(database, kind, pks);
  if (!context.mounted) return;
  BulkLabels? chosen = await openBulkLabelsSheet(context,
      kind: kind,
      labels: labels,
      counts: counts,
      count: pks.length,
      receipts: receipts);
  if (chosen == null) return;
  if (pks.length >= safetySnapshotDeleteThreshold) {
    await createSafetySnapshot(SafetySnapshotReason.tags);
  }
  LabelsChange change = await applyBulkLabels(kind, pks, chosen);
  finishEditSelectedTransactions(
    pageID,
    icon: editSelectedTransactionsIcon(kind == LabelKind.tag
        ? EditSelectedTransactionsAction.tags
        : EditSelectedTransactionsAction.people),
    title: (kind == LabelKind.tag ? "changed-tags" : "changed-people").tr(),
    count: change.changed,
    note: change.full == 0
        ? null
        : change.full == 1
            ? "one-note-full".tr()
            : "n-notes-full".tr(args: [change.full.toString()]),
  );
}

enum _AmountSheetChoice { incomeOrExpense, includeOrExclude }

// Gives every transaction the entered amount. Each keeps its account and its sign. The amount shows
// the currency of the transactions' accounts, or no currency when the accounts' currencies differ.
// The sheet's menu leads to the Income or Expense and the Include or Exclude choices.
Future editSelectedTransactionsAmount(BuildContext context, String pageID,
    List<String> transactionPks) async {
  List<Transaction> transactions =
      await database.getTransactionsFromPk(transactionPks);
  if (transactions.length <= 0) return;
  AllWallets allWallets = Provider.of<AllWallets>(context, listen: false);
  String? currency = sharedValue<String?>(transactions
      .map((t) => allWallets.indexedByPk[t.walletFk]?.currency));
  String? walletPkForCurrency =
      currency == null ? null : transactions.first.walletFk;

  dynamic result = await openBottomSheet(
    context,
    fullSnap: true,
    PopupFramework(
      title: "enter-amount".tr(),
      hasPadding: false,
      underTitleSpace: false,
      outsideExtraWidget: CustomPopupMenuButton(
        showButtons: false,
        keepOutFirst: false,
        buttonPadding: getPlatform() == PlatformOS.isIOS ? 15 : 20,
        items: [
          DropdownItemMenu(
            id: "income-or-expense",
            label: "income-or-expense".tr(),
            icon: appStateSettings["outlinedIcons"]
                ? Icons.import_export_outlined
                : Icons.import_export_rounded,
            action: () {
              popRoute(context, _AmountSheetChoice.incomeOrExpense);
            },
          ),
          DropdownItemMenu(
            id: "include-or-exclude",
            label: "include-or-exclude".tr(),
            icon: appStateSettings["outlinedIcons"]
                ? Icons.rule_folder_outlined
                : Icons.rule_folder_rounded,
            action: () {
              popRoute(context, _AmountSheetChoice.includeOrExclude);
            },
          ),
        ],
      ),
      child: SelectAmount(
        padding: EdgeInsetsDirectional.symmetric(horizontal: 18),
        walletPkForCurrency: walletPkForCurrency,
        selectedWalletPk: walletPkForCurrency,
        hideCurrency: currency == null,
        setSelectedAmount: (_, __) {},
        popWithAmount: true,
        nextLabel: "set-amount".tr(),
      ),
    ),
  );

  if (result == _AmountSheetChoice.incomeOrExpense) {
    return editSelectedTransactionsIncome(context, pageID, transactionPks);
  }
  if (result == _AmountSheetChoice.includeOrExclude) {
    return editSelectedTransactionsIncluded(context, pageID, transactionPks);
  }
  // Ignores 0, like the disabled Set Amount button. A hardware Enter key pops 0 when nothing is
  // typed.
  if (result is! num || result == 0) return;

  CompositeSelection selection = await readSelection(database, transactions);
  if (selection.touchesComposites) {
    await changeAmountOfSelection(database, selection, result.toDouble());
  } else {
    await database.changeTransactionsAmount(
        transactions, result.toDouble().abs());
  }

  finishEditSelectedTransactions(
    pageID,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.calculate_outlined
        : Icons.calculate_rounded,
    title: "changed-amount".tr(),
    count: transactions.length,
  );
}

// Marks the transactions as income or expense. Lent, borrowed, balance correction and linked
// transactions stay as they are, and the snackbar counts only the transactions that changed. It says
// so when a link kept a sign.
Future editSelectedTransactionsIncome(BuildContext context, String pageID,
    List<String> transactionPks) async {
  IconData icon = appStateSettings["outlinedIcons"]
      ? Icons.import_export_outlined
      : Icons.import_export_rounded;
  bool? income = await openPopup<bool>(
    context,
    icon: icon,
    title: "income-or-expense".tr(),
    onCancelLabel: "income".tr(),
    onCancel: () {
      popRoute(context, true);
    },
    onSubmitLabel: "expense".tr(),
    onSubmit: () {
      popRoute(context, false);
    },
  );
  if (income == null) return;

  List<Transaction> transactions =
      await database.getTransactionsFromPk(transactionPks);
  Set<String> targets = await database.linkTargetsAmong(transactionPks);
  bool linkKeptSign = transactions.any((t) =>
      t.income != income &&
      (isLinked(t) || targets.contains(t.transactionPk)));
  int numberChanged =
      await database.setTransactionsIncome(transactions, income);

  finishEditSelectedTransactions(
    pageID,
    icon: icon,
    title: income ? "changed-to-income".tr() : "changed-to-expense".tr(),
    count: numberChanged,
    note: linkKeptSign ? "linked-keep-sign".tr() : null,
  );
}

// Includes or excludes the amounts of the transactions. Only Default transactions change, and the
// snackbar counts only the transactions that changed.
Future editSelectedTransactionsIncluded(BuildContext context, String pageID,
    List<String> transactionPks) async {
  bool? included = await openPopup<bool>(
    context,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.rule_folder_outlined
        : Icons.rule_folder_rounded,
    title: "include-or-exclude".tr(),
    onCancelLabel: "include".tr(),
    onCancel: () {
      popRoute(context, true);
    },
    onSubmitLabel: "exclude".tr(),
    onSubmit: () {
      popRoute(context, false);
    },
  );
  if (included == null) return;

  List<Transaction> transactions =
      await database.getTransactionsFromPk(transactionPks);
  // Include Amount is shared by the items of a composite, so it changes for whole composites.
  CompositeSelection selection = await readSelection(database, transactions);
  int numberChanged = await database.setTransactionsIncluded(
      selection.touchesComposites
          ? await rowsForSharedChange(database, selection)
          : transactions,
      included);
  if (selection.touchesComposites) await repairComposites(database);

  finishEditSelectedTransactions(
    pageID,
    icon: included
        ? appStateSettings["outlinedIcons"]
            ? Icons.check_circle_outlined
            : Icons.check_circle_rounded
        : appStateSettings["outlinedIcons"]
            ? Icons.cancel_outlined
            : Icons.cancel_rounded,
    title: included ? "amounts-included".tr() : "amounts-excluded".tr(),
    count: numberChanged,
  );
}

Future editSelectedTransactionsCategory(BuildContext context, String pageID,
    List<String> transactionPks) async {
  MainAndSubcategory mainAndSubcategory = await selectCategorySequence(
    context,
    selectedCategory: null,
    setSelectedCategory: (_) {},
    selectedSubCategory: null,
    setSelectedSubCategory: (_) {},
    selectedIncomeInitial: null,
  );
  TransactionCategory? category = mainAndSubcategory.main;
  if (category == null) return;
  TransactionCategory? subCategory = mainAndSubcategory.sub;
  List<Transaction> transactions = await withoutTransferParts(
      await database.getTransactionsFromPk(transactionPks));
  await database.moveTransactionsToCategory(
    transactions,
    category.categoryPk,
    subCategory?.categoryPk,
    mainAndSubcategory.ignoredSubcategorySelection == false,
  );
  await setCategoryOfWholeComposites(
    database,
    transactions,
    (categoryPk: category.categoryPk, subCategoryPk: subCategory?.categoryPk),
  );
  if (context.mounted) {
    await offerToMoveLinkedRows(
      context,
      targetPks: transactions.map((t) => t.transactionPk),
      category: subCategory ?? category,
      movedAlready: transactions,
    );
  }
  finishEditSelectedTransactions(
    pageID,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.category_outlined
        : Icons.category_rounded,
    title: "changed-category".tr(),
    count: transactions.length,
  );
}

Future editSelectedTransactionsAccount(BuildContext context, String pageID,
    List<String> transactionPks) async {
  TransactionWallet? wallet = await selectWalletPopup(
    context,
    allowEditWallet: true,
  );
  if (wallet == null) return;
  List<Transaction> transactions =
      await database.getTransactionsFromPk(transactionPks);
  // The items of a composite share their account, so they move together. A transfer item can't
  // move to its own leg's account.
  CompositeSelection selection = await readSelection(database, transactions);
  if (selection.touchesComposites) {
    var (rows, refusal) =
        await rowsForAccountChange(database, selection, wallet.walletPk);
    if (refusal != null) {
      openSnackbar(SnackbarMessage(
        title: refusal.tr(),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.warning_outlined
            : Icons.warning_rounded,
      ));
      return;
    }
    transactions = rows;
  }
  if (context.mounted == false) return;
  AllWallets allWallets = Provider.of<AllWallets>(context, listen: false);
  await changeWithLinked(context, transactions, () async {
    await database.moveWalletTransactions(
      allWallets,
      null,
      wallet.walletPk,
      transactionsToMove: transactions,
    );
    if (selection.touchesComposites) await repairComposites(database);
  });
  finishEditSelectedTransactions(
    pageID,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.account_balance_wallet_outlined
        : Icons.account_balance_wallet_rounded,
    title: "changed-account".tr(),
    count: transactions.length,
  );
}

Future editSelectedTransactionsBudget(BuildContext context, String pageID,
    List<String> transactionPks) async {
  dynamic budget = await selectAddableBudgetPopup(context);
  if (budget == null) return;

  String? budgetPkToMoveTo;
  if (budget == "none") {
    budgetPkToMoveTo = null;
  } else {
    budgetPkToMoveTo = budget.budgetPk;
  }
  List<Transaction> transactions = await withoutTransferParts(
      await database.getTransactionsFromPk(transactionPks));
  int numberMoved =
      await database.moveTransactionsToBudget(transactions, budgetPkToMoveTo);

  finishEditSelectedTransactions(
    pageID,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.donut_small_outlined
        : MoreIcons.chart_pie,
    title: budget == "none"
        ? "removed-from-budget".tr()
        : "added-to-budget".tr(),
    count: numberMoved,
  );
}

// Adds the transactions to a goal or a loan, or removes them from one.
Future editSelectedTransactionsObjective(BuildContext context, String pageID,
    List<String> transactionPks, ObjectiveType objectiveType) async {
  dynamic objective =
      await selectObjectivePopup(context, objectiveType: objectiveType);
  if (objective == null) return;

  String? objectivePkToMoveTo;
  if (objective == "none") {
    objectivePkToMoveTo = null;
  } else {
    objectivePkToMoveTo = objective.objectivePk;
  }
  List<Transaction> transactions =
      await database.getTransactionsFromPk(transactionPks);
  if (objectiveType == ObjectiveType.goal) {
    transactions = await withoutTransferParts(transactions);
  }
  int numberMoved = await database.moveTransactionsToObjective(
    transactions,
    objectivePkToMoveTo,
    objectiveType,
  );

  bool loan = objectiveType == ObjectiveType.loan;
  finishEditSelectedTransactions(
    pageID,
    icon: loan
        ? getTransactionTypeIcon(TransactionSpecialType.credit)
        : appStateSettings["outlinedIcons"]
            ? Icons.savings_outlined
            : Icons.savings_rounded,
    title: objective == "none"
        ? loan
            ? "removed-from-loan".tr()
            : "removed-from-goal".tr()
        : loan
            ? "added-to-loan-action".tr()
            : "added-to-goal-action".tr(),
    count: numberMoved,
  );
}

// The Edit Transactions sheet: a grid of tiles, three per row, in the order of
// EditSelectedTransactionsAction.
class EditSelectedTransactionsPopup extends StatelessWidget {
  const EditSelectedTransactionsPopup({
    required this.numTransactions,
    required this.onSelected,
    this.showAccount = true,
    this.showBudget = true,
    this.showGoal = true,
    this.showLoan = true,
    this.notice,
    super.key,
  });
  final int numTransactions;
  // A line above the tiles, such as the one that says shared changes apply to whole receipts.
  final String? notice;
  // Runs after the sheet closes.
  final void Function(EditSelectedTransactionsAction action) onSelected;
  final bool showAccount;
  final bool showBudget;
  final bool showGoal;
  final bool showLoan;

  bool isShown(EditSelectedTransactionsAction action) {
    switch (action) {
      case EditSelectedTransactionsAction.account:
        return showAccount;
      case EditSelectedTransactionsAction.budget:
        return showBudget;
      case EditSelectedTransactionsAction.goal:
        return showGoal;
      case EditSelectedTransactionsAction.loan:
        return showLoan;
      default:
        return true;
    }
  }

  @override
  Widget build(BuildContext context) {
    List<EditSelectedTransactionsContainer> tiles = [
      for (EditSelectedTransactionsAction action
          in EditSelectedTransactionsAction.values)
        if (isShown(action))
          EditSelectedTransactionsContainer(
            iconData: editSelectedTransactionsIcon(action),
            iconScale: action == EditSelectedTransactionsAction.budget &&
                    appStateSettings["outlinedIcons"] != true
                ? 0.85
                : 1,
            text: editSelectedTransactionsLabel(action),
            onTap: () => onSelected(action),
          ),
    ];
    return PopupFramework(
      title: "edit-transactions".tr(),
      subtitle: numTransactions.toString() +
          " " +
          (numTransactions == 1
              ? "transaction".tr().toLowerCase()
              : "transactions".tr().toLowerCase()) +
          " " +
          "selected".tr(),
      child: Column(
        children: [
          if (notice != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 12),
              child: TextFont(
                key: const ValueKey("edit-selection-notice"),
                text: notice!,
                fontSize: 14,
                maxLines: 3,
                textAlign: TextAlign.center,
                textColor: getColor(context, "textLight"),
              ),
            ),
          for (int start = 0; start < tiles.length; start += 3)
            Padding(
              padding: EdgeInsetsDirectional.only(
                  bottom: start + 3 < tiles.length ? 10 : 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (int index = start; index < start + 3; index++) ...[
                    if (index > start) SizedBox(width: 10),
                    Expanded(
                      child: index < tiles.length
                          ? tiles[index]
                          : SizedBox.shrink(),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

IconData editSelectedTransactionsIcon(EditSelectedTransactionsAction action) {
  bool outlined = appStateSettings["outlinedIcons"] == true;
  switch (action) {
    case EditSelectedTransactionsAction.date:
      return outlined
          ? Icons.calendar_month_outlined
          : Icons.calendar_month_rounded;
    case EditSelectedTransactionsAction.title:
      return outlined ? Icons.title_outlined : Icons.title_rounded;
    case EditSelectedTransactionsAction.note:
      return outlined
          ? Icons.sticky_note_2_outlined
          : Icons.sticky_note_2_rounded;
    case EditSelectedTransactionsAction.tags:
      return outlined ? tagSpec.outlinedIcon : tagSpec.icon;
    case EditSelectedTransactionsAction.people:
      return outlined ? personSpec.outlinedIcon : personSpec.icon;
    case EditSelectedTransactionsAction.category:
      return outlined ? Icons.category_outlined : Icons.category_rounded;
    case EditSelectedTransactionsAction.amount:
      return outlined ? Icons.calculate_outlined : Icons.calculate_rounded;
    case EditSelectedTransactionsAction.account:
      return outlined
          ? Icons.account_balance_wallet_outlined
          : Icons.account_balance_wallet_rounded;
    case EditSelectedTransactionsAction.budget:
      return outlined ? Icons.donut_small_outlined : MoreIcons.chart_pie;
    case EditSelectedTransactionsAction.goal:
      return outlined ? Icons.savings_outlined : Icons.savings_rounded;
    case EditSelectedTransactionsAction.loan:
      return getTransactionTypeIcon(TransactionSpecialType.credit);
  }
}

String editSelectedTransactionsLabel(EditSelectedTransactionsAction action) {
  switch (action) {
    case EditSelectedTransactionsAction.date:
      return "date".tr();
    case EditSelectedTransactionsAction.title:
      return "title".tr();
    case EditSelectedTransactionsAction.note:
      return "note".tr();
    case EditSelectedTransactionsAction.tags:
      return tagSpec.titleKey.tr();
    case EditSelectedTransactionsAction.people:
      return personSpec.titleKey.tr();
    case EditSelectedTransactionsAction.category:
      return "category".tr().capitalizeFirst;
    case EditSelectedTransactionsAction.amount:
      return "amount".tr();
    case EditSelectedTransactionsAction.account:
      return "account".tr();
    case EditSelectedTransactionsAction.budget:
      return "budget".tr();
    case EditSelectedTransactionsAction.goal:
      return "goal".tr();
    case EditSelectedTransactionsAction.loan:
      return "loan".tr();
  }
}

// One tile of the Edit Transactions sheet: an outlined box with the icon above the label. A tap
// closes the sheet, then runs onTap.
class EditSelectedTransactionsContainer extends StatelessWidget {
  const EditSelectedTransactionsContainer({
    required this.iconData,
    required this.text,
    this.iconScale = 1,
    required this.onTap,
    super.key,
  });

  final IconData iconData;
  final String text;
  final double iconScale;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return OutlinedButtonStacked(
      filled: false,
      alignBeside: false,
      padding: EdgeInsetsDirectional.symmetric(horizontal: 5, vertical: 15),
      fontSize: 16,
      text: text,
      iconData: iconData,
      iconScale: iconScale,
      onTap: () {
        popRoute(context);
        onTap();
      },
    );
  }
}

Future settleTransactions(String transactionPk) async {
  Transaction transaction = await database.getTransactionFromPk(transactionPk);
  if (transaction.type == TransactionSpecialType.credit ||
      transaction.type == TransactionSpecialType.debt) {
    Transaction transactionNew = transaction.copyWith(
      //we don't want it to count towards the total - net is zero now
      paid: false,
    );
    await database.createOrUpdateTransaction(transactionNew);
  }
}

// Copies the transactions with their tags and confirms with a snackbar. For one transaction the
// snackbar names it and opens the copy on a tap. For several it gives their count. With
// [duplicateForNow] the copies are dated now. [otherCopies] are the keys of copies made before, by the keys
// of their originals, for the links between them.
Future<void> duplicateTransactionsWithSnackbar(
  BuildContext context,
  List<String> transactionPks, {
  bool duplicateForNow = false,
  Map<String, String> otherCopies = const {},
}) async {
  if (transactionPks.length <= 1) {
    Transaction? copy = await duplicateTransaction(
      context,
      transactionPks[0],
      useCurrentDate: duplicateForNow,
    );
    await linkCopies(database, {
      ...otherCopies,
      if (copy != null) transactionPks[0]: copy.transactionPk,
    });
    return;
  }
  await duplicateMultipleTransactions(
    context,
    transactionPks,
    useCurrentDate: duplicateForNow,
    otherCopies: otherCopies,
  );
  openSnackbar(
    SnackbarMessage(
      icon: appStateSettings["outlinedIcons"]
          ? Icons.file_copy_outlined
          : Icons.file_copy_rounded,
      title: duplicateForNow
          ? "created-copy-for-current-time".tr()
          : "created-copy".tr(),
      description: transactionPks.length.toString() +
          " " +
          "transactions".tr().toLowerCase(),
    ),
  );
}

// Inserts a copy of the transaction with its tags and people, one second after the original, and returns the
// copy. The copy is not paired with the original's transfer partner, and not linked.
Future<Transaction?> duplicateTransaction(
  BuildContext? context,
  String transactionPk, {
  bool showDuplicatedMessage = true,
  bool useCurrentDate = false,
  double? customAmount,
}) async {
  Transaction transaction = await database.getTransactionFromPk(transactionPk);
  if (useCurrentDate) {
    transaction = transaction.copyWith(dateCreated: DateTime.now());
  }
  if (customAmount != null) {
    transaction = withoutTransactionCurrency(transaction, amount: customAmount);
  }
  // Add one second so when transactions sorted, they don't change positions when updated
  // Since the transaction list is sorted by date created
  transaction = transaction.copyWith(
    dateCreated: transaction.dateCreated.add(Duration(seconds: 1)),
    pairedTransactionFk: Value(null),
    // A copy of a refund is not linked; a copy of a purchase has no refunds of its own.
    linkedTransactionFk: Value(null),
    linkedCompositeFk: Value(null),
    linkType: Value(null),
  );
  transaction = atRateOfItsDay(transaction,
      account: await database.getWalletInstanceOrNull(transaction.walletFk),
      copied: true);
  int? rowId = await database.createOrUpdateTransaction(
    transaction,
    insert: true,
  );
  Transaction? transactionJustAdded = null;
  if (rowId != null) {
    transactionJustAdded = await database.getTransactionFromRowId(rowId);
    await database.copyTransactionLabels(
        {transactionPk: transactionJustAdded.transactionPk});
    flashTransaction(transactionJustAdded.transactionPk);
  }
  String transactionName = transaction.name;
  if (transactionName.trim() == "") {
    transactionName =
        (await database.getCategoryInstance(transaction.categoryFk)).name;
  }
  if (showDuplicatedMessage) {
    if (useCurrentDate) {
      openSnackbar(
        SnackbarMessage(
          icon: appStateSettings["outlinedIcons"]
              ? Icons.file_copy_outlined
              : Icons.file_copy_rounded,
          title: "created-copy-for-current-time".tr(),
          description: "copied".tr() + " " + transactionName,
          onTap: () {
            if (transactionJustAdded != null)
              pushRoute(
                null,
                AddTransactionPage(
                  routesToPopAfterDelete: RoutesToPopAfterDelete.One,
                  transaction: transactionJustAdded,
                ),
              );
          },
        ),
      );
    } else {
      openSnackbar(
        SnackbarMessage(
          icon: appStateSettings["outlinedIcons"]
              ? Icons.file_copy_outlined
              : Icons.file_copy_rounded,
          title: "created-copy".tr(),
          description: "copied".tr() + " " + transactionName,
          onTap: () {
            if (transactionJustAdded != null)
              pushRoute(
                null,
                AddTransactionPage(
                  routesToPopAfterDelete: RoutesToPopAfterDelete.One,
                  transaction: transactionJustAdded,
                ),
              );
          },
        ),
      );
    }
  }
  return transactionJustAdded;
}

// Inserts copies of the transactions with their tags and people, one second after the originals, and returns
// the keys of the copies. Copied transfer legs are paired again when both legs are copied, and a copy is linked
// to the copy of its main transaction, also to one of `otherCopies`.
Future<List<String>> duplicateMultipleTransactions(
  BuildContext? context,
  List<String> transactionPks, {
  bool useCurrentDate = false,
  double? customAmount,
  Map<String, String> otherCopies = const {},
}) async {
  List<Transaction> transactions =
      await database.getTransactionsFromPk(transactionPks);

  if (useCurrentDate) {
    transactions = transactions
        .map((transaction) => transaction.copyWith(dateCreated: DateTime.now()))
        .toList();
  }
  if (customAmount != null) {
    transactions = transactions
        .map((transaction) =>
            withoutTransactionCurrency(transaction, amount: customAmount))
        .toList();
  }

  Map<String, TransactionWallet> accounts = {
    for (TransactionWallet w in await database.getAllWallets()) w.walletPk: w,
  };
  // Add one second so when transactions sorted, they don't change positions when updated
  // Since the transaction list is sorted by date created
  transactions = transactions
      .map((transaction) => atRateOfItsDay(
            transaction.copyWith(
              dateCreated: transaction.dateCreated.add(Duration(seconds: 1)),
              dateTimeModified: Value(DateTime.now()),
              transactionPk: null,
            ),
            account: accounts[transaction.walletFk],
            copied: true,
          ))
      .toList();

  // Gives each copy its key up front, so copied transfer legs can name each other and the copies
  // can get the tags and the people of their originals.
  Map<String, String> copyPks = {
    for (Transaction transaction in transactions)
      transaction.transactionPk: uuid.v4()
  };
  // Handle duplicating of paired transfer entries
  Map<String, String> relatedMatchingPairs = findMatchingPairsPks(transactions);

  List<TransactionsCompanion> transactionsCompanion = [
    for (Transaction transaction in transactions)
      transaction.toCompanion(true).copyWith(
            transactionPk: Value(copyPks[transaction.transactionPk]!),
            // A copied leg names the copy of its partner. It names nothing when its partner is not
            // copied, like a single duplicate.
            pairedTransactionFk: Value(
                relatedMatchingPairs.containsKey(transaction.transactionPk) &&
                        transaction.pairedTransactionFk != null
                    ? copyPks[transaction.pairedTransactionFk!]
                    : null),
            linkedTransactionFk: const Value(null),
            linkedCompositeFk: const Value(null),
            linkType: const Value(null),
          )
  ];

  await database.createBatchTransactionsOnly(transactionsCompanion);

  await database.copyTransactionLabels(copyPks);
  await linkCopies(database, {...otherCopies, ...copyPks});
  return copyPks.values.toList();
}

// Create a map of the key pairs for paired transfer transactions
Map<String, String> findMatchingPairsPks(List<Transaction> transactions) {
  Map<String, String> pairs = {};

  final Map<String, Transaction> transactionMap = {
    for (Transaction transaction in transactions)
      transaction.transactionPk: transaction
  };

  for (Transaction transaction in transactions) {
    if (transaction.categoryFk == "0" &&
        transaction.pairedTransactionFk != null &&
        transactionMap.containsKey(transaction.pairedTransactionFk!)) {
      Transaction pairedTransaction =
          transactionMap[transaction.pairedTransactionFk!]!;

      pairs[transaction.transactionPk] = pairedTransaction.transactionPk;
      pairs[pairedTransaction.transactionPk] = transaction.transactionPk;
    }
  }

  return pairs;
}

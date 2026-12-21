import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/modified/reorderable_list.dart';
import 'package:budget/pages/addButton.dart';
import 'package:budget/pages/transactionsSearchPage.dart';
import 'package:budget/struct/pinnedTransactions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/editRowEntry.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/pinnedTransactionsList.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionEntry/transactionLabel.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide SliverReorderableList;
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/material_symbols_icons.dart';

IconData pinIcon() => appStateSettings["outlinedIcons"]
    ? Icons.push_pin_outlined
    : Icons.push_pin_rounded;

/// Manages the pins: how they show, whether frequent transactions join them,
/// and which transactions are pinned, in which order.
class PinnedTransactionsPage extends StatefulWidget {
  const PinnedTransactionsPage({super.key});

  @override
  State<PinnedTransactionsPage> createState() => _PinnedTransactionsPageState();
}

class _PinnedTransactionsPageState extends State<PinnedTransactionsPage> {
  bool dragDownToDismissEnabled = true;
  int currentReorder = -1;

  Future<void> addPin() async {
    Transaction? transaction = await selectTransactionPopup(context);
    if (transaction == null) return;
    await pinTransaction(transaction.transactionPk);
    if (mounted) setState(() {});
  }

  Future<void> askToUnpin(
      Transaction transaction, TransactionCategory? category) async {
    dynamic result = await openPopup(
      context,
      icon: appStateSettings["outlinedIcons"]
          ? Symbols.keep_off_sharp
          : Symbols.keep_off_rounded,
      title: "unpin-question".tr(),
      subtitle: getTransactionLabelSync(transaction, category),
      description: "unpin-description".tr(),
      onCancel: () => popRoute(context),
      onCancelLabel: "cancel".tr(),
      onSubmit: () => popRoute(context, true),
      onSubmitLabel: "unpin".tr(),
    );
    if (result != true) return;
    await unpinTransaction(transaction.transactionPk);
    if (mounted) setState(() {});
  }

  Widget transactionRow(
    Transaction transaction,
    Map<String, TransactionCategory> categoriesIndexed, {
    required int index,
    required bool pinned,
    bool canReorder = false,
  }) {
    TransactionCategory? category = categoriesIndexed[transaction.categoryFk];
    return EditRowEntry(
      key: ValueKey(transaction.transactionPk),
      index: index,
      openPage: Container(),
      // Rows ignore taps; the transaction opens nowhere from here.
      onTap: () {},
      canDelete: false,
      canReorder: canReorder,
      hideReorder: pinned == false,
      currentReorder:
          pinned && currentReorder != -1 && currentReorder != index,
      disableIntrinsicContentHeight: true,
      padding: EdgeInsetsDirectional.symmetric(vertical: 7, horizontal: 7),
      extraIcon: pinned
          ? appStateSettings["outlinedIcons"]
              ? Symbols.keep_off_sharp
              : Symbols.keep_off_rounded
          : null,
      onExtra: pinned ? () => askToUnpin(transaction, category) : null,
      content: IgnorePointer(
        child: TransactionEntry(
          openPage: Container(),
          transaction: transaction,
          category: category,
          listID: "pinnedTransactionsPage",
          allowSelect: false,
          useHorizontalPaddingConstrained: false,
          containerColor: Colors.transparent,
          customPadding: EdgeInsetsDirectional.zero,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    PinnedTransactionsDisplay display = pinnedTransactionsDisplay();
    bool showFrequent =
        appStateSettings["pinnedTransactionsShowFrequent"] != false;
    return PageFramework(
      title: "pinned-transactions".tr(),
      dragDownToDismiss: true,
      dragDownToDismissEnabled: dragDownToDismissEnabled,
      horizontalPaddingConstrained: true,
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PinnedTransactionsInfoCard(),
              PinnedTransactionsPreview(display: display),
              SettingsContainerDropdown(
                title: "pin-display".tr(),
                icon: appStateSettings["outlinedIcons"]
                    ? Icons.view_agenda_outlined
                    : Icons.view_agenda_rounded,
                initial: display.index.toString(),
                items: [
                  for (PinnedTransactionsDisplay value
                      in PinnedTransactionsDisplay.values)
                    value.index.toString()
                ],
                getLabel: (item) => pinnedTransactionsDisplayLabel(
                        PinnedTransactionsDisplay.values[int.parse(item)])
                    .tr(),
                onChanged: (item) async {
                  await updateSettings(
                    "pinnedTransactionsDisplayType",
                    int.parse(item),
                    updateGlobalState: false,
                    pagesNeedingRefresh: [0],
                  );
                  if (mounted) setState(() {});
                },
              ),
              SettingsContainerSwitch(
                title: "review-before-adding".tr(),
                description: "review-before-adding-description".tr(),
                icon: appStateSettings["outlinedIcons"]
                    ? Icons.edit_note_outlined
                    : Icons.edit_note_rounded,
                initialValue:
                    appStateSettings["pinnedTransactionsEditBeforeAdding"] !=
                        false,
                onSwitched: (value) {
                  updateSettings("pinnedTransactionsEditBeforeAdding", value,
                      updateGlobalState: false);
                },
              ),
              SettingsContainerSwitch(
                title: "show-frequent-transactions".tr(),
                description: "show-frequent-transactions-description".tr(),
                icon: appStateSettings["outlinedIcons"]
                    ? Icons.dynamic_feed_outlined
                    : Icons.dynamic_feed_rounded,
                initialValue: showFrequent,
                onSwitched: (value) async {
                  await updateSettings("pinnedTransactionsShowFrequent", value,
                      updateGlobalState: false, pagesNeedingRefresh: [0]);
                  if (mounted) setState(() {});
                },
              ),
              SettingsHeader(title: "pinned-transactions".tr()),
              Padding(
                padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: 10, vertical: 5),
                child: Row(
                  children: [
                    Expanded(
                      child: AddButton(
                        onTap: addPin,
                        width: null,
                        height: 50,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        PinnedAndFrequentBuilder(
          builder: (context, entries, categoriesIndexed, loaded) {
            List<String> shownPks = [
              for (Transaction transaction in entries.pinned)
                transaction.transactionPk
            ];
            return SliverMainAxisGroup(
              slivers: [
                SliverReorderableList(
                  onReorderStart: (index) {
                    HapticFeedback.heavyImpact();
                    setState(() {
                      dragDownToDismissEnabled = false;
                      currentReorder = index;
                    });
                  },
                  onReorderEnd: (_) {
                    setState(() {
                      dragDownToDismissEnabled = true;
                      currentReorder = -1;
                    });
                  },
                  itemCount: entries.pinned.length,
                  itemBuilder: (context, index) => transactionRow(
                    entries.pinned[index],
                    categoriesIndexed,
                    index: index,
                    pinned: true,
                    canReorder: entries.pinned.length > 1,
                  ),
                  onReorder: (oldIndex, newIndex) async {
                    if (oldIndex < newIndex) newIndex -= 1;
                    // movePin stores the new order before its first await,
                    // so this rebuild already shows it.
                    Future<void> saving = movePin(shownPks, oldIndex, newIndex);
                    setState(() {});
                    await saving;
                    return true;
                  },
                ),
                if (entries.frequent.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SettingsHeader(title: "frequent-transactions".tr()),
                        Padding(
                          padding: const EdgeInsetsDirectional.only(
                              start: 63, end: 63, bottom: 7),
                          child: TextFont(
                            text: "show-frequent-transactions-description".tr(),
                            fontSize: 14,
                            maxLines: 3,
                            textColor: getColor(context, "textLight"),
                          ),
                        ),
                        for (int i = 0; i < entries.frequent.length; i++)
                          transactionRow(
                            entries.frequent[i],
                            categoriesIndexed,
                            index: i,
                            pinned: false,
                          ),
                      ],
                    ),
                  ),
                SliverToBoxAdapter(child: SizedBox(height: 50)),
              ],
            );
          },
        ),
      ],
    );
  }
}

/// Returns the translation key of a display type's name.
String pinnedTransactionsDisplayLabel(PinnedTransactionsDisplay display) {
  switch (display) {
    case PinnedTransactionsDisplay.chips:
      return "pin-display-chips";
    case PinnedTransactionsDisplay.rows:
      return "pin-display-rows";
    case PinnedTransactionsDisplay.full:
      return "pin-display-full";
  }
}

class PinnedTransactionsInfoCard extends StatelessWidget {
  const PinnedTransactionsInfoCard({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(
          horizontal: 13, vertical: 5),
      child: Container(
        decoration: BoxDecoration(
          color:
              Theme.of(context).colorScheme.secondaryContainer.withOpacity(0.7),
          borderRadius: BorderRadiusDirectional.circular(
              getPlatform() == PlatformOS.isIOS ? 10 : 15),
        ),
        padding: const EdgeInsetsDirectional.symmetric(
            horizontal: 18, vertical: 15),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  pinIcon(),
                  color: Theme.of(context).colorScheme.secondary,
                ),
                SizedBox(width: 10),
                Expanded(
                  child: TextFont(
                    text: "pinned-transactions".tr(),
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    textColor:
                        Theme.of(context).colorScheme.onSecondaryContainer,
                  ),
                ),
              ],
            ),
            SizedBox(height: 8),
            TextFont(
              text: "pinned-transactions-info".tr(),
              fontSize: 14,
              maxLines: 10,
              textColor: Theme.of(context).colorScheme.onSecondaryContainer,
            ),
          ],
        ),
      ),
    );
  }
}

/// Shows the chosen display type with example entries: two for chips and
/// rows, one for full tiles.
class PinnedTransactionsPreview extends StatelessWidget {
  const PinnedTransactionsPreview({required this.display, super.key});

  final PinnedTransactionsDisplay display;

  @override
  Widget build(BuildContext context) {
    TransactionCategory placeholderCategory = TransactionCategory(
      categoryPk: "-1",
      name: "",
      iconName: "image.png",
      dateCreated: DateTime(2000),
      order: 0,
      income: false,
      archived: false,
    );
    Transaction example(String transactionPk, double amount) => Transaction(
          transactionPk: transactionPk,
          name: "example-transaction".tr(),
          amount: amount,
          note: "",
          categoryFk: "-1",
          walletFk: appStateSettings["selectedWalletPk"],
          dateCreated: DateTime.now(),
          income: amount > 0,
          paid: true,
          skipPaid: false,
        );
    List<Transaction> examples = [
      example("example-1", -12),
      if (display != PinnedTransactionsDisplay.full) example("example-2", -5),
    ];
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 10),
      child: IgnorePointer(
        child: PinnedTransactionsList(
          key: ValueKey(display),
          entries: PinnedAndFrequent(pinned: examples, frequent: []),
          categoriesIndexed: {"-1": placeholderCategory},
          display: display,
          onTap: (_) {},
          onLongPress: (_) {},
        ),
      ),
    );
  }
}

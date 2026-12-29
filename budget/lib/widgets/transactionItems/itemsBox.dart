import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionItems.dart';
import 'package:budget/struct/transactionLinks.dart' show MoneyBack;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionItems/itemRows.dart';
import 'package:budget/widgets/viewAllTransactionsButton.dart' show LowKeyButton;
import 'package:budget/widgets/watchAllWallets.dart' show allLinksOf;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The background of the box with the items, and of the cards about linked transactions below it.
Color itemsBoxColor(BuildContext context) => appStateSettings["materialYou"]
    ? Theme.of(context).colorScheme.secondaryContainer.withValues(alpha: 0.5)
    : getColor(context, "canvasContainer");

// The box with the items of a transaction: how many there are, Keep Total, a row for each item, the Not itemized
// amount, and the buttons that add items. The page rebuilds it when `items` changes, and opens the sheets.
class TransactionItemsBox extends StatelessWidget {
  const TransactionItemsBox({
    required this.items,
    required this.categories,
    required this.onEdit,
    required this.onPickRestCategory,
    required this.onScan,
    this.linkTargets = const {},
    this.backByItem,
    this.budgets = const {},
    this.goals = const {},
    this.unsavedLabels = const [],
    this.photosToAttach = 0,
    super.key,
  });
  final TransactionItems items;
  // Every main category, by key.
  final Map<String, TransactionCategory> categories;
  // Edits the item at an index, or a new one when that is null.
  final void Function(int? index) onEdit;
  // Asks for the category of the Not itemized amount, which has `current` now.
  final void Function(TransactionCategory? current) onPickRestCategory;
  // Null leaves the scan button out.
  final VoidCallback? onScan;
  // The main transactions of the linked items, by key.
  final Map<String, Transaction> linkTargets;
  // What came back for each item, by key. Null takes it from the stored transactions.
  final Map<String, MoneyBack>? backByItem;
  // The budgets that transactions are added to and the goals, by key.
  final Map<String, Budget> budgets;
  final Map<String, Objective> goals;
  // The tags and people made on the page, which the lists of all lack until the transaction is saved.
  final List<Label> unsavedLabels;
  // How many receipt photos upload after the save.
  final int photosToAttach;

  @override
  Widget build(BuildContext context) {
    CompositeDraft draft = items.draft;
    TransactionWallet? account =
        Provider.of<AllWallets>(context).indexedByPk[draft.walletPk];
    String? currency = draft.currencyIn(account);
    int decimals = draft.decimalsIn(account);
    String? mainCategoryPk = draft.rootCategory?.categoryPk;
    TransactionCategory? restCategory = categories[draft.restCategory?.categoryPk];
    double notItemized = draft.notItemized;
    // What the whole transaction has shows on the page alone.
    List<String> shared = [...items.tagPks, ...items.personPks];
    String? budgetPk = items.budget.pk;
    String? goalPk = items.goal.pk;
    String? sharedMainKey = items.sharedMainKey;
    int hidden = draft.items.length - items.shownCount;
    return Container(
      margin: const EdgeInsetsDirectional.symmetric(horizontal: 13),
      decoration: BoxDecoration(
        color: itemsBoxColor(context),
        borderRadius: BorderRadius.circular(15),
      ),
      padding: const EdgeInsetsDirectional.only(top: 10, bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 15, end: 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextFont(
                          text: "items".tr(),
                          fontSize: 17,
                          fontWeight: FontWeight.bold),
                      TextFont(
                        text: _counts(draft).join(" · "),
                        fontSize: 13,
                        maxLines: 2,
                        textColor: getColor(context, "textLight"),
                      ),
                    ],
                  ),
                ),
                TextFont(text: "keep-total".tr(), fontSize: 14),
                Switch(
                  key: const ValueKey("keep-total"),
                  value: draft.keepTotal,
                  onChanged: items.setKeepTotal,
                ),
              ],
            ),
          ),
          SizedBox(height: 4),
          ReorderableListView(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            onReorderItem: items.move,
            children: [
              for (int i = 0; i < items.shownCount; i++)
                TransactionItemRow(
                  key: ValueKey("item-$i-${draft.items[i].transactionPk}"),
                  index: i,
                  item: draft.items[i],
                  labels: ownLabels(context,
                      [...draft.items[i].tagPks, ...draft.items[i].personPks],
                      shared: shared, unsaved: unsavedLabels),
                  budget: draft.items[i].manualBudgetFk == budgetPk
                      ? null
                      : budgets[draft.items[i].manualBudgetFk],
                  goal: draft.items[i].objectiveFk == goalPk
                      ? null
                      : goals[draft.items[i].objectiveFk],
                  category: categories[
                      draft.items[i].categoryPk ?? balanceCorrectionCategoryPk],
                  mainCategoryPk: mainCategoryPk,
                  account: account,
                  currency: currency,
                  decimals: decimals,
                  linkTarget: draft.items[i].mainKey == sharedMainKey
                      ? null
                      : linkTargets[draft.items[i].mainKey],
                  back: (backByItem ?? allLinksOf(context).backByTarget)[draft.items[i].key],
                  onTap: () => onEdit(i),
                ),
            ],
          ),
          if (hidden > 0)
            Center(
              child: LowKeyButton(
                key: const ValueKey("show-more-items"),
                onTap: items.unfold,
                text: "show-n-more".tr(args: [hidden.toString()]),
              ),
            ),
          if (notItemized != 0)
            NotItemizedRow(
              amount: notItemized,
              exceeds: draft.itemsExceedTotal,
              category: restCategory,
              categoryLoading: categories.isEmpty && draft.restCategory != null,
              chips: [
                ...countChips(
                  context,
                  budget: items.openGoalAndBudgets.manualBudgetFk == budgetPk
                      ? null
                      : budgets[items.openGoalAndBudgets.manualBudgetFk],
                  goal: items.openGoalAndBudgets.objectiveFk == goalPk
                      ? null
                      : goals[items.openGoalAndBudgets.objectiveFk],
                ),
                ...labelChips(ownLabels(context,
                    [...draft.newItemTagPks, ...draft.newItemPersonPks],
                    shared: shared, unsaved: unsavedLabels)),
              ],
              currency: currency,
              decimals: decimals,
              onTap: () => onPickRestCategory(restCategory),
            ),
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 10, end: 10, top: 6),
            child: Row(
              children: [
                Expanded(
                  child: _BoxButton(
                    key: const ValueKey("add-item"),
                    label: "add".tr(),
                    icon: appStateSettings["outlinedIcons"]
                        ? Icons.add_outlined
                        : Icons.add_rounded,
                    onTap: () => onEdit(null),
                  ),
                ),
                if (onScan != null) ...[
                  SizedBox(width: 8),
                  Expanded(
                    child: _BoxButton(
                      key: const ValueKey("scan-receipt"),
                      label: "scan".tr(),
                      icon: appStateSettings["outlinedIcons"]
                          ? Icons.document_scanner_outlined
                          : Icons.document_scanner_rounded,
                      onTap: onScan!,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (photosToAttach > 0)
            Padding(
              padding:
                  const EdgeInsetsDirectional.only(start: 15, end: 15, top: 8),
              child: TextFont(
                key: const ValueKey("receipt-photos-pending"),
                text: (photosToAttach == 1
                        ? "receipt-photo-attaches-on-save"
                        : "receipt-photos-attach-on-save")
                    .tr(args: [photosToAttach.toString()]),
                fontSize: 13,
                maxLines: 3,
                textColor: getColor(context, "textLight"),
              ),
            ),
        ],
      ),
    );
  }

  // How many items, categories and transfers there are.
  List<String> _counts(CompositeDraft draft) {
    int categoryCount = draft.categoryPks.length;
    return [
      draft.items.length == 1
          ? "one-item".tr()
          : "n-items".tr(args: [draft.items.length.toString()]),
      if (categoryCount > 0)
        categoryCount == 1
            ? "one-category".tr()
            : "n-categories".tr(args: [categoryCount.toString()]),
      if (draft.transferCount > 0)
        draft.transferCount == 1
            ? "one-transfer".tr()
            : "n-transfers".tr(args: [draft.transferCount.toString()]),
    ];
  }
}

class _BoxButton extends StatelessWidget {
  const _BoxButton({
    required this.label,
    required this.icon,
    required this.onTap,
    super.key,
  });
  final String label;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Button(
        label: label,
        icon: icon,
        flexibleLayout: true,
        color: Theme.of(context).colorScheme.secondaryContainer,
        textColor: Theme.of(context).colorScheme.onSecondaryContainer,
        onTap: onTap,
      );
}

// The tags and people with the keys `pks`, without the ones in `shared`, which the whole transaction has.
List<Label> ownLabels(BuildContext context, List<String> pks,
    {required List<String> shared, required List<Label> unsaved}) {
  List<String> own = [
    for (String pk in pks)
      if (!shared.contains(pk)) pk
  ];
  if (own.isEmpty) return const [];
  return [
    for (Tag tag in Provider.of<AllTags>(context).list)
      if (own.contains(tag.tagPk)) TagLabel(tag),
    for (Person person in Provider.of<AllPeople>(context).list)
      if (own.contains(person.personPk)) PersonLabel(person),
    for (Label label in unsaved)
      if (own.contains(label.pk)) label,
  ];
}

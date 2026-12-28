import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionItems.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionItems/itemRows.dart';
import 'package:budget/widgets/watchAllWallets.dart' show allLinksOf;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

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
    this.unsavedTags = const [],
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
  final VoidCallback onScan;
  // The main transactions of the linked items, by key.
  final Map<String, Transaction> linkTargets;
  // The tags made on the page, which the list of all tags lacks until the transaction is saved.
  final List<Label> unsavedTags;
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
    CompositeItemDraft? rest = items.rest;
    double notItemized = draft.notItemized;
    return Container(
      margin: const EdgeInsetsDirectional.symmetric(horizontal: 13),
      decoration: BoxDecoration(
        color: appStateSettings["materialYou"]
            ? Theme.of(context).colorScheme.secondaryContainer.withValues(alpha: 0.5)
            : getColor(context, "canvasContainer"),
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
              for (int i = 0; i < draft.items.length; i++)
                TransactionItemRow(
                  key: ValueKey("item-$i-${draft.items[i].transactionPk}"),
                  index: i,
                  item: draft.items[i],
                  unsavedTags: unsavedTags,
                  category: categories[
                      draft.items[i].categoryPk ?? balanceCorrectionCategoryPk],
                  mainCategoryPk: mainCategoryPk,
                  isRest: identical(draft.items[i], rest),
                  account: account,
                  currency: currency,
                  decimals: decimals,
                  linkTarget: linkTargets[draft.items[i].mainKey],
                  back: allLinksOf(context)
                      .backByTarget[draft.items[i].transactionPk],
                  onTap: () => onEdit(i),
                ),
            ],
          ),
          if (notItemized != 0)
            NotItemizedRow(
              amount: notItemized,
              exceeds: draft.itemsExceedTotal,
              category: restCategory,
              currency: currency,
              decimals: decimals,
              onTap: () => onPickRestCategory(restCategory),
            ),
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 10, end: 10, top: 6),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                Button(
                  key: const ValueKey("add-item"),
                  label: "add-item".tr(),
                  icon: appStateSettings["outlinedIcons"]
                      ? Icons.add_outlined
                      : Icons.add_rounded,
                  flexibleLayout: true,
                  color: Theme.of(context).colorScheme.secondaryContainer,
                  textColor: Theme.of(context).colorScheme.onSecondaryContainer,
                  onTap: () => onEdit(null),
                ),
                Button(
                  key: const ValueKey("scan-receipt"),
                  label: "scan-receipt".tr(),
                  icon: appStateSettings["outlinedIcons"]
                      ? Icons.document_scanner_outlined
                      : Icons.document_scanner_rounded,
                  flexibleLayout: true,
                  color: Theme.of(context).colorScheme.secondaryContainer,
                  textColor: Theme.of(context).colorScheme.onSecondaryContainer,
                  onTap: onScan,
                ),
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

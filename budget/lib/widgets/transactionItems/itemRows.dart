import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/transactionLinks.dart' show MoneyBack;
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The chips of the budget and the goal that an amount counts toward.
List<Widget> countChips(BuildContext context, {Budget? budget, Objective? goal}) => [
      for ((String?, String) of in [
        if (budget != null) (budget.colour, budget.name),
        if (goal != null) (goal.colour, goal.name),
      ])
        TransactionTag(
          color: HexColor(of.$1,
              defaultColor: Theme.of(context).colorScheme.primary),
          name: of.$2,
        ),
    ];

// The chip that says that an amount is a fee or money that came back, with the day of what it is for.
Widget mainChip(BuildContext context, Transaction main, TransactionLinkType? type) => KeyedSubtree(
      key: const ValueKey("item-link-chip"),
      child: TransactionTag(
        color: type == TransactionLinkType.fee
            ? Theme.of(context).colorScheme.secondary
            : getColor(context, "incomeAmount"),
        name: linkChipName(main, fee: type == TransactionLinkType.fee),
      ),
    );

List<Widget> labelChips(List<Label> labels) => [
      for (Label label in labels)
        label is PersonLabel
            ? UserPersonChip(person: label.person)
            : UserTagChip(tag: (label as TagLabel).tag),
    ];

// One item in the box: drag handle, icon, name and chips, and amount.
class TransactionItemRow extends StatelessWidget {
  const TransactionItemRow({
    required this.index,
    required this.item,
    required this.category,
    required this.mainCategoryPk,
    required this.account,
    required this.currency,
    required this.decimals,
    required this.onTap,
    this.labels = const [],
    this.budget,
    this.goal,
    this.linkTarget,
    this.back,
    super.key,
  });
  final int index;
  // The transaction that the item is a fee or a refund for.
  final Transaction? linkTarget;
  // The money that came back for the item, when rows are linked to it.
  final MoneyBack? back;
  final CompositeItemDraft item;
  // The tags and people, the budget and the goal of the item that the page doesn't show for all items.
  final List<Label> labels;
  final Budget? budget;
  final Objective? goal;
  final TransactionCategory? category;
  final String? mainCategoryPk;
  final TransactionWallet? account;
  // The currency of the item's amount, and the decimals it shows.
  final String? currency;
  final int decimals;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    bool unnamed = item.name.trim() == "";
    String? transferAccount = wallets.indexedByPk[item.transferWalletPk]?.name;
    bool outgoing = !item.income;
    String title = !unnamed
        ? item.name
        : item.isTransfer
            ? (transferAccount == null
                ? "transfer".tr()
                : (outgoing ? "to-account" : "from-account")
                    .tr(args: [transferAccount]))
            : category?.name ?? "";
    List<Widget> chips = [
      if (item.isTransfer && transferAccount != null && !unnamed)
        TransactionTag(
          color: Theme.of(context).colorScheme.secondary,
          name: (outgoing ? "→ " : "← ") + transferAccount,
        ),
      if (!item.isTransfer &&
          category != null &&
          !unnamed &&
          item.categoryPk != mainCategoryPk)
        TransactionTag(
          color: HexColor(category!.colour,
              defaultColor: Theme.of(context).colorScheme.primary),
          name: category!.name,
        ),
      if (linkTarget != null) mainChip(context, linkTarget!, item.linkType),
      if (back != null && back!.amount != 0)
        KeyedSubtree(
          key: const ValueKey("item-back-chip"),
          child: TransactionTag(
            color: getColor(context, "incomeAmount"),
            name: backChipName(wallets, back!, account),
          ),
        ),
      if (item.quantity != null && item.unitPrice != null && !item.isLinked)
        TransactionTag(
          color: Colors.grey,
          name: formatQuantity(item.quantity!, item.quantityUnit) +
              " × " +
              convertToMoney(wallets, item.unitPrice!,
                  currencyKey: currency,
                  decimals: decimals,
                  addCurrencyName: false,
                  allDecimals: true),
        ),
      ...countChips(context, budget: budget, goal: goal),
      ...labelChips(labels),
    ];
    // Starts at the edge of the chips below it, which have a margin of 3.
    Widget name = Padding(
      padding: const EdgeInsetsDirectional.only(start: 3),
      child: TextFont(
        text: title,
        fontSize: 15,
        maxLines: 1,
        textColor: unnamed ? getColor(context, "textInactive") : null,
      ),
    );
    return Tappable(
      color: Colors.transparent,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.only(end: 15, top: 4, bottom: 4),
        child: Row(
          children: [
            ReorderableDragStartListener(
              index: index,
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(horizontal: 8),
                child: Icon(
                  Icons.drag_indicator_rounded,
                  size: 20,
                  color: getColor(context, "textInactive").withValues(alpha: 0.5),
                ),
              ),
            ),
            CategoryIcon(
              categoryPk: item.categoryPk ?? balanceCorrectionCategoryPk,
              category: category,
              size: 22,
              sizePadding: 14,
              margin: EdgeInsetsDirectional.zero,
              borderRadius: 100,
              canEditByLongPress: false,
              onTap: onTap,
            ),
            SizedBox(width: 7),
            Expanded(
              child: chips.isEmpty
                  ? NameWithoutChips(name: name, gap: 2)
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        name,
                        Padding(
                          padding: const EdgeInsetsDirectional.only(top: 2),
                          child: Wrap(runSpacing: 2, children: chips),
                        ),
                      ],
                    ),
            ),
            SizedBox(width: 8),
            TextFont(
              text: signOf(item.amount) +
                  convertToMoney(walletsForField(context, item.amount), item.amount.abs(),
                      currencyKey: currency, decimals: decimals),
              fontSize: 15,
              fontWeight: FontWeight.bold,
              textColor: getColor(context, item.income ? "incomeAmount" : "expenseAmount"),
            ),
          ],
        ),
      ),
    );
  }
}

// The line for the part of a kept total that no item covers yet. It turns amber when the items add
// up to more than the total. A tap picks the category the difference is saved in.
class NotItemizedRow extends StatelessWidget {
  const NotItemizedRow({
    required this.amount,
    required this.exceeds,
    required this.category,
    required this.currency,
    required this.decimals,
    required this.onTap,
    this.chips = const [],
    this.categoryLoading = false,
  });
  final double amount;
  final bool exceeds;
  final TransactionCategory? category;
  // Whether the amount has a category that is still being read.
  final bool categoryLoading;
  final String? currency;
  final int decimals;
  final VoidCallback onTap;
  // What the amount has that the page doesn't show for all items.
  final List<Widget> chips;

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    Color warning = getColor(context, "warningOrange");
    String money = convertToMoney(wallets, amount.abs(),
        currencyKey: currency, decimals: decimals);
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 10, vertical: 6),
      child: Tappable(
        key: const ValueKey("not-itemized"),
        color: Colors.transparent,
        borderRadius: 12,
        onTap: exceeds ? null : onTap,
        child: Container(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: exceeds
                  ? warning
                  : getColor(context, "textInactive").withValues(alpha: 0.4),
              width: 1.2,
            ),
          ),
          child: Row(
            children: [
              if (!exceeds && category != null)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 10),
                  child: CategoryIcon(
                    categoryPk: category!.categoryPk,
                    category: category,
                    size: 22,
                    sizePadding: 14,
                    margin: EdgeInsetsDirectional.zero,
                    borderRadius: 100,
                    canEditByLongPress: false,
                  ),
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFont(
                      text: exceeds
                          ? "items-exceed-total-by".tr(args: [money])
                          : "not-itemized".tr(),
                      fontSize: 15,
                      maxLines: 2,
                      textColor: exceeds ? warning : null,
                    ),
                    if (!exceeds)
                      TextFont(
                        text: [
                          if (!categoryLoading) category?.name ?? "select-category".tr(),
                          "tap-to-change".tr(),
                        ].join(" · "),
                        fontSize: 12,
                        textColor: getColor(context, "textLight"),
                      ),
                    if (chips.isNotEmpty)
                      // The chips have a margin of 3, and the text starts at the edge.
                      Transform.translate(
                        offset: const Offset(-3, 0).withDirectionality(context),
                        child: Padding(
                          padding: const EdgeInsetsDirectional.only(top: 3),
                          child: Wrap(runSpacing: 2, children: chips),
                        ),
                      ),
                  ],
                ),
              ),
              if (!exceeds)
                TextFont(
                  text: (amount < 0 ? "−" : "+") + money,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  textColor: amount < 0
                      ? getColor(context, "expenseAmount")
                      : getColor(context, "incomeAmount"),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

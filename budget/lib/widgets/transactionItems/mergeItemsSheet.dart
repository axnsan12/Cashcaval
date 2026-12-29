import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart' show selectCategorySequence;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionItems.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/categoryHeading.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// What the user chose for the merged transaction: its category, and its note with or without the list of the items.
typedef MergeChoice = ({TransactionCategory category, TransactionCategory? subCategory, String note});

// Asks for the category of the transaction that `items` leave, and whether to list them in `note` (TE-10). Returns null
// when the user closes the sheet.
Future<MergeChoice?> openMergeItemsSheet(
  BuildContext context,
  TransactionItems items, {
  required TransactionCategory? category,
  required TransactionCategory? subCategory,
  required String note,
  int roomForWords = 0,
}) async {
  Map<String, TransactionCategory> categories = {
    for (TransactionCategory c in await database.getAllCategories(includeSubCategories: true)) c.categoryPk: c
  };
  if (!context.mounted) return null;
  dynamic choice = await openBottomSheet(
    context,
    fullSnap: true,
    MergeItemsSheet(
      items: items,
      category: category,
      subCategory: subCategory,
      note: note,
      roomForWords: roomForWords,
      lines: mergedItemLines(
          Provider.of<AllWallets>(context, listen: false), items, categories),
    ),
  );
  return choice is MergeChoice ? choice : null;
}

// A line for each item that the merge takes away: "Dish soap · Household · lei6.90". A note of the item follows its line.
// An amount has a sign when it goes the other way than the total.
List<String> mergedItemLines(
    AllWallets wallets, TransactionItems items, Map<String, TransactionCategory> categories) {
  CompositeDraft draft = items.draft;
  TransactionWallet? account = wallets.indexedByPk[draft.walletPk];
  String line(String name, String? categoryPk, double amount, String note) => [
        [
          if (name != "") name,
          if (categories[categoryPk] case TransactionCategory category) category.name,
          (amount > 0 != items.income ? signOf(amount) : "") +
              convertToMoney(wallets, amount.abs(),
                  currencyKey: draft.currencyIn(account), decimals: draft.decimalsIn(account)),
        ].join(" · "),
        if (note.trim() != "") note.trim(),
      ].join("\n");
  return [
    for (CompositeItemDraft item in draft.items)
      if (!item.isTransfer)
        line(item.name.trim(), item.subCategoryPk ?? item.categoryPk, item.amount, item.note)
      else if (item.legPk == null)
        line(item.name.trim() != "" ? item.name.trim() : wallets.indexedByPk[item.transferWalletPk]?.name ?? "",
            null, item.amount, item.note),
    if (draft.notItemized != 0)
      line("", draft.restCategory?.subCategoryPk ?? draft.restCategory?.categoryPk, draft.notItemized,
          draft.openItem?.$1.note ?? ""),
  ];
}

class MergeItemsSheet extends StatefulWidget {
  const MergeItemsSheet({
    required this.items,
    required this.category,
    required this.subCategory,
    required this.note,
    required this.lines,
    this.roomForWords = 0,
    super.key,
  });
  final TransactionItems items;
  final TransactionCategory? category;
  final TransactionCategory? subCategory;
  final String note;
  final List<String> lines;
  // The characters that the tags and people of the items need at the end of the note.
  final int roomForWords;

  @override
  State<MergeItemsSheet> createState() => _MergeItemsSheetState();
}

class _MergeItemsSheetState extends State<MergeItemsSheet> {
  late TransactionCategory? category = widget.category;
  late TransactionCategory? subCategory = widget.subCategory;
  bool listItems = true;

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context, listen: false);
    CompositeDraft draft = widget.items.draft;
    TransactionWallet? account = wallets.indexedByPk[draft.walletPk];
    MergedItems merged = widget.items.merged;
    var (note: String listed, left: int left) = noteWithItems(widget.note, widget.lines, limit: NOTE_LIMIT - widget.roomForWords);
    int count = widget.lines.length;
    int merging = draft.items.where((item) => !item.isTransfer).length;
    // One line for each thing that a single transaction can't keep.
    List<String> lost = [
      for (CompositeItemDraft t in merged.transfers)
        "merge-transfer-stays".tr(args: [
          wallets.indexedByPk[t.transferWalletPk]?.name ?? "",
          signOf(t.amount) +
              convertToMoney(wallets, t.amount.abs(),
                  currencyKey: draft.currencyIn(account), decimals: draft.decimalsIn(account)),
        ]),
      if (merged.budget.mixed) "merge-budgets-differ".tr(),
      if (merged.goal.mixed) "merge-goals-differ".tr(),
      if (merged.linksDiffer) "merge-links-differ".tr(),
    ];
    return PopupFramework(
      title: merging == 1
          ? "merge-item-question".tr()
          : "merge-items-question".tr(args: [merging.toString()]),
      subtitle: "merge-items-category".tr(),
      child: Column(
        children: [
          _MergeCategoryRow(
            category: category,
            subCategory: subCategory,
            onTap: () => selectCategorySequence(
              context,
              selectedCategory: category,
              setSelectedCategory: (c) => setState(() {
                if (c.categoryPk != category?.categoryPk) subCategory = null;
                category = c;
              }),
              selectedSubCategory: subCategory,
              setSelectedSubCategory: (c) => setState(() => subCategory = c),
              skipIfSet: false,
              selectedIncomeInitial: category?.income ?? widget.items.income,
              hideCategoryFks: const [balanceCorrectionCategoryPk],
            ),
          ),
          SizedBox(height: 10),
          SettingsContainerSwitch(
            key: const ValueKey("merge-list-items"),
            title: "merge-list-items".tr(),
            description: left > 0
                ? "merge-lines-fit".tr(args: [(count - left).toString(), count.toString()])
                : count == 1
                    ? "merge-one-line".tr()
                    : "merge-n-lines".tr(args: [count.toString()]),
            onSwitched: (value) => setState(() => listItems = value),
            initialValue: listItems,
            syncWithInitialValue: false,
            enableBorderRadius: true,
            icon: appStateSettings["outlinedIcons"]
                ? Icons.format_list_bulleted_outlined
                : Icons.format_list_bulleted_rounded,
          ),
          for (String text in lost)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 10),
              child: TextFont(
                text: text,
                fontSize: 14,
                maxLines: 3,
                textColor: getColor(context, "textLight"),
              ),
            ),
          SizedBox(height: 15),
          Button(
            key: const ValueKey("merge-confirm"),
            label: "merge-items".tr(),
            expandedLayout: true,
            disabled: category == null,
            onTap: () => popRoute<MergeChoice>(context, (
              category: category!,
              subCategory: subCategory,
              note: listItems ? listed : widget.note,
            )),
          ),
        ],
      ),
    );
  }
}

// The row of the Merge Items sheet with the category that the merged transaction gets. A tap opens the
// category picker.
class _MergeCategoryRow extends StatelessWidget {
  const _MergeCategoryRow({
    required this.category,
    required this.subCategory,
    required this.onTap,
  });
  final TransactionCategory? category;
  final TransactionCategory? subCategory;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tappable(
      key: const ValueKey("merge-category"),
      color: categoryHeaderColor(context, category),
      borderRadius: 15,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(
            horizontal: 12, vertical: 10),
        child: Row(
          children: [
            CategoryIcon(
              category: category,
              size: 34,
              sizePadding: 10,
              margin: EdgeInsetsDirectional.zero,
              noBackground: true,
              tintEnabled: false,
              canEditByLongPress: false,
              onTap: onTap,
            ),
            SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(
                    text: [
                      category?.name ?? "select-category".tr(),
                      if (subCategory != null) subCategory!.name,
                    ].join(" › "),
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    maxLines: 2,
                  ),
                  TextFont(
                    text: "tap-to-change".tr(),
                    fontSize: 13,
                    // On the category's colour, where the light text colour is hard to read.
                    textColor: getColor(context, "black").withValues(alpha: 0.65),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

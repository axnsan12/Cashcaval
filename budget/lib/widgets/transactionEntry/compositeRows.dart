import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/compositeCurrency.dart' show currencyOfItems;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/listGrouping.dart';
import 'package:budget/struct/listenableSelector.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart' show TransactionCurrency;
import 'package:budget/struct/transactionLinks.dart'
    show AllLinks, isFee, mainKeyOf, MoneyBack, wholeCompositeKey;
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/categoryHeading.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/chipLine.dart';
import 'package:budget/widgets/transactionEntry/connectorLine.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryAmount.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTypeButton.dart';
import 'package:budget/widgets/watchAllWallets.dart' show allLinksOf;
import 'package:drift/drift.dart' show Value;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The width of the leading column that holds a header's icon and, under it, the items' connector.
const double compositeLeadingWidth = 47;

// Holds the composites whose expansion the user toggled, by composite key. The others follow the
// compositeItemsExpanded setting.
ValueNotifier<Map<String, bool>> globalExpandedComposites =
    ValueNotifier<Map<String, bool>>({});

bool isCompositeExpanded(String compositePk) =>
    globalExpandedComposites.value[compositePk] ??
    appStateSettings["compositeItemsExpanded"] == true;

void toggleCompositeExpanded(String compositePk) {
  globalExpandedComposites.value = {
    ...globalExpandedComposites.value,
    compositePk: !isCompositeExpanded(compositePk),
  };
}

// Whether a row shows its amount converted too: an account in another currency than the primary one.
bool showsOtherCurrency(BuildContext context, Transaction transaction) {
  AllWallets wallets = Provider.of<AllWallets>(context);
  String? primary =
      wallets.indexedByPk[appStateSettings["selectedWalletPk"]]?.currency;
  String? own = wallets.indexedByPk[transaction.walletFk]?.currency;
  return transaction.walletFk != appStateSettings["selectedWalletPk"] &&
      primary != own;
}

// The categories of a composite's listed expense and income items, largest first.
List<TransactionCategory> compositeCategories(
  List<TransactionWithCategory> items,
) {
  Map<String, double> sizes = {};
  Map<String, TransactionCategory> byPk = {};
  for (TransactionWithCategory entry in items) {
    Transaction t = entry.transaction;
    if (t.categoryFk == balanceCorrectionCategoryPk) continue;
    sizes[t.categoryFk] = (sizes[t.categoryFk] ?? 0) + t.amount.abs();
    byPk[t.categoryFk] = entry.category;
  }
  List<String> order = sizes.keys.toList()
    ..sort((a, b) => sizes[b]!.compareTo(sizes[a]!));
  return [for (String pk in order) byPk[pk]!];
}

// The category line of a header: up to three category names, largest first, or two and "+N", then
// the number of transfer items.
String compositeCategoryLine(
  List<TransactionCategory> categories,
  int transferCount,
) {
  List<String> parts = [
    ...categories.take(categories.length == 3 ? 3 : 2).map((c) => c.name),
    if (categories.length > 3) "+" + (categories.length - 2).toString(),
  ];
  if (transferCount > 0) {
    parts.add(
      transferCount == 1
          ? "one-transfer".tr()
          : "n-transfers".tr(args: [transferCount.toString()]),
    );
  }
  return parts.join(", ");
}

// Formats a quantity such as "2", "0.512 kg" or "1.5 l".
String formatQuantity(double quantity, String? unit) {
  String number = quantity == quantity.roundToDouble()
      ? quantity.toInt().toString()
      : quantity.toString();
  return unit == null || unit == "" ? number : "$number $unit";
}

// The label of the receipt chip that a lone item or a leg of a composite carries: the composite's
// name, and for a leg also the account the composite paid from. A leg that is titled with the composite's name has
// the chip of `otherSideChipLabel` instead.
String? receiptChipLabel(
  BuildContext context,
  ListGroupedEntry entry,
  AllComposites composites,
  Transaction transaction,
) {
  if (!entry.showsReceiptChip || otherSideChipLabel(context, composites, transaction) != null) return null;
  CompositeTransaction? composite = composites.byPk[entry.compositePk];
  if (composite == null) return null;
  String name = composite.name.trim() == "" ? "receipt".tr() : composite.name;
  if (transaction.compositeFk != null) return name;
  String? account = _purchaseAccount(context, composites, transaction)?.name;
  return account == null ? name : "$name · $account";
}

// The label of the chip on a leg that is titled with the composite's name: the account at the other end of the
// transfer, as in "→ Card" for money that went to it.
String? otherSideChipLabel(BuildContext context, AllComposites composites, Transaction transaction) {
  if (transaction.name.trim() != "" || composites.purchaseNameOfLeg(transaction.transactionPk) == null) return null;
  String? account = _purchaseAccount(context, composites, transaction)?.name;
  return account == null ? null : (transaction.income ? "← " : "→ ") + account;
}

TransactionWallet? _purchaseAccount(BuildContext context, AllComposites composites, Transaction leg) =>
    Provider.of<AllWallets>(context).indexedByPk[composites.itemByLegPk[leg.transactionPk]?.walletFk];

// Selects every listed item of a composite, or deselects them all when all are selected already.
// Calls `onSelected` for each item that changes, with whether it was selected before.
void toggleCompositeSelection(
  List<Transaction> items, {
  required String? listID,
  void Function(Transaction transaction, bool selected)? onSelected,
}) {
  List<String> selected = globalSelectedID.value[listID ?? "0"] ??= [];
  bool all = items.every((t) => selected.contains(t.transactionPk));
  for (Transaction t in items) {
    bool isSelected = selected.contains(t.transactionPk);
    if (all) {
      selected.remove(t.transactionPk);
      onSelected?.call(t, true);
    } else if (!isSelected) {
      selected.add(t.transactionPk);
      onSelected?.call(t, false);
    }
  }
  globalSelectedID.notifyListeners();
}

// Renders an entry of a grouped composite in a transaction list: the composite's header above its
// first listed item, or a later item. Items collapse under the header unless the composite is
// expanded.
class CompositeListEntry extends StatelessWidget {
  const CompositeListEntry({
    required this.entry,
    required this.composites,
    required this.openItem,
    this.listID,
    this.allowSelect = true,
    this.onSelected,
    this.useHorizontalPaddingConstrained = true,
    this.enableFutureTransactionsDivider = false,
    this.onHeaderTap,
    this.aboveHeader,
    this.containerColor,
    this.showMainCurrency = true,
    super.key,
  });

  final ListGroupedEntry<TransactionWithCategory> entry;
  final AllComposites composites;
  // Opens an item's page.
  final void Function(TransactionWithCategory item) openItem;
  final String? listID;
  final bool allowSelect;
  final void Function(Transaction transaction, bool selected)? onSelected;
  final bool useHorizontalPaddingConstrained;
  final bool enableFutureTransactionsDivider;
  // Runs on a tap of the header outside selection. Without it, the tap expands or collapses the
  // items.
  final VoidCallback? onHeaderTap;
  // Stands above the header, in its frame.
  final Widget? aboveHeader;
  // The background of the rows; the list's row colour by default.
  final Color? containerColor;
  // Whether an amount in another currency has a small line below it in the main currency.
  final bool showMainCurrency;

  String get compositePk => entry.compositePk!;
  String get selectionID => listID ?? "0";

  bool selectionActive() =>
      allowSelect && (globalSelectedID.value[selectionID] ?? []).isNotEmpty;

  void toggleItem(Transaction t) {
    List<String> selected = globalSelectedID.value[selectionID] ??= [];
    bool was = selected.contains(t.transactionPk);
    if (was) {
      selected.remove(t.transactionPk);
    } else {
      selected.add(t.transactionPk);
    }
    globalSelectedID.notifyListeners();
    onSelected?.call(t, was);
  }

  @override
  Widget build(BuildContext context) {
    TransactionWithCategory item = entry.item;
    Widget content = ValueListenableBuilder<bool>(
      valueListenable: globalExpandedComposites.select(
        (controller) => isCompositeExpanded(compositePk),
      ),
      builder: (context, expanded, _) {
        Widget itemRow = AnimatedExpanded(
          expand: expanded,
          child: TransactionEntryBox(
            transactionKey: item.transaction.transactionPk,
            child: _selectionBuilder(
              [item.transaction],
              (selected) => CompositeItemRow(
                item: item.transaction,
                category: item.category,
                mainCategoryPk:
                    composites.categoryByComposite[compositePk]?.categoryPk,
                lastItem: entry.lastItem,
                linkedPks: entry.linkedPks,
                sharedMainKey: _sharedMainKey(entry.listedItems),
                transferAccountName: Provider.of<AllWallets>(context)
                    .indexedByPk[composites.legAccountByItemPk[item
                        .transaction
                        .transactionPk]]
                    ?.name,
                selected: selected,
                background: containerColor,
                showMainCurrency: showMainCurrency,
                onTap: () => selectionActive()
                    ? toggleItem(item.transaction)
                    : openItem(item),
                onLongPress: allowSelect
                    ? () => toggleItem(item.transaction)
                    : null,
              ),
            ),
          ),
        );
        if (entry.role != ListEntryRole.compositeHeader) return itemRow;
        List<Transaction> listed = entry.listedItems
            .map((e) => e.transaction)
            .toList();
        return Column(
          children: [
            _selectionBuilder(
              listed,
              (selected) => CompositeHeaderRow(
                compositePk: compositePk,
                name: composites.byPk[compositePk]?.name ?? "",
                category: composites.categoryByComposite[compositePk],
                listedItems: entry.listedItems,
                itemCount: composites.itemCounts[compositePk] ?? listed.length,
                fullTotal: composites.totalOf(compositePk),
                expanded: expanded,
                linkedPks: entry.linkedPks,
                aboveWidget: aboveHeader,
                selected: selected,
                background: containerColor,
                showMainCurrency: showMainCurrency,
                onTap: () {
                  if (selectionActive()) {
                    toggleCompositeSelection(
                      listed,
                      listID: listID,
                      onSelected: onSelected,
                    );
                  } else if (onHeaderTap != null) {
                    onHeaderTap!();
                  } else {
                    toggleCompositeExpanded(compositePk);
                  }
                },
                onToggle: () => toggleCompositeExpanded(compositePk),
                onLongPress: allowSelect
                    ? () => toggleCompositeSelection(
                        listed,
                        listID: listID,
                        onSelected: onSelected,
                      )
                    : null,
              ),
            ),
            itemRow,
          ],
        );
      },
    );
    return Padding(
      padding: EdgeInsetsDirectional.symmetric(
        horizontal: getHorizontalPaddingConstrained(
          context,
          enabled: useHorizontalPaddingConstrained,
        ),
      ),
      child: CollapseFutureTransactions(
        alwaysExpanded: enableFutureTransactionsDivider == false,
        dateToCompare: item.transaction.dateCreated,
        listID: listID,
        child: content,
      ),
    );
  }

  // Builds a row with whether all of `transactions` are selected, and again when that changes.
  Widget _selectionBuilder(
    List<Transaction> transactions,
    Widget Function(bool selected) builder,
  ) {
    bool allSelected() {
      List<String> selected = globalSelectedID.value[selectionID] ?? [];
      return transactions.every((t) => selected.contains(t.transactionPk));
    }

    return ValueListenableBuilder<bool>(
      valueListenable: globalSelectedID.select((controller) => allSelected()),
      builder: (context, selected, _) => builder(selected),
    );
  }
}

// The tappable frame of a composite row: the same insets, corners and selection tint as the other
// rows of a list.
class _RowFrame extends StatelessWidget {
  const _RowFrame({
    required this.child,
    required this.selected,
    required this.radius,
    this.background,
    this.onTap,
    this.onLongPress,
  });
  final Widget child;
  final bool selected;
  // The corners of the row's background. The rows of one composite join into one card.
  final BorderRadius radius;
  final Color? background;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    Color selectedColor = appStateSettings["materialYou"] == true
        ? Theme.of(context).colorScheme.secondaryContainer.withOpacity(0.8)
        : getColor(context, "black").withOpacity(0.1);
    // A row that the next row of its card continues reaches one pixel under it, so no seam shows
    // where the two backgrounds meet.
    bool continues = radius.bottomLeft == Radius.zero;
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 13),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            bottom: continues ? -1 : 0,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: background ?? Theme.of(context).colorScheme.background,
                borderRadius: radius,
              ),
            ),
          ),
          Tappable(
            color: Colors.transparent,
            borderRadius: 12,
            onTap: onTap,
            onLongPress: onLongPress,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeInOutCubicEmphasized,
              padding: const EdgeInsetsDirectional.only(start: 8, end: 10),
              decoration: BoxDecoration(
                color: selected ? selectedColor : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Semantics(selected: selected ? true : null, child: child),
            ),
          ),
        ],
      ),
    );
  }
}

// The list row that heads a composite: the icon of its category, the composite's name, its account
// and item count, the categories of its items, and the total of the listed items, which lines up with
// the amounts of plain rows. The item count chip carries a chevron and expands or collapses the
// items. When the list shows only some items, the count reads "2 of 7 items" and a chip adds the
// receipt's full total.
class CompositeHeaderRow extends StatelessWidget {
  const CompositeHeaderRow({
    required this.compositePk,
    required this.name,
    required this.category,
    required this.listedItems,
    required this.itemCount,
    required this.fullTotal,
    required this.expanded,
    required this.onToggle,
    this.linkedPks = const [],
    this.aboveWidget,
    this.onTap,
    this.onLongPress,
    this.selected = false,
    this.background,
    this.showMainCurrency = true,
    super.key,
  });

  final String compositePk;
  final String name;
  // The category of the whole composite. Without one, a receipt icon stands in.
  final TransactionCategory? category;
  final List<TransactionWithCategory> listedItems;
  // How many items the composite has in all.
  final int itemCount;
  final double fullTotal;
  final bool expanded;
  // The keys of the linked rows that hang under the composite. The connector then starts at the icon without the items
  // too, and the chip of what came back leaves these rows out.
  final List<String> linkedPks;
  final Widget? aboveWidget;
  final VoidCallback onToggle;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool selected;
  final Color? background;
  // Whether an amount in another currency has a small line below it in the main currency.
  final bool showMainCurrency;

  @override
  Widget build(BuildContext context) {
    Transaction first = listedItems.first.transaction;
    List<TransactionCategory> categories = compositeCategories(listedItems);
    int transfers = listedItems
        .where((e) => e.transaction.categoryFk == balanceCorrectionCategoryPk)
        .length;
    double listedTotal = sumOf(listedItems.map((e) => e.transaction.amount));
    bool partial = listedItems.length < itemCount;
    AllWallets wallets = Provider.of<AllWallets>(context);
    TransactionWallet? account = wallets.indexedByPk[first.walletFk];
    // The amount widget formats and colours a transaction, so the header shows its total as one.
    Transaction totalRow = first.copyWith(
      amount: listedTotal,
      income: isIncomeAsWhole(listedTotal, [for (var e in listedItems) e.transaction]),
      categoryFk: categories.firstOrNull?.categoryPk ?? first.categoryFk,
    );
    // What the listed items paid in another currency shows below their total.
    TransactionCurrency? currency = currencyOfItems([for (TransactionWithCategory e in listedItems) e.transaction]);
    if (currency != null) {
      totalRow = totalRow.copyWith(
        originalAmount: Value(currency.originalAmount),
        originalCurrency: Value(currency.originalCurrency),
        amountSource: Value(currency.source),
      );
    }
    TransactionCategory icon = category ?? receiptWithoutCategory();
    AllLinks links = allLinksOf(context);
    MoneyBack? back = links.backWithout(wholeCompositeKey(compositePk), linkedPks);
    Transaction? linkTarget =
        _sharedMainKey(listedItems) == null ? null : links.targetOf(first);
    // One circle pays the whole composite.
    Widget? action = first.type == null
        ? null
        : RepeatsLeftBadge(
            transaction: first,
            padding: _actionPadding,
            child: TransactionEntryActionButton(
              key: const ValueKey("composite-pay"),
              padding: _actionPadding,
              transaction: first,
              iconColor: dynamicPastel(
                context,
                Theme.of(context).colorScheme.primary,
                amount: 0.3,
              ),
              containerColor: background,
              allowOpenIntoObjectiveLoanPage: false,
            ),
          );
    double fontSize = getIsFullScreen(context) == false ? 15.5 : 16.5;
    Color light = getColor(context, "textLight");
    // The count chip is the toggle. Its padding makes the tap target taller than the chip, and the
    // gaps above and below the chips shrink by as much, so the row keeps its height.
    Widget countChip = Semantics(
      button: true,
      label: expanded ? "collapse".tr() : "expand".tr(),
      child: Tappable(
        key: ValueKey("composite-chevron-$compositePk"),
        color: Colors.transparent,
        borderRadius: 8,
        onTap: onToggle,
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(vertical: 2),
          child: TransactionTag(
            color: Theme.of(context).colorScheme.secondary,
            name: partial
                ? "n-of-m-items".tr(
                    args: [listedItems.length.toString(), itemCount.toString()],
                  )
                : "n-items".tr(args: [itemCount.toString()]),
            trailing: AnimatedRotation(
              turns: expanded ? 0.5 : 0,
              duration: const Duration(milliseconds: 250),
              curve: Curves.easeInOutCubic,
              child: Icon(
                appStateSettings["outlinedIcons"]
                    ? Icons.expand_more_outlined
                    : Icons.expand_more_rounded,
                size: 15,
                color: getColor(context, "black").withOpacity(0.7),
              ),
            ),
          ),
        ),
      ),
    );
    Widget chips = Wrap(
      runSpacing: 0,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (account != null)
          AccountTag(
            account: account,
            name: account.name,
            entry: CashcavalEntryRef(compositePk: compositePk),
          ),
        countChip,
        if (linkTarget != null)
          KeyedSubtree(
            key: const ValueKey("composite-link-chip"),
            child: TransactionTag(
              color: getColor(context, "incomeAmount"),
              name: linkChipName(linkTarget, fee: isFee(first)),
            ),
          ),
        if (back != null && back.amount != 0)
          KeyedSubtree(
            key: const ValueKey("composite-back-chip"),
            child: TransactionTag(
              color: getColor(context, "incomeAmount"),
              name: backChipName(wallets, back, account),
            ),
          ),
        if (partial)
          TransactionTag(
            color: Colors.grey,
            name: "receipt-total".tr(
              args: [
                convertToMoney(
                  wallets,
                  fullTotal,
                  currencyKey: account?.currency,
                  decimals: account?.decimals,
                ),
              ],
            ),
          ),
      ],
    );
    TransactionCategory? transferCategory = listedItems
        .where((e) => e.transaction.categoryFk == balanceCorrectionCategoryPk)
        .firstOrNull
        ?.category;
    List<TransactionCategory> dots = [
      ...categories.take(transferCategory == null ? 3 : 2),
      if (transferCategory != null) transferCategory,
    ];
    Widget categoryLine = Padding(
      padding: const EdgeInsetsDirectional.only(start: 3),
      child: Row(
        children: [
          for (TransactionCategory category in dots)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 3),
              child: Container(
                key: const ValueKey("composite-category-dot"),
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: HexColor(
                    category.colour,
                    defaultColor: Theme.of(context).colorScheme.primary,
                  ),
                  shape: BoxShape.circle,
                ),
              ),
            ),
          if (dots.isNotEmpty) const SizedBox(width: 1),
          Flexible(
            child: TextFont(
              text: compositeCategoryLine(categories, transfers),
              fontSize: fontSize - 4,
              maxLines: 1,
              textColor: light,
            ),
          ),
        ],
      ),
    );
    return _RowFrame(
      selected: selected,
      background: background,
      radius: expanded
          ? const BorderRadius.vertical(top: Radius.circular(12))
          : BorderRadius.circular(12),
      onTap: onTap ?? onToggle,
      onLongPress: onLongPress,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (aboveWidget != null) aboveWidget!,
          IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: compositeLeadingWidth,
              child: CustomPaint(
                painter: _ConnectorPainter(
                  color: connectorColor(context),
                  part: expanded || linkedPks.isNotEmpty
                      ? _ConnectorPart.start
                      : _ConnectorPart.none,
                ),
                child: Center(
                  child: ExcludeSemantics(
                    child: CategoryIcon(
                      cacheImage: true,
                      category: icon,
                      categoryPk: icon.categoryPk,
                      size: 27,
                      sizePadding: 20,
                      margin: EdgeInsetsDirectional.zero,
                      borderRadius: 100,
                      canEditByLongPress: false,
                      onTap: onTap ?? onToggle,
                    ),
                  ),
                ),
              ),
            ),
            SizedBox(width: action == null ? 10 : 5),
            // The circle is level with the icon, which stands at the top.
            if (action != null) ...[
              Align(alignment: AlignmentDirectional.topCenter, child: action),
              SizedBox(width: 5),
            ],
            Expanded(
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(vertical: 6),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsetsDirectional.only(start: 3),
                      child: TextFont(
                        text: name.trim() == "" ? "receipt".tr() : name,
                        fontSize: fontSize,
                        maxLines: 1,
                      ),
                    ),
                    chips,
                    SizedBox(height: 1),
                    categoryLine,
                  ],
                ),
              ),
            ),
            SizedBox(width: 7),
            Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (appStateSettings["transactionEntryShowTime"] != false)
                  TextFont(
                    text: getWordedTime(null, first.dateCreated),
                    fontSize: 10.5,
                    textColor: light,
                  ),
                TransactionEntryAmount(
                  transaction: totalRow,
                  showOtherCurrency: showMainCurrency && showsOtherCurrency(context, first),
                  unsetCustomCurrency: false,
                ),
              ],
            ),
          ],
        ),
      ),
        ],
      ),
    );
  }
}

const EdgeInsetsDirectional _actionPadding =
    EdgeInsetsDirectional.only(start: 3, top: 5.5, bottom: 5.5);

// The main transaction that every listed item is linked to in the same way, such as the purchase of an itemized refund.
// The header names it, and the items don't repeat it.
String? _sharedMainKey(List<TransactionWithCategory> items) {
  Transaction first = items.first.transaction;
  bool same(Transaction t) => mainKeyOf(t) == mainKeyOf(first) && t.linkType == first.linkType;
  return items.every((e) => same(e.transaction)) ? mainKeyOf(first) : null;
}

// The name of an item or a linked row, without any chips. The row is as high as one with a line of chips
// `gap` below the name, and the name stands in its middle, level with the icon and the amount.
class NameWithoutChips extends StatelessWidget {
  const NameWithoutChips({required this.name, this.gap = 0, super.key});
  final Widget name;
  final double gap;

  @override
  Widget build(BuildContext context) {
    Widget half = Padding(
      padding: EdgeInsets.only(top: gap / 2),
      child: const Align(
        heightFactor: 0.5,
        widthFactor: 1,
        child: ChipLinePlaceholder(),
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [half, name, half],
    );
  }
}

// The room of one line of chips, empty. It scales with the text, as a chip does.
class ChipLinePlaceholder extends StatelessWidget {
  const ChipLinePlaceholder({super.key});

  @override
  Widget build(BuildContext context) {
    return Visibility(
      visible: false,
      maintainSize: true,
      maintainAnimation: true,
      maintainState: true,
      child: TransactionTag(color: Colors.transparent, name: " "),
    );
  }
}

// One item of a composite under its header: the connector, the item's category icon, its name (or
// its category's name in grey), chips for the purchase it gives money back for or the money that came
// back for it, a category other than the composite's main one, its quantity and a transfer's other
// account, its tags and people where list rows show them, and its amount under the header's.
class CompositeItemRow extends StatelessWidget {
  const CompositeItemRow({
    required this.item,
    required this.category,
    required this.mainCategoryPk,
    required this.lastItem,
    this.linkedPks = const [],
    this.sharedMainKey,
    this.transferAccountName,
    this.onTap,
    this.onLongPress,
    this.selected = false,
    this.background,
    this.showMainCurrency = true,
    super.key,
  });

  final Transaction item;
  final TransactionCategory? category;
  final String? mainCategoryPk;
  final bool lastItem;
  // The keys of the linked rows that hang under the last item. The connector goes on to them, and the chip of what came
  // back leaves them out.
  final List<String> linkedPks;
  // The link that the header shows for all items.
  final String? sharedMainKey;
  // For a transfer item, the other account's name.
  final String? transferAccountName;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool selected;
  final Color? background;
  // Whether an amount in another currency has a small line below it in the main currency.
  final bool showMainCurrency;

  @override
  Widget build(BuildContext context) {
    bool transfer = item.categoryFk == balanceCorrectionCategoryPk;
    bool unnamed = item.name.trim() == "";
    bool outgoing = !item.income;
    String title = !unnamed
        ? item.name
        : transfer
        ? (transferAccountName == null
              ? category?.name ?? ""
              : (outgoing ? "to-account" : "from-account").tr(
                  args: [transferAccountName!],
                ))
        : category?.name ?? "";
    double fontSize = getIsFullScreen(context) == false ? 15.5 : 16.5;
    AllWallets wallets = Provider.of<AllWallets>(context);
    AllLinks links = allLinksOf(context);
    Transaction? linkTarget =
        mainKeyOf(item) == sharedMainKey ? null : links.targetOf(item);
    MoneyBack? back = links.backWithout(item.transactionPk, linkedPks);
    List<Widget> chips = [
      if (linkTarget != null)
        KeyedSubtree(
          key: const ValueKey("item-link-chip"),
          child: TransactionTag(
            color: getColor(context, "incomeAmount"),
            name: linkChipName(linkTarget, fee: isFee(item)),
          ),
        ),
      if (back != null && back.amount != 0)
        KeyedSubtree(
          key: const ValueKey("item-back-chip"),
          child: TransactionTag(
            color: getColor(context, "incomeAmount"),
            name: backChipName(wallets, back, wallets.indexedByPk[item.walletFk]),
          ),
        ),
      if (transfer && transferAccountName != null && !unnamed)
        TransactionTag(
          color: Theme.of(context).colorScheme.secondary,
          name: (outgoing ? "→ " : "← ") + transferAccountName!,
        ),
      if (!transfer &&
          category != null &&
          !unnamed &&
          item.categoryFk != mainCategoryPk)
        TransactionTag(
          color: HexColor(
            category!.colour,
            defaultColor: Theme.of(context).colorScheme.primary,
          ),
          name: category!.name,
        ),
      if (item.quantity != null && item.unitPrice != null)
        TransactionTag(
          color: Colors.grey,
          name:
              formatQuantity(item.quantity!, item.quantityUnit) +
              " × " +
              convertToMoney(
                wallets,
                item.unitPrice!,
                currencyKey: item.originalCurrency ??
                    wallets.indexedByPk[item.walletFk]?.currency,
                decimals: item.originalCurrency != null
                    ? 2
                    : wallets.indexedByPk[item.walletFk]?.decimals,
                addCurrencyName: false,
                allDecimals: true,
              ),
        ),
    ];
    List<Widget> labels = listRowsShowLabels()
        ? labelChips(context, item.transactionPk)
        : const [];
    Widget name = Padding(
      padding: const EdgeInsetsDirectional.only(start: 3),
      child: TextFont(
        text: title,
        fontSize: fontSize - 1,
        maxLines: 1,
        textColor: unnamed ? getColor(context, "textInactive") : null,
      ),
    );
    return _RowFrame(
      selected: selected,
      background: background,
      radius: lastItem
          ? const BorderRadius.vertical(bottom: Radius.circular(12))
          : BorderRadius.zero,
      onTap: onTap,
      onLongPress: onLongPress,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: compositeLeadingWidth,
              child: CustomPaint(
                key: const ValueKey("composite-connector"),
                painter: _ConnectorPainter(
                  color: connectorColor(context),
                  part: lastItem && linkedPks.isEmpty
                      ? _ConnectorPart.last
                      : _ConnectorPart.middle,
                ),
              ),
            ),
            // The height keeps the icon in the middle, where the connector ends. On its own it stands at the top.
            Center(
              child: SizedBox(
                height: 30,
                child: ExcludeSemantics(
                  child: CategoryIcon(
                    cacheImage: true,
                    category: category,
                    categoryPk: item.categoryFk,
                    size: 18,
                    sizePadding: 12,
                    margin: EdgeInsetsDirectional.zero,
                    borderRadius: 100,
                    canEditByLongPress: false,
                    onTap: onTap,
                  ),
                ),
              ),
            ),
            SizedBox(width: 8),
            Expanded(
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(vertical: 7),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: chips.isEmpty && labels.isEmpty
                      ? [NameWithoutChips(name: name, gap: 1)]
                      : [name, SizedBox(height: 1), ...chipLines(chips, labels)],
                ),
              ),
            ),
            SizedBox(width: 7),
            Center(
              child: TransactionEntryAmount(
                transaction: item,
                showOtherCurrency: showMainCurrency && showsOtherCurrency(context, item),
                unsetCustomCurrency: false,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum _ConnectorPart { none, start, middle, last }

// Draws the line that joins a composite's items to its header: from the header's icon down, past
// every item, and into a rounded elbow at the last one.
class _ConnectorPainter extends CustomPainter {
  _ConnectorPainter({required this.color, required this.part});
  final Color color;
  final _ConnectorPart part;

  @override
  void paint(Canvas canvas, Size size) {
    if (part == _ConnectorPart.none) return;
    double x = size.width / 2;
    if (part == _ConnectorPart.start) {
      // Starts behind the header's icon, which is 47 high and stands at the top.
      drawConnectorLine(canvas, color, x, 47 / 2, size.height);
      return;
    }
    if (part == _ConnectorPart.middle) drawConnectorLine(canvas, color, x, 0, size.height);
    drawConnectorElbow(canvas, color, x, size.height / 2, size.width - 2);
  }

  @override
  bool shouldRepaint(_ConnectorPainter old) =>
      old.color != color || old.part != part;
}

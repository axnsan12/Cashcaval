import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/linkHighlighter.dart';
import 'package:budget/struct/noteLabels.dart';
import 'package:budget/widgets/noteLabelWidgets.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/depositWords.dart';
import 'package:budget/struct/depositsCategory.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/selectCategory.dart';
import 'package:budget/widgets/browsableChips.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart';
import 'package:budget/widgets/transactionLinksSection.dart' show describeLink;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The units a quantity can have. "pcs" is stored as no unit.
const List<String> quantityUnits = ["pcs", "kg", "g", "l", "ml"];

// What the item sheet hands back: the edited item, or a request to delete it.
class CompositeItemSheetResult {
  const CompositeItemSheetResult.saved(CompositeItemDraft this.item)
    : deleted = false;
  const CompositeItemSheetResult.deleted() : item = null, deleted = true;
  final CompositeItemDraft? item;
  final bool deleted;
}

// Opens the sheet for one item of `draft`. Returns null when the user closes it without Done.
Future<CompositeItemSheetResult?> openCompositeItemSheet(
  BuildContext context, {
  required CompositeItemDraft item,
  required CompositeDraft draft,
  required bool isNew,
}) async {
  dynamic result = await openBottomSheet(
    context,
    fullSnap: true,
    CompositeItemSheet(item: item.copy(), draft: draft, isNew: isNew),
  );
  return result is CompositeItemSheetResult ? result : null;
}

// Edits one item of a composite: its name, kind, quantity and amount, category or transfer account,
// note, tags, goal and budget exclusions.
class CompositeItemSheet extends StatefulWidget {
  const CompositeItemSheet({
    required this.item,
    required this.draft,
    required this.isNew,
    super.key,
  });
  final CompositeItemDraft item;
  final CompositeDraft draft;
  final bool isNew;

  @override
  State<CompositeItemSheet> createState() => _CompositeItemSheetState();
}

class _CompositeItemSheetState extends State<CompositeItemSheet> {
  late CompositeItemDraft item = widget.item;
  late TextEditingController nameController = TextEditingController(
    text: item.name,
  );
  late TextEditingController noteController = LinkHighlighter(
    initialText: item.note,
  );
  // The tags and people of this item and the words of its note that name them. The note belongs to
  // the item alone, so the words select for the item alone.
  late NoteLabels noteLabels = NoteLabels(
    noteController: noteController,
    tagPks: item.tagPks,
    personPks: item.personPks,
    onSelectionChanged: () {
      item.tagPks = noteLabels.selectedPks(LabelKind.tag);
      item.personPks = noteLabels.selectedPks(LabelKind.person);
    },
  );
  TransactionCategory? category;
  TransactionCategory? subCategory;
  // The transaction the item gives money back for.
  Transaction? linkTarget;

  @override
  void initState() {
    super.initState();
    loadCategories();
  }

  @override
  void dispose() {
    noteLabels.dispose();
    noteController.dispose();
    nameController.dispose();
    super.dispose();
  }

  Future<void> loadCategories() async {
    TransactionCategory? main = item.categoryPk == null
        ? null
        : await database.getCategoryInstanceOrNull(item.categoryPk!);
    TransactionCategory? sub = item.subCategoryPk == null
        ? null
        : await database.getCategoryInstanceOrNull(item.subCategoryPk!);
    Transaction? target = item.linkedTransactionFk == null
        ? null
        : await database.tryGetTransactionFromPk(item.linkedTransactionFk!);
    if (mounted) {
      setState(() {
        category = main;
        subCategory = sub;
        linkTarget = target;
      });
    }
  }

  TransactionWallet? get account => Provider.of<AllWallets>(
    context,
    listen: false,
  ).indexedByPk[widget.draft.walletPk];

  int get decimals => account?.decimals ?? 2;

  void setKind(CompositeItemKind kind) {
    setState(() {
      CompositeItemKind old = item.kind;
      item.kind = kind;
      if (kind == CompositeItemKind.transfer) {
        item.categoryPk = null;
        item.subCategoryPk = null;
        item.quantity = null;
        item.quantityUnit = null;
        item.unitPrice = null;
        item.objectiveFk = null;
        item.budgetFksExclude = null;
        if (old != CompositeItemKind.transfer) item.amount = -item.amount.abs();
        category = null;
        subCategory = null;
      } else {
        if (old == CompositeItemKind.transfer) {
          item.transferWalletPk = null;
          item.legAmount = null;
        }
        item.amount = signedForKind(item.amount, kind);
      }
    });
  }

  void setCategory(TransactionCategory selected) {
    setState(() {
      category = selected;
      item.categoryPk = selected.categoryPk;
      if (subCategory?.mainCategoryPk != selected.categoryPk) {
        subCategory = null;
        item.subCategoryPk = null;
      }
      // A category of the other kind turns an expense into income and back.
      if (!item.isTransfer) {
        CompositeItemKind kind = selected.income
            ? CompositeItemKind.income
            : CompositeItemKind.expense;
        if (kind != item.kind) {
          item.kind = kind;
          item.amount = signedForKind(item.amount, kind);
        }
      }
    });
  }

  // Puts the item in the Deposits category the first time a typed name holds a deposit word, unless
  // the user picked a category in this sheet. The item keeps its kind: a deposit voucher stays
  // income.
  bool categoryPicked = false;
  bool depositsPicked = false;
  Future<void> maybePickDeposits(String name) async {
    if (item.isTransfer ||
        categoryPicked ||
        depositsPicked ||
        item.categoryPk == depositsCategoryPk ||
        !mentionsDeposit(name)) return;
    depositsPicked = true;
    TransactionCategory? deposits =
        await database.getCategoryInstanceOrNull(depositsCategoryPk);
    if (deposits == null || deposits.archived || !mounted || categoryPicked) return;
    setState(() {
      category = deposits;
      item.categoryPk = deposits.categoryPk;
      subCategory = null;
      item.subCategoryPk = null;
    });
  }

  void setSubCategory(TransactionCategory? selected) {
    setState(() {
      bool toggleOff = selected?.categoryPk == subCategory?.categoryPk;
      subCategory = toggleOff ? null : selected;
      item.subCategoryPk = subCategory?.categoryPk;
    });
  }

  Future<void> enterAmount({
    required String title,
    required double? initial,
    required String? walletPk,
    required void Function(double amount) onAmount,
    bool allDecimals = false,
  }) async {
    await openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: title,
        hasPadding: false,
        underTitleSpace: false,
        child: SelectAmount(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          walletPkForCurrency: walletPk,
          onlyShowCurrencyIcon: true,
          allDecimals: allDecimals,
          amountPassed: initial == null || initial == 0
              ? ""
              : removeTrailingZeroes(initial.abs().toString()),
          setSelectedAmount: (amount, _) => setState(() => onAmount(amount)),
          next: () => popRoute(context),
          nextLabel: "set-amount".tr(),
        ),
      ),
    );
  }

  Future<void> enterQuantity() async {
    String? unit = item.quantityUnit;
    await openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "quantity".tr(),
        hasPadding: false,
        underTitleSpace: false,
        child: StatefulBuilder(
          builder: (context, setSheetState) {
            return Column(
              children: [
                SelectChips(
                  allowMultipleSelected: false,
                  items: quantityUnits,
                  getLabel: (String u) => u,
                  getSelected: (String u) => (unit ?? "pcs") == u,
                  onSelected: (String u) {
                    setSheetState(() => unit = u == "pcs" ? null : u);
                    setState(() => item.quantityUnit = unit);
                  },
                ),
                Padding(
                  padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: 18,
                  ),
                  child: SelectAmountValue(
                    amountPassed: item.quantity == null
                        ? ""
                        : removeTrailingZeroes(item.quantity.toString()),
                    suffix: unit == null ? "" : " $unit",
                    setSelectedAmount: (amount, _) => setState(() {
                      if (amount == 0) {
                        applyQuantity(
                          item,
                          clearQuantity: true,
                          decimals: decimals,
                        );
                      } else {
                        item.quantityUnit = unit;
                        applyQuantity(
                          item,
                          quantity: amount,
                          unitPrice:
                              item.unitPrice ?? item.amount.abs() / amount,
                          decimals: decimals,
                        );
                      }
                    }),
                    next: () => popRoute(context),
                    nextLabel: "done".tr(),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    String? blocker = itemBlocker();
    return PopupFramework(
      title: widget.isNew ? "add-item".tr() : "edit-item".tr(),
      hasPadding: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TitleInput(
            labelText: "name".tr(),
            titleInputController: nameController,
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
            alsoSearchCategories: !item.isTransfer,
            resizePopupWhenChanged: true,
            setSelectedTitle: (title) {
              item.name = title;
              maybePickDeposits(title);
            },
            setSelectedCategory: (c) {
              if (!item.isTransfer) setCategory(c);
            },
            setSelectedSubCategory: (c) {
              if (!item.isTransfer) setSubCategory(c);
            },
          ),
          SizedBox(height: 12),
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
            child: SizedBox(
              width: double.infinity,
              child: SegmentedButton<CompositeItemKind>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(
                    value: CompositeItemKind.expense,
                    label: Text("expense".tr()),
                  ),
                  ButtonSegment(
                    value: CompositeItemKind.income,
                    label: Text("income".tr()),
                  ),
                  ButtonSegment(
                    value: CompositeItemKind.transfer,
                    label: Text("transfer".tr()),
                  ),
                ],
                selected: {item.kind},
                onSelectionChanged: (kinds) => setKind(kinds.first),
              ),
            ),
          ),
          SizedBox(height: 12),
          if (!item.isTransfer) ...expenseFields(wallets),
          if (item.isTransfer) ...transferFields(wallets),
          SizedBox(height: 8),
          Focus(
            onFocusChange: noteLabels.setNoteFocused,
            child: TextInput(
              labelText: "notes-placeholder".tr(),
              controller: noteController,
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.sticky_note_2_outlined
                  : Icons.sticky_note_2_rounded,
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
              minLines: 1,
              maxLines: 4,
              onChanged: (text) => item.note = text,
            ),
          ),
          HashtagSuggestionBar(
            labels: noteLabels,
            onReplaced: (text) => item.note = text,
          ),
          NoteHashtagChips(labels: noteLabels),
          ListenableBuilder(
            listenable: noteLabels,
            builder: (context, _) =>
                SizedBox(height: noteLabels.hasHashtagChips ? 10 : 16),
          ),
          NoteLabelRow(labels: noteLabels, kind: LabelKind.tag),
          SizedBox(height: 4),
          NoteLabelRow(labels: noteLabels, kind: LabelKind.person),
          if (!item.isTransfer) ...[
            SelectObjective(
              setSelectedObjective: (pk) =>
                  setState(() => item.objectiveFk = pk),
              selectedObjectivePk: item.objectiveFk,
              objectiveType: ObjectiveType.goal,
              horizontalBreak: true,
            ),
            SelectExcludeBudget(
              setSelectedExcludedBudgets: (pks) =>
                  setState(() => item.budgetFksExclude = pks),
              selectedExcludedBudgetPks: item.budgetFksExclude,
            ),
          ],
          SizedBox(height: 14),
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
            child: Row(
              children: [
                Expanded(
                  child: Button(
                    label: widget.isNew ? "cancel".tr() : "delete-item".tr(),
                    expandedLayout: true,
                    color: Theme.of(context).colorScheme.secondaryContainer,
                    textColor: Theme.of(context)
                        .colorScheme
                        .onSecondaryContainer,
                    onTap: () => widget.isNew
                        ? popRoute(context)
                        : popRoute(
                            context,
                            const CompositeItemSheetResult.deleted(),
                          ),
                  ),
                ),
                SizedBox(width: 13),
                Expanded(
                  child: Button(
                    label: blocker == null ? "done".tr() : blocker.tr(),
                    expandedLayout: true,
                    disabled: blocker != null,
                    onTap: () {
                      item.name = nameController.text.trim();
                      popRoute(context, CompositeItemSheetResult.saved(item));
                    },
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: 10),
        ],
      ),
    );
  }

  // Why Done is not possible yet, as a translation key, or null.
  String? itemBlocker() {
    if (item.isTransfer) {
      if (item.transferWalletPk == null) return "transfer-item-needs-account";
      if (item.transferWalletPk == widget.draft.walletPk) {
        return "transfer-item-own-account";
      }
    } else if (item.categoryPk == null) {
      return "item-needs-category";
    }
    return null;
  }

  List<Widget> expenseFields(AllWallets wallets) {
    String? currency = account?.currency;
    bool hasQuantity = item.quantity != null;
    Widget amountField = _ValueField(
      key: const ValueKey("item-amount"),
      label: "amount".tr(),
      value: convertToMoney(
        wallets,
        item.amount.abs(),
        currencyKey: currency,
        decimals: decimals,
      ),
      bold: true,
      color: item.amount < 0
          ? getColor(context, "expenseAmount")
          : getColor(context, "incomeAmount"),
      onTap: () => enterAmount(
        title: "amount".tr(),
        initial: item.amount,
        walletPk: widget.draft.walletPk,
        onAmount: (amount) =>
            applyQuantity(item, amount: amount, decimals: decimals),
      ),
    );
    return [
      Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: _ValueField(
                key: const ValueKey("item-quantity"),
                label: "quantity".tr(),
                value: hasQuantity
                    ? formatQuantity(item.quantity!, item.quantityUnit)
                    : "–",
                onTap: enterQuantity,
              ),
            ),
            _Operator("×"),
            Expanded(
              child: _ValueField(
                key: const ValueKey("item-unit-price"),
                label: "unit-price".tr(),
                value: item.unitPrice == null
                    ? "–"
                    : convertToMoney(
                        wallets,
                        item.unitPrice!,
                        currencyKey: currency,
                        allDecimals: true,
                      ),
                onTap: () => enterAmount(
                  title: "unit-price".tr(),
                  initial: item.unitPrice,
                  walletPk: widget.draft.walletPk,
                  allDecimals: true,
                  onAmount: (price) => applyQuantity(
                    item,
                    quantity: item.quantity ?? 1,
                    unitPrice: price,
                    decimals: decimals,
                  ),
                ),
              ),
            ),
            _Operator("="),
            Expanded(child: amountField),
          ],
        ),
      ),
      SizedBox(height: 14),
      _SectionHeader("category".tr().capitalizeFirst),
      SelectCategory(
        horizontalList: true,
        popRoute: false,
        selectedCategory: category,
        setSelectedCategory: (c) {
          categoryPicked = true;
          setCategory(c);
        },
        hideCategoryFks: const [balanceCorrectionCategoryPk],
        listPadding: const EdgeInsetsDirectional.symmetric(horizontal: 13),
      ),
      if (category != null)
        SelectSubcategoryChips(
          selectedCategoryPk: category!.categoryPk,
          selectedSubCategoryPk: subCategory?.categoryPk,
          setSelectedSubCategory: setSubCategory,
          padding: const EdgeInsetsDirectional.only(top: 4, bottom: 4),
        ),
      if (linkTarget != null && item.linkedTransactionFk != null)
        Padding(
          key: const ValueKey("item-link-line"),
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
          child: TextFont(
            text: describeLink(item.linkType ?? TransactionLinkType.refund, linkTarget!,
                rowDate: widget.draft.date),
            fontSize: 14,
            maxLines: 4,
            textColor: getColor(context, "textLight"),
          ),
        )
      else if (countsAgainstReceipt(wallets) case String line)
        Padding(
          key: const ValueKey("counts-against-receipt"),
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
          child: TextFont(
            text: line,
            fontSize: 14,
            maxLines: 4,
            textColor: getColor(context, "textLight"),
          ),
        ),
    ];
  }

  // Describes an item whose sign is the opposite of its category's, such as a discount in an
  // expense category: it counts against the receipt in totals, as less spending or less income.
  // Returns null for other items.
  String? countsAgainstReceipt(AllWallets wallets) {
    TransactionCategory? main = category;
    if (main == null || item.isTransfer || item.amount == 0) return null;
    bool income = item.amount > 0;
    if (income == main.income) return null;
    String amount = convertToMoney(wallets, item.amount.abs(),
        currencyKey: account?.currency, decimals: decimals);
    String name = (subCategory ?? main).name;
    return (income ? "counts-against-receipt-spending" : "counts-against-receipt-income")
        .tr(args: [amount, name]);
  }

  List<Widget> transferFields(AllWallets wallets) {
    bool outgoing = item.amount <= 0;
    TransactionWallet? from = account;
    TransactionWallet? to = wallets.indexedByPk[item.transferWalletPk];
    List<TransactionWallet> choices = [
      for (TransactionWallet w in wallets.list)
        if (w.walletPk != widget.draft.walletPk &&
            (w.archived == false || w.walletPk == item.transferWalletPk))
          w,
    ];
    return [
      Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
        child: Row(
          children: [
            SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(value: true, label: Text("transfer-to".tr())),
                ButtonSegment(value: false, label: Text("transfer-from".tr())),
              ],
              selected: {outgoing},
              onSelectionChanged: (values) => setState(() {
                item.amount = values.first
                    ? -item.amount.abs()
                    : item.amount.abs();
              }),
            ),
            SizedBox(width: 12),
            Expanded(
              child: Tappable(
                key: const ValueKey("item-amount"),
                color: Colors.transparent,
                borderRadius: 10,
                onTap: () => enterAmount(
                  title: "amount".tr(),
                  initial: item.amount,
                  walletPk: widget.draft.walletPk,
                  onAmount: (amount) =>
                      item.amount = outgoing ? -amount.abs() : amount.abs(),
                ),
                child: Padding(
                  padding: const EdgeInsetsDirectional.symmetric(vertical: 6),
                  child: TextFont(
                    text:
                        (outgoing ? "−" : "+") +
                        convertToMoney(
                          wallets,
                          item.amount.abs(),
                          currencyKey: from?.currency,
                          decimals: decimals,
                        ),
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                    textAlign: TextAlign.end,
                    textColor: outgoing
                        ? getColor(context, "expenseAmount")
                        : getColor(context, "incomeAmount"),
                    maxLines: 1,
                    autoSizeText: true,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      SizedBox(height: 12),
      _SectionHeader("account".tr()),
      BrowsableChips(
        title: "accounts".tr(),
        allowMultipleSelected: false,
        items: choices,
        getLabel: (TransactionWallet w) => getWalletStringName(wallets, w),
        getSelected: (TransactionWallet w) =>
            w.walletPk == item.transferWalletPk,
        onSelected: (TransactionWallet w) => setState(() {
          if (to?.currency != w.currency) item.legAmount = null;
          item.transferWalletPk = w.walletPk;
        }),
      ),
      if (from != null && to != null) otherSide(wallets, from, to),
    ];
  }

  // The line that says what the other account gets: "Savings receives +135.00". Across currencies
  // it adds the rate and an Edit link that sets the leg's own amount.
  Widget otherSide(
    AllWallets wallets,
    TransactionWallet from,
    TransactionWallet to,
  ) {
    double leg = transferLegAmount(
      itemAmount: item.amount,
      from: from,
      to: to,
      draftLegAmount: item.legAmount,
      oldItemAmount: item.savedAmount,
      oldLegAmount: item.savedLegAmount,
    );
    bool crossCurrency = from.currency != to.currency;
    String amount =
        (leg >= 0 ? "+" : "−") +
        convertToMoney(
          wallets,
          leg.abs(),
          currencyKey: to.currency,
          decimals: to.decimals,
        );
    String text = (leg >= 0 ? "account-receives" : "account-sends").tr(
      args: [to.name, amount],
    );
    if (crossCurrency && item.amount != 0 && leg != 0) {
      // The rate reads from the currency worth more, as "1 EUR = 5.3446 RON".
      double rate = leg.abs() / item.amount.abs();
      String fromCode = (from.currency ?? "").toUpperCase();
      String toCode = (to.currency ?? "").toUpperCase();
      text += rate >= 1
          ? " · 1 $fromCode = ${rate.toStringAsFixed(4)} $toCode"
          : " · 1 $toCode = ${(1 / rate).toStringAsFixed(4)} $fromCode";
    }
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 22, end: 22, top: 6),
      child: Text.rich(
        TextSpan(
          style: TextStyle(
            fontSize: 14,
            color: getColor(context, "textLight"),
            fontFamily: textFontFamily(),
          ),
          children: [
            TextSpan(text: text),
            if (crossCurrency) ...[
              TextSpan(text: " "),
              WidgetSpan(
                alignment: PlaceholderAlignment.baseline,
                baseline: TextBaseline.alphabetic,
                child: Tappable(
                  key: const ValueKey("edit-leg-amount"),
                  color: Colors.transparent,
                  borderRadius: 5,
                  onTap: () => enterAmount(
                    title: "amount".tr(),
                    initial: leg,
                    walletPk: to.walletPk,
                    onAmount: (amount) => item.legAmount = amount.abs(),
                  ),
                  child: Text(
                    "edit".tr(),
                    style: TextStyle(
                      fontSize: 14,
                      color: Theme.of(context).colorScheme.primary,
                      fontFamily: textFontFamily(),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 22, end: 22, bottom: 6),
      child: TextFont(
        text: text,
        fontSize: 14,
        fontWeight: FontWeight.bold,
        textColor: getColor(context, "textLight"),
      ),
    );
  }
}

class _Operator extends StatelessWidget {
  const _Operator(this.symbol);
  final String symbol;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 6, end: 6, bottom: 12),
      child: TextFont(
        text: symbol,
        fontSize: 18,
        textColor: getColor(context, "textLight"),
      ),
    );
  }
}

// A labelled value that opens an input on tap, such as the quantity or the amount of an item.
class _ValueField extends StatelessWidget {
  const _ValueField({
    required this.label,
    required this.value,
    required this.onTap,
    this.bold = false,
    this.color,
    super.key,
  });
  final String label;
  final String value;
  final VoidCallback onTap;
  final bool bold;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Tappable(
      color: (appStateSettings["materialYou"]
          ? Theme.of(context).colorScheme.secondaryContainer
          : getColor(context, "canvasContainer")),
      borderRadius: 12,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: 10,
          vertical: 8,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextFont(
              text: label,
              fontSize: 12,
              textColor: getColor(context, "textLight"),
              maxLines: 1,
            ),
            SizedBox(height: 2),
            TextFont(
              text: value,
              fontSize: 16,
              fontWeight: bold ? FontWeight.bold : FontWeight.normal,
              textColor: color,
              maxLines: 1,
              autoSizeText: true,
              minFontSize: 10,
            ),
          ],
        ),
      ),
    );
  }
}

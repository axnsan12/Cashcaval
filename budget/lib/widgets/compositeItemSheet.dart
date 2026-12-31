import 'dart:convert';

import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/openTransaction.dart' show openStoredTransaction;
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/linkHighlighter.dart';
import 'package:budget/struct/noteLabels.dart';
import 'package:budget/widgets/noteLabelWidgets.dart';
import 'package:budget/struct/compositeCategory.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/depositWords.dart';
import 'package:budget/struct/depositsCategory.dart';
import 'package:budget/struct/balanceTransfer.dart' show TransferAmounts, roundToDecimals, transferRateOn;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/categoryHeading.dart';
import 'package:budget/widgets/externalTransactionChip.dart' show BankBoxData;
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/legBankBox.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart' show discardChangesPopup;
import 'package:budget/widgets/paymentRateSheet.dart' show HeaderRateLine;
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/accountPicker.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transferAmounts.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart';
import 'package:budget/struct/transactionLinks.dart'
    show canBeLinkSide, canHaveLinked, isWholeComposite, linkFits, mainTransaction, wholeCompositeKey, withLink;
import 'package:budget/struct/linkedEdits.dart';
import 'package:budget/widgets/linkedEdits/itemLinks.dart';
import 'package:budget/widgets/linkedEdits/linkedPage.dart';
import 'package:budget/widgets/linkPickerSheet.dart' show LinkPick, linkTypeName, openLinkPicker;
import 'package:budget/widgets/transactionLinksSection.dart'
    show AddLinkedButtons, LinkedCard, MainTransactionRow;
import 'package:budget/struct/ai/categoryQuestion.dart' show CategoryAsk;
import 'package:budget/widgets/pickWithSuggestion.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:sliding_sheet/sliding_sheet.dart' show SheetController;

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

// Opens the sheet for one item of `draft`. Returns null when the user closes it without Done, which Back, a swipe
// and a tap outside ask about once something was changed.
Future<CompositeItemSheetResult?> openCompositeItemSheet(
  BuildContext context, {
  required CompositeItemDraft item,
  required CompositeDraft draft,
  required bool isNew,
  bool? income,
  ItemLinks? links,
}) async {
  // Loaded before the sheet opens, so its heading starts in the category's colour.
  TransactionCategory? category = await _categoryOrNull(item.categoryPk);
  TransactionCategory? subCategory = await _categoryOrNull(item.subCategoryPk);
  // Loaded before as well, so the sheet opens in its full height.
  BankBoxData? bankBox = await loadLegBankBox(item);
  if (!context.mounted) return null;
  GlobalKey<_CompositeItemSheetState> sheet = GlobalKey();
  dynamic result = await openBottomSheet(
    context,
    fullSnap: true,
    canDismiss: () => sheet.currentState?.hasChanges != true,
    onDismissPrevented: ({required bool backButton}) => discardChangesPopup(context, forceShow: true),
    CompositeItemSheet(
      key: sheet,
      item: item.copy(),
      draft: draft,
      isNew: isNew,
      income: income ?? draft.income,
      links: links,
      category: category,
      subCategory: subCategory,
      bankBox: bankBox,
    ),
  );
  return result is CompositeItemSheetResult ? result : null;
}

Future<TransactionCategory?> _categoryOrNull(String? categoryPk) async =>
    categoryPk == null
    ? null
    : await database.getCategoryInstanceOrNull(categoryPk);

// Edits one item of a composite: its name, kind, quantity and amount, category or transfer account,
// note, tags, goal and budget exclusions.
class CompositeItemSheet extends StatefulWidget {
  const CompositeItemSheet({
    required this.item,
    required this.draft,
    required this.isNew,
    required this.income,
    this.links,
    this.category,
    this.subCategory,
    this.bankBox,
    super.key,
  });
  final CompositeItemDraft item;
  final CompositeDraft draft;
  final bool isNew;
  // Whether the transaction is an income. Money from another account is an item only there. For an expense it is what that
  // account paid, which the page asks for beside its accounts.
  final bool income;
  // The fees and refunds of the page. Null where there are none, such as in the review of a scan.
  final ItemLinks? links;
  // The item's category and subcategory as the sheet opens.
  final TransactionCategory? category;
  final TransactionCategory? subCategory;
  // The bank transactions of a transfer's other side as the sheet opens.
  final BankBoxData? bankBox;

  @override
  State<CompositeItemSheet> createState() => _CompositeItemSheetState();
}

class _CompositeItemSheetState extends State<CompositeItemSheet> {
  late CompositeItemDraft item = widget.item;
  late TextEditingController nameController = TextEditingController(
    text: item.name,
  );
  // The item as it is stored, which refunds and fees can be linked to.
  Transaction? saved;
  late TextEditingController noteController = LinkHighlighter(
    initialText: item.note,
  );
  // The sheet's route, which says whether it is still open while it slides out.
  ModalRoute<dynamic>? route;
  // The tags and people that the note of this item names. The ones of the whole composite stand before them and can't be
  // taken off here.
  late NoteLabels noteLabels = NoteLabels(
    noteController: noteController,
    tagPks: item.tagPks,
    personPks: item.personPks,
    offWords: item.offWords,
    fixedTagPks: widget.draft.tagPks,
    fixedPersonPks: widget.draft.personPks,
    onChanged: () {
      item
        ..tagPks = noteLabels.selectedPks(LabelKind.tag)
        ..personPks = noteLabels.selectedPks(LabelKind.person)
        ..offWords = noteLabels.offWords;
      checkForChanges();
    },
    onFull: showNoteFull,
    isOpen: () => route?.isActive != false,
    unsaved: widget.draft.unsavedLabels,
  );
  late TransactionCategory? category = widget.category;
  late TransactionCategory? subCategory = widget.subCategory;
  // The Balance Correction category, whose icon heads a transfer item.
  TransactionCategory? transferCategory;
  // The transaction that the item is a fee or a refund for.
  Transaction? linkTarget;
  // Whether the user made the item a fee or a refund and hasn't chosen yet what it is for.
  bool lacksMain = false;
  // What the item had before the user picked the other type, which brings it back.
  (Transaction, TransactionLinkType)? mainBefore;
  ({double? quantity, String? unit, double? unitPrice})? quantityBefore;

  // The item as the sheet opened.
  late final String openedItem = signature();
  // Whether closing the sheet now would lose a change.
  bool hasChanges = false;
  // The page's new fees and refunds as the sheet opened with them.
  LinkedEdits? openedLinks;
  // Whether the item still has the amount that a new one starts with: what the total lacks.
  late bool amountIsSuggested = widget.isNew && item.amount != 0;

  // A tap on a chip writes in the note without `onChanged`, so the text comes from the fields.
  String signature() => jsonEncode(itemSignature(item.copy()
    ..name = nameController.text
    ..note = noteController.text));

  // Tells the sheet when it may or may not close anymore.
  void checkForChanges() {
    bool changed = openedLinks?.sameAs(widget.links!.edits) == false || signature() != openedItem;
    if (changed == hasChanges) return;
    hasChanges = changed;
    // The sheet can't rebuild while this widget builds.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) SheetController.of(context)?.rebuild();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    checkForChanges();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    route = ModalRoute.of(context);
  }

  @override
  void initState() {
    super.initState();
    openedItem;
    if (widget.links case ItemLinks links) openedLinks = LinkedEdits.from(links.edits);
    nameController.addListener(nameChanged);
    noteController.addListener(checkForChanges);
    loadCategories();
    // The row of subcategories opens after the sheet took its height.
    if (widget.category != null) fitSheet(after: const [850]);
  }

  @override
  void dispose() {
    noteLabels.dispose();
    noteController.dispose();
    nameController.dispose();
    nameFocus.dispose();
    super.dispose();
  }

  Future<void> loadCategories() async {
    TransactionCategory? main = await _categoryOrNull(item.categoryPk);
    TransactionCategory? sub = await _categoryOrNull(item.subCategoryPk);
    TransactionCategory? transfers =
        await _categoryOrNull(balanceCorrectionCategoryPk);
    Transaction? target = item.mainKey == null
        ? null
        : widget.links?.linkedTo?.at(item.mainKey) ?? await mainTransaction(database, item.mainKey);
    Transaction? stored = widget.draft.compositePk == null || item.transactionPk == null
        ? null
        : await database.tryGetTransactionFromPk(item.transactionPk!);
    if (mounted) {
      setState(() {
        saved = stored?.compositeFk == null ? null : stored;
        category = main;
        subCategory = sub;
        transferCategory = transfers;
        linkTarget = target;
      });
    }
  }

  TransactionWallet? get account => Provider.of<AllWallets>(
    context,
    listen: false,
  ).indexedByPk[widget.draft.walletPk];

  // The currency of the item's amounts, which is the receipt's own when it is in another one than its account.
  String? get currency => widget.draft.currencyIn(account);
  int get decimals => widget.draft.decimalsIn(account);

  // Brings the end of the sheet back into view after its content grew, such as when the transfer
  // fields or a row of subcategories show up. The row of subcategories opens over 800 ms, so the
  // sheet settles once more after it. A sheet that is scrolled already fills the screen, and stays
  // where it is.
  void fitSheet({List<int> after = const [100, 850]}) {
    for (int delay in after) {
      Future.delayed(Duration(milliseconds: delay), () {
        if (!mounted) return;
        SheetController? sheet = SheetController.of(context);
        if (sheet?.state?.isAtTop != true) return;
        sheet!.snapToExtent(0, duration: const Duration(milliseconds: 300));
      });
    }
  }

  void setKind(CompositeItemKind kind) {
    CompositeItemKind old = item.kind;
    setState(() {
      item.kind = kind;
      if (kind == CompositeItemKind.transfer) {
        item.categoryPk = null;
        item.subCategoryPk = null;
        item.quantity = null;
        item.quantityUnit = null;
        item.unitPrice = null;
        item.takeGoalAndBudgets(
            (objectiveFk: null, manualBudgetFk: null, budgetFksExclude: null));
        if (old != CompositeItemKind.transfer) {
          item.transfersIn = false;
          item.amount = -item.amount.abs();
        }
        category = null;
        subCategory = null;
        item.clearLink();
        lacksMain = false;
        linkTarget = null;
      } else {
        if (old == CompositeItemKind.transfer) {
          item.transferWalletPk = null;
          item.legAmount = null;
          item.unevenSides = false;
          // The item starts with the receipt's category, goal and budgets, as a new one does.
          CategoryChoice? root = widget.draft.rootCategory;
          item.categoryPk = root?.categoryPk;
          item.subCategoryPk = root?.subCategoryPk;
          item.takeGoalAndBudgets(goalAndBudgetsOfNewItem(widget.draft));
          loadCategories();
        }
        item.amount = signedForKind(item.amount, kind);
        followKind();
      }
    });
    // Transfers have other fields than expenses and income.
    if (old != kind &&
        (old == CompositeItemKind.transfer ||
            kind == CompositeItemKind.transfer)) {
      fitSheet();
    }
  }

  // Opens the category picker of the add page, with the subcategories after it.
  Future<void> pickCategory() => pickWithSuggestion(
    CategoryAsk(
      title: item.name,
      amount: item.amount,
      currency: currency,
      income: item.kind == CompositeItemKind.income,
    ),
    (suggester) => selectCategorySequence(
    context,
    suggester: suggester,
    selectedCategory: category,
    setSelectedCategory: (c) {
      categoryPicked = true;
      setCategory(c);
    },
    selectedSubCategory: subCategory,
    setSelectedSubCategory: (c) => setSubCategory(c, toggle: false),
    skipIfSet: false,
    // A discount is income in an expense category, so its category decides which ones to list.
    selectedIncomeInitial:
        category?.income ?? item.kind == CompositeItemKind.income,
    hideCategoryFks: const [balanceCorrectionCategoryPk],
  ));

  // Whether the item can be a fee or a refund. One with fees or refunds of its own can't, and neither can a transfer.
  bool offersLinkType(List<Transaction> linked) =>
      !item.isTransfer &&
      linked.isEmpty &&
      (saved == null ? widget.links != null : canBeLinkSide(saved!));

  bool get isFeeOrRefund => item.isLinked || lacksMain;

  // The kind that the types show: that of the main transaction, or the one that fits the sign.
  TransactionLinkType get shownLinkType => item.isLinked
      ? item.linkType ?? TransactionLinkType.refund
      : item.income
          ? TransactionLinkType.refund
          : TransactionLinkType.fee;

  // Makes the item a fee or a refund, or an ordinary one. Neither has a quantity.
  void setFeeOrRefund(bool on) {
    if (on == isFeeOrRefund) return;
    setState(() {
      if (on) {
        quantityBefore = (quantity: item.quantity, unit: item.quantityUnit, unitPrice: item.unitPrice);
        applyQuantity(item, clearQuantity: true, decimals: decimals);
        switch (mainBefore) {
          case (Transaction main, TransactionLinkType type) when linkFits(main, income: item.income, type: type):
            item.linkTo(main, type);
            linkTarget = main;
          default:
            lacksMain = true;
        }
      } else {
        rememberMain();
        lacksMain = false;
        if (quantityBefore case ({double? quantity, String? unit, double? unitPrice}) before
            when before.quantity != null) {
          item
            ..quantity = before.quantity
            ..quantityUnit = before.unit;
          applyQuantity(item, amount: item.amount, decimals: decimals);
        }
      }
      item.staysOrdinary = !on;
    });
    fitSheet();
  }

  // Takes the main transaction off the item, and keeps it for when the type comes back.
  void rememberMain() {
    if (linkTarget case Transaction main when item.isLinked) mainBefore = (main, shownLinkType);
    item.clearLink();
    linkTarget = null;
  }

  // Runs after the item became an expense or an income. A refund is then a fee, for another transaction.
  void followKind() {
    if (!item.isLinked || linkTarget == null || linkFits(linkTarget!, income: item.income, type: shownLinkType)) {
      return;
    }
    rememberMain();
    lacksMain = true;
  }

  // Opens the picker of the transaction that the item is for. Done saves the choice with the item.
  Future<void> pickLink() async {
    Transaction row = saved ?? _unsavedRow();
    LinkPick? pick = await openLinkPicker(
      context,
      row: withLink(row.copyWith(amount: item.amount, income: item.income), null, null),
      current: linkTarget,
      currentType: linkTarget == null ? null : item.linkType,
      severalItems: false,
      within: widget.links?.linkedTo,
    );
    if (pick?.target == null || !mounted) return;
    setState(() {
      item.linkTo(pick!.target, pick.type);
      linkTarget = pick.target;
      lacksMain = false;
    });
  }

  // The item as a row that isn't stored. While a transaction is split, it has the key of that, which can't be what one of
  // its own items is for.
  Transaction _unsavedRow() {
    EditedMain main = mainNow();
    Transaction row = main.at(item.key)!;
    return isWholeComposite(main.whole) ? row : row.copyWith(transactionPk: main.whole.transactionPk);
  }

  // Opens the page of the transaction that the item is for. The user can change or delete it there.
  Future<void> openMain() async {
    String key = linkTarget!.transactionPk;
    String? compositePk = widget.draft.compositePk;
    await openStoredTransaction(context, linkTarget!,
        openedFrom: compositePk == null ? null : wholeCompositeKey(compositePk));
    Transaction? stored = await mainTransaction(database, key);
    if (!mounted || item.mainKey != key) return;
    setState(() {
      linkTarget = stored;
      if (stored == null) item.clearLink();
    });
  }

  // The page's transaction with the item as it is now.
  EditedMain mainNow() => widget.links!.mainWith(item..name = nameController.text);

  // Adds a fee or money that came back for the item, which the page saves with it.
  Future<void> addLinked(TransactionLinkType type) async {
    EditedMain main = widget.links!.withLinked(mainNow());
    takeLinked(await openNewLinked(context, main, main.at(item.key)!, type));
  }

  Future<void> openLinked(Transaction row) async {
    EditedMain main = widget.links!.withLinked(mainNow());
    LinkedEdit? edit = widget.links!.edits
        .following(main, widget.links!.accounts)
        .where((e) => e.key == widget.links!.edits.of(row)?.key)
        .firstOrNull;
    if (edit != null) return takeLinked(await openHeldLinked(context, main, edit));
    await openSavedLinked(context, row);
    await widget.links!.reread();
    if (mounted) setState(() {});
  }

  void takeLinked(LinkedEdit? edit) {
    if (edit == null || !mounted) return;
    setState(() => widget.links!.edits.put(edit));
  }

  void setCategory(TransactionCategory selected) {
    TransactionCategory? before = category;
    setState(() {
      category = selected;
      item.categoryPk = selected.categoryPk;
      if (subCategory?.mainCategoryPk != selected.categoryPk) {
        subCategory = null;
        item.subCategoryPk = null;
      }
      // A category of the other kind turns an expense into income and back. Between two categories of
      // one kind the item keeps its own, so a discount stays a discount.
      if (!item.isTransfer && before?.income != selected.income) {
        CompositeItemKind kind = selected.income
            ? CompositeItemKind.income
            : CompositeItemKind.expense;
        if (kind != item.kind) {
          item.kind = kind;
          item.amount = signedForKind(item.amount, kind);
          followKind();
        }
      }
    });
    if (before?.categoryPk != selected.categoryPk) fitSheet();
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

  // With `toggle`, selecting the subcategory the item has takes it off.
  void setSubCategory(TransactionCategory? selected, {bool toggle = true}) {
    setState(() {
      bool toggleOff =
          toggle && selected?.categoryPk == subCategory?.categoryPk;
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
    bool suggested = false,
    String? originalCurrency,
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
          originalCurrency: originalCurrency,
          onlyShowCurrencyIcon: true,
          allDecimals: allDecimals,
          amountPassed: initial == null || initial == 0
              ? ""
              : removeTrailingZeroes(initial.abs().toString()),
          amountIsSuggested: suggested,
          setSelectedAmount: (amount, _) => setState(() => onAmount(amount)),
          next: () => popRoute(context),
          nextLabel: "set-amount".tr(),
        ),
      ),
    );
  }

  Future<void> enterQuantity() async {
    String? unit = item.quantityUnit;
    bool hadQuantity = item.quantity != null;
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
                    // One piece is what a price without a quantity stands for, so the first digit replaces it.
                    amountPassed: item.quantity == null || item.quantity == 1 && item.quantityUnit == null
                        ? ""
                        : removeTrailingZeroes(item.quantity.toString()),
                    suffix: unit == null ? "" : " $unit",
                    // Done keeps the quantity when nothing is typed.
                    allowZero: hadQuantity,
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
    TransactionWallet? lacksLeg = blocker == null ? accountWithoutAmount(wallets) : null;
    bool lacksValue = nameMissing || lacksMain || lacksLeg != null;
    // The item as others can be linked to it, and what is linked to it.
    EditedMain? main = item.isTransfer || widget.links == null ? null : widget.links!.withLinked(mainNow());
    Transaction? self = main?.at(item.key);
    List<Transaction> linked = self == null ? const [] : main!.linkedTo(self).toList();
    bool canAdd = self != null && widget.links!.canAdd && canHaveLinked(self) && !lacksMain;
    return PopupFramework(
      heading: CategoryHeading(
        title: widget.isNew ? "add-item".tr() : "edit-item".tr(),
        category: item.isTransfer ? transferCategory : category,
        label: item.isTransfer ? "transfer".tr() : null,
        onTap: item.isTransfer ? null : pickCategory,
        bottom: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!item.isTransfer && category != null)
              SelectSubcategoryChips(
                selectedCategoryPk: category!.categoryPk,
                selectedSubCategoryPk: subCategory?.categoryPk,
                setSelectedSubCategory: setSubCategory,
                padding: const EdgeInsetsDirectional.only(bottom: 6),
              ),
            amountLine(),
            ...otherCurrencyLines(wallets),
          ],
        ),
      ),
      hasPadding: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TitleInput(
            labelText: "name".tr(),
            titleInputController: nameController,
            focusNode: nameFocus,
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
          if (offersLinkType(linked)) ...linkFields(),
          if (item.isTransfer)
            ...transferFields(wallets)
          else if (!isFeeOrRefund)
            if (countsAgainstReceipt(wallets) case String line)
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
          SizedBox(height: 12),
          NoteLabelsFocus(
            labels: noteLabels,
            child: TextInput(
              labelText: "notes-placeholder".tr(),
              controller: noteController,
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.sticky_note_2_outlined
                  : Icons.sticky_note_2_rounded,
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
              minLines: 1,
              maxLines: 4,
              inputFormatters: const [NoteLimitFormatter()],
              onChanged: (text) => item.note = text,
            ),
          ),
          HashtagSuggestionBar(
            labels: noteLabels,
            onReplaced: (text) => item.note = text,
          ),
          SizedBox(height: 16),
          NoteLabelRow(labels: noteLabels, kind: LabelKind.tag),
          SizedBox(height: 4),
          NoteLabelRow(labels: noteLabels, kind: LabelKind.person),
          if (!item.isTransfer) ...[
            SelectAddedBudget(
              setSelectedBudget: (Budget? budget, {bool isSharedBudget = false}) =>
                  setState(() => item.manualBudgetFk = budget?.budgetPk),
              selectedBudgetPk: item.manualBudgetFk,
              horizontalBreak: true,
            ),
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
          if (linked.isNotEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 7),
              child: LinkedCard(
                target: self!,
                linked: linked,
                edits: widget.links!.edits,
                onOpen: openLinked,
                onAdd: canAdd ? addLinked : null,
                margin: 9,
              ),
            ),
          if (canAdd && linked.isEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 14, start: 18, end: 18),
              child: AddLinkedButtons(onAdd: addLinked, of: "item"),
            ),
          if (savedLegOf(item) != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 7),
              child: LegBankBox(item: item, draft: widget.draft, initial: widget.bankBox, margin: 18),
            ),
          SizedBox(height: 14),
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
            child: Row(
              children: [
                Expanded(
                  child: Button(
                    label: widget.isNew
                        ? "cancel".tr()
                        : "delete-item".tr(),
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
                    label: (blocker ??
                            (nameMissing
                                ? "enter-name"
                                : lacksMain
                                    // Half as wide as the button of the page.
                                    ? "choose"
                                    : lacksLeg != null
                                        ? "enter-amount"
                                        : "done"))
                        .tr(),
                    expandedLayout: true,
                    disabled: blocker != null,
                    color: blocker == null && lacksValue
                        ? Theme.of(context).colorScheme.tertiaryContainer
                        : null,
                    textColor: blocker == null && lacksValue
                        ? Theme.of(context).colorScheme.onTertiaryContainer
                        : null,
                    onTap: () {
                      if (nameMissing) {
                        nameFocus.requestFocus();
                        return;
                      }
                      if (lacksMain) {
                        pickLink();
                        return;
                      }
                      if (lacksLeg != null) {
                        enterLegAmount(lacksLeg);
                        return;
                      }
                      item.name = nameController.text.trim();
                      // A tap on a chip writes in the note without `onChanged`.
                      noteLabels.finishWord();
                      item.note = noteController.text;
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

  // The other account of a transfer when no known rate gives its amount, which the user then has to enter.
  TransactionWallet? accountWithoutAmount(AllWallets wallets) {
    TransactionWallet? from = account;
    TransactionWallet? to = item.isTransfer ? wallets.indexedByPk[item.transferWalletPk] : null;
    return from != null && to != null && legAmountOf(item, widget.draft, from, to) == null ? to : null;
  }

  // Whether the name is empty. An item that is saved without one holds the Not itemized amount, so the user's own items
  // need a name. A transfer is called after its account.
  bool get nameMissing => !item.isTransfer && nameController.text.trim() == "";
  late bool shownNameMissing = nameMissing;
  final FocusNode nameFocus = FocusNode();

  // Enter Name takes the place of Done until the name has a letter.
  void nameChanged() {
    checkForChanges();
    if (nameMissing == shownNameMissing) return;
    shownNameMissing = nameMissing;
    setState(() {});
  }

  // The types that the item can have, and what a fee or a refund is for.
  List<Widget> linkFields() => [
        SelectChips<TransactionLinkType?>(
          key: const ValueKey("item-types"),
          allowMultipleSelected: false,
          items: [null, shownLinkType],
          getLabel: (type) => type == null ? "default".tr() : linkTypeName(type),
          getSelected: (type) => (type != null) == isFeeOrRefund,
          onSelected: (type) => setFeeOrRefund(type != null),
        ),
        AnimatedExpanded(
          expand: isFeeOrRefund,
          child: MainTransactionRow(
            type: shownLinkType,
            target: linkTarget,
            loading: item.isLinked,
            rowDate: widget.draft.date,
            margin: 18,
            onChoose: pickLink,
            // Reached from its main transaction, it would only lead back there.
            onOpen: widget.links?.linkedTo == null ? openMain : null,
          ),
        ),
      ];

  // The amounts in the coloured header, where the page has its amount: "5 g × 17.00 = 85.00". Each of the three has a tap
  // of its own. A transfer, a fee and a refund have the amount alone. The amount goes to a second line when the three
  // don't fit beside each other.
  Widget amountLine() {
    Color color = getColor(context, "black");
    Widget part(String key, String text, VoidCallback onTap, {bool large = false}) => Tappable(
          key: ValueKey(key),
          color: Colors.transparent,
          borderRadius: 10,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 6, vertical: 5),
            child: TextFont(
              text: text,
              fontSize: large ? 32 : 20,
              fontWeight: large ? FontWeight.bold : FontWeight.normal,
              textColor: large ? color : color.withValues(alpha: 0.85),
              maxLines: 1,
              autoSizeText: large,
              minFontSize: 16,
            ),
          ),
        );
    Widget sign(String text) => TextFont(text: text, fontSize: 20, textColor: color.withValues(alpha: 0.6));
    double unitPrice = item.unitPrice ?? item.amount.abs();
    return Padding(
      // The amount of the other account follows closely.
      padding: EdgeInsetsDirectional.only(
          start: 12, end: 12, bottom: otherInHeading(Provider.of<AllWallets>(context)) == null ? 8 : 0),
      child: Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (!item.isTransfer && !isFeeOrRefund)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                part(
                  "item-quantity",
                  formatQuantity(item.quantity ?? 1, item.quantityUnit),
                  enterQuantity,
                ),
                sign("×"),
                Flexible(
                  child: part(
                    "item-unit-price",
                    convertToMoney(
                      walletsForField(context, unitPrice),
                      unitPrice,
                      currencyKey: currency,
                      decimals: decimals,
                    ),
                    enterUnitPrice,
                  ),
                ),
                sign("="),
              ],
            ),
          part(
            "item-amount",
            convertToMoney(
              walletsForField(context, item.amount),
              item.amount.abs(),
              currencyKey: currency,
              decimals: decimals,
            ),
            enterItemAmount,
            large: true,
          ),
        ],
      ),
    );
  }

  // The other account of a transfer whose amount the heading shows: one in a currency of its own, beside the one of the item
  // and the account's, or one with another amount than the item.
  TransactionWallet? otherInHeading(AllWallets wallets) {
    TransactionWallet? other = item.isTransfer ? wallets.indexedByPk[item.transferWalletPk] : null;
    return other == null || !hasOwnRate(other) && !item.unevenSides ? null : other;
  }

  // Whether the two amounts of a transfer with `other` have a rate between them.
  bool hasOwnRate(TransactionWallet other) => other.currency != account?.currency && other.currency != currency;

  // Under the amount of such a transfer: what the other account gets or sends, and the rate, where the page of a payment in
  // another currency has them. A tap opens the two sides of the transfer.
  List<Widget> otherCurrencyLines(AllWallets wallets) {
    TransactionWallet? other = otherInHeading(wallets);
    if (other == null || account == null || item.amount == 0) return const [];
    double amount = item.amount.abs();
    double leg = legAmountOf(item, widget.draft, account!, other)?.abs() ?? 0;
    // The rate reads from the currency that is worth more: "1 EUR = 5.3446 RON".
    bool fromOther = leg <= amount;
    double? dayRate = fromOther
        ? transferRateOn(widget.draft.date, other.currency, currency)
        : transferRateOn(widget.draft.date, currency, other.currency);
    double rate = leg == 0 ? 0 : (fromOther ? amount / leg : leg / amount);
    // The rate of the day gives one of the amounts from the other one.
    bool ofTheDay = dayRate != null &&
        (roundToDecimals(fromOther ? leg * dayRate : leg / dayRate, decimals) == amount ||
            roundToDecimals(fromOther ? amount / dayRate : amount * dayRate, other.decimals) == leg);
    return [
      if (leg != 0)
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 18, end: 18, bottom: 8),
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Tappable(
              color: Colors.transparent,
              borderRadius: 8,
              onTap: () => enterLegAmount(other),
              child: TextFont(
                key: const ValueKey("item-other-amount"),
                text: convertToMoney(walletsForField(context, leg), leg,
                    currencyKey: other.currency, decimals: other.decimals),
                fontSize: 18,
                maxLines: 1,
              ),
            ),
          ),
        ),
      if (hasOwnRate(other)) HeaderRateLine(
        key: const ValueKey("item-rate-line"),
        currency: TransactionCurrency(
          originalAmount: fromOther ? leg == 0 ? 1 : leg : amount,
          originalCurrency: (fromOther ? other.currency : currency) ?? "",
          accountAmount: fromOther ? amount : leg,
          source: ofTheDay ? AccountAmountSource.dayRate : AccountAmountSource.userAmount,
          rate: rate,
        ),
        accountCurrency: (fromOther ? currency : other.currency) ?? "",
        date: widget.draft.date,
        onTap: () => enterLegAmount(other),
      ),
    ];
  }

  Future<void> enterUnitPrice() => enterAmount(
        title: "unit-price".tr(),
        initial: item.unitPrice ?? item.amount,
        // A quantity divides the suggested amount.
        suggested: amountIsSuggested,
        walletPk: widget.draft.walletPk,
        originalCurrency: widget.draft.currency?.originalCurrency,
        allDecimals: true,
        onAmount: (price) {
          amountIsSuggested = false;
          // The price stays when a quantity follows.
          applyQuantity(item, quantity: item.quantity ?? 1, unitPrice: price, decimals: decimals);
        },
      );

  // The other account of a transfer when it has another currency or another amount, so that the user can set both amounts.
  // An item of a receipt in another currency has none: its own amount isn't what the receipt's account pays.
  TransactionWallet? get accountWithOwnAmount {
    TransactionWallet? other =
        item.isTransfer ? Provider.of<AllWallets>(context, listen: false).indexedByPk[item.transferWalletPk] : null;
    return widget.draft.currency != null || other?.currency == account?.currency && !item.unevenSides ? null : other;
  }

  Future<void> enterItemAmount() async {
    if (accountWithOwnAmount case TransactionWallet other) return enterTransferAmounts(other);
    double before = item.amount;
    await enterAmount(
      title: "amount".tr(),
      initial: item.amount,
      suggested: amountIsSuggested,
      walletPk: widget.draft.walletPk,
      originalCurrency: widget.draft.currency?.originalCurrency,
      onAmount: (amount) {
        amountIsSuggested = false;
        if (item.isTransfer) {
          item.amount = item.income ? amount.abs() : -amount.abs();
        } else {
          applyQuantity(item, amount: amount, decimals: decimals);
        }
      },
    );
    if (!mounted || !item.isTransfer || !item.unevenSides || item.amount == before) return;
    if (await askToUpdateBothSides(context) && mounted) {
      setState(() => item
        ..unevenSides = false
        ..legAmount = null);
    }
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
        currencyKey: currency, decimals: decimals);
    String name = (subCategory ?? main).name;
    return (income ? "counts-against-receipt-spending" : "counts-against-receipt-income")
        .tr(args: [amount, name]);
  }

  // Whether the transfer can bring money in. One that does so already can be turned around.
  late final bool offersFrom = widget.income || widget.item.isTransfer && widget.item.income;

  List<Widget> transferFields(AllWallets wallets) {
    bool outgoing = !item.income;
    TransactionWallet? from = account;
    TransactionWallet? to = wallets.indexedByPk[item.transferWalletPk];
    List<TransactionWallet> choices = [
      for (TransactionWallet w in wallets.list)
        if (w.walletPk != widget.draft.walletPk &&
            (w.archived == false || w.walletPk == item.transferWalletPk))
          w,
    ];
    return [
      if (offersFrom) ...[
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          child: SizedBox(
            width: double.infinity,
            child: SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(value: true, label: Text("transfer-to".tr())),
                ButtonSegment(value: false, label: Text("transfer-from".tr())),
              ],
              selected: {outgoing},
              onSelectionChanged: (values) => setState(() {
                item.transfersIn = !values.first;
                item.amount = values.first
                    ? -item.amount.abs()
                    : item.amount.abs();
              }),
            ),
          ),
        ),
        SizedBox(height: 12),
      ],
      _SectionHeader((offersFrom ? "account" : "transfer-to").tr()),
      AccountChips(
        accounts: choices,
        getSelected: (TransactionWallet? w) =>
            w?.walletPk == item.transferWalletPk,
        onSelected: (TransactionWallet? w) {
          if (w == null) return;
          setState(() {
            if (to?.currency != w.currency) {
              item
                ..legAmount = null
                ..unevenSides = false;
            } else if (item.unevenSides) {
              // The amount goes along to the other account.
              item.legAmount ??= item.savedLegAmount?.abs();
            }
            item.transferWalletPk = w.walletPk;
          });
          // The other account's amount shows up in the heading or under the accounts, and the bank box comes back with the
          // saved account.
          if (to?.currency != w.currency || savedLegOf(item) != null) fitSheet();
        },
      ),
      // The heading has the amount of an account with a rate of its own.
      if (from != null && to != null && otherInHeading(wallets) == null) otherSide(wallets, from, to),
    ];
  }

  Future<void> enterLegAmount(TransactionWallet other) {
    if (accountWithOwnAmount != null) return enterTransferAmounts(other);
    double? leg = legAmountOf(item, widget.draft, account!, other);
    // Neither typed nor saved, the amount comes from a rate.
    bool suggested = item.legAmount == null &&
        (item.savedTransfer?.legWalletPk != other.walletPk ||
            leg?.abs() != roundAmount(item.savedTransfer!.legAmount, other.decimals).abs());
    return enterAmount(
      title: "amount".tr(),
      initial: leg,
      suggested: suggested,
      walletPk: other.walletPk,
      onAmount: (amount) => item.legAmount = amount.abs(),
    );
  }

  // Changes what the two accounts of a transfer between currencies send and receive, and the rate with them.
  Future<void> enterTransferAmounts(TransactionWallet other) async {
    TransactionWallet own = account!;
    double? leg = legAmountOf(item, widget.draft, own, other);
    bool incoming = item.income;
    double? inOwn = item.amount == 0 ? null : item.amount.abs();
    double? inOther = inOwn == null ? null : leg?.abs();
    (double, double)? typed = await openTransferAmounts(
      context,
      from: incoming ? other : own,
      to: incoming ? own : other,
      amounts: TransferAmounts(source: incoming ? inOther : inOwn, destination: incoming ? inOwn : inOther),
      date: widget.draft.date,
      suggested: amountIsSuggested,
    );
    if (typed == null || !mounted) return;
    setState(() {
      amountIsSuggested = false;
      item
        ..amount = incoming ? typed.$2 : -typed.$1
        ..legAmount = incoming ? typed.$1 : typed.$2
        ..unevenSides = typed.$1 != typed.$2;
    });
  }

  // The line that says what the other account gets: "Savings receives +135.00".
  Widget otherSide(AllWallets wallets, TransactionWallet from, TransactionWallet to) {
    // The leg in the account's currency follows what the item takes from the account.
    bool estimated = widget.draft.payment?.isEstimate == true && from.currency == to.currency;
    double leg = legAmountOf(item, widget.draft, from, to) ?? 0;
    String amount = (estimated ? "≈ " : "") +
        (item.income ? "−" : "+") +
        convertToMoney(
          walletsForField(context, item.amount),
          leg.abs(),
          currencyKey: to.currency,
          decimals: to.decimals,
        );
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 22, end: 22, top: 6),
      child: TextFont(
        text: (item.income ? "account-sends" : "account-receives").tr(args: [to.name, amount]),
        fontSize: 14,
        maxLines: 3,
        textColor: getColor(context, "textLight"),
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

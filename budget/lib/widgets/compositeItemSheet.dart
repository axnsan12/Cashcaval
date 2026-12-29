import 'dart:convert';

import 'package:budget/widgets/fogText.dart';
import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/linkHighlighter.dart';
import 'package:budget/struct/noteLabels.dart';
import 'package:budget/widgets/noteLabelWidgets.dart';
import 'package:budget/struct/compositeCategory.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/depositWords.dart';
import 'package:budget/struct/depositsCategory.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/categoryHeading.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart' show discardChangesPopup;
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/accountPicker.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/viewAllTransactionsButton.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart';
import 'package:budget/struct/transactionLinks.dart'
    show canBeLinkSide, canHaveLinked, mainTransaction, withLink;
import 'package:budget/struct/linkedEdits.dart';
import 'package:budget/widgets/linkedEdits/itemLinks.dart';
import 'package:budget/widgets/linkedEdits/linkedPage.dart';
import 'package:budget/widgets/linkPickerSheet.dart' show LinkPick, openLinkPicker;
import 'package:budget/widgets/transactionLinksSection.dart'
    show LinkedCard, describeLink;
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
  ItemLinks? links,
}) async {
  // Loaded before the sheet opens, so its heading starts in the category's colour.
  TransactionCategory? category = await _categoryOrNull(item.categoryPk);
  TransactionCategory? subCategory = await _categoryOrNull(item.subCategoryPk);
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
      links: links,
      category: category,
      subCategory: subCategory,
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
    this.links,
    this.category,
    this.subCategory,
    super.key,
  });
  final CompositeItemDraft item;
  final CompositeDraft draft;
  final bool isNew;
  // The fees and refunds of the page. Null where there are none, such as in the review of a scan.
  final ItemLinks? links;
  // The item's category and subcategory as the sheet opens.
  final TransactionCategory? category;
  final TransactionCategory? subCategory;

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
  // The transaction the item gives money back for.
  Transaction? linkTarget;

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
      } else {
        if (old == CompositeItemKind.transfer) {
          item.transferWalletPk = null;
          item.legAmount = null;
          // The item starts with the receipt's category, goal and budgets, as a new one does.
          CategoryChoice? root = widget.draft.rootCategory;
          item.categoryPk = root?.categoryPk;
          item.subCategoryPk = root?.subCategoryPk;
          item.takeGoalAndBudgets(goalAndBudgetsOfNewItem(widget.draft));
          loadCategories();
        }
        item.amount = signedForKind(item.amount, kind);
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

  // Opens the link picker for this item alone. Done saves the choice with the item.
  Future<void> pickLink(Transaction stored) async {
    LinkPick? pick = await openLinkPicker(
      context,
      row: withLink(
          stored.copyWith(amount: item.amount, income: item.income), null, null),
      current: linkTarget,
      currentType: linkTarget == null ? null : item.linkType,
      severalItems: false,
      within: widget.links?.linkedTo,
    );
    if (pick == null || !mounted) return;
    setState(() {
      item.linkTo(pick.target, pick.type);
      linkTarget = pick.target;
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
    Transaction? target = item.isTransfer ? null : saved;
    // The item as others can be linked to it, and what is linked to it.
    EditedMain? main = item.isTransfer || widget.links == null ? null : widget.links!.withLinked(mainNow());
    Transaction? self = main?.at(item.key);
    List<Transaction> linked = self == null ? const [] : main!.linkedTo(self).toList();
    bool canAdd = self != null && widget.links!.canAdd && canHaveLinked(self);
    // What can be linked to the item, and what the item can be linked to once it is saved.
    List<(String, VoidCallback)> actions = [
      if (canAdd && linked.isEmpty) ...[
        ("add-fee", () => addLinked(TransactionLinkType.fee)),
        ("add-refund", () => addLinked(TransactionLinkType.refund)),
      ],
      if (target != null && linked.isEmpty && canBeLinkSide(target))
        ("link-to", () => pickLink(target)),
    ];
    return PopupFramework(
      heading: CategoryHeading(
        title: widget.isNew ? "add-item".tr() : "edit-item".tr(),
        category: item.isTransfer ? transferCategory : category,
        label: item.isTransfer ? "transfer".tr() : null,
        onTap: item.isTransfer ? null : pickCategory,
        bottom: item.isTransfer || category == null
            ? null
            : SelectSubcategoryChips(
                selectedCategoryPk: category!.categoryPk,
                selectedSubCategoryPk: subCategory?.categoryPk,
                setSelectedSubCategory: setSubCategory,
                padding: const EdgeInsetsDirectional.only(bottom: 6),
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
          if (!item.isTransfer) ...expenseFields(wallets),
          if (item.isTransfer) ...transferFields(wallets),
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
                margin: 18,
              ),
            ),
          if (actions.isNotEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 12, start: 18, end: 18),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for ((String, VoidCallback) action in actions)
                    LowKeyButton(
                      key: ValueKey("item-" + action.$1),
                      text: action.$1.tr(),
                      onTap: action.$2,
                      padding: EdgeInsetsDirectional.zero,
                    ),
                ],
              ),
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
                    label: (blocker ?? (nameMissing ? "enter-name" : "done")).tr(),
                    expandedLayout: true,
                    disabled: blocker != null,
                    color: blocker == null && nameMissing
                        ? Theme.of(context).colorScheme.tertiaryContainer
                        : null,
                    textColor: blocker == null && nameMissing
                        ? Theme.of(context).colorScheme.onTertiaryContainer
                        : null,
                    onTap: () {
                      if (nameMissing) {
                        nameFocus.requestFocus();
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

  List<Widget> expenseFields(AllWallets wallets) {
    bool hasQuantity = item.quantity != null;
    Widget amountField = _ValueField(
      key: const ValueKey("item-amount"),
      label: "amount".tr(),
      value: convertToMoney(
        walletsForField(context, item.amount),
        item.amount.abs(),
        currencyKey: currency,
        decimals: decimals,
      ),
      bold: true,
      color: getColor(context, item.income ? "incomeAmount" : "expenseAmount"),
      onTap: () => enterAmount(
        title: "amount".tr(),
        initial: item.amount,
        suggested: amountIsSuggested,
        walletPk: widget.draft.walletPk,
        originalCurrency: widget.draft.currency?.originalCurrency,
        onAmount: (amount) {
          amountIsSuggested = false;
          applyQuantity(item, amount: amount, decimals: decimals);
        },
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
                        walletsForField(context, item.unitPrice),
                        item.unitPrice!,
                        currencyKey: currency,
                        allDecimals: true,
                      ),
                onTap: () => enterAmount(
                  title: "unit-price".tr(),
                  initial: item.unitPrice,
                  // A quantity divides the suggested amount.
                  suggested: amountIsSuggested,
                  walletPk: widget.draft.walletPk,
                  originalCurrency: widget.draft.currency?.originalCurrency,
                  allDecimals: true,
                  onAmount: (price) {
                    amountIsSuggested = false;
                    applyQuantity(
                      item,
                      quantity: item.quantity ?? 1,
                      unitPrice: price,
                      decimals: decimals,
                    );
                  },
                ),
              ),
            ),
            _Operator("="),
            Expanded(child: amountField),
          ],
        ),
      ),
      if (linkTarget != null && item.isLinked)
        Padding(
          key: const ValueKey("item-link-line"),
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
          child: TextFont(
            text: describeLink(context, item.linkType ?? TransactionLinkType.refund, linkTarget!,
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
        currencyKey: currency, decimals: decimals);
    String name = (subCategory ?? main).name;
    return (income ? "counts-against-receipt-spending" : "counts-against-receipt-income")
        .tr(args: [amount, name]);
  }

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
                item.transfersIn = !values.first;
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
                  suggested: amountIsSuggested,
                  walletPk: widget.draft.walletPk,
                  originalCurrency: widget.draft.currency?.originalCurrency,
                  onAmount: (amount) {
                    amountIsSuggested = false;
                    item.amount = outgoing ? -amount.abs() : amount.abs();
                  },
                ),
                child: Padding(
                  padding: const EdgeInsetsDirectional.symmetric(vertical: 6),
                  child: TextFont(
                    text:
                        (outgoing ? "−" : "+") +
                        convertToMoney(
                          walletsForField(context, item.amount),
                          item.amount.abs(),
                          currencyKey: currency,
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
      AccountChips(
        accounts: choices,
        getSelected: (TransactionWallet? w) =>
            w?.walletPk == item.transferWalletPk,
        onSelected: (TransactionWallet? w) {
          if (w == null) return;
          setState(() {
            if (to?.currency != w.currency) item.legAmount = null;
            item.transferWalletPk = w.walletPk;
          });
          // The line about the other account shows up under the accounts.
          if (to == null) fitSheet();
        },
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
    TransactionCurrency? payment = widget.draft.payment;
    // The leg in the account's currency follows what the item takes from the account.
    bool estimated = payment?.isEstimate == true && from.currency == to.currency;
    double leg = transferLegAmount(
      itemAmount: item.amount,
      currency: payment?.originalCurrency,
      accountAmount: payment == null ? null : roundAmount(item.amount * payment.rate, from.decimals),
      from: from,
      to: to,
      draftLegAmount: item.legAmount,
      oldItemAmount: item.savedAmount,
      oldLegAmount: item.savedLegAmount,
    );
    // Neither typed nor saved, the leg's amount comes from a rate.
    bool legIsSuggested = item.legAmount == null &&
        (item.savedLegAmount == null ||
            leg.abs() != roundAmount(item.savedLegAmount!, to.decimals).abs());
    // A leg in one of the receipt's two currencies has no rate of its own.
    bool crossCurrency = from.currency != to.currency && currency != to.currency;
    String amount =
        (estimated ? "≈ " : "") +
        (leg >= 0 ? "+" : "−") +
        convertToMoney(
          walletsForField(context, item.legAmount == null ? item.amount : leg),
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
      String fromCode = (currency ?? "").toUpperCase();
      String toCode = (to.currency ?? "").toUpperCase();
      text += rate >= 1
          ? " · 1 $fromCode = ${formatRate(wallets, rate)} $toCode"
          : " · 1 $toCode = ${formatRate(wallets, 1 / rate)} $fromCode";
    }
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 22, end: 22, top: 6),
      child: FogRichText(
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
                    suggested: legIsSuggested,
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

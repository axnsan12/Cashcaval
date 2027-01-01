import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart' show AddTransactionPage;
import 'package:budget/pages/sharedFiles/filesToAttach.dart';
import 'package:budget/struct/ai/aiSettings.dart' show AiFeature, showsAiFeature;
import 'package:budget/struct/compositeCategory.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/labelNotes.dart' show machineWordsOf;
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/linkedEdits.dart' show LinkedEdits;
import 'package:budget/struct/noteLabels.dart';
import 'package:budget/struct/databaseGlobal.dart' show database;
import 'package:budget/struct/receiptMatch.dart' show canTakeReceipt;
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionItems.dart';
import 'package:budget/struct/transactionLinks.dart' show MoneyBack;
import 'package:budget/struct/uploadAttachment.dart';
import 'package:budget/widgets/aiFeatureGate.dart';
import 'package:budget/widgets/attachedReceiptSources.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/linkedEdits/itemLinks.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/receiptScanFlow.dart';
import 'package:budget/widgets/transactionItems/itemActions.dart';
import 'package:budget/widgets/transactionItems/itemsSection.dart';
import 'package:budget/widgets/transactionItems/mergeItemsSheet.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Opens the add or edit page with the box of the items. With `scan`, the page starts a receipt scan instead, from
// `photos` when they are given, and the box opens when its review returns items.
class StartWithItems {
  const StartWithItems({this.scan = false, this.photos, this.draft, this.openItemPk, this.receipt});
  final bool scan;
  final ReceiptPhotoSet? photos;
  // The items that the page opens with: the ones of a saved transaction, or ones that another page prepared.
  final CompositeDraft? draft;
  // The item whose sheet opens with the page.
  final String? openItemPk;
  // A receipt that was scanned for a new transaction, and whose items go to the one that the page opens.
  final CarriedReceipt? receipt;
}

// What the page of a new transaction hands to the page of a saved one, with a reviewed receipt.
class CarriedReceipt {
  const CarriedReceipt({
    required this.receipt,
    required this.title,
    required this.note,
    required this.onSaved,
  });

  final ReceiptForExisting receipt;
  // What the user had typed for the new transaction.
  final String title;
  final String note;
  // Called once the saved transaction has the items.
  final VoidCallback onSaved;
}

// The items that were merged on the page, for bringing them back, and the note before and after that.
typedef _Merged = ({TransactionItems items, String noteBefore, String noteAfter});

// The items on the add and edit page (docs/features/transaction-editor.md).
//
// The page owns what holds for the whole transaction, in its own fields, and `items` owns the items. The page's fields
// go to the draft of the items in `pageToItems`. What the items come to and what they share comes back in `showItems`,
// and nowhere else.
mixin PageItems<T extends StatefulWidget> on State<T> {
  // The items, or null for a transaction without the box.
  TransactionItems? items;

  // Whether there are items to save. A box that is still empty saves nothing but the transaction.
  bool get hasItems => items?.draft.items.isNotEmpty == true;

  // What the last scan leaves to attach after the save.
  ReceiptScanOutcome? _receipt;
  // Whether a scan with photos ran on this page.
  bool _scanned = false;
  // Whether the items come from a receipt that was scanned on this page.
  bool get receiptScanned => _receipt != null;
  // While a scan runs, the draft waits for the receipt and doesn't follow the page.
  bool _scanning = false;
  final GlobalKey _boxKey = GlobalKey();

  // The state of the items as the page opened with them, for telling whether there is anything to discard. Null when the
  // page opened without items.
  String? _openedItems;
  // The tags and people of those items that aren't made yet, because the main transaction's page holds them.
  Set<String> _openedUnsaved = const {};
  _Merged? _merged;

  // The transaction as the page would save it.
  Transaction createTransaction();
  // The category that the user chose for the whole transaction.
  CategoryChoice? get chosenCategory;
  TransactionCurrency? get selectedCurrency;
  TransactionWallet? getSelectedWallet({required bool listen});
  NoteLabels get noteLabels;
  FilesToAttach get filesToAttach;
  // Whether the user picked the day of a new transaction. It stays when a receipt has another one.
  bool get dateChosen;

  // Copies the total of the items, its direction, and what all items share to the page's fields.
  void showItems(TransactionItems items);
  // Takes the title, the day, the currency and the category that a receipt gave the draft.
  Future<void> showReceipt(CompositeDraft draft, {required bool dateFromReceipt});
  // Sets the category of the whole transaction.
  void setCategory(TransactionCategory main, TransactionCategory? sub);
  // Takes the category off the whole transaction, which then follows its items.
  void clearCategory();
  // The fees and refunds of the transaction for the sheet of an item, and what takes them over with Done.
  ItemLinks? get itemLinks;
  void takeItemLinks(LinkedEdits edits);
  // What came back for each item, by key, when the page knows better than the stored transactions.
  Map<String, MoneyBack>? get backByItem;
  // The category that the page shows, and the text of its note.
  TransactionCategory? get shownCategory;
  TransactionCategory? get shownSubCategory;
  TextEditingController get noteController;
  // Takes the fields of the transaction that the items leave when they are merged, but for the note and its labels.
  void showMerged(MergedItems merged);

  // The items hold the labels of their own notes, as long as there is a box.
  late final LabelHolder itemLabels = LabelHolder(
    has: (pk) => items != null && itemsHaveLabel(items!.draft, pk),
    replace: (old, now) {
      if (!mounted) return;
      if (_merged?.items.draft case CompositeDraft merged) replaceLabel(merged, old, now);
      if (items == null) return;
      // The saved notes changed with it already, so leaving doesn't ask about it. One that waits to be made was taken off by
      // the user.
      bool unchanged = !(now == null && _openedUnsaved.contains(old.pk)) && draftSignature(items!.draft) == _openedItems;
      setState(() => replaceLabel(items!.draft, old, now));
      if (unchanged) _openedItems = draftSignature(items!.draft);
    },
  );

  // Gives the whole transaction the tags and people that the note of the page names, after a tap or a word changed them.
  void labelsChanged() {
    if (items == null || !mounted) return;
    _setLabels(items!);
    items!.labelsChanged();
  }

  void _setLabels(TransactionItems items) => items.setLabels(
        tagPks: noteLabels.selectedPks(LabelKind.tag),
        personPks: noteLabels.selectedPks(LabelKind.person),
        offWords: noteLabels.offWords,
      );

  void _itemsChanged() {
    if (items == null || !mounted) return;
    showItems(items!);
    noteLabels.unsaved.dropUnheld();
  }

  // The category picker can delete a category while the page is open. The transaction then follows its items again, as it
  // does in the database. The user didn't change the transaction, so leaving doesn't
  // ask about it.
  void _categoriesDeleted(Set<String> mains) {
    if (items == null || !mounted) return;
    bool unchanged = openedItemsChanged == false;
    if (chosenCategory case CategoryChoice chosen when !mains.contains(chosen.categoryPk)) {
      clearCategory();
    }
    items!.dropDeletedCategories(mains);
    pageToItems();
    if (unchanged) _openedItems = draftSignature(items!.draft);
  }

  void pageToItems() {
    if (items != null && !_scanning) _pageTo(items!);
  }

  void _pageTo(TransactionItems items) {
    items.takePage(
      createTransaction(),
      category: chosenCategory,
      currency: selectedCurrency,
    );
    if (noteLabels.loaded) _setLabels(items);
  }

  TransactionItems _split() {
    TransactionItems split = TransactionItems.split(
      createTransaction(),
      tagPks: noteLabels.selectedPks(LabelKind.tag),
      personPks: noteLabels.selectedPks(LabelKind.person),
      unsavedLabels: noteLabels.unsaved,
      decimals: getSelectedWallet(listen: false)?.decimals ?? 2,
    );
    _pageTo(split);
    return split;
  }

  // Puts the items of `draft` on the page while it starts. The page takes its fields from the draft afterwards, and calls
  // `itemsOpened`.
  void openWithItems(CompositeDraft draft) {
    items = TransactionItems.opened(draft)..addListener(_itemsChanged);
    _openedUnsaved = {
      for (LabelKind kind in LabelKind.values)
        for (Label label in draft.unsavedLabels.of(kind)) label.pk,
    };
  }

  void itemsOpened(String? openItemPk) {
    pageToItems();
    _openedItems = draftSignature(items!.draft);
    if (openItemPk == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // What another account paid shows on the page itself.
      int index = items?.shownItems.indexWhere((item) => item.transactionPk == openItemPk) ?? -1;
      if (index >= 0) editItem(index);
    });
  }

  // Whether leaving would lose a change of the items or of what the page has for all of them. Null for a page that opened
  // without items, which compares its own fields.
  bool? get openedItemsChanged {
    if (_openedItems == null) return null;
    if (items == null) return true;
    pageToItems();
    return draftSignature(items!.draft) != _openedItems;
  }

  // Opens the box and scrolls to it, with the items that were merged on this page when there are any. Nothing is saved.
  void splitIntoItems() {
    if (items case TransactionItems paid when !paid.showsBox) {
      // Who paid may have changed since the merge, so its items don't come back.
      _merged = null;
      _open(paid);
    }
    if (items != null) return;
    _Merged? merged = _merged;
    if (merged == null) {
      _open(_split());
      return;
    }
    _merged = null;
    if (noteController.text == merged.noteAfter) {
      noteLabels.replaceNote(merged.noteBefore, offWords: merged.items.draft.offWords);
    }
    _open(merged.items);
    _itemsChanged();
  }

  // Whether the page lists items. A purchase that is only paid from several accounts has some, without a box for them.
  bool get showsItems => hasItems && items!.showsBox;

  // Holds what several accounts paid, without the box.
  void openForPayers() => setState(() => items = _split()..addListener(_itemsChanged));

  // Goes back to a transaction without items, once one account pays everything and the user hasn't opened the box.
  void closeForPayers() {
    if (!hasItems && !items!.boxOpened) undoSplit();
  }

  // Puts items that the user chose elsewhere in the box, such as the refunds of several items.
  void openPrepared(CompositeDraft draft) {
    _open(TransactionItems.opened(draft));
    _itemsChanged();
  }

  // Asks how to merge the items, and turns the page into the one of a plain transaction. Nothing is saved.
  Future<void> mergeItems() async {
    pageToItems();
    TransactionItems merging = items!;
    String note = noteController.text;
    MergeChoice? choice = await openMergeItemsSheet(context, merging,
        category: shownCategory,
        subCategory: shownSubCategory,
        note: note,
        roomForWords: noteLabels.lengthOfWords(merging.merged.tagPks, merging.merged.personPks));
    if (choice == null || !mounted) return;
    MergedItems merged = merging.merged;
    merging.removeListener(_itemsChanged);
    // Several accounts still paid it.
    TransactionItems? paid = merging.payments.isEmpty ? null : (merging.folded()..addListener(_itemsChanged));
    setState(() => items = paid);
    setCategory(choice.category, choice.subCategory);
    if (paid == null) {
      showMerged(merged);
    } else {
      showItems(paid);
    }
    // The words that count in the notes of the items count on, and the ones in the names of the items make no tags.
    noteLabels.replaceNote(
      choice.note,
      offWords: machineWordsOf(choice.note).difference({
        ...machineWordsOf(note).difference(merging.draft.offWords),
        for (CompositeItemDraft item in merging.draft.items)
          ...machineWordsOf(item.note).difference(item.offWords),
      }),
      tagPks: merged.tagPks,
      personPks: merged.personPks,
    );
    if (paid == null) {
      _merged = (items: merging, noteBefore: note, noteAfter: noteController.text);
    } else {
      merging.dispose();
    }
  }

  // The items of a saved transaction that has none on the page anymore. The next save turns their rows into a plain one.
  TransactionItems? get mergedToSave {
    if (hasItems) return null;
    TransactionItems? saved = items ?? _merged?.items;
    return saved?.draft.compositePk == null ? null : saved;
  }

  void _open(TransactionItems opened) {
    if (opened != items) opened.addListener(_itemsChanged);
    setState(() => items = opened..boxOpened = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      BuildContext? box = _boxKey.currentContext;
      if (box == null || !box.mounted) return;
      Scrollable.ensureVisible(box,
          alignment: 0.3,
          duration: const Duration(milliseconds: 400),
          curve: Curves.easeInOutCubic);
    });
  }

  // Closes a box without items. The page has the amount from before.
  void undoSplit() {
    TransactionItems? closed = items;
    if (closed != null && !closed.payments.isEmpty && closed.payments.length == closed.draft.items.length) {
      setState(() => closed.boxOpened = false);
      return;
    }
    if (closed == null || hasItems) return;
    if (closed.total == 0 && closed.amountWithoutItems != 0) closed.setTotal(closed.amountWithoutItems);
    setState(() => items = null);
    if (closed.draft.compositePk == null) {
      closed.dispose();
    } else {
      // The next save still has the rows of the saved items to merge.
      closed.removeListener(_itemsChanged);
      _merged = (items: closed, noteBefore: noteController.text, noteAfter: noteController.text);
    }
  }

  // Runs once after the page opened with `start`.
  Future<void> startWithItems(StartWithItems start, {required Future<void> labelsLoaded}) async {
    await labelsLoaded;
    if (!mounted) return;
    if (start.receipt case CarriedReceipt carried) {
      await _takeCarried(carried);
    } else if (start.scan) {
      await scanIntoItems(photos: start.photos);
    } else {
      splitIntoItems();
    }
  }

  // Adds the items of a receipt that was scanned for a new transaction to the one of this page, as a scan that started
  // here does. A title that the user typed for the new one replaces the saved one, and a typed note follows the saved one.
  Future<void> _takeCarried(CarriedReceipt carried) async {
    TransactionItems target = _split();
    for (LabelKind kind in LabelKind.values) {
      for (Label label in carried.receipt.labels.of(kind)) noteLabels.unsaved.put(kind, label);
    }
    if (carried.title.isNotEmpty) target.draft.name = carried.title;
    _scanning = true;
    try {
      _receipt = await carried.receipt.fill(context, target.draft);
      if (!mounted) return;
      _scanned = true;
      await showReceipt(target.draft, dateFromReceipt: false);
    } finally {
      _scanning = false;
    }
    if (!mounted) return;
    _open(target);
    target.tookReceipt();
    if (carried.note.isNotEmpty) {
      noteController.text = [
        if (noteController.text.trim().isNotEmpty) noteController.text.trimRight(),
        carried.note,
      ].join("\n");
    }
  }

  // Opens the page of a saved transaction that takes the receipt. This page stays under it as it was before the scan, for
  // a user who goes back, and closes once the items are saved. Returns false when the transaction can't take the
  // receipt anymore.
  Future<bool> _carryReceipt(ReceiptScanOutcome outcome) async {
    ReceiptForExisting receipt = outcome.existing!;
    Transaction? transaction = await (database.select(database.transactions)
          ..where((t) => t.transactionPk.equals(receipt.transaction.transactionPk)))
        .getSingleOrNull();
    if (transaction == null || !canTakeReceipt(transaction)) return false;
    if (!mounted) return true;
    NavigatorState navigator = Navigator.of(context);
    Route<Object?> page = ModalRoute.of(context)!;
    await pushRoute(
      context,
      AddTransactionPage(
        transaction: transaction,
        startWithItems: StartWithItems(
          receipt: CarriedReceipt(
            receipt: receipt,
            title: createTransaction().name.trim(),
            note: noteController.text.trim(),
            onSaved: () {
              if (page.isActive) navigator.removeRoute(page);
            },
          ),
        ),
        sharedFiles: filesToAttach.notRead(outcome.read),
        routesToPopAfterDelete: RoutesToPopAfterDelete.One,
      ),
    );
    return true;
  }

  // Whether the review of a scan may offer a saved transaction: the page has a new one, and nothing on it but what the
  // saved one can take over or has itself.
  bool get offersExisting;
  // The category that the user picked for the whole transaction, without one that is only suggested.
  CategoryChoice? get pickedChoice;

  // Whether the page has buttons that scan a receipt.
  bool get canScanReceipts => showsAiFeature(AiFeature.receiptScan);

  // Returns whether receipt scans are on. A user who declines them may have hidden the buttons, so the page builds again.
  Future<bool> checkReceiptScan() async {
    bool on = await checkAiFeature(context, AiFeature.receiptScan);
    if (!on && mounted) setState(() {});
    return on && mounted;
  }

  // Scans a receipt, and opens the box with its items once the user takes them over. Items that are there already are
  // replaced when the user agrees. The scan reads `photos` or the file that the link `attachment` names, or asks for photos.
  Future<void> scanIntoItems({ReceiptPhotoSet? photos, String? attachment}) async {
    if (!await checkReceiptScan()) return;
    if (items?.shownItems.length case int count when count > 0) {
      if (!await confirmReplaceItems(context, count)) return;
    }
    if (!mounted) return;
    if (attachment != null) {
      photos = await loadAttachedReceipts(context, [attachment]);
      if (photos == null || !mounted) return;
    }
    pageToItems();
    TransactionItems target = items ?? _split();
    _scanning = true;
    try {
      ReceiptScanOutcome? outcome = await scanReceiptInto(context, target.draft,
          startFrom: photos, onPicked: () => _scanned = true,
          offerExisting: offersExisting, categoryBefore: pickedChoice, keepDate: dateChosen);
      if (!mounted) return;
      if (outcome?.existing != null) {
        if (await _carryReceipt(outcome!)) {
          if (mounted) noteLabels.unsaved.dropUnheld();
          return;
        }
        if (!mounted) return;
        openSnackbar(SnackbarMessage(
          title: "receipt-existing-gone".tr(),
          description: "receipt-existing-gone-description".tr(),
          icon: appStateSettings["outlinedIcons"] ? Icons.info_outlined : Icons.info_outline_rounded,
        ));
        outcome = await outcome.existing!.fill(context, target.draft);
        if (!mounted) return;
      }
      if (outcome == null) {
        // The review may have made a label that nothing has.
        noteLabels.unsaved.dropUnheld();
        return;
      }
      _receipt = outcome;
      filesToAttach.removeRead(outcome.read);
      await showReceipt(target.draft, dateFromReceipt: outcome.dateFromReceipt);
    } finally {
      _scanning = false;
    }
    if (!mounted) return;
    if (items == null) _open(target);
    target.tookReceipt();
  }

  // Attaches the photos of the scan to the saved transaction. Returns false when one is missing.
  Future<bool> attachReceipt(CashcavalEntryRef saved) async {
    Future<bool> Function(BuildContext context, CashcavalEntryRef saved)? attach = takeReceipt();
    return attach == null || !mounted || await attach(context, saved);
  }

  // Returns what attaches the photos of the scan to a saved transaction, or null without any. The page is done with them.
  Future<bool> Function(BuildContext context, CashcavalEntryRef saved)? takeReceipt() {
    if (_scanned) keptReceiptPhotos = null;
    ReceiptScanOutcome? receipt = _receipt;
    if (receipt == null || receipt.photos.isEmpty) return null;
    return (context, saved) => attachFilesToSaved(
          context,
          saved,
          prepare: () => receiptAttachments(receipt.photos, receipt.originals, compress: receipt.compress),
        );
  }

  Future<void> editItem(int? index) async {
    pageToItems();
    await editTransactionItem(context, items!, index, links: itemLinks, onLinksDone: takeItemLinks);
  }

  Widget itemsBox() => Padding(
        key: _boxKey,
        padding: const EdgeInsetsDirectional.only(top: 14),
        child: TransactionItemsSection(
          items: items!,
          noteLabels: noteLabels,
          onEdit: editItem,
          onScan: canScanReceipts ? scanIntoItems : null,
          onCategoriesDeleted: _categoriesDeleted,
          linkedTo: itemLinks?.linkedTo,
          backByItem: backByItem,
          photosToAttach: _receipt?.photos.length ?? 0,
        ),
      );

  // The button under More Options of the add page.
  Widget splitButton() {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    bool closed = items?.showsBox != true;
    bool listsItems = items?.shownItems.isNotEmpty == true;
    String action = closed
        ? "split-into-items"
        : listsItems
            ? "merge-items"
            : "undo-split";
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 22, end: 22, bottom: 8, top: 5),
      child: Button(
        key: ValueKey(action),
        flexibleLayout: true,
        icon: closed
            ? (outlined ? Icons.call_split_outlined : Icons.call_split_rounded)
            : (outlined ? Icons.merge_outlined : Icons.merge_rounded),
        label: action.tr(),
        onTap: closed
            ? splitIntoItems
            : listsItems
                ? mergeItems
                : undoSplit,
        color: Theme.of(context).colorScheme.secondaryContainer,
        textColor: Theme.of(context).colorScheme.onSecondaryContainer,
      ),
    );
  }

  @override
  void dispose() {
    items?.dispose();
    _merged?.items.dispose();
    super.dispose();
  }
}

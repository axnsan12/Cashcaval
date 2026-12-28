import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart' show MainAndSubcategory;
import 'package:budget/pages/sharedFiles/filesToAttach.dart';
import 'package:budget/struct/compositeCategory.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/noteLabels.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionItems.dart';
import 'package:budget/struct/uploadAttachment.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/receiptScanFlow.dart';
import 'package:budget/widgets/transactionItems/itemActions.dart';
import 'package:budget/widgets/transactionItems/itemsSection.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Opens the add or edit page with the box of the items. With `scan`, the page starts a receipt scan instead, from
// `photos` when they are given, and the box opens when its review returns items.
class StartWithItems {
  const StartWithItems({this.scan = false, this.photos});
  final bool scan;
  final ReceiptPhotoSet? photos;
}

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
  bool _labelsFromNote = false;
  final GlobalKey _boxKey = GlobalKey();

  // The transaction as the page would save it.
  Transaction createTransaction();
  // The category that the user chose for the whole transaction.
  CategoryChoice? get chosenCategory;
  TransactionCurrency? get selectedCurrency;
  TransactionWallet? getSelectedWallet({required bool listen});
  NoteLabels get noteLabels;
  FilesToAttach get filesToAttach;

  // Copies the total of the items, its direction, and what all items share to the page's fields.
  void showItems(TransactionItems items);
  // Takes the title, the day, the currency and the category that a receipt gave the draft.
  Future<void> showReceipt(CompositeDraft draft, {required bool dateFromReceipt});
  // Sets the category of the whole transaction.
  void setCategory(TransactionCategory main, TransactionCategory? sub);

  // The items have the labels of the note, as long as there is a box.
  late final LabelHolder itemLabels = LabelHolder(
    has: (pk) => items != null && draftHasLabel(items!.draft, pk),
    drop: (pk) {
      if (items == null || !mounted) return;
      setState(() => dropDeletedLabel(items!.draft, pk));
    },
  );

  // Puts the tags and people of the page on every item, after a tap or a word of the note changed them.
  void labelsChanged() {
    if (items == null || !mounted) return;
    _labelsFromNote = true;
    items!.setLabels(
      tagPks: noteLabels.selectedPks(LabelKind.tag),
      personPks: noteLabels.selectedPks(LabelKind.person),
    );
    _labelsFromNote = false;
  }

  void _itemsChanged() {
    if (items == null || !mounted) return;
    showItems(items!);
    if (_labelsFromNote) return;
    noteLabels.showSelection(tagPks: items!.tagPks, personPks: items!.personPks);
    noteLabels.unsaved.dropUnheld();
  }

  void pageToItems() {
    if (items != null && !_scanning) _pageTo(items!);
  }

  void _pageTo(TransactionItems items) => items.takePage(
        createTransaction(),
        category: chosenCategory,
        currency: selectedCurrency,
      );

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

  // Opens the box and scrolls to it. Nothing is saved.
  void splitIntoItems() {
    if (items == null) _open(_split());
  }

  void _open(TransactionItems opened) {
    setState(() => items = opened..addListener(_itemsChanged));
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
    if (closed == null || hasItems) return;
    if (closed.total == 0 && closed.amountWithoutItems != 0) closed.setTotal(closed.amountWithoutItems);
    setState(() => items = null);
    closed.dispose();
  }

  // Runs once after the page opened with `start`.
  Future<void> startWithItems(StartWithItems start, {required Future<void> labelsLoaded}) async {
    await labelsLoaded;
    if (!mounted) return;
    if (start.scan) {
      await scanIntoItems(photos: start.photos);
    } else {
      splitIntoItems();
    }
  }

  // Scans a receipt, and opens the box with its items once the user takes them over. Items that are there already are
  // replaced when the user agrees. The scan reads `photos`, or asks for them.
  Future<void> scanIntoItems({ReceiptPhotoSet? photos}) async {
    if (hasItems && !await confirmReplaceItems(context, items!.draft.items.length)) return;
    if (!mounted) return;
    pageToItems();
    TransactionItems target = items ?? _split();
    _scanning = true;
    try {
      ReceiptScanOutcome? outcome = await scanReceiptInto(context, target.draft,
          startFrom: photos, onPicked: () => _scanned = true);
      if (!mounted) return;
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
    if (_scanned) keptReceiptPhotos = null;
    ReceiptScanOutcome? receipt = _receipt;
    if (receipt == null || receipt.photos.isEmpty || !mounted) return true;
    return attachFilesToSaved(
      context,
      saved,
      prepare: () => receiptAttachments(receipt.photos, receipt.originals,
          compress: receipt.compress),
    );
  }

  // Asks for the category of the Not itemized amount. While that is the whole amount, it is the transaction's own.
  Future<void> _pickRestCategory(TransactionCategory? current) async {
    MainAndSubcategory? selected =
        await pickRestCategory(context, income: items!.draft.notItemized > 0, current: current);
    if (selected == null || items == null) return;
    if (!hasItems) {
      setCategory(selected.main!, selected.sub);
    } else {
      items!.setRestCategory((
        categoryPk: selected.main!.categoryPk,
        subCategoryPk: selected.sub?.categoryPk,
      ));
    }
  }

  Widget itemsBox() => Padding(
        key: _boxKey,
        padding: const EdgeInsetsDirectional.only(top: 14),
        child: TransactionItemsSection(
          items: items!,
          noteLabels: noteLabels,
          onEdit: (index) {
            pageToItems();
            editTransactionItem(context, items!, index);
          },
          onPickRestCategory: _pickRestCategory,
          onScan: scanIntoItems,
          photosToAttach: _receipt?.photos.length ?? 0,
        ),
      );

  // The button under More Options of the add page.
  Widget splitButton() {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 22, end: 22, bottom: 8, top: 5),
      child: Button(
        key: ValueKey(items == null ? "split-into-items" : "undo-split"),
        flexibleLayout: true,
        icon: items == null
            ? (outlined ? Icons.call_split_outlined : Icons.call_split_rounded)
            : (outlined ? Icons.merge_outlined : Icons.merge_rounded),
        label: (items == null ? "split-into-items" : "undo-split").tr(),
        onTap: items == null ? splitIntoItems : undoSplit,
        color: Theme.of(context).colorScheme.secondaryContainer,
        textColor: Theme.of(context).colorScheme.onSecondaryContainer,
      ),
    );
  }

  @override
  void dispose() {
    items?.dispose();
    super.dispose();
  }
}

import 'package:budget/struct/exchangeRateHistory.dart' show loadMissingRatesOn;
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/uploadAttachment.dart';
import 'dart:async';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/linkHighlighter.dart';
import 'package:budget/struct/logging.dart';
import 'package:budget/struct/noteLabels.dart';
import 'package:budget/struct/settingsTables.dart' show dayOf;
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionItems.dart';
import 'package:budget/widgets/noteLabelWidgets.dart';
import 'package:budget/struct/compositeCategory.dart';
import 'package:budget/database/placeholderTransaction.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/pages/external/cleanSlateSheet.dart' show openSlateOfCorrection;
import 'package:budget/pages/sharedFiles/filesToAttach.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/repeatDay.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/struct/unusualDate.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/bottomButtonBar.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/categoryHeading.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/externalTransactionChip.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/linkPickerSheet.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/paymentRateSheet.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/attachedReceiptSources.dart';
import 'package:budget/widgets/receiptScanFlow.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionExchangeRate.dart';
import 'package:budget/widgets/transactionItems/itemActions.dart';
import 'package:budget/widgets/transactionItems/itemsBox.dart';
import 'package:budget/widgets/transactionLinksSection.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTypeButton.dart';
import 'package:budget/widgets/repeatBlock.dart';
import 'package:budget/widgets/unusualDatePopup.dart';
import 'package:budget/widgets/viewAllTransactionsButton.dart' show LowKeyButton;
import 'package:drift/drift.dart' show Value;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Opens the editor of a saved composite, with the sheet of item `itemPk` open when it is given.
Future<void> openCompositeEditor(BuildContext context, String compositePk,
    {String? itemPk}) async {
  CompositeDraft? draft = await loadCompositeDraft(database, compositePk);
  if (draft == null || !context.mounted) return;
  await pushRoute(
      context, CompositeTransactionPage(draft: draft, openItemPk: itemPk));
}

// Opens the page of a stored transaction: for an item of a composite, and for the other side of a transfer
// item, the composite's editor with the item's sheet, and for any other row the add page. The add page
// knows nothing of composites, so saving an item there would take it out of its composite.
Future<void> openStoredTransaction(BuildContext context, Transaction t) async {
  // The balance correction of a clean slate belongs to it: the clean slate says what it is.
  if (await openSlateOfCorrection(context, t.transactionPk) || !context.mounted) return;
  if (isWholeComposite(t)) {
    await openCompositeEditor(context, t.compositeFk!);
    return;
  }
  Transaction? item = t.compositeFk != null
      ? t
      : t.categoryFk == balanceCorrectionCategoryPk
          ? await itemOfLeg(database, t.transactionPk)
          : null;
  if (!context.mounted) return;
  if (item != null) {
    await openCompositeEditor(context, item.compositeFk!, itemPk: item.transactionPk);
    return;
  }
  await pushRoute(
    context,
    AddTransactionPage(
      transaction: t,
      routesToPopAfterDelete: RoutesToPopAfterDelete.One,
    ),
  );
}

// Opens the editor on a transaction to split it into items. Nothing is saved until the user saves.
// Without a context the page opens on the app's navigator. With `scan`, the editor starts a receipt
// scan as it opens, from `scanPhotos` when they are given.
Future<void> openSplitEditor(BuildContext? context, Transaction transaction,
    {bool scan = false, ReceiptPhotoSet? scanPhotos}) async {
  if (!canSplit(transaction)) return;
  Map<String, List<String>> tags =
      await database.getTagPksOfTransactions([transaction.transactionPk]);
  Map<String, List<String>> people =
      await database.getPersonPksOfTransactions([transaction.transactionPk]);
  int decimals = (await database.getWalletInstanceOrNull(transaction.walletFk))?.decimals ?? 2;
  if (context != null && !context.mounted) return;
  await pushRoute(
    context,
    CompositeTransactionPage(
      draft: draftFromTransaction(transaction,
          tagPks: tags[transaction.transactionPk],
          personPks: people[transaction.transactionPk],
          decimals: decimals),
      splitting: true,
      startWithScan: scan,
      scanPhotos: scanPhotos,
    ),
  );
}

// The editor of a composite transaction: its total, title, date, account and shared tags and note,
// and its items, each edited in a sheet of its own.
class CompositeTransactionPage extends StatefulWidget {
  const CompositeTransactionPage({
    required this.draft,
    this.openItemPk,
    this.splitting = false,
    this.startWithScan = false,
    this.showAdded = true,
    this.scanPhotos,
    this.unsavedEdits = false,
    this.filesToAttach,
    super.key,
  });
  final CompositeDraft draft;
  // The item whose sheet opens with the page.
  final String? openItemPk;
  // Whether the page splits a plain transaction: nothing is saved yet.
  final bool splitting;
  // Whether the page starts a receipt scan as it opens.
  final bool startWithScan;
  // Whether a snackbar says that a new composite was added. False when the opener says so itself.
  final bool showAdded;
  // The photos that scan reads. Null to ask the user for them.
  final ReceiptPhotoSet? scanPhotos;
  // Whether the draft holds what the user typed on the add page and saved nowhere. Leaving then asks
  // first, even when nothing changed on this page.
  final bool unsavedEdits;
  // Shared files (SH-05) that no scan has read. They upload after the save.
  final FilesToAttach? filesToAttach;

  @override
  State<CompositeTransactionPage> createState() =>
      _CompositeTransactionPageState();
}

class _CompositeTransactionPageState extends State<CompositeTransactionPage> {
  late final TransactionItems items = TransactionItems(widget.draft);
  CompositeDraft get draft => items.draft;
  // Taken as the page opens, because the page changes the draft itself.
  late String savedSignature;
  late TextEditingController titleController =
      TextEditingController(text: draft.name);
  late TextEditingController noteController =
      LinkHighlighter(initialText: draft.note);
  // The tags and people that every item shares, and the words of the composite's note that name them.
  late NoteLabels noteLabels = NoteLabels(
    noteController: noteController,
    tagPks: items.tagPks,
    personPks: items.personPks,
    onSelectionChanged: sharedLabelsChanged,
    unsaved: draft.unsavedLabels,
    follower: labelHolder,
  );
  // The items of the draft.
  late final LabelHolder labelHolder =
      LabelHolder(has: (pk) => draftHasLabel(draft, pk), drop: labelGone);
  bool saving = false;
  // Receipt photos that upload to Drive when the composite is saved, their links going in the note.
  List<AiAttachment> receiptPhotos = [];
  // Whether the day was read from a receipt and the user hasn't set it since. A day that stands out then
  // needs the user's word before the save.
  bool dateFromReceipt = false;
  // Whether a receipt scan with photos ran on this page.
  bool scannedReceipt = false;
  // The files as the user picked them, and whether to compress them before they upload.
  List<PickedReceiptFile> receiptOriginals = [];
  bool compressReceiptPhotos = false;
  bool showMoreOptions = false;
  // Whether the amount was left out as the page opened. The switch then shows without More Options, as on
  // the add page, and stays when the user turns it on.
  late bool openedExcluded;

  bool get isNew => draft.compositePk == null;

  // The main transactions of the linked items, by key.
  Map<String, Transaction> linkTargets = {};

  // The transaction as it is saved, or the one being split, as a main transaction. Null for a new one.
  Transaction? savedMain;
  // What is linked to the saved composite and to its items.
  List<Transaction> linkedRows = [];
  StreamSubscription<List<Transaction>>? linkedRowsSubscription;

  Future<void> watchSaved() async {
    String? key = isNew ? draft.adoptPk : wholeCompositeKey(draft.compositePk!);
    if (key == null) return;
    linkedRowsSubscription = watchLinkedRowsOf(database, key).listen((rows) {
      if (mounted) setState(() => linkedRows = rows);
    });
    Transaction? saved = await mainTransaction(database, key);
    if (mounted) setState(() => savedMain = saved);
  }

  late RepeatChoice repeat = RepeatChoice.of(draft.schedule, draft.date);

  // Whether this occurrence has already created the next one.
  bool get occurrenceDone => draft.schedule.createdAnotherFutureTransaction == true;

  // Sets when the transaction is due and how it repeats. A new type decides whether it is paid, as on the add page.
  void setSchedule({TransactionSpecialType? Function()? type, RepeatChoice? choice, DateTime? date}) {
    setState(() {
      TransactionSpecialType? before = draft.schedule.type;
      TransactionSpecialType? now = type == null ? before : type();
      repeat = choice ?? repeat;
      draft.date = date ?? draft.date;
      if (now != before) {
        draft.paid = now == null;
        draft.skipPaid = false;
      }
      draft.schedule = repeat.scheduleFor(now, draft.date, before: draft.schedule);
    });
  }

  // A new day moves the series. A repeat day that no longer fits it follows the date again.
  void setDate(DateTime date) {
    RepeatChoice choice = repeat;
    if (repeatDayOn(date, choice.repeatDay) != choice.repeatDay) {
      choice = choice.copyWith(repeatDay: () => null);
    }
    setSchedule(choice: choice.endingFrom(date), date: date);
  }

  // Opens the link picker for the whole composite, and gives the chosen link to every item without one of its own.
  Future<void> pickLink() async {
    LinkPick? pick = await openLinkPicker(
      context,
      row: withLink(
          (savedMain ?? wholeOfDraft())
              .copyWith(amount: shownTotal, income: shownTotal > 0, dateCreated: draft.date),
          null,
          null),
      current: linkTargets[items.sharedMainKey],
      currentType: items.sharedLinkType,
      severalItems: false,
    );
    if (pick == null || !mounted) return;
    if (pick.target case Transaction target) {
      linkTargets = {...linkTargets, target.transactionPk: target};
    }
    items.linkAll(pick.target, pick.type);
  }

  // The draft as one transaction, for a composite that isn't saved yet.
  Transaction wholeOfDraft() => Transaction(
        transactionPk: unsavedTransactionPk,
        name: draft.name,
        amount: shownTotal,
        note: "",
        categoryFk: draft.rootCategory?.categoryPk ?? "",
        subCategoryFk: draft.rootCategory?.subCategoryPk,
        walletFk: draft.walletPk,
        dateCreated: draft.date,
        income: shownTotal > 0,
        paid: draft.paid,
        skipPaid: draft.skipPaid,
      );

  Widget linkedToRow() => LinkedToRow(
        target: linkTargets[items.sharedMainKey],
        type: items.sharedLinkType ?? TransactionLinkType.refund,
        rowDate: draft.date,
        onTap: pickLink,
      );

  Future<void> loadLinkTargets() async {
    List<String> keys = [for (CompositeItemDraft item in draft.items) ?item.mainKey];
    if (keys.isEmpty) return;
    Map<String, Transaction> mains = await mainTransactions(database, keys);
    if (!mounted) return;
    setState(() => linkTargets = mains);
  }

  @override
  void initState() {
    super.initState();
    savedSignature = widget.unsavedEdits ? "" : draftSignature(draft);
    items.addListener(itemsChanged);
    draft.unsavedLabels.addListener(unsavedLabelsChanged);
    draft.unsavedLabels.addHolder(labelHolder);
    openedExcluded = !draft.paid;
    loadLinkTargets();
    watchSaved();
    if (widget.openItemPk != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        int index =
            draft.items.indexWhere((i) => i.transactionPk == widget.openItemPk);
        if (index >= 0) editItem(index);
      });
    }
    if (widget.startWithScan) {
      WidgetsBinding.instance.addPostFrameCallback(
          (_) => scanReceipt(photos: widget.scanPhotos));
    }
  }

  void itemsChanged() {
    if (mounted) setState(() {});
  }

  // Puts the selection of the note's rows on every item.
  void sharedLabelsChanged() {
    if (!mounted) return;
    items.setLabels(
      tagPks: noteLabels.selectedPks(LabelKind.tag),
      personPks: noteLabels.selectedPks(LabelKind.person),
    );
  }

  // Takes a tag or person that is gone off the items, also those that don't share it. A deletion already
  // took it off the saved items, so leaving doesn't ask about it.
  void labelGone(String pk) {
    if (!mounted) return;
    draft.note = noteController.text;
    bool unchanged = draftSignature(draft) == savedSignature;
    setState(() => dropDeletedLabel(draft, pk));
    if (unchanged) savedSignature = draftSignature(draft);
  }

  // Shows a new name or color of an unsaved tag on the items.
  void unsavedLabelsChanged() {
    if (mounted) setState(() {});
  }

  // Shows the tags and people that the items share, after the items changed.
  void showSharedLabels() {
    noteLabels.showSelection(tagPks: items.tagPks, personPks: items.personPks);
    draft.unsavedLabels.dropUnheld();
  }

  @override
  void dispose() {
    linkedRowsSubscription?.cancel();
    draft.unsavedLabels.removeListener(unsavedLabelsChanged);
    draft.unsavedLabels.removeHolder(labelHolder);
    titleController.dispose();
    noteLabels.dispose();
    noteController.dispose();
    items.dispose();
    super.dispose();
  }

  TransactionWallet? get account =>
      Provider.of<AllWallets>(context, listen: false).indexedByPk[draft.walletPk];

  double get shownTotal => items.total;

  // The currency of the total and the items: the receipt's own when it is in another one than its account.
  String? get currency => draft.currencyIn(account);
  int get decimals => draft.decimalsIn(account);

  // The day whose rate an estimate in another currency has.
  late String currencyDay = dayOf(draft.date);

  double? rateOfItsDay(String currency) => accountRateOn(draft.date,
      currency: currency, accountCurrency: account?.currency ?? "");

  // Takes the total and the items as amounts in `selected`, or in the account's currency when it is null. The
  // numbers stay.
  void setCurrency(String? selected) {
    if (selected == null || selected == account?.currency) {
      setState(() => draft.currency = null);
      return;
    }
    double rate = rateOfItsDay(selected) ?? 0;
    setState(() {
      draft.currency = draft.currency?.withCurrency(selected, rate) ??
          TransactionCurrency.atRate(
            originalAmount: shownTotal,
            originalCurrency: selected,
            rate: rate,
            decimals: account?.decimals ?? 2,
          );
      for (CompositeItemDraft item in draft.items) {
        item.payment = null;
      }
      currencyDay = dayOf(draft.date);
      draft.exchangeRate = null;
      draft.exchangeRateCurrency = null;
      draft.exchangeRateOrigin = null;
    });
    fetchRateOfItsDay();
  }

  // Brings an estimate to the day of the receipt after that changed.
  void followDate() {
    String day = dayOf(draft.date);
    if (day == currencyDay) return;
    currencyDay = day;
    toRateOfItsDay(draft, account, copied: false);
    fetchRateOfItsDay();
  }

  // Downloads the rate of the receipt's day when it isn't cached, and works the estimate out again with it.
  Future<void> fetchRateOfItsDay() async {
    String? original = draft.currency?.originalCurrency;
    String day = dayOf(draft.date);
    if (original == null || account?.currency == null) return;
    if (!await loadMissingRatesOn(database, draft.date, {original, account!.currency!})) return;
    if (!mounted || dayOf(draft.date) != day || draft.currency?.originalCurrency != original) return;
    setState(() => toRateOfItsDay(draft, account, copied: false));
  }

  // Moves the receipt to another account. One in another currency starts at the rate of its day there, and one in the
  // currency of the account pays the amounts as they are.
  void setAccount(TransactionWallet selected) {
    bool currencyChanged = account?.currency != selected.currency;
    setState(() {
      draft.walletPk = selected.walletPk;
      if (!currencyChanged) return;
      draft.exchangeRate = null;
      draft.exchangeRateCurrency = null;
      draft.exchangeRateOrigin = null;
      for (CompositeItemDraft item in draft.items) {
        item.payment = null;
      }
      TransactionCurrency? payment = draft.payment;
      if (payment == null) return;
      draft.currency = payment.originalCurrency == selected.currency
          ? null
          : TransactionCurrency.atRate(
              originalAmount: payment.originalAmount,
              originalCurrency: payment.originalCurrency,
              rate: rateOfItsDay(payment.originalCurrency) ?? 0,
              decimals: selected.decimals,
            );
    });
    if (currencyChanged) fetchRateOfItsDay();
  }

  // Asks for the rate, or for what the account was charged, when no rate is known. Returns whether the receipt has
  // both amounts.
  Future<bool> askForMissingRate() async {
    TransactionCurrency? payment = draft.payment;
    if (payment == null || !payment.needsRate) return true;
    TransactionCurrency? answered = await openPaymentRateSheet(
      context,
      currency: payment.unsigned,
      accountCurrency: account?.currency ?? "",
      date: draft.date,
      income: payment.originalAmount > 0,
    );
    if (answered == null || !mounted) return false;
    setState(() => draft.currency = answered);
    return !answered.needsRate;
  }

  // The total as a transaction, for the rate line and the amount colours.
  Transaction summaryRow(String? categoryPk) => Transaction(
        transactionPk: draft.compositePk ?? "-1",
        name: draft.name,
        amount: shownTotal,
        note: "",
        categoryFk: categoryPk ?? balanceCorrectionCategoryPk,
        walletFk: draft.walletPk,
        dateCreated: draft.date,
        income: shownTotal > 0,
        paid: draft.paid,
        skipPaid: draft.skipPaid,
        exchangeRate: draft.exchangeRate,
        exchangeRateCurrency: draft.exchangeRateCurrency,
        exchangeRateOrigin: draft.exchangeRateOrigin,
      );

  void leave() {
    draft.name = titleController.text.trim();
    draft.note = noteController.text;
    if (draftSignature(draft) == savedSignature) {
      popRoute(context);
    } else {
      discardChangesPopup(context, forceShow: true);
    }
  }

  Future<void> setTotal() async {
    double? entered;
    await openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "enter-amount".tr(),
        hasPadding: false,
        underTitleSpace: false,
        child: SelectAmount(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          walletPkForCurrency: draft.walletPk,
          onlyShowCurrencyIcon: true,
          originalCurrency: draft.currency?.originalCurrency,
          onCurrencySelected: setCurrency,
          accountAmountText: () => draft.currency == null
              ? null
              : accountAmountLine(
                  Provider.of<AllWallets>(this.context, listen: false),
                  draft.currency!.withOriginalAmount(entered ?? shownTotal),
                  account?.currency),
          amountPassed: shownTotal == 0
              ? ""
              : removeTrailingZeroes(shownTotal.abs().toString()),
          setSelectedAmount: (amount, _) => entered = amount,
          next: () => popRoute(context),
          nextLabel: "set-amount".tr(),
        ),
      ),
    );
    if (entered != null) items.setTotal(entered!);
  }

  // Asks for the category of the whole receipt with the picker of the add page. The items keep theirs.
  Future<void> pickRootCategory() async {
    CategoryChoice? root = draft.rootCategory;
    TransactionCategory? main = root == null
        ? null
        : await database.getCategoryInstanceOrNull(root.categoryPk);
    TransactionCategory? sub = root?.subCategoryPk == null
        ? null
        : await database.getCategoryInstanceOrNull(root!.subCategoryPk!);
    if (!mounted) return;
    await selectCategorySequence(
      context,
      selectedCategory: main,
      setSelectedCategory: (c) => setState(() => draft.setRootCategory((
            categoryPk: c.categoryPk,
            subCategoryPk:
                c.categoryPk == root?.categoryPk ? root?.subCategoryPk : null,
          ))),
      selectedSubCategory: sub,
      setSelectedSubCategory: setRootSubCategory,
      skipIfSet: false,
      selectedIncomeInitial: main?.income ?? shownTotal > 0,
      hideCategoryFks: const [balanceCorrectionCategoryPk],
    );
  }

  // The picker can delete a category while the editor is open. The receipt then follows its items
  // again, as it does in the database, and so does the Not itemized line. That is no change of the
  // user's, so leaving doesn't ask about it. `mains` holds every main category.
  void dropDeletedCategories(Map<String, TransactionCategory> mains) {
    bool unchanged = draftSignature(draft) == savedSignature;
    items.dropDeletedCategories(mains.keys.toSet());
    if (unchanged) savedSignature = draftSignature(draft);
  }

  // With `toggle`, selecting the subcategory the receipt has takes it off.
  void setRootSubCategory(TransactionCategory? sub, {bool toggle = false}) {
    CategoryChoice? root = draft.rootCategory;
    if (root == null) return;
    bool off = toggle && sub?.categoryPk == root.subCategoryPk;
    setState(() => draft.setRootCategory((
          categoryPk: root.categoryPk,
          subCategoryPk: off ? null : sub?.categoryPk,
        )));
  }

  Future<void> editItem(int? index) async {
    if (await editTransactionItem(context, items, index) && mounted) {
      showSharedLabels();
    }
  }

  // Saves the composite, then uploads the receipt photos and closes the page. The photos come second, so
  // an upload that fails or never ends can't keep the transaction from being saved.
  // Saves the draft and closes the page. Returns whether it did.
  Future<bool> save() async {
    if (saving) return false;
    draft.name = titleController.text.trim();
    draft.note = noteController.text;
    bool adding = isNew && !widget.splitting;
    setState(() => saving = true);
    try {
      if (!await confirmReceiptDate()) return false;
      followDate();
      if (!await askForMissingRate()) return false;
      String? compositePk;
      try {
        compositePk = await saveComposite(database, draft);
        await askAboutLinked(compositePk);
      } catch (e, stackTrace) {
        showSaveError(e, stackTrace);
        return false;
      }
      if (scannedReceipt) keptReceiptPhotos = null;
      // Pops the saved entry: the composite, or the transaction it dissolved into.
      CashcavalEntryRef? saved = compositePk != null
          ? CashcavalEntryRef(compositePk: compositePk)
          : draft.items.length == 1
              ? CashcavalEntryRef(transactionPk: draft.items.single.transactionPk)
              : null;
      bool attached = await attachReceiptPhotos(saved);
      if (saved != null && mounted) {
        await widget.filesToAttach?.attachTo(context, saved);
      }
      if (mounted) popPage(context, saved);
      if (adding && widget.showAdded) {
        showAddedSnackbar(draft.date,
            description: attached ? null : "receipt-photo-not-attached".tr());
      }
      return true;
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  // Asks about a day that stands out when it came from the receipt. Returns whether to save.
  Future<bool> confirmReceiptDate() async {
    if (!dateFromReceipt) return true;
    UnusualDateAnswer answer = await confirmUnusualDate(context, draft.date);
    if (!mounted) return false;
    if (answer.save || answer.picked != null) {
      setState(() {
        dateFromReceipt = false;
        draft.date = answer.picked ?? draft.date;
      });
    }
    return answer.save;
  }

  // Says why nothing was saved. The page stays open with everything the user entered.
  void showSaveError(Object error, StackTrace stackTrace) {
    IconData icon = appStateSettings["outlinedIcons"]
        ? Icons.warning_outlined
        : Icons.warning_rounded;
    if (error is CompositeError) {
      openSnackbar(SnackbarMessage(title: error.reason.tr(), icon: icon));
      return;
    }
    logService.logError(error, stackTrace);
    openPopup(
      context,
      icon: icon,
      title: "couldnt-save-transaction".tr(),
      description: "couldnt-save-transaction-description".tr() +
          "\n\n" +
          error.toString(),
      onSubmitLabel: "ok".tr(),
      onSubmit: () => popRoute(context),
    );
  }

  // Fills the items from a receipt scan. Items already there are replaced once the user agrees. The scan
  // reads `photos` or the file attached with `link` when one is given, and asks for photos otherwise.
  Future<void> scanReceipt({ReceiptPhotoSet? photos, String? link}) async {
    draft.name = titleController.text.trim();
    draft.note = noteController.text;
    if (draft.items.isNotEmpty) {
      bool replace = false;
      await openPopup(
        context,
        icon: appStateSettings["outlinedIcons"]
            ? Icons.document_scanner_outlined
            : Icons.document_scanner_rounded,
        title: "replace-items-question"
            .tr(args: [draft.items.length.toString()]),
        description: "replace-items-description".tr(),
        onSubmitLabel: "replace".tr(),
        onSubmit: () {
          replace = true;
          popRoute(context);
        },
        onCancelLabel: "cancel".tr(),
        onCancel: () => popRoute(context),
      );
      if (!replace || !mounted) return;
    }
    if (link != null) {
      photos = await loadAttachedReceipts(context, [link]);
      if (photos == null || !mounted) return;
    }
    ReceiptScanOutcome? outcome = await scanReceiptInto(context, draft,
        startFrom: photos, onPicked: () => scannedReceipt = true);
    if (!mounted) return;
    // The review may have made a label that no item has.
    draft.unsavedLabels.dropUnheld();
    if (outcome == null) return;
    setState(() {
      titleController.text = draft.name;
      widget.filesToAttach?.removeRead(outcome.read);
      receiptPhotos = outcome.photos;
      receiptOriginals = outcome.originals;
      compressReceiptPhotos = outcome.compress;
      dateFromReceipt = outcome.dateFromReceipt;
      currencyDay = dayOf(draft.date);
    });
    fetchRateOfItsDay();
  }

  // Attaches the receipt photos to the saved entry. Returns false when a photo is missing.
  Future<bool> attachReceiptPhotos(CashcavalEntryRef? saved) async {
    if (receiptPhotos.isEmpty || saved == null || !mounted) return true;
    return await attachFilesToSaved(
      context,
      saved,
      prepare: () => receiptAttachments(receiptPhotos, receiptOriginals,
          compress: compressReceiptPhotos),
    );
  }

  Future<void> mergeItems() async {
    if (draft.compositePk == null) return;
    List<CompositeItemDraft> flows =
        draft.items.where((i) => !i.isTransfer).toList();
    List<CompositeItemDraft> transfers =
        draft.items.where((i) => i.isTransfer).toList();
    CategoryChoice? root = draft.rootCategory;
    TransactionCategory? main = root == null
        ? null
        : await database.getCategoryInstanceOrNull(root.categoryPk);
    TransactionCategory? sub = root?.subCategoryPk == null
        ? null
        : await database.getCategoryInstanceOrNull(root!.subCategoryPk!);
    if (!mounted) return;
    AllWallets wallets = Provider.of<AllWallets>(context, listen: false);
    await openBottomSheet(
      context,
      fullSnap: true,
      StatefulBuilder(builder: (context, setSheetState) {
        return PopupFramework(
          title: "merge-items-question".tr(args: [flows.length.toString()]),
          subtitle: "merge-items-category".tr(),
          child: Column(
            children: [
              _MergeCategoryRow(
                category: main,
                subCategory: sub,
                onTap: () => selectCategorySequence(
                  context,
                  selectedCategory: main,
                  setSelectedCategory: (c) => setSheetState(() {
                    if (c.categoryPk != main?.categoryPk) sub = null;
                    main = c;
                  }),
                  selectedSubCategory: sub,
                  setSelectedSubCategory: (c) => setSheetState(() => sub = c),
                  skipIfSet: false,
                  selectedIncomeInitial: main?.income ?? shownTotal > 0,
                  hideCategoryFks: const [balanceCorrectionCategoryPk],
                ),
              ),
              for (CompositeItemDraft t in transfers)
                Padding(
                  padding: const EdgeInsetsDirectional.only(top: 10),
                  child: TextFont(
                    text: "merge-transfer-stays".tr(args: [
                      wallets.indexedByPk[t.transferWalletPk]?.name ?? "",
                      convertToMoney(wallets, t.amount, currencyKey: currency),
                    ]),
                    fontSize: 14,
                    maxLines: 3,
                    textColor: getColor(context, "textLight"),
                  ),
                ),
              SizedBox(height: 15),
              Button(
                label: "merge-items".tr(),
                expandedLayout: true,
                disabled: main == null,
                onTap: () async {
                  await mergeComposite(
                      database, draft.compositePk!, main!.categoryPk,
                      subCategoryPk: Value(sub?.categoryPk));
                  if (mounted) popPage(this.context);
                },
              ),
            ],
          ),
        );
      }),
    );
  }

  // Offers to move what is linked along with a new day, schedule or account.
  Future<void> askAboutLinked(String? compositePk) async {
    Transaction? before = savedMain;
    String? key = compositePk != null
        ? wholeCompositeKey(compositePk)
        : draft.items.length == 1
            ? draft.items.single.transactionPk
            : null;
    if (before == null || linkedRows.isEmpty || key == null) return;
    Transaction? after = await mainTransaction(database, key);
    if (after == null || !mounted) return;
    await offerToUpdateLinked(context, [(before, after)]);
  }

  Future<void> deleteAll() async {
    if (draft.compositePk == null) return;
    AllWallets wallets = Provider.of<AllWallets>(context, listen: false);
    List<String> legs = [
      for (CompositeItemDraft t in draft.items)
        if (t.isTransfer && t.transferWalletPk != null)
          "and-amount-in-account".tr(args: [
            convertToMoney(wallets, t.savedLegAmount ?? -t.amount,
                currencyKey: wallets.indexedByPk[t.transferWalletPk]?.currency),
            wallets.indexedByPk[t.transferWalletPk]?.name ?? "",
          ])
    ];
    if (linkedRows.isNotEmpty) {
      TargetDeleteChoice? choice = await openTargetDeletePopup(
        context,
        linked: linkedRows,
        title: "delete-composite-question"
            .tr(args: [draft.items.length.toString()]),
        subtitle: legs.isEmpty ? null : legs.join("\n"),
        walletPk: draft.walletPk,
      );
      if (choice == null) return;
      List<Transaction> linked = linkedRows;
      await deleteComposite(database, draft.compositePk!);
      if (choice == TargetDeleteChoice.all) await deleteLinked(database, linked);
      if (mounted) popPage(context);
      return;
    }
    await openPopup(
      context,
      title: "delete-composite-question"
          .tr(args: [draft.items.length.toString()]),
      description: legs.isEmpty ? null : legs.join("\n"),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.delete_outlined
          : Icons.delete_rounded,
      onSubmitLabel: "delete".tr(),
      onSubmit: () async {
        await deleteComposite(database, draft.compositePk!);
        if (mounted) popPage(context);
      },
      onCancelLabel: "cancel".tr(),
      onCancel: () => popRoute(context),
    );
  }

  // Asks which items came back and opens the refund for them: the add page for one item, a new
  // receipt with a linked item each for more.
  Future<void> refundItems() async {
    List<Transaction>? chosen =
        await openRefundItemsSheet(context, draft.compositePk!);
    if (chosen == null || chosen.isEmpty || !mounted) return;
    if (chosen.length == 1) {
      await openAddRefund(context, chosen.first);
      return;
    }
    CompositeDraft refund =
        await refundItemsDraft(database, chosen, name: draft.name);
    if (!mounted) return;
    await pushRoute(context, CompositeTransactionPage(draft: refund));
  }

  @override
  Widget build(BuildContext context) =>
      AbsorbPointer(absorbing: saving, child: buildPage(context));

  Widget buildPage(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    followDate();
    String? blocker = saveBlocker(draft);
    return WillPopScope(
      onWillPop: () async {
        leave();
        return false;
      },
      child: StreamBuilder<List<TransactionCategory>>(
        stream: database.watchAllCategories(),
        builder: (context, snapshot) {
          Map<String, TransactionCategory> categories = {
            for (TransactionCategory c in snapshot.data ?? []) c.categoryPk: c
          };
          if (snapshot.hasData) dropDeletedCategories(categories);
          CategoryChoice? root = draft.rootCategory;
          String? mainCategoryPk = root?.categoryPk;
          return PageFramework(
            belowAppBarPaddingWhenCenteredTitleSmall: 0,
            resizeToAvoidBottomInset: true,
            title: widget.splitting
                ? "split-into-items".tr()
                : isNew
                    ? "add-transaction".tr()
                    : "edit-transaction".tr(),
            dragDownToDismiss: true,
            onBackButton: leave,
            onDragDownToDismiss: leave,
            actions: [
              if (!isNew)
                CustomPopupMenuButton(
                  showButtons: false,
                  keepOutFirst: false,
                  items: [
                    if (draft.items.any((i) => !i.isTransfer))
                      DropdownItemMenu(
                        id: "merge-items",
                        label: "merge-items".tr(),
                        icon: appStateSettings["outlinedIcons"]
                            ? Icons.merge_outlined
                            : Icons.merge_rounded,
                        action: mergeItems,
                      ),
                    if (draft.items.any((i) =>
                        !i.isTransfer &&
                        i.amount < 0 &&
                        !i.isLinked))
                      DropdownItemMenu(
                        id: "refund-items",
                        label: "refund-items".tr(),
                        icon: appStateSettings["outlinedIcons"]
                            ? Icons.undo_outlined
                            : Icons.undo_rounded,
                        action: refundItems,
                      ),
                    if (savedMain != null && canAddRefund(savedMain!))
                      DropdownItemMenu(
                        id: "add-refund",
                        label: "add-refund".tr(),
                        icon: linkTypeIcon(TransactionLinkType.refund),
                        action: () => openAddRefund(context, savedMain!),
                      ),
                    if (savedMain != null && canHaveFee(savedMain!))
                      DropdownItemMenu(
                        id: "add-fee",
                        label: "add-fee".tr(),
                        icon: linkTypeIcon(TransactionLinkType.fee),
                        action: () => openAddFee(context, savedMain!),
                      ),
                    if (linkedRows.isEmpty && items.sharedMainKey == null)
                      DropdownItemMenu(
                        id: "link-to",
                        label: "link-to".tr(),
                        icon: appStateSettings["outlinedIcons"]
                            ? Icons.link_outlined
                            : Icons.link_rounded,
                        action: pickLink,
                      ),
                    DropdownItemMenu(
                      id: "delete",
                      label: "delete".tr(),
                      icon: appStateSettings["outlinedIcons"]
                          ? Icons.delete_outlined
                          : Icons.delete_rounded,
                      action: deleteAll,
                    ),
                  ],
                ),
            ],
            staticOverlay: Align(
              alignment: AlignmentDirectional.bottomCenter,
              child: BottomButtonBar(
                main: BottomButton(
                  key: const ValueKey("composite-save"),
                  disabled: blocker != null || saving,
                  label: blocker != null
                      ? blocker.tr()
                      : isNew && !widget.splitting
                          ? "add-transaction".tr()
                          : "save-changes".tr(),
                  onTap: save,
                ),
                side: isNew || draft.schedule.type == null || savedMain == null
                    ? null
                    : BottomButton(
                        key: const ValueKey("composite-action"),
                        // With one item left, saving turns the receipt into a plain transaction.
                        disabled: blocker != null ||
                            saving ||
                            (draft.items.length < 2 && draft.notItemized == 0),
                        color: isTransactionActionDealtWith(shownAction)
                            ? Theme.of(context).colorScheme.tertiaryContainer
                            : null,
                        textColor: isTransactionActionDealtWith(shownAction)
                            ? Theme.of(context).colorScheme.onTertiaryContainer
                            : null,
                        label: getTransactionActionNameFromType(shownAction).tr(),
                        onTap: () => openTransactionActionFromType(
                          context,
                          shownAction,
                          runBefore: save,
                        ),
                      ),
              ),
            ),
            listWidgets: [
              totalHeader(
                  wallets, categories[mainCategoryPk], root?.subCategoryPk),
              SizedBox(height: 10),
              TitleInput(
                titleInputController: titleController,
                clearWhenUnfocused: true,
                alsoSearchCategories: false,
                setSelectedTitle: (title) => draft.name = title,
                setSelectedCategory: (_) {},
                setSelectedSubCategory: (_) {},
              ),
              SizedBox(height: 10),
              Padding(
                padding: const EdgeInsetsDirectional.symmetric(horizontal: 10),
                child: DateButton(
                  key: ValueKey(draft.date.toString()),
                  internalPadding: const EdgeInsetsDirectional.only(
                      start: 12, bottom: 6, top: 6, end: 8),
                  initialSelectedDate: draft.date,
                  initialSelectedTime:
                      TimeOfDay(hour: draft.date.hour, minute: draft.date.minute),
                  standsOut: (date) => unusualDate(date) != null,
                  setSelectedDate: (date) {
                    // The button also returns the day it has when the user closes the picker.
                    if (date != draft.date) dateFromReceipt = false;
                    setDate(date);
                  },
                  setSelectedTime: (time) => setDate(draft.date
                      .copyWith(hour: time.hour, minute: time.minute)),
                ),
              ),
              Padding(
                padding: const EdgeInsetsDirectional.only(top: 5),
                child: ScheduleTypeChips(
                  types: const [
                    null,
                    TransactionSpecialType.upcoming,
                    TransactionSpecialType.subscription,
                    TransactionSpecialType.repetitive,
                  ],
                  selected: draft.schedule.type,
                  onSelected: (type) => setSchedule(type: () => type),
                ),
              ),
              RepeatBlock(
                type: draft.schedule.type,
                choice: repeat,
                date: draft.date,
                occurrenceDone: occurrenceDone,
                onChanged: (choice, date) => setSchedule(choice: choice, date: date),
              ),
              if (wallets.activeWith(draft.walletPk).length > 1)
                Padding(
                  padding: const EdgeInsetsDirectional.only(top: 5),
                  child: SelectChips(
                    allowMultipleSelected: false,
                    items: wallets.activeWith(draft.walletPk),
                    getLabel: (TransactionWallet w) => w.name,
                    getSelected: (TransactionWallet w) =>
                        w.walletPk == draft.walletPk,
                    onSelected: setAccount,
                  ),
                ),
              AnimatedExpanded(
                expand: openedExcluded &&
                    !showMoreOptions &&
                    draft.schedule.type == null,
                child: includeAmount(),
              ),
              SizedBox(height: 8),
              // The bank rows that saw the composite (EA-30).
              if (!isNew)
                ExternalTransactionChip(
                  entry: CashcavalEntryRef(compositePk: draft.compositePk!),
                  beforePaying: save,
                ),
              TransactionItemsBox(
                items: items,
                categories: categories,
                onEdit: editItem,
                onPickRestCategory: (current) =>
                    pickRestCategory(context, items, current: current),
                onScan: scanReceipt,
                linkTargets: linkTargets,
                unsavedTags: [
                  for (Label label in draft.unsavedLabels.of(LabelKind.tag))
                    if (noteLabels.isUnsaved(LabelKind.tag, label.pk)) label,
                ],
                photosToAttach: receiptPhotos.length,
              ),
              if (linkedRows.isNotEmpty && savedMain != null)
                LinkedCard(
                  target: savedMain!,
                  linked: linkedRows,
                  itemNames: {
                    for (CompositeItemDraft item in draft.items)
                      if (item.transactionPk != null) item.transactionPk!: item.name
                  },
                ),
              if (items.sharedMainKey != null) linkedToRow(),
              SizedBox(height: 12),
              NoteLabelRow(labels: noteLabels, kind: LabelKind.tag),
              SizedBox(height: 4),
              NoteLabelRow(labels: noteLabels, kind: LabelKind.person),
              SizedBox(height: 12),
              Padding(
                padding: const EdgeInsetsDirectional.symmetric(horizontal: 22),
                child: TransactionNotesTextInput(
                  noteInputController: noteController,
                  setNotesInputFocused: (_) {},
                  setSelectedNoteController: (note, {setInput = true}) {
                    draft.note = note;
                    if (setInput) noteController.text = note;
                  },
                  onScanAttachment: (link) => scanReceipt(link: link),
                  labels: noteLabels,
                  filesToAttach: widget.filesToAttach?.files.isNotEmpty == true
                      ? FilesToAttachRows(
                          attach: widget.filesToAttach!,
                          onChanged: () => setState(() {}),
                        )
                      : null,
                ),
              ),
              AnimatedSizeSwitcher(
                child: showMoreOptions
                    ? Column(
                        key: const ValueKey("more-options"),
                        children: [
                          LabeledHorizontalBreak(label: "more-options".tr()),
                          if (draft.schedule.type == null) includeAmount(),
                        ],
                      )
                    : Padding(
                        key: const ValueKey("more-options-button"),
                        padding: const EdgeInsetsDirectional.only(top: 12),
                        child: LowKeyButton(
                          onTap: () => setState(() => showMoreOptions = true),
                          text: "more-options".tr(),
                        ),
                      ),
              ),
              SizedBox(height: 120),
            ],
          );
        },
      ),
    );
  }

  // The draft's state for the button that pays it.
  Transaction get shownAction => draft.schedule.on(savedMain!).copyWith(
      paid: draft.paid, skipPaid: draft.skipPaid, compositeFk: Value(draft.compositePk));

  Widget includeAmount() => Padding(
        padding: const EdgeInsetsDirectional.only(
            start: 22, end: 22, top: 8, bottom: 4),
        child: SelectIncludeAmount(
          selectedPaid: draft.paid,
          onSwitched: (value) => setState(() => draft.paid = value),
        ),
      );

  // The receipt's category icon and total, laid out as on the add page: a tap on the icon picks the
  // category, and a tap on the total enters the amount to keep.
  Widget totalHeader(AllWallets wallets, TransactionCategory? mainCategory,
      String? subCategoryPk) {
    double total = shownTotal;
    TransactionCurrency? payment = draft.payment;
    // What the account pays takes the place of the category's name, as on the add page.
    String? accountLine =
        payment == null ? null : accountAmountLine(wallets, payment, account?.currency);
    return AnimatedContainer(
      curve: Curves.easeInOut,
      duration: const Duration(milliseconds: 300),
      color: categoryHeaderColor(context, mainCategory),
      child: Column(
        children: [
          Row(
            children: [
              Tappable(
                key: const ValueKey("composite-category"),
                color: Colors.transparent,
                onTap: pickRootCategory,
                child: Container(
                  height: 116,
                  padding: const EdgeInsetsDirectional.only(start: 17, end: 14),
                  alignment: Alignment.center,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 300),
                    child: CategoryIcon(
                      key: ValueKey(mainCategory?.categoryPk ?? ""),
                      category: mainCategory ?? receiptWithoutCategory(),
                      size: 60,
                      noBackground: true,
                      tintEnabled: false,
                      canEditByLongPress: false,
                      onTap: pickRootCategory,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Tappable(
                  key: const ValueKey("composite-total"),
                  color: Colors.transparent,
                  onTap: setTotal,
                  child: Container(
                    height: 116,
                    padding: const EdgeInsetsDirectional.only(end: 22),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        TextFont(
                          text: signOf(total) +
                              convertToMoney(wallets, total.abs(),
                                  currencyKey: currency, decimals: decimals),
                          fontSize: 32,
                          fontWeight: FontWeight.bold,
                          textAlign: TextAlign.end,
                          maxLines: 1,
                          autoSizeText: true,
                        ),
                        if (accountLine != null)
                          TextFont(
                            key: const ValueKey("composite-account-amount"),
                            text: accountLine,
                            fontSize: 18,
                            textAlign: TextAlign.end,
                            maxLines: 1,
                          )
                        else if (mainCategory != null)
                          TextFont(
                            key: const ValueKey("composite-category-name"),
                            text: mainCategory.name,
                            fontSize: 18,
                            textAlign: TextAlign.end,
                            maxLines: 1,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (mainCategory != null)
            SelectSubcategoryChips(
              selectedCategoryPk: mainCategory.categoryPk,
              selectedSubCategoryPk: subCategoryPk,
              setSelectedSubCategory: (c) =>
                  setRootSubCategory(c, toggle: true),
              padding: const EdgeInsetsDirectional.only(bottom: 6),
            ),
          if (payment != null)
            PaymentRateLine(
              currency: payment.unsigned,
              accountCurrency: account?.currency ?? "",
              date: draft.date,
              income: payment.originalAmount > 0,
              onChanged: (changed) => setState(() => draft.currency = changed),
            )
          else
            TransactionRateLine(
              transaction: summaryRow(mainCategory?.categoryPk),
              onChanged: (FixedRateChoice choice) => setState(() {
                draft.exchangeRate = choice.rate;
                draft.exchangeRateCurrency = choice.currency;
                draft.exchangeRateOrigin = choice.origin;
              }),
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

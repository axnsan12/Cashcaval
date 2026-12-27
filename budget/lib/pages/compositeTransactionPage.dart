import 'package:budget/struct/exchangeRateHistory.dart' show loadMissingRatesOn;
import 'package:budget/struct/receiptPhotos.dart';
import 'dart:async';
import 'dart:convert';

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
import 'package:budget/struct/transactionLinks.dart' show MoneyBack;
import 'package:budget/widgets/noteLabelWidgets.dart';
import 'package:budget/struct/compositeCategory.dart';
import 'package:budget/database/placeholderTransaction.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/pages/external/cleanSlateSheet.dart' show openSlateOfCorrection;
import 'package:budget/pages/sharedFiles/filesToAttach.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/receiptPhotoUpload.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/repeatDay.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/struct/unusualDate.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/bottomButtonBar.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/categoryHeading.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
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
import 'package:budget/widgets/receiptUploadPopup.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:budget/widgets/transactionExchangeRate.dart';
import 'package:budget/widgets/transactionLinksSection.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTypeButton.dart';
import 'package:budget/widgets/repeatBlock.dart';
import 'package:budget/widgets/unusualDatePopup.dart';
import 'package:budget/widgets/viewAllTransactionsButton.dart' show LowKeyButton;
import 'package:budget/widgets/watchAllWallets.dart' show allLinksOf;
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

// Describes everything the user can change in a draft, so the editor can tell whether there is
// anything to discard. The order of tags, people and excluded budgets doesn't count, and neither does the
// whitespace around a text, which a save removes.
String draftSignature(CompositeDraft d) => jsonEncode({
      "name": d.name.trim(),
      "note": d.note.trim(),
      "wallet": d.walletPk,
      "date": d.date.toIso8601String(),
      "paid": d.paid,
      "total": d.total,
      "rate": [d.exchangeRate, d.exchangeRateCurrency, d.exchangeRateOrigin?.index],
      if (d.currency case TransactionCurrency c)
        "currency": [
          c.originalCurrency,
          c.source.index,
          // An estimate follows the items, and its rate says which one it is.
          c.isEstimate ? c.rate : c.accountAmount.abs(),
        ],
      "category": [d.categoryPk, d.subCategoryPk],
      "rest": [d.restCategoryPk, d.restSubCategoryPk],
      "schedule": [
        d.schedule.type?.index,
        d.schedule.reoccurrence?.index,
        d.schedule.periodLength,
        d.schedule.repeatDay,
        d.schedule.endDate?.toIso8601String(),
      ],
      // Once there are items, these are the tags and people of the items.
      if (d.items.isEmpty)
        "labels": [_sorted(d.newItemTagPks), _sorted(d.newItemPersonPks)],
      "items": [
        for (CompositeItemDraft i in d.items)
          [
            i.transactionPk,
            i.name.trim(),
            i.amount,
            i.kind.index,
            i.categoryPk,
            i.subCategoryPk,
            i.note.trim(),
            _sorted(i.tagPks),
            _sorted(i.personPks),
            i.objectiveFk,
            _sorted(i.budgetFksExclude ?? []),
            i.quantity,
            i.quantityUnit,
            i.unitPrice,
            i.transferWalletPk,
            i.legAmount,
            i.mainKey,
            i.linkType?.index,
          ]
      ],
    });

List<String> _sorted(List<String> pks) => [...pks]..sort();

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
  late CompositeDraft draft = widget.draft;
  // Taken as the page opens, because the page changes the draft itself.
  late String savedSignature;
  late TextEditingController titleController =
      TextEditingController(text: draft.name);
  late TextEditingController noteController =
      LinkHighlighter(initialText: draft.note);
  // The tags and people that every item shares, and the words of the composite's note that name them.
  late NoteLabels noteLabels = NoteLabels(
    noteController: noteController,
    tagPks: draft.items.isEmpty ? draft.newItemTagPks : sharedTags(draft.items),
    personPks: draft.items.isEmpty
        ? draft.newItemPersonPks
        : sharedPeople(draft.items),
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

  // The link that all items share, except those of transfers: the composite is then linked as a whole.
  String? get sharedMainKey {
    Set<String?> keys = {
      for (CompositeItemDraft item in draft.items)
        if (!item.isTransfer) item.mainKey
    };
    return keys.length == 1 ? keys.single : null;
  }

  // Opens the link picker for the whole composite, and gives the chosen link to every item without one of its own.
  Future<void> pickLink() async {
    String? shared = sharedMainKey;
    TransactionLinkType? type =
        draft.items.where((i) => !i.isTransfer).firstOrNull?.linkType;
    LinkPick? pick = await openLinkPicker(
      context,
      row: withLink(
          (savedMain ?? wholeOfDraft())
              .copyWith(amount: shownTotal, income: shownTotal > 0, dateCreated: draft.date),
          null,
          null),
      current: linkTargets[shared],
      currentType: shared == null ? null : type,
      severalItems: false,
    );
    if (pick == null || !mounted) return;
    setState(() {
      for (CompositeItemDraft item in draft.items) {
        if (item.isTransfer || item.mainKey != shared) continue;
        item.linkTo(pick.target, pick.type);
        if (pick.target case Transaction target) {
          linkTargets = {...linkTargets, target.transactionPk: target};
        }
      }
    });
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
        target: linkTargets[sharedMainKey],
        type: draft.items.where((i) => !i.isTransfer).firstOrNull?.linkType ??
            TransactionLinkType.refund,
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

  // Puts the selection of the note's rows on every item.
  void sharedLabelsChanged() {
    if (!mounted) return;
    setState(() {
      setSharedTags(noteLabels.selectedPks(LabelKind.tag));
      setSharedPeople(noteLabels.selectedPks(LabelKind.person));
    });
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
    noteLabels.showSelection(
      tagPks: draft.items.isEmpty
          ? draft.newItemTagPks
          : sharedTags(draft.items),
      personPks: draft.items.isEmpty
          ? draft.newItemPersonPks
          : sharedPeople(draft.items),
    );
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
    super.dispose();
  }

  TransactionWallet? get account =>
      Provider.of<AllWallets>(context, listen: false).indexedByPk[draft.walletPk];

  double get shownTotal => draft.keepTotal ? draft.total! : draft.itemsSum;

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
    if (entered == null) return;
    setState(() {
      bool income = draft.itemsSum > 0 || (draft.total ?? 0) > 0;
      draft.total = income ? entered!.abs() : -entered!.abs();
      draft.ownTotal = draft.total;
      applyKeepTotal(draft, null);
    });
  }

  // The total whose Not itemized amount went when Keep Total was turned off on this page. Turning it on
  // again brings both back.
  KeptTotal? totalBeforeOff;

  void setKeepTotal(bool on) {
    setState(() {
      if (on) {
        keepTotalOf(draft, before: totalBeforeOff);
        totalBeforeOff = null;
      } else {
        totalBeforeOff = stopKeepingTotal(draft);
      }
    });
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
    if (draft.categoryPk != null && !mains.containsKey(draft.categoryPk)) {
      draft.setRootCategory(null);
    }
    if (draft.restCategoryPk != null &&
        !mains.containsKey(draft.restCategoryPk)) {
      draft.restCategoryPk = null;
      draft.restSubCategoryPk = null;
    }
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
    bool isNewItem = index == null;
    // A new item starts in the receipt's category. It takes its kind from what the total lacks, or
    // else from the category.
    CategoryChoice? root = isNewItem ? draft.rootCategory : null;
    bool income = draft.notItemized > 0;
    if (root != null && draft.notItemized == 0) {
      TransactionCategory? category =
          await database.getCategoryInstanceOrNull(root.categoryPk);
      if (!mounted) return;
      income = category?.income == true;
    }
    CompositeItemDraft item = isNewItem
        ? CompositeItemDraft(
            amount: draft.notItemized != 0 ? draft.notItemized : 0,
            kind: income
                ? CompositeItemKind.income
                : CompositeItemKind.expense,
            categoryPk: root?.categoryPk,
            subCategoryPk: root?.subCategoryPk,
            tagPks: [...sharedTags(draft.items), ...draft.newItemTagPks],
            personPks: [
              ...sharedPeople(draft.items),
              ...draft.newItemPersonPks,
            ],
          )
        : draft.items[index];
    if (isNewItem) item.takeGoalAndBudgets(goalAndBudgetsOfNewItem(draft));
    CompositeItemSheetResult? result = await openCompositeItemSheet(
      context,
      item: item,
      draft: draft,
      isNew: isNewItem,
      canDelete: index != draft.notItemizedIndex,
    );
    if (!mounted) return;
    if (result == null) {
      // The closed sheet may have made a label that no item has.
      draft.unsavedLabels.dropUnheld();
      return;
    }
    int? rest;
    setState(() {
      if (result.deleted) {
        shareWithNewItems(draft);
        draft.items.removeAt(index!);
        applyKeepTotal(draft, null);
      } else if (isNewItem) {
        draft.items.add(result.item!);
        applyKeepTotal(draft, draft.items.length - 1);
      } else {
        draft.items[index] = result.item!;
        applyKeepTotal(draft, index);
      }
      rest = draft.restIndex;
    });
    showSharedLabels();
    if (draft.keepTotal && rest != null && !result.deleted) {
      openSnackbar(SnackbarMessage(
        title: "rest-amount".tr(args: [
          convertToMoney(Provider.of<AllWallets>(context, listen: false),
              draft.items[rest!].amount,
              currencyKey: currency)
        ]),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.receipt_long_outlined
            : Icons.receipt_long_rounded,
      ));
    }
  }

  void setSharedTags(List<String> tagPks) => setSharedTagsOf(draft, tagPks);

  void setSharedPeople(List<String> personPks) =>
      setSharedPeopleOf(draft, personPks);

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
        await widget.filesToAttach?.uploadTo(context, saved);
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

  // Uploads the receipt photos and adds their links to the note of the saved entry. Returns false when a
  // photo is missing because the upload failed or the user cancelled it.
  Future<bool> attachReceiptPhotos(CashcavalEntryRef? saved) async {
    if (receiptPhotos.isEmpty || saved == null || !mounted) return true;
    ReceiptPhotoUpload upload = ReceiptPhotoUpload(
      prepare: () => receiptAttachments(receiptPhotos, receiptOriginals,
          compress: compressReceiptPhotos),
      onUploaded: (link) => addLinkToEntryNote(database, saved, link),
    );
    return await uploadReceiptPhotosInPopup(context, upload);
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
      if (choice == TargetDeleteChoice.deleteAll) await deleteLinked(database, linked);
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
                    if (linkedRows.isEmpty && sharedMainKey == null)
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
              itemsCard(wallets, categories, mainCategoryPk),
              if (linkedRows.isNotEmpty && savedMain != null)
                LinkedCard(
                  target: savedMain!,
                  linked: linkedRows,
                  itemNames: {
                    for (CompositeItemDraft item in draft.items)
                      if (item.transactionPk != null) item.transactionPk!: item.name
                  },
                ),
              if (sharedMainKey != null) linkedToRow(),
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
                          text: (total < 0 ? "−" : total > 0 ? "+" : "") +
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

  Widget itemsCard(AllWallets wallets, Map<String, TransactionCategory> categories,
      String? mainCategoryPk) {
    int? rest = draft.restIndex;
    int categoryCount = draft.categoryPks.length;
    List<String> counts = [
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
    double notItemized = draft.notItemized;
    return Container(
      margin: const EdgeInsetsDirectional.symmetric(horizontal: 13),
      decoration: BoxDecoration(
        color: appStateSettings["materialYou"]
            ? Theme.of(context).colorScheme.secondaryContainer.withOpacity(0.5)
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
                        text: counts.join(" · "),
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
                  onChanged: setKeepTotal,
                ),
              ],
            ),
          ),
          SizedBox(height: 4),
          ReorderableListView(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            onReorder: (from, to) => setState(() {
              if (to > from) to--;
              draft.items.insert(to, draft.items.removeAt(from));
            }),
            children: [
              for (int i = 0; i < draft.items.length; i++)
                _EditorItemRow(
                  key: ValueKey("item-$i-${draft.items[i].transactionPk}"),
                  index: i,
                  item: draft.items[i],
                  unsavedTags: [
                    for (Label label in draft.unsavedLabels.of(LabelKind.tag))
                      if (noteLabels.isUnsaved(LabelKind.tag, label.pk)) label,
                  ],
                  category: categories[draft.items[i].categoryPk ??
                      balanceCorrectionCategoryPk],
                  mainCategoryPk: mainCategoryPk,
                  isRest: draft.keepTotal && rest == i,
                  account: account,
                  currency: currency,
                  decimals: decimals,
                  linkTarget: linkTargets[draft.items[i].mainKey],
                  back: allLinksOf(context)
                      .backByTarget[draft.items[i].transactionPk],
                  onTap: () => editItem(i),
                ),
            ],
          ),
          if (notItemized != 0)
            _NotItemizedRow(
              amount: notItemized,
              exceeds: draft.itemsExceedTotal,
              category: categories[draft.restCategory?.categoryPk],
              currency: currency,
              decimals: decimals,
              onTap: () async {
                MainAndSubcategory selected = await selectCategorySequence(
                  context,
                  selectedCategory: categories[draft.restCategory?.categoryPk],
                  setSelectedCategory: (_) {},
                  selectedSubCategory: null,
                  setSelectedSubCategory: (_) {},
                  skipIfSet: false,
                  selectedIncomeInitial: notItemized > 0,
                  hideCategoryFks: const [balanceCorrectionCategoryPk],
                );
                if (selected.main != null) {
                  setState(() {
                    draft.restCategoryPk = selected.main!.categoryPk;
                    draft.restSubCategoryPk = selected.sub?.categoryPk;
                  });
                }
              },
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
                  onTap: () => editItem(null),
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
                  onTap: scanReceipt,
                ),
              ],
            ),
          ),
          if (receiptPhotos.isNotEmpty)
            Padding(
              padding:
                  const EdgeInsetsDirectional.only(start: 15, end: 15, top: 8),
              child: TextFont(
                key: const ValueKey("receipt-photos-pending"),
                text: (receiptPhotos.length == 1
                        ? "receipt-photo-attaches-on-save"
                        : "receipt-photos-attach-on-save")
                    .tr(args: [receiptPhotos.length.toString()]),
                fontSize: 13,
                maxLines: 3,
                textColor: getColor(context, "textLight"),
              ),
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

// One item in the editor's Items card: drag handle, icon, name and meta line, and amount.
class _EditorItemRow extends StatelessWidget {
  const _EditorItemRow({
    required this.index,
    required this.item,
    required this.category,
    required this.mainCategoryPk,
    required this.isRest,
    required this.account,
    required this.currency,
    required this.decimals,
    required this.onTap,
    this.unsavedTags = const [],
    this.linkTarget,
    this.back,
    super.key,
  });
  final int index;
  // The transaction the item gives money back for.
  final Transaction? linkTarget;
  // The money that came back for the item, when rows are linked to it.
  final MoneyBack? back;
  final CompositeItemDraft item;
  // The tags made in the editor, which the list of all tags lacks until the composite is saved.
  final List<Label> unsavedTags;
  final TransactionCategory? category;
  final String? mainCategoryPk;
  final bool isRest;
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
      if (isRest)
        TransactionTag(
          color: Theme.of(context).colorScheme.tertiary,
          name: "rest".tr(),
        ),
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
      if (linkTarget != null)
        KeyedSubtree(
          key: const ValueKey("item-link-chip"),
          child: TransactionTag(
            color: getColor(context, "incomeAmount"),
            name: linkChipName(linkTarget!, item.name),
          ),
        ),
      if (back != null && back!.amount != 0)
        KeyedSubtree(
          key: const ValueKey("item-back-chip"),
          child: TransactionTag(
            color: getColor(context, "incomeAmount"),
            name: backChipName(wallets, back!, account),
          ),
        ),
      if (item.quantity != null && item.unitPrice != null)
        TransactionTag(
          color: Colors.grey,
          name: formatQuantity(item.quantity!, item.quantityUnit) +
              " × " +
              convertToMoney(wallets, item.unitPrice!,
                  currencyKey: currency,
                  addCurrencyName: false,
                  allDecimals: true),
        ),
      for (Tag tag in Provider.of<AllTags>(context)
          .list
          .where((t) => item.tagPks.contains(t.tagPk)))
        UserTagChip(tag: tag),
      for (Label label in unsavedTags)
        if (item.tagPks.contains(label.pk))
          UserTagChip(tag: (label as TagLabel).tag),
    ];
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
                  color: getColor(context, "textLight").withOpacity(0.5),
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
            SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(
                    text: title,
                    fontSize: 15,
                    maxLines: 1,
                    textColor: unnamed ? getColor(context, "textLight") : null,
                  ),
                  Padding(
                    padding: const EdgeInsetsDirectional.only(top: 2),
                    child: chips.isEmpty
                        ? const ChipLinePlaceholder()
                        : Wrap(runSpacing: 2, children: chips),
                  ),
                ],
              ),
            ),
            SizedBox(width: 8),
            TextFont(
              text: (item.amount == 0 ? "" : item.amount < 0 ? "−" : "+") +
                  convertToMoney(wallets, item.amount.abs(),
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
class _NotItemizedRow extends StatelessWidget {
  const _NotItemizedRow({
    required this.amount,
    required this.exceeds,
    required this.category,
    required this.currency,
    required this.decimals,
    required this.onTap,
  });
  final double amount;
  final bool exceeds;
  final TransactionCategory? category;
  final String? currency;
  final int decimals;
  final VoidCallback onTap;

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
                  : getColor(context, "textLight").withOpacity(0.4),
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
                        text: (category?.name ?? "select-category".tr()) +
                            " · " +
                            "tap-to-change".tr(),
                        fontSize: 12,
                        textColor: getColor(context, "textLight"),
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

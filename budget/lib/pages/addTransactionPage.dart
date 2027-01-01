import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/pages/editBudgetPage.dart';
import 'package:budget/pages/editObjectivesPage.dart';
import 'package:budget/struct/addTransactionPrompts.dart';
import 'package:budget/struct/logging.dart';
import 'package:budget/struct/unusualDate.dart';
import 'package:budget/widgets/unusualDatePopup.dart';
import 'package:budget/struct/attachedReceipts.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/sharedFiles/sharedFile.dart';
import 'package:budget/widgets/receiptScanFlow.dart' show prepareReceiptPhotos;
import 'package:budget/widgets/platformDecodedPhoto.dart';
import 'package:budget/pages/transferBalancePage.dart';
import 'package:budget/database/generatePreviewData.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/widgets/cashewAttachmentsAccess.dart';
import 'package:budget/struct/cashewAttachments.dart';
import 'package:budget/struct/localBackups.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/noteLabels.dart';
import 'package:budget/widgets/noteLabelWidgets.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addBudgetPage.dart';
import 'package:budget/pages/addCategoryPage.dart';
import 'package:budget/pages/addObjectivePage.dart';
import 'package:budget/pages/openTransaction.dart';
import 'package:budget/struct/compositeSelection.dart';
import 'package:budget/struct/compositeCategory.dart' show CategoryChoice;
import 'package:budget/struct/compositeTransactions.dart'
    show
        CompositeDraft,
        CompositeError,
        canSplit,
        entryRefOf,
        isScheduledType;
import 'package:budget/struct/transactionItems.dart';
import 'package:budget/widgets/transactionItems/deleteItemized.dart';
import 'package:budget/widgets/transactionItems/pageItems.dart';
import 'package:budget/widgets/transactionItems/pagePayers.dart';
import 'package:budget/widgets/transactionItems/transactionMenu.dart';
import 'package:budget/struct/linkedEdits.dart' show EditedMain, LinkedEditError, linkedKeyOf;
import 'package:budget/struct/linkedFollow.dart' show watchOtherSide;
// Cashcaval: Add on a bank row (EA-26) and the chip of linked bank rows (EA-30).
import 'package:budget/pages/external/addFromExternal.dart';
import 'package:budget/widgets/renameRulePrompt.dart'
    show offerRenameRuleForTransaction;
import 'package:budget/pages/external/externalTransactionsPage.dart' show externalTransactionName;
import 'package:budget/widgets/externalTransactionChip.dart';
import 'package:budget/pages/editAssociatedTitlesPage.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/pages/settingsPage.dart';
import 'package:budget/pages/sharedFiles/filesToAttach.dart';
import 'package:budget/pages/transactionsListPage.dart';
import 'package:budget/pages/editCategoriesPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/navBarIconsData.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/repeatDay.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:budget/struct/uploadAttachment.dart';
import 'package:budget/pages/external/externalAccountCards.dart'
    show externalSecondaryText;
import 'package:budget/pages/storage/storageChoices.dart'
    show ensureStorageForFiles;
import 'package:budget/struct/driveFolders.dart' show DriveFiles;
import 'package:budget/struct/files/fileReader.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/files/knownFiles.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/widgets/openAttachment.dart';
import 'package:budget/widgets/addAttachmentSheet.dart';
import 'package:budget/widgets/accountPicker.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:flutter/scheduler.dart';
import 'package:budget/widgets/bottomButtonBar.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/categoryHeading.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/linkedEdits/linkedPage.dart';
import 'package:budget/widgets/linkedEdits/pageLinks.dart';
import 'package:budget/widgets/pageBankLinks.dart';
import 'package:budget/widgets/linkPickerSheet.dart';
import 'package:budget/widgets/transactionLinksSection.dart';
import 'package:budget/struct/external/decisions.dart'
    show ExternalDraft, draftFromExternal, keepAutomaticLinks, paymentTimeOf, totalOfRows;
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/struct/ai/categoryQuestion.dart';
import 'package:budget/struct/ai/categorySuggester.dart';
import 'package:budget/struct/ai/suggestsCategory.dart';
import 'package:budget/widgets/categorySuggestion.dart';
import 'package:budget/struct/depositWords.dart';
import 'package:budget/struct/depositsCategory.dart';
import 'package:budget/widgets/incomeExpenseTabSelector.dart';
import 'package:budget/widgets/navigationSidebar.dart';
import 'package:budget/widgets/selectedTransactionsAppBar.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/sliverStickyLabelDivider.dart';
import 'package:budget/widgets/timeDigits.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/repeatBlock.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/selectCategory.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/browsableChips.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/saveBottomButton.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTypeButton.dart';
import 'package:budget/widgets/transactionEntry/transactionLabel.dart';
import 'package:budget/widgets/util/savesOnce.dart';
import 'package:budget/widgets/util/contextMenu.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:budget/widgets/viewAllTransactionsButton.dart';
import 'package:drift/drift.dart' hide Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'dart:async';
import 'package:budget/colors.dart';
import 'package:flutter/services.dart' hide TextInput;
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:budget/widgets/util/showTimePicker.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:budget/widgets/transactionExchangeRate.dart';
import 'package:budget/widgets/paymentRateSheet.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadMissingRatesOn;
import 'package:budget/struct/settingsTables.dart' show dayOf;
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/iconButtonScaled.dart';
import 'package:budget/struct/linkHighlighter.dart';
import 'package:budget/widgets/listItem.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:budget/struct/storage/errorForLog.dart';

//TODO
//only show the tags that correspond to selected category
//put recent used tags at the top? when no category selected

dynamic transactionTypeDisplayToEnum = {
  "Default": null,
  "Upcoming": TransactionSpecialType.upcoming,
  "Subscription": TransactionSpecialType.subscription,
  "Repetitive": TransactionSpecialType.repetitive,
  "Borrowed": TransactionSpecialType.debt,
  "Lent": TransactionSpecialType.credit,
  null: "Default",
  TransactionSpecialType.upcoming: "Upcoming",
  TransactionSpecialType.subscription: "Subscription",
  TransactionSpecialType.repetitive: "Repetitive",
  TransactionSpecialType.debt: "Borrowed",
  TransactionSpecialType.credit: "Lent",
};

class AddTransactionPage extends StatefulWidget {
  AddTransactionPage({
    Key? key,
    this.transaction,
    this.selectedBudget,
    this.selectedType,
    this.selectedObjective,
    this.selectedIncome,
    this.useCategorySelectedIncome = false,
    this.selectedAmount,
    this.selectedOriginalCurrency,
    this.selectedAccountAmount,
    this.selectedTitle,
    this.selectedCategory,
    this.selectedSubCategory,
    this.selectedWallet,
    this.selectedDate,
    this.dateFromLink = false,
    this.selectedNotes,
    this.startInitialAddTransactionSequence = true,
    this.templateTransaction,
    this.linkTarget,
    this.linkType = TransactionLinkType.refund,
    this.linkedPage,
    this.openedFrom,
    this.fromExternalTransaction,
    this.sharedFiles = const [],
    this.startWithItems,
    required this.routesToPopAfterDelete,
  }) : super(key: key);

  // Cashcaval: the add page on a bank row (EA-26), prefilled from the row's draft and dated on its event
  // day.
  factory AddTransactionPage.fromExternal(ExternalAddSource source,
          {StartWithItems? startWithItems}) =>
      AddTransactionPage(
        startWithItems: startWithItems,
        templateTransaction: source.template,
        selectedDate: source.draft.date,
        fromExternalTransaction: source,
        routesToPopAfterDelete: RoutesToPopAfterDelete.None,
      );

  //When a transaction is passed in, we are editing that transaction
  final Transaction? transaction;
  final Budget? selectedBudget;
  final TransactionSpecialType? selectedType;
  final Objective? selectedObjective;
  final RoutesToPopAfterDelete routesToPopAfterDelete;
  final bool? selectedIncome;
  final bool useCategorySelectedIncome;
  final double? selectedAmount;
  // Cashcaval: the currency of selectedAmount when it isn't the account's, and what the account was charged, when that
  // is known.
  final String? selectedOriginalCurrency;
  final double? selectedAccountAmount;
  final String? selectedTitle;
  final TransactionCategory? selectedCategory;
  final TransactionCategory? selectedSubCategory;
  final TransactionWallet? selectedWallet;
  final DateTime? selectedDate;
  // Cashcaval: whether selectedDate comes from an app link. Saving then asks about a day that stands out,
  // unless the user sets the date on the page.
  final bool dateFromLink;
  final String? selectedNotes;
  final bool startInitialAddTransactionSequence;
  // A transaction to copy. The page fills its fields from it but saves a new
  // transaction dated now, without the initial prompts or the Transfer tab.
  final Transaction? templateTransaction;
  // A new transaction's link: the transaction it gives money back for, as Add Refund opens it.
  final Transaction? linkTarget;
  final TransactionLinkType linkType;
  // Cashcaval: set for a fee or money that comes back which was opened from its main transaction.
  final LinkedPage? linkedPage;
  // Cashcaval: the key of the transaction whose page opened this one and is under it.
  final String? openedFrom;
  // Cashcaval: the bank row a new transaction is added from (EA-26). The page shows its banner, keeps the
  // linked account, and records the decision `created` on save.
  final ExternalAddSource? fromExternalTransaction;
  // Cashcaval: files that another app shared for a new transaction. They are uploaded after it is saved.
  final List<SharedFile> sharedFiles;
  // Cashcaval: opens the page with the box of the items, or with a receipt scan that fills it.
  final StartWithItems? startWithItems;

  @override
  _AddTransactionPageState createState() => _AddTransactionPageState();
}

// Takes back the writes of a transaction whose amount can't be saved.
class _AmountNotSaved implements Exception {
  const _AmountNotSaved();
}

// What the fields have that a bank transaction can fill.
typedef _BankFields = ({
  (double?, TransactionCurrency?) amount,
  bool income,
  DateTime date,
  String title,
  (TransactionCategory?, TransactionCategory?) category,
});

class _AddTransactionPageState extends State<AddTransactionPage>
    with SingleTickerProviderStateMixin, SavesOnce, PageItems, SuggestsCategory, PageLinks, PageBankLinks, PagePayers {
  TransactionCategory? selectedCategory;
  TransactionCategory? selectedSubCategory;
  double? selectedAmount;
  String? selectedAmountCalculation;
  // Cashcaval: whether the amount is still the one that Add Refund fills in, what is open of the purchase.
  late bool amountIsSuggested =
      widget.linkTarget != null && (widget.templateTransaction?.amount ?? 0) != 0;
  String? selectedTitle;
  // The tags and people of the transaction and the words of the note that name them. Saving waits
  // until the saved ones are loaded, so it never drops them by mistake.
  late NoteLabels noteLabels;
  TransactionSpecialType? selectedType = null;
  DateTime selectedDate = DateTime.now();
  // Cashcaval: whether the date is still the one from an app link.
  late bool dateFromLink = widget.dateFromLink;
  @override
  bool dateChosen = false;
  // Cashcaval: the shared files that the save uploads.
  late final FilesToAttach filesToAttach = FilesToAttach(widget.sharedFiles);
  DateTime? selectedEndDate = null;
  int selectedPeriodLength = 1;
  BudgetReoccurence selectedRecurrenceEnum = BudgetReoccurence.monthly;
  // The day of the month that the repeat falls on when selectedDate alone doesn't show it, such as the
  // last day of the month.
  int? selectedRepeatDay;
  bool selectedIncome = false;
  bool initiallySettingSelectedIncome = false;
  String? selectedPayer;
  String? selectedObjectivePk;
  String? selectedObjectiveLoanPk;
  String? selectedBudgetPk;
  Budget? selectedBudget;
  bool selectedPaid = true;
  bool selectedBudgetIsShared = false;
  String selectedWalletPk = appStateSettings["selectedWalletPk"];
  // The transaction's fixed exchange rate, saved with it: 1 unit of the account's currency equals
  // selectedExchangeRate units of selectedExchangeRateCurrency.
  double? selectedExchangeRate;
  String? selectedExchangeRateCurrency;
  FixedRateOrigin? selectedExchangeRateOrigin;
  // Cashcaval: the two amounts of a payment in another currency, unsigned like selectedAmount, which is then the
  // original amount. Null for a payment in the account's currency.
  TransactionCurrency? selectedCurrency;
  // The day whose rate selectedCurrency was worked out at.
  String? selectedCurrencyDay;
  // Only the button that closes the keyboard needs this. A notifier keeps the
  // page from rebuilding right as the keyboard starts to open.
  final ValueNotifier<bool> notesInputFocused = ValueNotifier(false);
  bool showMoreOptions = false;
  List<String> selectedExcludedBudgetPks = [];
  // The transaction this one gives money back for. The key is set at once; the row loads after.
  String? selectedLinkTargetPk;
  Transaction? selectedLinkTarget;
  TransactionLinkType selectedLinkType = TransactionLinkType.refund;
  // Whether the user made the transaction a fee or a refund and hasn't chosen yet what it is for.
  bool lacksMain = false;
  // What it was for before the user picked another type. The type Fee or Refund brings it back.
  (Transaction, TransactionLinkType)? _mainBefore;
  // The sign of a fee or a refund that Lent or Borrowed took the place of. Those two have a sign of their own, and any
  // other type brings this one back.
  bool? _incomeBeforeLoan;
  // The other side of a transfer, with what is linked to it.
  (Transaction, List<Transaction>)? otherSide;
  StreamSubscription<(Transaction, List<Transaction>)?>? otherSideSubscription;
  // The other side before and after "Update Both".
  (Transaction, Transaction)? otherSideChange;
  late bool isAddedToLoanObjective =
      widget.selectedObjective?.type == ObjectiveType.loan ||
          widget.transaction?.objectiveLoanFk != null ||
          widget.templateTransaction?.objectiveLoanFk != null;
  // bool isSettingUpBalanceTransfer = false;

  String? textAddTransaction = "add-transaction".tr();

  // A repeat count entered by the user. It sets selectedEndDate and is not
  // saved; a reopened transaction derives its count from the end date.
  int? selectedRepeatCount;

  // Recomputes the end date from an entered repeat count after the start date
  // or the period changes, so the entered count stays the same.
  void refreshRepeatEndFromCount() {
    if (selectedRepeatCount == null) return;
    selectedEndDate = repeatEndForCount(
          dateCreated: selectedDate,
          reoccurrence: selectedRecurrenceEnum,
          periodLength: selectedPeriodLength,
          count: selectedRepeatCount!,
          repeatDay: selectedRepeatDay,
        ) ??
        selectedEndDate;
  }

  void clearSelectedCategory() {
    setState(() {
      selectedCategory = null;
      selectedSubCategory = null;
    });
  }

  @override
  bool get canSuggestCategory =>
      widget.transaction == null &&
      (widget.templateTransaction == null ||
          widget.fromExternalTransaction != null) &&
      !hasItems &&
      !isAddedToLoanObjective &&
      selectedObjectiveLoanPk == null &&
      selectedLinkTargetPk == null &&
      !lacksMain &&
      selectedType != TransactionSpecialType.credit &&
      selectedType != TransactionSpecialType.debt;

  @override
  CategoryAsk get categoryAsk => CategoryAsk(
        title: selectedTitle ?? "",
        amount: selectedAmount,
        currency: selectedCurrency?.originalCurrency ??
            getSelectedWallet(listen: false)?.currency,
        // A new transaction is an expense until the user says so, which is no choice yet.
        income: selectedIncome ||
                initiallySettingSelectedIncome ||
                widget.fromExternalTransaction != null
            ? selectedIncome
            : null,
      );

  @override
  TransactionCategory? get suggestedOver => selectedCategory;

  @override
  void showSuggestedCategory(CategoryOption option) {
    setSelectedCategory(option.main,
        setIncome: !initiallySettingSelectedIncome &&
            widget.fromExternalTransaction == null);
    setSelectedSubCategory(option.sub);
  }

  // The picked category, for the grid. A suggested one isn't picked.
  TransactionCategory? get pickedCategory =>
      shownSuggestion == null ? selectedCategory : null;
  TransactionCategory? get pickedSubCategory =>
      shownSuggestion == null ? selectedSubCategory : null;

  // Whether the line under the amount names the category. It shows another amount for an account in another currency.
  bool headerNamesCategory(BuildContext context) =>
      selectedCurrency == null &&
      (Provider.of<AllWallets>(context).activeWith(selectedWalletPk).length <=
              1 ||
          selectedWalletPk == appStateSettings["selectedWalletPk"] ||
          getSelectedWallet(listen: true)?.currency ==
              Provider.of<AllWallets>(context)
                  .indexedByPk[appStateSettings["selectedWalletPk"]]
                  ?.currency);

  void setSelectedCategory(TransactionCategory category,
      {bool setIncome = true}) {
    categoryWasSet();
    if (isAddedToLoanObjective == false &&
        setIncome &&
        !signLocked &&
        // The category of a transaction with items is a label, and its items have the direction.
        !hasItems &&
        category.categoryPk != "0" &&
        selectedType != TransactionSpecialType.credit &&
        selectedType != TransactionSpecialType.debt) {
      setSelectedIncome(category.income);
    }
    setState(() {
      if (selectedCategory != category) selectedSubCategory = null;
      selectedCategory = category;
      receiptCategoryPk = null;
      loadingCategory = null;
    });
    return;
  }

  void setSelectedSubCategory(TransactionCategory? category, {toggle = false}) {
    categoryWasSet();
    setState(() {
      if (category == null) {
        selectedSubCategory = null;
      } else if (selectedSubCategory?.categoryPk == category.categoryPk &&
          toggle) {
        selectedSubCategory = null;
      } else {
        selectedSubCategory = category;
      }
    });
    return;
  }

  void setSelectedAmount(double amount, String amountCalculation) {
    if (amount == double.infinity ||
        amount == double.negativeInfinity ||
        amount.isNaN) {
      return;
    }
    if (amount == selectedAmount) {
      selectedAmountCalculation = amountCalculation;
    } else if (items != null) {
      items!.setTotal(amount);
    } else {
      setState(() {
        selectedAmount = amount;
        selectedAmountCalculation = amountCalculation;
        selectedCurrency = selectedCurrency?.withOriginalAmount(amount.abs());
      });
    }
    return;
  }

  // Cashcaval: takes the amount as one in `currency`, or in the account's currency when it is null.
  void setSelectedOriginalCurrency(String? currency) {
    TransactionWallet? account = getSelectedWallet(listen: false);
    if (currency == null || currency == account?.currency) {
      setState(() {
        selectedCurrency = null;
        // The choice of the user, which a linked bank transaction that names the other currency then leaves alone.
        if (widget.transaction?.originalAmount != null) {
          selectedExchangeRate = null;
          selectedExchangeRateCurrency = null;
          selectedExchangeRateOrigin = FixedRateOrigin.user;
        }
      });
      return;
    }
    double rate = accountRateOn(selectedDate,
            currency: currency, accountCurrency: account?.currency ?? "") ??
        0;
    setState(() {
      selectedCurrency = selectedCurrency?.withCurrency(currency, rate) ??
          TransactionCurrency.atRate(
            originalAmount: (selectedAmount ?? 0).abs(),
            originalCurrency: currency,
            rate: rate,
            decimals: account?.decimals ?? 2,
          );
      selectedCurrencyDay = dayOf(selectedDate);
      // The rate that was fixed for the account's amount says nothing about the original one.
      selectedExchangeRate = null;
      selectedExchangeRateCurrency = null;
      selectedExchangeRateOrigin = null;
    });
    fetchRateOfPayment();
  }

  // Cashcaval: brings a payment at the rate of its day to the day of the selected date. An amount that the user typed
  // or the bank reported stays, and so does one of a day that didn't change.
  void followDateWithCurrency() {
    TransactionCurrency? currency = selectedCurrency;
    String day = dayOf(selectedDate);
    if (currency == null || day == selectedCurrencyDay) return;
    selectedCurrencyDay = day;
    double? rate = accountRateOn(selectedDate,
        currency: currency.originalCurrency,
        accountCurrency: getSelectedWallet(listen: false)?.currency ?? "");
    if (rate != null) selectedCurrency = currency.onDayWithRate(rate);
    fetchRateOfPayment();
  }

  // Cashcaval: downloads the rate of the payment's day when it isn't cached, as for a currency that no account uses,
  // and works the estimate out again with it.
  Future<void> fetchRateOfPayment() async {
    String? currency = selectedCurrency?.originalCurrency;
    String? accountCurrency = getSelectedWallet(listen: false)?.currency;
    String day = dayOf(selectedDate);
    if (currency == null || accountCurrency == null) return;
    if (!await loadMissingRatesOn(database, selectedDate, {currency, accountCurrency})) return;
    if (!mounted || dayOf(selectedDate) != day || selectedCurrency?.originalCurrency != currency) return;
    double? rate =
        accountRateOn(selectedDate, currency: currency, accountCurrency: accountCurrency);
    if (rate != null) setState(() => selectedCurrency = selectedCurrency!.onDayWithRate(rate));
  }

  void setSelectedTitle(String title, {bool setInput = true}) {
    if (setInput) setTextInput(_titleInputController, title);
    selectedTitle = title.trim();
    titleChanged();
    return;
  }

  void setSelectedTitleController(String title, {bool setInput = true}) {
    if (setInput) setTextInput(_titleInputController, title);
    selectedTitle = title;
    titleChanged();
    return;
  }

  void setSelectedNoteController(String note, {bool setInput = true}) {
    if (setInput) setTextInput(_noteInputController, note);
    return;
  }

  void setSelectedType(String type) {
    setState(() {
      selectedType = transactionTypeDisplayToEnum[type];
      if (selectedType == TransactionSpecialType.credit) {
        selectedIncome = false;
      } else if (selectedType == TransactionSpecialType.debt) {
        selectedIncome = true;
      }

      if (widget.transaction != null &&
          selectedType == null &&
          widget.transaction?.type == null &&
          widget.transaction?.paid == false) {
        selectedPaid = false;
      } else if (widget.transaction != null && selectedType != null) {
        selectedPaid = widget.transaction!.paid;
      } else if (selectedType == null) {
        selectedPaid = true;
      } else {
        selectedPaid = false;
      }

      if ((widget.transaction?.type != TransactionSpecialType.credit &&
              selectedType == TransactionSpecialType.credit) ||
          (widget.transaction?.type != TransactionSpecialType.debt &&
              selectedType == TransactionSpecialType.debt)) {
        selectedPaid = true;
      }
      if ((widget.transaction?.type != TransactionSpecialType.subscription &&
              selectedType == TransactionSpecialType.subscription) ||
          (widget.transaction?.type != TransactionSpecialType.repetitive &&
              selectedType == TransactionSpecialType.repetitive) ||
          (widget.transaction?.type != TransactionSpecialType.upcoming &&
              selectedType == TransactionSpecialType.upcoming)) {
        selectedPaid = false;
      }
    });
    return;
  }

  void setSelectedPayer(String payer) {
    setState(() {
      selectedPayer = payer;
    });
    return;
  }

  void setSelectedBudgetPk(Budget? selectedBudgetPassed,
      {bool isSharedBudget = false}) {
    setState(() {
      selectedBudgetPk =
          selectedBudgetPassed == null ? null : selectedBudgetPassed.budgetPk;
      selectedBudget = selectedBudgetPassed;
      selectedBudgetIsShared = isSharedBudget;
      if (selectedBudgetPk != null && selectedPayer == null)
        selectedPayer = appStateSettings["currentUserEmail"] ?? "";
      if (isSharedBudget == false || selectedBudgetPassed?.sharedKey == null) {
        selectedPayer = null;
      }
    });
    items?.setBudget(selectedBudgetPk);
    return;
  }

  void setSelectedExcludedBudgetPks(List<String>? budgetPks) {
    setState(() {
      selectedExcludedBudgetPks = budgetPks ?? [];
    });
    items?.setExcludedBudgets(selectedExcludedBudgetPks);
    return;
  }

  void setSelectedObjectivePk(String? selectedObjectivePkPassed) {
    setState(() {
      selectedObjectivePk = selectedObjectivePkPassed;
      setSelectedLoanObjectivePk(null);
    });
    items?.setGoal(selectedObjectivePk);
    return;
  }

  void setSelectedLoanObjectivePk(String? selectedLoanObjectivePkPassed) {
    setState(() {
      _incomeBeforeLoan = null;
      selectedObjectiveLoanPk = selectedLoanObjectivePkPassed;
      if (selectedLoanObjectivePkPassed == null) {
        isAddedToLoanObjective = false;
      } else {
        isAddedToLoanObjective = true;
        selectedObjectivePk = null;
        if (selectedType == TransactionSpecialType.credit ||
            selectedType == TransactionSpecialType.debt)
          setSelectedType("Default");
      }
    });
    return;
  }

  TransactionWallet? getSelectedWallet({required bool listen}) {
    return Provider.of<AllWallets>(context, listen: listen)
        .indexedByPk[selectedWalletPk];
  }

  void setSelectedIncome(bool value, {bool initiallySetting = false}) {
    if (items != null) {
      if (value != selectedIncome) items!.turnAround();
      return;
    }
    setState(() {
      selectedIncome = value;
      initiallySettingSelectedIncome = initiallySetting;

      // Flip credit/debt selection if income/expense changed
      if (selectedType == TransactionSpecialType.credit &&
          selectedIncome == true) {
        setSelectedType("Borrowed");
      } else if (selectedType == TransactionSpecialType.debt &&
          selectedIncome == false) {
        setSelectedType("Lent");
      }
    });
  }

  void setSelectedWalletPk(String selectedWalletPkPassed) {
    // Cashcaval: a transaction added from a bank row stays in the linked account.
    if (widget.fromExternalTransaction != null) return;
    AllWallets allWallets = Provider.of<AllWallets>(context, listen: false);
    bool currencyChanged =
        allWallets.indexedByPk[selectedWalletPkPassed]?.currency !=
            allWallets.indexedByPk[selectedWalletPk]?.currency;
    setState(() {
      selectedWalletPk = selectedWalletPkPassed;
      TransactionCurrency? currency = selectedCurrency;
      TransactionWallet? account = allWallets.indexedByPk[selectedWalletPkPassed];
      if (currency != null && currencyChanged) {
        // An account in the original currency pays that amount, and another one at the rate of the day.
        selectedCurrency = currency.originalCurrency == account?.currency
            ? null
            : TransactionCurrency.atRate(
                originalAmount: currency.originalAmount,
                originalCurrency: currency.originalCurrency,
                rate: accountRateOn(selectedDate,
                        currency: currency.originalCurrency,
                        accountCurrency: account?.currency ?? "") ??
                    0,
                decimals: account?.decimals ?? 2,
              );
        selectedCurrencyDay = dayOf(selectedDate);
      }
      // A fixed rate is per unit of the account's currency, so another currency drops it.
      if (currencyChanged) {
        selectedExchangeRate = null;
        selectedExchangeRateCurrency = null;
        selectedExchangeRateOrigin = null;
      }
    });
  }

  void setSelectedExchangeRate(FixedRateChoice choice) {
    setState(() {
      selectedExchangeRate = choice.rate;
      selectedExchangeRateCurrency = choice.currency;
      selectedExchangeRateOrigin = choice.origin;
    });
  }

  Future<Transaction> addDefaultMissingValues(Transaction transaction) async {
    // A budget that excludes the transaction passes it on as unpaid, so the saved value is read again.
    bool savedPaid = transaction.paid;
    try {
      if ((widget.transaction?.budgetFksExclude?.length ?? 0) > 0) {
        savedPaid = (await database
                .getTransactionFromPk(widget.transaction!.transactionPk))
            .paid;
      }
    } catch (e) {}

    transaction = transaction.copyWith(
      reoccurrence:
          Value(transaction.reoccurrence ?? BudgetReoccurence.monthly),
      periodLength: Value(transaction.periodLength ?? 1),
      paid: savedPaid,
    );
    return transaction.copyWith(repeatDay: Value(repeatDayOf(transaction)));
  }

  Future<bool> addTransaction() async {
    bool? result = await saveOnce(() async {
      noteLabels.finishWord();
      bool added = await addTransactionLocked();
      if (added) suggestedCategorySaved(selectedCategory, selectedSubCategory);
      //Wait for the UI frame to finish updating to allow smooth animation afterwards
      await SchedulerBinding.instance.endOfFrame;
      return added;
    });
    if (result == null) return false;
    savingHapticFeedback();
    return result;
  }

  // Cashcaval: asks about a day that stands out when it came from an app link. Returns whether to save.
  Future<bool> confirmLinkDate() async {
    if (!dateFromLink || !dateStandsOut(selectedDate)) return true;
    UnusualDateAnswer answer = await confirmUnusualDate(context, selectedDate);
    if (!mounted) return false;
    if (answer.save || answer.picked != null) {
      setState(() {
        dateFromLink = false;
        selectedDate = answer.picked ?? selectedDate;
        refreshRepeatEndFromCount();
      });
    }
    return answer.save;
  }

  // Cashcaval: whether the date button marks a day. A payment that is scheduled has its day in the future.
  bool dateStandsOut(DateTime date) {
    UnusualDate? unusual = unusualDate(date);
    bool scheduled = [
      TransactionSpecialType.upcoming,
      TransactionSpecialType.subscription,
      TransactionSpecialType.repetitive,
    ].contains(selectedType);
    return unusual == UnusualDate.past ||
        (unusual == UnusualDate.future && !scheduled);
  }

  // What the account of the page pays in another currency: its part of the price when others pay too.
  TransactionCurrency? get paidInCurrency =>
      hasPayers ? selectedCurrency?.scaledTo(items!.paidByMain.abs()) : selectedCurrency;
  void setPaidInCurrency(TransactionCurrency paid) =>
      selectedCurrency = hasPayers ? paid.scaledTo(selectedAmount ?? 0) : paid;

  // Cashcaval: asks for the rate, or for what the account was charged, when no rate is known. Returns whether the
  // payment has both amounts.
  Future<bool> askForMissingRate() async {
    if (selectedCurrency?.needsRate != true) return true;
    TransactionCurrency? answered = await openPaymentRateSheet(
      context,
      currency: paidInCurrency!,
      accountCurrency: getSelectedWallet(listen: false)?.currency ?? "",
      date: selectedDate,
      income: selectedIncome,
      payer: hasPayers ? getSelectedWallet(listen: false) : null,
    );
    if (answered == null || !mounted) return false;
    setState(() => setPaidInCurrency(answered));
    return !answered.needsRate;
  }

  Future<bool> addTransactionLocked() async {
    // The button that saves asks for it, but Pay and Duplicate save too.
    if (isFeeOrRefund && selectedLinkTargetPk == null) {
      openSnackbar(SnackbarMessage(
        title: "choose-main-transaction".tr(),
        icon: linkTypeIcon(shownLinkType),
      ));
      return false;
    }
    if (!await confirmLinkDate()) return false;
    if (!await askForMissingRate()) return false;
    if (appStateSettings["canShowTransactionActionButtonTip"] == true &&
        selectedType != null) {
      await openBottomSheet(
        context,
        fullSnap: true,
        PopupFramework(
          title: "transaction-type".tr(),
          child: Column(
            children: [
              SelectTransactionTypePopup(
                setTransactionType: (type) {},
                selectedTransactionType: null,
                onlyShowOneTransactionType: selectedType,
              ),
              Padding(
                padding: const EdgeInsetsDirectional.only(top: 12),
                child: Row(
                  children: [
                    Flexible(
                      child: Button(
                        color: Theme.of(context).colorScheme.tertiaryContainer,
                        textColor:
                            Theme.of(context).colorScheme.onTertiaryContainer,
                        label: "do-not-show-again".tr(),
                        onTap: () {
                          updateSettings(
                              "canShowTransactionActionButtonTip", false,
                              updateGlobalState: false);
                          popRoute(context);
                        },
                        expandedLayout: true,
                      ),
                    ),
                    SizedBox(width: 10),
                    Flexible(
                      child: Button(
                        label: "ok".tr(),
                        onTap: () {
                          popRoute(context);
                        },
                        expandedLayout: true,
                      ),
                    ),
                  ],
                ),
              )
            ],
          ),
        ),
      );
    }
    try {
      print("Added transaction");
      Transaction createdTransaction = await createTransaction();
      Transaction? otherSideToUpdate;

      if (widget.transaction != null && !isItemized) {
        // Only ask if changes were made that will affect other balance correction
        // set in the logic of updateCloselyRelatedBalanceTransfer

        // If these fields are touched they will not trigger the popup
        if ((await addDefaultMissingValues(widget.transaction!)).copyWith(
              dateTimeModified: Value(null),
              walletFk: "",
              name: "",
              note: "",
              income: false,
              amount: widget.transaction!.amount.abs(),
              objectiveFk: Value(null),
              objectiveLoanFk: Value(null),
            ) !=
            createdTransaction.copyWith(
              dateTimeModified: Value(null),
              walletFk: "",
              name: "",
              note: "",
              income: false,
              amount: createdTransaction.amount.abs(),
              objectiveFk: Value(null),
              objectiveLoanFk: Value(null),
            )) {
          Transaction? closelyRelatedTransferCorrectionTransaction =
              await database.getCloselyRelatedBalanceCorrectionTransaction(
                  widget.transaction!);

          if (closelyRelatedTransferCorrectionTransaction != null) {
            await openPopup(
              context,
              title: "update-both-transfers-question".tr(),
              description: "update-both-transfers-question-description".tr(),
              descriptionWidget: IgnorePointer(
                child: Column(
                  children: [
                    HorizontalBreak(
                        padding:
                            EdgeInsetsDirectional.only(top: 15, bottom: 10)),
                    TransactionEntry(
                      useHorizontalPaddingConstrained: false,
                      openPage: Container(),
                      transaction: createTransaction(),
                      containerColor: Theme.of(context)
                          .colorScheme
                          .secondaryContainer
                          .withOpacity(0.4),
                      customPadding: EdgeInsetsDirectional.zero,
                    ),
                    SizedBox(height: 5),
                    TransactionEntry(
                      useHorizontalPaddingConstrained: false,
                      openPage: Container(),
                      transaction: closelyRelatedTransferCorrectionTransaction,
                      containerColor: Colors.transparent,
                      customPadding: EdgeInsetsDirectional.zero,
                    ),
                  ],
                ),
              ),
              onCancel: () {
                popRoute(context);
              },
              onCancelLabel: "only-current".tr(),
              onSubmit: () {
                otherSideToUpdate = closelyRelatedTransferCorrectionTransaction;
                popRoute(context);
              },
              onSubmitLabel: "update-both".tr(),
            );
          }
        }
      }

      final Transaction? transactionJustAdded =
          await writeInOneStep(createdTransaction, otherSide: otherSideToUpdate);

      if (transactionJustAdded != null) {
        lastSaved = transactionJustAdded;
        await afterTargetSaved(transactionJustAdded);
        widget.startWithItems?.receipt?.onSaved();
        bool photosAttached =
            await attachReceipt(entryRefOf(transactionJustAdded));
        // Cashcaval: what follows the save of the fees and refunds that this page held.
        if (!await afterLinkedSaved()) photosAttached = false;
        if (widget.transaction == null) {
          offerLinkSuggestion(transactionJustAdded);
          // Cashcaval: names the day of a transaction that the lists of today don't show.
          // A scan can start outside the lists, and its photos can fail to attach.
          if (widget.fromExternalTransaction != null &&
              widget.startWithItems != null) {
            // The review queue says it.
          } else if (receiptScanned ||
              transactionJustAdded.dateCreated.justDay() !=
                  DateTime.now().justDay()) {
            showAddedSnackbar(transactionJustAdded.dateCreated,
                description:
                    photosAttached ? null : "receipt-photo-not-attached".tr());
          }
        } else if (!photosAttached) {
          openSnackbar(SnackbarMessage(
            title: "receipt-photo-not-attached".tr(),
            icon: appStateSettings["outlinedIcons"]
                ? Icons.warning_amber_outlined
                : Icons.warning_amber_rounded,
          ));
        }
        // Cashcaval: finishes the links to the bank transactions that the user chose before this save.
        await afterBankRowsLinked(transactionJustAdded);
        // Cashcaval: records the bank row's decision and offers a rename rule (EA-26, RR-02).
        if (widget.transaction == null &&
            widget.fromExternalTransaction != null &&
            mounted) {
          await afterAddFromExternal(
              context, widget.fromExternalTransaction!, transactionJustAdded);
        }
        // Cashcaval: a new title on a transaction linked to a bank row offers a rename rule (RR-03).
        if (widget.transaction != null &&
            widget.transaction!.name.trim() != transactionJustAdded.name.trim()) {
          offerRenameRuleForTransaction(
            context,
            entry: entryRefOf(transactionJustAdded),
            oldTitle: widget.transaction!.name,
            newTitle: transactionJustAdded.name,
            oldCategoryPk: widget.transaction!.categoryFk,
            oldSubCategoryPk: widget.transaction!.subCategoryFk,
            categoryPk: transactionJustAdded.categoryFk,
            subCategoryPk: transactionJustAdded.subCategoryFk,
          );
        }

        // Do the flash animation only if the date was changed
        if (transactionJustAdded.dateCreated !=
            widget.transaction?.dateCreated) {
          flashTransaction(transactionJustAdded.transactionPk);

          // If a new transaction with an added date of 5 minutes of less before, flash only a bit
          if (widget.transaction == null &&
              transactionJustAdded.dateCreated.isAfter(
                DateTime.now().subtract(
                  Duration(minutes: 5),
                ),
              )) {
            flashTransaction(transactionJustAdded.transactionPk, flashCount: 2);
          } else {
            flashTransaction(transactionJustAdded.transactionPk);
          }
        }

        if (mounted) {
          await filesToAttach.attachTo(
              context, entryRefOf(transactionJustAdded));
        }
      }

      // recentlyAddedTransactionID.value =

      return true;
    } on LinkedEditError catch (e, stackTrace) {
      logService.logError(e, stackTrace);
      showLinkedError(e);
      return false;
    } catch (e, stackTrace) {
      if (e.toString() == "category-no-longer-exists") {
        openSnackbar(SnackbarMessage(
          title: "cannot-create-transaction".tr(),
          description: "category-no-longer-exists".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.warning_amber_outlined
              : Icons.warning_amber_rounded,
        ));
        clearSelectedCategory();
      } else {
        logService.logError(e, stackTrace);
        openSnackbar(SnackbarMessage(
          title: "cannot-create-transaction".tr(),
          description: e is CompositeError ? e.reason.tr() : e.toString(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.warning_amber_outlined
              : Icons.warning_amber_rounded,
        ));
      }
      return false;
    }
  }

  // Cashcaval: writes the title, the other side of a transfer, the transaction and its labels, or its items, in one
  // database transaction. The pages behind this one then read the database once, and closing the app in the middle leaves
  // nothing half saved. Returns the saved transaction. When its amount can't be saved, it writes nothing and returns
  // null.
  Future<Transaction?> writeInOneStep(Transaction created,
      {Transaction? otherSide}) async {
    AllWallets allWallets = Provider.of<AllWallets>(context, listen: false);
    (Transaction, Transaction)? otherSideSaved;
    EditedMain page = editedMain;
    Future<Transaction> writeMain() async {
      if (titleCategory != null) {
        await addAssociatedTitles(selectedTitle!, titleCategory!);
      }
      if (hasItems) {
        pageToItems();
        return items!.save(database);
      }
      if (mergedToSave case TransactionItems merged) {
        Transaction saved = await merged.saveMerged(database, created);
        await noteLabels.save(saved.transactionPk);
        return saved;
      }
      if (otherSide != null) {
        await database.updateCloselyRelatedBalanceTransfer(
          allWallets,
          created,
          otherSide,
          editedLegBefore: widget.transaction,
        );
        Transaction? updated =
            await database.tryGetTransactionFromPk(otherSide.transactionPk);
        if (updated != null) otherSideSaved = (otherSide, updated);
      }
      int? rowId = await database.createOrUpdateTransaction(
        insert: widget.transaction == null,
        created,
        originalTransaction: widget.transaction,
      );
      if (rowId == null) throw const _AmountNotSaved();
      Transaction saved = await database.getTransactionFromRowId(rowId);
      await noteLabels.save(saved.transactionPk);
      return saved;
    }

    Future<Transaction> write() => database.transaction(() async {
          created = await withExistingMain(database, created);
          Transaction saved = await writeMain();
          for (var (before, after) in [
            if (widget.transaction != null) (widget.transaction!, saved),
            ?otherSideSaved,
          ]) {
            await keepAutomaticLinks(database, before, after);
          }
          await saveLinked(saved, page);
          await linkBankRows(saved);
          return saved;
        });
    try {
      Transaction saved = await withLoadingBarWhenSlow(write);
      items?.keepSaved();
      otherSideChange = otherSideSaved ?? otherSideChange;
      return saved;
    } on _AmountNotSaved {
      return null;
    }
  }

  // Whether the transaction as edited can have items: not a transfer, a loan's transaction, credit or debt.
  bool get canHaveItems =>
      (selectedType == null || isScheduledType(selectedType)) &&
      selectedObjectiveLoanPk == null &&
      isAddedToLoanObjective == false &&
      selectedCategory?.categoryPk != "0" &&
      (widget.transaction == null ||
          isItemized ||
          canSplit(widget.transaction!));

  @override
  bool get offersExisting =>
      widget.transaction == null &&
      widget.templateTransaction == null &&
      widget.fromExternalTransaction == null &&
      widget.linkedPage == null &&
      selectedLinkTargetPk == null &&
      linkedEdits.isEmpty &&
      !hasItems &&
      selectedType == null &&
      !selectedIncome &&
      selectedObjectivePk == null &&
      selectedObjectiveLoanPk == null &&
      selectedBudgetPk == null;

  @override
  CategoryChoice? get pickedChoice => pickedCategory == null
      ? null
      : (categoryPk: pickedCategory!.categoryPk, subCategoryPk: selectedSubCategory?.categoryPk);

  // Whether the page edits a saved transaction with items.
  bool get isItemized =>
      widget.transaction != null && isWholeComposite(widget.transaction!);

  // Scans a receipt into the items, from `photos` when they are given.
  Future<void> scanReceipt({ReceiptPhotoSet? photos}) async {
    if (!await checkReceiptScan()) return;
    // Cashcaval: the shared files are the receipt. They stay to attach until a review has read them.
    if (photos == null && filesToAttach.files.isNotEmpty) {
      if (filesToAttach.tooManyToScan) {
        openSnackbar(SnackbarMessage(
          title: "shared-scan-limit".tr(args: [receiptPhotoLimit.toString()]),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.document_scanner_outlined
              : Icons.document_scanner_rounded,
        ));
        return;
      }
      photos = await prepareReceiptPhotos(context, [
        for (SharedFile file in filesToAttach.files) file.toReceipt(),
      ]);
      if (photos == null || !mounted) return;
    }
    await scanIntoItems(photos: photos);
  }

  @override
  CategoryChoice? get chosenCategory => selectedCategory == null
      ? loadingCategory
      : (
          categoryPk: selectedCategory!.categoryPk,
          subCategoryPk: selectedSubCategory?.categoryPk,
        );

  // The chosen category of a transaction with items, until it is read.
  CategoryChoice? loadingCategory;

  // The category that the page shows: the chosen one, or else the one that the items have.
  @override
  TransactionCategory? get shownCategory =>
      selectedCategory ?? knownCategory(context, items?.draft.rootCategory?.categoryPk);
  @override
  TransactionCategory? get shownSubCategory => selectedCategory != null
      ? selectedSubCategory
      : knownCategory(context, items?.draft.rootCategory?.subCategoryPk);

  // The category that a receipt gave the transaction. The title teaches only a category that the user chose.
  String? receiptCategoryPk;

  // The category that the save teaches the title, or null for none.
  TransactionCategory? get titleCategory => selectedTitle != null &&
          selectedTitle != "" &&
          selectedCategory?.categoryPk != receiptCategoryPk
      ? selectedCategory
      : null;

  @override
  void setCategory(TransactionCategory main, TransactionCategory? sub) {
    setSelectedCategory(main);
    setSelectedSubCategory(sub);
  }

  @override
  void clearCategory() => setState(() {
        loadingCategory = null;
        selectedCategory = null;
        selectedSubCategory = null;
      });

  bool _hadPayers = false;

  @override
  void showItems(TransactionItems items) => setState(() {
        bool noAmount = items.shownItems.isEmpty && !items.draft.keepTotal && items.total == 0;
        selectedAmount = noAmount ? null : items.total.abs();
        selectedAmountCalculation = null;
        // Several accounts, and the change back to one, can leave the main account another part at the same rate.
        selectedCurrency = hasPayers || _hadPayers
            ? items.priceInCurrency?.unsigned
            : selectedCurrency?.withOriginalAmount(selectedAmount ?? 0);
        _hadPayers = hasPayers;
        selectedIncome = items.income;
        selectedBudgetPk = items.budget.pk;
        selectedObjectivePk = items.goal.pk;
        selectedExcludedBudgetPks = items.excludedBudgetPks;
        // An itemized transaction is a fee or a refund while all its items are one, for the same transaction. A new one
        // stays linked, whatever its items are.
        if (!mustStayLinked) {
          takeMain(items.draft.items.isEmpty ? items.openLink : items.sharedLink);
        }
      });

  // The main transactions that the items have taken the page away from. A change of the items can bring one back.
  final Map<String, Transaction> _mainsLeft = {};

  // Takes over what the items are for.
  void takeMain(MainLink? main) {
    if (main?.key != selectedLinkTargetPk) {
      if (selectedLinkTarget case Transaction left) _mainsLeft[left.transactionPk] = left;
      selectedLinkTargetPk = main?.key;
      selectedLinkTarget = _mainsLeft[main?.key];
      loadLinkTarget();
    }
    selectedLinkType = main?.type ?? selectedLinkType;
  }

  @override
  TextEditingController get noteController => _noteInputController;

  @override
  void showMerged(MergedItems merged) => setState(() {
        selectedAmount = merged.amount.abs();
        selectedAmountCalculation = null;
        if (merged.amount != 0) selectedIncome = merged.amount > 0;
        selectedCurrency = selectedCurrency?.withOriginalAmount(selectedAmount!);
        selectedBudgetPk = merged.budget.pk;
        selectedObjectivePk = merged.goal.pk;
        selectedExcludedBudgetPks = merged.excludedBudgetPks;
        // The type comes back when all items were a fee or a refund for the same transaction.
        takeMain(merged.main);
      });

  // Fills the page from the items that it opens with. A saved transaction has filled the fields that aren't about items.
  void fillFromDraft(CompositeDraft draft) {
    if (widget.transaction == null) {
      selectedTitle = draft.name;
      selectedWalletPk = draft.walletPk;
      selectedDate = draft.date;
      selectedPaid = draft.paid;
      selectedCurrency = draft.payment?.unsigned;
      selectedCurrencyDay = dayOf(draft.date);
      selectedExchangeRate = draft.exchangeRate;
      selectedExchangeRateCurrency = draft.exchangeRateCurrency;
      selectedExchangeRateOrigin = draft.exchangeRateOrigin;
    }
    // Without a category of its own, the transaction follows its items.
    selectedCategory = knownCategory(context, draft.categoryPk);
    selectedSubCategory = knownCategory(context, draft.subCategoryPk);
    if (selectedCategory == null && draft.categoryPk != null) {
      loadingCategory =
          (categoryPk: draft.categoryPk!, subCategoryPk: draft.subCategoryPk);
      loadChosenCategory(loadingCategory!);
    }
    showItems(items!);
    itemsOpened(widget.startWithItems!.openItemPk);
  }

  Future<void> loadChosenCategory(CategoryChoice choice) async {
    TransactionCategory? main =
        await database.getCategoryInstanceOrNull(choice.categoryPk);
    TransactionCategory? sub = choice.subCategoryPk == null
        ? null
        : await database.getCategoryInstanceOrNull(choice.subCategoryPk!);
    if (!mounted || loadingCategory != choice) return;
    setState(() {
      loadingCategory = null;
      selectedCategory = main;
      selectedSubCategory = main == null ? null : sub;
    });
  }

  @override
  Future<void> showReceipt(CompositeDraft draft,
      {required bool dateFromReceipt}) async {
    TransactionCategory? main = draft.categoryPk == null
        ? null
        : await database.getCategoryInstanceOrNull(draft.categoryPk!);
    TransactionCategory? sub = draft.subCategoryPk == null
        ? null
        : await database.getCategoryInstanceOrNull(draft.subCategoryPk!);
    if (!mounted) return;
    setSelectedTitle(draft.name);
    setState(() {
      if (main?.categoryPk != selectedCategory?.categoryPk) {
        receiptCategoryPk = main?.categoryPk;
      }
      selectedCategory = main;
      selectedSubCategory = sub;
      selectedDate = draft.date;
      if (dateFromReceipt) dateFromLink = true;
      selectedCurrency = draft.payment?.unsigned;
      selectedCurrencyDay = dayOf(draft.date);
      selectedExchangeRate = draft.exchangeRate;
      selectedExchangeRateCurrency = draft.exchangeRateCurrency;
      selectedExchangeRateOrigin = draft.exchangeRateOrigin;
    });
    fetchRateOfPayment();
  }

  // Saves the edits, makes a copy of the saved transaction and opens the copy's edit page in place
  // of this one. Stops when the save fails. The copy keeps the original's date unless
  // useCurrentDate is set.
  Future<void> duplicateAndEdit({required bool useCurrentDate}) async {
    bool result = await addTransaction();
    if (result == false) return;
    if (lastSaved case Transaction saved when isWholeComposite(saved)) {
      String? copyPk = await duplicateWholeComposite(database, saved.compositeFk!,
          date: useCurrentDate ? DateTime.now() : null);
      if (mounted) popPage(context);
      if (copyPk != null) await openCompositeEditor(null, copyPk);
      return;
    }
    Transaction? copy = await duplicateTransaction(
      context,
      lastSaved?.transactionPk ?? widget.transaction!.transactionPk,
      showDuplicatedMessage: false,
      useCurrentDate: useCurrentDate,
    );
    if (mounted) popPage(context);
    if (copy == null) return;
    pushRoute(
      null,
      AddTransactionPage(
        transaction: copy,
        routesToPopAfterDelete: RoutesToPopAfterDelete.One,
      ),
    );
  }

  // Runs after a transaction with linked ones is saved. The ones that the rules no longer allow lose their link, such
  // as the refunds of a purchase that joined a loan. The money that came back follows a new category or subcategory
  // when the user agrees, and so do all that go along with a new day, schedule or account. New ones have followed the
  // page already.
  Future<void> afterTargetSaved(Transaction saved) async {
    Transaction? before = widget.transaction;
    if (before == null) return;
    List<Transaction> left = await dropUnfitLinks(database, saved.transactionPk);
    TransactionCategory? shown = selectedSubCategory ?? selectedCategory;
    if (left.any((t) => !isFee(t) && !newLinkedKeys.contains(linkedKeyOf(t))) &&
        !isTransferSide(saved) &&
        shown != null &&
        !hasItems &&
        mounted &&
        (saved.categoryFk != before.categoryFk ||
            saved.subCategoryFk != before.subCategoryFk)) {
      await offerToMoveLinkedRows(context,
          targetPks: [saved.transactionPk], category: shown);
    }
    if (mounted) {
      await offerToUpdateLinked(context, [(before, saved), ?otherSideChange],
          except: newLinkedKeys);
    }
  }

  // After a new income in an expense category is saved without a link, offers the purchase it most
  // likely refunds with a snackbar. A tap on the snackbar links them as a refund.
  Future<void> offerLinkSuggestion(Transaction saved) async {
    if (hasItems) return;
    Transaction? target = await suggestedLinkTarget(database, saved);
    if (target == null) return;
    openSnackbar(SnackbarMessage(
      title: "refund-for-question".tr(args: [
        (target.name.trim() == "" ? "" : target.name.trim() + ", ") +
            getWordedDateShort(target.dateCreated,
                includeYear: target.dateCreated.year != DateTime.now().year,
                showTodayTomorrow: false)
      ]),
      description: "tap-to-confirm".tr(),
      icon: linkTypeIcon(TransactionLinkType.refund),
      timeout: const Duration(milliseconds: 6000),
      onTap: () async {
        Transaction? row = await database.tryGetTransactionFromPk(saved.transactionPk);
        if (row == null) return;
        await linkTransaction(database, row, target, TransactionLinkType.refund,
            copyCategory: true);
      },
    ));
  }

  // Puts the transaction in the Deposits category when a typed title holds a deposit word and no
  // category is chosen yet. The transaction keeps its sign: deposit money coming back stays income.
  Future<void> maybePickDeposits(String title) async {
    if (selectedCategory != null || !mentionsDeposit(title)) return;
    TransactionCategory? deposits =
        await database.getCategoryInstanceOrNull(depositsCategoryPk);
    if (deposits == null || deposits.archived) return;
    if (!mounted || selectedCategory != null) return;
    setSelectedCategory(deposits, setIncome: false);
  }

  // Whether the sign stays as it is: with the other one, a link of the transaction wouldn't fit any more (linkFits), or
  // money that came back for it would mean something else.
  bool get signLocked {
    if (selectedCategory?.categoryPk != "0" && hasMoneyBack) return true;
    if (items?.hasLinks == true) return true;
    if (selectedLinkTargetPk == null) return mustStayLinked;
    return selectedLinkTarget == null ||
        !linkFits(selectedLinkTarget!, income: !selectedIncome, type: selectedLinkType);
  }

  // Changes the sign from the Expense and Income tabs, unless signLocked. A refused change names
  // what to undo first, and the tabs go back to the current sign.
  void onIncomeTabChanged(bool income) {
    if (signLocked && income != selectedIncome) {
      openSnackbar(SnackbarMessage(
        title: (hasLinked
                ? "unlink-refunds-first"
                : items != null || mustStayLinked
                    ? "linked-keep-sign"
                    : "choose-default-first")
            .tr(),
        icon: linkTypeIcon(selectedLinkTargetPk == null
            ? TransactionLinkType.refund
            : selectedLinkType),
      ));
      setState(() {});
      return;
    }
    // The user has picked a sign now.
    _incomeBeforeLoan = null;
    setSelectedIncome(income);
  }

  // Whether the transaction as edited can be linked at all: not a transfer, a loan's transaction, credit or debt,
  // and not one that others are linked to.
  bool get canHaveLink =>
      (selectedType == null || isScheduledType(selectedType)) &&
      selectedObjectiveLoanPk == null &&
      isAddedToLoanObjective == false &&
      selectedCategory?.categoryPk != "0" &&
      !hasLinked;

  // Whether the chosen link can be saved with the transaction as edited.
  bool get linkAllowed =>
      canHaveLink &&
      (selectedLinkTarget == null ||
          linkFits(selectedLinkTarget!, income: selectedIncome, type: selectedLinkType));

  // Whether the types have Fee or Refund. An itemized transaction leaves them to its items, and a transfer, a loan's
  // transaction and one with fees or refunds of its own can't be one.
  bool get offersLinkType =>
      items == null &&
      selectedObjectiveLoanPk == null &&
      isAddedToLoanObjective == false &&
      selectedCategory?.categoryPk != "0" &&
      !hasLinked;

  // Whether the transaction is a fee or money that came back.
  bool get isFeeOrRefund =>
      offersLinkType && canHaveLink && (selectedLinkTargetPk != null || lacksMain);

  // The kind that the types show: that of the main transaction, or the one that fits the sign.
  TransactionLinkType get shownLinkType => selectedLinkTargetPk != null
      ? selectedLinkType
      : _incomeBeforeLoan ?? selectedIncome
          ? TransactionLinkType.refund
          : TransactionLinkType.fee;

  // Makes the transaction a fee or a refund, or an ordinary one when it also has a schedule. Opens nothing: the row below
  // the types asks for the main transaction.
  void toggleLinkType() {
    if (isFeeOrRefund) {
      if (selectedType != null && !mustStayLinked) dropMain();
      return;
    }
    if (selectedType != null && !isScheduledType(selectedType)) pickType(null);
    setState(() {
      switch (_mainBefore) {
        case (Transaction main, TransactionLinkType type) when linkFits(main, income: selectedIncome, type: type):
          selectedLinkTargetPk = main.transactionPk;
          selectedLinkTarget = main;
          selectedLinkType = type;
        default:
          lacksMain = true;
      }
    });
  }

  // Makes a fee or a refund an ordinary transaction, until the page closes.
  void dropMain() => setState(() {
        if (selectedLinkTarget case Transaction main) _mainBefore = (main, selectedLinkType);
        lacksMain = false;
        selectedLinkTargetPk = null;
        selectedLinkTarget = null;
        forgetMain();
      });

  // Picks a type from the chips or their sheet. Fee and Refund can have a schedule, and then two types are on. A tap on
  // one of the two turns it off. Every other type stands alone.
  void pickType(TransactionSpecialType? type) {
    bool both = isFeeOrRefund && selectedType != null && selectedType == type;
    bool isLoan = type != null && !isScheduledType(type);
    if (isFeeOrRefund && isLoan) _incomeBeforeLoan = selectedIncome;
    if (isFeeOrRefund && !mustStayLinked && !isScheduledType(type)) dropMain();
    setSelectedType(transactionTypeDisplayToEnum[both ? null : type]);
    if (_incomeBeforeLoan case bool income when !isLoan) {
      _incomeBeforeLoan = null;
      setSelectedIncome(income);
    }
  }

  // Makes this transaction a receipt of money back for several items of one purchase, with a linked
  // item for each, in the box of this page. Without an amount it takes the items' total. Nothing is saved.
  Future<void> refundSeveralItems(
      List<Transaction> items, TransactionLinkType type) async {
    Transaction first = items.first;
    Transaction own = createTransaction();
    Transaction row = withLink(own, null, null);
    if (row.name.trim() == "") {
      row = row.copyWith(
          name: allCompositesOf(context, listen: false)
                  .byPk[first.compositeFk]
                  ?.name ??
              "");
    }
    if (selectedCategory == null) {
      row = row.copyWith(
          categoryFk: first.categoryFk,
          subCategoryFk: Value(first.subCategoryFk));
    }
    CompositeDraft draft = await refundItemsDraft(database, items,
        linked: isHeld ? widget.linkedPage!.main.linked : null,
        refund: row,
        type: type,
        tagPks: noteLabels.selectedPks(LabelKind.tag),
        personPks: noteLabels.selectedPks(LabelKind.person))
      ..unsavedLabels = noteLabels.unsaved
      ..restLinkedTransactionFk = own.linkedTransactionFk
      ..restLinkedCompositeFk = linkedCompositeOf(own)
      ..restLinkType = own.linkType;
    TransactionCategory? main =
        await database.getCategoryInstanceOrNull(draft.categoryPk ?? "");
    TransactionCategory? sub =
        await database.getCategoryInstanceOrNull(draft.subCategoryPk ?? "");
    if (!mounted) return;
    setSelectedTitle(draft.name);
    setState(() {
      selectedCategory = main;
      selectedSubCategory = sub;
      selectedIncome = !first.income;
    });
    openPrepared(draft);
  }

  @override
  Transaction? get openedTransaction => widget.transaction;
  @override
  LinkedPage? get linkedPage => widget.linkedPage;
  @override
  String? get openedFrom => widget.openedFrom;
  @override
  TransactionLinkType get linkType => selectedLinkType;
  @override
  void linkTo(Transaction main) => setState(() {
        selectedLinkTargetPk = main.transactionPk;
        selectedLinkTarget = main;
      });

  // Cashcaval: opens the transaction that this one is linked to. When its page opened this one, that is the way back to it.
  // A change there can reach this transaction, so its page opens again when it has nothing to lose.
  Future<void> openLinkTarget() async {
    Transaction? opened = widget.transaction;
    await openMain(selectedLinkTarget!);
    if (!mounted) return;
    if (opened != null) {
      Transaction? stored = await storedTransaction(database, opened.transactionPk);
      if (!mounted) return;
      if (stored == null) return popRoute(context);
      if (comparedText(stored) != comparedText(opened) && !await hasUnsavedChanges()) {
        if (!mounted) return;
        popRoute(context);
        await openStoredTransaction(null, stored, openedFrom: widget.openedFrom);
        return;
      }
    }
    await rereadLinkTarget();
  }

  // Reads what the transaction is for. The page of the main transaction or the lists mostly have it already, so the row
  // below the types is there from the start and moves nothing.
  void loadLinkTarget() {
    String? key = selectedLinkTargetPk;
    selectedLinkTarget ??= widget.linkedPage?.main.at(key);
    if (key == null || selectedLinkTarget != null) return;
    selectedLinkTarget = allLinksOf(context, listen: false).targets[key];
    mainTransaction(database, key).then((target) {
      if (mounted && selectedLinkTargetPk == key) setState(() => selectedLinkTarget = target);
    });
  }

  // Reads the main transaction again, which the user can have changed or deleted on its page. The link goes with it.
  Future<void> rereadLinkTarget() async {
    String? key = selectedLinkTargetPk;
    Transaction? target = await mainTransaction(database, key);
    if (!mounted || key == null || key != selectedLinkTargetPk) return;
    setState(() {
      selectedLinkTarget = target;
      if (target == null) {
        selectedLinkTargetPk = null;
        forgetMain();
      }
    });
    if (target == null && hasItems) items!.dropLinksTo(key);
  }

  // Opens the other side, or what is linked to it. That page saves by itself, and links to that side alone.
  Future<void> openOfOtherSide(Transaction row) async {
    Transaction side = otherSide!.$1;
    if (row.transactionPk != side.transactionPk) {
      await openSavedLinked(context, row);
    } else if (side.transactionPk == widget.openedFrom) {
      await leave();
    } else {
      await openStoredTransaction(context, side, openedFrom: widget.transaction!.transactionPk);
    }
  }

  // Closes the page of a linked transaction that its main one holds (docs/features/repeating-receipts-and-fees.md §4.10).
  Future<void> finishHeld() async {
    if (!await confirmLinkDate() || !await askForMissingRate() || !mounted) return;
    // The word under the caret counts, as it does for a save.
    noteLabels.finishWord();
    hold(main: selectedLinkTarget ?? widget.linkedPage!.main.whole, titleCategory: titleCategory);
  }

  // Opens the link picker. Choosing a transaction links to it and copies its category, subcategory
  // and budget exclusions, with a snackbar that undoes the copy.
  Future<void> pickLinkTarget() async {
    bool lacked = lacksMain;
    await _pickLinkTarget();
    if (lacked && mounted && (selectedLinkTargetPk != null || items != null)) {
      setState(() => lacksMain = false);
    }
  }

  Future<void> _pickLinkTarget() async {
    LinkPick? pick = await openLinkPicker(
      context,
      row: createTransaction(),
      current: selectedLinkTarget,
      currentType: selectedLinkTargetPk == null ? null : selectedLinkType,
      within: reachedFrom,
    );
    if (pick == null || !mounted) return;
    if (pick.items.isNotEmpty) {
      await refundSeveralItems(pick.items, pick.type ?? TransactionLinkType.refund);
      return;
    }
    Transaction target = pick.target!;
    TransactionLinkType type = pick.type ?? TransactionLinkType.refund;
    bool income = linkFits(target, income: selectedIncome, type: type)
        ? selectedIncome
        : incomeOfLinked(target, type);
    if (!copiesCategoryOf(target, income: income, type: type)) {
      setState(() {
        selectedLinkTargetPk = target.transactionPk;
        selectedLinkTarget = target;
        selectedLinkType = type;
        selectedIncome = income;
      });
      return;
    }
    TransactionCategory? previousCategory = selectedCategory;
    TransactionCategory? previousSubCategory = selectedSubCategory;
    List<String> previousExcluded = [...selectedExcludedBudgetPks];
    TransactionCategory? category =
        await database.getCategoryInstanceOrNull(target.categoryFk);
    TransactionCategory? subCategory = target.subCategoryFk == null
        ? null
        : await database.getCategoryInstanceOrNull(target.subCategoryFk!);
    if (!mounted) return;
    setState(() {
      selectedLinkTargetPk = target.transactionPk;
      selectedLinkTarget = target;
      selectedLinkType = type;
      selectedIncome = income;
      if (category != null) {
        selectedCategory = category;
        selectedSubCategory = subCategory;
      }
      selectedExcludedBudgetPks = [...?target.budgetFksExclude];
    });
    if (category != null && category.categoryPk != previousCategory?.categoryPk) {
      openSnackbar(SnackbarMessage(
        title: "category-set-as-purchase".tr(args: [category.name]),
        description: "tap-to-undo".tr(),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.link_outlined
            : Icons.link_rounded,
        onTap: () {
          if (!mounted) return;
          setState(() {
            selectedCategory = previousCategory;
            selectedSubCategory = previousSubCategory;
            selectedExcludedBudgetPks = previousExcluded;
          });
        },
      ));
    }
  }

  Transaction createTransaction({bool removeShared = false}) {
    followDateWithCurrency();
    bool? createdAnotherFutureTransaction = widget.transaction != null
        ? widget.transaction!.createdAnotherFutureTransaction
        : null;
    bool skipPaid = widget.transaction != null
        ? widget.transaction!.skipPaid
        : selectedType == null;

    if (selectedType != null &&
        widget.transaction != null &&
        widget.transaction!.type != selectedType) {
      createdAnotherFutureTransaction = false;

      skipPaid = false;
    }

    Transaction createdTransaction = Transaction(
      transactionPk:
          widget.transaction != null ? widget.transaction!.transactionPk : "-1",
      pairedTransactionFk: widget.transaction?.pairedTransactionFk,
      name: (selectedTitle ?? "").trim(),
      amount: (selectedIncome || selectedAmount == 0 //Prevent negative 0
          ? (selectedAmount ?? 0).abs()
          : (selectedAmount ?? 0).abs() * -1),
      note: _noteInputController.text,
      categoryFk: selectedCategory?.categoryPk ?? "-1",
      subCategoryFk: selectedSubCategory?.categoryPk,
      dateCreated: selectedDate,
      // Only repeating types keep an end date.
      endDate: selectedType == TransactionSpecialType.subscription ||
              selectedType == TransactionSpecialType.repetitive
          ? selectedEndDate
          : null,
      dateTimeModified: null,
      income: selectedIncome,
      walletFk: selectedWalletPk,
      paid: selectedPaid,
      skipPaid: skipPaid,
      type: selectedType,
      reoccurrence: selectedRecurrenceEnum,
      periodLength: selectedPeriodLength <= 0 && selectedType != null
          ? 1
          : selectedPeriodLength,
      repeatDay: repeatDayToStore(
        type: selectedType,
        reoccurrence: selectedRecurrenceEnum,
        date: selectedDate,
        repeatDay: selectedRepeatDay,
      ),
      methodAdded:
          widget.transaction != null ? widget.transaction!.methodAdded : null,
      createdAnotherFutureTransaction: createdAnotherFutureTransaction,
      sharedKey: removeShared == false && widget.transaction != null
          ? widget.transaction!.sharedKey
          : null,
      sharedOldKey:
          widget.transaction != null ? widget.transaction!.sharedOldKey : null,
      transactionOwnerEmail: selectedPayer,
      transactionOriginalOwnerEmail:
          removeShared == false && widget.transaction != null
              ? widget.transaction!.transactionOriginalOwnerEmail
              : null,
      sharedStatus: removeShared == false && widget.transaction != null
          ? widget.transaction!.sharedStatus
          : null,
      sharedDateUpdated: removeShared == false && widget.transaction != null
          ? widget.transaction!.sharedDateUpdated
          : null,
      sharedReferenceBudgetPk: selectedBudgetPk,
      upcomingTransactionNotification: widget.transaction != null
          ? widget.transaction!.upcomingTransactionNotification
          : null,
      originalDateDue: widget.transaction != null
          ? widget.transaction!.originalDateDue
          : null,
      objectiveFk: selectedObjectivePk,
      objectiveLoanFk: selectedObjectiveLoanPk,
      budgetFksExclude:
          selectedExcludedBudgetPks.isEmpty ? null : selectedExcludedBudgetPks,
      exchangeRate: selectedExchangeRate,
      exchangeRateCurrency:
          selectedExchangeRate == null ? null : selectedExchangeRateCurrency,
      exchangeRateOrigin: selectedExchangeRateOrigin,
    );

    if (selectedCurrency case TransactionCurrency currency) {
      createdTransaction = withTransactionCurrency(createdTransaction,
          selectedIncome || currency.originalAmount == 0 ? currency : currency.negated);
    }
    createdTransaction = createdTransaction.copyWith(
        linkedCompositeFk: Value(widget.transaction?.linkedCompositeFk));
    if (!linkAllowed || selectedLinkTargetPk == null) {
      return withLink(createdTransaction, null, null);
    }
    // The main transaction is loaded after the page opens. Until then the link is the saved one.
    return selectedLinkTarget == null
        ? createdTransaction.copyWith(
            linkedTransactionFk: Value(widget.transaction?.linkedTransactionFk),
            linkType: Value(widget.transaction?.linkType),
          )
        : withLink(createdTransaction, selectedLinkTarget, selectedLinkType);
  }

  Transaction? transactionInitial;
  // The transaction as this page saved it last.
  Transaction? lastSaved;

  @override
  String get pageWalletPk => selectedWalletPk;

  // The day that a new transaction opens with when nothing else sets one.
  DateTime? _openedDate;

  // The fields that a choice of bank transactions can fill, as they were before the last choice and after it.
  (_BankFields, _BankFields)? _filled;

  _BankFields get _bankFields => (
        amount: (selectedAmount, selectedCurrency),
        income: selectedIncome,
        date: selectedDate,
        title: (selectedTitle ?? "").trim(),
        category: (pickedCategory, pickedSubCategory),
      );

  // Empties the fields that still have what the last choice filled in.
  void _takeBackFill() {
    if (_filled case (_BankFields before, _BankFields after)) {
      _BankFields now = _bankFields;
      if (items == null && now.amount == after.amount && now.amount != before.amount) {
        setState(() {
          selectedAmount = before.amount.$1;
          selectedCurrency = before.amount.$2;
          selectedAmountCalculation = null;
        });
        // The sign belongs to the amount, so one that the user typed keeps it, and so do items.
        if (now.income == after.income && now.income != before.income && !signLocked) setSelectedIncome(before.income);
      }
      if (now.date == after.date && now.date != before.date) setState(() => selectedDate = before.date);
      if (now.title == after.title && now.title != before.title) setSelectedTitle(before.title);
      if (now.category == after.category && now.category != before.category) clearCategory();
    }
    _filled = null;
  }

  @override
  Future<void> fillFromBank(List<ExternalTransaction> rows) async {
    if (rows.isEmpty) return _takeBackFill();
    ExternalDraft? draft = rows.length == 1
        ? await draftFromExternal(database, rows.single.externalTransactionPk)
        : null;
    TransactionCategory? category = draft?.categoryPk == null
        ? null
        : await database.getCategoryInstanceOrNull(draft!.categoryPk!);
    TransactionCategory? subCategory = category == null || draft?.subCategoryPk == null
        ? null
        : await database.getCategoryInstanceOrNull(draft!.subCategoryPk!);
    if (!mounted) return;
    _takeBackFill();
    _BankFields before = _bankFields;
    double amount = draft?.amount ?? totalOfRows(rows) ?? 0;
    if (items == null && (selectedAmount ?? 0) == 0 && amount != 0) {
      if (draft?.payment != null) {
        setState(() => showCurrencyOf(draft!.toTransaction(categoryPk: "-1")));
      } else {
        // The bank's amount is in the currency of the account, also when the user has picked another one already.
        setState(() => selectedCurrency = null);
        setSelectedAmount(amount.abs(), "");
      }
      if (!signLocked) setSelectedIncome(amount > 0);
    }
    // The day of a scheduled transaction is the one that it is due on.
    if (selectedDate == _openedDate && !isScheduledType(selectedType)) {
      setState(() => selectedDate = rows.map(paymentTimeOf).reduce((a, b) => b.isAfter(a) ? b : a));
    }
    if ((selectedTitle ?? "").trim() == "") {
      setSelectedTitle(draft?.title ?? externalTransactionName(rows.first));
    }
    if (pickedCategory == null && category != null) {
      setSelectedCategory(category, setIncome: false);
      setSelectedSubCategory(subCategory);
    }
    _filled = (before, _bankFields);
    titleFinished();
  }

  // Whether leaving the page would lose a change. The words of the note that are turned off are not part of the
  // transaction, so they are compared on their own.
  Future<bool> hasUnsavedChanges() async {
    if (linkedEdits.isNotEmpty || hasBankChoice) return true;
    if (openedItemsChanged case bool changed) return changed;
    if (noteLabels.offWordsChanged || hasItems) return true;
    Transaction? before = widget.transaction == null
        ? transactionInitial
        : await addDefaultMissingValues(widget.transaction!);
    return before == null ||
        comparedText(before.copyWith(note: noteLabels.withOwnChanges(before.note))) !=
            comparedText(createTransaction());
  }

  // The transaction as text, without the time of the last save, the order of the excluded budgets, and the
  // whitespace around the title and the note, which a save removes.
  String comparedText(Transaction transaction) {
    List<String> excluded = [...?transaction.budgetFksExclude]..sort();
    return transaction
        .copyWith(
          name: transaction.name.trim(),
          note: transaction.note.trim(),
          dateTimeModified: Value(null),
          budgetFksExclude: Value(excluded.isEmpty ? null : excluded),
        )
        .toString();
  }

  // Closes the page, after asking when there are changes to discard.
  @override
  Future<void> leave([Object? result]) async {
    bool changed = await hasUnsavedChanges();
    if (!mounted) return;
    if (changed) {
      discardChangesPopup(context, forceShow: true, result: result);
    } else {
      popRoute(context, result);
    }
  }

  late TextEditingController _titleInputController;
  late TextEditingController _noteInputController;

  @override
  void initState() {
    super.initState();
    if (widget.transaction != null) {
      //We are editing a transaction
      //Fill in the information from the passed in transaction
      _titleInputController =
          new TextEditingController(text: widget.transaction!.name);
      _noteInputController =
          new LinkHighlighter(initialText: widget.transaction!.note);
      selectedTitle = widget.transaction!.name;
      selectedCategory = knownCategory(context, widget.transaction!.categoryFk);
      selectedSubCategory =
          knownCategory(context, widget.transaction!.subCategoryFk);
      selectedDate = widget.transaction!.dateCreated;
      selectedEndDate = widget.transaction!.endDate;
      selectedWalletPk = widget.transaction!.walletFk;
      selectedExchangeRate = widget.transaction!.exchangeRate;
      selectedExchangeRateCurrency = widget.transaction!.exchangeRateCurrency;
      selectedExchangeRateOrigin = widget.transaction!.exchangeRateOrigin;
      selectedAmount = widget.transaction!.amount.abs();
      showCurrencyOf(widget.transaction!);
      selectedType = widget.transaction!.type;
      selectedPeriodLength = widget.transaction!.periodLength ?? 1;
      selectedRecurrenceEnum =
          widget.transaction!.reoccurrence ?? BudgetReoccurence.monthly;
      selectedRepeatDay = chosenRepeatDayOf(widget.transaction!);
      selectedPaid = widget.transaction!.paid;
      selectedIncome = widget.transaction!.income;
      selectedPayer = widget.transaction!.transactionOwnerEmail;
      selectedBudgetPk = widget.transaction!.sharedReferenceBudgetPk;
      selectedObjectivePk = widget.transaction!.objectiveFk;
      selectedObjectiveLoanPk = widget.transaction!.objectiveLoanFk;
      selectedExcludedBudgetPks = widget.transaction!.budgetFksExclude ?? [];
      // var amountString = widget.transaction!.amount.toStringAsFixed(2);
      // if (amountString.substring(amountString.length - 2) == "00") {
      //   selectedAmountCalculation =
      //       amountString.substring(0, amountString.length - 3);
      // } else {
      //   selectedAmountCalculation = amountString;
      // }
      textAddTransaction = "save-changes".tr();

      WidgetsBinding.instance.addPostFrameCallback((_) {
        updateInitial();
      });
    } else {
      if (widget.selectedType != null) {
        setSelectedType(transactionTypeDisplayToEnum[widget.selectedType]);
      }

      _titleInputController = new TextEditingController(
          text: widget.startWithItems?.draft?.name ??
              widget.templateTransaction?.name);
      _noteInputController = new LinkHighlighter(
          initialText: widget.startWithItems?.draft?.note ??
              widget.templateTransaction?.note);

      Future.delayed(Duration(milliseconds: 0), () async {
        if (widget.startInitialAddTransactionSequence == false ||
            widget.startWithItems != null ||
            widget.templateTransaction != null) return;
        runInitialPrompts();
      });
    }
    CompositeDraft? openedDraft = widget.startWithItems?.draft;
    if (openedDraft != null) openWithItems(openedDraft);
    String? labelSourcePk = openedDraft != null
        ? null
        : widget.transaction?.transactionPk ??
            widget.templateTransaction?.transactionPk;
    // Cashcaval: a linked transaction that its main one's page holds has the labels that its page left.
    NoteLabels? heldLabels = openedDraft == null ? widget.linkedPage?.edit?.labels : null;
    if (heldLabels != null) labelSourcePk = null;
    UnsavedLabels unsavedLabels = openedDraft?.unsavedLabels ??
        // Leaving the page discards what it does to them.
        (heldLabels == null ? UnsavedLabels() : UnsavedLabels.from(heldLabels.unsaved));
    // Comes before the holder of the note. The words of a deleted label are turned off in the note, which changes the
    // items too, and they first tell whether the user had changed them.
    unsavedLabels.addHolder(itemLabels);
    noteLabels = NoteLabels(
      noteController: _noteInputController,
      loaded: labelSourcePk == null,
      tagPks: items?.tagPks ?? heldLabels?.selectedPks(LabelKind.tag) ?? const [],
      personPks: items?.personPks ?? heldLabels?.selectedPks(LabelKind.person) ?? const [],
      offWords: openedDraft?.offWords ?? heldLabels?.offWords ?? const {},
      unsaved: unsavedLabels,
      closed: widget.linkedPage?.edit?.labels,
      onChanged: labelsChanged,
      onFull: showNoteFull,
      entered: labelSourcePk == null && openedDraft == null && heldLabels == null,
    );
    Future<void> labelsLoaded = labelSourcePk == null
        ? Future.value()
        : loadNoteLabels(noteLabels, labelSourcePk);
    if (widget.startWithItems != null && openedDraft == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => startWithItems(
          widget.startWithItems!,
          labelsLoaded: labelsLoaded));
    }
    if (widget.selectedBudget != null) {
      selectedBudget = widget.selectedBudget;
      selectedBudgetPk = widget.selectedBudget!.budgetPk;
      selectedPayer = appStateSettings["currentUserEmail"];
      selectedBudgetIsShared = widget.selectedBudget!.sharedKey != null;
    }
    if (widget.selectedObjective != null) {
      if (widget.selectedObjective?.type == ObjectiveType.loan) {
        selectedObjectiveLoanPk = widget.selectedObjective!.objectivePk;
      } else {
        selectedObjectivePk = widget.selectedObjective!.objectivePk;
      }
    }
    if (widget.selectedAmount != null) {
      selectedAmount = (widget.selectedAmount ?? 0).abs();
      selectedIncome = (widget.selectedAmount ?? -1).isNegative == false;
    }
    if (widget.selectedCategory != null) {
      selectedCategory = widget.selectedCategory;
      if (widget.useCategorySelectedIncome)
        selectedIncome = selectedCategory?.income ?? selectedIncome;
    }
    if (widget.selectedSubCategory != null) {
      selectedSubCategory = widget.selectedSubCategory;
    }
    if (widget.selectedTitle != null) {
      selectedTitle = widget.selectedTitle;
      Future.delayed(Duration.zero, () {
        setSelectedTitle(widget.selectedTitle ?? "");
      });
    }
    if (widget.selectedIncome != null) {
      selectedIncome = widget.selectedIncome!;
    }
    if (widget.selectedWallet != null) {
      selectedWalletPk = widget.selectedWallet!.walletPk;
    }
    if (widget.selectedDate != null) {
      selectedDate = widget.selectedDate!;
    }
    if (widget.selectedNotes != null) {
      setSelectedNoteController(widget.selectedNotes ?? "");
    }
    if (widget.selectedOriginalCurrency != null) {
      setSelectedOriginalCurrency(widget.selectedOriginalCurrency);
      if (widget.selectedAccountAmount != null) {
        selectedCurrency =
            selectedCurrency?.withAccountAmount(widget.selectedAccountAmount!);
      }
    }
    if (widget.templateTransaction != null && openedDraft == null) {
      fillFromTemplate(widget.templateTransaction!);
    }
    if (widget.transaction != null && isLinked(widget.transaction!)) {
      selectedLinkTargetPk = mainKeyOf(widget.transaction!);
      selectedLinkType = widget.transaction!.linkType ?? TransactionLinkType.refund;
    } else if (widget.linkTarget != null) {
      selectedLinkTargetPk = widget.linkTarget!.transactionPk;
      selectedLinkTarget = widget.linkTarget;
      selectedLinkType = widget.linkType;
    }
    if (openedDraft != null) fillFromDraft(openedDraft);
    loadLinkTarget();
    if (widget.transaction != null) {
      watchLinked(widget.transaction!.transactionPk);
      otherSideSubscription =
          watchOtherSide(database, widget.transaction!.transactionPk).listen((side) {
        if (mounted) setState(() => otherSide = side);
      });
    }
    takeBankChoice(widget.linkedPage?.edit?.bankChoice);
    if (widget.transaction == null &&
        widget.templateTransaction == null &&
        widget.startWithItems == null &&
        widget.selectedDate == null) {
      _openedDate = selectedDate;
    }
    if (widget.transaction == null) {
      Future.delayed(Duration.zero, () {
        transactionInitial = createTransaction();
        // A bank row asks once its category is read (fillFromTemplate).
        if (widget.templateTransaction == null) titleFinished();
      });
    }

    setState(() {});
  }

  @override
  void dispose() {
    otherSideSubscription?.cancel();
    noteLabels.dispose();
    notesInputFocused.dispose();
    super.dispose();
  }

  // Cashcaval: shows what a transaction paid in another currency, as it is stored, or, on a copy, at the rate of the
  // selected day.
  void showCurrencyOf(Transaction transaction, {bool copy = false}) {
    TransactionWallet? account = Provider.of<AllWallets>(context, listen: false)
        .indexedByPk[transaction.walletFk];
    TransactionCurrency? currency =
        currencyOfTransaction(transaction, decimals: account?.decimals ?? 2)?.unsigned;
    if (currency == null) return;
    if (copy) {
      currency = currency.atDayRate(accountRateOn(selectedDate,
              currency: currency.originalCurrency,
              accountCurrency: account?.currency ?? "") ??
          0);
    }
    selectedAmount = currency.originalAmount;
    selectedCurrency = currency;
    selectedCurrencyDay = dayOf(selectedDate);
    // One that has its original amount from a statement keeps saying so while nothing changes (withTransactionCurrency).
    bool statement = !copy && transaction.exchangeRateOrigin == FixedRateOrigin.statement;
    selectedExchangeRate = statement ? transaction.exchangeRate : null;
    selectedExchangeRateCurrency = statement ? transaction.exchangeRateCurrency : null;
    selectedExchangeRateOrigin = statement ? FixedRateOrigin.statement : null;
  }

  // Fills the fields from a transaction to copy, the way edit mode does, and
  // keeps the date and key of a new transaction. The categories and budget
  // load afterwards; the initial snapshot is retaken then, so leaving without
  // changes shows no discard dialog.
  void fillFromTemplate(Transaction template) {
    selectedTitle = template.name;
    selectedAmount = template.amount.abs();
    // A linked draft of 0 has no amount yet, so the button asks for it.
    if (widget.linkTarget != null && template.amount == 0)
      selectedAmount = null;
    selectedIncome = template.income;
    bool walletExists = Provider.of<AllWallets>(context, listen: false)
            .indexedByPk[template.walletFk] !=
        null;
    if (walletExists) {
      selectedWalletPk = template.walletFk;
      // A bank row says what its payment took, so its draft is no copy.
      showCurrencyOf(template, copy: widget.fromExternalTransaction == null);
    }
    selectedPayer = template.transactionOwnerEmail;
    selectedBudgetPk = template.sharedReferenceBudgetPk;
    selectedObjectivePk = template.objectiveFk;
    selectedObjectiveLoanPk = template.objectiveLoanFk;
    selectedExcludedBudgetPks = [...?template.budgetFksExclude];
    // A linked transaction has the day and the schedule that it starts with.
    if (widget.linkTarget != null) {
      selectedDate = template.dateCreated;
      selectedType = template.type;
      selectedPaid = template.paid;
      selectedPeriodLength = template.periodLength ?? 1;
      selectedRecurrenceEnum =
          template.reoccurrence ?? BudgetReoccurence.monthly;
      selectedRepeatDay = chosenRepeatDayOf(template);
      selectedEndDate = template.endDate;
    }
    Future.delayed(Duration.zero, () async {
      TransactionCategory? category =
          await database.getCategoryInstanceOrNull(template.categoryFk);
      TransactionCategory? subCategory = template.subCategoryFk == null
          ? null
          : await database.getCategoryInstanceOrNull(template.subCategoryFk!);
      Budget? budget;
      try {
        if (template.sharedReferenceBudgetPk != null)
          budget = await database
              .getBudgetInstance(template.sharedReferenceBudgetPk!);
      } catch (e) {}
      if (!mounted) return;
      setState(() {
        selectedCategory = category;
        selectedSubCategory = category == null ? null : subCategory;
        selectedBudget = budget;
        selectedBudgetPk = budget?.budgetPk;
        selectedBudgetIsShared = budget?.sharedKey != null;
      });
      transactionInitial = createTransaction();
      titleFinished();
    });
  }

  updateInitial() async {
    if (widget.transaction != null && widget.startWithItems?.draft == null) {
      // Cashcaval: the category can be gone while the main transaction's page holds this one.
      TransactionCategory? getSelectedCategory = await database
          .getCategoryInstanceOrNull(widget.transaction!.categoryFk);

      TransactionCategory? getSelectedSubCategory =
          widget.transaction!.subCategoryFk == null
              ? null
              : await database.getCategoryInstanceOrNull(
                  widget.transaction!.subCategoryFk!);
      Budget? getBudget;
      try {
        getBudget = await database.getBudgetInstance(
            widget.transaction!.sharedReferenceBudgetPk ?? "-1");
      } catch (e) {}

      // Fix the default value when a transaction is opened but excluded from a budget
      bool getSelectedPaid = selectedPaid;
      try {
        if ((widget.transaction?.budgetFksExclude?.length ?? 0) > 0) {
          getSelectedPaid = (await database
                  .getTransactionFromPk(widget.transaction!.transactionPk))
              .paid;
        }
      } catch (e) {}

      setState(() {
        selectedPaid = getSelectedPaid;
        selectedCategory = getSelectedCategory;
        selectedSubCategory = getSelectedSubCategory;
        selectedBudget = getBudget;
        selectedBudgetIsShared =
            getBudget == null ? false : getBudget.sharedKey != null;
      });
    }
  }

  // Asks for each enabled step in turn (More → Transactions → Add
  // Transaction Steps). Closing a step's sheet ends the sequence and leaves
  // the full form open. After the last step the transaction is saved when
  // that setting is on and a category and amount are set.
  Future<void> runInitialPrompts() async {
    List<String> steps = promptsToRun(
      appStateSettings,
      walletCount: Provider.of<AllWallets>(context, listen: false).list.length,
      dateGiven: widget.selectedDate != null,
    );
    bool saveAtEnd = appStateSettings["addTransactionAfterPrompts"] == true;
    for (int i = 0; i < steps.length; i++) {
      if (!mounted) return;
      String nextLabel = nextStepLabelKey(
              i + 1 < steps.length ? steps[i + 1] : null,
              saveAtEnd: saveAtEnd)
          .tr();
      bool completed = await runPromptStep(steps[i], nextLabel,
          saves: saveAtEnd && i + 1 == steps.length);
      if (!completed) {
        titleFinished();
        return;
      }
      // A deposit word in the title picks the Deposits category, and the category step then asks
      // only for its subcategory.
      if (steps[i] == promptTitle) await maybePickDeposits(selectedTitle ?? "");
      // The amount helps to suggest a category, so the request waits for it when its step is still to come.
      if (selectedAmount != null || !amountComesNext(steps, i)) titleFinished();
    }
    if (!mounted || steps.isEmpty) return;
    // A category that is only suggested waits for the user to save.
    if (saveAtEnd && pickedCategory != null && selectedAmount != null && !hasPayers) {
      bool result = await addTransaction();
      if (result && mounted) popPage(context);
    }
  }

  // Runs one step and returns whether it was completed rather than closed. `saves` tells that its button
  // saves the transaction. The amount step then has "Split" too, which ends the steps on the page with
  // the box of the items.
  Future<bool> runPromptStep(String step, String nextLabel,
      {bool saves = false}) async {
    switch (step) {
      case promptTitle:
        bool advanced = false;
        bool scan = false;
        await openBottomSheet(
          context,
          // Only allow full snap when entering a title
          popupWithKeyboard: true,
          SelectTitle(
            selectedTitle: selectedTitle,
            setSelectedNote: setSelectedNoteController,
            setSelectedTitle: setSelectedTitleController,
            setSelectedCategory: setSelectedCategory,
            setSelectedSubCategory: setSelectedSubCategory,
            next: () {
              advanced = true;
            },
            nextLabel: nextLabel,
            noteInputController: _noteInputController,
            setSelectedNoteController: setSelectedNoteController,
            noteLabels: noteLabels,
            setSelectedDateTime: (DateTime date) {
              setState(() {
                if (date != selectedDate) {
                  dateFromLink = false;
                  dateChosen = true;
                }
                selectedDate = date;
              });
            },
            selectedDate: widget.selectedDate,
            onScanReceipt: canHaveItems && canScanReceipts
                ? () {
                    scan = true;
                  }
                : null,
            scanGreyed: filesToAttach.tooManyToScan,
          ),
        );
        // Ends the steps on the page, which stays open when the user stops the scan.
        if (scan && mounted) scanReceipt();
        return advanced;
      case promptCategory:
        MainAndSubcategory mainAndSubcategory =
            await pickingCategory(() => selectCategorySequence(
          context,
          suggester: categorySuggester,
          selectedCategory: pickedCategory,
          setSelectedCategory: (TransactionCategory category) {
            setSelectedCategory(category,
                setIncome: initiallySettingSelectedIncome == false);
          },
          selectedSubCategory: pickedSubCategory,
          setSelectedSubCategory: setSelectedSubCategory,
          setSelectedIncome: (value) {
            setSelectedIncome(value == true, initiallySetting: value != null);
          },
          skipIfSet: true,
          selectedIncomeInitial: null,
        ));
        return mainAndSubcategory.main != null &&
            mainAndSubcategory.ignoredSubcategorySelection == false;
      case promptAmount:
        bool advanced = false;
        bool split = false;
        await selectAmountPopup(
          next: () {
            advanced = true;
            popRoute(context);
          },
          nextLabel: nextLabel,
          onSplit: saves && canHaveItems
              ? () {
                  split = true;
                  popRoute(context);
                }
              : null,
        );
        if (split && mounted) splitIntoItems();
        return advanced;
      case promptDate:
        DateTime? date = await showCustomDatePicker(context, selectedDate,
            confirmText: nextLabel);
        if (date == null) return false;
        setState(() {
          dateFromLink = false;
          dateChosen = true;
          selectedDate = date.copyWith(
              hour: selectedDate.hour, minute: selectedDate.minute);
        });
        return true;
      case promptTime:
        TimeOfDay? time = await showCustomTimePicker(
          context,
          TimeOfDay(hour: selectedDate.hour, minute: selectedDate.minute),
          confirmText: nextLabel,
        );
        if (time == null) return false;
        setState(() {
          selectedDate =
              selectedDate.copyWith(hour: time.hour, minute: time.minute);
        });
        return true;
      case promptNote:
        bool advanced = false;
        await openBottomSheet(
          context,
          popupWithKeyboard: true,
          PopupFramework(
            title: "add-note".tr(),
            child: Column(
              children: [
                TransactionNotesTextInput(
                  noteInputController: _noteInputController,
                  setNotesInputFocused: (_) {},
                  setSelectedNoteController: setSelectedNoteController,
                  labels: noteLabels,
                ),
                SizedBox(height: 15),
                Button(
                  label: nextLabel,
                  onTap: () {
                    advanced = true;
                    popRoute(context);
                  },
                ),
              ],
            ),
          ),
        );
        return advanced;
      case promptAccount:
        TransactionWallet? wallet = await selectWalletPopup(
          context,
          selectedWallet: Provider.of<AllWallets>(context, listen: false)
              .indexedByPk[selectedWalletPk],
          allowEditWallet: false,
        );
        if (wallet == null) return false;
        setSelectedWalletPk(wallet.walletPk);
        return true;
      case promptBudget:
        dynamic budget = await selectAddableBudgetPopup(context);
        if (budget == null) return false;
        setSelectedBudgetPk(budget is Budget ? budget : null);
        return true;
      case promptGoal:
      case promptLoan:
        bool isLoan = step == promptLoan;
        dynamic objective = await selectObjectivePopup(
          context,
          objectiveType: isLoan ? ObjectiveType.loan : ObjectiveType.goal,
        );
        if (objective == null) return false;
        String? objectivePk = objective is Objective
            ? objective.objectivePk
            : null;
        if (isLoan)
          setSelectedLoanObjectivePk(objectivePk);
        else
          setSelectedObjectivePk(objectivePk);
        return true;
      case promptOptionalParams:
        bool advanced = false;
        await openBottomSheet(
          context,
          fullSnap: true,
          PopupFramework(
            title: "budget-goal-and-loan".tr(),
            hasPadding: false,
            child: StatefulBuilder(builder: (context, setSheetState) {
              return Column(
                children: [
                  SelectAddedBudget(
                    setSelectedBudget: (budget, {bool isSharedBudget = false}) {
                      setSelectedBudgetPk(budget,
                          isSharedBudget: isSharedBudget);
                      setSheetState(() {});
                    },
                    selectedBudgetPk: selectedBudgetPk,
                    extraHorizontalPadding: 13,
                    wrapped: false,
                  ),
                  SelectObjective(
                    setSelectedObjective: (pk) {
                      setSelectedObjectivePk(pk);
                      setSheetState(() {});
                    },
                    selectedObjectivePk: selectedObjectivePk,
                    extraHorizontalPadding: 13,
                    wrapped: false,
                    objectiveType: ObjectiveType.goal,
                  ),
                  SelectObjective(
                    setSelectedObjective: (pk) {
                      setSelectedLoanObjectivePk(pk);
                      setSheetState(() {});
                    },
                    selectedObjectivePk: selectedObjectiveLoanPk,
                    extraHorizontalPadding: 13,
                    wrapped: false,
                    objectiveType: ObjectiveType.loan,
                  ),
                  Padding(
                    padding: const EdgeInsetsDirectional.symmetric(
                        horizontal: 18, vertical: 10),
                    child: Button(
                      label: nextLabel,
                      onTap: () {
                        advanced = true;
                        popRoute(context);
                      },
                    ),
                  ),
                ],
              );
            }),
          ),
        );
        return advanced;
    }
    return true;
  }

  selectAmountPopup(
      {VoidCallback? next, String? nextLabel, VoidCallback? onSplit}) async {
    // The items take the amount once the pad has closed. Each key would pass through a total of its own, which moves
    // the amount that is not itemized.
    (double, String)? typed;
    await withPayersOnPad(() => openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "enter-amount".tr(),
        hasPadding: false,
        underTitleSpace: false,
        child: SelectAmount(
          severalAccounts: severalAccounts,
          // The page asks for what each account paid before it saves.
          nextLabelNow: () => next != null && hasPayers ? "set-amount".tr() : null,
          // Cashcaval: a transaction added from a bank row keeps the linked account.
          enableWalletPicker: widget.fromExternalTransaction == null,
          selectedWalletPk: selectedWalletPk,
          setSelectedWalletPk: setSelectedWalletPk,
          padding: EdgeInsetsDirectional.symmetric(horizontal: 18),
          walletPkForCurrency: selectedWalletPk,
          // onlyShowCurrencyIcon:
          //     appStateSettings[
          //             "selectedWalletPk"] ==
          //         selectedWalletPk,
          onlyShowCurrencyIcon: true,
          amountPassed: (selectedAmount ?? "0").toString(),
          amountIsSuggested: amountIsSuggested,
          onSuggestionChanged: () => amountIsSuggested = false,
          setSelectedAmount: items == null
              ? setSelectedAmount
              : (amount, calculation) => typed = (amount, calculation),
          originalCurrency: selectedCurrency?.originalCurrency,
          onCurrencySelected: setSelectedOriginalCurrency,
          accountAmountText: () => selectedCurrency == null
              ? null
              : accountAmountLine(
                  Provider.of<AllWallets>(context, listen: false).unhidden,
                  typed == null
                      ? selectedCurrency!
                      : selectedCurrency!.withOriginalAmount(typed!.$1.abs()),
                  getSelectedWallet(listen: false)?.currency,
                ),
          next: next ??
              () async {
                popRoute(context);
              },
          nextLabel: nextLabel ?? "set-amount".tr(),
          secondLabel: "split".tr(),
          secondIcon: appStateSettings["outlinedIcons"]
              ? Icons.call_split_outlined
              : Icons.call_split_rounded,
          onSecond: onSplit,
        ),
      ),
    ));
    if (typed case (double amount, String calculation) when mounted) {
      setSelectedAmount(amount, calculation);
    }
    // In the steps, the next one decides when to ask.
    if (next == null) titleFinished();
  }

  // void initializeBalanceTransfer() async {
  //   if (isSettingUpBalanceTransfer == false) {
  //     isSettingUpBalanceTransfer = true;
  //     TransactionCategory balanceCorrectionCategory =
  //         await initializeBalanceCorrectionCategory();
  //     setSelectedCategory(balanceCorrectionCategory);
  //     setSelectedWalletPk(appStateSettings["selectedWalletPk"]);
  //     setState(() {});
  //   }
  // }

  // void resetInitializeBalanceTransfer() {
  //   if (isSettingUpBalanceTransfer == true) {
  //     print("RESET");
  //     clearSelectedCategory();
  //     setState(() {
  //       isSettingUpBalanceTransfer = false;
  //     });
  //   }
  // }

  // Opens the Transfer Balance page with this page's account, amount, date,
  // title and loan. This page closes after a completed transfer.
  Future openTransferBalancePopup() async {
    bool? initialIsNegative;
    if (selectedObjectiveLoanPk != null) {
      initialIsNegative = selectedIncome;
    }
    bool transferred = await openTransferBalancePage(
      context,
      walletFrom: Provider.of<AllWallets>(context, listen: false)
          .indexedByPk[selectedWalletPk],
      initialAmount: selectedCurrency?.accountAmount ?? selectedAmount,
      initialDate: selectedDate,
      initialTitle: selectedTitle,
      initialObjectiveLoanPk: selectedObjectiveLoanPk,
      initialIsNegative: initialIsNegative,
    );
    if (transferred) {
      popRoute(context);
    }
  }

  void openSelectSpecialTransactionTypeInfo() {
    openBottomSheet(
      context,
      fullSnap: false,
      PopupFramework(
        title: "select-transaction-type".tr(),
        child: SelectTransactionTypePopup(
          setTransactionType: pickType,
          selectedTransactionType: selectedType,
          transactionTypesToShow: shownTypes,
          linkType: offersLinkType ? shownLinkType : null,
          linkTypeSelected: isFeeOrRefund,
          onLinkType: toggleLinkType,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) =>
      withoutTapsWhileSaving(buildPage(context));

  // Whether the transaction can be lent or borrowed. Items, and what is linked to it, would lose their place then, and a
  // new fee or refund its link.
  bool get canBeLent => items == null && !hasLinked && !mustStayLinked;

  // Whether it can belong to a loan. A side of a transfer can, also with fees.
  bool get canBeInLoan =>
      canBeLent || items == null && selectedCategory?.categoryPk == "0" && !mustStayLinked;

  // The category of transfers is none for items, and a side of a transfer is no fee or refund.
  List<String>? get hiddenCategories =>
      items == null && !mustStayLinked ? null : const ["0"];

  // The types that the transaction can have, with the kind of link for Fee or Refund. A new fee or refund is one for good,
  // so it can't be an ordinary transaction.
  List<dynamic> get shownTypes => [
        for (dynamic type
            in getTransactionSpecialTypesToShowGivenInitialTypeWhenAddingTransaction(
                widget.selectedType, isAddedToLoanObjective)) ...[
          if (type == null && !(mustStayLinked && offersLinkType) ||
              type != null &&
                  (canBeLent || type is TransactionSpecialType && isScheduledType(type)))
            type,
          if (type == null && offersLinkType) shownLinkType,
        ]
      ];

  // An income has no price that others can pay, and a new fee or refund has the account of its main transaction.
  @override
  bool get canHavePayers =>
      !selectedIncome && canHaveItems && !mustStayLinked && !isHeld && widget.fromExternalTransaction == null;

  // The add page has the button under More Options, and the edit page has a menu.
  bool get showSplitButton =>
      widget.transaction == null &&
      (items?.showsBox != true ? canHaveItems : items!.shownItems.isEmpty || items!.canMerge);

  // The actions of a saved transaction. One whose items aren't saved yet can only be merged again.
  Widget transactionMenu() {
    bool listsItems = items?.shownItems.isNotEmpty == true;
    bool canSplit = items?.showsBox != true && canHaveItems;
    bool canUndo = items?.showsBox == true && !listsItems;
    if (listsItems && !isItemized) {
      return TransactionMenu(onMerge: items!.canMerge ? mergeItems : null);
    }
    // One that waits for the save of its main transaction can be split. Everything else saves at once.
    if (isHeld) {
      return TransactionMenu(
        onSplit: canSplit ? splitIntoItems : null,
        onUndoSplit: canUndo ? undoSplit : null,
      );
    }
    bool canAdd = !hasLinked && canAddLinked;
    return TransactionMenu(
      onSplit: canSplit ? splitIntoItems : null,
      onUndoSplit: canUndo ? undoSplit : null,
      onMerge: listsItems && items!.canMerge ? mergeItems : null,
      onRefundItems: isItemized && hasItems && items!.canRefundItems
          ? refundItems
          : null,
      // With something linked, the card has both.
      onAddRefund: canAdd ? () => addLinked(TransactionLinkType.refund) : null,
      onAddFee: canAdd ? () => addLinked(TransactionLinkType.fee) : null,
      onDuplicate: () => duplicateAndEdit(useCurrentDate: false),
      onDuplicateNow: () => duplicateAndEdit(useCurrentDate: true),
    );
  }

  // The box of the bank transactions (EA-30), in one of its two places. Null on the page that adds a bank row, whose
  // banner names it, and for an item, whose composite has the box. The other accounts that paid a purchase have boxes of
  // their own (payerBankBoxes).
  Widget? bankBox({required bool inMoreOptions}) {
    Transaction? saved = widget.transaction;
    String? categoryName = (shownSubCategory ?? shownCategory)?.name;
    if (saved == null || isHeld) {
      return widget.fromExternalTransaction != null
          ? null
          : unsavedBankBox(inMoreOptions: inMoreOptions, categoryName: categoryName);
    }
    if (saved.compositeFk != null && !isItemized) return null;
    return ExternalTransactionChip(
      key: ValueKey("bank-box-$inMoreOptions"),
      entry: entryRefOf(saved),
      inMoreOptions: inMoreOptions,
      namesAccount: hasPayers,
      edited: () => entryAsEdited(categoryName: categoryName),
      beforePaying: () async {
        if (!await addTransaction()) return null;
        if (context.mounted) popPage(context);
        // Items that weren't saved yet make it another entry.
        return entryRefOf(lastSaved ?? saved);
      },
    );
  }

  Widget buildPage(BuildContext context) {
    followDateWithCurrency();
    // What a bank row says that the account paid stays, whatever the others paid.
    items?.chargeIsFixed = widget.fromExternalTransaction != null ||
        bankChoice != null ||
        widget.transaction != null &&
            widget.transaction!.walletFk == selectedWalletPk &&
            isLinkedEntry(context, entryRefOf(widget.transaction!));
    pageToItems();
    Color categoryColor = categoryHeaderColor(context, shownCategory);

    Widget transactionTextInput = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.start,
      children: [
        enableDoubleColumn(context)
            ? Container(height: 20)
            : Container(height: 10),
        TitleInput(
          clearWhenUnfocused: true,
          tryToCompleteSearch: true,
          setSelectedTitle: (title) {
            setSelectedTitle(title, setInput: false);
            maybePickDeposits(title);
          },
          titleInputController: _titleInputController,
          setSelectedCategory: setSelectedCategory,
          setSelectedSubCategory: setSelectedSubCategory,
          onUnfocused: titleFinished,
        ),
        if (items?.showsBox == true) itemsBox(),
        Container(height: 14),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 22),
          child: TransactionNotesTextInput(
            noteInputController: _noteInputController,
            setNotesInputFocused: (isFocused) {
              notesInputFocused.value = isFocused;
            },
            setSelectedNoteController: setSelectedNoteController,
            onScanReceipt: canHaveItems && canScanReceipts ? scanReceipt : null,
            scanGreyed: filesToAttach.tooManyToScan,
            onScanAttachment:
                canHaveItems && canScanReceipts ? (link) => scanIntoItems(attachment: link) : null,
            labels: noteLabels,
            filesToAttach: filesToAttach.files.isEmpty
                ? null
                : FilesToAttachRows(
                    attach: filesToAttach,
                    onChanged: () => setState(() {}),
                  ),
          ),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.only(top: 16),
          child: NoteLabelRow(labels: noteLabels, kind: LabelKind.tag),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.only(top: 4),
          child: NoteLabelRow(labels: noteLabels, kind: LabelKind.person),
        ),
      ],
    );

    Widget transactionDetailsParameters = Flexible(
      child: Container(
        constraints: BoxConstraints(maxWidth: 900),
        child: FractionallySizedBox(
          widthFactor: enableDoubleColumn(context) == false ? 1 : 0.95,
          child: Column(
            children: [
              Container(height: 10),
              Padding(
                padding: const EdgeInsetsDirectional.symmetric(horizontal: 10),
                child: AnimatedSwitcher(
                  duration: Duration(milliseconds: 300),
                  child: DateButton(
                    internalPadding: EdgeInsetsDirectional.only(
                        start: 12, bottom: 6, top: 6, end: 8),
                    key: ValueKey(selectedDate.toString()),
                    initialSelectedDate: selectedDate,
                    initialSelectedTime: TimeOfDay(
                        hour: selectedDate.hour, minute: selectedDate.minute),
                    standsOut: dateStandsOut,
                    setSelectedDate: (date) {
                      setState(() {
                        if (date != selectedDate) {
                          dateFromLink = false;
                          dateChosen = true;
                        }
                        selectedDate = date;
                        // A new date moves the whole series.
                        if (repeatDayOn(date, selectedRepeatDay) !=
                            selectedRepeatDay) selectedRepeatDay = null;
                        refreshRepeatEndFromCount();
                      });
                    },
                    setSelectedTime: (time) {
                      setState(() {
                        selectedDate = selectedDate.copyWith(
                            hour: time.hour, minute: time.minute);
                        refreshRepeatEndFromCount();
                      });
                    },
                  ),
                ),
              ),
              enableDoubleColumn(context) == false
                  ? SizedBox(height: 5)
                  : SizedBox.shrink(),
              HorizontalBreakAbove(
                enabled: enableDoubleColumn(context),
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(top: 5),
                  child: SelectChips(
                    allowMultipleSelected: false,
                    wrapped: enableDoubleColumn(context),
                    onLongPress: (item) {
                      openSelectSpecialTransactionTypeInfo();
                    },
                    extraWidgetBefore: Transform.scale(
                      scale: 1.3,
                      child: IconButton(
                        padding: EdgeInsetsDirectional.zero,
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          appStateSettings["outlinedIcons"]
                              ? Icons.info_outlined
                              : Icons.info_outline_rounded,
                          size: 19,
                        ),
                        onPressed: openSelectSpecialTransactionTypeInfo,
                      ),
                    ),
                    items: shownTypes,
                    // Default takes the main transaction off a fee or a refund, so it stays in view.
                    fittingChips: offersLinkType ? 2 : 1,
                    getLabel: (item) {
                      if (item is TransactionLinkType) {
                        return linkTypeName(item);
                      } else if (item is TransactionSpecialType || item == null) {
                        return transactionTypeDisplayToEnum[item]
                                ?.toString()
                                .toLowerCase()
                                .tr() ??
                            "";
                      } else {
                        return "installments".tr();
                      }
                    },
                    onSelected: (item) async {
                      if (item is TransactionLinkType) {
                        toggleLinkType();
                      } else if (item == "installments") {
                        openPopup(
                          context,
                          title: "track-installments".tr(),
                          description: "track-installments-description".tr(),
                          icon: navBarIconsData["goals"]!.iconData,
                          onSubmit: () async {
                            popRoute(context);
                            dynamic result = await startCreatingInstallment(
                                context: context);
                            if (result == true) popRoute(context);
                          },
                          onSubmitLabel: "ok".tr(),
                          onCancel: () {
                            popRoute(context);
                          },
                          onCancelLabel: "cancel".tr(),
                        );
                      } else if (item is TransactionSpecialType ||
                          item == null) {
                        pickType(item);
                      }
                    },
                    getSelected: (item) {
                      if (item is TransactionLinkType) {
                        return isFeeOrRefund;
                      } else if (item == null) {
                        return selectedType == null && !isFeeOrRefund;
                      } else if (item is TransactionSpecialType) {
                        return selectedType == item;
                      } else {
                        return false;
                      }
                    },
                  ),
                ),
              ),
              // Cashcaval: what a fee or a refund is for unfolds right below the types, and the repeat block below that.
              AnimatedExpanded(
                expand: isFeeOrRefund,
                child: MainTransactionRow(
                  type: shownLinkType,
                  target: selectedLinkTarget,
                  loading: selectedLinkTargetPk != null,
                  rowDate: selectedDate,
                  onChoose: pickLinkTarget,
                  // Reached from its main transaction, it would only lead back there.
                  onOpen: reachedFrom == null ? openLinkTarget : null,
                ),
              ),
              RepeatBlock(
                type: selectedType,
                choice: RepeatChoice(
                  periodLength: selectedPeriodLength,
                  reoccurrence: selectedRecurrenceEnum,
                  repeatDay: selectedRepeatDay,
                  endDate: selectedEndDate,
                  count: selectedRepeatCount,
                ),
                date: selectedDate,
                // An occurrence that has already created the next one doesn't decide its day.
                occurrenceDone:
                    widget.transaction?.createdAnotherFutureTransaction == true,
                goalPk: selectedObjectivePk,
                loanPk: selectedObjectiveLoanPk,
                onChanged: (choice, date) => setState(() {
                  selectedPeriodLength = choice.periodLength;
                  selectedRecurrenceEnum = choice.reoccurrence;
                  selectedRepeatDay = choice.repeatDay;
                  selectedEndDate = choice.endDate;
                  selectedRepeatCount = choice.count;
                  selectedDate = date;
                }),
              ),
              // Wallet picker is in Select Amount... consider removing?
              // Cashcaval: the banner names the locked account of a bank row (EA-26).
              Provider.of<AllWallets>(context).activeWith(selectedWalletPk).length <= 1 ||
                      widget.fromExternalTransaction != null
                  ? SizedBox.shrink()
                  : HorizontalBreakAbove(
                      enabled: enableDoubleColumn(context),
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(top: 5),
                        child: AccountChips(
                          wrapped: enableDoubleColumn(context),
                          accounts: Provider.of<AllWallets>(context)
                              .activeWith(selectedWalletPk),
                          pickerAccounts: Provider.of<AllWallets>(context).list,
                          canEdit: true,
                          addButton: true,
                          several: severalAccounts,
                          getSelected: (TransactionWallet? wallet) {
                            return getSelectedWallet(listen: false)?.walletPk ==
                                wallet?.walletPk;
                          },
                          onSelected: (TransactionWallet? wallet) {
                            if (wallet != null)
                              setSelectedWalletPk(wallet.walletPk);
                          },
                        ),
                      ),
                    ),
              ?payersCard(),
              SelectAddedBudget(
                selectedBudgetPk: selectedBudgetPk,
                severalSelected: items?.budget.mixed == true,
                setSelectedBudget: setSelectedBudgetPk,
                horizontalBreak: true,
              ),
              AnimatedExpanded(
                axis: Axis.vertical,
                expand: isAddedToLoanObjective == false,
                child: SelectObjective(
                  setSelectedObjective: setSelectedObjectivePk,
                  selectedObjectivePk: selectedObjectivePk,
                  severalSelected: items?.goal.mixed == true,
                  horizontalBreak: true,
                  objectiveType: ObjectiveType.goal,
                ),
              ),
              if (canBeInLoan)
                SelectObjective(
                  setSelectedObjective: setSelectedLoanObjectivePk,
                  selectedObjectivePk: selectedObjectiveLoanPk,
                  setSelectedIncome: setSelectedIncome,
                  horizontalBreak: true,
                  objectiveType: ObjectiveType.loan,
                ),
              AnimatedExpanded(
                expand: items == null &&
                    selectedBudgetPk != null &&
                    selectedBudgetIsShared == true,
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(top: 5),
                  child: SelectChips(
                    allowMultipleSelected: false,
                    wrapped: enableDoubleColumn(context),
                    items: <String>[...(selectedBudget?.sharedMembers ?? [])],
                    getLabel: (String item) {
                      return getMemberNickname(item);
                    },
                    onSelected: (String item) {
                      setSelectedPayer(item);
                    },
                    getSelected: (String item) {
                      return selectedPayer == item;
                    },
                  ),
                ),
              ),
              enableDoubleColumn(context)
                  ? SizedBox.shrink()
                  : transactionTextInput,
              SizedBox(height: 10),
              AnimatedExpanded(
                expand: showMoreOptions == false &&
                    selectedType == null &&
                    widget.transaction?.paid == false,
                child: Column(
                  children: [
                    HorizontalBreakAbove(
                      enabled: enableDoubleColumn(context),
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(
                          start: 22,
                          end: 22,
                          bottom: 8,
                          top: 5,
                        ),
                        child: SelectIncludeAmount(
                          selectedPaid: selectedPaid,
                          onSwitched: (value) {
                            setState(() {
                              selectedPaid = value;
                            });
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              AnimatedExpanded(
                  expand: showMoreOptions == false &&
                      widget.transaction?.budgetFksExclude != null,
                  child: Column(
                    children: [
                      SelectExcludeBudget(
                        setSelectedExcludedBudgets:
                            setSelectedExcludedBudgetPks,
                        selectedExcludedBudgetPks: selectedExcludedBudgetPks,
                      ),
                    ],
                  )),
              ?linkedCard(),
              if (otherSide != null)
                OtherSideCard(
                  side: otherSide!.$1,
                  linked: otherSide!.$2,
                  onOpen: openOfOtherSide,
                ),
              ?bankBox(inMoreOptions: false),
              ...payerBankBoxes(inMoreOptions: false),
              AnimatedSizeSwitcher(
                child: showMoreOptions == false
                    ? Padding(
                        padding: const EdgeInsetsDirectional.only(top: 5),
                        child: LowKeyButton(
                          key: ValueKey(1),
                          onTap: () {
                            setState(() {
                              showMoreOptions = true;
                            });
                          },
                          text: "more-options".tr(),
                        ),
                      )
                    : Column(
                        key: ValueKey(2),
                        children: [
                          LabeledHorizontalBreak(label: "more-options".tr()),
                          if (!hasLinked && canAddLinked)
                            Padding(
                              padding: const EdgeInsetsDirectional.only(
                                  start: 22, end: 22, bottom: 8, top: 5),
                              child: AddLinkedButtons(onAdd: addLinked),
                            ),
                          ?bankBox(inMoreOptions: true),
                          ...payerBankBoxes(inMoreOptions: true),
                          HorizontalBreakAbove(
                            enabled: enableDoubleColumn(context) &&
                                (selectedType == null || showSplitButton),
                            child: Column(
                              children: [
                                if (selectedType == null)
                                  Padding(
                                    padding: const EdgeInsetsDirectional.only(
                                      start: 22,
                                      end: 22,
                                      bottom: 8,
                                      top: 5,
                                    ),
                                    child: SelectIncludeAmount(
                                      selectedPaid: selectedPaid,
                                      onSwitched: (value) {
                                        setState(() {
                                          selectedPaid = value;
                                        });
                                      },
                                    ),
                                  ),
                                if (showSplitButton) splitButton(),
                              ],
                            ),
                          ),
                          SelectExcludeBudget(
                            setSelectedExcludedBudgets:
                                setSelectedExcludedBudgetPks,
                            selectedExcludedBudgetPks:
                                selectedExcludedBudgetPks,
                          ),
                        ],
                      ),
              ),

              if (appStateSettings["showTransactionPk"] == true ||
                  appStateSettings["showMethodAdded"] == true)
                Padding(
                  padding: const EdgeInsetsDirectional.only(
                      start: 10, end: 10, top: 10),
                  child: Column(
                    children: [
                      if (widget.transaction?.methodAdded != null &&
                          appStateSettings["showMethodAdded"] == true)
                        TextFont(
                          text: "Added via: " +
                              (widget.transaction?.methodAdded?.name
                                      .toString()
                                      .capitalizeFirstofEach ??
                                  ""),
                          fontSize: 13,
                          textColor: getColor(context, "textLight"),
                          textAlign: TextAlign.center,
                          maxLines: 4,
                        ),
                      if (appStateSettings["showTransactionPk"] == true)
                        TextFont(
                          text: widget.transaction?.transactionPk ?? "",
                          fontSize: 13,
                          textColor: getColor(context, "textLight"),
                          textAlign: TextAlign.center,
                          maxLines: 4,
                        ),
                    ],
                  ),
                ),

              widget.transaction == null ||
                      widget.transaction!.sharedDateUpdated == null
                  ? SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsetsDirectional.symmetric(
                          horizontal: 10, vertical: 28),
                      child: TextFont(
                        text: "synced".tr() +
                            " " +
                            getTimeAgo(
                              widget.transaction!.sharedDateUpdated!,
                            ).toLowerCase() +
                            "\n Created by " +
                            (widget.transaction!
                                    .transactionOriginalOwnerEmail ??
                                ""),
                        fontSize: 13,
                        textColor: getColor(context, "textLight"),
                        textAlign: TextAlign.center,
                        maxLines: 4,
                      ),
                    ),
              SizedBox(height: 80),
            ],
          ),
        ),
      ),
    );

    bool enableBalanceTransferTab = widget.transaction == null &&
        widget.templateTransaction == null &&
        // Cashcaval: a transfer has no place for shared files.
        widget.sharedFiles.isEmpty &&
        canBeLent &&
        Provider.of<AllWallets>(context).indexedByPk.keys.length > 1;

    Widget transactionAmountAndCategoryHeader = AnimatedContainer(
      curve: Curves.easeInOut,
      duration: Duration(milliseconds: 300),
      color: categoryColor,
      child: Column(
        children: [
          GestureDetector(
            onLongPress: () async {
              if (enableBalanceTransferTab) {
                await openBottomSheet(
                  context,
                  PopupFramework(
                    hasPadding: false,
                    child: ShowTransactionsBalanceTransferTabSettingToggle(),
                  ),
                );
                setState(() {});
              }
            },
            child: IntrinsicHeight(
              child: Row(
                children: [
                  Flexible(
                    flex: 2,
                    child: IncomeExpenseTabSelector(
                      hasBorderRadius: false,
                      onTabChanged: onIncomeTabChanged,
                      initialTabIsIncome: selectedIncome,
                      syncWithInitial: true,
                      color: categoryColor,
                      unselectedColor: Colors.black.withOpacity(0.2),
                      unselectedLabelColor: Colors.white.withOpacity(0.3),
                      incomeLabel: isAddedToLoanObjective
                          ? "collected".tr()
                          : selectedType == TransactionSpecialType.debt ||
                                  selectedType == TransactionSpecialType.credit
                              ? "borrowed".tr()
                              : selectedCategory?.categoryPk == "0"
                                  ? "incoming".tr()
                                  : null,
                      incomeIconColor: isAddedToLoanObjective ||
                              selectedType == TransactionSpecialType.debt ||
                              selectedType == TransactionSpecialType.credit
                          ? getColor(context, "unPaidOverdue")
                          : null,
                      expenseLabel: isAddedToLoanObjective
                          ? "paid".tr()
                          : selectedType == TransactionSpecialType.debt ||
                                  selectedType == TransactionSpecialType.credit
                              ? "lent".tr()
                              : selectedCategory?.categoryPk == "0"
                                  ? "outgoing".tr()
                                  : null,
                      expenseIconColor: isAddedToLoanObjective ||
                              selectedType == TransactionSpecialType.debt ||
                              selectedType == TransactionSpecialType.credit
                          ? getColor(context, "unPaidUpcoming")
                          : null,
                    ),
                  ),
                  if (appStateSettings["showTransactionsBalanceTransferTab"] ==
                          true &&
                      enableBalanceTransferTab)
                    Flexible(
                      flex: 1,
                      child: Column(
                        children: [
                          Expanded(
                            child: Tappable(
                              color: Colors.black.withOpacity(0.2),
                              onTap: () async {
                                openTransferBalancePopup();
                              },
                              child: ExpenseIncomeSelectorLabel(
                                selectedIncome: false,
                                showIcons: false,
                                label: "transfer".tr(),
                                isIncome: true,
                                customIcon: Icon(
                                  appStateSettings["outlinedIcons"]
                                      ? Icons.swap_horiz_outlined
                                      : Icons.swap_horiz_rounded,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          Row(
            children: [
              Tappable(
                onLongPress: () async {
                  await pushRoute(
                    context,
                    AddCategoryPage(
                      category: selectedCategory,
                      routesToPopAfterDelete: RoutesToPopAfterDelete.One,
                    ),
                  );
                  if (selectedCategory != null) {
                    TransactionCategory category = await database
                        .getCategory(selectedCategory!.categoryPk)
                        .$2;
                    setSelectedCategory(category,
                        setIncome: selectedCategory?.income != category.income);
                  }
                },
                onTap: () async {
                  //resetInitializeBalanceTransfer();
                  await pickingCategory(() => selectCategorySequence(
                    context,
                    suggester: categorySuggester,
                    selectedCategory: pickedCategory,
                    setSelectedCategory: setSelectedCategory,
                    selectedSubCategory: pickedSubCategory,
                    setSelectedSubCategory: setSelectedSubCategory,
                    skipIfSet: false,
                    selectedIncomeInitial: selectedIncome,
                    hideCategoryFks: hiddenCategories,
                  ));
                },
                color: Colors.transparent,
                child: Container(
                  height: 136,
                  padding: const EdgeInsetsDirectional.only(start: 17, end: 20),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      AnimatedSwitcher(
                        duration: Duration(milliseconds: 300),
                        child: shownSuggestion != null && !shownSuggestion!.known
                            ? SuggestedHeaderIcon(
                                key: ValueKey("suggested-" +
                                    shownSuggestion!.option.pk),
                                suggestion: shownSuggestion!,
                                child: CategoryIcon(
                                  tintEnabled: false,
                                  canEditByLongPress: false,
                                  noBackground: true,
                                  margin: EdgeInsetsDirectional.zero,
                                  category: shownCategory,
                                  size: 60,
                                ),
                              )
                            : CategoryIcon(
                          tintEnabled: false,
                          canEditByLongPress: false,
                          noBackground: true,
                          key: ValueKey(shownCategory?.categoryPk ?? ""),
                          category: shownCategory,
                          size: 60,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: CustomContextMenu(
                  buttonItems: [
                    ContextMenuButtonItem(
                      type: ContextMenuButtonType.copy,
                      onPressed: () {
                        ContextMenuController.removeAny();
                        copyAmount(
                          walletsForField(context, selectedAmount,
                              listen: false),
                          (wallets) => convertToMoney(
                            wallets,
                            currencyKey: selectedCurrency?.originalCurrency ??
                                getSelectedWallet(listen: false)?.currency,
                            selectedAmount ?? 0,
                            finalNumber: selectedAmount ?? 0,
                            decimals: selectedCurrency != null
                                ? 2
                                : getSelectedWallet(listen: false)?.decimals,
                          ),
                        );
                      },
                    ),
                    ContextMenuButtonItem(
                      type: ContextMenuButtonType.paste,
                      onPressed: () async {
                        ContextMenuController.removeAny();
                        double? amount = await readAmountFromClipboard();
                        if (amount != null) {
                          amountIsSuggested = false;
                          setSelectedAmount(amount, amount.toString());
                        }
                      },
                    ),
                  ],
                  tappableBuilder: (onLongPress) {
                    return Tappable(
                      key: const ValueKey("transaction-amount"),
                      color: Colors.transparent,
                      onLongPress: onLongPress,
                      onTap: selectAmountPopup,
                      child: Container(
                        padding: const EdgeInsetsDirectional.only(end: 37),
                        height: 136,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(height: 5),
                            AnimatedSwitcher(
                              duration: Duration(milliseconds: 350),
                              child: Align(
                                key: ValueKey(selectedWalletPk.toString() +
                                    selectedAmount.toString() +
                                    (selectedCurrency?.originalCurrency ?? "")),
                                alignment: AlignmentDirectional.centerEnd,
                                child: TextFont(
                                  textAlign: TextAlign.end,
                                  text: convertToMoney(
                                    walletsForField(context, selectedAmount),
                                    selectedAmount ?? 0,
                                    decimals: selectedCurrency != null
                                        ? 2
                                        : getSelectedWallet(listen: true)
                                            ?.decimals,
                                    currencyKey: selectedCurrency
                                            ?.originalCurrency ??
                                        getSelectedWallet(listen: true)
                                            ?.currency,
                                  ),
                                  fontSize: 32,
                                  fontWeight: FontWeight.bold,
                                  maxLines: 1,
                                  autoSizeText: true,
                                ),
                              ),
                            ),
                            if (selectedCurrency != null)
                              AnimatedSwitcher(
                                duration: Duration(milliseconds: 350),
                                child: Align(
                                  key: ValueKey("account-amount"),
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: TextFont(
                                    textAlign: TextAlign.end,
                                    text: accountAmountLine(
                                          walletsForField(context, selectedAmount),
                                          // Nobody charged the whole price to one account.
                                          hasPayers
                                              ? selectedCurrency!.withTypedRate(selectedCurrency!.rate)
                                              : selectedCurrency!,
                                          getSelectedWallet(listen: true)
                                              ?.currency,
                                        ) ??
                                        "",
                                    fontSize: 18,
                                    maxLines: 1,
                                    autoSizeText: true,
                                  ),
                                ),
                              )
                            else
                            Provider.of<AllWallets>(context).activeWith(selectedWalletPk).length <= 1 ||
                                    selectedWalletPk ==
                                        appStateSettings["selectedWalletPk"] ||
                                    ((getSelectedWallet(listen: true)
                                            ?.currency) ==
                                        Provider.of<AllWallets>(context)
                                            .indexedByPk[appStateSettings[
                                                "selectedWalletPk"]]
                                            ?.currency)
                                ? AnimatedSizeSwitcher(
                                    switcherDuration:
                                        Duration(milliseconds: 350),
                                    child: Container(
                                      key: ValueKey(shownSuggestion?.option.name ?? shownCategory?.name ?? ""),
                                      width: double.infinity,
                                      child: TextFont(
                                        textAlign: TextAlign.end,
                                        fontSize: 18,
                                        text: shownSuggestion?.option.name ?? shownCategory?.name ?? "",
                                        maxLines: 2,
                                      ),
                                    ),
                                  )
                                : AnimatedSwitcher(
                                    duration: Duration(milliseconds: 350),
                                    child: Align(
                                      alignment: AlignmentDirectional.centerEnd,
                                      child: TextFont(
                                        textAlign: TextAlign.end,
                                        // At the rate of the date or the fixed rate.
                                        text: convertToMoney(
                                          walletsForField(context, selectedAmount),
                                          transactionAmountInTotal(
                                            Provider.of<AllWallets>(context),
                                            createTransaction(),
                                            rates: watchDatedRatesOf(context),
                                          ).abs(),
                                        ),
                                        fontSize: 18,
                                        maxLines: 1,
                                        autoSizeText: true,
                                      ),
                                    ),
                                  ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
          // The row would move the page while the user looks at a suggestion, which names its subcategory itself.
          if (shownCategory != null &&
              (shownSuggestion == null || !headerNamesCategory(context)))
            SelectSubcategoryChips(
              setSelectedSubCategory: (category) {
                // A subcategory chooses its category too, when that one follows the items.
                selectedSubCategory = shownSubCategory;
                selectedCategory = shownCategory;
                setSelectedSubCategory(category, toggle: true);
              },
              selectedCategoryPk: shownCategory!.categoryPk,
              selectedSubCategoryPk: shownSubCategory?.categoryPk,
              padding: const EdgeInsetsDirectional.only(bottom: 6),
            ),
          if (selectedCurrency != null)
            PaymentRateLine(
              currency: paidInCurrency!,
              payer: hasPayers ? getSelectedWallet(listen: true) : null,
              accountCurrency: getSelectedWallet(listen: true)?.currency ?? "",
              date: selectedDate,
              income: selectedIncome,
              onChanged: (currency) => setState(() {
                setPaidInCurrency(currency);
                selectedCurrencyDay = dayOf(selectedDate);
              }),
            )
          else
            TransactionRateLine(
              transaction: createTransaction(),
              onChanged: setSelectedExchangeRate,
            ),
        ],
      ),
    );

    return WillPopScope(
      onWillPop: () async {
        leave();
        return false;
      },
      child: PageFramework(
        belowAppBarPaddingWhenCenteredTitleSmall: 0,
        resizeToAvoidBottomInset: true,
        title: widget.transaction == null
            ? isAddedToLoanObjective
                ? "add-record".tr()
                : widget.linkTarget != null
                    ? (widget.linkType == TransactionLinkType.fee
                            ? "add-fee"
                            : "add-refund")
                        .tr()
                    : "add-transaction".tr()
            : isAddedToLoanObjective
                ? "edit-record".tr()
                : "edit-transaction".tr(),
        dragDownToDismiss: true,
        onBackButton: leave,
        onDragDownToDismiss: leave,
        actions: [
          widget.transaction != null
              ? Row(
                  children: [
                    IconButton(
                      padding: EdgeInsetsDirectional.all(15),
                      tooltip: "delete-transaction".tr(),
                      onPressed: () async {
                        if (isHeld) return holdRemoved();
                        if (isItemized) {
                          await deleteItemizedPopup(
                            context,
                            widget.transaction!,
                            linked: await linkedRowsOf(
                                database, widget.transaction!.transactionPk),
                            routesToPopAfterDelete: widget.routesToPopAfterDelete,
                          );
                          return;
                        }
                        deleteTransactionPopup(
                          context,
                          transaction: widget.transaction!,
                          category: selectedCategory,
                          routesToPopAfterDelete: widget.routesToPopAfterDelete,
                        );
                      },
                      icon: Icon(appStateSettings["outlinedIcons"]
                          ? Icons.delete_outlined
                          : Icons.delete_rounded),
                    ),
                    transactionMenu(),
                  ],
                )
              : IconButton(
                  padding: EdgeInsetsDirectional.all(15),
                  tooltip: "adding-transactions".tr(),
                  onPressed: () async {
                    await openBottomSheet(
                      context,
                      PopupFramework(
                        title: "adding-transactions".tr(),
                        hasPadding: false,
                        child: AddingTransactionsSettings(),
                      ),
                    );
                    // The sheet's switches skip the global rebuild, so the
                    // page refreshes itself to follow them.
                    if (mounted) setState(() {});
                  },
                  icon: Icon(appStateSettings["outlinedIcons"]
                      ? Icons.more_vert_outlined
                      : Icons.more_vert_rounded),
                )
        ],
        overlay: ValueListenableBuilder<bool>(
          valueListenable: notesInputFocused,
          builder: (context, isFocused, _) =>
              MinimizeKeyboardFABOverlay(isEnabled: isFocused),
        ),
        staticOverlay: Align(
          alignment: AlignmentDirectional.bottomCenter,
          child: BottomButtonBar(
            main: items?.openPayment != null && selectedAmount != null && shownCategory != null
                ? BottomButton(
                    key: const ValueKey("enter-payment"),
                    color: Theme.of(context).colorScheme.tertiaryContainer,
                    textColor: Theme.of(context).colorScheme.onTertiaryContainer,
                    label: "enter-amount".tr(),
                    onTap: () => editPayment(items!.openPayment!),
                  )
                : showsItems && items!.openPayment == null && (selectedCategory != null || !items!.needsCategory)
                ? BottomButton(
                    key: const ValueKey("save-transaction"),
                    disabled: items!.blocker != null,
                    label: items!.blocker?.tr() ??
                        (isHeld
                            ? "done".tr()
                            : widget.transaction != null
                                ? "save-changes".tr()
                                : textAddTransaction ?? ""),
                    onTap: () async {
                      if (isHeld) return finishHeld();
                      bool result = await addTransaction();
                      if (result && context.mounted) popPage(context);
                    },
                  )
                // Comes before the category, which the main transaction can give.
                : isFeeOrRefund && selectedLinkTargetPk == null
                ? BottomButton(
                    key: const ValueKey("choose-main-transaction"),
                    color: Theme.of(context).colorScheme.tertiaryContainer,
                    textColor: Theme.of(context).colorScheme.onTertiaryContainer,
                    label: "choose-main-transaction".tr(),
                    onTap: pickLinkTarget,
                  )
                : selectedCategory == null && (!hasItems || items!.needsCategory)
                ? BottomButton(
                    color: Theme.of(context).colorScheme.tertiaryContainer,
                    textColor:
                        Theme.of(context).colorScheme.onTertiaryContainer,
                    label: "select-category".tr(),
                    onTap: () {
                      pickingCategory(() => selectCategorySequence(
                        context,
                        suggester: categorySuggester,
                        selectedCategory: selectedCategory,
                        setSelectedCategory: setSelectedCategory,
                        selectedSubCategory: selectedSubCategory,
                        setSelectedSubCategory: setSelectedSubCategory,
                        skipIfSet: false,
                        selectedIncomeInitial: selectedIncome,
                        hideCategoryFks: hiddenCategories,
                      ));
                    },
                  )
                : selectedAmount == null
                    ? BottomButton(
                        color: Theme.of(context).colorScheme.tertiaryContainer,
                        textColor:
                            Theme.of(context).colorScheme.onTertiaryContainer,
                        label: "enter-amount".tr(),
                        onTap: () {
                          selectAmountPopup();
                        },
                      )
                    : BottomButton(
                        key: const ValueKey("save-transaction"),
                        disabled: items?.payersExceedTotal == true,
                        label: items?.payersExceedTotal == true
                            ? "payers-exceed-total".tr()
                            : isHeld
                            ? "done".tr()
                            : widget.transaction != null
                                ? "save-changes".tr()
                                : textAddTransaction ?? "",
                        onTap: () async {
                          if (isJustSuggested) return;
                          if (isHeld) return finishHeld();
                          bool result = await addTransaction();
                          if (result && context.mounted) popPage(context);
                        },
                      ),
            side: widget.transaction != null &&
                    !isHeld &&
                    selectedType != null &&
                    (!hasItems || isItemized)
                ? BottomButton(
                    key: const ValueKey("transaction-action"),
                    // With one item left, saving turns it into a plain transaction.
                    disabled: hasItems &&
                        (items!.blocker != null ||
                            items!.draft.items.length < 2 &&
                                items!.draft.notItemized == 0),
                    color: isTransactionActionDealtWith(createTransaction())
                        ? Theme.of(context).colorScheme.tertiaryContainer
                        : null,
                    textColor: isTransactionActionDealtWith(createTransaction())
                        ? Theme.of(context).colorScheme.onTertiaryContainer
                        : null,
                    label: getTransactionActionNameFromType(createTransaction())
                        .tr(),
                    onTap: () async {
                      if (widget.transaction != null && selectedType != null) {
                        await openTransactionActionFromType(
                          context,
                          createTransaction().copyWith(
                              compositeFk:
                                  Value(widget.transaction!.compositeFk)),
                          runBefore: () async {
                            if (!await addTransaction()) return false;
                            if (context.mounted) popPage(context);
                            return true;
                          },
                        );
                      }
                    },
                  )
                : null,
          ),
        ),
        listWidgets: [
          // Cashcaval: the bank row a new transaction is added from (EA-26).
          if (widget.fromExternalTransaction != null)
            ExternalAddBanner(source: widget.fromExternalTransaction!),
          enableDoubleColumn(context) == false
              ? transactionAmountAndCategoryHeader
              : SizedBox.shrink(),
          enableDoubleColumn(context)
              ? SizedBox(height: 50)
              : SizedBox.shrink(),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              enableDoubleColumn(context) == false
                  ? SizedBox.shrink()
                  : Flexible(
                      child: Container(
                        constraints: BoxConstraints(maxWidth: 900),
                        padding: const EdgeInsets.only(bottom: 80),
                        child: Column(
                          children: [
                            Padding(
                              padding: const EdgeInsetsDirectional.symmetric(
                                  horizontal: 13),
                              child: ClipRRect(
                                child: transactionAmountAndCategoryHeader,
                                borderRadius:
                                    BorderRadiusDirectional.circular(15),
                              ),
                            ),
                            transactionTextInput,
                          ],
                        ),
                      ),
                    ),
              transactionDetailsParameters,
            ],
          ),
        ],
      ),
    );
  }
}

class SelectIncludeAmount extends StatelessWidget {
  const SelectIncludeAmount(
      {required this.selectedPaid, required this.onSwitched, super.key});
  final bool selectedPaid;
  final Function(bool) onSwitched;

  @override
  Widget build(BuildContext context) {
    return SettingsContainerSwitch(
      icon: selectedPaid
          ? appStateSettings["outlinedIcons"]
              ? Icons.check_circle_outlined
              : Icons.check_circle_rounded
          : appStateSettings["outlinedIcons"]
              ? Icons.cancel_outlined
              : Icons.cancel_rounded,
      title: "include-amount".tr(),
      enableBorderRadius: true,
      backgroundColor:
          Theme.of(context).colorScheme.secondaryContainer.withOpacity(0.7),
      initialValue: selectedPaid,
      onSwitched: onSwitched,
    );
  }
}

class SelectedWalletButton extends StatelessWidget {
  const SelectedWalletButton({
    Key? key,
    required this.onTap,
    required this.selectedWalletName,
  }) : super(key: key);
  final VoidCallback onTap;
  final String selectedWalletName;
  @override
  Widget build(BuildContext context) {
    return Tappable(
      onTap: onTap,
      borderRadius: 10,
      child: Padding(
        padding:
            const EdgeInsetsDirectional.symmetric(horizontal: 20, vertical: 6),
        child: Row(
          children: [
            ButtonIcon(
              onTap: onTap,
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.account_balance_wallet_outlined
                  : Icons.account_balance_wallet_rounded,
              size: 41,
            ),
            SizedBox(width: 15),
            Expanded(
              child: TextFont(
                text: selectedWalletName,
                fontWeight: FontWeight.bold,
                fontSize: 26,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class DateButton extends StatefulWidget {
  const DateButton({
    Key? key,
    required this.initialSelectedDate,
    required this.initialSelectedTime,
    required this.setSelectedDate,
    required this.setSelectedTime,
    this.internalPadding =
        const EdgeInsetsDirectional.only(start: 20, top: 6, bottom: 6, end: 4),
    this.timeBackgroundColor,
    this.standsOut,
  }) : super(key: key);
  // Cashcaval: returns whether to mark a day with an orange calendar. Null marks none.
  final bool Function(DateTime date)? standsOut;
  final DateTime initialSelectedDate;
  final TimeOfDay initialSelectedTime;
  final Function(DateTime) setSelectedDate;
  final Function(TimeOfDay) setSelectedTime;
  final EdgeInsetsDirectional internalPadding;
  final Color? timeBackgroundColor;

  @override
  State<DateButton> createState() => _DateButtonState();
}

class _DateButtonState extends State<DateButton> {
  late DateTime selectedDate = widget.initialSelectedDate;
  late TimeOfDay selectedTime = widget.initialSelectedTime;

  @override
  Widget build(BuildContext context) {
    String wordedDate = getWordedDateShortMore(selectedDate,
        includeYear: selectedDate.year != DateTime.now().year);
    String wordedDateShort = getWordedDateShort(selectedDate,
        includeYear: selectedDate.year != DateTime.now().year);
    bool marked = widget.standsOut?.call(selectedDate) == true;

    return Tappable(
      color: Colors.transparent,
      onLongPress: () {
        if (DateTime(
              selectedDate.year,
              selectedDate.month,
              selectedDate.day,
              selectedTime.hour,
              selectedTime.minute,
            ) !=
            DateTime(
              DateTime.now().year,
              DateTime.now().month,
              DateTime.now().day,
              DateTime.now().hour,
              DateTime.now().minute,
            )) {
          openSnackbar(
            SnackbarMessage(
              title: "date-reset".tr(),
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.today_outlined
                  : Icons.today_rounded,
              description: "set-to-current-date-and-time".tr(),
            ),
          );
        }
        widget.setSelectedDate(DateTime.now());
        widget.setSelectedTime(TimeOfDay.now());
        setState(() {
          selectedDate = DateTime.now();
          selectedTime = TimeOfDay.now();
        });
      },
      onTap: () async {
        final DateTime picked =
            (await showCustomDatePicker(context, selectedDate) ?? selectedDate);
        setState(() {
          selectedDate = selectedDate.copyWith(
            year: picked.year,
            month: picked.month,
            day: picked.day,
            hour: selectedTime.hour,
            minute: selectedTime.minute,
          );
        });
        widget.setSelectedDate(selectedDate);
      },
      borderRadius: 10,
      child: Padding(
        padding: widget.internalPadding,
        child: Row(
          children: [
            IgnorePointer(
              child: ButtonIcon(
                onTap: () {},
                icon: appStateSettings["outlinedIcons"]
                    ? Icons.calendar_month_outlined
                    : Icons.calendar_month_rounded,
                size: 41,
                color: marked ? getColor(context, "warningOrange") : null,
                iconColor: marked ? Colors.black : null,
              ),
            ),
            SizedBox(width: 15),
            Expanded(
              child: TextFont(
                text: wordedDate,
                fontWeight: FontWeight.bold,
                fontSize: 23,
                minFontSize: 18,
                maxLines: 1,
                autoSizeText: true,
                overflowReplacement: TextFont(
                  text: wordedDateShort,
                  fontWeight: FontWeight.bold,
                  fontSize: 23,
                  minFontSize: 15,
                  maxLines: 1,
                  autoSizeText: true,
                ),
              ),
            ),
            SizedBox(width: 10),
            Tappable(
              color: Colors.transparent,
              onTap: () async {
                TimeOfDay? newTime = await showCustomTimePicker(
                  context,
                  selectedTime,
                );
                if (newTime != null) {
                  setState(() {
                    selectedTime = newTime;
                  });
                }
                widget.setSelectedTime(newTime ?? selectedTime);
              },
              borderRadius: 5,
              child: Padding(
                padding: const EdgeInsetsDirectional.all(4),
                child: TimeDigits(
                  timeOfDay: TimeOfDay(
                    hour: selectedTime.hour,
                    minute: selectedTime.minute,
                  ),
                  backgroundColor: widget.timeBackgroundColor,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Returns how many title suggestions the title sheet shows: three when
/// Suggested Titles is set to up to three, otherwise one.
int titleSuggestionLimit(Map<String, dynamic> settings) {
  return settings["initialPromptRecommendedTitles"] == 1 ? 3 : 1;
}

class SelectTitle extends StatefulWidget {
  SelectTitle({
    Key? key,
    required this.setSelectedTitle,
    required this.setSelectedNote,
    required this.setSelectedCategory,
    required this.setSelectedSubCategory,
    required this.setSelectedDateTime,
    this.selectedTitle,
    this.selectedDate,
    required this.noteInputController,
    required this.setSelectedNoteController,
    this.noteLabels,
    this.next,
    this.disableAskForNote = false,
    this.nextLabel,
    this.customTitleInputWidgetBuilder,
    this.onScanReceipt,
    this.scanGreyed = false,
  }) : super(key: key);
  final Function(String) setSelectedTitle;
  final Function(String) setSelectedNote;
  final Function(TransactionCategory) setSelectedCategory;
  final Function(TransactionCategory) setSelectedSubCategory;
  final Function(DateTime) setSelectedDateTime;
  final String? selectedTitle;
  final DateTime? selectedDate;
  final TextEditingController noteInputController;
  final dynamic Function(String, {bool setInput}) setSelectedNoteController;
  // The tags and people the note names, when the page keeps them.
  final NoteLabels? noteLabels;
  final VoidCallback? next;
  final bool disableAskForNote;
  // The label of the button that leads to the next step.
  final String? nextLabel;
  final Widget Function(FocusNode enterTitleFocus)?
      customTitleInputWidgetBuilder;
  // Runs once the button that scans a receipt has closed the sheet. Without it, there is no such button.
  final VoidCallback? onScanReceipt;
  // Whether that button looks disabled. A tap still calls onScanReceipt, which says why.
  final bool scanGreyed;

  @override
  _SelectTitleState createState() => _SelectTitleState();
}

class _SelectTitleState extends State<SelectTitle> {
  int selectedIndex = 0;
  String selectedText = "";
  TransactionAssociatedTitleWithCategory? selectedAssociatedTitle;
  // Holds the suggestions after the first when Suggested Titles is set to up to three.
  List<TransactionAssociatedTitleWithCategory> moreSuggestions = [];
  DateTime selectedDateTime = DateTime.now();
  bool customDateTimeSelected = false;
  bool get foundFromCategory => isFromCategory(selectedAssociatedTitle);

  bool isFromCategory(TransactionAssociatedTitleWithCategory? suggestion) {
    return suggestion?.type == TitleType.CategoryName ||
        suggestion?.type == TitleType.SubCategoryName;
  }

  /// Builds the tappable row of [suggestion]. A tap picks it and closes the
  /// title sheet.
  Widget suggestionRow(TransactionAssociatedTitleWithCategory suggestion) {
    void pick() {
      selectedAssociatedTitle = suggestion;
      selectTitle();
    }

    return Padding(
      padding: EdgeInsetsDirectional.only(top: 13),
      child: Tappable(
        borderRadius: 15,
        color: Colors.transparent,
        onTap: pick,
        child: Row(
          children: [
            CategoryIcon(
              categoryPk: "-1",
              size: 40,
              category: suggestion.category,
              margin: EdgeInsetsDirectional.zero,
              onTap: pick,
            ),
            SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(
                    text: suggestion.category.name,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                  if (!isFromCategory(suggestion))
                    TextFont(
                      text: "",
                      richTextSpan: generateSpans(
                        context: context,
                        fontSize: 16,
                        mainText: suggestion.title.title,
                        boldedText: suggestion.partialTitleString,
                      ),
                    ),
                ],
              ),
            )
          ],
        ),
      ),
    );
  }

  FocusNode enterTitleFocus = FocusNode();

  @override
  void dispose() {
    enterTitleFocus.dispose();
    super.dispose();
  }

  @override
  void initState() {
    if (widget.selectedDate != null) {
      selectedDateTime = widget.selectedDate ?? DateTime.now();
      customDateTimeSelected = true;
    }

    super.initState();
  }

  void selectTitle() async {
    if (selectedAssociatedTitle?.category != null) {
      if (selectedAssociatedTitle?.type == TitleType.SubCategoryName ||
          selectedAssociatedTitle?.category.mainCategoryPk != null) {
        if (selectedAssociatedTitle!.category.mainCategoryPk != null) {
          widget.setSelectedCategory(await database.getCategoryInstance(
              selectedAssociatedTitle!.category.mainCategoryPk!));
          widget.setSelectedSubCategory(selectedAssociatedTitle!.category);
        }
      } else {
        widget.setSelectedCategory(selectedAssociatedTitle!.category);
      }

      if (foundFromCategory == false)
        widget.setSelectedTitle(selectedAssociatedTitle?.title.title ?? "");
      else
        widget.setSelectedTitle("");
    }

    popRoute(context);
    if (widget.next != null) {
      widget.next!();
    }
  }

  void resetTitleSearch() {
    setState(() {
      selectedAssociatedTitle = null;
      moreSuggestions = [];
    });
    // Update the size of the bottom sheet
    Future.delayed(Duration(milliseconds: 300), () {
      bottomSheetControllerGlobal.snapToExtent(0);
    });
  }

  // The buttons at the end of the title's line, or null without any.
  Widget? titleButtons() {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    List<Widget> buttons = [
      if (widget.onScanReceipt != null)
        Opacity(
          opacity: widget.scanGreyed ? 0.45 : 1,
          child: PopupTitleButton(
            key: const ValueKey("title-sheet-scan-receipt"),
            iconData: outlined
                ? Icons.document_scanner_outlined
                : Icons.document_scanner_rounded,
            tooltip: "scan-receipt".tr(),
            onPressed: () {
              popRoute(context);
              widget.onScanReceipt!();
            },
          ),
        ),
      if (!customDateTimeSelected &&
          appStateSettings["askForDateTimeWithTitle"] != false)
        PopupTitleButton(
          key: const ValueKey("title-sheet-date"),
          iconData: outlined
              ? Icons.calendar_month_outlined
              : Icons.calendar_month_rounded,
          tooltip: "select-date".tr(),
          onPressed: pickDateAndTime,
        ),
    ];
    return buttons.isEmpty
        ? null
        : Row(mainAxisSize: MainAxisSize.min, spacing: 5, children: buttons);
  }

  Future<void> pickDateAndTime() async {
    DateTime? dateTimeSelected =
        await selectDateAndTimeSequence(context, selectedDateTime);
    if (dateTimeSelected != null) {
      setState(() {
        customDateTimeSelected = true;
        selectedDateTime = dateTimeSelected;
      });
      widget.setSelectedDateTime(selectedDateTime);
    }
    // Update the size of the bottom sheet
    Future.delayed(Duration(milliseconds: 100), () {
      bottomSheetControllerGlobal.snapToExtent(0);
      enterTitleFocus.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      // The line of the title stays when it has a button.
      title: customDateTimeSelected == true &&
              widget.onScanReceipt == null &&
              getPlatform() == PlatformOS.isAndroid &&
              getIsFullScreen(context)
          ? null
          : "enter-title".tr(),
      titleAction: titleButtons(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          AnimatedExpanded(
            expand: customDateTimeSelected,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 13),
              child: AnimatedSwitcher(
                duration: Duration(milliseconds: 300),
                child: DateButton(
                  internalPadding: EdgeInsetsDirectional.zero,
                  key: ValueKey(selectedDateTime.toString()),
                  initialSelectedDate: selectedDateTime,
                  initialSelectedTime: TimeOfDay(
                      hour: selectedDateTime.hour,
                      minute: selectedDateTime.minute),
                  standsOut: (date) => unusualDate(date) != null,
                  setSelectedDate: (date) {
                    selectedDateTime = date;
                    widget.setSelectedDateTime(selectedDateTime);
                    enterTitleFocus.requestFocus();
                  },
                  setSelectedTime: (time) {
                    selectedDateTime = selectedDateTime.copyWith(
                        hour: time.hour, minute: time.minute);
                    widget.setSelectedDateTime(selectedDateTime);
                    enterTitleFocus.requestFocus();
                  },
                  timeBackgroundColor: (appStateSettings["materialYou"]
                      ? Theme.of(context).colorScheme.secondaryContainer
                      : getColor(context, "canvasContainer")),
                ),
              ),
            ),
          ),
          ...(widget.customTitleInputWidgetBuilder != null
              ? [widget.customTitleInputWidgetBuilder!(enterTitleFocus)]
              : [
                  TextInput(
                    icon: appStateSettings["outlinedIcons"]
                        ? Icons.title_outlined
                        : Icons.title_rounded,
                    initialValue: widget.selectedTitle,
                    autoFocus: true,
                    focusNode: enterTitleFocus,
                    onEditingComplete: selectTitle,
                    onChanged: (text) async {
                      selectedText = text;
                      widget.setSelectedTitle(text.trim());

                      if (text.trim() == "" || text.trim().length < 2) {
                        resetTitleSearch();
                        return;
                      }

                      List<TransactionAssociatedTitleWithCategory>
                          suggestions =
                          await database.getSimilarAssociatedTitles(
                              title: text,
                              limit: titleSuggestionLimit(appStateSettings));
                      TransactionAssociatedTitleWithCategory?
                          selectedTitleLocal = suggestions.firstOrNull;

                      if (selectedTitleLocal != null) {
                        // Update the size of the bottom sheet
                        Future.delayed(Duration(milliseconds: 100), () {
                          bottomSheetControllerGlobal.snapToExtent(0);
                        });
                        setState(() {
                          selectedAssociatedTitle = selectedTitleLocal;
                          moreSuggestions = suggestions.skip(1).toList();
                        });
                      } else {
                        resetTitleSearch();
                      }
                    },
                    labelText: "title-placeholder".tr(),
                    padding: EdgeInsetsDirectional.zero,
                  ),
                  AnimatedSizeSwitcher(
                    sizeDuration: Duration(milliseconds: 400),
                    sizeCurve: Curves.easeInOut,
                    child: selectedAssociatedTitle == null
                        ? Container(
                            key: ValueKey(0),
                          )
                        : Column(
                            key: ValueKey(
                                selectedAssociatedTitle?.category.categoryPk),
                            children: [
                              suggestionRow(selectedAssociatedTitle!),
                              for (TransactionAssociatedTitleWithCategory suggestion
                                  in moreSuggestions)
                                suggestionRow(suggestion),
                            ],
                          ),
                  ),
                  if (widget.disableAskForNote == false &&
                          getIsFullScreen(context) ||
                      appStateSettings["askForTransactionNoteWithTitle"])
                    Padding(
                      padding: const EdgeInsetsDirectional.only(top: 13),
                      child: Container(
                        child: TransactionNotesTextInput(
                          noteInputController: widget.noteInputController,
                          setNotesInputFocused: (isFocused) {},
                          setSelectedNoteController: (note,
                              {bool setInput = true}) {
                            widget.setSelectedNoteController(note,
                                setInput: setInput);
                          },
                          labels: widget.noteLabels,
                        ),
                      ),
                    ),
                  // AnimatedSwitcher(
                  //   duration: Duration(milliseconds: 300),
                  //   child: CategoryIcon(
                  //     key: ValueKey(selectedCategory?.categoryPk ?? ""),
                  //     margin: EdgeInsetsDirectional.zero,
                  //     categoryPk: selectedCategory?.categoryPk ?? 0,
                  //     size: 55,
                  //     onTap: () {
                  //       openBottomSheet(
                  //         context,
                  //         PopupFramework(
                  //           title: "select-category".tr(),
                  //           child: SelectCategory(
                  //             setSelectedCategory: (TransactionCategory category) {
                  //               widget.setSelectedCategory(category);
                  //               setState(() {
                  //                 selectedCategory = category;
                  //               });
                  //             },
                  //           ),
                  //         ),
                  //       );
                  //     },
                  //   ),
                  // ),
                  SizedBox(height: 15),
                  widget.next != null
                      ? Button(
                          label: widget.nextLabel ?? "select-category".tr(),
                          onTap: () {
                            popRoute(context);
                            if (widget.next != null) {
                              widget.next!();
                            }
                          },
                        )
                      : SizedBox.shrink(),
                ])
        ],
      ),
    );
  }
}

// class SelectTag extends StatefulWidget {
//   SelectTag({Key? key, this.setSelectedCategory}) : super(key: key);
//   final Function(TransactionCategoryOld)? setSelectedCategory;

//   @override
//   _SelectTagState createState() => _SelectTagState();
// }

// class _SelectTagState extends State<SelectTag> {
//   int selectedIndex = 0;
//   @override
//   Widget build(BuildContext context) {
//     return Padding(
//       padding: const EdgeInsetsDirectional.only(bottom: 8.0),
//       child: Center(
//         child: Wrap(
//           alignment: WrapAlignment.center,
//           spacing: 10,
//           children: listTag()
//               .asMap()
//               .map(
//                 (index, tag) => MapEntry(
//                   index,
//                   TagIcon(
//                     tag: tag,
//                     size: 17,
//                     onTap: () {},
//                   ),
//                 ),
//               )
//               .values
//               .toList(),
//         ),
//       ),
//     );
//   }
// }

class SelectText extends StatefulWidget {
  SelectText({
    Key? key,
    required this.setSelectedText,
    this.selectedText,
    this.labelText = "",
    this.next,
    this.nextWithInput,
    this.placeholder,
    this.icon,
    this.autoFocus = true,
    this.readOnly = false,
    this.textCapitalization = TextCapitalization.none,
    this.requestLateAutoFocus = false,
    this.popContext = true,
    this.popContextWhenSet = false,
    this.inputFormatters,
    this.backgroundColor,
    this.widgetBeside,
    required this.buttonLabel,
    this.maxLength,
    this.enableButton = true,
  }) : super(key: key);
  final Function(String) setSelectedText;
  final String? selectedText;
  final VoidCallback? next;
  final Function(String)? nextWithInput;
  final String labelText;
  final String? placeholder;
  final IconData? icon;
  final bool autoFocus;
  final bool readOnly;
  final TextCapitalization textCapitalization;
  final bool requestLateAutoFocus;
  final bool popContext;
  final bool popContextWhenSet;
  final List<TextInputFormatter>? inputFormatters;
  final Color? backgroundColor;
  final Widget? widgetBeside;
  final String? buttonLabel;
  final int? maxLength;
  final bool enableButton;

  @override
  _SelectTextState createState() => _SelectTextState();
}

class _SelectTextState extends State<SelectText> {
  String? input = "";
  late FocusNode _focusNode;

  @override
  void initState() {
    super.initState();
    input = widget.selectedText;
    _focusNode = new FocusNode();
    if (widget.requestLateAutoFocus)
      Future.delayed(Duration(milliseconds: 250), () {
        _focusNode.requestFocus();
      });
  }

  onEditingComplete() {
    widget.setSelectedText(input ?? "");
    if (widget.popContext) {
      popRoute(context, input);
    }
    if (widget.next != null) {
      widget.next!();
    }
    if (widget.nextWithInput != null) {
      widget.nextWithInput!(input ?? "");
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: TextInput(
                maxLength: widget.maxLength,
                backgroundColor: widget.backgroundColor,
                inputFormatters: widget.inputFormatters,
                focusNode: _focusNode,
                textCapitalization: widget.textCapitalization,
                icon: widget.icon != null
                    ? widget.icon
                    : appStateSettings["outlinedIcons"]
                        ? Icons.title_outlined
                        : Icons.title_rounded,
                initialValue: widget.selectedText,
                autoFocus: widget.autoFocus,
                readOnly: widget.readOnly,
                onEditingComplete: onEditingComplete,
                onChanged: (text) {
                  input = text;
                  widget.setSelectedText(input!);
                  if (widget.popContextWhenSet) {
                    popRoute(context, input);
                  }
                },
                labelText: widget.placeholder ?? widget.labelText,
                padding: EdgeInsetsDirectional.zero,
              ),
            ),
            if (widget.widgetBeside != null) widget.widgetBeside!,
          ],
        ),
        SizedBox(
          height: widget.buttonLabel != null ? 15 : 5,
        ),
        if (widget.buttonLabel != null)
          Button(
            label: widget.buttonLabel ?? "",
            onTap: onEditingComplete,
            disabled: !widget.enableButton,
          ),
      ],
    );
  }
}

class EnterTextButton extends StatefulWidget {
  const EnterTextButton({
    Key? key,
    required this.title,
    required this.placeholder,
    this.defaultValue,
    required this.setSelectedText,
    this.icon,
  }) : super(key: key);

  final String title;
  final String placeholder;
  final String? defaultValue;
  final Function(String) setSelectedText;
  final IconData? icon;

  @override
  State<EnterTextButton> createState() => _EnterTextButtonState();
}

class _EnterTextButtonState extends State<EnterTextButton> {
  late TextEditingController _textController;

  @override
  void initState() {
    super.initState();
    if (widget.defaultValue != null) {
      _textController = new TextEditingController(text: widget.defaultValue);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 19),
      child: Tappable(
        color: getColor(context, "canvasContainer"),
        onTap: () {
          openBottomSheet(
            context,
            popupWithKeyboard: true,
            PopupFramework(
              title: widget.title,
              child: SelectText(
                setSelectedText: (text) {
                  setTextInput(_textController, text);
                  widget.setSelectedText(text);
                },
                labelText: widget.title,
                selectedText: _textController.text,
                placeholder: widget.placeholder,
                buttonLabel: null,
              ),
            ),
          );
        },
        borderRadius: 15,
        child: IgnorePointer(
          child: TextInput(
            padding: EdgeInsetsDirectional.zero,
            readOnly: true,
            labelText: widget.placeholder,
            icon: widget.icon,
            controller: _textController,
          ),
        ),
      ),
    );
  }
}

Future<bool> addAssociatedTitles(
    String selectedTitle, TransactionCategory selectedCategory) async {
  if (appStateSettings["autoAddAssociatedTitles"]) {
    try {
      TransactionAssociatedTitleWithCategory? foundTitle =
          (await database.getSimilarAssociatedTitles(
        title: selectedTitle,
        limit: 1,
        ignoreDiacritics: false,
      ))
              .firstOrNull;

      if (foundTitle?.type == TitleType.CategoryName ||
          foundTitle?.type == TitleType.SubCategoryName) {
        return false;
      }

      if (foundTitle != null &&
          (foundTitle.category.categoryPk == selectedCategory.categoryPk ||
              foundTitle.category.mainCategoryPk ==
                  selectedCategory.categoryPk) &&
          (foundTitle.partialTitleString?.trim() == selectedTitle.trim() ||
              (foundTitle.partialTitleString == null &&
                  foundTitle.title.title.trim() == selectedTitle.trim()))) {
        // If there is an existing title, move to top
        print("Already has this title, moving to top");

        // This is more efficient than shifting the associated title since this uses batching
        await database.deleteAssociatedTitle(
            foundTitle.title.associatedTitlePk, foundTitle.title.order);
        int length = await database.getAmountOfAssociatedTitles();
        await database.createOrUpdateAssociatedTitle(
            foundTitle.title.copyWith(order: length));
        return true;
      } else {
        // If there is no existing title, create one
        print("Creating new associated title");
        int length = await database.getAmountOfAssociatedTitles();
        await database.createOrUpdateAssociatedTitle(
          insert: true,
          TransactionAssociatedTitle(
            archived: false,
            associatedTitlePk: "-1",
            categoryFk: selectedCategory.categoryPk,
            isExactMatch: false,
            title: selectedTitle.trim(),
            dateCreated: DateTime.now(),
            dateTimeModified: null,
            order: length,
          ),
        );
      }
    } catch (e) {
      print("Error adding associated title: " + errorForLog(e));
    }
  }
  return true;
}

class SelectAddedBudget extends StatefulWidget {
  const SelectAddedBudget({
    required this.setSelectedBudget,
    this.selectedBudgetPk,
    this.severalSelected = false,
    this.extraHorizontalPadding,
    this.wrapped,
    this.horizontalBreak,
    super.key,
  });
  final Function(Budget?, {bool isSharedBudget}) setSelectedBudget;
  final String? selectedBudgetPk;
  // Whether the items of the transaction have different budgets. No chip is selected then.
  final bool severalSelected;
  final double? extraHorizontalPadding;
  final bool? wrapped;
  final bool? horizontalBreak;

  @override
  State<SelectAddedBudget> createState() => _SelectAddedBudgetState();
}

class _SelectAddedBudgetState extends State<SelectAddedBudget> {
  late String? selectedBudgetPk = widget.selectedBudgetPk;

  @override
  void didUpdateWidget(covariant SelectAddedBudget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (selectedBudgetPk != widget.selectedBudgetPk) {
      setState(() {
        selectedBudgetPk = widget.selectedBudgetPk;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Budget>>(
      stream: database.watchAllAddableBudgets(),
      builder: (context, snapshot) {
        if (snapshot.hasData) {
          List<Budget> budgets = activeOrSelected(snapshot.data!,
              isArchived: (budget) => budget.archived,
              isSelected: (budget) => budget.budgetPk == selectedBudgetPk);
          if (budgets.length <= 0) return Container();
          return HorizontalBreakAbove(
            enabled:
                enableDoubleColumn(context) && widget.horizontalBreak == true,
            child: Padding(
                padding: const EdgeInsetsDirectional.only(top: 5),
                child: BrowsableChips(
                         title: "budgets".tr(),
                  allowMultipleSelected: false,
                  wrapped: widget.wrapped ?? enableDoubleColumn(context),
                  extraHorizontalPadding: widget.extraHorizontalPadding,
                  onLongPress: (Budget? item) {
                    pushRoute(
                      context,
                      AddBudgetPage(
                        budget: item,
                        routesToPopAfterDelete:
                            RoutesToPopAfterDelete.PreventDelete,
                      ),
                    );
                  },
                  extraWidgetAfter: SelectChipsAddButtonExtraWidget(
                    openPage: AddBudgetPage(
                      isAddedOnlyBudget: true,
                      routesToPopAfterDelete: RoutesToPopAfterDelete.One,
                    ),
                  ),
                  items: [null, ...budgets],
                  getLabel: (Budget? item) {
                    return item?.name ?? "no-budget".tr();
                  },
                  onSelected: (Budget? item) {
                    widget.setSelectedBudget(
                      item,
                      isSharedBudget: item?.sharedKey != null,
                    );
                    setState(() {
                      selectedBudgetPk = item?.budgetPk;
                    });
                  },
                  getSelected: (Budget? item) {
                    return !widget.severalSelected &&
                        selectedBudgetPk == item?.budgetPk;
                  },
                  getCustomBorderColor: (Budget? item) {
                    return dynamicPastel(
                      context,
                      lightenPastel(
                        HexColor(
                          item?.colour,
                          defaultColor: Theme.of(context).colorScheme.primary,
                        ),
                        amount: 0.3,
                      ),
                      amount: 0.4,
                    );
                  },
                )),
          );
        } else {
          return Container();
        }
      },
    );
  }
}

class SelectObjective extends StatefulWidget {
  const SelectObjective({
    required this.setSelectedObjective,
    this.selectedObjectivePk,
    this.severalSelected = false,
    this.extraHorizontalPadding,
    this.wrapped,
    this.horizontalBreak = false,
    required this.objectiveType,
    this.setSelectedIncome,
    super.key,
  });
  final Function(String?) setSelectedObjective;
  final String? selectedObjectivePk;
  // Whether the items of the transaction have different goals. No chip is selected then.
  final bool severalSelected;
  final double? extraHorizontalPadding;
  final bool? wrapped;
  final bool horizontalBreak;
  final ObjectiveType objectiveType;
  final Function(bool isIncome)? setSelectedIncome;

  @override
  State<SelectObjective> createState() => _SelectObjectiveState();
}

class _SelectObjectiveState extends State<SelectObjective> {
  late String? selectedObjectivePk = widget.selectedObjectivePk;

  @override
  void didUpdateWidget(covariant SelectObjective oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (selectedObjectivePk != widget.selectedObjectivePk) {
      setState(() {
        selectedObjectivePk = widget.selectedObjectivePk;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Objective>>(
      stream: database.watchAllObjectives(
          objectiveType: widget.objectiveType, archivedLast: true),
      builder: (context, snapshot) {
        if (snapshot.hasData) {
          List<Objective> objectives = activeOrSelected(snapshot.data!,
              isArchived: (objective) => objective.archived,
              isSelected: (objective) =>
                  objective.objectivePk == selectedObjectivePk);
          if (objectives.length <= 0) return Container();
          return HorizontalBreakAbove(
            enabled:
                enableDoubleColumn(context) && widget.horizontalBreak == true,
            child: Padding(
                padding: const EdgeInsetsDirectional.only(top: 5),
                child: BrowsableChips(
                  title: (widget.objectiveType == ObjectiveType.loan ? "loans" : "goals").tr(),
                  allowMultipleSelected: false,
                  wrapped: widget.wrapped ?? enableDoubleColumn(context),
                  extraHorizontalPadding: widget.extraHorizontalPadding,
                  onLongPress: (Objective? item) {
                    pushRoute(
                      context,
                      AddObjectivePage(
                        objective: item,
                        routesToPopAfterDelete:
                            RoutesToPopAfterDelete.PreventDelete,
                        objectiveType: widget.objectiveType,
                      ),
                    );
                  },
                  extraWidgetAfter: SelectChipsAddButtonExtraWidget(
                    openPage: AddObjectivePage(
                      objectiveType: widget.objectiveType,
                      routesToPopAfterDelete: RoutesToPopAfterDelete.One,
                    ),
                  ),
                  items: [null, ...objectives],
                  getLabel: (Objective? item) {
                    return item?.name ??
                        (widget.objectiveType == ObjectiveType.loan
                            ? "no-loan".tr()
                            : "no-goal".tr());
                  },
                  onSelected: (Objective? item) {
                    widget.setSelectedObjective(
                      item?.objectivePk,
                    );
                    if (item?.type == ObjectiveType.loan &&
                        widget.setSelectedIncome != null) {
                      widget.setSelectedIncome!(item?.income ?? false);
                    }
                    setState(() {
                      selectedObjectivePk = item?.objectivePk;
                    });
                  },
                  getSelected: (Objective? item) {
                    return !widget.severalSelected &&
                        selectedObjectivePk == item?.objectivePk;
                  },
                  getCustomBorderColor: (Objective? item) {
                    return dynamicPastel(
                      context,
                      lightenPastel(
                        HexColor(
                          item?.colour,
                          defaultColor: Theme.of(context).colorScheme.primary,
                        ),
                        amount: 0.3,
                      ),
                      amount: 0.4,
                    );
                  },
                )),
          );
        } else {
          return Container();
        }
      },
    );
  }
}

class SelectExcludeBudget extends StatefulWidget {
  const SelectExcludeBudget({
    required this.setSelectedExcludedBudgets,
    this.selectedExcludedBudgetPks,
    this.extraHorizontalPadding,
    this.wrapped,
    super.key,
  });
  final Function(List<String>?) setSelectedExcludedBudgets;
  final List<String>? selectedExcludedBudgetPks;
  final double? extraHorizontalPadding;
  final bool? wrapped;

  @override
  State<SelectExcludeBudget> createState() => _SelectExcludeBudgetState();
}

class _SelectExcludeBudgetState extends State<SelectExcludeBudget> {
  late List<String> selectedExcludedBudgetPks =
      widget.selectedExcludedBudgetPks ?? [];

  @override
  void didUpdateWidget(covariant SelectExcludeBudget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (selectedExcludedBudgetPks != widget.selectedExcludedBudgetPks) {
      setState(() {
        selectedExcludedBudgetPks = widget.selectedExcludedBudgetPks ?? [];
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Budget>>(
      stream: database.watchAllNonAddableBudgets(),
      builder: (context, snapshot) {
        if (snapshot.hasData) {
          List<Budget> budgets = activeOrSelected(snapshot.data!,
              isArchived: (budget) => budget.archived,
              isSelected: (budget) =>
                  selectedExcludedBudgetPks.contains(budget.budgetPk));
          // Without automatic budgets there is nothing to exclude from, so the section stays hidden.
          if (budgets.length <= 0) return SizedBox.shrink();
          return Column(children: [
            HorizontalBreakAbove(
              enabled: enableDoubleColumn(context),
              child: Padding(
                padding: const EdgeInsetsDirectional.only(top: 4),
                child: StickyLabelDivider(
                  info: "exclude-from-budget".tr(),
                  // The section also shows on a sheet, and nothing scrolls under its heading.
                  color: Colors.transparent,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 5),
              child: BrowsableChips(
                title: "budgets".tr(),
                wrapped: widget.wrapped ?? enableDoubleColumn(context),
                extraHorizontalPadding: widget.extraHorizontalPadding,
                onLongPress: (Budget item) {
                  pushRoute(
                    context,
                    AddBudgetPage(
                      budget: item,
                      routesToPopAfterDelete:
                          RoutesToPopAfterDelete.PreventDelete,
                    ),
                  );
                },
                extraWidgetAfter: SelectChipsAddButtonExtraWidget(
                  openPage: AddBudgetPage(
                    routesToPopAfterDelete: RoutesToPopAfterDelete.One,
                  ),
                ),
                items: budgets,
                getLabel: (Budget item) {
                  return item.name;
                },
                onSelected: (Budget item) {
                  // widget.setSelectedBudget(
                  //   item,
                  //   isSharedBudget: item?.sharedKey != null,
                  // );
                  // setState(() {
                  //   selectedBudgetPk = item?.budgetPk;
                  // });
                  // The passed list can belong to the saved transaction, so a tap makes a new one.
                  List<String> next = [...selectedExcludedBudgetPks];
                  if (!next.remove(item.budgetPk)) next.add(item.budgetPk);
                  selectedExcludedBudgetPks = next;
                  widget.setSelectedExcludedBudgets(next);
                },
                getSelected: (Budget item) {
                  return (selectedExcludedBudgetPks).contains(item.budgetPk);
                },
                getCustomBorderColor: (Budget? item) {
                  return dynamicPastel(
                    context,
                    lightenPastel(
                      HexColor(
                        item?.colour,
                        defaultColor: Theme.of(context).colorScheme.primary,
                      ),
                      amount: 0.3,
                    ),
                    amount: 0.4,
                  );
                },
              ),
            ),
          ]);
        } else {
          return Container();
        }
      },
    );
  }
}

class HorizontalBreakAbove extends StatelessWidget {
  const HorizontalBreakAbove({
    required this.child,
    this.enabled = true,
    this.padding = const EdgeInsetsDirectional.symmetric(vertical: 10),
    super.key,
  });
  final Widget child;
  final bool enabled;
  final EdgeInsetsDirectional padding;

  @override
  Widget build(BuildContext context) {
    if (enabled == false) return child;
    return Column(
      children: [
        // Divider(indent: 10, endIndent: 10),
        HorizontalBreak(padding: padding),
        child,
      ],
    );
  }
}

class HorizontalBreak extends StatelessWidget {
  const HorizontalBreak(
      {this.padding = const EdgeInsetsDirectional.symmetric(vertical: 10),
      this.color,
      super.key});
  final EdgeInsetsDirectional padding;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: padding,
      height: 2,
      decoration: BoxDecoration(
        color: color ?? getColor(context, "dividerColor"),
        borderRadius: BorderRadiusDirectional.all(Radius.circular(15)),
      ),
    );
  }
}

// A divider with a centred label, for the start of a section.
class LabeledHorizontalBreak extends StatelessWidget {
  const LabeledHorizontalBreak({
    required this.label,
    this.padding = const EdgeInsetsDirectional.symmetric(vertical: 10),
    super.key,
  });
  final String label;
  final EdgeInsetsDirectional padding;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Row(
        children: [
          Expanded(child: HorizontalBreak(padding: EdgeInsetsDirectional.zero)),
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 12),
            child: TextFont(
              text: label,
              fontSize: 13,
              textColor: getColor(context, "textLight"),
            ),
          ),
          Expanded(child: HorizontalBreak(padding: EdgeInsetsDirectional.zero)),
        ],
      ),
    );
  }
}

// Asks before deleting `transaction`. Completes once it is deleted, or once the user turned that down.
Future<void> deleteTransactionPopup(
  BuildContext context, {
  required Transaction transaction,
  required TransactionCategory? category,
  required RoutesToPopAfterDelete routesToPopAfterDelete,
}) async {
  String? transactionName =
      await getTransactionLabel(transaction, category: category);
  // An item or a leg of a composite goes through the composite's delete.
  CompositeSelection selection = await readSelection(database, [transaction]);
  if (selection.touchesComposites) {
    if (!context.mounted) return;
    DeletePopupAction? action = await openCompositeDeletePopup(
        context, selection,
        title: "delete-transaction-question".tr(), subtitle: transactionName);
    if (action != DeletePopupAction.Delete && action != DeletePopupAction.Extra) {
      return;
    }
    List<Transaction>? alsoDelete = await _linkedOfSelection(context, selection,
        title: "delete-transaction-question".tr(), subtitle: transactionName);
    if (alsoDelete == null || !context.mounted) return;
    if (routesToPopAfterDelete == RoutesToPopAfterDelete.All) {
      popAllRoutes(context);
    } else if (routesToPopAfterDelete == RoutesToPopAfterDelete.One) {
      popRoute(context);
    }
    await openLoadingPopupTryCatch(() async {
      await deleteSelection(database, selection,
          lowerTotal: action == DeletePopupAction.Extra);
      await deleteLinked(database, alsoDelete);
    });
    return;
  }
  // A purchase with linked refunds asks whether the refunds stay.
  List<Transaction> linked =
      await linkedRowsOf(database, transaction.transactionPk);
  if (!context.mounted) return;
  DeletePopupAction? action;
  bool withLinked = false;
  if (linked.isNotEmpty) {
    TargetDeleteChoice? choice = await openTargetDeletePopup(
      context,
      linked: linked,
      title: "delete-transaction-question".tr(),
      subtitle: transactionName,
      walletPk: transaction.walletFk,
    );
    if (choice == null) return;
    action = DeletePopupAction.Delete;
    withLinked = choice == TargetDeleteChoice.all;
  } else {
    action = await openDeletePopup(
      context,
      title: "delete-transaction-question".tr(),
      subtitle: transactionName,
    );
  }
  if (action == DeletePopupAction.Delete) {
    // The answer about this side's linked transactions holds for the other side's, too.
    OtherSideDeletion? otherSide = await askAboutOtherSideOfDeletion(context,
        transaction: transaction,
        withLinked: linked.isEmpty ? null : withLinked);
    // Nothing is deleted before the last answer is in.
    if (otherSide == null) return;
    if (routesToPopAfterDelete == RoutesToPopAfterDelete.All) {
      popAllRoutes(context);
    } else if (routesToPopAfterDelete == RoutesToPopAfterDelete.One) {
      popRoute(context);
    }
    await openLoadingPopupTryCatch(() async {
      // One step, so that a failure or the end of the app never leaves half of a transfer.
      await database.transaction(() async {
        if (otherSide.side case Transaction side) {
          await database.deleteTransaction(side.transactionPk);
          await deleteLinked(database, otherSide.linked);
        }
        await database.deleteTransaction(transaction.transactionPk);
        if (withLinked) await deleteLinked(database, linked);
      });
      openSnackbar(
        SnackbarMessage(
          title: "deleted-transaction".tr(),
          icon: Icons.delete,
          description: transactionName,
        ),
      );
    });
  }
}

// Asks before deleting rows that belong to composites. It names what happens to the total of each
// composite that keeps some items, offers to lower the totals that would stay, and says when a leg takes
// its item along. When the selection holds nothing but Not itemized amounts, it says why they stay.
// Returns Delete, Extra for Lower the Total, or Cancel.
Future<DeletePopupAction?> openCompositeDeletePopup(
  BuildContext context,
  CompositeSelection selection, {
  required String title,
  String? subtitle,
}) async {
  List<PartialDelete> partial = await partialDeletesOf(database, selection);
  if (!context.mounted) return null;
  AllWallets wallets = Provider.of<AllWallets>(context, listen: false);
  String money(PartialDelete p, double amount) => convertToMoney(wallets, amount,
      currencyKey: p.currency ?? wallets.indexedByPk[p.walletPk]?.currency,
      decimals: p.currency != null ? 2 : wallets.indexedByPk[p.walletPk]?.decimals);
  String nameOf(PartialDelete p) => p.name.trim() == "" ? "receipt".tr() : p.name;
  // Nothing goes when only Not itemized amounts are selected.
  Iterable<PartialDelete> losing = partial.where((p) => p.count > 0);
  if (losing.isEmpty &&
      selection.plain.isEmpty &&
      partial.length == selection.composites.length) {
    await openPopup(
      context,
      title: "not-itemized-cannot-delete".tr(),
      description: "not-itemized-cannot-delete-description"
          .tr(args: [partial.map(nameOf).toSet().join(", ")]),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.receipt_long_outlined
          : Icons.receipt_long_rounded,
      onSubmitLabel: "ok".tr(),
      onSubmit: () => popRoute(context),
    );
    return DeletePopupAction.Cancel;
  }
  Iterable<PartialDelete> keeping = losing.where((p) => p.keptTotal != null || p.price != null);
  // What another account paid of a purchase either comes off the price, or the purchase's own account pays it too.
  bool ofPrices = losing.isNotEmpty && losing.every((p) => p.price != null);
  List<String> lines = [
    for (PartialDelete p in partial)
      if (p.count == 0) "not-itemized-stays".tr(args: [nameOf(p)]),
    for (PartialDelete p in losing)
      if (p.price case (:double before, :double after, :double ownPart))
        "part-delete-line".tr(args: [
          nameOf(p),
          money(p, before.abs()),
          money(p, after.abs()),
          wallets.indexedByPk[p.walletPk]?.name ?? "",
          money(p, ownPart.abs()),
        ])
      else ((p.keptTotal == null ? "partial-delete-line" : "partial-delete-keeps-line") +
              (p.count == 1 ? "-one" : ""))
          .tr(args: [
        if (p.count != 1) p.count.toString(),
        nameOf(p),
        money(p, p.keptTotal ?? p.loweredTotal),
        if (p.keptTotal != null) money(p, p.amount.abs()),
      ]),
    for (Transaction leg in selection.loneLegs)
      if (!losing.any((p) =>
          p.price != null && p.compositePk == selection.itemOfLeg[leg.transactionPk]?.compositeFk))
        "leg-deletes-item".tr(args: [
        selection.headers[selection.itemOfLeg[leg.transactionPk]?.compositeFk]
                ?.name ??
            "receipt".tr(),
      ]),
  ];
  return openDeletePopup(
    context,
    title: title,
    subtitle: subtitle,
    description: lines.isEmpty ? null : lines.join("\n"),
    deleteLabel: ofPrices ? "lower-the-price".tr() : null,
    // Without a deleted discount, the total becomes larger.
    extraLabel: keeping.isEmpty
        ? null
        : ofPrices
            ? "keep-the-price".tr()
            : keeping.any((p) => p.keptTotal == null)
                ? "change-the-total".tr()
                : keeping.every((p) => p.loweredTotal.abs() < p.keptTotal!.abs())
            ? "lower-the-total".tr()
            : "change-the-total".tr(),
  );
}

// What a deletion takes beside one side of a transfer: the other side, or null when it stays, and what is linked to
// it.
typedef OtherSideDeletion = ({Transaction? side, List<Transaction> linked});

// Asks whether the other side of a transfer goes with `transaction`. Asks nothing when it is no side of a transfer.
// `withLinked` tells whether the transactions that are linked to the other side go with it, and null asks when it has
// some. Deletes nothing, and returns null when the user cancels or closes a question.
Future<OtherSideDeletion?> askAboutOtherSideOfDeletion(
  BuildContext context, {
  required Transaction transaction,
  bool? withLinked,
}) async {
  Transaction? other = transaction.categoryFk != "0"
      ? null
      : await database.getCloselyRelatedBalanceCorrectionTransaction(transaction);
  if (other == null) return (side: null, linked: <Transaction>[]);
  if (!context.mounted) return null;
  dynamic choice = await openPopup(
    context,
    title: "delete-both-transfers-question".tr(),
    description: "delete-both-transfers-question-description".tr(),
    descriptionWidget: IgnorePointer(
      child: Column(
        children: [
          HorizontalBreak(
              padding: EdgeInsetsDirectional.only(top: 15, bottom: 10)),
          TransactionEntry(
            useHorizontalPaddingConstrained: false,
            openPage: Container(),
            transaction: transaction,
            containerColor: Theme.of(context)
                .colorScheme
                .secondaryContainer
                .withOpacity(0.4),
            customPadding: EdgeInsetsDirectional.zero,
          ),
          SizedBox(height: 5),
          TransactionEntry(
            useHorizontalPaddingConstrained: false,
            openPage: Container(),
            transaction: other,
            containerColor: Colors.transparent,
            customPadding: EdgeInsetsDirectional.zero,
          ),
        ],
      ),
    ),
    // Both answers delete, so both have the colour of Delete.
    onExtraLabel: "delete-only-this".tr(),
    onExtra: () => popRoute(context, TargetDeleteChoice.onlyThis),
    onSubmitLabel: "delete-both".tr(),
    onSubmit: () => popRoute(context, TargetDeleteChoice.all),
    onExtraLabel2: "cancel".tr(),
    onExtra2: () => popRoute(context),
  );
  if (choice is! TargetDeleteChoice) return null;
  if (choice == TargetDeleteChoice.onlyThis) return (side: null, linked: <Transaction>[]);
  List<Transaction> linked = await linkedRowsOf(database, other.transactionPk);
  if (linked.isNotEmpty && withLinked == null) {
    String? name = await getTransactionLabel(other);
    if (!context.mounted) return null;
    TargetDeleteChoice? linkedChoice = await openTargetDeletePopup(
      context,
      linked: linked,
      title: "delete-transaction-question".tr(),
      subtitle: name,
      walletPk: other.walletFk,
    );
    if (linkedChoice == null) return null;
    withLinked = linkedChoice == TargetDeleteChoice.all;
  }
  return (side: other, linked: withLinked == true ? linked : <Transaction>[]);
}

// Asks about what is linked to the plain transactions and the whole composites of a deletion.
Future<List<Transaction>?> _linkedOfSelection(
  BuildContext context,
  CompositeSelection selection, {
  required String title,
  String? subtitle,
  bool several = false,
}) {
  List<String> wholes = [
    for (MapEntry<String, List<Transaction>> e in selection.itemsByComposite.entries)
      if (e.value.length == selection.itemCounts[e.key]) e.key
  ];
  return askAboutLinkedOfDeletion(
    context,
    deleted: {
      for (Transaction t in selection.plain) t.transactionPk,
      for (List<Transaction> items in selection.itemsByComposite.values)
        for (Transaction t in items) t.transactionPk,
    },
    plainPks: [for (Transaction t in selection.plain) t.transactionPk],
    compositePks: wholes,
    title: title,
    subtitle: subtitle,
    several: several,
  );
}

Future deleteTransactionsPopup(
  BuildContext context, {
  required List<String> transactionPks,
  required RoutesToPopAfterDelete routesToPopAfterDelete,
}) async {
  // Items and legs of composites go through their composites' delete.
  CompositeSelection selection = await readSelection(
      database, await database.getTransactionsFromPk(transactionPks));
  if (!context.mounted) return null;
  int count = allCompositesOf(context, listen: false).rowsAmong(transactionPks);
  String subtitle = count.toString() +
      " " +
      (count == 1
          ? "transaction".tr().toLowerCase()
          : "transactions".tr().toLowerCase());
  if (selection.touchesComposites) {
    if (!context.mounted) return null;
    DeletePopupAction? action = await openCompositeDeletePopup(
      context,
      selection,
      title: "delete-selected-transactions".tr(),
      subtitle: subtitle,
    );
    if (action != DeletePopupAction.Delete && action != DeletePopupAction.Extra) {
      return action;
    }
    if (!context.mounted) return null;
    List<Transaction>? alsoDelete = await _linkedOfSelection(context, selection,
        title: "delete-selected-transactions".tr(),
        subtitle: subtitle,
        several: transactionPks.length > 1);
    if (alsoDelete == null) return DeletePopupAction.Cancel;
    if (routesToPopAfterDelete == RoutesToPopAfterDelete.All) {
      popAllRoutes(context);
    } else if (routesToPopAfterDelete == RoutesToPopAfterDelete.One) {
      popRoute(context);
    }
    openLoadingPopupTryCatch(() async {
      if (transactionPks.length >= safetySnapshotDeleteThreshold) {
        await createSafetySnapshot(SafetySnapshotReason.delete);
      }
      await deleteSelection(database, selection,
          lowerTotal: action == DeletePopupAction.Extra);
      await deleteLinked(database, alsoDelete);
      openSnackbar(SnackbarMessage(
        title: "deleted-transactions".tr(),
        icon: Icons.delete,
      ));
    });
    // Lower the Total still deletes the rows, so callers that clear the selection on Delete do so.
    return DeletePopupAction.Delete;
  }
  // The linked ones outside the selection whose main transactions it deletes: ask whether they stay.
  Set<String> selected = transactionPks.toSet();
  Map<String, Transaction> outside = {
    for (String pk in transactionPks)
      for (Transaction t in await linkedRowsOf(database, pk))
        if (!selected.contains(t.transactionPk)) t.transactionPk: t
  };
  List<Transaction> linkedOutside = outside.values.toList();
  if (!context.mounted) return null;
  DeletePopupAction? action;
  bool withLinked = false;
  if (linkedOutside.isNotEmpty) {
    TargetDeleteChoice? choice = await openTargetDeletePopup(
      context,
      linked: linkedOutside,
      title: "delete-selected-transactions".tr(),
      subtitle: subtitle,
      walletPk: linkedOutside.first.walletFk,
      several: transactionPks.length > 1,
    );
    if (choice == null) return DeletePopupAction.Cancel;
    action = DeletePopupAction.Delete;
    withLinked = choice == TargetDeleteChoice.all;
  } else {
    action = await openDeletePopup(
      context,
      title: "delete-selected-transactions".tr(),
      subtitle: subtitle,
    );
  }
  if (action == DeletePopupAction.Delete) {
    if (routesToPopAfterDelete == RoutesToPopAfterDelete.All) {
      popAllRoutes(context);
    } else if (routesToPopAfterDelete == RoutesToPopAfterDelete.One) {
      popRoute(context);
    }
    openLoadingPopupTryCatch(() async {
      if (transactionPks.length >= safetySnapshotDeleteThreshold) {
        await createSafetySnapshot(SafetySnapshotReason.delete);
      }
      await database.deleteTransactions(transactionPks);
      if (withLinked) await deleteLinked(database, linkedOutside);
      openSnackbar(
        SnackbarMessage(
          title: "deleted-transactions".tr(),
          icon: Icons.delete,
          description: transactionPks.length.toString() +
              " " +
              (transactionPks.length == 1
                  ? "transaction".tr().toLowerCase()
                  : "transactions".tr().toLowerCase()),
        ),
      );
    });
  }
  return action;
}

class SelectTransactionTypePopup extends StatelessWidget {
  const SelectTransactionTypePopup({
    required this.setTransactionType,
    this.selectedTransactionType,
    this.onlyShowOneTransactionType,
    this.transactionTypesToShow,
    this.linkType,
    this.linkTypeSelected = false,
    this.onLinkType,
    super.key,
  });
  // The kind that stands for Fee or Refund, or null when the transaction can't be one.
  final TransactionLinkType? linkType;
  final bool linkTypeSelected;
  final VoidCallback? onLinkType;
  final Function(TransactionSpecialType? transactionType) setTransactionType;
  final TransactionSpecialType? selectedTransactionType;
  final TransactionSpecialType? onlyShowOneTransactionType;
  final List<dynamic>? transactionTypesToShow;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        if (onlyShowOneTransactionType == null)
          TransactionTypeInfoEntry(
            selectedTransactionType: selectedTransactionType,
            setTransactionType: setTransactionType,
            transactionTypesToShow: transactionTypesToShow,
            transactionType: null,
            title: "default".tr(),
            onTap: () {
              setTransactionType(null);
              popRoute(context);
            },
            icon: appStateSettings["outlinedIcons"]
                ? Icons.check_circle_outlined
                : Icons.check_circle_rounded,
            selected: selectedTransactionType == null && !linkTypeSelected,
          ),
        if (linkType case TransactionLinkType type)
          TransactionTypeInfoEntry(
            selectedTransactionType: selectedTransactionType,
            setTransactionType: setTransactionType,
            transactionType: null,
            title: linkTypeName(type),
            icon: linkTypeIcon(type),
            selected: linkTypeSelected,
            onTap: () {
              onLinkType!();
              popRoute(context);
            },
            childrenDescription: [
              for (int line in [1, 2])
                ListItem(
                  "${type == TransactionLinkType.fee ? "fee" : "refund"}-type-description-$line".tr(),
                ),
            ],
          ),
        TransactionTypeInfoEntry(
          selectedTransactionType: selectedTransactionType,
          setTransactionType: setTransactionType,
          transactionTypesToShow: transactionTypesToShow,
          transactionType: TransactionSpecialType.upcoming,
          title: "upcoming".tr(),
          childrenDescription: [
            ListItem(
              "upcoming-transaction-type-description-1".tr(),
            ),
            ListItem(
              "upcoming-transaction-type-description-2".tr(),
            ),
          ],
          onlyShowOneTransactionType: onlyShowOneTransactionType,
        ),
        TransactionTypeInfoEntry(
          selectedTransactionType: selectedTransactionType,
          setTransactionType: setTransactionType,
          transactionTypesToShow: transactionTypesToShow,
          transactionType: TransactionSpecialType.subscription,
          title: "subscription".tr(),
          childrenDescription: [
            ListItem(
              "subscription-transaction-type-description-1".tr(),
            ),
            ListItem(
              "subscription-transaction-type-description-2".tr(),
            ),
            ListItem(
              // Indicating the next one will be auto created when current marked as paid
              "repetitive-transaction-type-description-3".tr(),
            ),
          ],
          onlyShowOneTransactionType: onlyShowOneTransactionType,
        ),
        TransactionTypeInfoEntry(
          selectedTransactionType: selectedTransactionType,
          setTransactionType: setTransactionType,
          transactionTypesToShow: transactionTypesToShow,
          transactionType: TransactionSpecialType.repetitive,
          title: "repetitive".tr(),
          childrenDescription: [
            ListItem(
              "repetitive-transaction-type-description-1".tr(),
            ),
            ListItem(
              // Indicating the next one will be auto created when current marked as paid
              "repetitive-transaction-type-description-2".tr(),
            ),
            ListItem(
              "repetitive-transaction-type-description-3".tr(),
            ),
          ],
          onlyShowOneTransactionType: onlyShowOneTransactionType,
        ),
        TransactionTypeInfoEntry(
          selectedTransactionType: selectedTransactionType,
          setTransactionType: setTransactionType,
          transactionTypesToShow: transactionTypesToShow,
          transactionType: TransactionSpecialType.credit,
          title: "lent".tr(),
          childrenDescription: [
            ListItem(
              "lent-transaction-type-description-1".tr(),
            ),
            ListItem(
              "lent-transaction-type-description-2".tr(),
            ),
          ],
          onlyShowOneTransactionType: onlyShowOneTransactionType,
        ),
        TransactionTypeInfoEntry(
          selectedTransactionType: selectedTransactionType,
          setTransactionType: setTransactionType,
          transactionTypesToShow: transactionTypesToShow,
          transactionType: TransactionSpecialType.debt,
          title: "borrowed".tr(),
          childrenDescription: [
            ListItem(
              "borrowed-transaction-type-description-1".tr(),
            ),
            ListItem(
              "borrowed-transaction-type-description-2".tr(),
            ),
          ],
          onlyShowOneTransactionType: onlyShowOneTransactionType,
        ),
        SizedBox(height: 13),
        Tappable(
          color: appStateSettings["materialYou"] == true
              ? dynamicPastel(
                  context,
                  Theme.of(context).colorScheme.secondaryContainer,
                  amount: 0.5,
                )
              : getColor(context, "canvasContainer"),
          borderRadius: getPlatform() == PlatformOS.isIOS ? 10 : 15,
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(vertical: 15),
            child: Column(
              children: [
                SizedBox(height: 8),
                Padding(
                  padding:
                      const EdgeInsetsDirectional.symmetric(horizontal: 20),
                  child: TextFont(
                    maxLines: 5,
                    fontSize: 16,
                    textAlign: TextAlign.center,
                    text: "mark-transaction-help-description".tr(),
                  ),
                ),
                SizedBox(height: 18),
                IgnorePointer(
                  child: TransactionEntry(
                    highlightActionButton: true,
                    useHorizontalPaddingConstrained: false,
                    openPage: Container(),
                    containerColor: Theme.of(context)
                        .colorScheme
                        .background
                        .withOpacity(0.5),
                    transaction: Transaction(
                      transactionPk: "-1",
                      name: "",
                      amount: 100,
                      note: "",
                      categoryFk: "-1",
                      walletFk: appStateSettings["selectedWalletPk"],
                      dateCreated: DateTime.now(),
                      income: false,
                      paid: false,
                      skipPaid: false,
                      type: TransactionSpecialType.upcoming,
                    ),
                  ),
                ),
                SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (TransactionSpecialType type
                        in TransactionSpecialType.values)
                      IgnorePointer(
                        child: TransactionEntryActionButton(
                          padding:
                              EdgeInsetsDirectional.symmetric(horizontal: 6),
                          allowOpenIntoObjectiveLoanPage: false,
                          transaction: Transaction(
                            transactionPk: "-1",
                            name: "",
                            amount: 0,
                            note: "",
                            categoryFk: "-1",
                            subCategoryFk: null,
                            walletFk: "",
                            dateCreated: DateTime.now(),
                            income: false,
                            paid: [
                              TransactionSpecialType.credit,
                              TransactionSpecialType.debt
                            ].contains(type)
                                ? true
                                : false,
                            skipPaid: false,
                            type: type,
                          ),
                          iconColor: Theme.of(context).colorScheme.secondary,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class TransactionTypeInfoEntry extends StatelessWidget {
  final Function(TransactionSpecialType? transactionType) setTransactionType;
  final TransactionSpecialType? selectedTransactionType;
  final List<Widget>? childrenDescription;
  final String title;
  final IconData? icon;
  final TransactionSpecialType? transactionType;
  final TransactionSpecialType? onlyShowOneTransactionType;
  final VoidCallback? onTap;
  final List<dynamic>? transactionTypesToShow;
  // Null follows the selected type.
  final bool? selected;

  TransactionTypeInfoEntry({
    Key? key,
    required this.setTransactionType,
    required this.selectedTransactionType,
    this.childrenDescription,
    required this.title,
    this.icon,
    required this.transactionType,
    this.onlyShowOneTransactionType,
    this.onTap,
    this.transactionTypesToShow,
    this.selected,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    if (transactionTypesToShow?.contains(transactionType) == false)
      return SizedBox.shrink();
    if (onlyShowOneTransactionType == null ||
        onlyShowOneTransactionType == transactionType) {
      return Padding(
        padding: const EdgeInsetsDirectional.only(top: 13),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButtonStacked(
                filled: selected ?? selectedTransactionType == transactionType,
                alignStart: true,
                alignBeside: true,
                padding: EdgeInsetsDirectional.symmetric(
                    horizontal: 20, vertical: 20),
                text: title,
                iconData: icon ?? getTransactionTypeIcon(transactionType),
                onTap: onTap ??
                    () {
                      setTransactionType(transactionType);
                      popRoute(context);
                    },
                afterWidget: childrenDescription == null
                    ? null
                    : Column(
                        mainAxisAlignment: MainAxisAlignment.start,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: childrenDescription ?? [],
                      ),
              ),
            ),
          ],
        ),
      );
    } else {
      return SizedBox.shrink();
    }
  }
}

class MainAndSubcategory {
  MainAndSubcategory(
      {this.main, this.sub, this.ignoredSubcategorySelection = false});

  TransactionCategory? main;
  TransactionCategory? sub;
  bool ignoredSubcategorySelection;

  @override
  String toString() {
    return 'main: $main, sub: $sub, ignoredSubcategorySelection: $ignoredSubcategorySelection';
  }
}

// ignoredSubcategorySelection is true if the subcategory is skipped
Future<MainAndSubcategory> selectCategorySequence(
  BuildContext context, {
  Widget? extraWidgetAfter,
  Widget? extraWidgetBefore,
  bool? skipIfSet,
  required TransactionCategory? selectedCategory,
  required Function(TransactionCategory)? setSelectedCategory,
  required TransactionCategory? selectedSubCategory,
  required Function(TransactionCategory?)? setSelectedSubCategory,
  Function(bool?)? setSelectedIncome,
  required bool?
      selectedIncomeInitial, // if this is null, always show all categories
  String? subtitle,
  bool allowReorder = true,
  List<String>? hideCategoryFks,
  // Cashcaval: suggests a category at the end of the grid. The sheet then opens as high as it needs to show it.
  CategorySuggester? suggester,
}) async {
  MainAndSubcategory mainAndSubcategory = MainAndSubcategory();
  dynamic result = await openBottomSheet(
    context,
    fullSnap: suggester?.hasPlace ?? false,
    SelectCategoryWithIncomeExpenseSelector(
      suggester: suggester,
      subtitle: subtitle,
      extraWidgetAfter: extraWidgetAfter,
      extraWidgetBefore: extraWidgetBefore,
      skipIfSet: skipIfSet,
      selectedCategory: selectedCategory,
      setSelectedCategory: setSelectedCategory,
      selectedSubCategory: selectedSubCategory,
      setSelectedSubCategory: setSelectedSubCategory,
      setSelectedIncome: setSelectedIncome,
      selectedIncomeInitial: selectedIncomeInitial,
      allowReorder: allowReorder,
      hideCategoryFks: hideCategoryFks,
    ),
  );
  if (result is CategorySuggestion) {
    setSelectedCategory?.call(result.option.main);
    setSelectedSubCategory?.call(result.option.sub);
    return MainAndSubcategory(main: result.option.main, sub: result.option.sub);
  }
  if (result != null && result is TransactionCategory) {
    mainAndSubcategory.main = result;
    int subCategoriesOfMain = await database
        .getAmountOfSubCategories(mainAndSubcategory.main!.categoryPk);
    if (subCategoriesOfMain > 0) {
      dynamic result2 = await openBottomSheet(
        context,
        PopupFramework(
          title: "select-subcategory".tr(),
          child: SelectCategory(
            skipIfSet: skipIfSet,
            selectedCategory: selectedSubCategory,
            setSelectedCategory: setSelectedSubCategory,
            mainCategoryPks: [mainAndSubcategory.main!.categoryPk],
            allowRearrange: false,
            header: [
              LayoutBuilder(builder: (context, constraints) {
                return Column(
                  children: [
                    Tappable(
                      color: Theme.of(context).colorScheme.secondaryContainer,
                      onTap: () {
                        if (setSelectedSubCategory != null)
                          setSelectedSubCategory(null);
                        popRoute(context, false);
                      },
                      borderRadius: 18,
                      child: Container(
                        height: constraints.maxWidth < 70
                            ? constraints.maxWidth
                            : 66,
                        width: constraints.maxWidth < 70
                            ? constraints.maxWidth
                            : 66,
                        child: Center(
                          child: Icon(
                            appStateSettings["outlinedIcons"]
                                ? Icons.block_outlined
                                : Icons.block_rounded,
                            size: 40,
                          ),
                        ),
                      ),
                    ),
                    Container(
                      margin: EdgeInsetsDirectional.only(top: 2),
                      child: Center(
                        child: TextFont(
                          textAlign: TextAlign.center,
                          text: "none".tr(),
                          fontSize: 10,
                          maxLines: 1,
                        ),
                      ),
                    ),
                  ],
                );
              }),
            ],
          ),
        ),
      );
      if (result2 is TransactionCategory) {
        mainAndSubcategory.sub = result2;
      }
      if (result2 == null) {
        mainAndSubcategory.ignoredSubcategorySelection = true;
      }
      if (result2 == false) {
        return mainAndSubcategory;
      }
    }
  }
  return mainAndSubcategory;
}

class SelectCategoryWithIncomeExpenseSelector extends StatefulWidget {
  const SelectCategoryWithIncomeExpenseSelector({
    required this.extraWidgetAfter,
    required this.extraWidgetBefore,
    required this.skipIfSet,
    required this.selectedCategory,
    required this.setSelectedCategory,
    required this.selectedSubCategory,
    required this.setSelectedSubCategory,
    required this.setSelectedIncome,
    required this.selectedIncomeInitial,
    this.allowReorder = true,
    this.subtitle,
    this.hideCategoryFks,
    this.suggester,
    super.key,
  });

  final CategorySuggester? suggester;
  final Widget? extraWidgetAfter;
  final Widget? extraWidgetBefore;
  final bool? skipIfSet;
  final TransactionCategory? selectedCategory;
  final Function(TransactionCategory)? setSelectedCategory;
  final TransactionCategory? selectedSubCategory;
  final Function(TransactionCategory?)? setSelectedSubCategory;
  final Function(bool?)? setSelectedIncome;
  final bool? selectedIncomeInitial;
  final bool allowReorder;
  final String? subtitle;
  final List<String>? hideCategoryFks;

  @override
  State<SelectCategoryWithIncomeExpenseSelector> createState() =>
      _SelectCategoryWithIncomeExpenseSelectorState();
}

class _SelectCategoryWithIncomeExpenseSelectorState
    extends State<SelectCategoryWithIncomeExpenseSelector> {
  late bool? selectedIncome =
      appStateSettings["showAllCategoriesWhenSelecting"] == true
          ? null
          : widget.selectedIncomeInitial;

  void setSelectedIncome(bool? value) {
    if (widget.setSelectedIncome != null) widget.setSelectedIncome!(value);
    setState(() {
      selectedIncome = value;
    });
    Future.delayed(Duration(milliseconds: 100), () {
      bottomSheetControllerGlobal.snapToExtent(0,
          duration: Duration(milliseconds: 400));
    });
  }

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: widget.setSelectedIncome == null ? "select-category".tr() : null,
      subtitle: widget.subtitle,
      hasPadding: false,
      outsideExtraWidget: widget.setSelectedIncome != null
          // Hide option to rearrange because income/expense selector is shown
          ? null
          : CustomPopupMenuButton(
              showButtons: false,
              keepOutFirst: false,
              buttonPadding: getPlatform() == PlatformOS.isIOS ? 15 : 20,
              items: [
                if (widget.selectedIncomeInitial != null)
                  DropdownItemMenu(
                    id: "toggle-selected-income",
                    label: selectedIncome == null
                        ? (widget.selectedIncomeInitial == true
                            ? "only-income-categories".tr()
                            : "only-expense-categories".tr())
                        : "show-all-categories".tr(),
                    icon: appStateSettings["outlinedIcons"]
                        ? Icons.grid_on_outlined
                        : Icons.grid_on_rounded,
                    action: () {
                      if (selectedIncome == null) {
                        setSelectedIncome(widget.selectedIncomeInitial);
                        updateSettings("showAllCategoriesWhenSelecting", false,
                            updateGlobalState: false);
                      } else {
                        setSelectedIncome(null);
                        updateSettings("showAllCategoriesWhenSelecting", true,
                            updateGlobalState: false);
                      }
                    },
                  ),
                if (widget.allowReorder)
                  DropdownItemMenu(
                    id: "reorder-categories",
                    label: "reorder-categories".tr(),
                    icon: appStateSettings["outlinedIcons"]
                        ? Icons.flip_to_front_outlined
                        : Icons.flip_to_front_rounded,
                    action: () async {
                      popRoute(context);
                      openBottomSheet(context, ReorderCategoriesPopup(), fullSnap: true);
                    },
                  ),
                DropdownItemMenu(
                  id: "edit-categories",
                  label: "edit-categories".tr(),
                  icon: appStateSettings["outlinedIcons"]
                      ? Icons.edit_outlined
                      : Icons.edit_rounded,
                  action: () async {
                    popRoute(context);
                    pushRoute(context, EditCategoriesPage());
                  },
                ),
              ],
            ),
      child: Column(
        children: [
          if (widget.extraWidgetBefore != null) widget.extraWidgetBefore!,
          if (widget.setSelectedIncome != null)
            IncomeExpenseButtonSelector(setSelectedIncome: (value) {
              setSelectedIncome(value);
            }),
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 18, end: 18),
            child: SelectCategory(
              skipIfSet: widget.skipIfSet,
              selectedCategory: widget.selectedCategory,
              setSelectedCategory: widget.setSelectedCategory,
              selectedIncome: selectedIncome,
              hideCategoryFks: widget.hideCategoryFks,
              suggester: widget.suggester,
              allowRearrange: false,
              // selectedIncome == null && widget.selectedIncomeInitial == null,
            ),
          ),
          if (widget.extraWidgetAfter != null) widget.extraWidgetAfter!,
        ],
      ),
    );
  }
}

class ReorderCategoriesPopup extends StatelessWidget {
  const ReorderCategoriesPopup({super.key});

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "reorder-categories".tr(),
      subtitle: "drag-and-drop-categories-to-rearrange".tr(),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(bottom: 8.0),
            child: SelectCategory(
              skipIfSet: false,
              selectedIncome: null, // needs to be null
              addButton: false,
            ),
          ),
          Button(
            label: "done".tr(),
            onTap: () {
              popRoute(context);
            },
          )
        ],
      ),
    );
  }
}

String? getFileIdFromUrl(String url) {
  RegExp regExp = RegExp(r"/d/([a-zA-Z0-9_-]+)");
  Match? match = regExp.firstMatch(url);
  if (match != null && match.groupCount >= 1) {
    return match.group(1)!;
  } else {
    return null;
  }
}

// Reads a file in Google Drive that has no row, such as an attachment from before version 1017.
Future<List<int>?> getGoogleDriveFileImageData(String url) async {
  // Drive answers 404 for a file outside the drive.file scope, such as an attachment Cashew uploaded.
  bool notGranted = false;
  dynamic result = await openLoadingPopupTryCatch(
    () async {
      String? fileId = getFileIdFromUrl(url);
      if (fileId == null) throw ("No file id found!");
      DriveFiles files = await attachmentDriveFiles();
      try {
        int size = int.tryParse((await files.details(fileId)).size ?? "") ?? 0;
        loadingProgressKey.currentState?.setProgressPercentage(0);
        return await files.download(fileId, onReceived: (received) {
          if (size > 0) loadingProgressKey.currentState?.setProgressPercentage(received / size);
        });
      } finally {
        files.close();
      }
    },
    onError: (error) {
      notGranted = isMissingInDrive(error);
      print(error);
    },
  );
  loadingProgressKey.currentState?.setProgressPercentage(0);
  if (result is List<int>) return result;
  String? fileId = getFileIdFromUrl(url);
  BuildContext? context = navigatorKey.currentContext;
  if (notGranted && canPickDriveFiles && fileId != null && context != null) {
    if (await pickUnreadableDriveFiles(context, [fileId]) > 0) {
      return getGoogleDriveFileImageData(url);
    }
  }
  return null;
}

class RenderImageData extends StatelessWidget {
  const RenderImageData(
      {required this.imageData,
      required this.openLinkOnError,
      this.openLinkLabel,
      super.key});
  final List<int>? imageData;
  final VoidCallback openLinkOnError;
  // The label of the button for an image that can't be shown. "Open Link" by default.
  final String? openLinkLabel;

  @override
  Widget build(BuildContext context) {
    Uint8List bytes = Uint8List.fromList(imageData ?? []);
    return GestureDetector(
      onLongPress: () {
        openLinkOnError();
      },
      child: Image.memory(
        bytes,
        errorBuilder: (context, error, stackTrace) => PlatformDecodedPhoto(
          bytes: bytes,
          failed: Center(
            child: Tappable(
              onTap: openLinkOnError,
              color: Colors.transparent,
              borderRadius: 15,
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: 20, vertical: 25),
                child: Column(
                  children: [
                    TextFont(
                      fontSize: 18,
                      text: "failed-to-preview-image".tr(),
                      textAlign: TextAlign.center,
                      maxLines: 4,
                    ),
                    SizedBox(height: 15),
                    LowKeyButton(
                        onTap: openLinkOnError,
                        text: openLinkLabel ?? "open-link".tr()),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class LinkInNotes extends StatelessWidget {
  const LinkInNotes({
    required this.link,
    required this.onTap,
    this.onLongPress,
    this.iconData,
    this.iconDataAfter,
    this.color,
    this.extraWidget,
    this.label,
    this.status,
    super.key,
  });
  final String link;
  // What the row shows in the place of the link's address.
  final String? label;
  // Cashcaval: what an attachment still waits for, in small text below.
  final String? status;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final IconData? iconData;
  final IconData? iconDataAfter;
  final Color? color;
  final Widget? extraWidget;

  @override
  Widget build(BuildContext context) {
    return Tappable(
      onTap: onTap,
      onLongPress: onLongPress,
      color: color ??
          darkenPastel(
            (appStateSettings["materialYou"]
                ? Theme.of(context).colorScheme.secondaryContainer
                : getColor(context, "canvasContainer")),
            amount:
                Theme.of(context).brightness == Brightness.light ? 0.07 : 0.25,
          ),
      child: Padding(
        padding: EdgeInsetsDirectional.only(
            start: 15, end: extraWidget == null ? 15 : 0, top: 10, bottom: 10),
        child: Row(
          children: [
            Icon(
              iconData ??
                  (appStateSettings["outlinedIcons"]
                      ? Icons.link_outlined
                      : Icons.link_rounded),
            ),
            SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(
                    text: label ?? getDomainNameFromURL(link),
                    fontSize: 16,
                    maxLines: 1,
                  ),
                  if (status != null)
                    TextFont(
                      text: status!,
                      fontSize: 12,
                      maxLines: 2,
                      textColor: externalSecondaryText(context),
                    ),
                ],
              ),
            ),
            if (iconDataAfter != null) Icon(iconDataAfter),
            if (extraWidget != null) extraWidget!,
          ],
        ),
      ),
    );
  }
}

// Cashcaval: a link of a note. The row of a file shows the file's name and what it still waits for, and opens the file.
class AttachmentLinkRow extends StatelessWidget {
  const AttachmentLinkRow({required this.link, this.extraWidget, super.key});
  final String link;
  final Widget? extraWidget;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([knownFiles, fileUploads]),
      builder: (context, _) {
        NamedFile? file = knownFiles.behind(link);
        String? filePk = file?.filePk ?? fileKeyOfLink(link);
        return LinkInNotes(
          link: link,
          label: knownFiles.labelOf(link),
          status: filePk == null ? null : fileStatusText(filePk),
          iconData: filePk == null
              ? null
              : fileIcon(file == null ? "" : nameOf(file.path), file?.mimeType),
          onLongPress: () => copyToClipboard(link),
          onTap: () => filePk == null
              ? openUrl(link)
              : openNamedFile(context, filePk),
          extraWidget: extraWidget,
        );
      },
    );
  }
}

class TransactionNotesTextInput extends StatefulWidget {
  const TransactionNotesTextInput({
    required this.noteInputController,
    required this.setNotesInputFocused,
    required this.setSelectedNoteController,
    this.onScanReceipt,
    this.scanGreyed = false,
    this.onScanAttachment,
    this.labels,
    this.filesToAttach,
    super.key,
  });
  final TextEditingController noteInputController;
  // The tags and people that the note names. When set, the box shows the bar of suggestions while a `#` or `@` is
  // typed.
  final NoteLabels? labels;
  final Function(bool) setNotesInputFocused;
  final Function(String note, {bool setInput}) setSelectedNoteController;
  // Cashcaval: starts a receipt scan. The Add attachment row shows a scan button when it is set.
  final VoidCallback? onScanReceipt;
  // Cashcaval: whether the scan button looks disabled. A tap still calls onScanReceipt, which says why.
  final bool scanGreyed;
  // Cashcaval: scans the file of an attachment link as a receipt. The rows of Drive files show a scan
  // button when it is set.
  final void Function(String link)? onScanAttachment;
  // Cashcaval: the rows of the files that are attached on save, under the links.
  final Widget? filesToAttach;

  @override
  State<TransactionNotesTextInput> createState() =>
      _TransactionNotesTextInputState();
}

class _TransactionNotesTextInputState extends State<TransactionNotesTextInput> {
  bool notesInputFocused = false;
  late List<String> extractedLinks =
      extractLinks(widget.noteInputController.text);

  void addAttachmentLinkToNote(String? link) {
    if (link == null) return;
    String noteUpdated = widget.noteInputController.text +
        (widget.noteInputController.text == "" ? "" : "\n") +
        (link) +
        " ";

    widget.setSelectedNoteController(noteUpdated);
    updateExtractedLinks(noteUpdated);
  }

  void removeLinkFromNote(String link) {
    String originalText = widget.noteInputController.text;
    String noteUpdated =
        widget.noteInputController.text.replaceAll(link + " ", "");
    if (noteUpdated == originalText) {
      noteUpdated = widget.noteInputController.text.replaceAll(link + "\n", "");
    }
    // Nothing follows the last link of a note, or text that was typed right after it.
    if (noteUpdated == originalText) {
      noteUpdated = originalText.replaceAll(link, "");
      if (originalText.endsWith(link)) noteUpdated = noteUpdated.trimRight();
    }
    widget.setSelectedNoteController(noteUpdated);
    updateExtractedLinks(noteUpdated);
  }

  void updateExtractedLinks(String text) {
    List<String> newlyExtractedLinks = extractLinks(text);
    if (newlyExtractedLinks.toString() != extractedLinks.toString()) {
      setState(() {
        extractedLinks = newlyExtractedLinks;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    widget.noteInputController.addListener(_printLatestValue);
    knownFiles.addListener(refreshLinks);
  }

  // Cashcaval: what the row of a link offers depends on the file behind it.
  void refreshLinks() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    knownFiles.removeListener(refreshLinks);
    widget.noteInputController.removeListener(_printLatestValue);
    super.dispose();
  }

  void _printLatestValue() {
    updateExtractedLinks(widget.noteInputController.text);
  }

  @override
  Widget build(BuildContext context) {
    Widget noteBox = ClipRRect(
      borderRadius: BorderRadiusDirectional.circular(
          getPlatform() == PlatformOS.isIOS ? 8 : 15),
      child: Column(
        children: [
          NoteLabelsFocus(
            labels: widget.labels,
            child: TextInput(
              // Allow the user to edit the notes and scroll freely
              // they have a check button to finish editing
              handleOnTapOutside: false,
              borderRadius: BorderRadius.zero,
              padding: EdgeInsetsDirectional.zero,
              labelText: "notes-placeholder".tr(),
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.sticky_note_2_outlined
                  : Icons.sticky_note_2_rounded,
              controller: widget.noteInputController,
              keyboardType: TextInputType.multiline,
              maxLines: null,
              minLines: 3,
              inputFormatters: const [NoteLimitFormatter()],
              onChanged: (text) async {
                widget.setSelectedNoteController(text, setInput: false);
                updateExtractedLinks(text);
              },
            ),
            onFocusChange: (hasFocus) {
              if (hasFocus == false && notesInputFocused == true) {
                notesInputFocused = false;
                widget.setNotesInputFocused(false);
              } else if (hasFocus == true && notesInputFocused == false) {
                notesInputFocused = true;
                widget.setNotesInputFocused(true);
              }
            },
          ),
          // The "Add attachment" row is a setting; links already in the note
          // still show below.
          if (appStateSettings["hideAddAttachmentButton"] != true) ...[
            HorizontalBreak(
              padding: EdgeInsetsDirectional.zero,
              color: appStateSettings["materialYou"]
                  ? dynamicPastel(
                      context,
                      Theme.of(context).colorScheme.secondaryContainer,
                      amount: 0.1,
                      inverse: true,
                    )
                  : getColor(context, "lightDarkAccent"),
            ),
            LinkInNotes(
              color: (appStateSettings["materialYou"]
                  ? Theme.of(context).colorScheme.secondaryContainer
                  : getColor(context, "canvasContainer")),
              link: "add-attachment".tr(),
              iconData: appStateSettings["outlinedIcons"]
                  ? Icons.attachment_outlined
                  : Icons.attachment_rounded,
              iconDataAfter: appStateSettings["outlinedIcons"]
                  ? Icons.add_outlined
                  : Icons.add_rounded,
              extraWidget: widget.onScanReceipt == null
                  ? null
                  : Padding(
                      padding: const EdgeInsetsDirectional.only(start: 6),
                      child: Opacity(
                        opacity: widget.scanGreyed ? 0.45 : 1,
                        child: IconButtonScaled(
                          key: const ValueKey("add-page-scan-receipt"),
                          tooltip: "scan-receipt".tr(),
                          iconData: appStateSettings["outlinedIcons"]
                              ? Icons.document_scanner_outlined
                              : Icons.document_scanner_rounded,
                          iconSize: 22,
                          scale: 1,
                          padding: const EdgeInsetsDirectional.symmetric(
                              horizontal: 10, vertical: 0),
                          onTap: widget.onScanReceipt!,
                        ),
                      ),
                    ),
              onTap: () async {
                if (await checkLockedFeatureIfInDemoMode(context) != true ||
                    !await ensureStorageForFiles(context) ||
                    !context.mounted) {
                  return;
                }
                dynamic choice = await openBottomSheet(
                  context,
                  // We need to use the custom controller because the ask for title popup uses the default controller
                  // Which we need to control separately
                  useCustomController: true,
                  reAssignBottomSheetControllerGlobal: false,
                  // Opens tall enough to show every source below the Compress box.
                  fullSnap: true,
                  AddAttachmentSheet(),
                );
                if (choice is! AttachmentChoice || !mounted) return;
                String? result = choice.source == AttachmentSource.file
                    ? await pickAndAttachFile(compress: choice.compress)
                    : await pickAndAttachPhoto(
                        source: choice.source == AttachmentSource.camera
                            ? ImageSource.camera
                            : ImageSource.gallery,
                        compress: choice.compress,
                      );
                if (result != null) addAttachmentLinkToNote(result);
              },
            ),
          ],
          AnimatedSizeSwitcher(
            child: extractedLinks.length <= 0
                ? Container(
                    key: ValueKey(1),
                  )
                : Column(
                    children: [
                      for (String link in extractedLinks)
                        AttachmentLinkRow(
                          link: link,
                          extraWidget: Row(
                            children: [
                              if (link.contains("drive.google.com") &&
                                  knownFiles.behind(link) == null)
                                Padding(
                                  padding: const EdgeInsetsDirectional.only(
                                      end: 3, start: 5),
                                  child: IconButtonScaled(
                                    iconData: appStateSettings["outlinedIcons"]
                                        ? Icons.photo_outlined
                                        : Icons.photo_rounded,
                                    iconSize: 16,
                                    scale: 1.6,
                                    onTap: () async {
                                      List<int>? result =
                                          await getGoogleDriveFileImageData(
                                              link);
                                      if (result == null) {
                                        openUrl(link);
                                      } else {
                                        openBottomSheet(
                                          context,
                                          PopupFramework(
                                            child: ClipRRect(
                                              borderRadius:
                                                  BorderRadiusDirectional
                                                      .circular(getPlatform() ==
                                                              PlatformOS.isIOS
                                                          ? 10
                                                          : 15),
                                              child: RenderImageData(
                                                imageData: result,
                                                openLinkOnError: () {
                                                  openUrl(link);
                                                },
                                              ),
                                            ),
                                          ),
                                        );
                                        // Update the size of the bottom sheet
                                        Future.delayed(
                                            Duration(milliseconds: 300), () {
                                          bottomSheetControllerGlobal
                                              .snapToExtent(0);
                                        });
                                      }
                                    },
                                  ),
                                ),
                              if (widget.onScanAttachment != null &&
                                  attachedFileIdOf(link) != null &&
                                  (knownFiles.behind(link) == null ||
                                      AttachedFile.named(knownFiles.behind(link)!)
                                          .canBeReceipt))
                                Padding(
                                  padding: const EdgeInsetsDirectional.only(
                                      end: 3, start: 5),
                                  child: IconButtonScaled(
                                    key: ValueKey("scan-attachment-" + link),
                                    tooltip: "scan-attachment".tr(),
                                    iconData: appStateSettings["outlinedIcons"]
                                        ? Icons.document_scanner_outlined
                                        : Icons.document_scanner_rounded,
                                    iconSize: 16,
                                    scale: 1.6,
                                    onTap: () => widget.onScanAttachment!(link),
                                  ),
                                ),
                              Padding(
                                padding: const EdgeInsetsDirectional.only(
                                    end: 11, start: 5),
                                child: IconButtonScaled(
                                  iconData: appStateSettings["outlinedIcons"]
                                      ? Icons.remove_outlined
                                      : Icons.remove_rounded,
                                  iconSize: 16,
                                  scale: 1.6,
                                  onTap: () {
                                    openPopup(
                                      context,
                                      icon: appStateSettings["outlinedIcons"]
                                          ? Icons.link_off_outlined
                                          : Icons.link_off_rounded,
                                      title: "remove-link-question".tr(),
                                      description: attachedFileIdOf(link) == null
                                          ? null
                                          : "remove-link-description"
                                              .tr(args: [placeOfAttachment(link)]),
                                      onCancel: () {
                                        popRoute(context);
                                      },
                                      onCancelLabel: "cancel".tr(),
                                      onSubmit: () {
                                        removeLinkFromNote(link);
                                        popRoute(context);
                                      },
                                      onSubmitLabel: "remove".tr(),
                                    );
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
          ),
          if (widget.filesToAttach != null) widget.filesToAttach!,
        ],
      ),
    );
    // The suggestions sit under the rounded box, so the note and its attachments stay one block.
    return Column(
      children: [
        noteBox,
        if (widget.labels != null)
          HashtagSuggestionBar(
            labels: widget.labels!,
            start: 2,
            top: 8,
            onReplaced: (text) {
              widget.setSelectedNoteController(text, setInput: false);
            },
          ),
      ],
    );
  }
}

Future<void> selectPeriodLength({
  required BuildContext context,
  required int selectedPeriodLength,
  required setSelectedPeriodLength(double period),
}) async {
  openBottomSheet(
    context,
    fullSnap: true,
    PopupFramework(
      title: "enter-period-length".tr(),
      child: SelectAmountValue(
        enableDecimal: false,
        amountPassed: selectedPeriodLength.toString(),
        setSelectedAmount: (amount, _) {
          setSelectedPeriodLength(amount);
        },
        next: () async {
          popRoute(context);
        },
        nextLabel: "set-period-length".tr(),
      ),
    ),
  );
}

Future<void> selectRecurrence(
    {required BuildContext context,
    required String selectedRecurrence,
    required int selectedPeriodLength,
    required onChanged(
      String selectedRecurrence,
      BudgetReoccurence selectedRecurrenceEnum,
      String selectedRecurrenceDisplay,
    )}) async {
  openBottomSheet(
    context,
    PopupFramework(
      title: "select-period".tr(),
      child: RadioItems(
        items: ["Daily", "Weekly", "Monthly", "Yearly"],
        initial: selectedRecurrence,
        displayFilter: (item) {
          return item.toString().toLowerCase().tr();
        },
        onChanged: (value) {
          String selectedRecurrence = value;
          BudgetReoccurence selectedRecurrenceEnum = enumRecurrence[value];
          String selectedRecurrenceDisplay;
          if (selectedPeriodLength == 1) {
            selectedRecurrenceDisplay = nameRecurrence[value].toString().tr();
          } else {
            selectedRecurrenceDisplay = namesRecurrence[value].toString().tr();
          }
          onChanged(selectedRecurrence, selectedRecurrenceEnum,
              selectedRecurrenceDisplay);
          popRoute(
            context,
          );
        },
      ),
    ),
  );
}

void setSelectedPeriodLength({
  required double period,
  required String selectedRecurrence,
  required setPeriodLength(
    int selectedPeriodLength,
    String selectedRecurrenceDisplay,
  ),
}) {
  int selectedPeriodLength;
  String selectedRecurrenceDisplay;
  try {
    selectedPeriodLength = period.toInt();

    if (selectedPeriodLength == 1) {
      selectedRecurrenceDisplay = nameRecurrence[selectedRecurrence];
    } else {
      selectedRecurrenceDisplay = namesRecurrence[selectedRecurrence];
    }
    setPeriodLength(selectedPeriodLength, selectedRecurrenceDisplay);
  } catch (e) {
    selectedPeriodLength = 0;
    if (selectedPeriodLength == 1) {
      selectedRecurrenceDisplay = nameRecurrence[selectedRecurrence];
    } else {
      selectedRecurrenceDisplay = namesRecurrence[selectedRecurrence];
    }
    setPeriodLength(selectedPeriodLength, selectedRecurrenceDisplay);
  }
  return;
}

class SelectSubcategoryChips extends StatelessWidget {
  const SelectSubcategoryChips(
      {required this.selectedCategoryPk,
      required this.selectedSubCategoryPk,
      required this.setSelectedSubCategory,
      this.padding = EdgeInsetsDirectional.zero,
      super.key});
  final String selectedCategoryPk;
  final String? selectedSubCategoryPk;
  final Function(TransactionCategory category) setSelectedSubCategory;
  final EdgeInsetsDirectional padding;
  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<TransactionCategory>>(
      stream: database.watchAllSubCategoriesOfMainCategory(selectedCategoryPk,
          hideArchived: true),
      builder: (context, snapshot) {
        List<TransactionCategory> subCategories = snapshot.data ?? [];
        return AnimatedSizeSwitcher(
          child: (subCategories.length <= 0)
              ? Container()
              : Column(
                  children: [
                    Padding(
                      padding: padding,
                      child: SelectChips(
                        allowMultipleSelected: false,
                        selectedColor: Theme.of(context)
                            .colorScheme
                            .background
                            .withOpacity(0.6),
                        onLongPress: (category) {
                          pushRoute(
                            context,
                            AddCategoryPage(
                              category: category,
                              routesToPopAfterDelete:
                                  RoutesToPopAfterDelete.One,
                            ),
                          );
                        },
                        items: subCategories,
                        getSelected: (TransactionCategory category) {
                          return selectedSubCategoryPk == category.categoryPk;
                        },
                        onSelected: (TransactionCategory category) {
                          setSelectedSubCategory(category);
                        },
                        getCustomSelectedColor: (TransactionCategory category) {
                          return dynamicPastel(
                            context,
                            lightenPastel(
                              HexColor(
                                category.colour,
                                defaultColor:
                                    Theme.of(context).colorScheme.primary,
                              ),
                              amount: 0.3,
                            ),
                            amountDark: 0.55,
                            amountLight: 0.3,
                          ).withOpacity(
                            Theme.of(context).brightness == Brightness.light
                                ? 0.8
                                : 1,
                          );
                        },
                        getCustomBorderColor: (TransactionCategory category) {
                          if (selectedSubCategoryPk == category.categoryPk)
                            return lightenPastel(
                              HexColor(
                                category.colour,
                                defaultColor:
                                    Theme.of(context).colorScheme.primary,
                              ),
                              amount: Theme.of(context).brightness ==
                                      Brightness.light
                                  ? 0.8
                                  : 0.4,
                            ).withOpacity(
                              Theme.of(context).brightness == Brightness.light
                                  ? 0.8
                                  : 0.65,
                            );
                          return dynamicPastel(
                            context,
                            lightenPastel(
                              HexColor(
                                category.colour,
                                defaultColor:
                                    Theme.of(context).colorScheme.primary,
                              ),
                              amount: 0.3,
                            ),
                            amount: 0.4,
                          ).withOpacity(
                            Theme.of(context).brightness == Brightness.light
                                ? 0.5
                                : 0.7,
                          );
                        },
                        getLabel: (TransactionCategory category) {
                          return category.name;
                        },
                        extraWidgetAfter: SelectChipsAddButtonExtraWidget(
                          openPage: AddCategoryPage(
                            routesToPopAfterDelete: RoutesToPopAfterDelete.One,
                            mainCategoryPkWhenSubCategory: selectedCategoryPk,
                          ),
                        ),
                        getAvatar: (TransactionCategory category) {
                          return LayoutBuilder(builder: (context, constraints) {
                            return CategoryIcon(
                              categoryPk: "-1",
                              category: category,
                              emojiSize: constraints.maxWidth * 0.73,
                              emojiScale: 1.2,
                              size: constraints.maxWidth,
                              sizePadding: 0,
                              noBackground: true,
                              canEditByLongPress: false,
                              margin: EdgeInsetsDirectional.zero,
                            );
                          });
                        },
                      ),
                    ),
                  ],
                ),
        );
      },
    );
  }
}

List<dynamic>
    getTransactionSpecialTypesToShowGivenInitialTypeWhenAddingTransaction(
        TransactionSpecialType? transactionType, bool isAddedToLoanObjective) {
  List<dynamic> defaultList = [
    null,
    ...TransactionSpecialType.values,
    //"installments"
  ];
  if (isAddedToLoanObjective)
    return [
      null,
      TransactionSpecialType.upcoming,
      TransactionSpecialType.repetitive,
      TransactionSpecialType.subscription,
    ];
  else if (transactionType == null)
    return defaultList;
  else if ([TransactionSpecialType.credit, TransactionSpecialType.debt]
      .contains(transactionType))
    return [TransactionSpecialType.credit, TransactionSpecialType.debt];
  else if ([
    TransactionSpecialType.subscription,
  ].contains(transactionType))
    return [TransactionSpecialType.subscription];
  else if ([
    TransactionSpecialType.upcoming,
    TransactionSpecialType.repetitive,
    TransactionSpecialType.subscription,
  ].contains(transactionType))
    return [
      TransactionSpecialType.upcoming,
      TransactionSpecialType.repetitive,
      TransactionSpecialType.subscription
    ];
  return defaultList;
}

class TitleInput extends StatefulWidget {
  const TitleInput({
    required this.setSelectedTitle,
    this.titleInputController,
    this.titleInputScrollController,
    required this.setSelectedCategory,
    required this.setSelectedSubCategory,
    this.padding = const EdgeInsetsDirectional.symmetric(horizontal: 22),
    this.alsoSearchCategories = true,
    this.onNewRecommendedTitle,
    this.onRecommendedTitleTapped,
    this.handleOnRecommendedTitleTapped = true,
    this.unfocusWhenRecommendedTapped = true,
    this.onSubmitted,
    this.autoFocus,
    this.showCategoryIconForRecommendedTitles = true,
    this.labelText,
    this.textToSearchFilter,
    this.getTextToExclude,
    this.onDeleteButton,
    this.tryToCompleteSearch = false,
    this.resizePopupWhenChanged = false,
    this.focusNode,
    this.clearWhenUnfocused = false,
    this.maxLines,
    this.onUnfocused,
    super.key,
  });
  // Called when the user leaves the field.
  final VoidCallback? onUnfocused;
  final Function(String title) setSelectedTitle;
  final TextEditingController? titleInputController;
  final ScrollController? titleInputScrollController;
  final Function(TransactionCategory category) setSelectedCategory;
  final Function(TransactionCategory category) setSelectedSubCategory;
  final EdgeInsetsDirectional padding;
  final bool alsoSearchCategories;
  final VoidCallback? onNewRecommendedTitle;
  final Function(TransactionAssociatedTitleWithCategory)?
      onRecommendedTitleTapped;
  final bool handleOnRecommendedTitleTapped;
  final bool unfocusWhenRecommendedTapped;
  final Function(String)? onSubmitted;
  final bool? autoFocus;
  final bool showCategoryIconForRecommendedTitles;
  final String? labelText;
  final String Function(String)? textToSearchFilter;
  final List<String> Function(String)? getTextToExclude;
  final VoidCallback? onDeleteButton;
  final bool tryToCompleteSearch;
  final bool resizePopupWhenChanged;
  final FocusNode? focusNode;
  final bool clearWhenUnfocused;
  final int? maxLines;

  @override
  State<TitleInput> createState() => _TitleInputState();
}

class _TitleInputState extends State<TitleInput> {
  late TextEditingController _titleInputController;

  @override
  void initState() {
    super.initState();
    if (widget.titleInputController == null) {
      _titleInputController = new TextEditingController();
    } else {
      _titleInputController = widget.titleInputController!;
    }
  }

  List<TransactionAssociatedTitleWithCategory> foundAssociatedTitles = [];

  void fixResizingPopup() {
    Future.delayed(Duration(milliseconds: 100), () {
      bottomSheetControllerGlobal.snapToExtent(1,
          duration: Duration(milliseconds: 625));
    });
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: widget.padding,
      child: ClipRRect(
        borderRadius: BorderRadiusDirectional.circular(
            getPlatform() == PlatformOS.isIOS ? 8 : 15),
        child: Column(
          children: [
            Focus(
              onFocusChange: (value) {
                if (value == false) widget.onUnfocused?.call();
                if (value == false && widget.clearWhenUnfocused == true)
                  setState(() {
                    foundAssociatedTitles = [];
                  });
              },
              child: TextInput(
                // To allow the user to select and scroll to the dropdown options
                handleOnTapOutside: false,
                maxLines: widget.maxLines,
                focusNode: widget.focusNode,
                scrollController: widget.titleInputScrollController,
                borderRadius: BorderRadius.zero,
                padding: EdgeInsetsDirectional.zero,
                labelText: widget.labelText ?? "title-placeholder".tr(),
                icon: appStateSettings["outlinedIcons"]
                    ? Icons.title_outlined
                    : Icons.title_rounded,
                controller: _titleInputController,
                onChanged: (text) async {
                  widget.setSelectedTitle(text);
                  List<TransactionAssociatedTitleWithCategory>
                      newFoundAssociatedTitles = [];
                  if (text.trim() != "") {
                    newFoundAssociatedTitles =
                        await database.getSimilarAssociatedTitles(
                      title: widget.textToSearchFilter != null
                          ? widget.textToSearchFilter!(text)
                          : text,
                      excludeTitles: widget.getTextToExclude != null
                          ? widget.getTextToExclude!(text)
                          : [],
                      limit: enableDoubleColumn(context) ? 5 : 3,
                      alsoSearchCategories: widget.alsoSearchCategories,
                      tryToCompleteSearch: widget.tryToCompleteSearch,
                    );
                  }

                  if (foundAssociatedTitles.toString() !=
                      newFoundAssociatedTitles.toString()) {
                    if (widget.resizePopupWhenChanged) fixResizingPopup();
                    if (widget.onNewRecommendedTitle != null)
                      widget.onNewRecommendedTitle!();
                  }

                  foundAssociatedTitles = newFoundAssociatedTitles;
                  setState(() {});
                },
                onSubmitted: widget.onSubmitted,
                autoFocus:
                    widget.autoFocus ?? kIsWeb && getIsFullScreen(context),
              ),
            ),
            AnimatedSizeSwitcher(
              child: foundAssociatedTitles.length <= 0
                  ? Container(
                      key: ValueKey(0),
                    )
                  : AnimatedSize(
                      key: ValueKey(1),
                      duration: Duration(milliseconds: 250),
                      curve: Curves.easeInOut,
                      alignment: AlignmentDirectional.topCenter,
                      child: Column(
                        children: [
                          HorizontalBreak(
                            padding: EdgeInsetsDirectional.zero,
                            color: dynamicPastel(
                              context,
                              Theme.of(context).colorScheme.secondaryContainer,
                              amount: 0.1,
                              inverse: true,
                            ),
                          ),
                          for (TransactionAssociatedTitleWithCategory foundAssociatedTitle
                              in foundAssociatedTitles)
                            Container(
                              color: appStateSettings["materialYou"]
                                  ? Theme.of(context)
                                      .colorScheme
                                      .secondaryContainer
                                  : getColor(context, "canvasContainer"),
                              child: Tappable(
                                borderRadius: 0,
                                color: Colors.transparent,
                                onTap: () async {
                                  if (widget.handleOnRecommendedTitleTapped) {
                                    if (foundAssociatedTitle
                                            .category.mainCategoryPk !=
                                        null) {
                                      widget.setSelectedCategory(
                                          await database.getCategoryInstance(
                                              foundAssociatedTitle
                                                  .category.mainCategoryPk!));
                                      widget.setSelectedSubCategory(
                                          foundAssociatedTitle.category);
                                    } else {
                                      widget.setSelectedCategory(
                                          foundAssociatedTitle.category);
                                    }

                                    if (foundAssociatedTitle.type !=
                                            TitleType.CategoryName &&
                                        foundAssociatedTitle.type !=
                                            TitleType.SubCategoryName) {
                                      widget.setSelectedTitle(
                                          foundAssociatedTitle.title.title);
                                      setTextInput(_titleInputController,
                                          foundAssociatedTitle.title.title);
                                    } else {
                                      widget.setSelectedTitle("");
                                      setTextInput(_titleInputController, "");
                                    }

                                    if (widget.unfocusWhenRecommendedTapped)
                                      FocusScope.of(context).unfocus();
                                  }

                                  setState(() {
                                    foundAssociatedTitles = [];
                                  });

                                  if (widget.onRecommendedTitleTapped != null)
                                    widget.onRecommendedTitleTapped!(
                                        foundAssociatedTitle);
                                  if (widget.resizePopupWhenChanged)
                                    fixResizingPopup();
                                },
                                child: Row(
                                  children: [
                                    if (widget
                                        .showCategoryIconForRecommendedTitles)
                                      IgnorePointer(
                                        child: CategoryIcon(
                                          categoryPk: foundAssociatedTitle
                                              .title.categoryFk,
                                          size: 23,
                                          margin: EdgeInsetsDirectional.zero,
                                          sizePadding: 16,
                                          borderRadius: 0,
                                        ),
                                      ),
                                    SizedBox(width: 13),
                                    Expanded(
                                        child: Padding(
                                      padding: widget
                                              .showCategoryIconForRecommendedTitles
                                          ? EdgeInsetsDirectional.zero
                                          : const EdgeInsetsDirectional.only(
                                              bottom: 12, top: 11, start: 5),
                                      child: TextFont(
                                        text: "",
                                        richTextSpan: generateSpans(
                                          context: context,
                                          fontSize: 16,
                                          mainText:
                                              foundAssociatedTitle.title.title,
                                          boldedText: foundAssociatedTitle
                                              .partialTitleString,
                                        ),
                                      ),
                                    )),
                                    Opacity(
                                      opacity: 0.65,
                                      child: foundAssociatedTitle.type ==
                                                  TitleType.CategoryName ||
                                              foundAssociatedTitle.type ==
                                                  TitleType.SubCategoryName
                                          ? Padding(
                                              padding:
                                                  const EdgeInsetsDirectional
                                                      .symmetric(
                                                      horizontal: 7.5),
                                              child: Icon(
                                                appStateSettings[
                                                        "outlinedIcons"]
                                                    ? Icons.category_outlined
                                                    : Icons.category_rounded,
                                                size: 20,
                                              ),
                                            )
                                          : IconButtonScaled(
                                              iconData: appStateSettings[
                                                      "outlinedIcons"]
                                                  ? Icons.clear_outlined
                                                  : Icons.clear_rounded,
                                              iconSize: 18,
                                              scale: 1.1,
                                              onTap: () async {
                                                if (widget.onDeleteButton !=
                                                    null)
                                                  widget.onDeleteButton!();
                                                if (widget
                                                    .resizePopupWhenChanged)
                                                  fixResizingPopup();

                                                DeletePopupAction? action =
                                                    await deleteAssociatedTitlePopup(
                                                  context,
                                                  title: foundAssociatedTitle
                                                      .title,
                                                  routesToPopAfterDelete:
                                                      RoutesToPopAfterDelete
                                                          .None,
                                                );
                                                if (action ==
                                                    DeletePopupAction.Delete) {
                                                  foundAssociatedTitles.remove(
                                                      foundAssociatedTitle);
                                                  setState(() {});
                                                }
                                              },
                                            ),
                                    ),
                                    SizedBox(width: 5),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

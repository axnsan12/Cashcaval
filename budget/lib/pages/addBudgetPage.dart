import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/addWalletPage.dart';
import 'package:budget/pages/editBudgetLimitsPage.dart';
import 'package:budget/pages/editBudgetPage.dart';
import 'package:budget/pages/settingsPage.dart';
import 'package:budget/struct/budgetTransactionTypes.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/budgetTransactionTypes.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/incomeExpenseTabSelector.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/browsableChips.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/saveBottomButton.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/selectCategory.dart';
import 'package:budget/widgets/selectColor.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:drift/drift.dart' hide Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'dart:async';
import 'package:budget/colors.dart';
import 'package:provider/provider.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/listItem.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:budget/widgets/sliverStickyLabelDivider.dart';
import 'package:budget/widgets/tappableTextEntry.dart';

class AddBudgetPage extends StatefulWidget {
  AddBudgetPage({
    Key? key,
    this.budget,
    this.isAddedOnlyBudget = false,
    required this.routesToPopAfterDelete,
  }) : super(key: key);
  final bool isAddedOnlyBudget;

  //When a budget is passed in, we are editing that budget
  final Budget? budget;

  final RoutesToPopAfterDelete routesToPopAfterDelete;

  @override
  _AddBudgetPageState createState() => _AddBudgetPageState();
}

dynamic namesRecurrence = {
  "Custom": "custom",
  "Daily": "days",
  "Weekly": "weeks",
  "Monthly": "months",
  "Yearly": "years",
  BudgetReoccurence.custom: "custom",
  BudgetReoccurence.daily: "days",
  BudgetReoccurence.weekly: "weeks",
  BudgetReoccurence.monthly: "months",
  BudgetReoccurence.yearly: "years",
};

dynamic nameRecurrence = {
  "Custom": "custom",
  "Daily": "day",
  "Weekly": "week",
  "Monthly": "month",
  "Yearly": "year",
  BudgetReoccurence.custom: "custom",
  BudgetReoccurence.daily: "day",
  BudgetReoccurence.weekly: "week",
  BudgetReoccurence.monthly: "month",
  BudgetReoccurence.yearly: "year",
};

dynamic enumRecurrence = {
  "Custom": BudgetReoccurence.custom,
  "Daily": BudgetReoccurence.daily,
  "Weekly": BudgetReoccurence.weekly,
  "Monthly": BudgetReoccurence.monthly,
  "Yearly": BudgetReoccurence.yearly,
  BudgetReoccurence.custom: "Custom",
  BudgetReoccurence.daily: "Daily",
  BudgetReoccurence.weekly: "Weekly",
  BudgetReoccurence.monthly: "Monthly",
  BudgetReoccurence.yearly: "Yearly",
};

class _AddBudgetPageState extends State<AddBudgetPage> {
  bool? canAddBudget;
  List<String>? selectedCategoryPks;
  List<String>? selectedCategoryPksExclude;
  double? selectedAmount;
  String? selectedAmountCalculation;
  String? selectedTitle;
  int selectedPeriodLength = 1;
  DateTime selectedStartDate = DateTime.now().firstDayOfMonth();
  DateTime? selectedEndDate;
  late Color? selectedColor =
      widget.budget?.colour == null ? null : HexColor(widget.budget?.colour);
  String selectedRecurrence = "Monthly";
  bool selectedPin = true;
  bool selectedIncome = false;
  bool selectedAddedTransactionsOnly = false;
  // Null applies no filter, as stored on some automatic budgets.
  List<BudgetTransactionFilters>? selectedBudgetTransactionFilters = [
    BudgetTransactionFilters.defaultBudgetTransactionFilters
  ];
  List<String>? selectedMemberTransactionFilters;
  bool hasBalanceCorrectionCategory = false;
  FocusNode _titleFocusNode = FocusNode();
  bool increaseBudgetWarningShown = false;
  List<String>? selectedWalletFks = null;
  String selectedWalletPk = appStateSettings["selectedWalletPk"];

  // BudgetsCompanion budget = BudgetsCompanion();

  Future<void> selectColor(BuildContext context) async {
    openBottomSheet(
      context,
      PopupFramework(
        title: "select-color".tr(),
        child: SelectColor(
          selectedColor: selectedColor,
          setSelectedColor: setSelectedColor,
        ),
      ),
    );
  }

  // Shared budgets are a debug-only feature of Cashcaval's base. They keep their
  // stored filters and show no type tabs.
  bool get isSharedBudget => widget.budget?.sharedKey != null;

  // The Automatic tab's sections: types, accounts and categories.
  bool get showAutomaticSections =>
      selectedAddedTransactionsOnly == false && isSharedBudget == false;

  setSelectedIncome(bool income) {
    setState(() {
      selectedIncome = income;
    });
    determineBottomButton();
    return;
  }

  setSelectedWalletPk(String walletPkPassed) {
    selectedWalletPk = walletPkPassed;
  }

  // Switches between the Automatic and Manual tabs. The categories and
  // accounts picked on the Automatic tab stay in place; createBudget leaves
  // them out of a new manual budget.
  setAddedTransactionsOnly(bool addedOnly) {
    setState(() {
      selectedAddedTransactionsOnly = addedOnly;
    });
    determineBottomButton();
  }

  // Answers a tap on the type tabs. An existing budget keeps its type: the
  // snackbar explains, and the rebuild moves the tab back.
  void onBudgetTypeTabChanged(bool addedOnly) {
    if (widget.budget != null) {
      if (addedOnly != widget.budget!.addedTransactionsOnly) {
        openSnackbar(SnackbarMessage(
          title: "budget-type-locked".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.lock_outlined
              : Icons.lock_rounded,
        ));
      }
      setState(() {});
      return;
    }
    setAddedTransactionsOnly(addedOnly);
  }

  void setSelectedCategories(List<String>? categories) {
    setState(() {
      selectedCategoryPks = categories;
      selectedCategoryPksExclude = null;
    });
    determineBottomButton();
    return;
  }

  void setSelectedCategoriesExclude(List<String>? categories) {
    setState(() {
      selectedCategoryPksExclude = categories;
      selectedCategoryPks = null;
    });
    determineBottomButton();
    return;
  }

  void setSelectedPin() {
    setState(() {
      selectedPin = !selectedPin;
    });
    determineBottomButton();
    return;
  }

  void setSelectedTitle(String title) {
    setState(() {
      selectedTitle = title;
    });
    determineBottomButton();
    return;
  }

  void setSelectedColor(Color? color) {
    setState(() {
      selectedColor = color;
    });
    determineBottomButton();
    return;
  }

  void setSelectedAmount(double amount, String amountStringCalculation) {
    setState(() {
      selectedAmount = amount;
    });
  }

  Future addBudget() async {
    loadingIndeterminateKey.currentState?.setVisibility(true);
    Budget createdBudget = await createBudget();
    print("Added budget");
    int result = await database.createOrUpdateBudget(
        insert: widget.budget == null, createdBudget);
    loadingIndeterminateKey.currentState?.setVisibility(false);
    if (result == -1 && appStateSettings["sharedBudgets"] == true) {
      openPopup(
        context,
        title: "No Connection",
        icon: appStateSettings["outlinedIcons"]
            ? Icons.signal_wifi_connected_no_internet_4_outlined
            : Icons.signal_wifi_connected_no_internet_4_rounded,
        description:
            "You can only update the details of a shared category online.",
        onCancel: () {
          popRoute(context);
          popRoute(context);
        },
        onSubmit: () {
          popRoute(context);
        },
        onSubmitLabel: "ok".tr(),
        onCancelLabel: "Exit Without Saving",
      );
    } else {
      savingHapticFeedback();
      popRoute(context);
    }
  }

  Future<Budget> createBudget() async {
    Budget? currentInstance;
    if (widget.budget != null) {
      currentInstance =
          await database.getBudgetInstance(widget.budget!.budgetPk);
    }
    // A new manual budget saves no categories, accounts or filters. An
    // existing budget keeps its type, so its picks pass through unchanged.
    bool dropAutomaticPicks =
        selectedAddedTransactionsOnly && widget.budget == null;
    bool shared = currentInstance?.sharedKey != null;
    return await Budget(
      budgetPk: widget.budget != null ? widget.budget!.budgetPk : "-1",
      name: selectedTitle ?? "",
      amount: selectedAmount ?? 0,
      colour: toHexString(selectedColor),
      startDate: selectedStartDate,
      endDate: selectedEndDate ?? DateTime.now(),
      categoryFks: dropAutomaticPicks ? null : selectedCategoryPks,
      categoryFksExclude:
          dropAutomaticPicks ? null : selectedCategoryPksExclude,
      addedTransactionsOnly: selectedAddedTransactionsOnly,
      // TODO make this work excludeAddedTransactions
      periodLength: selectedPeriodLength,
      reoccurrence: mapRecurrence(selectedRecurrence),
      dateCreated:
          widget.budget != null ? widget.budget!.dateCreated : DateTime.now(),
      dateTimeModified: null,
      order: widget.budget != null
          ? widget.budget!.order
          : await database.getAmountOfBudgets(),
      walletFk: selectedWalletPk,
      pinned: selectedPin,
      archived: widget.budget?.archived ?? false,
      sharedKey: widget.budget != null ? currentInstance!.sharedKey : null,
      sharedOwnerMember:
          widget.budget != null ? currentInstance!.sharedOwnerMember : null,
      sharedDateUpdated:
          widget.budget != null ? currentInstance!.sharedDateUpdated : null,
      sharedMembers:
          widget.budget != null ? currentInstance!.sharedMembers : null,
      sharedAllMembersEver:
          widget.budget != null ? currentInstance!.sharedAllMembersEver : null,
      budgetTransactionFilters: budgetTransactionFiltersToSave(
        addedTransactionsOnly: selectedAddedTransactionsOnly,
        shared: shared,
        selected: selectedBudgetTransactionFilters,
        existing: widget.budget,
      ),
      memberTransactionFilters: selectedAddedTransactionsOnly || shared
          ? null
          : selectedMemberTransactionFilters,
      isAbsoluteSpendingLimit:
          currentInstance?.isAbsoluteSpendingLimit ?? false,
      income: selectedIncome,
      walletFks: dropAutomaticPicks ? null : selectedWalletFks,
    );
  }

  Budget? budgetInitial;

  void showDiscardChangesPopupIfNotEditing() async {
    Budget budgetCreated = await createBudget();
    budgetCreated = budgetCreated.copyWith(
        dateCreated: budgetInitial?.dateCreated,
        endDate: budgetInitial?.endDate);
    if (budgetCreated != budgetInitial && widget.budget == null) {
      discardChangesPopup(context, forceShow: true);
    } else {
      popRoute(context);
    }
  }

  @override
  void initState() {
    super.initState();
    checkBalanceCorrectionCategory();
    Future.delayed(Duration.zero, () async {
      if (widget.budget == null) {
        if (widget.isAddedOnlyBudget) {
          setAddedTransactionsOnly(true);
        } else {
          await openBottomSheet(
            context,
            fullSnap: false,
            SelectBudgetTypePopup(onSelected: setAddedTransactionsOnly),
          );
          if (mounted == false) return;
          await openBottomSheet(
            context,
            fullSnap: false,
            SelectBudgetIncomeTypePopup(setBudgetIncome: setSelectedIncome),
          );
        }
        // The type sheets only set up the form, so "Discard Changes?"
        // compares against the budget as it stands after them.
        if (mounted == false) return;
        budgetInitial = await createBudget();
      }
    });

    if (widget.budget != null) {
      //We are editing a budget
      //Fill in the information from the passed in budget
      selectedIncome = widget.budget!.income;
      selectedTitle = widget.budget!.name;
      selectedPin = widget.budget!.pinned;
      selectedAmount = widget.budget!.amount;
      selectedAddedTransactionsOnly = widget.budget!.addedTransactionsOnly;
      selectedPeriodLength = widget.budget!.periodLength;
      selectedRecurrence = widget.budget!.reoccurrence == null
          ? "Monthly"
          : enumRecurrence[widget.budget!.reoccurrence];
      selectedStartDate = widget.budget!.startDate;
      selectedEndDate = widget.budget!.endDate;
      selectedColor = widget.budget!.colour == null
          ? null
          : HexColor(widget.budget!.colour);
      selectedWalletPk = widget.budget!.walletFk;
      selectedWalletFks = widget.budget!.walletFks;

      // Manual budgets store no filters. Null on an automatic budget applies
      // no filter, so it stays null until the user picks types.
      selectedBudgetTransactionFilters = widget.budget!.addedTransactionsOnly
          ? [BudgetTransactionFilters.defaultBudgetTransactionFilters]
          : widget.budget!.budgetTransactionFilters;
      selectedMemberTransactionFilters =
          widget.budget!.memberTransactionFilters ?? null;

      var amountString = widget.budget!.amount.toStringAsFixed(2);
      if (amountString.substring(amountString.length - 2) == "00") {
        selectedAmountCalculation =
            amountString.substring(0, amountString.length - 3);
      } else {
        selectedAmountCalculation = amountString;
      }

      selectedCategoryPks = widget.budget!.categoryFks;
      selectedCategoryPksExclude = widget.budget!.categoryFksExclude;
      //Set to false because we can't save until we made some changes
      setState(() {
        canAddBudget = false;
      });
    }
  }

  // Shows the Balance Correction row of the types sheet only when the
  // database has that category.
  void checkBalanceCorrectionCategory() {
    Future.delayed(Duration.zero, () async {
      try {
        await database.getCategory("0").$2;
        hasBalanceCorrectionCategory = true;
      } catch (e) {
        hasBalanceCorrectionCategory = false;
      }
      if (mounted) setState(() {});
    });
  }

  setSelectedBudgetFilters(List<BudgetTransactionFilters> filters) {
    setState(() {
      selectedBudgetTransactionFilters = filters;
    });
    determineBottomButton();
  }

  @override
  void dispose() {
    _titleFocusNode.dispose();
    super.dispose();
  }

  determineBottomButton() {
    if (selectedTitle != null &&
        (selectedAmount ?? 0) >= 0 &&
        selectedAmount != null &&
        ((selectedRecurrence == "Custom" && selectedEndDate != null) ||
            (selectedRecurrence != "Custom" && selectedPeriodLength != 0))) {
      if (canAddBudget != true) {
        this.setState(() {
          canAddBudget = true;
        });
        return true;
      }
    } else {
      if (canAddBudget != false) {
        this.setState(() {
          canAddBudget = false;
        });
        return false;
      }
    }
  }

  discardChangesPopupIfBudgetPassed() async {
    Budget? currentInstance;
    if (widget.budget != null) {
      currentInstance =
          await database.getBudgetInstance(widget.budget!.budgetPk);
    }
    discardChangesPopup(
      context,
      previousObject: widget.budget!.copyWith(
        sharedKey: Value(currentInstance!.sharedKey),
        sharedOwnerMember: Value(currentInstance.sharedOwnerMember),
        sharedDateUpdated: Value(currentInstance.sharedDateUpdated),
        sharedMembers: Value(currentInstance.sharedMembers),
        sharedAllMembersEver: Value(currentInstance.sharedAllMembersEver),
        isAbsoluteSpendingLimit: currentInstance.isAbsoluteSpendingLimit,
      ),
      currentObject: await createBudget(),
    );
  }

  void checkPopupBalanceCorrectionSelectedWarning(
      BuildContext context, List<String>? categories) {
    if (categories?.contains("0") == true) {
      openPopup(
        context,
        title: "balance-correction-selected".tr(),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.bar_chart_outlined
            : Icons.bar_chart_rounded,
        description: "balance-correction-selected-info".tr(),
        onSubmit: () {
          popRoute(context);
        },
        onSubmitLabel: "ok".tr(),
        onCancel: () {
          popRoute(context);
          openTransactionTypesInfo();
        },
        onCancelLabel: "info".tr(),
      );
    }
  }

  void openTransactionTypesInfo() {
    openBottomSheet(
      context,
      fullSnap: false,
      IncludedTransactionTypesSheet(
        isIncomeBudget: selectedIncome,
        filters: selectedBudgetTransactionFilters,
        onChanged: setSelectedBudgetFilters,
        showBalanceCorrection: hasBalanceCorrectionCategory,
      ),
    );
  }

  GlobalKey<_BudgetDetailsState> _budgetDetailsStateKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    double? budgetAmount = widget.budget == null
        ? null
        : budgetAmountToPrimaryCurrency(
            Provider.of<AllWallets>(context, listen: true), widget.budget!);

    return WillPopScope(
      onWillPop: () async {
        if (widget.budget != null) {
          discardChangesPopupIfBudgetPassed();
        } else {
          showDiscardChangesPopupIfNotEditing();
        }
        return false;
      },
      child: PageFramework(
        resizeToAvoidBottomInset: true,
        dragDownToDismiss: true,
        title: widget.budget == null ? "add-budget".tr() : "edit-budget".tr(),
        onBackButton: () async {
          if (widget.budget != null) {
            discardChangesPopupIfBudgetPassed();
          } else {
            showDiscardChangesPopupIfNotEditing();
          }
        },
        onDragDownToDismiss: () async {
          if (widget.budget != null) {
            discardChangesPopupIfBudgetPassed();
          } else {
            showDiscardChangesPopupIfNotEditing();
          }
        },
        actions: [
          CustomPopupMenuButton(
            showButtons: true,
            keepOutFirst: true,
            items: [
              DropdownItemMenu(
                id: "budgets-info",
                label: "info".tr(),
                icon: appStateSettings["outlinedIcons"]
                    ? Icons.info_outlined
                    : Icons.info_outline_rounded,
                action: () => showBudgetsInfoPopup(context),
              ),
              if (widget.budget != null &&
                  mapRecurrence(selectedRecurrence) ==
                      BudgetReoccurence.custom &&
                  canAddBudget == true)
                DropdownItemMenu(
                  id: "duplicate-budget",
                  label: "duplicate-budget".tr(),
                  icon: appStateSettings["outlinedIcons"]
                      ? Icons.copy_outlined
                      : Icons.copy_rounded,
                  action: () async {
                    Budget savedBudget = await createBudget();
                    duplicateBudgetPopup(
                      context,
                      budget: savedBudget,
                    );
                  },
                ),
              if (widget.budget != null &&
                  widget.routesToPopAfterDelete !=
                      RoutesToPopAfterDelete.PreventDelete)
                DropdownItemMenu(
                  id: "delete-budget",
                  label: "delete-budget".tr(),
                  icon: appStateSettings["outlinedIcons"]
                      ? Icons.delete_outlined
                      : Icons.delete_rounded,
                  action: () {
                    deleteBudgetPopup(
                      context,
                      budget: widget.budget!,
                      routesToPopAfterDelete: widget.routesToPopAfterDelete,
                    );
                  },
                ),

              // DropdownItemMenu(
              //   id: "pin-to-home",
              //   label: selectedPin
              //       ? "pinned-to-homepage".tr()
              //       : "unpinned-to-homepage".tr(),
              //   icon: selectedPin
              //       ? Icons.push_pin_rounded
              //       : Icons.push_pin_outlined,
              //   action: () {
              //     setSelectedPin();
              //   },
              // ),
            ],
          ),
        ],
        staticOverlay: Align(
          alignment: AlignmentDirectional.bottomCenter,
          child: selectedTitle == "" || selectedTitle == null
              ? SaveBottomButton(
                  label: "set-name".tr(),
                  onTap: () async {
                    FocusScope.of(context).unfocus();
                    Future.delayed(Duration(milliseconds: 100), () {
                      _titleFocusNode.requestFocus();
                    });
                  },
                  disabled: false,
                )
              : selectedAmount == 0 || selectedAmount == null
                  ? SaveBottomButton(
                      label: "set-amount".tr(),
                      onTap: () async {
                        _budgetDetailsStateKey.currentState
                            ?.selectAmount(context);
                      },
                      disabled: false,
                    )
                  : SaveBottomButton(
                      label: widget.budget == null
                          ? "add-budget".tr()
                          : "save-changes".tr(),
                      onTap: () async {
                        await addBudget();
                      },
                      disabled: !(canAddBudget ?? false),
                    ),
        ),
        slivers: [
          ColumnSliver(
            centered: true,
            children: [
              Padding(
                padding: EdgeInsetsDirectional.symmetric(
                    horizontal: 13 + getHorizontalPaddingConstrained(context)),
                child: IncomeExpenseTabSelector(
                  onTabChanged: setSelectedIncome,
                  initialTabIsIncome: selectedIncome,
                  syncWithInitial: true,
                  hasBorderRadius: true,
                  incomeLabel: "savings-budget".tr(),
                  expenseLabel: "expense-budget".tr(),
                ),
              ),
              SizedBox(height: 10),
              // The name, amount and period sit in one outlined box.
              Padding(
                padding: EdgeInsetsDirectional.symmetric(
                    horizontal: 13 + getHorizontalPaddingConstrained(context)),
                child: OutlinedContainer(
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsetsDirectional.only(top: 4),
                    child: Column(
                      children: [
                        Padding(
                          padding: const EdgeInsetsDirectional.symmetric(
                              horizontal: 20),
                          child: IntrinsicWidth(
                            child: TextInput(
                              textAlign: TextAlign.center,
                              autoFocus: kIsWeb && getIsFullScreen(context),
                              focusNode: _titleFocusNode,
                              labelText: "name-placeholder".tr(),
                              bubbly: false,
                              initialValue: selectedTitle,
                              onChanged: (text) {
                                setSelectedTitle(text);
                              },
                              padding:
                                  EdgeInsetsDirectional.only(start: 7, end: 7),
                              fontSize: 30,
                              fontWeight: FontWeight.bold,
                              topContentPadding: 18,
                            ),
                          ),
                        ),
                        BudgetDetails(
                          showCurrentPeriod: true,
                          key: _budgetDetailsStateKey,
                          determineBottomButton: () {
                            determineBottomButton();
                          },
                          setSelectedAmount: setSelectedAmount,
                          initialSelectedAmount: selectedAmount,
                          setSelectedPeriodLength: (length) {
                            print("LENGTh");
                            print(selectedPeriodLength);
                            print(length);
                            setState(() {
                              selectedPeriodLength = length;
                            });
                          },
                          initialSelectedPeriodLength: selectedPeriodLength,
                          setSelectedRecurrence: (recurrence) {
                            setState(() {
                              selectedRecurrence = recurrence;
                            });
                          },
                          initialSelectedRecurrence: selectedRecurrence,
                          setSelectedStartDate: (date) {
                            setState(() {
                              selectedStartDate = date;
                            });
                          },
                          initialSelectedStartDate: selectedStartDate,
                          setSelectedEndDate: (date) {
                            setState(() {
                              selectedEndDate = date;
                            });
                          },
                          initialSelectedEndDate: selectedEndDate,
                          afterAmountEnteredDismissed: (amountEntered) {
                            if (widget.budget != null &&
                                amountEntered != null &&
                                budgetAmount != null) {
                              amountEntered =
                                  amountRatioToPrimaryCurrencyGivenPk(
                                          Provider.of<AllWallets>(context,
                                              listen: false),
                                          selectedWalletPk) *
                                      amountEntered;
                              if (budgetAmount < amountEntered &&
                                  increaseBudgetWarningShown == false) {
                                increaseBudgetWarningShown = true;
                                openPopup(
                                  context,
                                  title: "increase-budget-warning".tr(),
                                  description:
                                      "increase-budget-warning-description"
                                          .tr(),
                                  icon: appStateSettings["outlinedIcons"]
                                      ? Icons.warning_outlined
                                      : Icons.warning_rounded,
                                  onSubmitLabel: "ok".tr(),
                                  onSubmit: () {
                                    popRoute(context);
                                  },
                                );
                              }
                            }
                          },
                          setSelectedWalletPk: setSelectedWalletPk,
                          initialSelectedWalletPk: selectedWalletPk,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              SizedBox(height: 15),
            ],
          ),
          // SliverToBoxAdapter(
          //   child: widget.budget == null
          //       ? SizedBox.shrink()
          //       : Padding(
          //           padding: const EdgeInsetsDirectional.only(
          //             start: 20,
          //             end: 20,
          //             bottom: 15,
          //           ),
          //           child: SettingsContainer(
          //             isOutlined: true,
          //             onTap: () async {
          //               Budget budget = await createBudget();
          //               pushRoute(
          //                 context,
          //                 StreamBuilder<Budget>(
          //                   stream:
          //                       database.getBudget(widget.budget!.budgetPk),
          //                   builder: (context, snapshot) {
          //                     if (snapshot.data == null)
          //                       return SizedBox.shrink();
          //                     return EditBudgetLimitsPage(
          //                       budget: budget,
          //                       currentIsAbsoluteSpendingLimit:
          //                           snapshot.data!.isAbsoluteSpendingLimit,
          //                     );
          //                   },
          //                 ),
          //               );
          //             },
          //             title:  widget.budget?.income == true
          //                ? "set-saving-goals".tr()
          //                : "set-spending-goals".tr(),
          //             icon: appStateSettings["outlinedIcons"]
          //                 ? Icons.fact_check_outlined
          //                 : Icons.fact_check_rounded,
          //             iconScale: 1,
          //             isWideOutlined: true,
          //           ),
          //         ),
          // ),
          SliverToBoxAdapter(
            child: widget.budget == null
                ? SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsetsDirectional.only(
                      start: 24,
                      end: 24,
                      bottom: 15,
                    ),
                    child: SettingsContainer(
                      isOutlined: true,
                      onTap: () async {
                        Budget budget = await createBudget();
                        pushRoute(
                          context,
                          StreamBuilder<Budget>(
                            stream: database.getBudget(widget.budget!.budgetPk),
                            builder: (context, snapshot) {
                              if (snapshot.data == null)
                                return SizedBox.shrink();
                              return EditBudgetLimitsPage(
                                budget: budget,
                                currentIsAbsoluteSpendingLimit:
                                    snapshot.data!.isAbsoluteSpendingLimit,
                              );
                            },
                          ),
                        );
                      },
                      title: selectedIncome
                          ? "set-saving-goals".tr()
                          : "set-spending-goals".tr(),
                      icon: appStateSettings["outlinedIcons"]
                          ? Icons.fact_check_outlined
                          : Icons.fact_check_rounded,
                      iconScale: 1,
                      isWideOutlined: true,
                    ),
                  ),
          ),
          SliverToBoxAdapter(
            child: Container(
              height: 65,
              child: SelectColor(
                horizontalList: true,
                selectedColor: selectedColor,
                setSelectedColor: setSelectedColor,
              ),
            ),
          ),
          SliverToBoxAdapter(child: SizedBox(height: 15)),
          if (isSharedBudget == false)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsetsDirectional.symmetric(
                    horizontal: 13 + getHorizontalPaddingConstrained(context)),
                child: IncomeExpenseTabSelector(
                  onTabChanged: onBudgetTypeTabChanged,
                  initialTabIsIncome: selectedAddedTransactionsOnly,
                  syncWithInitial: true,
                  hasBorderRadius: true,
                  showIcons: false,
                  expenseLabel: "automatic-budget".tr(),
                  incomeLabel: "manual-budget".tr(),
                  expenseCustomIcon: Icon(
                    automaticBudgetIcon(),
                    size: 20,
                  ),
                  incomeCustomIcon: Icon(
                    manualBudgetIcon(),
                    size: 20,
                  ),
                ),
              ),
            ),
          SliverToBoxAdapter(child: SizedBox(height: 10)),
          SliverToBoxAdapter(
            child: AnimatedExpanded(
              expand: selectedAddedTransactionsOnly && isSharedBudget == false,
              child: ManualBudgetInfoBox(),
            ),
          ),
          SliverStickyLabelDivider(
            info: "included-transaction-types".tr(),
            visible: showAutomaticSections,
            sliver: SliverToBoxAdapter(
              child: AnimatedExpanded(
                expand: showAutomaticSections,
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(top: 5, bottom: 10),
                  child: IncludedTransactionTypeChips(
                    isIncomeBudget: selectedIncome,
                    filters: selectedBudgetTransactionFilters,
                    onChanged: setSelectedBudgetFilters,
                    onInfo: openTransactionTypesInfo,
                  ),
                ),
              ),
            ),
          ),
          SliverStickyLabelDivider(
            info: "included-accounts".tr(),
            visible: showAutomaticSections,
            sliver: SliverToBoxAdapter(
              child: WalletChipSelector(
                expand: showAutomaticSections,
                onSelected: (selected) {
                  selectedWalletFks = selected;
                  setState(() {});
                  determineBottomButton();
                },
                initiallySelectedWalletFks: selectedWalletFks,
              ),
            ),
          ),
          SliverStickyLabelDivider(
            info: "included-categories".tr(),
            extraInfo: getSelectedCategoriesText(selectedCategoryPks,
                    defaultText: "all-categories".tr())
                .toLowerCase(),
            visible: showAutomaticSections,
            sliver: SliverToBoxAdapter(
              child: AnimatedOpacity(
                duration: Duration(milliseconds: 500),
                opacity: (selectedCategoryPksExclude == null ||
                        selectedCategoryPksExclude?.isEmpty == true)
                    ? 1
                    : 0.3,
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(bottom: 5),
                  child: AnimatedExpanded(
                    expand: showAutomaticSections,
                    child: SelectCategory(
                      horizontalList: true,
                      selectedCategories: selectedCategoryPks,
                      setSelectedCategories: (categories) {
                        checkPopupBalanceCorrectionSelectedWarning(
                            context, categories);
                        setSelectedCategories(categories);
                      },
                      showSelectedAllCategoriesIfNoneSelected: true,
                    ),
                  ),
                ),
              ),
            ),
          ),
          SliverStickyLabelDivider(
            info: "excluded-categories".tr(),
            extraInfo: getSelectedCategoriesText(selectedCategoryPksExclude,
                    defaultText: "none-excluded".tr())
                .toLowerCase(),
            visible: showAutomaticSections,
            sliver: SliverToBoxAdapter(
              child: AnimatedOpacity(
                duration: Duration(milliseconds: 500),
                opacity: (selectedCategoryPks == null ||
                        selectedCategoryPks?.isEmpty == true)
                    ? 1
                    : 0.3,
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(bottom: 5),
                  child: AnimatedExpanded(
                    expand: showAutomaticSections,
                    child: SelectCategory(
                      horizontalList: true,
                      selectedCategories: selectedCategoryPksExclude,
                      setSelectedCategories: (categories) {
                        checkPopupBalanceCorrectionSelectedWarning(
                            context, categories);
                        setSelectedCategoriesExclude(categories);
                      },
                      showSelectedAllCategoriesIfNoneSelected: false,
                      fadeOutWhenSelected: true,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
        listWidgets: [
          SizedBox(height: 13),
          Container(height: 70),
        ],
      ),
    );
  }
}

class WalletChipSelector extends StatefulWidget {
  const WalletChipSelector(
      {required this.expand,
      required this.initiallySelectedWalletFks,
      required this.onSelected,
      super.key});
  final bool expand;
  final List<String>? initiallySelectedWalletFks;
  final Function(List<String>?) onSelected;

  @override
  State<WalletChipSelector> createState() => _WalletChipSelectorState();
}

class _WalletChipSelectorState extends State<WalletChipSelector> {
  late List<String>? selectedWalletFks;

  @override
  void initState() {
    selectedWalletFks = widget.initiallySelectedWalletFks;
    final Set<String> keysSet = Provider.of<AllWallets>(context, listen: false)
        .indexedByPk
        .keys
        .toSet();
    if (keysSet.any((value) => (selectedWalletFks ?? []).contains(value)) ==
        false) {
      selectedWalletFks = null;
      Future.delayed(Duration.zero, () => onSelected(null));
    }

    super.initState();
  }

  onSelected(TransactionWallet? item) {
    if (selectedWalletFks == null && item != null) {
      selectedWalletFks = [];
    }
    if (item != null) {
      if (selectedWalletFks!.contains(item.walletPk)) {
        selectedWalletFks!.remove(item.walletPk);
      } else {
        selectedWalletFks!.add(item.walletPk);
      }
    }
    if (item == null || (selectedWalletFks ?? []).length <= 0) {
      selectedWalletFks = null;
    }
    setState(() {});
    widget.onSelected(selectedWalletFks);
  }

  bool getSelected(TransactionWallet? item) {
    return selectedWalletFks == null && item == null
        ? true
        : (selectedWalletFks ?? []).contains(item?.walletPk);
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<TransactionWallet>>(
      stream: database.watchAllWallets(),
      builder: (context, snapshot) {
        if (snapshot.hasData) {
          return AnimatedExpanded(
            expand: widget.expand,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(height: 5),
                BrowsableChips(
                  title: "accounts".tr(),
                  items: [null, ...snapshot.data!],
                  onLongPress: (TransactionWallet? item) {
                    pushRoute(
                      context,
                      AddWalletPage(
                        wallet: item,
                        routesToPopAfterDelete:
                            RoutesToPopAfterDelete.PreventDelete,
                      ),
                    );
                  },
                  getLabel: (TransactionWallet? item) {
                    return item?.name ?? "all-accounts".tr();
                  },
                  onSelected: onSelected,
                  getSelected: getSelected,
                  getCustomBorderColor: (TransactionWallet? item) {
                    if (item == null) return null;
                    return dynamicPastel(
                      context,
                      lightenPastel(
                        HexColor(
                          item.colour,
                          defaultColor: Theme.of(context).colorScheme.primary,
                        ),
                        amount: 0.3,
                      ),
                      amount: 0.4,
                    );
                  },
                ),
                SizedBox(height: 10),
              ],
            ),
          );
        } else {
          return SizedBox.shrink();
        }
      },
    );
  }
}

String getSelectedCategoriesText(List<String>? categoryFks,
    {String? defaultText}) {
  if (categoryFks == null || categoryFks.isEmpty == true) {
    return defaultText ?? "all-categories".tr();
  } else {
    if (categoryFks.length == 1) {
      return categoryFks.length.toString() +
          " " +
          "category".tr().toLowerCase();
    } else {
      return categoryFks.length.toString() +
          " " +
          "categories".tr().toLowerCase();
    }
  }
}

class ColumnSliver extends StatelessWidget {
  const ColumnSliver(
      {super.key, required this.children, this.centered = false});
  final List<Widget> children;
  final bool centered;

  @override
  Widget build(BuildContext context) {
    return SliverToBoxAdapter(
      child: Column(
        children: children,
        mainAxisAlignment: MainAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment:
            centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      ),
    );
  }
}

class BudgetDetails extends StatefulWidget {
  const BudgetDetails({
    super.key,
    required this.determineBottomButton,
    required this.setSelectedAmount,
    required this.setSelectedPeriodLength,
    required this.setSelectedRecurrence,
    required this.setSelectedStartDate,
    required this.setSelectedEndDate,
    this.setSelectedWalletPk,
    this.initialSelectedWalletPk,
    this.initialSelectedAmount,
    this.initialSelectedPeriodLength,
    this.initialSelectedStartDate,
    this.initialSelectedEndDate,
    this.initialSelectedRecurrence,
    this.afterAmountEnteredDismissed,
    this.showCurrentPeriod = false,
  });
  final Function determineBottomButton;
  final Function(double, String) setSelectedAmount;
  final Function(int) setSelectedPeriodLength;
  final Function(String) setSelectedRecurrence;
  final Function(DateTime) setSelectedStartDate;
  final Function(DateTime?) setSelectedEndDate;
  final Function(String)? setSelectedWalletPk;
  final String? initialSelectedWalletPk;
  final double? initialSelectedAmount;
  final int? initialSelectedPeriodLength;
  final DateTime? initialSelectedStartDate;
  final DateTime? initialSelectedEndDate;
  final String? initialSelectedRecurrence;
  final Function(double? amountEntered)? afterAmountEnteredDismissed;
  final bool showCurrentPeriod;
  @override
  State<BudgetDetails> createState() => _BudgetDetailsState();
}

class _BudgetDetailsState extends State<BudgetDetails> {
  late double? selectedAmount;
  late int selectedPeriodLength;
  late DateTime selectedStartDate;
  late DateTime? selectedEndDate;
  late String selectedRecurrence;
  String selectedRecurrenceDisplay = "month";
  late String selectedWalletPk;

  @override
  void initState() {
    selectedAmount = widget.initialSelectedAmount;
    selectedPeriodLength = widget.initialSelectedPeriodLength ?? 1;
    selectedStartDate =
        widget.initialSelectedStartDate ?? DateTime.now().firstDayOfMonth();
    selectedEndDate = widget.initialSelectedEndDate;
    selectedRecurrence = widget.initialSelectedRecurrence ?? "Monthly";
    selectedWalletPk =
        widget.initialSelectedWalletPk ?? appStateSettings["selectedWalletPk"];

    if (selectedPeriodLength == 1) {
      selectedRecurrenceDisplay = nameRecurrence[selectedRecurrence];
    } else {
      selectedRecurrenceDisplay = namesRecurrence[selectedRecurrence];
    }
    super.initState();
  }

  Future<void> selectAmount(BuildContext context) async {
    await openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "enter-amount".tr(),
        hasPadding: false,
        underTitleSpace: false,
        child: SelectAmount(
          hideWalletPickerIfOneCurrency: true,
          onlyShowCurrencyIcon: true,
          amountPassed: selectedAmount.toString(),
          setSelectedAmount: (amount, calculation) {
            widget.setSelectedAmount(amount.abs(), calculation);
            setState(() {
              selectedAmount = amount.abs();
            });
            widget.determineBottomButton();
          },
          next: () async {
            popRoute(context);
          },
          nextLabel: "set-amount".tr(),
          enableWalletPicker: true,
          padding: EdgeInsetsDirectional.symmetric(horizontal: 18),
          setSelectedWalletPk: (walletPk) {
            setState(() {
              selectedWalletPk = walletPk;
            });
            if (widget.setSelectedWalletPk != null) {
              widget.setSelectedWalletPk!(walletPk);
            }
          },
          walletPkForCurrency: selectedWalletPk,
          selectedWalletPk: selectedWalletPk,
        ),
      ),
    );
    if (widget.afterAmountEnteredDismissed != null) {
      widget.afterAmountEnteredDismissed!(selectedAmount);
    }
  }

  Future<void> selectPeriodLength(BuildContext context) async {
    openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "enter-period-length".tr(),
        child: SelectAmountValue(
          enableDecimal: false,
          amountPassed: selectedPeriodLength.toString(),
          setSelectedAmount: (amount, _) {
            widget.determineBottomButton();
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

  void setSelectedPeriodLength(double period) {
    try {
      setState(() {
        selectedPeriodLength = period.toInt();
        if (selectedPeriodLength == 1) {
          selectedRecurrenceDisplay = nameRecurrence[selectedRecurrence];
        } else {
          selectedRecurrenceDisplay = namesRecurrence[selectedRecurrence];
        }
      });
    } catch (e) {
      setState(() {
        selectedPeriodLength = 0;
        if (selectedPeriodLength == 1) {
          selectedRecurrenceDisplay = nameRecurrence[selectedRecurrence];
        } else {
          selectedRecurrenceDisplay = namesRecurrence[selectedRecurrence];
        }
      });
    }
    widget.setSelectedPeriodLength(selectedPeriodLength);
    widget.determineBottomButton();
    return;
  }

  Future<void> selectRecurrence(BuildContext context) async {
    openBottomSheet(
      context,
      PopupFramework(
        title: "select-period".tr(),
        child: RadioItems(
          items: ["Custom", "Daily", "Weekly", "Monthly", "Yearly"],
          initial: selectedRecurrence,
          displayFilter: (item) {
            return item.toString().toLowerCase().tr();
          },
          onChanged: (value) {
            if (value == "Custom") {
              selectedEndDate = null;
              widget.setSelectedEndDate(null);
            }
            setState(() {
              selectedRecurrence = value;
              widget.setSelectedRecurrence(value);
              if (selectedPeriodLength == 1) {
                selectedRecurrenceDisplay = nameRecurrence[value];
              } else {
                selectedRecurrenceDisplay = namesRecurrence[value];
              }
            });
            popRoute(context);
            widget.determineBottomButton();
          },
        ),
      ),
    );
  }

  Future<void> selectDateRange(BuildContext context) async {
    final DateTimeRangeOrAllTime picked = await showCustomDateRangePicker(
      context,
      DateTimeRangeOrAllTime(
        allTime: false,
        dateTimeRange: DateTimeRange(
          start: selectedStartDate,
          end: selectedEndDate ?? selectedStartDate.justDay(dayOffset: 7),
        ),
      ),
      allTimeButton: false,
    );
    if (picked.dateTimeRange != null) {
      setState(() {
        selectedStartDate = picked.dateTimeRange!.start;
        selectedEndDate = picked.dateTimeRange!.end;
      });
      widget.setSelectedStartDate(picked.dateTimeRange!.start);
      widget.setSelectedEndDate(picked.dateTimeRange!.end);
    }
    widget.determineBottomButton();
  }

  Future<void> selectStartDate(BuildContext context) async {
    final DateTime? picked =
        await showCustomDatePicker(context, selectedStartDate);
    setSelectedStartDate(picked);
  }

  setSelectedStartDate(DateTime? date) {
    if (date != null && date != selectedStartDate) {
      widget.setSelectedStartDate(date);
      setState(() {
        selectedStartDate = date;
      });
    }
    widget.determineBottomButton();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 10, end: 10),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.end,
            alignment: WrapAlignment.center,
            children: [
              IntrinsicWidth(
                child: TappableTextEntry(
                  title: convertToMoney(
                    Provider.of<AllWallets>(context),
                    selectedAmount ?? 0,
                    currencyKey: Provider.of<AllWallets>(context, listen: true)
                        .indexedByPk[selectedWalletPk]
                        ?.currency,
                  ),
                  placeholder: convertToMoney(
                    Provider.of<AllWallets>(context),
                    0,
                    currencyKey: Provider.of<AllWallets>(context, listen: true)
                        .indexedByPk[selectedWalletPk]
                        ?.currency,
                  ),
                  showPlaceHolderWhenTextEquals: convertToMoney(
                    Provider.of<AllWallets>(context),
                    0,
                    currencyKey: Provider.of<AllWallets>(context, listen: true)
                        .indexedByPk[selectedWalletPk]
                        ?.currency,
                  ),
                  onTap: () {
                    selectAmount(context);
                  },
                  fontSize: 35,
                  fontWeight: FontWeight.bold,
                  internalPadding: EdgeInsetsDirectional.symmetric(
                      vertical: 2, horizontal: 4),
                  padding: EdgeInsetsDirectional.symmetric(
                      vertical: 10, horizontal: 3),
                ),
              ),
              IntrinsicWidth(
                child: Row(
                  children: [
                    selectedRecurrence != "Custom"
                        ? TappableTextEntry(
                            title: "/ " + selectedPeriodLength.toString(),
                            placeholder: "/ 0",
                            showPlaceHolderWhenTextEquals: "/ 0",
                            onTap: () {
                              selectPeriodLength(context);
                            },
                            fontSize: 25,
                            fontWeight: FontWeight.bold,
                            internalPadding: EdgeInsetsDirectional.symmetric(
                                vertical: 4, horizontal: 4),
                            padding: EdgeInsetsDirectional.symmetric(
                                vertical: 10, horizontal: 3),
                          )
                        : TextFont(
                            text: " /",
                            fontSize: 25,
                            fontWeight: FontWeight.bold,
                          ),
                    TappableTextEntry(
                      title: selectedRecurrenceDisplay
                          .toString()
                          .toLowerCase()
                          .tr()
                          .toLowerCase(),
                      placeholder: "",
                      onTap: () {
                        selectRecurrence(context);
                      },
                      fontSize: 25,
                      fontWeight: FontWeight.bold,
                      internalPadding: EdgeInsetsDirectional.symmetric(
                          vertical: 4, horizontal: 4),
                      padding: EdgeInsetsDirectional.symmetric(
                          vertical: 10, horizontal: 3),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Transform.translate(
          offset: Offset(
              0,
              selectedEndDate == null && selectedRecurrence == "Custom"
                  ? 0
                  : -5),
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 10),
            child: selectedRecurrence != "Custom"
                ? Tappable(
                    onTap: () {
                      selectStartDate(context);
                    },
                    color: Colors.transparent,
                    borderRadius: 15,
                    child: Container(
                      padding: EdgeInsetsDirectional.symmetric(
                          horizontal: 5, vertical: 8),
                      child: Center(
                        child: Wrap(
                          crossAxisAlignment: WrapCrossAlignment.end,
                          runAlignment: WrapAlignment.center,
                          alignment: WrapAlignment.center,
                          children: [
                            Padding(
                              padding:
                                  const EdgeInsetsDirectional.only(bottom: 5.8),
                              child: TextFont(
                                text: "beginning".tr() + " ",
                                fontSize: 17,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            IgnorePointer(
                              child: TappableTextEntry(
                                title:
                                    getWordedDateShortMore(selectedStartDate),
                                placeholder: "",
                                onTap: () {},
                                fontSize: 25,
                                fontWeight: FontWeight.bold,
                                internalPadding:
                                    EdgeInsetsDirectional.symmetric(
                                        vertical: 2, horizontal: 4),
                                padding: EdgeInsetsDirectional.symmetric(
                                    vertical: 0, horizontal: 5),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                : Tappable(
                    onTap: () {
                      selectDateRange(context);
                    },
                    color: Colors.transparent,
                    borderRadius: 15,
                    child: Container(
                      padding: EdgeInsetsDirectional.symmetric(
                          horizontal: 5, vertical: 8),
                      child: Center(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            IgnorePointer(
                              child: TappableTextEntry(
                                title: selectedEndDate == null
                                    ? null
                                    : getWordedDateShort(selectedStartDate) +
                                        " – " +
                                        getWordedDateShort(selectedEndDate!),
                                placeholder: "select-custom-period".tr(),
                                onTap: () {},
                                fontSize: 25,
                                fontWeight: FontWeight.bold,
                                internalPadding:
                                    EdgeInsetsDirectional.symmetric(
                                        vertical: 2, horizontal: 4),
                                padding: EdgeInsetsDirectional.symmetric(
                                    vertical: 0, horizontal: 5),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
          ),
        ),
        if (widget.showCurrentPeriod)
          AnimatedExpanded(
            expand:
                enumRecurrence[selectedRecurrence] != BudgetReoccurence.custom,
            child: Builder(builder: (context) {
              DateTimeRange budgetRange = getBudgetDate(
                Budget(
                  startDate: selectedStartDate,
                  periodLength: selectedPeriodLength,
                  reoccurrence: enumRecurrence[selectedRecurrence],
                  budgetPk: "-1",
                  name: "",
                  amount: 0,
                  endDate: DateTime.now(),
                  addedTransactionsOnly: false,
                  dateCreated: DateTime.now(),
                  pinned: false,
                  order: -1,
                  walletFk: "",
                  isAbsoluteSpendingLimit: false,
                  income: false,
                  archived: false,
                ),
                DateTime.now(),
              );
              String text = "current-period".tr() +
                  ": " +
                  getWordedDateShortMore(budgetRange.start) +
                  " – " +
                  getWordedDateShortMore(budgetRange.end);
              return Row(
                mainAxisSize: MainAxisSize.max,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(
                        bottom: 10,
                        top: 5,
                      ),
                      child: AnimatedSizeSwitcher(
                        child: TextFont(
                          key: ValueKey(text),
                          text: text,
                          fontSize: 14.5,
                          maxLines: 4,
                          textColor: getColor(context, "textLight"),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                  ),
                ],
              );
            }),
          ),
      ],
    );
  }
}

// The icon of automatic budgets, on the type sheet and tab.
IconData automaticBudgetIcon() => appStateSettings["outlinedIcons"]
    ? Icons.category_outlined
    : Icons.category_rounded;

// The icon of manual budgets, on the type sheet and tab.
IconData manualBudgetIcon() => appStateSettings["outlinedIcons"]
    ? Icons.post_add_outlined
    : Icons.post_add_rounded;

/// Explains budgets, from the ⓘ of the Add and Edit Budget page.
void showBudgetsInfoPopup(BuildContext context) {
  bool showHelpLink = appStateSettings["showFAQAndHelpLink"] == true;
  openPopup(
    context,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.pie_chart_outline_outlined
        : Icons.pie_chart_rounded,
    title: "budgets".tr(),
    description: "budgets-info".tr(),
    onCancelLabel: showHelpLink ? "close".tr() : null,
    onCancel: showHelpLink ? () => popRoute(context) : null,
    onSubmitLabel: showHelpLink ? "faq".tr() : "close".tr(),
    onSubmit: () {
      popRoute(context);
      if (showHelpLink) openUrl("https://cashcaval.cvjd.me/faq.html");
    },
  );
}

/// One card of a type sheet: an icon and a title, a bullet, and an optional
/// faded line of examples under a thin divider.
class BudgetTypeOption extends StatelessWidget {
  const BudgetTypeOption({
    required this.title,
    required this.icon,
    required this.description,
    required this.onTap,
    this.examples,
    super.key,
  });

  final String title;
  final IconData icon;
  final String description;
  final String? examples;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return OutlinedButtonStacked(
      alignStart: true,
      alignBeside: true,
      padding: EdgeInsetsDirectional.symmetric(horizontal: 20, vertical: 20),
      text: title,
      iconData: icon,
      onTap: onTap,
      afterWidget: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListItem(description),
          if (examples != null) ...[
            HorizontalBreak(
                padding: EdgeInsetsDirectional.symmetric(vertical: 10)),
            Opacity(opacity: 0.5, child: ListItem(examples!)),
          ],
        ],
      ),
    );
  }
}

/// The second sheet of a new budget: Expense Budget or Savings Budget.
class SelectBudgetIncomeTypePopup extends StatelessWidget {
  const SelectBudgetIncomeTypePopup({required this.setBudgetIncome, super.key});
  final Function(bool isIncome) setBudgetIncome;

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "select-budget-type".tr(),
      child: Column(
        children: [
          BudgetTypeOption(
            title: "expense-budget".tr(),
            icon: appStateSettings["outlinedIcons"]
                ? Icons.payments_outlined
                : Icons.payments_rounded,
            description: "expense-budget-description-1".tr(),
            onTap: () {
              setBudgetIncome(false);
              popRoute(context);
            },
          ),
          SizedBox(height: 13),
          BudgetTypeOption(
            title: "savings-budget".tr(),
            icon: appStateSettings["outlinedIcons"]
                ? Icons.savings_outlined
                : Icons.savings_rounded,
            description: "savings-budget-description-1".tr(),
            onTap: () {
              setBudgetIncome(true);
              popRoute(context);
            },
          ),
        ],
      ),
    );
  }
}

/// The first sheet of a new budget: Automatic or Manual. [onSelected]
/// receives true for Manual, the value of `addedTransactionsOnly`.
class SelectBudgetTypePopup extends StatelessWidget {
  const SelectBudgetTypePopup({required this.onSelected, super.key});
  final void Function(bool addedTransactionsOnly) onSelected;

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "select-budget-type".tr(),
      child: Column(
        children: [
          BudgetTypeOption(
            title: "automatic-budget".tr(),
            icon: automaticBudgetIcon(),
            description: "automatic-budget-description".tr(),
            examples: "automatic-budget-examples".tr(),
            onTap: () {
              onSelected(false);
              popRoute(context);
            },
          ),
          SizedBox(height: 13),
          BudgetTypeOption(
            title: "manual-budget".tr(),
            icon: manualBudgetIcon(),
            description: "manual-budget-description".tr(),
            examples: "manual-budget-examples".tr(),
            onTap: () {
              onSelected(true);
              popRoute(context);
            },
          ),
        ],
      ),
    );
  }
}

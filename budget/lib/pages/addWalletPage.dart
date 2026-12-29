import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/pages/correctBalancePage.dart';
import 'package:budget/pages/transferBalancePage.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/addCategoryPage.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/settingsPage.dart';
import 'package:budget/struct/labelNotes.dart' show turnOffNotes;
import 'package:budget/struct/compositeTransactions.dart' show CompositeSchedule;
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationSidebar.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/saveBottomButton.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/selectColor.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/tappableTextEntry.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/currencyPicker.dart';
import 'package:budget/widgets/util/widgetSize.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'dart:async';
import 'package:budget/colors.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:provider/provider.dart';
import 'package:material_symbols_icons/material_symbols_icons.dart';

class AddWalletPage extends StatefulWidget {
  AddWalletPage({
    Key? key,
    this.wallet,
    required this.routesToPopAfterDelete,
    this.runWhenOpen,
  }) : super(key: key);

  //When a wallet is passed in, we are editing that wallet
  final TransactionWallet? wallet;
  final RoutesToPopAfterDelete routesToPopAfterDelete;
  final VoidCallback? runWhenOpen;

  @override
  _AddWalletPageState createState() => _AddWalletPageState();
}

class _AddWalletPageState extends State<AddWalletPage> {
  bool? canAddWallet;

  String? selectedTitle;
  late Color? selectedColor =
      widget.wallet?.colour == null ? null : HexColor(widget.wallet?.colour);
  String? selectedIconName;
  Map<String, dynamic> currencies = {};
  bool customCurrencyIcon = false;
  String? searchCurrency = "";
  String selectedCurrency =
      getDevicesDefaultCurrencyCode(); //if no currency selected use empty string
  int selectedDecimals = 2;
  FocusNode _titleFocusNode = FocusNode();

  void setSelectedTitle(String title) {
    setState(() {
      selectedTitle = title.trim();
    });
    determineBottomButton();
    return;
  }

  void setSelectedColor(Color? color) {
    selectedColor = color;
    determineBottomButton();
    return;
  }

  void setSelectedCurrency(String currencyKey) {
    setState(() {
      selectedCurrency = currencyKey;
    });
    determineBottomButton();
    return;
  }

  Future addWallet({bool popContext = true}) async {
    print("Added wallet");
    final int? rowId = await database.createOrUpdateWallet(
        insert: widget.wallet == null, await createTransactionWallet());
    // Cashcaval: a payment in the account's new currency is no payment in another one any more.
    if (widget.wallet != null && widget.wallet!.currency != selectedCurrency) {
      await repairTransactionCurrencies(database);
    }

    // set initial amount
    if (widget.wallet == null && initialBalance != 0) {
      if (rowId != null) {
        final TransactionWallet walletJustAdded =
            await database.getWalletFromRowId(rowId);
        await correctWalletBalance(context, initialBalance, initialBalance,
            walletJustAdded, DateTime.now(), "");
      }
    }

    if (popContext) {
      savingHapticFeedback();
      popRoute(context);
    } else {
      walletInitial = await createTransactionWallet();
    }
  }

  Future<TransactionWallet> createTransactionWallet() async {
    int numberOfWallets = (await database.getTotalCountOfWallets())[0] ?? 0;
    return TransactionWallet(
      archived: widget.wallet?.archived ?? false,
      emojiIconName: widget.wallet?.emojiIconName,
      walletPk: widget.wallet != null ? widget.wallet!.walletPk : "-1",
      name: selectedTitle ?? "",
      colour: toHexString(selectedColor),
      dateCreated:
          widget.wallet != null ? widget.wallet!.dateCreated : DateTime.now(),
      dateTimeModified: null,
      order: widget.wallet != null ? widget.wallet!.order : numberOfWallets,
      currency: selectedCurrency,
      decimals: selectedDecimals,
      homePageWidgetDisplay: widget.wallet != null
          ? widget.wallet!.homePageWidgetDisplay
          : defaultWalletHomePageWidgetDisplay,
    );
  }

  void populateCurrencies() {
    Future.delayed(Duration.zero, () async {
      setState(() {
        //Set to false because we can't save until we made some changes
        canAddWallet = false;
        currencies = currenciesJSON;
      });
    });
  }

  TransactionWallet? walletInitial;

  void showDiscardChangesPopupIfNotEditing() async {
    TransactionWallet walletCreated = await createTransactionWallet();
    walletCreated =
        walletCreated.copyWith(dateCreated: walletInitial?.dateCreated);
    if (walletCreated != walletInitial && widget.wallet == null) {
      discardChangesPopup(context, forceShow: true);
    } else {
      popRoute(context);
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.wallet != null) {
      //We are editing a wallet
      //Fill in the information from the passed in wallet
      //Outside of future.delayed because of textinput when in web mode initial value
      selectedTitle = widget.wallet!.name;
      selectedColor = widget.wallet!.colour == null
          ? null
          : HexColor(widget.wallet!.colour);
      selectedCurrency = widget.wallet!.currency ?? "usd";
      selectedDecimals = widget.wallet!.decimals;
    }
    populateCurrencies();
    Future.delayed(Duration.zero, () async {
      if (widget.runWhenOpen != null) widget.runWhenOpen!();
      walletInitial = await createTransactionWallet();
    });
  }

  @override
  void dispose() {
    super.dispose();
  }

  determineBottomButton() {
    if (selectedTitle != null && selectedCurrency != "") {
      if (canAddWallet != true)
        this.setState(() {
          canAddWallet = true;
        });
    } else {
      if (canAddWallet != false)
        this.setState(() {
          canAddWallet = false;
        });
    }
  }

  void searchCurrencies(String searchTerm) async {
    if (searchTerm == "") {
      populateCurrencies();
    } else {
      Map<String, dynamic> outCurrencies = {};
      for (String key in currenciesJSON.keys) {
        dynamic currency = currenciesJSON[key];
        if ((currency["CountryName"] != null &&
                currency["CountryName"]
                    .toLowerCase()
                    .contains(searchTerm.toLowerCase())) ||
            (currency["Currency"] != null &&
                currency["Currency"]
                    .toLowerCase()
                    .contains(searchTerm.toLowerCase())) ||
            (currency["Code"] != null &&
                currency["Code"]
                    .toLowerCase()
                    .contains(searchTerm.toLowerCase()))) {
          outCurrencies[key] = currency;
        }
      }
      setState(() {
        currencies = outCurrencies;
      });
    }
  }

  void openDecimalPrecisionPopup() async {
    bool limitReached = false;
    await openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "decimal-precision".tr(),
        subtitle: "decimal-precision-description".tr(),
        child: SelectAmountValue(
          enableDecimal: false,
          amountPassed: selectedDecimals.toString(),
          setSelectedAmount: (amount, amountString) {
            if (amountString == "") amount = 2;
            selectedDecimals = amount.toInt();
            if (amount > 12) {
              selectedDecimals = 12;
              limitReached = true;
            } else if (amount < 0) {
              selectedDecimals = 0;
            }
            setState(() {});
          },
          next: () async {
            popRoute(context);
          },
          nextLabel: "set-amount".tr(),
        ),
      ),
    );
    if (limitReached)
      openSnackbar(
        SnackbarMessage(
          title: "maximum-precision".tr(),
          description: "maximum-precision-description".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Symbols.decimal_increase_sharp
              : Symbols.decimal_increase_rounded,
        ),
      );
    determineBottomButton();
  }

  double initialBalance = 0;
  openEnterInitialBalanceBottomSheet() {
    openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "enter-amount".tr(),
        hasPadding: false,
        underTitleSpace: false,
        child: SelectAmount(
          enableWalletPicker: false,
          padding: EdgeInsetsDirectional.symmetric(horizontal: 18),
          onlyShowCurrencyIcon: true,
          selectedWalletPk: appStateSettings["selectedWalletPk"],
          amountPassed: initialBalance.toString(),
          setSelectedAmount: (amount, _) {
            setState(() {
              initialBalance = amount;
            });
          },
          next: () async {
            popRoute(context);
          },
          currencyKey: selectedCurrency,
          nextLabel: "set-amount".tr(),
          allowZero: true,
          decimals: selectedDecimals == 2 ? null : selectedDecimals,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    List<Widget> currencyList = [];
    for (int index = 0; index < currencies.keys.length; index++) {
      String key = currencies.keys.toList()[index];
      currencyList.add(Padding(
        padding:
            const EdgeInsetsDirectional.only(start: 18.0, end: 18, bottom: 5),
        child: Tappable(
          color: selectedCurrency == key
              ? Theme.of(context).colorScheme.secondaryContainer
              : getColor(context, "lightDarkAccent"),
          borderRadius: 13,
          onTap: () {
            FocusScopeNode currentFocus = FocusScope.of(context);
            if (!currentFocus.hasPrimaryFocus) {
              currentFocus.unfocus();
            }
            setSelectedCurrency(key);
          },
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 17, vertical: 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    TextFont(
                      text: currencies[key]?["CountryName"] ??
                          currencies[key]?["Currency"] ??
                          "",
                    ),
                  ],
                ),
                Row(
                  children: [
                    TextFont(
                        text: (currencies[key]?["Symbol"] ?? "") +
                            " " +
                            (currencies[key]?["Code"] ?? "")),
                  ],
                )
              ],
            ),
          ),
        ),
      ));
    }

    return WillPopScope(
      onWillPop: () async {
        if (widget.wallet != null) {
          discardChangesPopup(
            context,
            previousObject: walletInitial,
            currentObject: await createTransactionWallet(),
          );
        } else {
          showDiscardChangesPopupIfNotEditing();
        }
        return false;
      },
      child: PageFramework(
        resizeToAvoidBottomInset: true,
        dragDownToDismiss: true,
        horizontalPaddingConstrained: true,
        title: widget.wallet == null ? "add-account".tr() : "edit-account".tr(),
        onBackButton: () async {
          if (widget.wallet != null) {
            discardChangesPopup(
              context,
              previousObject: walletInitial,
              currentObject: await createTransactionWallet(),
            );
          } else {
            showDiscardChangesPopupIfNotEditing();
          }
        },
        onDragDownToDismiss: () async {
          if (widget.wallet != null) {
            discardChangesPopup(
              context,
              previousObject: walletInitial,
              currentObject: await createTransactionWallet(),
            );
          } else {
            showDiscardChangesPopupIfNotEditing();
          }
        },
        actions: [
          CustomPopupMenuButton(
            showButtons: enableDoubleColumn(context),
            keepOutFirst: true,
            items: [
              if (widget.wallet != null &&
                  widget.wallet!.walletPk != "0" &&
                  widget.routesToPopAfterDelete !=
                      RoutesToPopAfterDelete.PreventDelete)
                DropdownItemMenu(
                  id: "delete-account",
                  label: "delete-account".tr(),
                  icon: appStateSettings["outlinedIcons"]
                      ? Icons.delete_outlined
                      : Icons.delete_rounded,
                  action: () {
                    deleteWalletPopup(
                      context,
                      wallet: widget.wallet!,
                      routesToPopAfterDelete: widget.routesToPopAfterDelete,
                    );
                  },
                ),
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
              : SaveBottomButton(
                  label: widget.wallet == null
                      ? "add-account".tr()
                      : "save-changes".tr(),
                  onTap: () async {
                    await addWallet();
                  },
                  disabled: !(canAddWallet ?? false),
                ),
        ),
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 20),
              child: TextInput(
                autoFocus: kIsWeb && getIsFullScreen(context),
                focusNode: _titleFocusNode,
                labelText: "name-placeholder".tr(),
                bubbly: false,
                initialValue: selectedTitle,
                onChanged: (text) {
                  setSelectedTitle(text);
                },
                padding: EdgeInsetsDirectional.only(start: 7, end: 7),
                fontSize: 30,
                fontWeight: FontWeight.bold,
                topContentPadding: 20,
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: SizedBox(height: 14),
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
          SliverToBoxAdapter(
            child: SizedBox(height: 15),
          ),
          SliverToBoxAdapter(
            child: widget.wallet == null ||
                    widget.routesToPopAfterDelete ==
                        RoutesToPopAfterDelete.PreventDelete
                ? SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsetsDirectional.only(
                      start: 24,
                      end: 24,
                      bottom: 10,
                    ),
                    child: SettingsContainer(
                      isOutlined: true,
                      onTap: () async {
                        if (widget.wallet != null)
                          mergeWalletPopup(
                            context,
                            walletOriginal: widget.wallet!,
                            routesToPopAfterDelete:
                                widget.routesToPopAfterDelete,
                          );
                      },
                      title: "merge-account".tr(),
                      icon: appStateSettings["outlinedIcons"]
                          ? Icons.merge_outlined
                          : Icons.merge_rounded,
                      iconScale: 1,
                      isWideOutlined: true,
                    ),
                  ),
          ),
          if (widget.wallet != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsetsDirectional.only(
                  start: 20,
                  end: 20,
                  bottom: 10,
                ),
                child: WidgetSizeBuilder(widgetBuilder: (Size? size) {
                  return Container(
                    height: size?.height,
                    child: Row(
                      children: [
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsetsDirectional.symmetric(
                                horizontal: 4),
                            child: SettingsContainer(
                              isOutlinedColumn: true,
                              isOutlined: true,
                              onTap: () async {
                                // Save any changes made to the wallet
                                await addWallet(popContext: false);
                                TransactionWallet wallet =
                                    await createTransactionWallet();
                                openCorrectBalancePage(context, wallet);
                              },
                              title: "correct-total-balance".tr(),
                              icon: appStateSettings["outlinedIcons"]
                                  ? Icons.library_add_outlined
                                  : Icons.library_add_rounded,
                              iconScale: 1,
                              isWideOutlined: true,
                              horizontalPadding: 5,
                            ),
                          ),
                        ),
                        if (Provider.of<AllWallets>(context)
                                .indexedByPk
                                .keys
                                .length >
                            1)
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsetsDirectional.symmetric(
                                  horizontal: 4),
                              child: SettingsContainer(
                                isOutlinedColumn: true,
                                isOutlined: true,
                                onTap: () async {
                                  if (widget.wallet != null) {
                                    // Save any changes made to the wallet
                                    await addWallet(popContext: false);
                                    TransactionWallet wallet =
                                        await createTransactionWallet();
                                    openTransferBalancePage(context,
                                        walletFrom: wallet);
                                  }
                                },
                                title: "transfer-balance".tr(),
                                icon: appStateSettings["outlinedIcons"]
                                    ? Icons.compare_arrows_outlined
                                    : Icons.compare_arrows_rounded,
                                iconScale: 1,
                                isWideOutlined: true,
                                horizontalPadding: 5,
                              ),
                            ),
                          ),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsetsDirectional.symmetric(
                                horizontal: 4),
                            child: SettingsContainer(
                              isOutlinedColumn: true,
                              isOutlined: true,
                              onTap: () async {
                                openDecimalPrecisionPopup();
                              },
                              title: "decimal-precision".tr(),
                              icon: appStateSettings["outlinedIcons"]
                                  ? Symbols.decimal_increase_sharp
                                  : Symbols.decimal_increase_rounded,
                              iconScale: 1,
                              isWideOutlined: true,
                              horizontalPadding: 5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                }),
              ),
            ),
          // Cashcaval: the external account row (EA-02).
          if (widget.wallet != null)
            SliverToBoxAdapter(
              child: ExternalAccountWalletRow(
                walletPk: widget.wallet!.walletPk,
                saveWallet: () async {
                  await addWallet(popContext: false);
                  return await createTransactionWallet();
                },
              ),
            ),
          if (widget.wallet == null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsetsDirectional.only(
                  bottom: 10,
                  start: 20,
                  end: 20,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Padding(
                      padding: const EdgeInsetsDirectional.only(bottom: 14),
                      child: TextFont(
                        text: "starting-at".tr() + " ",
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Flexible(
                      child: TappableTextEntry(
                        title: convertToMoney(
                          walletsForField(context, initialBalance),
                          currencyKey: selectedCurrency,
                          initialBalance,
                          decimals: selectedDecimals,
                        ),
                        placeholder: convertToMoney(
                          Provider.of<AllWallets>(context).unhidden,
                          currencyKey: selectedCurrency,
                          initialBalance,
                        ),
                        showPlaceHolderWhenTextEquals: convertToMoney(
                          Provider.of<AllWallets>(context).unhidden,
                          currencyKey: selectedCurrency,
                          0,
                        ),
                        onTap: () {
                          openEnterInitialBalanceBottomSheet();
                        },
                        fontSize: 32,
                        fontWeight: FontWeight.bold,
                        internalPadding: EdgeInsetsDirectional.symmetric(
                            vertical: 2, horizontal: 4),
                        padding: EdgeInsetsDirectional.symmetric(
                            vertical: 10, horizontal: 3),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (widget.wallet == null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsetsDirectional.only(
                  start: 24,
                  end: 24,
                  bottom: 10,
                ),
                child: SettingsContainer(
                  isOutlinedColumn: false,
                  isOutlined: true,
                  onTap: () async {
                    openDecimalPrecisionPopup();
                  },
                  title: "decimal-precision".tr(),
                  icon: appStateSettings["outlinedIcons"]
                      ? Symbols.decimal_increase_sharp
                      : Symbols.decimal_increase_rounded,
                  iconScale: 1,
                  isWideOutlined: true,
                  horizontalPadding: 15,
                ),
              ),
            ),
          SliverToBoxAdapter(child: SizedBox(height: 10)),
          CurrencyPicker(
            showExchangeRateInfoNotice: true,
            onSelected: setSelectedCurrency,
            initialCurrency: selectedCurrency,
            onHasFocus: () {
              // Disable scroll when focus - because iOS header height is different than that of Android.
              // Future.delayed(Duration(milliseconds: 500), () {
              //   addWalletPageKey.currentState?.scrollTo(250);
              // });
            },
          ),
          SliverToBoxAdapter(child: SizedBox(height: 65)),
          // SliverToBoxAdapter(
          //   child: KeyboardHeightAreaAnimated(),
          // ),
        ],
      ),
    );
  }
}

/// Adds a Balance Correction of [differenceAmount] to [wallet] so its total
/// reads [newAmount], then shows a snackbar. A null [differenceAmount] (the
/// total already matches) shows the snackbar without adding a transaction.
Future<bool> correctWalletBalance(
    BuildContext context,
    double? differenceAmount,
    double newAmount,
    TransactionWallet wallet,
    DateTime? dateTime,
    String title,
    {MethodAdded? methodAdded}) async {
  AllWallets allWallets = Provider.of<AllWallets>(context, listen: false);
  String balanceText(AllWallets wallets) =>
      wallet.name +
      ": " +
      convertToMoney(
        wallets,
        newAmount,
        currencyKey: wallet.currency,
        decimals: wallet.decimals,
      );

  // The note keeps the real balance. The message on the screen may hide it.
  String note =
      "updated-total-balance".tr() + "\n" + balanceText(allWallets.unhidden);

  if (differenceAmount != null) {
    await createCorrectionTransaction(
      differenceAmount,
      wallet,
      note: note,
      dateTime: dateTime,
      title: title,
      methodAdded: methodAdded,
    );
  }

  openSnackbar(
    SnackbarMessage(
      title: "updated-total-balance".tr(),
      description: balanceText(allWallets),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.library_add_outlined
          : Icons.library_add_rounded,
    ),
  );

  return true;
}

/// Opens the Balance Correction category, creating it first if needed.
Future<void> openBalanceCorrectionCategory(BuildContext context) async {
  TransactionCategory category = await initializeBalanceCorrectionCategory();
  pushRoute(
    context,
    AddCategoryPage(
      category: category,
      routesToPopAfterDelete: RoutesToPopAfterDelete.One,
    ),
  );
}

Future<TransactionCategory> initializeBalanceCorrectionCategory() async {
  try {
    return await database.getCategory("0").$2;
  } catch (e) {
    print(
        e.toString() + "- creating default category amount balancing category");
    int numberOfCategories =
        (await database.getTotalCountOfCategories())[0] ?? 0;

    await database.createOrUpdateCategory(
      insert: false,
      updateSharedEntry: false,
      TransactionCategory(
        archived: false,
        categoryPk: "0",
        name: "default-category-account-amount-balancing".tr(),
        colour: toHexString(Colors.blueGrey),
        iconName: "charts.png",
        dateCreated: DateTime.now(),
        dateTimeModified: null,
        order: numberOfCategories,
        income: false,
      ),
    );
    return await database.getCategory("0").$2;
  }
}

Future<String?> createCorrectionTransaction(
  double amount,
  TransactionWallet wallet, {
  String? note,
  DateTime? dateTime,
  String? title,
  String? pairedTransactionFk,
  String? objectiveLoanPk,
  MethodAdded? methodAdded,
  TransactionCurrency? currency,
  CompositeSchedule schedule = const CompositeSchedule(),
}) async {
  await initializeBalanceCorrectionCategory();

  Transaction correction = schedule.on(Transaction(
    pairedTransactionFk: pairedTransactionFk,
    transactionPk: "-1",
    name: title ?? "",
    amount: amount,
    note: note ?? "",
    categoryFk: "0",
    walletFk: wallet.walletPk,
    dateCreated: dateTime ?? DateTime.now(),
    income: amount > 0,
    paid: schedule.type == null,
    skipPaid: false,
    objectiveLoanFk: objectiveLoanPk,
    methodAdded: methodAdded,
  ));

  int? rowId = await database.createOrUpdateTransaction(
    insert: true,
    updateSharedEntry: false,
    // Cashcaval: the side of a transfer that follows the other one keeps that one's amount as its original one.
    currency == null ? correction : withTransactionCurrency(correction, currency),
  );
  if (rowId != null) {
    final Transaction transactionJustAdded =
        await database.getTransactionFromRowId(rowId);
    // Cashcaval: the app wrote the note, and the names of accounts in it make no tags.
    if (note != null) await turnOffNotes(database, [transactionJustAdded.transactionPk]);
    return transactionJustAdded.transactionPk;
  }
  return null;
}

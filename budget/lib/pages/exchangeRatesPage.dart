import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/settingsSections.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateUpdates.dart';
import 'package:budget/widgets/fadeIn.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:budget/widgets/ratesByDateCard.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:budget/main.dart';
import 'package:provider/provider.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settingsTables.dart' as settingsTables;

class ExchangeRatesPage extends StatefulWidget {
  const ExchangeRatesPage({super.key});

  @override
  State<ExchangeRatesPage> createState() => _ExchangeRatesPageState();
}

class _ExchangeRatesPageState extends State<ExchangeRatesPage> {
  String searchCurrenciesText = "";
  final ExchangeRateUpdates updates = exchangeRateUpdates;

  @override
  void initState() {
    super.initState();
    updates.addListener(showNewRates);
  }

  @override
  void dispose() {
    updates.removeListener(showNewRates);
    super.dispose();
  }

  void showNewRates() {
    if (mounted) setState(() {});
  }

  Future addCustomCurrency(String customKey) async {
    await settingsTables.addCustomCurrency(database, customKey);
    await loadTableBackedSettings();
    setState(() {});
  }

  Future<DeletePopupAction?> deleteCustomCurrency(String customKey) async {
    DeletePopupAction? action = await openDeletePopup(
      context,
      title: "delete-currency-question".tr(),
      subtitle: customKey,
    );
    if (action == DeletePopupAction.Delete) {
      await settingsTables.removeCustomCurrency(database, customKey);
      await loadTableBackedSettings();
      setState(() {});
    }
    return action;
  }

  @override
  Widget build(BuildContext context) {
    Map<dynamic, dynamic> currencyExchange = {};
    List<dynamic> customCurrencies = appStateSettings["customCurrencies"];
    for (String key in customCurrencies) {
      currencyExchange[key] = null;
    }
    currencyExchange.addAll(appStateSettings["cachedCurrencyExchange"]);
    if (currencyExchange.keys.length <= 0) {
      for (String key in currenciesJSON.keys) {
        currencyExchange[key] = 1;
      }
    }

    // else {
    //   for (String key in [...customCurrencies, ...currencyExchange.keys]) {
    //     if (currenciesJSON.keys.contains(key) == false) {
    //       currencyExchange.remove(key);
    //     }
    //   }
    // }
    Map<dynamic, dynamic> currencyExchangeFiltered = {};
    if (searchCurrenciesText == "") {
      currencyExchangeFiltered = currencyExchange;
    } else {
      for (String key in currencyExchange.keys) {
        String? currencyCountry = currenciesJSON[key]?["CountryName"];
        String? currencyName = currenciesJSON[key]?["Currency"];
        if ((searchCurrenciesText.trim() == "" ||
            key.toLowerCase().contains(searchCurrenciesText.toLowerCase()) ||
            (currencyCountry != null &&
                currencyCountry
                    .toLowerCase()
                    .contains(searchCurrenciesText.toLowerCase())) ||
            (currencyName != null &&
                currencyName
                    .toLowerCase()
                    .contains(searchCurrenciesText.toLowerCase())))) {
          currencyExchangeFiltered[key] = currencyExchange[key];
        }
      }
    }

    DateTime? retrievedDate = latestRatesRetrieved(appStateSettings);

    return PageFramework(
      horizontalPaddingConstrained: true,
      dragDownToDismiss: true,
      title: "exchange-rates".tr(),
      actions: [
        IconButton(
          padding: EdgeInsetsDirectional.all(15),
          tooltip: "info".tr(),
          onPressed: () {
            openPopup(
              context,
              title: "exchange-rate-notice".tr(),
              description: "exchange-rate-notice-description".tr() +
                  "\n\n" +
                  "select-an-entry-to-set-custom-exchange-rate".tr(),
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.info_outlined
                  : Icons.info_outline_rounded,
              onCancel: () {
                popRoute(context);
              },
              onCancelLabel: "ok".tr(),
            );
          },
          icon: Icon(
            appStateSettings["outlinedIcons"]
                ? Icons.info_outlined
                : Icons.info_outline_rounded,
          ),
        ),
      ],
      slivers: [
        SliverToBoxAdapter(child: RatesByDateCard()),
        SliverToBoxAdapter(
          child: SettingsCard(
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: 18, vertical: 14),
                child: TextFont(
                  text: "select-an-entry-to-set-custom-exchange-rate".tr(),
                  maxLines: 4,
                  fontSize: 14,
                  textAlign: TextAlign.center,
                ),
              ),
              SettingsContainer(
                title: "add-custom-currency".tr(),
                icon: appStateSettings["outlinedIcons"]
                    ? Icons.add_outlined
                    : Icons.add_rounded,
                afterWidget: MoreChevron(
                  color: Theme.of(context).colorScheme.secondary,
                  size: 30,
                ),
                onTap: () {
                  openBottomSheet(
                    context,
                    popupWithKeyboard: true,
                    PopupFramework(
                      title: "add-currency".tr(),
                      child: SelectText(
                        buttonLabel: "add-currency".tr(),
                        icon: appStateSettings["outlinedIcons"]
                            ? Icons.account_balance_wallet_outlined
                            : Icons.account_balance_wallet_rounded,
                        setSelectedText: (_) {},
                        nextWithInput: (text) async {
                          addCustomCurrency(text);
                        },
                        selectedText: "",
                        placeholder: "currency".tr(),
                        autoFocus: true,
                      ),
                    ),
                  );
                },
              ),
              SettingsContainer(
                title: "exchange-rates-api".tr(),
                icon: appStateSettings["outlinedIcons"]
                    ? Icons.travel_explore_outlined
                    : Icons.travel_explore_rounded,
                afterWidget: Icon(
                  appStateSettings["outlinedIcons"]
                      ? Icons.open_in_new_outlined
                      : Icons.open_in_new_rounded,
                  color: Theme.of(context).colorScheme.secondary,
                ),
                onTap: () {
                  openUrl("https://github.com/fawazahmed0/exchange-api");
                },
              ),
            ],
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsetsDirectional.only(
                top: 5, start: 15, end: 15),
            child: TextInput(
              labelText: "search-currencies-placeholder".tr(),
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.search_outlined
                  : Icons.search_rounded,
              onChanged: (value) {
                setState(() {
                  searchCurrenciesText = value;
                });
              },
              autoFocus: false,
              padding: EdgeInsetsDirectional.zero,
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsetsDirectional.only(
                top: 12, start: 17, end: 17, bottom: 5),
            child: Row(
              children: [
                Expanded(
                  child: TextFont(
                    text: "1 " +
                        Provider.of<AllWallets>(context)
                            .indexedByPk[appStateSettings["selectedWalletPk"]]!
                            .currency
                            .toString()
                            .allCaps,
                    maxLines: 2,
                    fontSize: 27,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                if (retrievedDate != null) ...[
                  Icon(
                    appStateSettings["outlinedIcons"]
                        ? Icons.history_outlined
                        : Icons.history_rounded,
                    size: 18,
                    color: getColor(context, "textLight"),
                  ),
                  SizedBox(width: 4),
                  TextFont(
                    text: getWordedDateShort(retrievedDate, includeYear: true),
                    fontSize: 14,
                    textColor: getColor(context, "textLight"),
                  ),
                ],
              ],
            ),
          ),
        ),
        currencyExchangeFiltered.keys.length == 0
            ? SliverToBoxAdapter(
                child: NoResults(message: "no-currencies-found".tr()),
              )
            : SliverList(
                delegate: SliverChildBuilderDelegate(
                  (BuildContext context, int index) {
                    String key = currencyExchangeFiltered.keys
                        .toList()[index]
                        .toString();
                    bool isCustomCurrency = customCurrencies.contains(key);
                    bool isUnsetCustomCurrency = isCustomCurrency &&
                        appStateSettings["customCurrencyAmounts"]?[key] == null;
                    String calculatedExchangeRateString = isUnsetCustomCurrency
                        ? "1"
                        : (1 /
                                ((amountRatioToPrimaryCurrency(
                                    Provider.of<AllWallets>(context), key))))
                            .toStringAsFixed(14);
                    return ScaledAnimatedSwitcher(
                      keyToWatch: (appStateSettings["customCurrencyAmounts"]
                              ?[key])
                          .toString(),
                      key: ValueKey(key),
                      child: Padding(
                        padding: EdgeInsetsDirectional.only(
                            bottom: isCustomCurrency ? 5 : 0),
                        child: Tappable(
                          onTap: () async {
                            await openBottomSheet(
                              context,
                              fullSnap: true,
                              SetCustomCurrency(currencyKey: key),
                            );
                            setState(() {});
                          },
                          color: isCustomCurrency ||
                                  appStateSettings["customCurrencyAmounts"]
                                          ?[key] ==
                                      null
                              ? Colors.transparent
                              : Theme.of(context)
                                  .colorScheme
                                  .secondaryContainer,
                          child: Padding(
                            padding:
                                EdgeInsetsDirectional.symmetric(horizontal: 8),
                            child: OutlinedContainer(
                              enabled: isCustomCurrency,
                              filled: appStateSettings["customCurrencyAmounts"]
                                      ?[key] !=
                                  null,
                              child: Padding(
                                padding: const EdgeInsetsDirectional.symmetric(
                                    horizontal: 7),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                      TextFont(
                                        text: "",
                                        maxLines: 3,
                                        richTextSpan: [
                                          TextSpan(
                                            text: (isUnsetCustomCurrency
                                                    ? " " + "1 USD"
                                                    : "") +
                                                " = " +
                                                calculatedExchangeRateString,
                                            style: TextStyle(
                                              color: getColor(context, "black"),
                                              fontFamily: textFontFamily(),
                                              fontFamilyFallback: ['Inter'],
                                              fontSize: 16,
                                            ),
                                          ),
                                          TextSpan(
                                            text: " " + key.allCaps,
                                            style: TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontFamily: textFontFamily(),
                                              fontFamilyFallback: ['Inter'],
                                              color: getColor(context, "black"),
                                              fontSize: 16,
                                            ),
                                          ),
                                        ],
                                      ),
                                      if (customRateFrom(key) != null)
                                        TextFont(
                                          text: "custom-rate-from".tr(args: [
                                            getWordedDateShort(
                                                customRateFrom(key)!,
                                                includeYear: true),
                                          ]),
                                          fontSize: 13,
                                          textColor:
                                              getColor(context, "textLight"),
                                        ),
                                        ],
                                      ),
                                    ),
                                    if (isCustomCurrency)
                                      IconButton(
                                        padding: EdgeInsetsDirectional.all(15),
                                        tooltip: "delete-currency".tr(),
                                        onPressed: () {
                                          deleteCustomCurrency(key);
                                        },
                                        icon: Icon(
                                          appStateSettings["outlinedIcons"]
                                              ? Icons.delete_outlined
                                              : Icons.delete_rounded,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                  childCount: currencyExchangeFiltered.keys.length,
                ),
              ),
      ],
    );
  }
}

class SetCustomCurrency extends StatefulWidget {
  const SetCustomCurrency({required this.currencyKey, super.key});
  final String currencyKey;

  @override
  State<SetCustomCurrency> createState() => _SetCustomCurrencyState();
}

class _SetCustomCurrencyState extends State<SetCustomCurrency> {
  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "set-currency".tr(),
      // subtitle: "1 " +
      //     Provider.of<AllWallets>(context)
      //         .indexedByPk[appStateSettings["selectedWalletPk"]]!
      //         .currency
      //         .toString()
      //         .allCaps +
      //     " = ",
      subtitle: "1 USD = ",
      child: Column(
        children: [
          if (exchangeRatesByDateOn())
            Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 10),
              child: TextFont(
                text: "custom-rate-applies-from-today".tr(),
                fontSize: 14,
                maxLines: 3,
                textAlign: TextAlign.center,
                textColor: getColor(context, "textLight"),
              ),
            ),
          SelectAmountValue(
        allowZero: true,
        setSelectedAmount: (amount, amountString) async {
          // The rate is per US dollar, the reference of every rate, so it does not change when the
          // primary currency's own rate does.
          await settingsTables.setCustomRate(database, widget.currencyKey,
              amount == 0 || amountString == "" ? null : amount.toDouble());
          await loadTableBackedSettings();
        },
        // Convert amount passed into selected primary currency, read above why disabled
        // amountPassed: appStateSettings["customCurrencyAmounts"]
        //             ?[widget.currencyKey] ==
        //         null
        //     ? ""
        //     : removeTrailingZeroes((1 /
        //             getCurrencyExchangeRate(
        //                 (Provider.of<AllWallets>(context, listen: false)
        //                     .indexedByPk[appStateSettings["selectedWalletPk"]]!
        //                     .currency)) *
        //             (appStateSettings["customCurrencyAmounts"]
        //                     ?[widget.currencyKey] ??
        //                 1))
        //         .toString()),
        amountPassed: appStateSettings["customCurrencyAmounts"]
                    ?[widget.currencyKey] ==
                null
            ? ""
            : removeTrailingZeroes(appStateSettings["customCurrencyAmounts"]
                        ?[widget.currencyKey]
                    .toString() ??
                "0"),
        suffix: " " + widget.currencyKey.allCaps,
        nextLabel: "set-amount".tr(),
        next: () {
          popRoute(context);
        },
      ),
        ],
      ),
    );
  }
}

String? originalExchangeRatesBeforeOpenString;
void checkIfExchangeRateChangeBefore() {
  originalExchangeRatesBeforeOpenString =
      appStateSettings["customCurrencyAmounts"].toString();
}

bool checkIfExchangeRateChangeAfter() {
  // print(originalExchangeRatesBeforeOpenString);
  // print(appStateSettings["customCurrencyAmounts"].toString());
  if (originalExchangeRatesBeforeOpenString != null &&
      originalExchangeRatesBeforeOpenString !=
          appStateSettings["customCurrencyAmounts"].toString()) {
    print("There was a change to the custom currencies!");
    // Reset global state because currencies need to be reloaded
    appStateKey.currentState?.refreshAppState();
    originalExchangeRatesBeforeOpenString = null;
    return true;
  } else {
    return false;
  }
}

// Returns the day the current custom rate of a currency applies from, while rates by date are on.
DateTime? customRateFrom(String currency) {
  if (!exchangeRatesByDateOn()) return null;
  for (CustomRateChange change in currentDatedRates.customChangesOf(currency)) {
    if (change.unitsPerUsd == null) return null;
    return DateTime.tryParse(change.from);
  }
  return null;
}

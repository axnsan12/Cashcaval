import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/exchangeRatesPage.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/textSearch.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/viewAllTransactionsButton.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:sliver_tools/sliver_tools.dart';

class CurrencyPicker extends StatefulWidget {
  const CurrencyPicker({
    super.key,
    required this.onSelected,
    this.onHasFocus,
    this.initialCurrency,
    this.unSelectedColor,
    this.firstCurrencies,
    this.asBox = false,
    required this.showExchangeRateInfoNotice,
  });
  final Function(String) onSelected;
  final Function? onHasFocus;
  final String? initialCurrency;
  final Color? unSelectedColor;
  // The currencies that lead the list in this order, before the usual ones and the user's custom currencies.
  final List<String>? firstCurrencies;
  // Lays the list out as a box, for a sheet, in place of a sliver for a page.
  final bool asBox;
  final bool showExchangeRateInfoNotice;

  @override
  State<CurrencyPicker> createState() => _CurrencyPickerState();
}

class _CurrencyPickerState extends State<CurrencyPicker> {
  bool viewAll = false;
  String? selectedCurrency = null;
  String? searchText = "";
  Map<String, dynamic> currencies = {};
  late String? initialCurrency = widget.initialCurrency;
  List<String> popularCurrenciesLocal = popularCurrencies;

  @override
  void initState() {
    super.initState();
    if (widget.initialCurrency == null) {
      setState(() {
        selectedCurrency = getDevicesDefaultCurrencyCode();
      });
    } else {
      setState(() {
        selectedCurrency = widget.initialCurrency;
        if (!popularCurrencies.contains(widget.initialCurrency) &&
            selectedCurrency != "") {
          popularCurrenciesLocal =
              popularCurrencies.sublist(0, popularCurrencies.length - 1);
          // Don't add again if selected and custom currency
          if (currenciesJSON[widget.initialCurrency] != null)
            popularCurrenciesLocal.insert(0, widget.initialCurrency!);
        }
      });
    }

    populateCurrencies();
  }

  void populateCurrencies() {
    Future.delayed(Duration(milliseconds: 0), () async {
      setState(() {
        currencies = currenciesJSON;
        searchText = "";
      });
    });
  }

  void searchCurrencies(String searchTerm) async {
    if (searchTerm == "") {
      populateCurrencies();
    } else {
      SearchQuery query = SearchQuery(searchTerm);
      Map<String, dynamic> outCurrencies = {
        for (MapEntry<String, dynamic> currency in currenciesJSON.entries)
          if (currencyMatchesSearch(currency.value, query))
            currency.key: currency.value,
      };
      setState(() {
        currencies = outCurrencies;
        searchText = searchTerm;
      });
    }
  }

  void onSelected(currency) {
    setState(() {
      selectedCurrency = currency;
    });
    if (!popularCurrencies.contains(currency) && selectedCurrency != "") {
      setState(() {
        popularCurrenciesLocal =
            popularCurrencies.sublist(0, popularCurrencies.length - 1);
        // Don't add again if selected and custom currency
        if (currenciesJSON[currency] != null)
          popularCurrenciesLocal.insert(0, currency);
      });
    }
    widget.onSelected(currency);
  }

  @override
  Widget build(BuildContext context) {
    Widget search = Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Focus(
                        onFocusChange: (hasFocus) {
                          if (hasFocus && widget.onHasFocus != null)
                            widget.onHasFocus!();
                        },
                        child: TextInput(
                          labelText: "search-currencies-placeholder".tr(),
                          icon: appStateSettings["outlinedIcons"]
                              ? Icons.search_outlined
                              : Icons.search_rounded,
                          onChanged: (text) {
                            searchCurrencies(text);
                          },
                          padding: EdgeInsetsDirectional.zero,
                        ),
                      ),
                    ),
                    if (widget.showExchangeRateInfoNotice)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(start: 7),
                        child: ButtonIcon(
                          onTap: () {
                            openPopup(
                              context,
                              title: "exchange-rate-notice".tr(),
                              description:
                                  "exchange-rate-notice-description".tr(),
                              icon: appStateSettings["outlinedIcons"]
                                  ? Icons.info_outlined
                                  : Icons.info_outline_rounded,
                              onCancel: () {
                                popRoute(context);
                              },
                              onCancelLabel: "ok".tr(),
                              onSubmit: () async {
                                checkIfExchangeRateChangeBefore();
                                popRoute(context);
                                await pushRoute(context, ExchangeRatesPage());
                                checkIfExchangeRateChangeAfter();
                              },
                              onSubmitLabel: "exchange-rates".tr(),
                            );
                          },
                          icon: appStateSettings["outlinedIcons"]
                              ? Icons.info_outlined
                              : Icons.info_outline_rounded,
                        ),
                      ),
                  ],
                ),
                SizedBox(height: 12),
              ],
            );
    SliverGridDelegate grid = SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 125,
              // Leaves room for a country's name on two lines.
              childAspectRatio: 0.93,
              crossAxisSpacing: 7,
              mainAxisSpacing: 7,
            );
    List<Widget> items =
              (searchText != "" || viewAll == true)
                  ? [
                      for (String currencyKey in currencies.keys)
                        CurrencyItem(
                          currencyKey: currencyKey,
                          selected: selectedCurrency == currencyKey,
                          onSelected: onSelected,
                          unSelectedColor: widget.unSelectedColor,
                        )
                    ]
                  : widget.firstCurrencies != null
                  ? [
                      for (String currencyKey in {
                        ...widget.firstCurrencies!,
                        ...popularCurrencies,
                        for (dynamic custom
                            in appStateSettings["customCurrencies"])
                          custom.toString(),
                      })
                        CurrencyItem(
                          customCurrency: currenciesJSON[currencyKey] == null,
                          currencyKey: currencyKey,
                          selected: selectedCurrency == currencyKey,
                          onSelected: onSelected,
                          unSelectedColor: widget.unSelectedColor,
                        ),
                    ]
                  : [
                      for (dynamic currencyKey
                          in appStateSettings["customCurrencies"])
                        CurrencyItem(
                          customCurrency: true,
                          currencyKey: currencyKey.toString(),
                          selected: selectedCurrency == currencyKey,
                          onSelected: onSelected,
                          unSelectedColor: widget.unSelectedColor,
                        ),
                      for (String currencyKey in popularCurrenciesLocal)
                        CurrencyItem(
                          currencyKey: currencyKey.toString(),
                          selected: selectedCurrency == currencyKey,
                          onSelected: onSelected,
                          unSelectedColor: widget.unSelectedColor,
                        )
                    ];
    Widget footer = Column(
              children: [
                searchText != "" || viewAll == true
                    ? SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsetsDirectional.only(top: 15),
                        child: LowKeyButton(
                          color: widget.unSelectedColor,
                          onTap: () {
                            setState(() {
                              viewAll = true;
                            });
                          },
                          text: "view-all-currencies".tr(),
                        ),
                      ),
                currencies.length <= 0
                    ? Padding(
                        padding: const EdgeInsetsDirectional.only(bottom: 15),
                        child: NoResults(
                          message: "no-currencies-found".tr(),
                        ),
                      )
                    : SizedBox.shrink(),
                currencies.length < 9 && currencies.length > 0
                    ? SizedBox(
                        height: 180,
                      )
                    : SizedBox(
                        height: 20,
                      )
              ],
            );
    if (widget.asBox) {
      return Padding(
        padding: EdgeInsetsDirectional.symmetric(horizontal: 24),
        child: Column(
          children: [
            search,
            GridView(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: grid,
              children: items,
            ),
            footer,
          ],
        ),
      );
    }
    return SliverPadding(
      padding: EdgeInsetsDirectional.symmetric(horizontal: 24),
      sliver: MultiSliver(
        children: [
          SliverToBoxAdapter(child: search),
          SliverGrid(
            gridDelegate: grid,
            delegate: SliverChildListDelegate(items),
          ),
          SliverToBoxAdapter(child: footer),
        ],
      ),
    );
  }
}

class CurrencyItem extends StatelessWidget {
  const CurrencyItem({
    super.key,
    required this.currencyKey,
    required this.selected,
    required this.onSelected,
    this.customCurrency = false,
    this.unSelectedColor,
  });
  final String currencyKey;
  final bool selected;
  final Function(String) onSelected;
  final bool customCurrency;
  final Color? unSelectedColor;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: Duration(milliseconds: 500),
      child: Tappable(
        key: ValueKey(selected),
        onTap: () {
          onSelected(currencyKey);
        },
        borderRadius: getPlatform() == PlatformOS.isIOS ? 10 : 15,
        color: selected
            ? Theme.of(context).colorScheme.secondaryContainer
            : unSelectedColor ??
                (appStateSettings["materialYou"]
                    ? dynamicPastel(context,
                        Theme.of(context).colorScheme.secondaryContainer,
                        amountLight: 0.4, amountDark: 0.6)
                    : getColor(context, "lightDarkAccent")),
        child: AnimatedContainer(
          decoration: BoxDecoration(
            borderRadius: BorderRadiusDirectional.circular(
                getPlatform() == PlatformOS.isIOS ? 10 : 15),
            border: Border.all(
              width: appStateSettings["materialYou"] ? 2 : 0,
              color: appStateSettings["materialYou"] == true && selected
                  ? Theme.of(context).colorScheme.secondary
                  : Colors.transparent,
            ),
          ),
          duration: Duration(milliseconds: 450),
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: 500, minHeight: 500),
            child: Padding(
              padding: const EdgeInsetsDirectional.symmetric(
                  horizontal: 13, vertical: 5),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  if (customCurrency == false &&
                      currenciesJSON[currencyKey]?["NotKnown"] != true)
                    TextFont(
                      key: ValueKey("currencyKey"),
                      text: currencyKey.toUpperCase(),
                      fontSize: 18,
                      textAlign: TextAlign.center,
                    ),
                  TextFont(
                    key: ValueKey("symbol"),
                    text: customCurrency
                        ? currencyKey.toUpperCase()
                        : currenciesJSON[currencyKey]?["Symbol"] == null ||
                                currenciesJSON[currencyKey]?["Symbol"] == ""
                            ? (currenciesJSON[currencyKey]?["Code"]
                                    .toString()
                                    .allCaps ??
                                "")
                            : (currenciesJSON[currencyKey]?["Symbol"] ?? ""),
                    autoSizeText: true,
                    maxFontSize: 50,
                    fontSize: customCurrency ||
                            currenciesJSON[currencyKey]?["NotKnown"] == true
                        ? 20
                        : 25,
                    fontWeight: FontWeight.bold,
                    textAlign: TextAlign.center,
                  ),
                  if (((currenciesJSON[currencyKey]?["CountryName"] == null ||
                              currenciesJSON[currencyKey]?["CountryName"] ==
                                  "") &&
                          (currenciesJSON[currencyKey]?["Currency"] == null ||
                              currenciesJSON[currencyKey]?["Currency"] ==
                                  "")) ==
                      false)
                    TextFont(
                      key: ValueKey("extraName"),
                      text: currenciesJSON[currencyKey]?["CountryName"] ??
                          (currenciesJSON[currencyKey]["Currency"])
                              .toString()
                              .capitalizeFirst ??
                          "",
                      fontSize: 10,
                      maxLines: 2,
                      textAlign: TextAlign.center,
                    ),
                  if (customCurrency)
                    TextFont(
                      key: ValueKey("info"),
                      text: "custom-currency".tr(),
                      fontSize: 10,
                      textAlign: TextAlign.center,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

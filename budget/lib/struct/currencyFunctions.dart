import 'package:budget/struct/settings.dart';
import 'dart:convert';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/settingsTables.dart';
import 'package:budget/struct/textSearch.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

Map<String, dynamic> currenciesJSON = {};

loadCurrencyJSON() async {
  currenciesJSON = await json.decode(
      await rootBundle.loadString('assets/static/generated/currencies.json'));
}

// Returns whether an entry of `currenciesJSON` matches the search: its country, its name or its code. Null
// doesn't match, such as the entry of a custom currency.
bool currencyMatchesSearch(dynamic currency, SearchQuery query) =>
    currency != null &&
    query.matchesAny([
      currency["CountryName"],
      currency["Currency"],
      currency["Code"],
    ]);

double amountRatioToPrimaryCurrencyGivenPk(
  AllWallets allWallets,
  String walletPk, {
  Map<String, dynamic>? appStateSettingsPassed,
  DateTime? on,
  String? to,
  DatedRates? rates,
}) {
  if (allWallets.indexedByPk[walletPk] == null) return 1;
  return amountRatioToPrimaryCurrency(
    allWallets,
    allWallets.indexedByPk[walletPk]?.currency,
    appStateSettingsPassed: appStateSettingsPassed,
    on: on,
    to: to,
    rates: rates,
  );
}

// Returns whether flows convert at the rate of their day and budgets count in their own currency.
bool exchangeRatesByDateOn([Map<String, dynamic>? settings]) =>
    (settings ?? appStateSettings)["exchangeRatesByDate"] != false;

// Returns the primary currency: the currency of the selected account.
String? primaryCurrency(AllWallets allWallets,
        {Map<String, dynamic>? appStateSettingsPassed}) =>
    allWallets
        .indexedByPk[
            (appStateSettingsPassed ?? appStateSettings)["selectedWalletPk"]]
        ?.currency;

// Returns how many units of `to`, the primary currency unless given, one unit of `walletCurrency` is
// worth. With `on` and rates by date on, it is the rate of that day; otherwise today's rate.
double amountRatioToPrimaryCurrency(
  AllWallets allWallets,
  String? walletCurrency, {
  Map<String, dynamic>? appStateSettingsPassed,
  DateTime? on,
  String? to,
  DatedRates? rates,
}) {
  if (walletCurrency == null) {
    return 1;
  }
  String? target = to ??
      primaryCurrency(allWallets, appStateSettingsPassed: appStateSettingsPassed);
  if (target == null || target == walletCurrency) {
    return 1;
  }
  if (on != null && exchangeRatesByDateOn(appStateSettingsPassed)) {
    return (rates ?? currentDatedRates)
        .rateOn(dayOf(on), walletCurrency, target);
  }
  double exchangeRateFromUSDToTarget = getCurrencyExchangeRate(
    target,
    appStateSettingsPassed: appStateSettingsPassed,
  );
  double exchangeRateFromCurrentToUSD = 1 /
      getCurrencyExchangeRate(
        walletCurrency,
        appStateSettingsPassed: appStateSettingsPassed,
      );
  return exchangeRateFromUSDToTarget * exchangeRateFromCurrentToUSD;
}

// Returns a transaction's amount in `to`. An amount already in `to` stays as it is. With rates by
// date on, an original amount in `to` counts as it was paid. Else a fixed rate wins, converted onward
// from its currency at the day's rate, and otherwise the amount converts at the rate of its day. With
// the setting off, it converts at today's rate.
double transactionAmountIn(
  Transaction transaction, {
  required String? accountCurrency,
  required String? to,
  Map<String, dynamic>? appStateSettingsPassed,
  DatedRates? rates,
}) =>
    amountOfDayIn(
      transaction.amount,
      date: transaction.dateCreated,
      originalAmount: transaction.originalAmount,
      originalCurrency: transaction.originalCurrency,
      exchangeRate: transaction.exchangeRate,
      exchangeRateCurrency: transaction.exchangeRateCurrency,
      accountCurrency: accountCurrency,
      to: to,
      appStateSettingsPassed: appStateSettingsPassed,
      rates: rates,
    );

// transactionAmountIn for a transaction whose values were read by themselves.
double amountOfDayIn(
  double amount, {
  required DateTime date,
  required double? originalAmount,
  required String? originalCurrency,
  required double? exchangeRate,
  required String? exchangeRateCurrency,
  required String? accountCurrency,
  required String? to,
  Map<String, dynamic>? appStateSettingsPassed,
  DatedRates? rates,
}) {
  if (accountCurrency == null || to == null || accountCurrency == to) {
    return amount;
  }
  if (!exchangeRatesByDateOn(appStateSettingsPassed)) {
    return amount *
        todaysRatio(accountCurrency, to,
            appStateSettingsPassed: appStateSettingsPassed);
  }
  if (originalAmount != null && originalCurrency == to) {
    return originalAmount;
  }
  DatedRates dated = rates ?? currentDatedRates;
  String day = dayOf(date);
  if (exchangeRate != null &&
      exchangeRateCurrency != null) {
    return amount *
        exchangeRate *
        dated.rateOn(day, exchangeRateCurrency, to);
  }
  return amount * dated.rateOn(day, accountCurrency, to);
}

// Returns a transaction's amount in `to`, the primary currency unless given, converted as
// transactionAmountIn converts it.
double transactionAmountInTotal(
  AllWallets allWallets,
  Transaction transaction, {
  String? to,
  DatedRates? rates,
}) =>
    transactionAmountIn(
      transaction,
      accountCurrency: allWallets.indexedByPk[transaction.walletFk]?.currency,
      to: to ?? primaryCurrency(allWallets),
      rates: rates,
    );

// Returns today's rate from one currency to another, custom rates included.
double todaysRatio(String from, String to,
    {Map<String, dynamic>? appStateSettingsPassed}) {
  if (from == to) return 1;
  return getCurrencyExchangeRate(to,
          appStateSettingsPassed: appStateSettingsPassed) /
      getCurrencyExchangeRate(from,
          appStateSettingsPassed: appStateSettingsPassed);
}

double? amountRatioFromToCurrency(
    String walletCurrencyBefore, String walletCurrencyAfter) {
  double exchangeRateFromUSDToTarget =
      getCurrencyExchangeRate(walletCurrencyAfter);
  double exchangeRateFromCurrentToUSD =
      1 / getCurrencyExchangeRate(walletCurrencyBefore);
  return exchangeRateFromUSDToTarget * exchangeRateFromCurrentToUSD;
}

// Whether amounts name their currency by its code, "RON 123", in place of its symbol, "lei123". The user picks it
// as the Currency Label in Number Format.
bool showsCurrencyCodes() =>
    appStateSettings["numberFormatCurrencyCode"] == true;

// Returns the code of a currency, or of the primary one without `currencyKey`: "RON".
String getCurrencyCode(AllWallets allWallets, {String? currencyKey}) =>
    (currencyKey ??
            allWallets
                .indexedByPk[appStateSettings["selectedWalletPk"]]?.currency ??
            "")
        .toUpperCase();

// assume selected wallets currency
String getCurrencyString(AllWallets allWallets, {String? currencyKey}) {
  String? selectedWalletCurrency =
      allWallets.indexedByPk[appStateSettings["selectedWalletPk"]]?.currency;
  return currencyKey != null
      ? (currenciesJSON[currencyKey]?["Symbol"] ?? "")
      : selectedWalletCurrency == null
          ? ""
          : (currenciesJSON[selectedWalletCurrency]?["Symbol"] ?? "");
}

// Returns whether a currency has a rate of today, a custom one included.
bool hasCurrencyExchangeRate(String currencyKey) =>
    currencyKey == "usd" ||
    appStateSettings["customCurrencyAmounts"]?[currencyKey] != null ||
    appStateSettings["cachedCurrencyExchange"]?[currencyKey] != null;

double getCurrencyExchangeRate(
  String? currencyKey, {
  Map<String, dynamic>? appStateSettingsPassed,
}) {
  if (currencyKey == null || currencyKey == "") return 1;
  if ((appStateSettingsPassed ?? appStateSettings)["customCurrencyAmounts"]
          ?[currencyKey] !=
      null) {
    return (appStateSettingsPassed ?? appStateSettings)["customCurrencyAmounts"]
            [currencyKey]
        .toDouble();
  } else if ((appStateSettingsPassed ??
          appStateSettings)["cachedCurrencyExchange"]?[currencyKey] !=
      null) {
    return (appStateSettingsPassed ??
            appStateSettings)["cachedCurrencyExchange"][currencyKey]
        .toDouble();
  } else {
    return 1;
  }
}

// Returns a budget's own currency: the currency of its account, else the primary currency. Budget
// screens show the limit and totals in it.
String? budgetCurrency(AllWallets allWallets, Budget budget) =>
    allWallets.indexedByPk[budget.walletFk]?.currency ??
    primaryCurrency(allWallets);

// Returns a budget's own currency, with the accounts from the context.
String? budgetCurrencyOf(BuildContext context, Budget budget) =>
    budgetCurrency(Provider.of<AllWallets>(context, listen: false), budget);

double budgetAmountToPrimaryCurrency(AllWallets allWallets, Budget budget) {
  return budget.amount *
      (amountRatioToPrimaryCurrencyGivenPk(allWallets, budget.walletFk));
}

double objectiveAmountToPrimaryCurrency(
    AllWallets allWallets, Objective objective) {
  return objective.amount *
      (amountRatioToPrimaryCurrencyGivenPk(allWallets, objective.walletFk));
}

double categoryBudgetLimitToPrimaryCurrency(
    AllWallets allWallets, CategoryBudgetLimit limit) {
  return limit.amount *
      (amountRatioToPrimaryCurrencyGivenPk(allWallets, limit.walletFk));
}

// Positive (input)
double getAmountRatioWalletTransferTo(AllWallets allWallets, String walletToPk,
    {String? enteredAmountWalletPk}) {
  return amountRatioFromToCurrency(
        allWallets
            .indexedByPk[
                enteredAmountWalletPk ?? appStateSettings["selectedWalletPk"]]!
            .currency!,
        allWallets.indexedByPk[walletToPk]!.currency!,
      ) ??
      1;
}

// Negative (output)
double getAmountRatioWalletTransferFrom(
    AllWallets allWallets, String walletFromPk,
    {String? enteredAmountWalletPk}) {
  return -1 *
      (amountRatioFromToCurrency(
            allWallets
                .indexedByPk[enteredAmountWalletPk ??
                    appStateSettings["selectedWalletPk"]]!
                .currency!,
            allWallets.indexedByPk[walletFromPk]!.currency!,
          ) ??
          1);
}

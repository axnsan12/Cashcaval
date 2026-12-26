import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/widgets/currencyPicker.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:sliding_sheet/sliding_sheet.dart';

// How far back a currency that the user paid in counts as recent.
const Duration recentCurrenciesWithin = Duration(days: 30);

// Returns the currencies that lead the list for a payment from an account in `accountCurrency`: the account's own, the
// recent ones, then those of the user's other accounts.
List<String> currenciesToOffer({
  required String? accountCurrency,
  required List<String> recent,
  required AllWallets allWallets,
}) =>
    {
      if (accountCurrency != null) accountCurrency,
      ...recent,
      for (TransactionWallet wallet in allWallets.list)
        if (!wallet.archived && wallet.currency != null) wallet.currency!,
    }.toList();

// Opens "Select Currency" (TC-02) for the amount of a payment. Returns the picked currency, or null when the user
// dismisses it.
Future<String?> openSelectCurrencySheet(
  BuildContext context, {
  required String? selected,
  required String? accountCurrency,
}) async {
  AllWallets allWallets = Provider.of<AllWallets>(context, listen: false);
  List<String> recent = await recentOriginalCurrencies(database,
      since: DateTime.now().subtract(recentCurrenciesWithin));
  if (!context.mounted) return null;
  // The number pad below resizes its own sheet again after this one closes.
  SheetController? sheetBelow = SheetController.of(context);
  dynamic picked = await openBottomSheet(
    context,
    SelectCurrencySheet(
      selected: selected,
      firstCurrencies: currenciesToOffer(
          accountCurrency: accountCurrency, recent: recent, allWallets: allWallets),
    ),
  );
  if (sheetBelow != null) bottomSheetControllerGlobal = sheetBelow;
  return picked is String ? picked : null;
}

class SelectCurrencySheet extends StatelessWidget {
  const SelectCurrencySheet({required this.selected, required this.firstCurrencies, super.key});

  final String? selected;
  final List<String> firstCurrencies;

  @override
  Widget build(BuildContext context) => PopupFramework(
        title: "select-currency".tr(),
        hasPadding: false,
        child: CurrencyPicker(
          asBox: true,
          showExchangeRateInfoNotice: false,
          initialCurrency: selected,
          firstCurrencies: firstCurrencies,
          onSelected: (currency) => popRoute(context, currency),
        ),
      );
}

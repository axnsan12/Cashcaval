import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/addWalletPage.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/settings.dart';

/// Returns whether Cashcaval knows an exchange rate for [currency]: a custom rate,
/// a downloaded rate, or USD, which every rate refers to.
bool hasKnownExchangeRate(String? currency,
    {Map<String, dynamic>? settings}) {
  if (currency == null || currency == "") return false;
  Map<String, dynamic> source = settings ?? appStateSettings;
  if (currency.toLowerCase() == "usd") return true;
  return source["customCurrencyAmounts"]?[currency] != null ||
      source["cachedCurrencyExchange"]?[currency] != null;
}

/// Returns how many units of [toCurrency] one unit of [fromCurrency] buys: 1
/// for the same currency, the known exchange rate otherwise, or null when a
/// rate is unknown.
double? defaultTransferRate(String? fromCurrency, String? toCurrency,
    {Map<String, dynamic>? settings}) {
  if (fromCurrency == toCurrency) return 1;
  if (!hasKnownExchangeRate(fromCurrency, settings: settings) ||
      !hasKnownExchangeRate(toCurrency, settings: settings)) return null;
  return amountRatioFromToCurrency(fromCurrency!, toCurrency!);
}

/// Rounds [value] to [decimals] decimal places.
double roundToDecimals(double value, int decimals) {
  num factor = pow(10, decimals);
  return (value * factor).round() / factor;
}

/// Holds the signed amounts of a balance transfer's two legs.
class BalanceTransferLegs {
  const BalanceTransferLegs({
    required this.sourceAmount,
    required this.destinationAmount,
  });

  /// The amount on the source account: negative when the source sends.
  final double sourceAmount;

  /// The amount on the destination account, in its own currency: positive
  /// when the destination receives.
  final double destinationAmount;

  bool get sourceSends => sourceAmount < 0;
}

/// Builds the legs of a transfer of [amount] (in the source currency) at
/// [rate] destination units per source unit. With [sourceReceives] the money
/// flows from the destination into the source. The destination amount is
/// rounded to [destinationDecimals].
BalanceTransferLegs buildBalanceTransferLegs({
  required double amount,
  required double rate,
  bool sourceReceives = false,
  int? destinationDecimals,
}) {
  double sourceAbs = amount.abs();
  double destinationAbs =
      roundToDecimals(sourceAbs * rate, destinationDecimals ?? 2);
  return BalanceTransferLegs(
    sourceAmount: sourceReceives ? sourceAbs : -sourceAbs,
    destinationAmount: sourceReceives ? -destinationAbs : destinationAbs,
  );
}

/// Saves a balance transfer as two Balance Correction transactions. The
/// destination leg is written first, one second after [dateTime]; the source
/// leg points to it through `pairedTransactionFk` and carries the loan.
Future<void> saveBalanceTransfer({
  required BalanceTransferLegs legs,
  required TransactionWallet source,
  required TransactionWallet destination,
  required DateTime dateTime,
  required String note,
  required String sourceTitle,
  required String destinationTitle,
  String? objectiveLoanPk,
}) async {
  String? destinationPk = await createCorrectionTransaction(
    legs.destinationAmount,
    destination,
    note: note,
    dateTime: dateTime.add(Duration(seconds: 1)),
    title: destinationTitle,
  );
  await createCorrectionTransaction(
    legs.sourceAmount,
    source,
    note: note,
    dateTime: dateTime,
    title: sourceTitle,
    pairedTransactionFk: destinationPk,
    objectiveLoanPk: objectiveLoanPk,
  );
}

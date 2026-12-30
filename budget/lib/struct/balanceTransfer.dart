import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/addWalletPage.dart';
import 'package:budget/struct/compositeTransactions.dart' show CompositeSchedule;
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart' show feeDraft, refundDraft;
import 'package:drift/drift.dart' show Value;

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

/// Returns the rate of a transfer on [date]: the one of that day, or else the one known today. Null without any.
double? transferRateOn(DateTime date, String? fromCurrency, String? toCurrency) =>
    fromCurrency == null || toCurrency == null || fromCurrency == toCurrency
        ? defaultTransferRate(fromCurrency, toCurrency)
        : accountRateOn(date, currency: fromCurrency, accountCurrency: toCurrency) ??
            defaultTransferRate(fromCurrency, toCurrency);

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

/// Holds what the user typed for a transfer: the amount of one side or of both, and a rate for this transfer only. The
/// other side follows from the rate. Amounts are unsigned, each in the currency of its account, and rates are units of
/// the destination's currency for one unit of the source's.
class TransferAmounts {
  const TransferAmounts({this.source, this.destination, this.typedRate});

  final double? source;
  final double? destination;
  final double? typedRate;

  bool get isEmpty => (source ?? 0) == 0 && (destination ?? 0) == 0;

  /// The rate that the two typed amounts give, or null while one of them follows from the other.
  double? get _ratio =>
      (source ?? 0) != 0 && (destination ?? 0) != 0 ? destination! / source! : null;

  double? rate(double? knownRate) => _ratio ?? typedRate ?? knownRate;

  /// Types the source's amount. Two typed amounts leave their rate behind, so the destination follows at it.
  TransferAmounts withSource(double amount) => source == null && destination != null
      ? TransferAmounts(source: amount, destination: destination)
      : TransferAmounts(source: amount, typedRate: _ratio ?? typedRate);

  /// Types the destination's amount. Without a typed source amount, the source follows at the rate.
  TransferAmounts withDestination(double amount) => (source ?? 0) != 0
      ? TransferAmounts(source: source, destination: amount)
      : TransferAmounts(destination: amount, typedRate: typedRate);

  /// Types the rate. The side that was typed first stays.
  TransferAmounts withRate(double rate) => (source ?? 0) != 0
      ? TransferAmounts(source: source, typedRate: rate)
      : TransferAmounts(destination: destination, typedRate: rate);

  /// Drops the rate after an account changed. One typed amount stays.
  TransferAmounts withoutRate() => (source ?? 0) != 0
      ? TransferAmounts(source: source)
      : TransferAmounts(destination: destination);

  double sourceAmount(double? knownRate, int decimals) {
    if (source != null) return source!;
    double? used = rate(knownRate);
    if (destination == null || used == null || used == 0) return 0;
    return roundToDecimals(destination! / used, decimals);
  }

  double destinationAmount(double? knownRate, int decimals) {
    if (destination != null) return destination!;
    double? used = rate(knownRate);
    if (source == null || used == null) return 0;
    return roundToDecimals(source! * used, decimals);
  }

  bool get sourceFollows => source == null && destination != null;
  bool get destinationFollows => source != null && destination == null;

  /// Returns the two amounts of the side that follows the other one across two currencies: what the user typed is its
  /// original amount, and the bank's amount can replace the estimate. Null for a side that the user typed, and in one
  /// currency.
  TransactionCurrency? currencyOf({
    required bool ofSource,
    required double? knownRate,
    required TransactionWallet from,
    required TransactionWallet to,
    required bool sourceReceives,
  }) {
    double? used = rate(knownRate);
    if (!(ofSource ? sourceFollows : destinationFollows) ||
        from.currency == to.currency ||
        from.currency == null ||
        to.currency == null ||
        used == null ||
        used == 0) return null;
    bool receives = ofSource == sourceReceives;
    double typed = ofSource ? destination! : source!;
    return TransactionCurrency.atRate(
      originalAmount: receives ? typed : -typed,
      originalCurrency: ofSource ? to.currency! : from.currency!,
      rate: ofSource ? 1 / used : used,
      source: typedRate == null ? AccountAmountSource.dayRate : AccountAmountSource.userRate,
      decimals: ofSource ? from.decimals : to.decimals,
    );
  }
}

/// Returns the other side of a transfer after the user edited one, `edited`, which was `before`:
/// - a side whose original amount is that of the edited one follows it. An estimate does so at its rate, and a final
///   amount scales;
/// - when the edited side has the original amount, the other side holds it as it is;
/// - otherwise the other side scales with the edited one, or takes its amount at `ratio` without `before`.
Transaction followingLeg({
  required Transaction edited,
  required Transaction? before,
  required Transaction other,
  required String? editedCurrency,
  required TransactionWallet? otherAccount,
  required double Function() ratio,
}) {
  int decimals = otherAccount?.decimals ?? 2;
  double sign = other.income ? 1 : -1;
  Transaction moved = withoutTransactionCurrency(edited).copyWith(
    pairedTransactionFk: Value(other.pairedTransactionFk),
    transactionPk: other.transactionPk,
    walletFk: other.walletFk,
    name: other.name,
    note: other.note,
    income: other.income,
    objectiveFk: Value(other.objectiveFk),
    objectiveLoanFk: Value(other.objectiveLoanFk),
  );
  TransactionCurrency? own = currencyOfTransaction(other, decimals: decimals);
  if (own != null && own.originalCurrency == editedCurrency) {
    double original = sign * edited.amount.abs();
    TransactionCurrency follows = own.isEstimate || own.originalAmount == 0
        ? own.withOriginalAmount(original)
        : TransactionCurrency.withAmounts(
            originalAmount: original,
            originalCurrency: own.originalCurrency,
            accountAmount: roundAmount(own.accountAmount * (original / own.originalAmount).abs(), decimals),
            source: own.source,
            decimals: decimals,
          );
    return atRateOfItsDay(withTransactionCurrency(moved, follows), account: otherAccount, copied: false);
  }
  if (edited.originalAmount != null && edited.originalCurrency == otherAccount?.currency) {
    return moved.copyWith(amount: sign * edited.originalAmount!.abs());
  }
  if (before != null && before.amount != 0 && editedCurrency != otherAccount?.currency) {
    return moved.copyWith(
        amount: sign * other.amount.abs() * (edited.amount.abs() / before.amount.abs()));
  }
  return moved.copyWith(amount: edited.amount.abs() * ratio());
}

/// A fee of one side of a transfer, or money that came back for it: an unsigned amount in the currency of that side's
/// account, and its category.
class TransferFee {
  const TransferFee({
    required this.amount,
    this.categoryPk,
    this.subCategoryPk,
    this.type = TransactionLinkType.fee,
  });
  final double amount;
  final TransactionLinkType type;

  bool get isFee => type == TransactionLinkType.fee;

  /// What it changes on the account: a fee is taken off, and money that came back is added.
  double get signed => isFee ? -amount : amount;

  TransferFee copyWith({double? amount}) => TransferFee(
        amount: amount ?? this.amount,
        categoryPk: categoryPk,
        subCategoryPk: subCategoryPk,
        type: type,
      );

  TransferFee withCategory(String? categoryPk, String? subCategoryPk) => TransferFee(
        amount: amount,
        categoryPk: categoryPk,
        subCategoryPk: subCategoryPk,
        type: type,
      );

  /// Null until the user picks a category.
  final String? categoryPk;
  final String? subCategoryPk;
}

/// Saves a balance transfer as two Balance Correction transactions. The
/// destination leg is written first, one second after [dateTime]; the source
/// leg points to it through `pairedTransactionFk` and carries the loan. A side
/// that follows the other across two currencies has its two amounts in
/// [sourceCurrency] or [destinationCurrency]. Each fee becomes an expense linked
/// to the leg of its account, and money that came back an income. All of them get
/// [schedule], and wait for their
/// payment when it has a type. One database transaction holds everything, so
/// that closing the app in the middle never leaves one side without the other.
Future<void> saveBalanceTransfer({
  required BalanceTransferLegs legs,
  required TransactionWallet source,
  required TransactionWallet destination,
  required DateTime dateTime,
  required String note,
  required String sourceTitle,
  required String destinationTitle,
  String? objectiveLoanPk,
  TransactionCurrency? sourceCurrency,
  TransactionCurrency? destinationCurrency,
  CompositeSchedule schedule = const CompositeSchedule(),
  List<TransferFee> sourceFees = const [],
  List<TransferFee> destinationFees = const [],
}) =>
    database.transaction(() async {
      Future<void> addFees(String? legPk, List<TransferFee> fees) async {
        Transaction? leg =
            legPk == null || fees.isEmpty ? null : await database.tryGetTransactionFromPk(legPk);
        if (leg == null) return;
        for (TransferFee fee in fees) {
          Transaction row = fee.isFee
              ? await feeDraft(database, leg, amount: fee.amount)
              : await refundDraft(database, leg, amount: fee.amount, type: fee.type);
          await database.createOrUpdateTransaction(
            row.copyWith(
              categoryFk: fee.categoryPk,
              subCategoryFk: Value(fee.subCategoryPk),
            ),
            insert: true,
          );
        }
      }

      String? destinationPk = await createCorrectionTransaction(
        legs.destinationAmount,
        destination,
        note: note,
        dateTime: dateTime.add(Duration(seconds: 1)),
        title: destinationTitle,
        currency: destinationCurrency,
        schedule: schedule,
      );
      await addFees(destinationPk, destinationFees);
      String? sourcePk = await createCorrectionTransaction(
        legs.sourceAmount,
        source,
        note: note,
        dateTime: dateTime,
        title: sourceTitle,
        pairedTransactionFk: destinationPk,
        objectiveLoanPk: objectiveLoanPk,
        currency: sourceCurrency,
        schedule: schedule,
      );
      await addFees(sourcePk, sourceFees);
    });

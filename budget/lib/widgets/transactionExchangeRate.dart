import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/widgets/selectAmount.dart' show removeTrailingZeroes;
import 'package:budget/struct/settingsTables.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/rateDifference.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// What a transaction's rate line says.
enum RateLineKind { day, dayApproximate, fixedByUser, fixedByStatement }

class RateLineInfo {
  const RateLineInfo({
    required this.kind,
    required this.amount,
    required this.amountCurrency,
    required this.label,
    required this.rateDay,
    this.earliest = false,
  });
  final RateLineKind kind;
  // The converted amount, unsigned, in amountCurrency.
  final double amount;
  final String amountCurrency;
  final RateLabel label;
  // The day whose rate applies: the transaction's day, or the day whose snapshot was used.
  final String rateDay;
  // The rate is the first snapshot's, for a day before it.
  final bool earliest;
}

// Returns what a transaction's rate line shows, or null when it shows none: with rates by date off,
// or for a transaction in the primary currency without a fixed rate.
RateLineInfo? rateLineInfo(
  Transaction transaction, {
  required String? accountCurrency,
  required String? primary,
  required DatedRates rates,
  Map<String, dynamic>? settings,
}) {
  if (!exchangeRatesByDateOn(settings) ||
      accountCurrency == null ||
      primary == null) {
    return null;
  }
  String day = dayOf(transaction.dateCreated);
  if (transaction.exchangeRate != null &&
      transaction.exchangeRateCurrency != null) {
    bool inPrimary = accountCurrency == primary;
    return RateLineInfo(
      kind: transaction.exchangeRateOrigin == FixedRateOrigin.statement
          ? RateLineKind.fixedByStatement
          : RateLineKind.fixedByUser,
      amount: inPrimary
          ? (transaction.amount * transaction.exchangeRate!).abs()
          : transactionAmountIn(transaction,
                  accountCurrency: accountCurrency,
                  to: primary,
                  appStateSettingsPassed: settings,
                  rates: rates)
              .abs(),
      amountCurrency: inPrimary ? transaction.exchangeRateCurrency! : primary,
      label: fixedRateLabel(
        accountCurrency: accountCurrency,
        rate: transaction.exchangeRate!,
        rateCurrency: transaction.exchangeRateCurrency!,
        primaryCurrency: primary,
      ),
      rateDay: day,
    );
  }
  if (accountCurrency == primary) return null;
  bool approximate = rates.isApproximate(day, accountCurrency, primary);
  String rateDay = approximate
      ? (rates.snapshotDayUsed(accountCurrency, day) ?? day)
      : day;
  return RateLineInfo(
    kind: approximate ? RateLineKind.dayApproximate : RateLineKind.day,
    amount: (transaction.amount * rates.rateOn(day, accountCurrency, primary))
        .abs(),
    amountCurrency: primary,
    label: RateLabel(
        accountCurrency, rates.rateOn(day, accountCurrency, primary), primary),
    rateDay: rateDay,
    earliest: approximate && day.compareTo(firstSnapshotDay) < 0,
  );
}

String _wordedDay(String day) =>
    getWordedDateShort(DateTime.parse(day), includeYear: true);

// Returns the text of a rate line.
String rateLineText(RateLineInfo info, AllWallets allWallets) {
  String amount = convertToMoney(allWallets, info.amount,
      currencyKey: info.amountCurrency);
  switch (info.kind) {
    case RateLineKind.fixedByUser:
      return "rate-line-fixed".tr(args: [amount, info.label.text(allWallets)]);
    case RateLineKind.fixedByStatement:
      return "rate-line-statement".tr(args: [amount, info.label.text(allWallets)]);
    case RateLineKind.day:
      return "rate-line-day"
          .tr(args: [amount, info.label.text(allWallets), _wordedDay(info.rateDay)]);
    case RateLineKind.dayApproximate:
      return "rate-line-approximate".tr(args: [
        amount,
        _wordedDay(info.rateDay),
        (info.earliest ? "earliest-available" : "nearest-available").tr(),
      ]);
  }
}

// A fixed rate chosen in the Exchange Rate sheet. A null rate with origin `user` is the user's choice
// of the rate of the day.
class FixedRateChoice {
  const FixedRateChoice(this.rate, this.currency, this.origin);
  final double? rate;
  final String? currency;
  final FixedRateOrigin? origin;
}

// The line under a transaction's amount on the add page: what it counts as, and at which rate. A
// tap opens the Exchange Rate sheet.
class TransactionRateLine extends StatelessWidget {
  const TransactionRateLine({
    required this.transaction,
    required this.onChanged,
    super.key,
  });
  final Transaction transaction;
  final void Function(FixedRateChoice choice) onChanged;

  @override
  Widget build(BuildContext context) {
    AllWallets allWallets = Provider.of<AllWallets>(context);
    String? accountCurrency =
        allWallets.indexedByPk[transaction.walletFk]?.currency;
    String? primary = primaryCurrency(allWallets);
    RateLineInfo? info = rateLineInfo(
      transaction,
      accountCurrency: accountCurrency,
      primary: primary,
      rates: watchDatedRatesOf(context),
    );
    if (info == null) return SizedBox.shrink();
    bool approximate = info.kind == RateLineKind.dayApproximate;
    return Tappable(
      color: Colors.transparent,
      borderRadius: 10,
      onTap: () async {
        if (!await unlockAmount(context, transaction.amount, currency: accountCurrency)) return;
        if (!context.mounted) return;
        FixedRateChoice? choice = await openBottomSheet(
          context,
          fullSnap: true,
          ExchangeRateSheet(
            transaction: transaction,
            accountCurrency: accountCurrency!,
            primary: primary!,
          ),
        );
        if (choice != null) onChanged(choice);
      },
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(
            horizontal: 18, vertical: 8),
        child: Row(
          children: [
            Icon(
              approximate
                  ? Icons.warning_amber_rounded
                  : Icons.currency_exchange_rounded,
              size: 18,
              color: approximate
                  ? getColor(context, "warningOrange")
                  : getColor(context, "black").withValues(alpha: 0.8),
            ),
            SizedBox(width: 8),
            Expanded(
              child: TextFont(
                text: rateLineText(info, allWallets),
                fontSize: 14,
                maxLines: 3,
                textColor: approximate
                    ? getColor(context, "warningOrange")
                    : getColor(context, "black").withValues(alpha: 0.8),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// The Exchange Rate sheet: the rate of the day, or a fixed rate typed as a rate or as the amount in the
// other currency. Pops a FixedRateChoice, or null when dismissed.
class ExchangeRateSheet extends StatefulWidget {
  const ExchangeRateSheet({
    required this.transaction,
    required this.accountCurrency,
    required this.primary,
    super.key,
  });
  final Transaction transaction;
  final String accountCurrency;
  final String primary;

  @override
  State<ExchangeRateSheet> createState() => _ExchangeRateSheetState();
}

class _ExchangeRateSheetState extends State<ExchangeRateSheet> {
  late bool useFixedRate = widget.transaction.exchangeRate != null;
  late final TextEditingController rateController;
  late final TextEditingController amountController;

  // The currency the fixed rate converts into: the one already stored, else the primary currency.
  late final String rateCurrency =
      widget.transaction.exchangeRateCurrency ?? widget.primary;

  // The label is per unit of the currency that is not the primary one; the stored rate is per unit of
  // the account's currency.
  bool get labelInverted =>
      widget.accountCurrency == widget.primary && rateCurrency != widget.primary;

  double? storedRateFromLabel(double? labelValue) {
    if (labelValue == null || labelValue <= 0) return null;
    return labelInverted ? 1 / labelValue : labelValue;
  }

  double labelFromStoredRate(double rate) => labelInverted ? 1 / rate : rate;

  double get amount => widget.transaction.amount.abs();

  @override
  void initState() {
    super.initState();
    DatedRates rates = currentDatedRates;
    double initialRate = widget.transaction.exchangeRate ??
        rates.rateOn(dayOf(widget.transaction.dateCreated),
            widget.accountCurrency, rateCurrency);
    rateController = TextEditingController(
        text: _format(labelFromStoredRate(initialRate), 4));
    amountController =
        TextEditingController(text: _format(amount * initialRate, 2));
  }

  @override
  void dispose() {
    rateController.dispose();
    amountController.dispose();
    super.dispose();
  }

  String _format(double value, int decimals) =>
      removeTrailingZeroes(value.toStringAsFixed(decimals));

  double? _parse(String text) => double.tryParse(text.replaceAll(",", "."));

  void onRateTyped(String text) {
    double? rate = storedRateFromLabel(_parse(text));
    if (rate == null) return;
    amountController.text = _format(amount * rate, 2);
    setState(() => useFixedRate = true);
  }

  void onAmountTyped(String text) {
    double? converted = _parse(text);
    if (converted == null || converted <= 0 || amount == 0) return;
    rateController.text = _format(labelFromStoredRate(converted / amount), 4);
    setState(() => useFixedRate = true);
  }

  @override
  Widget build(BuildContext context) {
    // The sheet opens with an amount that shows.
    AllWallets allWallets = Provider.of<AllWallets>(context).unhidden;
    DatedRates rates = watchDatedRatesOf(context);
    String day = dayOf(widget.transaction.dateCreated);
    bool statement = widget.transaction.exchangeRateOrigin ==
            FixedRateOrigin.statement &&
        widget.transaction.exchangeRate != null;
    String labelFrom = labelInverted ? rateCurrency : widget.accountCurrency;
    String labelTo = labelInverted ? widget.accountCurrency : rateCurrency;
    double dayRate = rates.rateOn(day, widget.accountCurrency, rateCurrency);
    bool approximate =
        rates.isApproximate(day, widget.accountCurrency, rateCurrency);
    String? usedDay = approximate
        ? rates.snapshotDayUsed(widget.accountCurrency, day)
        : day;
    double? typedRate = storedRateFromLabel(_parse(rateController.text));
    double rateInEffect = useFixedRate && typedRate != null ? typedRate : dayRate;
    // How far the fixed rate is from the day's, as the sheet writes them. Without a known rate, the day's is 1.
    double? difference = typedRate != null &&
            (useFixedRate || widget.transaction.exchangeRate != null) &&
            rates.knows(widget.accountCurrency) &&
            rates.knows(rateCurrency)
        ? rateDifference(labelFromStoredRate(typedRate), labelFromStoredRate(dayRate))
        : null;
    String sign = widget.transaction.amount < 0 ? "-" : "";
    String countsAs = widget.accountCurrency == widget.primary
        ? convertToMoney(allWallets, amount, currencyKey: widget.primary)
        : convertToMoney(allWallets, amount * rateInEffect,
            currencyKey: rateCurrency);

    return PopupFramework(
      title: "exchange-rate".tr(),
      subtitle: "for-this-transaction".tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RadioItems<bool>(
            items: [false, true],
            initial: useFixedRate,
            displayFilter: (fixed) =>
                fixed ? "fixed-rate".tr() : "rate-of-the-day".tr(),
            getSelected: (fixed) => fixed == useFixedRate,
            getDescription: (fixed) => fixed
                ? (statement ? "from-statement".tr() : "")
                : "rate-on-day".tr(args: [
                      RateLabel(labelFrom, labelFromStoredRate(dayRate), labelTo)
                          .text(allWallets),
                      usedDay == null
                          ? ""
                          : getWordedDateShort(DateTime.parse(usedDay),
                              includeYear: true),
                    ]) +
                    (approximate
                        ? " · " +
                            (day.compareTo(firstSnapshotDay) < 0
                                    ? "earliest-available"
                                    : "nearest-available")
                                .tr()
                        : ""),
            getEndWidget: (fixed) => fixed && difference != null
                ? RateDifference(difference, key: const ValueKey("rate-difference-fixed"))
                : null,
            onChanged: (fixed) => setState(() => useFixedRate = fixed),
          ),
          SizedBox(height: 10),
          if (statement)
            Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 10),
              child: TextFont(
                text: "statement-rate-explanation".tr(),
                fontSize: 13,
                maxLines: 4,
                textColor: getColor(context, "textLight"),
              ),
            ),
          Row(
            children: [
              TextFont(text: "1 " + labelFrom.toUpperCase() + " =", fontSize: 16),
              SizedBox(width: 8),
              Expanded(
                child: TextInput(
                  key: ValueKey("fixed-rate-input"),
                  labelText: "fixed-rate".tr(),
                  controller: rateController,
                  keyboardType: TextInputType.numberWithOptions(decimal: true),
                  padding: EdgeInsetsDirectional.zero,
                  onChanged: onRateTyped,
                ),
              ),
              SizedBox(width: 8),
              TextFont(text: labelTo.toUpperCase(), fontSize: 16),
            ],
          ),
          SizedBox(height: 12),
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 4, bottom: 4),
            child: TextFont(
              text: "amount-in-currency".tr(args: [rateCurrency.toUpperCase()]),
              fontSize: 13,
              textColor: getColor(context, "textLight"),
            ),
          ),
          TextInput(
            key: ValueKey("fixed-amount-input"),
            labelText: "amount-in-currency".tr(args: [rateCurrency.toUpperCase()]),
            controller: amountController,
            keyboardType: TextInputType.numberWithOptions(decimal: true),
            padding: EdgeInsetsDirectional.zero,
            onChanged: onAmountTyped,
          ),
          SizedBox(height: 12),
          TextFont(
            text: "counts-in-totals-as".tr(args: [sign + countsAs]),
            fontSize: 15,
            maxLines: 2,
          ),
          if (widget.accountCurrency == widget.primary)
            TextFont(
              text: "in-currency-budgets".tr(args: [
                rateCurrency.toUpperCase(),
                sign +
                    convertToMoney(allWallets, amount * rateInEffect,
                        currencyKey: rateCurrency),
              ]),
              fontSize: 14,
              maxLines: 2,
              textColor: getColor(context, "textLight"),
            ),
          SizedBox(height: 16),
          // Stacked, so long labels and large text sizes fit.
          Button(
            flexibleLayout: true,
            label: "set-rate".tr(),
            onTap: () {
              double? rate = storedRateFromLabel(_parse(rateController.text));
              if (!useFixedRate || rate == null) {
                Navigator.of(context)
                    .pop(FixedRateChoice(null, null, FixedRateOrigin.user));
                return;
              }
              Navigator.of(context)
                  .pop(FixedRateChoice(rate, rateCurrency, FixedRateOrigin.user));
            },
          ),
          SizedBox(height: 8),
          Button(
            flexibleLayout: true,
            label: "use-rate-of-the-day".tr(),
            color: Theme.of(context).colorScheme.secondaryContainer,
            textColor: Theme.of(context).colorScheme.onSecondaryContainer,
            onTap: () => Navigator.of(context)
                .pop(FixedRateChoice(null, null, FixedRateOrigin.user)),
          ),
        ],
      ),
    );
  }
}

import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/settingsTables.dart' show dayOf;
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/rateDifference.dart';
import 'package:budget/widgets/selectAmount.dart' show getDecimalSeparator, removeTrailingZeroes;
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The rate line and the Exchange Rate sheet of a payment in another currency (TC-03 to TC-05). The amounts are
// unsigned: the page knows whether the payment is an expense or income.

// Returns the line below a payment's amount: what the account pays, "≈ lei59.64" while that is an estimate. Null while
// no rate is known.
String? accountAmountLine(AllWallets allWallets, TransactionCurrency currency, String? accountCurrency) =>
    currency.needsRate
        ? null
        : (currency.isEstimate ? "≈ " : "") +
            convertToMoney(
              allWallets,
              currency.accountAmount.abs(),
              currencyKey: accountCurrency,
              decimals: currency.decimals,
            );

// Whether the payment's rate is far from the rate of its day.
bool hasUnusualRate(TransactionCurrency currency, double? dayRate) =>
    (rateDifference(currency.rate, dayRate)?.abs() ?? 0) > unusualRateShare;

String _dayText(String day) => getWordedDateShort(DateTime.parse(day), includeYear: true);

// Returns the text of the rate line: the rate, and where it comes from.
String paymentRateText(
  AllWallets allWallets,
  TransactionCurrency currency, {
  required String accountCurrency,
  required DateTime date,
  required DatedRates rates,
}) {
  if (currency.needsRate) {
    return "payment-no-rate".tr(args: [currency.originalCurrency.toUpperCase()]);
  }
  String label =
      RateLabel(currency.originalCurrency, currency.rate, accountCurrency).text(allWallets);
  String day = dayOf(date);
  return switch (currency.source) {
    AccountAmountSource.dayRate => "rate-on-day".tr(args: [
        label,
        _dayText(rates.isApproximate(day, currency.originalCurrency, accountCurrency)
            ? (rates.snapshotDayUsed(currency.originalCurrency, day) ?? day)
            : day),
      ]),
    AccountAmountSource.userRate => label + " · " + "your-rate".tr(),
    AccountAmountSource.userAmount => label,
    AccountAmountSource.bankPending => label + " · " + "pending-at-the-bank".tr(),
    AccountAmountSource.bankBooked => label + " · " + "banks-rate".tr(),
  };
}

// The rate line of a payment in another currency. A tap opens the Exchange Rate sheet, for what `payer` paid when several
// accounts did.
class PaymentRateLine extends StatelessWidget {
  const PaymentRateLine({
    required this.currency,
    required this.accountCurrency,
    required this.date,
    required this.income,
    required this.onChanged,
    this.payer,
    super.key,
  });

  final TransactionCurrency currency;
  final String accountCurrency;
  final DateTime date;
  final bool income;
  final void Function(TransactionCurrency currency) onChanged;
  final TransactionWallet? payer;

  @override
  Widget build(BuildContext context) => HeaderRateLine(
        key: const ValueKey("payment-rate-line"),
        currency: currency,
        accountCurrency: accountCurrency,
        date: date,
        onTap: () async {
          TransactionCurrency? changed = await openPaymentRateSheet(
            context,
            currency: currency,
            accountCurrency: accountCurrency,
            date: date,
            income: income,
            payer: payer,
          );
          if (changed != null) onChanged(changed);
        },
      );
}

// The line at the bottom of a coloured header with the rate between two amounts. It is amber when the rate is missing or
// far from that of its day.
class HeaderRateLine extends StatelessWidget {
  const HeaderRateLine({
    required this.currency,
    required this.accountCurrency,
    required this.date,
    required this.onTap,
    super.key,
  });

  final TransactionCurrency currency;
  final String accountCurrency;
  final DateTime date;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    AllWallets allWallets = Provider.of<AllWallets>(context);
    DatedRates rates = watchDatedRatesOf(context);
    double? dayRate = accountRateOn(date,
        currency: currency.originalCurrency, accountCurrency: accountCurrency, rates: rates);
    bool standsOut = currency.needsRate || hasUnusualRate(currency, dayRate);
    Color color = standsOut
        ? getColor(context, "warningOrange")
        : getColor(context, "black").withValues(alpha: 0.8);
    return Tappable(
      color: Colors.transparent,
      borderRadius: 10,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 8),
        child: Row(
          children: [
            Icon(
              standsOut ? Icons.warning_amber_rounded : Icons.currency_exchange_rounded,
              size: 18,
              color: color,
            ),
            SizedBox(width: 8),
            Expanded(
              child: TextFont(
                text: paymentRateText(allWallets, currency,
                    accountCurrency: accountCurrency, date: date, rates: rates),
                fontSize: 14,
                maxLines: 3,
                textColor: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Opens the Exchange Rate sheet. Returns the payment with the picked rate or amount, or null when it is dismissed.
Future<TransactionCurrency?> openPaymentRateSheet(
  BuildContext context, {
  required TransactionCurrency currency,
  required String accountCurrency,
  required DateTime date,
  required bool income,
  TransactionWallet? payer,
}) async {
  if (!await unlockAmount(context, currency.originalAmount, currency: currency.originalCurrency)) return null;
  if (!context.mounted) return null;
  dynamic changed = await openBottomSheet(
    context,
    fullSnap: true,
    PaymentRateSheet(
      currency: currency,
      accountCurrency: accountCurrency,
      date: date,
      income: income,
      payer: payer,
    ),
  );
  return changed is TransactionCurrency ? changed : null;
}

enum _RateChoice { bank, day, typed, charged }

class PaymentRateSheet extends StatefulWidget {
  const PaymentRateSheet({
    required this.currency,
    required this.accountCurrency,
    required this.date,
    required this.income,
    this.payer,
    super.key,
  });

  final TransactionCurrency currency;
  final String accountCurrency;
  final DateTime date;
  final bool income;
  // The account that paid `currency` as its part, when it isn't the only one.
  final TransactionWallet? payer;

  @override
  State<PaymentRateSheet> createState() => _PaymentRateSheetState();
}

class _PaymentRateSheetState extends State<PaymentRateSheet> {
  late _RateChoice choice = switch (widget.currency.source) {
    AccountAmountSource.dayRate => _RateChoice.day,
    AccountAmountSource.userRate => _RateChoice.typed,
    AccountAmountSource.userAmount => _RateChoice.charged,
    AccountAmountSource.bankPending || AccountAmountSource.bankBooked => _RateChoice.bank,
  };
  late final TextEditingController rateController =
      TextEditingController(text: _format(widget.currency.rate, 4));
  late final TextEditingController amountController =
      TextEditingController(text: _format(widget.currency.accountAmount.abs(), widget.currency.decimals));

  bool get booked => widget.currency.source == AccountAmountSource.bankBooked;

  // Without a day's rate, the user starts with a rate of their own.
  @override
  void initState() {
    super.initState();
    if (widget.currency.needsRate && _dayRate(currentDatedRates) == null) choice = _RateChoice.typed;
  }

  @override
  void dispose() {
    rateController.dispose();
    amountController.dispose();
    super.dispose();
  }

  double? _dayRate(DatedRates rates) => accountRateOn(
        widget.date,
        currency: widget.currency.originalCurrency,
        accountCurrency: widget.accountCurrency,
        rates: rates,
      );

  String _format(double value, int decimals) => value == 0
      ? ""
      : removeTrailingZeroes(value.toStringAsFixed(decimals)).replaceAll(".", getDecimalSeparator());

  double? _parse(String text) {
    double? value = double.tryParse(text.trim().replaceAll(",", "."));
    return value == null || value <= 0 || !value.isFinite ? null : value;
  }

  // Returns the payment with what is picked and typed, or null when the picked field holds no number.
  TransactionCurrency? _picked(double? dayRate) {
    switch (choice) {
      case _RateChoice.bank:
        return widget.currency;
      case _RateChoice.day:
        return dayRate == null ? null : widget.currency.atDayRate(dayRate);
      case _RateChoice.typed:
        double? rate = _parse(rateController.text);
        return rate == null ? null : widget.currency.withTypedRate(rate);
      case _RateChoice.charged:
        double? amount = _parse(amountController.text);
        return amount == null ? null : widget.currency.withAccountAmount(amount);
    }
  }

  // Returns how far the rate of a row is from the day's. The bank's rate always says it, and the user's own one while it is
  // picked, because the fields hold no other rate.
  double? _differenceOf(_RateChoice item, TransactionCurrency? picked, double? dayRate) => switch (item) {
        _RateChoice.bank => rateDifference(widget.currency.rate, dayRate),
        _RateChoice.typed || _RateChoice.charged when item == choice => rateDifference(picked?.rate, dayRate),
        _ => null,
      };

  void _showInFields(TransactionCurrency? picked, {bool rate = true, bool amount = true}) {
    if (picked == null) return;
    if (rate) rateController.text = _format(picked.rate, 4);
    if (amount) amountController.text = _format(picked.accountAmount.abs(), picked.decimals);
  }

  void _onRateTyped(String text) => setState(() {
        choice = _RateChoice.typed;
        _showInFields(_picked(null), rate: false);
      });

  void _onAmountTyped(String text) => setState(() {
        choice = _RateChoice.charged;
        _showInFields(_picked(null), amount: false);
      });

  @override
  Widget build(BuildContext context) {
    // The sheet opens with an amount that shows.
    AllWallets allWallets = Provider.of<AllWallets>(context).unhidden;
    DatedRates rates = watchDatedRatesOf(context);
    double? dayRate = _dayRate(rates);
    TransactionCurrency? picked = _picked(dayRate);
    String original = widget.currency.originalCurrency.toUpperCase();
    String account = widget.accountCurrency.toUpperCase();
    String sign = widget.income ? "" : "-";
    TransactionCurrency? atDay = dayRate == null ? null : widget.currency.atDayRate(dayRate);
    String rateOf(TransactionCurrency c) =>
        paymentRateText(allWallets, c, accountCurrency: widget.accountCurrency, date: widget.date, rates: rates);

    return PopupFramework(
      title: "exchange-rate".tr(),
      subtitle: widget.payer == null
          ? "for-this-transaction".tr()
          : widget.payer!.name +
              " · " +
              convertToMoney(allWallets, widget.currency.originalAmount.abs(),
                  currencyKey: widget.currency.originalCurrency, decimals: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RadioItems<_RateChoice>(
            // Builds again when a typed number picks another row.
            key: ValueKey(choice),
            items: [
              if (widget.currency.source == AccountAmountSource.bankPending || booked) _RateChoice.bank,
              if (!booked && atDay != null) _RateChoice.day,
              if (!booked) _RateChoice.typed,
              _RateChoice.charged,
            ],
            initial: choice,
            getSelected: (item) => item == choice,
            displayFilter: (item) => switch (item) {
              _RateChoice.bank => booked ? "booked-by-the-bank".tr() : "at-the-bank".tr(),
              _RateChoice.day => "rate-of-the-day".tr(),
              _RateChoice.typed => "my-rate".tr(),
              _RateChoice.charged => "amount-charged".tr(),
            },
            getDescription: (item) => switch (item) {
              _RateChoice.bank =>
                RateLabel(widget.currency.originalCurrency, widget.currency.rate, widget.accountCurrency)
                    .text(allWallets),
              _RateChoice.day => rateOf(atDay!),
              _RateChoice.typed => "rate-estimate".tr(),
              _RateChoice.charged => "rate-final".tr(),
            },
            getEndWidget: (item) => switch (_differenceOf(item, picked, dayRate)) {
              double difference => RateDifference(difference, key: ValueKey("rate-difference-" + item.name)),
              null => null,
            },
            onChanged: (item) => setState(() {
              choice = item;
              _showInFields(_picked(dayRate));
            }),
          ),
          SizedBox(height: 10),
          if (booked)
            Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 10),
              child: TextFont(
                text: "statement-rate-explanation".tr(),
                fontSize: 13,
                maxLines: 4,
                textColor: getColor(context, "textLight"),
              ),
            )
          else ...[
            Row(
              children: [
                TextFont(text: "1 " + original + " =", fontSize: 16),
                SizedBox(width: 8),
                Expanded(
                  child: TextInput(
                    key: const ValueKey("payment-rate-input"),
                    labelText: "my-rate".tr(),
                    controller: rateController,
                    keyboardType: TextInputType.numberWithOptions(decimal: true),
                    padding: EdgeInsetsDirectional.zero,
                    onChanged: _onRateTyped,
                  ),
                ),
                SizedBox(width: 8),
                TextFont(text: account, fontSize: 16),
              ],
            ),
            SizedBox(height: 12),
          ],
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 4, bottom: 4),
            child: TextFont(
              text: "amount-in-currency".tr(args: [account]),
              fontSize: 13,
              textColor: getColor(context, "textLight"),
            ),
          ),
          TextInput(
            key: const ValueKey("payment-amount-input"),
            labelText: "amount-in-currency".tr(args: [account]),
            controller: amountController,
            keyboardType: TextInputType.numberWithOptions(decimal: true),
            padding: EdgeInsetsDirectional.zero,
            onChanged: _onAmountTyped,
          ),
          SizedBox(height: 12),
          if (picked != null) ...[
            TextFont(
              text: "counts-in-totals-as".tr(args: [
                sign +
                    convertToMoney(allWallets, picked.accountAmount.abs(),
                        currencyKey: widget.accountCurrency, decimals: picked.decimals),
              ]),
              fontSize: 15,
              maxLines: 2,
            ),
            TextFont(
              text: "in-currency-budgets".tr(args: [
                original,
                sign +
                    convertToMoney(allWallets, picked.originalAmount.abs(),
                        currencyKey: picked.originalCurrency, decimals: 2),
              ]),
              fontSize: 14,
              maxLines: 2,
              textColor: getColor(context, "textLight"),
            ),
          ],
          SizedBox(height: 16),
          // Stacked, so long labels and large text sizes fit.
          Button(
            flexibleLayout: true,
            disabled: picked == null,
            label: "set-rate".tr(),
            onTap: () => Navigator.of(context).pop(picked),
          ),
          if (!booked && atDay != null) ...[
            SizedBox(height: 8),
            Button(
              flexibleLayout: true,
              label: "use-rate-of-the-day".tr(),
              color: Theme.of(context).colorScheme.secondaryContainer,
              textColor: Theme.of(context).colorScheme.onSecondaryContainer,
              onTap: () => Navigator.of(context).pop(atDay),
            ),
          ],
        ],
      ),
    );
  }
}

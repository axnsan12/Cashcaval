import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/transferBalancePage.dart' show TransferAccountCard;
import 'package:budget/struct/balanceTransfer.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadMissingRatesOn;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

/// Formats an exchange rate with up to four decimals and no trailing zeros.
String formatTransferRate(double rate) {
  String text = rate.toStringAsFixed(4);
  if (text.contains(".")) {
    text = text.replaceFirst(RegExp(r"0+$"), "");
    text = text.replaceFirst(RegExp(r"\.$"), "");
  }
  return text;
}

/// Asks for what one account of a transfer sends or receives, in its currency. Returns null when the user closes the pad
/// or types nothing.
Future<double?> enterTransferAmount(BuildContext context, TransactionWallet account) async {
  dynamic result = await openBottomSheet(
    context,
    fullSnap: true,
    PopupFramework(
      title: "enter-amount".tr(),
      subtitle: account.name,
      hasPadding: false,
      underTitleSpace: false,
      child: SelectAmount(
        padding: EdgeInsetsDirectional.symmetric(horizontal: 18),
        walletPkForCurrency: account.walletPk,
        selectedWalletPk: account.walletPk,
        setSelectedAmount: (_, __) {},
        popWithAmount: true,
        nextLabel: "set-amount".tr(),
      ),
    ),
  );
  return result is num && result != 0 ? result.abs().toDouble() : null;
}

/// Asks for the rate of one transfer, which is [current] now. Null when the user closes the pad or types nothing.
Future<double?> enterTransferRate(BuildContext context, double? current) async {
  dynamic result = await openBottomSheet(
    context,
    fullSnap: true,
    PopupFramework(
      title: "transfer-exchange-rate".tr(),
      subtitle: current != null
          ? "transfer-rate-this-transfer-only".tr()
          : "transfer-rate-missing".tr(),
      hasPadding: false,
      underTitleSpace: false,
      child: SelectAmount(
        padding: EdgeInsetsDirectional.symmetric(horizontal: 18),
        amountPassed: current != null ? formatTransferRate(current) : "",
        enableCalculator: false,
        convertToMoney: false,
        decimals: 6,
        setSelectedAmount: (_, __) {},
        popWithAmount: true,
        nextLabel: "set-amount".tr(),
      ),
    ),
  );
  return result is num && result > 0 ? result.toDouble() : null;
}

/// The rate between the two accounts of a transfer: "× 5". A tap changes it.
class TransferRateButton extends StatelessWidget {
  const TransferRateButton({required this.rate, required this.onTap, super.key});
  final double? rate;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tappable(
        color: getColor(context, "lightDarkAccent"),
        borderRadius: 8,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 10, vertical: 5),
          child: TextFont(
            text: "× " +
                (rate == null ? "?" : formatTransferRate(rate!).replaceAll(".", getDecimalSeparator())),
            fontSize: 15,
            textColor: getColor(context, "textLight"),
          ),
        ),
      );
}

/// Asks whether the other side of a transfer changes with the one that the user changed. True for Update Both.
Future<bool> askToUpdateBothSides(BuildContext context) async =>
    await openPopup(
      context,
      title: "update-both-transfers-question".tr(),
      description: "update-both-transfers-question-description".tr(),
      icon: appStateSettings["outlinedIcons"] ? Icons.compare_arrows_outlined : Icons.compare_arrows_rounded,
      onCancelLabel: "only-current".tr(),
      onCancel: () => popRoute(context, false),
      onSubmitLabel: "update-both".tr(),
      onSubmit: () => popRoute(context, true),
    ) ==
    true;

/// Opens the two sides of a transfer whose accounts have different currencies, or different amounts in one currency, with
/// only the amounts and their rate to change. In one currency there is no rate, and it asks whether a new amount is for
/// both sides. [amounts] are the ones of now, and [date] is the day whose rate the side that wasn't typed gets. With
/// [suggested], nobody typed [amounts], so the first typed one replaces both. Returns the amounts of [from] and [to],
/// unsigned, or null when the user closes the sheet.
Future<(double, double)?> openTransferAmounts(
  BuildContext context, {
  required TransactionWallet from,
  required TransactionWallet to,
  required TransferAmounts amounts,
  required DateTime date,
  bool suggested = false,
}) async {
  dynamic result = await openBottomSheet(
    context,
    fullSnap: true,
    _TransferAmountsSheet(from: from, to: to, amounts: amounts, date: date, suggested: suggested),
  );
  return result is (double, double) ? result : null;
}

class _TransferAmountsSheet extends StatefulWidget {
  const _TransferAmountsSheet({
    required this.from,
    required this.to,
    required this.amounts,
    required this.date,
    required this.suggested,
  });
  final TransactionWallet from;
  final TransactionWallet to;
  final TransferAmounts amounts;
  final DateTime date;
  final bool suggested;

  @override
  State<_TransferAmountsSheet> createState() => _TransferAmountsSheetState();
}

class _TransferAmountsSheetState extends State<_TransferAmountsSheet> {
  late TransferAmounts typed = widget.amounts;
  late bool suggested = widget.suggested;

  @override
  void initState() {
    super.initState();
    if (typed.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _enter(widget.from, (typed, amount) => typed.withSource(amount));
      });
    }
    _fetchRate();
  }

  // Downloads the rate of the day when it isn't there.
  Future<void> _fetchRate() async {
    if (widget.from.currency case String from when widget.to.currency != null) {
      if (await loadMissingRatesOn(database, widget.date, {from, widget.to.currency!}) && mounted) setState(() {});
    }
  }

  bool get oneCurrency => widget.from.currency == widget.to.currency;
  double? get knownRate => transferRateOn(widget.date, widget.from.currency, widget.to.currency);
  double get sent => typed.sourceAmount(knownRate, widget.from.decimals);
  double get received => typed.destinationAmount(knownRate, widget.to.decimals);

  Future<void> _enter(
      TransactionWallet account, TransferAmounts Function(TransferAmounts typed, double amount) take) async {
    double? amount = await enterTransferAmount(context, account);
    if (amount == null || !mounted) return;
    if (oneCurrency) {
      bool from = account.walletPk == widget.from.walletPk;
      double other = from ? received : sent;
      bool both = amount != other && await askToUpdateBothSides(context);
      if (!mounted) return;
      setState(() => typed = TransferAmounts(
            source: from || both ? amount : sent,
            destination: from && !both ? received : amount,
          ));
      return;
    }
    setState(() {
      typed = take(suggested ? TransferAmounts(typedRate: typed.typedRate) : typed, amount);
      suggested = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    bool ready = sent != 0 && received != 0;
    return PopupFramework(
      title: "transfer".tr(),
      child: Column(
        children: [
          TransferAccountCard(
            key: const ValueKey("transfer-amount-from"),
            wallet: widget.from,
            showBalance: false,
            signedAmount: -sent,
            onAmountTap: () => _enter(widget.from, (typed, amount) => typed.withSource(amount)),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 9, vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Icon(
                  appStateSettings["outlinedIcons"]
                      ? Icons.arrow_downward_outlined
                      : Icons.arrow_downward_rounded,
                  color: getColor(context, "textLight"),
                ),
                if (!oneCurrency) TransferRateButton(
                  key: const ValueKey("transfer-rate"),
                  rate: typed.rate(knownRate),
                  onTap: () async {
                    double? rate = await enterTransferRate(context, typed.rate(knownRate));
                    if (rate != null && mounted) setState(() => typed = typed.withRate(rate));
                  },
                ),
              ],
            ),
          ),
          TransferAccountCard(
            key: const ValueKey("transfer-amount-to"),
            wallet: widget.to,
            showBalance: false,
            signedAmount: received,
            onAmountTap: () => _enter(widget.to, (typed, amount) => typed.withDestination(amount)),
          ),
          SizedBox(height: 15),
          Button(
            key: const ValueKey("transfer-amounts-done"),
            label: "done".tr(),
            expandedLayout: true,
            disabled: !ready,
            onTap: () => popRoute(context, (sent, received)),
          ),
        ],
      ),
    );
  }
}

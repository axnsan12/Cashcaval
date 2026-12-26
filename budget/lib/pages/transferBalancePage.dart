import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/addWalletPage.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/pages/exchangeRatesPage.dart';
import 'package:budget/struct/balanceTransfer.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadMissingRatesOn;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/widgets/bottomButtonBar.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/struct/unusualDate.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/pages/settingsPage.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/viewAllTransactionsButton.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// Pushes the Transfer Balance page and returns true after a transfer is saved.
Future<bool> openTransferBalancePage(
  BuildContext context, {
  TransactionWallet? walletFrom,
  TransactionWallet? initialWalletTo,
  double? initialAmount,
  double? initialRate,
  DateTime? initialDate,
  String? initialTitle,
  String? initialObjectiveLoanPk,
  bool? initialIsNegative,
}) async {
  dynamic result = await pushRoute(
    context,
    TransferBalancePage(
      walletFrom: walletFrom,
      initialWalletTo: initialWalletTo,
      initialAmount: initialAmount,
      initialRate: initialRate,
      initialDate: initialDate,
      initialTitle: initialTitle,
      initialObjectiveLoanPk: initialObjectiveLoanPk,
      initialIsNegative: initialIsNegative,
    ),
  );
  return result == true;
}

/// Moves money between two accounts. The amount is typed in the source
/// account's currency; the destination gets it at the known exchange rate or
/// at a rate entered for this transfer.
class TransferBalancePage extends StatefulWidget {
  const TransferBalancePage({
    this.walletFrom,
    this.initialWalletTo,
    this.initialAmount,
    this.initialRate,
    this.initialDate,
    this.initialTitle,
    this.initialObjectiveLoanPk,
    this.initialIsNegative,
    super.key,
  });
  final TransactionWallet? walletFrom;
  final TransactionWallet? initialWalletTo;
  final double? initialAmount;
  // A rate for this transfer; it applies only between accounts in different
  // currencies.
  final double? initialRate;
  final DateTime? initialDate;
  final String? initialTitle;
  final String? initialObjectiveLoanPk;
  final bool? initialIsNegative;

  @override
  State<TransferBalancePage> createState() => _TransferBalancePageState();
}

class _TransferBalancePageState extends State<TransferBalancePage> {
  late TransactionWallet? source = widget.walletFrom ??
      Provider.of<AllWallets>(context, listen: false)
          .indexedByPk[appStateSettings["selectedWalletPk"]];
  late TransactionWallet? destination = widget.initialWalletTo;
  // What the user typed. A rate entered for this transfer only is dropped when either account changes.
  late TransferAmounts typed = TransferAmounts(
    source: (widget.initialAmount ?? 0) == 0 ? null : widget.initialAmount!.abs(),
    typedRate: widget.initialWalletTo != null &&
            widget.initialWalletTo?.currency != source?.currency
        ? widget.initialRate
        : null,
  );
  late bool sourceReceives = widget.initialIsNegative ?? false;
  late DateTime selectedDate = widget.initialDate ?? DateTime.now();
  late String title = widget.initialTitle ?? "";

  @override
  void initState() {
    super.initState();
    if (typed.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) selectSourceAmount();
      });
    }
    fetchRateOfItsDay();
  }

  // The rate of the transfer's day, or null when none is known.
  double? get knownRate {
    String? from = source?.currency;
    String? to = destination?.currency;
    if (destination == null) return null;
    if (from == null || to == null || from == to) return defaultTransferRate(from, to);
    return accountRateOn(selectedDate, currency: from, accountCurrency: to) ??
        defaultTransferRate(from, to);
  }

  double? get rate => destination == null ? null : typed.rate(knownRate);

  double get sourceAmountAbs => typed.sourceAmount(knownRate, source?.decimals ?? 2);
  double get destinationAmountAbs =>
      typed.destinationAmount(knownRate, destination?.decimals ?? 2);

  // The two amounts of the side that follows the typed one, or null for a side that the user typed.
  TransactionCurrency? currencyOf({required bool ofSource}) =>
      source == null || destination == null
          ? null
          : typed.currencyOf(
              ofSource: ofSource,
              knownRate: knownRate,
              from: source!,
              to: destination!,
              sourceReceives: sourceReceives,
            );

  // Downloads the rate of the transfer's day when it isn't cached.
  Future<void> fetchRateOfItsDay() async {
    String? from = source?.currency;
    String? to = destination?.currency;
    if (from == null || to == null || from == to) return;
    if (await loadMissingRatesOn(database, selectedDate, {from, to}) && mounted) setState(() {});
  }

  Future<void> selectSourceAmount() async {
    await openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "enter-amount".tr(),
        hasPadding: false,
        underTitleSpace: false,
        child: SelectAmount(
          padding: EdgeInsetsDirectional.symmetric(horizontal: 18),
          amountPassed: sourceAmountAbs == 0 ? "" : sourceAmountAbs.toString(),
          allowZero: true,
          enableWalletPicker: true,
          selectedWalletPk: source?.walletPk,
          walletPkForCurrency: source?.walletPk,
          setSelectedWalletPk: (walletPk) {
            setState(() {
              source = Provider.of<AllWallets>(context, listen: false)
                  .indexedByPk[walletPk];
              typed = typed.withoutRate();
            });
            fetchRateOfItsDay();
          },
          setSelectedAmount: (value, _) {
            if (value.abs() == sourceAmountAbs) return;
            setState(() {
              typed = typed.withSource(value.abs());
            });
          },
          onClear: () => popRoute(context),
          next: () => popRoute(context),
          nextLabel: "set-amount".tr(),
        ),
      ),
    );
  }

  Future<void> selectDestinationAmount() async {
    if (destination == null) return;
    dynamic result = await openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "enter-amount".tr(),
        subtitle: destination!.name,
        hasPadding: false,
        underTitleSpace: false,
        child: SelectAmount(
          padding: EdgeInsetsDirectional.symmetric(horizontal: 18),
          walletPkForCurrency: destination!.walletPk,
          selectedWalletPk: destination!.walletPk,
          setSelectedAmount: (_, __) {},
          popWithAmount: true,
          nextLabel: "set-amount".tr(),
        ),
      ),
    );
    if (result is! num || result == 0) return;
    setState(() {
      typed = typed.withDestination(result.abs().toDouble());
    });
  }

  Future<void> selectRate() async {
    double? currentRate = rate;
    bool known = currentRate != null;
    dynamic result = await openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "transfer-exchange-rate".tr(),
        subtitle: known
            ? "transfer-rate-this-transfer-only".tr()
            : "transfer-rate-missing".tr(),
        hasPadding: false,
        underTitleSpace: false,
        child: SelectAmount(
          padding: EdgeInsetsDirectional.symmetric(horizontal: 18),
          amountPassed: known ? formatTransferRate(currentRate) : "",
          enableCalculator: false,
          convertToMoney: false,
          decimals: 6,
          setSelectedAmount: (_, __) {},
          popWithAmount: true,
          nextLabel: "set-amount".tr(),
        ),
      ),
    );
    if (result is! num || result <= 0) return;
    setState(() {
      typed = typed.withRate(result.toDouble());
    });
  }

  Future<void> selectSource() async {
    TransactionWallet? result = await selectWalletPopup(
      context,
      selectedWallet: source,
      allowEditWallet: true,
    );
    if (result == null) return;
    setState(() {
      source = result;
      typed = typed.withoutRate();
    });
    fetchRateOfItsDay();
  }

  Future<void> selectDestination() async {
    TransactionWallet? result = await selectWalletPopup(
      context,
      selectedWallet: destination,
      allowEditWallet: true,
    );
    if (result == null) return;
    setState(() {
      destination = result;
      typed = typed.withoutRate();
    });
    fetchRateOfItsDay();
  }

  void openInfo() {
    openPopup(
      context,
      icon: appStateSettings["outlinedIcons"]
          ? Icons.swap_horiz_outlined
          : Icons.swap_horiz_rounded,
      title: "transfer-balance".tr(),
      description: "transfer-explainer".tr(),
      onExtraLabel: "balance-correction".tr(),
      onExtra: () {
        popRoute(context);
        openBalanceCorrectionCategory(context);
      },
      onSubmitLabel: "ok".tr(),
      onSubmit: () => popRoute(context),
    );
  }

  Future<void> transfer() async {
    if (this.source == null) return;
    if (this.destination == null) {
      await selectDestination();
      return;
    }
    TransactionWallet source = this.source!;
    TransactionWallet destination = this.destination!;
    if (source.walletPk == destination.walletPk) {
      openSnackbar(
        SnackbarMessage(
          icon: appStateSettings["outlinedIcons"]
              ? Icons.warning_outlined
              : Icons.warning_rounded,
          title: "same-accounts".tr(),
          description: "select-2-different-accounts".tr(),
        ),
      );
      return;
    }
    if (typed.isEmpty) {
      await selectSourceAmount();
      return;
    }
    double? currentRate = rate;
    if (currentRate == null) {
      await selectRate();
      return;
    }

    BalanceTransferLegs legs = BalanceTransferLegs(
      sourceAmount: sourceReceives ? sourceAmountAbs : -sourceAmountAbs,
      destinationAmount: sourceReceives ? -destinationAmountAbs : destinationAmountAbs,
    );
    String transferString =
        source.name + (sourceReceives ? " ← " : " → ") + destination.name;
    String trimmedTitle = title.trim();
    String defaultTitle(TransactionWallet wallet, bool sends) =>
        wallet.name + " " + (sends ? "transfer-out" : "transfer-in").tr();
    await saveBalanceTransfer(
      legs: legs,
      source: source,
      destination: destination,
      dateTime: selectedDate,
      note: "transferred-balance".tr() + "\n" + transferString,
      sourceTitle: trimmedTitle != ""
          ? trimmedTitle
          : defaultTitle(source, legs.sourceSends),
      destinationTitle: trimmedTitle != ""
          ? trimmedTitle
          : defaultTitle(destination, !legs.sourceSends),
      objectiveLoanPk: widget.initialObjectiveLoanPk,
      sourceCurrency: currencyOf(ofSource: true),
      destinationCurrency: currencyOf(ofSource: false),
    );
    openSnackbar(
      SnackbarMessage(
        title: "transferred-balance".tr(),
        description: transferString,
        icon: appStateSettings["outlinedIcons"]
            ? Icons.compare_arrows_outlined
            : Icons.compare_arrows_rounded,
      ),
    );
    savingHapticFeedback();
    popRoute(context, true);
  }

  @override
  Widget build(BuildContext context) {
    double? currentRate = rate;
    bool readyToTransfer = destination != null;
    return PageFramework(
      title: "transfer-balance".tr(),
      dragDownToDismiss: true,
      resizeToAvoidBottomInset: true,
      actions: [
        IconButton(
          padding: EdgeInsetsDirectional.all(15),
          tooltip: "info".tr(),
          onPressed: openInfo,
          icon: Icon(appStateSettings["outlinedIcons"]
              ? Icons.info_outlined
              : Icons.info_outline_rounded),
        ),
      ],
      staticOverlay: Align(
        alignment: AlignmentDirectional.bottomCenter,
        child: BottomButtonBar(
          main: BottomButton(
            color: readyToTransfer
                ? null
                : Theme.of(context).colorScheme.tertiaryContainer,
            textColor: readyToTransfer
                ? null
                : Theme.of(context).colorScheme.onTertiaryContainer,
            label: readyToTransfer
                ? "transfer-amount".tr()
                : "select-account".tr(),
            onTap: transfer,
          ),
        ),
      ),
      listWidgets: [
        SizedBox(height: 5),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 13),
          child: source == null
              ? SizedBox.shrink()
              : TransferAccountCard(
                  wallet: source!,
                  signedAmount: sourceReceives ? sourceAmountAbs : -sourceAmountAbs,
                  estimated: currencyOf(ofSource: true) != null,
                  onTap: selectSource,
                  onAmountTap: selectSourceAmount,
                  onClear: typed.isEmpty
                      ? null
                      : () {
                          setState(() {
                            typed = const TransferAmounts();
                          });
                        },
                ),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 13, vertical: 6),
          child: Row(
            children: [
              Tappable(
                color: getColor(context, "lightDarkAccentHeavyLight"),
                borderRadius: 100,
                onTap: () {
                  setState(() {
                    sourceReceives = !sourceReceives;
                  });
                },
                child: Padding(
                  padding: const EdgeInsetsDirectional.all(9),
                  child: AnimatedRotation(
                    duration: Duration(milliseconds: 600),
                    turns: sourceReceives ? 0.5 : 0,
                    curve: Curves.easeInOutCubicEmphasized,
                    child: Icon(
                      appStateSettings["outlinedIcons"]
                          ? Icons.arrow_downward_outlined
                          : Icons.arrow_downward_rounded,
                    ),
                  ),
                ),
              ),
              Spacer(),
              AnimatedSizeSwitcher(
                child: destination == null
                    ? SizedBox.shrink()
                    : Tappable(
                        key: ValueKey(1),
                        color: getColor(context, "lightDarkAccent"),
                        borderRadius: 8,
                        onTap: selectRate,
                        child: Padding(
                          padding: const EdgeInsetsDirectional.symmetric(
                              horizontal: 10, vertical: 5),
                          child: TextFont(
                            text: "× " +
                                (currentRate == null
                                    ? "?"
                                    : formatTransferRate(currentRate)
                                        .replaceAll(".", getDecimalSeparator())),
                            fontSize: 15,
                            textColor: getColor(context, "textLight"),
                          ),
                        ),
                      ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 13),
          child: AnimatedSizeSwitcher(
            child: destination == null
                ? Tappable(
                    key: ValueKey("empty"),
                    color: Colors.transparent,
                    borderRadius: 12,
                    onTap: selectDestination,
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsetsDirectional.symmetric(
                          horizontal: 15, vertical: 14),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          width: 1.5,
                          color: getColor(context, "lightDarkAccentHeavy"),
                        ),
                      ),
                      child: TextFont(
                        text: "select-account".tr(),
                        fontSize: 16,
                        textColor: getColor(context, "textLight"),
                      ),
                    ),
                  )
                : TransferAccountCard(
                    key: ValueKey(destination!.walletPk),
                    wallet: destination!,
                    signedAmount: sourceReceives
                        ? -destinationAmountAbs
                        : destinationAmountAbs,
                    estimated: currencyOf(ofSource: false) != null,
                    onTap: selectDestination,
                    onAmountTap: selectDestinationAmount,
                  ),
          ),
        ),
        SizedBox(height: 10),
        HorizontalBreak(padding: EdgeInsetsDirectional.symmetric(vertical: 10)),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 10),
          child: DateButton(
            standsOut: (date) => unusualDate(date) != null,
            internalPadding:
                EdgeInsetsDirectional.only(start: 12, bottom: 6, top: 6, end: 8),
            initialSelectedDate: selectedDate,
            initialSelectedTime: TimeOfDay(
                hour: selectedDate.hour, minute: selectedDate.minute),
            setSelectedDate: (date) {
              setState(() {
                selectedDate = date.copyWith(
                    hour: selectedDate.hour, minute: selectedDate.minute);
              });
              fetchRateOfItsDay();
            },
            setSelectedTime: (time) {
              selectedDate =
                  selectedDate.copyWith(hour: time.hour, minute: time.minute);
            },
          ),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 13, vertical: 10),
          child: TextInput(
            icon: appStateSettings["outlinedIcons"]
                ? Icons.title_outlined
                : Icons.title_rounded,
            initialValue: title,
            onChanged: (text) {
              title = text;
            },
            labelText: "transfer-balance".tr(),
            padding: EdgeInsetsDirectional.zero,
          ),
        ),
        Center(
          child: LowKeyButton(
            text: "exchange-rates".tr(),
            onTap: () {
              pushRoute(context, ExchangeRatesPage());
            },
          ),
        ),
        SizedBox(height: 90),
      ],
    );
  }
}

/// Formats an exchange rate with up to four decimals and no trailing zeros.
String formatTransferRate(double rate) {
  String text = rate.toStringAsFixed(4);
  if (text.contains(".")) {
    text = text.replaceFirst(RegExp(r"0+$"), "");
    text = text.replaceFirst(RegExp(r"\.$"), "");
  }
  return text;
}

/// Shows one account of a transfer: its name and currency, its total before
/// and after the transfer, and the amount it sends or receives.
class TransferAccountCard extends StatelessWidget {
  const TransferAccountCard({
    required this.wallet,
    required this.signedAmount,
    required this.onTap,
    required this.onAmountTap,
    this.estimated = false,
    this.onClear,
    super.key,
  });
  final TransactionWallet wallet;
  // The amount this account gets: negative when it sends.
  final double signedAmount;
  // Whether the amount follows the other side at a rate, so the bank's amount can replace it.
  final bool estimated;
  final VoidCallback onTap;
  final VoidCallback onAmountTap;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    AllWallets allWallets = Provider.of<AllWallets>(context);
    Color accountColor = HexColor(wallet.colour,
        defaultColor: Theme.of(context).colorScheme.primary);
    String money(double value) => convertToMoney(
          allWallets,
          value,
          currencyKey: wallet.currency,
          decimals: wallet.decimals,
        );
    bool sends = signedAmount < 0;
    bool isZero = signedAmount == 0;
    Color amountColor = isZero
        ? getColor(context, "black")
        : sends
            ? getColor(context, "expenseAmount")
            : getColor(context, "incomeAmount");
    return Tappable(
      color: getColor(context, "lightDarkAccentHeavyLight"),
      borderRadius: 12,
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: accountColor.withOpacity(0.7), width: 2),
        ),
        padding:
            const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 11),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextFont(
              text: wallet.name +
                  " • " +
                  (wallet.currency ?? "").toUpperCase(),
              fontSize: 16,
              maxLines: 1,
            ),
            SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: StreamBuilder<double?>(
                    stream:
                        database.watchTotalOfWalletNoConversion(wallet.walletPk),
                    builder: (context, snapshot) {
                      double total = snapshot.data ?? 0;
                      if (isZero) {
                        return TextFont(
                          text: money(total),
                          fontSize: 13,
                          textColor: getColor(context, "textLight"),
                        );
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TextFont(
                            text: money(total) +
                                (sends ? " − " : " + ") +
                                money(signedAmount.abs()),
                            fontSize: 13,
                            maxLines: 1,
                            textColor: getColor(context, "textLight"),
                          ),
                          TextFont(
                            text: "= " + money(total + signedAmount),
                            fontSize: 13,
                            maxLines: 1,
                            fontWeight: FontWeight.bold,
                            textColor: getColor(context, "textLight"),
                          ),
                        ],
                      );
                    },
                  ),
                ),
                AnimatedSizeSwitcher(
                  child: onClear == null
                      ? SizedBox.shrink()
                      : Padding(
                          key: ValueKey(1),
                          padding: const EdgeInsetsDirectional.only(end: 7),
                          child: Tappable(
                            color: getColor(context, "lightDarkAccent"),
                            borderRadius: 100,
                            onTap: onClear,
                            child: Padding(
                              padding: const EdgeInsetsDirectional.all(7),
                              child: Icon(
                                Icons.close_rounded,
                                size: 18,
                                color: getColor(context, "textLight"),
                              ),
                            ),
                          ),
                        ),
                ),
                Tappable(
                  color: getColor(context, "lightDarkAccent"),
                  borderRadius: 10,
                  onTap: onAmountTap,
                  child: Padding(
                    padding: const EdgeInsetsDirectional.symmetric(
                        horizontal: 9, vertical: 4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!isZero)
                          Icon(
                            sends
                                ? Icons.arrow_drop_down_rounded
                                : Icons.arrow_drop_up_rounded,
                            color: amountColor,
                            applyTextScaling: true,
                          ),
                        TextFont(
                          text: (estimated && !isZero ? "≈ " : "") + money(signedAmount.abs()),
                          fontSize: 24,
                          fontWeight: FontWeight.bold,
                          textColor: amountColor,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

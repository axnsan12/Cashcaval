import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/addWalletPage.dart';
import 'package:budget/pages/settingsPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/unusualDate.dart';
import 'package:budget/widgets/bottomButtonBar.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/incomeAmountArrow.dart';
import 'package:budget/widgets/util/savesOnce.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// Pushes the Correct Balance page for [wallet].
Future<void> openCorrectBalancePage(
    BuildContext context, TransactionWallet wallet) async {
  await pushRoute(context, CorrectBalancePage(wallet: wallet));
}

/// Sets an account's total to an entered amount by adding one Balance
/// Correction transaction for the difference.
class CorrectBalancePage extends StatefulWidget {
  const CorrectBalancePage({
    required this.wallet,
    this.initialNewTotal,
    this.initialDate,
    this.initialTitle,
    super.key,
  });
  final TransactionWallet wallet;
  // A new total to start with, from an app link. The page then opens without
  // the Enter Amount sheet.
  final double? initialNewTotal;
  final DateTime? initialDate;
  final String? initialTitle;

  @override
  State<CorrectBalancePage> createState() => _CorrectBalancePageState();
}

class _CorrectBalancePageState extends State<CorrectBalancePage>
    with SavesOnce {
  // The new total; null until the user enters one.
  late double? newTotal = widget.initialNewTotal;
  late bool isNegative = (widget.initialNewTotal ?? 0) < 0;
  late DateTime selectedDate = widget.initialDate ?? DateTime.now();
  late String title = widget.initialTitle ?? "";
  double currentTotal = 0;

  @override
  void initState() {
    super.initState();
    Future.delayed(Duration.zero, () async {
      currentTotal = await database
              .watchTotalOfWalletNoConversion(widget.wallet.walletPk)
              .first ??
          0;
      if (!mounted) return;
      if (newTotal == null) {
        selectNewTotal();
      } else {
        setState(() {});
      }
    });
  }

  Future<void> selectNewTotal() async {
    double? total = newTotal;
    await openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "enter-amount".tr(),
        subtitle: "new-total-description".tr(),
        hasPadding: false,
        underTitleSpace: false,
        child: SelectAmount(
          padding: EdgeInsetsDirectional.symmetric(horizontal: 18),
          extraWidgetAboveNumbers: SettingsContainerSwitch(
            title: "negative-amount".tr(),
            onSwitched: (value) {
              isNegative = value;
              if (total != null) {
                total = value ? -total!.abs() : total!.abs();
                setState(() {
                  newTotal = total;
                });
              }
            },
            enableBorderRadius: true,
            initialValue: newTotal != null ? newTotal! < 0 : currentTotal < 0,
            syncWithInitialValue: false,
            runOnSwitchedInitially: true,
            icon: appStateSettings["outlinedIcons"]
                ? Icons.exposure_outlined
                : Icons.exposure_rounded,
          ),
          walletPkForCurrency: widget.wallet.walletPk,
          amountPassed: newTotal == null ? "" : newTotal!.abs().toString(),
          allowZero: true,
          setSelectedAmount: (amount, _) {
            total = isNegative ? -amount.abs() : amount.abs();
            setState(() {
              newTotal = total;
            });
          },
          next: () => popRoute(context),
          nextLabel: "set-amount".tr(),
        ),
      ),
    );
  }

  void openInfo() {
    openPopup(
      context,
      icon: appStateSettings["outlinedIcons"]
          ? Icons.library_add_outlined
          : Icons.library_add_rounded,
      title: "correct-balance".tr(),
      description: "correct-balance-explainer".tr(),
      onExtraLabel: "balance-correction".tr(),
      onExtra: () {
        popRoute(context);
        openBalanceCorrectionCategory(context);
      },
      onSubmitLabel: "ok".tr(),
      onSubmit: () => popRoute(context),
    );
  }

  Future<void> save(double total) async {
    if (newTotal == null) {
      await selectNewTotal();
      return;
    }
    await saveOnce(() async {
      await correctWalletBalance(
        context,
        newTotal! - total,
        newTotal!,
        widget.wallet,
        selectedDate,
        title.trim(),
      );
      savingHapticFeedback();
      if (mounted) popPage(context);
    });
  }

  @override
  Widget build(BuildContext context) =>
      withoutTapsWhileSaving(buildPage(context));

  Widget buildPage(BuildContext context) {
    AllWallets allWallets = Provider.of<AllWallets>(context);
    String money(double value) => convertToMoney(
          allWallets,
          value,
          currencyKey: widget.wallet.currency,
          decimals: widget.wallet.decimals,
        );
    Color accountColor = HexColor(widget.wallet.colour,
        defaultColor: Theme.of(context).colorScheme.primary);
    return StreamBuilder<double?>(
      stream: database.watchTotalOfWalletNoConversion(widget.wallet.walletPk),
      builder: (context, snapshot) {
        double total = snapshot.data ?? currentTotal;
        double? difference = newTotal == null ? null : newTotal! - total;
        return PageFramework(
          title: "correct-balance".tr(),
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
                label: newTotal == null
                    ? "enter-amount".tr()
                    : "update-total-balance".tr(),
                color: newTotal == null
                    ? Theme.of(context).colorScheme.tertiaryContainer
                    : null,
                textColor: newTotal == null
                    ? Theme.of(context).colorScheme.onTertiaryContainer
                    : null,
                onTap: () => save(total),
              ),
            ),
          ),
          listWidgets: [
            SizedBox(height: 5),
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 13),
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: accountColor.withOpacity(0.7), width: 2),
                  color: getColor(context, "lightDarkAccentHeavyLight"),
                ),
                padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: 13, vertical: 11),
                child: IntrinsicHeight(
                  child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          TextFont(
                            text: widget.wallet.name,
                            fontSize: 16,
                            maxLines: 2,
                          ),
                          if (difference != null)
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: AmountWithColorAndArrow(
                                showIncomeArrow: true,
                                totalSpent: difference,
                                fontSize: 14,
                                iconSize: 18,
                                iconWidth: 12,
                                currencyKey: widget.wallet.currency,
                                decimals: widget.wallet.decimals,
                              ),
                            ),
                        ],
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        // In line with the amount in the box below.
                        Padding(
                          padding: const EdgeInsetsDirectional.only(end: 9),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              TextFont(
                                text: money(total),
                                fontSize: 24,
                                fontWeight: FontWeight.bold,
                                textColor: getColor(context, "textLight"),
                              ),
                              Icon(
                                appStateSettings["outlinedIcons"]
                                    ? Icons.arrow_downward_outlined
                                    : Icons.arrow_downward_rounded,
                                color: getColor(context, "textLight"),
                              ),
                            ],
                          ),
                        ),
                        SizedBox(height: 3),
                        Tappable(
                          color: getColor(context, "lightDarkAccent"),
                          borderRadius: 10,
                          onTap: selectNewTotal,
                          child: Padding(
                            padding: const EdgeInsetsDirectional.symmetric(
                                horizontal: 9, vertical: 4),
                            child: TextFont(
                              text: convertToMoney(
                                walletsForField(context, newTotal),
                                newTotal ?? 0,
                                currencyKey: widget.wallet.currency,
                                decimals: widget.wallet.decimals,
                              ),
                              fontSize: 24,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  ),
                ),
              ),
            ),
            SizedBox(height: 10),
            HorizontalBreak(
                padding: EdgeInsetsDirectional.symmetric(vertical: 10)),
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 10),
              child: DateButton(
                standsOut: (date) => unusualDate(date) != null,
                internalPadding: EdgeInsetsDirectional.only(
                    start: 12, bottom: 6, top: 6, end: 8),
                initialSelectedDate: selectedDate,
                initialSelectedTime: TimeOfDay(
                    hour: selectedDate.hour, minute: selectedDate.minute),
                setSelectedDate: (date) {
                  selectedDate = date.copyWith(
                      hour: selectedDate.hour, minute: selectedDate.minute);
                },
                setSelectedTime: (time) {
                  selectedDate = selectedDate.copyWith(
                      hour: time.hour, minute: time.minute);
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
                labelText: "correct-balance".tr(),
                padding: EdgeInsetsDirectional.zero,
              ),
            ),
            SizedBox(height: 90),
          ],
        );
      },
    );
  }
}

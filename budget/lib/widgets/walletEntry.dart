import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addWalletPage.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalLinkIcon;
import 'package:budget/pages/homePage/homePageWalletSwitcher.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/struct/exchangeRateUpdates.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/styleSettings.dart';
import 'package:budget/widgets/accountCard.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/balanceCheckCard.dart' show BalanceMismatchMark, BalanceWarningIcon;
import 'package:budget/widgets/fadeIn.dart';
import 'package:budget/widgets/nameAmountRow.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openContainerNavigation.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/incomeAmountArrow.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:budget/pages/walletDetailsPage.dart';
import 'package:budget/colors.dart';
import 'package:provider/provider.dart';
import 'package:budget/widgets/countNumber.dart';

// How long an account waits for a second tap before a tap counts as a single one.
const Duration accountDoubleTapWindow = Duration(milliseconds: 280);

// Tells a tap on an account from a double tap. A single tap runs `single` once no second tap on
// the same account follows within accountDoubleTapWindow; a second tap in that time runs `double`
// instead, so the account's details don't open on the way to making it the primary account.
class AccountTaps {
  static final Map<String, Timer> _pending = {};

  static void tap(
    String key, {
    required VoidCallback single,
    required VoidCallback double,
  }) {
    Timer? pending = _pending.remove(key);
    if (pending != null && pending.isActive) {
      pending.cancel();
      HapticFeedback.selectionClick();
      double();
      return;
    }
    _pending[key] = Timer(accountDoubleTapWindow, () {
      _pending.remove(key);
      single();
    });
  }
}

class WalletEntry extends StatelessWidget {
  const WalletEntry(
      {super.key,
      required this.walletWithDetails,
      required this.selected,
      this.linked = false});
  final WalletWithDetails walletWithDetails;
  final bool selected;
  // Whether an external account is linked to the account. The card then has a chain in its bottom corner.
  final bool linked;

  @override
  Widget build(BuildContext context) {
    return AccountCard(
      name: walletWithDetails.wallet.name,
      color: HexColor(walletWithDetails.wallet.colour,
          defaultColor: Theme.of(context).colorScheme.primary),
      bottomIcon: linked ? externalLinkIcon() : null,
      selected: selected,
      amount: BalanceMismatchMark(
        walletPk: walletWithDetails.wallet.walletPk,
        builder: (context, mark) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: AmountAccount(
                walletWithDetails: walletWithDetails,
                textAlign: TextAlign.start,
                fontSize: 17,
              ),
            ),
            if (mark != null)
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 4),
                child: mark,
              ),
          ],
        ),
      ),
      line: walletWithDetails.numberTransactions.toString() +
          " " +
          (walletWithDetails.numberTransactions == 1
              ? "transaction".tr().toLowerCase()
              : "transactions".tr().toLowerCase()),
      openPage: WatchedWalletDetailsPage(
          walletPk: walletWithDetails.wallet.walletPk),
      onTap: (openContainer) => AccountTaps.tap(
        walletWithDetails.wallet.walletPk,
        single: openContainer,
        double: () => setPrimaryWallet(walletWithDetails.wallet.walletPk,
            allWallets: Provider.of<AllWallets>(context, listen: false)),
      ),
      onLongPress: () {
        pushRoute(
          context,
          AddWalletPage(
            wallet: walletWithDetails.wallet,
            routesToPopAfterDelete: RoutesToPopAfterDelete.All,
          ),
        );
      },
    );
  }
}

class WalletEntryRow extends StatelessWidget {
  const WalletEntryRow({
    super.key,
    required this.walletWithDetails,
    required this.selected,
    this.isCurrencyRow = false,
    this.percent,
    this.colorGroupWalletPks,
  });
  final WalletWithDetails walletWithDetails;
  final bool selected;
  final bool isCurrencyRow;
  final double? percent;
  // Set for a row that stands for the accounts of one colour (Group by Color). The row then shows
  // walletWithDetails as given and opens the details of these accounts.
  final List<String>? colorGroupWalletPks;

  static const double _dotSize = 20;
  // Where the name starts, after the dot, and the space between the name and the amount.
  static const double _nameStart = _dotSize + 10;
  static const double _nameEnd = 17;
  // The space between the warning mark and the amount.
  static const double _markEnd = 5;

  String get nameText => isCurrencyRow
      ? (walletWithDetails.wallet.currency ?? "").toString().allCaps
      : walletWithDetails.wallet.name;

  // The share of the total, after the name.
  String get percentText =>
      "  " + "(" + convertToPercent(percent ?? 0, useLessThanZero: true) + ")";

  double nameWidth(BuildContext context) =>
      textFontWidth(context, nameText, 18, fontWeight: FontWeight.bold) +
      (percent == null ? 0 : textFontWidth(context, percentText, 15));

  // Builds the dot in the account's color, filled for the selected account.
  Widget buildDot(BuildContext context) {
    Color color = HexColor(
      walletWithDetails.wallet.colour,
      defaultColor: Theme.of(context).colorScheme.primary,
    ).withOpacity(0.7);
    Widget dot = Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadiusDirectional.circular(100),
        color: selected ? color : null,
        border: selected ? null : Border.all(width: 2, color: color),
      ),
      width: _dotSize,
      height: _dotSize,
    );
    return ScaledAnimatedSwitcher(
      keyToWatch: selected.toString(),
      child: selected ? dot : Transform.scale(scale: 0.9, child: dot),
    );
  }

  // Builds the row's content, with the warning mark of a wrong balance before the amount.
  Widget buildNameAndAmount(BuildContext context, Widget? mark) {
    AmountAccount amount = AmountAccount(
      walletWithDetails: walletWithDetails,
      textAlign: TextAlign.end,
      fontSize: 18,
    );
    return NameAmountRow(
      nameWidth: nameWidth(context),
      nameFontSize: 18,
      nameInset: _nameStart + _nameEnd,
      name: Row(
        children: [
          buildDot(context),
          Flexible(
            child: Padding(
              padding: const EdgeInsetsDirectional.only(
                start: _nameStart - _dotSize,
                end: _nameEnd,
              ),
              child: TextFont(
                textAlign: TextAlign.start,
                text: "",
                maxLines: 1,
                richTextSpan: [
                  TextSpan(
                    text: nameText,
                    style: TextStyle(
                      fontSize: 18,
                      color: getColor(context, "black"),
                      fontFamily: textFontFamily(),
                      fontFamilyFallback: ['Inter'],
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  if (percent != null)
                    TextSpan(
                      text: percentText,
                      style: TextStyle(
                        fontSize: 15,
                        color: getColor(context, "textLight"),
                        fontFamily: textFontFamily(),
                        fontFamilyFallback: ['Inter'],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
      amountWidth: amount.finalWidth(context) +
          (mark == null
              ? 0
              : BalanceWarningIcon.widthOf(context, 18) + _markEnd),
      amount: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (mark != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: _markEnd),
              child: mark,
            ),
          amount,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    bool isSummaryRow = isCurrencyRow || colorGroupWalletPks != null;
    return OpenContainerNavigation(
      borderRadius: 0,
      openPage: colorGroupWalletPks != null
          ? WalletDetailsPage(
              wallet: null,
              initialSearchFilters:
                  SearchFilters(walletPks: colorGroupWalletPks!),
            )
          : isCurrencyRow
              ? WalletDetailsPage(
                  wallet: null,
                  initialSearchFilters: SearchFilters(
                    walletPks: Provider.of<AllWallets>(context)
                        .list
                        .where((wallet) =>
                            wallet.currency ==
                            walletWithDetails.wallet.currency)
                        .map((e) => e.walletPk)
                        .toList(),
                  ),
                )
              : WatchedWalletDetailsPage(
                  walletPk: walletWithDetails.wallet.walletPk),
      closedColor: getColor(context, "lightDarkAccentHeavyLight"),
      button: (openContainer) {
        return Tappable(
          color: Colors.transparent,
          borderRadius: 0,
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 18, vertical: 8),
            child: isSummaryRow
                ? buildNameAndAmount(context, null)
                : BalanceMismatchMark(
                    walletPk: walletWithDetails.wallet.walletPk,
                    fontSize: 18,
                    builder: buildNameAndAmount,
                  ),
          ),
          onTap: () {
            if (isSummaryRow) {
              openContainer();
              return;
            }
            AccountTaps.tap(
              walletWithDetails.wallet.walletPk,
              single: openContainer,
              double: () => setPrimaryWallet(walletWithDetails.wallet.walletPk,
                  allWallets: Provider.of<AllWallets>(context, listen: false)),
            );
          },
          onLongPress: () async {
            if (isSummaryRow) {
              await openBottomSheet(
                context,
                EditHomePagePinnedWalletsPopup(
                  homePageWidgetDisplay: HomePageWidgetDisplay.WalletList,
                  showCyclePicker: true,
                ),
                useCustomController: true,
              );
              homePageStateKey.currentState?.refreshState();
            } else {
              pushRoute(
                context,
                AddWalletPage(
                  wallet: walletWithDetails.wallet,
                  routesToPopAfterDelete: RoutesToPopAfterDelete.All,
                ),
              );
            }
          },
        );
      },
    );
  }
}

class AmountAccount extends StatelessWidget {
  const AmountAccount({
    required this.walletWithDetails,
    required this.textAlign,
    required this.fontSize,
    super.key,
  });

  final WalletWithDetails walletWithDetails;
  final TextAlign textAlign;
  final double fontSize;

  static const double _arrowWidth = 14;

  // The total as the account's decimals round it.
  double? get _roundedTotal => double.tryParse(
      absoluteZero(walletWithDetails.totalSpent ?? 0)
          .toStringAsFixed(walletWithDetails.wallet.decimals));

  double get _finalTotal => colorfulTotals()
      ? (walletWithDetails.totalSpent ?? 0).abs()
      : (absoluteZero(walletWithDetails.totalSpent ?? 0));

  String _textOf(BuildContext context, double number) => convertToMoney(
        Provider.of<AllWallets>(context),
        number,
        finalNumber: _finalTotal,
        currencyKey: walletWithDetails.wallet.currency,
        decimals: walletWithDetails.wallet.decimals,
      );

  // Returns the width of the arrow and the amount once the amount has counted up.
  double finalWidth(BuildContext context) {
    bool hasArrow = colorfulTotals() && _roundedTotal != 0;
    return textFontWidth(context, _textOf(context, _finalTotal), fontSize,
            fontWeight: FontWeight.bold) +
        (hasArrow ? MediaQuery.textScalerOf(context).scale(_arrowWidth) : 0);
  }

  @override
  Widget build(BuildContext context) {
    double? roundedWalletWithTotal = _roundedTotal;
    Color textColor =
        colorfulTotals()
            ? roundedWalletWithTotal == 0
                ? getColor(context, "black")
                : (walletWithDetails.totalSpent ?? 0) > 0
                    ? getColor(context, "incomeAmount")
                    : getColor(context, "expenseAmount")
            : getColor(context, "black");
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (colorfulTotals())
          AnimatedSizeSwitcher(
            child: roundedWalletWithTotal == 0
                ? Container(
                    key: ValueKey(1),
                  )
                : IncomeOutcomeArrow(
                    key: ValueKey(2),
                    isIncome: (walletWithDetails.totalSpent ?? 0) > 0,
                    iconSize: 24,
                    width: _arrowWidth,
                    height: 10,
                  ),
          ),
        CountNumber(
          lazyFirstRender: false,
          count: _finalTotal,
          duration: Duration(milliseconds: 1000),
          decimals: walletWithDetails.wallet.decimals,
          initialCount: 0,
          textBuilder: (number) {
            return TextFont(
              textAlign: textAlign,
              text: _textOf(context, number),
              textColor: textColor,
              fontSize: fontSize,
              fontWeight: FontWeight.bold,
            );
          },
        ),
      ],
    );
  }
}

// set selectedWallet, update selectedWallet
Future<bool> setPrimaryWallet(String walletPk, {AllWallets? allWallets}) async {
  if (allWallets != null &&
      allWallets.indexedByPk[appStateSettings["selectedWalletPk"]]?.currency !=
          null &&
      allWallets.indexedByPk[walletPk]?.currency != null &&
      allWallets.indexedByPk[appStateSettings["selectedWalletPk"]]?.currency ==
          allWallets.indexedByPk[walletPk]?.currency &&
      allWallets.indexedByPk[appStateSettings["selectedWalletPk"]]?.decimals !=
          null &&
      allWallets.indexedByPk[walletPk]?.decimals != null &&
      allWallets.indexedByPk[appStateSettings["selectedWalletPk"]]?.decimals ==
          allWallets.indexedByPk[walletPk]?.decimals) {
    // The currency has not changed, we do not need to refresh the global state!
    await updateSettings("selectedWalletPk", walletPk,
        updateGlobalState: false);
  } else {
    // The currency has changed, or we do not have access to allWallets, so we need to refresh the global state
    await updateSettings("selectedWalletPk", walletPk, updateGlobalState: true);
  }
  selectedWalletPkController.add(SelectedWalletPk(selectedWalletPk: walletPk));
  // Another primary currency can need the rates of more days.
  exchangeRateUpdates.checkSoon();
  return true;
}

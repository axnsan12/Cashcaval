import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/upcomingOverdueTransactionsPage.dart';
import 'package:budget/struct/balanceTransfer.dart' show defaultTransferRate;
import 'package:budget/widgets/openContainerNavigation.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:budget/widgets/countNumber.dart';
import 'package:provider/provider.dart';

// If you just added an upcoming transaction and mark it as paid, it will not show up here
// This is because the query transactionsAmountStream needs to be updated to have the new DateTime.now(),
// as it won't catch the new transaction amount!

class TransactionsAmountBox extends StatelessWidget {
  const TransactionsAmountBox({
    this.openPage,
    this.onLongPress,
    required this.label,
    required this.totalWithCountStream,
    this.totalWithCountStream2,
    required this.textColor,
    this.absolute = true,
    this.invertSign = false,
    this.getTextColor,
    this.currencyKey,
    this.decimals,
    this.convertTo,
    this.addCurrencyName,
    this.corner,
    super.key,
  });
  final Widget? openPage;
  final Function? onLongPress;
  final String label;
  final Stream<TotalWithCount?> totalWithCountStream;
  final Stream<TotalWithCount?>? totalWithCountStream2;
  final Color textColor;
  final bool absolute;
  final bool invertSign;
  // The currency of the total. Null is the primary currency.
  final String? currencyKey;
  // The decimals of the total. Null follows the selected account.
  final int? decimals;
  // Adds a smaller line below the total with its value in this currency at today's rate. The line is missing
  // when the total is in that currency already, or when no rate is known.
  final String? convertTo;
  // Whether the amount shows both the symbol and the code of its currency. By default it does so when it
  // has a currencyKey.
  final bool? addCurrencyName;
  // A small button in the top end corner of the box. The label and the amount stay centered in the box.
  final Widget? corner;
  final Function(double)? getTextColor;

  @override
  Widget build(BuildContext context) {
    double? conversionRate =
        currencyKey == null || convertTo == null || convertTo == currencyKey
            ? null
            : defaultTransferRate(currencyKey, convertTo);
    return Container(
      decoration:
          BoxDecoration(boxShadow: boxShadowCheck(boxShadowGeneral(context))),
      child: OpenContainerNavigation(
        closedColor: getColor(context, "lightDarkAccentHeavyLight"),
        openPage: openPage ?? SizedBox.shrink(),
        borderRadius: 15,
        button: (openContainer) {
          return Tappable(
            color: getColor(context, "lightDarkAccentHeavyLight"),
            onTap: () {
              if (openPage != null) openContainer();
            },
            onLongPress: () {
              if (onLongPress != null) onLongPress!();
            },
            child: _WithCorner(
              corner: corner,
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: 15, vertical: 17),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextFont(
                      textAlign: TextAlign.center,
                      maxLines: 3,
                      text: label,
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                    SizedBox(height: 6),
                    DoubleTotalWithCountStreamBuilder(
                      totalWithCountStream: totalWithCountStream,
                      totalWithCountStream2: totalWithCountStream2,
                      builder: (context, snapshot) {
                        double totalSpent = snapshot.data?.total ?? 0;
                        int totalCount = snapshot.data?.count ?? 0;
                        double finalAmount = snapshot.hasData == false ||
                                snapshot.data == null
                            ? 0
                            : absolute == true
                                ? (totalSpent).abs()
                                : totalSpent * (invertSign == true ? -1 : 1);
                        return Column(
                          children: [
                            CountNumber(
                              count: finalAmount,
                              duration: Duration(milliseconds: 1000),
                              decimals: decimals,
                              initialCount: (0),
                              textBuilder: (number) {
                                Color amountColor = getTextColor != null
                                    ? getTextColor!(totalSpent)
                                    : textColor;
                                Widget total = TextFont(
                                  text: convertToMoney(
                                      Provider.of<AllWallets>(context), number,
                                      currencyKey: currencyKey,
                                      decimals: decimals,
                                      addCurrencyName:
                                          addCurrencyName ?? currencyKey != null,
                                      finalNumber: finalAmount),
                                  textColor: amountColor,
                                  fontWeight: FontWeight.bold,
                                  textAlign: TextAlign.center,
                                  autoSizeText: true,
                                  fontSize: 21,
                                  maxFontSize: 21,
                                  minFontSize: 10,
                                  maxLines: 1,
                                );
                                if (conversionRate == null) return total;
                                return Column(
                                  children: [
                                    total,
                                    SizedBox(height: 2),
                                    TextFont(
                                      text: convertToMoney(
                                          Provider.of<AllWallets>(context),
                                          number * conversionRate,
                                          currencyKey: convertTo,
                                          finalNumber:
                                              finalAmount * conversionRate),
                                      textColor: amountColor,
                                      textAlign: TextAlign.center,
                                      autoSizeText: true,
                                      fontSize: 15,
                                      maxFontSize: 15,
                                      minFontSize: 10,
                                      maxLines: 1,
                                    ),
                                  ],
                                );
                              },
                            ),
                            SizedBox(height: 6),
                            TextFont(
                              maxLines: 2,
                              text: totalCount.toString() +
                                  " " +
                                  (totalCount == 1
                                      ? "transaction".tr().toLowerCase()
                                      : "transactions".tr().toLowerCase()),
                              fontSize: 13,
                              textAlign: TextAlign.center,
                              textColor: getColor(context, "textLight"),
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

// Draws `corner` over the top end corner of `child`, which keeps its size and place.
class _WithCorner extends StatelessWidget {
  const _WithCorner({required this.corner, required this.child});
  final Widget? corner;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (corner == null) return child;
    return Stack(
      alignment: Alignment.topCenter,
      children: [
        child,
        PositionedDirectional(top: 4, end: 4, child: corner!),
      ],
    );
  }
}

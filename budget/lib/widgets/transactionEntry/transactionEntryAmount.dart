import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/countNumber.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:flutter/material.dart';
import 'package:provider/src/provider.dart';

import 'incomeAmountArrow.dart';

class TransactionEntryAmount extends StatelessWidget {
  const TransactionEntryAmount({
    required this.transaction,
    required this.showOtherCurrency,
    required this.unsetCustomCurrency,
    this.fontSize = 19,
    super.key,
  });
  // The size of the amount; the converted line below it keeps its own size.
  final double fontSize;
  final Transaction transaction;
  final bool showOtherCurrency;
  final bool unsetCustomCurrency;

  @override
  Widget build(BuildContext context) {
    AllWallets allWallets = Provider.of<AllWallets>(context);
    TransactionWallet? account = allWallets.indexedByPk[transaction.walletFk];
    // The large amount is in the account's own currency. With showOtherCurrency, the
    // small line below converts it to the primary currency, at the rate of its day or
    // its fixed rate.
    double count = transaction.amount.abs();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Row(
          children: [
            CountNumber(
              count: count,
              duration: Duration(milliseconds: 1000),
              initialCount: count,
              textBuilder: (number) {
                return Row(
                  children: [
                    AnimatedSizeSwitcher(
                      child:
                          ((transaction.type == TransactionSpecialType.credit ||
                                      transaction.type ==
                                          TransactionSpecialType.debt) &&
                                  transaction.paid == false)
                              ? SizedBox.shrink()
                              : IncomeOutcomeArrow(
                                  isIncome: transaction.income,
                                  color: getTransactionAmountColor(
                                    context,
                                    transaction,
                                  ),
                                  width: 15,
                                  iconSize: 24,
                                ),
                    ),
                    TextFont(
                      text: convertToMoney(
                        allWallets,
                        number,
                        finalNumber: count,
                        decimals: account?.decimals ?? 2,
                        currencyKey: account?.currency,
                      ),
                      fontSize: fontSize - (showOtherCurrency ? 1 : 0),
                      fontWeight: FontWeight.bold,
                      textColor:
                          getTransactionAmountColor(context, transaction),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
        AnimatedSizeSwitcher(
          child: showOtherCurrency
              ? TextFont(
                  key: ValueKey(1),
                  text: convertToMoney(
                    allWallets,
                    transactionAmountInTotal(allWallets, transaction,
                            rates: watchDatedRatesOf(context))
                        .abs(),
                    addCurrencyName: true,
                  ),
                  fontSize: 12,
                  textColor: getTransactionAmountColor(context, transaction),
                )
              : Container(
                  key: ValueKey(0),
                ),
        ),
      ],
    );
  }
}

Color getTransactionAmountColor(BuildContext context, Transaction transaction) {
  Color color = transaction.objectiveLoanFk != null && transaction.paid
      ? transaction.income
          ? getColor(context, "unPaidOverdue")
          : getColor(context, "unPaidUpcoming")
      : (transaction.type == TransactionSpecialType.credit ||
                  transaction.type == TransactionSpecialType.debt) &&
              transaction.paid
          ? transaction.type == TransactionSpecialType.credit
              ? getColor(context, "unPaidUpcoming")
              : transaction.type == TransactionSpecialType.debt
                  ? getColor(context, "unPaidOverdue")
                  : getColor(context, "textLight")
          : (transaction.type == TransactionSpecialType.credit ||
                      transaction.type == TransactionSpecialType.debt) &&
                  transaction.paid == false
              ? getColor(context, "textLight")
              : transaction.paid
                  ? transaction.income == true
                      ? getColor(context, "incomeAmount")
                      : getColor(context, "expenseAmount")
                  : transaction.skipPaid
                      ? getColor(context, "textLight")
                      : transaction.dateCreated.millisecondsSinceEpoch <=
                              DateTime.now().millisecondsSinceEpoch
                          ? getColor(context, "textLight")
                          // getColor(context, "unPaidOverdue")
                          : getColor(context, "textLight");
  if (transaction.paid == true && transaction.categoryFk == "0") {
    if (appStateSettings["balanceTransferAmountColor"] == "no-color") {
      return getColor(context, "black").withOpacity(0.95);
    } else {
      return dynamicPastel(context, color,
          inverse: true, amountLight: 0.3, amountDark: 0.25);
    }
  }
  return color;
}

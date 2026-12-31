import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/transactionItems.dart';
import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/widgets/balanceNumbersCard.dart' show AccountColorDot;
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionItems/itemsBox.dart' show itemsBoxColor;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Who paid a purchase, under the row of accounts: what is left for the main account, and what each other account paid. The
// amounts are parts of the price, in its currency. An account in another one has what left it in small text.
class PaidFromCard extends StatelessWidget {
  const PaidFromCard({required this.items, required this.onEdit, super.key});
  final TransactionItems items;
  // Changes what an account paid, besides the main one.
  final void Function(CompositeItemDraft item) onEdit;

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    ColorScheme colors = Theme.of(context).colorScheme;
    CompositeDraft draft = items.draft;
    TransactionWallet? main = wallets.indexedByPk[draft.walletPk];
    String money(double amount, String? currency, int? decimals) => convertToMoney(
        walletsForField(context, amount), amount.abs(),
        currencyKey: currency, decimals: decimals);
    String ofPrice(double amount) => money(amount, draft.currencyIn(main), draft.decimalsIn(main));
    return Container(
      key: const ValueKey("paid-from"),
      margin: const EdgeInsetsDirectional.only(start: 13, end: 13, top: 8, bottom: 6),
      padding: const EdgeInsetsDirectional.symmetric(vertical: 4),
      decoration: BoxDecoration(color: itemsBoxColor(context), borderRadius: BorderRadius.circular(15)),
      child: Column(
        children: [
          _PayerRow(
            account: main,
            inAccount: draft.payment == null ? null : money(draft.payment!.accountAmount, main?.currency, main?.decimals),
            amount: Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 10),
              child: TextFont(
                // More than the price leaves less than nothing for the main account.
                text: (items.payersExceedTotal ? "−" : "") + ofPrice(items.paidByMain),
                fontSize: 15,
                fontWeight: FontWeight.bold,
                textColor: items.payersExceedTotal ? getColor(context, "warningOrange") : null,
              ),
            ),
          ),
          for (var (int i, CompositeItemDraft item) in items.payments.indexed)
            _PayerRow(
              // An older transaction can have two parts of one account.
              key: items.payments.indexWhere((p) => p.transferWalletPk == item.transferWalletPk) == i
                  ? ValueKey("payer-" + (item.transferWalletPk ?? ""))
                  : ValueKey("payer-$i"),
              account: wallets.indexedByPk[item.transferWalletPk],
              inAccount: _inAccount(draft, item, main, wallets.indexedByPk[item.transferWalletPk], money),
              onTap: () => onEdit(item),
              amount: Container(
                decoration: BoxDecoration(
                  color: item.amount == 0 ? colors.tertiaryContainer : colors.secondaryContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                padding: const EdgeInsetsDirectional.symmetric(horizontal: 10, vertical: 6),
                child: TextFont(
                  text: item.amount == 0 ? "enter-amount".tr() : ofPrice(item.amount),
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  textColor: item.amount == 0 ? colors.onTertiaryContainer : colors.onSecondaryContainer,
                ),
              ),
            ),
        ],
      ),
    );
  }

  // What left the account, when that is another amount than the part of the price.
  static String? _inAccount(CompositeDraft draft, CompositeItemDraft item, TransactionWallet? main,
      TransactionWallet? account, String Function(double amount, String? currency, int? decimals) money) {
    if (item.amount == 0 || main == null || account == null) return null;
    if (account.currency == draft.currencyIn(main) && !item.unevenSides) return null;
    double? amount = legAmountOf(item, draft, main, account);
    return amount == null ? null : money(amount, account.currency, account.decimals);
  }
}

class _PayerRow extends StatelessWidget {
  const _PayerRow({required this.account, required this.amount, this.inAccount, this.onTap, super.key});
  final TransactionWallet? account;
  final Widget amount;
  final String? inAccount;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Tappable(
        color: Colors.transparent,
        borderRadius: 10,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 40),
          child: Padding(
            padding: const EdgeInsetsDirectional.only(start: 15, end: 10, top: 2, bottom: 2),
            child: Row(
              children: [
                if (account != null) AccountColorDot(wallet: account!, size: 10),
                SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextFont(text: account?.name ?? "", fontSize: 15, maxLines: 1),
                      if (inAccount != null)
                        TextFont(text: inAccount!, fontSize: 12.5, maxLines: 1, textColor: getColor(context, "textLight")),
                    ],
                  ),
                ),
                SizedBox(width: 8),
                amount,
              ],
            ),
          ),
        ),
      );
}

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/paymentRateSheet.dart' show accountAmountLine;
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// What was paid for an itemized transaction, signed and in the currency of its items: the amounts that the user typed
/// for items, by the item's key, and the total that the user typed, or null when it follows the items.
class PaidAmounts {
  const PaidAmounts({required this.items, required this.total});
  final Map<String, double> items;
  final double? total;
}

/// Asks what was paid for each item of [draft] (RT-05). Returns null when the user closes the sheet.
Future<PaidAmounts?> openPaidAmountsSheet(
    BuildContext context, CompositeDraft draft, String title) async {
  Map<String, TransactionCategory> categories = {
    for (TransactionCategory c in await database.getAllCategories(includeSubCategories: true))
      c.categoryPk: c,
  };
  if (!context.mounted) return null;
  dynamic result = await openBottomSheet(
    context,
    fullSnap: true,
    PopupFramework(
      title: "enter-amount".tr(),
      subtitle: title,
      child: PaidAmountsSheet(draft: draft, categories: categories, title: title),
    ),
  );
  return result is PaidAmounts ? result : null;
}

class PaidAmountsSheet extends StatefulWidget {
  const PaidAmountsSheet(
      {required this.draft, required this.categories, required this.title, super.key});
  final CompositeDraft draft;
  final Map<String, TransactionCategory> categories;
  final String title;

  @override
  State<PaidAmountsSheet> createState() => _PaidAmountsSheetState();
}

class _PaidAmountsSheetState extends State<PaidAmountsSheet> {
  // The amounts that the user typed for items, and for the total.
  Map<String, double> typed = {};
  double? typedTotal;

  double amountOf(CompositeItemDraft item) => typed[item.transactionPk] ?? item.amount;

  double get itemsTotal => sumOf(widget.draft.items.map(amountOf));

  double get total => typedTotal ?? itemsTotal;

  // Opens the number pad on `amount`, and hands over what was typed with the sign of its direction.
  Future<void> enter(double amount, String label,
      {required bool income, required ValueChanged<double> onAmount}) async {
    dynamic entered = await openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "enter-amount".tr(),
        subtitle: label,
        underTitleSpace: false,
        child: SelectAmount(
          setSelectedAmount: (_, __) {},
          amountPassed: amount == 0 ? "" : amount.abs().toString(),
          nextLabel: "set-amount".tr(),
          popWithAmount: true,
          allowZero: true,
          walletPkForCurrency: widget.draft.walletPk,
          originalCurrency: widget.draft.currency?.originalCurrency,
        ),
      ),
    );
    if (entered is! num || !mounted) return;
    double value = entered.abs().toDouble();
    setState(() => onAmount(income ? value : -value));
  }

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    TransactionWallet? account = wallets.indexedByPk[widget.draft.walletPk];
    String money(double amount) =>
        (amount == 0 ? "" : amount < 0 ? "−" : "+") +
        convertToMoney(wallets, amount.abs(),
            currencyKey: widget.draft.currencyIn(account), decimals: widget.draft.decimalsIn(account));
    Color colorOf(bool income) => getColor(context, income ? "incomeAmount" : "expenseAmount");
    bool income = total == 0 ? widget.draft.income : total > 0;
    // What the account pays for a receipt in another currency.
    TransactionCurrency? payment = widget.draft.currency?.withOriginalAmount(total);
    String? inAccount =
        payment == null ? null : accountAmountLine(wallets, payment, account?.currency);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (CompositeItemDraft item in widget.draft.items)
          Tappable(
            key: ValueKey("paid-item-" + (item.transactionPk ?? "")),
            color: Colors.transparent,
            borderRadius: 12,
            onTap: () => enter(
              amountOf(item),
              labelOf(item, wallets),
              income: item.income,
              onAmount: (amount) {
                typed[item.transactionPk!] = amount;
                typedTotal = null;
              },
            ),
            child: Padding(
              padding: const EdgeInsetsDirectional.symmetric(vertical: 6, horizontal: 4),
              child: Row(
                children: [
                  CategoryIcon(
                    categoryPk: item.categoryPk ?? balanceCorrectionCategoryPk,
                    category: widget.categories[item.categoryPk ?? balanceCorrectionCategoryPk],
                    size: 22,
                    sizePadding: 14,
                    margin: EdgeInsetsDirectional.zero,
                    borderRadius: 100,
                    canEditByLongPress: false,
                  ),
                  SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextFont(text: labelOf(item, wallets), fontSize: 15, maxLines: 2),
                        if (amountOf(item) != item.amount)
                          TextFont(
                            text: "scheduled-amount".tr(args: [money(item.amount)]),
                            fontSize: 12,
                            textColor: getColor(context, "textLight"),
                          ),
                      ],
                    ),
                  ),
                  SizedBox(width: 8),
                  TextFont(
                    text: money(amountOf(item)),
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    textColor: colorOf(item.income),
                  ),
                ],
              ),
            ),
          ),
        Divider(height: 12),
        Tappable(
          key: const ValueKey("paid-total"),
          color: Colors.transparent,
          borderRadius: 12,
          onTap: () => enter(total, widget.title,
              income: income, onAmount: (amount) => typedTotal = amount),
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(vertical: 10, horizontal: 4),
            child: Row(
              children: [
                Expanded(
                  child: TextFont(text: "total".tr(), fontSize: 16, fontWeight: FontWeight.bold),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    TextFont(
                      text: money(total),
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      textColor: colorOf(income),
                    ),
                    if (inAccount != null)
                      TextFont(
                        text: inAccount,
                        fontSize: 12,
                        textColor: getColor(context, "textLight"),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        SizedBox(height: 12),
        Button(
          key: const ValueKey("paid-confirm"),
          label: (income ? "deposit" : "pay").tr(),
          expandedLayout: true,
          onTap: () => popRoute(context, PaidAmounts(items: typed, total: typedTotal)),
        ),
      ],
    );
  }

  String labelOf(CompositeItemDraft item, AllWallets wallets) {
    if (item.name.trim() != "") return item.name.trim();
    if (item.isTransfer) {
      return (item.income ? "from-account" : "to-account")
          .tr(args: [wallets.indexedByPk[item.transferWalletPk]?.name ?? ""]);
    }
    return widget.categories[item.subCategoryPk ?? item.categoryPk]?.name ?? "";
  }
}

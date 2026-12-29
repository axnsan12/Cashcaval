import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/compositePayments.dart' show applyPaidAmounts;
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

  // Returns the draft as the payment will save it: a typed total changes the rest, or the largest items.
  CompositeDraft paidDraft() {
    CompositeDraft draft = widget.draft;
    CompositeDraft paid = CompositeDraft(
      walletPk: draft.walletPk,
      date: draft.date,
      total: draft.total,
      items: [for (CompositeItemDraft item in draft.items) item.copy()],
      categoryPk: draft.categoryPk,
      subCategoryPk: draft.subCategoryPk,
      restCategoryPk: draft.restCategoryPk,
      restSubCategoryPk: draft.restSubCategoryPk,
    );
    applyPaidAmounts(paid, itemAmounts: typed, total: typedTotal);
    return paid;
  }

  // Opens the number pad on `amount`, and hands over what is typed, with the sign of its direction, after every key.
  // The first digit replaces an amount that the user hasn't typed. Closing the pad without its button takes the amounts
  // from before.
  Future<void> enter(double amount, String label,
      {required bool income, required bool isTyped, required ValueChanged<double> onAmount}) async {
    Map<String, double> typedBefore = {...typed};
    double? totalBefore = typedTotal;
    void take(num value) {
      if (!mounted) return;
      double unsigned = value.abs().toDouble();
      setState(() => onAmount(income ? unsigned : -unsigned));
    }

    dynamic entered = await openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "enter-amount".tr(),
        subtitle: label,
        underTitleSpace: false,
        child: SelectAmount(
          setSelectedAmount: (typedAmount, _) => take(typedAmount),
          amountPassed: amount == 0 ? "" : amount.abs().toString(),
          amountIsSuggested: !isTyped,
          nextLabel: "set-amount".tr(),
          popWithAmount: true,
          allowZero: true,
          walletPkForCurrency: widget.draft.walletPk,
          originalCurrency: widget.draft.currency?.originalCurrency,
        ),
      ),
    );
    if (entered is num) return take(entered);
    if (!mounted) return;
    setState(() {
      typed = typedBefore;
      typedTotal = totalBefore;
    });
  }

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    TransactionWallet? account = wallets.indexedByPk[widget.draft.walletPk];
    String money(double amount) =>
        signOf(amount) +
        convertToMoney(walletsForField(context, amount), amount.abs(),
            currencyKey: widget.draft.currencyIn(account), decimals: widget.draft.decimalsIn(account));
    Color colorOf(bool income) => getColor(context, income ? "incomeAmount" : "expenseAmount");
    CompositeDraft paid = paidDraft();
    double total = typedTotal ?? paid.itemsSum;
    // What was paid on top of the items of a draft without a rest. The payment adds it as an item.
    double added = paid.notItemized;
    bool income = total == 0 ? widget.draft.income : total > 0;
    // What the account pays for a receipt in another currency.
    TransactionCurrency? payment = widget.draft.currency?.withOriginalAmount(total);
    String? inAccount =
        payment == null ? null : accountAmountLine(wallets, payment, account?.currency);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var (int i, CompositeItemDraft item) in widget.draft.items.indexed)
          Tappable(
            key: ValueKey("paid-item-" + (item.transactionPk ?? "")),
            color: Colors.transparent,
            borderRadius: 12,
            onTap: () => enter(
              paid.items[i].amount,
              labelOf(item, wallets),
              income: item.income,
              isTyped: typed.containsKey(item.transactionPk),
              onAmount: (amount) {
                typed[item.transactionPk!] = amount;
                typedTotal = null;
              },
            ),
            child: itemRow(
              categoryPk: item.categoryPk ?? balanceCorrectionCategoryPk,
              label: labelOf(item, wallets),
              scheduled: paid.items[i].amount == item.amount ? null : money(item.amount),
              amount: money(paid.items[i].amount),
              color: colorOf(item.income),
            ),
          ),
        if (added != 0)
          itemRow(
            key: const ValueKey("paid-added"),
            categoryPk: paid.restCategory?.categoryPk,
            label: "not-itemized".tr(),
            amount: money(added),
            color: colorOf(added > 0),
          ),
        Divider(height: 12),
        Tappable(
          key: const ValueKey("paid-total"),
          color: Colors.transparent,
          borderRadius: 12,
          onTap: () => enter(total, widget.title,
              income: income, isTyped: typedTotal != null, onAmount: (amount) => typedTotal = amount),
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

  // Builds the row of an item. `scheduled` is its scheduled amount when another one was paid.
  Widget itemRow({
    Key? key,
    required String? categoryPk,
    required String label,
    String? scheduled,
    required String amount,
    required Color color,
  }) {
    return Padding(
      key: key,
      padding: const EdgeInsetsDirectional.symmetric(vertical: 6, horizontal: 4),
      child: Row(
        children: [
          CategoryIcon(
            categoryPk: categoryPk,
            category: widget.categories[categoryPk],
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
                TextFont(text: label, fontSize: 15, maxLines: 2),
                if (scheduled != null)
                  TextFont(
                    text: "scheduled-amount".tr(args: [scheduled]),
                    fontSize: 12,
                    textColor: getColor(context, "textLight"),
                  ),
              ],
            ),
          ),
          SizedBox(width: 8),
          TextFont(
            text: amount,
            fontSize: 15,
            fontWeight: FontWeight.bold,
            textColor: color,
          ),
        ],
      ),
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

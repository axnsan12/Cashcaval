import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/balanceTransfer.dart' show TransferAmounts;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/widgets/accountPicker.dart' show SeveralAccounts;
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/legBankBox.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/transactionItems/paidFromCard.dart';
import 'package:budget/widgets/transactionItems/pageItems.dart';
import 'package:budget/widgets/transferAmounts.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// A purchase that several accounts paid, on the add and edit page (docs/features/transaction-editor.md §3.10). The account
// of the page is the main one. What the others paid are transfer items (TransactionItems.payments), so the page has items
// while several accounts are ticked, with or without the box that lists them.
mixin PagePayers<T extends StatefulWidget> on State<T>, PageItems<T> {
  // The key of the main account.
  String get pageWalletPk;
  void setSelectedWalletPk(String selectedWalletPk);
  // Whether the transaction as edited can be paid from several accounts.
  bool get canHavePayers;

  // The other accounts, while the number pad of the price is open on a transaction without items.
  List<String> _payersOnPad = [];
  bool _padIsOpen = false;
  // Whether the picker of the accounts is open with several to tick, also while only one is ticked.
  bool _picksSeveral = false;

  List<String> get _payerPks => items == null
      ? _payersOnPad
      : [for (CompositeItemDraft item in items!.payments) ?item.transferWalletPk];
  bool get hasPayers => _payerPks.isNotEmpty;

  bool get _hasOtherAccounts =>
      Provider.of<AllWallets>(context, listen: false).list.any((w) => !w.archived && w.walletPk != pageWalletPk);

  // What the rows of accounts offer beyond one account, on the page and on the number pad of the price.
  SeveralAccounts? get severalAccounts => !hasPayers && (!canHavePayers || !_hasOtherAccounts)
      ? null
      : SeveralAccounts(
          isActive: () => _picksSeveral || hasPayers,
          onStart: () => setState(() => _picksSeveral = true),
          onEnd: () {
            if (mounted) setState(() => _picksSeveral = false);
          },
          mainPk: () => pageWalletPk,
          getSelected: (account) => account.walletPk == pageWalletPk || _payerPks.contains(account.walletPk),
          getDescription: (account) =>
              account.walletPk == pageWalletPk && hasPayers ? "pays-the-rest".tr() : null,
          onToggle: _toggle,
        );

  // Ticks an account or takes it off. Without the main account, the next one takes its place. One always stays.
  void _toggle(TransactionWallet account) {
    List<String> payers = _payerPks;
    if (account.walletPk != pageWalletPk) {
      _setPayers(payers.contains(account.walletPk)
          ? [for (String pk in payers) if (pk != account.walletPk) pk]
          : [...payers, account.walletPk]);
    } else if (payers.isNotEmpty) {
      _passOnMain(payers);
    }
  }

  // Lets the first of the other accounts take the place of the main one, which the user unticked.
  void _passOnMain(List<String> payers) {
    String main = pageWalletPk;
    CompositeItemDraft? next = items?.payments.firstOrNull;
    setSelectedWalletPk(payers.first);
    // A transaction from a bank row stays in its account.
    if (pageWalletPk == main) return;
    if (next == null) {
      setState(() => _payersOnPad = payers.sublist(1));
      return;
    }
    items!.passOnMain(next, Provider.of<AllWallets>(context, listen: false).indexedByPk);
    if (items!.payments.isEmpty) closeForPayers();
  }

  void _setPayers(List<String> payers) {
    if (items == null && _padIsOpen) {
      setState(() => _payersOnPad = payers);
      return;
    }
    if (items == null) openForPayers();
    items!.setPayers(payers);
    if (payers.isEmpty) closeForPayers();
  }

  // Runs `openPad`, the number pad of the price, and takes over the accounts that were ticked on it.
  Future<void> withPayersOnPad(Future<void> Function() openPad) async {
    _padIsOpen = true;
    await openPad();
    _padIsOpen = false;
    List<String> payers = _payersOnPad;
    _payersOnPad = [];
    if (mounted && payers.isNotEmpty) _setPayers(payers);
  }

  // Changes what one of the other accounts paid. One in another currency has two amounts and a rate between them, and one
  // that paid another amount than its part has two amounts as well.
  Future<void> editPayment(CompositeItemDraft item) async {
    pageToItems();
    AllWallets accounts = Provider.of<AllWallets>(context, listen: false);
    CompositeDraft draft = items!.draft;
    TransactionWallet? main = accounts.indexedByPk[draft.walletPk];
    TransactionWallet? account = accounts.indexedByPk[item.transferWalletPk];
    if (main == null || account == null) return;
    if (draft.currency == null && (account.currency != main.currency || item.unevenSides)) {
      double? paid = item.amount == 0 ? null : legAmountOf(item, draft, main, account)?.abs();
      (double, double)? typed = await openTransferAmounts(
        context,
        from: account,
        to: main,
        amounts: TransferAmounts(source: paid, destination: paid == null ? null : item.amount),
        date: draft.date,
      );
      if (typed != null && mounted) items!.setPayment(item, typed.$2, legAmount: typed.$1);
      return;
    }
    double? typed;
    await openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "enter-amount".tr(),
        subtitle: account.name,
        hasPadding: false,
        underTitleSpace: false,
        child: SelectAmount(
          padding: EdgeInsetsDirectional.symmetric(horizontal: 18),
          walletPkForCurrency: draft.currency == null ? account.walletPk : main.walletPk,
          originalCurrency: draft.currency?.originalCurrency,
          onlyShowCurrencyIcon: true,
          amountPassed: item.amount == 0 ? "" : removeTrailingZeroes(item.amount.toString()),
          setSelectedAmount: (amount, _) => typed = amount.abs(),
          next: () => popRoute(context),
          nextLabel: "set-amount".tr(),
        ),
      ),
    );
    if (typed case double amount when mounted && amount != item.amount) {
      bool keepLeg = item.unevenSides && !await askToUpdateBothSides(context);
      if (mounted) items!.setPayment(item, amount, keepLeg: keepLeg);
    }
  }

  // The bank box of each other account that paid, in one of the two places of the page (ExternalTransactionChip).
  List<Widget> payerBankBoxes({required bool inMoreOptions}) => [
        for (CompositeItemDraft item in items?.payments ?? const [])
          if (savedLegOf(item) != null)
            LegBankBox(
              key: ValueKey("payer-bank-box-${item.key}-$inMoreOptions"),
              item: item,
              draft: items!.draft,
              inMoreOptions: inMoreOptions,
              beforeCompare: pageToItems,
            ),
      ];

  // Who paid, below the row of accounts.
  Widget? payersCard() => items == null || items!.payments.isEmpty
      ? null
      : PaidFromCard(items: items!, onEdit: editPayment);
}

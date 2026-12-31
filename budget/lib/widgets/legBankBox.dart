import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/widgets/externalTransactionChip.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The bank box of the other side of a transfer item (EA-30): in the sheet of the item, and for an account that paid a part
// of a purchase, on the page. That side is an entry of its own, whose bank transactions belong to the other account's
// external account. The box links at once, whatever the sheet and the page still have to save.

// Returns the other side of `item` as an entry that bank transactions can be linked to. Null before the item's first save,
// and while the item has another account than the one that it was saved with: the links belong to the saved one, and come
// back with it.
CashcavalEntryRef? savedLegOf(CompositeItemDraft item) =>
    !item.isTransfer || item.legPk == null || item.savedLegWalletPk == null || item.transferWalletPk != item.savedLegWalletPk
        ? null
        : CashcavalEntryRef(transactionPk: item.legPk);

// What the box in the sheet of `item` shows, for a sheet that takes its height as it opens. Null without a box.
Future<BankBoxData?> loadLegBankBox(CompositeItemDraft item) async => switch (savedLegOf(item)) {
      CashcavalEntryRef leg => await loadBankBox(database, leg),
      null => null,
    };

// Returns the other side of `item` as it is edited, with changes that aren't saved. Null while one of the accounts is gone.
ResolvedEntry? legAsEdited(CompositeItemDraft item, CompositeDraft draft, AllWallets accounts) {
  TransactionWallet? own = accounts.indexedByPk[draft.walletPk];
  TransactionWallet? other = accounts.indexedByPk[item.transferWalletPk];
  if (own == null || other == null) return null;
  double amount = legAmountOf(item, draft, own, other) ?? 0;
  return ResolvedEntry(
    date: draft.date,
    walletPk: other.walletPk,
    total: amount,
    income: amount == 0 ? !item.income : amount > 0,
    name: item.name.trim() != "" ? item.name : draft.name,
  );
}

class LegBankBox extends StatelessWidget {
  const LegBankBox({
    required this.item,
    required this.draft,
    this.initial,
    this.inMoreOptions = false,
    this.beforeCompare,
    this.margin = 22,
    super.key,
  });

  final CompositeItemDraft item;
  final CompositeDraft draft;
  final BankBoxData? initial;
  final bool inMoreOptions;
  // Brings `item` and `draft` up to date with the fields around the box, before the picker compares with them.
  final VoidCallback? beforeCompare;
  final double margin;

  @override
  Widget build(BuildContext context) {
    CashcavalEntryRef? leg = savedLegOf(item);
    if (leg == null) return SizedBox.shrink();
    return ExternalTransactionChip(
      entry: leg,
      initial: initial,
      inMoreOptions: inMoreOptions,
      namesAccount: true,
      margin: margin,
      edited: () {
        beforeCompare?.call();
        return legAsEdited(item, draft, Provider.of<AllWallets>(context, listen: false));
      },
    );
  }
}

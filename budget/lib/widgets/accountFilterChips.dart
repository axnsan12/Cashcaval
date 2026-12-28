import 'package:budget/database/tables.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/accountPicker.dart';
import 'package:budget/widgets/watchAllWallets.dart' show hasExternalAccounts;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// Returns the accounts that get a chip: every account not archived, plus any
/// archived account in [selectedWalletPks], in the order of [wallets].
List<TransactionWallet> accountFilterChipWallets(
    List<TransactionWallet> wallets, List<String> selectedWalletPks) {
  return wallets
      .where((wallet) =>
          wallet.archived == false ||
          selectedWalletPks.contains(wallet.walletPk))
      .toList();
}

/// Returns the selected account keys after a tap on the chip of [walletPk],
/// which toggles its key.
List<String> walletPksAfterChipTap(List<String> selected, String walletPk) {
  if (selected.contains(walletPk)) {
    return selected.where((pk) => pk != walletPk).toList();
  }
  return [...selected, walletPk];
}

/// True when the chip row shows: the `pinAccountFilters` setting is on and
/// there is more than one account to choose from.
bool showAccountFilterChips(Map<String, dynamic> settings, int accountCount) {
  return settings["pinAccountFilters"] != false && accountCount > 1;
}

/// A row of chips that filters a list by account: one chip per account,
/// bordered in the account's colour. Several accounts can be selected at once,
/// and none stands for all. The row is empty while [showAccountFilterChips] is false.
class AccountFilterChips extends StatelessWidget {
  const AccountFilterChips({
    required this.selectedWalletPks,
    required this.onChanged,
    this.linkedToBank,
    this.onLinkedToBank,
    super.key,
  });

  final List<String> selectedWalletPks;
  final void Function(List<String> walletPks) onChanged;

  /// Whether only transactions with a linked bank row show, or only those without. The account picker offers the choice
  /// when there is an external account and [onLinkedToBank] is set.
  final bool? linkedToBank;
  final void Function(bool? linked)? onLinkedToBank;

  @override
  Widget build(BuildContext context) {
    AllWallets allWallets = Provider.of<AllWallets>(context);
    List<TransactionWallet> wallets =
        accountFilterChipWallets(allWallets.list, selectedWalletPks);
    if (showAccountFilterChips(appStateSettings, wallets.length) == false) {
      return SizedBox.shrink();
    }
    return AccountChips(
      accounts: wallets,
      multiSelect: true,
      getSelected: (wallet) => selectedWalletPks.contains(wallet?.walletPk),
      onSelected: (wallet) =>
          onChanged(walletPksAfterChipTap(selectedWalletPks, wallet!.walletPk)),
      onClear: () => onChanged([]),
      onSelectAll: (List<TransactionWallet?> wallets) => onChanged([
        ...selectedWalletPks,
        for (TransactionWallet? wallet in wallets)
          if (wallet != null) wallet.walletPk,
      ]),
      bankRow: onLinkedToBank == null || !hasExternalAccounts(context)
          ? null
          : BankRowChoice(linked: linkedToBank, onChanged: onLinkedToBank!),
    );
  }
}

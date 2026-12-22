import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/browsableChips.dart';
import 'package:easy_localization/easy_localization.dart';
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

/// Returns the selected account keys after a tap on the chip of [walletPk].
/// A null [walletPk] stands for "All" and clears the selection; an account
/// chip toggles its key.
List<String> walletPksAfterChipTap(List<String> selected, String? walletPk) {
  if (walletPk == null) return [];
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

/// A row of chips that filters a list by account: "All" first, then one chip
/// per account, bordered in the account's colour. Several accounts can be
/// selected at once. The row is empty while [showAccountFilterChips] is false.
class AccountFilterChips extends StatelessWidget {
  const AccountFilterChips({
    required this.selectedWalletPks,
    required this.onChanged,
    super.key,
  });

  final List<String> selectedWalletPks;
  final void Function(List<String> walletPks) onChanged;

  @override
  Widget build(BuildContext context) {
    AllWallets allWallets = Provider.of<AllWallets>(context);
    List<TransactionWallet> wallets =
        accountFilterChipWallets(allWallets.list, selectedWalletPks);
    if (showAccountFilterChips(appStateSettings, wallets.length) == false) {
      return SizedBox.shrink();
    }
    return BrowsableChips<TransactionWallet?>(
      title: "select-account".tr(),
      // The first item is "All".
      browseFrom: browseChipsFrom + 1,
      items: [null, ...wallets],
      getLabel: (TransactionWallet? wallet) {
        if (wallet == null) return "all".tr();
        return getWalletStringName(allWallets, wallet);
      },
      getSelected: (TransactionWallet? wallet) {
        if (wallet == null) return selectedWalletPks.isEmpty;
        return selectedWalletPks.contains(wallet.walletPk);
      },
      onSelected: (TransactionWallet? wallet) {
        onChanged(walletPksAfterChipTap(selectedWalletPks, wallet?.walletPk));
      },
      getCustomBorderColor: (TransactionWallet? wallet) {
        if (wallet == null) return null;
        return dynamicPastel(
          context,
          lightenPastel(
            HexColor(
              wallet.colour,
              defaultColor: Theme.of(context).colorScheme.primary,
            ),
            amount: 0.3,
          ),
          amount: 0.4,
        );
      },
    );
  }
}

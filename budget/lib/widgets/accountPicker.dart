import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addWalletPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/widgets/browsableChips.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/itemPickerSheet.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/selectChips.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:sliding_sheet/sliding_sheet.dart';

// The one list that accounts are picked from, and the chip row whose chevron opens it. Every place that
// picks an account uses `openAccountPicker` or `AccountChips`, so the rows look and search the same
// everywhere.

// What the account picker lists and does. The owner of the selection builds a new one on every call, so the
// picker and the chips behind it read one state. A null account stands for the row above the accounts, such
// as "All Accounts".
class AccountPicker {
  const AccountPicker({
    required this.getSelected,
    required this.onSelect,
    this.accounts,
    this.noAccountLabel,
    this.multiSelect = false,
    this.title,
    this.subtitle,
    this.currencyOnly = false,
    this.getDescription,
    this.onLongPress,
    this.onSelectAll,
  });

  final bool Function(TransactionWallet? wallet) getSelected;
  // Picks the account of a single-select list, after the sheet has closed. Toggles the account of a
  // multi-select list at each tap.
  final void Function(TransactionWallet? wallet) onSelect;
  // Chooses and orders the accounts to list, out of all of them. Null lists every account.
  final List<TransactionWallet> Function(List<TransactionWallet> all)? accounts;
  // Adds a row above the accounts that stands for no account. A multi-select list treats it as "All".
  final String? noAccountLabel;
  final bool multiSelect;
  final String? title;
  final String? subtitle;
  // Names each account by its currency, without the balance.
  final bool currencyOnly;
  // A second line under an account's name.
  final String? Function(TransactionWallet wallet)? getDescription;
  final void Function(TransactionWallet wallet)? onLongPress;
  // Selects several accounts in one change. See `ItemPickerConfig.onSelectAll`.
  final void Function(List<TransactionWallet?> wallets)? onSelectAll;
}

// Opens the account picker. `picker` is read again on every build of the sheet.
Future<void> openAccountPicker(
  BuildContext context,
  AccountPicker Function() picker,
) async {
  // openBottomSheet makes the new sheet the global one. The sheet below, such as the amount sheet, takes
  // over again when the picker closes, so that it can still measure itself.
  SheetController? sheetBelow = SheetController.of(context);
  VoidCallback? applyPick;
  await openBottomSheet(
    context,
    popupWithKeyboard: true,
    _AccountPickerSheet(
      picker: picker,
      onPick: (wallet) => applyPick = () => picker().onSelect(wallet),
    ),
  );
  if (sheetBelow != null) bottomSheetControllerGlobal = sheetBelow;
  applyPick?.call();
}

class _AccountPickerSheet extends StatelessWidget {
  const _AccountPickerSheet({required this.picker, required this.onPick});
  final AccountPicker Function() picker;
  // Receives the pick of a single-select list just before the sheet closes.
  final void Function(TransactionWallet? wallet) onPick;

  // Describes one row per account: a radio button or a checkbox in its colour, its name and its balance.
  ItemPickerConfig<TransactionWallet?> _config(
    BuildContext context,
    AllWallets allWallets,
    List<TransactionWallet> all,
    Map<String, double>? balances,
  ) {
    AccountPicker p = picker();
    List<TransactionWallet> accounts = p.accounts?.call(all) ?? all;
    bool hasNoAccountRow = p.noAccountLabel != null;
    return ItemPickerConfig<TransactionWallet?>(
      title: _title(p),
      items: [if (hasNoAccountRow) null, ...accounts],
      multiSelect: p.multiSelect,
      searchFrom: accountSearchFrom + (hasNoAccountRow ? 1 : 0),
      emptyMessage: "no-accounts-found".tr(),
      getSelected: p.getSelected,
      onSelect: p.multiSelect ? p.onSelect : onPick,
      onSelectAll: p.onSelectAll,
      standsForNone: (wallet) => wallet == null,
      // The selected account of a single-select list stays among the others, where its mark shows.
      isArchived: (wallet) =>
          wallet != null &&
          wallet.archived &&
          (p.multiSelect || p.getSelected(wallet) == false),
      getLabel: (wallet) => wallet == null
          ? p.noAccountLabel ?? ""
          : p.currencyOnly
              ? wallet.currency?.allCaps ?? ""
              : wallet.name,
      getSearchText: (wallet) => wallet == null
          ? p.noAccountLabel ?? ""
          : wallet.name + " " + (wallet.currency ?? ""),
      getDescription: (wallet) =>
          wallet == null ? null : p.getDescription?.call(wallet),
      getMarkColor: (wallet) =>
          wallet == null ? null : accountMarkColor(context, wallet),
      getEndInfo: (wallet) => wallet == null || balances == null || p.currencyOnly
          ? null
          : accountBalanceText(allWallets, wallet, balances[wallet.walletPk] ?? 0),
      onLongPress: p.onLongPress == null
          ? null
          : (wallet) {
              if (wallet != null) p.onLongPress!(wallet);
            },
    );
  }

  String _title(AccountPicker p) =>
      p.title ?? (p.multiSelect ? "select-accounts" : "select-account").tr();

  @override
  Widget build(BuildContext context) {
    AccountPicker p = picker();
    AllWallets allWallets = Provider.of<AllWallets>(context);
    return PopupFramework(
      title: _title(p),
      subtitle: p.subtitle,
      child: StreamBuilder<List<WalletWithDetails>>(
        stream: database.watchAllWalletsWithDetails(),
        builder: (context, snapshot) {
          // The accounts show at once, and their balances as soon as they are summed. The sheet then opens
          // at its final height.
          List<WalletWithDetails>? details = snapshot.data;
          List<TransactionWallet> all = details == null
              ? allWallets.list
              : [for (WalletWithDetails w in details) w.wallet];
          Map<String, double>? balances = details == null
              ? null
              : {
                  for (WalletWithDetails w in details)
                    w.wallet.walletPk: w.totalSpent ?? 0,
                };
          if (p.noAccountLabel == null &&
              (p.accounts?.call(all) ?? all).isEmpty) {
            return Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 15),
              child: NoResults(message: "no-accounts-found".tr()),
            );
          }
          return ItemPickerSheet<TransactionWallet?>(
            embedded: true,
            config: () => _config(context, allWallets, all, balances),
          );
        },
      ),
    );
  }
}

// Returns an account's balance as the picker shows it, with the name of its currency.
String accountBalanceText(
  AllWallets allWallets,
  TransactionWallet wallet,
  double balance,
) =>
    convertToMoney(
      allWallets,
      balance,
      finalNumber: balance,
      currencyKey: wallet.currency,
      decimals: wallet.decimals,
      addCurrencyName: true,
    );

// Returns the colour of an account's radio button and checkbox, as Cashew's account popup draws it.
Color accountMarkColor(BuildContext context, TransactionWallet wallet) =>
    dynamicPastel(
      context,
      lightenPastel(
        HexColor(
          wallet.colour,
          defaultColor: Theme.of(context).colorScheme.primary,
        ),
        amount: 0.2,
      ),
      amount: 0.1,
    );

// A row of account chips, each with a border in its account's colour. The chevron box opens the account
// picker on the same accounts. The row and the picker read and write the same state through `getSelected`
// and `onSelected`.
class AccountChips extends StatefulWidget {
  const AccountChips({
    required this.accounts,
    required this.getSelected,
    required this.onSelected,
    this.pickerAccounts,
    this.noAccountLabel,
    this.multiSelect = false,
    this.canEdit = false,
    this.addButton = false,
    this.browseFrom = browseChipsFrom,
    this.wrapped = false,
    this.onSelectAll,
    this.onPickerClosed,
    super.key,
  });

  final List<TransactionWallet> accounts;
  // The accounts of the picker when it lists more than the chips do. Null lists `accounts`.
  final List<TransactionWallet>? pickerAccounts;
  // Adds a chip before the accounts that stands for no account, such as "All". It is the null account.
  final String? noAccountLabel;
  final bool Function(TransactionWallet? wallet) getSelected;
  final void Function(TransactionWallet? wallet) onSelected;
  final bool multiSelect;
  // Opens an account's edit page on a long press of its chip or its row in the picker.
  final bool canEdit;
  // Shows a button after the chips that adds an account.
  final bool addButton;
  // The number of chips from which the chevron box shows.
  final int browseFrom;
  final bool wrapped;
  final void Function(List<TransactionWallet?> wallets)? onSelectAll;
  // Runs whenever the picker closes, after a pick is applied.
  final VoidCallback? onPickerClosed;

  @override
  State<AccountChips> createState() => _AccountChipsState();
}

class _AccountChipsState extends State<AccountChips> {
  // Reads the current widget, so the picker follows what the owner passes after each tap.
  AccountPicker picker() => AccountPicker(
        accounts: (_) => widget.pickerAccounts ?? widget.accounts,
        noAccountLabel: widget.noAccountLabel,
        multiSelect: widget.multiSelect,
        getSelected: widget.getSelected,
        onSelect: (wallet) {
          if (mounted) widget.onSelected(wallet);
        },
        onSelectAll: widget.onSelectAll,
        onLongPress: widget.canEdit ? edit : null,
      );

  void edit(TransactionWallet? wallet) {
    if (wallet == null || !mounted) return;
    pushRoute(
      context,
      AddWalletPage(
        wallet: wallet,
        routesToPopAfterDelete: RoutesToPopAfterDelete.PreventDelete,
      ),
    );
  }

  Future<void> browse() async {
    await openAccountPicker(context, picker);
    if (mounted) widget.onPickerClosed?.call();
  }

  @override
  Widget build(BuildContext context) {
    AllWallets allWallets = Provider.of<AllWallets>(context);
    return BrowsableChips<TransactionWallet?>(
      items: [if (widget.noAccountLabel != null) null, ...widget.accounts],
      browseFrom: widget.browseFrom,
      onBrowse: browse,
      allowMultipleSelected: widget.multiSelect,
      wrapped: widget.wrapped,
      getSelected: widget.getSelected,
      onSelected: widget.onSelected,
      onLongPress: widget.canEdit ? edit : null,
      getLabel: (wallet) => wallet == null
          ? widget.noAccountLabel ?? ""
          : getWalletStringName(allWallets, wallet),
      getCustomBorderColor: (wallet) => wallet == null
          ? null
          : dynamicPastel(
              context,
              lightenPastel(
                HexColor(
                  wallet.colour,
                  defaultColor: Theme.of(context).colorScheme.primary,
                ),
                amount: 0.3,
              ),
              amount: 0.4,
            ),
      extraWidgetAfter: widget.addButton
          ? SelectChipsAddButtonExtraWidget(
              openPage: AddWalletPage(
                routesToPopAfterDelete: RoutesToPopAfterDelete.None,
              ),
            )
          : null,
    );
  }
}

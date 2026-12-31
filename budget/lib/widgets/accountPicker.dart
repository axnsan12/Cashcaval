import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addWalletPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/browsableChips.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/itemPickerSheet.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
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
    this.subtitleWidget,
    this.currencyOnly = false,
    this.getDescription,
    this.onLongPress,
    this.onSelectAll,
    this.onClear,
    this.bankRow,
    this.onSeveral,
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
  // Takes the place of the subtitle.
  final Widget? subtitleWidget;
  // Names each account by its currency, without the balance.
  final bool currencyOnly;
  // A second line under an account's name.
  final String? Function(TransactionWallet wallet)? getDescription;
  final void Function(TransactionWallet wallet)? onLongPress;
  // Selects several accounts in one change. See `ItemPickerConfig.onSelectAll`.
  final void Function(List<TransactionWallet?> wallets)? onSelectAll;
  // Clears the selection of a multi-select list that has no row for it.
  final VoidCallback? onClear;
  // A choice above the accounts, for a list that filters transactions.
  final BankRowChoice? bankRow;
  // Turns the open list into one that ticks several accounts. Null leaves the action out.
  final VoidCallback? onSeveral;
}

// Lets a row of account chips, and the picker that its chevron opens, go from one account to several, such as for a purchase
// that several accounts paid. The owner of the row holds the selection.
class SeveralAccounts {
  const SeveralAccounts({
    required this.isActive,
    required this.onStart,
    required this.onEnd,
    required this.mainPk,
    required this.getSelected,
    required this.onToggle,
    this.getDescription,
  });
  // Whether several accounts can be ticked now. Until then the row picks one.
  final bool Function() isActive;
  // Runs when the picker goes on with several accounts, and once it has closed after that.
  final VoidCallback onStart;
  final VoidCallback onEnd;
  // The key of the account that is picked when only one is.
  final String Function() mainPk;
  final bool Function(TransactionWallet wallet) getSelected;
  final void Function(TransactionWallet wallet) onToggle;
  final String? Function(TransactionWallet wallet)? getDescription;
}

// Whether a filter leaves only transactions with a linked bank row, only those without one, or all.
class BankRowChoice {
  const BankRowChoice({required this.linked, required this.onChanged});
  final bool? linked;
  final void Function(bool? linked) onChanged;
}

String bankRowLabel(bool? linked) => switch (linked) {
      null => "filter-bank-row".tr(),
      true => "filter-bank-row-linked".tr(),
      false => "external-chip-ghost-title".tr(),
    };

// The box of a BankRowChoice. Each tap goes on to the next of the three: all, with a bank row, without one.
class _BankRowBox extends StatefulWidget {
  const _BankRowBox({required this.choice});
  final BankRowChoice choice;

  @override
  State<_BankRowBox> createState() => _BankRowBoxState();
}

class _BankRowBoxState extends State<_BankRowBox> {
  late bool? linked = widget.choice.linked;

  void next() {
    setState(() => linked = linked == null ? true : linked! ? false : null);
    widget.choice.onChanged(linked);
  }

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    return Semantics(
      checked: linked == true,
      mixed: linked == false,
      button: true,
      child: Tappable(
        key: const ValueKey("account-picker-bank-row"),
        color: Colors.transparent,
        borderRadius: 10,
        onTap: next,
        child: Padding(
          // The box and its label stand above those of the accounts.
          padding: const EdgeInsetsDirectional.only(start: 9, end: 12, top: 10, bottom: 10),
          child: Row(
            children: [
              Icon(
                switch (linked) {
                  null => Icons.check_box_outline_blank_rounded,
                  true => Icons.check_box_rounded,
                  false => Icons.disabled_by_default_rounded,
                },
                color: linked == null ? colors.secondary : colors.primary,
              ),
              SizedBox(width: 9),
              Expanded(child: TextFont(text: bankRowLabel(linked), fontSize: 16, maxLines: 2)),
              if (linked == null)
                TextFont(text: "filter-bank-row-any".tr(), fontSize: 14, textColor: getColor(context, "textLight")),
            ],
          ),
        ),
      ),
    );
  }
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

// The row above the accounts of a single-select list that goes on with several.
class _SelectMultipleRow extends StatelessWidget {
  const _SelectMultipleRow({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    Color color = Theme.of(context).colorScheme.primary;
    return Tappable(
      key: const ValueKey("account-picker-several"),
      color: Colors.transparent,
      borderRadius: 10,
      onTap: onTap,
      child: Padding(
        // The icon and the label stand above those of the accounts.
        padding: const EdgeInsetsDirectional.only(start: 9, end: 12, top: 10, bottom: 10),
        child: Row(
          children: [
            Icon(
              appStateSettings["outlinedIcons"] ? Icons.checklist_outlined : Icons.checklist_rounded,
              color: color,
            ),
            SizedBox(width: 9),
            Expanded(child: TextFont(text: "select-multiple".tr(), fontSize: 16, maxLines: 2, textColor: color)),
          ],
        ),
      ),
    );
  }
}

class _AccountPickerSheet extends StatefulWidget {
  const _AccountPickerSheet({required this.picker, required this.onPick});
  final AccountPicker Function() picker;
  // Receives the pick of a single-select list just before the sheet closes.
  final void Function(TransactionWallet? wallet) onPick;

  @override
  State<_AccountPickerSheet> createState() => _AccountPickerSheetState();
}

class _AccountPickerSheetState extends State<_AccountPickerSheet> {
  AccountPicker Function() get picker => widget.picker;
  final Stream<List<WalletWithDetails>> accounts = database.watchAllWalletsWithDetails();

  // Ticks several accounts from now on. The owner has updated its state once the frame is built.
  void selectSeveral(VoidCallback start) {
    start();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {});
      updateBottomSheet(context, keepScroll: true);
    });
  }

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
      emptyMessage: "no-accounts-found".tr(),
      control: switch ((p.bankRow, p.onSeveral)) {
        (BankRowChoice choice, _) => _BankRowBox(choice: choice),
        (_, VoidCallback start) => _SelectMultipleRow(onTap: () => selectSeveral(start)),
        _ => null,
      },
      getSelected: p.getSelected,
      onSelect: p.multiSelect ? p.onSelect : widget.onPick,
      onSelectAll: p.onSelectAll,
      onClear: p.onClear,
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
      customSubtitleWidget: p.subtitleWidget,
      child: StreamBuilder<List<WalletWithDetails>>(
        stream: accounts,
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

// Returns an account's balance as the picker shows it.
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
    this.onClear,
    this.onPickerClosed,
    this.bankRow,
    this.several,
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
  final VoidCallback? onClear;
  // Runs whenever the picker closes, after a pick is applied.
  final VoidCallback? onPickerClosed;
  // Offers the choice in the picker, whose chevron box then always shows.
  final BankRowChoice? bankRow;
  // Offers several accounts in the picker, whose chevron box then always shows.
  final SeveralAccounts? several;

  @override
  State<AccountChips> createState() => _AccountChipsState();
}

class _AccountChipsState extends State<AccountChips> {
  // Reads the current widget, so the picker follows what the owner passes after each tap.
  AccountPicker picker() => AccountPicker(
        accounts: (_) => widget.pickerAccounts ?? widget.accounts,
        noAccountLabel: widget.noAccountLabel,
        multiSelect: widget.multiSelect || picksSeveral,
        getSelected: isSelected,
        onSelect: (wallet) {
          if (mounted) select(wallet);
        },
        getDescription: picksSeveral ? widget.several!.getDescription : null,
        onSeveral: picksSeveral ? null : widget.several?.onStart,
        onSelectAll: widget.onSelectAll,
        onClear: widget.onClear,
        onLongPress: widget.canEdit ? edit : null,
        bankRow: widget.bankRow,
      );

  bool get picksSeveral => widget.several?.isActive() == true;

  bool isSelected(TransactionWallet? wallet) =>
      picksSeveral && wallet != null ? widget.several!.getSelected(wallet) : widget.getSelected(wallet);

  void select(TransactionWallet? wallet) =>
      picksSeveral && wallet != null ? widget.several!.onToggle(wallet) : widget.onSelected(wallet);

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
    // The list goes on with several accounts when the last but one is taken off.
    if (picksSeveral) widget.several!.onStart();
    await openAccountPicker(context, picker);
    if (!mounted) return;
    widget.several?.onEnd();
    widget.onPickerClosed?.call();
  }

  @override
  Widget build(BuildContext context) {
    return BrowsableChips<TransactionWallet?>(
      items: [if (widget.noAccountLabel != null) null, ...widget.accounts],
      browseFrom: widget.browseFrom,
      alwaysBrowse: widget.bankRow != null || widget.several != null,
      onBrowse: browse,
      allowMultipleSelected: widget.multiSelect || picksSeveral,
      wrapped: widget.wrapped,
      getSelected: isSelected,
      onSelected: select,
      onLongPress: widget.canEdit ? edit : null,
      getLabel: (wallet) => wallet == null
          ? widget.noAccountLabel ?? ""
          : wallet.name,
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

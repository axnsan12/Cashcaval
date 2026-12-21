import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/enableBanking/client.dart';
import 'package:budget/struct/external/enableBanking/ebConsent.dart';
import 'package:budget/struct/external/enableBanking/ebSources.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Where one bank account goes on the accounts page (EA-14), picked the way Cashew picks an account:
// a sheet of Cashcaval accounts with radio buttons in their colors and their balances, a search when
// there are many, and Don't Link first. The bank account links to the picked account's external
// account, which linking creates when the account has none.

// Returns the color of a Cashcaval account's radio button, as Cashew's account popup draws it.
Color walletRadioColor(BuildContext context, TransactionWallet wallet) => dynamicPastel(
      context,
      lightenPastel(
        HexColor(wallet.colour, defaultColor: Theme.of(context).colorScheme.primary),
        amount: 0.2,
      ),
      amount: 0.1,
    );

String _balanceText(BuildContext context, WalletWithDetails w) => convertToMoney(
      Provider.of<AllWallets>(context),
      w.totalSpent ?? 0,
      finalNumber: w.totalSpent ?? 0,
      currencyKey: w.wallet.currency,
      decimals: w.wallet.decimals,
      addCurrencyName: true,
    );

// Opens the picker for `bankAccount`. Returns the choice, or null when the user closed the sheet.
Future<EbAccountChoice?> openBankAccountPicker(
  BuildContext context, {
  required EbAccount bankAccount,
  required String bankName,
  required EbAccountChoice current,
  required List<ExternalAccount> externals,
}) async {
  dynamic picked = await openBottomSheet(
    context,
    PopupFramework(
      title: "select-account".tr(),
      subtitle: [
        bankAccount.displayName ?? bankName,
        if (maskIban(bankAccount.iban) != null) maskIban(bankAccount.iban)!,
      ].join(" · "),
      child: _BankAccountPicker(bankAccount: bankAccount, current: current, externals: externals),
    ),
  );
  return picked is EbAccountChoice ? picked : null;
}

class _BankAccountPicker extends StatefulWidget {
  const _BankAccountPicker({
    required this.bankAccount,
    required this.current,
    required this.externals,
  });

  final EbAccount bankAccount;
  final EbAccountChoice current;
  final List<ExternalAccount> externals;

  @override
  State<_BankAccountPicker> createState() => _BankAccountPickerState();
}

class _BankAccountPickerState extends State<_BankAccountPicker> {
  String query = "";

  ExternalAccount? externalOf(TransactionWallet wallet) =>
      widget.externals.where((x) => x.walletFk == wallet.walletPk).firstOrNull;

  // The Cashcaval account the current choice points at.
  String? get currentWalletPk {
    EbAccountChoice c = widget.current;
    if (c.walletPk != null) return c.walletPk;
    if (c.externalAccountPk == null) return null;
    return widget.externals
        .where((x) => x.externalAccountPk == c.externalAccountPk)
        .firstOrNull
        ?.walletFk;
  }

  EbAccountChoice choiceFor(TransactionWallet wallet) {
    ExternalAccount? external = externalOf(wallet);
    return external != null
        ? EbAccountChoice.link(external.externalAccountPk)
        : EbAccountChoice.newOn(wallet.walletPk);
  }

  // Notes an account in another currency than the bank account's.
  String description(TransactionWallet wallet) {
    String? currency = widget.bankAccount.currency?.toLowerCase();
    bool otherCurrency = currency != null && (wallet.currency ?? "").toLowerCase() != currency;
    return otherCurrency
        ? "eb-pick-other-currency".tr(args: [(wallet.currency ?? "").toUpperCase()])
        : "";
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<WalletWithDetails>>(
      stream: database.watchAllWalletsWithDetails(),
      builder: (context, snapshot) {
        List<WalletWithDetails> all = snapshot.data ?? const [];
        String? currency = widget.bankAccount.currency?.toLowerCase();
        // Accounts in the bank account's currency come first.
        List<WalletWithDetails> wallets = [
          for (WalletWithDetails w in all)
            if (query.isEmpty || w.wallet.name.toLowerCase().contains(query)) w,
        ]..sort((a, b) {
            bool aSame = (a.wallet.currency ?? "").toLowerCase() == currency;
            bool bSame = (b.wallet.currency ?? "").toLowerCase() == currency;
            if (aSame != bSame) return aSame ? -1 : 1;
            return a.wallet.order.compareTo(b.wallet.order);
          });
        String? selected = currentWalletPk;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (all.length > 6)
              Padding(
                padding: const EdgeInsetsDirectional.only(bottom: 10),
                child: TextInput(
                  key: const ValueKey("eb-pick-search"),
                  labelText: "eb-pick-search".tr(),
                  icon: Icons.search_rounded,
                  padding: EdgeInsetsDirectional.zero,
                  onChanged: (text) => setState(() => query = text.trim().toLowerCase()),
                ),
              ),
            // Don't Link is the null item, so its radio lines up with the accounts' radios.
            RadioItems<WalletWithDetails?>(
              key: ValueKey("eb-pick-list-$query"),
              initial: widget.current.skips
                  ? null
                  : wallets.where((w) => w.wallet.walletPk == selected).firstOrNull,
              items: [null, ...wallets],
              ifNullSelectNone: !widget.current.skips,
              getSelected: (w) => w != null && w.wallet.walletPk == selected,
              colorFilter: (w) => w == null ? null : walletRadioColor(context, w.wallet),
              displayFilter: (w) => w == null ? "eb-accounts-skip".tr() : w.wallet.name,
              getDescription: (w) => w == null ? "" : description(w.wallet),
              getEndInfo: (w) => w == null ? "" : _balanceText(context, w),
              onChanged: (w) => popRoute(
                context,
                w == null ? const EbAccountChoice.skip() : choiceFor(w.wallet),
              ),
            ),
            if (snapshot.hasData && wallets.isEmpty)
              NoResults(message: "no-accounts-found".tr()),
          ],
        );
      },
    );
  }
}

// The chosen Cashcaval account on a bank account's card: its color, name and balance, with a chevron
// that opens the picker.
class BankAccountChoiceRow extends StatelessWidget {
  const BankAccountChoiceRow({
    required this.choice,
    required this.externals,
    required this.onTap,
    super.key,
  });

  final EbAccountChoice choice;
  final List<ExternalAccount> externals;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    String? walletPk = choice.walletPk ??
        externals.where((x) => x.externalAccountPk == choice.externalAccountPk).firstOrNull?.walletFk;
    return StreamBuilder<List<WalletWithDetails>>(
      stream: database.watchAllWalletsWithDetails(),
      builder: (context, snapshot) {
        WalletWithDetails? w =
            (snapshot.data ?? const []).where((w) => w.wallet.walletPk == walletPk).firstOrNull;
        String title = w == null ? "eb-accounts-skip".tr() : w.wallet.name;
        return Tappable(
          color: Theme.of(context).colorScheme.secondaryContainer.withValues(alpha: 0.5),
          borderRadius: 14,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                // The dot takes a radio button's width, so the name starts where the names
                // in the picker do. It sits level with the capitals of the name.
                Container(
                  width: 18,
                  alignment: Alignment.center,
                  child: Transform.translate(
                    offset: Offset(0, textFontCapOffset(context, 16)),
                    child: Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: w == null ? null : walletRadioColor(context, w.wallet),
                        border: w == null
                            ? Border.all(color: externalSecondaryText(context), width: 2)
                            : null,
                      ),
                    ),
                  ),
                ),
                SizedBox(width: 12),
                // The name and the balance share a size, so they share a baseline too.
                Expanded(child: TextFont(text: title, fontSize: 16, maxLines: 2)),
                if (w != null) ...[
                  SizedBox(width: 8),
                  TextFont(
                    text: _balanceText(context, w),
                    fontSize: 16,
                    textColor: externalSecondaryText(context),
                  ),
                ],
                if (onTap != null)
                  Icon(Icons.chevron_right_rounded, color: externalSecondaryText(context)),
              ],
            ),
          ),
        );
      },
    );
  }
}

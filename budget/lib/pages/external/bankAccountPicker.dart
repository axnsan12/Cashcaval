import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/enableBanking/client.dart';
import 'package:budget/struct/external/enableBanking/ebConsent.dart';
import 'package:budget/struct/external/iban.dart' show groupIban;
import 'package:budget/widgets/accountPicker.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Where one bank account goes on the accounts page (EA-14): one of Cashcaval's accounts, picked in the
// account picker, or Don't Link, which is the picker's first row. The bank account links to the picked
// account's external account, which linking creates when the account has none.

// Opens the picker for `bankAccount`. It leaves out the accounts that the `others` of the login go to, because a
// Cashcaval account mirrors one bank account. Returns the choice, or null when the user closed the sheet.
Future<EbAccountChoice?> openBankAccountPicker(
  BuildContext context, {
  required EbAccount bankAccount,
  required String bankName,
  required EbAccountChoice current,
  required List<ExternalAccount> externals,
  required Iterable<EbAccountChoice> others,
}) async {
  Set<String?> taken = {for (EbAccountChoice c in others) _walletPkOf(c, externals)};
  String? currency = bankAccount.currency?.toLowerCase();
  bool sameCurrency(TransactionWallet wallet) =>
      currency == null || (wallet.currency ?? "").toLowerCase() == currency;
  String? currentWalletPk = _walletPkOf(current, externals);
  EbAccountChoice? picked;
  await openAccountPicker(
    context,
    () => AccountPicker(
      subtitleWidget: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFont(text: bankAccount.displayName ?? bankName, fontSize: 15, maxLines: 3),
          if (bankAccount.iban != null) BankIban(iban: bankAccount.iban!, fontSize: 15),
        ],
      ),
      noAccountLabel: "eb-accounts-skip".tr(),
      // Accounts in the bank account's currency come first.
      accounts: (all) => [
        for (bool same in const [true, false])
          ...all.where((wallet) => sameCurrency(wallet) == same && !taken.contains(wallet.walletPk)),
      ],
      // Notes an account in another currency than the bank account's.
      getDescription: (wallet) => sameCurrency(wallet)
          ? null
          : "eb-pick-other-currency".tr(args: [(wallet.currency ?? "").toUpperCase()]),
      getSelected: (wallet) =>
          wallet == null ? current.skips : wallet.walletPk == currentWalletPk,
      onSelect: (wallet) => picked = _choiceFor(wallet, externals),
    ),
  );
  return picked;
}

// The full IBAN of a bank account, on lines of its own that break only between its groups of four. The user compares it
// with the bank's app to tell the accounts of a login apart. Every other page masks it (`maskIban`).
class BankIban extends StatelessWidget {
  const BankIban({required this.iban, required this.fontSize, this.textColor, super.key});

  final String iban;
  final double fontSize;
  final Color? textColor;

  @override
  Widget build(BuildContext context) => TextFont(
        text: groupIban(iban),
        fontSize: fontSize,
        // The longest IBAN at the largest text takes fewer.
        maxLines: 8,
        textColor: textColor,
      );
}

// Returns the Cashcaval account that a choice points at.
String? _walletPkOf(EbAccountChoice choice, List<ExternalAccount> externals) =>
    choice.walletPk ??
    externals
        .where((x) => x.externalAccountPk == choice.externalAccountPk)
        .firstOrNull
        ?.walletFk;

EbAccountChoice _choiceFor(TransactionWallet? wallet, List<ExternalAccount> externals) {
  if (wallet == null) return const EbAccountChoice.skip();
  ExternalAccount? external =
      externals.where((x) => x.walletFk == wallet.walletPk).firstOrNull;
  return external != null
      ? EbAccountChoice.link(external.externalAccountPk)
      : EbAccountChoice.newOn(wallet.walletPk);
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
    String? walletPk = _walletPkOf(choice, externals);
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
                        color: w == null ? null : accountMarkColor(context, w.wallet),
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
                    text: accountBalanceText(
                      Provider.of<AllWallets>(context),
                      w.wallet,
                      w.totalSpent ?? 0,
                    ),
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

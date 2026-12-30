import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/external/externalAccountsPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/homePage/homeExternalData.dart';
import 'package:budget/struct/external/accountOrder.dart';
import 'package:budget/struct/external/balanceDue.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/widgets/accountCard.dart';
import 'package:budget/widgets/balanceCheckCard.dart';
import 'package:budget/widgets/balanceDueMark.dart';
import 'package:budget/widgets/balanceNumbersCard.dart' show balanceAmber;
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/keepAliveClientMixin.dart';
import 'package:budget/widgets/util/rememberedSpace.dart';
import 'package:budget/widgets/walletEntry.dart' show AmountAccount;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// The home section with a card per external account (EA-58,
/// docs/features/external-accounts.md §5.1), drawn like the accounts of
/// HomePageWalletSwitcher with a bank icon in the place of the color. Edit Home sets their order
/// (docs/features/balance-checks.md, BC-12). The row ends with a card that links another account.
/// While there is no external account to show, the section takes no space: the
/// review queue's section then invites the user to link one. While the accounts
/// load, it keeps the space of the last time.
///
/// Like the accounts, an external account whose Cashcaval account is archived
/// stays off the home page.
class HomePageExternalAccounts extends StatefulWidget {
  const HomePageExternalAccounts({super.key});

  @override
  State<HomePageExternalAccounts> createState() =>
      _HomePageExternalAccountsState();
}

class _HomePageExternalAccountsState extends State<HomePageExternalAccounts>
    with HomeExternalDataState {
  @override
  Widget build(BuildContext context) => RememberedSpace(
        id: "home-external-accounts",
        margin: const EdgeInsetsDirectional.only(start: 13, end: 13, bottom: 13),
        child: externalData == null ? null : _cards(context, externalData!),
      );

  Widget _cards(BuildContext context, HomeExternalData loaded) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    List<ReviewAccountQueue> shown = [
      for (ReviewAccountQueue q in orderedExternalAccounts(
          loaded.queues.queues, externalAccountsOrder(), wallets.indexedByPk, loaded.dues))
        if (wallets.indexedByPk[q.account.walletFk]?.archived != true) q,
    ];
    if (shown.isEmpty) return SizedBox.shrink();
    return KeepAliveClientMixin(
      child: Padding(
        padding: const EdgeInsetsDirectional.only(bottom: 13),
        child: AccountCardRow(
          children: [
            for (ReviewAccountQueue q in shown)
              HomeExternalAccountCard(
                key: ValueKey(
                    "home-external-account-" + q.account.externalAccountPk),
                account: q.account,
                queue: q.queue,
                check: loaded.checks[q.account.externalAccountPk]!,
                due: loaded.dues[q.account.externalAccountPk],
                wallet: wallets.indexedByPk[q.account.walletFk],
              ),
            AccountAddCard(
              key: const ValueKey("home-external-account-link"),
              width: MediaQuery.textScalerOf(context).scale(130),
              label: "external-account-link-action".tr(),
              labelMaxLines: 2,
              icon:
                  externalIcon(Icons.add_outlined, Icons.add_rounded),
              onTap: () => linkExternalAccountToWallet(context, {
                for (ExternalAccount a in loaded.queues.accounts.values)
                  a.walletFk,
              }),
            ),
          ],
        ),
      ),
    );
  }
}

/// The card of one external account: its name, the bank's balance as the
/// balance check has it, and one line of status. External accounts have no
/// color of their own. A bank icon stands in the place of the dot, which tells the
/// card from that of a Cashcaval account with the same name. A tap opens the
/// account's page.
class HomeExternalAccountCard extends StatelessWidget {
  const HomeExternalAccountCard({
    required this.account,
    required this.queue,
    required this.check,
    required this.due,
    required this.wallet,
    super.key,
  });

  final ExternalAccount account;
  final ReviewQueue queue;
  final BalanceCheck check;
  // When its balance is due to be checked.
  final BalanceDue? due;
  // The Cashcaval account it is linked to.
  final TransactionWallet? wallet;

  // The part of the screen's width that the status leaves free, so that the row shows it goes on.
  static const double _nextCardWidth = 48;

  // Whether a clock stands beside the amount. The triangle and the difference in the status are more urgent.
  bool get _isDue =>
      check.kind != BalanceCheckKind.difference &&
      check.transactionsMatch &&
      (due?.isDue(DateTime.now()) ?? false);

  // The status: rows to review first, then what is wrong with the balance, then that its check is due, then that it
  // matches or the day of the last balance. Without a balance, whether the account has transactions yet.
  (String, Color?) _status(BuildContext context) {
    if (queue.badgeCount > 0) {
      return (externalCount("review-count", queue.badgeCount), null);
    }
    if (_isDue) return ("balance-check-due".tr(), balanceAmber(context));
    if (check.kind == BalanceCheckKind.ok ||
        check.kind == BalanceCheckKind.difference ||
        !check.transactionsMatch) {
      return balanceCheckLineOf(context, account, check)!;
    }
    BalanceRowInput? last = check.basis;
    if (last != null) {
      return (
        "external-home-balance-from".tr(args: [balanceDayText(last.referenceDate)]),
        null,
      );
    }
    return (
      queue.state.transactions.isNotEmpty
          ? "review-home-all-clear".tr()
          : "external-account-no-transactions".tr(),
      null,
    );
  }

  @override
  Widget build(BuildContext context) {
    double? balance = check.expected;
    var (String line, Color? lineColor) = _status(context);
    Widget withClock(Widget amount) => !_isDue
        ? amount
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              amount,
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 4),
                child: BalanceDueIcon(
                  key: ValueKey("home-external-due-" + account.externalAccountPk),
                  message: balanceLastCheckedText(due!),
                ),
              ),
            ],
          );
    return AccountCard(
      name: account.name,
      topIcon: externalSourceKindIcon(ExternalSourceKind.psd2),
      maxLineWidth: MediaQuery.sizeOf(context).width -
          _nextCardWidth -
          AccountCard.extraWidth,
      amount: withClock(balance == null
          ? TextFont(
              text: "external-home-no-balance".tr(),
              fontSize: 17,
              textColor: getColor(context, "black").withValues(alpha: 0.65),
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AmountAccount(
                  walletWithDetails: WalletWithDetails(
                    wallet: _amountWallet,
                    totalSpent: balance,
                  ),
                  textAlign: TextAlign.start,
                  fontSize: 17,
                ),
                // The external transactions don't add up to the balances. The status below can be about
                // something else.
                if (!check.transactionsMatch)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(start: 4),
                    child: BalanceWarningIcon(
                      key: ValueKey("transactions-mismatch-mark-" +
                          account.externalAccountPk),
                      message: externalCount("balance-lines-off",
                          check.lines!.differing.length),
                    ),
                  ),
              ],
            )),
      line: line,
      lineColor: lineColor,
      openPage: ExternalAccountPage(
        externalAccountPk: account.externalAccountPk,
        initialAccount: account,
      ),
      onTap: (openContainer) => openContainer(),
    );
  }

  // The account that formats the balance: the linked one's decimals with the external account's
  // currency.
  TransactionWallet get _amountWallet => TransactionWallet(
        walletPk: account.walletFk,
        name: account.name,
        dateCreated: account.dateCreated,
        order: account.order,
        currency: account.currency,
        decimals: wallet?.decimals ?? 2,
        archived: false,
      );
}

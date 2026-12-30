import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/pages/external/addSourceSheet.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/linkExternalAccountSheet.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/widgets/balanceNumbersCard.dart' show LinkedAccountName;
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/whenPageOpened.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Every external account with the Cashcaval account it mirrors, its sources and its status (EA-04),
// then Add Shadow Account. A card on top counts the rows to review and opens the combined queue.
class ExternalAccountsPage extends StatelessWidget {
  const ExternalAccountsPage({this.addAccount = false, super.key});

  // Whether the page starts Add Shadow Account by itself once it is open.
  final bool addAccount;

  @override
  Widget build(BuildContext context) {
    return PageFramework(
      title: "external-accounts".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [ExternalAccountsList(addAccount: addAccount)],
    );
  }
}

// Picks a Cashcaval account that has no external account yet and opens the link sheet for it. Returns the new
// external account, or null when the user stops. `forStatement` is that of openLinkExternalAccountSheet.
Future<ExternalAccount?> linkExternalAccountToWallet(
  BuildContext context,
  Set<String> linkedWalletPks, {
  bool forStatement = false,
}) async {
  AllWallets wallets = Provider.of<AllWallets>(context, listen: false);
  if (wallets.list.every((w) => linkedWalletPks.contains(w.walletPk))) {
    openSnackbar(
      SnackbarMessage(
        title: "external-account-all-linked".tr(),
        icon: externalLinkIcon(),
      ),
    );
    return null;
  }
  TransactionWallet? wallet = await selectWalletPopup(
    context,
    removeWalletPks: linkedWalletPks.toList(),
    subtitle: "external-account-pick-wallet".tr(),
    allowEditWallet: false,
  );
  if (wallet == null || !context.mounted) return null;
  return openLinkExternalAccountSheet(
    context,
    wallet,
    forStatement: forStatement,
  );
}

// Asks which of `accounts` gets another source, and opens its page with Add Source on top.
Future<void> addSourceToPickedAccount(
  BuildContext context,
  List<ExternalAccount> accounts,
) async {
  AllWallets wallets = Provider.of<AllWallets>(context, listen: false);
  dynamic picked = await openBottomSheet(
    context,
    PopupFramework(
      title: "external-account-add-source".tr(),
      subtitle: "select-account".tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (ExternalAccount account in accounts)
            Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 8),
              child: ExternalOutlinedRow(
                icon: externalIcon(
                  Icons.account_balance_outlined,
                  Icons.account_balance_rounded,
                ),
                title: account.name,
                description: switch (wallets.indexedByPk[account.walletFk]) {
                  null => null,
                  TransactionWallet wallet =>
                    LinkedAccountName(wallet: wallet, arrow: false),
                },
                onTap: () => popRoute(context, account),
              ),
            ),
        ],
      ),
    ),
  );
  if (picked is! ExternalAccount || !context.mounted) return;
  await pushRoute(
    context,
    ExternalAccountPage(
      externalAccountPk: picked.externalAccountPk,
      initialAccount: picked,
      addSource: true,
    ),
  );
}

class ExternalAccountsList extends StatefulWidget {
  const ExternalAccountsList({this.addAccount = false, super.key});

  final bool addAccount;

  @override
  State<ExternalAccountsList> createState() => _ExternalAccountsListState();
}

class _ExternalAccountsListState extends State<ExternalAccountsList> {
  late final Stream<List<ExternalAccount>> accounts = database
      .externalAccountsDao
      .watchAccounts();

  @override
  void initState() {
    super.initState();
    if (!widget.addAccount) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) whenPageOpened(context, addAccount);
    });
  }

  Future<void> addAccount() async {
    List<ExternalAccount> list =
        await database.externalAccountsDao.getAccounts();
    if (!mounted) return;
    await linkExternalAccountToWallet(context, {
      for (ExternalAccount account in list) account.walletFk,
    });
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<ExternalAccount>>(
      stream: accounts,
      builder: (context, snapshot) {
        List<ExternalAccount> list = snapshot.data ?? const [];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (list.isNotEmpty) ExternalReviewAllCard(),
            if (snapshot.hasData && list.isEmpty)
              const _NoExternalAccounts(),
            for (ExternalAccount account in list)
              ExternalAccountCard(account: account),
            Padding(
              padding: const EdgeInsetsDirectional.only(
                start: 13,
                end: 13,
                top: 8,
                bottom: 20,
              ),
              child: ExternalOutlinedRow(
                key: const ValueKey("external-accounts-link"),
                icon: externalIcon(
                  Icons.add_outlined,
                  Icons.add_rounded,
                ),
                title: "external-account-link-action".tr(),
                onTap: () => linkExternalAccountToWallet(context, {
                  for (ExternalAccount account in list) account.walletFk,
                }),
              ),
            ),
          ],
        );
      },
    );
  }
}

// Says what an external account is, while there is none, and names the ways to fill one.
class _NoExternalAccounts extends StatelessWidget {
  const _NoExternalAccounts();

  @override
  Widget build(BuildContext context) {
    Color secondary = externalSecondaryText(context);
    return Padding(
      key: const ValueKey("external-accounts-empty"),
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFont(
            text: "external-account-list-empty".tr(),
            fontSize: 15,
            maxLines: 10,
            textColor: secondary,
          ),
          SizedBox(height: 14),
          TextFont(
            text: "external-link-first-source".tr(),
            fontSize: 15,
            fontWeight: FontWeight.bold,
            maxLines: 2,
          ),
          SizedBox(height: 4),
          for (ExternalSourceKind kind in waysToFillExternalAccount)
            if (kind != ExternalSourceKind.api)
              Padding(
                padding: const EdgeInsetsDirectional.symmetric(vertical: 5),
                child: Row(
                  children: [
                    Icon(externalSourceKindIcon(kind), size: 20, color: secondary),
                    SizedBox(width: 12),
                    Expanded(
                      child: TextFont(
                        text: externalWayToFill(kind),
                        fontSize: 15,
                        maxLines: 3,
                      ),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}

import 'package:budget/database/tables.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/linkExternalAccountSheet.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Every external account with the Cashcaval account it mirrors, its sources and its status (EA-04),
// then Link External Account. A card on top counts the rows to review and opens the combined queue.
class ExternalAccountsPage extends StatelessWidget {
  const ExternalAccountsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return PageFramework(
      title: "external-accounts".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [ExternalAccountsList()],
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

class ExternalAccountsList extends StatefulWidget {
  const ExternalAccountsList({super.key});

  @override
  State<ExternalAccountsList> createState() => _ExternalAccountsListState();
}

class _ExternalAccountsListState extends State<ExternalAccountsList> {
  late final Stream<List<ExternalAccount>> accounts = database
      .externalAccountsDao
      .watchAccounts();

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
              Padding(
                padding: const EdgeInsetsDirectional.symmetric(
                  horizontal: 18,
                  vertical: 8,
                ),
                child: TextFont(
                  key: const ValueKey("external-accounts-empty"),
                  text: "external-account-list-empty".tr(),
                  fontSize: 15,
                  maxLines: 6,
                  textColor: externalSecondaryText(context),
                ),
              ),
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
                  Icons.add_link_outlined,
                  Icons.add_link_rounded,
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

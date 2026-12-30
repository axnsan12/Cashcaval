import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/modified/reorderable_list.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/pages/external/addSourceSheet.dart';
import 'package:budget/pages/external/balanceChecksPage.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/linkExternalAccountSheet.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/pages/homePage/homeExternalData.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/widgets/balanceNumbersCard.dart' show LinkedAccountName;
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/whenPageOpened.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide SliverReorderableList;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:provider/provider.dart';

// Every external account with the Cashcaval account it mirrors, its sources and its status (EA-04),
// then Add Shadow Account. Two cards on top open Balance Checks and the combined queue, with what waits there. The other
// cards have the drag handle of Edit Accounts. Their order is the custom one of the home page (docs/features/balance-checks.md, BC-13).
class ExternalAccountsPage extends StatefulWidget {
  const ExternalAccountsPage({this.addAccount = false, super.key});

  // Whether the page starts Add Shadow Account by itself once it is open.
  final bool addAccount;

  @override
  State<ExternalAccountsPage> createState() => _ExternalAccountsPageState();
}

class _ExternalAccountsPageState extends State<ExternalAccountsPage> {
  late final StreamSubscription<List<ExternalAccount>> watch;
  // Null until they are loaded.
  List<ExternalAccount>? accounts;
  bool dragging = false;

  @override
  void initState() {
    super.initState();
    watch = database.externalAccountsDao.watchAccounts().listen((loaded) {
      if (mounted) setState(() => accounts = loaded);
    });
    if (!widget.addAccount) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) whenPageOpened(context, addAccount);
    });
  }

  @override
  void dispose() {
    watch.cancel();
    super.dispose();
  }

  Future<void> addAccount() async {
    List<ExternalAccount> list =
        await database.externalAccountsDao.getAccounts();
    if (!mounted) return;
    await linkExternalAccountToWallet(context, {
      for (ExternalAccount account in list) account.walletFk,
    });
  }

  Future<bool> reorder(int from, int to) async {
    List<ExternalAccount> moved = [...accounts!];
    moved.insert(from < to ? to - 1 : to, moved.removeAt(from));
    // The card stays where it was dropped while the order is written.
    setState(() => accounts = moved);
    await database.externalAccountsDao.reorderAccounts([
      for (ExternalAccount account in moved) account.externalAccountPk,
    ]);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    List<ExternalAccount> list = accounts ?? const [];
    return PageFramework(
      title: "external-accounts".tr(),
      dragDownToDismiss: true,
      dragDownToDismissEnabled: !dragging,
      horizontalPaddingConstrained: true,
      slivers: [
        SliverToBoxAdapter(
          child: accounts == null
              ? null
              : list.isEmpty
                  ? const _NoExternalAccounts()
                  : const _WaitingCards(),
        ),
        SliverReorderableList(
          itemCount: list.length,
          itemBuilder: (context, index) => ExternalAccountCard(
            key: ValueKey(list[index].externalAccountPk),
            account: list[index],
            reorderIndex: list.length > 1 ? index : null,
          ),
          onReorderStart: (_) {
            HapticFeedback.heavyImpact();
            setState(() => dragging = true);
          },
          onReorderEnd: (_) => setState(() => dragging = false),
          onReorder: reorder,
        ),
        SliverToBoxAdapter(
          child: Padding(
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
        ),
      ],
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

// How many balances are due to be checked, and how many rows of the bank's wait for review, beside each other.
class _WaitingCards extends StatefulWidget {
  const _WaitingCards();

  @override
  State<_WaitingCards> createState() => _WaitingCardsState();
}

class _WaitingCardsState extends State<_WaitingCards> with HomeExternalDataState {
  Widget _card({
    required String key,
    required String title,
    required String subtitle,
    required Widget page,
  }) =>
      Tappable(
        key: ValueKey(key),
        color: externalCardFill(context),
        borderRadius: 15,
        onTap: () => pushRoute(context, page),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(15, 12, 8, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    TextFont(text: title, fontSize: 16, fontWeight: FontWeight.bold, maxLines: 2),
                    TextFont(
                      text: subtitle,
                      fontSize: 13,
                      maxLines: 2,
                      textColor: externalSecondaryText(context),
                    ),
                  ],
                ),
              ),
              Icon(
                externalIcon(Icons.chevron_right_outlined, Icons.chevron_right_rounded),
                color: Theme.of(context).colorScheme.secondary,
              ),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    HomeExternalData? data = externalData;
    if (data == null) return SizedBox.shrink();
    DateTime now = DateTime.now();
    int due = data.dues.values.where((due) => due.isDue(now)).length;
    int rows = data.queues.badgeCount;
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 4),
      child: ExternalButtonRow(
        children: [
          _card(
            key: "external-balance-checks",
            title: due == 0 ? "balance-checks-none-due".tr() : externalCount("balance-checks-due", due),
            subtitle: "balance-checks".tr(),
            page: const BalanceChecksPage(),
          ),
          _card(
            key: "external-review-all",
            title: rows == 0 ? "external-review-none".tr() : rows.toString(),
            subtitle: "external-review-waiting".tr(),
            page: ReviewQueuePage(),
          ),
        ],
      ),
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

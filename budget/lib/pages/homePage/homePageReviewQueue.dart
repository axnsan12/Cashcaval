import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalAccountsPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/pages/homePage/homeExternalData.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/externalMatchCard.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/keepAliveClientMixin.dart';
import 'package:budget/widgets/util/rememberedSpace.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// How many suggestion cards the home section can show under its summary. The
/// rest wait in Review All.
const List<int> homeReviewQueueCardCounts = [0, 1, 3];

int homeReviewQueueCardCount() {
  dynamic stored = appStateSettings["homeReviewQueueCards"];
  return homeReviewQueueCardCounts.contains(stored) ? stored as int : 1;
}

/// The home section for the external accounts (docs/features/external-accounts.md
/// §5.6). While something waits in the review queue, it shows a summary with the
/// count and the segments, and the newest suggestions as the review queue's own
/// cards. A tap on the summary or on Review All opens the combined queue.
///
/// While nothing needs review, it states how many balances differ, or else how
/// many match, and opens the Shadow Accounts list. While no external
/// account is linked, it invites the user to link one and opens that same
/// (empty) list. With Hide When Empty (docs/features/balance-checks.md, BC-15), it
/// takes no space in both cases. While the queue loads, it keeps the space of the last time.
class HomePageReviewQueue extends StatefulWidget {
  const HomePageReviewQueue({super.key});

  @override
  State<HomePageReviewQueue> createState() => _HomePageReviewQueueState();
}

class _HomePageReviewQueueState extends State<HomePageReviewQueue>
    with HomeExternalDataState {
  /// A card that opens the Shadow Accounts list.
  Widget _shortcut({
    required Key key,
    required IconData icon,
    required String title,
    String? subtitle,
    Color? iconColor,
  }) {
    return KeepAliveClientMixin(
      child: Padding(
        padding: const EdgeInsetsDirectional.only(bottom: 9),
        child: ExternalCard(
          key: key,
          onTap: () => pushRoute(context, ExternalAccountsPage()),
          child: Row(
            children: [
              Icon(icon, size: 26, color: iconColor),
              SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFont(
                      text: title,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      maxLines: 3,
                    ),
                    if (subtitle != null)
                      TextFont(
                        text: subtitle,
                        fontSize: 13,
                        maxLines: 3,
                        textColor: externalSecondaryText(context),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => RememberedSpace(
        id: "home-review-queue",
        margin: const EdgeInsetsDirectional.only(start: 13, end: 13, bottom: 9),
        child: externalData == null ? null : _section(context, externalData!),
      );

  Widget _section(BuildContext context, HomeExternalData home) {
    ReviewQueues loaded = home.queues;
    if (loaded.badgeCount == 0 && appStateSettings["homeReviewQueueHideEmpty"] == true)
      return SizedBox.shrink();
    if (loaded.queues.isEmpty) return _shortcut(
      key: const ValueKey("home-review-queue-link"),
      icon: Icons.account_balance_outlined,
      title: "review-home-link".tr(),
      subtitle: "review-home-link-description".tr(),
    );
    if (loaded.badgeCount == 0) {
      // The accounts that the home page shows cards for.
      Map<String, TransactionWallet> wallets = Provider.of<AllWallets>(context).indexedByPk;
      List<BalanceCheck> checks = [
        for (ReviewAccountQueue q in loaded.queues)
          if (wallets[q.account.walletFk]?.archived != true) q.queue.balances.check,
      ];
      int matching = checks.where((check) => check.allMatch).length;
      int differing = checks
          .where((check) =>
              check.kind == BalanceCheckKind.difference || !check.transactionsMatch)
          .length;
      if (differing > 0) return _shortcut(
        key: const ValueKey("home-review-queue-differs"),
        icon: Icons.warning_amber_rounded,
        iconColor: getColor(context, "warningOrange"),
        title: externalCount("review-home-balance-differs", differing),
        subtitle: matching > 0 ? externalCount("review-home-others-match", matching) : null,
      );
      return _shortcut(
        key: const ValueKey("home-review-queue-clear"),
        icon: Icons.check_circle_outline_rounded,
        iconColor: getColor(context, "incomeAmount"),
        title: matching > 0
            ? externalCount("review-home-balance-matches", matching)
            : "review-home-all-clear".tr(),
        subtitle: externalCount(
          "review-home-in-accounts",
          matching > 0 ? matching : loaded.queues.length,
        ),
      );
    }
    int count = loaded.badgeCount;
    int accounts = loaded.queues.where((q) => q.queue.badgeCount > 0).length;
    String summary = reviewSummaryLine(
      loaded.countOf(ReviewSegment.suggested),
      loaded.countOf(ReviewSegment.unmatched),
      loaded.countOf(ReviewSegment.conflicts),
    );
    List<(ReviewAccountQueue, SuggestionCard)> cards = loaded.suggested;
    void open() => pushRoute(context, ReviewQueuePage());
    return KeepAliveClientMixin(
      child: Padding(
        padding: const EdgeInsetsDirectional.only(bottom: 9),
        child: Column(
          children: [
            ExternalCard(
              key: const ValueKey("home-review-queue"),
              onTap: open,
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextFont(
                          text: externalCount("review-count", count),
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          maxLines: 2,
                        ),
                        TextFont(
                          text: [
                            externalCount("review-in-accounts", accounts),
                            if (summary.isNotEmpty) summary,
                          ].join(" · "),
                          fontSize: 13,
                          maxLines: 3,
                          textColor: externalSecondaryText(context),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(width: 10),
                  Button(
                    key: const ValueKey("home-review-queue-open"),
                    label: "review-all".tr(),
                    fontSize: 14,
                    padding: const EdgeInsetsDirectional.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                    onTap: open,
                  ),
                ],
              ),
            ),
            for ((ReviewAccountQueue, SuggestionCard) c
                in cards.take(homeReviewQueueCardCount()))
              ExternalSuggestionCard(
                key: ValueKey("home-review-card-" + c.$2.id),
                card: c.$2,
                account: c.$1.account,
                statementExtension: c.$1.statementExtension,
                kindHint: c.$1.kindHints[c.$2.row.pk],
                otherAccount: c.$2.otherExternal == null
                    ? null
                    : loaded.accounts[c.$2.otherExternal!.externalAccountFk],
                otherStatementExtension: c.$1.otherStatementExtensionOf(c.$2),
              ),
          ],
        ),
      ),
    );
  }
}

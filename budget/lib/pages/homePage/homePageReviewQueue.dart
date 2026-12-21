import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalAccountsPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/externalMatchCard.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/keepAliveClientMixin.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

/// How many suggestion cards the home section shows under its summary. The
/// rest wait in Review All.
const int homeReviewQueueCardCount = 1;

/// The home section for the external accounts (docs/features/external-accounts.md
/// §5.6). While something waits in the review queue, it shows a summary with the
/// count and the segments, and the newest suggestion as the review queue's own
/// card. A tap on the summary or on Review All opens the combined queue.
///
/// While nothing needs review, it states how many external accounts have a
/// matching balance and opens the External Accounts list. While no external
/// account is linked, it invites the user to link one and opens that same
/// (empty) list. It takes no space while the queue is loading.
class HomePageReviewQueue extends StatefulWidget {
  const HomePageReviewQueue({super.key});

  @override
  State<HomePageReviewQueue> createState() => _HomePageReviewQueueState();
}

/// What the section reads: the queues, and the number of accounts whose balance
/// matches. The balances are read only while nothing needs review.
class _HomeReviewData {
  _HomeReviewData(this.queues, this.balancesMatching);

  final ReviewQueues queues;
  final int balancesMatching;
}

Future<_HomeReviewData> _loadHomeReview() async {
  ReviewQueues queues = await loadReviewQueues(database);
  int matching = 0;
  if (queues.badgeCount == 0) {
    for (ReviewAccountQueue q in queues.queues) {
      BalanceCheckData balance = await loadBalanceCheck(database, q.account);
      if (balance.check.kind == BalanceCheckKind.ok) matching++;
    }
  }
  return _HomeReviewData(queues, matching);
}

class _HomePageReviewQueueState extends State<HomePageReviewQueue> {
  _HomeReviewData? data;

  late final ExternalReviewWatch<_HomeReviewData> watch = ExternalReviewWatch(
    load: _loadHomeReview,
    onData: (loaded) {
      if (mounted) setState(() => data = loaded);
    },
    alsoWatch: [
      database.externalSources,
      database.externalBalances,
      database.externalBalanceOffsets,
      database.wallets,
    ],
  );

  @override
  void initState() {
    super.initState();
    watch.start();
  }

  @override
  void dispose() {
    watch.dispose();
    super.dispose();
  }

  /// A card that opens the External Accounts list.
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
  Widget build(BuildContext context) {
    _HomeReviewData? home = data;
    if (home == null) return SizedBox.shrink();
    ReviewQueues loaded = home.queues;
    if (loaded.queues.isEmpty) return _shortcut(
      key: const ValueKey("home-review-queue-link"),
      icon: Icons.account_balance_outlined,
      title: "review-home-link".tr(),
      subtitle: "review-home-link-description".tr(),
    );
    if (loaded.badgeCount == 0) {
      int matching = home.balancesMatching;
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
    List<(ReviewAccountQueue, SuggestionCard)> cards = [
      for (ReviewAccountQueue q in loaded.queues)
        for (SuggestionCard c in q.queue.suggested) (q, c),
    ]..sort((a, b) => b.$2.row.x.eventDate.compareTo(a.$2.row.x.eventDate));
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
                in cards.take(homeReviewQueueCardCount))
              ExternalSuggestionCard(
                key: ValueKey("home-review-card-" + c.$2.row.pk),
                card: c.$2,
                account: c.$1.account,
                statementExtension: c.$1.statementExtension,
                kindHint: c.$1.kindHints[c.$2.row.pk],
                otherAccount: c.$2.otherExternal == null
                    ? null
                    : loaded.accounts[c.$2.otherExternal!.externalAccountFk],
              ),
          ],
        ),
      ),
    );
  }
}

import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/struct/databaseGlobal.dart';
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

/// The home section with what waits in the external accounts' review queue
/// (docs/features/external-accounts.md §5.6): a summary with the count and the
/// segments, and the newest suggestion as the review queue's own card. A tap
/// on the summary or on Review All opens the combined queue.
///
/// The section takes no space while no external account is linked, while the
/// queue is loading and while nothing needs review.
class HomePageReviewQueue extends StatefulWidget {
  const HomePageReviewQueue({super.key});

  @override
  State<HomePageReviewQueue> createState() => _HomePageReviewQueueState();
}

class _HomePageReviewQueueState extends State<HomePageReviewQueue> {
  ReviewQueues? data;

  late final ExternalReviewWatch<ReviewQueues> watch = ExternalReviewWatch(
    load: () => loadReviewQueues(database),
    onData: (loaded) {
      if (mounted) setState(() => data = loaded);
    },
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

  @override
  Widget build(BuildContext context) {
    ReviewQueues? loaded = data;
    if (loaded == null || loaded.badgeCount == 0) return SizedBox.shrink();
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

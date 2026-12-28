import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/balanceLineRow.dart' show slateBlue;
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/pages/external/typedTransactionSheet.dart' show openInsertTransaction;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/struct/external/slateHints.dart';
import 'package:budget/struct/external/slateStretch.dart';
import 'package:budget/struct/external/typedRows.dart' show insertedInto, missingFrom;
import 'package:budget/widgets/balanceCheckCard.dart';
import 'package:budget/widgets/balanceNumbersCard.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The review of what lies before a clean slate (docs/features/external-accounts.md §5.11): the row that opens
// it (EA-64), what the review queue shows above its segments (EA-65 to EA-67), and the card that suggests a
// clean slate in a long queue (EA-63).

// "Nov 30 – Dec 14", with the times when both clean slates are of one day, or "Before Dec 14" for the stretch
// that starts with the first external transaction.
String stretchTitle(SlateStretch stretch) {
  DateTime end = stretch.slate.time;
  DateTime? start = stretch.start?.time;
  if (start == null) return "slate-before".tr(args: [balanceDayText(end)]);
  if (dayNumber(start) == dayNumber(end)) {
    return externalDayAndTime(start) + " – " + getWordedTime(null, end);
  }
  return balanceDayText(start) + " – " + balanceDayText(end);
}

// Opens the review of the stretch before a clean slate.
Future<void> openStretchReview(
  BuildContext context,
  ExternalAccount account,
  String slateKey, {
  ReviewSegment? segment,
}) async {
  await pushRoute(
    context,
    ReviewQueuePage(
      externalAccountPk: account.externalAccountPk,
      beforeSlate: slateKey,
      initialSegment: segment,
    ),
  );
}

// The row that opens the review of the stretch before a clean slate: "Before Dec 14", and what is left there.
// Shows nothing while the stretch loads, and once its transactions explain all that they can.
class StretchRow extends StatefulWidget {
  const StretchRow({
    required this.account,
    required this.slateKey,
    this.horizontal = 18,
    this.onTap,
    this.onShown,
    super.key,
  });

  final ExternalAccount account;
  final String slateKey;
  final double horizontal;
  // Opens the review instead of the row itself.
  final VoidCallback? onTap;
  // Runs when the row first shows, for a sheet that has to grow with it.
  final VoidCallback? onShown;

  @override
  State<StretchRow> createState() => _StretchRowState();
}

class _StretchRowState extends State<StretchRow> {
  late ReviewQueue? queue = _last();

  late StreamSubscription<ReviewQueues> watch;

  ReviewQueue? _last() => ReviewStore.of(database)
      .last(accountPk: widget.account.externalAccountPk, beforeSlate: widget.slateKey)
      ?.queues
      .firstOrNull
      ?.queue;

  StreamSubscription<ReviewQueues> _watch() => ReviewStore.of(database)
          .watch(accountPk: widget.account.externalAccountPk, beforeSlate: widget.slateKey)
          .listen((queues) {
        ReviewQueue? loaded = queues.queues.firstOrNull?.queue;
        if (!mounted || identical(loaded, queue)) return;
        bool shown = _open(queue);
        setState(() => queue = loaded);
        if (!shown && _open(loaded)) widget.onShown?.call();
      });

  @override
  void initState() {
    super.initState();
    watch = _watch();
  }

  @override
  void didUpdateWidget(StretchRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.slateKey == widget.slateKey) return;
    watch.cancel();
    queue = _last();
    watch = _watch();
  }

  @override
  void dispose() {
    watch.cancel();
    super.dispose();
  }

  static bool _open(ReviewQueue? queue) =>
      queue != null && (queue.badgeCount > 0 || !queue.stretch!.explained);

  @override
  Widget build(BuildContext context) {
    if (!_open(queue)) return SizedBox.shrink();
    SlateStretch stretch = queue!.stretch!;
    return Tappable(
      key: ValueKey("slate-before-" + widget.slateKey),
      color: Colors.transparent,
      onTap: widget.onTap ?? () => openStretchReview(context, widget.account, widget.slateKey),
      child: Padding(
        padding: EdgeInsetsDirectional.symmetric(horizontal: widget.horizontal, vertical: 8),
        child: Row(
          children: [
            Icon(
              externalIcon(Icons.flag_outlined, Icons.flag_rounded),
              size: MediaQuery.textScalerOf(context).scale(20),
              color: slateBlue(context),
            ),
            SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(
                    text: "slate-before".tr(args: [balanceDayText(stretch.slate.time)]),
                    fontSize: 14,
                    maxLines: 2,
                  ),
                  TextFont(
                    key: const ValueKey("slate-before-facts"),
                    text: [
                      if (queue!.badgeCount > 0) externalCount("review-count", queue!.badgeCount),
                      if (stretch.differing > 0)
                        externalCount("balance-lines-off", stretch.differing),
                      // The amount stays on the line of its label.
                      if (stretch.correction != 0)
                        "slate-before-correction".tr(args: [
                          externalAmountText(context, stretch.correction, account: widget.account),
                        ]).replaceAll(" ", "\u00a0"),
                    ].join(" • "),
                    fontSize: 13,
                    maxLines: 3,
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
  }
}

// What the review of a stretch shows above its segments: the balance card as of the clean slate, the balances
// that don't match, and what to do once nothing is left to review.
class StretchHeader extends StatelessWidget {
  const StretchHeader({required this.account, required this.queue, super.key});

  final ExternalAccount account;
  final ReviewQueue queue;

  SlateStretch get stretch => queue.stretch!;

  // Asks before it removes the clean slate. Its balance stays, so the checks go on using it.
  Future<void> remove(BuildContext context) async {
    BalanceCheckData data = await loadBalanceCheck(database, account);
    BalanceLine? slate =
        data.reconciler.lines.lines.where((line) => line.row.key == stretch.key).firstOrNull;
    if (slate != null && context.mounted) {
      await openDeleteCleanSlate(context, data, slate.row, keepBalance: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    BalanceLine? start = stretch.start;
    bool reviewed = queue.suggestedCount + queue.unmatchedCount + queue.conflictCount == 0;
    List<BalanceLine> differing = stretch.data.reconciler.lines.differing.toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BalanceNumbersCard(
          data: stretch.data,
          stretch: stretch,
          onTap: () => openBalanceCheckPage(context, account, beforeSlate: stretch.key),
        ),
        if (!reviewed)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 4),
            child: TextFont(
              key: const ValueKey("slate-review-note"),
              text: "slate-review-note".tr(),
              fontSize: 13,
              maxLines: 4,
              textColor: externalSecondaryText(context),
            ),
          ),
        BalanceLinesOff(account: account, differing: differing, beforeSlate: stretch.key),
        if (reviewed && !stretch.explained)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 6),
            child: ExternalButtonRow(
              children: [
                Button(
                  key: const ValueKey("slate-review-insert"),
                  label: "balance-line-insert".tr(),
                  expandedLayout: true,
                  onTap: () => openInsertTransaction(
                    context,
                    account,
                    initial:
                        differing.isEmpty ? insertedInto(stretch) : missingFrom(differing.last),
                  ),
                ),
                Button(
                  key: const ValueKey("slate-review-check"),
                  label: "balance-check-title".tr(),
                  expandedLayout: true,
                  onTap: () => openBalanceCheckPage(context, account, beforeSlate: stretch.key),
                ),
              ],
            ),
          ),
        if (reviewed && stretch.explained) ...[
          if (stretch.correction == 0)
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 6),
              child: Button(
                key: const ValueKey("slate-remove"),
                label: "slate-remove".tr(),
                expandedLayout: true,
                onTap: () => remove(context),
              ),
            ),
          if (start != null && !start.row.startOnly)
            StretchRow(account: account, slateKey: start.row.key),
        ],
        SizedBox(height: 6),
      ],
    );
  }
}

// Suggests a clean slate in a long review queue: how much waits since when, Set a Clean Slate, and Hide, which
// is for good.
class SlateHintCard extends StatefulWidget {
  const SlateHintCard({required this.queues, required this.named, super.key});

  final List<ReviewAccountQueue> queues;
  // Whether the card names the account, because the queue holds several.
  final bool named;

  @override
  State<SlateHintCard> createState() => _SlateHintCardState();
}

class _SlateHintCardState extends State<SlateHintCard> {
  Future<void> hide(ExternalAccount account) async {
    await hideSlateHint(account.externalAccountPk);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    // One at a time, for the longest queue.
    (ReviewAccountQueue, DateTime)? longest;
    for (ReviewAccountQueue q in widget.queues) {
      if (slateHintHidden(q.account.externalAccountPk)) continue;
      DateTime? since = slateHintSince(q.queue);
      if (since == null) continue;
      if (longest == null || q.queue.badgeCount > longest.$1.queue.badgeCount) longest = (q, since);
    }
    if (longest == null) return SizedBox.shrink();
    ExternalAccount account = longest.$1.account;
    ColorScheme colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 4),
      child: Container(
        key: const ValueKey("slate-hint"),
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 15, vertical: 12),
        decoration: BoxDecoration(
          color: colors.secondaryContainer,
          borderRadius: BorderRadius.circular(15),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  externalIcon(Icons.flag_outlined, Icons.flag_rounded),
                  size: MediaQuery.textScalerOf(context).scale(20),
                  color: slateBlue(context),
                ),
                SizedBox(width: 10),
                Expanded(
                  child: TextFont(
                    text: [
                      if (widget.named) account.name,
                      externalCount("review-count", longest.$1.queue.badgeCount),
                      "balance-line-since".tr(args: [balanceDayText(longest.$2)]),
                    ].join(" • "),
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    maxLines: 3,
                    textColor: colors.onSecondaryContainer,
                  ),
                ),
              ],
            ),
            SizedBox(height: 3),
            TextFont(
              text: "slate-hint".tr(),
              fontSize: 13,
              maxLines: 4,
              textColor: colors.onSecondaryContainer.withValues(alpha: 0.75),
            ),
            SizedBox(height: 9),
            ExternalButtonRow(
              children: [
                Button(
                  key: const ValueKey("slate-hint-hide"),
                  label: "hide".tr(),
                  expandedLayout: true,
                  color: colors.onSecondaryContainer.withValues(alpha: 0.12),
                  textColor: colors.onSecondaryContainer,
                  onTap: () => hide(account),
                ),
                Button(
                  key: const ValueKey("slate-hint-set"),
                  label: "slate-set".tr(),
                  expandedLayout: true,
                  color: colors.primary,
                  textColor: colors.onPrimary,
                  onTap: () => openCleanSlateSheet(context, account),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

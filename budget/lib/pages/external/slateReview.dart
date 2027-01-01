import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/external/balanceLineRow.dart' show BalanceLineRow, openBalanceLineSheet, slateBlue;
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/recordBalanceSheet.dart';
import 'package:budget/pages/external/reviewActions.dart' show reviewSnackbar, runReviewAction;
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/pages/external/typedTransactionSheet.dart' show openInsertTransaction;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/struct/external/slateHints.dart';
import 'package:budget/struct/external/slateStretch.dart';
import 'package:budget/struct/external/typedRows.dart' show TypedTransaction, insertedInto, missingFrom;
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/balanceCheckCard.dart';
import 'package:budget/widgets/balanceNumbersCard.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The review of what lies before a clean slate (docs/features/external-accounts.md §5.11): the row that opens
// it (EA-64), what the review queue shows above its segments (EA-65 to EA-67), and the card that suggests a
// clean slate in a long queue (EA-63).

// The title of the stretch's page.
String stretchTitle(SlateStretch stretch) => titleOfStretch(stretch.start?.time, stretch.slate.time);

// "Nov 30 – Dec 14", only the times when both clean slates are of one day, or "Before Dec 14" for the stretch
// that starts with the first external transaction. A page shows only the first word of a title of more than 20
// characters, so the title has no year. The card below it has the whole date.
String titleOfStretch(DateTime? start, DateTime end) {
  String day(DateTime time) => getWordedDateShort(time, showTodayTomorrow: false);
  if (start == null) return "slate-before".tr(args: [day(end)]);
  if (dayNumber(start) == dayNumber(end)) {
    return getWordedTime(null, start) + " – " + getWordedTime(null, end);
  }
  return day(start) + " – " + day(end);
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

// The row that opens the review of the stretch before a clean slate: "Before Dec 14", and what is left there. Its eye
// button ignores the stretch: the row then goes, except from the clean slate's own sheet, where the same button takes that
// back. Shows nothing while the stretch loads, and once its transactions explain all that they can.
class StretchRow extends StatefulWidget {
  const StretchRow({
    required this.account,
    required this.slate,
    this.ownSheet = false,
    this.horizontal = 18,
    this.onTap,
    this.onShown,
    super.key,
  });

  final ExternalAccount account;
  final BalanceRowInput slate;
  // Whether it is in the sheet of `slate`, which tells of an ignored stretch too.
  final bool ownSheet;
  final double horizontal;
  // Opens the review instead of the row itself.
  final VoidCallback? onTap;
  // Runs when the row first shows, for a sheet that has to grow with it.
  final VoidCallback? onShown;

  @override
  State<StretchRow> createState() => _StretchRowState();
}

class _StretchRowState extends State<StretchRow> {
  late bool ignored = widget.slate.ignoresBefore;
  late ReviewQueue? queue = _last();
  // Whether the user has just taken the mark off. The row then stays while the stretch loads.
  bool restored = false;
  // Null while the stretch is ignored, so that nothing works it out.
  StreamSubscription<ReviewQueues>? watch;

  String get slateKey => widget.slate.key;

  ReviewQueue? _last() => ReviewStore.of(database)
      .last(accountPk: widget.account.externalAccountPk, beforeSlate: slateKey)
      ?.queues
      .firstOrNull
      ?.queue;

  void _start() {
    if (ignored) return;
    watch = ReviewStore.of(database)
        .watch(accountPk: widget.account.externalAccountPk, beforeSlate: slateKey)
        .listen((queues) {
      ReviewQueue? loaded = queues.queues.firstOrNull?.queue;
      if (!mounted || identical(loaded, queue)) return;
      bool shown = _open(queue);
      setState(() => queue = loaded);
      if (!shown && _open(loaded)) widget.onShown?.call();
    });
  }

  void _restart({required bool ignored}) {
    watch?.cancel();
    watch = null;
    this.ignored = ignored;
    queue = _last();
    _start();
  }

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(StretchRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.slate.key == slateKey && oldWidget.slate.ignoresBefore == widget.slate.ignoresBefore) return;
    _restart(ignored: widget.slate.ignoresBefore);
  }

  @override
  void dispose() {
    watch?.cancel();
    super.dispose();
  }

  Future<void> setIgnored(bool value) => runReviewAction(() async {
        await database.externalAccountsDao.ignoreBeforeSlate(slateKey, value);
        if (mounted) {
          setState(() {
            restored = !value;
            _restart(ignored: value);
          });
        }
        // In its own sheet, the button stays to take it back.
        if (!value || widget.ownSheet) return;
        String key = slateKey;
        reviewSnackbar(
          title,
          description: "review-ignored".tr(),
          icon: externalIcon(Icons.visibility_off_outlined, Icons.visibility_off_rounded),
          undo: () => runReviewAction(() => database.externalAccountsDao.ignoreBeforeSlate(key, false)),
        );
      });

  static bool _open(ReviewQueue? queue) =>
      queue != null && (queue.badgeCount > 0 || !queue.stretch!.explained);

  String get title => "slate-before".tr(args: [balanceDayText(widget.slate.time)]);

  String facts(BuildContext context) {
    if (ignored) return "review-ignored".tr();
    if (queue == null) return "";
    SlateStretch stretch = queue!.stretch!;
    return [
      if (queue!.badgeCount > 0) externalCount("review-count", queue!.badgeCount),
      if (stretch.differing > 0) externalCount("balance-lines-off", stretch.differing),
      // The amount stays on the line of its label.
      if (stretch.correction != 0 && (stretch.corrected || stretch.reported))
        (stretch.corrected ? "slate-before-correction" : "slate-before-difference").tr(args: [
          stretch.corrected
              ? externalAmountText(context, stretch.correction, account: widget.account)
              : balanceDifferenceMoney(context, widget.account, stretch.correction),
        ]).replaceAll(" ", "\u00a0"),
    ].join(" • ");
  }

  @override
  Widget build(BuildContext context) {
    bool shown = ignored ? widget.ownSheet : _open(queue) || (restored && queue == null);
    if (!shown) return SizedBox.shrink();
    return Tappable(
      key: ValueKey("slate-before-" + slateKey),
      color: Colors.transparent,
      onTap: widget.onTap ?? () => openStretchReview(context, widget.account, slateKey),
      child: Padding(
        padding: EdgeInsetsDirectional.symmetric(horizontal: widget.horizontal, vertical: 2),
        child: Row(
          children: [
            Icon(
              externalIcon(Icons.flag_outlined, Icons.flag_rounded),
              size: MediaQuery.textScalerOf(context).scale(20),
              color: ignored ? externalSecondaryText(context) : slateBlue(context),
            ),
            SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(text: title, fontSize: 14, maxLines: 2),
                  TextFont(
                    key: const ValueKey("slate-before-facts"),
                    text: facts(context),
                    fontSize: 13,
                    maxLines: 3,
                    textColor: externalSecondaryText(context),
                  ),
                ],
              ),
            ),
            IconButton(
              key: const ValueKey("slate-before-ignore"),
              tooltip: (ignored ? "external-transaction-stop-ignoring" : "review-ignore").tr(),
              visualDensity: VisualDensity.compact,
              icon: Icon(
                ignored
                    ? externalIcon(Icons.visibility_outlined, Icons.visibility_rounded)
                    : externalIcon(Icons.visibility_off_outlined, Icons.visibility_off_rounded),
                size: 20,
              ),
              color: externalSecondaryText(context),
              onPressed: () => setIgnored(!ignored),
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

// Whether a stretch has only balances: no external transaction to review or to match lies in it.
bool stretchHasOnlyBalances(SlateStretch stretch) => stretch.rows.isEmpty;

// The balances of a stretch without external transactions, the newest first, with the clean slate on top
// (docs/features/balance-checks.md, BC-14). Each one is checked against the one before it, so a balance that the user adds
// splits what the correction holds.
class StretchBalances extends StatelessWidget {
  const StretchBalances({required this.account, required this.stretch, super.key});

  final ExternalAccount account;
  final SlateStretch stretch;

  @override
  Widget build(BuildContext context) {
    BalanceCheckData data = stretch.data;
    return Column(
      key: const ValueKey("slate-review-balances"),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (BalanceLine line in data.reconciler.lines.lines.reversed)
          if (line.status != BalanceLineStatus.before && !line.row.startOnly)
            Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 2),
              child: BalanceLineRow(
                key: ValueKey("slate-review-balance-" + line.row.key),
                data: data,
                line: line,
                showDay: true,
                // It counts as an ordinary balance here.
                asSlate: line.row.key == stretch.key,
                onTap: () => line.row.key == stretch.key || line.row.cleanSlate
                    ? openCleanSlateSheet(context, account, editing: line.row.key)
                    : openBalanceLineSheet(context, data, line),
              ),
            ),
      ],
    );
  }
}

// What the review of a stretch shows above its segments: the balance card as of the clean slate, the balances
// that don't match, and what to do once nothing is left to review. For a stretch that has only balances, also the ways to
// work back through it.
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
      await openDeleteCleanSlate(context, data, slate.row);
    }
  }

  // Opens the external transactions at the clean slate, with the stretch below it.
  Future<void> showInList(BuildContext context) => pushRoute(
        context,
        ExternalTransactionsPage(account: account, scrollToBalance: stretch.slate.row),
      );

  // Opens the add page on a day of the stretch: in the newest part of it that doesn't add up.
  Future<void> addTransaction(BuildContext context) async {
    BalanceLine? off = stretch.data.reconciler.lines.allDiffering.lastOrNull;
    TypedTransaction draft = off == null ? insertedInto(stretch) : missingFrom(off);
    await pushRoute(
      context,
      AddTransactionPage(
        routesToPopAfterDelete: RoutesToPopAfterDelete.None,
        selectedWallet: Provider.of<AllWallets>(context, listen: false).indexedByPk[account.walletFk],
        // In the middle of the day, for a day without a time.
        selectedDate: draft.timeKnown ? draft.date : draft.date.add(const Duration(hours: 12)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    BalanceLine? start = stretch.start;
    bool onlyBalances = stretchHasOnlyBalances(stretch);
    bool reviewed = queue.suggestedCount + queue.unmatchedCount + queue.conflictCount == 0;
    List<BalanceLine> differing = stretch.data.reconciler.lines.differing.toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BalanceNumbersCard(
          data: stretch.data,
          stretch: stretch,
          onTap: onlyBalances ? null : () => showInList(context),
        ),
        // Only a correction takes up what the user adds here.
        if ((onlyBalances ? !stretch.explained : !reviewed) && stretch.corrected)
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
        if (onlyBalances && !stretch.explained)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 6),
            child: ExternalButtonRow(
              children: [
                Button(
                  key: const ValueKey("slate-review-record"),
                  label: "balance-record".tr(),
                  expandedLayout: true,
                  onTap: () => openRecordBalanceSheet(
                    context,
                    account,
                    // Statements and messages give the balance of the end of a month.
                    day: DateTime(stretch.slate.time.year, stretch.slate.time.month, 0),
                  ),
                ),
                Button(
                  key: const ValueKey("slate-review-add"),
                  label: "add-transaction".tr(),
                  expandedLayout: true,
                  onTap: () => addTransaction(context),
                ),
              ],
            ),
          )
        else if (reviewed && !stretch.explained)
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
                  key: const ValueKey("slate-review-list"),
                  label: "slate-review-list".tr(),
                  expandedLayout: true,
                  onTap: () => showInList(context),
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
            StretchRow(account: account, slate: start.row),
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
                  child: AccountText(
                    text: [
                      if (widget.named) shadowAccountText(context, account),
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

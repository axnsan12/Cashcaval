import 'dart:async';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/deleteExternalSheet.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalTransactionPage.dart'
    show externalDateText;
import 'package:budget/pages/external/externalTransactionsPage.dart'
    show externalTransactionName;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/goToTransaction.dart';
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/pages/external/reviewSelectionBar.dart';
import 'package:budget/pages/external/slateReview.dart';
import 'package:budget/pages/renameRules/historySuggestionsPage.dart' show HistorySuggestionsCard;
import 'package:budget/struct/compositeTransactions.dart' show ResolvedEntry;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/matching.dart' show MatchReason;
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/settings.dart' show appStateSettings;
import 'package:budget/struct/transactionCurrency.dart' show accountRateOn, isBankSource;
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/externalMatchCard.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/whenPageOpened.dart';
import 'package:drift/drift.dart' show TableInfo, TableUpdateQuery;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The review queue (docs/features/external-accounts.md §5.6): Suggested, Unmatched, Conflicts and
// Matched, with counts (EA-24, EA-25, EA-27, EA-28, EA-29). One account's queue opens from its page;
// the combined queue of every account opens from the External Accounts page. The page loads again
// after every change to the tables the queue reads, so each action shows its result at once.

// Loading.

// Loads a value, and loads it again after changes to the tables the review queue reads. A change
// that arrives during a load waits for it and then loads once more. `alsoWatch` names further tables
// whose changes load it again.
class ExternalReviewWatch<T> {
  ExternalReviewWatch({
    required this.load,
    required this.onData,
    this.alsoWatch = const [],
  });

  final Future<T> Function() load;
  final void Function(T data) onData;
  final List<TableInfo> alsoWatch;
  StreamSubscription<Object?>? _updates;
  bool _loading = false;
  bool _again = false;
  bool _disposed = false;

  void start() {
    _updates ??= database
        .tableUpdates(
          TableUpdateQuery.onAllTables([
            database.externalMatches,
            database.externalMatchDecisions,
            database.externalTransactions,
            database.externalAccounts,
            database.externalImports,
            database.transactions,
            database.compositeTransactions,
            // The clean slate decides which rows wait, and the balances after it which rows it holds.
            database.externalBalances,
            database.externalBalanceOffsets,
            ...alsoWatch,
          ]),
        )
        .listen((_) => reload());
    reload();
  }

  Future<void> reload() async {
    if (_disposed) return;
    if (_loading) {
      _again = true;
      return;
    }
    _loading = true;
    try {
      do {
        _again = false;
        T data = await load();
        if (_disposed) return;
        onData(data);
      } while (_again && !_disposed);
    } catch (e) {
      if (!_disposed) print("Review queue failed to load: " + e.toString());
    } finally {
      _loading = false;
    }
  }

  void dispose() {
    _disposed = true;
    _updates?.cancel();
  }
}

// One account's queue with what its cards show besides it.
class ReviewAccountQueue {
  ReviewAccountQueue({
    required this.account,
    required this.queue,
    this.statementExtension,
    this.kindHints = const {},
  });

  final ExternalAccount account;
  final ReviewQueue queue;
  // The file type of the account's statements, for the statement badge.
  final String? statementExtension;
  // The kind hint of each refund suggestion's primary source row, by external transaction.
  final Map<String, String?> kindHints;
}

// The queues of one account, or of every account, and every external account by key.
class ReviewQueues {
  ReviewQueues({required this.queues, required this.accounts});

  final List<ReviewAccountQueue> queues;
  final Map<String, ExternalAccount> accounts;

  int countOf(ReviewSegment segment) =>
      queues.fold(0, (n, q) => n + q.queue.countOf(segment));
  int get badgeCount => queues.fold(0, (n, q) => n + q.queue.badgeCount);
}

// Loads the queues of `accountPk`, or of every account. With `beforeSlate`, the queue of the stretch before
// that clean slate, and none once it is gone.
Future<ReviewQueues> loadReviewQueues(
  FinanceDatabase db, {
  String? accountPk,
  String? beforeSlate,
}) async {
  List<ExternalAccount> all = await db.externalAccountsDao.getAccounts();
  List<ReviewAccountQueue> queues = [];
  for (ExternalAccount account in all) {
    if (accountPk != null && account.externalAccountPk != accountPk) continue;
    ReviewQueue? queue = beforeSlate == null
        ? await loadReviewQueue(db, account)
        : await loadStretchQueue(db, account, beforeSlate);
    if (queue == null) continue;
    ExternalImport? statement = await db.externalAccountsDao
        .watchLastImportOfKind(
          account.externalAccountPk,
          ExternalSourceKind.statement,
        )
        .first;
    Map<String, String> refundRows = {
      for (SuggestionCard card in queue.suggested)
        if (card.kind == ExternalMatchKind.refundSuggested)
          card.row.pk: card.row.x.primaryRowFk,
    };
    Map<String, String?> hints = {
      if (refundRows.isNotEmpty)
        for (ExternalSourceRow row
            in await (db.select(db.externalSourceRows)..where(
                  (r) => r.externalSourceRowPk.isIn(refundRows.values),
                ))
                .get())
          row.externalSourceRowPk: row.kindHint,
    };
    Map<String, String?> kindHints = {
      for (MapEntry<String, String> refund in refundRows.entries)
        refund.key: hints[refund.value],
    };
    queues.add(
      ReviewAccountQueue(
        account: account,
        queue: queue,
        statementExtension: statementExtensionOf(statement),
        kindHints: kindHints,
      ),
    );
  }
  return ReviewQueues(
    queues: queues,
    accounts: {for (ExternalAccount a in all) a.externalAccountPk: a},
  );
}

// Match states of the external transactions list (EA-22).

enum ExternalMatchState {
  linked,
  added,
  suggested,
  unmatched,
  awaiting,
  conflict,
  ignored,
  // A payment and the refund that cancels it out.
  cancelledOut,
}

// The match state of each external transaction that a queue is about. The others have none.
class ExternalMatchStates {
  const ExternalMatchStates({required this.states, required this.linked});

  final Map<String, ExternalMatchState> states;
  // The rows that are linked to a Cashcaval entry, awaiting ones included.
  final Set<String> linked;

  static const ExternalMatchStates empty = ExternalMatchStates(
    states: {},
    linked: {},
  );
}

// Returns the match states of a queue's account. A conflict wins over everything; then cancelled out and ignored;
// then awaiting the next statement; then linked or added, suggested and unmatched.
ExternalMatchStates matchStatesOf(ReviewQueue queue) {
  Map<String, ExternalMatchState> states = {};
  Set<String> awaiting = {};
  Set<String> linked = {};
  for (ExternalTransaction x in queue.state.transactions.values) {
    String pk = x.externalTransactionPk;
    if (!queue.covers(pk)) continue;
    if (queue.state.isAwaiting(pk)) awaiting.add(pk);
    EffectiveLink? link = queue.state.links[pk];
    if (link != null) linked.add(pk);
    ExternalMatchDecision? decision = queue.state.decisions[pk];
    if (queue.state.pairs.containsKey(pk)) {
      states[pk] = ExternalMatchState.cancelledOut;
    } else if (decision?.kind == ExternalDecisionKind.ignored) {
      states[pk] = ExternalMatchState.ignored;
    } else if (awaiting.contains(pk)) {
      states[pk] = ExternalMatchState.awaiting;
    } else if (link != null) {
      states[pk] = link.origin == LinkOrigin.created
          ? ExternalMatchState.added
          : ExternalMatchState.linked;
    }
  }
  for (SuggestionCard card in queue.suggested) {
    for (ReviewRow row in card.rows) {
      states[row.pk] = awaiting.contains(row.pk)
          ? ExternalMatchState.awaiting
          : ExternalMatchState.suggested;
    }
  }
  for (ReviewRow row in queue.unmatched) {
    states[row.pk] = awaiting.contains(row.pk)
        ? ExternalMatchState.awaiting
        : ExternalMatchState.unmatched;
  }
  for (ConflictCard card in queue.conflicts) {
    for (ReviewRow row in [card.row, ...card.groupRows]) {
      states[row.pk] = ExternalMatchState.conflict;
    }
  }
  return ExternalMatchStates(states: states, linked: linked);
}

String externalMatchStateLabel(ExternalMatchState state) => switch (state) {
  ExternalMatchState.linked => "external-state-linked".tr(),
  ExternalMatchState.added => "external-state-added".tr(),
  ExternalMatchState.suggested => "external-state-suggested".tr(),
  ExternalMatchState.unmatched => "external-state-unmatched".tr(),
  ExternalMatchState.awaiting => "external-state-awaiting".tr(),
  ExternalMatchState.conflict => "external-state-conflict".tr(),
  ExternalMatchState.ignored => "external-state-ignored".tr(),
  ExternalMatchState.cancelledOut => "external-state-cancelled-out".tr(),
};

Color externalMatchStateColor(BuildContext context, ExternalMatchState state) =>
    switch (state) {
      ExternalMatchState.linked ||
      ExternalMatchState.added => getColor(context, "incomeAmount"),
      ExternalMatchState.suggested => Theme.of(context).colorScheme.primary,
      ExternalMatchState.unmatched => getColor(context, "warningOrange"),
      ExternalMatchState.awaiting => getColor(context, "unPaidUpcoming"),
      ExternalMatchState.conflict => getColor(context, "expenseAmount"),
      ExternalMatchState.ignored ||
      ExternalMatchState.cancelledOut => getColor(context, "textLight"),
    };

// The page.

class ReviewQueuePage extends StatefulWidget {
  const ReviewQueuePage({
    this.externalAccountPk,
    this.initialSegment,
    this.beforeSlate,
    super.key,
  });

  // The account whose queue the page shows, or null for every account.
  final String? externalAccountPk;
  // The clean slate whose stretch before it the page reviews (EA-65). Null for what comes after the clean
  // slate that applies.
  final String? beforeSlate;
  // The segment the page opens on. Without it, the first segment with rows.
  final ReviewSegment? initialSegment;

  @override
  State<ReviewQueuePage> createState() => _ReviewQueuePageState();
}

class _ReviewQueuePageState extends State<ReviewQueuePage> {
  ReviewQueues? data;
  late ReviewSegment? segment = widget.initialSegment;
  // The selected unmatched rows, by key.
  Set<String> selected = {};
  // Whether an action on the selected rows is running.
  bool busy = false;

  late final ExternalReviewWatch<ReviewQueues> watch = ExternalReviewWatch(
    load: () => loadReviewQueues(
      database,
      accountPk: widget.externalAccountPk,
      beforeSlate: widget.beforeSlate,
    ),
    onData: (loaded) {
      if (!mounted) return;
      if (widget.beforeSlate != null && loaded.queues.isEmpty) return leave();
      setState(() {
        data = loaded;
        segment ??= ReviewSegment.values.firstWhere(
          (s) => s != ReviewSegment.matched && loaded.countOf(s) > 0,
          orElse: () => ReviewSegment.suggested,
        );
        Set<String> unmatched = {
          for (ReviewAccountQueue q in loaded.queues)
            for (ReviewRow r in q.queue.unmatched) r.pk,
        };
        selected = selected.intersection(unmatched);
      });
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

  // Closes the page once its clean slate is gone, also from under another page.
  void leave() {
    watch.dispose();
    ModalRoute<Object?>? route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    if (route.isCurrent) {
      popRoute(context);
    } else {
      Navigator.of(context).removeRoute(route);
    }
  }

  ReviewSegment get current => segment ?? ReviewSegment.suggested;

  @override
  Widget build(BuildContext context) {
    ReviewQueues? loaded = data;
    // The card columns fit the cards of the segment and the load shown.
    return ReviewColumns(
      resetKey: (current, loaded),
      child: buildPage(context, loaded),
    );
  }

  Widget buildPage(BuildContext context, ReviewQueues? loaded) {
    // Back clears the selection first, as in a list of transactions.
    return PopScope(
      canPop: selected.isEmpty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) setState(() => selected = {});
      },
      child: queuePage(context, loaded),
    );
  }

  Widget queuePage(BuildContext context, ReviewQueues? loaded) {
    ReviewAccountQueue? past = widget.beforeSlate == null ? null : loaded?.queues.firstOrNull;
    return PageFramework(
      title: past == null ? "review-title".tr() : stretchTitle(past.queue.stretch!),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      selectedTransactionsAppBar: selectionBar(loaded),
      listWidgets: [
        if (past != null) StretchHeader(account: past.account, queue: past.queue),
        ReviewSegmentTabs(
          counts: {
            for (ReviewSegment s in ReviewSegment.values)
              s: loaded?.countOf(s) ?? 0,
          },
          selected: current,
          onSelected: (s) => setState(() {
            segment = s;
            selected = {};
          }),
        ),
        SizedBox(height: 6),
        if (loaded != null && widget.beforeSlate == null)
          SlateHintCard(queues: loaded.queues, named: widget.externalAccountPk == null),
        if (loaded != null) ...switch (current) {
          ReviewSegment.suggested => suggestedList(loaded),
          ReviewSegment.unmatched => unmatchedList(loaded),
          ReviewSegment.conflicts => conflictList(loaded),
          ReviewSegment.matched => matchedList(loaded),
        },
        SizedBox(height: 40),
      ],
    );
  }

  Widget empty(String key) => NoResults(
    key: ValueKey("review-empty-" + current.name),
    message: key.tr(),
  );

  List<Widget> suggestedList(ReviewQueues loaded) {
    List<(ReviewAccountQueue, SuggestionCard)> cards = [
      for (ReviewAccountQueue q in loaded.queues)
        for (SuggestionCard c in q.queue.suggested) (q, c),
    ]..sort((a, b) => b.$2.row.x.eventDate.compareTo(a.$2.row.x.eventDate));
    // Rules from the user's naming history, offered once after a first large import (RR-08).
    Widget history = const HistorySuggestionsCard();
    if (cards.isEmpty) return [history, empty("review-empty-suggested")];
    return [
      history,
      for ((ReviewAccountQueue, SuggestionCard) c in cards)
        ExternalSuggestionCard(
          key: ValueKey("review-card-" + c.$2.row.pk),
          card: c.$2,
          account: c.$1.account,
          statementExtension: c.$1.statementExtension,
          kindHint: c.$1.kindHints[c.$2.row.pk],
          otherAccount: c.$2.otherExternal == null
              ? null
              : loaded.accounts[c.$2.otherExternal!.externalAccountFk],
        ),
    ];
  }

  List<(ReviewAccountQueue, ReviewRow)> unmatchedRows(ReviewQueues loaded) => [
    for (ReviewAccountQueue q in loaded.queues)
      for (ReviewRow r in q.queue.unmatched) (q, r),
  ]..sort((a, b) => b.$2.x.eventDate.compareTo(a.$2.x.eventDate));

  Widget selectionBar(ReviewQueues? loaded) {
    List<(ExternalTransaction, ExternalAccount)> rows = [
      if (loaded != null)
        for ((ReviewAccountQueue, ReviewRow) r in unmatchedRows(loaded))
          if (selected.contains(r.$2.pk)) (r.$2.x, r.$1.account),
    ];
    // Runs an action on the selected rows. The selection stays when the user backs out of it.
    Future<void> run(Future<bool> Function() action) async {
      if (busy) return;
      bool done = false;
      setState(() => busy = true);
      await runReviewAction(() async => done = await action());
      if (!mounted) return;
      setState(() {
        busy = false;
        if (done) selected = {};
      });
    }

    return ReviewSelectionBar(
      rows: rows,
      busy: busy,
      onClear: () => setState(() => selected = {}),
      actions: [
        DropdownItemMenu(
          id: "add",
          label: "review-action-add".tr(),
          icon: externalIcon(Icons.add_outlined, Icons.add_rounded),
          action: () => run(() async {
            await reviewAddSeveral(context, rows);
            return true;
          }),
        ),
        ReviewSelectionBar.linkAction(() => run(() => reviewLinkSeveral(context, rows))),
        ReviewSelectionBar.ignoreAction(() => run(() => reviewIgnoreSeveral(context, rows))),
        ReviewSelectionBar.deleteAction(() => run(() => openDeleteExternals(context, rows))),
      ],
    );
  }

  void toggle(String pk) => setState(() {
    if (!selected.remove(pk)) selected.add(pk);
  });

  List<Widget> unmatchedList(ReviewQueues loaded) {
    List<(ReviewAccountQueue, ReviewRow)> rows = unmatchedRows(loaded);
    if (rows.isEmpty) return [empty("review-empty-unmatched")];
    bool selectedAt(int i) =>
        i >= 0 && i < rows.length && selected.contains(rows[i].$2.pk);
    return [
      for (int i = 0; i < rows.length; i++)
        ReviewUnmatchedRow(
          key: ValueKey("review-unmatched-" + rows[i].$2.pk),
          row: rows[i].$2,
          account: rows[i].$1.account,
          statementExtension: rows[i].$1.statementExtension,
          selected: selectedAt(i),
          selectedAbove: selectedAt(i - 1),
          selectedBelow: selectedAt(i + 1),
          onToggle: () => toggle(rows[i].$2.pk),
          // While rows are selected, a tap adds or removes the row, so only the first one needs a
          // long press.
          onTap: () => selected.isNotEmpty
              ? toggle(rows[i].$2.pk)
              : openReviewRowActions(
                  context,
                  rows[i].$2.x,
                  rows[i].$1.account,
                  fromPerson: rows[i].$2.fromPerson,
                ),
        ),
    ];
  }

  List<Widget> conflictList(ReviewQueues loaded) {
    List<(ReviewAccountQueue, ConflictCard)> cards = [
      for (ReviewAccountQueue q in loaded.queues)
        for (ConflictCard c in q.queue.conflicts) (q, c),
    ]..sort((a, b) => b.$2.row.x.eventDate.compareTo(a.$2.row.x.eventDate));
    if (cards.isEmpty) return [empty("review-empty-conflicts")];
    return [
      for ((ReviewAccountQueue, ConflictCard) c in cards)
        ExternalConflictCard(
          key: ValueKey("review-conflict-card-${c.$2.kind.name}-" + c.$2.row.pk),
          card: c.$2,
          account: c.$1.account,
          statementExtension: c.$1.statementExtension,
          postingDelay: c.$1.queue.state.postingDelay,
        ),
    ];
  }

  List<Widget> matchedList(ReviewQueues loaded) {
    List<(ReviewAccountQueue, ReviewRow, ReviewEntry)> rows = [
      for (ReviewAccountQueue q in loaded.queues)
        for ((ReviewRow, ReviewEntry) m in q.queue.matched) (q, m.$1, m.$2),
    ]..sort((a, b) => b.$2.matchedAt!.compareTo(a.$2.matchedAt!));
    if (rows.isEmpty) {
      return [empty(widget.beforeSlate == null ? "review-empty-matched" : "review-empty-matched-all")];
    }
    return [
      Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 4),
        child: TextFont(
          text: (widget.beforeSlate == null ? "review-matched-header" : "review-matched-header-all").tr(),
          fontSize: 14,
          maxLines: 4,
          textColor: externalSecondaryText(context),
        ),
      ),
      for ((ReviewAccountQueue, ReviewRow, ReviewEntry) r in rows)
        ReviewMatchedRow(
          key: ValueKey("review-matched-" + r.$2.pk),
          row: r.$2,
          entry: r.$3,
          account: r.$1.account,
        ),
    ];
  }
}

// The four segments with their counts, the label above the count.
class ReviewSegmentTabs extends StatelessWidget {
  const ReviewSegmentTabs({
    required this.counts,
    required this.selected,
    required this.onSelected,
    super.key,
  });

  final Map<ReviewSegment, int> counts;
  final ReviewSegment selected;
  final void Function(ReviewSegment segment) onSelected;

  static String label(ReviewSegment segment) => switch (segment) {
    ReviewSegment.suggested => "review-suggested".tr(),
    ReviewSegment.unmatched => "review-unmatched".tr(),
    ReviewSegment.conflicts => "review-conflicts".tr(),
    ReviewSegment.matched => "review-matched".tr(),
  };

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 13),
      child: Container(
        padding: const EdgeInsetsDirectional.all(3),
        decoration: BoxDecoration(
          color: getColor(context, "lightDarkAccentHeavyLight"),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            for (ReviewSegment s in ReviewSegment.values)
              Expanded(
                child: Tappable(
                  key: ValueKey("review-segment-" + s.name),
                  color: s == selected
                      ? Theme.of(context).colorScheme.secondaryContainer
                      : Colors.transparent,
                  borderRadius: 11,
                  onTap: () => onSelected(s),
                  child: Padding(
                    padding: const EdgeInsetsDirectional.symmetric(
                      horizontal: 2,
                      vertical: 6,
                    ),
                    child: Column(
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: TextFont(
                            text: label(s),
                            fontSize: 12,
                            maxLines: 1,
                            fontWeight: s == selected
                                ? FontWeight.bold
                                : FontWeight.normal,
                            textColor: s == selected
                                ? null
                                : externalSecondaryText(context),
                          ),
                        ),
                        TextFont(
                          key: ValueKey("review-count-" + s.name),
                          text: (counts[s] ?? 0).toString(),
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                          maxLines: 1,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// An unmatched bank row (EA-25): the name, the source badges and the date and account, and the
// amount. A selected row is tinted, and one tint covers selected rows that follow each other. In a
// sheet that picks rows, `checkbox` puts a check box after the amount, and the row says when it is in conflict and which
// transaction has it now.
class ReviewUnmatchedRow extends StatelessWidget {
  const ReviewUnmatchedRow({
    required this.row,
    required this.account,
    required this.selected,
    required this.onToggle,
    required this.onTap,
    required this.statementExtension,
    this.selectedAbove = false,
    this.selectedBelow = false,
    this.checkbox = false,
    this.state,
    this.linkedTo,
    super.key,
  });

  final ReviewRow row;
  final ExternalAccount account;
  final bool selected;
  final bool selectedAbove;
  final bool selectedBelow;
  final bool checkbox;
  // The match state, or null for none.
  final ExternalMatchState? state;
  // The name of the transaction that the row is linked to.
  final String? linkedTo;
  final VoidCallback onToggle;
  final VoidCallback onTap;
  final String? statementExtension;

  @override
  Widget build(BuildContext context) {
    ExternalTransaction x = row.x;
    Color faint = getColor(context, "textLight");
    String note = (x.note ?? "").trim();
    String meta = [
      externalDateText(x.eventDate),
      if (linkedTo != null)
        "external-pick-linked-to".tr(args: [linkedTo!])
      else if (row.fromPerson && note.isNotEmpty)
        "“" + note + "”"
      else
        account.name,
    ].join(" · ");
    bool tinted = selected && !checkbox;
    Widget content = Padding(
      padding: checkbox
          // The names and the check boxes line up with the edges of the search field above. The button of a check box
          // has 12 of room around it.
          ? const EdgeInsetsDirectional.only(start: 18, end: 6, top: 4, bottom: 4)
          : const EdgeInsetsDirectional.symmetric(horizontal: 10, vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: ExternalAmountRow(
              crossAxisAlignment: checkbox ? CrossAxisAlignment.center : CrossAxisAlignment.start,
              leading: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (row.fromPerson)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(end: 4),
                          child: Icon(
                            externalIcon(Icons.person_outline, Icons.person_rounded),
                            key: const ValueKey("review-person"),
                            size: 17,
                            color: faint,
                          ),
                        ),
                      Expanded(
                        child: TextFont(
                          text: externalTransactionName(x),
                          fontSize: 15,
                          maxLines: 2,
                        ),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsetsDirectional.only(top: 2),
                    child: Wrap(
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        for (ExternalSourceKind kind in externalSourceKindsOf(
                          x.sourceKinds,
                        ))
                          ExternalSourceBadge(
                            kind: kind,
                            statementExtension: statementExtension,
                          ),
                        TextFont(
                          text: meta,
                          fontSize: 12,
                          maxLines: 2,
                          textColor: faint,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              trailing: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  TextFont(
                    key: ValueKey("review-row-amount-" + row.pk),
                    text: externalRowAmountText(context, x, account: account),
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    textAlign: TextAlign.end,
                    maxLines: 2,
                    textColor: externalRowAmountColor(context, x),
                  ),
                  if (state != null)
                    TextFont(
                      text: externalMatchStateLabel(state!),
                      fontSize: 12,
                      textAlign: TextAlign.end,
                      maxLines: 2,
                      textColor: externalMatchStateColor(context, state!),
                    ),
                ],
              ),
            ),
          ),
          if (checkbox)
            IconButton(
              key: ValueKey("review-select-" + row.pk),
              tooltip: "review-select".tr(),
              onPressed: onToggle,
              icon: Icon(
                selected
                    ? Icons.check_box_rounded
                    : Icons.check_box_outline_blank_rounded,
                color: selected ? Theme.of(context).colorScheme.primary : faint,
              ),
            ),
        ],
      ),
    );
    return Padding(
      padding: EdgeInsetsDirectional.symmetric(horizontal: checkbox ? 0 : 8),
      child: Tappable(
        color: Colors.transparent,
        borderRadius: checkbox ? 0 : 12,
        onTap: onTap,
        onLongPress: onToggle,
        child: Semantics(
          selected: selected,
          child: AnimatedContainer(
            key: ValueKey("review-row-tint-" + row.pk),
            duration: const Duration(milliseconds: 300),
            decoration: BoxDecoration(
              // The tint of a selected transaction in a list.
              color: !tinted
                  ? Colors.transparent
                  : appStateSettings["materialYou"] == true
                  ? Theme.of(context).colorScheme.secondaryContainer.withValues(alpha: 0.8)
                  : getColor(context, "black").withValues(alpha: 0.1),
              borderRadius: BorderRadius.vertical(
                top: Radius.circular(selectedAbove ? 0 : 12),
                bottom: Radius.circular(selectedBelow ? 0 : 12),
              ),
            ),
            child: content,
          ),
        ),
      ),
    );
  }
}

// An automatic link of the last 14 days (EA-29): the Cashcaval title, the bank's text and date, the
// amount and Undo. A tap says why they were linked and offers to go to either one.
class ReviewMatchedRow extends StatefulWidget {
  const ReviewMatchedRow({
    required this.row,
    required this.entry,
    required this.account,
    super.key,
  });

  final ReviewRow row;
  final ReviewEntry entry;
  final ExternalAccount account;

  @override
  State<ReviewMatchedRow> createState() => _ReviewMatchedRowState();
}

class _ReviewMatchedRowState extends State<ReviewMatchedRow> {
  bool busy = false;

  Future<void> undo() async {
    if (busy) return;
    setState(() => busy = true);
    await runReviewAction(() async {
      await rejectCandidate(database, widget.row.pk, widget.entry.ref);
      reviewSnackbar(
        "review-unlinked".tr(),
        description: widget.entry.resolved.name,
      );
    });
    if (mounted) setState(() => busy = false);
  }

  // What a payment in another currency paid, and the estimate that the bank's amount replaced, worked out again at the
  // rate of its day: "−€12.00 · estimate was ≈ −lei59.64".
  String? settledText(BuildContext context) {
    ResolvedEntry entry = widget.entry.resolved;
    String? original = entryOriginalText(context, entry);
    if (original == null) return null;
    double? rate = !isBankSource(entry.source)
        ? null
        : accountRateOn(entry.date,
            currency: entry.originalCurrency!, accountCurrency: widget.account.currency);
    return [
      original,
      if (rate != null)
        "review-estimate-was".tr(args: [
          "≈\u00a0" +
              externalAmountText(context, entry.originalAmount! * rate, account: widget.account),
        ]),
    ].join(" · ");
  }

  Future<void> openActions() async {
    MatchReason reason = MatchReason.decode(widget.row.match?.reason);
    String why = matchReasonWords(
      reason,
      money: (amount) => externalAmountText(
        context,
        amount,
        account: widget.account,
        plus: false,
      ),
      estimate: comparedEstimate(context, widget.row.match, widget.entry),
    );
    dynamic picked = await openBottomSheet(
      context,
      Builder(
        builder: (sheetContext) => PopupFramework(
          title: "review-why-linked".tr(),
          subtitle: [
            reviewRowTitle(context, widget.row.x, widget.account),
            if (why.isNotEmpty) why,
          ].join("\n"),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              goToBankRowOption(() => popRoute(sheetContext, ReviewGoTo.bankRow)),
              goToEntryOption(() => popRoute(sheetContext, ReviewGoTo.entry), linked: true),
              SizedBox(height: 6),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (picked == ReviewGoTo.bankRow) await goToBankRow(context, widget.row.x);
    if (picked == ReviewGoTo.entry) await goToEntry(context, widget.entry);
  }

  @override
  Widget build(BuildContext context) {
    ExternalTransaction x = widget.row.x;
    Color faint = getColor(context, "textLight");
    double amount = widget.entry.resolved.total;
    String raw = (x.counterparty ?? "").trim();
    String? settled = settledText(context);
    return Tappable(
      color: Colors.transparent,
      onTap: openActions,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 7),
        child: ExternalAmountRow(
          leading: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFont(
                text: widget.entry.resolved.name.trim() == ""
                    ? externalTransactionName(x)
                    : widget.entry.resolved.name,
                fontSize: 15,
                maxLines: 2,
              ),
              TextFont(
                text: [
                  if (raw.isNotEmpty) raw,
                  externalDateText(x.eventDate),
                ].join(" · "),
                fontSize: 12,
                maxLines: 2,
                textColor: faint,
              ),
              if (settled != null)
                TextFont(
                  key: ValueKey("review-matched-original-" + widget.row.pk),
                  text: settled,
                  fontSize: 12,
                  maxLines: 2,
                  textColor: faint,
                ),
            ],
          ),
          trailing: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              TextFont(
                text: entryAmountText(context, widget.entry.resolved, account: widget.account),
                fontSize: 15,
                fontWeight: FontWeight.bold,
                textAlign: TextAlign.end,
                maxLines: 2,
                textColor: amount < 0
                    ? getColor(context, "expenseAmount")
                    : getColor(context, "incomeAmount"),
              ),
              SizedBox(height: 4),
              Tappable(
                key: ValueKey("review-undo-" + widget.row.pk),
                color: Theme.of(context).colorScheme.secondaryContainer,
                borderRadius: 12,
                onTap: busy ? null : undo,
                child: Padding(
                  padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: TextFont(
                    text: "review-undo".tr(),
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    textColor: Theme.of(context).colorScheme.onSecondaryContainer,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// The review count on other pages.

// Returns "3 suggested · 1 unmatched · 3 conflicts", leaving out the empty segments.
String reviewSummaryLine(int suggested, int unmatched, int conflicts) => [
  if (suggested > 0) "review-summary-suggested".tr(args: [suggested.toString()]),
  if (unmatched > 0) "review-summary-unmatched".tr(args: [unmatched.toString()]),
  if (conflicts > 0) externalCount("review-summary-conflicts", conflicts),
].join(" · ");

// The suggestion card of one external transaction, as the review queue shows it, for the detail of a
// row that isn't in Cashcaval yet. Shows nothing when the row has no suggestion.
class ExternalRowSuggestion extends StatefulWidget {
  const ExternalRowSuggestion({
    required this.account,
    required this.externalTransactionPk,
    this.initial,
    super.key,
  });

  final ExternalAccount account;
  final String externalTransactionPk;
  // The account's queue when the caller has it, for the first frame.
  final ReviewQueues? initial;

  @override
  State<ExternalRowSuggestion> createState() => _ExternalRowSuggestionState();
}

class _ExternalRowSuggestionState extends State<ExternalRowSuggestion> {
  late ReviewQueues? data = widget.initial;

  late final ExternalReviewWatch<ReviewQueues> watch = ExternalReviewWatch(
    load: () => loadReviewQueues(database, accountPk: widget.account.externalAccountPk),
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
    if (loaded == null) return SizedBox.shrink();
    for (ReviewAccountQueue q in loaded.queues) {
      for (SuggestionCard card in q.queue.suggested) {
        if (!card.rows.any((r) => r.pk == widget.externalTransactionPk)) continue;
        return ExternalSuggestionCard(
          key: ValueKey("external-row-suggestion-" + card.row.pk),
          card: card,
          account: q.account,
          statementExtension: q.statementExtension,
          kindHint: q.kindHints[card.row.pk],
          otherAccount: card.otherExternal == null
              ? null
              : loaded.accounts[card.otherExternal!.externalAccountFk],
        );
      }
    }
    return SizedBox.shrink();
  }
}

// The review row of the external account page (EA-05): "7 to review" with the counts per segment,
// and Review.
class ExternalReviewSummaryRow extends StatefulWidget {
  const ExternalReviewSummaryRow({required this.account, this.initialQueue, super.key});

  final ExternalAccount account;
  // The queue that the caller already has. The first frame shows it instead of no row.
  final ReviewQueue? initialQueue;

  @override
  State<ExternalReviewSummaryRow> createState() =>
      _ExternalReviewSummaryRowState();
}

class _ExternalReviewSummaryRowState extends State<ExternalReviewSummaryRow> {
  late ReviewQueue? queue = widget.initialQueue;

  late final ExternalReviewWatch<ReviewQueue> watch = ExternalReviewWatch(
    load: () async {
      ExternalAccount account =
          await database.externalAccountsDao.getAccount(
            widget.account.externalAccountPk,
          ) ??
          widget.account;
      return loadReviewQueue(database, account);
    },
    onData: (loaded) {
      if (mounted) setState(() => queue = loaded);
    },
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) whenPageOpened(context, watch.start);
    });
  }

  @override
  void dispose() {
    watch.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ReviewQueue? q = queue;
    if (q == null) return SizedBox.shrink();
    int count = q.badgeCount;
    String summary = count == 0
        ? (q.matched.isEmpty
              ? ""
              : "review-summary-matched".tr(args: [q.matched.length.toString()]))
        : reviewSummaryLine(q.suggestedCount, q.unmatchedCount, q.conflictCount);
    void open() => pushRoute(
          context,
          ReviewQueuePage(externalAccountPk: widget.account.externalAccountPk),
        );
    return ExternalCard(
      key: const ValueKey("external-account-review"),
      onTap: open,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFont(
                  key: const ValueKey("external-account-review-count"),
                  text: count == 0
                      ? "review-nothing".tr()
                      : externalCount("review-count", count),
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  maxLines: 2,
                ),
                if (summary.isNotEmpty)
                  TextFont(
                    text: summary,
                    fontSize: 13,
                    maxLines: 3,
                    textColor: externalSecondaryText(context),
                  ),
              ],
            ),
          ),
          SizedBox(width: 10),
          Button(
            key: const ValueKey("external-account-review-open"),
            label: "review-title".tr(),
            fontSize: 14,
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 16,
              vertical: 10,
            ),
            onTap: open,
          ),
        ],
      ),
    );
  }
}

// "7 to review" under the status card of a linked account's page (EA-01). Shows nothing while the
// account isn't linked or nothing waits for review. A tap opens the account's queue.
class ExternalReviewCountButton extends StatefulWidget {
  const ExternalReviewCountButton({required this.walletPk, super.key});

  final String walletPk;

  @override
  State<ExternalReviewCountButton> createState() =>
      _ExternalReviewCountButtonState();
}

class _ExternalReviewCountButtonState extends State<ExternalReviewCountButton> {
  (ExternalAccount, int)? loaded;
  late ExternalReviewWatch<(ExternalAccount, int)?> watch = createWatch();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) whenPageOpened(context, () => watch.start());
    });
  }

  ExternalReviewWatch<(ExternalAccount, int)?> createWatch() =>
      ExternalReviewWatch<(ExternalAccount, int)?>(
        load: () async {
          ExternalAccount? account = await database.externalAccountsDao
              .accountOfWallet(widget.walletPk);
          if (account == null) return null;
          return (account, (await loadReviewQueue(database, account)).badgeCount);
        },
        onData: (data) {
          if (mounted) setState(() => loaded = data);
        },
      );

  @override
  void didUpdateWidget(ExternalReviewCountButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.walletPk != widget.walletPk) {
      watch.dispose();
      loaded = null;
      watch = createWatch()..start();
    }
  }

  @override
  void dispose() {
    watch.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    (ExternalAccount, int)? data = loaded;
    if (data == null || data.$2 == 0) return SizedBox.shrink();
    return Padding(
      padding: EdgeInsetsDirectional.only(
        start: 13 + getHorizontalPaddingConstrained(context),
        end: 13 + getHorizontalPaddingConstrained(context),
        top: 6,
      ),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Button(
          key: const ValueKey("external-review-count-button"),
          label: externalCount("review-count", data.$2),
          fontSize: 14,
          icon: externalIcon(Icons.fact_check_outlined, Icons.fact_check_rounded),
          padding: const EdgeInsetsDirectional.symmetric(
            horizontal: 14,
            vertical: 9,
          ),
          onTap: () => pushRoute(
            context,
            ReviewQueuePage(externalAccountPk: data.$1.externalAccountPk),
          ),
        ),
      ),
    );
  }
}

// The card on top of the External Accounts page (EA-04): "12 to review in 3 accounts" and Review
// All, which opens the combined queue.
class ExternalReviewAllCard extends StatefulWidget {
  const ExternalReviewAllCard({super.key});

  @override
  State<ExternalReviewAllCard> createState() => _ExternalReviewAllCardState();
}

class _ExternalReviewAllCardState extends State<ExternalReviewAllCard> {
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
    if (loaded == null || loaded.queues.isEmpty) return SizedBox.shrink();
    int count = loaded.badgeCount;
    int accounts = loaded.queues.where((q) => q.queue.badgeCount > 0).length;
    return ExternalCard(
      key: const ValueKey("external-review-all"),
      onTap: () => pushRoute(context, ReviewQueuePage()),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFont(
                  text: count == 0
                      ? "review-nothing".tr()
                      : externalCount("review-count", count),
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  maxLines: 2,
                ),
                if (count > 0)
                  TextFont(
                    text: externalCount("review-in-accounts", accounts),
                    fontSize: 13,
                    maxLines: 2,
                    textColor: externalSecondaryText(context),
                  ),
              ],
            ),
          ),
          SizedBox(width: 10),
          Button(
            key: const ValueKey("external-review-all-open"),
            label: "review-all".tr(),
            fontSize: 14,
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 16,
              vertical: 10,
            ),
            onTap: () => pushRoute(context, ReviewQueuePage()),
          ),
        ],
      ),
    );
  }
}

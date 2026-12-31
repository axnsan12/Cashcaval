import 'dart:async';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/balanceLineRow.dart';
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/deleteExternalSheet.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/matchingDay.dart';
import 'package:budget/pages/external/mergeExternalsSheet.dart';
import 'package:budget/pages/external/reviewActions.dart' show reviewIgnoreSeveral, reviewLinkSeveral, runReviewAction;
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/pages/external/reviewSelectionBar.dart';
import 'package:budget/pages/external/slateReview.dart' show stretchTitle;
import 'package:budget/pages/external/typedTransactionSheet.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/linkState.dart' show pendingAtBank;
import 'package:budget/struct/external/matchingDays.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/struct/external/slateStretch.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/textSearch.dart';
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/dateDivider.dart';
import 'package:budget/widgets/fab.dart';
import 'package:budget/widgets/fadeIn.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/globalLoadingProgress.dart' show IndeterminateProgressBar;
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart' show FlashingContainer;
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:budget/widgets/util/scrollToRow.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The filter chips that stand for neither a kind of source nor a match state: the balances, next to the sources, and the
// payments that the bank lists as pending, next to the states.
const String _balancesFilter = "balances";
const String _pendingFilter = "pending";

// Returns whether `transaction` matches the search: its merchant names contain the text, or one of
// its amounts starts with the typed number.
bool externalSearchMatches(ExternalTransaction transaction, String query) {
  if (SearchQuery(query).matchesAny([
    transaction.displayName,
    transaction.counterparty,
    transaction.note,
  ])) return true;
  return amountMatchesSearch([transaction.amount, transaction.originalAmount], query);
}

// The external transactions of one account, grouped by day (EA-22): the merchant name with the raw
// text below it, the badges of the sources that saw it, a tag on a payment that the bank lists as
// pending, voided rows struck through, and the amount with the match state below it. Rows before the clean
// slate are faint, and linked or ignored. The balances stand among them as lines (EA-49), each checked
// against the rows since the line before. Two rows of filter chips, for the sources and for the match state, and a search
// narrow the list. Each row of chips takes several, and a transaction passes when it fits one of each. This hides the
// lines, because the rows left would not add up to them, unless the user chose them too. Deleted rows show only under a
// chip of their own, with Restore as their one action. A flag beside a date marks a day at
// the end of which Cashcaval has the bank's balance (EA-73), and shows while the lines do. A tap opens the detail; a long
// press selects rows to delete (EA-53), or to merge (EA-71). "+" inserts a transaction (EA-52), records a balance or sets
// a clean slate.
class ExternalTransactionsPage extends StatefulWidget {
  const ExternalTransactionsPage({
    required this.account,
    this.scrollTo,
    this.scrollToBalance,
    this.beforeSlate,
    super.key,
  });

  final ExternalAccount account;
  // The clean slate whose stretch before it the page shows, with the balances checked in it. Null for the
  // whole list, in which nothing before the clean slate that applies is checked.
  final String? beforeSlate;
  // The row the page opens at and highlights. Without it, the page opens at the newest row.
  final ExternalTransaction? scrollTo;
  // The balance whose line the page opens at and highlights, instead of a row.
  final BalanceRowInput? scrollToBalance;

  @override
  State<ExternalTransactionsPage> createState() =>
      _ExternalTransactionsPageState();
}

class _ExternalTransactionsPageState extends State<ExternalTransactionsPage> {
  String search = "";
  // The chosen chips of each row, none for everything: `ExternalSourceKind`s and `_balancesFilter`, and
  // `ExternalMatchState`s and `_pendingFilter`.
  Set<Object> chosenSources = {};
  Set<Object> chosenStates = {};
  ExternalMatchStates states = ExternalMatchStates.empty;
  // Null until the first load.
  BalanceCheckData? balances;
  // The stretch that the page shows, for a page about one.
  SlateStretch? stretch;
  // The selected rows, by key.
  Set<String> selected = {};
  // PageFramework disposes it.
  final ScrollController scroll = ScrollController();
  bool flashTarget = false;

  ExternalAccount get account => widget.account;

  late final StreamSubscription<ReviewQueues> watchStates;

  // The rows of the last queue, for the first frame.
  List<ExternalTransaction>? firstRows;
  // Whether the queue has come. The rows wait for it, because the balance lines and the state chips would move them.
  bool loaded = false;
  String? statementExtension;

  // Takes the match states and the balances of the account's queue. Leaves them empty without one, as for an account
  // that was unlinked.
  void take(ReviewQueues queues) {
    loaded = true;
    ReviewQueue? queue = queues.queues.firstOrNull?.queue;
    statementExtension = queues.queues.firstOrNull?.statementExtension;
    states = queue == null ? ExternalMatchStates.empty : matchStatesOf(queue);
    balances = queue?.balances;
    stretch = queue?.stretch;
  }

  @override
  void initState() {
    super.initState();
    ReviewStore store = ReviewStore.of(database);
    ReviewQueues? last =
        store.last(accountPk: account.externalAccountPk, beforeSlate: widget.beforeSlate);
    if (last != null) {
      take(last);
      firstRows = last.queues.firstOrNull?.queue.newestFirst;
    } else {
      // Without a queue the rows still show, only without their states.
      store.load(accountPk: account.externalAccountPk, beforeSlate: widget.beforeSlate).then((_) {}, onError: (_) {
        if (mounted) setState(() => loaded = true);
      });
    }
    watchStates = store
        .watch(accountPk: account.externalAccountPk, beforeSlate: widget.beforeSlate)
        .listen((queues) {
      if (!mounted) return;
      // Without its clean slate the page has nothing to show.
      if (widget.beforeSlate != null && queues.queues.isEmpty) return popRoute(context);
      if (identical(queues, last)) return;
      last = queues;
      setState(() => take(queues));
    });
    if (widget.scrollTo != null) {
      goToTarget(rowKey(widget.scrollTo!.externalTransactionPk), widget.scrollTo!.eventDate);
    } else if (widget.scrollToBalance != null) {
      goToTarget(lineKey(widget.scrollToBalance!.key), widget.scrollToBalance!.time);
    }
  }

  // Scrolls to the row or the line that the page opens at, then flashes it.
  Future<void> goToTarget(Key key, DateTime date) async {
    // The search ends when it passes the day without the row or the line.
    while (!loaded || (widget.scrollToBalance != null && balances == null)) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    if (!mounted) return;
    // A deleted row shows only under its chip.
    if (widget.scrollTo case ExternalTransaction t when isDeleted(t)) {
      setState(() => chosenStates = {ExternalMatchState.deleted});
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    bool found = await scrollToRow(
      page: context,
      controller: scroll,
      date: date,
      isRow: (k) => k == key,
    );
    if (!found || !mounted) return;
    setState(() => flashTarget = true);
    // The flash runs on once started. A rebuild while it is set would start it again.
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) setState(() => flashTarget = false);
  }

  Key rowKey(String externalTransactionPk) => ValueKey("external-row-" + externalTransactionPk);
  Key lineKey(String balanceKey) => ValueKey("external-balance-" + balanceKey);

  @override
  void dispose() {
    watchStates.cancel();
    super.dispose();
  }

  late final Stream<List<ExternalTransaction>> transactions = database
      .externalAccountsDao
      .watchTransactions(account.externalAccountPk);
  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<ExternalTransaction>>(
      stream: transactions,
      initialData: firstRows,
      builder: (context, snapshot) => page(loaded ? snapshot.data : null),
    );
  }

  Widget page(List<ExternalTransaction>? all) {
    List<ExternalSourceKind> kinds = externalSourceKindsOf(
      (all ?? const []).fold(0, (bits, t) => bits | t.sourceKinds),
    );
    List<BalanceLine> lines = all == null ? const [] : balances?.reconciler.lines.lines ?? const [];
    if (widget.beforeSlate != null) {
      all = [
        for (ExternalTransaction t in all ?? const [])
          if (stretch?.rows.contains(t.externalTransactionPk) ?? false) t,
      ];
      lines = [
        for (BalanceLine line in lines)
          if (line.status != BalanceLineStatus.before) line,
      ];
    }
    List<Object> sourceChips = [if (lines.isNotEmpty) _balancesFilter, ...kinds];
    Map<Object, int> rowsOfState = {};
    for (ExternalTransaction t in all ?? const []) {
      for (Object state in statesOf(t)) {
        rowsOfState.update(state, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    List<Object> stateChips = [
      for (Object state in [...ExternalMatchState.values, _pendingFilter])
        if (rowsOfState.containsKey(state)) state,
    ];
    // A chip that went, such as that of a state without rows, narrows nothing.
    Set<Object> sources = chosenSources.intersection({...sourceChips});
    Set<Object> matchStates = chosenStates.intersection({...stateChips});
    bool passes(ExternalTransaction t) =>
        (!isDeleted(t) || matchStates.contains(ExternalMatchState.deleted)) &&
        (sources.isEmpty || externalSourceKindsOf(t.sourceKinds).any(sources.contains)) &&
        (matchStates.isEmpty || statesOf(t).any(matchStates.contains)) &&
        externalSearchMatches(t, search);
    List<ExternalTransaction> shown = [
      for (ExternalTransaction t in all ?? const [])
        if (passes(t)) t,
    ];
    bool filtered = sources.isNotEmpty || matchStates.isNotEmpty;
    bool showsLines = search.trim().isEmpty && (!filtered || sources.contains(_balancesFilter));
    if (!showsLines) lines = [];
    bool empty = shown.isEmpty && lines.isEmpty;
    List<ExternalTransaction> chosen = [
      for (ExternalTransaction t in shown)
        if (selected.contains(t.externalTransactionPk)) t,
    ];
    // Back clears the selection first, as in a list of transactions.
    return PopScope(
      canPop: chosen.isEmpty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) setState(() => selected = {});
      },
      child: PageFramework(
        title: stretch == null ? shadowAccountName(context, account) : stretchTitle(stretch!),
        capitalizeTitle: false,
        scrollController: scroll,
        dragDownToDismiss: true,
        horizontalPaddingConstrained: true,
        selectedTransactionsAppBar: selectionBar(chosen),
        floatingActionButton: AnimateFABDelayed(
          fab: AddFAB(
            key: const ValueKey("external-transactions-add"),
            tooltip: "add".tr(),
            onTap: () => openExternalAddMenu(context, account),
          ),
        ),
        slivers: [
          SliverToBoxAdapter(child: searchField()),
          // A single source, or one state that every row has, narrows nothing.
          if (sourceChips.length > 1)
            SliverToBoxAdapter(
              child: filterChips(
                key: const ValueKey("external-transactions-filters"),
                chips: sourceChips,
                chosen: sources,
                onChanged: (chosen) => chosenSources = chosen,
              ),
            ),
          if (stateChips.length > 1 || rowsOfState.values.any((n) => n < all!.length))
            SliverToBoxAdapter(
              child: filterChips(
                key: const ValueKey("external-transactions-states"),
                chips: stateChips,
                chosen: matchStates,
                onChanged: (chosen) => chosenStates = chosen,
              ),
            ),
          if (all == null)
            SliverToBoxAdapter(child: IndeterminateProgressBar())
          else if (empty)
            SliverToBoxAdapter(
              child: NoResults(
                message: all.isEmpty && !filtered && search.trim().isEmpty
                    ? "external-transactions-none".tr()
                    : "external-transactions-no-match".tr(),
              ),
            )
          else
            groupedList(
              shown,
              lines,
              matching: showsLines && widget.beforeSlate == null ? balances?.reconciler.matchingDays : null,
              selecting: chosen.isNotEmpty,
            ),
          // Keeps the last row clear of the Add button.
          SliverToBoxAdapter(child: SizedBox(height: 75)),
        ],
      ),
    );
  }

  bool isDeleted(ExternalTransaction t) => states.states[t.externalTransactionPk] == ExternalMatchState.deleted;

  Widget selectionBar(List<ExternalTransaction> chosen) => ReviewSelectionBar(
        rows: [for (ExternalTransaction x in chosen) (x, account)],
        busy: false,
        onClear: () => setState(() => selected = {}),
        actions: chosen.any(isDeleted)
            ? [
                ReviewSelectionBar.restoreAction(
                    () => runOn([for (ExternalTransaction t in chosen) if (isDeleted(t)) t], restoreExternals)),
              ]
            : [
          ReviewSelectionBar.deleteAction(() => runOn(chosen, openDeleteExternals)),
          ReviewSelectionBar.linkAction(() => runOn(chosen, reviewLinkSeveral)),
          if (chosen.length > 1) ReviewSelectionBar.mergeAction(() => runOn(chosen, openMergeExternals)),
          ReviewSelectionBar.ignoreAction(() => runOn(chosen, reviewIgnoreSeveral)),
        ],
      );

  // Runs an action on the selected rows. The selection stays when the user backs out of it.
  Future<void> runOn(
    List<ExternalTransaction> chosen,
    Future<bool> Function(BuildContext context, List<(ExternalTransaction, ExternalAccount)> rows) action,
  ) =>
      runReviewAction(() async {
        bool done = await action(context, [for (ExternalTransaction t in chosen) (t, account)]);
        if (done && mounted) setState(() => selected = {});
      });

  void toggle(String pk) => setState(() {
        if (!selected.remove(pk)) selected.add(pk);
      });

  Widget searchField() {
    return Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 6),
      child: TextInput(
        key: ValueKey("external-transactions-search"),
        labelText: "external-transactions-search".tr(),
        icon: externalIcon(Icons.search_outlined, Icons.search_rounded),
        onChanged: (value) => setState(() => search = value),
        onSubmitted: (value) => setState(() => search = value),
      ),
    );
  }

  // What the state chips go by: what the row of `t` says, and both for a linked row that awaits its statement.
  Set<Object> statesOf(ExternalTransaction t) {
    String pk = t.externalTransactionPk;
    ExternalMatchState? state = states.states[pk];
    return {
      if (state != null) state,
      if (state == ExternalMatchState.awaiting && states.linked.contains(pk)) ExternalMatchState.linked,
      if (pendingAtBank(t)) _pendingFilter,
    };
  }

  // A row of chips to choose several of.
  Widget filterChips({
    required Key key,
    required List<Object> chips,
    required Set<Object> chosen,
    required ValueChanged<Set<Object>> onChanged,
  }) {
    return SelectChips<Object>(
      key: key,
      items: chips,
      getSelected: chosen.contains,
      onSelected: (item) => setState(() => onChanged({
            ...chosen.where((o) => o != item),
            if (!chosen.contains(item)) item,
          })),
      // The colours of the badges and of the states on the rows.
      getCustomBorderColor: (item) => switch (item) {
        ExternalSourceKind kind => externalSourceColor(kind),
        ExternalMatchState state => externalMatchStateColor(context, state).withValues(alpha: 0.6),
        _ => null,
      },
      getLabel: (item) => switch (item) {
        _balancesFilter => "external-transactions-filter-balances".tr(),
        ExternalSourceKind kind => externalSourceKindName(kind),
        ExternalMatchState state => externalMatchStateName(state),
        _ => "external-transactions-filter-pending".tr(),
      },
    );
  }

  // The rows and the balance lines under a date divider for each day, the newest first. A line stands
  // above the rows of its day that happened before it, and above those without a time. The days that `matching` finds get
  // a flag.
  Widget groupedList(
    List<ExternalTransaction> shown,
    List<BalanceLine> lines, {
    required MatchingDays? matching,
    required bool selecting,
  }) {
    Set<String> beforeSlate = balances?.reconciler.lines.beforeSlate ?? const {};
    List<Object> items = [];
    DateTime? day;
    void add(Object item, DateTime time) {
      if (time.justDay() != day) {
        day = time.justDay();
        items.add(day!);
      }
      items.add(item);
    }

    int next = lines.length - 1;
    for (ExternalTransaction t in shown) {
      while (next >= 0 && lines[next].row.includes(t.eventDate)) {
        add(lines[next], lines[next].time);
        next--;
      }
      add(t, t.eventDate);
    }
    for (; next >= 0; next--) {
      add(lines[next], lines[next].time);
    }
    return SliverList.builder(
      itemCount: items.length,
      itemBuilder: (context, index) {
        Object item = items[index];
        if (item is DateTime) {
          Key key = ValueKey("external-day-${item.toIso8601String()}");
          if (matching?.matches(item) ?? false) {
            return MatchingDayDivider(
              key: key,
              date: item,
              onTap: () => openMatchingDaySheet(context, balances!, item),
            );
          }
          return DateDivider(
            key: key,
            date: item,
            useHorizontalPaddingConstrained: false,
            maxLines: 3,
          );
        }
        if (item is BalanceLine) {
          return flashing(
            BalanceLineRow(
              key: lineKey(item.row.key),
              data: balances!,
              line: item,
              onTap: () => item.row.cleanSlate
                  ? openCleanSlateSheet(context, account, editing: item.row.key)
                  : openBalanceLineSheet(context, balances!, item),
            ),
            item.row.key == widget.scrollToBalance?.key,
          );
        }
        ExternalTransaction t = item as ExternalTransaction;
        Widget row = ExternalTransactionRow(
          key: rowKey(t.externalTransactionPk),
          transaction: t,
          account: account,
          statementExtension: statementExtension,
          beforeSlate: beforeSlate.contains(t.externalTransactionPk),
          state: states.states[t.externalTransactionPk],
          inCashcaval:
              states.states[t.externalTransactionPk] ==
                  ExternalMatchState.awaiting &&
              states.linked.contains(t.externalTransactionPk),
          selected: selected.contains(t.externalTransactionPk),
          onLongPress: () => toggle(t.externalTransactionPk),
          // While rows are selected, a tap adds or removes the row.
          onTap: () => selecting
              ? toggle(t.externalTransactionPk)
              : pushRoute(
                  context,
                  ExternalTransactionPage(
                    externalTransactionPk: t.externalTransactionPk,
                  ),
                ),
        );
        return flashing(
          row,
          t.externalTransactionPk == widget.scrollTo?.externalTransactionPk,
        );
      },
    );
  }

  // Flashes the row or the line that the page opened at.
  Widget flashing(Widget row, bool target) => !target
      ? row
      : FlashingContainer(
          isAnimating: flashTarget,
          loopCount: 3,
          backgroundColor: Theme.of(context).colorScheme.secondaryContainer,
          child: row,
        );
}

// Returns the name a list shows for an external transaction: the renamed merchant, else what the
// source printed.
String externalTransactionName(ExternalTransaction transaction) {
  for (String? name in [
    transaction.displayName,
    transaction.counterparty,
    transaction.note,
  ]) {
    if (name != null && name.trim().isNotEmpty) return name.trim();
  }
  return "external-transaction-unnamed".tr();
}

// Shows `text` struck through, for a voided row, or as plain TextFont otherwise.
class ExternalStruckText extends StatelessWidget {
  const ExternalStruckText({
    required this.text,
    required this.struck,
    this.fontSize = 15,
    this.fontWeight = FontWeight.normal,
    this.textColor,
    this.textAlign = TextAlign.start,
    this.maxLines,
    super.key,
  });

  final String text;
  final bool struck;
  final double fontSize;
  final FontWeight fontWeight;
  final Color? textColor;
  final TextAlign textAlign;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    if (!struck) {
      return TextFont(
        text: text,
        fontSize: fontSize,
        fontWeight: fontWeight,
        textColor: textColor,
        textAlign: textAlign,
        maxLines: maxLines,
      );
    }
    Color color = textColor ?? getColor(context, "black");
    return TextFont(
      text: "",
      fontSize: fontSize,
      textAlign: textAlign,
      maxLines: maxLines,
      richTextSpan: [
        TextSpan(
          text: text,
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: fontWeight,
            color: color,
            decoration: TextDecoration.lineThrough,
            decorationColor: color,
            fontFamily: textFontFamily(),
            fontFamilyFallback: const ['Inter'],
          ),
        ),
      ],
    );
  }
}

// One external transaction in the list. The amount and the match state stay on the right; the name,
// the raw text and the badges wrap on the left.
class ExternalTransactionRow extends StatelessWidget {
  const ExternalTransactionRow({
    required this.transaction,
    required this.account,
    required this.onTap,
    required this.statementExtension,
    this.beforeSlate = false,
    this.state,
    this.inCashcaval = false,
    this.selected = false,
    this.inSheet = false,
    this.onLongPress,
    super.key,
  });

  final ExternalTransaction transaction;
  final ExternalAccount account;
  final VoidCallback onTap;
  final String? statementExtension;
  final bool beforeSlate;
  // The match state, or null for none.
  final ExternalMatchState? state;
  // Whether a row that awaits the next statement is linked to a Cashcaval entry already.
  final bool inCashcaval;
  final bool selected;
  // Whether the row stands in a sheet that has no padding of its own. Its text then starts below the title of the sheet,
  // its highlight has round corners, and it names its day, which a list has above it.
  final bool inSheet;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    if (!inSheet) return _row(context);
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 8, vertical: 1),
      child: _row(context),
    );
  }

  Widget _row(BuildContext context) {
    ExternalTransaction t = transaction;
    Color faint = getColor(context, "textLight");
    bool voided = t.status == ExternalRowStatus.voided || state == ExternalMatchState.deleted;
    String name = externalTransactionName(t);
    String raw = (t.counterparty ?? "").trim();
    bool foreign =
        t.amount != null &&
        t.originalAmount != null &&
        t.originalCurrency != null;
    return Opacity(
      opacity: beforeSlate || state == ExternalMatchState.cancelledOut ? 0.5 : 1,
      child: Tappable(
        // The tint of a selected transaction in a list.
        color: !selected
            ? Colors.transparent
            : appStateSettings["materialYou"] == true
            ? Theme.of(context).colorScheme.secondaryContainer.withValues(alpha: 0.8)
            : getColor(context, "black").withValues(alpha: 0.1),
        borderRadius: inSheet ? 13 : 0,
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: EdgeInsetsDirectional.symmetric(
            horizontal: inSheet ? 10 : 18,
            vertical: inSheet ? 9 : 7,
          ),
          child: ExternalAmountRow(
            leading: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ExternalStruckText(text: name, struck: voided, maxLines: 2),
                if (raw.isNotEmpty && raw != name)
                  TextFont(
                    text: raw,
                    fontSize: 12,
                    maxLines: 2,
                    textColor: faint,
                  ),
                Padding(
                  padding: const EdgeInsetsDirectional.only(top: 2),
                  child: Wrap(
                    runSpacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (inSheet)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(end: 6),
                          child: TextFont(
                            text: externalDateText(t.eventDate),
                            fontSize: 13,
                            textColor: faint,
                          ),
                        ),
                      for (ExternalSourceKind kind in externalSourceKindsOf(
                        t.sourceKinds,
                      ))
                        ExternalSourceBadge(
                          kind: kind,
                          statementExtension: statementExtension,
                        ),
                      if (pendingAtBank(t))
                        KeyedSubtree(
                          key: ValueKey("external-pending-tag"),
                          child: TransactionTag(
                            color: Colors.grey,
                            name: "external-transactions-pending".tr(),
                            margin: EdgeInsetsDirectional.zero,
                          ),
                        ),
                      if (inCashcaval)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(start: 4),
                          child: TextFont(
                            text: "external-transactions-in-cashcaval".tr(),
                            fontSize: 12,
                            textColor: faint,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            trailing: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                ExternalStruckText(
                  key: ValueKey("external-row-amount"),
                  text: externalRowAmountText(context, t, account: account),
                  struck: voided,
                  fontWeight: FontWeight.bold,
                  textAlign: TextAlign.end,
                  maxLines: 2,
                  textColor: externalRowAmountColor(context, t),
                ),
                if (foreign)
                  TextFont(
                    text: externalOriginalAmountText(
                      context,
                      t.originalAmount!,
                      t.originalCurrency!,
                    ),
                    fontSize: 12,
                    textAlign: TextAlign.end,
                    maxLines: 2,
                    textColor: faint,
                  ),
                if (state != null)
                  TextFont(
                    key: ValueKey("external-row-state"),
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
      ),
    );
  }
}

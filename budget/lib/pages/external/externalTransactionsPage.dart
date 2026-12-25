import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/balanceLineRow.dart';
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/deleteExternalSheet.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/reviewActions.dart' show runReviewAction, sumOfRows;
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/pages/external/reviewSelectionBar.dart';
import 'package:budget/pages/external/slateReview.dart' show stretchTitle;
import 'package:budget/pages/external/typedTransactionSheet.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/decisions.dart' show markedVoid;
import 'package:budget/struct/external/linkState.dart' show pendingAtBank;
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/slateStretch.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/dateDivider.dart';
import 'package:budget/widgets/fab.dart';
import 'package:budget/widgets/fadeIn.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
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

// The filter chips of the list: every row, only the balances, the rows that the bank lists as pending
// when there are any, or those that a source of one kind saw. Rows to review are the review queue's.
const String _allFilter = "all";
const String _balancesFilter = "balances";
const String _pendingFilter = "pending";

// Returns whether `transaction` passes the filter chip `filter`.
bool externalFilterMatches(ExternalTransaction transaction, String filter) {
  if (filter == _allFilter) return true;
  if (filter == _balancesFilter) return false;
  if (filter == _pendingFilter) return pendingAtBank(transaction);
  return externalSourceKindsOf(transaction.sourceKinds)
      .any((kind) => kind.name == filter);
}

// Turns a typed amount into the digits of `toStringAsFixed`: "1.204,50" and "1,204.50" both give
// "1204.50". Returns null when the text holds no digits.
String? _searchedAmount(String query) {
  String text = query.replaceAll(RegExp(r'[^0-9.,]'), "");
  if (!text.contains(RegExp(r'[0-9]'))) return null;
  int dot = text.lastIndexOf(".");
  int comma = text.lastIndexOf(",");
  if (dot >= 0 && comma >= 0) {
    String grouping = dot < comma ? "." : ",";
    text = text.replaceAll(grouping, "");
  }
  return text.replaceAll(",", ".");
}

// Returns whether `transaction` matches the search: its merchant names contain the text, or one of
// its amounts starts with the typed number.
bool externalSearchMatches(ExternalTransaction transaction, String query) {
  String text = query.trim().toLowerCase();
  if (text.isEmpty) return true;
  for (String? name in [
    transaction.displayName,
    transaction.counterparty,
    transaction.note,
  ]) {
    if (name != null && name.toLowerCase().contains(text)) return true;
  }
  String? digits = _searchedAmount(text);
  if (digits == null) return false;
  for (double? amount in [transaction.amount, transaction.originalAmount]) {
    if (amount != null && amount.abs().toStringAsFixed(2).startsWith(digits))
      return true;
  }
  return false;
}

// The external transactions of one account, grouped by day (EA-22): the merchant name with the raw
// text below it, the badges of the sources that saw it, a tag on a payment that the bank lists as
// pending, voided rows struck through, and the amount with the match state below it. Rows before the clean
// slate are faint and carry no state. The balances stand among them as lines (EA-49), each checked
// against the rows since the line before. Filter chips and a search narrow the list, which hides the
// lines, because the rows left would not add up to them. A tap opens the detail; a long press selects
// rows to delete (EA-53). "+" inserts a transaction (EA-52), records a balance or sets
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
  String filter = _allFilter;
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

  late final ExternalReviewWatch<ReviewQueue?> watchStates =
      ExternalReviewWatch(
        load: () async {
          ExternalAccount current = await database.externalAccountsDao.getAccount(
                account.externalAccountPk,
              ) ??
              account;
          return widget.beforeSlate == null
              ? loadReviewQueue(database, current)
              : loadStretchQueue(database, current, widget.beforeSlate!);
        },
        onData: (loaded) {
          if (!mounted) return;
          // Without its clean slate the page has nothing to show.
          if (loaded == null) return popRoute(context);
          setState(() {
            states = matchStatesOf(loaded);
            balances = loaded.balances;
            stretch = loaded.stretch;
          });
        },
      );

  @override
  void initState() {
    super.initState();
    watchStates.start();
    if (widget.scrollTo != null) {
      goToTarget(rowKey(widget.scrollTo!.externalTransactionPk), widget.scrollTo!.eventDate);
    } else if (widget.scrollToBalance != null) {
      goToTarget(lineKey(widget.scrollToBalance!.key), widget.scrollToBalance!.time);
    }
  }

  // Scrolls to the row or the line that the page opens at, then flashes it.
  Future<void> goToTarget(Key key, DateTime date) async {
    // The lines load after the rows, and the search ends when it passes the day without them.
    while (widget.scrollToBalance != null && balances == null) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    if (!mounted) return;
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
    watchStates.dispose();
    super.dispose();
  }

  late final Stream<List<ExternalTransaction>> transactions = database
      .externalAccountsDao
      .watchTransactions(account.externalAccountPk);
  late final Stream<ExternalImport?> lastStatement = database
      .externalAccountsDao
      .watchLastImportOfKind(
        account.externalAccountPk,
        ExternalSourceKind.statement,
      );

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<ExternalImport?>(
      stream: lastStatement,
      builder: (context, statement) => StreamBuilder<List<ExternalTransaction>>(
        stream: transactions,
        builder: (context, snapshot) =>
            page(snapshot.data, statementExtensionOf(statement.data)),
      ),
    );
  }

  Widget page(List<ExternalTransaction>? all, String? statementExtension) {
    List<ExternalSourceKind> kinds = externalSourceKindsOf(
      (all ?? const []).fold(0, (bits, t) => bits | t.sourceKinds),
    );
    List<BalanceLine> lines = balances?.reconciler.lines.lines ?? const [];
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
    List<String> filters = [
      _allFilter,
      if (lines.isNotEmpty) _balancesFilter,
      if ((all ?? const []).any(pendingAtBank)) _pendingFilter,
      for (ExternalSourceKind k in kinds) k.name,
    ];
    if (!filters.contains(filter)) filter = _allFilter;
    List<ExternalTransaction> shown = [
      for (ExternalTransaction t in all ?? const [])
        if (externalFilterMatches(t, filter) && externalSearchMatches(t, search))
          t,
    ];
    if (search.trim().isNotEmpty || (filter != _allFilter && filter != _balancesFilter)) lines = [];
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
        title: stretch == null ? account.name : stretchTitle(stretch!),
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
          SliverToBoxAdapter(child: filterChips(filters)),
          if (all != null && empty)
            SliverToBoxAdapter(
              child: NoResults(
                message: all.isEmpty && filter == _allFilter && search.trim().isEmpty
                    ? "external-transactions-none".tr()
                    : "external-transactions-no-match".tr(),
              ),
            )
          else
            groupedList(shown, lines, statementExtension, selecting: chosen.isNotEmpty),
          // Keeps the last row clear of the Add button.
          SliverToBoxAdapter(child: SizedBox(height: 75)),
        ],
      ),
    );
  }

  Widget selectionBar(List<ExternalTransaction> chosen) => ReviewSelectionBar(
        count: chosen.length,
        total: sumOfRows(chosen),
        formatTotal: (total) => externalAmountText(context, total, account: account, plus: false),
        busy: false,
        onClear: () => setState(() => selected = {}),
        actions: [
          ReviewSelectionBar.deleteAction(
            () => runReviewAction(() async {
              bool deleted = await openDeleteExternals(
                context,
                [for (ExternalTransaction t in chosen) (t, account)],
              );
              if (deleted && mounted) setState(() => selected = {});
            }),
          ),
        ],
      );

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

  Widget filterChips(List<String> filters) {
    return SelectChips<String>(
      key: ValueKey("external-transactions-filters"),
      items: filters,
      wrapped: true,
      allowMultipleSelected: false,
      getSelected: (item) => item == filter,
      onSelected: (item) => setState(() => filter = item),
      getLabel: (item) => switch (item) {
        _allFilter => "all".tr(),
        _balancesFilter => "external-transactions-filter-balances".tr(),
        _pendingFilter => "external-transactions-filter-pending".tr(),
        _ => externalSourceKindName(ExternalSourceKind.values.byName(item)),
      },
    );
  }

  // The rows and the balance lines under a date divider for each day, the newest first. A line stands
  // above the rows of its day that happened before it, and above those without a time.
  Widget groupedList(
    List<ExternalTransaction> shown,
    List<BalanceLine> lines,
    String? statementExtension, {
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
          return DateDivider(
            key: ValueKey("external-day-${item.toIso8601String()}"),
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
          markedVoid: markedVoid(
            balances?.linkState.decisions[t.externalTransactionPk],
          ),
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
    this.statementExtension,
    this.beforeSlate = false,
    this.state,
    this.inCashcaval = false,
    this.markedVoid = false,
    this.selected = false,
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
  // Whether the user marked it void, which Cashcaval up to 7.1.1 offered.
  final bool markedVoid;
  final bool selected;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    ExternalTransaction t = transaction;
    Color faint = getColor(context, "textLight");
    bool voided = t.status == ExternalRowStatus.voided || markedVoid;
    String name = externalTransactionName(t);
    String raw = (t.counterparty ?? "").trim();
    double value = t.amount ?? t.originalAmount ?? 0;
    String amount = t.amount != null
        ? externalAmountText(context, t.amount!, account: account)
        : t.originalAmount != null && t.originalCurrency != null
        ? externalOriginalAmountText(
            context,
            t.originalAmount!,
            t.originalCurrency!,
          )
        : "–";
    bool foreign =
        t.amount != null &&
        t.originalAmount != null &&
        t.originalCurrency != null;
    return Opacity(
      opacity: beforeSlate ? 0.5 : 1,
      child: Tappable(
        // The tint of a selected transaction in a list.
        color: !selected
            ? Colors.transparent
            : appStateSettings["materialYou"] == true
            ? Theme.of(context).colorScheme.secondaryContainer.withValues(alpha: 0.8)
            : getColor(context, "black").withValues(alpha: 0.1),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(
            horizontal: 18,
            vertical: 7,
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
                  text: amount,
                  struck: voided,
                  fontWeight: FontWeight.bold,
                  textAlign: TextAlign.end,
                  maxLines: 2,
                  textColor: value < 0
                      ? getColor(context, "expenseAmount")
                      : getColor(context, "incomeAmount"),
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
                if (state != null && !beforeSlate)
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

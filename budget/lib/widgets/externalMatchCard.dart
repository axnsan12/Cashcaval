import 'dart:math';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/openTransaction.dart'
    show openCompositeEditor, openStoredTransaction;
import 'package:budget/pages/external/deleteExternalSheet.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalTransactionPage.dart'
    show externalDateText;
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/mergeExternalsSheet.dart' show openMergeExternals;
import 'package:budget/pages/external/goToTransaction.dart';
import 'package:budget/pages/external/pairActions.dart';
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/pages/external/splitSourcesSheet.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/linkState.dart' show confirmedByCompleteSource;
import 'package:budget/struct/external/matching.dart' show MatchReason, estimatePass, openEntryPass;
import 'package:budget/struct/external/postingDelay.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/balanceNumbersCard.dart' show AccountColorDot;
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:provider/provider.dart';

// The cards of the review queue (docs/features/external-accounts.md §5.6): suggestions that pair a
// bank row with a Cashcaval proposal and say why (EA-24, EA-28), and conflicts with their actions
// (EA-27).

// Returns the words for why the engine paired a bank row and an entry: "Same amount · 1 day apart ·
// names partly agree". `money` formats the amount difference, or the net of the entry that the bank's amount is; `separator`
// joins the parts. With `estimate`, what an entry in another currency paid and whether it is an expense, the difference is
// one from its estimate.
String matchReasonWords(
  MatchReason reason, {
  required String Function(double amount) money,
  (String, bool)? estimate,
  String separator = " · ",
  bool capitalize = true,
}) {
  double? similarity = reason.similarity;
  double? difference = reason.amountDifference;
  List<String> parts = [
    if (difference != null && estimate != null) estimate.$1,
    reason.net != null
        ? "links-net".tr(args: [money(reason.net!)])
        : difference == null
        ? "review-reason-same-amount".tr()
        : (estimate == null
                ? "review-reason-amount-differs"
                // An expense is over its estimate when the bank took more.
                : (difference < 0) == estimate.$2
                ? "review-reason-over-estimate"
                : "review-reason-under-estimate")
            .tr(args: [money(difference.abs())]),
    if (reason.gap != null)
      reason.gap == 0
          ? "review-reason-same-day".tr()
          : externalCount("review-reason-days-apart", reason.gap!.abs()),
    if (reason.namesEqual || (similarity != null && similarity >= 1))
      "review-reason-names-agree".tr()
    else if (similarity != null && similarity > 0)
      "review-reason-names-partly-agree".tr()
    else if (similarity != null)
      "review-reason-names-differ".tr(),
  ];
  String text = parts.join(separator);
  if (!capitalize || text.isEmpty) return text;
  return text.substring(0, 1).toUpperCase() + text.substring(1);
}

// Returns the `estimate` of matchReasonWords when a match compared the bank's amount with the estimate of an entry in
// another currency. Null for any other match.
(String, bool)? comparedEstimate(BuildContext context, ExternalMatch? match, ReviewEntry? entry) {
  if (entry == null) return null;
  if (!entry.resolved.estimated && match?.pass != estimatePass && match?.pass != openEntryPass) return null;
  String? original = entryOriginalText(context, entry.resolved);
  return original == null ? null : (original, entry.resolved.total < 0);
}

// "Nov 1 – Nov 2", or one day when every date falls on it. Two days less than 12 months apart name a year that isn't this
// one only once: "Nov 20 – Dec 25, 2026", and in 2027 "Dec 25, 2026 – Jan 1". Any further apart, both have their year.
String reviewDateRange(Iterable<DateTime> dates) {
  List<DateTime> days = [for (DateTime d in dates) d.justDay()]..sort();
  if (days.isEmpty) return "";
  if (days.first == days.last) return externalDateText(days.first);
  DateTime first = days.first;
  DateTime last = days.last;
  String text(DateTime day, bool year) => getWordedDateShort(day, includeYear: year, showTodayTomorrow: false);
  bool apart = !last.isBefore(DateTime(first.year + 1, first.month, first.day));
  bool endHasYear = apart || last.year != DateTime.now().year;
  return text(first, apart || !endHasYear && first.year != last.year) + " – " + text(last, endHasYear);
}

// The badge of the source a bank row shows on a card: the first kind that saw it.
Widget _sourceBadge(ExternalTransaction x, String? statementExtension) {
  List<ExternalSourceKind> kinds = externalSourceKindsOf(x.sourceKinds);
  if (kinds.isEmpty) return SizedBox.shrink();
  return ExternalSourceBadge(
    kind: kinds.first,
    statementExtension: statementExtension,
  );
}

// One line of a card's pairs: a badge, a name, a date and an amount, in aligned columns.
class ReviewPairLine extends StatelessWidget {
  const ReviewPairLine({
    required this.badge,
    required this.name,
    required this.date,
    required this.amount,
    this.amountText,
    this.faintAmount = false,
    super.key,
  });

  final Widget badge;
  final String name;
  final String date;
  final double amount;
  // The amount as the line shows it, when it is more than `amount` in the account's currency.
  final String? amountText;
  final bool faintAmount;

  @override
  Widget build(BuildContext context) {
    ExternalAccount? account = _ReviewCardScope.of(context);
    String text = amountText != null
        ? amountText!
        : account == null
        ? signedMoneyText(Provider.of<AllWallets>(context, listen: false), amount, currency: null, plus: false)
        : externalAmountText(context, amount, account: account);
    ReviewColumnWidths? columns = ReviewColumns.of(context);
    // Large text leaves the name too little room beside the columns, so it stands above them.
    bool nameAbove = MediaQuery.textScalerOf(context).scale(14) / 14 > 1.3;
    Widget nameText = AccountText(
      text: name,
      fontSize: 14,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
    // The badge, the date and the amount each take the width of the widest of their kind in the
    // list, at most a share of the row, so they line up across cards and the amounts end at the
    // right edge. The name takes the rest. Name and date wrap, so large text doesn't overflow or
    // cut a due date off.
    Widget columnsRow = LayoutBuilder(
      builder: (context, constraints) => Row(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.25),
            child: _ColumnSlot(column: columns?.badge, child: badge),
          ),
          SizedBox(width: 6),
          if (!nameAbove) ...[
            Expanded(child: nameText),
            SizedBox(width: 6),
          ],
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: constraints.maxWidth * (nameAbove ? 0.3 : 0.2)),
            child: _ColumnSlot(
              column: columns?.date,
              child: TextFont(
                text: date,
                fontSize: 12,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                textColor: getColor(context, "textLight"),
              ),
            ),
          ),
          if (nameAbove) Spacer() else SizedBox(width: 8),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.4),
            child: _ColumnSlot(
              column: columns?.amount,
              alignEnd: true,
              child: TextFont(
                text: text,
                fontSize: 14,
                fontWeight: FontWeight.bold,
                textAlign: TextAlign.end,
                maxLines: 2,
                textColor: faintAmount
                    ? getColor(context, "textInactive")
                    : amount < 0
                    ? getColor(context, "expenseAmount")
                    : getColor(context, "incomeAmount"),
              ),
            ),
          ),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 2),
      child: nameAbove
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [nameText, SizedBox(height: 2), columnsRow],
            )
          : columnsRow,
    );
  }
}

// The pair line of a bank row: the badge of its source, its name, date and amount.
Widget _bankLine(
  BuildContext context,
  ExternalTransaction row,
  ExternalAccount account,
  String? statementExtension, {
  String? name,
}) => ReviewPairLine(
  badge: _sourceBadge(row, statementExtension),
  name: name ?? externalTransactionName(row),
  date: externalDateText(row.eventDate),
  amount: row.amount ?? row.originalAmount ?? 0,
  amountText: externalRowAmountText(context, row, account: account),
);

// The pair line of a Cashcaval entry, with the tag of the account that it is in. `due` marks an upcoming one.
Widget _entryLine(
  BuildContext context,
  ReviewEntry entry,
  ExternalAccount account, {
  bool due = false,
}) => ReviewPairLine(
  badge: reviewCashcavalTag(
    context,
    Provider.of<AllWallets>(context, listen: false).indexedByPk[entry.resolved.walletPk],
    isOther: entry.resolved.walletPk != account.walletFk,
  ),
  name: entry.resolved.title,
  date: due
      ? "review-due".tr(args: [externalDateText(entry.resolved.date)])
      : externalDateText(entry.resolved.date),
  amount: entry.resolved.total,
  amountText: entryAmountText(context, entry.resolved, account: account),
  faintAmount: due,
);

// The box around the pair lines of a card.
class _PairsBox extends StatelessWidget {
  const _PairsBox({required this.pairs});

  final List<Widget> pairs;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsetsDirectional.only(top: 6, bottom: 4),
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: getColor(context, "white").withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: pairs,
      ),
    );
  }
}

// The columns of the review cards below it: the badge, the date and the amount columns, each as
// wide as the widest of its cells laid out under it. When `resetKey` changes, such as when the list
// shows other cards, the columns measure their cells again. A card without columns above it makes
// its own, so its lines still align.
class ReviewColumns extends StatefulWidget {
  const ReviewColumns({required this.child, this.resetKey, super.key});

  final Widget child;
  final Object? resetKey;

  // Returns the columns above `context`, or null outside them.
  static ReviewColumnWidths? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ReviewColumnsScope>()?.widths;

  @override
  State<ReviewColumns> createState() => _ReviewColumnsState();
}

class ReviewColumnWidths {
  final ReviewColumnWidth badge = ReviewColumnWidth();
  final ReviewColumnWidth date = ReviewColumnWidth();
  final ReviewColumnWidth amount = ReviewColumnWidth();

  List<ReviewColumnWidth> get all => [badge, date, amount];
}

class _ReviewColumnsState extends State<ReviewColumns> {
  final ReviewColumnWidths widths = ReviewColumnWidths();

  @override
  void didUpdateWidget(ReviewColumns oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resetKey != widget.resetKey) {
      for (ReviewColumnWidth w in widths.all) {
        w.remeasure();
      }
    }
  }

  @override
  void dispose() {
    for (ReviewColumnWidth w in widths.all) {
      w.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _ReviewColumnsScope(widths: widths, child: widget.child);
}

class _ReviewColumnsScope extends InheritedWidget {
  const _ReviewColumnsScope({required this.widths, required super.child});

  final ReviewColumnWidths widths;

  @override
  bool updateShouldNotify(_ReviewColumnsScope oldWidget) => oldWidget.widths != widths;
}

// The width of one column. Cells report their widths as they lay out, and the widest one becomes the
// width after the frame, so layout never changes it midway.
class ReviewColumnWidth extends ChangeNotifier {
  double value = 0;
  // The widest cell reported since the last remeasure.
  double _widest = 0;
  bool _commitScheduled = false;
  bool _disposed = false;

  void report(double width) {
    if (width <= _widest) return;
    _widest = width;
    _scheduleCommit();
  }

  // Has every cell lay out and report again; the width keeps its value until they have.
  void remeasure() {
    _widest = 0;
    notifyListeners();
    _scheduleCommit();
  }

  void _scheduleCommit() {
    if (_commitScheduled) return;
    _commitScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _commitScheduled = false;
      if (_disposed || _widest == value) return;
      value = _widest;
      notifyListeners();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

// Lays out a cell at its own width and takes its column's width, at most the incoming maximum. The
// cell sits at the start, or at the end with `alignEnd`.
class _ColumnSlot extends SingleChildRenderObjectWidget {
  const _ColumnSlot({required this.column, this.alignEnd = false, required super.child});

  final ReviewColumnWidth? column;
  final bool alignEnd;

  @override
  _RenderColumnSlot createRenderObject(BuildContext context) =>
      _RenderColumnSlot(column, alignEnd, Directionality.of(context));

  @override
  void updateRenderObject(BuildContext context, _RenderColumnSlot renderObject) {
    renderObject
      ..column = column
      ..alignEnd = alignEnd
      ..textDirection = Directionality.of(context);
  }
}

class _RenderColumnSlot extends RenderShiftedBox {
  _RenderColumnSlot(this._column, this._alignEnd, this._textDirection) : super(null);

  ReviewColumnWidth? _column;
  bool _alignEnd;
  TextDirection _textDirection;

  set column(ReviewColumnWidth? value) {
    if (value == _column) return;
    if (attached) _column?.removeListener(markNeedsLayout);
    _column = value;
    if (attached) _column?.addListener(markNeedsLayout);
    markNeedsLayout();
  }

  set alignEnd(bool value) {
    if (value == _alignEnd) return;
    _alignEnd = value;
    markNeedsLayout();
  }

  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _column?.addListener(markNeedsLayout);
  }

  @override
  void detach() {
    _column?.removeListener(markNeedsLayout);
    super.detach();
  }

  @override
  void performLayout() {
    RenderBox? cell = child;
    if (cell == null) {
      size = constraints.smallest;
      return;
    }
    cell.layout(constraints.loosen(), parentUsesSize: true);
    double own = cell.size.width;
    _column?.report(own);
    size = constraints.constrain(Size(max(own, _column?.value ?? 0), cell.size.height));
    bool atRight = _alignEnd != (_textDirection == TextDirection.rtl);
    (cell.parentData as BoxParentData).offset = Offset(
      atRight ? size.width - cell.size.width : 0,
      (size.height - cell.size.height) / 2,
    );
  }
}

// Gives the pair lines below it the account whose amounts they format.
class _ReviewCardScope extends InheritedWidget {
  const _ReviewCardScope({required this.account, required super.child});

  final ExternalAccount account;

  static ExternalAccount? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_ReviewCardScope>()
      ?.account;

  @override
  bool updateShouldNotify(_ReviewCardScope oldWidget) =>
      oldWidget.account != account;
}

// The tag of a Cashcaval entry on a card: the name of its account with the circle in the account's color. `isOther` tints
// it for an account that the shadow account isn't compared with.
Widget reviewCashcavalTag(BuildContext context, TransactionWallet? wallet, {bool isOther = false}) =>
    TransactionTag(
      leading: wallet == null
          ? null
          : Padding(
              padding: const EdgeInsetsDirectional.only(end: 3),
              child: AccountColorDot(wallet: wallet, size: 7),
            ),
      color: isOther ? Theme.of(context).colorScheme.tertiary : Colors.grey,
      name: wallet?.name ?? "review-cashcaval-tag".tr(),
      margin: EdgeInsetsDirectional.zero,
    );

// A card of the review queue: the account and dates on top, the pairs in a box, the reason, a note
// and the action buttons.
class ReviewCardFrame extends StatelessWidget {
  const ReviewCardFrame({
    required this.account,
    required this.header,
    required this.dates,
    required this.pairs,
    required this.actions,
    this.reason,
    this.note,
    super.key,
  });

  final ExternalAccount account;
  final String header;
  final String dates;
  final List<Widget> pairs;
  final String? reason;
  final String? note;
  final Widget actions;

  @override
  Widget build(BuildContext context) {
    Color faint = getColor(context, "textLight");
    Widget card = _ReviewCardScope(
      account: account,
      child: ExternalCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ExternalAmountRow(
              trailingShare: 0.4,
              leading: AccountText(
                text: header,
                fontSize: 12,
                maxLines: 3,
                textColor: faint,
              ),
              trailing: TextFont(
                text: dates,
                fontSize: 12,
                maxLines: 2,
                textAlign: TextAlign.end,
                textColor: faint,
              ),
            ),
            _PairsBox(pairs: pairs),
            if (reason != null)
              AccountText(
                key: const ValueKey("review-card-reason"),
                text: reason!,
                fontSize: 13,
                maxLines: 4,
                textColor: externalSecondaryText(context),
              ),
            if (note != null)
              Padding(
                padding: const EdgeInsetsDirectional.only(top: 4),
                child: TextFont(
                  key: const ValueKey("review-card-note"),
                  text: note!,
                  fontSize: 13,
                  maxLines: 5,
                  textColor: getColor(context, "warningOrange"),
                ),
              ),
            SizedBox(height: 8),
            actions,
          ],
        ),
      ),
    );
    return ReviewColumns.of(context) == null ? ReviewColumns(child: card) : card;
  }
}

// A row of card buttons that share the width; the last may be the ⋮ button.
class ReviewCardButtons extends StatelessWidget {
  const ReviewCardButtons({
    required this.buttons,
    this.onMore,
    this.busy = false,
    this.deletes = false,
    super.key,
  });

  // Labels with their actions, the primary one first.
  final List<(Key, String, VoidCallback)> buttons;
  // Whether the primary action deletes something, which gives its button the colours of an error.
  final bool deletes;
  final VoidCallback? onMore;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    List<Widget> children = [];
    for (int i = 0; i < buttons.length; i++) {
      (Key, String, VoidCallback) b = buttons[i];
      if (i > 0) children.add(SizedBox(width: 8));
      children.add(
        Expanded(
          child: Button(
            key: b.$1,
            label: b.$2,
            fontSize: 14,
            expandedLayout: true,
            disabled: busy,
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 10,
              vertical: 10,
            ),
            color: i > 0
                ? getColor(context, "lightDarkAccentHeavyLight")
                : deletes
                ? colors.errorContainer
                : null,
            textColor: i > 0
                ? getColor(context, "black")
                : deletes
                ? colors.onErrorContainer
                : null,
            onTap: b.$3,
          ),
        ),
      );
    }
    if (onMore != null) children.add(ReviewMoreButton(onTap: busy ? null : onMore));
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: children,
    );
  }
}

// The ⋮ button of a review card.
class ReviewMoreButton extends StatelessWidget {
  const ReviewMoreButton({required this.onTap, super.key});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => IconButton(
    key: const ValueKey("review-card-more"),
    tooltip: "review-more".tr(),
    onPressed: onTap,
    icon: Icon(externalIcon(Icons.more_vert_outlined, Icons.more_vert_rounded)),
  );
}

// Suggestions.

// What the ⋮ sheet of a pair returns for Not a Pair.
const String _notAPair = "not-a-pair";

// What the ⋮ sheet of a conflict returns for the action that isn't in the bar.
const String _thirdAction = "third-action";

class ExternalSuggestionCard extends StatefulWidget {
  const ExternalSuggestionCard({
    required this.card,
    required this.account,
    required this.statementExtension,
    this.kindHint,
    this.otherAccount,
    this.otherStatementExtension,
    super.key,
  });

  final SuggestionCard card;
  final ExternalAccount account;
  // The file type of the account's statements, for the statement badge.
  final String? statementExtension;
  // The kind hint of the row's primary source row: "cashback" makes a refund card add cashback.
  final String? kindHint;
  // The other external account of a transfer suggestion.
  final ExternalAccount? otherAccount;
  // The file type of that account's statements.
  final String? otherStatementExtension;

  @override
  State<ExternalSuggestionCard> createState() => _ExternalSuggestionCardState();
}

class _ExternalSuggestionCardState extends State<ExternalSuggestionCard> {
  bool busy = false;

  SuggestionCard get card => widget.card;
  ExternalAccount get account => widget.account;
  ExternalTransaction get x => card.row.x;
  String get pk => card.row.pk;

  String money(double amount) =>
      externalAmountText(context, amount, account: account, plus: false);

  TransactionWallet? walletOf(String walletPk) =>
      Provider.of<AllWallets>(context, listen: false).indexedByPk[walletPk];

  Future<void> act(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    await runReviewAction(action);
    if (mounted) setState(() => busy = false);
  }

  TransactionLinkType get refundType => widget.kindHint == "cashback"
      ? TransactionLinkType.cashback
      : TransactionLinkType.refund;

  // Links the card's rows to the proposed entry, which marks a pending one paid.
  Future<void> link() => reviewLinkRows(
    [for (ReviewRow r in card.rows) r.pk],
    card.entry!.ref,
    name: card.entry!.resolved.name,
  );

  Future<void> moveAndLinkEntry() async {
    await moveAndLink(database, pk, card.entry!.ref);
    reviewSnackbar("review-moved".tr(), description: card.entry!.resolved.name);
  }

  Future<void> createTransfer() async {
    await createTransferAndLink(
      database,
      pk,
      card.otherExternal!.externalTransactionPk,
      title: "transferred-balance".tr(),
    );
    reviewSnackbar(
      "review-transfer-created".tr(),
      icon: externalIcon(Icons.compare_arrows_outlined, Icons.compare_arrows_rounded),
    );
  }

  Future<void> combine() async {
    await combineAndLink(database, pk, [
      for (ReviewEntry e in card.entries)
        if (e.ref.transactionPk != null) e.ref.transactionPk!,
    ]);
    reviewSnackbar(
      "review-combined".tr(),
      icon: externalIcon(Icons.call_merge_outlined, Icons.call_merge_rounded),
    );
  }

  // Opens the list that holds the proposed entry, or the other account's row of a transfer. Of the
  // parts of a split, it goes to the newest.
  Future<void> goToCandidate() async {
    ReviewEntry? entry = card.entry ?? newestEntry(card.entries);
    if (entry != null) {
      await goToEntry(context, entry);
    } else if (card.otherExternal != null) {
      await goToBankRow(context, card.otherExternal!);
    }
  }

  // The entry that the main button links the card's rows to. Null when it links them to a new one: Combine makes a
  // receipt of the entries, and a refund is added beside its purchase.
  ReviewEntry? get mainEntry => card.kind == ExternalMatchKind.refundSuggested ? null : card.entry;

  // Others: links the card's rows to an entry that the user picks. Leaves out only the one that the main button takes.
  Future<void> linkOther() => reviewLinkSeveral(
    context,
    [for (ReviewRow r in card.rows) (r.x, account)],
    except: {?mainEntry?.key},
  );

  // Links the payment and the refund that cancels it out to each other.
  Future<void> linkBoth() => reviewLinkPair(context, card.payment, card.refund, account);

  Future<void> notARefund() => rejectRefundByAmount(database, pk);

  Future<void> notAPair() => rejectPair(
    database,
    card.payment.externalTransactionPk,
    card.refund.externalTransactionPk,
  );

  // The ⋮ sheet: Add Instead, Go to Transaction, Go to Candidate and Ignore. A group's rows each have
  // their own actions, so its sheet lists the rows, opens the actions of the one the user picks, and
  // has Go to Candidate itself.
  Future<void> more() async {
    if (card.rows.length > 1) {
      dynamic picked = await openBottomSheet(
        context,
        PopupFramework(
          title: "review-pick-row".tr(),
          hasPadding: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (ReviewRow row in card.rows)
                Builder(
                  builder: (sheetContext) => ExternalTransactionRow(
                    key: ValueKey("review-group-row-" + row.pk),
                    inSheet: true,
                    transaction: row.x,
                    account: account,
                    statementExtension: widget.statementExtension,
                    onTap: () => popRoute(sheetContext, row),
                  ),
                ),
              if (card.entry != null)
                Builder(
                  builder: (sheetContext) => Padding(
                    padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
                    child: goToEntryOption(() => popRoute(sheetContext, ReviewGoTo.entry)),
                  ),
                ),
              SizedBox(height: 10),
            ],
          ),
        ),
      );
      if (!mounted) return;
      if (picked is ReviewRow) {
        await openReviewRowActions(context, picked.x, account, fromPerson: picked.fromPerson);
      } else if (picked == ReviewGoTo.entry) {
        await goToCandidate();
      }
      return;
    }
    dynamic picked = await openBottomSheet(
      context,
      Builder(
        builder: (sheetContext) => PopupFramework(
          title: reviewRowTitle(context, x, account),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (card.kind == ExternalMatchKind.pairSuggested)
                ReviewOption(
                  key: const ValueKey("review-more-not-a-pair"),
                  icon: externalIcon(Icons.link_off_outlined, Icons.link_off_rounded),
                  title: "review-not-a-pair".tr(),
                  onTap: () => popRoute(sheetContext, _notAPair),
                ),
              if (card.refundByAmount) ...[
                ReviewOption(
                  key: const ValueKey("review-more-refund"),
                  icon: externalIcon(Icons.undo_outlined, Icons.undo_rounded),
                  title: "review-action-refund".tr(),
                  description: "review-action-refund-description".tr(),
                  onTap: () => popRoute(sheetContext, ReviewRowAction.refund),
                ),
                ReviewOption(
                  key: const ValueKey("review-more-link"),
                  icon: externalLinkIcon(),
                  title: "review-action-link".tr(),
                  onTap: () => popRoute(sheetContext, ReviewRowAction.link),
                ),
              ],
              ReviewOption(
                key: const ValueKey("review-more-add"),
                icon: externalIcon(Icons.add_circle_outline, Icons.add_circle_rounded),
                title: "review-add-instead".tr(),
                onTap: () => popRoute(sheetContext, ReviewRowAction.add),
              ),
              goToBankRowOption(() => popRoute(sheetContext, ReviewRowAction.goTo)),
              goToEntryOption(
                () => popRoute(sheetContext, ReviewGoTo.entry),
                bankRow: card.otherExternal != null,
              ),
              ReviewOption(
                key: const ValueKey("review-more-ignore"),
                icon: externalIcon(
                  Icons.visibility_off_outlined,
                  Icons.visibility_off_rounded,
                ),
                title: "review-ignore".tr(),
                onTap: () => popRoute(sheetContext, ReviewRowAction.ignore),
              ),
              SizedBox(height: 6),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (picked is ReviewRowAction) {
      await act(() => runReviewRowAction(context, picked, x, account));
    } else if (picked == ReviewGoTo.entry) {
      await goToCandidate();
    } else if (picked == _notAPair) {
      await act(notAPair);
    }
  }

  Widget bankLine(ExternalTransaction row, {String? name}) =>
      _bankLine(context, row, account, widget.statementExtension, name: name);

  Widget entryLine(ReviewEntry entry, {bool due = false}) =>
      _entryLine(context, entry, account, due: due);

  // Why the engine proposes the card's entry.
  String reasonWords({bool capitalize = true}) => matchReasonWords(
    capitalize: capitalize,
    MatchReason.decode(card.row.match?.reason),
    money: money,
    estimate: comparedEstimate(context, card.row.match, card.entry),
  );

  @override
  Widget build(BuildContext context) {
    ReviewEntry? entry = card.entry;
    String accountWallet = shadowAccountText(context, account);
    String header = accountWallet;
    String? reasonText;
    List<Widget> pairs = [];
    List<(Key, String, VoidCallback)> buttons = [];
    Key primary = const ValueKey("review-card-primary");
    (Key, String, VoidCallback) others = (
      const ValueKey("review-card-others"),
      "review-others".tr(),
      () => act(linkOther),
    );
    List<DateTime> dates = [
      for (ReviewRow r in card.rows) r.x.eventDate,
      if (entry != null) entry.resolved.date,
      for (ReviewEntry e in card.entries) e.resolved.date,
      if (card.otherExternal != null) card.otherExternal!.eventDate,
    ];

    switch (card.kind) {
      case ExternalMatchKind.groupSuggested:
        header += " · " + "review-group-header".tr(args: [card.rows.length.toString()]);
        pairs = [
          for (ReviewRow r in card.rows) bankLine(r.x),
          Divider(height: 8, thickness: 1, color: getColor(context, "dividerColor")),
          entryLine(entry!),
        ];
        buttons = [
          (primary, "review-link-all".tr(), () => act(link)),
          others,
        ];
      case ExternalMatchKind.otherAccountSuggested:
        TransactionWallet? other = walletOf(entry!.resolved.walletPk);
        pairs = [bankLine(x), entryLine(entry)];
        reasonText = "review-other-account-reason".tr(
          namedArgs: {"other": accountName(other), "account": accountWallet},
        );
        buttons = [
          (primary, "review-move-and-link".tr(), () => act(moveAndLinkEntry)),
          others,
        ];
      case ExternalMatchKind.transferSuggested:
        ExternalTransaction other = card.otherExternal!;
        String otherWallet = widget.otherAccount == null
            ? ""
            : accountName(walletOf(widget.otherAccount!.walletFk));
        bool out = (x.amount ?? 0) < 0;
        header =
            (out ? accountWallet : otherWallet) +
            " → " +
            (out ? otherWallet : accountWallet) +
            " · " +
            "review-transfer-header".tr();
        pairs = [
          bankLine(
            x,
            name: (out ? "review-transfer-out-of" : "review-transfer-into").tr(
              args: [accountWallet],
            ),
          ),
          // In the currency of its own account.
          _bankLine(
            context,
            other,
            widget.otherAccount ?? account,
            widget.otherStatementExtension,
            name: (out ? "review-transfer-into" : "review-transfer-out-of").tr(
              args: [otherWallet],
            ),
          ),
        ];
        buttons = [
          (primary, "review-create-transfer".tr(), () => act(createTransfer)),
          (
            const ValueKey("review-card-link-existing"),
            "review-link-to-existing".tr(),
            () => act(() => reviewLinkToExisting(context, x, account)),
          ),
        ];
      case ExternalMatchKind.markPaidSuggested:
        header += " · " + "review-mark-paid-header".tr();
        pairs = [bankLine(x), entryLine(entry!, due: true)];
        reasonText = reasonWords();
        buttons = [
          (
            primary,
            "review-mark-paid-with".tr(args: [externalRowAmountText(context, x, account: account)]),
            () => act(link),
          ),
          others,
        ];
      case ExternalMatchKind.splitSuggested:
        header += " · " + "review-split-header".tr();
        pairs = [bankLine(x), for (ReviewEntry e in card.entries) entryLine(e)];
        buttons = [
          (primary, "review-combine".tr(), () => act(combine)),
          others,
        ];
      case ExternalMatchKind.refundSuggested:
        bool cashback = refundType == TransactionLinkType.cashback;
        pairs = [bankLine(x), entryLine(entry!)];
        if (card.refundByAmount) {
          String? receipt = entry.resolved.receiptName;
          header += " · " + "review-refund-by-amount-header".tr();
          reasonText = [
            if (receipt != null) "review-reason-item-of".tr(args: [receipt == "" ? "receipt".tr() : receipt]),
            reasonWords(capitalize: receipt == null),
          ].join(" · ");
          buttons = [
            (
              primary,
              "review-add-as-refund".tr(),
              () => act(() => reviewRefundOf(context, x, account, entry.ref, refundType, whole: true)),
            ),
            (const ValueKey("review-card-not-a-refund"), "review-not-a-refund".tr(), () => act(notARefund)),
          ];
          break;
        }
        header += " · " + (cashback ? "review-cashback-header" : "review-refund-header").tr();
        reasonText = (cashback ? "review-cashback-reason" : "review-refund-reason").tr(
          namedArgs: {
            "amount": externalAmountText(context, entry.resolved.total, account: account),
            "date": externalDateText(entry.resolved.date),
          },
        );
        buttons = [
          (
            primary,
            (cashback ? "review-add-as-cashback" : "review-add-as-refund").tr(),
            () => act(() => reviewRefundOf(context, x, account, entry.ref, refundType)),
          ),
          others,
        ];
      case ExternalMatchKind.pairSuggested:
        header += " · " + "review-pair-header".tr();
        pairs = [
          bankLine(card.payment),
          bankLine(card.refund),
          if (entry != null) ...[
            Divider(height: 8, thickness: 1, color: getColor(context, "dividerColor")),
            entryLine(entry),
          ],
        ];
        reasonText = [
          reasonWords(),
          if (entry != null)
            (card.removesEntry ? "review-pair-removes" : "review-pair-keeps").tr(
              args: [
                entry.resolved.name.trim().isEmpty
                    ? externalTransactionName(card.payment)
                    : entry.resolved.name.trim(),
              ],
            ),
        ].join("\n");
        buttons = [
          (primary, "review-link-both".tr(), () => act(linkBoth)),
          if (entry == null)
            (
              const ValueKey("review-card-not-a-pair"),
              "review-not-a-pair".tr(),
              () => act(notAPair),
            )
          else
            (
              const ValueKey("review-card-add-refund"),
              "review-add-as-refund".tr(),
              () => act(() => reviewRefundOf(context, x, account, entry.ref, refundType)),
            ),
        ];
      default:
        pairs = [bankLine(x), entryLine(entry!)];
        reasonText = reasonWords();
        buttons = [
          (primary, "link".tr(), () => act(link)),
          others,
        ];
    }
    return KeyedSubtree(
      key: ValueKey("review-suggestion-" + pk),
      child: ReviewCardFrame(
        account: account,
        header: header,
        dates: reviewDateRange(dates),
        pairs: pairs,
        reason: reasonText,
        note: card.implausibleRate ? "review-implausible-rate".tr() : null,
        actions: ReviewCardButtons(buttons: buttons, onMore: more, busy: busy),
      ),
    );
  }
}

// Conflicts.

String reviewConflictTitle(ExternalConflict kind, PostingStatus posting) =>
    switch (kind) {
      ExternalConflict.amountsDiffer => "review-conflict-amounts-differ".tr(),
      ExternalConflict.notConfirmed => posting.coveredBy == ExternalSourceKind.psd2
          ? "review-conflict-not-confirmed".tr()
          : "review-conflict-not-on-statements".tr(),
      ExternalConflict.sourcesDisagree => "review-conflict-sources-disagree".tr(),
      ExternalConflict.groupDoesntAddUp => "review-conflict-group".tr(),
      ExternalConflict.duplicateInCashcaval => "review-conflict-duplicate".tr(),
      ExternalConflict.duplicateFromBank => "review-conflict-duplicate-bank".tr(),
    };

class ExternalConflictCard extends StatefulWidget {
  const ExternalConflictCard({
    required this.card,
    required this.account,
    required this.statementExtension,
    this.postingDelay = defaultPostingDelay,
    super.key,
  });

  final ConflictCard card;
  final ExternalAccount account;
  // The file type of the account's statements, for the statement badge.
  final String? statementExtension;
  // The account's posting delay in days, for the posting window of "Not on the statements".
  final int postingDelay;

  @override
  State<ExternalConflictCard> createState() => _ExternalConflictCardState();
}

class _ExternalConflictCardState extends State<ExternalConflictCard> {
  bool busy = false;

  ConflictCard get card => widget.card;
  ExternalAccount get account => widget.account;
  ExternalTransaction get x => card.row.x;
  String get pk => card.row.pk;

  String amount(double value) => externalAmountText(context, value, account: account);

  Future<void> act(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    await runReviewAction(action);
    if (mounted) setState(() => busy = false);
  }

  Future<void> dismiss(String message) async {
    await dismissConflict(database, pk, card.kind);
    reviewSnackbar(message, icon: externalIcon(Icons.check_outlined, Icons.check_rounded));
  }

  Future<void> useBank() async {
    bool done = await useBankAmount(database, [
      for (ReviewRow r in card.groupRows.isEmpty ? [card.row] : card.groupRows) r.pk,
    ]);
    reviewSnackbar(
      done ? "review-used-bank-amount".tr() : "review-composite-amount".tr(),
      icon: externalIcon(Icons.edit_outlined, Icons.edit_rounded),
    );
  }

  Future<void> keepMine() async {
    await acceptDifference(database, pk);
    reviewSnackbar("review-kept".tr(), icon: externalIcon(Icons.check_outlined, Icons.check_rounded));
  }

  Future<void> unlink(ReviewRow row) async {
    await unlinkExternal(database, row.pk);
    reviewSnackbar("review-unlinked".tr(), description: externalTransactionName(row.x));
  }

  Future<void> editEntry() async {
    ReviewEntry? entry = card.entry;
    if (entry == null) return;
    if (entry.ref.compositePk != null) {
      await openCompositeEditor(context, entry.ref.compositePk!);
      return;
    }
    Transaction? t = await database.tryGetTransactionFromPk(entry.ref.transactionPk!);
    if (t == null || !mounted) return;
    await openStoredTransaction(context, t);
  }

  Future<T?> pickOne<T>(String title, List<(T, Widget Function(VoidCallback))> items,
          {bool padded = true}) =>
      reviewPickOne(context, title, items, padded: padded);

  Future<ReviewEntry?> pickDuplicate(String title) => pickOne<ReviewEntry>(title, [
    for (ReviewEntry e in card.duplicates)
      (
        e,
        (onTap) => ReviewEntryRow(
          key: ValueKey("review-duplicate-" + e.key),
          entry: e,
          account: account,
          onTap: onTap,
        ),
      ),
  ]);

  Future<void> unlinkOne() async {
    ReviewRow? row = await pickOne<ReviewRow>("review-unlink-one-title".tr(), [
      for (ReviewRow r in card.groupRows)
        (
          r,
          (onTap) => ExternalTransactionRow(
            inSheet: true,
            key: ValueKey("review-group-row-" + r.pk),
            transaction: r.x,
            account: account,
            statementExtension: widget.statementExtension,
            onTap: onTap,
          ),
        ),
    ], padded: false);
    if (row != null) await unlink(row);
  }

  Future<void> deleteOne() async {
    ReviewEntry? entry = await pickDuplicate("review-delete-one-title".tr());
    if (entry != null && mounted) await reviewDeleteEntry(context, entry);
  }

  // Merges this row with a booked one of the same payment ("Merge with…"): rows of the
  // account confirmed by a statement or the bank, within the posting window, closest first. Original amounts
  // compare in place of missing ones, and a row that none of the two compares with comes last.
  Future<void> mergeWith() async {
    int window = widget.postingDelay + 1;
    List<ExternalTransaction> candidates = [
      for (ExternalTransaction o
          in await database.externalAccountsDao.listedTransactions(account.externalAccountPk))
        if (o.externalTransactionPk != pk &&
            o.status != ExternalRowStatus.voided &&
            confirmedByCompleteSource(o) &&
            (o.eventDate.justDay().difference(x.eventDate.justDay()).inDays).abs() <= window)
          o,
    ]..sort((a, b) {
        double gapA = amountGap(a, x) ?? double.infinity;
        double gapB = amountGap(b, x) ?? double.infinity;
        if (gapA != gapB) return gapA.compareTo(gapB);
        return (a.eventDate.difference(x.eventDate).inMinutes.abs())
            .compareTo(b.eventDate.difference(x.eventDate).inMinutes.abs());
      });
    if (!mounted) return;
    if (candidates.isEmpty) {
      reviewSnackbar("review-merge-none".tr());
      return;
    }
    ExternalTransaction? picked = await pickOne<ExternalTransaction>("review-merge-title".tr(), [
      for (ExternalTransaction o in candidates.take(20))
        (
          o,
          (onTap) => ExternalTransactionRow(
            inSheet: true,
            key: ValueKey("review-merge-" + o.externalTransactionPk),
            transaction: o,
            account: account,
            statementExtension: widget.statementExtension,
            onTap: onTap,
          ),
        ),
    ], padded: false);
    if (picked == null || !mounted) return;
    await openMergeExternals(context, [(picked, account), (x, account)]);
  }

  Future<void> linkOne() async {
    ReviewEntry? entry = await pickDuplicate("review-link-one-title".tr());
    if (entry == null) return;
    await linkExternal(database, pk, entry.ref);
    await dismissConflict(database, pk, card.kind);
    reviewSnackbar("review-linked".tr(), description: entry.resolved.name);
  }

  // The Cashcaval entry that ⋮ can open: the linked one, or the newest of possible duplicates.
  ReviewEntry? get candidate => card.entry ?? newestEntry(card.duplicates);

  // The third action of a conflict, which ⋮ holds because the bar has room for two.
  ReviewOption? thirdAction(VoidCallback onTap) => switch (card.kind) {
        ExternalConflict.amountsDiffer => ReviewOption(
            key: const ValueKey("review-conflict-unlink"),
            icon: externalIcon(Icons.link_off_outlined, Icons.link_off_rounded),
            title: "review-unlink".tr(),
            onTap: onTap,
          ),
        ExternalConflict.notConfirmed => ReviewOption(
            key: const ValueKey("review-conflict-delete"),
            icon: externalIcon(Icons.delete_outlined, Icons.delete_rounded),
            title: "delete".tr(),
            onTap: onTap,
          ),
        _ => null,
      };

  Future<void> doThirdAction() async {
    if (card.kind == ExternalConflict.amountsDiffer) {
      await unlink(card.row);
    } else {
      await openDeleteExternals(context, [(x, account)]);
    }
  }

  // The ⋮ sheet: Go to Transaction, Go to Linked Transaction or Go to Candidate, and the third action.
  Future<void> more() async {
    dynamic picked = await openBottomSheet(
      context,
      Builder(
        builder: (sheetContext) => PopupFramework(
          title: reviewRowTitle(context, x, account),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              goToBankRowOption(() => popRoute(sheetContext, ReviewGoTo.bankRow)),
              if (candidate != null)
                goToEntryOption(
                  () => popRoute(sheetContext, ReviewGoTo.entry),
                  linked: card.entry != null,
                ),
              ?thirdAction(() => popRoute(sheetContext, _thirdAction)),
              SizedBox(height: 6),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (picked == ReviewGoTo.bankRow) await goToBankRow(context, x);
    if (picked == ReviewGoTo.entry && candidate != null) await goToEntry(context, candidate!);
    if (picked == _thirdAction) await act(doThirdAction);
  }

  String description() {
    ReviewEntry? entry = card.entry;
    switch (card.kind) {
      case ExternalConflict.amountsDiffer:
        String bank = amount(x.amount ?? 0);
        if (x.originalAmount != null && x.originalCurrency != null) {
          bank += " (" + externalOriginalAmountText(context, x.originalAmount!, x.originalCurrency!) + ")";
        }
        String cashcaval = entry == null
            ? amount(0)
            : entryAmountText(context, entry.resolved, account: account);
        if (entry != null && entry.resolved.originalAmount != null) {
          cashcaval += " (" + entryOriginalText(context, entry.resolved)! + ")";
        }
        return "review-conflict-amounts-differ-description".tr(
          namedArgs: {"bank": bank, "cashcaval": cashcaval},
        );
      case ExternalConflict.notConfirmed:
        DateTime by = x.eventDate.justDay().add(Duration(days: widget.postingDelay));
        return (card.row.posting.coveredBy == ExternalSourceKind.psd2
                ? "review-conflict-not-confirmed-description"
                : "review-conflict-not-on-statements-description")
            .tr(namedArgs: {"day": externalDateText(x.eventDate), "by": externalDateText(by)});
      case ExternalConflict.sourcesDisagree:
        return "review-conflict-sources-disagree-description".tr();
      case ExternalConflict.groupDoesntAddUp:
        double sum = card.groupRows.fold(0.0, (s, r) => s + r.amount);
        return "review-conflict-group-description".tr(
          namedArgs: {"sum": amount(sum), "total": amount(entry?.resolved.total ?? 0)},
        );
      case ExternalConflict.duplicateInCashcaval:
        return "review-conflict-duplicate-description".tr(
          args: [card.duplicates.length.toString()],
        );
      case ExternalConflict.duplicateFromBank:
        return "review-conflict-duplicate-bank-description".tr();
    }
  }

  // The actions in the bar, two at most.
  List<(Key, String, VoidCallback)> buttons() {
    ValueKey<String> key(String name) => ValueKey("review-conflict-" + name);
    switch (card.kind) {
      case ExternalConflict.amountsDiffer:
        return [
          (key("use-bank"), "review-use-bank-amount".tr(), () => act(useBank)),
          (key("keep-mine"), "review-keep-mine".tr(), () => act(keepMine)),
        ];
      case ExternalConflict.notConfirmed:
        return [
          (key("merge-with"), "review-merge-with".tr(), () => act(mergeWith)),
          (key("keep"), "review-keep".tr(), () => act(() => dismiss("review-kept".tr()))),
        ];
      case ExternalConflict.sourcesDisagree:
        return [
          (key("dismiss"), "review-dismiss".tr(), () => act(() => dismiss("review-dismissed".tr()))),
          (key("split-sources"), "review-split-sources".tr(), () => act(() => openSplitSources(context, x, account))),
        ];
      case ExternalConflict.duplicateFromBank:
        return [
          (key("dismiss"), "review-dismiss".tr(), () => act(() => dismiss("review-dismissed".tr()))),
        ];
      case ExternalConflict.groupDoesntAddUp:
        ReviewEntry? entry = card.entry;
        bool fits = entry != null &&
            groupAmountFits(
              [for (ReviewRow r in card.groupRows) r.x],
              entry.resolved,
              account.currency.toLowerCase(),
            );
        return [
          fits
              ? (key("use-bank"), "review-use-bank-amount".tr(), () => act(useBank))
              : (key("edit-amount"), "review-edit-amount".tr(), () => act(editEntry)),
          (key("unlink-one"), "review-unlink-one".tr(), () => act(unlinkOne)),
        ];
      case ExternalConflict.duplicateInCashcaval:
        return [
          (key("delete-one"), "review-delete-one".tr(), () => act(deleteOne)),
          (key("link-one"), "review-link-one".tr(), () => act(linkOne)),
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    Color expense = getColor(context, "expenseAmount");
    String subject = [
      externalTransactionName(x),
      if (x.amount != null) amount(x.amount!),
    ].join(" ");
    Widget body = Container(
      key: ValueKey("review-conflict-${card.kind.name}-" + pk),
      margin: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 4),
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 15, vertical: 12),
      decoration: BoxDecoration(
        color: appStateSettings["materialYou"] == true
            ? Theme.of(context).colorScheme.secondaryContainer.withValues(alpha: 0.5)
            : getColor(context, "canvasContainer"),
        borderRadius: BorderRadius.circular(15),
        border: BorderDirectional(start: BorderSide(color: expense, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            text: reviewConflictTitle(card.kind, card.row.posting) +
                " · " +
                subject +
                ", " +
                externalDateText(x.eventDate),
            fontSize: 14,
            fontWeight: FontWeight.bold,
            maxLines: 4,
          ),
          SizedBox(height: 3),
          if (card.kind == ExternalConflict.duplicateInCashcaval)
            _PairsBox(
              pairs: [
                _bankLine(context, x, account, widget.statementExtension),
                for (ReviewEntry e in card.duplicates) _entryLine(context, e, account),
              ],
            ),
          TextFont(
            text: description(),
            fontSize: 13,
            maxLines: 6,
            textColor: externalSecondaryText(context),
          ),
          SizedBox(height: 8),
          ReviewCardButtons(buttons: buttons(), onMore: more, busy: busy),
        ],
      ),
    );
    Widget scoped = _ReviewCardScope(account: account, child: body);
    return ReviewColumns.of(context) == null ? ReviewColumns(child: scoped) : scoped;
  }
}

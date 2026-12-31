import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/deleteExternalSheet.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/recordBalanceSheet.dart';
import 'package:budget/pages/external/reviewActions.dart' show runReviewAction;
import 'package:budget/pages/external/shownBalancePage.dart';
import 'package:budget/pages/external/typedTransactionSheet.dart' show openInsertTransaction;
import 'package:budget/struct/external/statementFiles.dart' show statementExtensionOf;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/cashcavalLines.dart' show CashcavalLineEntry;
import 'package:budget/struct/external/cleanSlates.dart' show previewSlate, slateFrom;
import 'package:budget/struct/external/firstBalance.dart' show FirstStart;
import 'package:budget/struct/external/linkState.dart' show confirmedByCompleteSource;
import 'package:budget/struct/external/slateActions.dart' show moveSlateBalance;
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/typedRows.dart' show TypedTransaction, missingFrom;
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/amountUnlock.dart' show unlockAmount;
import 'package:budget/widgets/balanceCheckCard.dart';
import 'package:budget/widgets/balanceNumbersCard.dart' show balanceAmber;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// A balance among the external transactions (docs/features/external-accounts.md §5.11, EA-49), and the
// sheet that a tap on it opens (EA-50).

// Returns the color of a line's bar, tint and icon.
Color balanceLineColor(BuildContext context, BalanceLineStatus status) => switch (status) {
      BalanceLineStatus.matches => getColor(context, "incomeAmount"),
      BalanceLineStatus.differs => getColor(context, "expenseAmount"),
      BalanceLineStatus.start => slateBlue(context),
      _ => externalSecondaryText(context),
    };

// The color of the clean slate that applies.
Color slateBlue(BuildContext context) => Theme.of(context).brightness == Brightness.dark
    ? const Color(0xFF7FB2F5)
    : const Color(0xFF2B6CC4);

// "Correction −12.50", "No correction" when Cashcaval was at the clean slate's balance by itself, or "Differs by 2.00"
// when it no longer is and that shows in the balance now.
String slateCorrectionText(BuildContext context, BalanceCheckData data, BalanceLine line) {
  if (data.offFromSlate(line.row.key) case double off) {
    return "slate-differs".tr(args: [
      externalAmountText(context, off.abs(), account: data.account, symbol: false, plus: false),
    ]);
  }
  double correction = data.corrections[line.row.key] ?? 0;
  return correction == 0
      ? "slate-no-correction".tr()
      : "slate-correction".tr(args: [
          externalAmountText(context, correction, account: data.account, symbol: false),
        ]);
}

// What the line of a clean slate says: "Correction −12.50", "As in Cashcaval", "Worked back • from Nov 30", and
// for one that a newer one replaces "Not in use • no correction".
String _slateText(BuildContext context, BalanceCheckData data, BalanceLine line) => [
      if (line.status == BalanceLineStatus.before) "slate-not-in-use".tr(),
      if (line.row.startOnly && line.workedBackFrom != null) ...[
        "slate-worked-back".tr(),
        "slate-worked-back-from".tr(args: [balanceDayText(line.workedBackFrom!.time)]),
      ] else if (line.row.startOnly)
        "external-home-no-balance".tr()
      else ...[
        if (line.row.ofCashcaval) "slate-as-in-cashcaval".tr(),
        if (!line.row.ofCashcaval || (data.corrections[line.row.key] ?? 0) != 0)
          slateCorrectionText(context, data, line),
        if ((line.entriesBefore ?? 0) > 0) externalCount("slate-entries-before", line.entriesBefore!),
      ],
    ].join(" • ");

// Returns the status of a line in a few words: "Matches • 3 transactions • since Nov 30",
// "−9.50 • 2 transactions • since Dec 13", "Matches • 3 transactions • +2,500.00 not booked yet". The transactions are
// those that the line was checked with.
String balanceLineStatusText(BuildContext context, BalanceCheckData data, BalanceLine line) {
  if (line.row.cleanSlate) return _slateText(context, data, line);
  ExternalAccount account = data.account;
  int count = line.byCashcaval ? line.entries.length : line.rows.length;
  String transactions = count == 0
      ? "balance-line-transactions-none".tr()
      : externalCount("balance-line-transactions", count);
  // Null for a first balance without any transaction before it.
  String? since() => switch (line.since) {
        null => null,
        DateTime from => "balance-line-since".tr(args: [
            dayNumber(from) == dayNumber(line.time) ? getWordedTime(null, from) : balanceDayText(from),
          ]),
      };

  return switch (line.status) {
    BalanceLineStatus.matches => [
        "balance-line-ok".tr() + (line.estimated ? " ≈" : ""),
        transactions,
        if (line.notBooked.isEmpty)
          ?since()
        else
          "balance-line-waits".tr(
              args: [externalAmountText(context, line.notBookedSum, account: account, symbol: false)]),
      ],
    BalanceLineStatus.differs => [
        (line.estimated ? "≈ " : "") + externalAmountText(context, line.gap, account: account, symbol: false),
        transactions,
        ?since(),
      ],
    BalanceLineStatus.unchecked => [
        "balance-line-unchecked".tr(),
        line.withoutAmount > 0
            ? (line.withoutAmount == 1
                    ? "balance-line-without-amount-one"
                    : "balance-line-without-amount")
                .tr(args: [
                if (line.withoutAmount != 1) line.withoutAmount.toString(),
                account.currency.toUpperCase(),
              ])
            : transactions,
      ],
    BalanceLineStatus.start || BalanceLineStatus.before => ["balance-line-before".tr()],
  }
      .join(" • ");
}

// The time of a line within its day: "9:30", "end of day", or "start of day" for a clean slate that holds
// nothing of its day.
String balanceLineTimeText(BalanceRowInput row) => row.wholeDay || row.endOfItsDay
    ? "balance-line-end-of-day".tr()
    : row.startOfDay
        ? "balance-line-start-of-day".tr()
        : getWordedTime(null, row.time);

// Who reported a balance: "You", or the name on the source's badge, such as "Bank" or "PDF".
String balanceSourceName(BalanceCheckData data, BalanceRowInput row) {
  if (row.enteredByUser) return "balance-history-you".tr();
  ExternalSourceKind? kind = data.sourceKindOf(row);
  if (kind == null) return balanceTypeName(row.type);
  return externalSourceBadgeLabel(
    kind,
    statementExtension: statementExtensionOf(data.statementImports[row.key]),
  );
}

Widget balanceSourceBadge(BalanceCheckData data, BalanceRowInput row) {
  ExternalSourceKind? kind = row.enteredByUser ? null : data.sourceKindOf(row);
  return TransactionTag(
    color: kind == null ? Colors.grey : externalSourceColor(kind),
    name: balanceSourceName(data, row),
    margin: EdgeInsetsDirectional.zero,
  );
}

// Keeps `child` on one line: it shrinks when large text leaves too little room, so nothing is cut off.
Widget _oneLine(Widget child, {AlignmentGeometry alignment = AlignmentDirectional.centerStart}) =>
    FittedBox(fit: BoxFit.scaleDown, alignment: alignment, child: child);

class BalanceLineRow extends StatelessWidget {
  const BalanceLineRow({
    required this.data,
    required this.line,
    required this.onTap,
    this.showDay = false,
    this.asSlate = false,
    super.key,
  });

  final BalanceCheckData data;
  final BalanceLine line;
  final VoidCallback onTap;
  // Whether the line gives its day too, in a list without a heading for each day.
  final bool showDay;
  // Whether it looks like a clean slate although the check takes it as an ordinary balance: the one that ends a stretch.
  final bool asSlate;

  @override
  Widget build(BuildContext context) {
    TextScaler scaler = MediaQuery.textScalerOf(context);
    bool before = line.status == BalanceLineStatus.before;
    bool slate = asSlate || line.row.cleanSlate;
    BalanceLineStatus look = asSlate ? BalanceLineStatus.start : line.status;
    Color color = data.offFromSlate(line.row.key) != null
        ? balanceAmber(context)
        : balanceLineColor(context, look);
    IconData? icon = switch (look) {
      BalanceLineStatus.matches =>
        externalIcon(Icons.check_circle_outlined, Icons.check_circle_rounded),
      BalanceLineStatus.differs => externalIcon(Icons.cancel_outlined, Icons.cancel_rounded),
      BalanceLineStatus.unchecked =>
        externalIcon(Icons.remove_circle_outlined, Icons.remove_circle_rounded),
      BalanceLineStatus.start => externalIcon(Icons.flag_outlined, Icons.flag_rounded),
      BalanceLineStatus.before =>
        line.row.cleanSlate ? externalIcon(Icons.flag_outlined, Icons.flag_rounded) : null,
    };
    // Both rows of text have a set height, so every line is as tall as the next, whatever it says.
    return Opacity(
      opacity: before ? 0.6 : 1,
      child: Tappable(
        color: before ? Colors.transparent : color.withValues(alpha: 0.13),
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            border: BorderDirectional(start: BorderSide(color: color, width: 4)),
          ),
          padding: const EdgeInsetsDirectional.only(start: 12, end: 18, top: 8, bottom: 8),
          child: Row(
            children: [
              SizedBox(
                width: scaler.scale(22),
                child: icon == null ? null : Icon(icon, size: scaler.scale(20), color: color),
              ),
              SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      height: scaler.scale(22),
                      child: LayoutBuilder(builder: (context, constraints) => Row(
                        children: [
                          Expanded(
                            child: _oneLine(
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  TextFont(
                                    text: slate
                                        ? "clean-slate".tr()
                                        : "balance-line".tr(),
                                    fontSize: 14,
                                    fontWeight: FontWeight.bold,
                                    maxLines: 1,
                                  ),
                                  SizedBox(width: 6),
                                  if (!slate) ...[
                                    balanceSourceBadge(data, line.row),
                                    SizedBox(width: 6),
                                  ],
                                  BesideLabel(
                                    labelSize: 14,
                                    textSize: 12.5,
                                    child: TextFont(
                                      key: const ValueKey("balance-line-time"),
                                      text: showDay
                                          ? balanceWhenText(line.row)
                                          : balanceLineTimeText(line.row),
                                      fontSize: 12.5,
                                      maxLines: 1,
                                      textColor: externalSecondaryText(context),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          SizedBox(width: 8),
                          ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.5),
                            child: _oneLine(
                              alignment: AlignmentDirectional.centerEnd,
                              TextFont(
                                key: const ValueKey("balance-line-amount"),
                                text: balanceMoney(context, data.account, line.balance),
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                                maxLines: 1,
                              ),
                            ),
                          ),
                        ],
                      )),
                    ),
                    SizedBox(
                      height: scaler.scale(18),
                      child: _oneLine(
                        TextFont(
                          key: const ValueKey("balance-line-status"),
                          text: balanceLineStatusText(context, data, line),
                          fontSize: 13,
                          maxLines: 1,
                        ),
                      ),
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
}

// Opens Cashcaval's add page with `missing`, which Cashcaval lacks of what the bank's balances say.
Future<void> openMissingTransaction(BuildContext context, ExternalAccount account, TypedTransaction missing) async {
  TransactionWallet? wallet =
      Provider.of<AllWallets>(context, listen: false).indexedByPk[account.walletFk];
  if (!await unlockAmount(context, missing.amount!, currency: account.currency)) return;
  if (!context.mounted) return;
  await pushRoute(
    context,
    AddTransactionPage(
      routesToPopAfterDelete: RoutesToPopAfterDelete.None,
      selectedAmount: missing.amount,
      selectedWallet: wallet,
      // Without a time to go by, in the middle of the day.
      selectedDate: missing.timeKnown ? missing.date : missing.date.add(const Duration(hours: 12)),
    ),
  );
}

Future<void> openBalanceLineSheet(
  BuildContext context,
  BalanceCheckData data,
  BalanceLine line,
) async {
  await openBottomSheet(
    context,
    fullSnap: true,
    BalanceLineSheet(data: data, line: line, page: context),
  );
}

// The calculation behind a line: the balance before, the transactions since, what they add up to, and the
// balance that was read. A line that doesn't match goes on with what may fix it.
class BalanceLineSheet extends StatelessWidget {
  const BalanceLineSheet({required this.data, required this.line, required this.page, super.key});

  // How many transactions the calculation lists one by one.
  static const int listed = 8;

  final BalanceCheckData data;
  final BalanceLine line;
  // The page under the sheet, which opens what the sheet leads to once the sheet is closed.
  final BuildContext page;

  ExternalAccount get account => data.account;

  void leaveTo(BuildContext context, Future<void> Function() open) {
    popRoute(context);
    if (page.mounted) open();
  }

  @override
  Widget build(BuildContext context) {
    bool differs = line.status == BalanceLineStatus.differs;
    ExternalBalance? stored = data.balanceRows[line.row.key];
    bool typed = stored != null && stored.enteredByUser;
    // In the stretch before a clean slate, the clean slate is the last balance.
    bool slate = stored?.cleanSlate ?? false;
    Future<void> change() => slate
        ? openCleanSlateSheet(page, account, editing: line.row.key)
        : openRecordBalanceSheet(page, account, reading: stored);
    BalanceLineCause? cause = balanceLineCause(
      data.reconciler,
      line,
      confirmed: (key) {
        ExternalTransaction? x = data.external(key);
        return x != null && confirmedByCompleteSource(x);
      },
    );
    // The cause and the row below it never offer the same thing twice.
    bool offerChange = typed && cause?.kind != BalanceLineCauseKind.mistyped;
    // Whether Cashcaval is what may be wrong: its transactions do the check, or it had another balance than the bank at the
    // start of a first balance already.
    bool cashcavalOff = line.byCashcaval || (line.listed && !(line.start?.agreed ?? false));
    // The check of a past stretch doesn't know what a new clean slate would correct.
    double correction = !differs || !cashcavalOff || slate || data.input.closing != null
        ? 0
        : previewSlate(data, slateFrom(data.input.shown, line.row)).correction;
    return PopupFramework(
      title: "balance-line-title".tr(args: [balanceDayText(line.time)]),
      subtitle: [
        typed ? balanceTypeName(line.row.type) : balanceSourceName(data, line.row),
        line.row.wholeDay ? "balance-line-end-of-day".tr() : getWordedTime(null, line.time),
      ].join(" · "),
      hasPadding: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PopupPadding(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _calculation(context),
                for (CashcavalLineEntry e in line.notBooked)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(top: 6),
                    child: _note(context, _notBookedText(context, e)),
                  ),
                for (ExternalRowInput x in line.moved)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(top: 8),
                    child: _note(context, _movedText(context, x)),
                  ),
                if (cause != null) ...[
                  SizedBox(height: 14),
                  TextFont(
                    text: "balance-most-likely".tr(),
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    textColor: Theme.of(context).colorScheme.primary,
                  ),
                  SizedBox(height: 6),
                  _cause(context, cause, change),
                ],
              ],
            ),
          ),
          if (differs) SizedBox(height: 10),
          if (line.start case FirstStart start when start.bank != null && data.input.closing == null)
            SettingsContainer(
              key: const ValueKey("balance-line-slate-before"),
              title: "slate-from-before".tr(args: [balanceDayText(start.nextDay)]),
              icon: externalIcon(Icons.flag_outlined, Icons.flag_rounded),
              onTap: () => leaveTo(
                context,
                () => openEarlierSlate(page, account, dayOfTime(start.time), start.bank!),
              ),
            ),
          if (correction != 0) _correct(context, correction),
          if (differs && cashcavalOff)
            SettingsContainer(
              key: const ValueKey("balance-line-add"),
              title: "balance-line-add".tr(),
              icon: externalIcon(Icons.add_outlined, Icons.add_rounded),
              onTap: () => leaveTo(context, () => openMissingTransaction(page, account, missingFrom(line))),
            ),
          // With a source that hasn't listed the payment yet, the user can say that the bank has it. Without any, a
          // transaction of the bank's would only be in the way.
          if (differs && (line.byCashcaval ? data.input.hasSource : !cashcavalOff))
            SettingsContainer(
              key: const ValueKey("balance-line-insert"),
              title: (line.byCashcaval ? "balance-line-insert-bank" : "balance-line-insert").tr(),
              description: line.byCashcaval ? "balance-line-insert-bank-description".tr() : null,
              icon: externalIcon(Icons.playlist_add_outlined, Icons.playlist_add_rounded),
              onTap: () => leaveTo(
                context,
                () => openInsertTransaction(page, account, initial: missingFrom(line)),
              ),
            ),
          if (differs && offerChange) ...[
            SettingsContainer(
              key: const ValueKey("balance-line-change"),
              title: "balance-line-change".tr(),
              icon: externalIcon(Icons.edit_outlined, Icons.edit_rounded),
              onTap: () => leaveTo(context, change),
            ),
          ] else if (offerChange) ...[
            SizedBox(height: 14),
            PopupPadding(
              child: Button(
                key: const ValueKey("balance-line-change"),
                label: "balance-line-change".tr(),
                expandedLayout: true,
                onTap: () => leaveTo(context, change),
              ),
            ),
          ],
          if (!slate && correction == 0)
            SettingsContainer(
              key: const ValueKey("balance-line-slate"),
              title: "slate-from-here".tr(),
              icon: externalIcon(Icons.flag_outlined, Icons.flag_rounded),
              onTap: () => leaveTo(
                context,
                () => openCleanSlateSheet(page, account, from: line.row),
              ),
            ),
          if (typed && !slate)
            SettingsContainer(
              key: const ValueKey("balance-line-delete"),
              title: (stored.type == ExternalBalanceType.reading ? "balance-delete-reading" : "balance-line-delete").tr(),
              icon: externalIcon(Icons.delete_outlined, Icons.delete_rounded),
              onTap: () async {
                if (await deleteBalancePopup(context, stored) && context.mounted) popRoute(context);
              },
            ),
        ],
      ),
    );
  }

  // "Correct ● Card by −48.00", which sets a clean slate at this balance.
  Widget _correct(BuildContext context, double correction) {
    String text = "balance-correct-by".tr(args: [
      accountName(Provider.of<AllWallets>(context).indexedByPk[account.walletFk]),
      externalAmountText(context, correction, account: account, plus: false),
    ]);
    return SettingsContainer(
      key: const ValueKey("balance-line-correct"),
      title: "slate-correct".tr(),
      titleWidget: AccountText(text: text, fontSize: 16, fontWeight: FontWeight.bold),
      icon: externalIcon(Icons.flag_outlined, Icons.flag_rounded),
      onTap: () => leaveTo(context, () => openCleanSlateSheet(page, account, from: line.row)),
    );
  }

  Widget _note(BuildContext context, String text) => TextFont(
        text: text,
        fontSize: 13,
        maxLines: 6,
        textColor: externalSecondaryText(context),
      );

  String _nameOf(ExternalRowInput x) => _externalName(x.key);

  String _externalName(String key) {
    ExternalTransaction? transaction = data.external(key);
    return transaction == null
        ? "external-transaction-unnamed".tr()
        : externalTransactionName(transaction);
  }

  String _notBookedText(BuildContext context, CashcavalLineEntry e) => "balance-line-not-booked".tr(args: [
        _entryName(e),
        externalAmountText(context, e.amount, account: account),
      ]);

  String _entryName(CashcavalLineEntry e) => e.entryKey == null
      ? _externalName(e.externalKey!)
      : data.entryNames[e.entryKey] ?? "external-transaction-unnamed".tr();

  String _movedText(BuildContext context, ExternalRowInput x) => (line.rows
              .any((row) => row.key == x.key && !line.released.contains(x.key))
          ? "balance-line-moved-before"
          : "balance-line-moved-after")
      .tr(args: [
        _nameOf(x),
        externalAmountText(context, x.sumAmount ?? 0, account: account),
      ]);

  // The transactions that the calculation lists: a name with a day, and an amount.
  List<(String, String, double)> _items(BuildContext context) {
    String day(DateTime date, {bool timeKnown = true}) =>
        timeKnown && dayNumber(date) == dayNumber(line.time)
            ? getWordedTime(null, date)
            : balanceDayText(date);
    String money(double amount) => externalAmountText(context, amount, account: account);
    if (line.byCashcaval) {
      return [
        for (CashcavalLineEntry e in line.entries)
          (
            _entryName(e) +
                ", " +
                day(e.date),
            money(e.amount),
            e.amount,
          ),
      ];
    }
    return [
      for (ExternalRowInput x in line.rows)
        (
          _nameOf(x) +
              ", " +
              day(x.eventDate, timeKnown: x.timeKnown) +
              (line.released.contains(x.key) ? " · " + "balance-line-not-in-it".tr() : ""),
          x.sumAmount == null ? "–" : (x.estimated ? "≈ " : "") + money(line.effectOf(x)),
          line.effectOf(x),
        ),
    ];
  }

  Widget _calculation(BuildContext context) {
    BalanceLine? previous = line.previous;
    Widget total(String label, double amount, {bool bold = false}) => BalanceValueRow(
          label: label,
          value: balanceMoney(context, account, amount),
          bold: bold,
        );
    String read = !line.row.enteredByUser
        ? "balance-line-reported".tr()
        : line.row.type == ExternalBalanceType.reading
        ? "balance-line-read".tr()
        : balanceTypeName(line.row.type);
    if (previous == null && !line.byCashcaval && !line.listed) {
      return ExternalCardFill(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            total(read, line.balance, bold: true),
            SizedBox(height: 4),
            _note(context, "balance-line-before".tr()),
          ],
        ),
      );
    }
    List<(String, String, double)> items = _items(context);
    int earlier = items.length > listed ? items.length - listed : 0;
    bool differs = line.status == BalanceLineStatus.differs;
    Color color = balanceLineColor(context, line.status);
    return ExternalCardFill(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (previous != null)
            total(
              previous.row.cleanSlate
                  ? slateWhenText(previous.row) + " · " + "clean-slate".tr()
                  : balanceWhenText(previous.row) + " · " + balanceSourceName(data, previous.row),
              previous.balance,
            )
          else if (line.start case FirstStart start)
            total(
              start.agreed
                  ? "balance-agreed-on".tr(args: [balanceDayText(start.time)])
                  : "balance-line-start".tr(args: [balanceDayText(start.nextDay)]),
              start.balance,
            )
          // The account starts with nothing.
          else if (line.since case DateTime since)
            total("balance-line-start".tr(args: [balanceDayText(since)]), 0),
          if (earlier > 0)
            BalanceValueRow(
              label: externalCount("balance-line-earlier", earlier),
              value: externalAmountText(
                context,
                items.take(earlier).fold(0, (sum, item) => sum + item.$3),
                account: account,
              ),
            ),
          for (var (String label, String value, _) in items.skip(earlier))
            BalanceValueRow(label: label, value: value),
          Divider(height: 14),
          total("balance-line-adds-up".tr(), line.addedUp),
          total(read, line.balance, bold: true),
          if (differs)
            BalanceValueRow(
              key: const ValueKey("balance-line-difference"),
              label: "✕ " + "balance-difference".tr(),
              value: externalAmountText(context, line.gap, account: account),
              color: color,
              bold: true,
            ),
          if (line.start?.bank case double bank)
            BalanceValueRow(
              key: const ValueKey("balance-line-bank-before"),
              label: "balance-line-bank-before".tr(args: [balanceDayText(line.start!.nextDay)]),
              value: balanceMoney(context, account, bank),
            ),
          if (line.status == BalanceLineStatus.matches)
            TextFont(
              text: "✓ " + "balance-line-ok".tr() + (line.estimated ? " ≈" : ""),
              fontSize: 14,
              fontWeight: FontWeight.bold,
              textColor: color,
            ),
        ],
      ),
    );
  }

  Widget _cause(BuildContext context, BalanceLineCause cause, Future<void> Function() change) {
    Widget card(String text, String button, Future<void> Function() open) => ExternalCardFill(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFont(
                key: const ValueKey("balance-line-cause"),
                text: text,
                fontSize: 15,
                maxLines: 6,
              ),
              SizedBox(height: 8),
              Button(
                key: const ValueKey("balance-line-cause-action"),
                label: button,
                expandedLayout: true,
                onTap: () => leaveTo(context, open),
              ),
            ],
          ),
        );
    switch (cause.kind) {
      case BalanceLineCauseKind.extraRow:
        ExternalRowInput x = cause.row!;
        return card(
          (cause.twice ? "balance-line-twice" : "balance-line-extra").tr(args: [
            _nameOf(x),
            externalAmountText(context, x.sumAmount!, account: account),
            balanceDayText(x.eventDate),
          ]),
          "delete".tr(),
          () async {
            ExternalTransaction? row = data.external(x.key);
            if (row != null) await openDeleteExternals(page, [(row, account)]);
          },
        );
      case BalanceLineCauseKind.mistyped:
        return card(
          "balance-line-mistyped".tr(),
          "balance-line-change".tr(),
          change,
        );
      case BalanceLineCauseKind.offsetChanged:
        return card(
          (data.input.shown.mode == ExternalShownBalanceMode.availableCredit
                  ? "balance-line-limit"
                  : "balance-line-amount")
              .tr(),
          "balance-shown-title".tr(),
          () => openShownBalancePage(page, account),
        );
      case BalanceLineCauseKind.slateOff:
        return card(
          "slate-off".tr(args: [
            externalAmountText(context, -line.gap, account: account),
            balanceDayText(line.previous!.time),
          ]),
          "slate-correct".tr(),
          () => runReviewAction(() => moveSlateBalance(database, data, line.previous!, -line.gap)),
        );
    }
  }
}

// A filled box inside a sheet, which has its own margins.
class ExternalCardFill extends StatelessWidget {
  const ExternalCardFill({required this.child, this.onTap, super.key});

  final Widget child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Tappable(
        color: externalCardFill(context),
        borderRadius: 15,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 14, vertical: 11),
          child: child,
        ),
      );
}

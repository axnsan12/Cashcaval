import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/openTransaction.dart'
    show openCompositeEditor, openStoredTransaction;
import 'package:budget/pages/external/addSourceSheet.dart' show uploadStatementTo;
import 'package:budget/pages/external/awaitingStatementPage.dart';
import 'package:budget/pages/external/balanceHistoryPage.dart';
import 'package:budget/pages/external/balanceLineRow.dart' show slateBlue;
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/aiReconcileFlow.dart' show askAiToReconcile;
import 'package:budget/pages/external/recordBalanceSheet.dart';
import 'package:budget/pages/external/reviewActions.dart' show openReviewRowActions, runReviewAction;
import 'package:budget/pages/external/reviewQueuePage.dart' show ReviewQueuePage;
import 'package:budget/pages/external/shownBalancePage.dart';
import 'package:budget/pages/external/slateReview.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/ai/aiSettings.dart' show AiFeature;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/balanceDue.dart';
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/struct/external/reviewQueue.dart' show ReviewSegment;
import 'package:budget/struct/external/slateActions.dart' show correctToSlate;
import 'package:budget/widgets/aiFeatureGate.dart';
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/balanceDueMark.dart';
import 'package:budget/widgets/balanceNumbersCard.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The balance check of an external account (docs/features/external-accounts.md §5.7 and §5.11, EA-55 and
// EA-59): the section on the external account page, the one-line state on the account's cards, the
// Balance Check page, and the settings rows that open the shown balance and the balance history.

// Opens the external transaction `externalTransactionPk`.
Future<void> openExternalTransactionOf(
  BuildContext context,
  ExternalAccount account,
  String externalTransactionPk,
) async {
  await pushRoute(
    context,
    ExternalTransactionPage(externalTransactionPk: externalTransactionPk),
  );
}

// Opens a Cashcaval entry: a composite in its editor, a transaction in Edit Transaction.
Future<void> openCashcavalEntry(BuildContext context, String entryKey) async {
  CashcavalEntryRef ref = entryRefOfKey(entryKey);
  if (ref.compositePk != null) {
    await openCompositeEditor(context, ref.compositePk!);
    return;
  }
  Transaction? transaction = await database.tryGetTransactionFromPk(ref.transactionPk!);
  if (transaction == null || !context.mounted) return;
  await openStoredTransaction(context, transaction);
}

// Opens the account's external transactions, the rows a difference may come from.
Future<void> openUnmatchedRows(BuildContext context, ExternalAccount account) async {
  await pushRoute(
    context,
    ReviewQueuePage(
      externalAccountPk: account.externalAccountPk,
      initialSegment: ReviewSegment.unmatched,
    ),
  );
}

// Opens Clean Slate with what the bank had at the end of `day`, by its later transactions.
Future<void> openEarlierSlate(BuildContext context, ExternalAccount account, DateTime day, double bank) =>
    openCleanSlateSheet(
      context,
      account,
      from: BalanceRowInput(
        key: "earlier",
        type: ExternalBalanceType.closingBooked,
        amount: bank,
        referenceDate: day,
        // The balance itself, not what the bank reported.
        enteredByUser: true,
      ),
    );

// Opens the actions of a bank row that isn't in Cashcaval (EA-25): Add, Link to existing… and the rest.
Future<void> openRowActionsOf(
  BuildContext context,
  ExternalAccount account,
  String externalTransactionPk,
) async {
  ExternalTransaction? x = await database.externalAccountsDao.getTransaction(externalTransactionPk);
  if (x == null || !context.mounted) return;
  await openReviewRowActions(context, x, account);
}

// Asks Gemini about the account's unmatched rows and the balance difference (EA-46).
Future<void> askAiAboutBalance(BuildContext context, ExternalAccount account) async {
  await askAiToReconcile(context, account);
}

// What the balance check's buttons do. The defaults open the existing pages.
class BalanceCheckActions {
  const BalanceCheckActions({
    this.addExternal = openRowActionsOf,
    this.openExternal = openExternalTransactionOf,
    this.openEntry = openCashcavalEntry,
    this.reviewUnmatched = openUnmatchedRows,
    this.recordBalance = openRecordBalanceSheet,
    this.uploadStatement = uploadStatementTo,
    this.askAi = askAiAboutBalance,
  });

  // Add on a bank row that isn't in Cashcaval.
  final Future<void> Function(BuildContext context, ExternalAccount account, String externalPk)
      addExternal;
  // Open on a linked pair whose amounts differ.
  final Future<void> Function(BuildContext context, ExternalAccount account, String externalPk)
      openExternal;
  // Open on a Cashcaval entry.
  final Future<void> Function(BuildContext context, String entryKey) openEntry;
  final Future<void> Function(BuildContext context, ExternalAccount account) reviewUnmatched;
  final Future<void> Function(BuildContext context, ExternalAccount account) recordBalance;
  final Future<void> Function(BuildContext context, ExternalAccount account) uploadStatement;
  // Hidden while null. Opens the Ask AI sheet by default.
  final Future<void> Function(BuildContext context, ExternalAccount account)? askAi;
}

// Formats a balance of the account: "−1,284.60".
String balanceMoney(BuildContext context, ExternalAccount account, double amount) =>
    externalAmountText(context, amount, account: account, plus: false);

// Formats a difference without its sign: "12.50".
String balanceDifferenceMoney(BuildContext context, ExternalAccount account, double amount) =>
    externalAmountText(context, amount.abs(), account: account, plus: false);

// "14:02" for a time of today, "Dec 13, 18:42" otherwise.
String balanceTimeText(DateTime time) {
  DateTime today = DateTime.now();
  String clock = getWordedTime(null, time);
  if (time.year == today.year && time.month == today.month && time.day == today.day) return clock;
  return getWordedDateShort(time, includeYear: time.year != today.year, showTodayTomorrow: false) +
      ", " +
      clock;
}

// "Nov 30", with the year when it isn't this year's.
String balanceDayText(DateTime day) => getWordedDateShort(
      day,
      includeYear: day.year != DateTime.now().year,
      showTodayTomorrow: false,
    );

// When a balance was true: the time, "Nov 30, end of day" for a booked closing, and only the day for
// a statement.
String balanceWhenText(BalanceRowInput row) => switch (row.type) {
      ExternalBalanceType.statementClosing => balanceDayText(row.referenceDate),
      ExternalBalanceType.closingBooked =>
        "balance-end-of-day".tr(args: [balanceDayText(row.referenceDate)]),
      _ => row.wholeDay || row.endOfItsDay || row.startOfDay
          ? balanceDayText(row.referenceDate)
          : balanceTimeText(row.referenceDate),
    };

String balanceTypeName(ExternalBalanceType type) => switch (type) {
      ExternalBalanceType.closingBooked => "balance-type-closing-booked".tr(),
      ExternalBalanceType.interimAvailable => "balance-type-available".tr(),
      ExternalBalanceType.expected => "balance-type-expected".tr(),
      ExternalBalanceType.statementClosing => "balance-type-statement-closing".tr(),
      ExternalBalanceType.appScreen => "balance-type-app-screen".tr(),
      ExternalBalanceType.apiBalance => "balance-type-api".tr(),
      ExternalBalanceType.reading => "balance-type-reading".tr(),
      ExternalBalanceType.other => "balance-type-other".tr(),
      ExternalBalanceType.cashcaval => "slate-as-in-cashcaval".tr(),
      ExternalBalanceType.notification => "balance-type-notification".tr(),
    };

// What the card doesn't show about a balance that differs: "Last match Nov 30".
String balanceDifferenceText(BuildContext context, ExternalAccount account, BalanceCheck check) =>
    check.anchor != null
        ? "balance-agreed-on".tr(args: [balanceDayText(check.anchor!)])
        : check.lines?.slate != null
            ? "balance-never-agreed".tr(args: [balanceDayText(check.lines!.slate!.time)])
            : "balance-no-match".tr();

// Builds with the account's balance check, again whenever a table it reads changes. Without an
// account, it builds with null.
class BalanceCheckWatch extends StatefulWidget {
  const BalanceCheckWatch({required this.accountPk, required this.builder, super.key});

  final String? accountPk;
  final Widget Function(BuildContext context, BalanceCheckData? data) builder;

  @override
  State<BalanceCheckWatch> createState() => _BalanceCheckWatchState();
}

class _BalanceCheckWatchState extends State<BalanceCheckWatch> {
  late Stream<BalanceCheckData?>? data = watch();

  Stream<BalanceCheckData?>? watch() => widget.accountPk == null
      ? null
      : watchBalanceCheck(database, widget.accountPk!);

  @override
  void didUpdateWidget(BalanceCheckWatch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.accountPk != widget.accountPk) data = watch();
  }

  @override
  Widget build(BuildContext context) {
    return TabStreamBuilder<BalanceCheckData?>(
      stream: data,
      initialData:
          widget.accountPk == null ? null : lastBalanceCheck(database, widget.accountPk!),
      builder: (context, snapshot) {
        // After a change of account, the last check of the account before it stays until the first one
        // of the new account.
        BalanceCheckData? check = snapshot.data;
        return widget.builder(
          context,
          check?.account.externalAccountPk == widget.accountPk ? check : null,
        );
      },
    );
  }
}

// A label with a value flush right, which wraps under large text.
class BalanceValueRow extends StatelessWidget {
  const BalanceValueRow({
    required this.label,
    required this.value,
    this.color,
    this.bold = false,
    this.boldValue = false,
    this.fontSize = 14,
    this.valueShare = 0.45,
    super.key,
  });

  final String label;
  final String value;
  final Color? color;
  final bool bold;
  // Makes only the value bold.
  final bool boldValue;
  final double fontSize;
  // The most of the row's width that the value may take.
  final double valueShare;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 2),
      child: ExternalAmountRow(
        trailingShare: valueShare,
        leading: AccountText(
          text: label,
          fontSize: fontSize,
          maxLines: 4,
          fontWeight: bold ? FontWeight.bold : FontWeight.normal,
          textColor: color ?? externalSecondaryText(context),
        ),
        trailing: TextFont(
          text: value,
          fontSize: fontSize,
          maxLines: 3,
          textAlign: TextAlign.end,
          fontWeight: bold || boldValue ? FontWeight.bold : FontWeight.normal,
          textColor: color,
        ),
      ),
    );
  }
}

Color _resultColor(BuildContext context, BalanceCheckKind kind) => switch (kind) {
      BalanceCheckKind.ok => getColor(context, "incomeAmount"),
      BalanceCheckKind.difference => getColor(context, "warningOrange"),
      _ => externalSecondaryText(context),
    };

// The balance section of the external account page (EA-59): the card, what is wrong in words, and Record
// Balance with Balance Check, or Upload a Statement while the account has no balance. For an account that is kept by hand,
// it is the card and Record Balance, with Correct It while the balance differs (docs/features/balance-checks.md, BC-01).
class BalanceCheckCard extends StatelessWidget {
  const BalanceCheckCard({
    required this.account,
    this.byHand = false,
    this.actions = const BalanceCheckActions(),
    super.key,
  });

  final ExternalAccount account;
  // Whether the account has no source.
  final bool byHand;
  final BalanceCheckActions actions;

  // Opens Clean Slate with the last balance filled in, or that clean slate itself.
  Future<void> _correct(BuildContext context, BalanceCheckData data) {
    BalanceRowInput last = data.check.basis!;
    return last.cleanSlate
        ? openCleanSlateSheet(context, data.account, editing: last.key)
        : openCleanSlateSheet(context, data.account, from: last);
  }

  @override
  Widget build(BuildContext context) {
    return BalanceCheckWatch(
      accountPk: account.externalAccountPk,
      builder: (context, data) {
        if (data == null) return SizedBox.shrink();
        ExternalAccount account = data.account;
        bool none = data.check.kind == BalanceCheckKind.cantCheck;
        void openCheck() => openBalanceCheckPage(context, account, actions: actions);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            BalanceNumbersCard(
              data: data,
              onRecordBalance: () => actions.recordBalance(context, account),
              onTap: none
                  ? null
                  : byHand
                      ? () => openBalanceHistoryPage(context, account)
                      : openCheck,
            ),
            // The lines below the card tell the same of an account that is kept by hand.
            if (!byHand) BalanceFindings(data: data),
            if (data.check.lines!.slate?.row.startOnly ?? true) ...[
              if (!byHand) _setSlate(context, account),
            ] else
              StretchRow(account: account, slate: data.check.lines!.slate!.row),
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 6),
              child: ExternalButtonRow(
                children: [
                  Button(
                    key: const ValueKey("balance-record"),
                    label: "balance-record".tr(),
                    expandedLayout: true,
                    onTap: () => actions.recordBalance(context, account),
                  ),
                  if (byHand) ...[
                    if (data.check.kind == BalanceCheckKind.difference)
                      Button(
                        key: const ValueKey("balance-correct"),
                        label: "slate-correct".tr(),
                        expandedLayout: true,
                        color: Theme.of(context).colorScheme.secondaryContainer,
                        textColor: Theme.of(context).colorScheme.onSecondaryContainer,
                        onTap: () => _correct(context, data),
                      ),
                  ] else if (none)
                    Button(
                      key: const ValueKey("balance-upload-statement"),
                      label: "balance-upload-statement".tr(),
                      expandedLayout: true,
                      onTap: () => actions.uploadStatement(context, account),
                    )
                  else
                    Button(
                      key: const ValueKey("balance-open-check"),
                      label: "balance-check-title".tr(),
                      expandedLayout: true,
                      onTap: openCheck,
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  // Shown until the user vouches for a balance: nothing confirms the one that the checks start from.
  Widget _setSlate(BuildContext context, ExternalAccount account) => Tappable(
        key: const ValueKey("balance-set-slate"),
        color: Colors.transparent,
        onTap: () => openCleanSlateSheet(context, account),
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 8),
          child: Row(
            children: [
              Icon(
                externalIcon(Icons.flag_outlined, Icons.flag_rounded),
                size: MediaQuery.textScalerOf(context).scale(20),
                color: slateBlue(context),
              ),
              SizedBox(width: 10),
              Expanded(child: TextFont(text: "slate-set".tr(), fontSize: 14, maxLines: 3)),
              Icon(
                externalIcon(Icons.chevron_right_outlined, Icons.chevron_right_rounded),
                color: Theme.of(context).colorScheme.secondary,
              ),
            ],
          ),
        ),
      );
}

// What the balance card leaves out: the last match of a balance that differs, and how many balances
// don't match their transactions, which opens the list at the newest of them.
class BalanceFindings extends StatelessWidget {
  const BalanceFindings({required this.data, super.key});

  final BalanceCheckData data;

  @override
  Widget build(BuildContext context) {
    ExternalAccount account = data.account;
    BalanceCheck check = data.check;
    List<BalanceLine> differing = check.lines!.differing.toList();
    String? text = check.kind == BalanceCheckKind.difference
        ? balanceDifferenceText(context, account, check)
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (text != null)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 4),
            child: TextFont(
              key: const ValueKey("balance-finding"),
              text: text,
              fontSize: 14,
              maxLines: 8,
              textColor: externalSecondaryText(context),
            ),
          ),
        BalanceLinesOff(account: account, differing: differing),
      ],
    );
  }
}

// How many balances don't match their transactions. A tap opens the list at the newest of them.
class BalanceLinesOff extends StatelessWidget {
  const BalanceLinesOff({
    required this.account,
    required this.differing,
    this.beforeSlate,
    super.key,
  });

  final ExternalAccount account;
  // The lines that don't match, the oldest first. Shows nothing without any.
  final List<BalanceLine> differing;
  // The clean slate that ends the stretch the lines are from. Null for those after the last one.
  final String? beforeSlate;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (differing.isNotEmpty)
          Tappable(
            key: const ValueKey("balance-lines-off"),
            color: Colors.transparent,
            onTap: () => pushRoute(
              context,
              ExternalTransactionsPage(
                account: account,
                scrollToBalance: differing.last.row,
                beforeSlate: beforeSlate,
              ),
            ),
            child: Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 8),
              child: Row(
                children: [
                  Icon(
                    externalIcon(Icons.cancel_outlined, Icons.cancel_rounded),
                    size: MediaQuery.textScalerOf(context).scale(20),
                    color: getColor(context, "expenseAmount"),
                  ),
                  SizedBox(width: 10),
                  Expanded(
                    child: TextFont(
                      text: externalCount("balance-lines-off", differing.length),
                      fontSize: 14,
                      maxLines: 3,
                    ),
                  ),
                  Icon(
                    externalIcon(Icons.chevron_right_outlined, Icons.chevron_right_rounded),
                    color: Theme.of(context).colorScheme.secondary,
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

// Returns the one-line state of a check with its color: matches, differs, timing, or how many balances
// don't match their transactions when the Cashcaval account itself is right. Returns null while there
// is no balance.
(String, Color)? balanceCheckLineOf(
  BuildContext context,
  ExternalAccount account,
  BalanceCheck check,
) {
  if (check.kind == BalanceCheckKind.cantCheck) return null;
  if (check.kind != BalanceCheckKind.difference && !check.transactionsMatch) {
    return (
      "⚠ " + externalCount("balance-lines-off", check.lines!.differing.length),
      _resultColor(context, BalanceCheckKind.difference),
    );
  }
  String amount = balanceDifferenceMoney(
    context,
    account,
    check.kind == BalanceCheckKind.difference ? check.differenceToExplain : check.difference,
  );
  String text = switch (check.kind) {
    BalanceCheckKind.ok => "balance-line-matches".tr(),
    BalanceCheckKind.timing => "balance-line-timing".tr(args: [amount]),
    _ => "balance-line-differs".tr(args: [amount]),
  };
  return (text, _resultColor(context, check.kind));
}

// Returns what is wrong with a balance, for the tooltip of its triangle: by how much it differs, or else how many balances
// don't match their transactions. Returns null without a warning.
String? balanceWarningOf(BuildContext context, ExternalAccount account, BalanceCheck check) {
  if (!check.hasWarning) return null;
  if (check.kind == BalanceCheckKind.difference) {
    return "balance-line-differs".tr(
      args: [balanceDifferenceMoney(context, account, check.differenceToExplain)],
    );
  }
  return externalCount("balance-lines-off", check.lines!.differing.length);
}

// Returns what a due check says on the account's cards. A balance that differs or that doesn't match its transactions is more
// urgent, and an account without a balance says so instead. Null then, and while the check isn't due.
String? dueTextOf(BalanceCheck? check, BalanceDue? due) {
  if (check == null || due == null || !due.isDue(DateTime.now())) return null;
  if (check.hasWarning || check.kind == BalanceCheckKind.cantCheck) return null;
  return balanceLastCheckedText(due);
}

// The balance's one-line state on the account's cards: matches, differs, timing, or its last check once a new one is
// due. While the account can't be checked, `fallback` shows instead.
class BalanceCheckLine extends StatelessWidget {
  const BalanceCheckLine({
    required this.account,
    required this.fallback,
    this.fontSize = 14,
    super.key,
  });

  final ExternalAccount account;
  final String fallback;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    return BalanceCheckWatch(
      accountPk: account.externalAccountPk,
      builder: (context, data) {
        (String, Color)? line =
            data == null ? null : balanceCheckLineOf(context, account, data.check);
        return BalanceDuesWatch(
          builder: (context, dues) {
            if (dueTextOf(data?.check, dues?[account.externalAccountPk]) case String due) {
              return BalanceDueLabel(
                key: const ValueKey("balance-check-line"),
                text: due,
                fontSize: fontSize,
              );
            }
            return TextFont(
              key: const ValueKey("balance-check-line"),
              text: line?.$1 ?? fallback,
              fontSize: fontSize,
              maxLines: 3,
              textColor: line?.$2 ?? externalSecondaryText(context),
            );
          },
        );
      },
    );
  }
}

// The amber triangle beside the bold amount of an account's card or row, with what is wrong as its tooltip.
class BalanceWarningIcon extends StatelessWidget {
  const BalanceWarningIcon({required this.message, this.fontSize = 17, super.key});

  final String message;
  // The font size of the amount that the triangle is centered beside.
  final double fontSize;

  // Returns the width of a triangle beside an amount of `fontSize`.
  static double widthOf(BuildContext context, double fontSize) =>
      MediaQuery.textScalerOf(context).scale(fontSize);

  @override
  Widget build(BuildContext context) {
    // Icons don't follow the text scale by themselves. At the amount's font size, the triangle is as
    // tall as its capitals. The triangle's middle lies 1/48 of the size below the icon's.
    double size = widthOf(context, fontSize);
    double offset = textFontCapOffset(context, fontSize, fontWeight: FontWeight.bold) - size / 48;
    return Tooltip(
      message: message,
      child: Transform.translate(
        offset: Offset(0, offset),
        child: Icon(
          Icons.warning_amber_rounded,
          size: size,
          color: getColor(context, "warningOrange"),
        ),
      ),
    );
  }
}

// The mark of a Cashcaval account on its card and row on the home page: a triangle while the balance of its external account
// differs, and otherwise a clock while the check of that balance is due. Shows nothing for an account without an external
// account.
class BalanceMark extends StatefulWidget {
  const BalanceMark({
    required this.walletPk,
    this.fontSize = 17,
    this.builder,
    super.key,
  });

  final String walletPk;
  // The font size of the bold amount that the mark is centered beside.
  final double fontSize;
  // Builds what surrounds the mark, for a place whose layout depends on it. `mark` is null while the
  // account needs none. What it returns keeps its state when the mark comes or goes.
  final Widget Function(BuildContext context, Widget? mark)? builder;

  @override
  State<BalanceMark> createState() => _BalanceMarkState();
}

class _BalanceMarkState extends State<BalanceMark> {
  late Stream<ExternalAccount?> account = watchLinkedAccount(widget.walletPk);

  @override
  void didUpdateWidget(BalanceMark oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.walletPk != widget.walletPk) account = watchLinkedAccount(widget.walletPk);
  }

  @override
  Widget build(BuildContext context) {
    // The same widgets surround the builder with and without a mark, so it keeps its state.
    return TabStreamBuilder<ExternalAccount?>(
      stream: account,
      builder: (context, snapshot) {
        ExternalAccount? linked = snapshot.data;
        return BalanceCheckWatch(
          accountPk: linked?.externalAccountPk,
          builder: (context, data) {
            BalanceCheck? check = data?.check;
            return BalanceDuesWatch(
              builder: (context, dues) {
                Widget? mark;
                if (linked != null && check != null) {
                  BalanceDue? due = dues?[linked.externalAccountPk];
                  if (check.kind == BalanceCheckKind.difference) {
                    mark = BalanceWarningIcon(
                      key: ValueKey("balance-mismatch-mark-" + widget.walletPk),
                      fontSize: widget.fontSize,
                      message: balanceWarningOf(context, linked, check)!,
                    );
                  } else if (due != null && due.isDue(DateTime.now())) {
                    mark = BalanceDueIcon(
                      key: ValueKey("balance-due-mark-" + widget.walletPk),
                      fontSize: widget.fontSize,
                      message: balanceLastCheckedText(due),
                    );
                  }
                }
                return widget.builder?.call(context, mark) ?? mark ?? SizedBox.shrink();
              },
            );
          },
        );
      },
    );
  }
}

Future<void> openBalanceCheckPage(
  BuildContext context,
  ExternalAccount account, {
  BalanceCheckActions actions = const BalanceCheckActions(),
}) async {
  await pushRoute(
    context,
    BalanceCheckPage(
      externalAccountPk: account.externalAccountPk,
      actions: actions,
    ),
  );
}

// The Balance Check page (EA-55): the balance card, what is wrong in words, the most likely explanation
// with an action per item, the statement checkpoints, the balance history and, as a last resort, Correct
// Balance.
class BalanceCheckPage extends StatelessWidget {
  const BalanceCheckPage({
    required this.externalAccountPk,
    this.actions = const BalanceCheckActions(),
    super.key,
  });

  final String externalAccountPk;
  final BalanceCheckActions actions;

  @override
  Widget build(BuildContext context) {
    return BalanceCheckWatch(
      accountPk: externalAccountPk,
      builder: (context, data) => PageFramework(
        title: "balance-check-title".tr(),
        dragDownToDismiss: true,
        horizontalPaddingConstrained: true,
        actions: [
          IconButton(
            key: const ValueKey("balance-info"),
            padding: const EdgeInsetsDirectional.all(15),
            tooltip: "balance-info-title".tr(),
            icon: Icon(externalIcon(Icons.info_outlined, Icons.info_outline_rounded)),
            onPressed: () => openPopup(
              context,
              icon: externalIcon(Icons.info_outlined, Icons.info_outline_rounded),
              title: "balance-info-title".tr(),
              description: "balance-info-description".tr(),
              onSubmitLabel: "ok".tr(),
              onSubmit: () => popRoute(context),
            ),
          ),
        ],
        listWidgets: [
          if (data != null) _BalanceCheckDetail(data: data, actions: actions),
        ],
      ),
    );
  }
}

class _BalanceCheckDetail extends StatelessWidget {
  const _BalanceCheckDetail({required this.data, required this.actions});

  final BalanceCheckData data;
  final BalanceCheckActions actions;

  ExternalAccount get account => data.account;
  BalanceCheck get check => data.check;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BalanceNumbersCard(
          data: data,
          onRecordBalance: () => actions.recordBalance(context, account),
        ),
        BalanceFindings(data: data),
        if (check.kind == BalanceCheckKind.cantCheck) _noBalanceButton(context),
        if (check.kind == BalanceCheckKind.difference) ..._explanation(context),
        if (data.checkpoints.isNotEmpty) ...[
          SettingsHeader(title: "balance-statements".tr()),
          for (StatementCheckpoint checkpoint in data.checkpoints)
            StatementCheckRow(data: data, checkpoint: checkpoint),
        ],
        ..._more(context),
        SizedBox(height: 20),
      ],
    );
  }

  List<Widget> _more(BuildContext context) => [
        SizedBox(height: 6),
        SettingsContainer(
          key: const ValueKey("balance-history-row"),
          title: "balance-history".tr(),
          description: "balance-history-description".tr(),
          icon: externalIcon(Icons.history_outlined, Icons.history_rounded),
          onTap: () => openBalanceHistoryPage(context, account),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 8),
          child: Button(
            key: const ValueKey("balance-page-record"),
            label: "balance-record".tr(),
            expandedLayout: true,
            onTap: () => actions.recordBalance(context, account),
          ),
        ),
        if (check.kind == BalanceCheckKind.difference) ...[
          SizedBox(height: 10),
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
            child: TextFont(
              text: "balance-still-off".tr(),
              fontSize: 13,
              maxLines: 3,
              textAlign: TextAlign.center,
              textColor: externalSecondaryText(context),
            ),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
            child: Button(
              key: const ValueKey("balance-clean-slate"),
              label: "slate-ellipsis".tr(),
              expandedLayout: true,
              color: Theme.of(context).colorScheme.secondaryContainer,
              textColor: Theme.of(context).colorScheme.onSecondaryContainer,
              onTap: () => openCleanSlateSheet(context, account),
            ),
          ),
        ],
      ];

  Widget _noBalanceButton(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
        child: Button(
          key: const ValueKey("balance-page-upload"),
          label: "balance-upload-statement".tr(),
          expandedLayout: true,
          onTap: () => actions.uploadStatement(context, account),
        ),
      );

  List<Widget> _explanation(BuildContext context) {
    List<Widget> notes = [
      if (check.mayMissRows)
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 4),
          child: TextFont(
            key: const ValueKey("balance-may-miss"),
            text: "balance-may-miss".tr(),
            fontSize: 13,
            maxLines: 3,
            textColor: externalSecondaryText(context),
          ),
        ),
      SettingsContainer(
        key: const ValueKey("balance-rows-since"),
        title: check.anchor != null
            ? "balance-rows-since".tr(args: [balanceDayText(check.anchor!)])
            : "balance-all-rows".tr(),
        icon: externalIcon(Icons.list_outlined, Icons.list_rounded),
        onTap: () => pushRoute(
          context,
          ExternalTransactionsPage(account: account),
        ),
      ),
    ];
    if (check.earlier case EarlierDifference earlier) {
      return [
        _earlierTile(context, earlier),
        if (data.reconciler.minorOf(check.differenceSinceEarlier) != 0) ..._changes(context, notes) else ...notes,
      ];
    }
    return _changes(context, notes);
  }

  // The part of the difference from before the first statement, with the way out of it: a clean slate with what the
  // bank had on the day before. Or the part from before the clean slate, which a correction takes away.
  Widget _earlierTile(BuildContext context, EarlierDifference earlier) => ExternalCard(
        key: const ValueKey("balance-earlier"),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ExternalAmountRow(
              leading: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(
                    text: "balance-earlier".tr(args: [balanceDayText(earlier.from)]),
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    maxLines: 3,
                  ),
                  TextFont(
                    text: (earlier.slate == null ? "balance-earlier-description" : "balance-earlier-changed").tr(),
                    fontSize: 13,
                    maxLines: 4,
                    textColor: externalSecondaryText(context),
                  ),
                ],
              ),
              trailing: TextFont(
                text: balanceDifferenceMoney(context, account, earlier.amount),
                fontSize: 15,
                fontWeight: FontWeight.bold,
                maxLines: 2,
                textAlign: TextAlign.end,
                textColor: getColor(context, "warningOrange"),
              ),
            ),
            SizedBox(height: 8),
            if (earlier.slate case String slate)
              Button(
                key: const ValueKey("balance-earlier-correct"),
                label: "slate-correct".tr(),
                expandedLayout: true,
                onTap: () => runReviewAction(() => correctToSlate(database, data, slate)),
              )
            else
              Button(
                key: const ValueKey("balance-earlier-slate"),
                label: "slate-set".tr(),
                expandedLayout: true,
                onTap: () => openEarlierSlate(context, account, addDays(earlier.from, -1), earlier.bank),
              ),
          ],
        ),
      );

  // What may explain the difference, or what came after `earlier`.
  List<Widget> _changes(BuildContext context, List<Widget> notes) {
    String amount = balanceDifferenceMoney(context, account, check.differenceSinceEarlier);
    if (check.explanations.length == 1) {
      return [
        SettingsHeader(title: "balance-most-likely".tr()),
        for (BalanceCandidate c in check.explanations.single)
          BalanceCandidateTile(data: data, candidate: c, actions: actions),
        ...notes,
      ];
    }
    if (check.explanations.length > 1) {
      return [
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 18, end: 18, top: 14, bottom: 4),
          child: TextFont(
            key: const ValueKey("balance-several"),
            text: "balance-several".tr(args: [amount]),
            fontSize: 15,
            maxLines: 4,
          ),
        ),
        for (BalanceCandidate c in check.explanationCandidates)
          BalanceCandidateTile(data: data, candidate: c, actions: actions),
        ...notes,
      ];
    }
    DateTime since = check.anchor ?? data.reconciler.firstDay;
    return [
      Padding(
        padding: const EdgeInsetsDirectional.only(start: 18, end: 18, top: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextFont(
              key: const ValueKey("balance-no-explanation"),
              text: "balance-no-explanation".tr(args: [amount]),
              fontSize: 15,
              maxLines: 4,
              textColor: getColor(context, "warningOrange"),
            ),
            SizedBox(height: 3),
            TextFont(
              text: "balance-unmatched".tr(args: [
                balanceDayText(since),
                check.unmatchedExternals.toString(),
                check.unmatchedCashcaval.toString(),
              ]),
              fontSize: 13,
              maxLines: 4,
              textColor: externalSecondaryText(context),
            ),
            SizedBox(height: 8),
            AiFeatureBuilder(
              feature: AiFeature.reconcile,
              builder: (context, shown) => ExternalButtonRow(
                children: [
                  Button(
                    key: const ValueKey("balance-review"),
                    label: "balance-review-them".tr(),
                    expandedLayout: true,
                    onTap: () => actions.reviewUnmatched(context, account),
                  ),
                  if (actions.askAi != null && shown)
                    Button(
                      label: "balance-ask-gemini".tr(),
                      expandedLayout: true,
                      onTap: () => actions.askAi!(context, account),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      ...notes,
    ];
  }
}

// One candidate of an explanation: its name, day and what it is, its amount, and its action: Add
// for a bank row missing in Cashcaval, Open for the rest.
class BalanceCandidateTile extends StatelessWidget {
  const BalanceCandidateTile({
    required this.data,
    required this.candidate,
    required this.actions,
    super.key,
  });

  final BalanceCheckData data;
  final BalanceCandidate candidate;
  final BalanceCheckActions actions;

  @override
  Widget build(BuildContext context) {
    ExternalAccount account = data.account;
    BalanceCandidate c = candidate;
    ExternalTransaction? external =
        c.externalKeys.isEmpty ? null : data.external(c.externalKeys.first);
    String name = switch (c.kind) {
      BalanceCandidateKind.missingInCashcaval || BalanceCandidateKind.amountDiffers =>
        external != null ? externalTransactionName(external) : "",
      _ => data.entryNames[c.entryKey] ?? "",
    };
    if (name.trim().isEmpty && c.entryKey != null) name = data.entryNames[c.entryKey] ?? "";
    String day = balanceDayText(c.date);
    String what = switch (c.kind) {
      BalanceCandidateKind.missingInCashcaval => "balance-candidate-missing".tr(args: [day]),
      BalanceCandidateKind.notAtBank => "balance-candidate-not-at-bank".tr(args: [day]),
      BalanceCandidateKind.amountDiffers => "balance-candidate-differs".tr(args: [
          day,
          balanceMoney(context, account, c.bankAmount ?? 0),
          balanceMoney(context, account, c.cashcavalAmount ?? 0),
        ]),
      BalanceCandidateKind.unpaid => "balance-candidate-unpaid".tr(args: [day]),
    };
    double amount = switch (c.kind) {
      BalanceCandidateKind.missingInCashcaval => c.bankAmount ?? c.effect,
      BalanceCandidateKind.notAtBank => c.cashcavalAmount ?? -c.effect,
      BalanceCandidateKind.amountDiffers => c.effect,
      BalanceCandidateKind.unpaid => c.effect,
    };
    bool add = c.kind == BalanceCandidateKind.missingInCashcaval;
    Future<void> act() async {
      switch (c.kind) {
        case BalanceCandidateKind.missingInCashcaval:
          await actions.addExternal(context, account, c.externalKeys.first);
        case BalanceCandidateKind.amountDiffers:
          if (c.externalKeys.isNotEmpty) {
            await actions.openExternal(context, account, c.externalKeys.first);
          } else if (c.entryKey != null) {
            await actions.openEntry(context, c.entryKey!);
          }
        case BalanceCandidateKind.notAtBank || BalanceCandidateKind.unpaid:
          String? row = c.externalKeys.firstOrNull;
          if (row != null && !data.linkState.links.containsKey(row)) {
            // The page of the bank row has the suggestion with Mark Paid.
            await actions.openExternal(context, account, row);
          } else if (c.entryKey != null) {
            await actions.openEntry(context, c.entryKey!);
          }
      }
    }

    return ExternalCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExternalAmountRow(
            leading: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFont(
                  text: name.trim().isEmpty ? "external-transaction-unnamed".tr() : name,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  maxLines: 3,
                ),
                TextFont(
                  text: what,
                  fontSize: 13,
                  maxLines: 4,
                  textColor: externalSecondaryText(context),
                ),
              ],
            ),
            trailing: TextFont(
              text: externalAmountText(context, amount, account: account),
              fontSize: 15,
              fontWeight: FontWeight.bold,
              maxLines: 2,
              textAlign: TextAlign.end,
              textColor: amount < 0
                  ? getColor(context, "expenseAmount")
                  : getColor(context, "incomeAmount"),
            ),
          ),
          SizedBox(height: 8),
          Button(
            key: ValueKey("balance-candidate-action-" + (c.externalKeys.firstOrNull ?? c.entryKey ?? "")),
            label: add ? "add".tr() : "balance-open".tr(),
            expandedLayout: true,
            onTap: act,
          ),
        ],
      ),
    );
  }
}

// One statement's checkpoint (§7.5.3): its last day, Cashcaval's balance then with the payments not
// posted yet left out, the closing balance, and ✓ or the difference. With such payments, a tap opens
// them.
class StatementCheckRow extends StatelessWidget {
  const StatementCheckRow({required this.data, required this.checkpoint, super.key});

  final BalanceCheckData data;
  final StatementCheckpoint checkpoint;

  @override
  Widget build(BuildContext context) {
    ExternalAccount account = data.account;
    BalancePoint point = checkpoint.point;
    int waiting = point.waiting.length;
    Color mark = checkpoint.agrees
        ? getColor(context, "incomeAmount")
        : getColor(context, "warningOrange");
    return Tappable(
      key: ValueKey("balance-statement-" + checkpoint.row.key),
      color: Colors.transparent,
      onTap: waiting == 0
          ? null
          : () => pushRoute(
                context,
                AwaitingStatementPage(
                  externalAccountPk: account.externalAccountPk,
                  checkpointKey: checkpoint.row.key,
                ),
              ),
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
        child: ExternalAmountRow(
          leading: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFont(
                text: balanceDayText(checkpoint.row.referenceDate),
                fontSize: 15,
                maxLines: 2,
              ),
              TextFont(
                text: "balance-statement-line".tr(args: [
                  balanceMoney(context, account, point.cashcaval),
                  balanceMoney(context, account, point.bank),
                ]),
                fontSize: 13,
                maxLines: 3,
                textColor: externalSecondaryText(context),
              ),
              if (waiting > 0)
                TextFont(
                  text: externalCount("balance-statement-waiting", waiting),
                  fontSize: 13,
                  maxLines: 3,
                  textColor: Theme.of(context).colorScheme.secondary,
                ),
            ],
          ),
          trailing: TextFont(
            text: checkpoint.agrees
                ? "✓"
                : balanceDifferenceMoney(context, account, point.difference),
            fontSize: 15,
            fontWeight: FontWeight.bold,
            maxLines: 2,
            textAlign: TextAlign.end,
            textColor: mark,
          ),
        ),
      ),
    );
  }
}

// "Available credit · limit 5,000.00": what the bank's app shows, for the settings row.
String shownBalanceSummary(
  BuildContext context,
  ExternalAccount account,
  List<ExternalBalanceOffset> offsets,
) {
  double? current;
  DateTime today = DateTime.now();
  for (ExternalBalanceOffset o in offsets) {
    if (!o.effectiveFrom.isAfter(today)) {
      current = o.amount;
      break;
    }
  }
  return switch (account.shownBalanceMode) {
    ExternalShownBalanceMode.balance => "balance-mode-balance".tr(),
    ExternalShownBalanceMode.availableCredit => current == null
        ? "balance-summary-available-no-limit".tr()
        : "balance-summary-available".tr(args: [balanceMoney(context, account, current)]),
    ExternalShownBalanceMode.balancePlusAmount => current == null
        ? "balance-mode-plus".tr()
        : "balance-summary-plus".tr(args: [balanceMoney(context, account, current)]),
  };
}

// The settings rows of the external account page that open what the bank's app shows (EA-38) and
// the balance history (EA-40).
class BalanceSettingsRows extends StatefulWidget {
  const BalanceSettingsRows({required this.account, this.history = true, super.key});

  final ExternalAccount account;
  // Whether the balance history has a row.
  final bool history;

  @override
  State<BalanceSettingsRows> createState() => _BalanceSettingsRowsState();
}

class _BalanceSettingsRowsState extends State<BalanceSettingsRows> {
  late Stream<List<ExternalBalanceOffset>> offsets =
      database.externalAccountsDao.watchOffsets(widget.account.externalAccountPk);

  @override
  void didUpdateWidget(BalanceSettingsRows oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.account.externalAccountPk != widget.account.externalAccountPk) {
      offsets = database.externalAccountsDao.watchOffsets(widget.account.externalAccountPk);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TabStreamBuilder<List<ExternalBalanceOffset>>(
          stream: offsets,
          builder: (context, snapshot) => SettingsContainer(
            key: const ValueKey("balance-shown-row"),
            title: "balance-shown-row".tr(),
            description: shownBalanceSummary(context, widget.account, snapshot.data ?? const []),
            icon: externalIcon(Icons.smartphone_outlined, Icons.smartphone_rounded),
            onTap: () => openShownBalancePage(context, widget.account),
          ),
        ),
        if (widget.history) SettingsContainer(
          key: const ValueKey("balance-history-settings-row"),
          title: "balance-history".tr(),
          description: "balance-history-description".tr(),
          icon: externalIcon(Icons.history_outlined, Icons.history_rounded),
          onTap: () => openBalanceHistoryPage(context, widget.account),
        ),
      ],
    );
  }
}

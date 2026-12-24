import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/compositeTransactionPage.dart'
    show openCompositeEditor, openStoredTransaction;
import 'package:budget/pages/correctBalancePage.dart';
import 'package:budget/pages/external/addSourceSheet.dart' show uploadStatementTo;
import 'package:budget/pages/external/awaitingStatementPage.dart';
import 'package:budget/pages/external/balanceHistoryPage.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/geminiReconcileFlow.dart' show askGeminiToReconcile;
import 'package:budget/pages/external/recordBalanceSheet.dart';
import 'package:budget/pages/external/reviewActions.dart' show openReviewRowActions;
import 'package:budget/pages/external/reviewQueuePage.dart' show ReviewQueuePage;
import 'package:budget/pages/external/shownBalancePage.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewQueue.dart' show ReviewSegment;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The balance check of an external account (docs/features/external-accounts.md §5.7, EA-31 and
// EA-32): the card on the external account page, the one-line state on the account's cards, the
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

// Opens Correct Balance for the linked account with the new total set to Cashcaval's balance plus
// `difference`.
Future<void> openCorrectBalanceFor(
  BuildContext context,
  ExternalAccount account,
  double difference,
) async {
  TransactionWallet? wallet =
      Provider.of<AllWallets>(context, listen: false).indexedByPk[account.walletFk];
  if (wallet == null) return;
  double total = await database.watchTotalOfWalletNoConversion(wallet.walletPk).first ?? 0;
  if (!context.mounted) return;
  await pushRoute(
    context,
    CorrectBalancePage(wallet: wallet, initialNewTotal: total + difference),
  );
}

// Asks Gemini about the account's unmatched rows and the balance difference (EA-46).
Future<void> askGeminiAboutBalance(BuildContext context, ExternalAccount account) async {
  await askGeminiToReconcile(context, account);
}

// What the balance check's buttons do. The defaults open the existing pages.
class BalanceCheckActions {
  const BalanceCheckActions({
    this.addExternal = openRowActionsOf,
    this.openExternal = openExternalTransactionOf,
    this.openEntry = openCashcavalEntry,
    this.reviewUnmatched = openUnmatchedRows,
    this.correctBalance = openCorrectBalanceFor,
    this.recordBalance = openRecordBalanceSheet,
    this.uploadStatement = uploadStatementTo,
    this.askGemini = askGeminiAboutBalance,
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
  final Future<void> Function(BuildContext context, ExternalAccount account, double difference)
      correctBalance;
  final Future<void> Function(BuildContext context, ExternalAccount account) recordBalance;
  final Future<void> Function(BuildContext context, ExternalAccount account) uploadStatement;
  // Hidden while null. Opens the Ask Gemini sheet by default.
  final Future<void> Function(BuildContext context, ExternalAccount account)? askGemini;
}

// The name the balance texts give the bank: the institution, else the account's name.
String balanceBankName(ExternalAccount account) {
  String institution = (account.institution ?? "").trim();
  return institution.isNotEmpty ? institution : account.name;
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
      _ => balanceTimeText(row.referenceDate),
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
    };

// The faded "In bank app" row: what the bank's app shows for `balance` on `day`, such as the available
// credit of a card. Shows nothing when the app shows the balance itself.
Widget balanceInAppRow(
  BuildContext context,
  ExternalAccount account,
  ShownBalance shown,
  double balance,
  DateTime day,
) {
  if (shown.mode == ExternalShownBalanceMode.balance) return SizedBox.shrink();
  return BalanceValueRow(
    key: const ValueKey("balance-in-app"),
    label: "balance-in-bank-app".tr(),
    value: balanceMoney(context, account, balance + shown.offsetAt(day)),
    color: externalSecondaryText(context).withValues(alpha: 0.7),
  );
}

// "Northbank shows 12.50 more spent." for a difference of bank − Cashcaval.
String balanceSpentText(BuildContext context, ExternalAccount account, double difference) =>
    (difference < 0 ? "balance-more-spent" : "balance-less-spent").tr(
      args: [balanceBankName(account), balanceDifferenceMoney(context, account, difference)],
    );

// When the check compared both sides: the time for a check carried to now, else when its basis was
// true, which is a whole day for a booked closing or a statement.
String balanceComparedText(BalanceCheck check) =>
    check.carried || check.basis == null
        ? balanceTimeText(check.comparedAt!)
        : balanceWhenText(check.basis!);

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
    return StreamBuilder<BalanceCheckData?>(
      stream: data,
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
    this.fontSize = 14,
    super.key,
  });

  final String label;
  final String value;
  final Color? color;
  final bool bold;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 2),
      child: ExternalAmountRow(
        leading: TextFont(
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
          fontWeight: bold ? FontWeight.bold : FontWeight.normal,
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

// The balance card of the external account page (EA-05): the result in a line or two, both values
// when they differ, and Record Balance with Balance Check, or Upload a Statement when the account
// can't be checked.
class BalanceCheckCard extends StatelessWidget {
  const BalanceCheckCard({
    required this.account,
    this.actions = const BalanceCheckActions(),
    super.key,
  });

  final ExternalAccount account;
  final BalanceCheckActions actions;

  @override
  Widget build(BuildContext context) {
    return BalanceCheckWatch(
      accountPk: account.externalAccountPk,
      builder: (context, data) {
        if (data == null) return SizedBox.shrink();
        return _BalanceCardBody(data: data, actions: actions);
      },
    );
  }
}

class _BalanceCardBody extends StatelessWidget {
  const _BalanceCardBody({required this.data, required this.actions});

  final BalanceCheckData data;
  final BalanceCheckActions actions;

  @override
  Widget build(BuildContext context) {
    ExternalAccount account = data.account;
    BalanceCheck check = data.check;
    bool canOpen = check.kind != BalanceCheckKind.cantCheck || data.checkpoints.isNotEmpty;
    Widget body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ...balanceResultLines(context, data),
        SizedBox(height: 10),
        ExternalButtonRow(
          children: [
            Button(
              key: const ValueKey("balance-record"),
              label: "balance-record".tr(),
              expandedLayout: true,
              onTap: () => actions.recordBalance(context, account),
            ),
            if (check.kind == BalanceCheckKind.cantCheck)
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
                onTap: () => openBalanceCheckPage(context, account, actions: actions),
              ),
          ],
        ),
      ],
    );
    bool warning = check.kind == BalanceCheckKind.difference;
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 4),
      child: Tappable(
        key: const ValueKey("balance-check-card"),
        color: warning
            ? Colors.transparent
            : appStateSettings["materialYou"] == true
                ? Theme.of(context).colorScheme.secondaryContainer.withValues(alpha: 0.5)
                : getColor(context, "canvasContainer"),
        borderRadius: 15,
        onTap: canOpen ? () => openBalanceCheckPage(context, account, actions: actions) : null,
        child: Container(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 15, vertical: 12),
          decoration: warning
              ? BoxDecoration(
                  border: Border.all(color: getColor(context, "warningOrange"), width: 1.2),
                  borderRadius: BorderRadius.circular(15),
                )
              : null,
          child: body,
        ),
      ),
    );
  }
}

// The result as the card states it: OK with the value and time; timing in grey; a difference with
// both values; or why the account can't be checked.
List<Widget> balanceResultLines(BuildContext context, BalanceCheckData data) {
  ExternalAccount account = data.account;
  BalanceCheck check = data.check;
  Color color = _resultColor(context, check.kind);
  Widget line(String text, {bool bold = false, Color? textColor, double fontSize = 15}) =>
      TextFont(
        text: text,
        fontSize: fontSize,
        maxLines: 6,
        fontWeight: bold ? FontWeight.bold : FontWeight.normal,
        textColor: textColor ?? color,
      );
  switch (check.kind) {
    case BalanceCheckKind.ok:
      return [
        line(
          "✓ " +
              "balance-matches".tr(args: [
                balanceBankName(account),
                balanceMoney(context, account, check.bank!),
                balanceComparedText(check),
              ]),
        ),
      ];
    case BalanceCheckKind.timing:
      return [
        line(
          balanceSpentText(context, account, check.difference) +
              " " +
              externalCount("balance-timing-rows", check.timingRows.length),
        ),
        SizedBox(height: 3),
        line("balance-timing-note".tr(), fontSize: 13),
      ];
    case BalanceCheckKind.difference:
      return [
        line(
          "⚠ " +
              "balance-differs".tr(
                args: [balanceDifferenceMoney(context, account, check.difference)],
              ),
          bold: true,
        ),
        SizedBox(height: 4),
        BalanceValueRow(
          label: balanceBankName(account),
          value: balanceMoney(context, account, check.bank!),
        ),
        BalanceValueRow(label: "Cashcaval", value: balanceMoney(context, account, check.cashcaval!)),
        balanceInAppRow(
          context,
          account,
          data.input.shown,
          check.bank!,
          check.comparedAt ?? DateTime.now(),
        ),
      ];
    case BalanceCheckKind.cantCheck:
      return [
        line(
          check.cantCheckSince == null
              ? "balance-cant-check-none".tr()
              : "balance-cant-check-since".tr(args: [balanceDayText(check.cantCheckSince!)]),
          textColor: externalSecondaryText(context),
        ),
      ];
  }
}

// Returns the one-line state of a check with its color: matches, differs, or timing. Returns null while
// the account can't be checked.
(String, Color)? balanceCheckLineOf(
  BuildContext context,
  ExternalAccount account,
  BalanceCheck check,
) {
  if (check.kind == BalanceCheckKind.cantCheck) return null;
  String amount = balanceDifferenceMoney(context, account, check.difference);
  String text = switch (check.kind) {
    BalanceCheckKind.ok => "balance-line-matches".tr(),
    BalanceCheckKind.timing => "balance-line-timing".tr(args: [amount]),
    _ => "balance-line-differs".tr(args: [amount]),
  };
  return (text, _resultColor(context, check.kind));
}

// The balance's one-line state on the account's cards: matches, differs, or timing. While the
// account can't be checked, `fallback` shows instead.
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
        return TextFont(
          key: const ValueKey("balance-check-line"),
          text: line?.$1 ?? fallback,
          fontSize: fontSize,
          maxLines: 3,
          textColor: line?.$2 ?? externalSecondaryText(context),
        );
      },
    );
  }
}

// A warning mark for a Cashcaval account whose external account's balance differs from Cashcaval's,
// for the account cards and rows of the home page. Shows nothing for an account without an external
// account, or whose balance matches or differs only by timing.
class BalanceMismatchMark extends StatefulWidget {
  const BalanceMismatchMark({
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

  // Returns the width of a mark beside an amount of `fontSize`.
  static double widthOf(BuildContext context, double fontSize) =>
      MediaQuery.textScalerOf(context).scale(fontSize);

  @override
  State<BalanceMismatchMark> createState() => _BalanceMismatchMarkState();
}

class _BalanceMismatchMarkState extends State<BalanceMismatchMark> {
  late Stream<ExternalAccount?> account = watchLinkedAccount(widget.walletPk);

  @override
  void didUpdateWidget(BalanceMismatchMark oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.walletPk != widget.walletPk) account = watchLinkedAccount(widget.walletPk);
  }

  @override
  Widget build(BuildContext context) {
    // The same widgets surround the builder with and without a mark, so it keeps its state.
    return StreamBuilder<ExternalAccount?>(
      stream: account,
      builder: (context, snapshot) {
        ExternalAccount? linked = snapshot.data;
        return BalanceCheckWatch(
          accountPk: linked?.externalAccountPk,
          builder: (context, data) {
            BalanceCheck? check = data?.check;
            Widget? mark =
                linked == null || check == null || check.kind != BalanceCheckKind.difference
                    ? null
                    : buildMark(context, linked, check);
            return widget.builder?.call(context, mark) ?? mark ?? SizedBox.shrink();
          },
        );
      },
    );
  }

  Widget buildMark(BuildContext context, ExternalAccount linked, BalanceCheck check) {
    // Icons don't follow the text scale by themselves. At the amount's font size, the triangle is as
    // tall as its capitals. The triangle's middle lies 1/48 of the size below the icon's.
    double size = BalanceMismatchMark.widthOf(context, widget.fontSize);
    double offset =
        textFontCapOffset(context, widget.fontSize, fontWeight: FontWeight.bold) - size / 48;
    return Tooltip(
      message: "balance-line-differs".tr(
        args: [balanceDifferenceMoney(context, linked, check.difference)],
      ),
      child: Transform.translate(
        offset: Offset(0, offset),
        child: Icon(
          key: ValueKey("balance-mismatch-mark-" + widget.walletPk),
          Icons.warning_amber_rounded,
          size: size,
          color: getColor(context, "warningOrange"),
        ),
      ),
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
    BalanceCheckPage(externalAccountPk: account.externalAccountPk, actions: actions),
  );
}

// The Balance Check page (EA-31, EA-32): both values with their times, the difference and the last
// agreement, the most likely explanation with an action per item, the statement checkpoints, the
// balance history and, as a last resort, Correct Balance.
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
        _valuesCard(context),
        if (check.kind == BalanceCheckKind.difference) ..._explanation(context),
        if (data.checkpoints.isNotEmpty) ...[
          SettingsHeader(title: "balance-statements".tr()),
          for (StatementCheckpoint checkpoint in data.checkpoints)
            StatementCheckRow(data: data, checkpoint: checkpoint),
        ],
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
              key: const ValueKey("balance-correct"),
              label: "balance-correct".tr(),
              expandedLayout: true,
              color: Theme.of(context).colorScheme.secondaryContainer,
              textColor: Theme.of(context).colorScheme.onSecondaryContainer,
              onTap: () => actions.correctBalance(context, account, check.difference),
            ),
          ),
        ],
        SizedBox(height: 20),
      ],
    );
  }

  Widget _valuesCard(BuildContext context) {
    if (check.kind == BalanceCheckKind.cantCheck && check.basis == null) {
      return ExternalCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ...balanceResultLines(context, data),
            SizedBox(height: 10),
            _cantCheckButtons(context),
          ],
        ),
      );
    }
    BalanceRowInput basis = check.basis!;
    String? walletName =
        Provider.of<AllWallets>(context).indexedByPk[account.walletFk]?.name;
    Color color = _resultColor(context, check.kind);
    String basisLabel = basis.type == ExternalBalanceType.reading
        ? "balance-your-reading".tr()
        : balanceTypeName(basis.type);
    return ExternalCard(
      borderColor: check.kind == BalanceCheckKind.difference || check.kind == BalanceCheckKind.ok
          ? color
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          BalanceValueRow(
            label: "balance-cashcaval-at".tr(args: [
              walletName ?? account.name,
              balanceComparedText(check),
            ]),
            value: balanceMoney(context, account, check.cashcaval!),
            bold: true,
          ),
          BalanceValueRow(
            label: balanceBankName(account) + " · " + basisLabel + ", " + balanceWhenText(basis),
            value: balanceMoney(context, account, check.basisBalance!),
            bold: true,
          ),
          balanceInAppRow(
            context,
            account,
            data.input.shown,
            check.basisBalance!,
            basis.referenceDate,
          ),
          if (check.carried && check.rowsSince > 0)
            BalanceValueRow(
              label: "balance-expected-now".tr(),
              value: balanceMoney(context, account, check.bank!),
            ),
          Divider(height: 18),
          if (check.kind == BalanceCheckKind.ok || check.kind == BalanceCheckKind.cantCheck)
            ...balanceResultLines(context, data)
          else ...[
            BalanceValueRow(
              label: "balance-difference".tr(),
              value: balanceDifferenceMoney(context, account, check.difference),
              color: color,
              bold: true,
              fontSize: 16,
            ),
            SizedBox(height: 2),
            TextFont(
              text: balanceSpentText(context, account, check.difference) +
                  " " +
                  (check.kind == BalanceCheckKind.timing
                      ? externalCount("balance-timing-rows", check.timingRows.length) +
                          " " +
                          "balance-timing-note".tr()
                      : check.anchor != null
                          ? "balance-agreed-on".tr(args: [balanceDayText(check.anchor!)])
                          : "balance-never-agreed"
                              .tr(args: [balanceDayText(account.matchFrom)])),
              fontSize: 13,
              maxLines: 6,
              textColor: externalSecondaryText(context),
            ),
          ],
          if (check.kind == BalanceCheckKind.cantCheck) ...[
            SizedBox(height: 10),
            _cantCheckButtons(context),
          ],
        ],
      ),
    );
  }

  Widget _cantCheckButtons(BuildContext context) => ExternalButtonRow(
        children: [
          Button(
            label: "balance-record".tr(),
            expandedLayout: true,
            onTap: () => actions.recordBalance(context, account),
          ),
          Button(
            label: "balance-upload-statement".tr(),
            expandedLayout: true,
            onTap: () => actions.uploadStatement(context, account),
          ),
        ],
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
        onTap: () => pushRoute(context, ExternalTransactionsPage(account: account)),
      ),
    ];
    String amount = balanceDifferenceMoney(context, account, check.difference);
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
    DateTime since = check.anchor ?? account.matchFrom;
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
            ExternalButtonRow(
              children: [
                Button(
                  key: const ValueKey("balance-review"),
                  label: "balance-review-them".tr(),
                  expandedLayout: true,
                  onTap: () => actions.reviewUnmatched(context, account),
                ),
                if (actions.askGemini != null)
                  Button(
                    label: "balance-ask-gemini".tr(),
                    expandedLayout: true,
                    onTap: () => actions.askGemini!(context, account),
                  ),
              ],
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
          if (c.entryKey != null) await actions.openEntry(context, c.entryKey!);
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
  const BalanceSettingsRows({required this.account, super.key});

  final ExternalAccount account;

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
        StreamBuilder<List<ExternalBalanceOffset>>(
          stream: offsets,
          builder: (context, snapshot) => SettingsContainer(
            key: const ValueKey("balance-shown-row"),
            title: "balance-shown-row".tr(),
            description: shownBalanceSummary(context, widget.account, snapshot.data ?? const []),
            icon: externalIcon(Icons.smartphone_outlined, Icons.smartphone_rounded),
            onTap: () => openShownBalancePage(context, widget.account),
          ),
        ),
        SettingsContainer(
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

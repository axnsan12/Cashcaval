
import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/balanceLineRow.dart' show openMissingTransaction;
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show ExternalButtonRow, externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/recordBalanceSheet.dart';
import 'package:budget/pages/external/reviewActions.dart' show runReviewAction;
import 'package:budget/pages/homePage/homeExternalData.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/balanceDue.dart';
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/struct/external/slateActions.dart';
import 'package:budget/struct/external/typedRows.dart';
import 'package:budget/widgets/balanceCheckCard.dart';
import 'package:budget/widgets/balanceDueMark.dart';
import 'package:budget/widgets/balanceNumbersCard.dart' show LinkedAccountName;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/onAppResume.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The Balance Checks page (docs/features/balance-checks.md, BC-07 and BC-08): every shadow account with the amount that the
// bank's app should show now. The user confirms it or records another one without leaving the page.

// What the bank's app should show for the account now: its expected balance with the offset. Without a balance to go by, it
// is what Cashcaval has.
double expectedInApp(BalanceCheckData data) => shownInApp(
      data,
      data.check.expected ?? data.reconciler.cashcavalAt(data.now),
      data.now,
    );

double shownInApp(BalanceCheckData data, double balance, DateTime day) =>
    data.reconciler.ofMinor(data.reconciler.minorOf(balance + data.input.shown.offsetAt(day)));

// The transaction that would settle the difference of an account, on a day where a balance first shows it.
TypedTransaction missingForDifference(BalanceCheckData data) {
  List<BalanceLine> lines = data.check.lines!.allDiffering.toList();
  TypedTransaction? there = lines.isEmpty ? null : missingFrom(lines.last);
  DateTime now = DateTime.now();
  return TypedTransaction(
    amount: data.check.differenceToExplain,
    date: there?.date ?? DateTime(now.year, now.month, now.day - 1),
    timeKnown: there?.timeKnown ?? false,
  );
}

// What the user recorded for an account on this page.
class _Answer {
  _Answer({
    required this.key,
    required this.amount,
    required this.time,
    required this.difference,
    required this.wasDue,
    required this.dueBefore,
    this.correction,
    this.under,
  });

  // The balance that was stored.
  final String key;
  // What the bank's app shows by it.
  final double amount;
  final DateTime time;
  final DateTime recordedAt = DateTime.now();
  // How far Cashcaval was from it when it was recorded.
  final double difference;
  // Where the account stood on the page. It stays there until the page closes.
  final bool wasDue;
  final DateTime? dueBefore;
  // The correction of a clean slate.
  final double? correction;
  // The recorded balance that the clean slate corrects the account to. Undo goes back to it.
  final _Answer? under;
  // Whether the check of the account has had the balance.
  bool seen = false;
}

class BalanceChecksPage extends StatefulWidget {
  const BalanceChecksPage({super.key});

  @override
  State<BalanceChecksPage> createState() => _BalanceChecksPageState();
}

class _BalanceChecksPageState extends State<BalanceChecksPage> with HomeExternalDataState {
  final Map<String, _Answer> answers = {};
  // The accounts that something is being recorded for, with what their cards show meanwhile.
  final Map<String, (ReviewAccountQueue, BalanceDue)> held = {};

  // Returns what the user recorded for the account, while it is still there and a new check isn't due yet.
  _Answer? answerOf(ReviewAccountQueue q, BalanceDue due) {
    _Answer? answer = answers[due.accountPk];
    if (answer == null || held.containsKey(due.accountPk)) return answer;
    bool stored = q.queue.balances.balanceRows.containsKey(answer.key);
    if (answer.seen && !stored) return null;
    answer.seen = answer.seen || stored;
    // The database keeps whole seconds.
    bool known = due.lastBalance?.isBefore(answer.time.subtract(const Duration(seconds: 1))) == false;
    return answer.seen && known && due.isDue(DateTime.now()) ? null : answer;
  }

  // Runs `work`, and keeps the card of the account as it is until the new results are there.
  Future<void> whileHeld(ReviewAccountQueue q, BalanceDue due, Future<void> Function() work) async {
    if (held.containsKey(due.accountPk)) return;
    setState(() => held[due.accountPk] = (q, due));
    try {
      await runReviewAction(work);
      await ReviewStore.of(database).load(accountPk: due.accountPk);
      await loadBalanceDues(database);
    } finally {
      if (mounted) setState(() => held.remove(due.accountPk));
    }
  }

  // Confirms that the bank's app shows the amount on the card.
  Future<void> confirm(ReviewAccountQueue q, BalanceDue due) async {
    BalanceCheckData data = q.queue.balances;
    double amount = expectedInApp(data);
    DateTime now = DateTime.now();
    await whileHeld(q, due, () async {
      bool shown = data.input.shown.isShownType(ExternalBalanceType.reading);
      String key = await database.externalAccountsDao.saveReading(
        accountPk: due.accountPk,
        amount: shown ? amount : amount - data.input.shown.offsetAt(now),
        referenceDate: now,
      );
      answers[due.accountPk] = _Answer(
        key: key,
        amount: amount,
        time: now,
        difference: _differenceOf(data),
        wasDue: due.isDue(now),
        dueBefore: due.due,
      );
      if (mounted) setState(() {});
    });
  }

  Future<void> recordOther(ReviewAccountQueue q, BalanceDue due) async {
    if (held.containsKey(due.accountPk)) return;
    String? key = await openRecordBalanceSheet(context, q.account);
    if (key == null || !mounted) return;
    await whileHeld(q, due, () => _answer(q, due, key));
  }

  Future<void> correct(ReviewAccountQueue q, BalanceDue due, _Answer answer) async {
    BalanceCheckData data = q.queue.balances;
    if (held.containsKey(due.accountPk)) return;
    BalanceRowInput? recorded = data.input.balances.where((b) => b.key == answer.key).firstOrNull;
    if (recorded == null || !await openCleanSlateSheet(context, q.account, from: recorded) || !mounted) return;
    await whileHeld(q, due, () async {
      BalanceCheckData fresh = await loadBalanceCheck(database, q.account);
      BalanceRowInput? slate = fresh.input.balances
          .where((b) => b.cleanSlate && !data.balanceRows.containsKey(b.key))
          .firstOrNull;
      if (slate != null) await _answer(q, due, slate.key, under: answer);
    });
  }

  // Notes that the balance `key` was stored for the account.
  Future<void> _answer(ReviewAccountQueue q, BalanceDue due, String key, {_Answer? under}) async {
    // The user can have set what the bank's app shows from the sheet.
    ExternalAccount account =
        await database.externalAccountsDao.getAccount(due.accountPk) ?? q.account;
    BalanceCheckData data = await loadBalanceCheck(database, account);
    BalanceRowInput? row = data.input.balances.where((b) => b.key == key).firstOrNull;
    if (row == null) return;
    answers[due.accountPk] = _Answer(
      key: key,
      amount: shownInApp(data, data.input.shown.balanceOf(row), row.time),
      time: row.time,
      difference: _differenceOf(data),
      wasDue: under?.wasDue ?? due.isDue(DateTime.now()),
      dueBefore: under?.dueBefore ?? due.due,
      correction: row.cleanSlate ? data.corrections[key] ?? 0 : null,
      under: under,
    );
    if (mounted) setState(() {});
  }

  Future<void> undo(ReviewAccountQueue q, BalanceDue due, _Answer answer) => whileHeld(q, due, () async {
        if (answer.correction != null) {
          await removeSlateOf(database, await loadBalanceCheck(database, q.account), answer.key);
        }
        if (answer.under == null) {
          await database.externalAccountsDao.deleteReading(answer.key);
          answers.remove(due.accountPk);
        } else {
          answers[due.accountPk] = answer.under!;
        }
      });

  double _differenceOf(BalanceCheckData data) =>
      data.check.kind == BalanceCheckKind.difference ? data.check.differenceToExplain : 0;

  @override
  Widget build(BuildContext context) {
    DateTime now = DateTime.now();
    HomeExternalData? home = externalData;
    List<(ReviewAccountQueue, BalanceDue, _Answer?)> accounts = [
      if (home != null)
        for (ReviewAccountQueue current in home.queues.queues)
          if (home.dues[current.account.externalAccountPk] case BalanceDue due when !due.archived)
            if (held[due.accountPk] ?? (current, due) case (ReviewAccountQueue, BalanceDue) shown)
              (shown.$1, shown.$2, answerOf(current, shown.$2)),
    ];
    List<(ReviewAccountQueue, BalanceDue, _Answer?)> section({required bool due}) => inDueOrder([
          for ((ReviewAccountQueue, BalanceDue, _Answer?) a in accounts)
            if ((a.$3?.wasDue ?? a.$2.isDue(now)) == due) a,
        ], (a) => a.$3 == null ? a.$2.due : a.$3!.dueBefore);
    List<(ReviewAccountQueue, BalanceDue, _Answer?)> dueNow = section(due: true);
    List<(ReviewAccountQueue, BalanceDue, _Answer?)> later = section(due: false);
    int left = dueNow.where((a) => a.$3 == null).length;
    return OnAppResume(
      onAppResume: () => setState(() {}),
      child: PageFramework(
        title: "balance-checks".tr(),
        dragDownToDismiss: true,
        horizontalPaddingConstrained: true,
        listWidgets: [
          if (home != null) ...[
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 18, end: 18, bottom: 9),
              child: TextFont(
                key: const ValueKey("balance-checks-count"),
                text: left == 0 ? "balance-checks-none-due".tr() : externalCount("balance-checks-due", left),
                fontSize: 14,
                maxLines: 2,
                textColor: externalSecondaryText(context),
              ),
            ),
            for (var (ReviewAccountQueue q, BalanceDue due, _Answer? answer) in dueNow)
              answer == null ? _dueCard(context, q, due) : _answeredCard(context, q, due, answer),
            if (later.isNotEmpty) ...[
              if (dueNow.isNotEmpty) ExternalSectionHeader(title: "balance-checks-later".tr()),
              for (var (ReviewAccountQueue q, BalanceDue due, _Answer? answer) in later)
                answer == null ? _laterCard(context, q, due) : _answeredCard(context, q, due, answer),
            ],
            SizedBox(height: 20),
          ],
        ],
      ),
    );
  }

  // "Meridian → ● Broker"
  Widget _name(BuildContext context, ExternalAccount account) {
    TransactionWallet? wallet = Provider.of<AllWallets>(context).indexedByPk[account.walletFk];
    return Wrap(
      spacing: LinkedAccountName.arrowGap,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        TextFont(text: account.name, fontSize: 16, fontWeight: FontWeight.bold, maxLines: 3),
        if (wallet != null)
          BesideLabel(
            labelSize: 16,
            textSize: LinkedAccountName.fontSize,
            child: LinkedAccountName(wallet: wallet),
          ),
      ],
    );
  }

  Widget _amount(BuildContext context, ExternalAccount account, double amount,
          {double fontSize = 16, bool estimated = false}) =>
      TextFont(
        key: ValueKey("balance-check-amount-" + account.externalAccountPk),
        text: (estimated ? "≈ " : "") + balanceMoney(context, account, amount),
        fontSize: fontSize,
        fontWeight: FontWeight.bold,
        textAlign: TextAlign.end,
        maxLines: 2,
      );

  // "Balance of Dec 3 + 1 transaction"
  String _origin(BalanceCheck check) {
    if (check.basis == null) return "external-home-no-balance".tr();
    String balance = "balance-check-basis".tr(args: [balanceDayText(check.basis!.time)]);
    return check.rowsSince == 0
        ? balance
        : (check.rowsSince == 1 ? "balance-then-one" : "balance-then")
            .tr(args: [balance, if (check.rowsSince != 1) check.rowsSince.toString()]);
  }

  bool _hasOffset(BalanceCheckData data) => data.input.shown.mode != ExternalShownBalanceMode.balance;

  TextFont _small(BuildContext context, String text, {Color? color}) => TextFont(
        text: text,
        fontSize: 13,
        maxLines: 4,
        textColor: color ?? externalSecondaryText(context),
      );

  Widget _dueCard(BuildContext context, ReviewAccountQueue q, BalanceDue due) {
    ExternalAccount account = q.account;
    BalanceCheckData data = q.queue.balances;
    double difference = _differenceOf(data);
    return ExternalCard(
      key: ValueKey("balance-check-due-" + due.accountPk),
      padding: const EdgeInsetsDirectional.fromSTEB(12, 12, 12, 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ExternalAmountRow(
                  leading: _name(context, account),
                  // The next line says when the balance was last checked.
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Gives the clock the height of the name's line.
                      ExcludeSemantics(child: TextFont(text: " ", fontSize: 16, fontWeight: FontWeight.bold)),
                      BalanceDueIcon(
                        key: ValueKey("balance-check-clock-" + due.accountPk),
                        message: balanceLastCheckedText(due),
                        fontSize: 16,
                      ),
                    ],
                  ),
                ),
                SizedBox(height: 2),
                ExternalAmountRow(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  trailingShare: 0.6,
                  leading: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _small(
                        context,
                        [
                          _origin(data.check),
                          if (_hasOffset(data)) "balance-in-bank-app".tr(),
                        ].join(" · "),
                      ),
                      if (difference != 0)
                        _small(
                          context,
                          "balance-check-differs"
                              .tr(args: [balanceDifferenceMoney(context, account, difference)]),
                          color: getColor(context, "warningOrange"),
                        ),
                    ],
                  ),
                  trailing: _amount(context, account, expectedInApp(data),
                      fontSize: 20, estimated: data.check.lines?.expectedEstimated ?? false),
                ),
              ],
            ),
          ),
          SizedBox(height: 9),
          ExternalButtonRow(
            children: [
              Button(
                key: ValueKey("balance-check-confirm-" + due.accountPk),
                label: "balance-check-confirm".tr(),
                icon: externalIcon(Icons.check_outlined, Icons.check_rounded),
                iconColor: buttonTextColor(context),
                flexibleLayout: true,
                padding: _buttonPadding,
                onTap: () => confirm(q, due),
              ),
              Button(
                key: ValueKey("balance-check-other-" + due.accountPk),
                label: "balance-check-other".tr(),
                flexibleLayout: true,
                padding: _buttonPadding,
                color: Theme.of(context).colorScheme.secondaryContainer,
                textColor: Theme.of(context).colorScheme.onSecondaryContainer,
                onTap: () => recordOther(q, due),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static const EdgeInsetsDirectional _buttonPadding =
      EdgeInsetsDirectional.symmetric(horizontal: 10, vertical: 9);

  Widget _answeredCard(BuildContext context, ReviewAccountQueue q, BalanceDue due, _Answer answer) {
    ExternalAccount account = q.account;
    double difference = answer.seen && !held.containsKey(due.accountPk)
        ? _differenceOf(q.queue.balances)
        : answer.difference;
    bool differs = difference != 0;
    Color color = getColor(context, differs ? "warningOrange" : "incomeAmount");
    String result = differs
        ? "balance-check-differs".tr(args: [balanceDifferenceMoney(context, account, difference)])
        : answer.correction != null && answer.correction != 0
            ? "balance-check-corrected"
                .tr(args: [externalAmountText(context, answer.correction!, account: account, plus: false)])
            : "balance-check-recorded".tr(args: [getWordedTime(null, answer.recordedAt)]);
    return ExternalCard(
      key: ValueKey("balance-check-answered-" + due.accountPk),
      padding: const EdgeInsetsDirectional.fromSTEB(12, 12, 12, 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ExternalAmountRow(
                  leading: _name(context, account),
                  trailing: _amount(context, account, answer.amount),
                ),
                Row(
                  children: [
                    Icon(
                      differs
                          ? Icons.warning_amber_rounded
                          : externalIcon(Icons.check_circle_outlined, Icons.check_circle_rounded),
                      size: MediaQuery.textScalerOf(context).scale(17),
                      color: color,
                    ),
                    SizedBox(width: 6),
                    Expanded(
                      child: TextFont(text: result, fontSize: 14, maxLines: 3, textColor: color),
                    ),
                    // Its text ends where the amount ends.
                    Transform.translate(
                      offset: const Offset(10, 0),
                      child: Tappable(
                        key: ValueKey("balance-check-undo-" + due.accountPk),
                        color: Colors.transparent,
                        borderRadius: 10,
                        onTap: () => undo(q, due, answer),
                        child: Padding(
                          padding: const EdgeInsetsDirectional.symmetric(horizontal: 10, vertical: 6),
                          child: TextFont(
                            text: "review-undo".tr(),
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                            textColor: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (differs) ...[
            SizedBox(height: 5),
            ExternalButtonRow(
              children: [
                Button(
                  key: ValueKey("balance-check-correct-" + due.accountPk),
                  label: "slate-correct".tr(),
                  flexibleLayout: true,
                  padding: _buttonPadding,
                  onTap: () => correct(q, due, answer),
                ),
                Button(
                  key: ValueKey("balance-check-add-" + due.accountPk),
                  label: "add-transaction".tr(),
                  flexibleLayout: true,
                  padding: _buttonPadding,
                  color: Theme.of(context).colorScheme.secondaryContainer,
                  textColor: Theme.of(context).colorScheme.onSecondaryContainer,
                  onTap: () => openMissingTransaction(
                      context, account, missingForDifference(q.queue.balances)),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  // An account whose check comes later. A tap records another amount, and the tick confirms the one shown.
  Widget _laterCard(BuildContext context, ReviewAccountQueue q, BalanceDue due) {
    ExternalAccount account = q.account;
    BalanceCheckData data = q.queue.balances;
    double difference = _differenceOf(data);
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 4),
      child: Tappable(
        key: ValueKey("balance-check-later-" + due.accountPk),
        color: getColor(context, "lightDarkAccentHeavyLight"),
        borderRadius: 15,
        onTap: () => recordOther(q, due),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 6, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _name(context, account),
                    SizedBox(height: 2),
                    ExternalAmountRow(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      trailingShare: 0.6,
                      leading: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _small(
                            context,
                            [
                              due.due == null ? _origin(data.check) : balanceDueDayText(due.due!),
                              if (_hasOffset(data)) "balance-in-bank-app".tr(),
                            ].join(" · "),
                          ),
                          if (difference != 0)
                            _small(
                              context,
                              "balance-check-differs"
                                  .tr(args: [balanceDifferenceMoney(context, account, difference)]),
                              color: getColor(context, "warningOrange"),
                            ),
                        ],
                      ),
                      trailing: _amount(context, account, expectedInApp(data),
                          estimated: data.check.lines?.expectedEstimated ?? false),
                    ),
                  ],
                ),
              ),
              IconButton(
                key: ValueKey("balance-check-confirm-" + due.accountPk),
                tooltip: "balance-check-confirm".tr(),
                onPressed: () => confirm(q, due),
                icon: Icon(
                  externalIcon(Icons.check_outlined, Icons.check_rounded),
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

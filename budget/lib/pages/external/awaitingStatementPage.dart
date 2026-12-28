import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart' show externalTransactionName;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/struct/external/postingDelay.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/statementFiles.dart' show statementExtensionOf;
import 'package:budget/widgets/balanceCheckCard.dart';
import 'package:budget/widgets/dateDivider.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The payments a statement doesn't list yet (EA-42): rows that other sources saw near the end of the
// statement's period and that post after its last day, with the statement's check that leaves them
// out of Cashcaval's side (docs/features/external-accounts.md §7.5.3, §7.7).
class AwaitingStatementPage extends StatelessWidget {
  const AwaitingStatementPage({
    required this.externalAccountPk,
    required this.checkpointKey,
    super.key,
  });

  final String externalAccountPk;
  // The statement checkpoint's key, "import:<pk>".
  final String checkpointKey;

  @override
  Widget build(BuildContext context) {
    return BalanceCheckWatch(
      accountPk: externalAccountPk,
      builder: (context, data) {
        StatementCheckpoint? checkpoint =
            data?.checkpoints.where((c) => c.row.key == checkpointKey).firstOrNull;
        return PageFramework(
          title: "balance-awaiting-title".tr(),
          dragDownToDismiss: true,
          horizontalPaddingConstrained: true,
          listWidgets: [
            if (data != null && checkpoint != null)
              _AwaitingList(data: data, checkpoint: checkpoint),
          ],
        );
      },
    );
  }
}

class _AwaitingList extends StatelessWidget {
  const _AwaitingList({required this.data, required this.checkpoint});

  final BalanceCheckData data;
  final StatementCheckpoint checkpoint;

  @override
  Widget build(BuildContext context) {
    ExternalAccount account = data.account;
    BalancePoint point = checkpoint.point;
    DateTime end = checkpoint.row.referenceDate;
    DateTime start = checkpoint.row.periodStart ?? end;
    List<ExternalTransaction> waiting = [
      for (String key in point.waiting)
        if (data.external(key) != null) data.external(key)!,
    ]..sort((a, b) => b.eventDate.compareTo(a.eventDate));
    List<Widget> rows = [];
    DateTime? day;
    for (ExternalTransaction x in waiting) {
      DateTime rowDay = DateTime(x.eventDate.year, x.eventDate.month, x.eventDate.day);
      if (rowDay != day) {
        rows.add(DateDivider(
          key: ValueKey("balance-awaiting-day-${rowDay.toIso8601String()}"),
          date: rowDay,
          useHorizontalPaddingConstrained: false,
          maxLines: 3,
        ));
        day = rowDay;
      }
      rows.add(_AwaitingRow(
        data: data,
        transaction: x,
        statementEnd: end,
        statementExtension: statementExtensionOf(data.statementImports[checkpoint.row.key]),
      ));
    }
    Color mark = checkpoint.agrees
        ? getColor(context, "incomeAmount")
        : getColor(context, "warningOrange");
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExternalCard(
          child: TextFont(
            text: "balance-awaiting-intro".tr(args: [
              formatExternalPeriod(start, end),
              balanceDayText(end),
              data.linkState.postingDelay.toString(),
            ]),
            fontSize: 14,
            maxLines: 8,
          ),
        ),
        if (waiting.isEmpty)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 10),
            child: TextFont(
              text: "balance-awaiting-none".tr(),
              fontSize: 14,
              maxLines: 4,
              textColor: externalSecondaryText(context),
            ),
          ),
        ...rows,
        SizedBox(height: 6),
        ExternalCard(
          child: Column(
            key: const ValueKey("balance-awaiting-check"),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFont(
                text: "balance-statement-check-on".tr(args: [balanceDayText(end)]),
                fontSize: 15,
                fontWeight: FontWeight.bold,
                maxLines: 3,
              ),
              SizedBox(height: 4),
              BalanceValueRow(
                label: "Cashcaval",
                value: balanceMoney(context, account, point.cashcavalWithAll),
              ),
              BalanceValueRow(
                label: externalCount("balance-less-not-posted", point.waiting.length),
                value: externalAmountText(context, -point.leftOut, account: account),
              ),
              if (point.halfPairs != 0)
                BalanceValueRow(
                  key: const ValueKey("balance-awaiting-refunded-later"),
                  label: "balance-refunded-later".tr(),
                  value: externalAmountText(context, point.halfPairs, account: account),
                ),
              BalanceValueRow(
                label: "balance-compared-closing".tr(),
                value: balanceMoney(context, account, point.cashcaval) +
                    " " +
                    (checkpoint.agrees ? "✓" : "≠"),
                bold: true,
                color: mark,
              ),
              if (!checkpoint.agrees) ...[
                BalanceValueRow(
                  label: balanceTypeName(ExternalBalanceType.statementClosing),
                  value: balanceMoney(context, account, point.bank),
                ),
                BalanceValueRow(
                  label: "balance-difference".tr(),
                  value: balanceDifferenceMoney(context, account, point.difference),
                  color: mark,
                  bold: true,
                ),
              ],
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 10),
          child: TextFont(
            text: "balance-awaiting-note".tr(),
            fontSize: 13,
            maxLines: 6,
            textColor: externalSecondaryText(context),
          ),
        ),
        SizedBox(height: 20),
      ],
    );
  }
}

// One payment the statement doesn't list: its name, sources, whether Cashcaval has it, its amount, and
// when it posts: "◷ by Dec 5" while it waits, the day it posted, or that the statements lack it.
class _AwaitingRow extends StatelessWidget {
  const _AwaitingRow({
    required this.data,
    required this.transaction,
    required this.statementEnd,
    required this.statementExtension,
  });

  final BalanceCheckData data;
  final ExternalTransaction transaction;
  final DateTime statementEnd;
  final String? statementExtension;

  @override
  Widget build(BuildContext context) {
    ExternalTransaction x = transaction;
    ExternalAccount account = data.account;
    PostingStatus? posting = data.linkState.posting[x.externalTransactionPk];
    bool linked = data.linkState.links.containsKey(x.externalTransactionPk);
    String? state;
    if (posting?.state == PostingState.awaiting && posting?.expectedBy != null) {
      state = "balance-awaiting-by".tr(args: [balanceDayText(posting!.expectedBy!)]);
    } else if (posting?.state == PostingState.notConfirmed) {
      state = "balance-awaiting-missing".tr();
    } else if (x.bookingDate != null) {
      state = "balance-awaiting-posted".tr(args: [balanceDayText(x.bookingDate!)]);
    }
    return Tappable(
      key: ValueKey("balance-awaiting-" + x.externalTransactionPk),
      color: Colors.transparent,
      onTap: () => pushRoute(
        context,
        ExternalTransactionPage(externalTransactionPk: x.externalTransactionPk),
      ),
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 7),
        child: ExternalAmountRow(
          leading: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFont(text: externalTransactionName(x), fontSize: 15, maxLines: 2),
              Wrap(
                spacing: 6,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ExternalSourceBadges(
                    sourceKinds: x.sourceKinds,
                    statementExtension: statementExtension,
                  ),
                  if (linked)
                    TextFont(
                      text: "balance-in-cashcaval".tr(),
                      fontSize: 12,
                      maxLines: 1,
                      textColor: externalSecondaryText(context),
                    ),
                ],
              ),
            ],
          ),
          trailing: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              TextFont(
                text: externalRowAmountText(context, x, account: account),
                fontSize: 15,
                fontWeight: FontWeight.bold,
                maxLines: 2,
                textAlign: TextAlign.end,
                textColor: externalRowAmountColor(context, x),
              ),
              if (state != null)
                TextFont(
                  text: state,
                  fontSize: 12,
                  maxLines: 2,
                  textAlign: TextAlign.end,
                  textColor: externalSecondaryText(context),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

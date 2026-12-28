import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/balanceLineRow.dart';
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/recordBalanceSheet.dart';
import 'package:budget/struct/external/statementFiles.dart' show statementExtensionOf;
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/widgets/balanceCheckCard.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The balance history (EA-40): the readings the user recorded, the balances that sources reported and the
// clean slates, the same ones that the list of external transactions shows as lines (EA-49), the newest
// first, each with Cashcaval's balance at that time and ✓ or the difference. A tap opens the sheet of the
// line, where a reading can be changed or deleted.

Future<void> openBalanceHistoryPage(BuildContext context, ExternalAccount account) async {
  await pushRoute(context, BalanceHistoryPage(externalAccountPk: account.externalAccountPk));
}

class BalanceHistoryPage extends StatelessWidget {
  const BalanceHistoryPage({required this.externalAccountPk, super.key});

  final String externalAccountPk;

  @override
  Widget build(BuildContext context) {
    return BalanceCheckWatch(
      accountPk: externalAccountPk,
      builder: (context, data) => PageFramework(
        title: "balance-history".tr(),
        dragDownToDismiss: true,
        horizontalPaddingConstrained: true,
        listWidgets: [
          if (data != null) _BalanceHistoryList(data: data),
        ],
      ),
    );
  }
}

class _BalanceHistoryList extends StatelessWidget {
  const _BalanceHistoryList({required this.data});

  final BalanceCheckData data;

  @override
  Widget build(BuildContext context) {
    BalanceCheck check = data.check;
    // The balances of the balance lines: every reading and clean slate, and at most one a day from the sources.
    List<BalanceLine> lines = data.reconciler.lines.lines.reversed.toList();
    BalanceRowInput? basis = check.basis;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (basis != null && check.carried && basis.type == ExternalBalanceType.reading)
          ExternalCard(
            key: const ValueKey("balance-history-summary"),
            borderColor: Theme.of(context).colorScheme.primary,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFont(
                  text: "balance-history-as-of".tr(args: [balanceWhenText(basis)]),
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  maxLines: 2,
                ),
                SizedBox(height: 4),
                BalanceValueRow(
                  label: "balance-history-change-since".tr(),
                  value: externalAmountText(
                    context,
                    check.bank! - check.basisBalance!,
                    account: data.account,
                  ),
                ),
                BalanceValueRow(
                  label: "balance-expected-now".tr(),
                  value: balanceMoney(context, data.account, check.bank!),
                  bold: true,
                ),
              ],
            ),
          ),
        if (lines.every((line) => line.row.startOnly))
          NoResults(message: "balance-history-empty".tr()),
        for (BalanceLine line in lines) BalanceHistoryRow(data: data, line: line),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 10),
          child: Button(
            key: const ValueKey("balance-history-record"),
            label: "balance-record".tr(),
            expandedLayout: true,
            onTap: () => openRecordBalanceSheet(context, data.account),
          ),
        ),
        SizedBox(height: 20),
      ],
    );
  }
}

// One balance of the history: when it was true, who reported it, ✓ or the difference, the value with
// its conversion, and Cashcaval's balance then.
class BalanceHistoryRow extends StatelessWidget {
  const BalanceHistoryRow({required this.data, required this.line, super.key});

  final BalanceCheckData data;
  final BalanceLine line;

  BalanceRowInput get row => line.row;

  @override
  Widget build(BuildContext context) {
    ExternalAccount account = data.account;
    ShownBalance shown = data.input.shown;
    if (row.cleanSlate) return _slate(context);
    BalancePoint point = data.reconciler.pointAt(row);
    bool agrees = data.reconciler.agrees(point.bank, point.cashcaval);
    ExternalBalance? stored = data.balanceRows[row.key];
    bool editable = stored != null && stored.enteredByUser;
    bool converted = shown.isShownType(row.type) && shown.mode != ExternalShownBalanceMode.balance;
    ExternalSourceKind? kind = data.sourceKindOf(row);
    ExternalImport? import = data.statementImports[row.key];
    Widget badge = editable || kind == null
        ? TransactionTag(
            color: Colors.grey,
            name: editable ? "balance-history-you".tr() : balanceTypeName(row.type),
            margin: EdgeInsetsDirectional.zero,
          )
        : ExternalSourceBadge(kind: kind, statementExtension: statementExtensionOf(import));
    return Tappable(
      key: ValueKey("balance-history-" + row.key),
      color: Colors.transparent,
      onTap: () => openBalanceLineSheet(context, data, line),
      child: ExternalCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ExternalAmountRow(
              trailingShare: 0.35,
              leading: Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextFont(
                    text: balanceWhenText(row),
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    maxLines: 2,
                  ),
                  badge,
                ],
              ),
              trailing: TextFont(
                key: const ValueKey("balance-history-mark"),
                text: agrees ? "✓" : balanceDifferenceMoney(context, account, point.difference),
                fontSize: 15,
                fontWeight: FontWeight.bold,
                maxLines: 2,
                textAlign: TextAlign.end,
                textColor: agrees
                    ? getColor(context, "incomeAmount")
                    : getColor(context, "warningOrange"),
              ),
            ),
            SizedBox(height: 4),
            BalanceValueRow(
              label: converted
                  ? "balance-history-app-to-balance"
                      .tr(args: [balanceMoney(context, account, row.amount)])
                  : balanceTypeName(row.type),
              value: balanceMoney(context, account, point.bank),
            ),
            BalanceValueRow(
              label: point.leftOut == 0
                  ? "balance-history-cashcaval-then".tr()
                  : "balance-history-cashcaval-then-unposted".tr(),
              value: balanceMoney(context, account, point.cashcaval),
            ),
          ],
        ),
      ),
    );
  }

  // A clean slate: when it is, its balance, and its correction. It has nothing to compare with.
  Widget _slate(BuildContext context) => Tappable(
        key: ValueKey("balance-history-" + row.key),
        color: Colors.transparent,
        onTap: () => openCleanSlateSheet(context, data.account, editing: row.key),
        child: ExternalCard(
          borderColor: line.status == BalanceLineStatus.start ? slateBlue(context) : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ExternalAmountRow(
                trailingShare: 0.35,
                leading: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    TextFont(
                      text: slateWhenText(row),
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      maxLines: 2,
                    ),
                    TransactionTag(
                      color: slateBlue(context),
                      name: "clean-slate".tr(),
                      margin: EdgeInsetsDirectional.zero,
                    ),
                  ],
                ),
                trailing: Icon(
                  externalIcon(Icons.flag_outlined, Icons.flag_rounded),
                  size: MediaQuery.textScalerOf(context).scale(18),
                  color: slateBlue(context),
                ),
              ),
              SizedBox(height: 4),
              BalanceValueRow(
                label: balanceLineStatusText(context, data, line),
                value: balanceMoney(context, data.account, line.balance),
              ),
            ],
          ),
        ),
      );
}

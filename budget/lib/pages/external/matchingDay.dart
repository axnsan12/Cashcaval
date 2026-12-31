import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/balanceForm.dart' show BalanceAgreesRow;
import 'package:budget/pages/external/balanceLineRow.dart' show ExternalCardFill, slateBlue;
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/balanceCheckCard.dart' show balanceDayText, balanceMoney;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/dateDivider.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The days at the end of which Cashcaval has the bank's balance (docs/features/external-accounts.md §5.11, EA-73): the
// flag beside the date in the list of external transactions, and the sheet that it opens.

// The line with the date of such a day. The whole line is the target of a tap, and it is higher than that of another day,
// because the flag alone would be hard to hit between the rows above and below it.
class MatchingDayDivider extends StatelessWidget {
  const MatchingDayDivider({required this.date, required this.onTap, super.key});

  final DateTime date;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // One stop for a screen reader, which stays a heading: the date, and what the flag says.
    return MergeSemantics(
      child: Semantics(
        button: true,
        child: Tappable(
          color: Colors.transparent,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36),
            child: DateDivider(
              date: date,
              color: Colors.transparent,
              useHorizontalPaddingConstrained: false,
              maxLines: 3,
              infoWidget: Icon(
                externalIcon(Icons.flag_outlined, Icons.flag_rounded),
                key: const ValueKey("external-day-flag"),
                size: MediaQuery.textScalerOf(context).scale(18),
                color: slateBlue(context),
                semanticLabel: "matching-day-title".tr(),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> openMatchingDaySheet(BuildContext context, BalanceCheckData data, DateTime day) async {
  await openBottomSheet(
    context,
    fullSnap: true,
    MatchingDaySheet(data: data, day: day, page: context),
  );
}

// Says that the balance matches at the end of a day, with that balance, and leads to the clean slate sheet for that time.
class MatchingDaySheet extends StatelessWidget {
  const MatchingDaySheet({required this.data, required this.day, required this.page, super.key});

  final BalanceCheckData data;
  final DateTime day;
  // The page under the sheet, which opens the clean slate sheet once this one is closed.
  final BuildContext page;

  @override
  Widget build(BuildContext context) {
    TransactionWallet? wallet = Provider.of<AllWallets>(context).indexedByPk[data.account.walletFk];
    return PopupFramework(
      title: "matching-day-title".tr(),
      subtitle: balanceDayText(day) + " • " + "balance-line-end-of-day".tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExternalCardFill(
            child: BalanceAgreesRow(
              key: const ValueKey("matching-day-balance"),
              text: accountName(wallet),
              value: balanceMoney(context, data.account, data.reconciler.cashcavalAt(endOfDay(day))),
            ),
          ),
          SizedBox(height: 14),
          Button(
            key: const ValueKey("matching-day-slate"),
            label: "slate-from-here".tr(),
            icon: externalIcon(Icons.flag_outlined, Icons.flag_rounded),
            iconColor: buttonTextColor(context),
            expandedLayout: true,
            onTap: () {
              popRoute(context);
              if (page.mounted) openCleanSlateSheet(page, data.account, endOf: day);
            },
          ),
        ],
      ),
    );
  }
}

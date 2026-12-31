import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/externalTransactionPage.dart' show externalDateText;
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/struct/compositeSelection.dart' show PartialDelete;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/decisions.dart' show restoreDecision, restoreDeleted;
import 'package:budget/struct/external/deletion.dart';
import 'package:budget/struct/external/linkState.dart' show typedOnly;
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/balanceCheckCard.dart' show balanceDayText;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Deletes external transactions after asking (EA-53). Returns whether it deleted them.
Future<bool> openDeleteExternals(
  BuildContext context,
  List<(ExternalTransaction, ExternalAccount)> rows,
) async {
  ExternalDeletePlan plan = await planExternalDelete(
    database,
    [for ((ExternalTransaction, ExternalAccount) r in rows) r.$1.externalTransactionPk],
  );
  if (!context.mounted) return false;
  String title = reviewRowsTitle(context, rows);
  dynamic choice = await openBottomSheet(
    context,
    fullSnap: true,
    DeleteExternalSheet(rows: rows, plan: plan),
  );
  if (choice is! DeleteExternalChoice) return false;
  DeletedExternals deleted = await deleteExternals(database, plan, entries: choice.entries);
  reviewSnackbar(
    externalCount("external-deleted", rows.length),
    description: title,
    icon: externalIcon(Icons.delete_outlined, Icons.delete_rounded),
    undo: deleted.canUndo ? () => runReviewAction(() => undoDeleteExternals(database, deleted)) : null,
  );
  return true;
}

// Brings deleted external transactions back. Returns true, as an action on selected rows does when it is done.
Future<bool> restoreExternals(
  BuildContext context,
  List<(ExternalTransaction, ExternalAccount)> rows,
) async {
  String title = reviewRowsTitle(context, rows);
  List<String> pks = [for ((ExternalTransaction, ExternalAccount) r in rows) r.$1.externalTransactionPk];
  Map<String, ExternalMatchDecision?> before = {
    for (String pk in pks) pk: await database.externalAccountsDao.decisionOf(pk),
  };
  await restoreDeleted(database, pks);
  reviewSnackbar(
    externalCount("external-restored", rows.length),
    description: title,
    icon: externalIcon(Icons.restore_page_outlined, Icons.restore_page_rounded),
    undo: () => runReviewAction(() async {
      for (MapEntry<String, ExternalMatchDecision?> d in before.entries) {
        await restoreDecision(database, d.key, d.value);
      }
    }),
  );
  return true;
}

class DeleteExternalChoice {
  const DeleteExternalChoice({required this.entries});
  // Whether the linked Cashcaval transactions go too.
  final bool entries;
}

// Asks before external transactions are deleted: which ones, what that does to the balances, and whether the
// linked Cashcaval transactions go too.
class DeleteExternalSheet extends StatefulWidget {
  const DeleteExternalSheet({required this.rows, required this.plan, super.key});

  final List<(ExternalTransaction, ExternalAccount)> rows;
  final ExternalDeletePlan plan;

  @override
  State<DeleteExternalSheet> createState() => _DeleteExternalSheetState();
}

class _DeleteExternalSheetState extends State<DeleteExternalSheet> {
  // Never ticked beforehand: the Cashcaval transaction stays unless the user says so.
  bool entries = false;

  ExternalDeletePlan get plan => widget.plan;

  @override
  Widget build(BuildContext context) {
    List<(ExternalTransaction, ExternalAccount)> rows = widget.rows;
    Color green = getColor(context, "incomeAmount");
    Color red = getColor(context, "expenseAmount");
    return PopupFramework(
      title: externalCount("external-delete-title", rows.length),
      subtitle: [
        reviewRowsTitle(context, rows),
        if (rows.length == 1)
          externalDateText(rows.single.$1.eventDate, timeKnown: rows.single.$1.eventTimeKnown),
      ].join(" · "),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (DeletedLineEffect e in plan.effects)
            ExternalFact(
              key: ValueKey("external-delete-effect-" + e.row.key),
              icon: e.matches
                  ? externalIcon(Icons.check_circle_outlined, Icons.check_circle_rounded)
                  : externalIcon(Icons.cancel_outlined, Icons.cancel_rounded),
              color: e.matches ? green : red,
              text: [
                if (plan.effects.length > 1) shadowAccountText(context, e.account),
                "external-delete-balance".tr(args: [balanceDayText(e.row.time)]),
                e.matches
                    ? "external-delete-matches".tr()
                    : "external-delete-off".tr(args: [
                        externalAmountText(context, e.gapAfter, account: e.account, symbol: false),
                      ]),
              ].join(" • "),
            ),
          // No source reports what the user inserted.
          if (!rows.every((r) => typedOnly(r.$1)))
            ExternalFact(
              key: const ValueKey("external-delete-stays"),
              icon: externalIcon(Icons.sync_disabled_outlined, Icons.sync_disabled_rounded),
              color: externalSecondaryText(context),
              text: externalCount("external-delete-stays", rows.length),
            ),
          if (plan.links.isNotEmpty) _entriesChoice(context),
          SizedBox(height: 14),
          ExternalButtonRow(
            children: [
              Button(
                key: const ValueKey("external-delete-cancel"),
                label: "cancel".tr(),
                expandedLayout: true,
                color: Theme.of(context).colorScheme.secondaryContainer,
                textColor: Theme.of(context).colorScheme.onSecondaryContainer,
                onTap: () => popRoute(context),
              ),
              Button(
                key: const ValueKey("external-delete-confirm"),
                label: "delete".tr(),
                expandedLayout: true,
                color: Theme.of(context).colorScheme.errorContainer,
                textColor: Theme.of(context).colorScheme.onErrorContainer,
                onTap: () => popRoute(context, DeleteExternalChoice(entries: entries)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _effectText(PartialDelete p, AllWallets wallets) {
    TransactionWallet? account = wallets.indexedByPk[p.walletPk];
    String money(double amount) => convertToMoney(wallets, amount.abs(),
        currencyKey: p.currency ?? account?.currency, decimals: p.currency != null ? 2 : account?.decimals);
    String name = p.name.trim() == "" ? "receipt".tr() : p.name.trim();
    return p.price == null
        ? "external-delete-part-open".tr(args: [money(p.amount), name])
        : "external-delete-part-price".tr(args: [name, money(p.price!.before), money(p.price!.after)]);
  }

  Widget _entriesChoice(BuildContext context) {
    DeletedLink first = plan.links.first;
    ExternalAccount account = widget.rows.first.$2;
    int others = plan.links.fold(0, (sum, l) => sum + l.others);
    String what = [
      if (plan.links.length == 1) ...[
        first.entry.name,
        externalAmountText(context, first.entry.total, account: account),
        balanceDayText(first.entry.date),
        (first.addedFromRow ? "external-delete-added" : "external-delete-entered").tr(),
      ] else
        "external-delete-entries".tr(args: [plan.links.length.toString()]),
      if (others > 0) externalCount("external-delete-others", others),
    ].join(" • ");
    // What becomes of a purchase that loses one account's part, or a friend's share.
    AllWallets wallets = Provider.of<AllWallets>(context, listen: false);
    List<String> effects = [
      for (DeletedLink link in plan.links)
        if (link.partial case PartialDelete p) _effectText(p, wallets),
    ];
    void toggle() => setState(() => entries = !entries);
    return Tappable(
      key: const ValueKey("external-delete-entries"),
      color: Colors.transparent,
      borderRadius: 12,
      onTap: toggle,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(vertical: 4),
        child: Row(
          children: [
            Checkbox(value: entries, onChanged: (_) => toggle()),
            SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(text: "external-delete-too".tr(), fontSize: 16, maxLines: 3),
                  TextFont(
                    text: what,
                    fontSize: 13,
                    maxLines: 4,
                    textColor: externalSecondaryText(context),
                  ),
                  for (String effect in effects)
                    TextFont(
                      text: effect,
                      fontSize: 13,
                      maxLines: 4,
                      textColor: externalSecondaryText(context),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

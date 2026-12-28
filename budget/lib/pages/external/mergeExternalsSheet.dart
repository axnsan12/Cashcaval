import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalTransactionPage.dart' show externalDateText;
import 'package:budget/pages/external/externalTransactionsPage.dart' show externalTransactionName;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/pairActions.dart' show PairedRow;
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/cancelledPairs.dart' show namesCounterpart;
import 'package:budget/struct/external/manualMerge.dart';
import 'package:budget/struct/external/statementFiles.dart' show lastStatementExtension;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/transactionPicker.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

IconData mergeIcon() => externalIcon(Icons.merge_outlined, Icons.merge_rounded);

// Merges external transactions of one account after asking whose title stays (EA-71). A snackbar says why when they
// can't be one payment, and offers Undo after a merge. Returns whether it merged them.
Future<bool> openMergeExternals(
  BuildContext context,
  List<(ExternalTransaction, ExternalAccount)> rows,
) async {
  List<String> pks = [for ((ExternalTransaction, ExternalAccount) r in rows) r.$1.externalTransactionPk];
  ManualMergePlan? plan = await planManualMerge(database, pks);
  if (plan == null || plan.refusal != null) {
    _sayNotMerged(plan?.refusal);
    return false;
  }
  Map<String, Transaction> transactions = {};
  for (MergeLink link in plan.links) {
    String? pk = link.entry?.ref.transactionPk;
    Transaction? t = pk == null ? null : await database.tryGetTransactionFromPk(pk);
    if (t != null) transactions[link.key] = t;
  }
  Map<String, TransactionCategory> categories = {
    if (transactions.isNotEmpty)
      for (TransactionCategory c in await database.getAllCategories(includeSubCategories: true)) c.categoryPk: c,
  };
  String? statementExtension = await lastStatementExtension(database, plan.account.externalAccountPk);
  if (!context.mounted) return false;
  // Never disposed, because the sheet still builds rows with it while it slides out.
  ValueNotifier<MergeChoice> choice = ValueNotifier(
    MergeChoice(primaryPk: plan.primaryPk, linkPk: plan.links.firstOrNull?.externalTransactionPk),
  );
  dynamic confirmed = await openBottomSheet(
    context,
    MergeExternalsSheet(
      plan: plan,
      choice: choice,
      transactions: transactions,
      categories: categories,
      statementExtension: statementExtension,
    ),
    fullSnap: true,
    footer: (context) => PickerFooter(
      listenable: choice,
      builder: (context) => Button(
        key: const ValueKey("external-merge-confirm"),
        label: "external-merge".tr(),
        expandedLayout: true,
        onTap: () => popRoute(context, true),
      ),
    ),
  );
  if (confirmed != true) return false;
  ManualMerge? merge = await mergeExternals(
    database,
    pks,
    primaryPk: choice.value.primaryPk,
    linkPk: choice.value.linkPk,
  );
  if (merge == null) {
    _sayNotMerged(null);
    return false;
  }
  ExternalTransaction? merged = await database.externalAccountsDao.getTransaction(merge.survivorPk);
  reviewSnackbar(
    "external-merged".tr(args: [pks.length.toString()]),
    description: merged == null ? null : externalTransactionName(merged),
    icon: mergeIcon(),
    undo: () => runReviewAction(() => undoManualMerge(database, merge)),
  );
  return true;
}

void _sayNotMerged(MergeRefusal? refusal) => reviewSnackbar(
      "external-not-merged".tr(),
      description: switch (refusal) {
        MergeRefusal.direction => "review-not-linked-direction".tr(),
        MergeRefusal.currency => "external-not-merged-currency".tr(),
        null => "external-transaction-not-found".tr(),
      },
      icon: externalIcon(Icons.info_outlined, Icons.info_rounded),
    );

// What the user picks in the sheet.
class MergeChoice {
  const MergeChoice({required this.primaryPk, this.linkPk});
  // The external transaction whose title and note stay.
  final String primaryPk;
  // The one that keeps its link. Null when nothing is linked.
  final String? linkPk;
}

// Asks before external transactions are merged: whose title and note stay, and which link when they have several. It
// says when their amounts differ, and when one source reported more than one of them.
class MergeExternalsSheet extends StatelessWidget {
  const MergeExternalsSheet({
    required this.plan,
    required this.choice,
    required this.transactions,
    required this.categories,
    required this.statementExtension,
    super.key,
  });

  final ManualMergePlan plan;
  final ValueNotifier<MergeChoice> choice;
  // The plain transactions among the links, by the key of the link.
  final Map<String, Transaction> transactions;
  final Map<String, TransactionCategory> categories;
  final String? statementExtension;

  ExternalAccount get account => plan.account;

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "external-merge-title".tr(args: [plan.transactions.length.toString()]),
      bottomSafeAreaExtraPadding: false,
      child: ValueListenableBuilder<MergeChoice>(
        valueListenable: choice,
        builder: (context, chosen, _) => _content(context, chosen),
      ),
    );
  }

  Widget _content(BuildContext context, MergeChoice chosen) {
    bool notes = plan.transactions.any((x) => (x.note ?? "").trim().isNotEmpty);
    Color warning = getColor(context, "warningOrange");
    // The Cashcaval entries that lose their bank row.
    int unlinked =
        plan.links.where((l) => l.entry != null && l.externalTransactionPk != chosen.linkPk).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PickerSectionTitle((notes ? "external-merge-title-and-note" : "title").tr()),
        for (ExternalTransaction x in plan.transactions) _titleRow(context, x, chosen),
        if (plan.links.length > 1) ...[
          PickerSectionTitle("external-merge-link".tr()),
          for (MergeLink link in plan.links) _linkRow(context, link, chosen),
        ],
        if (plan.links.length > 1 || plan.merged.sourcesDisagree || plan.repeated.isNotEmpty)
          SizedBox(height: 6),
        if (unlinked > 0)
          ExternalFact(
            key: const ValueKey("external-merge-other-links"),
            icon: externalIcon(Icons.link_off_outlined, Icons.link_off_rounded),
            color: externalSecondaryText(context),
            text: externalCount("external-merge-other-links", unlinked),
          ),
        if (plan.merged.sourcesDisagree)
          ExternalFact(
            key: const ValueKey("external-merge-amounts"),
            icon: externalIcon(Icons.warning_outlined, Icons.warning_rounded),
            color: warning,
            text: "external-merge-amounts".tr(args: [_mergedAmount(context)]),
          ),
        for (RepeatedSource source in plan.repeated)
          ExternalFact(
            key: ValueKey("external-merge-repeated-" + source.kind.name),
            icon: externalIcon(Icons.warning_outlined, Icons.warning_rounded),
            color: warning,
            text: "external-merge-repeated".tr(
              args: [externalSourceKindName(source.kind), source.rows.toString()],
            ),
          ),
      ],
    );
  }

  String _mergedAmount(BuildContext context) => plan.merged.amount != null
      ? externalAmountText(context, plan.merged.amount!, account: account)
      : externalOriginalAmountText(context, plan.merged.originalAmount!, plan.merged.originalCurrency!);

  Widget _titleRow(BuildContext context, ExternalTransaction x, MergeChoice chosen) {
    String pk = x.externalTransactionPk;
    ExternalMatchDecision? decision = plan.decisions[pk];
    return PairedRow(
      key: ValueKey("external-merge-title-" + pk),
      transaction: x,
      account: account,
      statementExtension: statementExtension,
      details: [
        externalDateText(x.eventDate, timeKnown: x.eventTimeKnown),
        if (decision?.kind == ExternalDecisionKind.ignored && !namesCounterpart(decision)) "review-ignored".tr(),
      ],
      note: x.note,
      control: PickerCheck(chosen.primaryPk == pk),
      onTap: () => choice.value = MergeChoice(primaryPk: pk, linkPk: chosen.linkPk),
    );
  }

  Widget _linkRow(BuildContext context, MergeLink link, MergeChoice chosen) {
    PickerCheck control = PickerCheck(chosen.linkPk == link.externalTransactionPk);
    void pick() =>
        choice.value = MergeChoice(primaryPk: chosen.primaryPk, linkPk: link.externalTransactionPk);
    ExternalTransaction? other = link.counterpart;
    if (other != null) {
      return PairedRow(
        key: ValueKey("external-merge-link-" + link.key),
        transaction: other,
        account: account,
        statementExtension: statementExtension,
        details: [externalDateText(other.eventDate, timeKnown: other.eventTimeKnown)],
        control: control,
        onTap: pick,
      );
    }
    Transaction? t = transactions[link.key];
    return ReviewEntryRow(
      key: ValueKey("external-merge-link-" + link.key),
      entry: link.entry!,
      account: account,
      transaction: t,
      category: categories[t?.categoryFk],
      control: control,
      onTap: pick,
    );
  }
}

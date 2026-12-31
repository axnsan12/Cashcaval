import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalTransactionPage.dart' show externalDateText;
import 'package:budget/pages/external/externalTransactionsPage.dart' show externalTransactionName;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/cancelledPairs.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/merge.dart' show dayGap;
import 'package:budget/struct/external/statementFiles.dart' show lastStatementExtension;
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionPicker.dart' show PickerControl, PickerRow;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Linking a payment and the refund that cancels it out (docs/features/cancelled-pairs.md): what Link Both
// does, the picker of the other half (CP-06), and how a page shows it (CP-04).

IconData pairIcon() => externalIcon(Icons.swap_vert_outlined, Icons.swap_vert_rounded);

// Links a payment and its refund to each other, and shows the snackbar with Undo. Asks first when that
// deletes the transaction that Cashcaval made from the payment. Returns whether it linked them.
Future<bool> reviewLinkPair(
  BuildContext context,
  ExternalTransaction payment,
  ExternalTransaction refund,
  ExternalAccount account,
) async {
  Transaction? added = await removedByPair(database, payment.externalTransactionPk);
  if (added != null) {
    if (!context.mounted) return false;
    DeletePopupAction? action = await openDeletePopup(
      context,
      title: "delete-transaction-question".tr(),
      subtitle: [
        added.name.trim().isEmpty ? externalTransactionName(payment) : added.name.trim(),
        externalAmountText(context, added.amount, account: account),
      ].join(" · "),
    );
    if (action != DeletePopupAction.Delete) return false;
  }
  LinkedPair? pair = await linkPair(
    database,
    payment.externalTransactionPk,
    refund.externalTransactionPk,
  );
  if (pair == null) {
    reviewSnackbar(
      "review-not-linked".tr(),
      icon: externalIcon(Icons.link_off_outlined, Icons.link_off_rounded),
    );
    return false;
  }
  reviewSnackbar(
    "review-linked".tr(),
    description: (pair.removedTransaction ? "review-pair-linked-removed" : "review-pair-linked").tr(),
    icon: pairIcon(),
    undo: () => runReviewAction(() => undoLinkedPair(database, pair)),
  );
  return true;
}

// Lets the user pick the other half of a bank row: "Link to Its Refund…" on a payment, "Link to Its
// Payment…" on money that came in. Returns whether it linked the two.
Future<bool> reviewPickPair(
  BuildContext context,
  ExternalTransaction x,
  ExternalAccount account,
) async {
  List<PairCandidate> candidates = await pairCandidates(database, account, x);
  String? statementExtension = await lastStatementExtension(database, account.externalAccountPk);
  if (!context.mounted) return false;
  dynamic picked = await openBottomSheet(
    context,
    _PairPickerSheet(
      x: x,
      account: account,
      candidates: candidates,
      statementExtension: statementExtension,
    ),
    fullSnap: true,
  );
  if (picked is! ExternalTransaction || !context.mounted) return false;
  bool payment = x.amount! < 0;
  return reviewLinkPair(context, payment ? x : picked, payment ? picked : x, account);
}

// "Same day", "1 day later", "12 days later": when the refund came.
String pairGapText(ExternalTransaction payment, ExternalTransaction refund) {
  int days = dayGap(payment.eventDate, refund.eventDate);
  return days == 0 ? "review-reason-same-day".tr().capitalizeFirst : externalCount("review-pair-days-later", days);
}

class _PairPickerSheet extends StatelessWidget {
  const _PairPickerSheet({
    required this.x,
    required this.account,
    required this.candidates,
    required this.statementExtension,
  });

  final ExternalTransaction x;
  final ExternalAccount account;
  final List<PairCandidate> candidates;
  final String? statementExtension;

  @override
  Widget build(BuildContext context) {
    bool payment = x.amount! < 0;
    return PopupFramework(
      title: (payment ? "review-pair-refund-title" : "review-pair-payment-title").tr(),
      subtitle: [
        reviewRowTitle(context, x, account),
        "review-pair-subtitle".tr(
          namedArgs: {
            "account": shadowAccountName(context, account),
            "amount": externalAmountText(context, -x.amount!, account: account),
            "days": pairPickerDays.toString(),
          },
        ),
      ].join("\n"),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (candidates.isEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(vertical: 16),
              child: TextFont(
                key: const ValueKey("review-pair-none"),
                text: (payment ? "review-pair-no-refund" : "review-pair-no-payment").tr(),
                fontSize: 14,
                maxLines: 4,
                textAlign: TextAlign.center,
                textColor: getColor(context, "textLight"),
              ),
            ),
          for (PairCandidate candidate in candidates)
            PairedRow(
              key: ValueKey("review-pair-" + candidate.transaction.externalTransactionPk),
              transaction: candidate.transaction,
              account: account,
              statementExtension: statementExtension,
              details: [
                externalDateText(candidate.transaction.eventDate),
                payment
                    ? pairGapText(x, candidate.transaction)
                    : pairGapText(candidate.transaction, x),
                if (candidate.entry != null) "review-pair-in-cashcaval".tr(),
              ],
              onTap: () => popRoute(context, candidate.transaction),
            ),
          SizedBox(height: 10),
        ],
      ),
    );
  }
}

// One half of a pair, or a bank row to pick from: its name, badges and `details` on the left, its amount on the right.
class PairedRow extends StatelessWidget {
  const PairedRow({
    required this.transaction,
    required this.account,
    required this.statementExtension,
    required this.details,
    required this.onTap,
    this.note,
    this.control,
    super.key,
  });

  final ExternalTransaction transaction;
  final ExternalAccount account;
  final String? statementExtension;
  final List<String> details;
  final VoidCallback onTap;
  // The note, in a list where it matters.
  final String? note;
  // Shows whether the row is chosen, in a list to choose from. The row then has the room and the tint of a PickerRow.
  final PickerControl? control;

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    bool chosen = control?.checked ?? false;
    Color faint = chosen ? colors.onSecondaryContainer.withValues(alpha: 0.7) : getColor(context, "textLight");
    return Tappable(
      color: chosen ? colors.secondaryContainer : Colors.transparent,
      borderRadius: 12,
      onTap: onTap,
      child: Padding(
        padding: control == null
            ? const EdgeInsetsDirectional.symmetric(vertical: 4)
            : const EdgeInsetsDirectional.only(start: PickerRow.startPadding, end: 4, top: 6, bottom: 6),
        child: Row(
          children: [
            Expanded(child: content(context, faint)),
            if (control != null) SizedBox(width: PickerRow.controlWidth, child: Center(child: control)),
          ],
        ),
      ),
    );
  }

  Widget content(BuildContext context, Color faint) => ExternalAmountRow(
        crossAxisAlignment: control == null ? CrossAxisAlignment.start : CrossAxisAlignment.center,
        leading: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextFont(text: externalTransactionName(transaction), fontSize: 15, maxLines: 2),
            if ((note ?? "").trim().isNotEmpty)
              TextFont(text: note!.trim(), fontSize: 12, maxLines: 2, textColor: faint),
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 2),
              child: Wrap(
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (ExternalSourceKind kind in externalSourceKindsOf(transaction.sourceKinds))
                    ExternalSourceBadge(kind: kind, statementExtension: statementExtension),
                  TextFont(text: details.join(" · "), fontSize: 12, maxLines: 2, textColor: faint),
                ],
              ),
            ),
          ],
        ),
        trailing: TextFont(
          text: externalRowAmountText(context, transaction, account: account),
          fontSize: 15,
          fontWeight: FontWeight.bold,
          textAlign: TextAlign.end,
          maxLines: 2,
          textColor: externalRowAmountColor(context, transaction),
        ),
      );
}

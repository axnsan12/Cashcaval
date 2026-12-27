import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/selectedTransactionsAppBar.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/connectorLine.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTypeButton.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

/// Marks a row's category icon with the transaction's type icon, or with its
/// loan's icon, in a small circle. Rows that expand on tap show it instead of
/// the action button.
class TransactionEntryTypeBadge extends StatelessWidget {
  const TransactionEntryTypeBadge({
    required this.transaction,
    required this.iconColor,
    super.key,
  });
  final Transaction transaction;
  final Color iconColor;

  @override
  Widget build(BuildContext context) {
    if (transaction.type == null && transaction.objectiveLoanFk == null)
      return SizedBox.shrink();
    bool dealtWith =
        transaction.type != null && isTransactionActionDealtWith(transaction);
    Color background = Theme.of(context).colorScheme.background;
    return Container(
      padding: const EdgeInsetsDirectional.all(3),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: dealtWith
            ? iconColor
            : Theme.of(context).colorScheme.secondaryContainer,
        border: Border.all(color: background, width: 1.5),
      ),
      child: Icon(
        transaction.type != null
            ? getTransactionTypeIcon(transaction.type)
            : getTransactionLoanIcon(transaction),
        size: 12,
        color: dealtWith ? background : iconColor,
      ),
    );
  }
}

/// Runs a row's type action from its expanded actions. It shows the type icon
/// and the action's name, such as "Pay?", in a rounded button.
class TransactionEntryActionPill extends StatelessWidget {
  const TransactionEntryActionPill({
    required this.label,
    required this.iconData,
    required this.dealtWith,
    required this.iconColor,
    required this.onTap,
    this.repeatsLeft,
    super.key,
  });
  final String label;
  final IconData iconData;
  final bool dealtWith;
  final Color iconColor;
  final VoidCallback onTap;
  // Counts the occurrences left of a repeating transaction with an end.
  final int? repeatsLeft;

  @override
  Widget build(BuildContext context) {
    Color foreground = dealtWith
        ? Theme.of(context).colorScheme.background
        : iconColor;
    return Tappable(
      color: dealtWith
          ? iconColor.withValues(alpha: 0.7)
          : Theme.of(context).colorScheme.secondaryContainer
                .withValues(alpha: 0.6),
      borderRadius: 12,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: 12,
          vertical: 8,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(iconData, size: 20, color: foreground),
            SizedBox(width: 6),
            Flexible(
              child: TextFont(
                text: label,
                fontSize: 14,
                textColor: foreground,
                maxLines: 1,
              ),
            ),
            if (repeatsLeft != null)
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 6),
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(100),
                    color: Theme.of(context).colorScheme.secondary,
                  ),
                  padding: const EdgeInsetsDirectional.symmetric(
                    vertical: 2,
                    horizontal: 6,
                  ),
                  child: TextFont(
                    text: "×" + repeatsLeft.toString(),
                    fontSize: 10,
                    textColor: Theme.of(context).colorScheme.onSecondary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Shows one of the buttons on the right of an expanded row: an icon in a
/// rounded square, named by its tooltip.
class TransactionEntryExpandedButton extends StatelessWidget {
  const TransactionEntryExpandedButton({
    required this.label,
    required this.iconData,
    required this.iconColor,
    required this.onTap,
    this.onLongPress,
    super.key,
  });
  final String label;
  final IconData iconData;
  final Color iconColor;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 6),
      child: Tooltip(
        message: label,
        // A button with its own long-press shows the tooltip on hover only.
        triggerMode: onLongPress == null ? null : TooltipTriggerMode.manual,
        child: Tappable(
          color: Theme.of(context).colorScheme.secondaryContainer
              .withValues(alpha: 0.6),
          borderRadius: 12,
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsetsDirectional.all(8),
            child: Icon(iconData, size: 21, color: iconColor),
          ),
        ),
      ),
    );
  }
}

/// Shows the actions of an expanded row: the type action on the left, then
/// Duplicate, Delete and Edit on the right. Rows without a type or a loan show
/// only the three buttons.
///
/// A grouped transfer leg passes its [transferPartner]. Duplicate and Delete
/// then act on both legs, so the list never holds half a transfer.
class TransactionEntryExpandedActions extends StatelessWidget {
  const TransactionEntryExpandedActions({
    required this.transaction,
    required this.listID,
    required this.iconColor,
    required this.allowOpenIntoObjectiveLoanPage,
    required this.onEdit,
    this.transferPartner,
    super.key,
  });
  final Transaction transaction;
  final String? listID;
  final Color iconColor;
  final bool allowOpenIntoObjectiveLoanPage;
  final VoidCallback onEdit;
  final Transaction? transferPartner;

  List<String> get transactionPks => [
    transaction.transactionPk,
    if (transferPartner != null) transferPartner!.transactionPk,
  ];

  /// Copies the row's transactions like the selection menu's Duplicate, then
  /// collapses the row. With [duplicateForNow] the copies are dated now.
  Future<void> duplicate(
    BuildContext context, {
    required bool duplicateForNow,
  }) async {
    await duplicateTransactionsWithSnackbar(
      context,
      transactionPks,
      duplicateForNow: duplicateForNow,
    );
    collapseExpandedTransaction(listID);
  }

  /// Asks for confirmation like the selection bar's Delete, then deletes the
  /// row's transactions and drops them from the list's selection.
  Future<void> delete(BuildContext context) async {
    List<String> pks = transactionPks;
    dynamic result = await deleteTransactionsPopup(
      context,
      transactionPks: pks,
      routesToPopAfterDelete: RoutesToPopAfterDelete.None,
    );
    if (result != DeletePopupAction.Delete) return;
    collapseExpandedTransaction(listID);
    String key = listID ?? "0";
    List<String> selected = globalSelectedID.value[key] ?? [];
    if (selected.any(pks.contains))
      setSelectedTransactions(
        key,
        selected.where((pk) => pks.contains(pk) == false).toList(),
      );
  }

  @override
  Widget build(BuildContext context) {
    List<Widget> typeActions = [
      if (transaction.type != null)
        TransactionEntryActionPill(
          label: getTransactionActionNameFromType(transaction),
          iconData: getTransactionTypeIcon(transaction.type),
          dealtWith: isTransactionActionDealtWith(transaction),
          iconColor: iconColor,
          repeatsLeft: transactionRepeatsLeft(transaction),
          onTap: () => openTransactionActionFromType(context, transaction),
        ),
      if (transaction.objectiveLoanFk != null)
        TransactionEntryActionPill(
          label: "loan".tr(),
          iconData: getTransactionLoanIcon(transaction),
          dealtWith: false,
          iconColor: iconColor,
          onTap: () => openTransactionLoanAction(
            context,
            transaction,
            allowOpenIntoObjectiveLoanPage: allowOpenIntoObjectiveLoanPage,
          ),
        ),
    ];
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 6, bottom: 2),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                for (Widget typeAction in typeActions)
                  Flexible(
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(end: 6),
                      child: RowLineMark(child: typeAction),
                    ),
                  ),
              ],
            ),
          ),
          TransactionEntryExpandedButton(
            label: "duplicate".tr(),
            iconData: appStateSettings["outlinedIcons"]
                ? Icons.file_copy_outlined
                : Icons.file_copy_rounded,
            iconColor: iconColor,
            onTap: () => duplicate(context, duplicateForNow: false),
            onLongPress: () => duplicate(context, duplicateForNow: true),
          ),
          TransactionEntryExpandedButton(
            label: "delete".tr(),
            iconData: appStateSettings["outlinedIcons"]
                ? Icons.delete_outlined
                : Icons.delete_rounded,
            iconColor: iconColor,
            onTap: () => delete(context),
          ),
          TransactionEntryExpandedButton(
            label: "edit".tr(),
            iconData: appStateSettings["outlinedIcons"]
                ? Icons.edit_outlined
                : Icons.edit_rounded,
            iconColor: iconColor,
            onTap: onEdit,
          ),
        ],
      ),
    );
  }
}

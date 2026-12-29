import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/objectivePage.dart';
import 'package:budget/pages/objectivesListPage.dart';
import 'package:budget/struct/bulkEdit.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/transactionLabel.dart';
import 'package:easy_localization/src/public_ext.dart';
import 'package:flutter/material.dart';

class TransactionEntryActionButton extends StatelessWidget {
  const TransactionEntryActionButton({
    required this.transaction,
    required this.iconColor,
    required this.allowOpenIntoObjectiveLoanPage,
    this.containerColor,
    required this.padding,
    this.compact = false,
    super.key,
  });
  // Draws the circle at the size a transfer leg uses.
  final bool compact;
  final Transaction transaction;
  final Color iconColor;
  final Color? containerColor;
  final bool allowOpenIntoObjectiveLoanPage;
  final EdgeInsetsDirectional padding;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        if (transaction.type != null)
          ActionButton(
            padding: padding,
            compact: compact,
            dealtWith: isTransactionActionDealtWith(transaction),
            message: getTransactionActionNameFromType(transaction),
            onTap: () => openTransactionActionFromType(context, transaction),
            containerColor: containerColor,
            iconColor: iconColor,
            iconData: getTransactionTypeIcon(transaction.type),
          ),
        if (transaction.objectiveLoanFk != null)
          ActionButton(
            padding: padding,
            compact: compact,
            dealtWith: false,
            message: "loan".tr(),
            onTap: () => openTransactionLoanAction(
              context,
              transaction,
              allowOpenIntoObjectiveLoanPage: allowOpenIntoObjectiveLoanPage,
            ),
            containerColor: containerColor,
            iconColor: iconColor,
            iconData: getTransactionLoanIcon(transaction),
          ),
      ],
    );
  }
}

/// Marks the action button of a repeating transaction with the number of occurrences that remain.
class RepeatsLeftBadge extends StatelessWidget {
  const RepeatsLeftBadge({
    required this.transaction,
    required this.padding,
    required this.child,
    super.key,
  });
  final Transaction transaction;
  // The padding of the button.
  final EdgeInsetsDirectional padding;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    int? numberRepeats = transactionRepeatsLeft(transaction);
    return Stack(
      clipBehavior: Clip.none,
      alignment: AlignmentDirectional.bottomStart,
      children: [
        child,
        if (numberRepeats != null)
          PositionedDirectional(
            bottom: -2,
            start: -2,
            child: IgnorePointer(
              child: Container(
                transform: Matrix4.translationValues(
                    (padding.start - padding.end) / 2, 0, 0),
                decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(100),
                    color: Theme.of(context).colorScheme.secondary),
                padding: EdgeInsetsDirectional.symmetric(
                    vertical: 2, horizontal: 4),
                child: TextFont(
                  textColor: Theme.of(context).colorScheme.onSecondary,
                  text: " ×" + numberRepeats.toString() + " ",
                  fontSize: 10,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Returns the icon of the loan a transaction belongs to: lent for an expense,
/// borrowed for income.
IconData getTransactionLoanIcon(Transaction transaction) {
  return getTransactionTypeIcon(
    transaction.income
        ? TransactionSpecialType.debt
        : TransactionSpecialType.credit,
  );
}

/// Runs the action of a transaction that belongs to a loan. With
/// [allowOpenIntoObjectiveLoanPage] it opens the loan's page. Otherwise a
/// difference-only loan gets the opposite transaction dated now, and any other
/// loan opens the add page for a new transaction in it.
Future<void> openTransactionLoanAction(
  BuildContext context,
  Transaction transaction, {
  required bool allowOpenIntoObjectiveLoanPage,
}) async {
  if (allowOpenIntoObjectiveLoanPage) {
    pushRoute(
        context, ObjectivePage(objectivePk: transaction.objectiveLoanFk!));
    return;
  }
  Objective loanObjective =
      await database.getObjectiveInstance(transaction.objectiveLoanFk!);
  if (getIsDifferenceOnlyLoan(loanObjective)) {
    database.createOrUpdateTransaction(
      withIncome(transaction, !transaction.income)
          .copyWith(dateCreated: DateTime.now()),
      insert: true,
    );
    String transactionLabel = await getTransactionLabel(transaction);
    openSnackbar(
      SnackbarMessage(
        title: "paid".tr(),
        description: transactionLabel,
        icon: appStateSettings["outlinedIcons"]
            ? Icons.check_circle_outlined
            : Icons.check_circle_rounded,
        timeout: Duration(milliseconds: 2500),
      ),
    );
  } else {
    pushRoute(
      context,
      AddTransactionPage(
        routesToPopAfterDelete: RoutesToPopAfterDelete.None,
        selectedObjective: loanObjective,
        selectedIncome: loanObjective.income,
      ),
    );
  }
}

/// Returns how many occurrences of a repeating transaction remain before its
/// end date, or null when it has no end or has already created the next one.
int? transactionRepeatsLeft(Transaction transaction) {
  if (transaction.createdAnotherFutureTransaction == true) return null;
  return countTransactionOccurrences(
    type: transaction.type,
    reoccurrence: transaction.reoccurrence,
    periodLength: transaction.periodLength,
    dateCreated: transaction.dateCreated,
    endDate: transaction.endDate,
    repeatDay: transaction.repeatDay,
  );
}

class ActionButton extends StatelessWidget {
  const ActionButton({
    required this.dealtWith,
    required this.message,
    required this.onTap,
    required this.containerColor,
    required this.iconColor,
    required this.iconData,
    required this.padding,
    this.compact = false,
    super.key,
  });
  final bool compact;
  final bool dealtWith;
  final String message;
  final VoidCallback onTap;
  final Color? containerColor;
  final Color iconColor;
  final IconData iconData;
  final EdgeInsetsDirectional padding;

  @override
  Widget build(BuildContext context) {
    // One stop for a screen reader. The tooltip and the two layers that take a tap would each be one.
    return Semantics(
      container: true,
      button: true,
      label: message,
      onTap: onTap,
      excludeSemantics: true,
      child: Tooltip(
        message: message,
        child: GestureDetector(
          onTap: onTap,
          child: Padding(
            padding: padding,
            child: Transform.scale(
              scale: dealtWith ? 0.92 : 1,
              child: Tappable(
                color: !dealtWith
                    ? Theme.of(context)
                        .colorScheme
                        .secondaryContainer
                        .withOpacity(0.6)
                    : iconColor.withOpacity(0.7),
                onTap: onTap,
                borderRadius: 100,
                child: Padding(
                  padding: EdgeInsetsDirectional.all(compact ? 4.5 : 6),
                  child: Icon(
                    iconData,
                    color: dealtWith
                        ? (containerColor == null
                            ? Theme.of(context).colorScheme.background
                            : containerColor)
                        : iconColor.withOpacity(0.8),
                    size: compact ? 19 : 23,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future openTransactionActionFromType(
  BuildContext context,
  Transaction transaction, {
  Future<bool> Function()? runBefore,
}) {
  if (transaction.paid == false &&
      (transaction.type == TransactionSpecialType.credit ||
          transaction.type == TransactionSpecialType.debt)) {
    return openUnpayDebtCreditPopup(context, transaction, runBefore: runBefore);
  } else if (transaction.paid == true &&
      (transaction.type == TransactionSpecialType.credit ||
          transaction.type == TransactionSpecialType.debt)) {
    return openPayDebtCreditPopup(context, transaction, runBefore: runBefore);
  } else if (transaction.paid == true) {
    return openUnpayPopup(context, transaction, runBefore: runBefore);
  } else if (transaction.skipPaid == true) {
    return openRemoveSkipPopup(context, transaction, runBefore: runBefore);
  } else {
    return openPayPopup(context, transaction, runBefore: runBefore);
  }
}

bool isTransactionActionDealtWith(Transaction transaction) {
  return transaction.type == TransactionSpecialType.credit
      ? transaction.paid
          ? false
          : true
      : transaction.type == TransactionSpecialType.debt
          ? transaction.paid
              ? false
              : true
          : transaction.income
              ? (transaction.paid
                  ? true
                  : transaction.skipPaid
                      ? true
                      : false)
              : (transaction.paid
                  ? true
                  : transaction.skipPaid
                      ? true
                      : false);
}

String getTransactionActionNameFromType(Transaction transaction) {
  return transaction.type == TransactionSpecialType.credit
      ? transaction.paid
          ? "collect".tr() + "?"
          : "collected".tr()
      : transaction.type == TransactionSpecialType.debt
          ? transaction.paid
              ? "settle".tr() + "?"
              : "settled".tr()
          : transaction.income
              ? (transaction.paid
                  ? "deposited".tr()
                  : transaction.skipPaid
                      ? "skipped".tr()
                      : "deposit".tr() + "?")
              : (transaction.paid
                  ? "paid".tr()
                  : transaction.skipPaid
                      ? "skipped".tr()
                      : "pay".tr() + "?");
}

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/balanceTransfer.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/repeatDay.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/struct/initializeNotifications.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/selectedTransactionsAppBar.dart';
import 'package:budget/widgets/transactionEntry/transactionLabel.dart';
import 'package:drift/drift.dart' hide Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:provider/provider.dart';

/// What follows an occurrence of a series that was paid or skipped.
class _NextOccurrence {
  const _NextOccurrence(this.message, {required this.created});

  /// Tells the user the date of the next occurrence, or why there is none.
  final SnackbarMessage message;

  /// Whether the series goes on. It ends with its end date or its goal.
  final bool created;
}

/// Adds the occurrence that follows [transaction] and shows a snackbar about it.
Future createNewSubscriptionTransaction(
    BuildContext context, Transaction transaction,
    {String? closelyRelatedPairedTransactionFk}) async {
  _NextOccurrence? next = await _addNextOccurrence(context, transaction,
      closelyRelatedPairedTransactionFk: closelyRelatedPairedTransactionFk);
  if (next != null) openSnackbar(next.message);
}

/// Adds the occurrence that follows [transaction], unless the series ends with it. Returns null when
/// the transaction doesn't repeat or its next occurrence exists already.
Future<_NextOccurrence?> _addNextOccurrence(
    BuildContext context, Transaction transaction,
    {String? closelyRelatedPairedTransactionFk}) async {
  if (transaction.createdAnotherFutureTransaction != false) return null;
  if (transaction.type != TransactionSpecialType.subscription &&
      transaction.type != TransactionSpecialType.repetitive) return null;

  DateTime newDate = nextRepeatDate(transaction.dateCreated,
      transaction.reoccurrence, transaction.periodLength ?? 0,
      repeatDay: transaction.repeatDay);

  // After end date
  if (isAfterRepeatEnd(newDate, transaction.endDate)) {
    String transactionName = await getTransactionLabel(transaction);
    return _NextOccurrence(
      SnackbarMessage(
        title: "end-date-reached".tr(),
        description: "for".tr().capitalizeFirst + " " + transactionName,
        icon: appStateSettings["outlinedIcons"]
            ? Icons.event_available_outlined
            : Icons.event_available_rounded,
      ),
      created: false,
    );
  }

  //Goal reached. A goal that is gone doesn't end the series.
  Objective? objective =
      transaction.objectiveFk == null || transaction.endDate != null
          ? null
          : await database.getObjectiveInstanceOrNull(transaction.objectiveFk!);
  if (objective != null) {
    double? totalSpentOfObjective = await database.getTotalTowardsObjective(
        Provider.of<AllWallets>(context, listen: false),
        transaction.objectiveFk!,
        objective.type);

    bool willBeOverObjective = (totalSpentOfObjective ?? 0) >=
        (objective.amount * (objective.income ? 1 : -1));

    if (objective.income == false) willBeOverObjective = !willBeOverObjective;

    if ((totalSpentOfObjective ?? 0) ==
        (objective.amount * (objective.income ? 1 : -1)))
      willBeOverObjective = true;

    if (willBeOverObjective) {
      return _NextOccurrence(
        SnackbarMessage(
          title: "goal-reached".tr(),
          description: "for".tr().capitalizeFirst + " " + objective.name,
          icon: appStateSettings["outlinedIcons"]
              ? Icons.event_available_outlined
              : Icons.event_available_rounded,
        ),
        created: false,
      );
    }
  }

  Transaction newTransaction = transaction.copyWith(
    paid: false,
    transactionPk: updatePredictableKey(transaction.transactionPk),
    dateCreated: newDate,
    createdAnotherFutureTransaction: Value(false),
    repeatDay: Value(repeatDayToStore(
      type: transaction.type,
      reoccurrence: transaction.reoccurrence,
      date: newDate,
      repeatDay: repeatDayOn(transaction.dateCreated, transaction.repeatDay),
    )),
    pairedTransactionFk: closelyRelatedPairedTransactionFk != null
        ? Value(updatePredictableKey(closelyRelatedPairedTransactionFk))
        : Value(null),
  );
  await database.createOrUpdateTransaction(insert: false, newTransaction);
  // The next instance keeps the tags and the people of the instance it copies.
  await database.copyTransactionLabels(
      {transaction.transactionPk: newTransaction.transactionPk});
  String transactionName = await getTransactionLabel(transaction);
  return _NextOccurrence(
    SnackbarMessage(
      title: (transaction.income ? "deposited".tr() : "paid".tr()) +
          ": " +
          transactionName,
      description: "created-new-for".tr() +
          " " +
          getWordedDateShort(newDate, lowerCaseTodayTomorrow: true),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.event_repeat_outlined
          : Icons.event_repeat_rounded,
      onTap: () {
        pushRoute(
          context,
          AddTransactionPage(
            transaction: newTransaction,
            routesToPopAfterDelete: RoutesToPopAfterDelete.One,
          ),
        );
      },
    ),
    created: true,
  );
}

int? countTransactionOccurrences({
  required TransactionSpecialType? type,
  required BudgetReoccurence? reoccurrence,
  required int? periodLength,
  required DateTime dateCreated,
  required DateTime? endDate,
  int? repeatDay,
}) {
  if (type != TransactionSpecialType.subscription &&
      type != TransactionSpecialType.repetitive) {
    return null;
  }
  if (endDate == null ||
      reoccurrence == null ||
      reoccurrence == BudgetReoccurence.custom ||
      periodLength == null) return null;

  DateTime currentDate = dateCreated;
  int occurrenceCount = 0;
  while (!isAfterRepeatEnd(currentDate, endDate)) {
    occurrenceCount++;
    if (occurrenceCount > 999) return null;
    currentDate = nextRepeatDate(currentDate, reoccurrence, periodLength,
        repeatDay: repeatDayOn(dateCreated, repeatDay));
  }
  return occurrenceCount;
}

/// Returns the occurrence after [from] for a series that repeats every
/// [periodLength] units of [reoccurrence]. A monthly or yearly series falls on
/// [repeatDay], a day or a stored `repeat_day`, and a shorter month
/// uses its last day: Jan 31 plus one month gives Feb 28. A caller that walks
/// the series passes the same [repeatDay] each time, so Mar 31 comes next.
DateTime nextRepeatDate(
    DateTime from, BudgetReoccurence? reoccurrence, int periodLength,
    {int? repeatDay}) {
  if (usesRepeatDay(reoccurrence)) {
    if (periodLength == 0) return from;
    int months =
        reoccurrence == BudgetReoccurence.yearly ? periodLength * 12 : periodLength;
    return repeatDateInMonth(
        from.year, from.month + months, repeatDayOn(from, repeatDay), from);
  }
  int dayOffset = 0;
  if (reoccurrence == BudgetReoccurence.weekly) {
    dayOffset = periodLength * 7;
  } else if (reoccurrence == BudgetReoccurence.daily) {
    dayOffset = periodLength;
  }
  return DateTime(
    from.year,
    from.month,
    from.day + dayOffset,
    from.hour,
    from.minute,
    from.second,
    from.millisecond,
  );
}

/// Returns whether [date] falls on a later day than [endDate]. An occurrence on
/// the end day itself still belongs to the series. Without an end date nothing
/// is after it.
bool isAfterRepeatEnd(DateTime date, DateTime? endDate) {
  if (endDate == null) return false;
  return DateTime(date.year, date.month, date.day)
      .isAfter(DateTime(endDate.year, endDate.month, endDate.day));
}

/// Returns the day of the [count]-th occurrence of a series, where occurrence 1
/// is [dateCreated] itself. Returns null for a custom recurrence or a count
/// below 1.
DateTime? repeatEndForCount({
  required DateTime dateCreated,
  required BudgetReoccurence? reoccurrence,
  required int periodLength,
  required int count,
  int? repeatDay,
}) {
  if (count < 1 ||
      reoccurrence == null ||
      reoccurrence == BudgetReoccurence.custom) return null;
  DateTime date = dateCreated;
  for (int i = 1; i < count; i++) {
    date = nextRepeatDate(date, reoccurrence, periodLength,
        repeatDay: repeatDayOn(dateCreated, repeatDay));
  }
  return DateTime(date.year, date.month, date.day);
}

// We create a predictable key when a new repeat transaction is made
// So that when we sync, if the sync client syncs later but it was already automatically marked as paid
// It won't create a new entry (with a random key), it will just replace the entry that we predictably created
// with this key algorithm
// t.l.d.r: it prevents transactions from being duplicated with syncing and auto payments
String updatePredictableKey(String originalKey) {
  if (originalKey.contains("::predict::")) {
    try {
      List<String> parts = originalKey.split("::predict::");
      int currentNumber = int.parse(parts[1]);
      int newNumber = currentNumber + 1;

      return "${parts[0]}::predict::$newNumber";
    } catch (e) {
      print("Error creating predictable key! " + e.toString());
      return uuid.v4();
    }
  } else {
    return "$originalKey::predict::1";
  }
}

/// Returns the lines the pay popup adds under its question for a series with
/// an end: how many payments remain and until when, and a final-payment line
/// when [numberRepeats] is 1. Returns an empty string for an open series.
String repeatsLeftDescription({
  required int? numberRepeats,
  required DateTime? endDate,
  required bool income,
}) {
  if (numberRepeats == null) return "";
  DateTime end = endDate ?? DateTime.now();
  String label = "\n× " +
      numberRepeats.toString() +
      " " +
      "remain".tr() +
      " " +
      "until".tr() +
      " " +
      getWordedDateShort(end, includeYear: end.year != DateTime.now().year);
  if (numberRepeats == 1)
    label += "\n" + (income ? "final-deposit".tr() : "final-payment".tr());
  return label;
}

Future openPayPopup(
  BuildContext context,
  Transaction transaction, {
  Function? runBefore,
}) async {
  String transactionName = await getTransactionLabel(transaction);
  int? numberRepeats = transaction.createdAnotherFutureTransaction == true
      ? null
      : countTransactionOccurrences(
          type: transaction.type,
          reoccurrence: transaction.reoccurrence,
          periodLength: transaction.periodLength,
          dateCreated: transaction.dateCreated,
          endDate: transaction.endDate,
          repeatDay: transaction.repeatDay,
        );
  String repeatsLeftLabel = repeatsLeftDescription(
    numberRepeats: numberRepeats,
    endDate: transaction.endDate,
    income: transaction.income,
  );
  return await openPopup(
    context,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.check_circle_outlined
        : Icons.check_circle_rounded,
    title: (transaction.income ? "deposit".tr() : "pay".tr()) + "?",
    subtitle: transactionName,
    description: (transaction.income
            ? "deposit-description".tr()
            : "pay-description".tr()) +
        repeatsLeftLabel,
    onCancelLabel: "cancel".tr().tr(),
    onCancel: () {
      popRoute(context, false);
    },
    onExtraLabel: "skip".tr(),
    onExtra: () async {
      if (runBefore != null) await runBefore();
      popRoute(context);
      await markAsSkipped(
        transaction: transaction,
      );
    },
    onSubmitLabel: transaction.income ? "deposit".tr() : "pay".tr(),
    onSubmit: () async {
      if (runBefore != null) await runBefore();
      popRoute(context);
      double? paidAmount;
      int confirmSetting = int.tryParse(
              appStateSettings["confirmUpcomingAmount"].toString()) ??
          1;
      if (shouldConfirmPaidAmount(confirmSetting, transaction.amount)) {
        dynamic enteredAmount = await openBottomSheet(
          context,
          fullSnap: true,
          PopupFramework(
            title: "enter-amount".tr(),
            subtitle: transactionName,
            underTitleSpace: false,
            child: SelectAmount(
              setSelectedAmount: (_, __) {},
              amountPassed: transaction.amount == 0
                  ? ""
                  : transaction.amount.abs().toString(),
              nextLabel: transaction.income ? "deposit".tr() : "pay".tr(),
              popWithAmount: true,
              allowZero: true,
              walletPkForCurrency: transaction.walletFk,
            ),
          ),
        );
        // Closing the amount sheet cancels the payment.
        if (enteredAmount is! num) return;
        paidAmount = enteredAmount.abs().toDouble() *
            (transaction.income ? 1 : -1);
      }
      await markAsPaid(
        transaction: transaction,
        paidAmount: paidAmount,
      );
    },
  );
}

/// Returns whether paying a scheduled transaction by hand asks for the amount
/// first. [setting] holds `confirmUpcomingAmount`: 0 never asks, 1 asks when
/// the amount is 0, and 2 always asks.
bool shouldConfirmPaidAmount(int setting, double amount) {
  if (setting >= 2) return true;
  if (setting == 1) return amount == 0;
  return false;
}

/// Returns the amount for the other leg of a transfer when one leg is paid
/// with [paidAmount] instead of its [scheduledAmount]. The other leg keeps the
/// pair's exchange rate. A leg scheduled at zero gives no rate, so the other
/// leg gets the opposite of the paid amount at [currentRate], the units of its
/// currency that one unit of the paid leg's currency buys.
double pairedLegPaidAmount({
  required double scheduledAmount,
  required double pairedScheduledAmount,
  required double paidAmount,
  double currentRate = 1,
}) {
  if (scheduledAmount == 0 || pairedScheduledAmount == 0)
    return -paidAmount * currentRate;
  return pairedScheduledAmount * (paidAmount / scheduledAmount);
}

/// Marks a scheduled transaction as paid, together with the other leg of a transfer.
Future markAsPaid({
  required Transaction transaction,
  // The amount actually paid, signed like the transaction. Null keeps the
  // scheduled amount. The next instance always keeps the scheduled amount.
  double? paidAmount,
}) {
  return _finishOccurrence(transaction, (leg, otherLegOf) {
    double? amount = paidAmount;
    if (amount != null && otherLegOf != null) {
      amount = pairedLegPaidAmount(
        scheduledAmount: otherLegOf.amount,
        pairedScheduledAmount: leg.amount,
        paidAmount: amount,
        currentRate: _currentRateBetween(otherLegOf, leg),
      );
    }
    return leg.copyWith(
      paid: true,
      amount: amount ?? leg.amount,
      dateCreated:
          appStateSettings["markAsPaidOnOriginalDay"] ? null : DateTime.now(),
      createdAnotherFutureTransaction: Value(true),
      originalDateDue: Value(leg.dateCreated),
    );
  });
}

/// Marks a scheduled transaction as skipped, together with the other leg of a transfer.
Future markAsSkipped({required Transaction transaction}) {
  return _finishOccurrence(
    transaction,
    (leg, _) => leg.copyWith(
      skipPaid: true,
      dateCreated: DateTime.now(),
      createdAnotherFutureTransaction: Value(true),
    ),
  );
}

/// Returns how many units of [to]'s currency one unit of [from]'s currency buys now, or 1 when a rate
/// is unknown.
double _currentRateBetween(Transaction from, Transaction to) {
  AllWallets allWallets = Provider.of<AllWallets>(navigatorKey.currentContext!,
      listen: false);
  return defaultTransferRate(allWallets.indexedByPk[from.walletFk]?.currency,
          allWallets.indexedByPk[to.walletFk]?.currency) ??
      1;
}

/// Replaces [transaction] with what [finish] makes of it and adds the next occurrence. The other leg
/// of a transfer goes first: [finish] gets that leg, and [transaction] as the leg it belongs to.
///
/// All rows are written in one database transaction, so the open lists and totals refresh once, and a
/// failure leaves neither leg changed.
Future<void> _finishOccurrence(
  Transaction transaction,
  Transaction Function(Transaction leg, Transaction? otherLegOf) finish,
) async {
  BuildContext context = navigatorKey.currentContext!;
  var (_NextOccurrence? next, _NextOccurrence? otherNext) =
      await database.transaction(() async {
    Transaction? otherLeg = transaction.categoryFk == "0"
        ? await database
            .getCloselyRelatedBalanceCorrectionTransaction(transaction)
        : null;
    _NextOccurrence? otherNext;
    if (otherLeg != null) {
      await database.createOrUpdateTransaction(finish(otherLeg, transaction));
      otherNext = await _addNextOccurrence(context, otherLeg);
    }
    await database.createOrUpdateTransaction(finish(transaction, null));
    _NextOccurrence? next = await _addNextOccurrence(context, transaction,
        closelyRelatedPairedTransactionFk: otherLeg?.transactionPk);
    return (next, otherNext);
  });
  // One snackbar covers both legs, unless only one of their series goes on.
  if (next != null) openSnackbar(next.message);
  if (otherNext != null && otherNext.created != next?.created)
    openSnackbar(otherNext.message);
  setUpcomingNotificationsSoon();
}

Future openPayDebtCreditPopup(
  BuildContext context,
  Transaction transaction, {
  Function? runBefore,
}) async {
  String transactionName = await getTransactionLabel(transaction);
  return await openPopup(
    context,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.check_circle_outlined
        : Icons.check_circle_rounded,
    title: (transaction.type == TransactionSpecialType.credit
            ? "collect".tr()
            : transaction.type == TransactionSpecialType.debt
                ? "settled".tr()
                : "") +
        "?",
    subtitle: transactionName,
    description: transaction.type == TransactionSpecialType.credit
        ? "collect-description".tr()
        : transaction.type == TransactionSpecialType.debt
            ? "settle-description".tr()
            : "",
    onCancelLabel: "cancel".tr(),
    onCancel: () {
      popRoute(context, false);
    },
    onSubmitLabel: transaction.type == TransactionSpecialType.credit
        ? "collect-all".tr()
        : transaction.type == TransactionSpecialType.debt
            ? "settle-all".tr()
            : "",
    onSubmit: () async {
      if (runBefore != null) await runBefore();
      Transaction transactionNew = transaction.copyWith(
        //we don't want it to count towards the total - net is zero now
        paid: false,
      );
      popRoute(context, true);
      await database.createOrUpdateTransaction(transactionNew);

      // Make a separate transaction for one time loan collections... something like below?
      // Transaction transactionNew = transaction.copyWith(
      //   //we don't want it to count towards the total - net is zero now
      //   dateCreated: DateTime.now(),
      //   income: !transaction.income,
      //   pairedTransactionFk: Value(transaction.transactionPk),
      // );
      // popRoute(context, true);
      // await database.createOrUpdateTransaction(transactionNew, insert: true);
    },
    onExtraLabel2: transaction.type == TransactionSpecialType.credit
        ? "partially-collect".tr()
        : transaction.type == TransactionSpecialType.debt
            ? "partially-settle".tr()
            : "",
    onExtra2: () async {
      double selectedAmount = transaction.amount.abs();
      String selectedWalletFk = transaction.walletFk;

      dynamic result = await openBottomSheet(
        context,
        fullSnap: true,
        PopupFramework(
          title: transaction.type == TransactionSpecialType.credit
              ? "amount-collected".tr()
              : transaction.type == TransactionSpecialType.debt
                  ? "amount-settled".tr()
                  : "",
          hasPadding: false,
          underTitleSpace: false,
          child: SelectAmount(
            amountPassed: selectedAmount.toString(),
            padding: EdgeInsetsDirectional.symmetric(horizontal: 18),
            onlyShowCurrencyIcon: true,
            selectedWalletPk: selectedWalletFk,
            walletPkForCurrency: selectedWalletFk,
            setSelectedWalletPk: (walletFk) {
              selectedWalletFk = walletFk;
            },
            allowZero: true,
            allDecimals: true,
            convertToMoney: true,
            setSelectedAmount: (amount, __) {
              selectedAmount = amount;
            },
            next: () {
              popRoute(context, true);
            },
            nextLabel: "set-amount".tr(),
            currencyKey: null,
            enableWalletPicker: true,
          ),
        ),
      );
      if (selectedAmount == 0 || result != true) return;

      popRoute(context, true);

      TransactionCategory category =
          await database.getCategory(transaction.categoryFk).$2;
      String transactionLabel = getTransactionLabelSync(transaction, category);
      int numberOfObjectives = (await database.getTotalCountOfObjectives(
              objectiveType: ObjectiveType.loan))[0] ??
          0;
      // Invert the amount, because the objective is of opposite polarity of the current transaction
      // Borrowed is considered positive
      // Lent is considered negative
      int? rowId = await database.createOrUpdateObjective(
        Objective(
          amount: 0,
          income: !transaction.income,
          objectivePk: "-1",
          name: transactionLabel,
          order: numberOfObjectives,
          dateCreated: transaction.dateCreated,
          pinned: false,
          walletFk: transaction.walletFk,
          iconName: category.iconName,
          emojiIconName: category.emojiIconName,
          colour: category.colour,
          type: ObjectiveType.loan,
          archived: false,
        ),
        insert: true,
      );
      final Objective objectiveJustAdded =
          await database.getObjectiveFromRowId(rowId);
      // Set up the initial amount
      await database.createOrUpdateTransaction(
        transaction.copyWith(
          type: Value(null),
          objectiveLoanFk: Value(objectiveJustAdded.objectivePk),
          amount: transaction.amount,
          name: "initial-record".tr(),
        ),
      );
      // Add the first payment/record
      // Inverse polarity!
      await database.createOrUpdateTransaction(
        transaction.copyWith(
          type: Value(null),
          objectiveLoanFk: Value(objectiveJustAdded.objectivePk),
          income: !transaction.income,
          amount: selectedAmount * (!transaction.income ? 1 : -1),
          dateCreated: DateTime.now(),
          walletFk: selectedWalletFk,
        ),
        insert: true,
      );
    },
  );
}

Future openRemoveSkipPopup(
  BuildContext context,
  Transaction transaction, {
  Function? runBefore,
}) async {
  String transactionName = await getTransactionLabel(transaction);
  return await openPopup(
    context,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.unpublished_outlined
        : Icons.unpublished_rounded,
    title: "remove-skip".tr() + "?",
    subtitle: transactionName,
    description: "remove-skip-description".tr(),
    onCancelLabel: "cancel".tr(),
    onCancel: () {
      popRoute(context, false);
    },
    onSubmitLabel: "remove".tr(),
    onSubmit: () async {
      if (runBefore != null) await runBefore();

      Transaction transactionNew = transaction.copyWith(skipPaid: false);
      popRoute(context, true);
      await database.createOrUpdateTransaction(transactionNew);
      setUpcomingNotificationsSoon();
    },
  );
}

Future openUnpayPopup(
  BuildContext context,
  Transaction transaction, {
  Function? runBefore,
}) async {
  String transactionName = await getTransactionLabel(transaction);
  return await openPopup(context,
      icon: appStateSettings["outlinedIcons"]
          ? Icons.unpublished_outlined
          : Icons.unpublished_rounded,
      title: "remove-payment".tr() + "?",
      subtitle: transactionName,
      description: "remove-payment-description".tr(),
      onCancelLabel: "cancel".tr(),
      onCancel: () {
        popRoute(context, false);
      },
      onSubmitLabel: "remove".tr(),
      onSubmit: () async {
        if (runBefore != null) await runBefore();
        Transaction transactionNew = transaction.copyWith(
          paid: false,
          sharedKey: Value(null),
          transactionOriginalOwnerEmail: Value(null),
          sharedDateUpdated: Value(null),
          sharedStatus: Value(null),
        );
        popRoute(context, true);
        // One database transaction, so the lists refresh once and never show the row missing.
        await database.transaction(() async {
          await database.deleteTransaction(transaction.transactionPk);
          await database.createOrUpdateTransaction(transactionNew);
        });
        setUpcomingNotificationsSoon();
      });
}

Future openUnpayDebtCreditPopup(
  BuildContext context,
  Transaction transaction, {
  Function? runBefore,
}) async {
  String transactionName = await getTransactionLabel(transaction);
  return await openPopup(
    context,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.unpublished_outlined
        : Icons.unpublished_rounded,
    title: "remove-payment".tr() + "?",
    subtitle: transactionName,
    description: "remove-payment-description".tr(),
    onCancelLabel: "cancel".tr(),
    onCancel: () {
      popRoute(context, false);
    },
    onSubmitLabel: "remove".tr(),
    onSubmit: () async {
      if (runBefore != null) await runBefore();
      Transaction transactionNew = transaction.copyWith(
        //we want it to count towards the total now - net is not zero
        paid: true,
      );
      popRoute(context, true);
      await database.createOrUpdateTransaction(transactionNew,
          updateSharedEntry: false);
    },
  );
}

Future<bool> markSubscriptionsAsPaid(BuildContext context,
    {int? iteration}) async {
  if (appStateSettings["automaticallyPaySubscriptions"] ||
      appStateSettings["automaticallyPayRepetitive"]) {
    // Loop through, because a new one that was created automatically may be past due
    if (iteration != null && iteration > 50) {
      return true;
    }
    List<Transaction> subscriptions = [
      if (appStateSettings["automaticallyPaySubscriptions"])
        ...(await database.getAllSubscriptions().$2),
      if (appStateSettings["automaticallyPayRepetitive"])
        ...(await database.getAllOverdueRepetitiveTransactions().$2)
    ];

    // Handle creation of paired transfer entries
    Map<String, String> relatedMatchingPairs =
        findMatchingPairsPks(subscriptions);

    bool hasUpdatedASubscription = false;
    for (Transaction transaction in subscriptions) {
      // Only mark it as paid if it was not marked as unpaid at any point (createdAnotherFutureTransaction == false)
      // Add one minute so that if a notification is tapped right away, it will automatically be marked as paid since it will be overdue
      if (transaction.createdAnotherFutureTransaction != true &&
          transaction.dateCreated
              .isBefore(DateTime.now().add(Duration(minutes: 1)))) {
        hasUpdatedASubscription = true;
        Transaction transactionNew = transaction.copyWith(
          paid: true,
          dateCreated: transaction.dateCreated,
          createdAnotherFutureTransaction: Value(true),
        );
        await database.createOrUpdateTransaction(transactionNew);
        if (transaction.categoryFk == "0" &&
            transaction.pairedTransactionFk != null &&
            relatedMatchingPairs[transaction.pairedTransactionFk] != null) {
          // print("PAIR:" +
          //     relatedMatchingPairs[transaction.transactionPk].toString());
          await createNewSubscriptionTransaction(context, transaction,
              closelyRelatedPairedTransactionFk:
                  relatedMatchingPairs[transaction.transactionPk]);
        } else {
          await createNewSubscriptionTransaction(context, transaction);
        }
      }
    }
    if (hasUpdatedASubscription) {
      await markSubscriptionsAsPaid(context, iteration: (iteration ?? 0) + 1);
    }
    print("Automatically paid subscriptions with iteration: " +
        iteration.toString());
  }
  return true;
}

Future<bool> markUpcomingAsPaid() async {
  if (appStateSettings["automaticallyPayUpcoming"]) {
    List<Transaction> upcoming =
        await database.getAllOverdueUpcomingTransactions().$2;
    for (Transaction transaction in upcoming) {
      // Only mark it as paid if it was not marked as unpaid at any point (createdAnotherFutureTransaction == false)
      // Add one minute so that if a notification is tapped right away, it will automatically be marked as paid since it will be overdue
      if (transaction.createdAnotherFutureTransaction != true &&
          transaction.dateCreated
              .isBefore(DateTime.now().add(Duration(minutes: 1)))) {
        Transaction transactionNew = transaction.copyWith(
          paid: true,
          dateCreated: transaction.dateCreated,
        );
        await database.createOrUpdateTransaction(transactionNew);
      }
    }
    print("Automatically paid upcoming transactions");
  }
  return true;
}

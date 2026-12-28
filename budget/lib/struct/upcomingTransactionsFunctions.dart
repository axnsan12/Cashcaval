import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/balanceTransfer.dart';
import 'package:budget/struct/compositePayments.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/objectiveProgress.dart';
import 'package:budget/struct/repeatDay.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/struct/initializeNotifications.dart';
import 'package:budget/struct/linkedFollow.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/pages/compositeTransactionPage.dart' show openStoredTransaction;
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/paidAmountsSheet.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/transactionEntry/transactionLabel.dart';
import 'package:drift/drift.dart' hide Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:provider/provider.dart';

bool _repeats(Transaction transaction) =>
    transaction.type == TransactionSpecialType.subscription ||
    transaction.type == TransactionSpecialType.repetitive;

/// Returns whether paying or skipping [transaction] has to add its next occurrence: it repeats, and
/// that occurrence doesn't exist yet.
bool _needsNextOccurrence(Transaction transaction) =>
    _repeats(transaction) &&
    transaction.createdAnotherFutureTransaction == false;

/// Returns whether [transaction] is an occurrence that was paid or skipped before.
bool _isFinished(Transaction transaction) =>
    _repeats(transaction) &&
    transaction.createdAnotherFutureTransaction == true;

DateTime _nextOccurrenceDate(Transaction transaction) => nextRepeatDate(
    transaction.dateCreated,
    transaction.reoccurrence,
    transaction.periodLength ?? 0,
    repeatDay: transaction.repeatDay);

/// Returns the snackbar that says why the series of [transaction] ends with it, or null when it goes
/// on. A series ends with its end date. Without one, it ends once its goal or loan is reached, also
/// when the payment of [stillDue] will reach it.
Future<SnackbarMessage?> _seriesEnd(
    BuildContext context, Transaction transaction,
    {Transaction? stillDue}) async {
  if (!_repeats(transaction)) return null;
  String title;
  String name;
  if (transaction.endDate != null) {
    if (!isAfterRepeatEnd(_nextOccurrenceDate(transaction), transaction.endDate))
      return null;
    title = "end-date-reached".tr();
    name = await getTransactionLabel(transaction);
  } else {
    String? objectivePk = transaction.objectiveFk ?? transaction.objectiveLoanFk;
    Objective? objective = objectivePk == null
        ? null
        : await database.getObjectiveInstanceOrNull(objectivePk);
    if (objective == null ||
        !await isObjectiveReached(
            Provider.of<AllWallets>(context, listen: false), objective,
            stillDue: stillDue))
      return null;
    title = objective.type == ObjectiveType.loan
        ? "loan-accomplished".tr()
        : "goal-reached".tr();
    name = objective.name;
  }
  return SnackbarMessage(
    title: title,
    description: "for".tr().capitalizeFirst + " " + name,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.event_available_outlined
        : Icons.event_available_rounded,
  );
}

/// Adds the occurrence that follows [transaction] and returns the snackbar that tells its date. For a
/// side of a transfer, [pairedTransactionFk] is the next occurrence of the other side, or null when
/// that one holds the link or doesn't exist.
Future<SnackbarMessage> _addNextOccurrence(
    BuildContext context, Transaction transaction,
    {String? pairedTransactionFk}) async {
  DateTime newDate = _nextOccurrenceDate(transaction);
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
    pairedTransactionFk: Value(pairedTransactionFk),
  );
  newTransaction = atRateOfItsDay(newTransaction,
      account: await database.getWalletInstanceOrNull(newTransaction.walletFk),
      copied: true);
  // The next occurrence of a linked transaction belongs to the next one of its main transaction.
  String? mainKey = mainKeyOf(transaction);
  newTransaction = withLink(
      newTransaction,
      mainKey == null ? null : await mainTransaction(database, nextMainKey(mainKey)),
      transaction.linkType);
  await database.createOrUpdateTransaction(insert: false, newTransaction);
  await linkNextOccurrences(database, transaction.transactionPk);
  // The next instance keeps the tags and the people of the instance it copies.
  await database.copyTransactionLabels(
      {transaction.transactionPk: newTransaction.transactionPk});
  return _nextOccurrenceMessage(context, transaction, newTransaction);
}

/// Returns the snackbar that says that [transaction] was paid and when [next] is due. A tap opens [next].
Future<SnackbarMessage> _nextOccurrenceMessage(
    BuildContext context, Transaction transaction, Transaction next) async {
  String transactionName = await getTransactionLabel(transaction);
  return SnackbarMessage(
    title: (transaction.income ? "deposited".tr() : "paid".tr()) +
        ": " +
        transactionName,
    description: "created-new-for".tr() +
        " " +
        getWordedDateShort(next.dateCreated, lowerCaseTodayTomorrow: true),
    icon: appStateSettings["outlinedIcons"]
        ? Icons.event_repeat_outlined
        : Icons.event_repeat_rounded,
    onTap: () => openStoredTransaction(context, next),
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

// The popups of the action buttons close before `runBefore` runs, which saves an open editor. When it returns false,
// nothing was saved and the transaction stays as it is.

// Returns the itemized transaction that `transaction` is a row of, or `transaction` itself. An itemized transaction is
// paid and skipped as a whole, whichever of its rows was tapped.
Future<Transaction> _wholeOf(Transaction transaction) async {
  String? compositePk = await compositeKeyOf(database, transaction);
  if (compositePk == null) return transaction;
  return await mainTransaction(database, wholeCompositeKey(compositePk)) ?? transaction;
}

Future openPayPopup(
  BuildContext context,
  Transaction transaction, {
  Future<bool> Function()? runBefore,
}) async {
  transaction = await _wholeOf(transaction);
  String? compositePk = transaction.compositeFk;
  if (!context.mounted) return;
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
      popRoute(context);
      if (runBefore != null && !await runBefore()) return;
      await markAsSkipped(
        transaction: transaction,
      );
    },
    onSubmitLabel: transaction.income ? "deposit".tr() : "pay".tr(),
    onSubmit: () async {
      popRoute(context);
      if (runBefore != null && !await runBefore()) return;
      double? paidAmount;
      Map<String, double>? itemAmounts;
      int confirmSetting = int.tryParse(
              appStateSettings["confirmUpcomingAmount"].toString()) ??
          1;
      CompositeDraft? draft =
          compositePk == null ? null : await loadCompositeDraft(database, compositePk);
      if (draft != null) {
        if (draft.items.any((item) => shouldConfirmPaidAmount(confirmSetting, item.amount))) {
          PaidAmounts? entered =
              await openPaidAmountsSheet(navigatorKey.currentContext!, draft, transactionName);
          // Closing the sheet cancels the payment.
          if (entered == null) return;
          itemAmounts = entered.items;
          paidAmount = entered.total;
        }
      } else if (shouldConfirmPaidAmount(confirmSetting, transaction.amount)) {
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
              // The first digit replaces the scheduled amount.
              amountIsSuggested: true,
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
        itemAmounts: itemAmounts,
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

/// What marking a scheduled transaction as paid changed.
class OccurrencePayment {
  const OccurrencePayment({
    required this.due,
    required this.added,
    this.message,
    this.composites = const [],
    this.addedComposites = const [],
  });

  /// Both payments as one. The message is the one of this payment.
  OccurrencePayment plus(OccurrencePayment other) => OccurrencePayment(
        due: [...due, ...other.due],
        added: [...added, ...other.added],
        composites: [...composites, ...other.composites],
        addedComposites: [...addedComposites, ...other.addedComposites],
        message: message,
      );

  /// The transactions that the payment changed, as they were before it: the one that was due, and the other
  /// leg of a transfer unless it was paid already.
  final List<Transaction> due;

  /// The keys of the next occurrences that the payment added.
  final List<String> added;

  /// The itemized transactions that the payment changed, as they were before it, and the keys of the next
  /// ones that it added.
  final List<CompositeDraft> composites;
  final List<String> addedComposites;

  /// Tells the date of the next occurrence, or why the series ended. Null for a transaction that
  /// doesn't repeat.
  final SnackbarMessage? message;
}

/// Marks a scheduled transaction as paid, together with the other leg of a transfer. A leg that is paid
/// already keeps its amount and its date. An item stands for its whole composite. The linked transactions that
/// are due on the same day are paid with it, on the same date and with their own amounts.
Future<OccurrencePayment> markAsPaid({
  required Transaction transaction,
  // The amount actually paid, signed like the transaction. Null keeps the
  // scheduled amount. The next instance always keeps the scheduled amount.
  // For a composite, it is in the currency of its items.
  double? paidAmount,
  // When it was paid. Null takes now, or the due date when the settings say so.
  DateTime? paidDate,
  // The amounts actually paid for items of a composite, by key and signed. The rest and the items that are
  // left out follow paidAmount, the total.
  Map<String, double>? itemAmounts,
  // Whether to show the snackbar about the next occurrence. A caller that shows one of its own
  // reads the message from the result.
  bool showMessage = true,
  bool withLinked = true,
}) async {
  DateTime? date = paidDate ??
      (appStateSettings["markAsPaidOnOriginalDay"] ? null : DateTime.now());
  String? compositePk = await compositeKeyOf(database, transaction);
  if (compositePk != null) {
    return _finishWithLinked(
      [wholeCompositeKey(compositePk)],
      await _dayOfComposite(compositePk) ?? transaction.dateCreated,
      withLinked: withLinked,
      () => _finishComposite(compositePk,
          total: paidAmount, itemAmounts: itemAmounts, date: date, showMessage: showMessage),
      (linked) => markAsPaid(
          transaction: linked,
          paidDate: date ?? linked.dateCreated,
          showMessage: false,
          withLinked: false),
    );
  }
  Transaction? otherLeg = await _otherLegOf(transaction);
  Future<OccurrencePayment> pay() => _finishOccurrence(transaction, otherLeg, showMessage: showMessage,
      (leg, otherLegOf) {
    double? amount = paidAmount;
    TransactionWallet? accountOf(Transaction t) =>
        Provider.of<AllWallets>(navigatorKey.currentContext!, listen: false)
            .indexedByPk[t.walletFk];
    TransactionWallet? account = leg.originalAmount == null ? null : accountOf(leg);
    if (amount != null && otherLegOf != null) {
      if (leg.originalAmount != null &&
          leg.originalCurrency == accountOf(otherLegOf)?.currency) {
        // This leg has the paid leg's amount as its original one, and follows it at its rate.
        leg = withTransactionCurrency(
            leg,
            currencyOfTransaction(leg, decimals: account?.decimals ?? 2)!
                .withOriginalAmount(-amount));
        amount = null;
      } else if (otherLegOf.originalAmount != null &&
          otherLegOf.originalCurrency == accountOf(leg)?.currency) {
        // What the account of the paid leg was charged says nothing about this leg.
        amount = null;
      } else {
        amount = pairedLegPaidAmount(
          scheduledAmount: otherLegOf.amount,
          pairedScheduledAmount: leg.amount,
          paidAmount: amount,
          currentRate: _currentRateBetween(otherLegOf, leg),
        );
      }
    }
    Transaction paid = leg.copyWith(
      paid: true,
      dateCreated: date,
      createdAnotherFutureTransaction: Value(true),
      originalDateDue: Value(leg.dateCreated),
    );
    // A payment in another currency counts at the rate of the day it is paid.
    return amount == null || amount == leg.amount
        ? atRateOfItsDay(paid, account: account, copied: false)
        : withPaidAmount(paid, amount, decimals: account?.decimals ?? 2);
  });
  return _finishWithLinked(
    [transaction.transactionPk, if (otherLeg != null) otherLeg.transactionPk],
    transaction.dateCreated,
    withLinked: withLinked,
    pay,
    (linked) => markAsPaid(
        transaction: linked,
        paidDate: date ?? linked.dateCreated,
        showMessage: false,
        withLinked: false),
  );
}

/// Returns when a composite is due. The transaction that a page passes along may be from before it was saved.
Future<DateTime?> _dayOfComposite(String compositePk) async =>
    (await itemsOf(database, compositePk)).firstOrNull?.dateCreated;

/// Runs [finishMain], and then [finishLinked] for each linked transaction of the main ones with the keys
/// [mainKeys] that is due on [day]. The main one is first, so that the next occurrences find each other.
Future<OccurrencePayment> _finishWithLinked(
  List<String> mainKeys,
  DateTime day,
  Future<OccurrencePayment> Function() finishMain,
  Future<OccurrencePayment> Function(Transaction linked) finishLinked, {
  required bool withLinked,
}) async {
  List<Transaction> linked = [
    if (withLinked)
      for (Transaction t in await linkedOnDay(database, mainKeys, day))
        if (isDue(t)) t
  ];
  OccurrencePayment payment = await finishMain();
  for (Transaction t in linked) {
    payment = payment.plus(await finishLinked(t));
  }
  return payment;
}

/// Pays or skips a whole composite and adds its next occurrence, all in one database transaction. [total] and
/// [itemAmounts] are what was paid; without them the scheduled amounts stay. Without a [date] it keeps its own. One in
/// another currency counts at the rate of the day it is paid.
Future<OccurrencePayment> _finishComposite(
  String compositePk, {
  double? total,
  Map<String, double>? itemAmounts,
  DateTime? date,
  bool skip = false,
  bool showMessage = true,
}) async {
  BuildContext context = navigatorKey.currentContext!;
  CompositeDraft? before = await loadCompositeDraft(database, compositePk);
  CompositeDraft? draft = await loadCompositeDraft(database, compositePk);
  if (before == null || draft == null) return OccurrencePayment(due: [], added: []);
  TransactionWallet? account = await database.getWalletInstanceOrNull(draft.walletPk);
  draft
    ..paid = !skip
    ..skipPaid = skip
    ..date = date ?? draft.date
    ..schedule = finishedSchedule(draft.schedule, before.date);
  if (!skip) toRateOfItsDay(draft, account, copied: false);
  applyPaidAmounts(draft, itemAmounts: itemAmounts, total: total);
  String? nextPk;
  SnackbarMessage? message = await database.transaction(() async {
    await saveComposite(database, draft, keepEmptyRest: true);
    if (!needsNextComposite(before)) return null;
    CompositeTransaction header = (await (database.select(database.compositeTransactions)
          ..where((c) => c.compositePk.equals(compositePk)))
        .getSingle());
    Transaction series = seriesOf(header, await itemsOf(database, compositePk));
    // The end date counts from the day it was due, not from the day of the payment.
    SnackbarMessage? end =
        await _seriesEnd(context, series.copyWith(dateCreated: before.date));
    if (end != null) return end;
    CompositeDraft next = await nextComposite(
        before, (key) => mainTransaction(database, nextMainKey(key)),
        account: account);
    nextPk = await saveComposite(database, next, keepEmptyRest: true);
    await linkNextOccurrencesOfComposite(database, before);
    for (CompositeItemDraft item in before.items) {
      if (item.mainKey != null) await linkNextOccurrences(database, item.mainKey!);
    }
    Transaction? due = await mainTransaction(database, wholeCompositeKey(next.compositePk!));
    return due == null ? null : await _nextOccurrenceMessage(context, series, due);
  });
  if (message != null && showMessage) openSnackbar(message);
  setUpcomingNotificationsSoon();
  return OccurrencePayment(
    due: [],
    added: [],
    composites: [before],
    addedComposites: [if (nextPk != null) nextPk!],
    message: message,
  );
}

/// Takes back [payment]: its transactions get back the payment state, amount and date they had, and the
/// next occurrences it added go. A next occurrence that was paid or skipped in the meantime stays, and its
/// series doesn't add it again.
Future<void> undoPayment(OccurrencePayment payment) async {
  await database.transaction(() async {
    Set<String> keptComposites = {};
    for (String pk in payment.addedComposites) {
      CompositeDraft? next = await loadCompositeDraft(database, pk);
      if (next == null) continue;
      if (next.paid || next.skipPaid || next.schedule.createdAnotherFutureTransaction == true) {
        keptComposites.add(pk);
      } else {
        await deleteComposite(database, pk);
      }
    }
    for (CompositeDraft before in payment.composites) {
      await undoCompositePayment(database, before,
          kept: keptComposites.contains(updatePredictableKey(before.compositePk!)));
    }
    Set<String> kept = {};
    for (String pk in payment.added) {
      Transaction? next = await database.tryGetTransactionFromPk(pk);
      if (next == null) continue;
      if (next.paid || next.skipPaid || _isFinished(next)) {
        kept.add(pk);
      } else {
        await database.deleteTransaction(pk);
      }
    }
    for (Transaction due in payment.due) {
      Transaction? paid = await database.tryGetTransactionFromPk(due.transactionPk);
      if (paid == null) continue;
      await database.createOrUpdateTransaction(paid.copyWith(
        paid: due.paid,
        skipPaid: due.skipPaid,
        amount: due.amount,
        originalAmount: Value(due.originalAmount),
        originalCurrency: Value(due.originalCurrency),
        amountSource: Value(due.amountSource),
        exchangeRate: Value(due.exchangeRate),
        exchangeRateCurrency: Value(due.exchangeRateCurrency),
        exchangeRateOrigin: Value(due.exchangeRateOrigin),
        dateCreated: due.dateCreated,
        createdAnotherFutureTransaction: Value(
            kept.contains(updatePredictableKey(due.transactionPk))
                ? true
                : due.createdAnotherFutureTransaction),
        originalDateDue: Value(due.originalDateDue),
      ));
    }
  });
  setUpcomingNotificationsSoon();
}

/// Marks a scheduled transaction as skipped, together with the other leg of a transfer unless it is paid, and
/// with the linked transactions that are due on the same day. An item stands for its whole composite.
Future<OccurrencePayment> markAsSkipped(
    {required Transaction transaction, bool showMessage = true, bool withLinked = true}) async {
  Future<OccurrencePayment> skipLinked(Transaction linked) =>
      markAsSkipped(transaction: linked, showMessage: false, withLinked: false);
  String? compositePk = await compositeKeyOf(database, transaction);
  if (compositePk != null) {
    return _finishWithLinked(
      [wholeCompositeKey(compositePk)],
      await _dayOfComposite(compositePk) ?? transaction.dateCreated,
      withLinked: withLinked,
      () => _finishComposite(compositePk,
          date: DateTime.now(), skip: true, showMessage: showMessage),
      skipLinked,
    );
  }
  Transaction? otherLeg = await _otherLegOf(transaction);
  return _finishWithLinked(
    [transaction.transactionPk, if (otherLeg != null) otherLeg.transactionPk],
    transaction.dateCreated,
    withLinked: withLinked,
    () => _finishOccurrence(
      transaction,
      otherLeg,
      showMessage: showMessage,
      (leg, _) => leg.copyWith(
        skipPaid: true,
        dateCreated: DateTime.now(),
        createdAnotherFutureTransaction: Value(true),
      ),
    ),
    skipLinked,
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

Future<Transaction?> _otherLegOf(Transaction transaction) async =>
    transaction.categoryFk == "0"
        ? await database
            .getCloselyRelatedBalanceCorrectionTransaction(transaction)
        : null;

/// Returns the key of the next occurrence of [leg] when it exists and is in no pair yet, or null.
Future<String?> _unpairedNextOccurrence(Transaction leg) async {
  Transaction? next = await database
      .tryGetTransactionFromPk(updatePredictableKey(leg.transactionPk));
  return next != null && await database.canTakePartner(next)
      ? next.transactionPk
      : null;
}

/// Replaces [transaction] and [otherLeg], the other leg when it is a transfer, with what [finish]
/// makes of them, and adds their next occurrences. [finish] gets a leg, and for the other leg also
/// [transaction]. Without [finishOtherLeg], the other leg stays as it is: it is due on another day. A leg
/// that is paid already keeps its payment, and only gets the next occurrence that it lacks.
///
/// A transfer goes on or ends as a whole: when the series of one leg ends, neither leg gets a next
/// occurrence. With legs on different days, the first one decides for both.
///
/// All rows are written in one database transaction, so the open lists and totals refresh once, and a
/// failure leaves neither leg changed.
Future<OccurrencePayment> _finishOccurrence(
  Transaction transaction,
  Transaction? otherLeg,
  Transaction Function(Transaction leg, Transaction? otherLegOf) finish, {
  bool finishOtherLeg = true,
  bool showMessage = true,
}) async {
  BuildContext context = navigatorKey.currentContext!;
  List<String> added = [];
  // What becomes of the other leg, or null when it stays as it is.
  Transaction? otherFinished;
  if (otherLeg != null && finishOtherLeg) {
    if (!otherLeg.paid) {
      otherFinished = finish(otherLeg, transaction);
    } else if (_needsNextOccurrence(otherLeg)) {
      otherFinished =
          otherLeg.copyWith(createdAnotherFutureTransaction: Value(true));
    }
  }
  SnackbarMessage? message = await database.transaction(() async {
    if (otherFinished != null)
      await database.createOrUpdateTransaction(otherFinished);
    await database.createOrUpdateTransaction(finish(transaction, null));

    List<Transaction> repeating = [
      transaction,
      if (otherLeg != null && otherFinished != null) otherLeg,
    ].where(_needsNextOccurrence).toList();
    if (repeating.isEmpty) return null;

    List<Transaction> legs = [transaction, if (otherLeg != null) otherLeg];
    SnackbarMessage? end;
    for (Transaction leg in legs) {
      // A goal or loan counts the rows that were just written, and the ones that were paid before.
      end ??= await _seriesEnd(context, leg,
          stillDue: finishOtherLeg || otherLeg?.paid == true ? null : otherLeg);
    }
    Transaction? decided = legs.where(_isFinished).firstOrNull;
    if (decided == null) {
      if (end != null) return end;
    } else if (await _hasEnded(decided) && legs.any(_canEnd)) {
      return end;
    }

    // The next occurrences form a pair as soon as both exist. When only one is added now, it names the
    // one that is there already, and stays alone until the other leg gets its own.
    String? paired = otherLeg == null
        ? null
        : repeating.length == 2
            ? updatePredictableKey(otherLeg.transactionPk)
            : await _unpairedNextOccurrence(
                repeating.single == transaction ? otherLeg : transaction);
    SnackbarMessage? next;
    for (Transaction leg in repeating) {
      added.add(updatePredictableKey(leg.transactionPk));
      SnackbarMessage message = await _addNextOccurrence(context, leg,
          pairedTransactionFk: leg == repeating.first ? paired : null);
      next ??= message;
    }
    return next;
  });
  if (message != null && showMessage) openSnackbar(message);
  setUpcomingNotificationsSoon();
  return OccurrencePayment(
    due: [transaction, if (otherLeg != null && otherFinished != null) otherLeg],
    added: added,
    message: message,
  );
}

/// Returns whether the series of [finished], an occurrence that was paid or skipped, has no next
/// occurrence.
Future<bool> _hasEnded(Transaction finished) async =>
    await database.tryGetTransactionFromPk(
        updatePredictableKey(finished.transactionPk)) ==
    null;

bool _canEnd(Transaction transaction) =>
    transaction.endDate != null ||
    transaction.objectiveFk != null ||
    transaction.objectiveLoanFk != null;

/// Turns a paid transaction back into an unpaid one. Updates the row in place, so it keeps its tags,
/// its people and the refunds linked to it, here and on synced devices. An item stands for its whole composite.
Future<void> removePayment(Transaction transaction) async {
  if (await _changeComposite(transaction, (draft) => draft.paid = false)) return;
  await database.createOrUpdateTransaction(transaction.copyWith(
    paid: false,
    sharedKey: Value(null),
    transactionOriginalOwnerEmail: Value(null),
    sharedDateUpdated: Value(null),
    sharedStatus: Value(null),
  ));
  setUpcomingNotificationsSoon();
}

/// Changes the whole composite that [transaction] is part of, and returns false when it is part of none.
Future<bool> _changeComposite(
    Transaction transaction, void Function(CompositeDraft draft) change) async {
  String? compositePk = await compositeKeyOf(database, transaction);
  if (compositePk == null) return false;
  CompositeDraft? draft = await loadCompositeDraft(database, compositePk);
  if (draft == null) return false;
  change(draft);
  await saveComposite(database, draft);
  setUpcomingNotificationsSoon();
  return true;
}

Future openPayDebtCreditPopup(
  BuildContext context,
  Transaction transaction, {
  Future<bool> Function()? runBefore,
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
      popRoute(context, true);
      if (runBefore != null && !await runBefore()) return;
      Transaction transactionNew = transaction.copyWith(
        //we don't want it to count towards the total - net is zero now
        paid: false,
      );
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
            // The whole amount is a suggestion for the part that was paid.
            amountPassed: selectedAmount.toString(),
            amountIsSuggested: true,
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
      // Cashcaval: the loan, its initial record and the payment are saved together or not at all.
      await database.transaction(() async {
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
          withoutTransactionCurrency(transaction).copyWith(
            type: Value(null),
            objectiveLoanFk: Value(objectiveJustAdded.objectivePk),
            income: !transaction.income,
            amount: selectedAmount * (!transaction.income ? 1 : -1),
            dateCreated: DateTime.now(),
            walletFk: selectedWalletFk,
          ),
          insert: true,
        );
      });
    },
  );
}

Future openRemoveSkipPopup(
  BuildContext context,
  Transaction transaction, {
  Future<bool> Function()? runBefore,
}) async {
  transaction = await _wholeOf(transaction);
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
      popRoute(context, true);
      if (runBefore != null && !await runBefore()) return;
      if (await _changeComposite(transaction, (draft) => draft.skipPaid = false)) return;
      Transaction transactionNew = transaction.copyWith(skipPaid: false);
      await database.createOrUpdateTransaction(transactionNew);
      setUpcomingNotificationsSoon();
    },
  );
}

Future openUnpayPopup(
  BuildContext context,
  Transaction transaction, {
  Future<bool> Function()? runBefore,
}) async {
  transaction = await _wholeOf(transaction);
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
        popRoute(context, true);
        if (runBefore != null && !await runBefore()) return;
        await removePayment(transaction);
      });
}

Future openUnpayDebtCreditPopup(
  BuildContext context,
  Transaction transaction, {
  Future<bool> Function()? runBefore,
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
      popRoute(context, true);
      if (runBefore != null && !await runBefore()) return;
      Transaction transactionNew = transaction.copyWith(
        //we want it to count towards the total now - net is not zero
        paid: true,
      );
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

    // Only mark it as paid if it was not marked as unpaid at any point (createdAnotherFutureTransaction == false)
    // Add one minute so that if a notification is tapped right away, it will automatically be marked as paid since it will be overdue
    DateTime dueUntil = DateTime.now().add(Duration(minutes: 1));
    Map<String, Transaction> due = {
      for (Transaction transaction in subscriptions)
        if (transaction.createdAnotherFutureTransaction != true &&
            transaction.dateCreated.isBefore(dueUntil))
          transaction.transactionPk: transaction
    };

    bool hasUpdatedASubscription = due.isNotEmpty;
    while (due.isNotEmpty) {
      // Linked transactions wait for the others, so that their next occurrence finds the one of their main
      // transaction.
      Transaction transaction = due.values.firstWhere((t) => !isLinked(t), orElse: () => due.values.first);
      due.remove(transaction.transactionPk);
      String? compositePk = await compositeKeyOf(database, transaction);
      if (compositePk != null) {
        for (Transaction item in await itemsOf(database, compositePk)) {
          due.remove(item.transactionPk);
          due.remove(item.pairedTransactionFk);
        }
        await _finishComposite(compositePk);
        continue;
      }
      Transaction? otherLeg = await _otherLegOf(transaction);
      bool bothDue = due.remove(otherLeg?.transactionPk) != null;
      // The leg that names the other one gets a next occurrence that does the same.
      if (bothDue && otherLeg?.pairedTransactionFk == transaction.transactionPk)
        (transaction, otherLeg) = (otherLeg!, transaction);
      await _finishOccurrence(
        transaction,
        otherLeg,
        (leg, _) => leg.copyWith(
          paid: true,
          createdAnotherFutureTransaction: Value(true),
        ),
        finishOtherLeg: bothDue,
      );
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
    Set<String> paidComposites = {};
    for (Transaction transaction in upcoming) {
      // Only mark it as paid if it was not marked as unpaid at any point (createdAnotherFutureTransaction == false)
      // Add one minute so that if a notification is tapped right away, it will automatically be marked as paid since it will be overdue
      if (transaction.createdAnotherFutureTransaction != true &&
          transaction.dateCreated
              .isBefore(DateTime.now().add(Duration(minutes: 1)))) {
        // The items of a composite share their date, so they are paid together.
        String? compositePk = await compositeKeyOf(database, transaction);
        if (compositePk != null) {
          if (paidComposites.add(compositePk)) {
            await _changeComposite(transaction, (draft) => draft.paid = true);
          }
          continue;
        }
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

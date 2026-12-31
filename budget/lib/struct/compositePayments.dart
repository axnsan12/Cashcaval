import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/repeatDay.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart' show nextRepeatDate, updatePredictableKey;
import 'package:drift/drift.dart' show Value;

// Paying, skipping and repeating an itemized transaction. It is paid as a whole: every item and the other side of
// every transfer item, on one date.

// Returns the key of the composite that `t` belongs to as an item or as the other side of a transfer item, or null.
Future<String?> compositeKeyOf(FinanceDatabase db, Transaction t) async =>
    t.compositeFk ??
    (t.categoryFk == balanceCorrectionCategoryPk
        ? (await itemOfLeg(db, t.transactionPk))?.compositeFk
        : null);

// Lets a draft add up to `total`, the amount that was paid for it, in the currency of the draft. The difference
// goes to the rest. Without a rest, more than the items gets an item of its own in the draft's category when it is
// saved, and less comes out of the largest item. An item never changes its direction: what doesn't fit in one item
// comes out of the next largest.
void applyPaidTotal(CompositeDraft draft, double total) {
  bool income = total == 0 ? draft.income : total > 0;
  double left = roundToNine(total - draft.itemsSum);
  if (draft.keepTotal) draft.total = total;
  if (left == 0) return;

  // Gives the item as much of what is left as fits without turning its direction.
  void give(CompositeItemDraft item) {
    double amount = roundToNine(item.amount + left);
    double taken = amount == 0 || (amount > 0) != item.income ? 0 : amount;
    left = roundToNine(amount - taken);
    if (item.quantity != null && item.quantity! > 0) item.unitPrice = taken.abs() / item.quantity!;
    item.amount = taken;
  }

  int? rest = draft.restIndex;
  if (rest != null) {
    give(draft.items[rest]);
  } else if ((left > 0) == income) {
    draft.total = total;
    return;
  }
  List<CompositeItemDraft> largest = [
    for (int i = 0; i < draft.items.length; i++)
      if (i != rest && draft.items[i].income == income) draft.items[i]
  ]..sort((a, b) => b.amount.abs().compareTo(a.amount.abs()));
  for (CompositeItemDraft item in largest) {
    if (left == 0) return;
    give(item);
  }
}

// Puts what was paid in a draft: `itemAmounts`, the amounts typed for items by their key, and `total`, the typed total,
// or null when it follows the items. The sheet for what was paid shows the result, and the payment saves it.
void applyPaidAmounts(CompositeDraft draft, {Map<String, double>? itemAmounts, double? total}) {
  for (CompositeItemDraft item in draft.items) {
    double? amount = itemAmounts?[item.transactionPk];
    if (amount == null || amount == item.amount) continue;
    if (item.quantity != null && item.quantity! > 0) item.unitPrice = amount.abs() / item.quantity!;
    item.amount = amount;
  }
  if (total != null) {
    applyPaidTotal(draft, total);
  } else if (itemAmounts != null && draft.keepTotal) {
    draft.total = draft.itemsSum;
  }
}

double roundToNine(double value) => double.parse(value.toStringAsFixed(9));

// Whether paying or skipping a composite has to add its next occurrence: it repeats, and that one doesn't exist yet.
bool needsNextComposite(CompositeDraft draft) =>
    (draft.schedule.type == TransactionSpecialType.subscription ||
        draft.schedule.type == TransactionSpecialType.repetitive) &&
    draft.schedule.createdAnotherFutureTransaction == false;

// Returns the occurrence after `draft`, unsaved: a copy that is due on the next date, with keys that every device
// derives in the same way. The links of its items are the ones of `linkAfter`. In another currency than the one of its
// `account` it costs what the rate of its day says, whatever the account paid for this one.
Future<CompositeDraft> nextComposite(
    CompositeDraft draft, Future<Transaction?> Function(String mainKey) linkAfter,
    {required TransactionWallet? account}) async {
  CompositeSchedule schedule = draft.schedule;
  int? repeatDay = repeatDayOn(draft.date, schedule.repeatDay);
  DateTime date = nextRepeatDate(draft.date, schedule.reoccurrence, schedule.periodLength ?? 0,
      repeatDay: schedule.repeatDay);
  List<CompositeItemDraft> items = [];
  for (CompositeItemDraft item in draft.items) {
    Transaction? main = item.mainKey == null ? null : await linkAfter(item.mainKey!);
    items.add(item.copy()
      ..transactionPk = updatePredictableKey(item.transactionPk!)
      ..legPk = item.legPk == null ? null : updatePredictableKey(item.legPk!)
      ..legAmount = item.savedLegAmount?.abs()
      ..savedAmount = null
      ..savedLegAmount = null
      ..linkTo(main, item.linkType));
  }
  CompositeDraft next = CompositeDraft(
    compositePk: updatePredictableKey(draft.compositePk!),
    name: draft.name,
    note: draft.note,
    tagPks: [...draft.tagPks],
    personPks: [...draft.personPks],
    offWords: {...draft.offWords},
    walletPk: draft.walletPk,
    date: date,
    paid: false,
    methodAdded: draft.methodAdded,
    total: draft.total,
    source: draft.source,
    items: items,
    categoryPk: draft.categoryPk,
    subCategoryPk: draft.subCategoryPk,
    exchangeRate: draft.exchangeRate,
    exchangeRateCurrency: draft.exchangeRateCurrency,
    exchangeRateOrigin: draft.exchangeRateOrigin,
    currency: draft.currency,
    schedule: CompositeSchedule(
      type: schedule.type,
      reoccurrence: schedule.reoccurrence,
      periodLength: schedule.periodLength,
      repeatDay: repeatDayToStore(
          type: schedule.type, reoccurrence: schedule.reoccurrence, date: date, repeatDay: repeatDay),
      endDate: schedule.endDate,
      createdAnotherFutureTransaction: false,
      upcomingTransactionNotification: schedule.upcomingTransactionNotification,
    ),
  );
  toRateOfItsDay(next, account, copied: true);
  return next;
}

// Returns `schedule` for an occurrence that was due on `due` and is paid or skipped now.
CompositeSchedule finishedSchedule(CompositeSchedule schedule, DateTime due) => CompositeSchedule(
      type: schedule.type,
      reoccurrence: schedule.reoccurrence,
      periodLength: schedule.periodLength,
      repeatDay: schedule.repeatDay,
      endDate: schedule.endDate,
      createdAnotherFutureTransaction: true,
      originalDateDue: due,
      upcomingTransactionNotification: schedule.upcomingTransactionNotification,
    );

// The transaction that stands for a whole composite in the rules about the end of a series: it adds to a goal only
// when every expense and income item adds to it.
Transaction seriesOf(CompositeTransaction header, List<Transaction> items) {
  Set<String?> goals = {
    for (Transaction t in items)
      if (t.categoryFk != balanceCorrectionCategoryPk) t.objectiveFk
  };
  return wholeComposite(header, items)
      .copyWith(objectiveFk: Value(goals.length == 1 ? goals.single : null));
}

// Puts a composite back to what it was before a payment: its payment state, date and amounts, in both currencies.
// The items that the payment added go, and other changes since stay. `kept` says that its next occurrence stays, so
// that paying it again adds no second one.
Future<void> undoCompositePayment(FinanceDatabase db, CompositeDraft before,
    {required bool kept}) async {
  CompositeDraft? draft = await loadCompositeDraft(db, before.compositePk!);
  if (draft == null) return;
  Map<String?, CompositeItemDraft> old = {
    for (CompositeItemDraft item in before.items) item.transactionPk: item
  };
  draft.items.removeWhere((item) => !old.containsKey(item.transactionPk) && item.canBeRest);
  for (CompositeItemDraft item in draft.items) {
    CompositeItemDraft? was = old[item.transactionPk];
    if (was == null || was.isTransfer != item.isTransfer) continue;
    item
      ..kind = was.kind
      ..transfersIn = was.transfersIn
      ..amount = was.amount
      ..payment = was.payment
      ..unitPrice = was.unitPrice
      ..legAmount = was.savedLegAmount?.abs()
      ..unevenSides = was.unevenSides;
  }
  CompositeSchedule schedule = before.schedule;
  draft
    ..currency = before.currency
    ..total = before.total
    ..paid = before.paid
    ..skipPaid = before.skipPaid
    ..date = before.date
    ..schedule = CompositeSchedule(
      type: schedule.type,
      reoccurrence: schedule.reoccurrence,
      periodLength: schedule.periodLength,
      repeatDay: schedule.repeatDay,
      endDate: schedule.endDate,
      createdAnotherFutureTransaction: kept ? true : schedule.createdAnotherFutureTransaction,
      originalDateDue: schedule.originalDateDue,
      upcomingTransactionNotification: schedule.upcomingTransactionNotification,
    );
  await saveComposite(db, draft, keepEmptyRest: true);
}

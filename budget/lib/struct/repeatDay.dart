import 'dart:math';

import 'package:budget/database/tables.dart';

/// The day of the month that a monthly or yearly repeat falls on, the "repeat day".
///
/// A repeat day goes from 1 to 31, and a month that is too short for it uses its last day. 31 is
/// therefore the last day of every month. `transactions.repeat_day` stores the day when the
/// transaction's own date doesn't show it, and [followsDate] when it does. Null there means that the
/// day is not known: the row does not repeat by the month, or a version without the column wrote it.
///
/// The next transaction of a series stands for the whole series, so a new date moves the series. A
/// stored day therefore counts only while the date falls on it: on February 28 it can be 28 to 31, and
/// on February 26 it is always the 26th. A series on March 30 that the user moves to February 28 goes on
/// from the 28th, because its date alone showed the 30th. One on the last day of March stays on the last
/// day.

/// The repeat day that falls on the last day of every month.
const int lastDayOfMonthRepeatDay = 31;

/// The stored value of a repeat that falls on the day of the transaction's date.
const int followsDate = 0;

int daysInMonth(int year, int month) => DateTime(year, month + 1, 0).day;

/// Returns the date of [repeatDay] in the given month, with the time of day of [time]. [month] may lie
/// outside 1 to 12, like in Dart's DateTime.
DateTime repeatDateInMonth(int year, int month, int repeatDay, DateTime time) => DateTime(
      year,
      month,
      min(repeatDay, daysInMonth(year, month)),
      time.hour,
      time.minute,
      time.second,
      time.millisecond,
    );

/// Returns whether a repeat of [reoccurrence] falls on a day of the month.
bool usesRepeatDay(BudgetReoccurence? reoccurrence) =>
    reoccurrence == BudgetReoccurence.monthly || reoccurrence == BudgetReoccurence.yearly;

/// Returns whether a transaction of [type] repeats.
bool repeatsOnSchedule(TransactionSpecialType? type) =>
    type == TransactionSpecialType.subscription || type == TransactionSpecialType.repetitive;

/// Returns the repeat day of a transaction on [date] whose `repeat_day` is [stored]: the stored day, or
/// the day of [date] when none is stored or [date] does not fall on it.
int repeatDayOn(DateTime date, int? stored) {
  if (stored == null || stored == followsDate) return date.day;
  return min(stored, daysInMonth(date.year, date.month)) == date.day ? stored : date.day;
}

/// Returns the value to store in `repeat_day` for a transaction on [date] whose repeat falls on
/// [repeatDay], or on the day of [date] when [repeatDay] is null.
///
/// A day that [date] already shows is stored as [followsDate]. The last day of the month is always
/// stored for a monthly repeat, because April 30 can stand for the 30th too. Transactions without a
/// monthly or yearly repeat store nothing.
int? repeatDayToStore({
  required TransactionSpecialType? type,
  required BudgetReoccurence? reoccurrence,
  required DateTime date,
  required int? repeatDay,
}) {
  if (!repeatsOnSchedule(type) || !usesRepeatDay(reoccurrence)) return null;
  int day = repeatDayOn(date, repeatDay);
  if (day == lastDayOfMonthRepeatDay && reoccurrence == BudgetReoccurence.monthly) return day;
  return day == date.day ? followsDate : day;
}

/// Returns the repeat day of a saved transaction in the form that [repeatDayToStore] gives it. A
/// transaction on the 31st that was saved without one, such as an imported one, gets the last day.
int? repeatDayOf(Transaction transaction) => repeatDayToStore(
      type: transaction.type,
      reoccurrence: transaction.reoccurrence,
      date: transaction.dateCreated,
      repeatDay: transaction.repeatDay,
    );

/// Returns the repeat day of [transaction] when its date alone does not show it, or null when its repeat
/// falls on the day of the date.
int? chosenRepeatDayOf(Transaction transaction) {
  int? stored = repeatDayOf(transaction);
  return stored == followsDate ? null : stored;
}

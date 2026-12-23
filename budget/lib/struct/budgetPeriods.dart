import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/repeatDay.dart';

// The periods of a repeating budget, and of the cycles that the Summary page and the home screen
// widgets use. Period 0 begins on the budget's start date, and earlier periods have negative numbers.
// Each start is counted from the start date, so a month that lacks its day doesn't move the later ones.

/// Returns the first day of period [index] of [budget]. A monthly or yearly budget begins on the day of
/// its start date, or on the last day of a shorter month: from January 31, the next periods begin on
/// February 28 and March 31.
DateTime budgetPeriodStart(Budget budget, int index) {
  DateTime start = budget.startDate.justDay();
  int offset = index * budget.periodLength;
  switch (budget.reoccurrence) {
    case BudgetReoccurence.daily:
      return start.justDay(dayOffset: offset);
    case BudgetReoccurence.weekly:
      return start.justDay(dayOffset: offset * 7);
    case BudgetReoccurence.monthly:
      return repeatDateInMonth(start.year, start.month + offset, start.day, start);
    case BudgetReoccurence.yearly:
      return repeatDateInMonth(start.year + offset, start.month, start.day, start);
    case BudgetReoccurence.custom:
    case null:
      return start;
  }
}

/// Returns the number of the period of [budget] that contains [date]. Midnight between two periods
/// belongs to the earlier one. Only for a budget that repeats.
int budgetPeriodIndex(Budget budget, DateTime date) {
  DateTime start = budget.startDate;
  int units = switch (budget.reoccurrence) {
    BudgetReoccurence.daily => calendarDayDifference(start, date),
    BudgetReoccurence.weekly => calendarDayDifference(start, date) ~/ 7,
    BudgetReoccurence.monthly => (date.year - start.year) * 12 + date.month - start.month,
    BudgetReoccurence.yearly => date.year - start.year,
    BudgetReoccurence.custom || null => throw ArgumentError("The budget does not repeat"),
  };
  // The estimate is at most one or two periods off.
  int index = units ~/ budget.periodLength;
  while (!date.isAfter(budgetPeriodStart(budget, index))) index--;
  while (date.isAfter(budgetPeriodStart(budget, index + 1))) index++;
  return index;
}

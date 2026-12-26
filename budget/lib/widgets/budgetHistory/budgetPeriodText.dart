import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/budgetHistory.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' show BuildContext, Color, DateTimeRange;

/// Returns the color of a second line and of a value at the end of a row.
Color budgetSecondaryText(BuildContext context) =>
    getColor(context, "black").withValues(alpha: 0.7);

String _day(DateTime day, {bool includeYear = false}) =>
    getWordedDateShort(day, includeYear: includeYear, showTodayTomorrow: false);

/// Returns a day as "Dec 1", with its year when that is not this year.
String budgetDayText(DateTime day) => _day(day, includeYear: day.year != DateTime.now().year);

/// Returns a day as "Dec 1, 2026".
String budgetDayWithYear(DateTime day) => _day(day, includeYear: true);

/// Returns "Dec 1 – Dec 31, 2026", with both years when they differ, or one day alone. With [short], a
/// range that touches this year has no years.
String budgetRangeText(DateTimeRange range, {bool short = false}) {
  int thisYear = DateTime.now().year;
  if (short && (range.start.year == thisYear || range.end.year == thisYear)) {
    return range.start.justDay() == range.end.justDay()
        ? _day(range.end)
        : _day(range.start) + " – " + _day(range.end);
  }
  if (range.start.justDay() == range.end.justDay()) return budgetDayWithYear(range.end);
  return _day(range.start, includeYear: range.start.year != range.end.year) +
      " – " +
      budgetDayWithYear(range.end);
}

/// Returns the title of a period's card in History: its first day, or both days when it is shorter than
/// usual.
String budgetPeriodCardTitle(BudgetPeriod period) => period.isCut
    ? _day(period.range.start) + " – " + _day(period.range.end)
    : getWordedDateShortMore(period.range.start);

/// Returns the name of a period in a list: "January 2027" for a calendar month, "2027" for a calendar
/// year, else its days, as [budgetRangeText] writes them.
String budgetPeriodName(BudgetPeriod period, {bool short = false}) {
  DateTime start = period.range.start;
  DateTime end = period.range.end.justDay();
  String? locale = navigatorKey.currentContext?.locale.toString();
  if (start.day == 1 && end == DateTime(start.year, start.month + 1, 0)) {
    return DateFormat.yMMMM(locale).format(start).capitalizeFirst;
  }
  if (start.day == 1 && start.month == 1 && end == DateTime(start.year, 12, 31)) {
    return DateFormat.y(locale).format(start);
  }
  return budgetRangeText(period.range, short: short);
}

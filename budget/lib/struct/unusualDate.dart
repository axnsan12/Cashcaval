import 'dart:math';

import 'package:budget/functions.dart';

// A transaction's date that is far enough from today to be a mistake, such as a misread receipt.
enum UnusualDate { past, future }

// Returns `past` for a day more than one month before today, `future` for a day after today, and null
// for any other day. The time of day doesn't count.
UnusualDate? unusualDate(DateTime date, {DateTime? now}) {
  DateTime today = (now ?? DateTime.now()).justDay();
  DateTime day = date.justDay();
  if (day.isAfter(today)) return UnusualDate.future;
  // A month that is too short for today's day ends the month before on its last day.
  int daysInMonthBefore = DateTime(today.year, today.month, 0).day;
  DateTime monthAgo =
      DateTime(today.year, today.month - 1, min(today.day, daysInMonthBefore));
  return day.isBefore(monthAgo) ? UnusualDate.past : null;
}

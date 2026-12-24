import 'package:budget/functions.dart';
import 'package:budget/struct/unusualDate.dart';

// The purchase date of a scanned receipt. Two digits can be a day, a month or a year, so "26.12.23" is
// yesterday in one country and three years ago in another.

// Three numbers with the same separator between them, such as "23/12/26", "26.12.23." or "2026-12-23".
final RegExp _printedDate = RegExp(
    r"(?<!\d)(\d{4}|\d{1,2})( ?[./\- ] ?)(\d{1,2})\2(\d{4}|\d{1,2})(?![\d:])");

// Returns the days that `printed` can mean: in the user's own order first, then in the other orders. A
// year of four digits leaves only the orders that have the year in its place.
List<DateTime> receiptDateReadings(String printed, {required bool dayFirst}) {
  RegExpMatch? match = _printedDate.firstMatch(printed);
  if (match == null) return [];
  String first = match[1]!, middle = match[3]!, last = match[4]!;
  DateTime? day(String year, String month, String day) {
    if (year.length != 4 && year.length != 2) return null;
    if (month.length > 2 || day.length > 2) return null;
    int y = int.parse(year), m = int.parse(month), d = int.parse(day);
    if (year.length == 2) y += 2000;
    DateTime date = DateTime(y, m, d);
    return date.month == m && date.day == d ? date : null;
  }

  DateTime? dayMonthYear = day(last, middle, first);
  DateTime? monthDayYear = day(last, first, middle);
  return [
    ...(dayFirst ? [dayMonthYear, monthDayYear] : [monthDayYear, dayMonthYear]),
    day(first, middle, last),
  ].nonNulls.toSet().toList();
}

// Returns the purchase date for `read`, the date that Gemini returned, and `printed`, the text it read
// the date from. A date in the future, or of eleven months ago or more, gives way to another reading of
// the same digits that falls in the last month. Any other date stays, so an old receipt keeps its date.
// Without `printed`, the digits of `read` stand in for it.
DateTime likelyReceiptDate(
  DateTime read, {
  String? printed,
  required bool dayFirst,
  required DateTime now,
}) {
  // Mixing up a day and a year moves a date by a year, less a day at the least.
  DateTime longAgo = DateTime(now.year, now.month - 11, now.day);
  if (!read.isAfter(now.justDay()) && read.isAfter(longAgo)) return read;
  String two(int n) => (n % 100).toString().padLeft(2, "0");
  String y = two(read.year), m = two(read.month), d = two(read.day);
  List<String> texts = printed != null
      ? [printed]
      : [dayFirst ? "$d.$m.$y" : "$m.$d.$y", dayFirst ? "$m.$d.$y" : "$d.$m.$y", "$y.$m.$d"];
  for (String text in texts) {
    for (DateTime date in receiptDateReadings(text, dayFirst: dayFirst)) {
      if (unusualDate(date, now: now) == null) return date;
    }
  }
  return read;
}

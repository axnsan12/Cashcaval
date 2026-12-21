import 'package:easy_localization/easy_localization.dart';

/// The Date Format options, in the order the sheet lists them. The name is
/// stored in `dateFormat`.
enum DateFormatStyle { full, dateOnly, numeric, numericOnly }

/// The field orders offered under the Date Format options. The index is
/// stored in `dateOrder`.
enum DateOrder { localeDefault, monthDayYear, dayMonthYear }

/// The picker styles of Date & Time Picker Style. The index is stored in
/// `datePickerType` and `timePickerType`.
enum DatePickerStyle { calendar, scrollingList }

enum TimePickerStyle { clock, scrollingList }

DateFormatStyle dateFormatStyleOf(Map<String, dynamic> settings) {
  for (DateFormatStyle style in DateFormatStyle.values) {
    if (style.name == settings["dateFormat"]) return style;
  }
  return DateFormatStyle.full;
}

DateOrder dateOrderOf(Map<String, dynamic> settings) {
  dynamic index = settings["dateOrder"];
  if (index is int && index >= 0 && index < DateOrder.values.length)
    return DateOrder.values[index];
  return DateOrder.localeDefault;
}

DatePickerStyle datePickerStyleOf(Map<String, dynamic> settings) {
  return settings["datePickerType"] == DatePickerStyle.scrollingList.index
      ? DatePickerStyle.scrollingList
      : DatePickerStyle.calendar;
}

TimePickerStyle timePickerStyleOf(Map<String, dynamic> settings) {
  return settings["timePickerType"] == TimePickerStyle.scrollingList.index
      ? TimePickerStyle.scrollingList
      : TimePickerStyle.clock;
}

/// Returns "today", "yesterday" or "tomorrow" (translated) when [date] falls
/// on one of those days relative to [now], or null otherwise.
String? relativeDayLabel(DateTime date, DateTime now) {
  DateTime day = DateTime(date.year, date.month, date.day);
  if (day == DateTime(now.year, now.month, now.day)) return "today".tr();
  if (day == DateTime(now.year, now.month, now.day + 1)) return "tomorrow".tr();
  if (day == DateTime(now.year, now.month, now.day - 1))
    return "yesterday".tr();
  return null;
}

/// Returns the month and day of [date] in words, in [order]. The year follows
/// when it differs from [now]'s.
String wordedDate(
  DateTime date,
  DateTime now,
  DateOrder order, {
  String? locale,
}) {
  bool withYear = date.year != now.year;
  switch (order) {
    case DateOrder.localeDefault:
      return withYear
          ? DateFormat.yMMMMd(locale).format(date)
          : DateFormat.MMMMd(locale).format(date);
    case DateOrder.monthDayYear:
      return DateFormat(withYear ? "MMMM d, y" : "MMMM d", locale).format(date);
    case DateOrder.dayMonthYear:
      return DateFormat(withYear ? "d MMMM y" : "d MMMM", locale).format(date);
  }
}

/// Returns [date] as numbers with the year, in [order].
String numericDate(DateTime date, DateOrder order, {String? locale}) {
  switch (order) {
    case DateOrder.localeDefault:
      return DateFormat.yMd(locale).format(date);
    case DateOrder.monthDayYear:
      return DateFormat("MM/dd/y", locale).format(date);
    case DateOrder.dayMonthYear:
      return DateFormat("dd/MM/y", locale).format(date);
  }
}

/// Formats [date] for a date banner. Full and Numeric lead with "Today",
/// "Yesterday" or "Tomorrow" when they apply and with the weekday otherwise;
/// Date Only and Numeric Only show the date alone.
String formatDateLabel(
  DateTime date, {
  required DateTime now,
  required DateFormatStyle style,
  required DateOrder order,
  String? locale,
}) {
  String datePart =
      style == DateFormatStyle.full || style == DateFormatStyle.dateOnly
      ? wordedDate(date, now, order, locale: locale)
      : numericDate(date, order, locale: locale);
  if (style == DateFormatStyle.dateOnly ||
      style == DateFormatStyle.numericOnly) {
    return datePart;
  }
  String lead =
      relativeDayLabel(date, now) ?? DateFormat.EEEE(locale).format(date);
  return lead + ", " + datePart;
}

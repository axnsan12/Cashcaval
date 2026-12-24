import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding;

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

/// The regions where English writes the month first and intl has no locale of
/// their own for it.
const Set<String> _monthFirstRegions = {
  "US",
  "AS",
  "GU",
  "MH",
  "MP",
  "PH",
  "PR",
  "UM",
  "VI",
};

/// Returns the intl locale whose dates [DateOrder.localeDefault] follows, for
/// the app's [locale]. The app's English has no region, and intl reads that as
/// American English, which writes the month first. English therefore takes the
/// [region] of the phone's language setting. Every other language keeps its own
/// order.
String? defaultDateLocale(String? locale, {String? region}) {
  if (locale != "en") return locale;
  region ??= WidgetsBinding.instance.platformDispatcher.locale.countryCode;
  if (region == null || region == "" || _monthFirstRegions.contains(region)) {
    return locale;
  }
  for (String regional in ["en_$region", "en_GB"]) {
    if (DateFormat.localeExists(regional)) return regional;
  }
  return locale;
}

/// Returns whether a date in digits, such as 05/12/2026, has the day first: by
/// the Date Format setting's field order or, by default, as [locale] writes
/// dates. A locale that starts with the year decides by its month and day in
/// words.
bool prefersDayFirst(
  Map<String, dynamic> settings,
  String? locale, {
  String? region,
}) {
  switch (dateOrderOf(settings)) {
    case DateOrder.dayMonthYear:
      return true;
    case DateOrder.monthDayYear:
      return false;
    case DateOrder.localeDefault:
      try {
        String? dates = defaultDateLocale(locale, region: region);
        String numeric = DateFormat.yMd(dates).pattern ?? "";
        if (!numeric.startsWith("y")) return numeric.startsWith("d");
        return (DateFormat.MMMMd(dates).pattern ?? "").startsWith("d");
      } catch (e) {
        return false;
      }
  }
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
      String? dates = defaultDateLocale(locale);
      return withYear
          ? DateFormat.yMMMMd(dates).format(date)
          : DateFormat.MMMMd(dates).format(date);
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
      return DateFormat.yMd(defaultDateLocale(locale)).format(date);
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

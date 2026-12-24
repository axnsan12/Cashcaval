import 'dart:ui' show Locale;

import 'package:budget/functions.dart';
import 'package:budget/struct/dateFormats.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/util/scrollingPickers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'helpers/widget_harness.dart';

void main() {
  // A Monday. Untranslated keys come back as the key, so "Today" reads
  // "today" here.
  DateTime now = DateTime(2026, 12, 14, 9, 30);

  String label(
    DateTime date,
    DateFormatStyle style, [
    DateOrder order = DateOrder.localeDefault,
  ]) => formatDateLabel(date, now: now, style: style, order: order);

  group('formatDateLabel', () {
    test('each style for today', () {
      expect(label(now, DateFormatStyle.full), "today, December 14");
      expect(label(now, DateFormatStyle.dateOnly), "December 14");
      expect(label(now, DateFormatStyle.numeric), "today, 12/14/2026");
      expect(label(now, DateFormatStyle.numericOnly), "12/14/2026");
    });

    test(
      'yesterday and tomorrow lead too; other days lead with the weekday',
      () {
        expect(
          label(DateTime(2026, 12, 13), DateFormatStyle.full),
          "yesterday, December 13",
        );
        expect(
          label(DateTime(2026, 12, 15), DateFormatStyle.numeric),
          "tomorrow, 12/15/2026",
        );
        expect(
          label(DateTime(2026, 12, 9), DateFormatStyle.full),
          "Wednesday, December 9",
        );
        expect(
          label(DateTime(2026, 12, 9), DateFormatStyle.dateOnly),
          "December 9",
        );
      },
    );

    test('worded dates add the year outside the current one', () {
      expect(
        label(DateTime(2025, 3, 5), DateFormatStyle.full),
        "Wednesday, March 5, 2025",
      );
      expect(
        label(
          DateTime(2025, 3, 5),
          DateFormatStyle.dateOnly,
          DateOrder.dayMonthYear,
        ),
        "5 March 2025",
      );
    });

    test('the field order changes worded and numeric dates', () {
      DateTime date = DateTime(2026, 1, 5);
      expect(
        label(date, DateFormatStyle.dateOnly, DateOrder.monthDayYear),
        "January 5",
      );
      expect(
        label(date, DateFormatStyle.dateOnly, DateOrder.dayMonthYear),
        "5 January",
      );
      expect(
        label(date, DateFormatStyle.numericOnly, DateOrder.monthDayYear),
        "01/05/2026",
      );
      expect(
        label(date, DateFormatStyle.numericOnly, DateOrder.dayMonthYear),
        "05/01/2026",
      );
      expect(label(date, DateFormatStyle.numericOnly), "1/5/2026");
    });
  });

  group('the default order', () {
    setUpAll(() => initializeDateFormatting());

    test("in English follows the phone's region", () {
      expect(defaultDateLocale("en", region: "US"), "en");
      expect(defaultDateLocale("en", region: "PH"), "en");
      expect(defaultDateLocale("en", region: "IE"), "en_IE");
      // English has no dates of its own for these regions.
      expect(defaultDateLocale("en", region: "RO"), "en_GB");
      expect(defaultDateLocale("en", region: "DE"), "en_GB");
      // A phone or a browser whose language has no region.
      expect(defaultDateLocale("en", region: ""), "en");
    });

    test('in another language is the order of that language', () {
      expect(defaultDateLocale("ro", region: "US"), "ro");
      expect(defaultDateLocale("ja", region: "GB"), "ja");
      expect(defaultDateLocale(null, region: "RO"), isNull);
    });

    testWidgets('shows in the date labels and on the picker wheels', (
      tester,
    ) async {
      addTearDown(tester.platformDispatcher.clearLocaleTestValue);
      String shown(DateFormatStyle style, String locale) => formatDateLabel(
        DateTime(2025, 1, 5),
        now: now,
        style: style,
        order: DateOrder.localeDefault,
        locale: locale,
      );
      tester.platformDispatcher.localeTestValue = const Locale("en", "RO");
      expect(shown(DateFormatStyle.dateOnly, "en"), "5 January 2025");
      expect(shown(DateFormatStyle.numericOnly, "en"), "05/01/2025");
      expect(shown(DateFormatStyle.numericOnly, "ro"), "05.01.2025");
      expect(scrollingDateOrder(DateOrder.localeDefault, "en")?.name, "dmy");
      expect(scrollingDateOrder(DateOrder.monthDayYear, "en")?.name, "mdy");
      expect(scrollingDateOrder(DateOrder.localeDefault, "ro"), isNull);

      tester.platformDispatcher.localeTestValue = const Locale("en", "US");
      expect(shown(DateFormatStyle.dateOnly, "en"), "January 5, 2025");
      expect(shown(DateFormatStyle.numericOnly, "en"), "1/5/2025");
      expect(scrollingDateOrder(DateOrder.localeDefault, "en"), isNull);
    });
  });

  group('prefersDayFirst', () {
    setUpAll(() => initializeDateFormatting());

    test('follows the Date Format field order', () {
      expect(prefersDayFirst({"dateOrder": 2}, "en", region: "US"), isTrue);
      expect(prefersDayFirst({"dateOrder": 1}, "ro", region: "RO"), isFalse);
    });

    test('otherwise follows the language, and in English the region', () {
      bool dayFirst(String locale, String region) =>
          prefersDayFirst({"dateOrder": 0}, locale, region: region);
      expect(dayFirst("ro", "US"), isTrue);
      expect(dayFirst("en", "US"), isFalse);
      expect(dayFirst("en", "RO"), isTrue);
      expect(dayFirst("en", "GB"), isTrue);
      // These write numeric dates with the year first.
      expect(dayFirst("en", "ZA"), isTrue);
      expect(dayFirst("en", "CA"), isFalse);
      expect(dayFirst("ja", "JP"), isFalse);
    });
  });

  group('reading the settings', () {
    test('unknown or missing values fall back to the defaults', () {
      expect(dateFormatStyleOf({}), DateFormatStyle.full);
      expect(
        dateFormatStyleOf({"dateFormat": "something"}),
        DateFormatStyle.full,
      );
      expect(
        dateFormatStyleOf({"dateFormat": "numericOnly"}),
        DateFormatStyle.numericOnly,
      );
      expect(dateOrderOf({"dateOrder": 7}), DateOrder.localeDefault);
      expect(dateOrderOf({"dateOrder": 2}), DateOrder.dayMonthYear);
      expect(datePickerStyleOf({}), DatePickerStyle.calendar);
      expect(
        datePickerStyleOf({"datePickerType": 1}),
        DatePickerStyle.scrollingList,
      );
      expect(
        timePickerStyleOf({"timePickerType": 1}),
        TimePickerStyle.scrollingList,
      );
      expect(timePickerStyleOf({"timePickerType": 4}), TimePickerStyle.clock);
    });
  });

  group('automatic decimals', () {
    test('the last digits become the decimals', () {
      expect(autoDecimalAmount("123", 2), "1.23");
      expect(autoDecimalAmount("5", 2), "0.05");
      expect(autoDecimalAmount("007", 2), "0.07");
      expect(autoDecimalAmount("1", 3), "0.001");
      expect(autoDecimalAmount("100", 2), "1.00");
      expect(autoDecimalAmount("", 2), "");
      expect(autoDecimalAmount("000", 2), "");
      expect(autoDecimalAmount("123", 0), "123");
    });

    test('an existing amount gives its digits with every decimal place', () {
      expect(autoDecimalDigits("12.5", 2), "1250");
      expect(autoDecimalDigits("12", 2), "1200");
      expect(autoDecimalDigits("-0.05", 2), "005");
      expect(autoDecimalDigits("1.239", 2), "123");
      expect(autoDecimalDigits("", 2), "");
      expect(autoDecimalDigits("12.5", 0), "12");
    });

    test('typing after an amount shifts it one place', () {
      String typed = autoDecimalAmount(autoDecimalDigits("12.5", 2) + "3", 2);
      expect(typed, "125.03");
    });
  });

  group('percentage precision', () {
    test('rounds percentages to the chosen number of decimals', () async {
      await loadTestSettings({"percentagePrecision": 0});
      expect(convertToPercent(12.3456), "12%");
      await loadTestSettings({"percentagePrecision": 1});
      expect(convertToPercent(12.3456), "12.3%");
      await loadTestSettings({"percentagePrecision": 2});
      expect(convertToPercent(12.3456), "12.35%");
    });

    test('a tiny percentage reads as less than one without decimals', () async {
      await loadTestSettings({"percentagePrecision": 0});
      expect(convertToPercent(0.4, useLessThanZero: true), "< 1%");
    });
  });
}

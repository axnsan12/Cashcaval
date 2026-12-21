import 'package:budget/functions.dart';
import 'package:budget/struct/dateFormats.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:flutter_test/flutter_test.dart';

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

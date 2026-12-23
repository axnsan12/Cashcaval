import 'package:budget/database/tables.dart';
import 'package:budget/struct/repeatDay.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:flutter_test/flutter_test.dart';

const BudgetReoccurence monthly = BudgetReoccurence.monthly;
const BudgetReoccurence yearly = BudgetReoccurence.yearly;

/// Walks a series the way paying each occurrence does: each step reads only the date and the repeat
/// day that the step before it stored.
List<DateTime> payChain(
  DateTime start,
  int count, {
  BudgetReoccurence reoccurrence = monthly,
  int periodLength = 1,
  int? repeatDay,
}) {
  List<DateTime> dates = [start];
  int? stored = repeatDayToStore(
    type: TransactionSpecialType.repetitive,
    reoccurrence: reoccurrence,
    date: start,
    repeatDay: repeatDay,
  );
  while (dates.length < count) {
    DateTime from = dates.last;
    DateTime next = nextRepeatDate(from, reoccurrence, periodLength, repeatDay: stored);
    stored = repeatDayToStore(
      type: TransactionSpecialType.repetitive,
      reoccurrence: reoccurrence,
      date: next,
      repeatDay: repeatDayOn(from, stored),
    );
    dates.add(next);
  }
  return dates;
}

List<String> days(List<DateTime> dates) =>
    [for (DateTime d in dates) "${d.year}-${d.month}-${d.day}"];

void main() {
  group('a monthly series', () {
    test('on the 31st falls on the last day of every month', () {
      expect(days(payChain(DateTime(2027, 1, 31), 13)), [
        "2027-1-31", "2027-2-28", "2027-3-31", "2027-4-30", "2027-5-31", "2027-6-30", //
        "2027-7-31", "2027-8-31", "2027-9-30", "2027-10-31", "2027-11-30", "2027-12-31",
        "2028-1-31",
      ]);
    });

    test('on the 29th and the 30th comes back to its day after February', () {
      expect(days(payChain(DateTime(2027, 1, 30), 3)), ["2027-1-30", "2027-2-28", "2027-3-30"]);
      expect(days(payChain(DateTime(2028, 1, 30), 3)), ["2028-1-30", "2028-2-29", "2028-3-30"]);
      expect(days(payChain(DateTime(2027, 1, 29), 3)), ["2027-1-29", "2027-2-28", "2027-3-29"]);
      expect(days(payChain(DateTime(2028, 1, 29), 3)), ["2028-1-29", "2028-2-29", "2028-3-29"]);
    });

    test('on April 30 stays on the 30th unless the last day is chosen', () {
      expect(days(payChain(DateTime(2027, 4, 30), 3)), ["2027-4-30", "2027-5-30", "2027-6-30"]);
      expect(days(payChain(DateTime(2027, 4, 30), 3, repeatDay: 31)),
          ["2027-4-30", "2027-5-31", "2027-6-30"]);
    });

    test('keeps its day over ten years for every day and interval', () {
      for (int day = 1; day <= 31; day++) {
        for (int interval in [1, 2, 3, 5, 6, 12]) {
          DateTime start = DateTime(2027, 1, day, 9, 45);
          List<DateTime> chain = payChain(start, 120 ~/ interval, periodLength: interval);
          for (int i = 0; i < chain.length; i++) {
            expect(chain[i], repeatDateInMonth(2027, 1 + i * interval, day, start),
                reason: "day $day, every $interval months, occurrence $i");
          }
        }
      }
    });

    test('up to the 28th gives the dates that plain month arithmetic gives', () {
      for (int day = 1; day <= 28; day++) {
        DateTime from = DateTime(2027, 11, day, 23, 30);
        expect(nextRepeatDate(from, monthly, 3), DateTime(2028, 2, day, 23, 30));
      }
    });

    test('stores the day when the date does not show it, and that it follows the date otherwise', () {
      int? stored(DateTime date, int? day, [BudgetReoccurence reoccurrence = monthly]) =>
          repeatDayToStore(
            type: TransactionSpecialType.subscription,
            reoccurrence: reoccurrence,
            date: date,
            repeatDay: day,
          );
      expect(stored(DateTime(2027, 2, 28), 30), 30);
      expect(stored(DateTime(2027, 3, 30), 30), followsDate);
      expect(stored(DateTime(2027, 3, 15), null), followsDate);
      expect(stored(DateTime(2027, 3, 15), followsDate), followsDate);
      expect(stored(DateTime(2027, 3, 31), null), 31);
      expect(stored(DateTime(2027, 4, 30), 31), 31);
      expect(stored(DateTime(2027, 12, 31), 31, yearly), followsDate);
      expect(stored(DateTime(2027, 2, 28), 29, yearly), 29);
      expect(stored(DateTime(2027, 2, 28), 31, BudgetReoccurence.weekly), isNull);
      expect(
        repeatDayToStore(
          type: TransactionSpecialType.upcoming,
          reoccurrence: monthly,
          date: DateTime(2027, 3, 31),
          repeatDay: 31,
        ),
        isNull,
      );
    });
  });

  group('a yearly series', () {
    test('on February 29 uses February 28 between leap years', () {
      expect(days(payChain(DateTime(2028, 2, 29), 6, reoccurrence: yearly)), [
        "2028-2-29", "2029-2-28", "2030-2-28", "2031-2-28", "2032-2-29", "2033-2-28", //
      ]);
      expect(days(payChain(DateTime(2028, 2, 29), 3, reoccurrence: yearly, periodLength: 4)),
          ["2028-2-29", "2032-2-29", "2036-2-29"]);
      // 2100 is not a leap year.
      expect(days(payChain(DateTime(2096, 2, 29), 3, reoccurrence: yearly, periodLength: 4)),
          ["2096-2-29", "2100-2-28", "2104-2-29"]);
    });

    test('on February 28 moves to the 29th only when the last day is chosen', () {
      expect(days(payChain(DateTime(2027, 2, 28), 2, reoccurrence: yearly)),
          ["2027-2-28", "2028-2-28"]);
      expect(days(payChain(DateTime(2027, 2, 28), 3, reoccurrence: yearly, repeatDay: 31)),
          ["2027-2-28", "2028-2-29", "2029-2-28"]);
    });
  });

  group('a new date', () {
    DateTime next(DateTime from, int repeatDay, [int interval = 1]) =>
        nextRepeatDate(from, monthly, interval, repeatDay: repeatDay);

    test('that the stored day does not fall on moves the series', () {
      expect(next(DateTime(2027, 3, 10), 31), DateTime(2027, 4, 10));
      expect(next(DateTime(2027, 3, 10), 31, 3), DateTime(2027, 6, 10));
      expect(next(DateTime(2027, 3, 1), 31), DateTime(2027, 4, 1));
      expect(next(DateTime(2027, 2, 27), 30), DateTime(2027, 3, 27));
      expect(next(DateTime(2027, 3, 28), 30), DateTime(2027, 4, 28));
      expect(nextRepeatDate(DateTime(2029, 3, 1), yearly, 1, repeatDay: 29), DateTime(2030, 3, 1));
    });

    test('that is the last day of another month keeps the last day', () {
      expect(next(DateTime(2027, 4, 30), 31), DateTime(2027, 5, 31));
      expect(next(DateTime(2027, 2, 28), 30), DateTime(2027, 3, 30));
    });

    test('to February 28 moves a series on the 30th to the 28th, and leaves one on the last day', () {
      // In March, the date alone shows the 30th, so no day is stored.
      expect(next(DateTime(2027, 2, 28), followsDate), DateTime(2027, 3, 28));
      expect(next(DateTime(2027, 2, 28), 31), DateTime(2027, 3, 31));
    });

    test('is stored without the day that it does not fall on', () {
      int? stored(DateTime date, int day) => repeatDayToStore(
            type: TransactionSpecialType.repetitive,
            reoccurrence: monthly,
            date: date,
            repeatDay: day,
          );
      expect(stored(DateTime(2027, 2, 26), 31), followsDate);
      expect(stored(DateTime(2027, 3, 28), 30), followsDate);
      expect(stored(DateTime(2027, 4, 30), 31), 31);
      expect(stored(DateTime(2027, 2, 28), 29), 29);
    });

    test('is always followed by one date in the next month, on the same day or its last one', () {
      for (int repeatDay in [followsDate, 29, 30, 31]) {
        for (int i = 0; i < 800; i++) {
          DateTime from = DateTime(2027, 1, 1 + i);
          DateTime date = next(from, repeatDay);
          expect((date.year - from.year) * 12 + date.month - from.month, 1);
          int day = repeatDayOn(from, repeatDay);
          expect(date.day, day.clamp(1, daysInMonth(date.year, date.month)));
        }
      }
    });
  });

  test('the end date and the number of repeats follow the last day of the month', () {
    DateTime start = DateTime(2027, 1, 31, 18);
    DateTime? end(int count, {DateTime? from, int? repeatDay}) => repeatEndForCount(
          dateCreated: from ?? start,
          reoccurrence: monthly,
          periodLength: 1,
          count: count,
          repeatDay: repeatDay,
        );
    expect(end(2), DateTime(2027, 2, 28));
    expect(end(3), DateTime(2027, 3, 31));
    expect(end(3, from: DateTime(2027, 2, 28)), DateTime(2027, 4, 28));
    expect(end(3, from: DateTime(2027, 2, 28), repeatDay: 31), DateTime(2027, 4, 30));
    for (int count in [1, 2, 3, 14, 50]) {
      for (int? repeatDay in [null, 29, 30, 31]) {
        DateTime from = DateTime(2027, 2, 28, 18);
        expect(
          countTransactionOccurrences(
            type: TransactionSpecialType.subscription,
            reoccurrence: monthly,
            periodLength: 1,
            dateCreated: from,
            endDate: end(count, from: from, repeatDay: repeatDay),
            repeatDay: repeatDay,
          ),
          count,
        );
      }
    }
  });
}

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/budgetPeriods.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/periodHistory.dart';
import 'package:budget/struct/repeatDay.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' show DateTimeRange;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

Budget budgetFrom(
  DateTime start, {
  BudgetReoccurence reoccurrence = BudgetReoccurence.monthly,
  int periodLength = 1,
}) =>
    Budget(
      budgetPk: "b",
      name: "Groceries",
      amount: 500,
      startDate: start,
      endDate: start,
      income: false,
      archived: false,
      addedTransactionsOnly: false,
      periodLength: periodLength,
      reoccurrence: reoccurrence,
      dateCreated: start,
      pinned: false,
      order: 0,
      walletFk: "0",
      isAbsoluteSpendingLimit: false,
    );

String day(DateTime d) => "${d.year}-${d.month}-${d.day}";
String span(DateTimeRange range) => "${day(range.start)} to ${day(range.end)}";

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;

  setUp(() async {
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    await loadTestSettings();
  });
  tearDown(() => db.close());

  // The periods that contain each of the dates.
  List<String> periodsOf(Budget budget, List<DateTime> dates) =>
      [for (DateTime date in dates) span(getBudgetDate(budget, date))];

  test('a monthly budget from the 31st begins on the last day of a shorter month', () {
    expect(
      periodsOf(budgetFrom(DateTime(2027, 1, 31)), [
        DateTime(2027, 1, 31, 12),
        DateTime(2027, 2, 27, 23, 59),
        DateTime(2027, 2, 28, 0, 0, 1),
        DateTime(2027, 3, 2, 12),
        DateTime(2027, 3, 30, 12),
        DateTime(2027, 3, 31, 12),
        DateTime(2027, 5, 1, 12),
        DateTime(2028, 2, 29, 12),
      ]),
      [
        "2027-1-31 to 2027-2-27",
        "2027-1-31 to 2027-2-27",
        "2027-2-28 to 2027-3-30",
        "2027-2-28 to 2027-3-30",
        "2027-2-28 to 2027-3-30",
        "2027-3-31 to 2027-4-29",
        "2027-4-30 to 2027-5-30",
        "2028-2-29 to 2028-3-30",
      ],
    );
  });

  test('the 29th and the 30th come back to their day after February', () {
    expect(
      periodsOf(budgetFrom(DateTime(2027, 1, 30)),
          [DateTime(2027, 2, 10), DateTime(2027, 3, 10), DateTime(2027, 4, 10)]),
      ["2027-1-30 to 2027-2-27", "2027-2-28 to 2027-3-29", "2027-3-30 to 2027-4-29"],
    );
    expect(
      periodsOf(budgetFrom(DateTime(2028, 1, 29)), [DateTime(2028, 2, 10), DateTime(2028, 3, 10)]),
      ["2028-1-29 to 2028-2-28", "2028-2-29 to 2028-3-28"],
    );
  });

  test('periods before the start date keep the day too', () {
    expect(
      periodsOf(budgetFrom(DateTime(2027, 3, 31)),
          [DateTime(2027, 3, 1), DateTime(2027, 2, 1), DateTime(2026, 11, 30, 12)]),
      ["2027-2-28 to 2027-3-30", "2027-1-31 to 2027-2-27", "2026-11-30 to 2026-12-30"],
    );
  });

  test('budgets of several months and of years count from the start date', () {
    expect(
      periodsOf(budgetFrom(DateTime(2026, 11, 30), periodLength: 3),
          [DateTime(2027, 1, 10), DateTime(2027, 3, 1), DateTime(2027, 6, 1)]),
      ["2026-11-30 to 2027-2-27", "2027-2-28 to 2027-5-29", "2027-5-30 to 2027-8-29"],
    );
    expect(
      periodsOf(budgetFrom(DateTime(2028, 2, 29), reoccurrence: BudgetReoccurence.yearly), [
        DateTime(2028, 6, 1),
        DateTime(2029, 6, 1),
        DateTime(2032, 2, 28, 12),
        DateTime(2032, 2, 29, 12),
      ]),
      [
        "2028-2-29 to 2029-2-27",
        "2029-2-28 to 2030-2-27",
        "2031-2-28 to 2032-2-28",
        "2032-2-29 to 2033-2-27",
      ],
    );
  });

  test('budgets that begin by the 28th, weekly and daily ones', () {
    expect(periodsOf(budgetFrom(DateTime(2027, 1, 1)), [DateTime(2027, 2, 1, 0, 0, 1)]),
        ["2027-2-1 to 2027-2-28"]);
    expect(periodsOf(budgetFrom(DateTime(2027, 1, 28)), [DateTime(2027, 3, 1)]),
        ["2027-2-28 to 2027-3-27"]);
    expect(
      periodsOf(
          budgetFrom(DateTime(2027, 1, 31),
              reoccurrence: BudgetReoccurence.weekly, periodLength: 2),
          [DateTime(2027, 2, 14, 12), DateTime(2027, 1, 30, 12)]),
      ["2027-2-14 to 2027-2-27", "2027-1-17 to 2027-1-30"],
    );
    expect(
      periodsOf(
          budgetFrom(DateTime(2027, 1, 31),
              reoccurrence: BudgetReoccurence.daily, periodLength: 10),
          [DateTime(2027, 2, 10, 12)]),
      ["2027-2-10 to 2027-2-19"],
    );
  });

  test('every start day keeps its day over ten years, without gaps or overlaps', () {
    for (int startDay = 1; startDay <= 31; startDay++) {
      for (int months in [1, 2, 5]) {
        Budget budget = budgetFrom(DateTime(2028, 1, startDay), periodLength: months);
        for (int index = -60 ~/ months; index < 60 ~/ months; index++) {
          DateTime start = budgetPeriodStart(budget, index);
          expect(start, repeatDateInMonth(2028, 1 + index * months, startDay, DateTime(2028)));
          DateTime lastMoment = budgetPeriodStart(budget, index + 1).subtract(Duration(seconds: 1));
          expect(budgetPeriodIndex(budget, start.add(Duration(seconds: 1))), index);
          expect(budgetPeriodIndex(budget, lastMoment), index);
        }
      }
    }
  });

  group('past periods', () {
    // The periods that the budget page, its graph and the history list, newest first.
    List<DateTimeRange> past(Budget budget, DateTime from, int count) => [
          for (int index = 0; index < count; index++)
            getBudgetDate(budget, getDatePastToDetermineBudgetDate(index, budget, from: from)),
        ];

    test('follow each other for every start day, seen from any day', () {
      for (int startDay in [1, 15, 28, 29, 30, 31]) {
        Budget budget = budgetFrom(DateTime(2027, 1, startDay));
        for (int i = 0; i < 430; i++) {
          DateTime from = DateTime(2027, 1, 1 + i, 13);
          // The days around the ends of months, and one in the middle.
          if (from.day > 2 && from.day < 28 && from.day != 15) continue;
          List<DateTimeRange> periods = past(budget, from, 4);
          expect(periods.first, getBudgetDate(budget, from));
          for (int index = 1; index < periods.length; index++) {
            expect(periods[index].end.justDay(dayOffset: 1), periods[index - 1].start,
                reason: "start day $startDay from $from");
          }
        }
      }
    });

    test('of a budget from the 1st, seen on March 31, include February', () {
      expect(past(budgetFrom(DateTime(2027, 1, 1)), DateTime(2027, 3, 31, 13), 3).map(span),
          ["2027-3-1 to 2027-3-31", "2027-2-1 to 2027-2-28", "2027-1-1 to 2027-1-31"]);
    });

    test('of yearly budgets are right around February 29', () {
      expect(
        past(budgetFrom(DateTime(2028, 2, 29), reoccurrence: BudgetReoccurence.yearly),
                DateTime(2029, 2, 28, 13), 3)
            .map(span),
        ["2029-2-28 to 2030-2-27", "2028-2-29 to 2029-2-27", "2027-2-28 to 2028-2-28"],
      );
      expect(
        past(budgetFrom(DateTime(2027, 3, 1), reoccurrence: BudgetReoccurence.yearly),
                DateTime(2028, 2, 29, 13), 2)
            .map(span),
        ["2027-3-1 to 2028-2-29", "2026-3-1 to 2027-2-28"],
      );
    });

    test('begin with the day of the date itself, which marks today', () {
      Budget budget = budgetFrom(DateTime(2027, 1, 31));
      expect(getDatePastToDetermineBudgetDate(0, budget, from: DateTime(2027, 3, 12, 13)),
          DateTime(2027, 3, 12, 0, 0, 1));
      expect(getDatePastToDetermineBudgetDate(1, budget, from: DateTime(2027, 3, 12, 13)),
          DateTime(2027, 1, 31, 0, 0, 1));
    });
  });

  test('the Summary page history of a cycle from the 31st uses the last days', () async {
    await loadTestSettings({
      "cyclePeriodLength": 1,
      "cycleReoccurrence": BudgetReoccurence.monthly.index,
      "cycleStartDate": DateTime(2026, 1, 31).toString(),
    });
    List<DateTimeRange> ranges = historyPeriodRanges(14);
    for (int i = 0; i < ranges.length; i++) {
      DateTime start = ranges[i].start;
      expect(start.day, daysInMonth(start.year, start.month));
      if (i > 0) expect(ranges[i].end.justDay(dayOffset: 1), ranges[i - 1].start);
    }
  });
}

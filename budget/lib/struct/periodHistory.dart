import 'dart:math';

import 'package:budget/functions.dart';
import 'package:budget/widgets/periodCyclePicker.dart';
import 'package:flutter/material.dart';

// Period math for the History tab of the Summary page. Every list of periods
// runs newest first: index 0 is the period that contains today.

/// Most periods the History tab shows before the user asks for more.
const int maxDefaultHistoryPeriods = 24;

/// Fewest periods the History tab shows; the chart needs two points.
const int minHistoryPeriodsLoaded = 2;

/// Returns [value], raised to [minHistoryPeriodsLoaded] when it is lower.
int clampHistoryPeriodsLoaded(int value) => max(minHistoryPeriodsLoaded, value);

/// Returns how many periods the History tab shows before the user picks a
/// number: every period after the one that holds [firstTransaction], up to
/// [maxDefaultHistoryPeriods]. The first period is left out because it usually
/// covers only the days since the user started.
int defaultHistoryPeriods(
  DateTime? firstTransaction, {
  String cycleSettingsExtension = "",
}) {
  if (firstTransaction == null) return minHistoryPeriodsLoaded;
  List<DateTimeRange> periods = historyPeriodRanges(
    maxDefaultHistoryPeriods,
    cycleSettingsExtension: cycleSettingsExtension,
  );
  return clampHistoryPeriodsLoaded(
    periods
        .where((period) => period.start.justDay().isAfter(firstTransaction))
        .length,
  );
}

/// Returns how many periods the load more buttons add.
int historyPeriodsLoadStep({required bool fullScreen}) => fullScreen ? 5 : 3;

/// Returns the [count] most recent periods of the cycle that
/// [cycleSettingsExtension] names, newest first.
List<DateTimeRange> historyPeriodRanges(
  int count, {
  String cycleSettingsExtension = "",
}) {
  return [
    for (int index = 0; index < count; index++)
      getCycleDateTimeRange(
        cycleSettingsExtension,
        currentDate: getCycleDatePastToDetermineBudgetDate(
          cycleSettingsExtension,
          index,
        ),
      ),
  ];
}

/// Returns the span from the start of the oldest period of [periods] to the
/// end of the newest, or null when [periods] is empty.
DateTimeRange? loadedPeriodsRange(List<DateTimeRange> periods) {
  if (periods.isEmpty) return null;
  return DateTimeRange(start: periods.last.start, end: periods.first.end);
}

/// Returns true once the last day of [period] lies before the day of [now].
bool periodIsCompleted(DateTimeRange period, DateTime now) {
  return now.justDay().isAfter(period.end.justDay());
}

/// Returns true when [netTotal] rounds to zero.
bool periodNetTotalIsZero(double netTotal) {
  return netTotal.abs() < 0.000001;
}

/// Totals of the periods the History tab shows.
class PeriodHistoryStats {
  const PeriodHistoryStats({
    required this.total,
    required this.average,
    required this.averagedPeriods,
  });

  /// Sum of the net totals of every loaded period, the running one included.
  final double total;

  /// Mean net total of the completed periods whose net total is not zero.
  /// It is 0 when no period qualifies.
  final double average;

  /// Number of periods that went into [average].
  final int averagedPeriods;
}

/// Returns the total and the average of [netTotals], where each net total
/// belongs to the period at the same index of [periods]. The average leaves
/// out the periods that are still running on [now] and the periods whose net
/// total is zero.
PeriodHistoryStats computePeriodHistoryStats({
  required List<DateTimeRange> periods,
  required List<double> netTotals,
  required DateTime now,
}) {
  double total = 0;
  double averagedSum = 0;
  int averagedPeriods = 0;
  for (int i = 0; i < netTotals.length; i++) {
    double netTotal = netTotals[i];
    total += netTotal;
    if (i >= periods.length) continue;
    if (periodIsCompleted(periods[i], now) == false) continue;
    if (periodNetTotalIsZero(netTotal)) continue;
    averagedSum += netTotal;
    averagedPeriods++;
  }
  return PeriodHistoryStats(
    total: total,
    average: averagedPeriods == 0 ? 0 : averagedSum / averagedPeriods,
    averagedPeriods: averagedPeriods,
  );
}

/// Returns the running totals of [perPeriod], newest first. Each entry is
/// [totalBefore], the total of everything before the oldest period, plus the
/// totals of its own period and every older one.
List<double> cumulativePeriodTotals(
  List<double> perPeriod,
  double totalBefore,
) {
  List<double> cumulative = List.filled(perPeriod.length, 0);
  double runningTotal = totalBefore;
  for (int i = perPeriod.length - 1; i >= 0; i--) {
    runningTotal += perPeriod[i];
    cumulative[i] = runningTotal;
  }
  return cumulative;
}

import 'dart:math' as math;

/// The amounts a Calendar cell shows. The index is the value stored in
/// `calendarDayTotalType`, in the order of Cashew's dropdown.
enum CalendarDayTotalType { hide, dayTotal, incomeAndExpenses, netTotal }

/// Returns the Calendar's Day Total mode from [settings]. A missing or
/// unknown value reads as Day Total.
CalendarDayTotalType calendarDayTotalTypeOf(Map<String, dynamic> settings) {
  dynamic value = settings["calendarDayTotalType"];
  int? index = value is int ? value : int.tryParse(value.toString());
  if (index == null ||
      index < 0 ||
      index >= CalendarDayTotalType.values.length) {
    return CalendarDayTotalType.dayTotal;
  }
  return CalendarDayTotalType.values[index];
}

/// The value of `calendarMonthlySpendingSummary` that hides the cash flow
/// banner.
const int calendarMonthlySummaryHidden = 0;

/// The value of `calendarMonthlySpendingSummary` that shows the cash flow
/// banner.
const int calendarMonthlySummaryCashFlow = 2;

/// Returns whether the Calendar shows its cash flow banner. Every value except
/// [calendarMonthlySummaryHidden] shows it.
bool showCalendarMonthlySummary(Map<String, dynamic> settings) {
  return settings["calendarMonthlySpendingSummary"] !=
      calendarMonthlySummaryHidden;
}

/// Returns the weekday of the first column, 0 for Sunday to 6 for Saturday.
/// A [setting] of -1, or one that is not a weekday, follows
/// [localeFirstDayIndex].
int calendarFirstWeekday(dynamic setting, int localeFirstDayIndex) {
  int? value = setting is int ? setting : int.tryParse(setting.toString());
  if (value == null || value < 0 || value > 6) return localeFirstDayIndex % 7;
  return value;
}

/// Returns the weekday of [date], 0 for Sunday to 6 for Saturday.
int sundayBasedWeekday(DateTime date) => date.weekday % 7;

/// Returns the weekday of each column, 0 for Sunday to 6 for Saturday, for a
/// week that starts on [firstWeekday].
List<int> calendarWeekdayColumns(int firstWeekday) {
  return [for (int i = 0; i < 7; i++) (firstWeekday + i) % 7];
}

/// Returns how many blank cells come before the 1st of [month] in a week that
/// starts on [firstWeekday].
int leadingBlankDays(DateTime month, int firstWeekday) {
  int weekdayOfFirst = sundayBasedWeekday(DateTime(month.year, month.month));
  return (weekdayOfFirst - firstWeekday + 7) % 7;
}

/// Returns the cells of [month], row by row: null for each leading blank, each
/// day at midnight, then null until the last row is full.
List<DateTime?> calendarMonthCells(DateTime month, int firstWeekday) {
  int daysInMonth = DateTime(month.year, month.month + 1, 0).day;
  List<DateTime?> cells = [
    for (int i = 0; i < leadingBlankDays(month, firstWeekday); i++) null,
    for (int day = 1; day <= daysInMonth; day++)
      DateTime(month.year, month.month, day),
  ];
  while (cells.length % 7 != 0) {
    cells.add(null);
  }
  return cells;
}

/// The category key of balance corrections. Transfers use it too.
const String calendarBalanceCorrectionCategoryPk = "0";

/// One transaction, with the fields the Calendar's totals read.
class CalendarTransactionRow {
  const CalendarTransactionRow({
    required this.date,
    required this.amount,
    required this.walletFk,
    required this.categoryFk,
    required this.paid,
  });

  final DateTime date;
  final double amount;
  final String walletFk;
  final String categoryFk;
  final bool paid;
}

/// The totals of one day, in the primary currency.
class CalendarDayTotal {
  CalendarDayTotal({
    this.income = 0,
    this.expense = 0,
    this.correction = 0,
    this.count = 0,
  });

  /// Paid income, without balance corrections.
  double income;

  /// Paid expenses, without balance corrections. Zero or negative.
  double expense;

  /// Paid balance corrections and transfers.
  double correction;

  /// Every transaction of the day, paid or not.
  int count;

  /// Income minus expenses, the Day Total.
  double get total => income + expense;

  /// The change of the running total over the day, balance corrections
  /// included.
  double get net => income + expense + correction;

  /// The day's spending as a positive number.
  double get spent => -expense;
}

/// Groups [rows] by local day. Each paid amount is multiplied by
/// [ratioToPrimary] of its account before it is added.
Map<DateTime, CalendarDayTotal> groupCalendarDayTotals(
  Iterable<CalendarTransactionRow> rows,
  double Function(String walletFk) ratioToPrimary,
) {
  Map<DateTime, CalendarDayTotal> days = {};
  for (CalendarTransactionRow row in rows) {
    DateTime day = DateTime(row.date.year, row.date.month, row.date.day);
    CalendarDayTotal total = days.putIfAbsent(day, () => CalendarDayTotal());
    total.count++;
    if (row.paid == false) continue;
    double amount = row.amount * ratioToPrimary(row.walletFk);
    if (row.categoryFk == calendarBalanceCorrectionCategoryPk) {
      total.correction += amount;
    } else if (amount < 0) {
      total.expense += amount;
    } else {
      total.income += amount;
    }
  }
  return days;
}

/// The income and expenses of a month.
class CalendarMonthTotals {
  const CalendarMonthTotals({required this.income, required this.expense});

  final double income;
  final double expense;

  double get net => income + expense;
}

/// Adds up the income and expenses of [days].
CalendarMonthTotals calendarMonthTotals(Iterable<CalendarDayTotal> days) {
  double income = 0;
  double expense = 0;
  for (CalendarDayTotal day in days) {
    income += day.income;
    expense += day.expense;
  }
  return CalendarMonthTotals(income: income, expense: expense);
}

/// Returns the running total at the end of each day of [month]. It starts at
/// [netBefore], the total before the 1st, and adds each day's net.
Map<DateTime, double> calendarRunningNet(
  DateTime month,
  Map<DateTime, CalendarDayTotal> days,
  double netBefore,
) {
  Map<DateTime, double> running = {};
  double total = netBefore;
  int daysInMonth = DateTime(month.year, month.month + 1, 0).day;
  for (int dayNumber = 1; dayNumber <= daysInMonth; dayNumber++) {
    DateTime day = DateTime(month.year, month.month, dayNumber);
    total += days[day]?.net ?? 0;
    running[day] = total;
  }
  return running;
}

/// One amount line of a Calendar cell.
class CalendarAmountLine {
  const CalendarAmountLine(this.amount, {this.signed = false});

  final double amount;

  /// Whether the line shows a minus sign for a negative amount.
  final bool signed;

  @override
  bool operator ==(Object other) =>
      other is CalendarAmountLine &&
      other.amount == amount &&
      other.signed == signed;

  @override
  int get hashCode => Object.hash(amount, signed);

  @override
  String toString() => "CalendarAmountLine($amount, signed: $signed)";
}

/// Returns the amount lines of a cell in the mode [type]. [day] is null for a
/// day without transactions; [runningNet] is the day's running total and is
/// only read by Net Total.
List<CalendarAmountLine> calendarCellAmounts(
  CalendarDayTotalType type,
  CalendarDayTotal? day,
  double? runningNet,
) {
  switch (type) {
    case CalendarDayTotalType.hide:
      return [];
    case CalendarDayTotalType.dayTotal:
      return [CalendarAmountLine(day?.total ?? 0)];
    case CalendarDayTotalType.incomeAndExpenses:
      List<CalendarAmountLine> lines = [
        if ((day?.income ?? 0) != 0) CalendarAmountLine(day!.income),
        if ((day?.expense ?? 0) != 0) CalendarAmountLine(day!.expense),
      ];
      return lines.isEmpty ? [CalendarAmountLine(0)] : lines;
    case CalendarDayTotalType.netTotal:
      return [CalendarAmountLine(runningNet ?? 0, signed: true)];
  }
}

/// Returns the opacity of the expense colour over a cell. A day without
/// spending gets 0. Otherwise the opacity grows with [spent] relative to the
/// month's largest spending day [maxSpent], from [minimum] up to [maximum].
double calendarTintOpacity(
  double spent,
  double maxSpent, {
  double minimum = 0.1,
  double maximum = 0.25,
}) {
  if (spent <= 0 || maxSpent <= 0) return 0;
  return math.max(minimum, maximum * math.min(1, spent / maxSpent));
}

/// Returns the largest spending of [days], or 0 when nothing was spent.
double calendarMaxSpent(Iterable<CalendarDayTotal> days) {
  double max = 0;
  for (CalendarDayTotal day in days) {
    if (day.spent > max) max = day.spent;
  }
  return max;
}

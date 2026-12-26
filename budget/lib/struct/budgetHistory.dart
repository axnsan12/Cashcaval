import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/settingsTables.dart' show dayOf;
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show mapEquals, setEquals;
import 'package:flutter/material.dart' show DateTimeRange;

// The values that a budget has in each of its periods (docs/features/budget-history.md §7). The
// budget's row and its category limits hold the values of the last periods, the ones without an end.
// BudgetSpans holds the values of the periods before.

/// A group of a budget's values that belong to a period and change together.
enum BudgetField {
  // The amount and the account whose currency it is in.
  limit,
  income,
  // The start day, the length and the unit of the periods.
  schedule,
  accounts,
  // The included and the excluded categories. A budget has only one of the two lists.
  categories,
  types,
  // Whether the category limits are amounts or percentages.
  limitType,
}

DateTime _firstMoment(DateTime day) => DateTime(day.year, day.month, day.day, 0, 0, 1);

DateTimeRange _uncutPeriod(Budget values, DateTime day) => getBudgetDate(values, _firstMoment(day));

bool budgetRepeats(Budget budget) =>
    budget.reoccurrence != null && budget.reoccurrence != BudgetReoccurence.custom;

/// Whether two budgets have the same periods. The start dates can differ: a monthly budget from
/// January 1 has the periods of one from February 1.
bool sameBudgetSchedule(Budget a, Budget b) {
  if (a.reoccurrence != b.reoccurrence || a.periodLength != b.periodLength) return false;
  DateTime startA = a.startDate.justDay();
  DateTime startB = b.startDate.justDay();
  if (startA == startB) return !budgetRepeats(a) ? a.endDate == b.endDate : true;
  if (!budgetRepeats(a)) return false;
  return _uncutPeriod(a, startB).start == startB && _uncutPeriod(b, startA).start == startA;
}

bool _sameSet<T>(List<T>? a, List<T>? b) => setEquals((a ?? []).toSet(), (b ?? []).toSet());

/// Returns the groups of values in which two versions of a budget differ. No list and an empty list of
/// accounts or categories mean the same: all of them.
Set<BudgetField> changedBudgetFields(Budget a, Budget b) => {
  if (a.amount != b.amount || a.walletFk != b.walletFk) BudgetField.limit,
  if (a.income != b.income) BudgetField.income,
  if (!sameBudgetSchedule(a, b)) BudgetField.schedule,
  if (!_sameSet(a.walletFks, b.walletFks)) BudgetField.accounts,
  if (!_sameSet(a.categoryFks, b.categoryFks) ||
      !_sameSet(a.categoryFksExclude, b.categoryFksExclude))
    BudgetField.categories,
  if ((a.budgetTransactionFilters == null) != (b.budgetTransactionFilters == null) ||
      !_sameSet(a.budgetTransactionFilters, b.budgetTransactionFilters))
    BudgetField.types,
  if (a.isAbsoluteSpendingLimit != b.isAbsoluteSpendingLimit) BudgetField.limitType,
};

/// Returns [to] with the values of [from] in the groups [fields].
Budget copyBudgetFields(Budget to, {required Budget from, required Set<BudgetField> fields}) {
  bool has(BudgetField field) => fields.contains(field);
  return to.copyWith(
    amount: has(BudgetField.limit) ? from.amount : null,
    walletFk: has(BudgetField.limit) ? from.walletFk : null,
    income: has(BudgetField.income) ? from.income : null,
    startDate: has(BudgetField.schedule) ? from.startDate : null,
    periodLength: has(BudgetField.schedule) ? from.periodLength : null,
    reoccurrence: has(BudgetField.schedule) ? Value(from.reoccurrence) : const Value.absent(),
    walletFks: has(BudgetField.accounts) ? Value(from.walletFks) : const Value.absent(),
    categoryFks: has(BudgetField.categories) ? Value(from.categoryFks) : const Value.absent(),
    categoryFksExclude: has(BudgetField.categories)
        ? Value(from.categoryFksExclude)
        : const Value.absent(),
    budgetTransactionFilters: has(BudgetField.types)
        ? Value(from.budgetTransactionFilters)
        : const Value.absent(),
    isAbsoluteSpendingLimit: has(BudgetField.limitType) ? from.isAbsoluteSpendingLimit : null,
  );
}

Budget _withSpanValues(Budget budget, BudgetSpan span) => budget.copyWith(
  amount: span.amount,
  walletFk: span.walletFk,
  income: span.income,
  startDate: span.startDate,
  periodLength: span.periodLength,
  reoccurrence: Value(span.reoccurrence),
  walletFks: Value(span.walletFks),
  categoryFks: Value(span.categoryFks),
  categoryFksExclude: Value(span.categoryFksExclude),
  budgetTransactionFilters: Value(span.budgetTransactionFilters),
  isAbsoluteSpendingLimit: span.isAbsoluteSpendingLimit,
);

// The values of a budget in the days before `untilDay`, back to the `untilDay` of the stretch before
// it. The last stretch has no `untilDay`: it is the budget's row.
class _Stretch {
  _Stretch(this.untilDay, this.values, List<SpanCategoryLimit> limits)
    : limits = {for (SpanCategoryLimit limit in limits) limit.categoryFk: limit};

  final String? untilDay;
  final Budget values;
  final Map<String, SpanCategoryLimit> limits;

  _Stretch copyWith({String? untilDay, Budget? values, Iterable<SpanCategoryLimit>? limits}) =>
      _Stretch(untilDay ?? this.untilDay, values ?? this.values, [
        ...(limits ?? this.limits.values),
      ]);

  bool hasSameValues(_Stretch other) =>
      changedBudgetFields(values, other.values).isEmpty && mapEquals(limits, other.limits);
}

/// A period of a budget with the values that it has.
class BudgetPeriod {
  BudgetPeriod._(this._history, this.range, this._index, {this.isCut = false});

  final BudgetHistory _history;
  final int _index;

  /// The first and the last day.
  final DateTimeRange range;

  /// Whether the period is shorter than usual, because the budget got other periods inside it.
  final bool isCut;

  _Stretch get _stretch => _history._stretches[_index];

  /// The budget with the values of this period. Only for reading: saving it would give the budget's
  /// row the values of the past.
  Budget get values => _stretch.values;

  /// The category limits of a period that has values of its own, or null for the ones of the budget's
  /// row, which category_budget_limits holds.
  List<CategoryBudgetLimit>? get ownCategoryLimits =>
      _stretch.untilDay == null ? null : categoryLimits;

  List<CategoryBudgetLimit> get categoryLimits => [
    for (SpanCategoryLimit limit in _stretch.limits.values)
      CategoryBudgetLimit(
        categoryLimitPk: "${_stretch.untilDay}:${limit.categoryFk}",
        categoryFk: limit.categoryFk,
        budgetFk: _history.budget.budgetPk,
        amount: limit.amount,
        walletFk: limit.walletFk,
      ),
  ];

  CategoryBudgetLimit? limitOf(String categoryPk) =>
      categoryLimits.where((limit) => limit.categoryFk == categoryPk).firstOrNull;

  /// Returns the category total of a query with the limit of this period. The queries join the limits
  /// of the budget's row.
  CategoryWithTotal withOwnLimit(CategoryWithTotal total) => ownCategoryLimits == null
      ? total
      : CategoryWithTotal(
          category: total.category,
          total: total.total,
          transactionCount: total.transactionCount,
          categoryBudgetLimit: limitOf(total.category.categoryPk),
        );

  bool contains(DateTime day) =>
      !day.justDay().isBefore(range.start.justDay()) && !day.justDay().isAfter(range.end.justDay());

  @override
  bool operator ==(Object other) =>
      other is BudgetPeriod && other.range == range && other._index == _index;

  @override
  int get hashCode => Object.hash(range, _index);
}

/// One difference between two periods next to each other.
class BudgetDifference {
  const BudgetDifference(this.field, this.before, this.after)
    : categoryFk = null,
      limitBefore = null,
      limitAfter = null;

  const BudgetDifference.categoryLimit(
    this.before,
    this.after,
    String this.categoryFk,
    this.limitBefore,
    this.limitAfter,
  ) : field = null;

  // Null for the limit of the category `categoryFk`.
  final BudgetField? field;
  final Budget before;
  final Budget after;
  final String? categoryFk;
  // Null where the category has no limit.
  final SpanCategoryLimit? limitBefore;
  final SpanCategoryLimit? limitAfter;
}

/// The periods of a budget, each with its own values.
class BudgetHistory {
  BudgetHistory(
    this.budget, {
    Iterable<BudgetSpan> spans = const [],
    Iterable<CategoryBudgetLimit> limits = const [],
  }) : _stretches = [
         for (BudgetSpan span in [...spans]..sort((a, b) => a.untilDay.compareTo(b.untilDay)))
           _Stretch(span.untilDay, _withSpanValues(budget, span), span.categoryLimits),
         _Stretch(null, budget, [for (CategoryBudgetLimit l in limits) SpanCategoryLimit.of(l)]),
       ];

  BudgetHistory._(this.budget, this._stretches);

  /// The budget's row.
  final Budget budget;
  final List<_Stretch> _stretches;

  /// Whether the budget has more than one period.
  bool get repeats => budgetRepeats(budget);

  bool get hasSpans => _stretches.length > 1;

  int _indexOn(String day) => _stretches.indexWhere(
    (stretch) => stretch.untilDay == null || stretch.untilDay!.compareTo(day) > 0,
  );

  /// Returns the period that contains [day].
  ///
  /// It is the period that the values of the day give, cut to the days that have these values. Values
  /// that change inside a period with the same dates before and after cut nothing: the whole period
  /// has the later ones.
  BudgetPeriod periodAt(DateTime day) {
    int last = _stretches.length - 1;
    if (!repeats) return BudgetPeriod._(this, _uncutPeriod(budget, day), last);
    int first = _indexOn(dayOf(day));
    DateTimeRange uncut = _uncutPeriod(_stretches[first].values, day);
    DateTime start = uncut.start;
    DateTime end = uncut.end;
    int index = first;
    while (index < last && _stretches[index].untilDay!.compareTo(dayOf(uncut.end)) <= 0) {
      DateTime next = DateTime.parse(_stretches[index].untilDay!);
      if (_uncutPeriod(_stretches[index + 1].values, next) != uncut) {
        end = next.justDay(dayOffset: -1);
        break;
      }
      index++;
    }
    while (first > 0 && _stretches[first - 1].untilDay!.compareTo(dayOf(uncut.start)) > 0) {
      DateTime until = DateTime.parse(_stretches[first - 1].untilDay!);
      if (_uncutPeriod(_stretches[first - 1].values, until.justDay(dayOffset: -1)) != uncut) {
        start = until;
        break;
      }
      first--;
    }
    DateTimeRange range = DateTimeRange(start: start, end: end);
    return BudgetPeriod._(this, range, index, isCut: range != uncut);
  }

  /// Returns the period that contains today.
  BudgetPeriod current([DateTime? now]) => periodAt(now ?? DateTime.now());

  BudgetPeriod before(BudgetPeriod period) => periodAt(period.range.start.justDay(dayOffset: -1));

  BudgetPeriod after(BudgetPeriod period) => periodAt(period.range.end.justDay(dayOffset: 1));

  /// Returns the period that lies [count] periods before the one with [from], which is today by
  /// default.
  BudgetPeriod periodsAgo(int count, {DateTime? from}) {
    BudgetPeriod period = current(from);
    if (!repeats) return period;
    for (int i = 0; i < count; i++) period = before(period);
    return period;
  }

  /// Returns the current period and the ones before it, newest first. A budget with a single period
  /// gives it [count] times.
  List<BudgetPeriod> lastPeriods(int count, {DateTime? from}) {
    List<BudgetPeriod> periods = [current(from)];
    while (periods.length < count) {
      periods.add(repeats ? before(periods.last) : periods.last);
    }
    return periods;
  }

  /// Returns what changed between two periods next to each other.
  List<BudgetDifference> differences(BudgetPeriod earlier, BudgetPeriod later) {
    if (earlier._index == later._index) return const [];
    _Stretch before = earlier._stretch;
    _Stretch after = later._stretch;
    Set<BudgetField> fields = changedBudgetFields(before.values, after.values);
    return [
      for (BudgetField field in BudgetField.values)
        if (fields.contains(field)) BudgetDifference(field, before.values, after.values),
      // A switch between amounts and percentages changes the number of every limit.
      if (!fields.contains(BudgetField.limitType))
        for (String categoryFk in {...before.limits.keys, ...after.limits.keys})
          if (before.limits[categoryFk] != after.limits[categoryFk])
            BudgetDifference.categoryLimit(
              before.values,
              after.values,
              categoryFk,
              before.limits[categoryFk],
              after.limits[categoryFk],
            ),
    ];
  }

  // The first of the stretches before `index` that all have its values.
  int _firstLike(int index) {
    int first = index;
    while (first > 0 && _stretches[first - 1].hasSameValues(_stretches[index])) first--;
    return first;
  }

  /// Returns the first day from which on the budget has the values of [period], or null when it always
  /// had them.
  DateTime? sameValuesSince(BudgetPeriod period) {
    int first = _firstLike(period._index);
    return first == 0
        ? null
        : periodAt(DateTime.parse(_stretches[first - 1].untilDay!)).range.start;
  }

  /// Whether a period after [period] has other values.
  bool laterPeriodsDiffer(BudgetPeriod period) =>
      _stretches.skip(period._index + 1).any((stretch) => !stretch.hasSameValues(period._stretch));

  /// Returns the changes planned for after [from], which is today by default, the last one first. Each
  /// is the last period before the change and the first one after it.
  List<(BudgetPeriod, BudgetPeriod)> plannedChanges({DateTime? from}) {
    if (!repeats) return const [];
    List<(BudgetPeriod, BudgetPeriod)> changes = [];
    BudgetPeriod period = current(from);
    for (int index = period._index; index < _stretches.length - 1; index++) {
      DateTime until = DateTime.parse(_stretches[index].untilDay!);
      BudgetPeriod later = periodAt(until);
      BudgetPeriod earlier = before(later);
      if (later._index <= period._index || differences(earlier, later).isEmpty) continue;
      if (changes.isNotEmpty && changes.first.$2 == later) continue;
      changes.insert(0, (earlier, later));
    }
    return changes;
  }
}

/// The days that a change of a budget counts for: from the first day of a period, or from the
/// beginning, to before the first day of a later one, or without an end.
class BudgetChangeRange {
  const BudgetChangeRange({this.from, this.until});

  /// The days from [first] to [last]. Null stands for the beginning and for no end.
  BudgetChangeRange.periods(BudgetPeriod? first, BudgetPeriod? last)
    : from = first?.range.start.justDay(),
      until = last?.range.end.justDay(dayOffset: 1);

  static const BudgetChangeRange all = BudgetChangeRange();

  final DateTime? from;
  final DateTime? until;

  @override
  bool operator ==(Object other) =>
      other is BudgetChangeRange && other.from == from && other.until == until;

  @override
  int get hashCode => Object.hash(from, until);

  @override
  String toString() =>
      "${from == null ? "beginning" : dayOf(from!)} to ${until == null ? "no end" : dayOf(until!)}";
}

/// The choices of Applies To (BH-02).
enum BudgetAppliesTo { fromThisPeriod, thisPeriod, allPeriods, choosePeriods }

/// Returns the choice that is preselected for a change on the page of [period].
BudgetAppliesTo defaultAppliesTo(BudgetHistory history, BudgetPeriod period, {DateTime? now}) {
  BudgetPeriod current = history.current(now);
  if (period.range.end.isBefore(current.range.start)) return BudgetAppliesTo.thisPeriod;
  // A budget that began in this period has no past to keep.
  if (!history.hasSpans &&
      !history.budget.dateCreated.justDay().isBefore(current.range.start.justDay())) {
    return BudgetAppliesTo.allPeriods;
  }
  return history.laterPeriodsDiffer(period)
      ? BudgetAppliesTo.thisPeriod
      : BudgetAppliesTo.fromThisPeriod;
}

/// Changes the values of a budget in some of its periods, without storing them.
class BudgetEdit {
  BudgetEdit(this.before) : _stretches = [...before._stretches];

  final BudgetHistory before;
  final List<_Stretch> _stretches;

  /// The budget after the changes.
  BudgetHistory get result => BudgetHistory._(_stretches.last.values, [..._stretches]);

  // Ends a stretch before `day`, unless one ends there. The new stretch has the values that the day
  // before has.
  void _cut(DateTime day) {
    String untilDay = dayOf(day);
    if (_stretches.any((stretch) => stretch.untilDay == untilDay)) return;
    int index = _stretches.indexWhere(
      (stretch) => stretch.untilDay == null || stretch.untilDay!.compareTo(untilDay) > 0,
    );
    _stretches.insert(index, _stretches[index].copyWith(untilDay: untilDay));
  }

  // A budget with a single period has the values of its row, whatever the range is.
  void _change(BudgetChangeRange range, _Stretch Function(_Stretch) change) {
    if (!before.repeats) {
      _stretches.last = change(_stretches.last);
      return;
    }
    if (range.from != null) _cut(range.from!);
    if (range.until != null) _cut(range.until!);
    for (int i = 0; i < _stretches.length; i++) {
      String? untilDay = _stretches[i].untilDay;
      if (range.from != null && untilDay != null && untilDay.compareTo(dayOf(range.from!)) <= 0)
        continue;
      if (range.until != null && (untilDay == null || untilDay.compareTo(dayOf(range.until!)) > 0))
        continue;
      _stretches[i] = change(_stretches[i]);
    }
  }

  /// Keeps the values that the periods before [day] have now.
  void closeBefore(DateTime day) => _cut(day);

  /// Writes the groups [fields] of [values] into the periods of [range].
  void setFields(BudgetChangeRange range, Budget values, Set<BudgetField> fields) {
    if (fields.isEmpty) return;
    _change(
      range,
      (stretch) => stretch.copyWith(
        values: copyBudgetFields(stretch.values, from: values, fields: fields),
      ),
    );
  }

  /// Gives the budget the start day, the length and the unit of [values] from the period on that
  /// contains [today], or in all periods. The values that this period has stay with it to its new end,
  /// so a change planned for later doesn't begin early.
  void setSchedule(Budget values, {required DateTime today, bool allPeriods = false}) {
    setFields(
      allPeriods
          ? BudgetChangeRange.all
          : BudgetChangeRange(from: _uncutPeriod(values, today).start.justDay()),
      values,
      {BudgetField.schedule},
    );
    List<_Stretch> settled = [];
    for (_Stretch stretch in _stretches) {
      String? untilDay = stretch.untilDay;
      if (untilDay != null && untilDay.compareTo(dayOf(today)) > 0) {
        DateTimeRange around = _uncutPeriod(values, DateTime.parse(untilDay));
        if (dayOf(around.start) != untilDay) {
          untilDay = dayOf(around.end.justDay(dayOffset: 1));
        }
      }
      if (untilDay != null && settled.any((s) => s.untilDay == untilDay)) continue;
      settled.add(stretch.copyWith(untilDay: untilDay));
    }
    _stretches
      ..clear()
      ..addAll(settled);
  }

  /// Moves the start date to one that gives the same periods. No period changes, so nothing is kept of
  /// the old one.
  void setStartDate(DateTime startDate, {required DateTime today}) {
    for (int i = result.periodAt(today)._index; i < _stretches.length; i++) {
      Budget moved = _stretches[i].values.copyWith(startDate: startDate);
      if (sameBudgetSchedule(_stretches[i].values, moved)) {
        _stretches[i] = _stretches[i].copyWith(values: moved);
      }
    }
  }

  /// Sets the limit of a category in the periods of [range]. Null removes it.
  void setCategoryLimit(BudgetChangeRange range, String categoryFk, SpanCategoryLimit? limit) =>
      _change(
        range,
        (stretch) => stretch.copyWith(
          limits: [
            for (SpanCategoryLimit other in stretch.limits.values)
              if (other.categoryFk != categoryFk) other,
            if (limit != null) limit,
          ],
        ),
      );

  /// Switches the category limits in the periods of [range] between amounts and percentages. [convert]
  /// returns the limits of a period that has the values it is given.
  void setLimitType(
    BudgetChangeRange range, {
    required bool absolute,
    required List<SpanCategoryLimit> Function(Budget values, List<SpanCategoryLimit> limits)
    convert,
  }) => _change(
    range,
    (stretch) => stretch.values.isAbsoluteSpendingLimit == absolute
        ? stretch
        : stretch.copyWith(
            values: stretch.values.copyWith(isAbsoluteSpendingLimit: absolute),
            limits: convert(stretch.values, [...stretch.limits.values]),
          ),
  );

  /// Changes the values and the category limits of every period, each on its own. No span begins or ends.
  void changeEveryPeriod(
    (Budget, List<SpanCategoryLimit>) Function(Budget values, List<SpanCategoryLimit> limits)
    change,
  ) {
    for (int i = 0; i < _stretches.length; i++) {
      var (Budget values, List<SpanCategoryLimit> limits) = change(_stretches[i].values, [
        ..._stretches[i].limits.values,
      ]);
      _stretches[i] = _stretches[i].copyWith(values: values, limits: limits);
    }
  }

  /// Gives the periods up to [earlier] the values of [later], the period after it, back to the change
  /// before.
  void applyToEarlier(BudgetPeriod earlier, BudgetPeriod later) =>
      _stretches.removeRange(before._firstLike(earlier._index), later._index);

  /// Makes [values] the budget, one with a single period. The periods before the one that contains
  /// [today] keep their values, and count again once the budget repeats again. Planned changes go.
  void endRepeating(Budget values, {required DateTime today}) {
    BudgetPeriod running = before.periodAt(today);
    DateTime from = running.range.start;
    _cut(from);
    _stretches.removeWhere(
      (stretch) => stretch.untilDay == null || stretch.untilDay!.compareTo(dayOf(from)) > 0,
    );
    _stretches.add(_Stretch(null, values, [...running._stretch.limits.values]));
  }

  /// Replaces the values of the last periods.
  void setRow(Budget row, {Iterable<SpanCategoryLimit>? limits}) =>
      _stretches.last = _stretches.last.copyWith(values: row, limits: limits);

  /// Replaces what belongs to the budget as a whole: its name, colour, order and the like.
  void setBudget(Budget budget) {
    for (int i = 0; i < _stretches.length; i++) {
      _stretches[i] = _stretches[i].copyWith(
        values: copyBudgetFields(
          budget,
          from: _stretches[i].values,
          fields: BudgetField.values.toSet(),
        ),
      );
    }
  }

  /// Returns the rows of the spans after the changes.
  List<BudgetSpan> spanRows(DateTime? modified) => [
    for (_Stretch stretch in _stretches)
      if (stretch.untilDay != null)
        BudgetSpan(
          budgetSpanPk: "${stretch.values.budgetPk}:${stretch.untilDay}",
          budgetFk: stretch.values.budgetPk,
          untilDay: stretch.untilDay!,
          amount: stretch.values.amount,
          walletFk: stretch.values.walletFk,
          income: stretch.values.income,
          startDate: stretch.values.startDate,
          periodLength: stretch.values.periodLength,
          reoccurrence: stretch.values.reoccurrence,
          walletFks: stretch.values.walletFks,
          categoryFks: stretch.values.categoryFks,
          categoryFksExclude: stretch.values.categoryFksExclude,
          budgetTransactionFilters: stretch.values.budgetTransactionFilters,
          isAbsoluteSpendingLimit: stretch.values.isAbsoluteSpendingLimit,
          categoryLimits: [...stretch.limits.values],
          dateTimeModified: modified,
        ),
  ];

  /// Returns the category limits of the budget's row after the changes.
  Map<String, SpanCategoryLimit> get rowLimits => _stretches.last.limits;

  /// Returns the budget's row after the changes.
  Budget get row => _stretches.last.values;
}

/// Returns category limits as percentages, or as amounts again. A main category's percentage is of the
/// budget's limit, and a subcategory's is of its main category's limit. [ratio] returns what one unit
/// of an account's currency is worth in the budget's currency.
List<SpanCategoryLimit> convertCategoryLimits(
  List<SpanCategoryLimit> limits, {
  required bool toPercent,
  required double budgetAmount,
  required Map<String, String?> mainCategoryOf,
  required double Function(String walletFk) ratio,
}) {
  Map<String, double> amounts = {
    for (SpanCategoryLimit limit in limits) limit.categoryFk: limit.amount,
  };
  return [
    for (SpanCategoryLimit limit in limits)
      () {
        String? main = mainCategoryOf[limit.categoryFk];
        double converted;
        if (toPercent) {
          double whole = main == null ? budgetAmount : amounts[main] ?? budgetAmount;
          converted = limit.amount * ratio(limit.walletFk) / whole * 100;
        } else {
          double mainPercent = main == null ? 100 : amounts[main] ?? 100;
          converted = limit.amount / 100 * mainPercent / 100 * budgetAmount / ratio(limit.walletFk);
        }
        return SpanCategoryLimit(
          categoryFk: limit.categoryFk,
          amount: converted.isFinite ? converted : 0,
          walletFk: limit.walletFk,
        );
      }(),
  ];
}

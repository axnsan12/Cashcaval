import 'package:budget/database/tables.dart';
import 'package:budget/struct/budgetHistory.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/settingsTables.dart' show dayOf;
import 'package:budget/struct/syncClient.dart' show SyncLog;
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show mapEquals;

// Reads and stores the values that budgets have in each period (docs/features/budget-history.md §7).

/// The spans and the category limits of every budget, in memory. Screens work out periods while they
/// build.
class BudgetHistories {
  const BudgetHistories(this._spans, this._limits);
  const BudgetHistories.empty() : _spans = const {}, _limits = const {};

  final Map<String, List<BudgetSpan>> _spans;
  final Map<String, List<CategoryBudgetLimit>> _limits;

  /// Returns the periods of [budget], which has to be the budget's row as stored.
  BudgetHistory of(Budget budget) => BudgetHistory(
    budget,
    spans: _spans[budget.budgetPk] ?? const [],
    limits: _limits[budget.budgetPk] ?? const [],
  );
}

/// The histories that code without a BuildContext uses. [watchBudgetHistories] replaces it whenever a
/// span or a category limit changes.
BudgetHistories currentBudgetHistories = const BudgetHistories.empty();

Future<BudgetHistories> loadBudgetHistories(FinanceDatabase db) async {
  Map<String, List<BudgetSpan>> spans = {};
  for (BudgetSpan span in await db.select(db.budgetSpans).get()) {
    (spans[span.budgetFk] ??= []).add(span);
  }
  Map<String, List<CategoryBudgetLimit>> limits = {};
  for (CategoryBudgetLimit limit in await db.getAllCategorySpendingLimits()) {
    (limits[limit.budgetFk] ??= []).add(limit);
  }
  return BudgetHistories(spans, limits);
}

/// Emits the histories whenever a span or a category limit changes, and keeps
/// [currentBudgetHistories] in step.
Stream<BudgetHistories> watchBudgetHistories(FinanceDatabase db) => db
    .customSelect(
      "SELECT (SELECT COUNT(*) FROM budget_spans) + (SELECT COUNT(*) FROM category_budget_limits) AS n",
      readsFrom: {db.budgetSpans, db.categoryBudgetLimits},
    )
    .watch()
    .asyncMap((_) async => currentBudgetHistories = await loadBudgetHistories(db));

Future<BudgetHistory> loadBudgetHistory(FinanceDatabase db, String budgetPk) async => BudgetHistory(
  await db.getBudgetInstance(budgetPk),
  spans: await (db.select(db.budgetSpans)..where((s) => s.budgetFk.equals(budgetPk))).get(),
  limits: await db.getAllCategorySpendingLimitsInBudget(budgetPk),
);

// Whether two versions of a row store the same, apart from the time of the change.
bool _storesTheSame(Insertable<Object?> a, Insertable<Object?> b) => mapEquals(
  a.toColumns(false)..remove("date_time_modified"),
  b.toColumns(false)..remove("date_time_modified"),
);

/// Writes the rows that an edit changed: the spans, the budget and its category limits. The caller opens the
/// transaction.
Future<void> storeBudgetEdit(FinanceDatabase db, BudgetEdit edit) async {
  Map<String, BudgetSpan> before = {
    for (BudgetSpan span in BudgetEdit(edit.before).spanRows(null)) span.budgetSpanPk: span,
  };
  Map<String, BudgetSpan> after = {
    for (BudgetSpan span in edit.spanRows(DateTime.now())) span.budgetSpanPk: span,
  };
  await _deleteBudgetSpans(db, [
    for (String pk in before.keys)
      if (!after.containsKey(pk)) pk,
  ]);
  for (BudgetSpan span in after.values) {
    BudgetSpan? stored = before[span.budgetSpanPk];
    if (stored != null && _storesTheSame(stored, span)) continue;
    await db.into(db.budgetSpans).insert(span, mode: InsertMode.insertOrReplace);
  }

  Budget budget = edit.before.budget;
  if (!_storesTheSame(budget, edit.row)) await db.createOrUpdateBudget(edit.row);

  Map<String, CategoryBudgetLimit> stored = {
    for (CategoryBudgetLimit limit in await db.getAllCategorySpendingLimitsInBudget(
      budget.budgetPk,
    ))
      limit.categoryFk: limit,
  };
  for (CategoryBudgetLimit limit in stored.values) {
    if (!edit.rowLimits.containsKey(limit.categoryFk)) {
      await db.deleteCategoryBudgetLimit(limit.categoryLimitPk);
    }
  }
  for (SpanCategoryLimit limit in edit.rowLimits.values) {
    CategoryBudgetLimit? existing = stored[limit.categoryFk];
    if (existing != null && SpanCategoryLimit.of(existing) == limit) continue;
    await db.createOrUpdateCategoryLimit(
      CategoryBudgetLimit(
        categoryLimitPk: existing?.categoryLimitPk ?? "-1",
        categoryFk: limit.categoryFk,
        budgetFk: budget.budgetPk,
        amount: limit.amount,
        walletFk: limit.walletFk,
      ),
      insert: existing == null,
    );
  }
}

Future<void> _deleteBudgetSpans(FinanceDatabase db, List<String> pks) async {
  if (pks.isEmpty) return;
  await db.transaction(() async {
    await db.createDeleteLogs(DeleteLogType.BudgetSpan, pks);
    await (db.delete(db.budgetSpans)..where((s) => s.budgetSpanPk.isIn(pks))).go();
  });
}

/// Deletes the values that a budget had in past periods, with delete logs. Runs before the budget
/// itself is deleted.
Future<void> deleteSpansOfBudget(FinanceDatabase db, String budgetPk) async =>
    _deleteBudgetSpans(db, [
      for (BudgetSpan span in await (db.select(
        db.budgetSpans,
      )..where((s) => s.budgetFk.equals(budgetPk))).get())
        span.budgetSpanPk,
    ]);

const double _maxAmount = 999999999999;

/// Saves the edit page of a budget. The values that differ between [opened], what the page showed at
/// first, and [edited] are written into the periods of [range]. The name, the colour and the rest of
/// what belongs to the budget as a whole are written into its row.
///
/// A new start day or length counts from the period on that then contains today, unless [range] covers
/// all periods.
Future<void> saveBudgetChange(
  FinanceDatabase db, {
  required Budget opened,
  required Budget edited,
  required BudgetChangeRange range,
  DateTime? now,
}) {
  DateTime today = now ?? DateTime.now();
  edited = db.limitBudgetPeriod(edited);
  if (edited.amount >= _maxAmount) edited = edited.copyWith(amount: _maxAmount);
  return db.transaction(() async {
    BudgetEdit edit = BudgetEdit(await loadBudgetHistory(db, edited.budgetPk))..setBudget(edited);
    if (!edit.before.repeats || !budgetRepeats(edited)) {
      // These two write every value of the page. The type of the category limits is not one of them: their own page
      // saves it at once, also while the edit page is open below it.
      Budget whole = edited.copyWith(
        isAbsoluteSpendingLimit: edit.before.current(today).values.isAbsoluteSpendingLimit,
      );
      edit.before.repeats ? edit.endRepeating(whole, today: today) : edit.setRow(whole);
    } else {
      Set<BudgetField> fields = changedBudgetFields(opened, edited);
      if (fields.remove(BudgetField.schedule)) {
        bool allPeriods = range == BudgetChangeRange.all;
        edit.setSchedule(edited, today: today, allPeriods: allPeriods);
        if (!allPeriods) {
          range = BudgetChangeRange(from: edit.result.periodAt(today).range.start);
        }
      } else {
        edit.setStartDate(edited.startDate, today: today);
      }
      edit.setFields(range, edited, fields);
    }
    await storeBudgetEdit(db, edit);
  });
}

/// Sets the limit of a category in the periods of [range]. An amount of 0 removes it.
Future<void> saveCategoryLimit(
  FinanceDatabase db, {
  required String budgetPk,
  required String categoryFk,
  required double amount,
  required String walletFk,
  required BudgetChangeRange range,
}) => db.transaction(() async {
  BudgetEdit edit = BudgetEdit(await loadBudgetHistory(db, budgetPk));
  edit.setCategoryLimit(
    range,
    categoryFk,
    amount == 0
        ? null
        : SpanCategoryLimit(
            categoryFk: categoryFk,
            amount: amount.clamp(-_maxAmount, _maxAmount).toDouble(),
            walletFk: walletFk,
          ),
  );
  await storeBudgetEdit(db, edit);
});

/// Switches the category limits in the periods of [range] between amounts and percentages, each
/// converted with the limit of its own period. A limit of the budget that [unsaved] has and that will
/// be saved for the same periods converts them instead.
Future<void> saveCategoryLimitType(
  FinanceDatabase db, {
  required String budgetPk,
  required bool absolute,
  required AllWallets allWallets,
  required BudgetChangeRange range,
  Budget? unsaved,
}) => db.transaction(() async {
  Map<String, String?> mainCategoryOf = {
    for (TransactionCategory category in await db.select(db.categories).get())
      category.categoryPk: category.mainCategoryPk,
  };
  BudgetEdit edit = BudgetEdit(await loadBudgetHistory(db, budgetPk));
  edit.setLimitType(
    range,
    absolute: absolute,
    convert: (stored, limits) {
      Budget values = unsaved ?? stored;
      return convertCategoryLimits(
        limits,
        toPercent: !absolute,
        budgetAmount: values.amount,
        mainCategoryOf: mainCategoryOf,
        ratio: (walletFk) => amountRatioToPrimaryCurrencyGivenPk(
          allWallets,
          walletFk,
          to: budgetCurrency(allWallets, values),
        ),
      );
    },
  );
  await storeBudgetEdit(db, edit);
});

/// Gives the periods before a change the values after it, back to the change before. [firstDay] is the
/// first day of the period that the change counts from.
Future<void> applyChangeToEarlierPeriods(
  FinanceDatabase db, {
  required String budgetPk,
  required DateTime firstDay,
}) => db.transaction(() async {
  BudgetHistory history = await loadBudgetHistory(db, budgetPk);
  BudgetPeriod later = history.periodAt(firstDay);
  BudgetEdit edit = BudgetEdit(history)..applyToEarlier(history.before(later), later);
  await storeBudgetEdit(db, edit);
});

/// Returns the spans that keep what budgets had before the changes in [changes], which come from a
/// version of the app without spans. Such a version writes only the budget's row and its category
/// limits, so each change counts from the period on that contains its time. The merge has decided to take
/// these changes, and calls this before it applies them.
///
/// A span takes the time of its change, to the millisecond. Two devices that merge the same file therefore
/// write the same rows.
Future<List<BudgetSpan>> spansBeforeOlderChanges(FinanceDatabase db, List<SyncLog> changes) async {
  Map<String, CategoryBudgetLimit> localLimits = {
    for (CategoryBudgetLimit limit in await db.getAllCategorySpendingLimits())
      limit.categoryLimitPk: limit,
  };
  Map<String, List<SyncLog>> byBudget = {};
  for (SyncLog change in changes) {
    String? budgetPk;
    if (change.updateLogType == UpdateLogType.Budget) {
      budgetPk = change.pk;
    } else if (change.updateLogType == UpdateLogType.CategoryBudgetLimit) {
      budgetPk = (change.itemToUpdate as CategoryBudgetLimit).budgetFk;
    } else if (change.deleteLogType == DeleteLogType.CategoryBudgetLimit) {
      budgetPk = localLimits[change.pk]?.budgetFk;
    }
    if (budgetPk != null) (byBudget[budgetPk] ??= []).add(change);
  }

  List<BudgetSpan> spans = [];
  for (MapEntry<String, List<SyncLog>> entry in byBudget.entries) {
    Budget? budget = await (db.select(
      db.budgets,
    )..where((b) => b.budgetPk.equals(entry.key))).getSingleOrNull();
    if (budget == null || !budgetRepeats(budget)) continue;
    BudgetEdit edit = BudgetEdit(await loadBudgetHistory(db, entry.key));
    Map<String, DateTime> times = {};
    entry.value.sort((a, b) => a.transactionDateTime!.compareTo(b.transactionDateTime!));
    for (SyncLog change in entry.value) {
      if (!budgetRepeats(edit.row)) break;
      DateTime time = change.transactionDateTime!;
      Budget row = edit.row;
      Map<String, SpanCategoryLimit> limits = {...edit.rowLimits};
      DateTime from = edit.result.periodAt(time).range.start;
      if (change.updateLogType == UpdateLogType.Budget) {
        row = change.itemToUpdate as Budget;
        Set<BudgetField> fields = changedBudgetFields(edit.row, row);
        if (fields.isEmpty) continue;
        if (fields.contains(BudgetField.schedule) && budgetRepeats(row)) {
          from = BudgetHistory(row).periodAt(time).range.start;
        }
      } else if (change.deleteLogType != null) {
        limits.remove(localLimits[change.pk]!.categoryFk);
      } else {
        SpanCategoryLimit limit = SpanCategoryLimit.of(change.itemToUpdate as CategoryBudgetLimit);
        if (limits[limit.categoryFk] == limit) continue;
        limits[limit.categoryFk] = limit;
      }
      // A row without a time of its own has the first day of 1970, long before the budget.
      if (!time.isBefore(budget.dateCreated)) {
        edit.closeBefore(from);
        times.putIfAbsent(dayOf(from), () => time);
      }
      edit.setRow(row, limits: limits.values);
    }
    Set<String> known = {
      for (BudgetSpan span in BudgetEdit(edit.before).spanRows(null)) span.budgetSpanPk,
    };
    for (BudgetSpan span in edit.spanRows(null)) {
      if (known.contains(span.budgetSpanPk)) continue;
      spans.add(span.copyWith(dateTimeModified: Value(times[span.untilDay])));
    }
  }
  return spans;
}

/// Deletes spans whose budget is gone: another device deleted the budget while this one changed a past
/// period. Runs after a merge. Returns whether it changed anything.
Future<bool> repairBudgetSpans(FinanceDatabase db) async {
  List<String> orphans = [
    for (QueryRow row
        in await db
            .customSelect(
              "SELECT budget_span_pk FROM budget_spans "
              "WHERE budget_fk NOT IN (SELECT budget_pk FROM budgets)",
            )
            .get())
      row.read<String>("budget_span_pk"),
  ];
  await _deleteBudgetSpans(db, orphans);
  return orphans.isNotEmpty;
}

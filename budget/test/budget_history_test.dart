import 'package:budget/database/tables.dart';
import 'package:budget/struct/budgetHistory.dart';
import 'package:budget/struct/budgetHistoryStorage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settingsTables.dart' show dayOf;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// The worked examples of docs/features/budget-history.md §8, on the invented budget "Household".

final DateTime december5 = DateTime(2026, 12, 5, 10);
final DateTime december12 = DateTime(2026, 12, 12, 10);

Budget household({
  double amount = 1000,
  DateTime? start,
  BudgetReoccurence reoccurrence = BudgetReoccurence.monthly,
  int periodLength = 1,
  String walletFk = "0",
}) => Budget(
  budgetPk: "household",
  name: "Household",
  amount: amount,
  startDate: start ?? DateTime(2026, 3, 1),
  endDate: DateTime(2026, 3, 31),
  income: false,
  archived: false,
  addedTransactionsOnly: false,
  periodLength: periodLength,
  reoccurrence: reoccurrence,
  dateCreated: DateTime(2026, 3, 1, 9),
  dateTimeModified: DateTime(2026, 3, 1, 9),
  pinned: true,
  order: 0,
  walletFk: walletFk,
  isAbsoluteSpendingLimit: true,
);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    await loadTestSettings();
    await db.into(db.budgets).insert(household());
  });
  tearDown(() => db.close());

  Future<BudgetHistory> history() => loadBudgetHistory(db, "household");

  // The spans and the row, as "until day: limit".
  Future<List<String>> stored() async => [
    for (BudgetSpan span in await (db.select(
      db.budgetSpans,
    )..orderBy([(s) => OrderingTerm.asc(s.untilDay)])).get())
      "${span.untilDay}: ${span.amount.toInt()}",
    "row: ${(await db.getBudgetInstance("household")).amount.toInt()}",
  ];

  Future<List<String>> spanLogs() async => [
    for (DeleteLog log in await db.select(db.deleteLogs).get())
      if (log.type == DeleteLogType.BudgetSpan) log.entryPk,
  ];

  // The last periods, as "first day to last day: limit".
  Future<List<String>> periods(int count, {DateTime? now}) async => [
    for (BudgetPeriod period in (await history()).lastPeriods(count, from: now ?? december12))
      "${dayOf(period.range.start)} to ${dayOf(period.range.end)}: ${period.values.amount.toInt()}",
  ];

  // Saves the edit page that was opened for the period of `page`, today unless given.
  Future<void> edit(
    Budget Function(Budget values) change, {
    BudgetAppliesTo? appliesTo,
    DateTime? page,
    DateTime? now,
    BudgetChangeRange? range,
  }) async {
    now ??= december12;
    BudgetHistory before = await history();
    BudgetPeriod period = before.periodAt(page ?? now);
    appliesTo ??= defaultAppliesTo(before, period, now: now);
    await saveBudgetChange(
      db,
      opened: period.values,
      edited: change(period.values),
      now: now,
      range:
          range ??
          switch (appliesTo) {
            BudgetAppliesTo.fromThisPeriod => BudgetChangeRange.periods(period, null),
            BudgetAppliesTo.thisPeriod => BudgetChangeRange.periods(period, period),
            _ => BudgetChangeRange.all,
          },
    );
  }

  test('1: a new limit counts from the current period on', () async {
    await edit((b) => b.copyWith(amount: 1200), now: december5);
    expect(await stored(), ["2026-12-01: 1000", "row: 1200"]);
    expect(await periods(3), [
      "2026-12-01 to 2026-12-31: 1200",
      "2026-11-01 to 2026-11-30: 1000",
      "2026-10-01 to 2026-10-31: 1000",
    ]);
  });

  test('2: a second change in the same period leaves nothing of the first', () async {
    await edit((b) => b.copyWith(amount: 1200), now: december5);
    await edit((b) => b.copyWith(amount: 1300), now: DateTime(2026, 12, 20));
    expect(await stored(), ["2026-12-01: 1000", "row: 1300"]);
  });

  test('3: a limit for this period only', () async {
    await edit((b) => b.copyWith(amount: 1500), appliesTo: BudgetAppliesTo.thisPeriod);
    expect(await stored(), ["2026-12-01: 1000", "2027-01-01: 1500", "row: 1000"]);
    BudgetHistory after = await history();
    DateTime january = DateTime(2027, 1, 8);
    expect(after.periodAt(january).values.amount, 1000);
    expect(
      defaultAppliesTo(after, after.periodAt(december12), now: december12),
      BudgetAppliesTo.thisPeriod,
    );
    expect(
      defaultAppliesTo(after, after.periodAt(january), now: january),
      BudgetAppliesTo.fromThisPeriod,
    );
  });

  test('4: the past before the update is corrected in one step', () async {
    await edit((b) => b.copyWith(amount: 1200), now: december5);
    DateTime august = DateTime(2026, 8, 10);
    BudgetHistory before = await history();
    expect(
      defaultAppliesTo(before, before.periodAt(august), now: december12),
      BudgetAppliesTo.thisPeriod,
    );
    await edit(
      (b) => b.copyWith(amount: 800),
      page: august,
      range: BudgetChangeRange.periods(null, before.periodAt(august)),
    );
    expect(await stored(), ["2026-09-01: 800", "2026-12-01: 1000", "row: 1200"]);
    BudgetHistory after = await history();
    expect(after.periodAt(DateTime(2025, 1, 1)).values.amount, 800);
    expect(after.periodAt(august).values.amount, 800);
    expect(after.periodAt(DateTime(2026, 9, 1)).values.amount, 1000);
  });

  test('5: a change planned for January', () async {
    await edit((b) => b.copyWith(amount: 1200), now: december5);
    BudgetHistory before = await history();
    BudgetPeriod january = before.after(before.current(december12));
    await edit((b) => b.copyWith(amount: 1300), range: BudgetChangeRange.periods(january, null));
    expect(await stored(), ["2026-12-01: 1000", "2027-01-01: 1200", "row: 1300"]);
    BudgetHistory after = await history();
    expect(after.current(december12).values.amount, 1200);
    (BudgetPeriod, BudgetPeriod) planned = after.plannedChanges(from: december12).single;
    expect(
      (dayOf(planned.$1.range.start), dayOf(planned.$2.range.start)),
      ("2026-12-01", "2027-01-01"),
    );
    expect(after.plannedChanges(from: DateTime(2027, 1, 3)), isEmpty);
  });

  test('6: a new start day ends the running period early', () async {
    await edit((b) => b.copyWith(startDate: DateTime(2026, 3, 10)));
    expect(await stored(), ["2026-12-10: 1000", "row: 1000"]);
    expect(await periods(3), [
      "2026-12-10 to 2027-01-09: 1000",
      "2026-12-01 to 2026-12-09: 1000",
      "2026-11-01 to 2026-11-30: 1000",
    ]);
    BudgetHistory after = await history();
    BudgetPeriod current = after.current(december12);
    expect(
      [for (BudgetDifference d in after.differences(after.before(current), current)) d.field],
      [BudgetField.schedule],
    );
  });

  test('7: from monthly to weekly, with a new limit', () async {
    await edit(
      (b) => b.copyWith(
        amount: 300,
        startDate: DateTime(2026, 3, 2),
        reoccurrence: const Value(BudgetReoccurence.weekly),
      ),
    );
    expect(await periods(4), [
      "2026-12-07 to 2026-12-13: 300",
      "2026-12-01 to 2026-12-06: 1000",
      "2026-11-01 to 2026-11-30: 1000",
      "2026-10-01 to 2026-10-31: 1000",
    ]);
    // The arrows of a period's page go the same way back.
    BudgetHistory after = await history();
    BudgetPeriod november = after.periodsAgo(2, from: december12);
    expect(after.after(november), after.periodsAgo(1, from: december12));
    expect(after.after(after.after(november)), after.current(december12));
  });

  test('8: past periods keep the currency of their limit', () async {
    await edit((b) => b.copyWith(amount: 240, walletFk: "euro"));
    BudgetHistory after = await history();
    expect(after.current(december12).values.walletFk, "euro");
    BudgetPeriod november = after.periodsAgo(1, from: december12);
    expect((november.values.amount, november.values.walletFk), (1000, "0"));
  });

  test('9: a change for all periods writes only what was changed', () async {
    await edit((b) => b.copyWith(amount: 1200), now: december5);
    await edit(
      (b) => b.copyWith(amount: 800),
      page: DateTime(2026, 8, 10),
      range: BudgetChangeRange(until: DateTime(2026, 9, 1)),
    );
    await edit(
      (b) => b.copyWith(categoryFksExclude: const Value(["gifts"])),
      appliesTo: BudgetAppliesTo.allPeriods,
    );
    expect(await stored(), ["2026-09-01: 800", "2026-12-01: 1000", "row: 1200"]);
    for (BudgetPeriod period in (await history()).lastPeriods(6, from: december12)) {
      expect(period.values.categoryFksExclude, ["gifts"]);
    }
  });

  test('10: a span that ends inside a period cuts nothing', () async {
    Budget row = household(amount: 1200);
    BudgetSpan span(String untilDay) => BudgetSpan(
      budgetSpanPk: "household:$untilDay",
      budgetFk: "household",
      untilDay: untilDay,
      amount: 1000,
      walletFk: "0",
      income: false,
      startDate: row.startDate,
      periodLength: 1,
      reoccurrence: BudgetReoccurence.monthly,
      isAbsoluteSpendingLimit: true,
      categoryLimits: const [],
    );
    BudgetHistory merged = BudgetHistory(row, spans: [span("2026-12-07"), span("2026-12-01")]);
    for (int day in [1, 6, 7, 31]) {
      BudgetPeriod period = merged.periodAt(DateTime(2026, 12, day));
      expect(
        (dayOf(period.range.start), dayOf(period.range.end), period.values.amount),
        ("2026-12-01", "2026-12-31", 1200),
      );
    }
    expect(merged.periodAt(DateTime(2026, 11, 30)).values.amount, 1000);
  });

  test('every day belongs to one period, also around changes of the length', () async {
    await edit((b) => b.copyWith(amount: 1100), now: DateTime(2026, 6, 3));
    await edit(
      (b) => b.copyWith(
        startDate: DateTime(2026, 7, 6),
        reoccurrence: const Value(BudgetReoccurence.weekly),
      ),
      now: DateTime(2026, 7, 15),
    );
    await edit(
      (b) => b.copyWith(
        startDate: DateTime(2026, 1, 31),
        reoccurrence: const Value(BudgetReoccurence.monthly),
      ),
      now: DateTime(2026, 9, 17),
    );
    BudgetHistory after = await history();
    DateTime day = DateTime(2026, 5, 1);
    while (day.isBefore(DateTime(2027, 3, 1))) {
      BudgetPeriod period = after.periodAt(day);
      expect(period.contains(day), true, reason: dayOf(day));
      expect(after.periodAt(period.range.start), period, reason: dayOf(day));
      expect(after.periodAt(period.range.end), period, reason: dayOf(day));
      DateTime end = period.range.end;
      expect(after.after(period).range.start, DateTime(end.year, end.month, end.day + 1));
      day = DateTime(day.year, day.month, day.day + 1);
    }
  });

  test('a new start day does not bring a planned change forward', () async {
    BudgetHistory before = await history();
    BudgetPeriod january = before.after(before.current(december12));
    await edit((b) => b.copyWith(amount: 1300), range: BudgetChangeRange.periods(january, null));
    await edit(
      (b) => b.copyWith(startDate: DateTime(2026, 3, 10)),
      appliesTo: BudgetAppliesTo.fromThisPeriod,
    );
    expect(await stored(), ["2026-12-10: 1000", "2027-01-10: 1000", "row: 1300"]);
    expect(await periods(2), ["2026-12-10 to 2027-01-09: 1000", "2026-12-01 to 2026-12-09: 1000"]);
    expect(await spanLogs(), ["household:2027-01-01"]);
  });

  test('a start date with the same periods is saved without a span', () async {
    await edit((b) => b.copyWith(startDate: DateTime(2026, 5, 1)));
    expect(await stored(), ["row: 1000"]);
    expect((await db.getBudgetInstance("household")).startDate, DateTime(2026, 5, 1));
  });

  test('a new name writes no span and leaves the spans alone', () async {
    await edit((b) => b.copyWith(amount: 1200), now: december5);
    List<BudgetSpan> before = await db.select(db.budgetSpans).get();
    await edit((b) => b.copyWith(name: "Home"));
    expect(await stored(), ["2026-12-01: 1000", "row: 1200"]);
    expect(
      (await db.select(db.budgetSpans).get()).single.dateTimeModified,
      before.single.dateTimeModified,
    );
    expect((await db.getBudgetInstance("household")).name, "Home");
    expect((await history()).periodsAgo(3, from: december12).values.name, "Home");
  });

  test('saving without a change writes nothing', () async {
    DateTime? modified = (await db.getBudgetInstance("household")).dateTimeModified;
    await edit((b) => b.copyWith(categoryFks: const Value([])));
    await edit((b) => b);
    expect(await stored(), ["row: 1000"]);
    expect((await db.getBudgetInstance("household")).dateTimeModified, modified);
  });

  test('a budget that began in the current period has no past to keep', () async {
    BudgetHistory fresh = BudgetHistory(household().copyWith(dateCreated: DateTime(2026, 12, 3)));
    expect(
      defaultAppliesTo(fresh, fresh.current(december12), now: december12),
      BudgetAppliesTo.allPeriods,
    );
    DateTime january = DateTime(2027, 1, 5);
    expect(
      defaultAppliesTo(fresh, fresh.current(january), now: january),
      BudgetAppliesTo.fromThisPeriod,
    );
  });

  test('apply to earlier periods goes back to the change before', () async {
    await edit((b) => b.copyWith(amount: 900), now: DateTime(2026, 9, 5));
    await edit((b) => b.copyWith(amount: 1200), now: december5);
    expect(await stored(), ["2026-09-01: 1000", "2026-12-01: 900", "row: 1200"]);
    await applyChangeToEarlierPeriods(db, budgetPk: "household", firstDay: DateTime(2026, 12, 1));
    expect(await stored(), ["2026-09-01: 1000", "row: 1200"]);
    expect(await spanLogs(), ["household:2026-12-01"]);
  });

  test('a custom period keeps the past for when the budget repeats again', () async {
    await edit((b) => b.copyWith(amount: 1200), now: december5);
    await edit(
      (b) => b.copyWith(
        reoccurrence: const Value(BudgetReoccurence.custom),
        startDate: DateTime(2026, 12, 20),
        endDate: DateTime(2027, 1, 6),
      ),
    );
    BudgetHistory custom = await history();
    expect(custom.repeats, false);
    expect(custom.lastPeriods(5).toSet(), {custom.current(december12)});
    expect(dayOf(custom.current(december12).range.end), "2027-01-06");
    await edit(
      (b) => b.copyWith(
        reoccurrence: const Value(BudgetReoccurence.monthly),
        startDate: DateTime(2026, 12, 1),
      ),
    );
    expect(await periods(2), ["2026-12-01 to 2026-12-31: 1200", "2026-11-01 to 2026-11-30: 1000"]);
  });

  group('category limits', () {
    setUp(() async {
      for ((String, String?) category in [("food", null), ("bread", "food"), ("travel", null)]) {
        await db
            .into(db.categories)
            .insert(
              CategoriesCompanion.insert(
                categoryPk: Value(category.$1),
                name: category.$1,
                order: 0,
                mainCategoryPk: Value(category.$2),
              ),
            );
      }
      for ((String, double) limit in [("food", 400), ("bread", 100)]) {
        await db
            .into(db.categoryBudgetLimits)
            .insert(
              CategoryBudgetLimitsCompanion.insert(
                categoryFk: limit.$1,
                budgetFk: "household",
                amount: limit.$2,
                dateTimeModified: Value(DateTime(2026, 3, 1)),
              ),
            );
      }
    });

    Map<String, double> limitsOf(BudgetPeriod period) => {
      for (CategoryBudgetLimit limit in period.categoryLimits) limit.categoryFk: limit.amount,
    };

    AllWallets wallets() => AllWallets(list: [], indexedByPk: {});

    test('a changed limit leaves the past alone', () async {
      BudgetHistory before = await history();
      await saveCategoryLimit(
        db,
        budgetPk: "household",
        categoryFk: "food",
        amount: 500,
        walletFk: "0",
        range: BudgetChangeRange.periods(before.current(december12), null),
      );
      BudgetHistory after = await history();
      BudgetPeriod december = after.current(december12);
      BudgetPeriod november = after.before(december);
      expect(limitsOf(december), {"food": 500, "bread": 100});
      expect(limitsOf(november), {"food": 400, "bread": 100});
      expect(december.ownCategoryLimits, isNull);
      expect(november.ownCategoryLimits, isNotNull);
      BudgetDifference difference = after.differences(november, december).single;
      expect(
        (difference.categoryFk, difference.limitBefore!.amount, difference.limitAfter!.amount),
        ("food", 400, 500),
      );
      // The row keeps one limit per category.
      expect((await db.select(db.categoryBudgetLimits).get()).length, 2);
    });

    test('a limit removed or added for one period', () async {
      BudgetPeriod november = (await history()).periodsAgo(1, from: december12);
      BudgetChangeRange range = BudgetChangeRange.periods(november, november);
      await saveCategoryLimit(
        db,
        budgetPk: "household",
        categoryFk: "food",
        amount: 0,
        walletFk: "0",
        range: range,
      );
      await saveCategoryLimit(
        db,
        budgetPk: "household",
        categoryFk: "travel",
        amount: 70,
        walletFk: "0",
        range: range,
      );
      BudgetHistory after = await history();
      expect(limitsOf(after.periodsAgo(1, from: december12)), {"bread": 100, "travel": 70});
      expect(limitsOf(after.periodsAgo(0, from: december12)), {"food": 400, "bread": 100});
      expect(limitsOf(after.periodsAgo(2, from: december12)), {"food": 400, "bread": 100});
    });

    test('percentages take the limit of their own period, and convert back', () async {
      await edit((b) => b.copyWith(amount: 2000), now: december5);
      await saveCategoryLimitType(
        db,
        budgetPk: "household",
        absolute: false,
        allWallets: wallets(),
        range: BudgetChangeRange.all,
      );
      BudgetHistory percent = await history();
      BudgetPeriod december = percent.current(december12);
      expect(limitsOf(december), {"food": 20, "bread": 25});
      expect(limitsOf(percent.before(december)), {"food": 40, "bread": 25});
      expect(percent.before(december).values.isAbsoluteSpendingLimit, false);
      await saveCategoryLimitType(
        db,
        budgetPk: "household",
        absolute: true,
        allWallets: wallets(),
        range: BudgetChangeRange.all,
      );
      BudgetHistory amounts = await history();
      expect(limitsOf(amounts.current(december12)), {"food": 400, "bread": 100});
      expect(limitsOf(amounts.periodsAgo(1, from: december12)), {"food": 400, "bread": 100});
    });

    // The edit page opens, the page of the category limits switches them to percentages, and then the edit page
    // saves `change`.
    Future<void> saveAfterSwitch(Budget Function(Budget values) change) async {
      Budget opened = (await history()).current(december12).values;
      expect(opened.isAbsoluteSpendingLimit, true);
      await saveCategoryLimitType(
        db,
        budgetPk: "household",
        absolute: false,
        allWallets: wallets(),
        range: BudgetChangeRange.all,
      );
      await saveBudgetChange(
        db,
        opened: opened,
        edited: change(opened),
        range: BudgetChangeRange.all,
        now: december12,
      );
      BudgetPeriod current = (await history()).current(december12);
      expect(current.values.name, "Home");
      expect(current.values.isAbsoluteSpendingLimit, false);
      expect(limitsOf(current), {"food": 40, "bread": 25});
    }

    Future<void> makeCustom() => (db.update(db.budgets)).write(
      const BudgetsCompanion(reoccurrence: Value(BudgetReoccurence.custom)),
    );

    Budget Function(Budget) renamed(BudgetReoccurence reoccurrence) =>
        (values) => values.copyWith(name: "Home", reoccurrence: Value(reoccurrence));

    test('a custom budget keeps a switch of the limit type made from its edit page', () async {
      await makeCustom();
      await saveAfterSwitch(renamed(BudgetReoccurence.custom));
    });

    test('a custom budget that begins to repeat keeps the switch too', () async {
      await makeCustom();
      await saveAfterSwitch(renamed(BudgetReoccurence.monthly));
    });

    test('a budget that stops repeating keeps the switch too', () async {
      await saveAfterSwitch(renamed(BudgetReoccurence.custom));
    });

    test('a budget that goes on repeating keeps the switch too', () async {
      await saveAfterSwitch(renamed(BudgetReoccurence.monthly));
    });
  });

  test('deleting the budget deletes its spans, with delete logs', () async {
    await edit((b) => b.copyWith(amount: 1200), now: december5);
    await db.deleteBudget(null, await db.getBudgetInstance("household"));
    expect(await db.select(db.budgetSpans).get(), isEmpty);
    expect(await spanLogs(), ["household:2026-12-01"]);
  });
}

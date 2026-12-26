import 'dart:io';

import 'package:budget/database/rowVersions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/budgetHistory.dart';
import 'package:budget/struct/budgetHistoryStorage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settingsTables.dart' show dayOf;
import 'package:budget/struct/sharedSync.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/old_database.dart';
import 'helpers/passing_time.dart';
import 'helpers/sync_harness.dart';
import 'helpers/throwaway_database.dart';
import 'helpers/widget_harness.dart';

// Two devices change the invented budget "Household" (docs/features/budget-history.md §9).

final DateTime december12 = DateTime(2026, 12, 12, 10);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;
  late FakeRemote remote;
  late Device a;
  late Device b;

  // Puts a minute between two changes, so that the later one also has the later time.
  Future<void> timePasses() => letTimePass([a.db, b.db], remote: remote);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await loadTestSettings();
    folder = Directory.systemTemp.createTempSync("cashcaval_budget_history");
    remote = FakeRemote(DateTime.now);
    a = Device("a", folder);
    b = Device("b", folder);
    global.database = a.db;
    await a.db
        .into(a.db.budgets)
        .insert(
          BudgetsCompanion.insert(
            budgetPk: const Value("household"),
            name: "Household",
            amount: 1000,
            startDate: DateTime(2026, 3, 1),
            endDate: DateTime(2026, 3, 1),
            periodLength: 1,
            reoccurrence: const Value(BudgetReoccurence.monthly),
            dateCreated: Value(DateTime(2026, 3, 1)),
            dateTimeModified: Value(DateTime(2026, 3, 1)),
            order: 0,
          ),
        );
    await a.sync(remote);
    await b.sync(remote);
  });

  tearDown(() async {
    await a.db.close();
    await b.db.close();
    folder.deleteSync(recursive: true);
  });

  Future<void> save(
    Device device,
    Budget Function(Budget budget) change, {
    BudgetChangeRange Function(BudgetHistory history, BudgetPeriod current)? range,
  }) async {
    global.database = device.db;
    BudgetHistory history = await loadBudgetHistory(device.db, "household");
    BudgetPeriod current = history.current(december12);
    await saveBudgetChange(
      device.db,
      opened: current.values,
      edited: change(current.values),
      range: range?.call(history, current) ?? BudgetChangeRange.periods(current, null),
      now: december12,
    );
    await timePasses();
  }

  // Exchanges twice, and then checks that a third exchange changes nothing on either device.
  Future<void> exchange() async {
    for (int i = 0; i < 2; i++) {
      await a.sync(remote);
      await b.sync(remote);
    }
    for (Device device in [a, b]) {
      SharedSyncResult result = await device.sync(remote);
      expect((result.merge!.appliedChanges, result.uploaded), (0, false), reason: device.name);
    }
  }

  Future<List<String>> stored(Device device) async => [
    for (BudgetSpan span in await (device.db.select(
      device.db.budgetSpans,
    )..orderBy([(s) => OrderingTerm.asc(s.untilDay)])).get())
      "${span.untilDay}: ${span.amount.toInt()}",
    for (Budget budget in await device.db.select(device.db.budgets).get())
      "${budget.name}: ${budget.amount.toInt()}",
  ];

  Future<void> expectBoth(List<String> expected) async {
    await exchange();
    expect(await stored(a), expected);
    expect(await stored(b), expected);
  }

  test('two limits from the same period: the later one wins, with one past', () async {
    await save(a, (budget) => budget.copyWith(amount: 1200));
    await save(b, (budget) => budget.copyWith(amount: 1300));
    await expectBoth(["2026-12-01: 1000", "Household: 1300"]);
  });

  test('a new name on the other device wins with its row', () async {
    await save(a, (budget) => budget.copyWith(amount: 1200));
    await save(b, (budget) => budget.copyWith(name: "Home"));
    await expectBoth(["2026-12-01: 1000", "Home: 1000"]);
  });

  test('a limit for December only, and a new limit on the other device', () async {
    await save(a, (budget) => budget.copyWith(amount: 1500),
      range: (_, current) => BudgetChangeRange.periods(current, current),
    );
    await save(b, (budget) => budget.copyWith(amount: 1200));
    await expectBoth(["2026-12-01: 1000", "2027-01-01: 1500", "Household: 1200"]);
  });

  test('all periods on a device that does not know the span', () async {
    await save(a, (budget) => budget.copyWith(amount: 1200));
    await save(b, (budget) => budget.copyWith(amount: 900),
      range: (_, __) => BudgetChangeRange.all,
    );
    await expectBoth(["2026-12-01: 1000", "Household: 900"]);
    global.database = a.db;
    await applyChangeToEarlierPeriods(a.db, budgetPk: "household", firstDay: DateTime(2026, 12, 1));
    await expectBoth(["Household: 900"]);
  });

  test('weekly on one device, a monthly limit on the other: no period is cut', () async {
    await save(a, (budget) => budget.copyWith(
        startDate: DateTime(2026, 3, 2),
        reoccurrence: const Value(BudgetReoccurence.weekly),
      ),
    );
    await save(b, (budget) => budget.copyWith(amount: 1200));
    await expectBoth(["2026-12-01: 1000", "2026-12-07: 1000", "Household: 1200"]);
    BudgetPeriod december = (await loadBudgetHistory(b.db, "household")).periodAt(december12);
    expect(
      (dayOf(december.range.start), dayOf(december.range.end), december.values.amount),
      ("2026-12-01", "2026-12-31", 1200),
    );
  });

  test('a past period changed after the other device deleted the budget', () async {
    global.database = b.db;
    await b.db.deleteBudget(null, await b.db.getBudgetInstance("household"));
    await timePasses();
    await save(a, (budget) => budget.copyWith(amount: 800),
      range: (history, _) {
        BudgetPeriod august = history.periodAt(DateTime(2026, 8, 2));
        return BudgetChangeRange.periods(august, august);
      },
    );
    expect((await stored(a)).length, 3);
    await expectBoth([]);
  });

  test('deleting the budget on one device takes the spans of both', () async {
    await save(a, (budget) => budget.copyWith(amount: 1200));
    await exchange();
    global.database = b.db;
    await b.db.deleteBudget(null, await b.db.getBudgetInstance("household"));
    await expectBoth([]);
  });

  group('a file from a version without spans', () {
    int copies = 0;

    // Merges a copy of `file` into the device, as a sync does with a downloaded one.
    Future<MergeResult> merge(Device into, File file) async {
      global.database = into.db;
      File copy = file.copySync('${folder.path}/copy-${copies++}.sqlite');
      int version = databaseFileVersion(copy.readAsBytesSync());
      FinanceDatabase older = FinanceDatabase(throwawayDatabase(copy));
      MergeResult result = await mergeSharedDatabase(into.db, older, remoteVersion: version);
      await older.close();
      return result;
    }

    Future<Map<String, String>> spanVersions(Device device) async => {
      for (MapEntry<String, RowVersion> version
          in ((await readRowVersions(device.db))["budget_spans"] ?? {}).entries)
        version.key: version.value.toString(),
    };

    Future<List<String>> spanRows(Device device) async => [
      for (BudgetSpan span in await device.db.select(device.db.budgetSpans).get()) span.toString(),
    ];

    for ((int, int) older in [(1009, 0), (1010, 250)]) {
      test('v${older.$1}: two devices that merge it keep the same past', () async {
        DateTime time = DateTime(2026, 11, 20, 9, 0, 0, older.$2);
        File file = await databaseBeforeBudgetSpans('${folder.path}/older.sqlite',
            version: older.$1, amount: 1200, modified: time);
        MergeResult result = await merge(a, file);
        expect(result.localHasChanges, true);
        expect(await stored(a), ["2026-11-01: 1000", "Household: 1200"]);
        await timePasses();
        await merge(b, file);
        // The second merge happened later. The rows and their versions don't show it.
        await letTimePass([b.db]);
        expect(await spanVersions(b), await spanVersions(a));
        expect(await spanRows(b), await spanRows(a));
        await expectBoth(["2026-11-01: 1000", "Household: 1200"]);
      });
    }

    test('a span has the time of the change, and a second merge writes nothing', () async {
      DateTime time = DateTime(2026, 11, 20, 9, 0, 0, 250);
      File file = await databaseBeforeBudgetSpans('${folder.path}/older.sqlite',
          version: 1010, amount: 1200, modified: time);
      await merge(a, file);
      expect(await spanVersions(a),
          {"household:2026-11-01": RowVersion(time.millisecondsSinceEpoch).toString()});
      List<String> rows = await spanRows(a);
      expect((await merge(a, file)).appliedChanges, 0);
      expect(await spanRows(a), rows);
    });

    test('two devices with different limits before settle on one past', () async {
      await b.db.customStatement("UPDATE budgets SET amount = 1100, date_time_modified = ?",
          [DateTime(2026, 10, 5).millisecondsSinceEpoch ~/ 1000]);
      File file = await databaseBeforeBudgetSpans('${folder.path}/older.sqlite',
          version: 1010, amount: 1200, modified: DateTime(2026, 11, 20, 9, 0, 0, 250));
      await merge(a, file);
      await merge(b, file);
      expect((await stored(a)).first, "2026-11-01: 1000");
      expect((await stored(b)).first, "2026-11-01: 1100");
      await exchange();
      expect(await stored(a), await stored(b));
      expect((await stored(a)).length, 2);
    });

    test('a user\'s change of the kept past wins over another merge of the file', () async {
      File file = await databaseBeforeBudgetSpans('${folder.path}/older.sqlite',
          version: 1009, amount: 1200, modified: DateTime(2026, 11, 20, 9));
      await merge(a, file);
      await save(a, (budget) => budget.copyWith(amount: 700), range: (history, _) {
        BudgetPeriod october = history.periodAt(DateTime(2026, 10, 5));
        return BudgetChangeRange.periods(null, october);
      });
      await merge(b, file);
      await expectBoth(["2026-11-01: 700", "Household: 1200"]);
    });

    test('a new name keeps nothing', () async {
      File file = await databaseBeforeBudgetSpans('${folder.path}/older.sqlite',
          version: 1009, amount: 1000, modified: DateTime(2026, 11, 20));
      await a.db.customStatement(
          "UPDATE budgets SET name = 'Home', date_time_modified = ?",
          [DateTime(2026, 10, 5).millisecondsSinceEpoch ~/ 1000]);
      await merge(a, file);
      expect(await stored(a), ["Household: 1000"]);
    });

    test('a category limit and a limit of two months each count from their own', () async {
      File file = await databaseBeforeBudgetSpans('${folder.path}/older.sqlite',
          version: 1009, amount: 1200, modified: DateTime(2026, 12, 3));
      FinanceDatabase older = FinanceDatabase(throwawayDatabase(file));
      await older.into(older.categoryBudgetLimits).insert(CategoryBudgetLimitsCompanion.insert(
            categoryLimitPk: const Value("l"),
            categoryFk: "food",
            budgetFk: "household",
            amount: 400,
            dateTimeModified: Value(DateTime(2026, 10, 9)),
          ));
      global.database = a.db;
      await mergeSharedDatabase(a.db, older, remoteVersion: 1009);
      await older.close();
      expect(await stored(a), ["2026-10-01: 1000", "2026-12-01: 1000", "Household: 1200"]);
      BudgetHistory history = await loadBudgetHistory(a.db, "household");
      List<int> limits = [
        for (int month in [9, 10, 11, 12])
          history.periodAt(DateTime(2026, month, 5)).categoryLimits.length,
      ];
      expect(limits, [0, 1, 1, 1]);
    });
  });
}

import 'dart:io';

import 'package:budget/database/generatePreviewData.dart';
import 'package:budget/database/initializeDefaultDatabase.dart';
import 'package:budget/database/rowVersions.dart' show readRowVersions;
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/sharedSync.dart';
import 'package:budget/struct/syncRegistry.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/sync_harness.dart';
import 'helpers/widget_harness.dart';

// A user tries the demo on a new device and then turns on sync. The demo writes rows with short keys, "0", "10" and
// "11", which older versions of Cashew also gave to a user's own rows. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;
  late Device used, fresh;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });
  setUp(() {
    folder = Directory.systemTemp.createTempSync('cashcaval-demo');
    used = Device("used", folder);
    fresh = Device("fresh", folder);
  });
  tearDown(() async {
    await used.db.close();
    await fresh.db.close();
    // Windows keeps the files of a failed test open.
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      print("Could not remove ${folder.path}: $e");
    }
  });

  DateTime lastWeek() => DateTime.now().subtract(const Duration(days: 7));

  // The user's own accounts, budgets and goals, and a default category that they renamed.
  Future<void> fillUsed() async {
    FinanceDatabase db = global.database = used.db;
    await createDefaultCategories();
    await db.createOrUpdateCategory(
        (await db.getCategoryInstanceOrNull("1"))!.copyWith(name: "Restaurants"),
        customDateTimeModified: lastWeek());
    for (String pk in ["0", "10", "11"]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(pk), name: "Account $pk", currency: Value("ron"), order: 0,
          dateTimeModified: Value(lastWeek())));
    }
    for (String pk in ["10", "11"]) {
      await db.into(db.budgets).insert(BudgetsCompanion.insert(
          budgetPk: Value(pk), name: "Budget $pk", amount: 100, startDate: DateTime(2026),
          endDate: DateTime(2027), periodLength: 1, order: 0, dateTimeModified: Value(lastWeek())));
      await db.into(db.objectives).insert(ObjectivesCompanion.insert(
          objectivePk: Value(pk), name: "Goal $pk", amount: 100, order: 0,
          dateTimeModified: Value(lastWeek())));
    }
  }

  Future<Map<String, String>> names(Device d) async => {
        for (String table in ["wallets", "budgets", "objectives", "categories"])
          for (QueryRow row in await d.db.customSelect("SELECT * FROM $table").get())
            "$table ${row.data[syncedTables.firstWhere((t) => t.name == table).primaryKey]}":
                "${row.data["name"]} ${row.data["currency"]}",
      };

  test("the demo on a new device leaves nothing that wins over the user's data", () async {
    await loadTestSettings({
      "selectedWalletPk": "0",
      "cachedCurrencyExchange": {"eur": 0.9, "ron": 4.5, "btc": 0.00001, "usd": 1},
    });
    await fillUsed();
    Map<String, String> before = await names(used);

    global.database = fresh.db;
    await initializeDefaultDatabase();
    await generatePreviewData();
    expect((await names(fresh))["wallets 0"], "Bank usd");
    await deletePreviewData();
    expect(await fresh.db.select(fresh.db.transactions).get(), isEmpty);

    await mergeSharedDatabase(fresh.db, used.db);
    await mergeSharedDatabase(used.db, fresh.db);
    // The new device also brings the Deposits category.
    expect((await names(used))..removeWhere((key, _) => !before.containsKey(key)), before);
    expect(await names(fresh), await names(used));
  });

  test("the demo keeps a default category that the user changed in it", () async {
    await loadTestSettings({
      "selectedWalletPk": "0",
      "cachedCurrencyExchange": {"eur": 0.9, "ron": 4.5, "btc": 0.00001, "usd": 1},
    });
    global.database = fresh.db;
    await initializeDefaultDatabase();
    await generatePreviewData();
    await fresh.db.createOrUpdateCategory(
        (await fresh.db.getCategoryInstanceOrNull("1"))!.copyWith(name: "Restaurants"));
    await deletePreviewData();
    TransactionCategory category = (await fresh.db.getCategoryInstanceOrNull("1"))!;
    expect(category.name, "Restaurants");
    expect(category.dateTimeModified!.year, greaterThan(1970));
    expect((await fresh.db.getCategoryInstanceOrNull("2"))!.dateTimeModified!.year, lessThan(1970));
  });

  test("clearing the delete logs also forgets the deletions", () async {
    global.database = fresh.db;
    await fresh.addTransaction("t1", DateTime.now());
    await fresh.deleteTransaction("t1");
    expect((await readRowVersions(fresh.db))["transactions"]!["t1"]!.deleted, isTrue);
    expect(await fresh.db.deleteAllDeleteLogs(), 1);
    expect((await readRowVersions(fresh.db))["transactions"], isNull);
  });
}

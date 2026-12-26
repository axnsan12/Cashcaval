import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/settingsTables.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

import 'helpers/passing_time.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  DateTime day(int d) => DateTime(2026, 12, d, 9);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });
  setUp(() {
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
  });
  tearDown(() => db.close());

  Future<List<(DeleteLogType, String)>> deleteLogs() async => [
    for (DeleteLog log in await db.select(db.deleteLogs).get())
      (log.type, log.entryPk),
  ];

  test('the current rate is the row with the latest day, and a null row removes it', () {
    expect(
      currentCustomRates([
        ("eur", "2026-11-01", 0.9),
        ("eur", "2026-12-01", 0.85),
        ("ron", "2026-11-01", 4.6),
        ("ron", "2026-12-01", null),
      ]),
      {"eur": 0.85},
    );
  });

  test('Cashew\'s settings move into the tables, and a second move changes nothing', () async {
    await db
        .into(db.transactions)
        .insert(
          TransactionsCompanion.insert(
            transactionPk: Value("t1"),
            name: "Coffee",
            amount: -3,
            note: "",
            categoryFk: "0",
          ),
        );
    Map<String, dynamic> settings = {
      customCurrenciesKey: ["btc", "gold"],
      customCurrencyAmountsKey: {"btc": 0.00001, "eur": 0.9},
      pinnedTransactionPksKey: ["t1"],
    };
    await moveSettingsIntoTables(db, settings, now: day(17));
    await moveSettingsIntoTables(db, settings, now: day(18));

    Map<String, dynamic> values = await readTableBackedSettings(db);
    expect(values[customCurrenciesKey], ["btc", "gold"]);
    expect(values[customCurrencyAmountsKey], {"btc": 0.00001, "eur": 0.9});
    expect(values[pinnedTransactionPksKey], ["t1"]);
    expect(
      (await db.select(db.customRates).get()).map((r) => r.customRatePk),
      unorderedEquals(["btc:2026-12-17", "eur:2026-12-17"]),
    );
  });

  test('a currency that already has rates keeps them, and new pins go after stored ones', () async {
    await setCustomRate(db, "eur", 0.85, now: day(10));
    await savePinnedTransactions(db, ["t2"]);
    await moveSettingsIntoTables(db, {
      customCurrencyAmountsKey: {"eur": 0.9},
      pinnedTransactionPksKey: ["t1", "t2"],
    });
    Map<String, dynamic> values = await readTableBackedSettings(db);
    expect(values[customCurrencyAmountsKey], {"eur": 0.85});
    expect(values[pinnedTransactionPksKey], ["t2", "t1"]);
  });

  test('removing a pin writes its delete log, and a move rewrites only the moved pins', () async {
    await savePinnedTransactions(db, ["a", "b", "c"]);
    await letTimePass([db]);
    Map<String, DateTime?> before = {
      for (PinnedTransaction pin
          in await db.select(db.pinnedTransactions).get())
        pin.transactionPk: pin.dateTimeModified,
    };
    await savePinnedTransactions(db, ["a", "c"]);
    expect((await readTableBackedSettings(db))[pinnedTransactionPksKey], [
      "a",
      "c",
    ]);
    expect(await deleteLogs(), [(DeleteLogType.PinnedTransaction, "b")]);
    Map<String, DateTime?> after = {
      for (PinnedTransaction pin
          in await db.select(db.pinnedTransactions).get())
        pin.transactionPk: pin.dateTimeModified,
    };
    expect(after["a"], before["a"]);
    expect(after["c"], isNot(before["c"]));
  });

  test(
    'removing a custom currency logs it and ends its rate from today',
    () async {
      await addCustomCurrency(db, "gold");
      await setCustomRate(db, "gold", 0.02, now: day(1));
      await removeCustomCurrency(db, "gold");
      Map<String, dynamic> values = await readTableBackedSettings(db);
      expect(values[customCurrenciesKey], isEmpty);
      expect(values[customCurrencyAmountsKey], isEmpty);
      expect(await deleteLogs(), [(DeleteLogType.CustomCurrency, "gold")]);
      expect(
        (await db.select(db.customRates).get()).map((r) => r.unitsPerUsd),
        unorderedEquals([0.02, null]),
      );
    },
  );

  test('the settings row in the database leaves out the table-backed keys and secrets', () {
    expect(
      settingsForDatabase({
        "theme": "dark",
        "apiKey": "not-a-real-key",
        customCurrenciesKey: ["btc"],
        customCurrencyAmountsKey: {"btc": 1.0},
        pinnedTransactionPksKey: ["t1"],
      }),
      {"theme": "dark"},
    );
  });

  test(
    'Export to Cashew writes the values back into the settings row',
    () async {
      Directory folder = Directory.systemTemp.createTempSync(
        'cashcaval-settings-tables',
      );
      await addCustomCurrency(db, "btc");
      await setCustomRate(db, "btc", 0.00002, now: day(1));
      await savePinnedTransactions(db, ["t9"]);
      await db
          .into(db.appSettings)
          .insert(
            AppSettingsCompanion.insert(
              settingsPk: Value(0),
              settingsJSON: jsonEncode({"theme": "dark"}),
            ),
          );
      File snapshot = File('${folder.path}/snapshot.sqlite');
      await db.customStatement('VACUUM INTO ?', [snapshot.path]);

      Database exported = sqlite3.open(snapshot.path);
      writeTableBackedSettingsForCashew(exported);
      Map settings = jsonDecode(
        exported
                .select('SELECT settings_j_s_o_n FROM app_settings')
                .single
                .values
                .first
            as String,
      );
      expect(settings, {
        "theme": "dark",
        customCurrenciesKey: ["btc"],
        customCurrencyAmountsKey: {"btc": 0.00002},
        pinnedTransactionPksKey: ["t9"],
      });
      exported.dispose();
      folder.deleteSync(recursive: true);
    },
  );
}

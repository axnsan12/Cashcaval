import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/cashewExport.dart';
import 'package:drift/drift.dart';
import 'package:sqlite3/common.dart' show CommonDatabase, Row;

// Settings keys whose values live in synced tables: custom currencies, custom rates and pinned
// transactions. appStateSettings keeps a copy for code that reads them synchronously; the tables are
// the source, and the copy never goes into the database's settings row.
const String customCurrenciesKey = "customCurrencies";
const String customCurrencyAmountsKey = "customCurrencyAmounts";
const String pinnedTransactionPksKey = "pinnedTransactionPks";
const List<String> tableBackedSettingsKeys = [
  customCurrenciesKey,
  customCurrencyAmountsKey,
  pinnedTransactionPksKey,
];

// Returns the date part of `time` as YYYY-MM-DD.
String dayOf(DateTime time) =>
    time.year.toString().padLeft(4, "0") +
    "-" +
    time.month.toString().padLeft(2, "0") +
    "-" +
    time.day.toString().padLeft(2, "0");

String customRatePk(String currencyCode, String day) =>
    currencyCode + ":" + day;

// The current custom rate of each currency: the value of its row with the latest day. A currency
// whose latest row removes the rate has none.
Map<String, double> currentCustomRates(
  Iterable<(String currency, String day, double? unitsPerUsd)> rows,
) {
  Map<String, (String, double?)> latest = {};
  for ((String, String, double?) row in rows) {
    (String, double?)? known = latest[row.$1];
    if (known == null || row.$2.compareTo(known.$1) > 0) {
      latest[row.$1] = (row.$2, row.$3);
    }
  }
  return {
    for (MapEntry<String, (String, double?)> entry in latest.entries)
      if (entry.value.$2 != null) entry.key: entry.value.$2!,
  };
}

// The values of the table-backed settings keys, as appStateSettings holds them.
Future<Map<String, dynamic>> readTableBackedSettings(FinanceDatabase db) async {
  List<CustomCurrency> currencies =
      await (db.select(db.customCurrencies)..orderBy([
            (c) => OrderingTerm.asc(c.dateCreated),
            (c) => OrderingTerm.asc(c.currencyCode),
          ]))
          .get();
  List<CustomRate> rates = await db.select(db.customRates).get();
  List<PinnedTransaction> pins = await (db.select(
    db.pinnedTransactions,
  )..orderBy([(p) => OrderingTerm.asc(p.order)])).get();
  return {
    customCurrenciesKey: [for (CustomCurrency c in currencies) c.currencyCode],
    customCurrencyAmountsKey: currentCustomRates(
      rates.map((rate) => (rate.currencyCode, rate.day, rate.unitsPerUsd)),
    ),
    pinnedTransactionPksKey: [
      for (PinnedTransaction p in pins) p.transactionPk,
    ],
  };
}

Future<void> addCustomCurrency(FinanceDatabase db, String currencyCode) async {
  await db
      .into(db.customCurrencies)
      .insert(
        CustomCurrenciesCompanion.insert(
          currencyCode: currencyCode.trim(),
          dateTimeModified: Value(DateTime.now()),
        ),
        mode: InsertMode.insertOrReplace,
      );
}

// Removes a currency the user added, and its custom rate from today on.
Future<void> removeCustomCurrency(
  FinanceDatabase db,
  String currencyCode,
) async {
  await db.createDeleteLog(DeleteLogType.CustomCurrency, currencyCode);
  await (db.delete(
    db.customCurrencies,
  )..where((c) => c.currencyCode.equals(currencyCode))).go();
  await setCustomRate(db, currencyCode, null);
}

// Sets the custom rate of a currency from today on, in units per US dollar. Null removes it.
Future<void> setCustomRate(
  FinanceDatabase db,
  String currencyCode,
  double? unitsPerUsd, {
  DateTime? now,
}) async {
  String day = dayOf(now ?? DateTime.now());
  if (unitsPerUsd == null) {
    List<CustomRate> rows = await (db.select(
      db.customRates,
    )..where((r) => r.currencyCode.equals(currencyCode))).get();
    if (rows.isEmpty) return;
  }
  await db
      .into(db.customRates)
      .insert(
        CustomRatesCompanion.insert(
          customRatePk: customRatePk(currencyCode, day),
          currencyCode: currencyCode,
          day: day,
          unitsPerUsd: Value(unitsPerUsd),
          dateTimeModified: Value(now ?? DateTime.now()),
        ),
        mode: InsertMode.insertOrReplace,
      );
}

// Stores the pinned transactions in the given order. Removed pins get delete logs; only pins whose
// place changed are rewritten.
Future<void> savePinnedTransactions(
  FinanceDatabase db,
  List<String> transactionPks,
) async {
  Map<String, PinnedTransaction> stored = {
    for (PinnedTransaction pin in await db.select(db.pinnedTransactions).get())
      pin.transactionPk: pin,
  };
  for (String pk in stored.keys) {
    if (transactionPks.contains(pk)) continue;
    await db.createDeleteLog(DeleteLogType.PinnedTransaction, pk);
    await (db.delete(
      db.pinnedTransactions,
    )..where((p) => p.transactionPk.equals(pk))).go();
  }
  for (int order = 0; order < transactionPks.length; order++) {
    String pk = transactionPks[order];
    if (stored[pk]?.order == order) continue;
    await db
        .into(db.pinnedTransactions)
        .insert(
          PinnedTransactionsCompanion.insert(
            transactionPk: pk,
            order: order,
            dateTimeModified: Value(DateTime.now()),
          ),
          mode: InsertMode.insertOrReplace,
        );
  }
}

// Copies the values that Cashew and older Cashcaval versions keep in the settings into the tables. A
// currency that already has rates keeps them; currencies and pins merge by key, new pins after the
// stored ones.
Future<void> moveSettingsIntoTables(
  FinanceDatabase db,
  Map<String, dynamic> settings, {
  DateTime? now,
}) async {
  DateTime time = now ?? DateTime.now();
  Object? currencies = settings[customCurrenciesKey];
  if (currencies is List) {
    for (Object? code in currencies) {
      if (code is! String || code.isEmpty) continue;
      await db
          .into(db.customCurrencies)
          .insert(
            CustomCurrenciesCompanion.insert(
              currencyCode: code,
              dateTimeModified: Value(time),
            ),
            mode: InsertMode.insertOrIgnore,
          );
    }
  }
  Object? amounts = settings[customCurrencyAmountsKey];
  if (amounts is Map) {
    Set<String> withRates = {
      for (CustomRate rate in await db.select(db.customRates).get())
        rate.currencyCode,
    };
    for (MapEntry<dynamic, dynamic> amount in amounts.entries) {
      if (amount.key is! String || amount.value is! num) continue;
      if (withRates.contains(amount.key)) continue;
      await setCustomRate(
        db,
        amount.key,
        (amount.value as num).toDouble(),
        now: time,
      );
    }
  }
  Object? pins = settings[pinnedTransactionPksKey];
  if (pins is List) {
    List<String> stored = [
      for (PinnedTransaction pin in await (db.select(
        db.pinnedTransactions,
      )..orderBy([(p) => OrderingTerm.asc(p.order)])).get())
        pin.transactionPk,
    ];
    List<String> merged = [...stored];
    for (Object? pk in pins) {
      if (pk is String && !merged.contains(pk)) merged.add(pk);
    }
    if (merged.length != stored.length) {
      await savePinnedTransactions(db, merged);
    }
  }
}

// Writes the three keys back into the settings row of an Export to Cashew snapshot, so Cashew shows
// the same currencies, rates and pins. A key the settings lack is written only when its table holds
// values.
void writeTableBackedSettingsForCashew(CommonDatabase snapshot) {
  List<Row> settingsRows = snapshot.select(
    'SELECT settings_pk, settings_j_s_o_n FROM app_settings ORDER BY settings_pk LIMIT 1',
  );
  if (settingsRows.isEmpty) return;
  Map<String, dynamic> settings = Map<String, dynamic>.from(
    json.decode(settingsRows.first['settings_j_s_o_n'] as String) as Map,
  );
  Map<String, Object> values = {
    customCurrenciesKey: [
      for (Row row in snapshot.select(
        'SELECT currency_code FROM custom_currencies '
        'ORDER BY date_created, currency_code',
      ))
        row['currency_code'] as String,
    ],
    customCurrencyAmountsKey: currentCustomRates([
      for (Row row in snapshot.select(
        'SELECT currency_code, day, units_per_usd FROM custom_rates',
      ))
        (
          row['currency_code'] as String,
          row['day'] as String,
          (row['units_per_usd'] as num?)?.toDouble(),
        ),
    ]),
    pinnedTransactionPksKey: [
      for (Row row in snapshot.select(
        'SELECT transaction_pk FROM pinned_transactions ORDER BY "order"',
      ))
        row['transaction_pk'] as String,
    ],
  };
  for (MapEntry<String, Object> value in values.entries) {
    bool empty = value.value is List
        ? (value.value as List).isEmpty
        : (value.value as Map).isEmpty;
    if (empty && !settings.containsKey(value.key)) continue;
    settings[value.key] = value.value;
  }
  snapshot.execute(
    'UPDATE app_settings SET settings_j_s_o_n = ? WHERE settings_pk = ?',
    [json.encode(settings), settingsRows.first['settings_pk']],
  );
}

const CashewExportStep tableBackedSettingsExportStep = CashewExportStep(
  apply: writeTableBackedSettingsForCashew,
  lostKey: "export-to-cashew-lost-rate-history",
);

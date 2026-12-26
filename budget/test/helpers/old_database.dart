import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:drift_dev/api/migrations_native.dart';

import '../generated_migrations/schema.dart';

// A transaction of an old file: its key, title, note and modification date.
typedef OldTransaction = (String pk, String name, String note, DateTime modified);

// Writes a database file of the last schema version before people to `path`, with `rows` in it.
Future<File> databaseBeforePeople(String path, List<OldTransaction> rows) async {
  int version = peopleSchemaVersion - 1;
  final schema = await SchemaVerifier(GeneratedHelper()).schemaAt(version);
  for (var (String pk, String name, String note, DateTime modified) in rows) {
    int seconds = modified.millisecondsSinceEpoch ~/ 1000;
    schema.rawDatabase.execute(
      "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, date_created, "
      "date_time_modified) VALUES (?, ?, -1, ?, '0', ?, ?)",
      [pk, name, note, seconds, seconds],
    );
  }
  schema.rawDatabase.execute('PRAGMA user_version = $version');
  File file = File(path);
  if (file.existsSync()) file.deleteSync();
  schema.rawDatabase.execute('VACUUM INTO ?', [path]);
  schema.rawDatabase.close();
  return file;
}

// Writes a database file of version 7.2.0 (schema 1009) to `path`, with `rows` in it and logs for the transactions that
// were deleted. It has settings, as the shared database of a sync does.
Future<File> databaseOf720(
  String path,
  List<OldTransaction> rows, {
  Map<String, DateTime> deleted = const {},
}) async {
  const int version = 1009;
  final schema = await SchemaVerifier(GeneratedHelper()).schemaAt(version);
  int seconds(DateTime time) => time.millisecondsSinceEpoch ~/ 1000;
  for (var (String pk, String name, String note, DateTime modified) in rows) {
    schema.rawDatabase.execute(
      "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, date_created, "
      "date_time_modified) VALUES (?, ?, -1, ?, '0', ?, ?)",
      [pk, name, note, seconds(modified), seconds(modified)],
    );
  }
  deleted.forEach((pk, time) {
    schema.rawDatabase.execute(
      "INSERT INTO delete_logs (delete_log_pk, entry_pk, type, date_time_modified) VALUES (?, ?, ?, ?)",
      ["log-$pk", pk, DeleteLogType.Transaction.index, seconds(time)],
    );
  });
  schema.rawDatabase.execute(
    "INSERT INTO app_settings (settings_pk, settings_j_s_o_n, date_updated) VALUES (0, 'from 7.2.0', ?)",
    [seconds(DateTime(2026, 12))],
  );
  schema.rawDatabase.execute('PRAGMA user_version = $version');
  File file = File(path);
  if (file.existsSync()) file.deleteSync();
  schema.rawDatabase.execute('VACUUM INTO ?', [path]);
  schema.rawDatabase.close();
  return file;
}

// Writes a database file of schema version 1005, from before composites had a category, to `path`,
// with a composite `compositePk` named `name`. Its two items are −10 in "groceries" and −20 in
// "household" on the account "card", all last changed at `modified`.
Future<File> databaseBeforeCompositeCategories(
  String path, {
  required String compositePk,
  required String name,
  required DateTime modified,
}) async {
  const int version = 1005;
  final schema = await SchemaVerifier(GeneratedHelper()).schemaAt(version);
  int seconds = modified.millisecondsSinceEpoch ~/ 1000;
  int old = DateTime(2026).millisecondsSinceEpoch ~/ 1000;
  schema.rawDatabase.execute(
    "INSERT INTO wallets (wallet_pk, name, date_created, date_time_modified, \"order\") "
    "VALUES ('card', 'card', 0, ?, 0)",
    [old],
  );
  for (var (int order, String pk) in ["groceries", "household"].indexed) {
    schema.rawDatabase.execute(
      "INSERT INTO categories (category_pk, name, date_created, date_time_modified, \"order\") "
      "VALUES (?, ?, 0, ?, ?)",
      [pk, pk, old, order],
    );
  }
  schema.rawDatabase.execute(
    "INSERT INTO composite_transactions (composite_pk, name, date_created, date_time_modified) "
    "VALUES (?, ?, ?, ?)",
    [compositePk, name, old, seconds],
  );
  for (var (int order, (String pk, double amount, String category)) in [
    ("item-0", -10.0, "groceries"),
    ("item-1", -20.0, "household"),
  ].indexed) {
    schema.rawDatabase.execute(
      "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, wallet_fk, "
      "date_created, date_time_modified, paid, composite_fk, composite_order) "
      "VALUES (?, ?, ?, '', ?, 'card', ?, ?, 1, ?, ?)",
      [pk, pk, amount, category, old, seconds, compositePk, order],
    );
  }
  schema.rawDatabase.execute('PRAGMA user_version = $version');
  File file = File(path);
  if (file.existsSync()) file.deleteSync();
  schema.rawDatabase.execute('VACUUM INTO ?', [path]);
  schema.rawDatabase.close();
  return file;
}

// A balance correction of an old file: its key, amount, account, seconds after 2025-06-01 08:00:30, and the key of the
// row that it names.
typedef OldCorrection = (String pk, double amount, String wallet, int second, String? names);

// Writes a database file of the last schema version before the links of old transfers to `path`, with the accounts
// "card", "cash" and "trip" in one currency and `rows` in it, each last changed at `modified` by another device.
Future<File> databaseWithTransfers(
  String path, {
  required List<OldCorrection> rows,
  required DateTime modified,
}) async {
  const int version = 1012;
  final schema = await SchemaVerifier(GeneratedHelper()).schemaAt(version);
  int seconds(DateTime time) => time.millisecondsSinceEpoch ~/ 1000;
  int old = seconds(DateTime(2025));
  for (String wallet in ["card", "cash", "trip"]) {
    schema.rawDatabase.execute(
      "INSERT INTO wallets (wallet_pk, name, currency, date_created, date_time_modified, \"order\") "
      "VALUES (?, ?, 'ron', ?, ?, 0)",
      [wallet, wallet, old, old],
    );
  }
  schema.rawDatabase.execute(
    "INSERT INTO categories (category_pk, name, date_created, date_time_modified, \"order\") "
    "VALUES ('0', 'Balance Correction', ?, ?, 0)",
    [old, old],
  );
  for (OldCorrection row in rows) {
    schema.rawDatabase.execute(
      "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, wallet_fk, income, paid, "
      "date_created, original_date_due, date_time_modified, paired_transaction_fk) "
      "VALUES (?, ?, ?, '', '0', ?, ?, 1, ?, ?, ?, ?)",
      [
        row.$1,
        row.$1,
        row.$2,
        row.$3,
        row.$2 > 0 ? 1 : 0,
        seconds(DateTime(2025, 6, 1, 8, 0, 30)) + row.$4,
        old,
        seconds(modified),
        row.$5,
      ],
    );
    schema.rawDatabase.execute(
      "INSERT INTO row_versions (synced_table, row_pk, changed_at, origin, deleted, unsent) "
      "VALUES ('transactions', ?, ?, 'older', 0, 0)",
      [row.$1, modified.millisecondsSinceEpoch],
    );
  }
  schema.rawDatabase.execute('PRAGMA user_version = $version');
  File file = File(path);
  if (file.existsSync()) file.deleteSync();
  schema.rawDatabase.execute('VACUUM INTO ?', [path]);
  schema.rawDatabase.close();
  return file;
}

// Writes a database file of a schema version before budget spans to `path`, with the monthly budget "household",
// named "Household", whose limit became `amount` at `modified`. From version 1010 on, the budget has a row version of
// that very millisecond.
Future<File> databaseBeforeBudgetSpans(
  String path, {
  required int version,
  required double amount,
  required DateTime modified,
}) async {
  final schema = await SchemaVerifier(GeneratedHelper()).schemaAt(version);
  int milliseconds = modified.millisecondsSinceEpoch;
  int start = DateTime(2026, 3).millisecondsSinceEpoch ~/ 1000;
  schema.rawDatabase.execute(
    "INSERT INTO budgets (budget_pk, name, amount, start_date, end_date, period_length, reoccurrence, "
    "date_created, date_time_modified, \"order\") VALUES ('household', 'Household', ?, ?, ?, 1, ?, ?, ?, 0)",
    [amount, start, start, BudgetReoccurence.monthly.index, start, milliseconds ~/ 1000],
  );
  if (version >= 1010) {
    schema.rawDatabase.execute(
      "INSERT INTO row_versions (synced_table, row_pk, changed_at, origin, deleted, unsent) "
      "VALUES ('budgets', 'household', ?, 'older', 0, 0)",
      [milliseconds],
    );
  }
  schema.rawDatabase.execute('PRAGMA user_version = $version');
  File file = File(path);
  if (file.existsSync()) file.deleteSync();
  schema.rawDatabase.execute('VACUUM INTO ?', [path]);
  schema.rawDatabase.close();
  return file;
}

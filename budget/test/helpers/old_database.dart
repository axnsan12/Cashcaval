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

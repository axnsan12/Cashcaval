import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:sqlite3/sqlite3.dart';

typedef Query = Future<List<Map<String, Object?>>> Function(String sql);

// Describes the schema as columns, indexes and foreign keys per table, ignoring two differences in
// DDL text that do not change the schema:
// - defaults declared as Constant(DateTime.now()) hold the time the table was created, so they differ
//   between any two databases;
// - Cashew's ALTER TABLE statements write `DEFAULT (0)` and `DEFAULT (NULL)` where drift writes
//   `DEFAULT 0` and no default.
// Column order is ignored too, since migrations append columns.
Future<Map<String, Object?>> describeSchema(Query query) async {
  String? normalizeDefault(String column, Object? value) {
    if (value == null) return null;
    // Defaults declared as Constant(DateTime.now()) hold a Unix time in seconds.
    if (RegExp(r'^\d{9,}$').hasMatch(value.toString())) return '<time>';
    String text = value.toString();
    while (text.startsWith('(') && text.endsWith(')')) {
      text = text.substring(1, text.length - 1);
    }
    return text.toUpperCase() == 'NULL' ? null : text;
  }

  Map<String, Object?> schema = {};
  List<Map<String, Object?>> tables = await query(
    "SELECT name FROM sqlite_master WHERE type = 'table' "
    "AND name NOT LIKE 'sqlite_%' ORDER BY name",
  );
  for (Map<String, Object?> table in tables) {
    String name = table['name'] as String;
    List<String> columns = [
      for (Map<String, Object?> column in await query(
        'PRAGMA table_info("$name")',
      ))
        '${column['name']} ${column['type']} notnull=${column['notnull']} '
            'pk=${column['pk']} default=${normalizeDefault(column['name'] as String, column['dflt_value'])}',
    ]..sort();
    List<String> indexes = [];
    for (Map<String, Object?> index in await query(
      'PRAGMA index_list("$name")',
    )) {
      if (index['origin'] != 'c') continue;
      List<Map<String, Object?>> indexColumns = await query(
        'PRAGMA index_info("${index['name']}")',
      );
      indexes.add(
        '${index['name']}: '
        '${indexColumns.map((column) => column['name']).join(', ')}',
      );
    }
    indexes.sort();
    List<String> foreignKeys = [
      for (Map<String, Object?> key in await query(
        'PRAGMA foreign_key_list("$name")',
      ))
        '${key['from']} -> ${key['table']}.${key['to']}',
    ]..sort();
    schema[name] = {
      'columns': columns,
      'indexes': indexes,
      'foreignKeys': foreignKeys,
    };
  }
  return schema;
}

Query rawQuery(Database database) =>
    (String sql) async => database.select(sql).toList();

Query driftQuery(FinanceDatabase database) =>
    (String sql) async => (await database.customSelect(sql).get())
        .map((row) => row.data)
        .toList();

// Loads one of Cashew's schemas as its backup files store them (test/fixtures/cashew_schema_v*.sql).
// The fixtures stand for Cashew's frozen default timestamps with <frozen-ts>, which becomes
// `frozenTimestamp`.
Database cashewSchema(
  String file,
  int userVersion, {
  String frozenTimestamp = '0',
}) {
  Database database = sqlite3.openInMemory();
  String ddl = File('test/fixtures/$file')
      .readAsStringSync()
      .replaceAll('<frozen-ts>', frozenTimestamp);
  for (String statement in ddl.split(';')) {
    // The dump includes SQLite's internal tables, which cannot be created.
    if (statement.trim().isEmpty || statement.contains('sqlite_')) continue;
    database.execute(statement);
  }
  database.execute('PRAGMA user_version = $userVersion');
  return database;
}

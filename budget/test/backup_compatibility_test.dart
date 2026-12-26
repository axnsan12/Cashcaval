import 'dart:io';
import 'dart:typed_data';

import 'package:budget/database/tables.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'helpers/throwaway_database.dart';

// Returns the bytes of an empty SQLite database with the given user_version.
Uint8List databaseFile(int userVersion) {
  Directory folder = Directory.systemTemp.createTempSync('cashcaval-test');
  File file = File('${folder.path}/db.sqlite');
  Database database = sqlite3.open(file.path);
  database.execute('CREATE TABLE t (x)');
  database.execute('PRAGMA user_version = $userVersion');
  database.dispose();
  Uint8List bytes = file.readAsBytesSync();
  folder.deleteSync(recursive: true);
  return bytes;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('databaseFileProblem', () {
    test('accepts Cashew and Cashcaval files up to the current schema', () {
      for (int version in [33, 46, 48, newestCashewSchemaVersion]) {
        expect(databaseFileProblem(databaseFile(version)), isNull,
            reason: 'v$version');
      }
    });

    test('refuses newer Cashew and Cashcaval files', () {
      expect(databaseFileProblem(databaseFile(newestCashewSchemaVersion + 1)),
          isNotNull);
      expect(databaseFileProblem(databaseFile(999)), isNotNull);
      expect(databaseFileProblem(databaseFile(schemaVersionGlobal + 1000)),
          isNotNull);
    });

    test('refuses files that are not backups', () {
      expect(databaseFileProblem(Uint8List.fromList('not a database'.codeUnits)),
          isNotNull);
      expect(databaseFileProblem(databaseFile(0)), isNotNull);
    });
  });

  test('a repeat day comes back from a backup', () async {
    Directory folder = Directory.systemTemp.createTempSync('cashcaval-test');
    File backup = File('${folder.path}/backup.sqlite');
    FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
    await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value("rent"),
          name: "Rent",
          amount: -900,
          note: "",
          categoryFk: "0",
          dateCreated: Value(DateTime(2027, 2, 28, 9)),
          repeatDay: Value(31),
        ));
    Transaction before = await db.getTransactionFromPk("rent");
    await db.customStatement('VACUUM INTO ?', [backup.path]);
    List<String> indexNames =
        db.localIndexes.map((index) => index.entityName).toList();
    await db.close();
    prepareExportSnapshot(sqlite3.open(backup.path), indexNames);

    FinanceDatabase restored = FinanceDatabase(throwawayDatabase(backup));
    expect(await restored.getTransactionFromPk("rent"), before);
    expect(before.repeatDay, 31);
    await restored.close();
    folder.deleteSync(recursive: true);
  });

  test('export snapshots leave out the local indexes and keep the schema version',
      () async {
    Directory folder = Directory.systemTemp.createTempSync('cashcaval-test');
    File snapshot = File('${folder.path}/snapshot.sqlite');
    FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
    await db.customStatement('VACUUM INTO ?', [snapshot.path]);
    List<String> indexNames =
        db.localIndexes.map((index) => index.entityName).toList();
    expect(indexNames, hasLength(16));
    await db.close();

    prepareExportSnapshot(sqlite3.open(snapshot.path), indexNames);

    Database exported = sqlite3.open(snapshot.path);
    expect(
        exported
            .select("SELECT name FROM sqlite_master WHERE type = 'index'")
            .map((row) => row['name'])
            .where(indexNames.contains),
        isEmpty);
    expect(exported.select('PRAGMA user_version').first['user_version'],
        schemaVersionGlobal);
    exported.dispose();
    Uint8List bytes = snapshot.readAsBytesSync();
    expect(databaseFileProblem(bytes), isNull);
    // What an upload leaves that stopped before the end.
    expect(databaseFileProblem(Uint8List.sublistView(bytes, 0, bytes.length - 1)), "backup-incomplete");
    folder.deleteSync(recursive: true);
  });
}

import 'dart:io';

import 'package:budget/database/rowVersions.dart' show createRowVersionTriggers, pauseRowVersionTriggers;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/sharedSync.dart';
import 'package:budget/struct/syncRegistry.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/sync_harness.dart';

// Two tables that exist only in these tests: parents, and children that point at them.
const int parentLogType = 900;
const int childLogType = 901;
const SyncedTable testParents = SyncedTable(
  "test_parents",
  "parent_pk",
  parentLogType,
);
const SyncedTable testChildren = SyncedTable(
  "test_children",
  "child_pk",
  childLogType,
  parents: [SyncParent(parentLogType, "parent_fk")],
);

int seconds(DateTime time) => time.millisecondsSinceEpoch ~/ 1000;

extension on Device {
  Future<void> createTestTables() async {
    await db.customStatement(
      'CREATE TABLE test_parents (parent_pk TEXT PRIMARY KEY, '
      'name TEXT NOT NULL, date_time_modified INTEGER NULL)',
    );
    await db.customStatement(
      'CREATE TABLE test_children (child_pk TEXT PRIMARY KEY, '
      'parent_fk TEXT NOT NULL, name TEXT NOT NULL, date_time_modified INTEGER NULL)',
    );
    // The app's own trigger on the delete logs doesn't know the test tables.
    await db.customStatement('DROP TRIGGER temp.delete_logs_version_insert');
    await createRowVersionTriggers(db, tables: [...syncedTables, testParents, testChildren]);
  }

  Future<void> putParent(String pk, String name, DateTime modified) =>
      db.customStatement(
        'INSERT OR REPLACE INTO test_parents VALUES (?, ?, ?)',
        [pk, name, seconds(modified)],
      );

  Future<void> putChild(
    String pk,
    String parent,
    String name,
    DateTime modified,
  ) => db.customStatement(
    'INSERT OR REPLACE INTO test_children VALUES (?, ?, ?, ?)',
    [pk, parent, name, seconds(modified)],
  );

  Future<void> logDeletion(int type, String pk, DateTime when) =>
      db.customStatement(
        'INSERT INTO delete_logs (delete_log_pk, entry_pk, type, date_time_modified) '
        'VALUES (?, ?, ?, ?)',
        ["$type-$pk-${seconds(when)}", pk, type, seconds(when)],
      );

  // Deletes a parent with one log, and its children with none, as feature code does. The time lies in the past, so the
  // trigger that would give the children tombstones of now stays off. Their deletion follows from the parent's, as in a
  // file of an older version.
  Future<void> deleteParent(String pk, DateTime when) async {
    await logDeletion(parentLogType, pk, when);
    await db.customStatement('DELETE FROM test_parents WHERE parent_pk = ?', [
      pk,
    ]);
    await pauseRowVersionTriggers(db, true);
    await db.customStatement('DELETE FROM test_children WHERE parent_fk = ?', [pk]);
    await pauseRowVersionTriggers(db, false);
  }

  Future<Map<String, String>> names(String table, String pk) async => {
    for (QueryRow row in await db.customSelect('SELECT * FROM $table').get())
      row.read<String>(pk): row.read<String>("name"),
  };

  Future<SyncResult> syncTest(
    FakeRemote remote,
    DateTime Function() clock,
  ) => sync(
    remote,
    clock: clock,
    tables: [...syncedTables, testParents, testChildren],
  );
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;
  late DateTime now;
  late FakeRemote remote;
  DateTime clock() => now;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() {
    folder = Directory.systemTemp.createTempSync('cashcaval-registry');
    now = DateTime(2026, 12, 17, 10);
    remote = FakeRemote(clock);
  });
  tearDown(() {
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      print("Could not remove ${folder.path}: $e");
    }
  });

  DateTime at(int minute) => DateTime(2026, 1, 1, 9, minute);

  Future<(Device, Device)> twoDevices() async {
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    await a.createTestTables();
    await b.createTestTables();
    return (a, b);
  }

  test(
    'rows of a generic table reach the other device, and the newer edit wins',
    () async {
      var (a, b) = await twoDevices();
      await a.putParent("p1", "Groceries", at(1));
      await a.putChild("c1", "p1", "Milk", at(1));
      await a.syncTest(remote, clock);
      await b.syncTest(remote, clock);
      expect(await b.names("test_children", "child_pk"), {"c1": "Milk"});

      await b.putChild("c1", "p1", "Oat milk", at(5));
      await a.putChild("c1", "p1", "Whole milk", at(3));
      expect((await b.syncTest(remote, clock)).uploaded, isTrue);
      await a.syncTest(remote, clock);
      expect(await a.names("test_children", "child_pk"), {"c1": "Oat milk"});
      await a.db.close();
      await b.db.close();
    },
  );

  test(
    'a deletion in a generic table spreads and the row does not come back',
    () async {
      var (a, b) = await twoDevices();
      await a.putParent("p1", "Groceries", at(1));
      await a.putChild("c1", "p1", "Milk", at(1));
      await a.syncTest(remote, clock);
      await b.syncTest(remote, clock);

      await b.logDeletion(childLogType, "c1", at(10));
      await b.db.customStatement('DELETE FROM test_children');
      await b.syncTest(remote, clock);
      await a.syncTest(remote, clock);
      expect(await a.names("test_children", "child_pk"), isEmpty);
      expect((await a.syncTest(remote, clock)).uploaded, isFalse);
      await a.db.close();
      await b.db.close();
    },
  );

  test(
    'deleting a parent removes its children everywhere with one delete log',
    () async {
      var (a, b) = await twoDevices();
      await a.putParent("p1", "Groceries", at(1));
      await a.putChild("c1", "p1", "Milk", at(1));
      await a.putChild("c2", "p1", "Bread", at(1));
      await a.syncTest(remote, clock);
      await b.syncTest(remote, clock);

      // b edits a child before a deletes the parent; the deletion is newer and wins.
      await b.putChild("c2", "p1", "Rye bread", at(5));
      await a.deleteParent("p1", at(10));
      expect(await a.names("test_children", "child_pk"), isEmpty);

      await a.syncTest(remote, clock);
      await b.syncTest(remote, clock);
      expect(await b.names("test_parents", "parent_pk"), isEmpty);
      expect(await b.names("test_children", "child_pk"), isEmpty);
      int childLogs =
          (await b.db
                  .customSelect(
                    'SELECT * FROM delete_logs WHERE type = ?',
                    variables: [Variable.withInt(childLogType)],
                  )
                  .get())
              .length;
      expect(childLogs, 0);

      // Neither device brings the children back.
      await a.syncTest(remote, clock);
      expect(await a.names("test_children", "child_pk"), isEmpty);
      await a.db.close();
      await b.db.close();
    },
  );

  test('a child from the shared database under a locally deleted parent is skipped', () async {
    var (a, b) = await twoDevices();
    await a.putParent("p1", "Groceries", at(1));
    await a.syncTest(remote, clock);
    await b.syncTest(remote, clock);

    // b adds a child, a deletes the parent later, and b syncs first.
    await b.putChild("c1", "p1", "Milk", at(5));
    await b.syncTest(remote, clock);
    await a.deleteParent("p1", at(10));
    await a.syncTest(remote, clock);
    expect(await a.names("test_children", "child_pk"), isEmpty);
    await b.syncTest(remote, clock);
    expect(await b.names("test_children", "child_pk"), isEmpty);
    await a.db.close();
    await b.db.close();
  });

  test('a child changed after its parent was deleted goes up over an older copy', () async {
    var (a, b) = await twoDevices();
    for (Device d in [a, b]) {
      await d.putChild("c1", "p1", "Milk", at(1));
      // Both know the deletion, so only the child differs.
      await d.logDeletion(parentLogType, "p1", at(10));
    }
    await a.putChild("c1", "p1", "Milk, moved", at(20));
    MergeResult merge = await mergeSharedDatabase(a.db, b.db,
        tables: [...syncedTables, testParents, testChildren]);
    expect(merge.appliedChanges, 0);
    expect(await a.names("test_children", "child_pk"), {"c1": "Milk, moved"});
    await a.db.close();
    await b.db.close();
  });

  test('a child changed after its parent was deleted survives', () async {
    var (a, b) = await twoDevices();
    await a.putParent("p1", "Groceries", at(1));
    await a.putChild("c1", "p1", "Milk", at(1));
    await a.syncTest(remote, clock);
    await b.syncTest(remote, clock);

    await a.deleteParent("p1", at(10));
    await b.putChild("c1", "p1", "Milk, moved", at(20));
    await a.syncTest(remote, clock);
    await b.syncTest(remote, clock);
    await a.syncTest(remote, clock);
    expect(await a.names("test_children", "child_pk"), {"c1": "Milk, moved"});
    await a.db.close();
    await b.db.close();
  });
}

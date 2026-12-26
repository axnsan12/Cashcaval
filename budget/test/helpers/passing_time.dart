import 'dart:io';
import 'dart:typed_data';

import 'package:budget/database/rowVersions.dart' show pauseRowVersionTriggers;
import 'package:budget/database/tables.dart';
import 'package:budget/struct/sync/syncFile.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'sync_harness.dart' show FakeRemote;

// Lets time pass for a test without waiting for it: moves the times at which the rows of [databases], and of the
// files in [remote], were written [by] into the past. The versions of the rows move along, and no row
// counts as changed.
//
// The app stores the times of a row in whole seconds. A test that goes by such a time, or by an order that comes
// from it, calls this between two writes. Otherwise both can have the same time, which depends on how fast the
// machine is. Which change wins a sync goes by the versions, and needs no call.
Future<void> letTimePass(
  Iterable<FinanceDatabase> databases, {
  FakeRemote? remote,
  Duration by = const Duration(minutes: 1),
}) async {
  for (FinanceDatabase db in databases) {
    if (db.isMainDatabase) await pauseRowVersionTriggers(db, true);
    for (String update in _updates([
      for (var table in db.allTables)
        for (var column in table.$columns) (table.actualTableName, column.name),
    ], by)) {
      await db.customStatement(update);
    }
    if (db.isMainDatabase) await pauseRowVersionTriggers(db, false);
  }
  if (remote == null) return;
  Uint8List moved(Uint8List database) {
    Directory folder = Directory.systemTemp.createTempSync("cashcaval-time");
    File copy = File("${folder.path}/shared.sqlite")..writeAsBytesSync(database);
    sqlite.Database shared = sqlite.sqlite3.open(copy.path);
    _updates([
      for (sqlite.Row row in shared.select(
          "SELECT m.name AS t, c.name AS c FROM sqlite_master m, pragma_table_info(m.name) c WHERE m.type = 'table'"))
        (row["t"] as String, row["c"] as String),
    ], by).forEach(shared.execute);
    shared.close();
    Uint8List bytes = copy.readAsBytesSync();
    folder.deleteSync(recursive: true);
    return bytes;
  }

  for (var MapEntry(key: name, value: bytes) in {...remote.files}.entries) {
    SyncFileName file = SyncFileName.tryParse(name)!;
    var (Uint8List database, SyncFileWriter writer) = (await unpackSyncFile(file, bytes))!;
    var (SyncFileName renamed, Uint8List packed) =
        await packSyncFile(moved(database), device: file.device, number: file.number, writer: writer);
    remote.rename(name, renamed.toString(), packed);
  }
}

// The columns that hold when a row was written. In `transactions` and `composite_transactions`, `date_created` is
// the day that the user gave.
const Set<String> _written = {"date_time_modified", "date_time_created", "date_created", "first_seen", "date_updated"};
const Set<String> _datedByUser = {"transactions", "composite_transactions"};

List<String> _updates(Iterable<(String table, String column)> columns, Duration by) => [
      for (var (String table, String column) in columns)
        if (_written.contains(column) && !(column == "date_created" && _datedByUser.contains(table)))
          'UPDATE "$table" SET "$column" = "$column" - ${by.inSeconds}'
        else if (table == "row_versions" && const {"changed_at", "written_at", "replaced_at"}.contains(column))
          'UPDATE "$table" SET "$column" = "$column" - ${by.inSeconds * 1000}',
    ];

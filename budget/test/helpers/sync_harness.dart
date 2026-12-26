import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/sharedSync.dart';
import 'package:budget/struct/syncRegistry.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:sqlite3/sqlite3.dart';

import 'throwaway_database.dart';

// An in-memory stand-in for the Drive sync folder.
class FakeRemote implements SyncRemote {
  FakeRemote(this.clock);
  final DateTime Function() clock;
  final Map<String, (String name, Uint8List bytes, DateTime modified)> files =
      {};
  int _nextId = 0;

  Iterable<String> get names => files.values.map((file) => file.$1);

  @override
  Future<List<RemoteFile>> listFiles() async => [
    for (MapEntry<String, (String, Uint8List, DateTime)> file in files.entries)
      RemoteFile(
        id: file.key,
        name: file.value.$1,
        modifiedTime: file.value.$3,
      ),
  ];

  @override
  Future<Uint8List> download(String fileId) async => files[fileId]!.$2;

  @override
  Future<String> upload(String name, String mimeType, Uint8List bytes) async {
    String id = "file${_nextId++}";
    files[id] = (name, bytes, clock());
    return id;
  }

  @override
  Future<void> rename(String fileId, String name) async {
    files[fileId] = (name, files[fileId]!.$2, files[fileId]!.$3);
  }

  @override
  Future<void> delete(String fileId) async => files.remove(fileId);

  @override
  Future<void> touch(String fileId) async {
    files[fileId] = (files[fileId]!.$1, files[fileId]!.$2, clock());
  }
}

// One device with its own database file. A file that is already there is opened, and upgraded, as the
// device's own database.
class Device {
  Device(this.name, this.folder)
    : db = FinanceDatabase(
        throwawayDatabase(File('${folder.path}/$name.sqlite')),
        isMainDatabase: true,
      );
  final String name;
  final Directory folder;
  final FinanceDatabase db;
  int _runs = 0;

  Future<SharedSyncResult> sync(
    SyncRemote remote, {
    DateTime Function()? clock,
    bool Function()? shouldCancel,
    List<SyncedTable>? tables,
  }) {
    _runs++;
    // The local database of a sync is always the app's database.
    global.database = db;
    return SharedSync(
      remote,
      sessionId: "$name-$_runs",
      clock: clock,
      tables: tables,
    ).run(
      local: db,
      shouldCancel: shouldCancel,
      openShared: (bytes) async {
        File file = File('${folder.path}/$name-shared-$_runs.sqlite')
          ..writeAsBytesSync(bytes);
        return FinanceDatabase(throwawayDatabase(file));
      },
      snapshotLocal: () async {
        File snapshot = File('${folder.path}/$name-snapshot-$_runs.sqlite');
        if (snapshot.existsSync()) snapshot.deleteSync();
        await db.customStatement('VACUUM INTO ?', [snapshot.path]);
        prepareExportSnapshot(
          sqlite3.open(snapshot.path),
          db.localIndexes.map((index) => index.entityName),
        );
        return snapshot.readAsBytesSync();
      },
    );
  }

  // Adds the same row on every device: a time that the app fills in by itself could differ by a second.
  Future<void> addTransaction(String pk, DateTime modified, {String? name}) =>
      db
          .into(db.transactions)
          .insert(
            TransactionsCompanion.insert(
              transactionPk: Value(pk),
              name: name ?? pk,
              amount: -1,
              note: "",
              categoryFk: "0",
              dateCreated: Value(modified),
              originalDateDue: Value(modified),
              dateTimeModified: Value(modified),
            ),
            mode: InsertMode.insertOrReplace,
          );

  Future<Map<String, String>> transactionNames() async => {
    for (Transaction t in await db.select(db.transactions).get())
      t.transactionPk: t.name,
  };

  Future<void> deleteTransaction(String pk) async {
    global.database = db;
    await db.deleteTransaction(pk);
  }
}

import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/struct/syncRegistry.dart';
import 'package:budget/struct/tagsFromNotes.dart' show runPeopleFromNotes;
import 'package:drift/drift.dart';

// Cashcaval's sync protocol: one shared database, `syncdb.sqlite`, in the `sync` folder of the Google Drive
// appDataFolder. A device takes a lock, merges the shared database into its own and, when its own holds
// something the shared one lacks, uploads its merged database in place of the shared one
// (docs/storage-format.md §5.3). In this protocol:
// - pending uploads are cleaned up only after this device holds the lock;
// - two devices that lock at the same moment settle it by comparing their locks;
// - the lock is refreshed during long syncs, so it does not go stale;
// - the merge compares every row instead of relying on the time of the last sync;
// - tags and tag links sync, and so do people, person links and dismissed hashtags.

const String syncFolderName = "sync";
const String syncDatabaseName = "syncdb.sqlite";
const String syncPendingPrefix = "syncdb.sqlite.pending::";
const String syncLockPrefix = "current::";
const Duration syncLockStaleAfter = Duration(seconds: 60);
const Duration syncLockRefreshInterval = Duration(seconds: 20);

class RemoteFile {
  RemoteFile({
    required this.id,
    required this.name,
    required this.modifiedTime,
  });
  final String id;
  final String name;
  final DateTime modifiedTime;
}

// The files in the remote sync folder. DriveSyncRemote talks to Google Drive; tests use a fake.
abstract class SyncRemote {
  Future<List<RemoteFile>> listFiles();
  Future<Uint8List> download(String fileId);
  Future<String> upload(String name, String mimeType, Uint8List bytes);
  Future<void> rename(String fileId, String name);
  Future<void> delete(String fileId);
  // Sets the modification time of a file to now.
  Future<void> touch(String fileId);
}

class SyncLockedException implements Exception {
  @override
  String toString() => "Another device is syncing";
}

class SyncLockLostException implements Exception {
  @override
  String toString() => "This device lost its sync lock";
}

class SyncCancelledException implements Exception {
  @override
  String toString() => "The sync was cancelled";
}

// Deletes the shared database and any pending upload. The next device to sync uploads its own
// database as the new shared one. Local data and cloud backups stay untouched.
Future<int> resetSharedSync(SyncRemote remote) async {
  int deleted = 0;
  for (RemoteFile file in await remote.listFiles()) {
    if (file.name == syncDatabaseName ||
        file.name.startsWith(syncPendingPrefix)) {
      await remote.delete(file.id);
      deleted++;
    }
  }
  return deleted;
}

class MergeResult {
  MergeResult({required this.appliedChanges, required this.localHasChanges});
  // Rows and deletions taken from the shared database.
  final int appliedChanges;
  // Whether the local database holds rows or deletions that the shared one lacks.
  final bool localHasChanges;
}

int _secondsOf(Object? value) => value is int ? value : 0;

DateTime _timeOf(int seconds) =>
    DateTime.fromMillisecondsSinceEpoch(seconds * 1000);

// Merges the shared database into the local one. A row from the shared database replaces the local row
// when it is newer, or when the local row is missing and was not deleted after that version. A row
// whose parent was deleted at or after its own last change counts as deleted. Delete logs from both
// sides are combined, so the local database ends up with every deletion. A choice that only the older
// version of a row holds stays with the row (SyncChoice).
//
// `beforeApplying` runs once the merge knows how many local rows the shared database's deletions
// remove, before anything is written.
//
// `remoteVersion` is the schema version of the shared file before it was opened, or null for the current
// one. A file from before people says nothing about them, so the transactions it updates keep their
// people and dismissed hashtags, and the merge reads the notes of the transactions it took for people.
Future<MergeResult> mergeSharedDatabase(
  FinanceDatabase local,
  FinanceDatabase remote, {
  List<SyncedTable>? tables,
  Future<void> Function(int localDeletions)? beforeApplying,
  int? remoteVersion,
}) async {
  bool remoteHasPeople =
      remoteVersion == null || remoteVersion >= peopleSchemaVersion;
  List<SyncedTable> registry = tables ?? syncedTables;
  Future<List<Map<String, dynamic>>> rows(
    FinanceDatabase db,
    String sql,
  ) async => (await db.customSelect(sql).get()).map((row) => row.data).toList();

  List<Map<String, dynamic>> localLogs = await rows(
    local,
    'SELECT * FROM delete_logs',
  );
  List<Map<String, dynamic>> remoteLogs = await rows(
    remote,
    'SELECT * FROM delete_logs',
  );

  // The newest deletion time of each entry, per log type.
  Map<int, Map<String, int>> deletionsBy(List<Map<String, dynamic>> logs) {
    Map<int, Map<String, int>> deletions = {};
    for (Map<String, dynamic> log in logs) {
      Map<String, int> ofType = deletions.putIfAbsent(
        log["type"] as int,
        () => {},
      );
      String entryPk = log["entry_pk"] as String;
      int time = _secondsOf(log["date_time_modified"]);
      int? newest = ofType[entryPk];
      if (newest == null || time > newest) ofType[entryPk] = time;
    }
    return deletions;
  }

  Map<int, Map<String, int>> localDeletions = deletionsBy(localLogs);
  Map<int, Map<String, int>> remoteDeletions = deletionsBy(remoteLogs);

  // Whether one of the row's parents has a deletion in `deletions` at least as new as `time`.
  bool parentDeleted(
    SyncedTable synced,
    Map<String, dynamic> row,
    int time,
    Map<int, Map<String, int>> deletions,
  ) {
    for (SyncParent parent in synced.parents) {
      Object? parentPk = row[parent.foreignKey];
      if (parentPk is! String) continue;
      int? deletedAt = deletions[parent.deleteLogType]?[parentPk];
      if (deletedAt != null && deletedAt >= time) return true;
    }
    return false;
  }

  List<SyncLog> syncLogs = [];
  Map<SyncedTable, List<Map<String, dynamic>>> genericUpserts = {};
  // The local primary keys of each synced table, by its delete log type.
  Map<int, Set<String>> localPksByDeleteLogType = {};
  bool localHasChanges = false;
  // The choices that the older version of a row holds and the newer one lacks, by table and key, with
  // the newer version's time.
  List<(SyncedTable, String, List<Object?>, int)> keptChoices = [];

  void keepChoice(
    SyncedTable synced,
    String pk, {
    required Map<String, dynamic> newer,
    required Map<String, dynamic> older,
    required int newerTime,
  }) {
    SyncChoice? choice = synced.choice;
    if (choice == null || !choice.isMade(older) || !choice.appliesTo(newer)) return;
    keptChoices.add((
      synced,
      pk,
      [for (String column in choice.columns) older[column]],
      newerTime,
    ));
  }

  for (SyncedTable synced in registry) {
    String localColumns = [
      synced.primaryKey,
      "date_time_modified",
      for (SyncParent parent in synced.parents) parent.foreignKey,
      ...?synced.choice?.columns,
      ...?synced.choice?.alsoReads,
    ].join(", ");
    Map<String, Map<String, dynamic>> localRows = {
      for (Map<String, dynamic> row in await rows(
        local,
        'SELECT $localColumns FROM ${synced.name}',
      ))
        row[synced.primaryKey] as String: row,
    };
    localPksByDeleteLogType[synced.deleteLogType] = localRows.keys.toSet();
    Map<String, int> deletedHere = localDeletions[synced.deleteLogType] ?? {};
    Map<String, int> deletedThere = remoteDeletions[synced.deleteLogType] ?? {};

    List<Map<String, dynamic>> remoteRows = await rows(
      remote,
      'SELECT * FROM ${synced.name}',
    );
    Set<String> remotePks = {};
    List<Map<String, dynamic>> newerRows = [];
    for (Map<String, dynamic> row in remoteRows) {
      String pk = row[synced.primaryKey] as String;
      remotePks.add(pk);
      int remoteTime = _secondsOf(row["date_time_modified"]);
      Map<String, dynamic>? localRow = localRows[pk];
      if (localRow == null) {
        int? deletedAt = deletedHere[pk];
        if (deletedAt != null && deletedAt >= remoteTime) continue;
        if (parentDeleted(synced, row, remoteTime, localDeletions)) continue;
        newerRows.add(row);
        continue;
      }
      int localTime = _secondsOf(localRow["date_time_modified"]);
      if (remoteTime > localTime) {
        if (parentDeleted(synced, row, remoteTime, localDeletions)) continue;
        newerRows.add(row);
        keepChoice(synced, pk, newer: row, older: localRow, newerTime: remoteTime);
      } else if (localTime > remoteTime &&
          !parentDeleted(synced, localRow, localTime, remoteDeletions)) {
        localHasChanges = true;
        keepChoice(synced, pk, newer: localRow, older: row, newerTime: localTime);
      }
    }
    for (MapEntry<String, Map<String, dynamic>> localRow in localRows.entries) {
      if (remotePks.contains(localRow.key)) continue;
      int localTime = _secondsOf(localRow.value["date_time_modified"]);
      // A row the shared database deleted after this version goes away below.
      int? deletedAt = deletedThere[localRow.key];
      if (deletedAt != null && deletedAt >= localTime) continue;
      if (parentDeleted(synced, localRow.value, localTime, remoteDeletions)) {
        continue;
      }
      localHasChanges = true;
    }

    if (synced.isGeneric) {
      if (newerRows.isNotEmpty) genericUpserts[synced] = newerRows;
      continue;
    }
    TableInfo table = local.allTables.firstWhere(
      (table) => table.actualTableName == synced.name,
    );
    bool isTransactions = synced.name == "transactions";
    List<String> newerPks = [
      for (Map<String, dynamic> row in newerRows) row[synced.primaryKey] as String,
    ];
    Map<String, List<String>> tagPks =
        isTransactions ? await remote.getTagPksOfTransactions(newerPks) : {};
    bool takesPeople = isTransactions && remoteHasPeople;
    Map<String, List<String>> personPks =
        takesPeople ? await remote.getPersonPksOfTransactions(newerPks) : {};
    Map<String, List<DismissedHashtag>> dismissed = takesPeople
        ? await remote.getDismissedHashtagsOfTransactions(newerPks)
        : {};
    for (Map<String, dynamic> row in newerRows) {
      String pk = row[synced.primaryKey] as String;
      syncLogs.add(
        SyncLog(
          updateLogType: synced.updateLogType,
          pk: pk,
          itemToUpdate: await table.map(row),
          transactionDateTime: _timeOf(_secondsOf(row["date_time_modified"])),
          tagPks: isTransactions ? (tagPks[pk] ?? []) : null,
          personPks: takesPeople ? (personPks[pk] ?? []) : null,
          dismissedHashtags: takesPeople ? (dismissed[pk] ?? []) : null,
        ),
      );
    }
  }

  // Deletions: apply the shared database's new delete logs and keep a copy of them, so that this
  // device's upload carries them on.
  Set<String> localLogPks = {
    for (Map<String, dynamic> log in localLogs) log["delete_log_pk"] as String,
  };
  Set<String> remoteLogPks = {
    for (Map<String, dynamic> log in remoteLogs) log["delete_log_pk"] as String,
  };
  if (localLogPks.difference(remoteLogPks).isNotEmpty) localHasChanges = true;
  List<Map<String, dynamic>> newLogs = remoteLogs
      .where((log) => !localLogPks.contains(log["delete_log_pk"]))
      .toList();
  Map<int, SyncedTable> tableByDeleteLogType = {
    for (SyncedTable synced in registry) synced.deleteLogType: synced,
  };
  List<(SyncedTable, String, int)> genericDeletes = [];
  for (Map<String, dynamic> log in newLogs) {
    int typeIndex = log["type"] as int;
    SyncedTable? synced = tableByDeleteLogType[typeIndex];
    if (synced == null) continue;
    String entryPk = log["entry_pk"] as String;
    int deletedAt = _secondsOf(log["date_time_modified"]);
    if (synced.isGeneric) {
      genericDeletes.add((synced, entryPk, deletedAt));
    } else {
      syncLogs.add(
        SyncLog(
          deleteLogType: DeleteLogType.values[typeIndex],
          pk: entryPk,
          transactionDateTime: _timeOf(deletedAt),
        ),
      );
    }
  }

  if (beforeApplying != null) {
    int localDeletions = 0;
    for (Map<String, dynamic> log in newLogs) {
      Set<String>? localPks = localPksByDeleteLogType[log["type"] as int];
      if (localPks != null && localPks.contains(log["entry_pk"])) localDeletions++;
    }
    await beforeApplying(localDeletions);
  }
  if (syncLogs.isNotEmpty) await local.processSyncLogs(syncLogs);
  // The tables that the statements below change. They don't tell drift, so the merge does once all of them
  // are through.
  Set<String> changedTables = {};
  await local.transaction(() async {
    for (MapEntry<SyncedTable, List<Map<String, dynamic>>> upserts
        in genericUpserts.entries) {
      await insertRawRows(local, upserts.key.name, upserts.value);
      changedTables.add(upserts.key.name);
    }
    for ((SyncedTable, String, int) deletion in genericDeletes) {
      if (await deleteGenericRow(local, deletion.$1, deletion.$2, deletion.$3)) {
        changedTables.add(deletion.$1.name);
      }
    }
    // A kept choice makes a version of its own, newer than both, so that it reaches every device.
    for ((SyncedTable, String, List<Object?>, int) kept in keptChoices) {
      await local.customStatement(
        'UPDATE ${kept.$1.name} SET '
        '${kept.$1.choice!.columns.map((column) => "$column = ?").join(", ")}, '
        'date_time_modified = ? WHERE ${kept.$1.primaryKey} = ?',
        [
          ...kept.$3,
          max(DateTime.now().millisecondsSinceEpoch ~/ 1000, kept.$4 + 1),
          kept.$2,
        ],
      );
      changedTables.add(kept.$1.name);
    }
    if (keptChoices.isNotEmpty) localHasChanges = true;
    await insertRawRows(local, "delete_logs", newLogs, replace: false);
    if (newLogs.isNotEmpty) changedTables.add("delete_logs");
    changedTables.addAll(await deleteChildrenOfDeletedParents(local, registry));
  });
  // A person deleted on another device leaves its links on this one's transactions.
  if (genericDeletes.isNotEmpty) {
    await local.deleteOrphanPersonLinks();
    if (changedTables.contains("people")) changedTables.add("transaction_to_person_links");
  }
  if (changedTables.isNotEmpty) {
    local.notifyUpdates({for (String table in changedTables) TableUpdate(table)});
  }
  if (!remoteHasPeople) {
    int created = await runPeopleFromNotes(
      local,
      transactionPks: {
        for (SyncLog log in syncLogs)
          if (log.updateLogType == UpdateLogType.Transaction) log.pk,
      },
    );
    if (created > 0) localHasChanges = true;
  }
  int genericChanges =
      genericDeletes.length +
      genericUpserts.values.fold(0, (sum, rows) => sum + rows.length);
  return MergeResult(
    appliedChanges: syncLogs.length + genericChanges,
    localHasChanges: localHasChanges,
  );
}

// Copies the cached exchange rates the local database lacks from the shared one. The rates are a
// cache outside the table registry: a day's snapshot never changes, so rows already present stay,
// and the copy is no local change, so it never triggers an upload on its own. Returns the rows added.
Future<int> copyMissingExchangeRates(
  FinanceDatabase local,
  FinanceDatabase remote,
) async {
  List<DatedExchangeRate> rows = await remote.select(remote.exchangeRates).get();
  if (rows.isEmpty) return 0;
  Future<int> count() async => (await local
          .customSelect("SELECT COUNT(*) AS n FROM exchange_rates")
          .getSingle())
      .read<int>("n");
  int before = await count();
  await local.batch((batch) {
    for (DatedExchangeRate row in rows) {
      batch.insert(local.exchangeRates, row, mode: InsertMode.insertOrIgnore);
    }
  });
  return await count() - before;
}

class SharedSyncResult {
  SharedSyncResult({
    required this.merge,
    required this.uploaded,
    required this.remoteSettingsJSON,
  });
  // Null on the first sync, when there was no shared database yet.
  final MergeResult? merge;
  final bool uploaded;
  // The settings stored in the shared database, if any.
  final String? remoteSettingsJSON;
}

class SharedSync {
  SharedSync(
    this.remote, {
    required this.sessionId,
    DateTime Function()? clock,
    this.tables,
    this.beforeApplying,
  }) : clock = clock ?? DateTime.now;

  final SyncRemote remote;
  final String sessionId;
  final DateTime Function() clock;
  // The synced tables; syncedTables unless a test adds its own.
  final List<SyncedTable>? tables;
  // Runs before a merge writes anything, with the number of local rows its deletions remove.
  final Future<void> Function(int localDeletions)? beforeApplying;

  bool _isStale(RemoteFile lock) {
    Duration age = clock().difference(lock.modifiedTime);
    return age > syncLockStaleAfter || age < -syncLockStaleAfter;
  }

  String _lockName(DateTime startedAt) {
    String two(int value) => value.toString().padLeft(2, "0");
    DateTime utc = startedAt.toUtc();
    return syncLockPrefix +
        sessionId +
        "::" +
        utc.year.toString() +
        two(utc.month) +
        two(utc.day) +
        "_" +
        two(utc.hour) +
        two(utc.minute) +
        two(utc.second) +
        ".txt";
  }

  // The lock that wins when several are present: the oldest, then the lowest name.
  RemoteFile _winningLock(List<RemoteFile> locks) {
    return (List.of(locks)..sort((a, b) {
          int byTime = a.modifiedTime.compareTo(b.modifiedTime);
          return byTime != 0 ? byTime : a.name.compareTo(b.name);
        }))
        .first;
  }

  List<RemoteFile> _liveLocks(List<RemoteFile> files) => files
      .where((file) => file.name.startsWith(syncLockPrefix) && !_isStale(file))
      .toList();

  Future<String> _takeLock(DateTime startedAt) async {
    List<RemoteFile> files = await remote.listFiles();
    for (RemoteFile lock in files.where(
      (file) => file.name.startsWith(syncLockPrefix) && _isStale(file),
    )) {
      await remote.delete(lock.id);
    }
    if (_liveLocks(files).isNotEmpty) throw SyncLockedException();

    String lockId = await remote.upload(
      _lockName(startedAt),
      "text/plain",
      Uint8List.fromList(
        utf8.encode(
          "sync started at " +
              startedAt.toUtc().toIso8601String() +
              " for session " +
              sessionId +
              "\n",
        ),
      ),
    );
    List<RemoteFile> locks = _liveLocks(await remote.listFiles());
    if (locks.length > 1 && _winningLock(locks).id != lockId) {
      await remote.delete(lockId);
      throw SyncLockedException();
    }
    return lockId;
  }

  Future<void> _checkLock(String lockId) async {
    List<RemoteFile> locks = _liveLocks(await remote.listFiles());
    if (!locks.any((lock) => lock.id == lockId)) throw SyncLockLostException();
    if (_winningLock(locks).id != lockId) throw SyncLockedException();
  }

  // Makes sure at most one shared database exists, and removes pending uploads. A pending upload with
  // no shared database left is the end of a commit that stopped between deleting the old database and
  // renaming the new one, so it becomes the shared database.
  Future<RemoteFile?> _settleRemoteState() async {
    List<RemoteFile> files = await remote.listFiles();
    List<RemoteFile> databases =
        files.where((file) => file.name == syncDatabaseName).toList()
          ..sort((a, b) => b.modifiedTime.compareTo(a.modifiedTime));
    List<RemoteFile> pending =
        files.where((file) => file.name.startsWith(syncPendingPrefix)).toList()
          ..sort((a, b) => b.modifiedTime.compareTo(a.modifiedTime));

    if (databases.isEmpty && pending.isNotEmpty) {
      RemoteFile promoted = pending.removeAt(0);
      await remote.rename(promoted.id, syncDatabaseName);
      databases = [
        RemoteFile(
          id: promoted.id,
          name: syncDatabaseName,
          modifiedTime: promoted.modifiedTime,
        ),
      ];
    }
    for (RemoteFile extra in databases.skip(1)) {
      await remote.delete(extra.id);
    }
    for (RemoteFile leftover in pending) {
      await remote.delete(leftover.id);
    }
    return databases.firstOrNull;
  }

  // Runs one sync. openShared opens a downloaded shared database; snapshotLocal returns the bytes to
  // upload. Throws SyncLockedException when another device is syncing, a String when the shared
  // database comes from a newer version, and SyncCancelledException when shouldCancel returns true
  // before the merge or before the upload.
  Future<SharedSyncResult> run({
    required FinanceDatabase local,
    required Future<FinanceDatabase> Function(Uint8List bytes) openShared,
    required Future<Uint8List> Function() snapshotLocal,
    bool Function()? shouldCancel,
  }) async {
    void checkCancelled() {
      if (shouldCancel?.call() == true) throw SyncCancelledException();
    }

    DateTime startedAt = clock();
    String lockId = await _takeLock(startedAt);
    Timer refresher = Timer.periodic(syncLockRefreshInterval, (_) {
      remote.touch(lockId).catchError((Object error) {
        print("Error refreshing the sync lock: " + error.toString());
      });
    });
    try {
      RemoteFile? shared = await _settleRemoteState();
      MergeResult? merge;
      String? remoteSettingsJSON;
      if (shared != null) {
        Uint8List bytes = await remote.download(shared.id);
        String? problem = databaseFileProblem(bytes);
        if (problem != null) throw problem;
        checkCancelled();
        FinanceDatabase sharedDatabase = await openShared(bytes);
        try {
          merge = await mergeSharedDatabase(
            local,
            sharedDatabase,
            tables: tables,
            beforeApplying: beforeApplying,
            remoteVersion: databaseFileVersion(bytes),
          );
          await copyMissingExchangeRates(local, sharedDatabase);
          List<QueryRow> settings = await sharedDatabase
              .customSelect('SELECT settings_j_s_o_n FROM app_settings LIMIT 1')
              .get();
          remoteSettingsJSON = settings.firstOrNull?.read<String>(
            "settings_j_s_o_n",
          );
        } finally {
          await sharedDatabase.close();
        }
      }

      // Another device may have changed one item of a composite alone, deleted a purchase that this
      // device linked a refund to, or imported rows of purchases that this device's sources saw too;
      // the repairs restore the rules and merge the external transactions, and a repair that changed
      // anything goes up with the rest.
      bool repaired = await repairComposites(local);
      repaired = await repairLinks(local) || repaired;
      repaired = await repairExternalAccounts(local) || repaired;
      bool upload = shared == null || merge!.localHasChanges || repaired;
      if (upload) {
        checkCancelled();
        await _checkLock(lockId);
        String pendingId = await remote.upload(
          syncPendingPrefix +
              sessionId +
              "::" +
              startedAt.millisecondsSinceEpoch.toString(),
          "application/x-sqlite3",
          await snapshotLocal(),
        );
        if (shared != null) await remote.delete(shared.id);
        await remote.rename(pendingId, syncDatabaseName);
      }
      return SharedSyncResult(
        merge: merge,
        uploaded: upload,
        remoteSettingsJSON: remoteSettingsJSON,
      );
    } finally {
      refresher.cancel();
      try {
        await remote.delete(lockId);
      } catch (error) {
        print("Error removing the sync lock: " + error.toString());
      }
    }
  }
}

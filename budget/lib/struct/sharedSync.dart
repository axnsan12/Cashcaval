import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:budget/database/rowVersions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/budgetHistoryStorage.dart';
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
// - the merge compares the version of every row instead of relying on the time of the last sync;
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

// Compares two rows that have the same version, column by column. The order means nothing, but it is the same on
// every device, whatever order its table has the columns in.
int _compareContent(Map<String, dynamic> a, Map<String, dynamic> b) {
  for (String column in a.keys.toList()..sort()) {
    if (a[column] == b[column]) continue;
    int order = a[column].toString().compareTo(b[column].toString());
    if (order != 0) return order;
  }
  return 0;
}

// Merges the shared database into the local one. Each row and each deletion has a version (rowVersions.dart), and
// the newer version of a row replaces the older one, so every device comes to the same rows. A row whose parent was
// deleted at or after its own last change counts as deleted. Delete logs from both sides are combined. A choice that
// only the older version of a row holds stays with the row (SyncChoice).
//
// `beforeApplying` runs once the merge knows how many local rows it deletes, before anything is written.
//
// `remoteVersion` is the schema version of the shared file before it was opened, or null for the current
// one. A file from before people says nothing about them, so the transactions it updates keep their
// people and dismissed hashtags, and the merge reads the notes of the transactions it took for people.
// A file from before budget spans holds budgets that changed in all their periods, so the merge keeps
// what they had before in spans.
Future<MergeResult> mergeSharedDatabase(
  FinanceDatabase local,
  FinanceDatabase remote, {
  List<SyncedTable>? tables,
  Future<void> Function(int localDeletions)? beforeApplying,
  int? remoteVersion,
}) async {
  bool remoteHasPeople =
      remoteVersion == null || remoteVersion >= peopleSchemaVersion;
  bool remoteHasBudgetSpans =
      remoteVersion == null || remoteVersion >= budgetSpansSchemaVersion;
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
  Map<String, Map<String, RowVersion>> localVersions = await readRowVersions(local);
  Map<String, Map<String, RowVersion>> remoteVersions = await readRowVersions(remote);

  // The newest deletion of each entry, per log type.
  Map<int, Map<String, RowVersion>> deletionsBy(
    List<Map<String, dynamic>> logs,
    Map<String, Map<String, RowVersion>> versions,
  ) {
    Map<int, Map<String, RowVersion>> deletions = {};
    void add(int type, String pk, RowVersion deletion) {
      Map<String, RowVersion> ofType = deletions.putIfAbsent(type, () => {});
      ofType[pk] = newerVersion(ofType[pk], deletion)!;
    }

    for (Map<String, dynamic> log in logs) {
      add(
        log["type"] as int,
        log["entry_pk"] as String,
        RowVersion.ofSeconds(_secondsOf(log["date_time_modified"]), deleted: true),
      );
    }
    for (SyncedTable synced in registry) {
      versions[synced.name]?.forEach((pk, version) {
        if (version.deleted) add(synced.deleteLogType, pk, version);
      });
    }
    return deletions;
  }

  Map<int, Map<String, RowVersion>> localDeletions = deletionsBy(localLogs, localVersions);
  Map<int, Map<String, RowVersion>> remoteDeletions = deletionsBy(remoteLogs, remoteVersions);

  // The version of a row, or of its deletion when that is newer. Null when there is neither. A row written without
  // the triggers has its modification time as its version, and goes above a deletion of the same time, because it
  // came back after it.
  RowVersion? versionOf(
    SyncedTable synced,
    String pk,
    Map<String, dynamic>? row,
    Map<String, Map<String, RowVersion>> versions,
    Map<int, Map<String, RowVersion>> deletions,
  ) {
    RowVersion? version;
    RowVersion? deletion = deletions[synced.deleteLogType]?[pk];
    if (row != null) {
      version = RowVersion.ofSeconds(_secondsOf(row["date_time_modified"]));
      RowVersion? stored = versions[synced.name]?[pk];
      if (stored != null && !stored.deleted) version = newerVersion(version, stored)!;
      if (version.changedAt == deletion?.changedAt) {
        version = RowVersion(version.changedAt + 1, origin: version.origin);
      }
    }
    return newerVersion(version, deletion);
  }

  // Whether one of the row's parents has a deletion in `deletions` at least as new as `version`.
  bool parentDeleted(
    SyncedTable synced,
    Map<String, dynamic> row,
    RowVersion version,
    Map<int, Map<String, RowVersion>> deletions,
  ) {
    for (SyncParent parent in synced.parents) {
      Object? parentPk = row[parent.foreignKey];
      if (parentPk is! String) continue;
      RowVersion? deletion = deletions[parent.deleteLogType]?[parentPk];
      if (deletion != null && deletion.changedAt >= version.changedAt) return true;
    }
    return false;
  }

  // What the merge takes from the shared database, by table: the newer rows, the keys of the local rows that it
  // deletes, and the versions of both.
  Map<SyncedTable, Map<String, Map<String, dynamic>>> upserts = {};
  Map<SyncedTable, Set<String>> deletes = {};
  Map<String, Map<String, RowVersion>> takenVersions = {};
  bool localHasChanges = false;
  // The choices that the older version of a row holds and the newer one lacks, by table and key, with
  // the newer version's time.
  List<(SyncedTable, String, List<Object?>, int)> keptChoices = [];

  void keepChoice(
    SyncedTable synced,
    String pk, {
    required Map<String, dynamic> newer,
    required Map<String, dynamic> older,
  }) {
    SyncChoice? choice = synced.choice;
    if (choice == null || !choice.isMade(older) || !choice.appliesTo(newer)) return;
    keptChoices.add((
      synced,
      pk,
      [for (String column in choice.columns) older[column]],
      _secondsOf(newer["date_time_modified"]),
    ));
  }

  for (SyncedTable synced in registry) {
    Future<Map<String, Map<String, dynamic>>> rowsOf(FinanceDatabase db) async => {
      for (Map<String, dynamic> row in await rows(db, 'SELECT * FROM ${synced.name}'))
        row[synced.primaryKey] as String: row,
    };
    Map<String, Map<String, dynamic>> localRows = await rowsOf(local);
    Map<String, Map<String, dynamic>> remoteRows = await rowsOf(remote);
    Map<String, Map<String, dynamic>> newerRows = upserts[synced] = {};
    Set<String> deletedRows = deletes[synced] = {};
    Map<String, RowVersion> taken = takenVersions[synced.name] = {};

    for (String pk in {
      ...localRows.keys,
      ...remoteRows.keys,
      ...?localDeletions[synced.deleteLogType]?.keys,
      ...?remoteDeletions[synced.deleteLogType]?.keys,
    }) {
      Map<String, dynamic>? localRow = localRows[pk];
      Map<String, dynamic>? remoteRow = remoteRows[pk];
      RowVersion? here = versionOf(synced, pk, localRow, localVersions, localDeletions);
      RowVersion? there = versionOf(synced, pk, remoteRow, remoteVersions, remoteDeletions);
      bool livesHere = localRow != null && here?.deleted == false;
      bool livesThere = remoteRow != null && there?.deleted == false;

      int order = here == null
          ? (there == null ? 0 : -1)
          : (there == null ? 1 : here.compareTo(there));
      // Rows with the same time and no origin can still differ.
      if (order == 0 && livesHere && livesThere && here!.origin.isEmpty) {
        order = _compareContent(localRow, remoteRow);
      }
      if (order < 0) {
        if (livesThere && parentDeleted(synced, remoteRow, there!, localDeletions)) continue;
        taken[pk] = there!;
        if (livesThere) {
          newerRows[pk] = remoteRow;
          if (livesHere) keepChoice(synced, pk, newer: remoteRow, older: localRow);
        } else if (localRow != null) {
          deletedRows.add(pk);
        }
      } else if (order > 0) {
        // A row that the shared database deleted with its parent goes away below.
        if (livesHere && parentDeleted(synced, localRow, here!, remoteDeletions)) continue;
        localHasChanges = true;
        if (livesHere && livesThere) {
          keepChoice(synced, pk, newer: localRow, older: remoteRow);
        }
      }
    }
  }

  // Cashew's tables go through processSyncLogs, with the tags, people and dismissed hashtags of transactions.
  List<(SyncedTable, SyncLog)> syncLogs = [];
  for (SyncedTable synced in registry.where((synced) => !synced.isGeneric)) {
    TableInfo table = local.allTables.firstWhere(
      (table) => table.actualTableName == synced.name,
    );
    List<String> newerPks = upserts[synced]!.keys.toList();
    bool isTransactions = synced.name == "transactions";
    Map<String, List<String>> tagPks =
        isTransactions ? await remote.getTagPksOfTransactions(newerPks) : {};
    bool takesPeople = isTransactions && remoteHasPeople;
    Map<String, List<String>> personPks =
        takesPeople ? await remote.getPersonPksOfTransactions(newerPks) : {};
    Map<String, List<DismissedHashtag>> dismissed = takesPeople
        ? await remote.getDismissedHashtagsOfTransactions(newerPks)
        : {};
    DateTime timeOf(String pk) => DateTime.fromMillisecondsSinceEpoch(
        takenVersions[synced.name]![pk]!.changedAt);
    for (MapEntry<String, Map<String, dynamic>> row in upserts[synced]!.entries) {
      syncLogs.add((
        synced,
        SyncLog(
          updateLogType: synced.updateLogType,
          pk: row.key,
          itemToUpdate: await table.map(row.value),
          transactionDateTime: timeOf(row.key),
          tagPks: isTransactions ? (tagPks[row.key] ?? []) : null,
          personPks: takesPeople ? (personPks[row.key] ?? []) : null,
          dismissedHashtags: takesPeople ? (dismissed[row.key] ?? []) : null,
        ),
      ));
    }
    for (String pk in deletes[synced]!) {
      syncLogs.add((
        synced,
        SyncLog(
          deleteLogType: DeleteLogType.values[synced.deleteLogType],
          pk: pk,
          transactionDateTime: timeOf(pk),
        ),
      ));
    }
  }

  // The merge keeps a copy of the shared database's delete logs, so that this device's upload carries them on.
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

  if (beforeApplying != null) {
    await beforeApplying(deletes.values.fold(0, (sum, pks) => sum + pks.length));
  }

  // The tables that the statements below change. They don't tell drift, so the merge does once all of them
  // are through.
  Set<String> changedTables = {};
  int appliedChanges = 0;
  bool deletedGenericRows = false;
  await local.transaction(() async {
    if (local.isMainDatabase) await pauseRowVersionTriggers(local, true);
    // A row that changed here after the merge read it keeps its change. The next merge compares it again.
    Map<String, Map<String, RowVersion>> current = await readRowVersions(local);
    for (SyncedTable synced in registry) {
      takenVersions[synced.name]!.removeWhere((pk, _) {
        RowVersion? before = localVersions[synced.name]?[pk];
        RowVersion? now = current[synced.name]?[pk];
        bool changed = before == null ? now != null : now == null || now.compareTo(before) != 0;
        if (changed) localHasChanges = true;
        return changed;
      });
    }
    bool isTaken(SyncedTable synced, String pk) =>
        takenVersions[synced.name]!.containsKey(pk);

    List<SyncLog> applied = [
      for ((SyncedTable, SyncLog) log in syncLogs)
        if (isTaken(log.$1, log.$2.pk)) log.$2,
    ];
    List<BudgetSpan> keptSpans = remoteHasBudgetSpans
        ? []
        : await spansBeforeOlderChanges(local, applied);
    if (applied.isNotEmpty) await local.processSyncLogs(applied);
    appliedChanges = applied.length;
    for (SyncedTable synced in registry.where((synced) => synced.isGeneric)) {
      List<Map<String, dynamic>> newerRows = [
        for (MapEntry<String, Map<String, dynamic>> row in upserts[synced]!.entries)
          if (isTaken(synced, row.key)) row.value,
      ];
      List<String> deletedPks =
          deletes[synced]!.where((pk) => isTaken(synced, pk)).toList();
      if (newerRows.isEmpty && deletedPks.isEmpty) continue;
      await insertRawRows(local, synced.name, newerRows);
      for (String pk in deletedPks) {
        await deleteGenericRow(local, synced, pk);
      }
      if (deletedPks.isNotEmpty) deletedGenericRows = true;
      appliedChanges += newerRows.length + deletedPks.length;
      changedTables.add(synced.name);
    }
    await writeRowVersions(local, takenVersions);
    // A kept span has the version of the change that it comes from, so every device that merges the file writes
    // the same one. It has no origin: two devices that kept different values settle on one of them by content.
    Map<String, RowVersion> keptVersions = {};
    for (BudgetSpan span in keptSpans) {
      RowVersion version = RowVersion(span.dateTimeModified!.millisecondsSinceEpoch);
      RowVersion? stored = current["budget_spans"]?[span.budgetSpanPk];
      if (stored != null && stored > version) continue;
      await local.into(local.budgetSpans).insert(span, mode: InsertMode.insertOrReplace);
      keptVersions[span.budgetSpanPk] = version;
    }
    if (keptVersions.isNotEmpty) {
      await writeRowVersions(local, {"budget_spans": keptVersions}, unsent: true);
      changedTables.add("budget_spans");
      localHasChanges = true;
    }
    await insertRawRows(local, "delete_logs", newLogs, replace: false);
    if (newLogs.isNotEmpty) changedTables.add("delete_logs");
    changedTables.addAll(await deleteChildrenOfDeletedParents(local, registry));
    if (local.isMainDatabase) await pauseRowVersionTriggers(local, false);

    // A kept choice makes a version of its own, newer than both, so that it reaches every device.
    for ((SyncedTable, String, List<Object?>, int) kept in keptChoices) {
      if (upserts[kept.$1]!.containsKey(kept.$2) && !isTaken(kept.$1, kept.$2)) continue;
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
  });
  // A person deleted on another device leaves its links on this one's transactions.
  if (deletedGenericRows) {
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
        for ((SyncedTable, SyncLog) log in syncLogs)
          if (log.$2.updateLogType == UpdateLogType.Transaction) log.$2.pk,
      },
    );
    if (created > 0) localHasChanges = true;
  }
  return MergeResult(
    appliedChanges: appliedChanges,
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
      // device linked a refund to, imported rows of purchases that this device's sources saw too, or
      // deleted a budget whose past periods this device changed; the repairs restore the rules and
      // merge the external transactions, and a repair that changed anything goes up with the rest.
      bool repaired = await repairComposites(local);
      repaired = await repairLinks(local) || repaired;
      repaired = await repairExternalAccounts(local) || repaired;
      repaired = await repairBudgetSpans(local) || repaired;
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

import 'dart:async';
import 'dart:math';

import 'package:budget/database/rowVersions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/budgetHistoryStorage.dart';
import 'package:budget/struct/compositeTransactions.dart' show TransferPairs, mendMixedPairs, transferPairsOf;
import 'package:budget/struct/hashtags.dart' show canHaveNoteWords, labelKey;
import 'package:budget/struct/labelNotes.dart' show linkId, linksOfPks, wordId;
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/struct/syncRegistry.dart';
import 'package:budget/struct/tidyLabels.dart';
import 'package:drift/drift.dart';

// Merges the data of another device into this one's (docs/features/storage.md §5.2). struct/sync/deviceSync.dart says
// when a device reads and writes which file.

class MergeResult {
  MergeResult({required this.appliedChanges, required this.skippedRows});
  // Rows and deletions taken from the other database.
  final int appliedChanges;
  // Rows that the merge left alone because they changed here while it ran. Another merge of the same file compares
  // them again.
  final int skippedRows;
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

// Merges the database of another device into the local one. Each row and each deletion has a version
// (rowVersions.dart), and the newer version of a row replaces the older one, so every device comes to the same rows. A
// row whose parent either side deleted at or after the row's last change is deleted with it, and keeps the version of
// that deletion as its own. Delete logs from both sides are combined. A choice that only the older version of a row
// holds stays with the row (SyncChoice). A row that the merge takes is no change of this device. The changes that the
// merge makes itself count as unsent.
//
// `beforeApplying` runs once the merge knows how many local rows it deletes, before anything is written.
//
// `remoteVersion` is the schema version of the shared file before it was opened, or null for the current
// one. A file from before people says nothing about them, so the transactions it updates keep their
// people and dismissed hashtags.
// A file from before budget spans holds budgets that changed in all their periods, so the merge keeps
// what they had before in spans.
//
// In the same transaction, the notes that it brought and their tags and people go together again, and tags with the same
// name become one (tidyLabels). A later merge would find the same rows on both sides and have nothing to tidy.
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

  // The newest deletion of each entry, per log type. A log counts only for an entry without a stored version, because
  // the version may have been corrected for a wrong clock and the time in the log isn't.
  Map<int, String> tableOfType = {
    for (SyncedTable synced in registry) synced.deleteLogType: synced.name,
  };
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
      int type = log["type"] as int;
      String pk = log["entry_pk"] as String;
      if (versions[tableOfType[type]]?[pk] != null) continue;
      add(
        type,
        pk,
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

  // The version of a row, or of its deletion when that is newer. Null when there is neither. The stored version counts
  // alone, because the modification time of a row isn't corrected for a wrong clock. A row written without the triggers
  // has its modification time as its version, and goes above a deletion of the same time, because it came back after it.
  RowVersion? versionOf(
    SyncedTable synced,
    String pk,
    Map<String, dynamic>? row,
    Map<String, Map<String, RowVersion>> versions,
    Map<int, Map<String, RowVersion>> deletions,
  ) {
    RowVersion? version;
    RowVersion? deletion = deletions[synced.deleteLogType]?[pk];
    RowVersion? stored = versions[synced.name]?[pk];
    if (row != null && stored?.deleted != true) {
      version = stored ?? RowVersion.ofSeconds(_secondsOf(row["date_time_modified"]));
      if (version.changedAt == deletion?.changedAt) {
        version = RowVersion(version.changedAt + 1, origin: version.origin);
      }
    }
    return newerVersion(version, deletion);
  }

  // The newest deletion of each entry on either side.
  Map<int, Map<String, RowVersion>> deletions = {
    for (int type in {...localDeletions.keys, ...remoteDeletions.keys})
      type: {
        ...?remoteDeletions[type],
        for (MapEntry<String, RowVersion> local in (localDeletions[type] ?? {}).entries)
          local.key: newerVersion(local.value, remoteDeletions[type]?[local.key])!,
      },
  };

  // The deletion of a parent that takes the row with it: the newest one at or after the row's last change. The parent
  // may be back meanwhile with a newer version. The row goes anyway, because not every device still has it.
  RowVersion? parentDeletion(SyncedTable synced, Map<String, dynamic> row, RowVersion version) {
    RowVersion? newest;
    for (SyncParent parent in synced.parents) {
      RowVersion? deletion = deletions[parent.deleteLogType]?[row[parent.foreignKey]];
      if (deletion != null && deletion.changedAt >= version.changedAt) {
        newest = newerVersion(newest, deletion);
      }
    }
    return newest;
  }

  // What the merge takes from the other database, by table: the newer rows, the keys of the local rows that it
  // deletes, and the versions of both.
  Map<SyncedTable, Map<String, Map<String, dynamic>>> upserts = {};
  Map<SyncedTable, Set<String>> deletes = {};
  Map<String, Map<String, RowVersion>> takenVersions = {};
  // The rows that the merge deletes with their parent, by table and key, and that the other device may still have.
  Set<(String, String)> deletedWithParent = {};
  // The choices that the older version of a row holds and the newer one lacks, by table and key, with
  // the newer version's time.
  List<(SyncedTable, String, SyncChoice, List<Object?>, int)> keptChoices = [];

  void keepChoice(
    SyncedTable synced,
    String pk, {
    required Map<String, dynamic> newer,
    required Map<String, dynamic> older,
  }) {
    for (SyncChoice choice in synced.choices) {
      if (!choice.isMade(older) || !choice.appliesTo(newer, older)) continue;
      keptChoices.add((
        synced,
        pk,
        choice,
        [for (String column in choice.columns) older[column]],
        _secondsOf(newer["date_time_modified"]),
      ));
    }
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
      RowVersion? hereWithParent =
          localRow != null && here?.deleted == false ? parentDeletion(synced, localRow, here!) : null;
      RowVersion? thereWithParent =
          remoteRow != null && there?.deleted == false ? parentDeletion(synced, remoteRow, there!) : null;
      RowVersion? withParent = newerVersion(hereWithParent, thereWithParent);
      here = hereWithParent ?? here;
      there = thereWithParent ?? there;
      bool livesHere = localRow != null && here?.deleted == false;
      bool livesThere = remoteRow != null && there?.deleted == false;

      int order = here == null
          ? (there == null ? 0 : -1)
          : (there == null ? 1 : here.compareTo(there));
      // Rows with the same time and no origin can still differ.
      if (order == 0 && livesHere && livesThere && here!.origin.isEmpty) {
        order = _compareContent(localRow, remoteRow);
      }
      if (withParent != null && withParent == newerVersion(here, there)) {
        // The rows below this one go with it too.
        deletions.putIfAbsent(synced.deleteLogType, () => {})[pk] = withParent;
        if (localVersions[synced.name]?[pk] == withParent && localRow == null) continue;
        taken[pk] = withParent;
        // The other device learns it from this one, unless its file has the same tombstone.
        if (remoteVersions[synced.name]?[pk] != withParent) deletedWithParent.add((synced.name, pk));
        if (localRow != null) deletedRows.add(pk);
      } else if (order < 0) {
        taken[pk] = there!;
        if (livesThere) {
          newerRows[pk] = remoteRow;
          if (livesHere) keepChoice(synced, pk, newer: remoteRow, older: localRow);
        } else if (localRow != null) {
          deletedRows.add(pk);
        }
      } else if (order > 0 && livesHere && livesThere) {
        keepChoice(synced, pk, newer: localRow, older: remoteRow);
      }
    }
  }

  // What each device has on the two sides of a transfer item, which the merge can take from both of them.
  TransferPairs remotePairs = await transferPairsOf(remote);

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

  // The merge keeps a copy of the other database's delete logs, for the activity page and for Export to Cashew.
  Set<String> localLogPks = {
    for (Map<String, dynamic> log in localLogs) log["delete_log_pk"] as String,
  };
  List<Map<String, dynamic>> newLogs = remoteLogs
      .where((log) => !localLogPks.contains(log["delete_log_pk"]))
      .toList();

  Map<String, String> remoteNames = await _labelNames(remote);
  if (beforeApplying != null) {
    await beforeApplying(deletes.values.fold(0, (sum, pks) => sum + pks.length));
  }

  // The tables that the statements below change. They don't tell drift, so the merge does once all of them
  // are through.
  Set<String> changedTables = {};
  int appliedChanges = 0;
  int skippedRows = 0;
  // The names of this device's tags and people before the merge, and the ones that are gone after it.
  Map<String, String> localNames = {};
  Map<String, String> moved = {};
  await local.transaction(() async {
    if (local.isMainDatabase) await pauseRowVersionTriggers(local, true);
    // A row that changed here after the merge read it keeps its change.
    Map<String, Map<String, RowVersion>> current = await readRowVersions(local);
    for (SyncedTable synced in registry) {
      takenVersions[synced.name]!.removeWhere((pk, _) {
        RowVersion? before = localVersions[synced.name]?[pk];
        RowVersion? now = current[synced.name]?[pk];
        if (before == now) return false;
        skippedRows++;
        return true;
      });
    }
    bool isTaken(SyncedTable synced, String pk) =>
        takenVersions[synced.name]!.containsKey(pk);

    List<SyncLog> applied = [
      for ((SyncedTable, SyncLog) log in syncLogs)
        if (isTaken(log.$1, log.$2.pk)) log.$2,
    ];
    TransferPairs localPairs = applied.isEmpty ? const {} : await transferPairsOf(local);
    localNames = await _labelNames(local);
    Set<String> withDeletedLabels = {
      for (LabelKind kind in LabelKind.values)
        for (MapEntry<SyncedTable, Set<String>> deleted in deletes.entries)
          if (deleted.key.name == _labelTable(kind))
            for (String pk in deleted.value)
              if (isTaken(deleted.key, pk)) ...await _transactionsWith(local, kind, pk),
    };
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
      await deleteGenericRows(local, synced, deletedPks);
      appliedChanges += newerRows.length + deletedPks.length;
      changedTables.add(synced.name);
    }
    await writeRowVersions(local, takenVersions);
    await writeRowVersions(
      local,
      {
        for (MapEntry<String, Map<String, RowVersion>> table in takenVersions.entries)
          table.key: {
            for (MapEntry<String, RowVersion> row in table.value.entries)
              if (deletedWithParent.contains((table.key, row.key))) row.key: row.value,
          },
      },
      unsent: true,
    );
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
    }
    await insertRawRows(local, "delete_logs", newLogs, replace: false);
    if (newLogs.isNotEmpty) changedTables.add("delete_logs");
    if (local.isMainDatabase) await pauseRowVersionTriggers(local, false);
    if (applied.isNotEmpty && await mendMixedPairs(local, [localPairs, remotePairs])) {
      changedTables.add("transactions");
    }

    // A kept choice makes a version of its own, newer than both, so that it reaches every device.
    for ((SyncedTable, String, SyncChoice, List<Object?>, int) kept in keptChoices) {
      if (upserts[kept.$1]!.containsKey(kept.$2) && !isTaken(kept.$1, kept.$2)) continue;
      await local.customStatement(
        'UPDATE ${kept.$1.name} SET '
        '${kept.$3.columns.map((column) => "$column = ?").join(", ")}, '
        'date_time_modified = ? WHERE ${kept.$1.primaryKey} = ?',
        [
          ...kept.$4,
          max(DateTime.now().millisecondsSinceEpoch ~/ 1000, kept.$5 + 1),
          kept.$2,
        ],
      );
      changedTables.add(kept.$1.name);
    }

    // A person deleted on another device leaves its links on this one's transactions.
    if (changedTables.contains("people")) {
      await local.deleteOrphanPersonLinks();
      changedTables.add("transaction_to_person_links");
    }
    Map<String, Set<String>> links = {};
    // Most transactions have neither, and reading all of them again would keep the pages waiting for the database.
    Set<String> withWordsOrLinks = {};
    for (SyncLog log in applied) {
      if (log.updateLogType != UpdateLogType.Transaction) continue;
      links[log.pk] = linksOfPks(log.tagPks ?? const [], log.personPks ?? const []);
      Transaction row = log.itemToUpdate;
      if (links[log.pk]!.isNotEmpty || row.compositeFk != null || canHaveNoteWords(row.note)) {
        withWordsOrLinks.add(log.pk);
      }
    }
    Set<String> compositePks = {
      for (MapEntry<SyncedTable, Map<String, Object?>> rows in upserts.entries)
        if (rows.key.name == "composite_transactions")
          for (String pk in rows.value.keys)
            if (isTaken(rows.key, pk)) pk,
    };
    bool labelsChanged = LabelKind.values.any((kind) => takenVersions[_labelTable(kind)]?.isNotEmpty == true);
    if (withWordsOrLinks.isEmpty && compositePks.isEmpty && !labelsChanged) return;
    await tidyLabels(
      local,
      oldData: remoteVersion != null && remoteVersion < labelNotesSchemaVersion,
      scope: TidyScope(
        transactionPks: {...withWordsOrLinks, ...withDeletedLabels},
        compositePks: compositePks,
        localNames: localNames,
        otherNames: remoteNames,
        links: links,
      ),
    );
    changedTables.addAll([for (TableInfo table in tidiedTables(local)) table.actualTableName]);
    moved = await _movedLinks(local, localNames);
  });
  if (moved.isNotEmpty) await followInStoredFilters(moved);
  if (changedTables.isNotEmpty) {
    local.notifyUpdates({for (String table in changedTables) TableUpdate(table)});
  }
  return MergeResult(appliedChanges: appliedChanges, skippedRows: skippedRows);
}

String _labelTable(LabelKind kind) => kind == LabelKind.tag ? "tags" : "people";

// The name of each tag and person, by its link.
Future<Map<String, String>> _labelNames(FinanceDatabase db) async => {
  for (Tag tag in await db.select(db.tags).get()) linkId(LabelKind.tag, tag.tagPk): tag.name,
  for (Person person in await db.select(db.people).get()) linkId(LabelKind.person, person.personPk): person.name,
};

// The transactions that have the tag or person `pk`.
Future<List<String>> _transactionsWith(FinanceDatabase db, LabelKind kind, String pk) async => [
  for (QueryRow row in await db
      .customSelect(
        kind == LabelKind.tag
            ? "SELECT transaction_pk AS pk FROM transaction_to_tag_links WHERE tag_pk = ?"
            : "SELECT transaction_pk AS pk FROM transaction_to_person_links WHERE person_pk = ?",
        variables: [Variable<String>(pk)],
      )
      .get())
    ?row.readNullable<String>("pk"),
];

// The link that takes the place of each tag and person of `before` that is gone, by its name, or an empty text when none
// does. Another device may have merged two tags with the same name.
Future<Map<String, String>> _movedLinks(FinanceDatabase db, Map<String, String> before) async {
  Map<String, String> now = await _labelNames(db);
  String wordOf(MapEntry<String, String> label) => wordId(label.key[0], labelKey(label.value));
  Map<String, String> byWord = {for (MapEntry<String, String> label in now.entries) wordOf(label): label.key};
  return {
    for (MapEntry<String, String> label in before.entries)
      if (!now.containsKey(label.key)) label.key: byWord[wordOf(label)] ?? "",
  };
}

// Copies the cached exchange rates the local database lacks from the other one. The rates are a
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

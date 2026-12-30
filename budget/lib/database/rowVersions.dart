import 'package:budget/struct/databaseGlobal.dart' show uuid;
import 'package:budget/struct/syncRegistry.dart';
import 'package:collection/collection.dart' show IterableExtension;
import 'package:drift/drift.dart';
import 'package:sqlite3/common.dart' show CommonDatabase, Row;

// The versions of the synced rows (docs/features/storage.md §5.1). Triggers write them, and a merge compares
// them to pick the same winner on every device. Each sync corrects the versions that a wrong clock gave (§5.6).

// The version of each synced row. A deleted row keeps its version, as its tombstone.
@DataClassName('StoredRowVersion')
class RowVersions extends Table {
  TextColumn get syncedTable => text()();
  TextColumn get rowPk => text()();
  // Milliseconds since the epoch. Above the version that the change replaced, also when the clock is behind.
  IntColumn get changedAt => integer()();
  // A random key of the run of the app that made the change. Empty for a row that was written with an
  // explicit older time, such as a default category, and for the rows from before this table.
  TextColumn get origin => text()();
  BoolColumn get deleted => boolean()();
  // Whether this device made the change, and hasn't sent it yet.
  BoolColumn get unsent => boolean()();
  // The device's clock at the change, in milliseconds. Null once the change was corrected or sent, and for a change
  // whose modification time is more than ten minutes old.
  IntColumn get writtenAt => integer().nullable()();
  // The last version of the row that may have left the device or came from another one. A correction stays above it.
  IntColumn get replacedAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => {syncedTable, rowPk};

  @override
  bool get withoutRowId => true;
}

// One version of a row, or its deletion.
class RowVersion implements Comparable<RowVersion> {
  const RowVersion(this.changedAt, {this.origin = "", this.deleted = false});

  // The version of a row or a delete log that has none, from its modification time in seconds.
  RowVersion.ofSeconds(int seconds, {bool deleted = false})
      : this(seconds * 1000, deleted: deleted);

  final int changedAt;
  final String origin;
  final bool deleted;

  // Orders by time, then a deletion after a change, then by origin. Two versions that compare as equal are the
  // same change, unless the origin is empty. The caller then compares the content of the rows.
  @override
  int compareTo(RowVersion other) {
    if (changedAt != other.changedAt) return changedAt.compareTo(other.changedAt);
    if (deleted != other.deleted) return deleted ? 1 : -1;
    return origin.compareTo(other.origin);
  }

  bool operator >(RowVersion other) => compareTo(other) > 0;

  @override
  bool operator ==(Object other) => other is RowVersion && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(changedAt, origin, deleted);

  @override
  String toString() => "RowVersion($changedAt, $origin${deleted ? ", deleted" : ""})";
}

// Returns the newer of two versions, or the one that isn't null.
RowVersion? newerVersion(RowVersion? a, RowVersion? b) =>
    a == null || (b != null && b > a) ? b : a;

// A write whose modification time is at most this many seconds old gets the clock's milliseconds and the key of this
// run. An older time counts as it is. The limit decides only how precise a version is, never whether a change counts.
const int _writtenNowSeconds = 5;

// How old the modification time of a write may be to bring back a row whose deletion is newer. This happens after a
// deletion on a device whose clock is ahead. Rows that the app creates with a fixed old time stay deleted.
const int _restoredNowSeconds = 600;

// How old the modification time of a write may be for a sync to correct its version.
const int _correctedSeconds = 600;

// SQLite's clock, in milliseconds since the epoch.
const String _nowMs = "CAST(ROUND(unixepoch('subsec') * 1000) AS INTEGER)";

// The statement of a trigger that stores the version of a changed or deleted row. `time` is the modification time
// that the write carries, in seconds. Every write to a row that lives counts as a change, so the content of a row
// never changes under the same version. A write with a later time takes that time. Any other write goes one
// millisecond above the version that it replaces: a change on a device whose clock is behind, and a cleanup that
// leaves the time alone because every device makes it by itself. A real change from another device therefore wins
// over a cleanup, however late the cleanup runs. A time before 1970 marks a default that every change wins over, such
// as DateTime(0). A row written with it gets that time as its version, also when it replaces a newer one.
//
// `keepsTime` is a condition for an update that leaves the modification time alone. Such a cleanup always goes one
// millisecond up. The time can lie above the version, which a sync corrected for a clock that is ahead. `overDeletion`
// is the condition under which the write replaces the version of a deleted row.
String _storeVersion({
  required String table,
  required String pk,
  required String time,
  required bool deleted,
  String keepsTime = "0",
  String? overDeletion,
}) {
  int flag = deleted ? 1 : 0;
  String next = deleted
      ? "MAX(excluded.changed_at, changed_at + 1)"
      : "CASE WHEN NOT ($keepsTime) AND ($time < 0 OR $time > changed_at / 1000) "
          "THEN excluded.changed_at ELSE changed_at + 1 END";
  overDeletion ??= deleted
      ? "excluded.changed_at >= row_versions.changed_at"
      : "$time >= row_versions.changed_at / 1000 OR $time >= unixepoch() - $_restoredNowSeconds";
  String changedAt = "CASE WHEN $time BETWEEN unixepoch() - $_writtenNowSeconds AND unixepoch() "
      "THEN $_nowMs ELSE COALESCE($time, 0) * 1000 END";
  return "INSERT INTO row_versions (synced_table, row_pk, changed_at, origin, deleted, unsent, written_at) "
      "SELECT $table, $pk, $changedAt, "
      "CASE WHEN $time >= unixepoch() - $_writtenNowSeconds "
      "THEN (SELECT origin FROM row_version_writer) ELSE '' END, "
      "$flag, 1, "
      "CASE WHEN $time BETWEEN unixepoch() - $_correctedSeconds AND unixepoch() THEN $changedAt END "
      "WHERE $table IS NOT NULL "
      "ON CONFLICT (synced_table, row_pk) DO UPDATE SET "
      "changed_at = $next, "
      "origin = excluded.origin, deleted = $flag, unsent = 1, "
      "replaced_at = CASE WHEN written_at IS NULL THEN changed_at ELSE replaced_at END, "
      "written_at = CASE WHEN $keepsTime THEN written_at ELSE excluded.written_at END "
      "WHERE row_versions.deleted = 0 OR $overDeletion;";
}

// Creates the triggers that keep the versions of `tables`. They are temporary: they belong to this connection and
// never reach the file, so no backup, sync file or Export to Cashew holds one.
Future<void> createRowVersionTriggers(
  DatabaseConnectionUser db, {
  List<SyncedTable>? tables,
}) async {
  List<SyncedTable> registry = tables ?? syncedTables;
  const String condition = "WHEN (SELECT merging FROM row_version_writer) = 0";
  StringBuffer sql = StringBuffer(
    "CREATE TEMP TABLE IF NOT EXISTS row_version_writer (origin TEXT NOT NULL, merging INTEGER NOT NULL);"
    "INSERT INTO row_version_writer SELECT '${uuid.v4().substring(0, 8)}', 0 "
    "WHERE NOT EXISTS (SELECT 1 FROM row_version_writer);",
  );
  for (SyncedTable table in registry) {
    for (String event in ["INSERT", "UPDATE"]) {
      sql.write(
        "CREATE TEMP TRIGGER IF NOT EXISTS ${table.name}_version_${event.toLowerCase()} "
        "AFTER $event ON main.${table.name} $condition BEGIN "
        "${_storeVersion(
          table: "'${table.name}'",
          pk: "NEW.${table.primaryKey}",
          time: "NEW.date_time_modified",
          deleted: false,
          keepsTime: event == "UPDATE" ? "OLD.date_time_modified IS NEW.date_time_modified" : "0",
        )} END;",
      );
    }
  }
  // A row of a table with parents gets a tombstone also when it goes without a log, with its parent. Otherwise a device
  // that knows only a newer version of the parent would keep it. A duplicate title, which each device removes by
  // itself, gets none.
  for (SyncedTable table in registry.where((table) => table.parents.isNotEmpty)) {
    sql.write(
      "CREATE TEMP TRIGGER IF NOT EXISTS ${table.name}_version_delete "
      "AFTER DELETE ON main.${table.name} $condition BEGIN "
      "${_storeVersion(
        table: "'${table.name}'",
        pk: "OLD.${table.primaryKey}",
        time: "unixepoch()",
        deleted: true,
        overDeletion: "0",
      )} END;",
    );
  }
  // The app logs the deletions that a user makes.
  String tableOfType = "(CASE NEW.type ${[
    for (SyncedTable table in registry) "WHEN ${table.deleteLogType} THEN '${table.name}'",
  ].join(" ")} END)";
  sql.write(
    "CREATE TEMP TRIGGER IF NOT EXISTS delete_logs_version_insert "
    "AFTER INSERT ON main.delete_logs $condition BEGIN "
    "${_storeVersion(
      table: tableOfType,
      pk: "NEW.entry_pk",
      time: "NEW.date_time_modified",
      deleted: true,
    )} END;",
  );
  await db.customStatement(sql.toString());
}

// Turns the triggers off or on. A merge turns them off inside its transaction and writes the versions itself, so a
// merge that fails leaves them on.
Future<void> pauseRowVersionTriggers(DatabaseConnectionUser db, bool pause) =>
    db.customStatement("UPDATE row_version_writer SET merging = ${pause ? 1 : 0}");

// Gives every synced row and every delete log its modification time as its version, for a database from before
// row_versions. Two devices that hold the same row give it the same version. A row that exists next to a delete log of
// the same second came back after its deletion, so it goes above the deletion. addAssociatedTitles leaves such a log
// whenever a transaction is saved with a title that is known already. `existing` names the tables of the schema
// version that is being migrated to.
Future<void> seedRowVersions(DatabaseConnectionUser db, Set<String> existing) async {
  for (SyncedTable table in syncedTables) {
    if (!existing.contains(table.name)) continue;
    await db.customStatement(
      "INSERT OR IGNORE INTO row_versions (synced_table, row_pk, changed_at, origin, deleted, unsent) "
      "SELECT '${table.name}', ${table.primaryKey}, COALESCE(date_time_modified, 0) * 1000, '', 0, 0 "
      "FROM ${table.name}",
    );
    await db.customStatement(
      "INSERT INTO row_versions (synced_table, row_pk, changed_at, origin, deleted, unsent) "
      "SELECT '${table.name}', entry_pk, MAX(date_time_modified) * 1000, '', 1, 0 "
      "FROM delete_logs WHERE type = ${table.deleteLogType} GROUP BY entry_pk "
      "ON CONFLICT (synced_table, row_pk) DO UPDATE SET "
      "deleted = excluded.changed_at > changed_at, "
      "changed_at = CASE WHEN excluded.changed_at > changed_at THEN excluded.changed_at ELSE changed_at + 1 END "
      "WHERE excluded.changed_at > row_versions.changed_at "
      "OR (excluded.changed_at = row_versions.changed_at AND row_versions.deleted = 0)",
    );
  }
}

// Raises the version of a row that an upgrade step changes, as part of `batch`. The triggers don't run during an
// upgrade, so this does what they do for a cleanup: the version goes one millisecond up and has no origin. A change
// that the user made on another device still wins, and two devices whose steps come to different values settle on one
// of them. Call it only for a row that really changes, because an upgrade that was cut off runs its steps again.
void raiseRowVersion(Batch batch, String table, String pk) => batch.customStatement(
      "UPDATE row_versions SET changed_at = changed_at + 1, origin = '', unsent = 1, "
      "replaced_at = CASE WHEN written_at IS NULL THEN changed_at ELSE replaced_at END "
      "WHERE synced_table = ? AND row_pk = ? AND deleted = 0",
      [table, pk],
    );

// Forgets every deletion. A row that another device still has comes back with the next sync.
Future<void> forgetDeletions(DatabaseConnectionUser db) =>
    db.customStatement("DELETE FROM row_versions WHERE deleted = 1");

// Returns the stored versions, by table and primary key.
Future<Map<String, Map<String, RowVersion>>> readRowVersions(DatabaseConnectionUser db) async {
  Map<String, Map<String, RowVersion>> versions = {};
  for (QueryRow row in await db
      .customSelect("SELECT synced_table, row_pk, changed_at, origin, deleted FROM row_versions")
      .get()) {
    versions.putIfAbsent(row.data["synced_table"] as String, () => {})[row.data["row_pk"] as String] =
        RowVersion(
      row.data["changed_at"] as int,
      origin: row.data["origin"] as String,
      deleted: row.data["deleted"] == 1,
    );
  }
  return versions;
}

// Stores versions that a merge decided on, by table and primary key. `unsent` marks changes that the merge itself
// made.
Future<void> writeRowVersions(
  DatabaseConnectionUser db,
  Map<String, Map<String, RowVersion>> versions, {
  bool unsent = false,
}) async {
  for (MapEntry<String, Map<String, RowVersion>> table in versions.entries) {
    for (List<MapEntry<String, RowVersion>> part in table.value.entries.slices(rowsPerBatch)) {
      await db.batch((batch) {
        for (MapEntry<String, RowVersion> row in part) {
          batch.customStatement(
            "INSERT OR REPLACE INTO row_versions (synced_table, row_pk, changed_at, origin, deleted, unsent) "
            "VALUES (?, ?, ?, ?, ?, ?)",
            [
              table.key,
              row.key,
              row.value.changedAt,
              row.value.origin,
              row.value.deleted ? 1 : 0,
              unsent ? 1 : 0,
            ],
          );
        }
      });
    }
  }
}

// Whether this device made a change that it hasn't sent yet. Without `derivedToo`, rows that the app works out by itself
// don't count (SyncedTable.isDerived).
Future<bool> hasUnsentVersions(DatabaseConnectionUser db, {bool derivedToo = true}) async {
  String derived = [
    for (SyncedTable table in syncedTables)
      if (table.isDerived) "'${table.name}'",
  ].join(", ");
  String only = derivedToo ? "" : "AND synced_table NOT IN ($derived) ";
  return (await db.customSelect("SELECT 1 FROM row_versions WHERE unsent = 1 ${only}LIMIT 1").get()).isNotEmpty;
}

// The version of a change with the clock's error taken out: the time of the change by the server's clock, but always
// above the version that the change replaced. `?` stands for the clock's error.
const String _correctedVersion =
    "CASE WHEN written_at IS NULL THEN changed_at ELSE MAX(written_at + ?1, COALESCE(replaced_at + 1, written_at + ?1)) END";

// Corrects the versions of the changes that haven't left this device. `clockError` is what to add to the device's
// clock to get the server's, in milliseconds, or 0 when the clock is right. Empties both columns, so that each change
// is corrected only once. Nothing keeps the error, because it would be wrong as soon as the user sets the clock.
Future<void> correctRowVersions(DatabaseConnectionUser db, int clockError) => db.transaction(() async {
      if (clockError != 0) {
        await db.customStatement(
          "UPDATE row_versions SET changed_at = $_correctedVersion WHERE written_at IS NOT NULL",
          [clockError],
        );
      }
      await db.customStatement(_emptyCorrectionColumns);
    });

const String _emptyCorrectionColumns = "UPDATE row_versions SET written_at = NULL, replaced_at = NULL "
    "WHERE written_at IS NOT NULL OR replaced_at IS NOT NULL";

// Empties the columns that only a correction on this device needs, in a copy of the database. A backup that is
// restored later must not be corrected by the clock of that day.
void forgetWrittenTimes(CommonDatabase snapshot) {
  if (snapshot
      .select("SELECT 1 FROM pragma_table_info('row_versions') WHERE name = 'written_at'")
      .isNotEmpty) {
    snapshot.execute(_emptyCorrectionColumns);
  }
}

// The version of a change of this device that a sync file takes along.
class SentVersion {
  const SentVersion(this.table, this.rowPk, this.stored, this.sentAt);
  final String table;
  final String rowPk;
  // The version as the database had it when the file was made.
  final RowVersion stored;
  // The time of the version in the file, with the clock's error taken out.
  final int sentAt;
}

// Prepares the versions in a snapshot of the database that becomes a sync file, and returns the changes in it that this
// device hasn't sent before. Corrects those that were made since correctRowVersions.
List<SentVersion> takeUnsentVersions(CommonDatabase snapshot, int clockError) {
  String sentAt = clockError == 0 ? "changed_at" : _correctedVersion;
  List<Object?> variables = clockError == 0 ? const [] : [clockError];
  List<SentVersion> sent = [
    for (Row row in snapshot.select(
      "SELECT synced_table, row_pk, changed_at, origin, deleted, $sentAt AS sent_at FROM row_versions WHERE unsent = 1",
      variables,
    ))
      SentVersion(
        row["synced_table"] as String,
        row["row_pk"] as String,
        RowVersion(row["changed_at"] as int, origin: row["origin"] as String, deleted: row["deleted"] == 1),
        row["sent_at"] as int,
      ),
  ];
  snapshot.execute("UPDATE row_versions SET changed_at = $sentAt, unsent = 0 WHERE unsent = 1", variables);
  snapshot.execute(_emptyCorrectionColumns);
  return sent;
}

// Gives the changes in a sync file the same versions on this device, before the file leaves it. A row that has changed
// since the file was made goes above the version in the file, and a later correction keeps it there.
Future<void> storeSentVersions(DatabaseConnectionUser db, List<SentVersion> sent) => db.batch((batch) {
      const String same = "changed_at = ?2 AND origin = ?3 AND deleted = ?4";
      for (SentVersion version in sent) {
        batch.customStatement(
          "UPDATE row_versions SET "
          "changed_at = CASE WHEN $same THEN ?1 WHEN changed_at < 0 THEN changed_at ELSE MAX(changed_at, ?1 + 1) END, "
          "replaced_at = CASE WHEN ($same) OR written_at IS NULL THEN NULL ELSE MAX(COALESCE(replaced_at, ?1), ?1) END, "
          "written_at = CASE WHEN $same THEN NULL ELSE written_at END "
          "WHERE synced_table = ?5 AND row_pk = ?6",
          [
            version.sentAt,
            version.stored.changedAt,
            version.stored.origin,
            version.stored.deleted ? 1 : 0,
            version.table,
            version.rowPk,
          ],
        );
      }
    });

// Marks the changes in a sync file as sent, once the storage has the file. A row that has changed since then stays
// unsent.
Future<void> markVersionsSent(DatabaseConnectionUser db, List<SentVersion> sent) => db.batch((batch) {
      for (SentVersion version in sent) {
        batch.customStatement(
          "UPDATE row_versions SET unsent = 0 "
          "WHERE synced_table = ? AND row_pk = ? AND changed_at = ? AND origin = ? AND deleted = ?",
          [
            version.table,
            version.rowPk,
            version.sentAt,
            version.stored.origin,
            version.stored.deleted ? 1 : 0,
          ],
        );
      }
    });

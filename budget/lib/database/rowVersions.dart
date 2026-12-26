import 'package:budget/struct/databaseGlobal.dart' show uuid;
import 'package:budget/struct/syncRegistry.dart';
import 'package:drift/drift.dart';

// The versions of the synced rows (docs/features/storage.md §5.1). Triggers write them, and a merge compares
// them to pick the same winner on every device.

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
  // Whether this device made the change, and not a merge.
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

// SQLite's clock, in milliseconds since the epoch.
const String _nowMs = "CAST(ROUND(unixepoch('subsec') * 1000) AS INTEGER)";

// The statement of a trigger that stores the version of a changed or deleted row. `time` is the modification time
// that the write carries, in seconds. Every write to a row that lives counts as a change, so the content of a row
// never changes under the same version. A write with a later time takes that time. Any other write goes one
// millisecond above the version that it replaces: a change on a device whose clock is behind, and a cleanup that
// leaves the time alone because every device makes it by itself. A real change from another device therefore wins
// over a cleanup, however late the cleanup runs. A time before 1970 marks a default that every change wins over, such
// as DateTime(0). A row written with it gets that time as its version, also when it replaces a newer one.
String _storeVersion({
  required String table,
  required String pk,
  required String time,
  required bool deleted,
}) {
  int flag = deleted ? 1 : 0;
  String next = deleted
      ? "MAX(excluded.changed_at, changed_at + 1)"
      : "CASE WHEN $time < 0 OR $time > changed_at / 1000 THEN excluded.changed_at ELSE changed_at + 1 END";
  String overDeletion = deleted
      ? "excluded.changed_at >= row_versions.changed_at"
      : "$time >= row_versions.changed_at / 1000 OR $time >= unixepoch() - $_restoredNowSeconds";
  return "INSERT INTO row_versions (synced_table, row_pk, changed_at, origin, deleted, unsent) "
      "SELECT $table, $pk, "
      "CASE WHEN $time BETWEEN unixepoch() - $_writtenNowSeconds AND unixepoch() "
      "THEN $_nowMs ELSE COALESCE($time, 0) * 1000 END, "
      "CASE WHEN $time >= unixepoch() - $_writtenNowSeconds "
      "THEN (SELECT origin FROM row_version_writer) ELSE '' END, "
      "$flag, 1 WHERE $table IS NOT NULL "
      "ON CONFLICT (synced_table, row_pk) DO UPDATE SET "
      "changed_at = $next, "
      "origin = excluded.origin, deleted = $flag, unsent = 1 "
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
        )} END;",
      );
    }
  }
  // The app logs the deletions that a user makes. A row that goes without a log, with its parent or as a duplicate
  // title, gets no tombstone.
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
  await db.batch((batch) {
    for (MapEntry<String, Map<String, RowVersion>> table in versions.entries) {
      for (MapEntry<String, RowVersion> row in table.value.entries) {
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
    }
  });
}

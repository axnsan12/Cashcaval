import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/localBackups.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('cashcaval-safety'));
  tearDown(() => folder.deleteSync(recursive: true));

  File databaseAt(int version) {
    File file = File('${folder.path}/db-$version.sqlite');
    Database db = sqlite3.open(file.path);
    db.execute('CREATE TABLE t (x INTEGER)');
    db.execute('PRAGMA user_version = $version');
    db.dispose();
    return file;
  }

  test('a file from an older schema is copied before it opens, a current one is not', () async {
    Directory snapshots = Directory('${folder.path}/snapshots')..createSync();
    await copyBeforeUpgrade(databaseAt(49), folder: snapshots);
    await copyBeforeUpgrade(databaseAt(schemaVersionGlobal), folder: snapshots);
    await copyBeforeUpgrade(
      File('${folder.path}/missing.sqlite'),
      folder: snapshots,
    );
    List<String> names = snapshots
        .listSync()
        .map((file) => file.uri.pathSegments.last)
        .toList();
    expect(names, hasLength(1));
    expect(
      names.single,
      startsWith("cashcaval-safety-upgrade-v49-v$schemaVersionGlobal-"),
    );
  });

  test(
    'safety snapshots have their own limit and never push out regular backups',
    () {
      DateTime start = DateTime(2026, 12, 1);
      List<LocalBackup> backups = [
        for (int i = 0; i < 9; i++)
          LocalBackup(
            file: File('safety-$i'),
            createdAt: start.subtract(Duration(hours: i)),
            reason: SafetySnapshotReason.delete,
          ),
        for (int i = 0; i < 4; i++)
          LocalBackup(
            file: File('daily-$i'),
            createdAt: start.subtract(Duration(days: i)),
          ),
      ];
      List<String> beyond = localBackupsBeyondLimits(
        backups,
        7,
      ).map((backup) => backup.file.path).toList();
      expect(beyond, ["safety-5", "safety-6", "safety-7", "safety-8"]);
    },
  );
}

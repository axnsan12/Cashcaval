import 'dart:io';

import 'package:drift/native.dart';
import 'package:sqlite3/sqlite3.dart' show Database;

// Opens the database [file] of a test, which nothing reads after the test. SQLite keeps its journal in memory
// and doesn't wait for the disk, so a virus scanner has no journal file to check on every write.
NativeDatabase throwawayDatabase(File file, {void Function(Database db)? setup}) => NativeDatabase(
      file,
      setup: (db) {
        db.execute('PRAGMA journal_mode = MEMORY; PRAGMA synchronous = OFF;');
        setup?.call(db);
      },
    );

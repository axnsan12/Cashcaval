import 'dart:io';

import 'package:drift/native.dart';

// Opens the database [file] of a test, which nothing reads after the test. SQLite keeps its journal in memory
// and doesn't wait for the disk, so a virus scanner has no journal file to check on every write.
NativeDatabase throwawayDatabase(File file) => NativeDatabase(
      file,
      setup: (db) => db.execute('PRAGMA journal_mode = MEMORY; PRAGMA synchronous = OFF;'),
    );

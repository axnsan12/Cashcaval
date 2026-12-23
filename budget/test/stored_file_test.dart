import 'dart:io';
import 'dart:typed_data';

import 'package:budget/database/platform/storedFile.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

// Replacing the database file of the web build (docs/features/backup-and-sync.md §4.8). Data is
// invented.

// Stores changes the way sqlite3's IndexedDB file system does: they show in memory at once, and reach
// `stored` as steps that `flush` runs in order. A step that fails throws, and the next one still runs.
final class _LateFileSystem extends BaseVirtualFileSystem {
  _LateFileSystem(this.stored) : super(name: "late") {
    memory = [...stored];
  }

  List<int> stored;
  late List<int> memory;
  final List<void Function()> steps = [];
  bool refuseWrites = false;
  bool refuseCuts = false;

  Future<void> flush() async {
    List<Object> errors = [];
    while (steps.isNotEmpty) {
      try {
        steps.removeAt(0)();
      } catch (e) {
        errors.add(e);
      }
    }
    if (errors.isNotEmpty) throw errors.first;
  }

  @override
  int xAccess(String path, int flags) => 1;
  @override
  void xDelete(String path, int syncDir) => throw UnimplementedError();
  @override
  String xFullPathName(String path) => path;
  @override
  void xSleep(Duration duration) {}
  @override
  XOpenResult xOpen(Sqlite3Filename path, int flags) => (outFlags: 0, file: _LateFile(this));
}

class _LateFile extends BaseVfsFile {
  _LateFile(this.fs);
  final _LateFileSystem fs;

  static List<int> _written(List<int> file, List<int> bytes, int offset) => [
        ...file.take(offset),
        ...bytes,
        ...file.skip(offset + bytes.length),
      ];

  @override
  void xWrite(Uint8List buffer, int fileOffset) {
    List<int> bytes = [...buffer];
    fs.memory = _written(fs.memory, bytes, fileOffset);
    fs.steps.add(() {
      if (fs.refuseWrites) throw StateError("QuotaExceededError");
      fs.stored = _written(fs.stored, bytes, fileOffset);
    });
  }

  @override
  void xTruncate(int size) {
    fs.memory = [...fs.memory.take(size)];
    fs.steps.add(() {
      if (fs.refuseCuts) throw StateError("UnknownError");
      fs.stored = [...fs.stored.take(size)];
    });
  }

  @override
  int xFileSize() => fs.memory.length;
  @override
  int readInto(Uint8List buffer, int offset) => throw UnimplementedError();
  @override
  int xCheckReservedLock() => 0;
  @override
  void xClose() {}
  @override
  void xLock(int mode) {}
  @override
  void xSync(int flags) {}
  @override
  void xUnlock(int mode) {}
}

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('cashcaval-stored'));
  tearDown(() => folder.deleteSync(recursive: true));

  // Returns a database file with `rows` rows of `name`.
  Uint8List databaseWith(String name, int rows) {
    File file = File(p.join(folder.path, "$name.sqlite"));
    Database db = sqlite3.open(file.path);
    db.execute("CREATE TABLE t (x TEXT)");
    db.execute("BEGIN");
    for (int i = 0; i < rows; i++) {
      db.execute("INSERT INTO t VALUES (?)", ["$name $i ".padRight(200, "-")]);
    }
    db.execute("COMMIT");
    db.close();
    return file.readAsBytesSync();
  }

  // Opens a stored file, adds a row and returns the row count of each name.
  Map<String, int> rowsAfterUse(List<int> stored) {
    File file = File(p.join(folder.path, "stored.sqlite"))..writeAsBytesSync(stored);
    Database db = sqlite3.open(file.path);
    try {
      db.execute("INSERT INTO t VALUES ('added later')");
      expect(db.select("PRAGMA integrity_check").single.values.single, "ok");
      return {
        for (Row row in db.select(
            "SELECT substr(x, 1, instr(x, ' ') - 1) AS name, count(*) AS n FROM t GROUP BY 1"))
          row["name"] as String: row["n"] as int,
      };
    } finally {
      db.close();
    }
  }

  test('the new file takes the place of a longer one and of a shorter one', () async {
    Uint8List small = databaseWith("small", 50);
    Uint8List large = databaseWith("large", 800);
    for (var (Uint8List before, Uint8List after) in [(large, small), (small, large)]) {
      _LateFileSystem fs = _LateFileSystem(before);
      await replaceStoredFile(fs, "/db.sqlite", after, flush: fs.flush);
      expect(fs.stored, after);
    }
  });

  test('new content that cannot be stored leaves the old file whole', () async {
    Uint8List old = databaseWith("old", 800);
    _LateFileSystem fs = _LateFileSystem(old)..refuseWrites = true;
    await expectLater(
        replaceStoredFile(fs, "/db.sqlite", databaseWith("new", 50), flush: fs.flush),
        throwsStateError);
    // The page goes on for a moment before it reloads.
    await fs.flush();
    expect(fs.stored, old);
    expect(rowsAfterUse(fs.stored), {"old": 800, "added": 1});
  });

  test('the new file works with the rest of the old one behind it', () async {
    _LateFileSystem fs = _LateFileSystem(databaseWith("old", 800))..refuseCuts = true;
    Uint8List after = databaseWith("new", 50);
    await replaceStoredFile(fs, "/db.sqlite", after, flush: fs.flush);
    expect(fs.stored.length, greaterThan(after.length));
    expect(rowsAfterUse(fs.stored), {"new": 50, "added": 1});
  });
}

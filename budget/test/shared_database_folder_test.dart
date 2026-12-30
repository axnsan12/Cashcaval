import 'dart:io';
import 'dart:typed_data';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/sync/sharedDatabaseFolder.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/old_database.dart';
import 'helpers/sync_harness.dart';

// A sync as version 7.2.0 runs it, on the shared database. `database` stands for its merged database, which it uploads.
// Returns what it tells the user, or null when the sync worked.
Future<String?> syncLike720(FakeSharedFolder shared, Uint8List database) async {
  List<RemoteFile> locks = [
    for (RemoteFile file in await shared.listFiles())
      if (file.name.startsWith("current::")) file,
  ];
  if (locks.isNotEmpty) return "Another device is syncing";
  String lock = await shared.upload("current::720::20261226_100000.txt", "text/plain", Uint8List(0));
  try {
    List<RemoteFile> databases = [
      for (RemoteFile file in await shared.listFiles())
        if (file.name == "syncdb.sqlite") file,
    ]..sort((a, b) => b.modifiedTime.compareTo(a.modifiedTime));
    for (RemoteFile extra in databases.skip(1)) {
      await shared.delete(extra.id);
    }
    if (databases.isNotEmpty) {
      Uint8List bytes = await shared.download(databases.first.id);
      // How databaseFileProblem of 7.2.0 reads the header.
      expect(String.fromCharCodes(bytes.sublist(0, 16)), "SQLite format 3\u0000");
      expect(bytes.length, greaterThanOrEqualTo(100));
      if (ByteData.sublistView(bytes, 60, 64).getUint32(0) > 1009) return "import-newer-cashcaval";
      await shared.delete(databases.first.id);
    }
    await shared.upload("syncdb.sqlite", "application/x-sqlite3", database);
    return null;
  } finally {
    await shared.delete(lock);
  }
}

// The change-over from the shared database of the versions up to 7.2.0 (docs/features/storage.md §5.5). Data is
// invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;
  late DateTime now;
  late FakeRemote remote;
  late List<Device> devices;
  DateTime clock() => now;
  DateTime at(int minute) => DateTime(2026, 1, 1, 9, minute);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  void start() {
    folder = Directory.systemTemp.createTempSync('cashcaval-change-over');
    now = DateTime(2026, 12, 26, 10);
    remote = FakeRemote(clock);
    devices = [];
  }

  Future<void> end() async {
    for (Device device in devices) {
      await device.db.close();
    }
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      print("Could not remove ${folder.path}: $e");
    }
  }

  setUp(start);
  tearDown(end);

  Device device(String name) {
    Device device = Device(name, folder);
    devices.add(device);
    return device;
  }

  // The databases of a user on 7.2.0, by name. Making one takes long, so the tests share them.
  Map<String, Uint8List> databases720 = {};
  Future<Uint8List> database720(String name) async => databases720[name] ??= (await switch (name) {
        "shared" => databaseOf720('${folder.path}/made-shared.sqlite',
            [("t1", "t1", "", at(1)), ("t2", "t2", "", at(2)), ("only shared", "only shared", "", at(3))],
            deleted: {"t3": at(4)}),
        "a" => databaseOf720('${folder.path}/made-a.sqlite',
            [("t1", "t1", "", at(1)), ("t2", "a, not synced", "", at(6)), ("t3", "deleted elsewhere", "", at(2))]),
        _ => databaseOf720('${folder.path}/made-b.sqlite',
            [("t1", "b, not synced", "", at(7)), ("t2", "t2", "", at(2)), ("only b", "only b", "", at(3))]),
      })
          .readAsBytesSync();
  Future<Uint8List> shared720() => database720("shared");

  // Two devices of a user on 7.2.0: their own databases, which the update migrates, and the shared one.
  Future<(Device, Device)> userOf720() async {
    for (String name in ["a", "b"]) {
      File('${folder.path}/$name.sqlite').writeAsBytesSync(await database720(name));
    }
    await remote.shared.upload(sharedDatabaseName, "", await shared720());
    return (device("a"), device("b"));
  }

  const Map<String, String> merged = {
    "t1": "b, not synced",
    "t2": "a, not synced",
    "only shared": "only shared",
    "only b": "only b",
  };

  test("the devices of a user on 7.2.0 go over one after the other", () async {
    var (Device a, Device b) = await userOf720();
    String? settings;
    SyncResult first = await a.sync(remote, clock: clock, takeSettings: (json) async => settings = json);
    expect((first.uploaded, first.sharedDatabaseBusy, settings), (true, false, "from 7.2.0"));
    expect(remote.shared.names, [sharedDatabaseName]);
    expect(remote.shared.files.values.single.$2, sharedDatabaseMarker);
    expect(await a.transactionNames(), {"t1": "t1", "t2": "a, not synced", "only shared": "only shared"});

    await b.sync(remote, clock: clock);
    await a.sync(remote, clock: clock);
    for (Device d in [a, b]) {
      expect(await d.transactionNames(), merged, reason: d.name);
      expect((await d.sync(remote, clock: clock)).uploaded, isFalse, reason: d.name);
    }
    expect(remote.shared.names, [sharedDatabaseName], reason: "the marker stays");
  });

  test("an older version refuses the marker as a file from a newer version", () async {
    var (Device a, _) = await userOf720();
    await a.sync(remote, clock: clock);
    expect(await syncLike720(remote.shared, await shared720()), "import-newer-cashcaval");
    expect(remote.shared.files.values.single.$2, sharedDatabaseMarker);
    expect(databaseFileProblem(sharedDatabaseMarker), isNotNull, reason: "no later version opens it either");
  });

  test("a shared database that an old version uploads after a reset is merged and replaced again", () async {
    var (Device a, _) = await userOf720();
    await a.sync(remote, clock: clock);
    remote.shared.files.clear();
    Uint8List uploaded = (await databaseOf720(
            '${folder.path}/reset.sqlite', [("t4", "from the old version", "", at(9)), ("t1", "t1", "", at(1))]))
        .readAsBytesSync();
    expect(await syncLike720(remote.shared, uploaded), isNull);
    await a.sync(remote, clock: clock);
    expect((await a.transactionNames())["t4"], "from the old version");
    expect(remote.shared.files.values.single.$2, sharedDatabaseMarker);
    Device c = device("c");
    await c.sync(remote, clock: clock);
    expect((await c.transactionNames())["t4"], "from the old version");
  });

  // The marker says that a file of the device holds everything of the shared database.
  test("a shared database that a device can't merge or lock stays without a marker, and the device syncs anyway", () async {
    var (Device a, _) = await userOf720();
    await a.db.customStatement("CREATE TRIGGER refuse BEFORE INSERT ON transactions WHEN NEW.name = 'only shared' "
        "BEGIN SELECT RAISE(ABORT, 'refused'); END");
    SyncResult result = await a.sync(remote, clock: clock, takeSettings: (_) async => throw "none to take yet");
    expect((result.uploaded, result.failure!.step, result.settingsPending), (true, "shared database", true));
    expect(remote.shared.names, [sharedDatabaseName]);
    expect(remote.shared.files.values.single.$2, await shared720());
    await a.db.customStatement("DROP TRIGGER refuse");

    await a.addTransaction("t6", at(8));
    remote.shared.before = () async => throw "no access";
    await expectLater(a.sync(remote, clock: clock), throwsA("no access"));
    expect(remote.numbersOf([a]), {"a": [1, 2]});
    expect(remote.shared.files.values.first.$2, await shared720());

    remote.shared.before = null;
    now = now.add(const Duration(minutes: 2));
    expect((await a.sync(remote, clock: clock)).failure, isNull);
    expect(remote.shared.files.values.single.$2, sharedDatabaseMarker);
    expect((await a.transactionNames()).keys, containsAll(["only shared", "t6"]));
  });

  test("a new user gets no marker", () async {
    await device("a").sync(remote, clock: clock);
    expect(remote.shared.names, isEmpty);
  });

  test("a device on 7.2.0 that syncs at the same moment isn't disturbed", () async {
    var (Device a, _) = await userOf720();
    await remote.shared.upload("current::other::20261226_095959.txt", "text/plain", Uint8List(0));
    SyncResult result = await a.sync(remote, clock: clock, takeSettings: (_) async => throw "none to take yet");
    expect((result.uploaded, result.sharedDatabaseBusy, result.settingsPending), (true, true, true));
    expect(remote.shared.names, [sharedDatabaseName, "current::other::20261226_095959.txt"]);
    expect((await a.transactionNames()).keys, isNot(contains("only shared")));

    // The lock was left behind.
    now = now.add(const Duration(minutes: 2));
    expect((await a.sync(remote, clock: clock)).sharedDatabaseBusy, isFalse);
    expect(remote.shared.names, [sharedDatabaseName]);
    expect((await a.transactionNames()).keys, contains("only shared"));
  });

  test("a device with a wrong clock goes over too", () async {
    await remote.shared.upload(sharedDatabaseName, "", await shared720());
    Device a = Device("a", folder, skew: const Duration(hours: 3), time: clock);
    devices.add(a);
    expect((await a.sync(remote)).sharedDatabaseBusy, isFalse);
    expect(remote.shared.files.values.single.$2, sharedDatabaseMarker);
    expect((await a.transactionNames()).keys, contains("only shared"));
  });

  test("a device that locks second gives way", () async {
    var (Device a, _) = await userOf720();
    remote.shared.onUpload = (name) async {
      remote.shared.onUpload = null;
      remote.shared.files["rival"] =
          ("current::rival::20261226_095959.txt", Uint8List(0), now.subtract(const Duration(seconds: 5)));
    };
    expect((await a.sync(remote, clock: clock)).sharedDatabaseBusy, isTrue);
    expect(remote.shared.names, [sharedDatabaseName, "current::rival::20261226_095959.txt"]);
  });

  test("an upload of 7.2.0 that stopped before its last step is merged too", () async {
    var (Device a, _) = await userOf720();
    await remote.shared.upload("${sharedDatabasePendingPrefix}x::1", "",
        (await databaseOf720('${folder.path}/pending.sqlite', [("t5", "pending", "", at(9))])).readAsBytesSync());
    await a.sync(remote, clock: clock);
    expect((await a.transactionNames()).keys, containsAll(["only shared", "t5"]));
    expect(remote.shared.names, [sharedDatabaseName]);
  });

  test("a shared database that can't be read stays, and the devices sync anyway", () async {
    await remote.shared.upload(sharedDatabaseName, "", Uint8List(5000));
    Device a = device("a"), b = device("b");
    await a.addTransaction("t1", at(1));
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);
    expect(await b.transactionNames(), {"t1": "t1"});
    expect(remote.shared.files.values.single.$2, hasLength(5000));
  });

  test("a change-over that stops at any step loses nothing", () async {
    for (int at = 1;; at++) {
      var (Device a, Device b) = await userOf720();
      int steps = 0;
      Future<void> step() async {
        if (++steps == at) throw SyncStopped();
      }

      remote.shared.before = step;
      try {
        await a.sync(remote, clock: clock, beforeSave: step, beforeSnapshot: step,
            wrap: (storage) => SteppedStorage(storage, (_) => step()));
      } on SyncStopped {
        // Reached the step.
      }
      remote.shared.before = null;
      // A lock that stayed goes stale.
      now = now.add(const Duration(minutes: 2));
      // The device that stopped may never come back.
      Device c = device("c");
      for (Device d in at.isEven ? [b, c, a, b, c] : [a, b, c, a]) {
        await d.sync(remote, clock: clock);
      }
      for (Device d in [a, b, c]) {
        expect(await d.transactionNames(), merged, reason: "${d.name}, stopped at step $at");
      }
      // A lock can stay behind. The older versions delete it once it is stale.
      expect([
        for (var (String name, Uint8List bytes, _) in remote.shared.files.values)
          if (!name.startsWith(sharedDatabaseLockPrefix)) (name, bytes.length),
      ], [
        (sharedDatabaseName, sharedDatabaseMarker.length),
      ], reason: "stopped at step $at");
      if (steps < at) {
        expect(at, greaterThan(10));
        return;
      }
      await end();
      start();
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}

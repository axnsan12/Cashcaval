import 'dart:io';
import 'dart:typed_data';

import 'package:budget/database/rowVersions.dart' show hasUnsentVersions;
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseErrors.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/sync/deviceSync.dart';
import 'package:budget/struct/sync/syncFile.dart';
import 'package:budget/struct/sync/syncState.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart' show NativeDatabase;
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException, sqlite3;

import 'helpers/sync_harness.dart';

// The sync with one file per device and no lock (docs/features/storage.md §5.3, §5.4). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late SyncTestDevices bed;
  setUpAll(SyncTestDevices.setUpAll);
  setUp(() => bed = SyncTestDevices());
  tearDown(() => bed.close());

  DateTime at(int minute) => DateTime(2026, 1, 1, 9, minute);
  Device device(String name) => bed.device(name);
  Future<void> expectSame(List<Device> devices, {String? reason}) => bed.expectSame(devices, reason: reason);

  group("the files", () {
    test("count up, and only the last two stay", () async {
      Device a = device("a");
      for (int i = 1; i <= 4; i++) {
        await a.addTransaction("t$i", at(i));
        expect((await a.sync(bed.remote)).uploaded, isTrue);
      }
      expect(bed.remote.numbersOf([a]), {"a": [3, 4]});
      expect(bed.remote.names.every((name) => SyncFileName.tryParse(name) != null), isTrue);
    });

    test("hold no change as unsent, and nothing that only this device needs", () async {
      Device a = device("a");
      await a.addTransaction("t1", DateTime.now());
      await a.sync(bed.remote);
      var (Uint8List database, SyncFileWriter writer) =
          (await unpackSyncFile(SyncFileName.tryParse(bed.remote.names.single)!, bed.remote.files.values.single))!;
      expect((writer.name, writer.kind), ("a", SyncDeviceKind.phone));
      File file = File("${bed.folder.path}/file.sqlite")..writeAsBytesSync(database);
      var copy = sqlite3.open(file.path);
      expect(copy.select("SELECT row_pk FROM row_versions"), hasLength(1));
      expect(
        copy.select("SELECT * FROM row_versions WHERE unsent = 1 OR written_at IS NOT NULL OR replaced_at IS NOT NULL"),
        isEmpty,
      );
      copy.close();
    });

    test("cost one listing when nothing is new", () async {
      Device a = device("a"), b = device("b");
      await a.addTransaction("t1", at(1));
      await a.sync(bed.remote);
      await b.sync(bed.remote);
      await a.sync(bed.remote);
      for (Device d in [a, b]) {
        SteppedStorage storage = SteppedStorage(FakeStorage(bed.remote), (_) async {});
        expect((await d.sync(null, storage: storage)).uploaded, isFalse);
        expect(storage.steps, 1, reason: d.name);
      }
    });

    test("that a device only received are not sent on", () async {
      Device a = device("a"), b = device("b"), c = device("c");
      for (Device d in [a, b, c]) {
        await d.sync(bed.remote);
      }
      await a.addTransaction("t1", DateTime.now());
      await a.sync(bed.remote);
      expect((await b.sync(bed.remote)).uploaded, isFalse);
      expect((await c.sync(bed.remote)).uploaded, isFalse);
      expect(await c.transactionNames(), {"t1": "t1"});
    });

    test("with other names are left alone", () async {
      Device a = device("a"), b = device("b");
      await a.addTransaction("t1", at(1));
      await a.sync(bed.remote);
      String name = bed.remote.names.single;
      List<String> others = [
        name.replaceFirst(".sqlite.gz", ".sync-conflict-20261226-101500-ABCDEFG.sqlite.gz"),
        ".syncthing.$name.tmp",
        ".stfolder",
      ];
      for (String other in others) {
        bed.remote.files[other] = Uint8List(3);
      }
      await b.sync(bed.remote);
      expect(await b.transactionNames(), {"t1": "t1"});
      expect(bed.remote.names, containsAll(others));
    });

    test("that are only half there are skipped until they are whole", () async {
      Device a = device("a"), b = device("b");
      await a.addTransaction("t1", at(1));
      await a.sync(bed.remote);
      await a.addTransaction("t2", at(2));
      await a.sync(bed.remote);
      String newest = bed.remote.names.last;
      Uint8List whole = bed.remote.files[newest]!;
      bed.remote.files[newest] = Uint8List.sublistView(whole, 0, whole.length ~/ 2);
      await b.sync(bed.remote);
      expect(await b.transactionNames(), {"t1": "t1"}, reason: "the file before it is whole");
      bed.remote.files[newest] = whole;
      await b.sync(bed.remote);
      expect(await b.transactionNames(), {"t1": "t1", "t2": "t2"});
    });

    test("that go away while a device reads are read at the next sync", () async {
      Device a = device("a"), b = device("b");
      await a.addTransaction("t1", at(1));
      await a.sync(bed.remote);
      Map<String, Uint8List> files = {...bed.remote.files};
      await b.sync(
        null,
        storage: SteppedStorage(FakeStorage(bed.remote), (step) async {
          if (step == 2) bed.remote.files.clear();
        }),
      );
      expect(await b.transactionNames(), isEmpty);
      bed.remote.files.addAll(files);
      await b.sync(bed.remote);
      expect(await b.transactionNames(), {"t1": "t1"});
    });
  });

  test("a sync tells its steps, and only the ones that it takes", () async {
    Device a = device("a"), b = device("b"), c = device("c");
    Future<List<SyncStep>> steps(Device device) async {
      List<SyncStep> steps = [];
      await device.sync(bed.remote, onStep: steps.add);
      return steps;
    }

    expect(await steps(a), [SyncStep.uploading]);
    expect(await steps(b), [SyncStep.downloading, SyncStep.saving, SyncStep.uploading]);
    expect(await steps(c), [
      for (int i = 0; i < 2; i++) ...[SyncStep.downloading, SyncStep.saving],
      SyncStep.uploading,
    ]);
    expect(await steps(c), isEmpty);

    // The files of the others can't be read, so nothing is saved.
    List<SyncStep> failed = [];
    await expectLater(
      // The first request lists the files, and the next three read one of each device.
      device("d").sync(bed.remote, onStep: failed.add, wrap: (storage) => SteppedStorage(storage, (request) async {
        if (request > 1 && request < 5) throw StateError("invented");
      })),
      throwsStateError,
    );
    expect(failed, [SyncStep.downloading, SyncStep.uploading]);
  });

  test("a cancelled sync writes nothing", () async {
    Device a = device("a"), b = device("b");
    await a.addTransaction("t1", at(1));
    await a.sync(bed.remote);
    await b.addTransaction("t2", at(2));
    await expectLater(b.sync(bed.remote, shouldCancel: () => true), throwsA(isA<SyncCancelledException>()));
    expect(await b.transactionNames(), {"t2": "t2"});
    expect(bed.remote.names, hasLength(1));
  });

  test("a change made while the file is written waits for the next sync", () async {
    Device a = device("a"), b = device("b");
    await a.addTransaction("t1", DateTime.now(), name: "first");
    await a.sync(
      null,
      storage: SteppedStorage(FakeStorage(bed.remote), (step) async {
        // The second step is the upload, after the snapshot was made.
        if (step == 2) await a.addTransaction("t1", DateTime.now(), name: "second");
      }),
    );
    await b.sync(bed.remote);
    expect(await b.transactionNames(), {"t1": "first"});
    expect((await a.sync(bed.remote)).uploaded, isTrue);
    await b.sync(bed.remote);
    expect(await b.transactionNames(), {"t1": "second"});
    await expectSame([a, b]);
  });

  group("a device on a newer version", () {
    // Raises the schema version of the newest file of a device.
    Future<String> makeNewer(Device d) async {
      String name = bed.remote.names.lastWhere((name) => SyncFileName.tryParse(name)!.device == d.state.device);
      SyncFileName file = SyncFileName.tryParse(name)!;
      var (Uint8List database, SyncFileWriter writer) = (await unpackSyncFile(file, bed.remote.files[name]!))!;
      ByteData.sublistView(database, 60, 64).setUint32(0, schemaVersionGlobal + 1);
      var (SyncFileName newer, Uint8List bytes) =
          await packSyncFile(database, device: file.device, number: file.number, writer: writer);
      bed.remote.rename(name, newer.toString(), bytes);
      return newer.toString();
    }

    test("is skipped and named, and the others still sync", () async {
      Device a = device("a"), b = device("b"), updated = device("updated");
      await updated.addTransaction("before", at(1));
      await updated.sync(bed.remote);
      await updated.addTransaction("after", at(2));
      await updated.sync(bed.remote);
      await makeNewer(updated);
      await b.addTransaction("from b", at(3));
      await b.sync(bed.remote);
      await a.addTransaction("from a", at(4));
      await a.sync(bed.remote);
      expect(await a.transactionNames(), {"before": "before", "from b": "from b", "from a": "from a"},
          reason: "the file from before the update is still there to read");
      expect(a.devices["updated"]!.schemaVersion, schemaVersionGlobal + 1);
      expect(a.devices["b"]!.schemaVersion, schemaVersionGlobal);
      await updated.sync(bed.remote);
      expect((await updated.transactionNames()).keys, containsAll(["from a", "from b"]));
    });

    test("costs no download at each sync", () async {
      Device a = device("a"), updated = device("updated");
      await updated.sync(bed.remote);
      await makeNewer(updated);
      await a.sync(bed.remote);
      SteppedStorage storage = SteppedStorage(FakeStorage(bed.remote), (_) async {});
      await a.sync(null, storage: storage);
      expect(storage.steps, 1);
    });

    test("can't be removed", () async {
      Device a = device("a"), updated = device("updated");
      await updated.sync(bed.remote);
      String newer = await makeNewer(updated);
      await a.sync(bed.remote);
      await expectLater(
          a.sync(bed.remote, removeDevice: updated.state.device), throwsA(isA<NewerDeviceException>()));
      expect(bed.remote.names, contains(newer));
    });
  });

  group("a removed device", () {
    test("leaves its changes with the others, new devices included", () async {
      Device a = device("a"), lost = device("lost");
      await a.sync(bed.remote);
      await lost.addTransaction("t1", at(1));
      await lost.sync(bed.remote);
      await a.sync(bed.remote);
      await lost.addTransaction("t2", at(2));
      await lost.sync(bed.remote);

      // a hasn't read the last file yet.
      expect((await a.sync(bed.remote, removeDevice: lost.state.device)).uploaded, isTrue);
      expect(a.devices.keys, ["a"]);
      expect(bed.remote.numbersOf([a, lost]), {"a": [1, 2], "lost": <int>[]});
      Device c = device("c");
      await c.sync(bed.remote);
      expect(await c.transactionNames(), {"t1": "t1", "t2": "t2"});
    });

    test("appears again when it syncs, with what it changed meanwhile", () async {
      Device a = device("a"), b = device("b");
      await a.sync(bed.remote);
      await b.sync(bed.remote);
      await a.sync(bed.remote, removeDevice: b.state.device);
      await b.addTransaction("t1", at(1));
      await b.sync(bed.remote);
      await a.sync(bed.remote);
      expect(await a.transactionNames(), {"t1": "t1"});
      expect(a.devices.keys, unorderedEquals(["a", "b"]));
    });

    test("stays when it writes a file in the same moment", () async {
      Device a = device("a"), b = device("b");
      await a.sync(bed.remote);
      await b.sync(bed.remote);
      await a.sync(
        null,
        removeDevice: b.state.device,
        storage: SteppedStorage(FakeStorage(bed.remote), (step) async {
          if (step != 3) return;
          await b.addTransaction("t1", at(1));
          await b.sync(bed.remote);
          global.database = a.db;
        }),
      );
      expect(bed.remote.numbersOf([b]), {"b": [2]});
      await expectSame([a, b]);
      expect(await a.transactionNames(), {"t1": "t1"});
    });
  });

  test("the data of a device whose files went away reaches a new device", () async {
    Device a = device("a"), lost = device("lost");
    await a.sync(bed.remote);
    await lost.addTransaction("t1", at(1));
    await lost.sync(bed.remote);
    await a.sync(bed.remote);
    // Another app cleaned up the folder, and the lost device never syncs again.
    bed.remote.files.removeWhere((name, _) => SyncFileName.tryParse(name)!.device == lost.state.device);
    await a.sync(bed.remote);
    expect(a.devices.keys, ["a"]);
    Device c = device("c");
    await c.sync(bed.remote);
    expect(await c.transactionNames(), {"t1": "t1"});
  });

  test("a device whose own files went away writes them again", () async {
    Device a = device("a");
    await a.addTransaction("t1", at(1));
    await a.sync(bed.remote);
    bed.remote.files.clear();
    expect((await a.sync(bed.remote)).uploaded, isTrue);
    expect(bed.remote.numbersOf([a]), {"a": [2]});
  });

  test("a restored backup gets the later changes back, also those that only this device had", () async {
    Device a = device("a"), b = device("b");
    await a.addTransaction("t1", at(1));
    await a.sync(bed.remote);
    await b.sync(bed.remote);
    File backup = File("${bed.folder.path}/backup.sqlite");
    await a.db.customStatement("VACUUM INTO ?", [backup.path]);
    await a.addTransaction("t2", at(2));
    await a.sync(bed.remote);
    String oldKey = a.state.device;

    // The restore puts the older file in the place of the database, as replaceAppData does.
    await a.db.close();
    bed.devices.remove(a);
    backup.copySync("${bed.folder.path}/a.sqlite");
    a = device("a");
    a.changeState((state) => state.startNewDevice(sameData: false));
    expect(await a.transactionNames(), {"t1": "t1"});
    await a.addTransaction("t3", at(3));
    await a.sync(bed.remote);
    expect(await a.transactionNames(), {"t1": "t1", "t2": "t2", "t3": "t3"});
    expect(a.state.device, isNot(oldKey));
    expect(bed.remote.names.any((name) => name.startsWith(oldKey)), isFalse);
    await expectSame([a, b]);
    expect(b.devices.keys, unorderedEquals(["a", "b"]));
    expect(b.state.devices.keys, isNot(contains(oldKey)));
  });

  // The files under the old key can hold changes that nothing else holds.
  group("a file from before a restore stays until", () {
    // A device whose database lost what its files hold, as with a backup from before them.
    Future<Device> restored({int files = 1}) async {
      Device a = device("a");
      for (int i = 1; i <= files; i++) {
        await a.addTransaction("t$i", at(i));
        await a.sync(bed.remote);
      }
      a.changeState((state) => state.startNewDevice(sameData: false));
      await a.db.customStatement("DELETE FROM transactions");
      await a.db.customStatement("DELETE FROM row_versions");
      await a.addTransaction("new", at(9));
      return a;
    }

    Future<void> failDownload(Device a) => expectLater(
          a.sync(bed.remote, wrap: (storage) => SteppedStorage(storage, (step) async {
                if (step == 2) throw "the server failed";
              })),
          throwsA("the server failed"),
        );

    test("it is merged", () async {
      Device a = await restored();
      String old = bed.remote.names.single;
      await failDownload(a);
      expect(bed.remote.numbersOf([a]), {"a": [1]});
      expect(bed.remote.names, contains(old));
      await a.sync(bed.remote);
      expect(await a.transactionNames(), {"t1": "t1", "new": "new"});
      expect(bed.remote.names, isNot(contains(old)));
    });

    // What came from the file isn't unsent, so only the state of the sync knows about it.
    test("a file under the new key holds its changes too", () async {
      Device a = await restored();
      String old = bed.remote.names.single;
      await failDownload(a);
      await expectLater(
          a.sync(bed.remote, beforeSnapshot: () async => throw SyncStopped()), throwsA(isA<SyncStopped>()));
      expect(await a.transactionNames(), {"t1": "t1", "new": "new"});
      expect(bed.remote.names, contains(old));
      expect((await a.sync(bed.remote)).uploaded, isTrue);
      expect(bed.remote.names, isNot(contains(old)));
      expect((await a.sync(bed.remote)).uploaded, isFalse);
      Device b = device("b");
      await b.sync(bed.remote);
      expect(await b.transactionNames(), {"t1": "t1", "new": "new"});
    });

    // A file holds everything of the ones before it. Half of the older one can stay from an upload that broke off.
    for (bool newest in [true, false]) {
      test(newest ? "it is whole" : "a newer one is merged, when only half of it is there", () async {
        Device a = await restored(files: 2);
        List<String> old = bed.remote.names.toList();
        String half = newest ? old.last : old.first;
        Uint8List bytes = bed.remote.files[half]!;
        bed.remote.files[half] = Uint8List.sublistView(bytes, 0, bytes.length ~/ 2);
        await a.sync(bed.remote);
        if (newest) {
          expect(await a.transactionNames(), {"t1": "t1", "new": "new"});
          expect(bed.remote.names, contains(half));
          bed.remote.files[half] = bytes;
          await a.sync(bed.remote);
        }
        expect(await a.transactionNames(), {"t1": "t1", "t2": "t2", "new": "new"});
        expect(bed.remote.names.toSet().intersection(old.toSet()), isEmpty);
        expect(a.state.formerDevices, isEmpty);
      });
    }
  });

  test("two phones with the same copied data both keep their changes", () async {
    Device a = device("a");
    await a.addTransaction("t1", at(1));
    await a.sync(bed.remote);
    // Android copied the app's data to a second phone.
    await a.db.customStatement("VACUUM INTO ?", ["${bed.folder.path}/copy.sqlite"]);
    Device copy = device("copy");
    SyncState state = a.state;
    copy.changeState((copied) {
      copied.device = state.device;
      copied.number = state.number;
      copied.written = state.written;
    });
    await a.addTransaction("from a", at(2));
    await copy.addTransaction("from copy", at(3));
    // Both write their second file under the same key.
    await a.sync(
      null,
      storage: SteppedStorage(FakeStorage(bed.remote), (step) async {
        if (step != 2) return;
        await copy.sync(bed.remote);
        global.database = a.db;
      }),
    );
    await expectSame([a, copy]);
    expect(await a.transactionNames(), {"t1": "t1", "from a": "from a", "from copy": "from copy"});
    expect(a.state.device, isNot(copy.state.device));
    expect({for (String name in bed.remote.names) SyncFileName.tryParse(name)!.device},
        {a.state.device, copy.state.device});
  });

  group("a new device", () {
    Future<void> store(Device d, String settings) => d.db.createOrUpdateSettings(
        AppSetting(settingsPk: 0, settingsJSON: settings, dateUpdated: DateTime.now()));

    test("takes the settings of the newest file before it writes its own", () async {
      DateTime now = DateTime(2026, 12, 26, 10);
      for (String name in ["b", "a", "c"]) {
        Device d = device(name);
        await store(d, name);
        now = name == "c" ? now.subtract(const Duration(days: 2)) : now.add(const Duration(days: 1));
        await d.sync(bed.remote, clock: () => now);
      }
      Device d = device("new");
      List<String> taken = [];
      SyncResult result = await d.sync(bed.remote, takeSettings: (json) async {
        taken.add(json);
        expect(bed.remote.numbersOf([d]), {"new": <int>[]});
      });
      expect((taken.single, result.settingsPending), ("a", false));
    });

    test("takes them again when its first sync stopped", () async {
      Device a = device("a"), d = device("new");
      await store(a, "a");
      await a.sync(bed.remote);
      List<String> taken = [];
      await expectLater(
        d.sync(bed.remote,
            takeSettings: (json) async => taken.add(json),
            beforeSnapshot: () async => throw SyncStopped()),
        throwsA(isA<SyncStopped>()),
      );
      await d.sync(bed.remote, takeSettings: (json) async => taken.add(json));
      expect(taken, ["a", "a"]);
    });

    test("alone has none to wait for", () async {
      SyncResult result = await device("a").sync(bed.remote, takeSettings: (_) async => throw "there are none");
      expect(result.settingsPending, isFalse);
    });
  });

  group("a file that can't be read", () {
    // Puts a file whose content fits its name, but whose database doesn't open, in the place of the newest one of `d`.
    Future<String> breakNewest(Device d) async {
      String name = bed.remote.names.lastWhere((name) => SyncFileName.tryParse(name)!.device == d.state.device);
      SyncFileName file = SyncFileName.tryParse(name)!;
      var (Uint8List database, SyncFileWriter writer) = (await unpackSyncFile(file, bed.remote.files[name]!))!;
      database.fillRange(100, database.length, 7);
      var (SyncFileName broken, Uint8List bytes) =
          await packSyncFile(database, device: file.device, number: file.number, writer: writer);
      bed.remote.rename(name, broken.toString(), bytes);
      return broken.toString();
    }

    test("doesn't keep the other devices from syncing", () async {
      Device a = device("a"), b = device("b"), broken = device("broken");
      for (Device d in [broken, a, b]) {
        await d.sync(bed.remote);
      }
      await broken.addTransaction("t1", at(1));
      await broken.sync(bed.remote);
      await breakNewest(broken);
      await a.addTransaction("t2", at(2));
      expect((await a.sync(bed.remote)).uploaded, isTrue);
      await b.sync(bed.remote);
      expect(await b.transactionNames(), {"t2": "t2"});
      expect((b.devices["broken"]!.unreadable, b.devices["a"]!.unreadable), (true, false));

      // Its next file is whole again.
      await broken.addTransaction("t3", at(3));
      await expectSame([broken, a, b]);
      expect(await a.transactionNames(), {"t1": "t1", "t2": "t2", "t3": "t3"});
      expect(a.devices["broken"]!.unreadable, isFalse);
    });

    test("goes with its device only when the user accepts the loss", () async {
      Device a = device("a"), broken = device("broken");
      await broken.addTransaction("t1", at(1));
      await broken.sync(bed.remote);
      await a.sync(bed.remote);
      await broken.addTransaction("t2", at(2));
      await broken.sync(bed.remote);
      String name = await breakNewest(broken);
      await expectLater(
          a.sync(bed.remote, removeDevice: broken.state.device), throwsA(isA<UnreadableDeviceException>()));
      expect(bed.remote.names, contains(name));
      await a.sync(bed.remote, removeDevice: broken.state.device, removeUnreadable: true);
      expect(bed.remote.numbersOf([broken]), {"broken": <int>[]});
      expect(a.devices.keys, ["a"]);
      expect(await a.transactionNames(), {"t1": "t1"});
    });

    test("because the storage fails lets this device send its changes, and is reported", () async {
      Device a = device("a"), b = device("b");
      await b.addTransaction("t1", at(1));
      await b.sync(bed.remote);
      await a.addTransaction("t2", at(2));
      await expectLater(
        a.sync(bed.remote, wrap: (storage) => SteppedStorage(storage, (step) async {
              if (step == 2) throw "the server failed";
            })),
        throwsA("the server failed"),
      );
      expect(bed.remote.numbersOf([a]), {"a": [1]});
      expect(await hasUnsentVersions(a.db), isFalse);
      await expectSame([a, b]);
      expect(await a.transactionNames(), {"t1": "t1", "t2": "t2"});
    });
  });

  group("a step that fails", () {
    // Repairs of which one fails, and the names of those that ran.
    final List<String> ran = [];
    List<(String, Future<bool> Function(FinanceDatabase))> repairs({Object? failure}) => [
          for (String name in ["receipts", "links", "budgets"])
            (
              name,
              (_) async {
                ran.add(name);
                if (name == "links" && failure != null) throw failure;
                return false;
              },
            ),
        ];

    setUp(ran.clear);

    // Makes each merge fail that brings a transaction with the name.
    Future<void> refuse(Device d, String name) => d.db.customStatement(
        "CREATE TRIGGER refuse BEFORE INSERT ON transactions WHEN NEW.name = '$name' "
        "BEGIN SELECT RAISE(ABORT, 'refused'); END");

    test("after the merge lets this device send its changes, and runs again with the next sync", () async {
      Device a = device("a"), b = device("b");
      await b.addTransaction("t1", at(1));
      await b.sync(bed.remote);
      await a.addTransaction("t2", at(2));
      SyncResult result = await a.sync(bed.remote, repairs: repairs(failure: StateError("no link")));
      expect(result.uploaded, isTrue);
      expect((result.failure!.step, result.failure!.text), ("links", "Bad state: no link"));
      expect(a.state.failure!.key, result.failure!.key);
      expect(ran, ["receipts", "links", "budgets"]);
      expect(await hasUnsentVersions(a.db), isFalse);
      await b.sync(bed.remote);
      expect(await b.transactionNames(), {"t1": "t1", "t2": "t2"});

      result = await a.sync(bed.remote, repairs: repairs());
      expect((result.failure, a.state.failure, result.uploaded), (null, null, false));
      expect(ran.length, 6);
    });

    test("because this device's own database can't be read stops the sync", () async {
      Device a = device("a");
      await a.addTransaction("t1", at(1));
      Object damaged = SqliteException(extendedResultCode: 11, message: "database disk image is malformed");
      await expectLater(a.sync(bed.remote, repairs: repairs(failure: damaged)), throwsA(damaged));
      expect(bed.remote.names, isEmpty);
      expect(ran, ["receipts", "links"]);
    });

    test("in the merge of a device takes nothing of its file, and keeps nobody else from syncing", () async {
      Device a = device("a"), b = device("b"), c = device("c");
      await b.addTransaction("t3", at(3));
      await b.sync(bed.remote);
      await c.addTransaction("t1", at(1));
      await c.addTransaction("t2", at(2), name: "refused");
      await c.sync(bed.remote);
      await a.addTransaction("t4", at(4));
      await refuse(a, "refused");
      SyncResult result = await a.sync(bed.remote);
      expect((result.uploaded, result.failure!.step), (true, "merge"));
      expect(await a.transactionNames(), {"t3": "t3", "t4": "t4"});

      // The triggers of the row versions are on again after the merge that was rolled back.
      await a.addTransaction("t5", DateTime.now());
      expect(await hasUnsentVersions(a.db), isTrue);
      expect((await a.sync(bed.remote)).uploaded, isTrue);
      Device d = device("d");
      await d.sync(bed.remote);
      expect((await d.transactionNames()).keys, unorderedEquals(["t1", "t2", "t3", "t4", "t5"]));

      await a.db.customStatement("DROP TRIGGER refuse");
      expect((await a.sync(bed.remote)).failure, isNull);
      await expectSame([a, b, c, d]);
      expect((await a.transactionNames()).length, 5);
    });

    test("in taking the settings leaves them for the next sync, and sends none until then", () async {
      Future<void> store(Device d, String settings) => d.db.createOrUpdateSettings(
          AppSetting(settingsPk: 0, settingsJSON: settings, dateUpdated: DateTime.now()));
      Device a = device("a"), d = device("new"), third = device("third"), fourth = device("fourth");
      DateTime now = DateTime(2026, 12, 26, 10);
      await store(a, "a");
      await a.sync(bed.remote, clock: () => now);
      await store(d, "defaults");
      await d.addTransaction("t1", at(1));
      now = now.add(const Duration(days: 1));
      SyncResult result =
          await d.sync(bed.remote, clock: () => now, takeSettings: (_) async => throw const FormatException("no"));
      expect((result.uploaded, result.settingsPending, result.failure!.step), (true, true, "settings"));

      // The file of the new device is the newest.
      List<String> taken = [];
      result = await third.sync(bed.remote, takeSettings: (json) async => taken.add(json));
      expect((taken.single, result.settingsPending), ("a", false));
      expect(await third.transactionNames(), {"t1": "t1"});

      taken.clear();
      now = now.add(const Duration(days: 1));
      result = await d.sync(bed.remote, clock: () => now, takeSettings: (json) async {
        taken.add(json);
        await store(d, "$json, taken over");
      });
      expect((taken.single, result.settingsPending, result.uploaded), ("a", false, true));
      expect((await d.sync(bed.remote, clock: () => now)).uploaded, isFalse);
      await fourth.sync(bed.remote, takeSettings: (json) async => taken.add(json));
      expect(taken.last, "a, taken over");
    });

    test("does not make a device without settings wait for one that has none either", () async {
      Device a = device("a"), b = device("b");
      await a.addTransaction("t1", at(1));
      await a.sync(bed.remote);
      await b.addTransaction("t2", at(2));
      SyncResult result = await b.sync(bed.remote, takeSettings: (_) async => throw "there are none");
      expect((result.settingsPending, result.failure), (false, null));
      expect(b.state.settingsLeftOut, isFalse);
    });

    test("counts as another problem with another error of the database, and tells no values", () async {
      File file = File("${bed.folder.path}/errors.sqlite");
      FinanceDatabase db = FinanceDatabase(NativeDatabase.createInBackground(file));
      Future<Object> errorOf(String sql, List<Object?> values) async {
        try {
          await db.customStatement(sql, values);
        } catch (e) {
          return e;
        }
        throw "no error";
      }

      Object taken = await errorOf("INSERT INTO app_settings (settings_pk, settings_j_s_o_n) VALUES (1, NULL)", []);
      Object used = await errorOf("INSERT INTO row_versions (synced_table) VALUES (?)", ["there is no such table here"]);
      Object missing = await errorOf("SELECT * FROM nowhere WHERE x = ?", ["Mira"]);
      await db.close();
      expect(taken.runtimeType, used.runtimeType, reason: "the isolate of the queries wraps them");
      SyncFailure first = SyncFailure.of("links", taken), second = SyncFailure.of("links", used);
      expect(first.key, isNot(second.key));
      expect(SyncFailure.of("links", taken).key, first.key);
      expect("${second.key} ${second.text}", isNot(contains("there is")));
      expect([for (Object e in [taken, used, missing]) isUnreadableDatabase(e)], [false, false, true]);
    });

    test("because the database can't be read is told from others by the first line of the error", () {
      SqliteException error(int code, String message) => SqliteException(
          extendedResultCode: code,
          message: message,
          causingStatement: "UPDATE t SET note = ?",
          parametersToStatement: ["no such table, SqliteException(11)"]);
      expect(isUnreadableDatabase(error(11, "database disk image is malformed")), isTrue);
      expect(isUnreadableDatabase(error(266, "disk I/O error")), isTrue);
      expect(isUnreadableDatabase(error(1, "no such column: x")), isTrue);
      expect(isUnreadableDatabase(error(1, "near \"x\": syntax error")), isFalse);
      expect(isUnreadableDatabase(error(1811, "refused")), isFalse);
      expect(isUnreadableDatabase(StateError("no such table")), isFalse);
    });
  });

  // A cleanup goes one millisecond up, so the version of the other device is newer. The merge read the row before it.
  test("a cleanup during the merge doesn't hide the other device's change", () async {
    Device a = device("a"), b = device("b");
    await a.addTransaction("t1", at(1));
    await expectSame([a, b]);
    await b.addTransaction("t1", at(5), name: "from b");
    await b.sync(bed.remote);
    int merges = 0;
    await a.sync(bed.remote, beforeApplying: (_) async {
      if (++merges == 1) await a.db.customStatement("UPDATE transactions SET unit_price = 1");
    });
    expect(await a.transactionNames(), {"t1": "from b"});
    expect(merges, 2);
    await expectSame([a, b]);
  });

  test("a phone set up from an older copy of a device's data is read, although its numbers start lower", () async {
    Device old = device("old"), d = device("d");
    await old.addTransaction("t1", at(1));
    await old.sync(bed.remote);
    await old.db.customStatement("VACUUM INTO ?", ["${bed.folder.path}/copy.sqlite"]);
    SyncState copied = old.state;
    for (int i = 2; i <= 6; i++) {
      await old.addTransaction("t$i", at(i));
      await old.sync(bed.remote);
    }
    await d.sync(bed.remote);
    await device("c").sync(bed.remote, removeDevice: old.state.device);

    Device copy = device("copy")..changeState((state) {
      state.device = copied.device;
      state.number = copied.number;
      state.written = copied.written;
    });
    await copy.addTransaction("new", at(9));
    await copy.sync(bed.remote);
    await d.sync(bed.remote);
    expect((await d.transactionNames()).keys, contains("new"));
    await expectSame([d, copy, bed.devices[2]]);
  });

}

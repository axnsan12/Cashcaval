import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/sync/syncFile.dart';
import 'package:budget/struct/syncRegistry.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/passing_time.dart';
import 'helpers/sync_harness.dart';

// Syncs that overlap, stop halfway or read a folder that is still being copied, and rows that go with their parent
// (docs/features/storage.md §5.2, §5.4). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late SyncTestDevices bed;
  setUpAll(SyncTestDevices.setUpAll);
  setUp(() => bed = SyncTestDevices());
  tearDown(() => bed.close());

  DateTime at(int minute) => DateTime(2026, 1, 1, 9, minute);
  Device device(String name) => bed.device(name);
  Future<void> expectSame(List<Device> devices, {String? reason}) => bed.expectSame(devices, reason: reason);

  // Two devices that both hold t1 to t4, and that then changed the same rows and different ones.
  Future<(Device, Device)> changedApart() async {
    Device a = device("a"), b = device("b");
    for (String pk in ["t1", "t2", "t3", "t4"]) {
      await a.addTransaction(pk, at(1));
    }
    await a.sync(bed.remote);
    await b.sync(bed.remote);
    await a.sync(bed.remote);
    await a.addTransaction("t1", at(5), name: "a, later");
    await b.addTransaction("t1", at(3), name: "b, earlier");
    await a.addTransaction("t2", at(3), name: "a, earlier");
    await b.addTransaction("t2", at(5), name: "b, later");
    await b.deleteTransaction("t3");
    await a.addTransaction("only a", at(6));
    await b.addTransaction("only b", at(6));
    return (a, b);
  }

  const Map<String, String> merged = {
    "t1": "a, later",
    "t2": "b, later",
    "t4": "t4",
    "only a": "only a",
    "only b": "only b",
  };

  // Runs `sync` once for each of its steps, each time with new devices.
  Future<void> atEachStep(
    Future<bool> Function(Device a, Device b, int step) sync,
  ) async {
    for (int step = 1;; step++) {
      var (Device a, Device b) = await changedApart();
      bool reached = await sync(a, b, step);
      await expectSame([a, b], reason: "at step $step");
      expect(await a.transactionNames(), merged, reason: "at step $step");
      if (!reached) {
        expect(step, greaterThan(3));
        return;
      }
      await bed.close();
      bed = SyncTestDevices();
    }
  }

  test("two devices that sync at the same moment keep the changes of both", () async {
    await atEachStep((a, b, at) async {
      bool reached = false;
      await a.sync(
        null,
        storage: SteppedStorage(FakeStorage(bed.remote), (step) async {
          if (step != at) return;
          reached = true;
          await b.sync(bed.remote);
          global.database = a.db;
        }),
      );
      return reached;
    });
  });

  test("a sync that stops at any step loses nothing", () async {
    await atEachStep((a, b, at) async {
      await b.sync(bed.remote);
      bool stopped = false;
      SteppedStorage storage = SteppedStorage(FakeStorage(bed.remote), (step) async {
        if (step != at) return;
        stopped = true;
        throw SyncStopped();
      });
      try {
        await a.sync(null, storage: storage, beforeSave: storage.step, beforeSnapshot: storage.step);
      } on SyncStopped {
        // Reached the step.
      }
      return stopped;
    });
  });

  test("three devices agree over a folder that is copied slowly, in any order, and in halves", () async {
    Random random = Random(11);
    CopiedFolder copied = CopiedFolder(random);
    List<Device> three = [for (String name in ["a", "b", "c"]) device(name)];
    for (Device d in three) {
      copied.of(d.name);
    }
    for (int step = 0; step < 90; step++) {
      Device d = three[random.nextInt(3)];
      String pk = "t${random.nextInt(5)}";
      switch (random.nextInt(10)) {
        case < 4:
          await d.addTransaction(pk, DateTime.now(), name: "${d.name}$step");
        case < 5:
          if ((await d.transactionNames()).containsKey(pk)) await d.deleteTransaction(pk);
        case < 7:
          copied.deliverOne();
        default:
          await d.sync(null, storage: copied.storageOf(d.name));
      }
    }
    for (int round = 0; round < 3; round++) {
      for (Device d in three) {
        await d.sync(null, storage: copied.storageOf(d.name));
        copied.deliverAll();
      }
    }
    Map<String, String> first = await three.first.content();
    for (Device d in three.skip(1)) {
      expect(await d.content(), first, reason: d.name);
    }
    expect(copied.of("a").keys.toSet(), copied.of("b").keys.toSet());
    expect({for (String name in copied.of("a").keys) SyncFileName.tryParse(name)!.device},
        {for (Device d in three) d.state.device});
  });

  group("rows below a parent", () {
    // An external account, a source of it, and the state of that source, which has only the source as its parent.
    Future<void> put(Device d, String table, String pk, String? parent, String value) async {
      SyncedTable synced = syncedTables.firstWhere((t) => t.name == table);
      Map<String, Object?> row = {
        for (QueryRow column in await d.db.customSelect('PRAGMA table_info("$table")').get())
          if (column.read<int>("notnull") == 1 && column.data["dflt_value"] == null)
            column.read<String>("name"): column.read<String>("type") == "TEXT" ? "" : 0,
        synced.primaryKey: pk,
        "date_time_modified": DateTime.now().millisecondsSinceEpoch ~/ 1000,
        ...switch (table) {
          "external_accounts" => {"name": value},
          "external_sources" => {"external_account_fk": parent, "label": value},
          _ => {},
        },
      };
      await insertRawRows(d.db, table, [row]);
    }

    Future<void> putAll(Device d, String account) async {
      await put(d, "external_accounts", account, null, "new");
      for (int i = 0; i < 2; i++) {
        await put(d, "external_sources", "$account-$i", account, "source");
        await put(d, "external_source_states", "$account-$i", null, "");
      }
    }

    // As unlinkAccount: one delete log for the account.
    Future<void> remove(Device d, String account) => d.db.transaction(() async {
          await d.db.createDeleteLog(DeleteLogType.ExternalAccount, account);
          for (String table in ["external_source_states", "external_sources"]) {
            await d.db.customStatement("DELETE FROM $table WHERE external_source_${table == "external_sources" ? "pk" : "fk"} LIKE '$account-%'");
          }
          await d.db.customStatement("DELETE FROM external_accounts WHERE external_account_pk = ?", [account]);
        });

    for (bool removerFirst in [true, false]) {
      test("end the same when one device removed the parent and the other changed it"
          "${removerFirst ? "" : ", and that one syncs first"}", () async {
        Device a = device("a"), b = device("b");
        await putAll(a, "x");
        await expectSame([a, b]);
        await remove(b, "x");
        await letTimePass([a.db, b.db], remote: bed.remote);
        await put(a, "external_accounts", "x", null, "renamed later");
        await expectSame(removerFirst ? [b, a] : [a, b]);
        expect((await a.content()).keys, contains("external_accounts x"));
      });
    }

    test("end the same on three devices after random changes", () async {
      Random random = Random(3);
      List<Device> three = [for (String name in ["a", "b", "c"]) device(name)];
      for (int step = 0; step < 70; step++) {
        Device d = three[random.nextInt(3)];
        String account = "x${random.nextInt(2)}";
        bool exists = (await d.content()).containsKey("external_accounts $account");
        switch (random.nextInt(8)) {
          case 0:
            if (!exists) await putAll(d, account);
          case 1:
            if (exists) await remove(d, account);
          case 2 when exists:
            await put(d, "external_accounts", account, null, "${d.name}$step");
          case 3 when exists:
            await put(d, "external_sources", "$account-${random.nextInt(3)}", account, "${d.name}$step");
          default:
            await d.sync(bed.remote);
        }
      }
      await expectSame(three);
      Set<String> rows = (await three.first.content()).keys.toSet();
      for (String row in rows.where((row) => row.startsWith("external_source_states"))) {
        expect(rows, contains(row.replaceFirst("external_source_states", "external_sources")));
      }
    });
  });
}

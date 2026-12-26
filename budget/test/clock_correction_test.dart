import 'dart:io';
import 'dart:math';

import 'package:budget/database/rowVersions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/sync/syncStorage.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/sync_harness.dart';

// The correction of a wrong clock (docs/features/storage.md §5.6). The devices go by a time that the tests set, each
// with a clock of its own. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;
  late DateTime now;
  late FakeRemote remote;
  late List<Device> devices;

  const Duration hour = Duration(hours: 1);
  void wait(Duration duration) => now = now.add(duration);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });
  setUp(() {
    folder = Directory.systemTemp.createTempSync('cashcaval-clock');
    now = DateTime(2026, 12, 26, 10, 0, 0, 250);
    remote = FakeRemote(() => now);
    devices = [];
  });
  tearDown(() async {
    for (Device device in devices) {
      await device.db.close();
    }
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      print("Could not remove ${folder.path}: $e");
    }
  });

  Device device(String name, [Duration skew = Duration.zero]) {
    Device device = Device(name, folder, skew: skew, time: () => now);
    devices.add(device);
    return device;
  }

  Future<void> change(Device d, String pk, String name) => d.addTransaction(pk, d.now(), name: name);
  Future<RowVersion> versionOf(Device d, String pk) async => (await readRowVersions(d.db))["transactions"]![pk]!;
  int milliseconds(DateTime time) => time.millisecondsSinceEpoch;

  Future<void> syncAll(List<Device> devices, {int rounds = 2}) async {
    for (int round = 0; round < rounds; round++) {
      for (Device d in devices) {
        await d.sync(remote);
      }
    }
  }

  // Both columns of the correction, for the rows that have one of them.
  Future<List<Object?>> waiting(Device d) async => [
        for (QueryRow row in await d.db
            .customSelect("SELECT row_pk, written_at, replaced_at FROM row_versions "
                "WHERE written_at IS NOT NULL OR replaced_at IS NOT NULL")
            .get())
          row.data.values.toList(),
      ];

  group("the difference between the clocks", () {
    DateTime server = DateTime.utc(2026, 12, 26, 10);
    int? error(int sentAhead, int receivedAhead) => clockErrorFrom(
          server: server,
          sent: server.add(Duration(milliseconds: sentAhead)),
          received: server.add(Duration(milliseconds: receivedAhead)),
        );

    test("is none when the answer fits a right clock", () {
      expect(error(0, 100), 0);
      expect(error(900, 1100), 0, reason: "the header holds whole seconds");
      expect(error(-200, 0), 0);
    });

    test("is the middle of what the answer leaves open", () {
      // Between -3600.1 s and -3599 s.
      expect(error(3600000, 3600100), -3599550);
      expect(error(-3600100, -3600000), 3600550);
    });

    test("is unknown when the clock was set back during the request", () {
      expect(error(100, -5000), isNull);
    });
  });

  test("with a right clock, a sync changes no version", () async {
    Device a = device("a"), b = device("b");
    await change(a, "t1", "first");
    await change(a, "t1", "second");
    wait(const Duration(milliseconds: 1));
    await change(a, "t2", "other");
    Map<String, String> before = {
      for (String pk in ["t1", "t2"]) pk: (await versionOf(a, pk)).toString(),
    };
    await a.sync(remote);
    await b.sync(remote);
    for (Device d in [a, b]) {
      for (String pk in before.keys) {
        expect((await versionOf(d, pk)).toString(), before[pk], reason: "$pk on ${d.name}");
      }
    }
    expect(await waiting(a), isEmpty);
  });

  test("the later change wins over one from a clock that is an hour ahead", () async {
    Device a = device("a", hour), b = device("b");
    await change(a, "t1", "at 10:00, dated 11:00");
    wait(const Duration(minutes: 30));
    await change(b, "t1", "at 10:30");
    wait(const Duration(minutes: 5));
    await syncAll([a, b]);
    expect(await a.transactionNames(), {"t1": "at 10:30"});
    expect(await b.transactionNames(), {"t1": "at 10:30"});
  });

  test("the later change wins on a device whose clock is a day behind", () async {
    Device a = device("a"), b = device("b", const Duration(days: -1));
    await change(a, "t1", "earlier");
    wait(const Duration(seconds: 5));
    await change(b, "t1", "later, dated a day before");
    await syncAll([a, b]);
    expect(await a.transactionNames(), {"t1": "later, dated a day before"});
    expect(await b.transactionNames(), {"t1": "later, dated a day before"});
  });

  test("a deletion on a clock that is ahead doesn't take a row that came back later", () async {
    Device a = device("a", hour), b = device("b");
    await change(b, "t1", "t1");
    await syncAll([b, a]);
    wait(const Duration(minutes: 1));
    await a.removeTransaction("t1");
    await a.sync(remote);
    wait(const Duration(minutes: 1));
    await b.sync(remote);
    expect(await b.transactionNames(), isEmpty);
    wait(const Duration(minutes: 1));
    await change(b, "t1", "back again");
    await syncAll([b, a]);
    expect(await a.transactionNames(), {"t1": "back again"});
    expect(await b.transactionNames(), {"t1": "back again"});
  });

  test("a change made after seeing another one stays above it", () async {
    Device a = device("a"), b = device("b", const Duration(days: -1));
    // a's version lies ahead of its time, as after many quick changes.
    await change(a, "t1", "first");
    await a.db.customStatement("UPDATE row_versions SET changed_at = changed_at + 60000");
    await syncAll([a, b]);
    RowVersion seen = await versionOf(b, "t1");
    wait(const Duration(seconds: 5));
    await change(b, "t1", "second");
    await b.sync(remote);
    expect((await versionOf(b, "t1")).changedAt, seen.changedAt + 1);
    await a.sync(remote);
    expect(await a.transactionNames(), {"t1": "second"});
  });

  test("a cleanup, a default and a row with an older time keep their versions", () async {
    Device a = device("a", hour);
    await change(a, "cleaned", "before");
    await change(a, "default", "before");
    await a.sync(remote);
    int before = (await versionOf(a, "cleaned")).changedAt;
    wait(const Duration(minutes: 20));
    await a.db.customStatement("UPDATE transactions SET name = 'cleaned' WHERE transaction_pk = 'cleaned'");
    await a.addTransaction("default", DateTime(0));
    DateTime older = a.now().subtract(hour);
    await a.addTransaction("older", older);
    await a.sync(remote);
    expect((await versionOf(a, "cleaned")).changedAt, before + 1);
    expect((await versionOf(a, "default")).changedAt, milliseconds(DateTime(0)));
    expect((await versionOf(a, "older")).changedAt, milliseconds(older) ~/ 1000 * 1000);
  });

  test("putting the titles in order counts as a cleanup, although their times lie ahead", () async {
    Device a = device("a", hour);
    for (int i = 0; i < 2; i++) {
      await a.db.into(a.db.associatedTitles).insert(AssociatedTitlesCompanion.insert(
          associatedTitlePk: Value("title$i"), categoryFk: "0", title: "Title $i", order: i * 2,
          dateTimeModified: Value(a.now())));
    }
    await a.sync(remote);
    Future<int> version() async => (await readRowVersions(a.db))["associated_titles"]!["title1"]!.changedAt;
    int before = await version();
    wait(const Duration(minutes: 20));
    await a.db.fixOrderAssociatedTitles();
    expect(await version(), before + 1);
    expect([for (var title in await a.db.select(a.db.associatedTitles).get()) title.order], [0, 1]);
  });

  test("a version is corrected once, also when the upload fails", () async {
    Device a = device("a", hour);
    await change(a, "t1", "t1");
    DateTime changed = now;
    await expectLater(
      a.sync(remote,
          wrap: (storage) => SteppedStorage(storage, (step) async {
                if (step == 2) throw SyncStopped();
              })),
      throwsA(isA<SyncStopped>()),
    );
    expect((await versionOf(a, "t1")).changedAt, milliseconds(changed));
    expect(await waiting(a), isEmpty);
    wait(const Duration(minutes: 10));
    await a.sync(remote);
    expect((await versionOf(a, "t1")).changedAt, milliseconds(changed));
    expect(await hasUnsentVersions(a.db), isFalse);
  });

  test("a row that changes while the file is made stays above the version in the file", () async {
    Device a = device("a", hour), b = device("b");
    await change(a, "t1", "first");
    // The repairs and the user can change rows after the versions were corrected.
    int step = 0;
    await a.sync(remote, beforeSnapshot: () async {
      await change(a, "t2", "just before");
    }, wrap: (storage) => SteppedStorage(storage, (_) async {
          if (++step == 2) await change(a, "t2", "just after");
        }));
    await b.sync(remote);
    expect((await b.transactionNames())["t2"], "just before");
    RowVersion sent = await versionOf(b, "t2");
    expect(sent.changedAt, milliseconds(now));
    expect(await versionOf(a, "t2") > sent, isTrue);
    await a.sync(remote);
    expect(await versionOf(a, "t2") > sent, isTrue);
    await b.sync(remote);
    expect((await b.transactionNames())["t2"], "just after");
  });

  test("a clock that is set right between two syncs leads to no wrong shift", () async {
    Device a = device("a", hour), b = device("b");
    await change(a, "t1", "before the clock was set");
    DateTime first = now;
    await a.sync(remote);
    a.skew = Duration.zero;
    wait(const Duration(minutes: 1));
    await change(a, "t1", "after the clock was set");
    await change(a, "t2", "new");
    DateTime second = now;
    await a.sync(remote);
    expect((await versionOf(a, "t1")).changedAt, milliseconds(second));
    expect((await versionOf(a, "t2")).changedAt, milliseconds(second));
    expect(first.isBefore(second), isTrue);
    wait(const Duration(minutes: 1));
    await change(b, "t1", "from b, last");
    await syncAll([b, a]);
    expect((await a.transactionNames())["t1"], "from b, last");
  });

  test("without a server's time, a version leaves as the device gave it", () async {
    Device a = device("a", hour);
    await change(a, "t1", "t1");
    int stored = (await versionOf(a, "t1")).changedAt;
    await a.sync(remote, storage: FakeStorage(remote, clockError: null));
    expect((await versionOf(a, "t1")).changedAt, stored);
    // It has left the device, so a later sync with a server's time doesn't touch it.
    expect(await waiting(a), isEmpty);
    await a.sync(remote);
    expect((await versionOf(a, "t1")).changedAt, stored);
  });

  // Three devices with clocks up to a day apart change, delete and sync at random. `apart` leaves at least four
  // seconds between two changes, and makes only changes that carry the time of the clock. Then the change made last has
  // to win. Otherwise the changes come up to a millisecond apart, some of them late or as cleanups, and someone sets a
  // clock now and then. Then the devices have to agree.
  Future<void> simulate(int seed, {required bool apart}) async {
    Random random = Random(seed);
    T oneOf<T>(List<T> values) => values[random.nextInt(values.length)];
    const List<Duration> skews = [
      Duration.zero,
      Duration(days: -1),
      Duration(days: 1),
      hour,
      Duration(hours: -1),
      Duration(milliseconds: 500),
    ];
    List<Device> three = [for (String name in ["a", "b", "c"]) device("$name$seed", oneOf(skews))];
    // The header holds whole seconds, and the request takes up to 400 ms.
    Future<void> sync(Device d) => d.sync(
          remote,
          storage: FakeStorage(
            remote,
            clockError: clockErrorFrom(
              server: DateTime.fromMillisecondsSinceEpoch(milliseconds(now) ~/ 1000 * 1000),
              sent: d.now().subtract(Duration(milliseconds: random.nextInt(200))),
              received: d.now().add(Duration(milliseconds: random.nextInt(200))),
            ),
          ),
        );
    for (Device d in three) {
      for (int i = 0; i < 5; i++) {
        await d.addTransaction("k$i", DateTime(0), name: "default");
      }
    }
    Map<String, String?> last = {};
    for (int step = 0; step < 80; step++) {
      wait(Duration(milliseconds: oneOf(apart ? [4000, 30000, 600000] : [0, 0, 1, 700, 5000])));
      Device d = oneOf(three);
      if (!apart && random.nextInt(50) == 0) d.skew = oneOf([Duration.zero, hour, -hour]);
      String pk = "k${random.nextInt(5)}", name = "${d.name}-$step";
      bool exists = (await d.transactionNames()).containsKey(pk);
      switch (random.nextInt(100)) {
        case < 50:
          DateTime time = !apart && random.nextInt(4) == 0 ? d.now().subtract(const Duration(seconds: 20)) : d.now();
          if (!exists || random.nextBool()) {
            await d.addTransaction(pk, time, name: name);
          } else if (!apart && random.nextBool()) {
            await d.db.customStatement("UPDATE transactions SET name = ? WHERE transaction_pk = ?", [name, pk]);
          } else {
            await d.db.customStatement(
              "UPDATE transactions SET name = ?, date_time_modified = ? WHERE transaction_pk = ?",
              [name, milliseconds(time) ~/ 1000, pk],
            );
          }
          last[pk] = name;
        case < 62:
          if (!exists) continue;
          await d.removeTransaction(pk);
          last[pk] = null;
        default:
          await sync(d);
      }
    }
    for (int round = 0; round < 2; round++) {
      for (Device d in three) {
        await sync(d);
      }
    }
    Map<String, String> first = await three.first.transactionNames();
    for (Device d in three.skip(1)) {
      expect(await d.transactionNames(), first, reason: "${d.name} differs");
    }
    if (apart) {
      expect({for (String pk in last.keys) pk: first[pk]}, last);
    }
  }

  for (int seed in [1, 2]) {
    test("the change made last wins, whatever the clocks show ($seed)", () => simulate(seed, apart: true));
    test("the devices agree, also when a clock is set ($seed)", () => simulate(seed, apart: false));
  }
}

import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/sync/deviceSync.dart';
import 'package:budget/struct/sync/sharedDatabaseFolder.dart';
import 'package:budget/struct/sync/syncFile.dart';
import 'package:budget/struct/sync/syncState.dart';
import 'package:budget/struct/sync/syncStorage.dart';
import 'package:budget/struct/syncRegistry.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart' show TestWidgetsFlutterBinding, expect;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

import 'throwaway_database.dart';

export 'package:budget/struct/sync/deviceSync.dart' show SyncResult, SyncCancelledException;

// An in-memory stand-in for the app's folder in Google Drive: the files of the devices, and the folder with the shared
// database of the versions before. `clock` is the server's.
class FakeRemote {
  FakeRemote(this.clock);
  final DateTime Function() clock;
  // The files of the devices, by name.
  final Map<String, Uint8List> files = {};
  late final FakeSharedFolder shared = FakeSharedFolder(clock);

  // The devices that have synced with it.
  final Set<Device> devices = {};

  Iterable<String> get names => files.keys;

  // Gives a file another content, and with it another name. The devices that know the old name learn the new one.
  void rename(String name, String newName, Uint8List bytes) {
    files.remove(name);
    files[newName] = bytes;
    for (Device device in devices) {
      device._stateFile.writeAsStringSync(device._stateFile.readAsStringSync().replaceAll(name, newName));
    }
  }

  // The numbers of the files that the storage holds, by the name of their device.
  Map<String, List<int>> numbersOf(List<Device> devices) => {
        for (Device device in devices)
          device.name: [
            for (String name in files.keys)
              if (SyncFileName.tryParse(name)?.device == device.state.device) SyncFileName.tryParse(name)!.number,
          ]..sort(),
      };
}

// What one device sees of a FakeRemote. The listing says how far the device's clock is off, as a server with a `Date`
// header does.
class FakeStorage implements SyncStorage {
  FakeStorage(this.remote, {this.clockError = 0});
  final FakeRemote remote;
  final int? clockError;

  Map<String, Uint8List> get files => remote.files;

  @override
  Future<SyncListing> list() async => SyncListing(
        [for (var MapEntry(:key, :value) in files.entries) StoredFile(key, value.length)],
        clockError: clockError,
        sharedFolder: remote.shared.current,
      );

  @override
  Future<Uint8List> read(String name) async => files[name] ?? (throw MissingSyncFile(name));

  @override
  Future<void> write(String name, Uint8List bytes) async => files[name] = bytes;

  @override
  Future<void> delete(String name) async => files.remove(name);
}

// The folder with the shared database of the versions before.
class FakeSharedFolder implements SyncRemote {
  FakeSharedFolder(this.clock);
  final DateTime Function() clock;
  final Map<String, (String name, Uint8List bytes, DateTime modified)> files = {};
  int _nextId = 0;
  // Runs before each request.
  Future<void> Function()? before;
  // Runs after a file was uploaded.
  Future<void> Function(String name)? onUpload;

  Iterable<String> get names => files.values.map((file) => file.$1);

  @override
  Future<List<RemoteFile>> listFiles() async {
    await before?.call();
    return current;
  }

  List<RemoteFile> get current => [
        for (var MapEntry(key: id, value: (name, bytes, modified)) in files.entries)
          RemoteFile(id: id, name: name, modifiedTime: modified, size: bytes.length),
      ];

  @override
  Future<Uint8List> download(String fileId) async {
    await before?.call();
    return files[fileId]!.$2;
  }

  @override
  Future<String> upload(String name, String mimeType, Uint8List bytes) async {
    await before?.call();
    String id = "file${_nextId++}";
    files[id] = (name, bytes, clock());
    await onUpload?.call(name);
    return id;
  }

  @override
  Future<void> delete(String fileId) async {
    await before?.call();
    files.remove(fileId);
  }

  @override
  Future<void> setModifiedTime(String fileId, DateTime time) async {
    files[fileId] = (files[fileId]!.$1, files[fileId]!.$2, time);
  }
}

// A folder that another app copies between the devices, one file at a time and in any order. Each device has its own
// copy, and a file can be there half before it is there whole.
class CopiedFolder {
  CopiedFolder(this.random);
  final Random random;
  final Map<String, Map<String, Uint8List>> _copies = {};
  final List<({String device, String name, Uint8List? bytes})> _waiting = [];

  Map<String, Uint8List> of(String device) => _copies.putIfAbsent(device, () => {});

  SyncStorage storageOf(String device, {int? clockError}) {
    of(device);
    return _CopiedStorage(this, device, clockError);
  }

  void _change(String device, String name, Uint8List? bytes) {
    void apply(Map<String, Uint8List> copy) => bytes == null ? copy.remove(name) : copy[name] = bytes;
    apply(of(device));
    for (String other in _copies.keys) {
      if (other != device) _waiting.add((device: other, name: name, bytes: bytes));
    }
  }

  // Brings one of the changes that are on their way to its device, or only the first half of a file.
  void deliverOne() {
    if (_waiting.isEmpty) return;
    int next = random.nextInt(_waiting.length);
    var (:device, :name, :bytes) = _waiting[next];
    if (bytes != null && random.nextInt(4) == 0) {
      of(device)[name] = Uint8List.sublistView(bytes, 0, random.nextInt(bytes.length));
      return;
    }
    _waiting.removeAt(next);
    if (bytes != null) {
      // A deletion that overtook the file wins.
      if (_waiting.any((change) => change.device == device && change.name == name && change.bytes == null)) return;
      of(device)[name] = bytes;
    } else {
      of(device).remove(name);
      _waiting.removeWhere((change) => change.device == device && change.name == name);
    }
  }

  void deliverAll() {
    while (_waiting.isNotEmpty) {
      deliverOne();
    }
  }
}

class _CopiedStorage implements SyncStorage {
  _CopiedStorage(this.folder, this.device, this.clockError);
  final CopiedFolder folder;
  final String device;
  final int? clockError;

  @override
  Future<SyncListing> list() async => SyncListing(
        [for (var MapEntry(:key, :value) in folder.of(device).entries) StoredFile(key, value.length)],
        clockError: clockError,
      );
  @override
  Future<Uint8List> read(String name) async => folder.of(device)[name] ?? (throw MissingSyncFile(name));
  @override
  Future<void> write(String name, Uint8List bytes) async => folder._change(device, name, bytes);
  @override
  Future<void> delete(String name) async => folder._change(device, name, null);
}

class SyncStopped implements Exception {}

// Counts the steps of a sync that reach outside the database, and runs `before` ahead of each one. It can throw a
// SyncStopped, as when the app ends there, or run a whole sync of another device.
class SteppedStorage implements SyncStorage {
  SteppedStorage(this.inner, this.before);
  final SyncStorage inner;
  final Future<void> Function(int step) before;
  int steps = 0;

  Future<void> step() => before(++steps);

  @override
  Future<SyncListing> list() async {
    await step();
    return inner.list();
  }

  @override
  Future<Uint8List> read(String name) async {
    await step();
    return inner.read(name);
  }

  // Stops before the write and after it.
  @override
  Future<void> write(String name, Uint8List bytes) async {
    await step();
    await inner.write(name, bytes);
    await step();
  }

  @override
  Future<void> delete(String name) async {
    await step();
    await inner.delete(name);
  }
}

// One device with its own database file. A file that is already there is opened, and upgraded, as the
// device's own database. What the device knows about the sync files is in a file next to it, so a device that is
// opened again goes on with it.
class Device {
  Device(this.name, this.folder, {this.skew = Duration.zero, DateTime Function()? time})
      : time = time ?? DateTime.now {
    db = FinanceDatabase(
      throwawayDatabase(File('${folder.path}/$name.sqlite'), setup: _setClock),
      isMainDatabase: true,
    );
  }
  final String name;
  final Directory folder;
  late final FinanceDatabase db;
  // How far the device's clock is ahead of the time of `time`.
  Duration skew;
  final DateTime Function() time;
  int _runs = 0;

  // The device's clock. The triggers of the row versions go by it too.
  DateTime now() => time().add(skew);

  void _setClock(Database db) => db.createFunction(
        functionName: "unixepoch",
        argumentCount: const AllowedArgumentCount.any(),
        function: (arguments) {
          int now = this.now().millisecondsSinceEpoch;
          return arguments.isEmpty ? now ~/ 1000 : now / 1000;
        },
      );

  File get _stateFile => File('${folder.path}/$name-sync.json');

  SyncState get state {
    if (!_stateFile.existsSync()) _save(SyncState());
    return SyncState.fromJson(json.decode(_stateFile.readAsStringSync()));
  }

  void _save(SyncState state) => _stateFile.writeAsStringSync(json.encode(state.toJson()));

  // What a restored backup does to it.
  void changeState(void Function(SyncState state) change) {
    SyncState state = this.state;
    change(state);
    _save(state);
  }

  // The devices that the sync sheet lists.
  Map<String, SyncedDevice> get devices => {for (SyncedDevice device in state.devices.values) device.name: device};

  // Syncs with `remote`, or with a storage of its own. `wrap` puts something around the storage. `beforeSave` runs
  // before the device stores what it knows about the files, and `beforeSnapshot` before it copies its database.
  Future<SyncResult> sync(
    FakeRemote? remote, {
    SyncStorage? storage,
    SyncStorage Function(SyncStorage storage)? wrap,
    DateTime Function()? clock,
    bool Function()? shouldCancel,
    List<SyncedTable>? tables,
    List<(String, Future<bool> Function(FinanceDatabase db))> repairs = syncRepairs,
    String? removeDevice,
    bool removeUnreadable = false,
    Future<void> Function(String settingsJSON)? takeSettings,
    Future<void> Function(int localDeletions)? beforeApplying,
    Future<void> Function()? beforeSave,
    Future<void> Function()? beforeSnapshot,
    void Function(SyncStep step)? onStep,
  }) async {
    _runs++;
    remote?.devices.add(this);
    // The local database of a sync is always the app's database.
    global.database = db;
    storage ??= FakeStorage(remote!, clockError: -skew.inMilliseconds);
    return DeviceSync(
      wrap?.call(storage) ?? storage,
      state: state,
      saveState: (state) async {
        await beforeSave?.call();
        _save(state);
      },
      deviceName: name,
      deviceKind: SyncDeviceKind.phone,
      sharedFolder: remote?.shared,
      clock: clock ?? now,
      tables: tables,
      repairs: repairs,
      beforeApplying: beforeApplying,
      takeSettings: takeSettings,
      onStep: onStep,
    ).run(
      local: db,
      shouldCancel: shouldCancel,
      removeDevice: removeDevice,
      removeUnreadable: removeUnreadable,
      openShared: (bytes) async {
        File file = File('${folder.path}/$name-shared-${_opened++}.sqlite')..writeAsBytesSync(bytes);
        return FinanceDatabase(throwawayDatabase(file));
      },
      snapshotLocal: (prepare) async {
        await beforeSnapshot?.call();
        File snapshot = File('${folder.path}/$name-snapshot-$_runs.sqlite');
        if (snapshot.existsSync()) snapshot.deleteSync();
        await db.customStatement('VACUUM INTO ?', [snapshot.path]);
        prepareExportSnapshot(
          sqlite3.open(snapshot.path),
          db.localIndexes.map((index) => index.entityName),
          transform: prepare,
        );
        return snapshot.readAsBytesSync();
      },
    );
  }

  static int _opened = 0;

  // Adds the same row on every device: a time that the app fills in by itself could differ by a second.
  Future<void> addTransaction(String pk, DateTime modified, {String? name, String note = ""}) =>
      db
          .into(db.transactions)
          .insert(
            TransactionsCompanion.insert(
              transactionPk: Value(pk),
              name: name ?? pk,
              amount: -1,
              note: note,
              categoryFk: "0",
              dateCreated: Value(modified),
              originalDateDue: Value(modified),
              dateTimeModified: Value(modified),
            ),
            mode: InsertMode.insertOrReplace,
          );

  // Every synced row, without its modification time. The columns are sorted, because an update puts new ones last.
  Future<Map<String, String>> content() async => {
        for (SyncedTable t in syncedTables)
          for (QueryRow r in await db.customSelect('SELECT * FROM ${t.name}').get())
            "${t.name} ${r.data[t.primaryKey]}": (SplayTreeMap.of(r.data)..remove("date_time_modified")).toString(),
      };

  Future<Map<String, String>> transactionNames() async => {
    for (Transaction t in await db.select(db.transactions).get())
      t.transactionPk: t.name,
  };

  Future<void> deleteTransaction(String pk) async {
    global.database = db;
    await db.deleteTransaction(pk);
  }

  // Deletes a transaction by the device's clock.
  Future<void> removeTransaction(String pk) => db.transaction(() async {
        await db.customStatement("DELETE FROM transactions WHERE transaction_pk = ?", [pk]);
        await db.customStatement(
          "INSERT INTO delete_logs (delete_log_pk, entry_pk, type, date_time_modified) VALUES (?, ?, ?, ?)",
          [
            "$name-${_logs++}",
            pk,
            DeleteLogType.Transaction.index,
            now().millisecondsSinceEpoch ~/ 1000,
          ],
        );
      });

  static int _logs = 0;
}

// The devices of a test, with the folder of their databases and the storage that they share.
class SyncTestDevices {
  final Directory folder = Directory.systemTemp.createTempSync('cashcaval-devices');
  final FakeRemote remote = FakeRemote(DateTime.now);
  final List<Device> devices = [];

  static Future<void> setUpAll() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // Deleting a transaction keeps a copy in the app's shared preferences.
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  }

  Device device(String name) {
    Device device = Device(name, folder);
    devices.add(device);
    return device;
  }

  Future<void> close() async {
    for (Device device in devices) {
      await device.db.close();
    }
    // A failed test can leave a database open, and Windows keeps open files.
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      print("Could not remove ${folder.path}: $e");
    }
  }

  // Syncs every device twice, and expects the same data everywhere and nothing more to send.
  Future<void> expectSame(List<Device> devices, {String? reason}) async {
    for (int round = 0; round < 2; round++) {
      for (Device d in devices) {
        await d.sync(remote);
      }
    }
    Map<String, String> first = await devices.first.content();
    for (Device d in devices) {
      expect(await d.content(), first, reason: "${d.name} differs ${reason ?? ""}");
      SyncResult result = await d.sync(remote);
      expect((result.appliedChanges, result.uploaded), (0, false), reason: "${d.name} ${reason ?? ""}");
    }
  }
}

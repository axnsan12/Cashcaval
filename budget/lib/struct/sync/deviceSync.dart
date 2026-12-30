import 'dart:math';
import 'dart:typed_data';

import 'package:budget/database/rowVersions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/database/transferLinks.dart';
import 'package:budget/struct/budgetHistoryStorage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseErrors.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/sharedSync.dart';
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:budget/struct/sync/sharedDatabaseFolder.dart';
import 'package:budget/struct/sync/syncFile.dart';
import 'package:budget/struct/sync/syncState.dart';
import 'package:budget/struct/sync/syncStorage.dart';
import 'package:budget/struct/syncRegistry.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:drift/drift.dart';
import 'package:sqlite3/common.dart' show CommonDatabase;

// Cashcaval's sync (docs/features/storage.md §5.3 to §5.6). Each device writes files with all of its data, and merges
// the newest file of every other device into its database. No two devices write the same file, so there is no lock, and
// a sync that stops anywhere can start again. A device writes a file only when it has changes of its own to send:
// - every change of this device is unsent until a file that holds it is in the storage;
// - what it merged from another device is in that device's file already.
// It also writes one before it deletes a file of another device, or when such a file has gone, because its own data
// may then be the only copy. A device whose file can't be read never keeps the others from syncing.
//
// An error in a merge or in one of the steps after it doesn't keep this device from writing its file. A merge is one
// transaction, and each repair writes in transactions that leave the data valid by themselves, one per account for the
// external accounts. So a step that failed leaves data that every device can work with, and the next sync runs it again.

// How many of its own files a device keeps. A device that has just listed the folder can still read the older one.
const int _keptFiles = 2;

class SyncCancelledException implements Exception {
  @override
  String toString() => "The sync was cancelled";
}

// The device to remove has a file that this version can't open, so its last changes would be lost.
class NewerDeviceException implements Exception {
  @override
  String toString() => "The device has a newer version of Cashcaval";
}

// The device to remove has a file that this device couldn't read, so the changes in it would be lost.
class UnreadableDeviceException implements Exception {
  @override
  String toString() => "The latest file of the device can't be read";
}

class SyncResult {
  const SyncResult({
    required this.appliedChanges,
    required this.uploaded,
    required this.sharedDatabaseBusy,
    required this.settingsPending,
    this.failure,
  });
  // Rows and deletions taken from other devices.
  final int appliedChanges;
  // Whether this device wrote a file.
  final bool uploaded;
  // Whether the shared database of the versions before is still to be merged, because one of them was syncing.
  final bool sharedDatabaseBusy;
  // Whether other devices exist whose settings this sync couldn't read. `takeSettings` then waits for a later sync.
  final bool settingsPending;
  // The first step that failed, when one did.
  final SyncFailure? failure;
}

// The repairs that run after the merges, by the name that a SyncFailure gives them. Another device may have changed one item
// of a composite alone, deleted a purchase that this device linked a refund to, linked one side of a transfer that this
// device linked to another row, imported rows of purchases that this device's sources saw too, or deleted a budget whose
// past periods this device changed. The repairs restore the rules and merge the external transactions. Their changes go
// up with the rest.
const List<(String, Future<bool> Function(FinanceDatabase db))> syncRepairs = [
  ("receipts", repairComposites),
  ("transfers", repairTransferLinks),
  ("links", repairLinks),
  ("currencies", repairTransactionCurrencies),
  ("external accounts", repairExternalAccounts),
  ("budgets", repairBudgetSpans),
];

// What a sync is doing: it downloads a file of another device, writes its data into the database, or uploads a file of its
// own.
enum SyncStep { downloading, saving, uploading }

class DeviceSync {
  DeviceSync(
    this.storage, {
    required this.state,
    required this.saveState,
    required this.deviceName,
    required this.deviceKind,
    this.sharedFolder,
    this.tables,
    this.repairs = syncRepairs,
    this.beforeApplying,
    this.takeSettings,
    this.onStep,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  final SyncStorage storage;
  final SyncState state;
  final Future<void> Function(SyncState state) saveState;
  final String deviceName;
  final SyncDeviceKind deviceKind;
  // The folder that versions up to 7.2.0 use, on a storage that has one.
  final SyncRemote? sharedFolder;
  // The synced tables; syncedTables unless a test adds its own.
  final List<SyncedTable>? tables;
  final List<(String, Future<bool> Function(FinanceDatabase db))> repairs;
  // Runs before a merge writes anything, with the number of local rows its deletions remove.
  final Future<void> Function(int localDeletions)? beforeApplying;
  // Takes over the settings in the newest file, for a device on its first sync. It runs before this device writes a file
  // of its own, whose settings another new device could take. With it, the sync reads the newest file of every device
  // again.
  final Future<void> Function(String settingsJSON)? takeSettings;
  // Runs at the start of each step. With several devices, downloading and saving take turns.
  final void Function(SyncStep step)? onStep;
  final DateTime Function() clock;

  // Runs one sync. `openShared` opens the database of another device. `snapshotLocal` returns a copy of this device's
  // database, which it lets `prepare` change first. `removeDevice` is the key of a device whose files go away once this
  // device has written everything that it merged from them. Throws a SyncCancelledException when `shouldCancel` returns
  // true before a merge or before the upload, a NewerDeviceException for a device that can't be removed, and an
  // UnreadableDeviceException for one that goes only with `removeUnreadable`. An error of the storage comes out once this
  // device has sent its changes, or when it can't. An error in the work on the data is in the result, unless this
  // device's own database can't be read.
  Future<SyncResult> run({
    required FinanceDatabase local,
    required Future<FinanceDatabase> Function(Uint8List bytes) openShared,
    required Future<Uint8List> Function(void Function(CommonDatabase snapshot) prepare) snapshotLocal,
    bool Function()? shouldCancel,
    String? removeDevice,
    bool removeUnreadable = false,
  }) =>
      _Run(this, local, openShared, snapshotLocal, shouldCancel, removeDevice, removeUnreadable).run();
}

class _Run {
  _Run(
    this.sync,
    this.local,
    this.openShared,
    this.snapshotLocal,
    this.shouldCancel,
    this.removeDevice,
    this.removeUnreadable,
  );

  final DeviceSync sync;
  final FinanceDatabase local;
  final Future<FinanceDatabase> Function(Uint8List bytes) openShared;
  final Future<Uint8List> Function(void Function(CommonDatabase snapshot) prepare) snapshotLocal;
  final bool Function()? shouldCancel;
  final String? removeDevice;
  final bool removeUnreadable;

  SyncStorage get storage => sync.storage;
  SyncState get state => sync.state;

  // The files in the storage by device, each device's newest first.
  final Map<String, List<SyncFileName>> _files = {};
  int? _clockError;
  int _appliedChanges = 0;
  // The first error of the storage while it read a file.
  Object? _readError;
  SyncFailure? _failure;
  // The devices whose newest file this sync couldn't read or merge as a whole.
  final Set<String> _unfinished = {};
  // Whether a file went away after the listing, because its device had written a newer one.
  bool _missedFile = false;
  String? _settingsJSON;
  DateTime? _settingsFrom;

  Future<void> _save() => sync.saveState(state);

  SyncStep? _lastStep;

  void _step(SyncStep step) {
    if (step == _lastStep) return;
    _lastStep = step;
    sync.onStep?.call(step);
  }

  void _checkCancelled() {
    if (shouldCancel?.call() == true) throw SyncCancelledException();
  }

  void _failed(String step, Object error, StackTrace stackTrace) {
    print("Error in a sync, $step: " + errorForLog(error));
    print(stackTrace);
    _failure ??= SyncFailure.of(step, error);
  }

  // Runs a step that this device can send its changes without. Returns whether it came to its end.
  Future<bool> _try(String step, Future<Object?> Function() work) async {
    try {
      await work();
      return true;
    } catch (e, stackTrace) {
      if (e is SyncCancelledException || isUnreadableDatabase(e)) rethrow;
      _failed(step, e, stackTrace);
      return false;
    }
  }

  Future<SyncResult> run() async {
    SyncListing listing = await storage.list();
    _checkCancelled();
    for (StoredFile file in listing.files) {
      SyncFileName? name = SyncFileName.tryParse(file.name);
      if (name != null) _files.putIfAbsent(name.device, () => []).add(name);
    }
    for (List<SyncFileName> files in _files.values) {
      files.sort((a, b) => b.compareTo(a));
    }
    if (_filesOf(state.device).any(_isForeign)) {
      state.startNewDevice(sameData: true);
      await _save();
    }

    _clockError = listing.clockError;
    if (_clockError != null) await correctRowVersions(local, _clockError!);

    SharedDatabaseFolder? shared;
    bool busy = false;
    if (sync.sharedFolder != null && SharedDatabaseFolder.databasesIn(listing.sharedFolder).isNotEmpty) {
      shared = SharedDatabaseFolder(
        sync.sharedFolder!,
        sessionId: state.device,
        clock: () => sync.clock().add(Duration(milliseconds: _clockError ?? 0)),
      );
      try {
        busy = !await shared.lock();
      } catch (e) {
        print("Error locking the shared database: " + errorForLog(e));
        _readError ??= e;
        await shared.unlock();
        busy = true;
      }
      if (busy) shared = null;
    }
    try {
      List<RemoteFile>? mergedShared = shared == null ? null : await _mergeSharedDatabases(shared);
      Set<String> others = {..._files.keys, ...state.merged.keys}..remove(state.device);
      for (String device in others) {
        await _mergeDevice(device);
      }
      // Nothing more comes from the server. This device still sends its own changes.
      if (_readError != null) _step(SyncStep.uploading);
      if (removeDevice != null) {
        if (_readError != null) throw _readError!;
        SyncedDevice? device = state.devices[removeDevice];
        if (_isNewer(device)) throw NewerDeviceException();
        bool unread = device?.unreadable == true || _unfinished.contains(removeDevice);
        if (unread && !removeUnreadable) throw UnreadableDeviceException();
      }
      // A device whose file was read and has no settings has none to offer.
      bool isUnread = busy || shared != null && mergedShared == null || _missedFile || _unfinished.isNotEmpty;
      bool settingsLeft = _settingsJSON == null && isUnread;
      if (sync.takeSettings != null && _settingsJSON != null) {
        settingsLeft = !await _try("settings", () => sync.takeSettings!(_settingsJSON!));
      }
      // Another new device could take the settings of this one otherwise, which are the defaults until it has taken them over.
      bool withoutSettings = sync.takeSettings != null && settingsLeft;
      for (var (String name, Future<bool> Function(FinanceDatabase db) repair) in sync.repairs) {
        await _try(name, () => repair(local));
      }

      Set<String> goneDevices = {
        for (String device in {...state.merged.keys, ...state.devices.keys, ...state.formerDevices})
          if (device != state.device && !_files.containsKey(device)) device,
      };
      List<String> ownFiles = [for (SyncFileName file in _filesOf(state.device)) file.toString()];
      bool publish = state.written.isEmpty ||
          !state.delivered ||
          !ownFiles.contains(state.written.last) ||
          goneDevices.any(state.merged.containsKey) ||
          state.formerMerged ||
          removeDevice != null ||
          mergedShared != null ||
          state.settingsLeftOut && !withoutSettings ||
          await hasUnsentVersions(local);
      if (publish) {
        _checkCancelled();
        await _publish(withoutSettings: withoutSettings);
      }
      goneDevices.forEach(_forget);
      for (String device in {...state.formerDevices}) {
        SyncedDevice? known = state.devices[device];
        if (_isNewer(known) || known?.unreadable == true || _unfinished.contains(device)) continue;
        try {
          await _deleteFiles(device);
        } catch (e) {
          // They do no harm. The next sync tries again.
          print("Error deleting the files under the former key $device: " + errorForLog(e));
        }
      }
      if (removeDevice != null) await _deleteFiles(removeDevice!);
      state.failure = _failure;
      await _save();
      if (mergedShared != null) await shared!.leaveMarker(mergedShared);
      // This device's changes are sent. The user still has to learn about the error, such as an expired sign-in.
      if (_readError != null) throw _readError!;
      return SyncResult(
        appliedChanges: _appliedChanges,
        uploaded: publish,
        sharedDatabaseBusy: busy,
        settingsPending: settingsLeft,
        failure: _failure,
      );
    } finally {
      await shared?.unlock();
    }
  }

  List<SyncFileName> _filesOf(String? device) => _files[device] ?? const [];

  // Whether another device wrote a file under this one's key. Files from before the ones that `written` names don't
  // count, because they are this device's own when it couldn't delete them.
  bool _isForeign(SyncFileName file) =>
      !state.written.contains(file.toString()) &&
      file.number >= (state.written.isEmpty ? 0 : SyncFileName.tryParse(state.written.first)!.number);

  static bool _isNewer(SyncedDevice? device) => device != null && device.schemaVersion > schemaVersionGlobal;

  // How often a merge starts again because rows changed on this device while it ran.
  static const int _mergeTries = 5;

  // Merges the database of another device. Returns false when rows kept changing on this device meanwhile, so that some
  // of them are still to be compared.
  Future<bool> _merge(Uint8List database, {DateTime? writtenAt}) async {
    _checkCancelled();
    _step(SyncStep.saving);
    FinanceDatabase other = await openShared(database);
    try {
      int skippedRows = 1;
      for (int i = 0; i < _mergeTries && skippedRows > 0; i++) {
        MergeResult merge = await mergeSharedDatabase(
          local,
          other,
          tables: sync.tables,
          beforeApplying: sync.beforeApplying,
          remoteVersion: databaseFileVersion(database),
        );
        _appliedChanges += merge.appliedChanges;
        skippedRows = merge.skippedRows;
      }
      await copyMissingExchangeRates(local, other);
      AppSetting? settings = await (other.select(other.appSettings)..limit(1)).getSingleOrNull();
      writtenAt ??= settings?.dateUpdated;
      if (settings != null && (_settingsFrom == null || writtenAt!.isAfter(_settingsFrom!))) {
        _settingsJSON = settings.settingsJSON;
        _settingsFrom = writtenAt;
      }
      return skippedRows == 0;
    } finally {
      await other.close();
    }
  }

  // Merges the shared database of the versions before, under their lock. Returns the merged files, or null when one of
  // them can't be downloaded, read or merged as a whole. It then stays for a later sync.
  Future<List<RemoteFile>?> _mergeSharedDatabases(SharedDatabaseFolder shared) async {
    List<(RemoteFile, Uint8List)> databases = [];
    try {
      for (RemoteFile file in SharedDatabaseFolder.databasesIn(await shared.remote.listFiles())) {
        _step(SyncStep.downloading);
        databases.add((file, await shared.remote.download(file.id)));
      }
    } catch (e) {
      print("Error downloading the shared database: " + errorForLog(e));
      _readError ??= e;
      return null;
    }
    for (var (_, Uint8List database) in databases) {
      String? problem = databaseFileProblem(database);
      if (problem != null) {
        print("Error reading the shared database: " + problem);
        return null;
      }
      try {
        if (!await _merge(database)) return null;
      } on SyncCancelledException {
        rethrow;
      } catch (e, stackTrace) {
        _failed("shared database", e, stackTrace);
        return null;
      }
    }
    return [for (var (RemoteFile file, _) in databases) file];
  }

  // Merges the newest file of a device, unless this device has merged it already. When it can't be read, the one before
  // it is next. Two files of the same number come from two phones that used the same key, and both are merged, as are all
  // files of a key that this installation had before. When none of the merged files is there any more, the numbers may
  // have started again from an older copy of the device's data, so the newest file counts whatever its number is.
  Future<void> _mergeDevice(String device) async {
    bool former = state.formerDevices.contains(device);
    Set<String> known = sync.takeSettings != null ? {} : {...?state.merged[device]};
    int newestMerged = 0;
    for (SyncFileName file in _filesOf(device)) {
      if (known.contains(file.toString())) newestMerged = max(newestMerged, file.number);
    }
    // A file holds everything of the ones before it, so an older one that can't be read is no loss.
    void unfinished(SyncFileName file) {
      if (file.number >= newestMerged) _unfinished.add(device);
    }

    for (SyncFileName file in _filesOf(device)) {
      if (!former && file.number < newestMerged) break;
      String name = file.toString();
      if (known.contains(name)) continue;
      SyncedDevice? seen = state.devices[device];
      if (seen?.file == name && _isNewer(seen)) {
        unfinished(file);
        continue;
      }

      Uint8List bytes;
      try {
        _step(SyncStep.downloading);
        bytes = await storage.read(name);
      } on MissingSyncFile {
        _missedFile = true;
        continue;
      } catch (e) {
        print("Error downloading the sync file $name: " + errorForLog(e));
        _readError ??= e;
        unfinished(file);
        return;
      }
      bool newest = file == _filesOf(device).first;
      void show(SyncFileWriter? writer, int schemaVersion, {bool unreadable = false}) {
        if (!newest) return;
        state.devices[device] = SyncedDevice(
          name: writer?.name ?? seen?.name ?? "",
          kind: writer?.kind ?? seen?.kind ?? SyncDeviceKind.phone,
          writtenAt: writer?.writtenAt ?? seen?.writtenAt ?? DateTime.fromMillisecondsSinceEpoch(0),
          file: name,
          size: bytes.length,
          schemaVersion: schemaVersion,
          unreadable: unreadable,
        );
      }

      var content = await unpackSyncFile(file, bytes);
      if (content == null) {
        print("Skipped the sync file $name, which isn't complete");
        show(null, 0, unreadable: true);
        unfinished(file);
        continue;
      }
      var (Uint8List database, SyncFileWriter writer) = content;
      int schemaVersion = database.length < 100 ? 0 : databaseFileVersion(database);
      if (databaseFileProblem(database) != null) {
        show(writer, schemaVersion, unreadable: schemaVersion <= schemaVersionGlobal);
        unfinished(file);
        continue;
      }
      try {
        if (!await _merge(database, writtenAt: writer.writtenAt)) {
          unfinished(file);
          return;
        }
      } on SyncCancelledException {
        rethrow;
      } catch (e, stackTrace) {
        show(writer, schemaVersion, unreadable: true);
        unfinished(file);
        // A damaged file is the other device's problem, and the sync sheet names that device.
        if (isUnreadableDatabase(e)) {
          print("Error reading the sync file $name: " + errorForLog(e));
        } else {
          _failed("merge", e, stackTrace);
        }
        continue;
      }
      show(writer, schemaVersion);
      state.merged[device] = [
        for (String merged in state.merged[device] ?? const [])
          if (former || SyncFileName.tryParse(merged)?.number == file.number) merged,
        name,
      ];
      newestMerged = max(newestMerged, file.number);
      if (former) state.formerMerged = true;
      await _save();
    }
  }

  // Writes a file with all the data of this device, and deletes the ones before the last two.
  Future<void> _publish({required bool withoutSettings}) async {
    _step(SyncStep.uploading);
    late List<SentVersion> sent;
    Uint8List database = await snapshotLocal((snapshot) {
      sent = takeUnsentVersions(snapshot, _clockError ?? 0);
      if (withoutSettings) snapshot.execute("DELETE FROM app_settings");
    });
    await storeSentVersions(local, sent);
    DateTime writtenAt = sync.clock().add(Duration(milliseconds: _clockError ?? 0));
    int number = max(state.number, _filesOf(state.device).firstOrNull?.number ?? 0) + 1;
    var (SyncFileName file, Uint8List bytes) = await packSyncFile(
      database,
      device: state.device,
      number: number,
      writer: SyncFileWriter(name: sync.deviceName, kind: sync.deviceKind, writtenAt: writtenAt),
    );
    String name = file.toString();
    state.number = number;
    state.addWritten(name);
    state.delivered = false;
    await _save();
    await storage.write(name, bytes);
    state.delivered = true;
    state.formerMerged = false;
    state.settingsLeftOut = withoutSettings;
    await markVersionsSent(local, sent);
    state.devices[state.device] = SyncedDevice(
      name: sync.deviceName,
      kind: sync.deviceKind,
      writtenAt: writtenAt,
      file: name,
      size: bytes.length,
      schemaVersion: schemaVersionGlobal,
    );
    // An older file that stays because of an error does no harm. The next upload tries again.
    for (SyncFileName old in _filesOf(state.device).skip(_keptFiles - 1)) {
      try {
        await storage.delete(old.toString());
      } catch (e) {
        print("Error deleting the sync file $old: " + errorForLog(e));
      }
    }
  }

  // Deletes the files of a device whose data this device's own file holds.
  Future<void> _deleteFiles(String device) async {
    for (SyncFileName file in _filesOf(device)) {
      await storage.delete(file.toString());
    }
    _forget(device);
  }

  void _forget(String device) {
    state.merged.remove(device);
    state.devices.remove(device);
    state.formerDevices.remove(device);
  }

}

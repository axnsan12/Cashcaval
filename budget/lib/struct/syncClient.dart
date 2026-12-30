import 'dart:async';
import 'dart:convert';
import 'package:async/async.dart';
import 'package:budget/database/rowVersions.dart' show hasUnsentVersions;
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/enableBanking/ebRuntime.dart' show isFetchingBanks;
import 'package:budget/struct/external/matchRunner.dart' show matchScheduler;
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/googleAuthClient.dart';
import 'package:budget/struct/localBackups.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/storage/storageErrorText.dart';
import 'package:budget/struct/sync/deviceSync.dart';
import 'package:budget/struct/sync/driveSyncStorage.dart';
import 'package:budget/struct/sync/folderSyncStorage.dart';
import 'package:budget/struct/sync/sharedDatabaseFolder.dart';
import 'package:budget/struct/sync/syncDeviceName.dart';
import 'package:budget/struct/sync/syncFile.dart';
import 'package:budget/struct/sync/syncLock.dart';
import 'package:budget/struct/sync/syncState.dart';
import 'package:budget/struct/sync/syncStorage.dart';
import 'package:budget/struct/sync/syncTriggers.dart' show retrySyncAfter, scheduleBackgroundSync;
import 'package:budget/struct/tidyLabels.dart'
    show OldNotesUnreadException, labelsFromNotesPending, tidyLabelsIfPending;
import 'package:budget/pages/storage/firstSyncPopup.dart';
import 'package:budget/pages/storage/storageFlow.dart' show allowLocalNetwork, reconnectStorage;
import 'package:budget/pages/storage/syncFailurePopup.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/syncSheet.dart';
import 'package:budget/widgets/util/debouncer.dart';
import 'package:budget/widgets/walletEntry.dart';
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;
import 'package:sqlite3/common.dart' show CommonDatabase;
import 'dart:io';

// Files in the appDataFolder that are not backups: those of the devices, those of the shared database of the versions
// up to 7.2.0, and the per-device files of Cashew 5.x (`sync-<clientID>.sqlite`), which nothing reads.
bool isSyncBackupFile(String? backupFileName) {
  if (backupFileName == null) return false;
  return SyncFileName.tryParse(backupFileName) != null ||
      backupFileName.startsWith("sync-") ||
      backupFileName == sharedDatabaseName ||
      backupFileName.startsWith(sharedDatabasePendingPrefix) ||
      backupFileName.startsWith(sharedDatabaseLockPrefix);
}

String getCurrentDeviceName() {
  return (clientID).split("-")[0];
}

// Whether a sync can start without a sign-in to Google first.
bool get isStorageReady => storageConnection != null && (!isGoogleDriveStorage || googleUser != null);

// Whether the storage refused the user since the last sync that the app or the user started. Until the next one, no
// change starts a sync, because some servers lock out a user after several wrong passwords.
bool get storageSignInFailed => isGoogleDriveStorage ? errorSigningInDuringCloud : storageRefused;

Debouncer syncAfterChangeDebounce = Debouncer(milliseconds: 5000);

// Whether a change starts a sync. None does before the user has answered confirmSyncAfterRestore.
bool get _syncsEveryChange =>
    storageConnection != null &&
    !appDataClosed &&
    appStateSettings["backupSync"] != false &&
    appStateSettings["syncEveryChange"] != false &&
    !storageSignInFailed &&
    !_failedLately &&
    sharedPreferences.getBool(askBeforeSyncPreference) != true;

// Whether something was written while the sync that runs now was at work.
bool _changedDuringSync = false;

// Why the last sync failed, as the user has read it in the popup. A sync that the app starts by itself doesn't open the
// popup for the same reason again until one comes through. Not set while the storage can't be reached.
String? _toldError;

// When a sync last failed for another reason than a missing connection or sign-in, such as a full storage. Each try sends
// the whole file, so a change starts the next one only after `retrySyncAfter`, or once a sync has come through.
@visibleForTesting
DateTime? storageFailedAt;

bool get _failedLately {
  DateTime? failed = storageFailedAt;
  if (failed == null) return false;
  Duration since = DateTime.now().difference(failed);
  return !since.isNegative && since < retrySyncAfter;
}

// Whether work goes on that can write more in a while: the matching after an import, an update of the banks one after
// the other, the upload of several files, or what the app does at its start.
bool get _writesMoreSoon =>
    runningCloudFunctions || matchScheduler?.isBusy == true || isFetchingBanks || fileUploads.isRunning;

// Runs out two minutes after the first change that waits for its sync. Later changes don't start it again.
Timer? _longestWait;

// Syncs 5 seconds after the last change, when the user turned on syncing every change. Each change starts these seconds
// again, so many writes in a row, such as those of an import, make one sync. A change made while a sync runs gets one of
// its own after it, unless that sync failed. What a sync merges is no change of this device and starts none.
void syncAfterChange() {
  if (!_syncsEveryChange) return;
  if (!canSyncData) {
    _changedDuringSync = true;
    return;
  }
  if (_longestWait?.isActive != true) _longestWait = Timer(const Duration(minutes: 2), _syncChanges);
  syncAfterChangeDebounce.run(() => _writesMoreSoon ? syncAfterChange() : _syncChanges());
}

Future<void> _syncChanges() async {
  _longestWait?.cancel();
  // Another sync has started meanwhile. It asks for one after it if this change came too late for it.
  if (!canSyncData) return syncAfterChange();
  BuildContext? context = navigatorKey.currentContext;
  if (context == null || !_syncsEveryChange || !await _hasChangesToSync()) return;
  loadingIndeterminateKey.currentState?.setVisibility(true, opacity: 0.4);
  try {
    await syncData(liveContext(context), quiet: true);
  } catch (e) {
    print("Error syncing after a change: " + errorForLog(e));
  } finally {
    loadingIndeterminateKey.currentState?.setVisibility(false);
  }
}

Future<bool> _hasChangesToSync() async {
  try {
    return await hasUnsentVersions(database, derivedToo: false);
  } catch (e) {
    print("Error looking for changes to sync: " + errorForLog(e));
    return false;
  }
}

class SyncLog {
  SyncLog({
    this.deleteLogType,
    this.updateLogType,
    required this.transactionDateTime,
    required this.pk,
    this.itemToUpdate,
    this.tagPks,
    this.personPks,
    this.dismissedHashtags,
  });

  DeleteLogType? deleteLogType;
  UpdateLogType? updateLogType;
  DateTime? transactionDateTime;
  String pk;
  dynamic itemToUpdate;
  // For transaction updates: the other device's tags of the transaction.
  List<String>? tagPks;
  // For transaction updates: the other device's people and dismissed hashtags of the transaction.
  List<String>? personPks;
  List<DismissedHashtag>? dismissedHashtags;

  @override
  String toString() {
    return "SyncLog(deleteLogType: $deleteLogType, updateLogType: $updateLogType, transactionDateTime: $transactionDateTime, pk: $pk, itemToUpdate: $itemToUpdate)";
  }
}

// Only allow one sync at a time
bool canSyncData = true;

bool requestSyncDataCancel = false;

CancelableCompleter<bool> syncDataCompleter = CancelableCompleter(onCancel: () {
  requestSyncDataCancel = true;
});

Future<dynamic> cancelAndPreventSyncOperation() async {
  requestSyncDataCancel = true;
  return await syncDataCompleter.operation.cancel();
}

Future<bool> runForceSignIn(BuildContext context) async {
  if (appStateSettings["forceAutoLogin"] == false) return false;
  if (!isGoogleDriveStorage) return false;
  return await signInGoogle(
    waitForCompletion: false,
    silentSignIn: true,
    context: context,
  );
}

// SharedPreferences key of the SyncState, outside the settings, which a restore replaces.
const String syncStatePreference = "syncState";

// SharedPreferences key of the time of the last sync, in milliseconds.
const String storageSyncedAtPreference = "storageSyncedAt";
// SharedPreferences key of whether this device has changes to send. StorageSync.kt reads it, because nothing but the app's
// own SQLite may open the database file.
const String storageUnsentPreference = "storageUnsentChanges";

// Whether changes to send have been noted.
bool hasNotedChanges() => sharedPreferences.getBool(storageUnsentPreference) == true;

// Notes whether there are changes to send, after anything that may have made or sent some. The first one schedules the
// background job.
Future<void> noteUnsentChanges(FinanceDatabase db) async {
  if (kIsWeb) return;
  bool unsent = await hasUnsentVersions(db);
  if (sharedPreferences.getBool(storageUnsentPreference) == unsent) return;
  // At once, because Android may be about to end the app.
  await Future.wait([
    sharedPreferences.setBool(storageUnsentPreference, unsent),
    if (unsent) scheduleBackgroundSync(restart: true),
  ]);
}

// SharedPreferences key of the time of the last backup that a background job made, in milliseconds. The job doesn't write
// the settings, because the app may have started meanwhile and changed them.
const String storageBackedUpAtPreference = "storageBackedUpAt";

// What this device knows about the sync files. The sync sheet listens to it.
final ValueNotifier<SyncState?> syncStateNotifier = ValueNotifier(null);

// Reads the state, or makes one with a new key for this installation.
SyncState loadSyncState() {
  SyncState? state;
  String? stored = sharedPreferences.getString(syncStatePreference);
  if (stored != null) {
    try {
      state = SyncState.fromJson(json.decode(stored));
    } catch (e) {
      print("Error reading the state of the sync: " + errorForLog(e));
    }
  }
  return syncStateNotifier.value = state ?? SyncState();
}

// Stores the state of a sync. Does nothing once other data takes the place of the database: a sync that still runs then
// knows only the old data, and its state would keep the next one from merging anything into the new data.
Future<void> saveSyncState(SyncState state) async {
  if (!appDataClosed) await _storeSyncState(state);
}

Future<void> _storeSyncState(SyncState state) async {
  await sharedPreferences.setString(syncStatePreference, json.encode(state.toJson()));
  // A copy, so that the listeners see a change.
  syncStateNotifier.value = SyncState.fromJson(state.toJson());
}

// Gives this installation a new key, because other data takes the place of the database. The next sync then merges
// everything again, its own last file included. Runs after closeAppData, so that no sync stores its state later.
Future<void> resetSyncStateForNewData() async {
  if (sharedPreferences.getString(syncStatePreference) == null) return;
  await _storeSyncState(loadSyncState()..startNewDevice(sameData: false));
}

// Forgets the devices and the time of the last sync, for a user who changes the storage. The next sync finds none of the
// files that this device knows, and so writes one with all of its data.
Future<void> forgetSyncedDevices() async {
  _toldError = storageFailedAt = null;
  if (sharedPreferences.getString(syncStatePreference) != null) {
    await _storeSyncState(
      loadSyncState()
        ..devices.clear()
        ..merged.clear()
        ..failure = null,
    );
  }
  await sharedPreferences.remove(storageSyncedAtPreference);
  await sharedPreferences.remove(storageBackedUpAtPreference);
  await updateSettings("lastSynced", null, pagesNeedingRefresh: [], updateGlobalState: false);
}

// Runs a sync. With `removeDevice`, also removes that device's files. A `quiet` sync says nothing when the storage can't be
// reached, such as a server in the home network on the way to work. The app starts it by itself, unless `byUser` is set.
Future<bool> syncData(BuildContext context,
    {String? removeDevice, bool removeUnreadable = false, bool quiet = false, bool? byUser}) async {
  // Create a new instance of the completer
  if (syncDataCompleter.isCompleted) {
    syncDataCompleter = CancelableCompleter(onCancel: () {
      requestSyncDataCancel = true;
    });
  }

  syncDataCompleter.complete(Future.value(_syncData(context, removeDevice, removeUnreadable, quiet, byUser ?? !quiet)));
  return syncDataCompleter.operation.value;
}

// Completes when the sync that runs now ends. Null when none runs.
Completer<void>? _runningSync;

// Stops the sync that runs now, before the user changes the storage.
Future<void> stopRunningSync() async {
  if (_runningSync == null) return;
  requestSyncDataCancel = true;
  await _runningSync?.future;
}

// Forgets the sync that runs now. A widget test that fails in the middle of one leaves it hanging, because its clock
// stops, and every later sync and change of the storage would wait for it.
@visibleForTesting
void resetSync() {
  canSyncData = true;
  requestSyncDataCancel = false;
  _runningSync = null;
  _toldError = storageFailedAt = null;
  _longestWait?.cancel();
  // ignore: invalid_use_of_visible_for_testing_member
  syncLock.reset();
}

// Removes the files of another device, once a sync has written all of its data into this device's file. Waits for a sync
// that runs already. `evenUnreadable` also removes a device whose latest file this one can't read. Returns false when
// the device is still there. The user has seen the reason then.
Future<bool> removeSyncDevice(BuildContext context, String device, {bool evenUnreadable = false}) async {
  if (!await confirmSyncAfterRestore(context)) return false;
  await _runningSync?.future;
  Future<bool> remove() async =>
      context.mounted && await syncData(context, removeDevice: device, removeUnreadable: evenUnreadable);
  try {
    return await remove();
  } catch (e) {
    print("Error removing a device: " + errorForLog(e));
    // Expired credentials. Google gives new ones once per launch without asking the user.
    if (await renewGoogleCredentialsOncePerLaunch()) {
      try {
        return await remove();
      } catch (e) {
        print("Error removing a device: " + errorForLog(e));
      }
    }
    openSnackbar(SnackbarMessage(
      title: "syncing-failed".tr(),
      description: "sign-in-again".tr(),
      icon: appStateSettings["outlinedIcons"] ? Icons.sync_problem_outlined : Icons.sync_problem_rounded,
    ));
    return false;
  }
}

// Asks before the first sync after a restored backup that has sync turned on, because that sync merges
// the backup into the data in the storage. Returns whether to sync now. `atStart` waits for the other
// dialogs of a start to close. A question that the user closes without an answer, or that the end of
// the app cuts off, comes again before the next sync.
Future<bool> confirmSyncAfterRestore(BuildContext context,
    {bool atStart = false}) async {
  if (sharedPreferences.getBool(askBeforeSyncPreference) != true) return true;
  if (appStateSettings["backupSync"] != true ||
      storageConnection == null) return true;
  if (atStart) {
    // Nothing loads while the question waits.
    loadingIndeterminateKey.currentState?.setVisibility(false);
    if (!await untilInFront(context)) return false;
  }
  dynamic choice = await openPopup(
    context,
    title: "sync-restored-backup".tr(),
    description: "sync-restored-backup-description".tr(args: [storageConnection!.label]),
    icon: appStateSettings["outlinedIcons"]
        ? Icons.cloud_sync_outlined
        : Icons.cloud_sync_rounded,
    onSubmit: () => popRoute(context, "sync"),
    onSubmitLabel: "sync-now".tr(),
    onCancel: () => popRoute(context, "off"),
    onCancelLabel: "turn-off-sync".tr(),
    onExtra: () => popRoute(context, "manage"),
    onExtraLabel: "sync-settings".tr(),
  );
  if (choice == null) return false;
  await sharedPreferences.remove(askBeforeSyncPreference);
  if (choice == "off") {
    await updateSettings("backupSync", false, updateGlobalState: false);
  } else if (choice == "manage") {
    openSyncSheet(liveContext(context));
  }
  return choice == "sync";
}

// Opens the downloaded database of another device. Each one replaces the previous download, with the journal that an app
// which ended while it was open left behind. SQLite would replay that journal into the new file.
Future<FinanceDatabase> openSharedSyncDatabase(Uint8List bytes) async {
  if (kIsWeb) return await constructDb('syncdb', initialDataWeb: bytes);
  final dbFolder = await getApplicationDocumentsDirectory();
  for (String suffix in ['-journal', '-wal', '-shm']) {
    File journal = File(p.join(dbFolder.path, 'syncdb.sqlite' + suffix));
    if (await journal.exists()) await journal.delete();
  }
  await File(p.join(dbFolder.path, 'syncdb.sqlite'))
      .writeAsBytes(bytes, flush: true);
  return await constructDb('syncdb');
}

// Returns a copy of the database for this device's sync file, with the settings stored in it.
Future<Uint8List> snapshotForSync(void Function(CommonDatabase snapshot) prepare) async {
  await backupSettings();
  return readDatabaseSnapshot(transform: prepare);
}

// Merges the files of the other devices into the database, and writes one with this device's changes. See
// sync/deviceSync.dart. The caller holds the syncLock. Uses nothing of the UI, so that a sync also runs while the app is
// closed.
Future<SyncResult> syncWithStorage(
  SyncStorage storage, {
  SyncRemote? sharedFolder,
  required bool Function() shouldCancel,
  String? removeDevice,
  bool removeUnreadable = false,
  void Function(SyncStep step)? onStep,
}) async {
  // The other devices take the data of this version for tidied, and drop a tag whose word isn't in the note. An error at
  // the start can have left the pass over the old notes undone.
  await tidyLabelsIfPending(database);
  if (labelsFromNotesPending) throw OldNotesUnreadException();
  var (String deviceName, SyncDeviceKind deviceKind) = await describeDevice();
  SyncResult result = await DeviceSync(
    storage,
    sharedFolder: sharedFolder,
    state: loadSyncState(),
    saveState: saveSyncState,
    deviceName: deviceName,
    deviceKind: deviceKind,
    beforeApplying: (int localDeletions) async {
      if (localDeletions >= safetySnapshotDeleteThreshold) {
        await createSafetySnapshot(SafetySnapshotReason.sync);
      }
    },
    takeSettings: appStateSettings["shouldSyncSettings"] == true
        ? restoreSyncedSettings
        : null,
    onStep: onStep,
  ).run(
    local: database,
    openShared: openSharedSyncDatabase,
    snapshotLocal: snapshotForSync,
    shouldCancel: shouldCancel,
    removeDevice: removeDevice,
    removeUnreadable: removeUnreadable,
  );
  await sharedPreferences.setInt(
      storageSyncedAtPreference, DateTime.now().millisecondsSinceEpoch);
  await noteUnsentChanges(database);
  return result;
}

// Takes over what a background sync has done since this isolate last read the SharedPreferences, which each isolate keeps
// a copy of. The caller holds the syncLock.
Future<void> _readBackgroundSync() async {
  if (kIsWeb) return;
  // A job that the start of the app stopped may have merged a file without ending its sync.
  Object? stored() =>
      (sharedPreferences.getInt(storageSyncedAtPreference), sharedPreferences.getString(syncStatePreference));
  Object? before = stored();
  await sharedPreferences.reload();
  if (stored() == before) return;
  // drift doesn't see the writes of another isolate, so the open pages would show the data from before.
  database.markTablesUpdated(database.allTables);
}

// Whether the storage can't be reached, rather than having refused something.
bool isConnectionProblem(Object error) =>
    error is StorageException
        ? error.problem.isConnection
        : error is http.ClientException || error is SocketException || error is TimeoutException;

// SharedPreferences key of when the storage last refused a sync or a file, in milliseconds. StorageSync.kt reads it.
const String storageRefusedAtPreference = "storageRefusedAt";

// Notes a failed sync or upload for the background job. After a refusal, such as from a full server, the job waits for 12
// hours or until the user opens the app. It would send the same again every few hours otherwise, and a refused password
// can lock the user out. A storage that can't be reached costs little, so the job goes on asking for it.
Future<void> noteRefusal(Object error) async {
  if (kIsWeb || appDataClosed) return;
  if (isGoogleBusy(error)) return;
  bool needsUser = error is StorageException && error.problem == StorageProblem.needsUser;
  if (isConnectionProblem(error) && !needsUser) return;
  await sharedPreferences.setInt(storageRefusedAtPreference, DateTime.now().millisecondsSinceEpoch);
}

// Lets the background job try again, because the user is there or has changed the connection.
Future<void> forgetRefusal() async {
  if (sharedPreferences.containsKey(storageRefusedAtPreference)) {
    await sharedPreferences.remove(storageRefusedAtPreference);
  }
}

// Whether no sync with this storage has come to its end yet. Only a sync that ends stores its time, and another storage
// forgets it. A restored backup makes a new device, which has written no file.
bool _isFirstSync() =>
    loadSyncState().written.isEmpty || sharedPreferences.getInt(storageSyncedAtPreference) == null;

// Syncs with the storage, and shows the progress and the errors.
Future<bool> _syncData(
    BuildContext context, String? removeDevice, bool removeUnreadable, bool quiet, bool byUser) async {
  if (canSyncData == false || appDataClosed) return false;

  if (appStateSettings["backupSync"] == false) return false;
  StorageConnection? connection = storageConnection;
  if (connection == null) return false;
  if (storageSignInFailed) return false;

  // On web, a sign-in that is not user initiated reaches Google Drive only with a stored token, so the
  // sync on launch runs only with one, or when the user asked for the sign-in popup on launch.
  if (kIsWeb &&
      isGoogleDriveStorage &&
      !entireAppLoaded &&
      googleUser == null &&
      !canSignInSilentlyOnWeb() &&
      appStateSettings["webForceLoginPopupOnLaunch"] != true) return false;

  canSyncData = false;
  _changedDuringSync = false;
  _longestWait?.cancel();
  Completer<void> running = _runningSync = Completer();
  FileStorage? files;
  FirstSyncPopup? firstSync;
  bool completed = false;
  try {
    SyncStorage storage;
    SyncRemote? sharedFolder;
    if (connection.kind == StorageKind.googleDrive) {
      if (googleUser == null) {
        try {
          if (!await signInGoogle(waitForCompletion: false, silentSignIn: true)) {
            return false;
          }
        } catch (e) {
          // signInGoogle already told the user.
          print("Sync skipped, signing in failed: " + e.toString());
          return false;
        }
      }
      DriveSyncStorage driveStorage =
          DriveSyncStorage(await GoogleAuthClient.open());
      storage = driveStorage;
      sharedFolder = driveStorage.sharedFolder;
    } else {
      storage = FolderSyncStorage(files = await openFileStorage(connection, byUser: byUser));
    }
    DateTime syncStarted = DateTime.now();
    loadingIndeterminateKey.currentState?.setVisibility(true);
    loadingProgressKey.currentState?.setProgressPercentage(0);

    SyncResult result;
    await syncLock.acquire();
    try {
      if (appDataClosed) return false;
      await _readBackgroundSync();
      if (_isFirstSync()) firstSync = FirstSyncPopup(inBackground: !byUser);
      result = await syncWithStorage(
        storage,
        sharedFolder: sharedFolder,
        shouldCancel: () => requestSyncDataCancel,
        removeDevice: removeDevice,
        removeUnreadable: removeUnreadable,
        onStep: firstSync?.onStep,
      );
    } finally {
      await syncLock.release();
    }
    print("Sync applied " +
        result.appliedChanges.toString() +
        " changes, uploaded: " +
        result.uploaded.toString());

    // The first sync after signing in took the settings of the newest file. Without another device there were none to
    // take. When there is one whose settings couldn't be read yet, a later sync takes them.
    if (appStateSettings["shouldSyncSettings"] == true && !result.settingsPending) {
      await updateSettings("shouldSyncSettings", false,
          updateGlobalState: false);
    }

    // The merge may have changed custom currencies, custom rates and pins.
    await loadTableBackedSettings(pagesNeedingRefresh: [0]);

    try {
      await database.getWalletInstance(appStateSettings["selectedWalletPk"]);
    } catch (e) {
      print("Selected wallet not found: " + e.toString());
      await setPrimaryWallet((await database.getAllWallets())[0].walletPk);
    }

    updateSettings(
      "lastSynced",
      syncStarted.toString(),
      pagesNeedingRefresh: [],
      updateGlobalState: getIsFullScreen(liveContext(context)) ? true : false,
    );

    loadingProgressKey.currentState?.setProgressPercentage(0.999);
    Future.delayed(Duration(milliseconds: 300), () {
      loadingProgressKey.currentState?.setProgressPercentage(1);
    });
    _toldError = null;
    storageFailedAt = null;
    print("DONE SYNCING");
    firstSync?.close();
    // The sync has come to its end, so nothing waits for the user to close the popup.
    unawaited(tellSyncFailure(result.failure));
    return completed = true;
  } on SyncCancelledException {
    print("Cancelling sync!");
    loadingProgressKey.currentState?.setProgressPercentage(0);
    return false;
  } catch (e) {
    // The popup with the error takes its place.
    firstSync?.close();
    print("Syncing error and failed: " + errorForLog(e));
    // Expired credentials go to the caller, which signs in again.
    if ((e is drive.DetailedApiRequestError && e.status == 401) ||
        e is PlatformException) rethrow;
    loadingProgressKey.currentState?.setProgressPercentage(1);
    await noteRefusal(e);
    if (quiet && isConnectionProblem(e)) return false;
    StorageProblem? problem = e is StorageException ? e.problem : null;
    // What the user can do about it, and the label of the button for it.
    var (Future<void> Function(BuildContext context)? solve, String label) = switch (problem) {
      StorageProblem.refused => (reconnectStorage, "reconnect"),
      StorageProblem.localNetworkDenied => (allowLocalNetwork, "give-access"),
      _ when needsGoogleSignIn(e) => ((context) => signInAndSync(context, next: () {}), "sign-in"),
      _ => (null, "ok"),
    };
    storageRefused = solve != null;
    String reason = switch (e) {
      NewerDeviceException() => "remove-device-newer".tr(),
      UnreadableDeviceException() => "remove-device-unreadable".tr(),
      _ => storageErrorText(e),
    };
    bool isKnown = _toldError == reason;
    if (removeDevice == null && !isConnectionProblem(e)) {
      _toldError = reason;
      if (!needsGoogleSignIn(e)) storageFailedAt = DateTime.now();
      await saveSyncState(loadSyncState()..failure = SyncFailure.ofSync(reason));
    }
    if (quiet && !byUser && isKnown) return false;
    await openPopup(
      liveContext(context),
      title: "syncing-failed".tr(),
      descriptionWidget: Padding(
        padding: const EdgeInsetsDirectional.only(top: 8, bottom: 12),
        child: CodeBlock(text: reason),
      ),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.sync_problem_outlined
          : Icons.sync_problem_rounded,
      onSubmit: () {
        popRoute(liveContext(context));
        solve?.call(liveContext(context));
      },
      onSubmitLabel: label.tr(),
      onCancel: solve != null ? () => popRoute(liveContext(context)) : null,
      onCancelLabel: solve != null ? "later".tr() : null,
    );
    return false;
  } finally {
    firstSync?.close();
    files?.close();
    requestSyncDataCancel = false;
    loadingIndeterminateKey.currentState?.setVisibility(false);
    canSyncData = true;
    _runningSync = null;
    running.complete();
    // The file of this sync may lack the change.
    if (completed && _changedDuringSync) syncAfterChange();
  }
}

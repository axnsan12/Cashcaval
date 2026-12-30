import 'dart:async';

import 'package:budget/database/rowVersions.dart' show hasUnsentVersions;
import 'package:budget/database/tables.dart';
import 'package:budget/pages/activityPage.dart' show loadRecentlyDeletedTransactions;
import 'package:budget/struct/backgroundJobs.dart';
import 'package:budget/struct/backupRetention.dart';
import 'package:budget/struct/cloudBackups.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/balanceReminders.dart' show updateBalanceRemindersInBackground;
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/googleAuthClient.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/sync/driveSyncStorage.dart';
import 'package:budget/struct/sync/folderSyncStorage.dart';
import 'package:budget/struct/sync/sharedDatabaseFolder.dart' show SyncRemote;
import 'package:budget/struct/sync/syncLock.dart';
import 'package:budget/struct/sync/syncStorage.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/struct/tidyLabels.dart' show OldNotesUnreadException;
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/notificationsSettings.dart' show updateUpcomingNotificationsInBackground;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Syncs that nobody asks for (docs/features/storage.md §5.7): when the user comes back to the app, when the phone joins
// a Wi-Fi network, and on Android also while the app is closed. A server at home is out of reach for hours or days, and
// a phone without a connection reaches no storage, so a change may wait for a long time before it can leave the device.
// Only the return to the app syncs for the changes of other devices alone.

// After how long an app that is open syncs again although it has nothing to send.
const Duration syncAgainAfter = Duration(hours: 1);
// How long an app that is open waits after a sync that failed, unless the network changes.
const Duration retrySyncAfter = Duration(minutes: 15);

// SharedPreferences key of the schema version with which the app last started.
const String _startedSchemaPreference = "startedSchemaVersion";

const MethodChannel wifiChannel = MethodChannel("me.cvjd.cashcaval/wifi");

// Whether a sync that nobody asked for has something to do. While the user isn't in the app, the changes of other devices
// can wait.
bool syncIsDue({
  required bool hasUnsentChanges,
  required bool inForeground,
  required DateTime? lastSync,
  required DateTime? lastTry,
  required DateTime now,
  required bool networkChanged,
}) {
  // A time in the future comes from a clock that was set back.
  bool within(DateTime? time, Duration duration) =>
      time != null && !time.isAfter(now) && now.difference(time) < duration;
  if (!networkChanged && within(lastTry, retrySyncAfter)) return false;
  return hasUnsentChanges || (inForeground && !within(lastSync, syncAgainAfter));
}

DateTime? _lastSync() {
  int? time = sharedPreferences.getInt(storageSyncedAtPreference);
  return time == null ? null : DateTime.fromMillisecondsSinceEpoch(time);
}

class SyncTriggers with WidgetsBindingObserver {
  DateTime? _lastTry;

  void start() {
    WidgetsBinding.instance.addObserver(this);
    forgetRefusal();
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    wifiChannel.setMethodCallHandler((call) async {
      if (call.method == "wifiConnected") unawaited(catchUp(networkChanged: true));
    });
    // The job, while this app is in memory. It has checked that something waits and that the storage answers.
    runBackgroundTaskInUi(backgroundTaskSync, () async {
      await catchUp(networkChanged: true);
      return jobHasWork();
    });
    loginChanges.addListener(scheduleBackgroundSync);
    scheduleBackgroundSync();
    sharedPreferences.setInt(_startedSchemaPreference, schemaVersionGlobal);
    // The job learns about changes without the database. The first one is noted at once, because the user may swipe the app
    // away right after it. From then on, only a sync has something to note.
    Future<void> looking = Future.value();
    database.tableUpdates().listen((_) {
      if (!hasNotedChanges()) looking = looking.then((_) => _look());
    });
  }

  Future<void> _look() async {
    if (appDataClosed || hasNotedChanges()) return;
    try {
      await noteUnsentChanges(database);
    } catch (e) {
      print("Error looking for unsent changes: " + errorForLog(e));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (appDataClosed) return;
    // Android can end an app that the user swipes away before it is paused.
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) _leave();
    if (state != AppLifecycleState.resumed) return;
    forgetRefusal();
    catchUp();
  }

  // Schedules the job for a change from right before the user leaves. Settings that decide about the job may have changed
  // too.
  Future<void> _leave() async {
    try {
      await noteUnsentChanges(database);
      await scheduleBackgroundSync();
    } catch (e) {
      print("Error scheduling the background sync: " + errorForLog(e));
    }
  }

  // Syncs, and then uploads the files that wait.
  Future<void> catchUp({bool networkChanged = false}) async {
    await syncIfDue(networkChanged: networkChanged);
    if (entireAppLoaded && !appDataClosed) await fileUploads.runIfDue(networkChanged: networkChanged);
  }

  // Syncs without a word about a storage that can't be reached, and makes the daily backup when it is due.
  Future<void> syncIfDue({bool networkChanged = false}) async {
    BuildContext? context = navigatorKey.currentContext;
    if (context == null || appDataClosed || !entireAppLoaded || runningCloudFunctions || !canSyncData) return;
    // An app that started without a connection isn't signed in to Google yet.
    if (!kIsWeb &&
        isGoogleDriveStorage &&
        appStateSettings["googleSignInNeeded"] != true &&
        await restoreGoogleAccount([...googleBaseScopes])) errorSigningInDuringCloud = false;
    // In the browser, a sign-in to Google may need the user.
    if (!isStorageReady || (kIsWeb && isGoogleDriveStorage)) return;
    if (storageSignInFailed || sharedPreferences.getBool(askBeforeSyncPreference) == true) return;
    AppLifecycleState? state = WidgetsBinding.instance.lifecycleState;
    try {
      if (!syncIsDue(
        hasUnsentChanges: await hasUnsentVersions(database),
        inForeground: state == null || state == AppLifecycleState.resumed,
        lastSync: _lastSync(),
        lastTry: _lastTry,
        now: DateTime.now(),
        networkChanged: networkChanged,
      )) return;
      _lastTry = DateTime.now();
      if (await retryWithNewGoogleToken(() => syncData(liveContext(context), quiet: true))) _lastTry = null;
      await createBackupInBackground(liveContext(context));
    } catch (e) {
      print("Error syncing after a while: " + errorForLog(e));
    }
  }
}

SyncTriggers? _triggers;

void startSyncTriggers() {
  if (_triggers != null) return;
  _triggers = SyncTriggers()..start();
  // Another storage or a new sign-in can take the files that wait.
  loginChanges.addListener(() {
    if (entireAppLoaded && !appDataClosed) fileUploads.run();
  });
}

// Whether something waits that a job may send. The rest waits until the user opens the app, which schedules the job again.
bool jobHasWork() =>
    storageConnection != null &&
    (sharedPreferences.getBool(filesWaitingPreference) == true ||
        (hasNotedChanges() && _maySync()));

// Schedules the job that sends the changes and files that wait on this device while the app is closed. StorageSync.kt runs
// it an hour later, tries again until nothing waits, and then ends it. A job that is there already keeps its time, unless
// `restart` says that the wait has just begun. Cancels the job when it may send nothing.
Future<void> scheduleBackgroundSync({bool restart = false}) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  try {
    if (jobHasWork()) {
      await backgroundScheduleChannel.invokeMethod("scheduleSync", {"restart": restart});
    } else if (storageConnection == null || !_maySync()) {
      await backgroundScheduleChannel.invokeMethod("cancel", {"name": backgroundTaskSync});
    }
  } on MissingPluginException {
    // The UI engine of a test, or a platform without WorkManager.
  } on PlatformException catch (e) {
    print("Error scheduling the background sync: " + e.toString());
  }
}

// What a background job sends to.
class JobStorage {
  JobStorage({required this.sync, this.sharedFolder, required this.openFiles, required this.close});

  JobStorage.folder(FileStorage storage)
      : sync = FolderSyncStorage(storage),
        sharedFolder = null,
        openFiles = (() async => storage),
        close = storage.close;

  final SyncStorage sync;
  // The database that the versions up to 7.2.0 share in Google Drive.
  final SyncRemote? sharedFolder;
  // Opens the folder for backups and files. In Google Drive, it needs more access than the sync does.
  final Future<FileStorage> Function() openFiles;
  // Ends the requests that run.
  final void Function() close;
}

Future<JobStorage> openJobStorage(StorageConnection connection) async {
  if (connection.kind != StorageKind.googleDrive) return JobStorage.folder(await openFileStorage(connection));
  await restoreGoogleAccountForJob();
  GoogleAuthClient client = await GoogleAuthClient.open();
  DriveSyncStorage sync = DriveSyncStorage(client);
  FileStorage? files;
  bool closed = false;
  return JobStorage(
    sync: sync,
    sharedFolder: sync.sharedFolder,
    openFiles: () async {
      FileStorage opened = files ??= await openDriveFolder(interactive: false);
      if (closed) opened.close();
      return opened;
    },
    close: () {
      closed = true;
      client.close();
      files?.close();
    },
  );
}

// The task of the background job: sends what waits while the app is closed. It leaves everything that needs the user to
// the next start of the app, such as the question after a restored backup, the settings of a first sync, a refused password
// or a sign-in to Google. Returns whether a later job has something to do.
Future<bool> syncInBackground() async {
  // The app takes over. A later job looks whether it has sent everything.
  if (await backgroundUiActive()) return true;
  sharedPreferences = await SharedPreferences.getInstance();
  String? device = sharedPreferences.getString("clientID");
  if (device == null) return false;
  clientID = device;
  settingsAreReadOnly = true;
  appStateSettings = await getUserSettings();
  loadStorageConnection();
  StorageConnection? connection = storageConnection;
  if (connection == null || !_mayOpenData()) return false;
  // A deletion adds to the list and stores all of it.
  await loadRecentlyDeletedTransactions();
  if (await backgroundUiActive() || !await syncLock.tryAcquire()) return true;
  JobStorage? storage;
  // The app syncs by itself once it has started, and waits for the lock. Ending the connection ends a request that runs.
  bool uiStarted = false;
  Timer watch = Timer.periodic(const Duration(milliseconds: 300), (_) async {
    if (uiStarted || !await backgroundUiActive()) return;
    uiStarted = true;
    storage?.close();
  });
  try {
    database = await constructDb('db');
    try {
      try {
        await retryWithNewGoogleToken(() async {
          storage?.close();
          JobStorage opened = storage = await openJobStorage(connection);
          if (_maySync()) await syncStorageInBackground(opened, shouldStop: () => uiStarted);
          await uploadFilesInBackground(opened, connection, shouldStop: () => uiStarted, sync: _maySync());
        });
      } catch (e) {
        // The next job tries again, and so does the app when it starts.
        print("The background sync failed: " + errorForLog(e));
        if (!uiStarted) await noteRefusal(e);
      }
      try {
        // The sync can have brought a deletion or another due day. The app does it itself when it starts.
        if (!uiStarted) await updateUpcomingNotificationsInBackground();
        // It can have brought a balance too.
        if (!uiStarted) await updateBalanceRemindersInBackground();
      } catch (e) {
        // The sync itself is done, so the job must not run again for it.
        print("Error updating the scheduled notifications: " + errorForLog(e));
      }
    } finally {
      await database.close();
    }
  } finally {
    watch.cancel();
    storage?.close();
    await syncLock.release();
  }
  return jobHasWork();
}

bool _mayOpenData() =>
    // After an update of the app, its first start upgrades the database. Two isolates must not do that at once.
    sharedPreferences.getInt(_startedSchemaPreference) == schemaVersionGlobal &&
    appStateSettings["databaseJustImported"] != true;

bool _maySync() =>
    appStateSettings["backupSync"] == true &&
    appStateSettings["shouldSyncSettings"] != true &&
    sharedPreferences.getBool(askBeforeSyncPreference) != true;

// Uploads the files that wait. They come after the sync, which matters more when the job runs out of time. Another sync
// then tells the other devices where the files are. The caller holds the syncLock.
Future<void> uploadFilesInBackground(
  JobStorage storage,
  StorageConnection connection, {
  required bool Function() shouldStop,
  required bool sync,
}) async {
  if (shouldStop() || !await noteWaitingFiles(database)) return;
  int uploaded = 0;
  Object? failure;
  try {
    await uploadWaitingFiles(
      database,
      await storage.openFiles(),
      place: connection.place,
      shouldStop: shouldStop,
      onUploaded: (_) => uploaded++,
    );
  } catch (e) {
    // The others can be there although the storage has refused one.
    failure = e;
  }
  await noteWaitingFiles(database);
  // The rows of the files have changed.
  if (uploaded > 0) await noteUnsentChanges(database);
  if (uploaded > 0 && sync && !shouldStop() && !(failure != null && isConnectionProblem(failure))) {
    await syncWithStorage(storage.sync, sharedFolder: storage.sharedFolder, shouldCancel: shouldStop);
  }
  if (failure != null) throw failure;
}

// Syncs the open database with a storage, and makes the daily backup when it is due. The caller holds the syncLock. The
// settings stay as they are, because the app may start meanwhile and change them.
Future<void> syncStorageInBackground(JobStorage storage, {required bool Function() shouldStop}) async {
  try {
    await syncWithStorage(storage.sync, sharedFolder: storage.sharedFolder, shouldCancel: shouldStop);
  } on OldNotesUnreadException {
    // Only a new version of the app may help, so the data goes at least into a backup until then.
    await _backUpWhenDue(storage, shouldStop);
    rethrow;
  }
  await _backUpWhenDue(storage, shouldStop);
}

Future<void> _backUpWhenDue(JobStorage storage, bool Function() shouldStop) async {
  DateTime now = DateTime.now();
  if (shouldStop() || appStateSettings["autoBackups"] != true || !automaticBackupIsDue(lastCloudBackup(), now)) return;
  CloudBackups backups;
  try {
    backups = CloudBackups(await storage.openFiles());
  } on DriveFileAccessMissing {
    // The app asks for the access when it is open.
    return;
  }
  await backupSettings();
  Uint8List copy = await readDatabaseSnapshot();
  if (shouldStop()) return;
  await backups.upload(cloudBackupName(now, getCurrentDeviceName(), schemaVersionGlobal), copy);
  await sharedPreferences.setInt(storageBackedUpAtPreference, now.millisecondsSinceEpoch);
  if (!shouldStop()) await backups.rotate(now);
}

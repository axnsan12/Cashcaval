import 'dart:async';

import 'package:budget/database/rowVersions.dart' show hasUnsentVersions;
import 'package:budget/database/tables.dart';
import 'package:budget/struct/backgroundJobs.dart';
import 'package:budget/struct/backupRetention.dart';
import 'package:budget/struct/cloudBackups.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/sync/folderSyncStorage.dart';
import 'package:budget/struct/sync/syncLock.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Syncs that nobody asks for (docs/features/storage.md §5.7): when the user comes back to the app, when the phone joins
// a Wi-Fi network, and on Android also while the app is closed. A server at home is out of reach for hours or days, and
// a phone without a connection reaches no storage, so a change may wait for a long time before it can leave the device.

// After how long an app that is open syncs again although it has nothing to send.
const Duration syncAgainAfter = Duration(hours: 1);
// How long an app that is open waits after a sync that failed, unless the network changes.
const Duration retrySyncAfter = Duration(minutes: 15);

// SharedPreferences key of the schema version with which the app last started.
const String _startedSchemaPreference = "startedSchemaVersion";

const MethodChannel wifiChannel = MethodChannel("me.cvjd.cashcaval/wifi");

// Whether a sync that nobody asked for has something to do.
bool syncIsDue({
  required bool hasUnsentChanges,
  required DateTime? lastSync,
  required DateTime? lastTry,
  required DateTime now,
  required bool networkChanged,
}) {
  // A time in the future comes from a clock that was set back.
  bool within(DateTime? time, Duration duration) =>
      time != null && !time.isAfter(now) && now.difference(time) < duration;
  if (!networkChanged && within(lastTry, retrySyncAfter)) return false;
  return hasUnsentChanges || !within(lastSync, syncAgainAfter);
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
    // The hourly job, while this app is in memory. The job has checked that a sync is due and that the storage answers.
    backgroundScheduleChannel.setMethodCallHandler((call) async {
      if (call.method == "run" && call.arguments == backgroundTaskSync) await catchUp(networkChanged: true);
    });
    loginChanges.addListener(scheduleBackgroundSync);
    // Files can wait while the sync is off.
    fileUploads.addListener(() {
      if (_scheduledForFiles != fileUploads.waiting.isNotEmpty) scheduleBackgroundSync();
    });
    scheduleBackgroundSync();
    sharedPreferences.setInt(_startedSchemaPreference, schemaVersionGlobal);
    // The job learns about changes without the database.
    Timer? soon;
    database.tableUpdates().listen((_) {
      soon ??= Timer(const Duration(seconds: 1), () async {
        soon = null;
        if (!appDataClosed) await noteUnsentChanges(database);
      });
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || appDataClosed) return;
    forgetRefusal();
    catchUp();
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
    // In the browser, a sign-in to Google may need the user.
    if (!isStorageReady || (kIsWeb && isGoogleDriveStorage)) return;
    if (storageSignInFailed || sharedPreferences.getBool(askBeforeSyncPreference) == true) return;
    try {
      if (!syncIsDue(
        hasUnsentChanges: await hasUnsentVersions(database),
        lastSync: _lastSync(),
        lastTry: _lastTry,
        now: DateTime.now(),
        networkChanged: networkChanged,
      )) return;
      _lastTry = DateTime.now();
      if (await syncData(liveContext(context), quiet: true)) _lastTry = null;
      await createBackupInBackground(liveContext(context));
    } catch (e) {
      print("Error syncing after a while: " + e.toString());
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

// Whether files waited when the job was scheduled last.
bool _scheduledForFiles = false;

// Schedules the job that syncs while the app is closed, or cancels it. StorageSync.kt starts a sync only when one is due
// and the storage answers, so an hourly job costs little.
Future<void> scheduleBackgroundSync() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  _scheduledForFiles = fileUploads.waiting.isNotEmpty;
  bool wanted = storageConnection != null &&
      !isGoogleDriveStorage &&
      (appStateSettings["backupSync"] == true || _scheduledForFiles);
  try {
    if (wanted) {
      await backgroundScheduleChannel.invokeMethod("schedulePeriodic", {
        "name": backgroundTaskSync,
        "task": backgroundTaskSync,
        "hours": 1,
        "flexHours": 1,
        "requiresNetwork": true,
        "batteryNotLow": true,
      });
    } else {
      await backgroundScheduleChannel.invokeMethod("cancel", {"name": backgroundTaskSync});
    }
  } on MissingPluginException {
    // The UI engine of a test, or a platform without WorkManager.
  } on PlatformException catch (e) {
    print("Error scheduling the background sync: " + e.toString());
  }
}

// The task of the background job: syncs while the app is closed. It leaves everything that needs the user to the next
// start of the app, such as the question after a restored backup, the settings of a first sync or a refused password.
Future<void> syncInBackground() async {
  if (await backgroundUiActive()) return;
  sharedPreferences = await SharedPreferences.getInstance();
  String? device = sharedPreferences.getString("clientID");
  if (device == null) return;
  clientID = device;
  appStateSettings = await getUserSettings();
  loadStorageConnection();
  StorageConnection? connection = storageConnection;
  if (connection == null || isGoogleDriveStorage || !_mayOpenData() || await backgroundUiActive()) return;
  if (!await syncLock.tryAcquire()) return;
  FileStorage? storage;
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
      storage = await openFileStorage(connection);
      if (_maySync()) await syncStorageInBackground(storage, shouldStop: () => uiStarted);
      await uploadFilesInBackground(storage, connection, shouldStop: () => uiStarted, sync: _maySync());
    } catch (e) {
      // The next job tries again, and so does the app when it starts.
      print("The background sync failed: " + errorForLog(e));
      if (!uiStarted) await noteRefusal(e);
    } finally {
      await database.close();
    }
  } finally {
    watch.cancel();
    storage?.close();
    await syncLock.release();
  }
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
  FileStorage storage,
  StorageConnection connection, {
  required bool Function() shouldStop,
  required bool sync,
}) async {
  if (shouldStop()) return;
  int uploaded = 0;
  Object? failure;
  try {
    await uploadWaitingFiles(
      database,
      storage,
      place: connection.place,
      shouldStop: shouldStop,
      onUploaded: (_) => uploaded++,
    );
  } catch (e) {
    // The others can be there although the storage has refused one.
    failure = e;
  }
  await noteWaitingFiles(database);
  if (uploaded > 0 && sync && !shouldStop() && !(failure != null && isConnectionProblem(failure))) {
    await syncWithStorage(FolderSyncStorage(storage), shouldCancel: shouldStop);
  }
  if (failure != null) throw failure;
}

// Syncs the open database with a storage, and makes the daily backup when it is due. The caller holds the syncLock. The
// settings stay as they are, because the app may start meanwhile and change them.
Future<void> syncStorageInBackground(FileStorage storage, {required bool Function() shouldStop}) async {
  await syncWithStorage(FolderSyncStorage(storage), shouldCancel: shouldStop);
  DateTime now = DateTime.now();
  if (shouldStop() || appStateSettings["autoBackups"] != true || !automaticBackupIsDue(lastCloudBackup(), now)) return;
  await backupSettings();
  DBFileInfo copy = await getCurrentDBFileInfo();
  if (shouldStop()) return;
  CloudBackups backups = CloudBackups(storage);
  await backups.upload(cloudBackupName(now, getCurrentDeviceName(), schemaVersionGlobal), copy.dbFileBytes);
  await sharedPreferences.setInt(storageBackedUpAtPreference, now.millisecondsSinceEpoch);
  if (!shouldStop()) await backups.rotate(now);
}

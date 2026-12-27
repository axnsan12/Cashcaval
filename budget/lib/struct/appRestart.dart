import 'dart:async';
import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/exchangeRateUpdates.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/files/localFiles.dart';
import 'package:budget/struct/external/matchRunner.dart' show matchScheduler;
import 'package:budget/struct/external/notificationFailures.dart';
import 'package:budget/struct/localBackups.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:budget/struct/storage/storageConnection.dart' show webDavPasswordSecret;
import 'package:budget/struct/sync/syncLock.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/struct/webReload.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

// Replacing or deleting all of the app's data, and the restart that follows
// (docs/features/backup-and-sync.md §4.8).
//
// The app keeps the database, the settings, streams on both, and background work such as syncs and
// bank fetches in globals that main() sets up once. Rebuilding the widgets leaves all of that in
// place, on the replaced file. So the database closes before its file changes, which makes every later
// write fail, and the app then starts from nothing: in a new process on Android, by reloading the page
// on the web.

const MethodChannel appRestartChannel = MethodChannel("me.cvjd.cashcaval/restart");

// Stops the background work and closes the database. Nothing can read or write it from then on, so the
// app must restart. Closes the connection rather than the drift database, which would first wait for
// every listener of its streams, also for paused ones.
Future<void> closeAppData() async {
  if (appDataClosed) return;
  appDataClosed = true;
  exchangeRateUpdates.stop();
  matchScheduler?.stop();
  try {
    // A damaged database may not answer.
    await closeDefaultDB().timeout(const Duration(seconds: 5));
  } catch (e) {
    print("Error closing the database: " + e.toString());
  }
}

// Replaces the database with `bytes`, a file that databaseFileProblem accepts, and marks its settings
// to be restored on the next start. Takes a safety snapshot first. Throws while the data is still
// untouched, such as when the device is full. Once this returns, the app must restart, also when it
// returns false: the new file could not take the old one's place, and the old data loads again.
//
// Sets the mark before the new file takes its place, so it is there however early the app ends. When
// the app ends in between, the next start restores the settings of the old file, which holds the
// current ones.
Future<bool> replaceAppData(Uint8List bytes) async {
  await cancelAndPreventSyncOperation();
  await fileUploads.stop();
  // No background sync may write to the new data what it knows about the old. The app restarts with the lock.
  void Function() giveBackLock = await syncLock.hold();
  LocalBackup? snapshot = await createSafetySnapshot(SafetySnapshotReason.restore);
  try {
    await overwriteDefaultDB(bytes, closeDatabase: () async {
      await storeSettingsForCopy();
      await updateSettings("databaseJustImported", true, updateGlobalState: false);
      await closeAppData();
      await resetSyncStateForNewData();
    });
  } catch (e) {
    if (!appDataClosed) {
      giveBackLock();
      rethrow;
    }
    await updateSettings("databaseJustImported", false, updateGlobalState: false);
    await saveRestartNotice(RestartNotice(error: e.toString()));
    return false;
  }
  // On a first start there is no earlier data to mention.
  bool hadData = appStateSettings["hasOnboarded"] == true;
  await saveRestartNotice(RestartNotice(keptEarlierData: hadData && snapshot != null));
  return true;
}

// SharedPreferences flag, outside the settings: deleteAppData has started and not ended yet.
const String deletingAppDataPreference = "deletingAppData";

// Deletes the database file, the settings and the files on this device, for a database that doesn't open. The app then
// starts like the first time. Once this returns, it must restart.
Future<void> deleteAppData() async {
  await cancelAndPreventSyncOperation();
  await fileUploads.stop();
  void Function() giveBackLock = await syncLock.hold();
  await sharedPreferences.setBool(deletingAppDataPreference, true);
  try {
    await closeAppData();
    await deleteDefaultDB();
  } catch (e) {
    await sharedPreferences.remove(deletingAppDataPreference);
    giveBackLock();
    rethrow;
  }
  settingsDeleted = true;
  await _deleteLocalFiles();
  await _deleteStoragePassword();
  await sharedPreferences.clear();
}

// Deletes the password of a WebDAV server. A secret store that fails doesn't keep the data from being deleted.
Future<void> _deleteStoragePassword() async {
  try {
    await secretStore.write(webDavPasswordSecret, null);
  } catch (e) {
    print("Error deleting the password of the storage: " + e.toString());
  }
}

// Deletes the files on this device, also those that no storage has yet, and the notifications that couldn't be read.
Future<void> _deleteLocalFiles() async {
  await notificationFailures.deleteAll();
  try {
    await localFiles.deleteAll();
  } catch (e) {
    print("Error deleting the files on this device: " + errorForLog(e));
  }
}

// Finishes a deleteAppData that the end of the app cut off. Otherwise the app would start empty but
// still signed in, and a sync would bring the data back. Runs before anything reads the settings. A
// database that doesn't open stays for the popup that offers to reset it.
Future<void> finishDeletingAppData() async {
  if (sharedPreferences.getBool(deletingAppDataPreference) != true) return;
  try {
    await database.deleteEverything();
    await _deleteLocalFiles();
    await _deleteStoragePassword();
    await sharedPreferences.clear();
  } catch (e) {
    print("Error deleting the rest of the data: " + e.toString());
    await sharedPreferences.remove(deletingAppDataPreference);
  }
}

// How long the restart may take before it counts as failed.
const Duration appRestartTimeout = Duration(seconds: 10);

// Restarts the app. Returns false when it still runs after `appRestartTimeout`, or when this platform
// can't restart it.
Future<bool> restartApp() async {
  try {
    if (kIsWeb) {
      reloadWebPage();
    } else if (defaultTargetPlatform == TargetPlatform.android) {
      await _untilInFront();
      await appRestartChannel.invokeMethod<void>("restart");
    } else {
      return false;
    }
  } catch (e) {
    print("Error restarting the app: " + e.toString());
    return false;
  }
  await Future.delayed(appRestartTimeout);
  return false;
}

// Tells Android the app's theme, for the screen that it shows while the app starts. Android keeps the answer for all
// later starts, also the one after a restore. It otherwise follows the phone's theme, so a dark app on a phone
// with a light theme starts through a white screen. Android 11 and earlier always do.
Future<void> setStartScreenTheme() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  try {
    await appRestartChannel.invokeMethod<void>(
      "setNightMode",
      switch (appStateSettings["theme"]) {
        "dark" || "black" => true,
        "light" => false,
        _ => null,
      },
    );
  } catch (e) {
    print("Error setting the theme of the start screen: " + e.toString());
  }
}

// Completes once the app is in front. Android starts no activity for an app in the background, such as
// when the user leaves Cashcaval while a backup downloads.
Future<void> _untilInFront() async {
  bool inFront(AppLifecycleState? state) =>
      state == null || state == AppLifecycleState.resumed;
  if (inFront(WidgetsBinding.instance.lifecycleState)) return;
  Completer<void> resumed = Completer<void>();
  AppLifecycleListener listener = AppLifecycleListener(onResume: () {
    if (!resumed.isCompleted) resumed.complete();
  });
  await resumed.future;
  listener.dispose();
}

// What the start after a restore tells the user.
class RestartNotice {
  const RestartNotice({this.keptEarlierData = false, this.error});

  // Whether a safety snapshot holds the data from before.
  final bool keptEarlierData;

  // Why the backup could not be loaded, or null when it was.
  final String? error;
}

// SharedPreferences key, outside the settings, which a restore replaces.
const String restartNoticePreference = "restartNotice";

Future<void> saveRestartNotice(RestartNotice notice) => sharedPreferences.setString(
      restartNoticePreference,
      json.encode({"keptEarlierData": notice.keptEarlierData, "error": notice.error}),
    );

// Returns the notice of the last restore and forgets it, or null when there is none.
RestartNotice? takeRestartNotice() {
  String? stored = sharedPreferences.getString(restartNoticePreference);
  if (stored == null) return null;
  sharedPreferences.remove(restartNoticePreference);
  try {
    Map<String, dynamic> notice = json.decode(stored);
    return RestartNotice(
      keptEarlierData: notice["keptEarlierData"] == true,
      error: notice["error"],
    );
  } catch (e) {
    return null;
  }
}

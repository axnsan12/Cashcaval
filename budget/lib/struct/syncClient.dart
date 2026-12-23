import 'dart:async';
import 'package:async/async.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/driveSyncRemote.dart';
import 'package:budget/struct/localBackups.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/sharedSync.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/util/debouncer.dart';
import 'package:budget/widgets/walletEntry.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:googleapis/drive/v3.dart' as drive;
import 'dart:io';

// Files that are not backups: the per-device sync files of Cashew 5.x (`sync-<clientID>.sqlite` in the
// appDataFolder) and the files of the shared sync folder.
bool isSyncBackupFile(String? backupFileName) {
  if (backupFileName == null) return false;
  return isLegacySyncFile(backupFileName) ||
      backupFileName == syncDatabaseName ||
      backupFileName.startsWith(syncPendingPrefix) ||
      backupFileName.startsWith(syncLockPrefix);
}

// A per-device sync file of Cashew 5.x. The shared sync no longer reads or writes these.
bool isLegacySyncFile(String? backupFileName) {
  if (backupFileName == null) return false;
  return backupFileName.startsWith("sync-");
}

String getDeviceFromSyncBackupFileName(String? backupFileName) {
  if (backupFileName == null) return "";
  return (backupFileName).replaceAll("sync-", "").split("-")[0];
}

String getCurrentDeviceName() {
  return (clientID).split("-")[0];
}

Debouncer syncAfterChangeDebounce = Debouncer(milliseconds: 5000);

// Syncs 5 seconds after the last change, when the user turned on syncing every change. A change made
// while a sync runs starts no new sync, and neither does one made before the user has answered
// confirmSyncAfterRestore.
void syncAfterChange() {
  if (appStateSettings["hasSignedIn"] == false) return;
  if (appStateSettings["backupSync"] == false) return;
  if (appStateSettings["syncEveryChange"] == false) return;
  if (errorSigningInDuringCloud == true) return;
  if (canSyncData == false) return;
  if (sharedPreferences.getBool(askBeforeSyncPreference) == true) return;
  syncAfterChangeDebounce.run(() async {
    BuildContext? context = navigatorKey.currentContext;
    if (context == null || canSyncData == false) return;
    loadingIndeterminateKey.currentState?.setVisibility(true, opacity: 0.4);
    try {
      await syncData(context);
    } catch (e) {
      print("Error syncing after a change: " + e.toString());
    } finally {
      loadingIndeterminateKey.currentState?.setVisibility(false);
    }
  });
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
  if (appStateSettings["hasSignedIn"] == false) return false;
  return await signInGoogle(
    waitForCompletion: false,
    silentSignIn: true,
    context: context,
  );
}

Future<bool> syncData(BuildContext context) async {
  // Create a new instance of the completer
  if (syncDataCompleter.isCompleted) {
    syncDataCompleter = CancelableCompleter(onCancel: () {
      requestSyncDataCancel = true;
    });
  }

  syncDataCompleter.complete(Future.value(_syncData(context)));
  return syncDataCompleter.operation.value;
}

// Asks before the first sync after a restored backup that has sync turned on, because that sync merges
// the backup into the data in Google Drive. Returns whether to sync now. `atStart` waits for the other
// dialogs of a start to close. A question that the user closes without an answer, or that the end of
// the app cuts off, comes again before the next sync.
Future<bool> confirmSyncAfterRestore(BuildContext context,
    {bool atStart = false}) async {
  if (sharedPreferences.getBool(askBeforeSyncPreference) != true) return true;
  if (appStateSettings["backupSync"] != true ||
      appStateSettings["hasSignedIn"] != true) return true;
  if (atStart) {
    // Nothing loads while the question waits.
    loadingIndeterminateKey.currentState?.setVisibility(false);
    if (!await untilInFront(context)) return false;
  }
  dynamic choice = await openPopup(
    context,
    title: "sync-restored-backup".tr(),
    description: "sync-restored-backup-description".tr(),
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
    chooseBackup(liveContext(context), isManaging: true, isClientSync: true);
  }
  return choice == "sync";
}

// Opens a downloaded shared database. Each sync replaces the previous download.
Future<FinanceDatabase> openSharedSyncDatabase(Uint8List bytes) async {
  if (kIsWeb) return await constructDb('syncdb', initialDataWeb: bytes);
  final dbFolder = await getApplicationDocumentsDirectory();
  await File(p.join(dbFolder.path, 'syncdb.sqlite'))
      .writeAsBytes(bytes, flush: true);
  return await constructDb('syncdb');
}

// Returns the database to upload as the shared one, with the settings stored in it.
Future<Uint8List> snapshotForSync() async {
  await backupSettings();
  return (await getCurrentDBFileInfo()).dbFileBytes;
}

// Merges the shared sync database into the local one, and uploads the local database when it holds
// changes the shared one lacks. See sharedSync.dart.
Future<bool> _syncData(BuildContext context) async {
  if (canSyncData == false) return false;

  if (appStateSettings["backupSync"] == false) return false;
  if (appStateSettings["hasSignedIn"] == false) return false;
  if (errorSigningInDuringCloud == true) return false;

  // On web, a sign-in that is not user initiated reaches Google Drive only with a stored token, so the
  // sync on launch runs only with one, or when the user asked for the sign-in popup on launch.
  if (kIsWeb &&
      !entireAppLoaded &&
      googleUser == null &&
      !canSignInSilentlyOnWeb() &&
      appStateSettings["webForceLoginPopupOnLaunch"] != true) return false;

  canSyncData = false;
  try {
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

    drive.DriveApi driveApi =
        drive.DriveApi(GoogleAuthClient(await googleAuthHeaders()));
    DateTime syncStarted = DateTime.now();
    loadingIndeterminateKey.currentState?.setVisibility(true);
    loadingProgressKey.currentState?.setProgressPercentage(0);

    SharedSyncResult result = await SharedSync(
      DriveSyncRemote(driveApi),
      sessionId: uuid.v4(),
      beforeApplying: (int localDeletions) async {
        if (localDeletions >= safetySnapshotDeleteThreshold) {
          await createSafetySnapshot(SafetySnapshotReason.sync);
        }
      },
    ).run(
      local: database,
      openShared: openSharedSyncDatabase,
      snapshotLocal: snapshotForSync,
      shouldCancel: () => requestSyncDataCancel,
    );
    print("Sync applied " +
        (result.merge?.appliedChanges ?? 0).toString() +
        " changes, uploaded: " +
        result.uploaded.toString());

    // A device restores the settings of the shared database on its first sync after signing in.
    if (appStateSettings["shouldSyncSettings"] == true) {
      if (result.remoteSettingsJSON != null) {
        await restoreSyncedSettings(result.remoteSettingsJSON!);
      }
      await updateSettings("shouldSyncSettings", false,
          updateGlobalState: false);
    }

    // Settles the question for a sync that the user started by signing in.
    await sharedPreferences.remove(askBeforeSyncPreference);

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
    print("DONE SYNCING");
    return true;
  } on SyncLockedException {
    print("Another device is syncing");
    openSnackbar(
      SnackbarMessage(
        title: "another-device-syncing".tr(),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.sync_problem_outlined
            : Icons.sync_problem_rounded,
      ),
    );
    return false;
  } on SyncCancelledException {
    print("Cancelling sync!");
    loadingProgressKey.currentState?.setProgressPercentage(0);
    return false;
  } catch (e) {
    print("Syncing error and failed: " + e.toString());
    // Expired credentials go to the caller, which signs in again.
    if ((e is drive.DetailedApiRequestError && e.status == 401) ||
        e is PlatformException) rethrow;
    loadingProgressKey.currentState?.setProgressPercentage(1);
    await openPopup(
      liveContext(context),
      title: "syncing-failed".tr(),
      descriptionWidget: Padding(
        padding: const EdgeInsetsDirectional.only(top: 8, bottom: 12),
        child: CodeBlock(text: e.toString()),
      ),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.sync_problem_outlined
          : Icons.sync_problem_rounded,
      onSubmit: () {
        popRoute(liveContext(context));
      },
      onSubmitLabel: "ok".tr(),
    );
    return false;
  } finally {
    requestSyncDataCancel = false;
    loadingIndeterminateKey.currentState?.setVisibility(false);
    canSyncData = true;
  }
}

import 'dart:async';

import 'package:budget/colors.dart';
import 'package:budget/database/generatePreviewData.dart' show checkLockedFeatureIfInDemoMode;
import 'package:budget/functions.dart';
import 'package:budget/pages/storage/copyToStorage.dart';
import 'package:budget/pages/storage/webDavPage.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:budget/struct/storage/localNetwork.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/moreIcons.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Connecting, changing and disconnecting the storage for sync and cloud backups (docs/features/storage.md §7).

IconData storageIcon(StorageKind kind) => switch (kind) {
      StorageKind.googleDrive => MoreIcons.google_drive,
      StorageKind.webDav => appStateSettings["outlinedIcons"] == true ? Icons.dns_outlined : Icons.dns_rounded,
    };

// The colour of labels and notes. It stays readable in both themes.
Color storageSecondaryText(BuildContext context) => getColor(context, "black").withValues(alpha: 0.7);

// Clears what the app knows about the storage before. The files there stay. The first sync takes the settings of the
// newest device in the new storage, and the first backup is due at once, as for a user who signs in to Google.
Future<void> _forgetLastStorage() async {
  storageRefused = false;
  await forgetSyncedDevices();
  Map<String, dynamic> values = {
    "shouldSyncSettings": true,
    "lastBackup": DateTime.now().subtract(const Duration(days: 1)).toString(),
    "lastCloudBackupError": "",
    "cloudBackupNeedsSignIn": false,
  };
  for (var MapEntry(:key, :value) in values.entries) {
    await updateSettings(key, value, updateGlobalState: false);
  }
}

// Returns a size such as "0.7 MB".
String megabytesText(BuildContext context, int bytes) =>
    "${NumberFormat("0.0", context.locale.toString()).format(bytes / (1024 * 1024))} MB";

// Takes a connection that works into use.
Future<void> useWebDavStorage(StorageConnection connection, String password) async {
  StorageConnection? before = storageConnection;
  await stopRunningSync();
  await fileUploads.stop();
  await saveWebDavConnection(connection, password);
  storageRefused = false;
  await forgetRefusal();
  if (before?.isSameStorage(connection) != true) await _forgetLastStorage();
  refreshUIAfterLoginChange();
}

// Makes Google Drive the storage of a user who has just signed in to Google. Does nothing when it is the storage.
Future<void> useGoogleDriveStorage() async {
  if (googleSignInConnectsStorage) return;
  await stopRunningSync();
  await fileUploads.stop();
  await saveGoogleDriveConnection();
  await _forgetLastStorage();
  refreshUIAfterLoginChange();
}

// Opens the form of a WebDAV server, filled in with the connection in use. Returns whether the user connected it.
Future<bool> connectToWebDav(BuildContext context) async {
  if (await checkLockedFeatureIfInDemoMode(context) == false) return false;
  StorageConnection? current = storageConnection;
  dynamic connected = await pushRoute(
    context,
    WebDavPage(current: current?.kind == StorageKind.webDav ? current : null),
  );
  return connected == true;
}

// Connects the storage that the user picked, and syncs with it. Another storage stays in use until this one works.
Future<void> pickStorage(BuildContext context, StorageKind kind) async {
  switch (kind) {
    case StorageKind.googleDrive:
      await signInAndSync(context, next: () {});
    case StorageKind.webDav:
      if (await connectToWebDav(context)) await syncNewStorage(liveContext(context));
  }
}

// Syncs with the storage that the user has just connected, and backs up to it.
Future<void> syncNewStorage(BuildContext context) async {
  loadingIndeterminateKey.currentState?.setVisibility(true);
  try {
    if (await confirmSyncAfterRestore(liveContext(context))) await syncData(liveContext(context));
    loadingIndeterminateKey.currentState?.setVisibility(true);
    await createBackupInBackground(liveContext(context));
  } catch (e) {
    print("Error syncing with the new storage: " + errorForLog(e));
  } finally {
    loadingIndeterminateKey.currentState?.setVisibility(false);
  }
  unawaited(fileUploads.run(interactive: !isGoogleDriveStorage));
  // The sync brings the rows of the files that another device has copied already.
  await offerFilesInDrive(liveContext(context));
}

// Lets the user enter the password again, after the storage has refused the one that Cashcaval has.
Future<void> reconnectStorage(BuildContext context) async {
  if (await connectToWebDav(context)) await syncNewStorage(liveContext(context));
}

// Tells why Android is about to ask for nearby devices. Returns whether the user wants to go on.
Future<bool> explainLocalNetwork(BuildContext context) async =>
    await openPopup(
      context,
      icon: appStateSettings["outlinedIcons"] ? Icons.lan_outlined : Icons.lan_rounded,
      title: "local-network-title".tr(),
      description: "local-network-description".tr(),
      onCancel: () => popRoute(context),
      onCancelLabel: "cancel".tr(),
      onSubmit: () => popRoute(context, true),
      onSubmitLabel: "continue".tr(),
    ) ==
    true;

// Asks for the permission to reach the storage in the local network, and then syncs.
Future<void> allowLocalNetwork(BuildContext context) async {
  StorageConnection? connection = storageConnection;
  if (connection == null) return;
  String host = Uri.parse(connection.address).host;
  if (!await mayReachHost(host, explain: () => explainLocalNetwork(liveContext(context)))) return;
  await syncNewStorage(liveContext(context));
}

// Asks, and then stops sync and cloud backups to a storage other than Google Drive. Its files stay.
Future<void> askToDisconnectStorage(BuildContext context) async {
  StorageConnection? connection = storageConnection;
  if (connection == null) return;
  dynamic confirmed = await openPopup(
    context,
    icon: appStateSettings["outlinedIcons"] ? Icons.cloud_off_outlined : Icons.cloud_off_rounded,
    title: "disconnect-storage".tr(args: [connection.label]),
    subtitle: connection.place,
    description: "disconnect-storage-description".tr(),
    onCancel: () => popRoute(context),
    onCancelLabel: "cancel".tr(),
    onSubmit: () => popRoute(context, true),
    onSubmitLabel: "disconnect".tr(),
  );
  if (confirmed != true) return;
  await stopRunningSync();
  await fileUploads.stop();
  await deleteStorageConnection();
  await _forgetLastStorage();
  refreshUIAfterLoginChange();
}

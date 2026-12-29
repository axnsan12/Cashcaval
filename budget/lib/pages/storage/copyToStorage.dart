import 'package:budget/functions.dart';
import 'package:budget/pages/storage/storageFlow.dart';
import 'package:budget/struct/cashewAttachments.dart' show canPickDriveFiles;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/files/driveFilesLeft.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/files/filesCopy.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/driveFileStorage.dart';
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/storage/storageCopy.dart';
import 'package:budget/struct/storage/storageErrorText.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/cashewAttachmentsAccess.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Offers to copy the cloud backups and the files when the user changes the storage (ST-11, ST-12). All of it happens while
// the old storage is still in use, so the end of the app in the middle of it leaves everything as it was. A user who has
// changed the storage already can copy the files that are still in Google Drive (ST-14, ST-15).

IconData _icon(IconData outlined, IconData rounded) => appStateSettings["outlinedIcons"] == true ? outlined : rounded;

// How a storage is named where another one of the same kind can stand next to it.
String _nameOf(StorageConnection storage) =>
    storage.kind == StorageKind.googleDrive ? storage.label : storage.place;

String fileCountText(int count) => count == 1 ? "file-count-one".tr() : "file-count".tr(args: [count.toString()]);

// Merges what the other devices have written to the storage in use, for the last time.
Future<void> _syncBeforeChange(BuildContext context) async {
  // The user hasn't said yet whether to sync a restored backup.
  if (sharedPreferences.getBool(askBeforeSyncPreference) == true) return;
  try {
    await syncData(context, quiet: true, byUser: true);
  } catch (e) {
    print("Error syncing before the change of the storage: " + errorForLog(e));
  }
}

// Offers to copy the backups and the files of the storage in use to the one that takes its place, which `open` opens.
// Returns false when the user wants to keep the storage in use, also without a question once `isWanted` returns false.
// The caller pauses the uploads until the storage has changed, so that no file goes to the old one meanwhile.
Future<bool> offerToCopy(
  BuildContext context, {
  required StorageConnection to,
  required Future<FileStorage> Function() open,
  bool Function() isWanted = _always,
}) async {
  if (!isWanted()) return false;
  StorageConnection? from = storageConnection;
  if (from == null || from.isSameStorage(to)) return true;
  // With sync and automatic backups off, the app doesn't sign in to Google at its start.
  if (!isStorageReady && !await restoreGoogleAccount([...googleBaseScopes])) return true;
  FileStorage? source, target;
  _CopyJob? job;
  try {
    while (true) {
      Object? failure;
      try {
        if (job == null) {
          FileStorage opened = target ?? await copyStep(open, whileReading: false);
          target = opened;
          List<CopyItem> backups = await backupsToCopy(
            (await copyStep(() => listCloudBackups(), whileReading: true)).$1,
            opened,
          );
          await _syncBeforeChange(liveContext(context));
          source ??= await copyStep(() => openStorage(interactive: true), whileReading: true);
          Future<FilesCopy> compare() => FilesCopy.prepare(
                database,
                from: source!,
                fromPlace: from.place,
                to: opened,
                toPlace: to.place,
              );
          FilesCopy files = await compare();
          if (!isWanted()) return false;
          _CopyJob found = _CopyJob(files, backups);
          if (found.copy.count == 0) {
            await files.finish();
            return true;
          }
          bool? accepted = await _askToCopy(liveContext(context), found, from: from, to: to);
          // The answer counts for the files in Google Drive, so the app doesn't ask about them again.
          if (accepted != null && from.kind == StorageKind.googleDrive) {
            await sharedPreferences.setBool(_driveFilesOfferedPreference, true);
          }
          if (accepted != true) return accepted == false;
          if (await _giveAccess(liveContext(context), files)) found = _CopyJob(await compare(), backups);
          job = found;
        }
        loadingIndeterminateKey.currentState?.setVisibility(false);
        failure = await openCopyProgress(liveContext(context), job.copy);
        if (failure == true) await job.files.finish();
        if (failure is bool) return failure;
      } catch (e) {
        failure = e;
      }
      print("Error copying to another storage: " + _forLog(failure));
      if (!isWanted()) return false;
      StorageConnection failed = failure is StorageCopyException && !failure.whileReading ? to : from;
      switch (await _askAfterFailure(liveContext(context), failure, job?.copy, failed, canGoOn: true)) {
        case _AfterFailure.tryAgain:
          continue;
        case _AfterFailure.goOn:
          await job?.files.finish();
          return true;
        case null:
          return false;
      }
    }
  } finally {
    source?.close();
    target?.close();
  }
}

bool _always() => true;

// The files and the backups on their way. The files go first: the new storage gets a new backup right after the change,
// but nothing else brings the files there.
class _CopyJob {
  _CopyJob(this.files, List<CopyItem> backups)
      : backupCount = backups.length,
        copy = StorageCopy([...files.items, ...backups]);
  final FilesCopy files;
  final int backupCount;
  final StorageCopy copy;
}

// Lets the user give Cashcaval access to the files in Google Drive that it can't read, such as Cashew's. Returns whether
// they gave it to any.
Future<bool> _giveAccess(BuildContext context, FilesCopy files) async {
  if (files.pickable.isEmpty || !canPickDriveFiles) return false;
  loadingIndeterminateKey.currentState?.setVisibility(false);
  return await pickUnreadableDriveFiles(context, files.pickable) > 0;
}

// Returns whether to copy, or null when the user closed the question.
Future<bool?> _askToCopy(
  BuildContext context,
  _CopyJob job, {
  required StorageConnection from,
  required StorageConnection to,
}) async {
  loadingIndeterminateKey.currentState?.setVisibility(false);
  int fileCount = job.files.items.length;
  // Where Google's file picker runs, the next step asks for the files that it can help with.
  int outOfReach = job.files.unreadable.length - (canPickDriveFiles ? job.files.pickable.length : 0);
  dynamic answer = await openPopup(
    context,
    icon: _icon(Icons.drive_file_move_outlined, Icons.drive_file_move_rounded),
    title: "copy-to-question".tr(args: [to.label]),
    subtitle: [
      if (fileCount > 0) fileCountText(fileCount),
      if (job.backupCount > 0)
        job.backupCount == 1 ? "backup-count-one".tr() : "backup-count".tr(args: [job.backupCount.toString()]),
      megabytesText(context, job.copy.size),
    ].join(" · "),
    description: [
      "copy-from".tr(args: [_nameOf(from)]),
      if (outOfReach > 0) "files-no-access".tr(args: [fileCountText(outOfReach)]) + ".",
    ].join("\n\n"),
    onCancel: () => popRoute(context, false),
    onCancelLabel: "dont-copy".tr(),
    onSubmit: () => popRoute(context, true),
    onSubmitLabel: "copy".tr(),
  );
  return answer is bool ? answer : null;
}

String _forLog(Object? failure) => errorForLog(failure is StorageCopyException ? failure.cause : failure ?? "");

enum _AfterFailure { tryAgain, goOn }

// Tells which storage failed and why. Returns null when the user stops. With `canGoOn`, the storage can change without
// the rest. Signs in to Google before another try when Google asks for that.
Future<_AfterFailure?> _askAfterFailure(
  BuildContext context,
  Object? failure,
  StorageCopy? copy,
  StorageConnection failed, {
  required bool canGoOn,
}) async {
  loadingIndeterminateKey.currentState?.setVisibility(false);
  bool signIn = failure != null && needsGoogleSignIn(failure);
  dynamic answer = await openPopup(
    context,
    icon: _icon(Icons.error_outlined, Icons.error_rounded),
    title: copy == null || copy.copied == 0
        ? "nothing-copied".tr()
        : "partly-copied".tr(args: [copy.copied.toString(), copy.count.toString()]),
    subtitle: _nameOf(failed),
    description: storageErrorText(failure ?? ""),
    onCancel: () => popRoute(context),
    onCancelLabel: "cancel".tr(),
    onSubmit: () => popRoute(context, _AfterFailure.tryAgain),
    onSubmitLabel: (signIn ? "sign-in" : "try-again").tr(),
    onExtraLabel2: canGoOn ? "change-without-copying".tr() : null,
    onExtra2: canGoOn ? () => popRoute(context, _AfterFailure.goOn) : null,
  );
  if (signIn && answer == _AfterFailure.tryAgain) {
    try {
      await signInGoogle(drivePermissionsAttachments: true);
    } catch (e) {
      // signInGoogle has told the user why.
      return _askAfterFailure(liveContext(context), failure, copy, failed, canGoOn: canGoOn);
    }
  }
  return answer is _AfterFailure ? answer : null;
}

// SharedPreferences key of whether the user has been asked about the files in Google Drive.
const String _driveFilesOfferedPreference = "driveFilesOffered";

// Asks once whether to copy the files that are still in Google Drive, for a user of another storage (ST-15). Returns
// whether it asked.
Future<bool> offerFilesInDrive(BuildContext context) async {
  StorageConnection? connection = storageConnection;
  if (connection == null || isGoogleDriveStorage || appDataClosed || appStateSettings["previewDemo"] == true) return false;
  if (sharedPreferences.getBool(_driveFilesOfferedPreference) == true) return false;
  int count = await countFilesInDrive(database);
  if (count == 0) return false;
  if (!await untilInFront(liveContext(context))) return false;
  await sharedPreferences.setBool(_driveFilesOfferedPreference, true);
  BuildContext popupContext = liveContext(context);
  dynamic accepted = await openPopup(
    popupContext,
    icon: _icon(Icons.drive_file_move_outlined, Icons.drive_file_move_rounded),
    title: "copy-to-question".tr(args: [connection.label]),
    subtitle: fileCountText(count) + " · " + "google-drive".tr(),
    description: "files-in-drive-description".tr(),
    onCancel: () => popRoute(popupContext, false),
    onCancelLabel: "not-now".tr(),
    onSubmit: () => popRoute(popupContext, true),
    onSubmitLabel: "copy".tr(),
  );
  if (accepted == true) await copyFilesFromDrive(liveContext(context));
  return true;
}

// Copies the files that are still in Google Drive to the storage in use, after a sign-in to Google when that is needed.
Future<void> copyFilesFromDrive(BuildContext context) => fileUploads.whilePaused(() => _copyFilesFromDrive(context));

Future<void> _copyFilesFromDrive(BuildContext context) async {
  StorageConnection? to = storageConnection;
  if (to == null || to.kind == StorageKind.googleDrive) return;
  const StorageConnection from = StorageConnection.googleDrive();
  DriveFileStorage? source;
  FileStorage? target;
  FilesCopy? files;
  StorageCopy? copy;
  try {
    while (true) {
      Object? failure;
      try {
        loadingIndeterminateKey.currentState?.setVisibility(true);
        if (copy == null) {
          source ??= await copyStep(() async {
            await signInForDriveFiles();
            return await openDriveFolder(interactive: true);
          }, whileReading: true);
          target ??= await copyStep(() => openStorage(interactive: true), whileReading: false);
          Future<FilesCopy> compare() => FilesCopy.prepare(
                database,
                from: source!,
                fromPlace: from.place,
                to: target!,
                toPlace: to.place,
                adopt: true,
              );
          files = await compare();
          if (await _giveAccess(liveContext(context), files)) files = await compare();
          copy = StorageCopy(files.items);
        }
        loadingIndeterminateKey.currentState?.setVisibility(false);
        failure = copy.count == 0 ? true : await openCopyProgress(liveContext(context), copy);
      } catch (e) {
        // signInGoogle has told the user already.
        if (e is StorageCopyException && e.cause == "Error signing in") return;
        failure = e;
      }
      // What is copied stays copied, also when the user stops.
      await files?.finish();
      if (failure == true) {
        _showCopied(copy!, files!.unreadable.length);
        return;
      }
      if (failure is bool) return;
      print("Error copying files from Google Drive: " + _forLog(failure));
      StorageConnection failed = failure is StorageCopyException && !failure.whileReading ? to : from;
      if (await _askAfterFailure(liveContext(context), failure, copy, failed, canGoOn: false) == null) return;
    }
  } finally {
    loadingIndeterminateKey.currentState?.setVisibility(false);
    source?.close();
    target?.close();
    refreshUIAfterLoginChange();
  }
}

void _showCopied(StorageCopy copy, int unreadable) => openSnackbar(SnackbarMessage(
      title: "files-copied".tr(args: [fileCountText(copy.copied)]),
      description: unreadable == 0 ? null : "files-no-access".tr(args: [fileCountText(unreadable)]),
      icon: _icon(Icons.check_circle_outlined, Icons.check_circle_rounded),
    ));

// Runs a copy behind a popup with its progress. Returns true at its end, false when the user cancels, and the error when
// it fails.
Future<Object?> openCopyProgress(BuildContext context, StorageCopy copy) async => await openPopupCustom(
      context,
      title: "copying".tr(),
      barrierDismissible: false,
      child: CopyProgress(copy: copy),
    );

// The progress of the copy. Pops true at its end, false when the user cancels, and the error when it fails.
class CopyProgress extends StatefulWidget {
  const CopyProgress({required this.copy, super.key});

  final StorageCopy copy;

  @override
  State<CopyProgress> createState() => _CopyProgressState();
}

class _CopyProgressState extends State<CopyProgress> {
  bool stopped = false;

  @override
  void initState() {
    super.initState();
    copy();
  }

  @override
  void dispose() {
    stopped = true;
    super.dispose();
  }

  Future<void> copy() async {
    Object result;
    try {
      result = await widget.copy.run(
        shouldStop: () => stopped,
        onProgress: () {
          if (mounted) setState(() {});
        },
      );
    } catch (e) {
      result = e;
    }
    if (stopped || !mounted) return;
    // Another page or popup can have opened over this one, and popRoute closes the one in front.
    if (ModalRoute.of(context)?.isCurrent == false && !await untilInFront(context)) return;
    if (!stopped && mounted) popRoute(context, result);
  }

  void cancel() {
    if (stopped) return;
    stopped = true;
    popRoute(context, false);
  }

  @override
  Widget build(BuildContext context) {
    StorageCopy copy = widget.copy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: LinearProgressIndicator(
            minHeight: 6,
            value: copy.size == 0 ? null : copy.copiedSize / copy.size,
          ),
        ),
        const SizedBox(height: 12),
        TextFont(
          text: "labels-count-of".tr(args: [copy.copied.toString(), copy.count.toString()]) +
              " · " +
              megabytesText(context, copy.size),
          fontSize: 14,
          maxLines: 3,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 15),
        Button(
          label: "cancel".tr(),
          expandedLayout: true,
          color: Theme.of(context).colorScheme.tertiaryContainer,
          textColor: Theme.of(context).colorScheme.onTertiaryContainer,
          onTap: cancel,
        ),
      ],
    );
  }
}

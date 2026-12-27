import 'package:budget/functions.dart';
import 'package:budget/pages/storage/storageFlow.dart';
import 'package:budget/struct/cloudBackups.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/backupCopy.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Offers to copy the cloud backups when the user changes the storage (ST-11, ST-12). All of it happens while the old
// storage is still in use, so the end of the app in the middle of it leaves everything as it was.

// How a storage is named where another one of the same kind can stand next to it.
String _nameOf(StorageConnection storage) =>
    storage.kind == StorageKind.googleDrive ? storage.label : storage.place;

// Merges what the other devices have written to the storage in use, for the last time.
Future<void> _syncBeforeChange(BuildContext context) async {
  // The user hasn't said yet whether to sync a restored backup.
  if (sharedPreferences.getBool(askBeforeSyncPreference) == true) return;
  try {
    await syncData(context, quiet: true, byUser: true);
  } catch (e) {
    print("Error syncing before the change of the storage: " + e.toString());
  }
}

// Offers to copy the backups of the storage in use to the one that takes its place, which `open` opens. Returns false
// when the user wants to keep the storage in use.
Future<bool> offerToCopyBackups(
  BuildContext context, {
  required StorageConnection to,
  required Future<FileStorage> Function() open,
}) async {
  StorageConnection? from = storageConnection;
  if (from == null || from.isSameStorage(to)) return true;
  // With sync and automatic backups off, the app doesn't sign in to Google at its start.
  if (!isStorageReady && !await restoreGoogleAccount([...googleBaseScopes])) return true;
  FileStorage? target;
  BackupCopy? copy;
  try {
    while (true) {
      Object? failure;
      try {
        if (copy == null) {
          target ??= await _openTarget(open);
          copy = await BackupCopy.prepare(await _backupsInUse(), target);
          await _syncBeforeChange(liveContext(context));
          if (copy.count == 0) return true;
          bool? accepted = await _askToCopy(liveContext(context), copy, from: from, to: to);
          if (accepted != true) return accepted == false;
        }
        loadingIndeterminateKey.currentState?.setVisibility(false);
        failure = await openPopupCustom(
          liveContext(context),
          title: "copying-backups".tr(),
          barrierDismissible: false,
          child: CopyBackupsProgress(copy: copy),
        );
        if (failure is bool) return failure;
      } catch (e) {
        failure = e;
      }
      print("Error copying backups: " + failure.toString());
      StorageConnection failed = failure is BackupCopyException && !failure.whileReading ? to : from;
      switch (await _askAfterFailure(liveContext(context), failure, copy, failed)) {
        case _AfterFailure.tryAgain:
          continue;
        case _AfterFailure.goOn:
          return true;
        case null:
          return false;
      }
    }
  } finally {
    target?.close();
  }
}

Future<FileStorage> _openTarget(Future<FileStorage> Function() open) async {
  try {
    return await open();
  } catch (e) {
    throw BackupCopyException(e, whileReading: false);
  }
}

Future<List<CloudBackup>> _backupsInUse() async {
  try {
    return (await listCloudBackups()).$1;
  } catch (e) {
    throw BackupCopyException(e, whileReading: true);
  }
}

// Returns whether to copy, or null when the user closed the question.
Future<bool?> _askToCopy(
  BuildContext context,
  BackupCopy copy, {
  required StorageConnection from,
  required StorageConnection to,
}) async {
  loadingIndeterminateKey.currentState?.setVisibility(false);
  dynamic answer = await openPopup(
    context,
    icon: appStateSettings["outlinedIcons"] ? Icons.drive_file_move_outlined : Icons.drive_file_move_rounded,
    title: "copy-backups-question".tr(args: [to.label]),
    subtitle: (copy.count == 1 ? "backup-count-one".tr() : "backup-count".tr(args: [copy.count.toString()])) +
        " · " +
        megabytesText(context, copy.size),
    description: (from.kind == StorageKind.googleDrive ? "copy-backups-from-drive" : "copy-backups-from")
        .tr(args: [_nameOf(from)]),
    onCancel: () => popRoute(context, false),
    onCancelLabel: "dont-copy".tr(),
    onSubmit: () => popRoute(context, true),
    onSubmitLabel: "copy".tr(),
  );
  return answer is bool ? answer : null;
}

enum _AfterFailure { tryAgain, goOn }

// Tells which storage failed and why. Returns null when the user wants to keep the storage in use.
Future<_AfterFailure?> _askAfterFailure(
  BuildContext context,
  Object? failure,
  BackupCopy? copy,
  StorageConnection failed,
) async {
  loadingIndeterminateKey.currentState?.setVisibility(false);
  dynamic answer = await openPopup(
    context,
    icon: appStateSettings["outlinedIcons"] ? Icons.error_outlined : Icons.error_rounded,
    title: copy == null || copy.copied == 0
        ? "backups-not-copied".tr()
        : "backups-partly-copied".tr(args: [copy.copied.toString(), copy.count.toString()]),
    subtitle: _nameOf(failed),
    description: failure.toString(),
    onCancel: () => popRoute(context),
    onCancelLabel: "cancel".tr(),
    onSubmit: () => popRoute(context, _AfterFailure.tryAgain),
    onSubmitLabel: "try-again".tr(),
    onExtraLabel2: "change-without-copying".tr(),
    onExtra2: () => popRoute(context, _AfterFailure.goOn),
  );
  return answer is _AfterFailure ? answer : null;
}

// The progress of the copy. Pops true at its end, false when the user cancels, and the error when it fails.
class CopyBackupsProgress extends StatefulWidget {
  const CopyBackupsProgress({required this.copy, super.key});

  final BackupCopy copy;

  @override
  State<CopyBackupsProgress> createState() => _CopyBackupsProgressState();
}

class _CopyBackupsProgressState extends State<CopyBackupsProgress> {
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
    BackupCopy copy = widget.copy;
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

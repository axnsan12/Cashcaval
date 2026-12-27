import 'package:budget/pages/storage/copyToStorage.dart';
import 'package:budget/pages/storage/storageFlow.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/files/driveFilesLeft.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/files/knownFiles.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/moreIcons.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openAttachment.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/functions.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The widest that a list of storages gets, on a tablet or in the web app.
const double _choicesWidth = 420;

// A storage that the user can connect.
class StorageChoice extends StatelessWidget {
  const StorageChoice({required this.kind, required this.onTap, this.title, super.key});

  final StorageKind kind;
  final VoidCallback onTap;
  final String? title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 5),
      child: SettingsContainerOutlined(
        title: title ?? storageLabel(kind),
        description: kind == StorageKind.webDav ? "webdav-servers".tr() : null,
        icon: kind == StorageKind.googleDrive ? MoreIcons.google : storageIcon(kind),
        isWideOutlined: true,
        verticalPadding: 16,
        horizontalPadding: 16,
        onTap: onTap,
      ),
    );
  }
}

// The storages that a user can change to: another server of the kind in use, or another kind.
List<StorageKind> get storagesToChangeTo => [
      if (!isGoogleDriveStorage) StorageKind.googleDrive,
      StorageKind.webDav,
    ];

// Opens the storages to change to (ST-10). The storage in use stays until the new one is connected.
Future<void> openChangeStorageSheet(BuildContext context) async {
  dynamic kind = await openBottomSheet(
    context,
    Builder(
      builder: (context) => PopupFramework(
        title: "change-storage".tr(),
        subtitle: storageConnection?.kind == StorageKind.googleDrive ? storageConnection?.label : storageConnection?.place,
        child: Column(
          children: [
            for (StorageKind kind in storagesToChangeTo)
              StorageChoice(kind: kind, onTap: () => popRoute(context, kind)),
          ],
        ),
      ),
    ),
  );
  if (kind is StorageKind) await pickStorage(liveContext(context), kind);
}

// Asks for a storage when there is none, because attachments go where the backups go (ST-13). Returns whether there is one.
Future<bool> ensureStorageForFiles(BuildContext context) async {
  if (storageConnection != null) return true;
  dynamic kind = await openBottomSheet(
    context,
    Builder(
      builder: (context) => PopupFramework(
        title: "storage".tr(),
        subtitle: "attachments-need-storage".tr(),
        child: Column(
          children: [
            for (StorageKind kind in StorageKind.values)
              StorageChoice(kind: kind, onTap: () => popRoute(context, kind)),
          ],
        ),
      ),
    ),
  );
  if (kind is StorageKind) await pickStorage(liveContext(context), kind);
  return storageConnection != null;
}

// The buttons below the storage in use: one to change it, and one to leave it.
class StorageButtons extends StatelessWidget {
  const StorageButtons({required this.leaveLabel, required this.onLeave, super.key});

  final String leaveLabel;
  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 10,
      runSpacing: 10,
      children: [
        for (var (String label, VoidCallback onTap) in [
          ("change-storage".tr(), () => openChangeStorageSheet(context)),
          (leaveLabel, onLeave),
        ])
          IntrinsicWidth(
            child: Button(
              label: label,
              onTap: onTap,
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 17, vertical: 12),
              fontSize: 15,
            ),
          ),
      ],
    );
  }
}

// Data Backup without a storage (ST-01): the storages to pick from.
class StorageChoices extends StatelessWidget {
  const StorageChoices({super.key});

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: _choicesWidth),
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 25),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 4, bottom: 6),
              child: TextFont(
                text: "storage".tr(),
                fontSize: 15,
                fontWeight: FontWeight.bold,
                textColor: Theme.of(context).colorScheme.primary,
              ),
            ),
            for (StorageKind kind in StorageKind.values)
              StorageChoice(kind: kind, onTap: () => pickStorage(context, kind)),
            const SizedBox(height: 15),
            const WaitingFilesRow(),
          ],
        ),
      ),
    );
  }
}

// The top of Data Backup with a storage other than Google Drive (ST-02): where it is, and the buttons for it.
class ConnectedStorageHeader extends StatelessWidget {
  const ConnectedStorageHeader({required this.connection, super.key});

  final StorageConnection connection;

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsetsDirectional.all(22),
            decoration: BoxDecoration(color: colors.primary, shape: BoxShape.circle),
            child: Icon(storageIcon(connection.kind), size: 48, color: colors.onPrimary),
          ),
          const SizedBox(height: 10),
          TextFont(
            text: connection.label,
            textAlign: TextAlign.center,
            fontSize: 25,
            fontWeight: FontWeight.bold,
          ),
          const SizedBox(height: 2),
          TextFont(text: connection.place, textAlign: TextAlign.center, fontSize: 15, maxLines: 4),
          const SizedBox(height: 2),
          TextFont(
            text: connection.user,
            textAlign: TextAlign.center,
            fontSize: 14,
            maxLines: 2,
            textColor: storageSecondaryText(context),
          ),
          const SizedBox(height: 15),
          StorageButtons(leaveLabel: "disconnect".tr(), onLeave: () => askToDisconnectStorage(context)),
        ],
      ),
    );
  }
}

// The files that wait on this device for their upload, and why (ST-14). A tap tries again, or first asks for what the
// storage lacks: the password or the permission for the local network. Shows nothing without any.
class WaitingFilesRow extends StatelessWidget {
  const WaitingFilesRow({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([fileUploads, loginChanges]),
      builder: (context, _) {
        int count = fileUploads.waiting.length;
        if (count == 0) return const SizedBox.shrink();
        Object? problem = fileUploads.problem;
        return Padding(
          padding: const EdgeInsetsDirectional.only(start: 18, end: 18, bottom: 10),
          child: SettingsContainerOutlined(
            key: const ValueKey("waiting-files"),
            title: count == 1 ? "file-waits-count-one".tr() : "file-waits-count".tr(args: [count.toString()]),
            description: storageConnection == null
                ? "file-waits-no-storage".tr()
                : fileUploads.current != null
                    ? uploadingText()
                    : problem == null
                        ? null
                        : problem is StorageException && problem.problem == StorageProblem.needsUser
                            ? "tap-to-upload".tr()
                            : uploadProblemText(problem),
            icon: appStateSettings["outlinedIcons"] ? Icons.cloud_upload_outlined : Icons.cloud_upload_rounded,
            isWideOutlined: true,
            onTap: () => switch (problem) {
              StorageException(problem: StorageProblem.refused) => reconnectStorage(context),
              StorageException(problem: StorageProblem.localNetworkDenied) => allowLocalNetwork(context),
              _ => fileUploads.run(interactive: true),
            },
          ),
        );
      },
    );
  }
}

// Google Drive while another storage is in use: how many files are still there alone, and the account that the user is
// signed in to. A tap offers to copy the files and to log out. Shows nothing without files and without an account.
class DriveFilesRow extends StatefulWidget {
  const DriveFilesRow({super.key});

  @override
  State<DriveFilesRow> createState() => _DriveFilesRowState();
}

class _DriveFilesRowState extends State<DriveFilesRow> {
  int count = 0;

  @override
  void initState() {
    super.initState();
    loginChanges.addListener(countFiles);
    knownFiles.addListener(countFiles);
    countFiles();
  }

  @override
  void dispose() {
    loginChanges.removeListener(countFiles);
    knownFiles.removeListener(countFiles);
    super.dispose();
  }

  // Runs after a change of the storage, too, so it always draws the row again.
  Future<void> countFiles() async {
    int found = isGoogleDriveStorage || appDataClosed ? 0 : await countFilesInDrive(database);
    if (mounted) setState(() => count = found);
  }

  bool get isSignedIn => appStateSettings["hasSignedIn"] == true;

  // How many files there are, and the account.
  String get description {
    String email = isSignedIn ? (appStateSettings["currentUserEmail"] ?? "").toString() : "";
    return [if (count > 0) fileCountText(count), if (email != "") email].join(" · ");
  }

  Future<void> open(BuildContext context) async {
    dynamic choice = await openPopup(
      context,
      icon: MoreIcons.google_drive,
      iconScale: 0.9,
      title: "google-drive".tr(),
      subtitle: count > 0 ? fileCountText(count) : description,
      description: count == 0 ? null : "files-in-drive-description".tr(),
      onCancel: () => popRoute(context),
      onCancelLabel: "cancel".tr(),
      onSubmit: () => popRoute(context, count > 0 ? "copy" : "logout"),
      onSubmitLabel: count > 0 ? "copy-to".tr(args: [storageConnection!.label]) : "logout".tr(),
      onExtraLabel2: count > 0 && isSignedIn ? "logout".tr() : null,
      onExtra2: count > 0 && isSignedIn ? () => popRoute(context, "logout") : null,
    );
    if (choice == "logout") await signOutGoogle();
    if (choice == "copy") await copyFilesFromDrive(liveContext(context));
  }

  @override
  Widget build(BuildContext context) {
    if (isGoogleDriveStorage || storageConnection == null || (count == 0 && !isSignedIn)) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
      child: SettingsContainerOutlined(
        key: const ValueKey("drive-files"),
        title: "google-drive".tr(),
        description: description,
        icon: MoreIcons.google_drive,
        iconScale: 0.87,
        isWideOutlined: true,
        onTap: () => open(context),
      ),
    );
  }
}

import 'package:budget/pages/storage/storageFlow.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/moreIcons.dart';
import 'package:budget/widgets/navigationFramework.dart';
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
            StorageChoice(
              kind: StorageKind.googleDrive,
              onTap: () => signInAndSync(context, next: () {}),
            ),
            StorageChoice(
              kind: StorageKind.webDav,
              onTap: () async {
                if (await connectToWebDav(context)) await syncNewStorage(liveContext(context));
              },
            ),
          ],
        ),
      ),
    );
  }
}

// The top of Data Backup with a storage other than Google Drive (ST-02): where it is, and Disconnect.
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
          IntrinsicWidth(
            child: Button(
              label: "disconnect".tr(),
              onTap: () => askToDisconnectStorage(context),
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 17, vertical: 12),
              fontSize: 15,
            ),
          ),
        ],
      ),
    );
  }
}

// The Google account that holds the attachments while another storage is in use. Shown for a user who is signed in to
// one, because Data Backup is where they log out.
class AttachmentsAccountRow extends StatelessWidget {
  const AttachmentsAccountRow({super.key});

  Future<void> askToLogOut(BuildContext context) async {
    dynamic confirmed = await openPopup(
      context,
      icon: MoreIcons.google_drive,
      iconScale: 0.9,
      title: "google-drive".tr(),
      subtitle: appStateSettings["currentUserEmail"],
      description: "logout-attachments-description".tr(),
      onCancel: () => popRoute(context),
      onCancelLabel: "cancel".tr(),
      onSubmit: () => popRoute(context, true),
      onSubmitLabel: "logout".tr(),
    );
    if (confirmed == true) await signOutGoogle();
  }

  @override
  Widget build(BuildContext context) {
    String email = (appStateSettings["currentUserEmail"] ?? "").toString();
    if (isGoogleDriveStorage || appStateSettings["hasSignedIn"] != true) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
      child: SettingsContainerOutlined(
        title: "google-drive".tr(),
        description: "attachments".tr() + (email == "" ? "" : " · " + email),
        icon: MoreIcons.google_drive,
        iconScale: 0.87,
        isWideOutlined: true,
        onTap: () => askToLogOut(context),
      ),
    );
  }
}

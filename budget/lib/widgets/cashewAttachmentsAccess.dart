import 'package:budget/database/tables.dart';
import 'package:drift/drift.dart' show QueryRow;
import 'package:budget/functions.dart';
import 'package:budget/struct/cashewAttachments.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:googleapis/drive/v3.dart' as drive;

// The notes that hold a Google Drive link.
Future<List<String>> notesWithDriveLinks() async => [
  for (QueryRow row
      in await database
          .customSelect(
            "SELECT note FROM transactions "
            "WHERE note LIKE '%drive.google.com%' OR note LIKE '%docs.google.com%'",
          )
          .get())
    row.read<String>("note"),
];

Future<drive.DriveApi> _driveApi() async =>
    drive.DriveApi(GoogleAuthClient(await googleAuthHeaders()));

// Opens Google's file picker for the given files, in batches, after the user confirms. Returns how many
// of them Cashcaval can read afterwards.
Future<int> pickUnreadableDriveFiles(
  BuildContext context,
  List<String> unreadable,
) async {
  dynamic confirmed = await openPopup(
    context,
    title: "cashew-attachments".tr(),
    description: "cashew-attachments-pick-description".tr(
      args: [unreadable.length.toString()],
    ),
    icon: appStateSettings["outlinedIcons"]
        ? Icons.attach_file_outlined
        : Icons.attach_file_rounded,
    onSubmit: () => popRoute(context, true),
    onSubmitLabel: "continue".tr(),
    onCancel: () => popRoute(context, false),
    onCancelLabel: "cancel".tr(),
  );
  if (confirmed != true) return 0;
  Set<String> picked = {};
  for (List<String> batch in drivePickerBatches(unreadable)) {
    List<String> result = await pickDriveFiles(batch);
    if (result.isEmpty) break;
    picked.addAll(result);
  }
  if (picked.isEmpty) return 0;
  List<String> stillUnreadable = await unreadableDriveFiles(
    unreadable,
    driveReadCheck(await _driveApi()),
  );
  return unreadable.length - stillUnreadable.length;
}

// Finds the Drive files linked in notes that Cashcaval cannot read, such as Cashew's attachments, and lets
// the user grant access to them in Google's file picker.
Future<void> grantCashewAttachmentAccess(BuildContext context) async {
  if (!await ensureDriveFileAccess(interactive: true)) return;
  dynamic unreadable = await openLoadingPopupTryCatch(() async {
    List<String> ids = driveFileIdsInNotes(await notesWithDriveLinks());
    return await unreadableDriveFiles(ids, driveReadCheck(await _driveApi()));
  });
  if (unreadable is! List<String>) return;
  if (unreadable.isEmpty) {
    openSnackbar(
      SnackbarMessage(
        title: "cashew-attachments-all-readable".tr(),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.check_circle_outlined
            : Icons.check_circle_rounded,
      ),
    );
    return;
  }
  int granted = await pickUnreadableDriveFiles(context, unreadable);
  openSnackbar(
    SnackbarMessage(
      title: "cashew-attachments-granted".tr(
        args: [granted.toString(), unreadable.length.toString()],
      ),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.attach_file_outlined
          : Icons.attach_file_rounded,
    ),
  );
}

class CashewAttachmentsAccess extends StatelessWidget {
  const CashewAttachmentsAccess({super.key});

  @override
  Widget build(BuildContext context) {
    if (!canPickDriveFiles) return SizedBox.shrink();
    return SettingsContainer(
      onTap: () => grantCashewAttachmentAccess(context),
      title: "cashew-attachments".tr(),
      description: "cashew-attachments-description".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.attach_file_outlined
          : Icons.attach_file_rounded,
    );
  }
}

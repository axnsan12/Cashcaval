import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/cashewAttachments.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';

// A database file the user picked: its name and its contents.
class PickedDatabaseFile {
  const PickedDatabaseFile(this.name, this.bytes);
  final String name;
  final Uint8List bytes;
}

// Asks for a file with the system's file picker. Returns null when the user cancels.
Future<PickedDatabaseFile?> pickDatabaseFile() async {
  // Avoid using a file filter: PlatformException(FilePicker, Unsupported filter....
  PlatformFile? pickedFile = await FilePicker.pickFile();
  if (pickedFile == null) return null;
  return PickedDatabaseFile(pickedFile.name, await pickedFile.readAsBytes());
}

// Asks for a backup with pickFile, by default the system's file picker, and replaces the database with
// it. Returns the file's name, or null when the user picked nothing. Throws the problem's message when
// the file is not a backup Cashcaval can import.
Future<String?> importDBFileFromDevice(
  BuildContext context, {
  Future<PickedDatabaseFile?> Function() pickFile = pickDatabaseFile,
}) async {
  PickedDatabaseFile? pickedFile = await pickFile();
  if (pickedFile == null) {
    openSnackbar(SnackbarMessage(
      title: "error-importing".tr(),
      description: "no-file-selected".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.warning_outlined
          : Icons.warning_rounded,
    ));
    return null;
  }

  String fileName = pickedFile.name;
  if (fileName.endsWith('.sql') == false &&
      fileName.endsWith('.sqlite') == false) {
    openSnackbar(SnackbarMessage(
      title: "import-warning".tr(),
      description: "import-warning-description".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.warning_outlined
          : Icons.warning_rounded,
    ));
  }

  Uint8List fileBytes = pickedFile.bytes;
  String? problem = databaseFileProblem(fileBytes);
  if (problem != null) throw (problem);

  await cancelAndPreventSyncOperation();
  await overwriteDefaultDB(fileBytes);
  await resetLanguageToSystem(context);
  await updateSettings("databaseJustImported", true,
      pagesNeedingRefresh: [], updateGlobalState: false);
  await updateSettings(
      cashewAttachmentsOfferSetting, isCashewDatabaseFile(fileBytes),
      pagesNeedingRefresh: [], updateGlobalState: false);
  return fileName;
}

Future importDB(BuildContext context, {ignoreOverwriteWarning = false}) async {
  dynamic result = ignoreOverwriteWarning == true
      ? true
      : await openPopup(
          context,
          icon: appStateSettings["outlinedIcons"]
              ? Icons.warning_outlined
              : Icons.warning_rounded,
          title: "data-overwrite-warning".tr(),
          description: "data-overwrite-warning-description".tr(),
          onCancel: () {
            popRoute(context, false);
          },
          onCancelLabel: "cancel".tr(),
          onSubmit: () {
            popRoute(context, true);
          },
          onSubmitLabel: "ok".tr(),
        );
  if (result == true) {
    await openPopup(
      context,
      icon: appStateSettings["outlinedIcons"]
          ? Icons.file_open_outlined
          : Icons.file_open_rounded,
      title: "select-backup-file".tr(),
      description: "select-backup-file-description".tr(),
      onSubmit: () {
        popRoute(context);
      },
      onSubmitLabel: "ok".tr(),
    );
    await openLoadingPopupTryCatch(
      () async {
        return await importDBFileFromDevice(context);
      },
      onSuccess: (result) {
        if (result != null)
          restartAppPopup(
            context,
            description: kIsWeb
                ? "refresh-required-to-load-backup".tr()
                : "restart-required-to-load-backup".tr(),
            // codeBlock: result.toString(),
          );
      },
    );
  }
}

class ImportDB extends StatelessWidget {
  const ImportDB({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainer(
      onTap: () async {
        await importDB(context);
      },
      title: "import-data-file".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.download_outlined
          : Icons.download_rounded,
    );
  }
}

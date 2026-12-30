import 'package:budget/database/tables.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/userFolders.dart';
import 'package:budget/widgets/exportCSV.dart';
import 'package:budget/widgets/folderField.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/util/saveFile.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'dart:async';

Future saveDBFileToDevice({
  required BuildContext boxContext,
  required String fileName,
  required UserFolder? folder,
}) async {
  try {
    await backupSettings();
  } catch (e) {
    print("Error creating settings entry in the db: " + e.toString());
  }

  return await saveFile(
    boxContext: boxContext,
    dataStore: await readDatabaseSnapshot(),
    dataString: null,
    fileName: fileName,
    successMessage: "backup-saved-success".tr(),
    errorMessage: "error-saving".tr(),
    folder: folder,
  );
}

// Saves the data file after the user confirms where it goes.
Future exportDB({required BuildContext boxContext}) async {
  String fileName =
      "cashcaval-" + cleanFileNameString(DateTime.now().toString()) + ".sql";
  await openSaveSheet(
    boxContext,
    title: "export-data-file".tr(),
    subtitle: fileName,
    saveLabel: "export".tr(),
    onSave: (folder) => saveDBFileToDevice(
        boxContext: boxContext, fileName: fileName, folder: folder),
  );
}

class ExportDB extends StatelessWidget {
  const ExportDB({super.key});

  @override
  Widget build(BuildContext context) {
    return Builder(builder: (boxContext) {
      return SettingsContainer(
        onTap: () async {
          await exportDB(boxContext: boxContext);
        },
        title: "export-data-file".tr(),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.upload_outlined
            : Icons.upload_rounded,
      );
    });
  }
}

import 'package:budget/database/tables.dart';
import 'package:budget/struct/cashewExport.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/userFolders.dart';
import 'package:budget/widgets/exportCSV.dart';
import 'package:budget/widgets/folderField.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/saveFile.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The text of the confirmation sheet: what the file is, and what Cashew's format leaves out.
String exportToCashewDescription(List<CashewExportStep> steps) {
  List<String> lost = [
    for (CashewExportStep step in steps)
      if (step.lostKey != null) step.lostKey!.tr(),
  ];
  if (lost.isEmpty) return "export-to-cashew-description".tr();
  return "export-to-cashew-description".tr() +
      "\n\n" +
      "export-to-cashew-lost".tr() +
      "\n" +
      lost.map((line) => "• " + line).join("\n");
}

// Saves a file that Cashew 6.x can import, after the user confirms what it leaves out.
Future exportToCashew({required BuildContext boxContext}) async {
  await openSaveSheet(
    boxContext,
    title: "export-to-cashew".tr(),
    child: TextFont(
      text: exportToCashewDescription(cashewExportSteps),
      fontSize: 15,
      maxLines: 100,
    ),
    saveLabel: "export".tr(),
    onSave: (folder) => _saveCashewFile(boxContext, folder),
  );
}

Future<void> _saveCashewFile(BuildContext boxContext, UserFolder? folder) async {
  try {
    await backupSettings();
  } catch (e) {
    print("Error creating settings entry in the db: " + e.toString());
  }
  await saveFile(
    boxContext: boxContext,
    dataStore: await readDatabaseSnapshot(transform: prepareCashewExport),
    dataString: null,
    fileName:
        "cashew-" + cleanFileNameString(DateTime.now().toString()) + ".sql",
    successMessage: "backup-saved-success".tr(),
    errorMessage: "error-saving".tr(),
    folder: folder,
  );
}

class ExportToCashew extends StatelessWidget {
  const ExportToCashew({super.key});

  @override
  Widget build(BuildContext context) {
    return Builder(
      builder: (boxContext) {
        return SettingsContainer(
          onTap: () => exportToCashew(boxContext: boxContext),
          title: "export-to-cashew".tr(),
          description: "export-to-cashew-subtitle".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.drive_file_move_outlined
              : Icons.drive_file_move_rounded,
        );
      },
    );
  }
}

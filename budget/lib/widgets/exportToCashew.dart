import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/cashewExport.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/exportCSV.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/util/saveFile.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The text of the confirmation popup: what the file is, and what Cashew's format leaves out.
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
  dynamic confirmed = await openPopup(
    boxContext,
    title: "export-to-cashew".tr(),
    description: exportToCashewDescription(cashewExportSteps),
    icon: appStateSettings["outlinedIcons"]
        ? Icons.drive_file_move_outlined
        : Icons.drive_file_move_rounded,
    onSubmit: () => popRoute(boxContext, true),
    onSubmitLabel: "export".tr(),
    onCancel: () => popRoute(boxContext, false),
    onCancelLabel: "cancel".tr(),
  );
  if (confirmed != true) return;
  await openLoadingPopupTryCatch(() async {
    try {
      await backupSettings();
    } catch (e) {
      print("Error creating settings entry in the db: " + e.toString());
    }
    DBFileInfo snapshot = await getCurrentDBFileInfo(
      transform: prepareCashewExport,
    );
    await saveFile(
      boxContext: boxContext,
      dataStore: List<int>.from(snapshot.dbFileBytes),
      dataString: null,
      fileName:
          "cashew-" + cleanFileNameString(DateTime.now().toString()) + ".sql",
      successMessage: "backup-saved-success".tr(),
      errorMessage: "error-saving".tr(),
    );
  });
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

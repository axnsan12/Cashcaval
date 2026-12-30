import 'package:budget/widgets/guidePictures/guidePictureParts.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Cashew's Import & Export page with Export Cashew Data File as the row to tap. The title and the rows
// carry the labels of Cashew 5.4.3 in each language. The icons and the order of the rows are those of
// Cashew 6.8.4, and the picture ends below the rows that look like the one to tap.
class CashewExportPicture extends StatelessWidget {
  const CashewExportPicture({super.key});

  @override
  Widget build(BuildContext context) {
    return GuidePicture(
      semanticLabel: "guide-cashew-export-picture".tr(),
      child: GuidePhoneFrame(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            GuideTitleBar(title: "cashew-import-and-export".tr()),
            GuideHeader(label: "spreadsheets".tr()),
            GuideRow(
                icon: Icons.file_present_rounded,
                label: "cashew-export-csv".tr()),
            GuideRow(
                icon: Icons.file_open_rounded, label: "cashew-import-csv".tr()),
            GuideRow(
                icon: Icons.table_chart_rounded,
                label: "cashew-import-google-sheet".tr()),
            GuideHeader(label: "backups".tr()),
            GuideRow(
              icon: Icons.upload_file_rounded,
              label: "cashew-export-data-file".tr(),
              highlighted: true,
            ),
            GuideRow(
                icon: Icons.sim_card_download_rounded,
                label: "cashew-import-data-file".tr()),
            SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}

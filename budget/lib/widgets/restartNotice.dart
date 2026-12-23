import 'package:budget/functions.dart';
import 'package:budget/struct/appRestart.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/localBackupsSettings.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Shows how a restore went, on the start after it: a snackbar that leads to the data from before, or
// the error.
void showRestartNotice(BuildContext context) {
  RestartNotice? notice = takeRestartNotice();
  if (notice == null) return;
  bool outlined = appStateSettings["outlinedIcons"] == true;
  if (notice.error != null) {
    openPopup(
      context,
      icon: outlined ? Icons.error_outlined : Icons.error_rounded,
      title: "backup-not-restored".tr(),
      description: "backup-not-restored-description".tr(),
      descriptionWidget: CodeBlock(text: notice.error!),
      onSubmit: () => popRoute(context),
      onSubmitLabel: "ok".tr(),
    );
    return;
  }
  openSnackbar(SnackbarMessage(
    title: "backup-restored".tr(),
    description: notice.keptEarlierData ? "earlier-data-kept".tr() : null,
    icon: outlined
        ? Icons.settings_backup_restore_outlined
        : Icons.settings_backup_restore_rounded,
    timeout: Duration(seconds: notice.keptEarlierData ? 8 : 4),
    onTap: notice.keptEarlierData
        ? () => openBottomSheet(navigatorKey.currentContext!, LocalBackupsPopup())
        : null,
  ));
}

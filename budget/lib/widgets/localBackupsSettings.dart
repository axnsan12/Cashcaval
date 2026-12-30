import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/localBackups.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/folderField.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/saveFile.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The settings entry that opens the local Data Recovery backups.
class LocalBackupsSettings extends StatelessWidget {
  const LocalBackupsSettings({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainer(
      onTap: () => openBottomSheet(context, LocalBackupsPopup()),
      title: "data-recovery".tr(),
      description: "data-recovery-description".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.restore_page_outlined
          : Icons.restore_page_rounded,
    );
  }
}

class LocalBackupsPopup extends StatefulWidget {
  const LocalBackupsPopup({super.key});

  @override
  State<LocalBackupsPopup> createState() => _LocalBackupsPopupState();
}

class _LocalBackupsPopupState extends State<LocalBackupsPopup> {
  List<LocalBackup>? backups;
  bool autoBackups = appStateSettings["autoBackupsLocalBackup"] == true;

  @override
  void initState() {
    super.initState();
    reload();
  }

  Future reload() async {
    List<LocalBackup> found = await getLocalBackups();
    if (mounted) setState(() => backups = found);
  }

  Future restore(LocalBackup backup) async {
    dynamic confirmed = await openPopup(
      context,
      icon: appStateSettings["outlinedIcons"]
          ? Icons.warning_outlined
          : Icons.warning_rounded,
      title: "data-overwrite-warning".tr(),
      description: "data-overwrite-warning-description".tr(),
      onSubmit: () => popRoute(context, true),
      onSubmitLabel: "restore".tr(),
      onCancel: () => popRoute(context, false),
      onCancelLabel: "cancel".tr(),
    );
    if (confirmed != true) return;
    await openLoadingPopupTryCatch(
      () async {
        String? problem = await restoreLocalBackup(backup);
        if (problem != null) throw (problem);
        await resetLanguageToSystem(context);
      },
      onSuccess: (_) => restartAppAfterDataChange(
          description: "restart-required-to-load-backup".tr()),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "data-recovery".tr(),
      subtitle: "data-recovery-description".tr(),
      hasPadding: false,
      child: Column(
        children: [
          SettingsContainerSwitch(
            title: "automatic-local-backups".tr(),
            icon: appStateSettings["outlinedIcons"]
                ? Icons.event_repeat_outlined
                : Icons.event_repeat_rounded,
            initialValue: autoBackups,
            onSwitched: (value) async {
              await updateSettings("autoBackupsLocalBackup", value,
                  updateGlobalState: false);
              setState(() => autoBackups = value);
            },
          ),
          if (autoBackups)
            SettingsContainerDropdown(
              title: "backup-frequency".tr(),
              description: "number-of-days".tr(),
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.schedule_outlined
                  : Icons.schedule_rounded,
              items: ["1", "2", "3", "7"],
              initial: (appStateSettings["autoBackupsFrequencyLocalBackup"] ?? 1)
                  .toString(),
              onChanged: (value) => updateSettings(
                  "autoBackupsFrequencyLocalBackup", int.parse(value),
                  updateGlobalState: false),
            ),
          SettingsContainerDropdown(
            title: "backup-limit".tr(),
            icon: Icons.format_list_numbered_rtl_outlined,
            items: ["3", "7", "14", "30"],
            initial:
                (appStateSettings["backupLimitLocalBackup"] ?? 7).toString(),
            onChanged: (value) async {
              await updateSettings("backupLimitLocalBackup", int.parse(value),
                  updateGlobalState: false);
              await deleteOldLocalBackups();
              reload();
            },
          ),
          SizedBox(height: 10),
          PopupPadding(
            child: Button(
              label: "back-up-now".tr(),
              expandedLayout: true,
              onTap: () async {
                await openLoadingPopupTryCatch(() => createLocalBackup());
                reload();
              },
            ),
          ),
          SizedBox(height: 10),
          if (backups != null && backups!.isEmpty)
            PopupPadding(
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(vertical: 10),
                child: TextFont(
                  text: "no-local-backups".tr(),
                  fontSize: 15,
                  textColor: getColor(context, "textLight"),
                ),
              ),
            ),
          for (LocalBackup backup in backups ?? [])
            Builder(
              builder: (boxContext) => SettingsContainer(
                key: ValueKey(backup.fileName),
                title: getWordedDateShort(backup.createdAt, includeYear: true) +
                    " " +
                    DateFormat.Hm().format(backup.createdAt),
                description: backup.reason == null
                    ? backup.fileName
                    : ("safety-snapshot-" + backup.reason!.name).tr() +
                        "\n" +
                        backup.fileName,
                icon: appStateSettings["outlinedIcons"]
                    ? Icons.storage_outlined
                    : Icons.storage_rounded,
                onTap: () => restore(backup),
                afterWidget: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: "export".tr(),
                      icon: Icon(appStateSettings["outlinedIcons"]
                          ? Icons.download_outlined
                          : Icons.download_rounded),
                      onPressed: () => askToSaveFile(
                        boxContext,
                        fileName: backup.fileName,
                        onSave: (folder) async => saveFile(
                          boxContext: boxContext,
                          dataStore: await backup.file.readAsBytes(),
                          dataString: null,
                          fileName: backup.fileName,
                          successMessage: "backup-downloaded-success".tr(),
                          errorMessage: "error-saving".tr(),
                          folder: folder,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: "delete".tr(),
                      icon: Icon(appStateSettings["outlinedIcons"]
                          ? Icons.delete_outlined
                          : Icons.delete_rounded),
                      onPressed: () async {
                        await backup.file.delete();
                        reload();
                      },
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

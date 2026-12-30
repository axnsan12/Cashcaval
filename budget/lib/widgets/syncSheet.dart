import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart' show schemaVersionGlobal;
import 'package:budget/functions.dart';
import 'package:budget/pages/aboutPage.dart' show AboutInfoBox;
import 'package:budget/pages/storage/storageFlow.dart' show megabytesText;
import 'package:budget/pages/storage/syncFailurePopup.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/sync/syncFile.dart';
import 'package:budget/struct/sync/syncState.dart';
import 'package:budget/struct/sync/syncTriggers.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/navigationSidebar.dart' show getTimeLastSynced;
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

// The sync sheet (docs/features/storage.md, ST-07 and ST-08): the switches, the devices that sync, and a button that
// syncs now. The devices are those that the last sync saw, so the sheet needs no connection.

Future<void> openSyncSheet(BuildContext context) async {
  loadSyncState();
  await openBottomSheet(context, const SyncSheet(), fullSnap: true);
}

class SyncSheet extends StatefulWidget {
  const SyncSheet({super.key, this.syncNow = _syncNow, this.removeDevice = removeSyncDevice});

  final Future<void> Function(BuildContext context) syncNow;
  // Returns whether the device was removed.
  final Future<bool> Function(BuildContext context, String device, {bool evenUnreadable}) removeDevice;

  static Future<void> _syncNow(BuildContext context) async {
    await runAllCloudFunctions(context, forceSignIn: true);
  }

  @override
  State<SyncSheet> createState() => _SyncSheetState();
}

class _SyncSheetState extends State<SyncSheet> {
  bool syncing = false;

  bool get syncOn => appStateSettings["backupSync"] == true;

  Future<void> run(Future<void> Function() action) async {
    if (syncing) return;
    setState(() => syncing = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => syncing = false);
    }
  }

  Future<void> askToRemove(String key, SyncedDevice device) async {
    if (device.schemaVersion > schemaVersionGlobal) {
      await openPopup(
        context,
        icon: appStateSettings["outlinedIcons"] ? Icons.system_update_outlined : Icons.system_update_rounded,
        title: "remove-device-newer-title".tr(),
        subtitle: syncDeviceLabel(device),
        description: "remove-device-newer".tr(),
        onSubmit: () => popRoute(context),
        onSubmitLabel: "ok".tr(),
      );
      return;
    }
    dynamic confirmed = await openPopup(
      context,
      icon: appStateSettings["outlinedIcons"] ? Icons.delete_outlined : Icons.delete_rounded,
      title: "remove-device-question".tr(),
      subtitle: syncDeviceLabel(device),
      description: device.unreadable
          ? "remove-device-unreadable".tr()
          : "remove-device-description".tr(args: [syncTimeText(device.writtenAt, inSentence: true)]),
      onCancel: () => popRoute(context),
      onCancelLabel: "cancel".tr(),
      onSubmit: () => popRoute(context, true),
      onSubmitLabel: "remove".tr(),
    );
    if (confirmed != true || !mounted) return;
    await run(() async {
      if (await widget.removeDevice(context, key, evenUnreadable: device.unreadable)) {
        openSnackbar(SnackbarMessage(
          title: "device-removed".tr(),
          description: syncDeviceLabel(device),
          icon: appStateSettings["outlinedIcons"] ? Icons.delete_outlined : Icons.delete_rounded,
        ));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SyncState?>(
      valueListenable: syncStateNotifier,
      builder: (context, state, _) {
        DateTime? lastSynced = getTimeLastSynced();
        List<MapEntry<String, SyncedDevice>> devices = [...?state?.devices.entries]
          ..sort((a, b) => a.key == state!.device
              ? -1
              : b.key == state.device
                  ? 1
                  : b.value.writtenAt.compareTo(a.value.writtenAt));
        return PopupFramework(
          title: "sync".tr(),
          subtitle: (storageConnection?.label ?? "") +
              (lastSynced == null ? "" : " · " + "last-sync-at".tr(args: [syncTimeText(lastSynced, inSentence: true)])),
          hasPadding: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingsContainerSwitch(
                onSwitched: (value) async {
                  await updateSettings("backupSync", value, pagesNeedingRefresh: [], updateGlobalState: false);
                  sidebarStateKey.currentState?.refreshState();
                  scheduleBackgroundSync();
                  if (mounted) setState(() {});
                },
                initialValue: syncOn,
                title: "sync-data".tr(),
                icon: appStateSettings["outlinedIcons"] ? Icons.cloud_sync_outlined : Icons.cloud_sync_rounded,
              ),
              AnimatedExpanded(
                expand: syncOn,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SettingsContainerSwitch(
                      onSwitched: (value) => updateSettings("syncEveryChange", value,
                          pagesNeedingRefresh: [], updateGlobalState: false),
                      initialValue: appStateSettings["syncEveryChange"] == true,
                      title: "sync-every-change".tr(),
                      icon: appStateSettings["outlinedIcons"] ? Icons.all_inbox_outlined : Icons.all_inbox_rounded,
                    ),
                    if (state?.failure case SyncFailure failure)
                      SettingsContainer(
                        key: const ValueKey("sync-failure"),
                        enableBorderRadius: true,
                        title: syncFailureTitle(failure),
                        description: failure.text,
                        descriptionColor: getColor(context, "warningOrange"),
                        icon: appStateSettings["outlinedIcons"] ? Icons.sync_problem_outlined : Icons.sync_problem_rounded,
                        onTap: () => openSyncFailure(context, failure),
                      ),
                    if (devices.isNotEmpty) SettingsHeader(title: "devices".tr()),
                    for (var MapEntry(:key, value: device) in devices)
                      SyncDeviceRow(
                        key: ValueKey(key),
                        device: device,
                        isThisDevice: key == state!.device,
                        onRemove: syncing ? null : () => askToRemove(key, device),
                      ),
                    const SizedBox(height: 10),
                    if (!kIsWeb)
                      AboutInfoBox(
                        title: "web-app".tr(),
                        link: "https://cashcaval.cvjd.me/",
                        color: appStateSettings["materialYou"]
                            ? Theme.of(context).colorScheme.secondaryContainer
                            : getColor(context, "lightDarkAccentHeavyLight"),
                        padding: const EdgeInsetsDirectional.only(
                          start: PopupFramework.sidePadding,
                          end: PopupFramework.sidePadding,
                          bottom: 12,
                        ),
                      ),
                    PopupPadding(
                      child: Button(
                        label: "sync-now".tr(),
                        expandedLayout: true,
                        loading: syncing,
                        disabled: syncing,
                        onTap: () => run(() => widget.syncNow(context)),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

String syncDeviceLabel(SyncedDevice device) => device.name == "" ? "unknown-device".tr() : device.name;

// When a device synced: the time for today, "Yesterday, 21:40", or the day.
String syncTimeText(DateTime time, {bool inSentence = false}) {
  DateTime now = DateTime.now();
  String clock = getWordedTime(navigatorKey.currentContext?.locale.toString(), time);
  int days = DateTime.utc(now.year, now.month, now.day).difference(DateTime.utc(time.year, time.month, time.day)).inDays;
  if (days == 0) return clock;
  if (days == 1) {
    String yesterday = "yesterday".tr();
    return "${inSentence ? yesterday.toLowerCase() : yesterday}, $clock";
  }
  return getWordedDateShort(time, showTodayTomorrow: false, includeYear: time.year != now.year);
}

class SyncDeviceRow extends StatelessWidget {
  const SyncDeviceRow({
    super.key,
    required this.device,
    required this.isThisDevice,
    required this.onRemove,
  });

  final SyncedDevice device;
  final bool isThisDevice;
  // Null while a sync runs.
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    String? problem = device.schemaVersion > schemaVersionGlobal
        ? "sync-device-newer".tr()
        : device.unreadable
            ? "sync-device-unreadable".tr()
            : null;
    String time = syncTimeText(device.writtenAt);
    String size = megabytesText(context, device.size);
    return SettingsContainer(
      title: syncDeviceLabel(device),
      description: isThisDevice
          ? "${"this-device".tr()} · $time"
          : problem ?? "$time · $size",
      descriptionColor: problem != null ? getColor(context, "warningOrange") : null,
      icon: switch (device.kind) {
        SyncDeviceKind.phone => outlined ? Icons.smartphone_outlined : Icons.smartphone_rounded,
        SyncDeviceKind.web => outlined ? Icons.language_outlined : Icons.language_rounded,
        SyncDeviceKind.computer => outlined ? Icons.computer_outlined : Icons.computer_rounded,
      },
      afterWidget: isThisDevice
          ? null
          : IgnorePointer(
              ignoring: onRemove == null,
              child: Opacity(
                opacity: onRemove == null ? 0.4 : 1,
                child: CustomPopupMenuButton(
                  showSingleItemInMenu: true,
                  buttonPadding: 8,
                  items: [
                    DropdownItemMenu(
                      id: "remove-device",
                      label: "remove-device".tr(),
                      icon: outlined ? Icons.delete_outlined : Icons.delete_rounded,
                      action: () => onRemove?.call(),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

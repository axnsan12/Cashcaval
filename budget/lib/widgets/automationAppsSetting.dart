import 'package:budget/functions.dart';
import 'package:budget/struct/automationReceiver.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/androidAppOnly.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

/// The Automation Apps switch (Android). On, the receiver accepts
/// `addTransaction` and `correctTotalBalance` links from other apps, such as
/// Tasker, and runs them without opening Cashcaval. Turning it on asks for
/// confirmation, because any app on the device can then send them.
class AutomationAppsSetting extends StatelessWidget {
  const AutomationAppsSetting({super.key});

  @override
  Widget build(BuildContext context) {
    if (isWebApp) {
      return AndroidAppOnlySetting(title: "automation-apps".tr(), icon: automationAppsIcon());
    }
    if (!automationReceiverSupported) return SizedBox.shrink();
    return SettingsContainerSwitch(
      title: "automation-apps".tr(),
      description: "automation-apps-description".tr(),
      initialValue: appStateSettings[automationReceiverSettingKey] == true,
      icon: automationAppsIcon(),
      onSwitched: (bool value) async {
        if (value) {
          dynamic confirmed = await openPopup(
            context,
            icon: automationAppsIcon(),
            title: "automation-apps-question".tr(),
            description: "automation-apps-warning".tr(),
            onCancelLabel: "cancel".tr(),
            onCancel: () => popRoute(context, false),
            onSubmitLabel: "allow".tr(),
            onSubmit: () => popRoute(context, true),
          );
          if (confirmed != true) return false;
        }
        await updateSettings(
          automationReceiverSettingKey,
          value,
          updateGlobalState: false,
        );
        await setAutomationReceiverEnabled(value);
        return true;
      },
    );
  }
}

IconData automationAppsIcon() => appStateSettings["outlinedIcons"]
    ? Icons.offline_bolt_outlined
    : Icons.offline_bolt_rounded;

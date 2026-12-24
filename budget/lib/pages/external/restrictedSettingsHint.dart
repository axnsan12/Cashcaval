import 'package:budget/struct/external/scan/scanBridge.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/guidePictures/restrictedSettingsPicture.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The hint for a switch in Android's settings that stays greyed out: on Android 13 and later an app
// installed from a file needs "Allow restricted settings" before it can get accessibility or
// notification access. A picture of the App info page shows where that is. The hint shows nothing where
// that can't apply (ScanServiceStatus.mayNeedRestrictedSettings). A page shows it only while the access
// is off.
class RestrictedSettingsHint extends StatefulWidget {
  const RestrictedSettingsHint({super.key});

  @override
  State<RestrictedSettingsHint> createState() => _RestrictedSettingsHintState();
}

class _RestrictedSettingsHintState extends State<RestrictedSettingsHint> {
  bool needed = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      ScanServiceStatus status = await scanBridge.status();
      if (mounted && status.mayNeedRestrictedSettings) setState(() => needed = true);
    } catch (_) {
      // Without an answer from Android the hint stays hidden.
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!needed) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(height: 8),
        TextFont(
          key: const ValueKey("restricted-settings-title"),
          text: "restricted-settings-title".tr(),
          fontSize: 14,
          fontWeight: FontWeight.bold,
          maxLines: 3,
        ),
        Padding(
          padding: const EdgeInsetsDirectional.only(top: 2, bottom: 8),
          child: TextFont(
            key: const ValueKey("restricted-settings-description"),
            text: "restricted-settings-description".tr(),
            fontSize: 13,
            maxLines: 10,
            textColor: externalSecondaryText(context),
          ),
        ),
        Center(child: const RestrictedSettingsPicture()),
        SizedBox(height: 10),
        Button(
          key: const ValueKey("restricted-settings-open-app-info"),
          label: "restricted-settings-open-app-info".tr(),
          expandedLayout: true,
          color: Theme.of(context).colorScheme.secondaryContainer,
          textColor: Theme.of(context).colorScheme.onSecondaryContainer,
          onTap: scanBridge.openAppDetails,
        ),
      ],
    );
  }
}

import 'package:budget/widgets/settingsContainers.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Whether the app runs in a browser. A test sets [webAppOverride] to see what the web shows.
bool get isWebApp => webAppOverride ?? kIsWeb;

@visibleForTesting
bool? webAppOverride;

/// A setting that the web app can't have, greyed and with the label "Android app only", so that a user of the web app
/// knows that it exists.
class AndroidAppOnlySetting extends StatelessWidget {
  const AndroidAppOnlySetting({
    required this.title,
    required this.icon,
    this.isOutlined = false,
    this.backgroundColor,
    super.key,
  });

  final String title;
  final IconData icon;
  // Draws it as a tile, as on the More page.
  final bool isOutlined;
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) => Opacity(
        opacity: 0.5,
        child: SettingsContainer(
          title: title,
          description: "android-app-only".tr(),
          icon: icon,
          isOutlined: isOutlined,
          // Keeps a tile about as high as the ones beside it, which have no second line.
          verticalPadding: isOutlined ? 7 : null,
          backgroundColor: backgroundColor,
        ),
      );
}

import 'package:budget/struct/sync/syncFile.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';

// Returns the name and the kind under which the other devices list this one. An Android phone goes by the name in its
// settings, which is the model until the user changes it. A browser goes by its name and the system it runs on.
Future<(String, SyncDeviceKind)> describeDevice() async {
  DeviceInfoPlugin plugin = DeviceInfoPlugin();
  try {
    if (kIsWeb) {
      WebBrowserInfo info = await plugin.webBrowserInfo;
      return (webDeviceName(info.browserName, info.userAgent ?? ""), SyncDeviceKind.web);
    }
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        AndroidDeviceInfo info = await plugin.androidInfo;
        return (info.name.trim() != "" ? info.name.trim() : info.model, SyncDeviceKind.phone);
      case TargetPlatform.iOS:
        return ((await plugin.iosInfo).modelName, SyncDeviceKind.phone);
      case TargetPlatform.macOS:
        return ((await plugin.macOsInfo).computerName, SyncDeviceKind.computer);
      case TargetPlatform.windows:
        return ((await plugin.windowsInfo).computerName, SyncDeviceKind.computer);
      default:
        return ((await plugin.linuxInfo).prettyName, SyncDeviceKind.computer);
    }
  } catch (e) {
    print("Error reading the name of the device: " + e.toString());
    return ("", kIsWeb ? SyncDeviceKind.web : SyncDeviceKind.phone);
  }
}

// Returns a name such as "Chrome on Windows".
String webDeviceName(BrowserName browser, String userAgent) {
  String name = switch (browser) {
    BrowserName.chrome => "Chrome",
    BrowserName.edge => "Edge",
    BrowserName.firefox => "Firefox",
    BrowserName.safari => "Safari",
    BrowserName.opera => "Opera",
    BrowserName.samsungInternet => "Samsung Internet",
    BrowserName.msie => "Internet Explorer",
    BrowserName.unknown => "",
  };
  // Phones name the system that they are built on too, so Android and iOS come first.
  String system = [
        ("Android", "Android"),
        ("iPhone", "iPhone"),
        ("iPad", "iPad"),
        ("CrOS", "ChromeOS"),
        ("Windows", "Windows"),
        ("Mac OS X", "macOS"),
        ("Linux", "Linux"),
      ].where((system) => userAgent.contains(system.$1)).firstOrNull?.$2 ??
      "";
  if (name == "" || system == "") return name + system;
  return "browser-on-system".tr(args: [name, system]);
}

import 'package:budget/widgets/importDB.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

// Talks to Cashew on Android through CashewApp.kt: whether it is installed, opening it, and picking
// the data file it exported.
const MethodChannel cashewAppChannel = MethodChannel("me.cvjd.cashcaval/cashew");

// Whether the first start shows the guide for moving from Cashew instead of the welcome pages. main()
// sets it before the app builds.
bool showMoveFromCashewGuide = false;

// Returns whether Cashew is installed. Only Android answers; every other platform returns false.
Future<bool> isCashewInstalled() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
  try {
    return await cashewAppChannel.invokeMethod<bool>("isCashewInstalled") ??
        false;
  } catch (e) {
    print("Error looking for Cashew: " + e.toString());
    return false;
  }
}

// Opens Cashew and returns whether it started.
Future<bool> openCashewApp() async {
  try {
    return await cashewAppChannel.invokeMethod<bool>("openCashew") ?? false;
  } catch (e) {
    print("Error opening Cashew: " + e.toString());
    return false;
  }
}

// Asks for Cashew's data file with the system's file picker, opened in Downloads, where Cashew saves
// it. Returns null when the user cancels. Falls back to file_picker, which doesn't start in Downloads,
// when this picker isn't available.
Future<PickedDatabaseFile?> pickCashewFileFromDownloads() async {
  Map<Object?, Object?>? picked;
  try {
    picked = await cashewAppChannel
        .invokeMapMethod<Object?, Object?>("pickFromDownloads");
  } on MissingPluginException {
    return await pickDatabaseFile();
  } on PlatformException catch (e) {
    if (e.code == "no_picker") return await pickDatabaseFile();
    rethrow;
  }
  if (picked == null) return null;
  return PickedDatabaseFile(
    picked["name"] as String? ?? "",
    picked["bytes"] as Uint8List,
  );
}

// Returns whether the first start shows the guide for moving from Cashew: before onboarding, on Android,
// with Cashew installed.
Future<bool> shouldShowMoveFromCashewGuide(
    Map<String, dynamic> settings) async {
  if (settings["hasOnboarded"] == true) return false;
  return await isCashewInstalled();
}

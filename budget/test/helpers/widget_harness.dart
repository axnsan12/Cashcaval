import 'dart:convert';
import 'dart:io';

import 'package:budget/struct/databaseGlobal.dart' show clientID;
import 'package:budget/colors.dart';
import 'package:budget/struct/ai/aiErrorLog.dart';
import 'package:budget/struct/ai/aiSettings.dart' show AiFeature, aiFeaturesSetting;
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/external/aiSuggestionStore.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart' show snackbarKey;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Loads Cashcaval's default settings into [appStateSettings], then applies
/// [overrides] on top.
///
/// Every AI feature is on, unlike in the app, so that the tests of what AI does
/// find its buttons. AI suggestions stay in memory: a widget test that reads their
/// file on the fake clock would never finish, and the next test would wait for it.
Future<void> loadTestSettings([
  Map<String, dynamic> overrides = const {},
]) async {
  appStateSettings = {
    ...await getDefaultPreferences(),
    aiFeaturesSetting: {for (AiFeature feature in AiFeature.values) feature.name: true},
    ...overrides,
  };
  if (aiSuggestionStore.storage is! MemorySuggestionStorage) {
    aiSuggestionStore = AiSuggestionStore(storage: MemorySuggestionStorage());
  }
  aiErrorLog = AiErrorLog(storage: MemorySuggestionStorage());
  // The app sets this device's ID when settings load.
  clientID = "test-device";
}

/// Wraps [child] in a MaterialApp with Cashcaval's light theme, so widgets that
/// read app colours from the theme can build.
Widget cashcavalTestApp(Widget child) {
  return MaterialApp(
    theme: getLightTheme(),
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );
}

/// Takes the app's snackbars off the screen at the end of a test: drops the
/// queued ones, stops the timeout of the one on screen, and pumps until it has
/// animated away. A snackbar opened inside `tester.runAsync` times out on a real
/// timer, so the test stops that timer instead of waiting for it.
Future<void> dismissSnackbars(WidgetTester tester) async {
  GlobalSnackbarState? snackbar = snackbarKey.currentState;
  if (snackbar != null) {
    snackbar.currentQueue.clear();
    snackbar.animateOut();
  }
  for (int i = 0; i < 10; i++) {
    await tester.pump(const Duration(seconds: 2));
  }
}

/// Registers Nunito Sans, the default app font, Figtree and Mulish, the other
/// fonts Cashcaval adds, and Inter, the fallback, from the app's assets, and
/// the icon fonts. Widget tests otherwise draw every glyph and icon as a
/// square, so layout tests that care about real text widths and screenshots
/// call this first.
Future<void> loadAppFonts() async {
  Map<String, List<String>> families = {
    "NunitoSans": [
      "assets/fonts/NunitoSans-Regular.ttf",
      "assets/fonts/NunitoSans-ExtraBold.ttf",
    ],
    "Figtree": [
      "assets/fonts/Figtree-Regular.ttf",
      "assets/fonts/Figtree-Bold.ttf",
    ],
    "Mulish": [
      "assets/fonts/Mulish-Regular.ttf",
      "assets/fonts/Mulish-ExtraBold.ttf",
    ],
    "Inter": [
      "assets/fonts/Inter-Regular.ttf",
      "assets/fonts/Inter-Bold.ttf",
    ],
  };
  for (MapEntry<String, List<String>> family in families.entries) {
    FontLoader loader = FontLoader(family.key);
    for (String path in family.value) {
      loader.addFont(
          Future.value(ByteData.sublistView(File(path).readAsBytesSync())));
    }
    await loader.load();
  }
  await _loadIconFonts();
}

/// Registers Material Icons from the Flutter SDK, the Material Symbols fonts
/// from their package and the app's own icon font. Skips a font it can't
/// find.
Future<void> _loadIconFonts() async {
  String? symbols = _packageLib("material_symbols_icons");
  Map<String, String?> fonts = {
    "MaterialIcons": _flutterMaterialIcons(),
    "Icons": "assets/icons/Icons.ttf",
    for (String style in ["Outlined", "Rounded", "Sharp"])
      "packages/material_symbols_icons/MaterialSymbols$style":
          symbols == null ? null : "$symbols/fonts/MaterialSymbols$style.ttf",
  };
  for (MapEntry<String, String?> font in fonts.entries) {
    if (font.value == null || !File(font.value!).existsSync()) continue;
    FontLoader loader = FontLoader(font.key)
      ..addFont(Future.value(
          ByteData.sublistView(File(font.value!).readAsBytesSync())));
    await loader.load();
  }
}

/// Returns the `lib` folder of [package], from the package config that
/// `flutter pub get` writes. The test runner can't resolve `package:` URIs.
String? _packageLib(String package) {
  File config = File(".dart_tool/package_config.json");
  if (!config.existsSync()) return null;
  for (Object? entry in (jsonDecode(config.readAsStringSync())
      as Map)["packages"] as List) {
    if (entry is! Map || entry["name"] != package) continue;
    Uri root = config.uri.resolve(entry["rootUri"] as String);
    if (!root.path.endsWith("/")) root = Uri.parse("$root/");
    return root.resolve(entry["packageUri"] as String? ?? "lib/").toFilePath();
  }
  return null;
}

/// Returns the path of the SDK's Material Icons font. The test runner lives
/// under the SDK's `bin/cache/artifacts`, next to `material_fonts`.
String? _flutterMaterialIcons() {
  Directory dir = File(Platform.resolvedExecutable).parent;
  for (int i = 0; i < 6; i++) {
    File font = File("${dir.path}/material_fonts/MaterialIcons-Regular.otf");
    if (font.existsSync()) return font.path;
    dir = dir.parent;
  }
  return null;
}

/// Serves the app's English strings, so `.tr()` returns the text a user sees
/// instead of the key.
class EnglishTranslations extends AssetLoader {
  const EnglishTranslations();

  @override
  Future<Map<String, dynamic>?> load(String path, Locale locale) async =>
      jsonDecode(File("assets/translations/generated/en.json")
          .readAsStringSync()) as Map<String, dynamic>;
}

/// Serves the app's strings in the language of the locale.
class AppTranslations extends AssetLoader {
  const AppTranslations();

  @override
  Future<Map<String, dynamic>?> load(String path, Locale locale) async =>
      jsonDecode(
              File("assets/translations/generated/${locale.languageCode}.json")
                  .readAsStringSync())
          as Map<String, dynamic>;
}

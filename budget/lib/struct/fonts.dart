import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

// The value of the "font" setting that selects the default font, Nunito Sans. Cashew stores the same
// value for its own default font, so a Cashew backup and an Export to Cashew file both keep the
// user's choice of the default.
const String defaultFontSetting = "Avenir";

// The pubspec.yaml family of the default font.
const String defaultFontFamily = "NunitoSans";

// The pubspec.yaml families that Cashcaval bundles and Cashew lacks.
const Set<String> cashcavalOnlyFontFamilies = {
  "NunitoSans",
  "Figtree",
  "Mulish",
};

// Returns the font family that a value of the "font" setting selects. The default font's value
// selects Nunito Sans, and every other value is the name of its family.
String? fontFamilyOfSetting(String? setting) =>
    setting == defaultFontSetting ? defaultFontFamily : setting;

// Returns the value of the "font" setting to write into a file for Cashew. Cashew lacks the fonts
// that only Cashcaval bundles, so it gets its own default font in their place.
String? cashewFontSetting(String? setting) =>
    cashcavalOnlyFontFamilies.contains(setting) ? defaultFontSetting : setting;

// The licence text of each bundled font, by the font's name.
const Map<String, String> fontLicenseAssets = {
  "Nunito Sans": "assets/fonts/NunitoSans-OFL.txt",
  "Figtree": "assets/fonts/Figtree-OFL.txt",
  "Mulish": "assets/fonts/Mulish-OFL.txt",
  "DM Sans": "assets/fonts/DMSans-OFL.txt",
  "Inter": "assets/fonts/Inter-OFL.txt",
  "Metropolis": "assets/fonts/Metropolis-OFL.txt",
  "Roboto Condensed": "assets/fonts/RobotoCondensed-LICENSE.txt",
  "Inconsolata": "assets/fonts/Inconsolata-OFL.txt",
};

// Adds the licence of each bundled font to the licences page. The page reads the texts from the
// assets when it opens.
void registerFontLicenses() {
  LicenseRegistry.addLicense(() async* {
    for (MapEntry<String, String> font in fontLicenseAssets.entries) {
      yield LicenseEntryWithLineBreaks([
        font.key,
      ], await rootBundle.loadString(font.value));
    }
  });
}

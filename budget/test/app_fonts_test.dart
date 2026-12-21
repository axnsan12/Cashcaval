import 'dart:convert';

import 'package:budget/struct/cashewExport.dart';
import 'package:budget/struct/fonts.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'helpers/widget_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group("The font setting", () {
    test("a new install stores the value Cashew uses for its default font",
        () async {
      await loadTestSettings();
      expect(appStateSettings["font"], "Avenir");
    });

    test("Cashew's default font value draws with Nunito Sans", () {
      expect(fontFamilyOfSetting("Avenir"), "NunitoSans");
    });

    test("other values name their font family", () {
      for (String font in [
        "Figtree",
        "Mulish",
        "DMSans",
        "Metropolis",
        "RobotoCondensed",
        "Inconsolata",
        "(Platform)",
      ]) {
        expect(fontFamilyOfSetting(font), font);
      }
    });

    test("text in Chinese and Japanese uses DM Sans in place of the default",
        () async {
      await loadTestSettings({"font": "Avenir", "locale": "en"});
      expect(textFontFamily(), "NunitoSans");
      appStateSettings["locale"] = "ja";
      expect(textFontFamily(), "DMSans");
      appStateSettings["font"] = "Mulish";
      expect(textFontFamily(), "Mulish");
    });
  });

  group("Export to Cashew", () {
    test("maps the fonts Cashew lacks to its default font", () {
      for (String font in ["Figtree", "Mulish", "NunitoSans"]) {
        expect(cashewFontSetting(font), "Avenir");
      }
      for (String font in [
        "Avenir",
        "DMSans",
        "Metropolis",
        "RobotoCondensed",
        "Inconsolata",
        "(Platform)",
      ]) {
        expect(cashewFontSetting(font), font);
      }
    });

    // Returns the settings JSON of a snapshot holding [settings], after the
    // export's font step.
    Map<String, dynamic> exportedSettings(Map<String, dynamic> settings) {
      Database snapshot = sqlite3.openInMemory();
      addTearDown(snapshot.dispose);
      snapshot.execute(
        'CREATE TABLE app_settings (settings_pk INTEGER PRIMARY KEY, '
        'settings_j_s_o_n TEXT NOT NULL)',
      );
      snapshot.execute(
        'INSERT INTO app_settings VALUES (0, ?)',
        [jsonEncode(settings)],
      );
      fontSettingExportStep.apply(snapshot);
      return jsonDecode(snapshot
          .select('SELECT settings_j_s_o_n FROM app_settings')
          .first['settings_j_s_o_n'] as String) as Map<String, dynamic>;
    }

    test("writes Cashew's default font in place of a Cashcaval-only font", () {
      expect(exportedSettings({"font": "Figtree", "theme": "dark"}),
          {"font": "Avenir", "theme": "dark"});
    });

    test("keeps a font Cashew has, and settings without a font", () {
      expect(exportedSettings({"font": "Metropolis"}), {"font": "Metropolis"});
      expect(exportedSettings({"theme": "dark"}), {"theme": "dark"});
    });

    test("runs as one of the export's steps", () {
      expect(cashewExportSteps, contains(fontSettingExportStep));
    });
  });

  test("the licences page lists the licence of every bundled font", () async {
    registerFontLicenses();
    Map<String, String> texts = {};
    await for (LicenseEntry entry in LicenseRegistry.licenses) {
      for (String package in entry.packages) {
        texts[package] =
            entry.paragraphs.map((paragraph) => paragraph.text).join("\n");
      }
    }
    for (String font in fontLicenseAssets.keys) {
      expect(texts[font], startsWith("Copyright"), reason: font);
    }
    expect(texts["Nunito Sans"], contains("SIL Open Font License"));
    expect(texts["Roboto Condensed"], contains("Apache License"));
  });
}

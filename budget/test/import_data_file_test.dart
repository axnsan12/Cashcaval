import 'dart:convert';
import 'dart:io';

import 'package:budget/widgets/importDB.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/app_harness.dart';
import 'helpers/widget_harness.dart';

Map<String, dynamic> texts(String language) =>
    jsonDecode(File("assets/translations/generated/$language.json").readAsStringSync());

void main() {
  testWidgets('Import Data File says which apps its files come from', (tester) async {
    await loadTestSettings();
    await pumpApp(tester, scrolling(const ImportDB()));
    expect(find.text("Import Data File"), findsOneWidget);
    expect(find.text("From Cashcaval or Cashew"), findsOneWidget);
    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(top("Import Data File"), lessThan(top("From Cashcaval or Cashew")));
  });

  for (String language in ["en", "ro"]) {
    test('the messages of an import name both apps and both kinds of files ($language)', () {
      Map<String, dynamic> app = texts(language);
      for (String key in ["select-backup-file-description", "import-warning-description"]) {
        for (String word in ["Cashcaval", "Cashew", "[.sqlite]", "[.sql]"]) {
          expect(app[key], contains(word), reason: key);
        }
      }
      expect(app["export-data-file"], contains("Cashcaval"));
      expect(app["import-data-file"], isNot(contains("Cashcaval")));
    });
  }

  // Cashew is an app of its own, so the picture of its page keeps its labels when Cashcaval's change.
  test("the picture of Cashew's page has Cashew's own labels", () {
    Map<String, dynamic> app = texts("ro");
    expect(app["cashew-export-csv"], "Exportați fișierul CSV");
    expect(app["cashew-import-csv"], "Importați fișierul CSV");
    expect(app["cashew-import-google-sheet"], "Importați foaia Google");
    expect(app["cashew-export-data-file"], "Exportați fișier de date");
    expect(app["cashew-import-data-file"], "Importați fișierul de date");
  });
}

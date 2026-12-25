import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Romanian texts whose English word has several meanings, checked for the one the app needs.

void main() {
  Map<String, dynamic> texts(String language) =>
      jsonDecode(File("assets/translations/generated/$language.json").readAsStringSync()) as Map<String, dynamic>;

  test("short and clear have the Romanian words for a header's height and for emptying a choice", () {
    Map<String, dynamic> english = texts("en");
    Map<String, dynamic> romanian = texts("ro");
    for (var (String key, String en, String ro) in [
      ("tall", "Tall", "Înalt"),
      ("short", "Short", "Scund"),
      ("clear", "Clear", "Golește"),
      ("clear-selection", "Clear Selection", "Anulează selecția"),
    ]) {
      expect(english[key], en, reason: key);
      expect(romanian[key], ro, reason: key);
    }
  });
}

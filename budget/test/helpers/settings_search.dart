import 'package:budget/pages/settingsSearch/settingsSearchView.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'settle_io.dart';

// The settings search, on the Settings page and on the More page.

Future<void> search(WidgetTester tester, String query) async {
  await tester.enterText(find.byType(TextFormField), query);
  await settle(tester);
}

/// The titles of the results, with the place of each.
List<(String, String)> results(WidgetTester tester) => [
  for (SettingsSearchResultRow row
      in tester.widgetList<SettingsSearchResultRow>(
        find.byType(SettingsSearchResultRow),
      ))
    (row.result.title, row.result.place),
];

List<String> titles(WidgetTester tester) => [
  for ((String, String) result in results(tester)) result.$1,
];

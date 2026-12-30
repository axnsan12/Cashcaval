import 'package:budget/functions.dart' show CapExtension;
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Checks that the icons of a sheet's rows start where its title starts, and that the rows, and with them
// their highlight, reach both edges of the sheet. Leaves out rows inside a `PopupPadding`, which stand in
// a box.
void expectRowsLineUpWithTitle(WidgetTester tester) {
  Finder sheet = find.byType(PopupFramework).last;
  Rect sheetRect = tester.getRect(sheet);
  String title = tester.widget<PopupFramework>(sheet).title!.capitalizeFirstofEach;
  double titleLeft =
      tester.getRect(find.descendant(of: sheet, matching: find.text(title)).first).left;
  Finder rows = find.descendant(of: sheet, matching: find.byType(SettingsContainer));
  int checked = 0;
  for (int i = 0; i < rows.evaluate().length; i++) {
    if (find.ancestor(of: rows.at(i), matching: find.byType(PopupPadding)).evaluate().isNotEmpty) continue;
    checked++;
    SettingsContainer row = tester.widget(rows.at(i));
    Rect rect = tester.getRect(rows.at(i));
    expect((rect.left, rect.right), (sheetRect.left, sheetRect.right), reason: row.title);
    Finder icon = find.descendant(of: rows.at(i), matching: find.byIcon(row.icon!));
    expect(tester.getRect(icon.first).left, titleLeft, reason: row.title);
  }
  expect(checked, greaterThan(0));
  expect(tester.takeException(), isNull);
}

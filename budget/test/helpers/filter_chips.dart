import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'settle_io.dart';

/// Taps the chip `label` in the row of chips with the key `row`, which scrolls sideways.
Future<void> tapChipIn(WidgetTester tester, String row, String label) async {
  Finder chips = find.byKey(ValueKey(row));
  // The row keeps an invisible copy of its first chip for measuring, so the last match is the chip on screen.
  Finder chip = find.descendant(of: chips, matching: find.widgetWithText(ChoiceChip, label));
  Finder list = find.descendant(of: chips, matching: find.byType(Scrollable)).first;
  await tester.drag(list, const Offset(2000, 0));
  await settle(tester);
  for (int i = 0; i < 20 && chip.evaluate().isEmpty; i++) {
    await tester.drag(list, const Offset(-100, 0));
    await settle(tester);
  }
  await tester.ensureVisible(chip.last);
  await settle(tester);
  await tester.tap(chip.last);
  await settle(tester);
}

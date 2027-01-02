import 'package:budget/widgets/radioItems.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

// One choice of several (RadioItems), on a page that also changes the choice itself, such as the Exchange Rate sheet when
// the user types a rate.
void main() {
  setUp(() => loadTestSettings({}));

  List<bool> marks(WidgetTester tester) =>
      [for (RadioMark mark in tester.widgetList<RadioMark>(find.byType(RadioMark))) mark.selected];

  for (bool withGetSelected in [true, false]) {
    testWidgets("only the page's choice is marked after it changes, ${withGetSelected ? "with" : "without"} getSelected",
        (tester) async {
      String choice = "day";
      late StateSetter setPage;
      await tester.pumpWidget(cashcavalTestApp(StatefulBuilder(builder: (context, setState) {
        setPage = setState;
        return RadioItems<String>(
          items: const ["day", "fixed"],
          initial: choice,
          getSelected: withGetSelected ? (item) => item == choice : null,
          onChanged: (item) => setState(() => choice = item),
        );
      })));
      await tester.pumpAndSettle();
      expect(marks(tester), [true, false]);

      setPage(() => choice = "fixed");
      await tester.pumpAndSettle();
      expect(marks(tester), [false, true]);

      await tester.tap(find.text("day"));
      await tester.pumpAndSettle();
      expect(marks(tester), [true, false]);
      expect(choice, "day");
    });
  }

  testWidgets("a tap stays marked while the page keeps what it opened with", (tester) async {
    late StateSetter setPage;
    await tester.pumpWidget(cashcavalTestApp(StatefulBuilder(builder: (context, setState) {
      setPage = setState;
      return RadioItems<String>(items: const ["day", "fixed"], initial: "day", onChanged: (_) {});
    })));
    await tester.tap(find.text("fixed"));
    setPage(() {});
    await tester.pumpAndSettle();
    expect(marks(tester), [false, true]);
  });
}

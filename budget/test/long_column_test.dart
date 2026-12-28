import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/util/longColumn.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// A long column builds the rows that are near the screen, wherever it stands.

const int _rows = 300;
// The rows that a phone of 800 shows, and as many again below it.
const int _near = 45;

void main() {
  late Set<int> built;

  setUp(() {
    built = {};
    return loadTestSettings();
  });

  List<Widget> rows({int count = _rows, String suffix = ""}) => [
        for (int i = 0; i < count; i++)
          Builder(
            key: ValueKey(i),
            builder: (context) {
              built.add(i);
              return SizedBox(height: 50, child: Text("Row $i$suffix"));
            },
          ),
      ];

  // Scrolls down in steps of a fast finger until the text shows.
  Future<void> scrollTo(WidgetTester tester, String text) async {
    int steps = 0;
    while (find.text(text).hitTestable().evaluate().isEmpty) {
      expect(steps++, lessThan(300), reason: "$text never came");
      await tester.dragFrom(const Offset(180, 650), const Offset(0, -300));
      // The list goes on under the finger: a row shows at the lower edge after each step.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  testWidgets("a sheet builds the first rows when it opens, and goes on to the last one", (tester) async {
    phoneScreen(tester, width: 360, height: 800);
    await pumpAndOpen(
      tester,
      (context) => openBottomSheet(
        context,
        fullSnap: true,
        PopupFramework(
          title: "Rows",
          child: LongColumn(end: const Text("The end"), children: rows()),
        ),
      ),
    );
    await settle(tester);
    expect(find.text("Row 0"), findsOneWidget);
    expect(built.length, lessThan(_near));
    expect(find.text("The end"), findsNothing);

    await scrollTo(tester, "The end");
    expect(built.length, _rows);
    expect(find.text("Row ${_rows - 1}"), findsOneWidget);
  });

  testWidgets("a section of a page with a header that scrolls away goes on under the finger", (tester) async {
    phoneScreen(tester, width: 360, height: 800);
    await pumpExternalApp(
      tester,
      Scaffold(
        body: NestedScrollView(
          headerSliverBuilder: (context, _) => [
            const SliverToBoxAdapter(child: SizedBox(height: 200, child: Text("Header"))),
          ],
          body: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(child: LongColumn(children: rows())),
              const SliverToBoxAdapter(child: Text("Below the rows")),
            ],
          ),
        ),
      ),
    );
    expect(built.length, lessThan(_near));
    await scrollTo(tester, "Below the rows");
    expect(built.length, _rows);
  });

  testWidgets("new data builds the rows near the screen again, and not those far below it", (tester) async {
    phoneScreen(tester, width: 360, height: 800);
    ScrollController scroll = ScrollController();
    addTearDown(scroll.dispose);
    ValueNotifier<String> suffix = ValueNotifier("");
    await pumpExternalApp(
      tester,
      Scaffold(
        body: SingleChildScrollView(
          controller: scroll,
          child: ValueListenableBuilder<String>(
            valueListenable: suffix,
            builder: (context, value, _) => LongColumn(children: rows(suffix: value)),
          ),
        ),
      ),
    );
    await scrollTo(tester, "Row 200");
    scroll.jumpTo(0);
    await settle(tester);

    built.clear();
    suffix.value = " new";
    await settle(tester);
    expect(find.text("Row 0 new"), findsOneWidget);
    expect(built.length, lessThan(_near));
    await scrollTo(tester, "Row 250 new");
  });

  testWidgets("a short list shows its end at once, also when it gets shorter", (tester) async {
    phoneScreen(tester, width: 360, height: 800);
    ValueNotifier<int> count = ValueNotifier(20);
    await pumpExternalApp(
      tester,
      Scaffold(
        body: SingleChildScrollView(
          child: ValueListenableBuilder<int>(
            valueListenable: count,
            builder: (context, value, _) =>
                LongColumn(end: const Text("The end"), children: rows(count: value)),
          ),
        ),
      ),
    );
    expect(find.text("The end"), findsOneWidget);
    for (int value in [3, 0, 25]) {
      count.value = value;
      await settle(tester);
      expect(find.textContaining("Row "), findsNWidgets(value));
      expect(find.text("The end"), findsOneWidget);
    }
  });
}

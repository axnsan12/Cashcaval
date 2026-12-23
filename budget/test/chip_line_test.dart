import 'dart:async';

import 'package:budget/widgets/transactionEntry/chipLine.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart' show TransactionTag;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

const Key lineKey = ValueKey("line");

Widget chip(String name) => TransactionTag(color: Colors.blue, name: name);

// Shows a line of [chips] in a box of [width] at [textScale].
Future<void> pumpLine(
  WidgetTester tester,
  List<Widget> chips, {
  double width = 300,
  double textScale = 1,
  TextDirection direction = TextDirection.ltr,
  Widget Function(Widget line)? wrap,
}) async {
  Widget line = ChipLine(key: lineKey, chips: chips);
  await tester.pumpWidget(cashcavalTestApp(MediaQuery(
    data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
    child: Directionality(
      textDirection: direction,
      child: Align(
        alignment: AlignmentDirectional.topStart,
        child: SizedBox(
          width: width,
          child: Align(
            alignment: AlignmentDirectional.topStart,
            child: wrap == null ? line : wrap(line),
          ),
        ),
      ),
    ),
  )));
}

Rect rectOf(WidgetTester tester, String name) => tester.getRect(find.ancestor(
    of: find.text(name), matching: find.byType(TransactionTag)));

// The texts of the chips on the line, from left to right.
List<String> shownChips(WidgetTester tester) {
  List<TransactionTag> tags =
      tester.widgetList<TransactionTag>(find.byType(TransactionTag)).toList();
  return [for (TransactionTag tag in tags) tag.name]
    ..sort((a, b) => rectOf(tester, a).left.compareTo(rectOf(tester, b).left));
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadAppFonts();
  });
  setUp(() => loadTestSettings());

  for (double scale in [1.0, 1.3]) {
    group('at text scale $scale', () {
      testWidgets('chips that fit keep their natural width, without a counter', (tester) async {
        await pumpLine(tester, [chip("Card")], textScale: scale);
        double natural = rectOf(tester, "Card").width;
        await pumpLine(tester, [chip("Card"), chip("Food"), chip("Trip")], textScale: scale);
        expect(shownChips(tester), ["Card", "Food", "Trip"]);
        expect(rectOf(tester, "Card").width, natural);
        expect(tester.takeException(), isNull);
      });

      testWidgets('at most four chips show, and the counter has the rest', (tester) async {
        await pumpLine(tester, [for (String c in "abcdefg".split("")) chip(c)], textScale: scale);
        expect(shownChips(tester), ["a", "b", "c", "d", "+3"]);
        await pumpLine(tester, [for (String c in "abcd".split("")) chip(c)], textScale: scale);
        expect(shownChips(tester), ["a", "b", "c", "d"]);
      });

      testWidgets('fewer chips show where the line is short, each at its natural width',
          (tester) async {
        List<String> names = ["Groceries", "Vacation", "Work", "Birthday"];
        await pumpLine(tester, [for (String n in names) chip(n)], width: 800, textScale: scale);
        Map<String, double> natural = {for (String n in names) n: rectOf(tester, n).width};
        // Every width shows the chips that fit, and counts exactly the others.
        for (double width = 320; width >= 130; width -= 10) {
          await pumpLine(tester, [for (String n in names) chip(n)],
              width: width, textScale: scale);
          List<String> shown = shownChips(tester);
          int left = names.length - shown.where(names.contains).length;
          expect(shown, [...names.take(4 - left), if (left > 0) "+$left"], reason: "at $width");
          for (String name in shown.where(names.contains)) {
            expect(rectOf(tester, name).width, natural[name], reason: "$name at $width");
          }
          expect(rectOf(tester, shown.last).right, lessThanOrEqualTo(width));
          expect(tester.takeException(), isNull);
        }
      });

      testWidgets('a chip alone shrinks to the line', (tester) async {
        String long = "A tag with a name much longer than any row of a phone has room for";
        await pumpLine(tester, [chip(long)], width: 180, textScale: scale);
        expect(shownChips(tester), [long]);
        expect(rectOf(tester, long).width, closeTo(180, 0.1));
        await pumpLine(tester, [chip(long), chip("b"), chip("c")], width: 180, textScale: scale);
        expect(shownChips(tester), [long, "+2"]);
        Rect counter = rectOf(tester, "+2");
        expect(counter.right, closeTo(180, 0.1));
        expect(rectOf(tester, long).right, closeTo(counter.left, 0.1));
        expect(tester.takeException(), isNull);
      });

      testWidgets('the counter stands alone where no chip is readable', (tester) async {
        await pumpLine(tester, [chip("Groceries"), chip("Vacation"), chip("Work")],
            width: 70, textScale: scale);
        expect(shownChips(tester), ["+3"]);
        // Where a chip has no room at all, the line stays empty.
        await pumpLine(tester, [chip("Groceries"), chip("Vacation")], width: 20, textScale: scale);
        expect(shownChips(tester), isEmpty);
        expect(tester.takeException(), isNull);
      });
    });
  }

  testWidgets('a chip counts from the moment it has content', (tester) async {
    StreamController<String> names = StreamController();
    addTearDown(names.close);
    List<Widget> chips = [
      const SizedBox.shrink(),
      chip("a"),
      Container(),
      chip("b"),
      chip("c"),
      StreamBuilder<String>(
        stream: names.stream,
        builder: (context, snapshot) => snapshot.hasData ? chip(snapshot.data!) : Container(),
      ),
      chip("d"),
    ];
    await pumpLine(tester, chips);
    expect(shownChips(tester), ["a", "b", "c", "d"]);
    names.add("late");
    await tester.pump();
    await tester.pump();
    expect(shownChips(tester), ["a", "b", "c", "late", "+1"]);
    // The counter follows a line that changes later on.
    await pumpLine(tester, [...chips, chip("e")]);
    expect(shownChips(tester), ["a", "b", "c", "late", "+2"]);
    await pumpLine(tester, [chip("a"), chip("b")]);
    expect(shownChips(tester), ["a", "b"]);
  });

  group('a line that no longer needs its counter', () {
    // The texts of every chip the line has built, drawn or not.
    List<String> builtChips(WidgetTester tester) => [
          for (TransactionTag tag in tester
              .widgetList<TransactionTag>(find.byType(TransactionTag, skipOffstage: false)))
            tag.name
        ];
    List<Widget> chips(List<String> names) => [for (String name in names) chip(name)];

    testWidgets('follows later changes of the text size', (tester) async {
      List<String> names = ["Groceries", "Travel", "Work"];
      // The text grows and shrinks more than once, so the counter comes and goes.
      for (double scale in [1.3, 1.0, 1.05, 1.3, 1.0, 1.05]) {
        await pumpLine(tester, chips(names), width: 150, textScale: scale);
        expect(tester.takeException(), isNull, reason: "at $scale");
        List<String> expected = scale == 1.3 ? ["Groceries", "+2"] : names;
        expect(shownChips(tester), expected, reason: "at $scale");
      }
    });

    testWidgets('follows a text size that changes after a chip is removed', (tester) async {
      await pumpLine(tester, chips(["a", "b", "c", "d", "e"]));
      expect(shownChips(tester).last, "+1");
      for (double scale in [1.0, 1.1, 1.3]) {
        await pumpLine(tester, chips(["a", "b", "c"]), textScale: scale);
        expect(tester.takeException(), isNull, reason: "at $scale");
        expect(shownChips(tester), ["a", "b", "c"], reason: "at $scale");
      }
    });

    testWidgets('follows a line that was too short for any chip', (tester) async {
      for ((double, double) state in [(70, 1.0), (20, 1.0), (20, 1.3), (300, 1.3), (300, 1.0)]) {
        await pumpLine(tester, chips(["Groceries", "Travel"]),
            width: state.$1, textScale: state.$2);
        expect(tester.takeException(), isNull, reason: "$state");
      }
      expect(shownChips(tester), ["Groceries", "Travel"]);
    });

    testWidgets('builds no counter', (tester) async {
      await pumpLine(tester, chips(["a", "b", "c"]));
      expect(builtChips(tester), ["a", "b", "c"]);
      await pumpLine(tester, chips(["a", "b", "c", "d", "e"]));
      expect(builtChips(tester), ["a", "b", "c", "d", "e", "+1"]);
      await pumpLine(tester, chips(["a", "b", "c"]));
      expect(builtChips(tester), ["a", "b", "c"]);
    });
  });

  testWidgets('a line without chips takes no room', (tester) async {
    await pumpLine(tester, [Container(), const SizedBox.shrink()]);
    expect(tester.getSize(find.byKey(lineKey)), Size.zero);
    expect(chipLines(const [], const []), isEmpty);
  });

  testWidgets('a right-to-left line starts at the right', (tester) async {
    await pumpLine(tester, [for (String c in "abcdef".split("")) chip(c)],
        direction: TextDirection.rtl);
    expect(shownChips(tester), ["+2", "d", "c", "b", "a"]);
  });

  testWidgets('taps and the screen reader reach the shown chips only', (tester) async {
    SemanticsHandle semantics = tester.ensureSemantics();
    List<String> tapped = [];
    await pumpLine(tester, [
      for (String c in "abcdef".split(""))
        GestureDetector(onTap: () => tapped.add(c), child: chip("chip $c")),
    ]);
    await tester.tap(find.text("chip b"));
    expect(tapped, ["b"]);
    expect(find.semantics.byLabel("chip b"), findsOne);
    expect(find.semantics.byLabel("+2"), findsOne);
    expect(find.semantics.byLabel("chip e"), findsNothing);
    semantics.dispose();
  });

  testWidgets('a line with a counter fits a row that measures its height', (tester) async {
    await pumpLine(
      tester,
      [for (String c in "abcdef".split("")) chip(c)],
      wrap: (line) => IntrinsicHeight(
        child: Row(children: [Expanded(child: Column(children: [line]))]),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(shownChips(tester), ["a", "b", "c", "d", "+2"]);
    expect(tester.getSize(find.byKey(lineKey)).height, rectOf(tester, "a").height);
  });
}

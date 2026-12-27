import 'package:budget/colors.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/styleSettings.dart';
import 'package:budget/widgets/bottomButtonBar.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/saveBottomButton.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/viewAllTransactionsButton.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// A button that is as wide as the screen keeps its label at its full size when the text size is below 100 %.
// The app's own Text Size multiplies the system's, and both reach the buttons through the MediaQuery.

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await loadAppFonts();
  });

  setUp(loadTestSettings);

  // Shows `child` on a phone with the app's text size `app` and the system's `system`.
  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    double app = 1,
    double system = 1,
  }) async {
    tester.view.physicalSize = const Size(360, 731);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: getLightTheme(),
        builder: (context, child) => MediaQuery(
          data: withTextSize(
            MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(system)),
            app,
          ),
          child: child!,
        ),
        home: Scaffold(body: child),
      ),
    );
    await tester.pumpAndSettle();
  }

  // Returns the size that `text` is drawn at.
  double sizeOf(WidgetTester tester, String text) {
    RenderParagraph paragraph = tester.renderObject(
      find.descendant(of: find.text(text), matching: find.byType(RichText)),
    );
    return paragraph.textScaler.scale(paragraph.text.style!.fontSize!);
  }

  BottomButton button(String label) => BottomButton(label: label, onTap: () {});

  // The buttons whose width comes from the screen, with the size of their labels at a text size of 100 %.
  Map<String, (Widget, double)> wide = {
    "the save button": (SaveBottomButton(label: "Save", onTap: () {}), 15),
    "a bottom bar": (
      BottomButtonBar(main: button("Main"), side: button("Save")),
      15,
    ),
    "a bottom pair": (
      BottomButtonPair(other: button("Other"), main: button("Save")),
      15,
    ),
    "a button of a sheet": (
      Column(children: [Button(label: "Save", onTap: () {})]),
      15,
    ),
    "one of two buttons in a row": (
      Row(
        children: [
          Expanded(child: Button(label: "Cancel", onTap: () {})),
          Expanded(child: Button(label: "Save", onTap: () {})),
        ],
      ),
      15,
    ),
    "a key of the number pad": (
      Row(children: [CalculatorButton(label: "Save", editAmount: () {})]),
      24,
    ),
  };

  for (MapEntry<String, (Widget, double)> entry in wide.entries) {
    testWidgets("${entry.key} keeps its label at a small text size",
        (tester) async {
      var (Widget widget, double full) = entry.value;
      await pump(tester, widget);
      expect(sizeOf(tester, "Save"), full);
      double height = tester.getSize(find.byWidget(widget)).height;
      for ((double, double) small in [(0.6, 1), (1, 0.7), (0.7, 1.3)]) {
        await pump(tester, widget, app: small.$1, system: small.$2);
        expect(sizeOf(tester, "Save"), full, reason: "$small");
        expect(tester.getSize(find.byWidget(widget)).height, height,
            reason: "$small");
      }
      for ((double, double) large in [(1.3, 1), (1, 1.3)]) {
        await pump(tester, widget, app: large.$1, system: large.$2);
        expect(sizeOf(tester, "Save"), closeTo(full * 1.3, 0.001),
            reason: "$large");
      }
    });
  }

  testWidgets("a button as wide as its label follows the text size",
      (tester) async {
    Map<String, Widget> narrow = {
      "beside a text": Row(
        children: [
          const Expanded(child: Text("Text")),
          Button(label: "Save", onTap: () {}),
        ],
      ),
      "by its intrinsic width":
          IntrinsicWidth(child: Button(label: "Save", onTap: () {})),
      "a low key button": LowKeyButton(onTap: () {}, text: "Save"),
    };
    for (MapEntry<String, Widget> entry in narrow.entries) {
      await pump(tester, entry.value);
      double full = sizeOf(tester, "Save");
      await pump(tester, entry.value, app: 0.7);
      expect(sizeOf(tester, "Save"), closeTo(full * 0.7, 0.001),
          reason: entry.key);
    }
  });

  testWidgets("a popup keeps only the label of its wide button", (tester) async {
    late BuildContext page;
    await pump(
      tester,
      Builder(builder: (context) {
        page = context;
        return const SizedBox.expand();
      }),
      app: 0.7,
    );
    openPopup(
      page,
      title: "Title",
      onCancelLabel: "Cancel",
      onCancel: () {},
      onExtraLabel2: "Move Transactions",
      onExtra2: () {},
    );
    await tester.pumpAndSettle();
    expect(sizeOf(tester, "Move Transactions"), 15);
    expect(sizeOf(tester, "Cancel"), closeTo(10.5, 0.001));
  });
}

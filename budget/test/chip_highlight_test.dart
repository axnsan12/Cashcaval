import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:budget/colors.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/selectChips.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// The highlight of a hovered or held chip (docs/features/tags-and-people.md §4.3, "Chips"): it stays
// inside the chip's rounded shape. The test draws the row and compares the pixels around the chip.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  final GlobalKey boundary = GlobalKey();

  Future<ByteData> pixels(WidgetTester tester) async {
    RenderRepaintBoundary render =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    return (await tester.runAsync(() async {
      ui.Image image = await render.toImage();
      ByteData data = (await image.toByteData())!;
      image.dispose();
      return data;
    }))!;
  }

  // The number of pixels that differ inside and outside the rounded shape of `chip`. The pixels on its
  // edge count as inside.
  (int, int) changed(ByteData before, ByteData after, Rect chip) {
    RRect shape =
        RRect.fromRectAndRadius(chip, const Radius.circular(8)).inflate(1);
    int inside = 0;
    int outside = 0;
    for (int i = 0; i < before.lengthInBytes; i += 4) {
      if (before.getUint32(i) == after.getUint32(i)) continue;
      Offset pixel = Offset(i ~/ 4 % 400 + 0.5, (i ~/ 4 ~/ 400) + 0.5);
      shape.contains(pixel) ? inside++ : outside++;
    }
    return (inside, outside);
  }

  for (bool dark in [false, true]) {
    for (bool compact in [false, true]) {
      testWidgets(
          'stays inside the chip (${dark ? "dark" : "light"}, ${compact ? "compact" : "regular"})',
          (tester) async {
        await loadTestSettings({"materialYou": true});
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(400, 120);
        addTearDown(tester.view.reset);
        List<String> held = [];
        await tester.pumpWidget(MaterialApp(
          theme: dark ? getDarkTheme() : getLightTheme(),
          home: RepaintBoundary(
            key: boundary,
            child: Scaffold(
              body: Padding(
                padding: const EdgeInsets.only(top: 20),
                child: SelectChips<String>(
                  items: const ["on", "off"],
                  compact: compact,
                  getLabel: (item) => item,
                  getSelected: (item) => item == "on",
                  onSelected: (_) {},
                  onLongPress: held.add,
                ),
              ),
            ),
          ),
        ));
        await tester.pump(const Duration(seconds: 2));

        for (String item in ["on", "off"]) {
          Finder chip = find.widgetWithText(ChoiceChip, item).last;
          Rect rect = tester.getRect(chip);
          ByteData idle = await pixels(tester);

          TestGesture mouse =
              await tester.createGesture(kind: PointerDeviceKind.mouse);
          await mouse.addPointer(location: rect.center);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          var (inside, outside) = changed(idle, await pixels(tester), rect);
          expect(inside, greaterThan(0), reason: "hover on $item");
          expect(outside, 0, reason: "hover on $item");
          await mouse.removePointer();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));

          TestGesture finger = await tester.startGesture(rect.center);
          await tester.pump(const Duration(milliseconds: 150));
          await tester.pump(const Duration(milliseconds: 250));
          (inside, outside) = changed(idle, await pixels(tester), rect);
          expect(inside, greaterThan(0), reason: "press on $item");
          expect(outside, 0, reason: "press on $item");
          expect(held, isNot(contains(item)));
          await tester.pump(const Duration(milliseconds: 200));
          expect(held, contains(item));
          await finger.up();
          await tester.pump(const Duration(seconds: 1));
          await tester.pump(const Duration(seconds: 1));
        }
        expect(held, ["on", "off"]);

        // A right click does what a long press does.
        await tester.tap(find.widgetWithText(ChoiceChip, "off").last,
            buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
        await tester.pump(const Duration(seconds: 1));
        expect(held, ["on", "off", "off"]);
      });
    }
  }
}

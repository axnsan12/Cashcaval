import 'dart:ui' as ui;

import 'package:budget/struct/accessibilityTreePace.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Counts the updates of the accessibility tree that go to the platform.
class _PacedTestBinding extends AutomatedTestWidgetsFlutterBinding {
  int updates = 0;

  @override
  PipelineOwner createRootPipelineOwner() => PacedPipelineOwner();

  @override
  ui.SemanticsUpdateBuilder createSemanticsUpdateBuilder() {
    updates++;
    return super.createSemanticsUpdateBuilder();
  }
}

void main() {
  final _PacedTestBinding binding = _PacedTestBinding();
  const Duration frame = Duration(milliseconds: 16);

  /// Runs [body] without a screen reader. Afterwards the pause ends and none follows, because the binding serves the next
  /// test as well.
  void pacedTest(String description, Future<void> Function(WidgetTester tester) body) {
    testWidgets(description, (tester) async {
      screenReaderMayBeOn = false;
      try {
        await body(tester);
      } finally {
        screenReaderMayBeOn = true;
        await tester.binding.delayed(PacedPipelineOwner.pause);
      }
    });
  }

  Future<void> pumpRows(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      home: ListView(children: [for (int i = 0; i < 40; i++) SizedBox(height: 80, child: Text("Row $i"))]),
    ));
    await tester.pump(PacedPipelineOwner.pause);
    await tester.pump(PacedPipelineOwner.pause);
    binding.updates = 0;
  }

  /// Drags the list by 5 for [frames] frames.
  Future<void> drag(WidgetTester tester, int frames) async {
    TestGesture finger = await tester.startGesture(const Offset(200, 400));
    await finger.moveBy(const Offset(0, -20));
    for (int i = 0; i < frames; i++) {
      await finger.moveBy(const Offset(0, -5));
      await tester.pump(frame);
    }
    await finger.cancel();
  }

  /// Where the accessibility tree has the top of a row.
  double topInTree(WidgetTester tester, String row) {
    SemanticsNode? node = tester.getSemantics(find.text(row));
    Offset top = node.rect.topLeft;
    while (node != null) {
      if (node.transform != null) top = MatrixUtils.transformPoint(node.transform!, top);
      node = node.parent;
    }
    return top.dy / tester.view.devicePixelRatio;
  }

  pacedTest("a scroll leaves a pause between two updates of the tree", (tester) async {
    await pumpRows(tester);
    await drag(tester, 25);
    // 25 frames take 400 ms.
    expect(binding.updates, inInclusiveRange(3, 5));
  });

  pacedTest("a screen reader gets the tree with every frame", (tester) async {
    screenReaderMayBeOn = true;
    await pumpRows(tester);
    await drag(tester, 25);
    expect(binding.updates, greaterThanOrEqualTo(25));
  });

  pacedTest("the tree catches up after the last frame of a scroll", (tester) async {
    await pumpRows(tester);
    await drag(tester, 5);
    await tester.pump(frame);
    expect(topInTree(tester, "Row 4"), isNot(moreOrLessEquals(tester.getTopLeft(find.text("Row 4")).dy)));

    // No frame follows by itself, so the end of the pause asks for one.
    expect(tester.binding.hasScheduledFrame, false);
    await tester.binding.delayed(PacedPipelineOwner.pause);
    expect(tester.binding.hasScheduledFrame, true);
    await tester.pump();
    expect(topInTree(tester, "Row 4"), moreOrLessEquals(tester.getTopLeft(find.text("Row 4")).dy));

    await tester.binding.delayed(PacedPipelineOwner.pause);
    expect(tester.binding.hasScheduledFrame, false);
  });

  pacedTest("a change after a pause reaches the tree with its frame", (tester) async {
    await pumpRows(tester);
    await tester.pumpWidget(const MaterialApp(home: Text("Saved")));
    expect(binding.updates, 1);
  });

  pacedTest("a tap through the tree reaches its row, also where the row has moved since", (tester) async {
    List<int> tapped = [];
    ScrollController list = ScrollController();
    addTearDown(list.dispose);
    await tester.pumpWidget(MaterialApp(
      home: ListView(controller: list, children: [
        for (int i = 0; i < 40; i++)
          SizedBox(height: 80, child: GestureDetector(onTap: () => tapped.add(i), child: Text("Row $i"))),
      ]),
    ));
    await tester.pump(PacedPipelineOwner.pause);
    // Moves each row by its height, so the next one is where the tree still has this one.
    list.jumpTo(80);
    await tester.pump(frame);
    double shown = tester.getTopLeft(find.text("Row 4")).dy;
    expect(topInTree(tester, "Row 4") - shown, moreOrLessEquals(80));
    tester.semantics.tap(find.semantics.byLabel("Row 4"));
    expect(tapped, [4]);
  });

  pacedTest("nothing runs in the background, and the tree is current when the app comes back", (tester) async {
    await pumpRows(tester);
    await drag(tester, 5);
    for (AppLifecycleState state in [AppLifecycleState.inactive, AppLifecycleState.hidden]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.binding.delayed(PacedPipelineOwner.pause * 3);
    expect(tester.binding.hasScheduledFrame, false);
    expect(tester.binding.transientCallbackCount, 0);

    for (AppLifecycleState state in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    expect(tester.binding.hasScheduledFrame, true);
    await tester.pump();
    expect(topInTree(tester, "Row 4"), moreOrLessEquals(tester.getTopLeft(find.text("Row 4")).dy));
  });

  test("Android tells whether a screen reader is on", () async {
    TestDefaultBinaryMessenger messenger = binding.defaultBinaryMessenger;
    Object? answer = false;
    messenger.setMockMethodCallHandler(accessibilityTreeChannel, (call) async => answer);
    await watchScreenReader();
    expect(screenReaderMayBeOn, false);

    await messenger.handlePlatformMessage(accessibilityTreeChannel.name,
        accessibilityTreeChannel.codec.encodeMethodCall(const MethodCall("screenReader", true)), (_) {});
    expect(screenReaderMayBeOn, true);
    await messenger.handlePlatformMessage(accessibilityTreeChannel.name,
        accessibilityTreeChannel.codec.encodeMethodCall(const MethodCall("screenReader", false)), (_) {});
    expect(screenReaderMayBeOn, false);

    answer = true;
    await watchScreenReader();
    expect(screenReaderMayBeOn, true);

    screenReaderMayBeOn = false;
    messenger.setMockMethodCallHandler(accessibilityTreeChannel, null);
    await watchScreenReader();
    expect(screenReaderMayBeOn, true);
  });
}

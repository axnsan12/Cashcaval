import 'dart:ui' as ui;

import 'package:budget/struct/accessibilityTreePace.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/settle_io.dart';

/// The app's own binding instead of the one of widget tests, which draws its frames with code of its own.
class _CountingBinding extends CashcavalBinding {
  int updates = 0;

  @override
  ui.SemanticsUpdateBuilder createSemanticsUpdateBuilder() {
    updates++;
    return super.createSemanticsUpdateBuilder();
  }
}

void main() {
  test("Flutter's frames update the accessibility tree through the pause", () async {
    final _CountingBinding binding = _CountingBinding();
    final ValueNotifier<int> number = ValueNotifier(0);
    binding.ensureSemantics();
    binding.attachRootWidget(binding.wrapWithDefaultView(Directionality(
      textDirection: TextDirection.ltr,
      child: ValueListenableBuilder(valueListenable: number, builder: (_, value, __) => Text("$value")),
    )));

    /// Draws frames with a new text each. No timer can fire in between, however long they take.
    void draw(int frames) {
      for (int i = 0; i < frames; i++) {
        number.value++;
        binding.handleBeginFrame(null);
        binding.handleDrawFrame();
      }
    }

    screenReaderMayBeOn = true;
    draw(1);
    binding.updates = 0;
    draw(10);
    expect(binding.updates, 10);

    screenReaderMayBeOn = false;
    binding.updates = 0;
    draw(10);
    expect(binding.updates, 1);

    // The end of the pause brings the last text.
    await waitUntil(() => binding.updates > 1 || binding.hasScheduledFrame);
    if (binding.updates == 1) {
      binding.handleBeginFrame(null);
      binding.handleDrawFrame();
    }
    expect(binding.updates, 2);
    expect(binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!.toStringDeep(), contains('"${number.value}"'));
  });
}

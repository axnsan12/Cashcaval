import 'package:budget/colors.dart';
import 'package:budget/widgets/globalLoadingProgress.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

// The app keeps GlobalLoadingIndeterminate and GlobalLoadingProgress mounted
// over every page. A still screen must schedule no frames, so neither of them
// may keep a ticker running while it is hidden.

final GlobalKey<GlobalLoadingIndeterminateState> _indeterminateKey =
    GlobalKey();

Widget _overlays() {
  return MaterialApp(
    theme: getLightTheme(),
    home: Stack(
      children: [
        const Scaffold(body: SizedBox.expand()),
        GlobalLoadingIndeterminate(key: _indeterminateKey),
        const GlobalLoadingProgress(),
      ],
    ),
  );
}

// Pumps until no frame stays scheduled, for at most [limit] frames, and
// returns whether a frame is still scheduled.
Future<bool> _framesAfterSettling(WidgetTester tester, {int limit = 50}) async {
  for (int i = 0; i < limit && tester.binding.hasScheduledFrame; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  return tester.binding.hasScheduledFrame;
}

void main() {
  setUpAll(() async {
    await loadTestSettings();
  });

  testWidgets("hidden loading overlays schedule no frames", (tester) async {
    await tester.pumpWidget(_overlays());
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    expect(await _framesAfterSettling(tester), isFalse);
  });

  testWidgets("the indeterminate bar animates while shown and stops once hidden",
      (tester) async {
    await tester.pumpWidget(_overlays());
    await _framesAfterSettling(tester);

    _indeterminateKey.currentState!.setVisibility(true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.binding.hasScheduledFrame, isTrue);
    expect(
      tester.getSize(find.byType(LinearProgressIndicator)).height,
      greaterThan(0),
    );

    _indeterminateKey.currentState!.setVisibility(false);
    await tester.pump();
    expect(await _framesAfterSettling(tester), isFalse);
    expect(tester.getSize(find.byType(LinearProgressIndicator)).height, 0);

    // Lets the bar's five-second timeout fire.
    await tester.pump(const Duration(seconds: 6));
    expect(await _framesAfterSettling(tester), isFalse);
  });

  testWidgets("the indeterminate bar stops after its five-second timeout",
      (tester) async {
    await tester.pumpWidget(_overlays());
    _indeterminateKey.currentState!.setVisibility(true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(tester.binding.hasScheduledFrame, isTrue);

    await tester.pump(const Duration(seconds: 4));
    expect(await _framesAfterSettling(tester), isFalse);
  });
}

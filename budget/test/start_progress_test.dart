import 'dart:async';

import 'package:budget/widgets/startProgress.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

// The screen of a start that has long work to do, such as reading all notes after an upgrade.
void main() {
  setUp(() => loadTestSettings());

  testWidgets('work of less than a second shows nothing', (tester) async {
    bool shown = false;
    Completer<void> work = Completer();
    bool done = false;
    withStartProgress((_) => work.future, show: (_) => shown = true).then((_) => done = true);
    await tester.pump(const Duration(milliseconds: 900));
    work.complete();
    await tester.pump(const Duration(seconds: 5));
    expect((done, shown), (true, false));
  });

  testWidgets('longer work shows its progress', (tester) async {
    Widget? shown;
    Completer<void> work = Completer();
    late ValueChanged<double> report;
    unawaited(withStartProgress((onProgress) {
      report = onProgress;
      return work.future;
    }, show: (app) => shown = app));
    report(0.25);
    await tester.pump(const Duration(milliseconds: 1100));
    await tester.pumpWidget(shown!);
    double? value() => tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value;
    expect(value(), 0.25);
    report(0.75);
    await tester.pump();
    expect(value(), 0.75);
    work.complete();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}

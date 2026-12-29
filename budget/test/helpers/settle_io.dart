import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

// Pumps [rounds] frames, [step] of fake time apart, and before each one lets the work that waits in the test's
// own isolate finish, such as queries of an in-memory database. It never sleeps in real time. Work outside the
// isolate, such as files, needs [settleIo] with a condition.
//
// The test engine answers the calls on a platform channel that has no mock, on a thread of its own. It answers in
// order, so each round makes a call too: its answer comes after those of all calls before it.
Future<void> settle(
  WidgetTester tester, {
  int rounds = 6,
  Duration step = const Duration(milliseconds: 200),
}) async {
  for (int i = 0; i < rounds; i++) {
    await tester.runAsync(() async {
      await tester.binding.defaultBinaryMessenger.send("cashcaval-test/settle", null);
      await pumpEventQueue();
    });
    await tester.pump(step);
  }
}

// Lets real async work (files, the database, mocked HTTP) finish, pumping a frame after each real-time
// slice. Real async runs outside the fake clock, so how many slices it needs depends on the machine.
//
// With [until], the loop ends as soon as the condition holds, after a few more frames to let the UI
// follow, and gives up after [timeout] of real time; the expectation that follows reports what is
// missing. The timeout only ends a wait that would never end, so it is far longer than a busy machine needs.
// Without [until], the loop runs a fixed number of slices, which suits letting an animation finish or waiting
// for nothing to happen, and never waiting for a result.
Future<void> settleIo(
  WidgetTester tester, {
  Future<bool> Function()? until,
  Duration timeout = const Duration(minutes: 5),
  int rounds = 40,
}) async {
  Future<void> slice() async {
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 100));
  }

  if (until == null) {
    for (int i = 0; i < rounds; i++) {
      await slice();
    }
    return;
  }
  Stopwatch clock = Stopwatch()..start();
  while (!await until() && clock.elapsed < timeout) {
    await slice();
  }
  for (int i = 0; i < 3; i++) {
    await slice();
  }
}

// Waits in real time until [condition] holds, outside a widget test or inside `tester.runAsync`. It has no limit
// of its own: a condition that never holds ends with the test's timeout.
Future<void> waitUntil(FutureOr<bool> Function() condition) async {
  while (!await condition()) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

// A condition for [settleIo]: the widget is on screen.
Future<bool> Function() appears(Finder finder) =>
    () async => finder.evaluate().isNotEmpty;

// A condition for [settleIo]: the widget is gone.
Future<bool> Function() disappears(Finder finder) =>
    () async => finder.evaluate().isEmpty;

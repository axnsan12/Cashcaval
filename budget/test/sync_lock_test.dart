import 'dart:async';

import 'package:budget/struct/sync/syncLock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// The lock that keeps a sync of the app and one of a background job apart (docs/features/storage.md §5.7).

// SyncLock.kt for the locks of several isolates. Each call says which one it comes from, by the lock that makes it.
class FakeNativeLock {
  int? holder;
  final List<(int, Completer<void>)> waiting = [];
  // The isolate that calls.
  int isolate = 0;

  Future<Object?> handle(MethodCall call) async {
    int caller = isolate;
    switch (call.method) {
      case "acquire":
        if (holder == null) {
          holder = caller;
        } else {
          Completer<void> turn = Completer();
          waiting.add((caller, turn));
          await turn.future;
        }
      case "tryAcquire":
        if (holder != null) return false;
        holder = caller;
        return true;
      case "release":
        expect(holder, caller, reason: "only the holder gives it back");
        holder = waiting.firstOrNull?.$1;
        if (waiting.isNotEmpty) waiting.removeAt(0).$2.complete();
    }
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeNativeLock native;
  // The app's lock is the one of isolate 1, and the job's that of isolate 2.
  late SyncLock app, job;

  Future<T> from<T>(int isolate, Future<T> Function() call) {
    native.isolate = isolate;
    return call();
  }

  setUp(() {
    native = FakeNativeLock();
    app = SyncLock();
    job = SyncLock();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(syncLockChannel, native.handle);
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(syncLockChannel, null);
  });

  test('the app waits until the job has ended', () async {
    expect(await from(2, job.tryAcquire), isTrue);
    bool started = false;
    Future<void> turn = from(1, app.acquire).then((_) => started = true);
    await pumpEventQueue();
    expect(started, isFalse);
    await from(2, job.release);
    await turn;
    expect(native.holder, 1);
    await from(1, app.release);
    expect(native.holder, isNull);
  });

  test('a job gives way to a sync of the app', () async {
    await from(1, app.acquire);
    expect(await from(2, job.tryAcquire), isFalse);
    await from(1, app.release);
    expect(await from(2, job.tryAcquire), isTrue);
  });

  test('syncs of one isolate take turns, in their order', () async {
    // Without Android, the lock works within the isolate alone.
    for (TargetPlatform platform in [TargetPlatform.android, TargetPlatform.windows]) {
      debugDefaultTargetPlatformOverride = platform;
      List<String> steps = [];
      Future<void> run(String name) => from(1, () async {
            await app.acquire();
            steps.add("$name starts");
            await pumpEventQueue();
            steps.add("$name ends");
            await app.release();
          });
      await Future.wait([run("a"), run("b"), run("c")]);
      expect(steps, ["a starts", "a ends", "b starts", "b ends", "c starts", "c ends"]);
      expect(await from(1, app.tryAcquire), isTrue);
      await from(1, app.release);
    }
  });

  testWidgets('a restore waits for a sync, but not forever, and gives the lock back when it fails', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await app.acquire();
    void Function()? giveBack;
    app.hold().then((value) => giveBack = value);
    await tester.pump(const Duration(seconds: 29));
    expect(giveBack, isNull);
    await tester.pump(const Duration(seconds: 2));
    expect(giveBack, isNotNull);
    // It fails before its turn has come. The turn then goes to the next one.
    giveBack!();
    await app.release();
    await tester.pump();
    expect(await app.tryAcquire(), isTrue);
    debugDefaultTargetPlatformOverride = null;
  });

  test('a restore keeps the job away for good', () async {
    await from(1, app.hold);
    expect(await from(2, job.tryAcquire), isFalse);
  });
}

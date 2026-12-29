import 'dart:async';

import 'package:budget/struct/backgroundJobs.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/notificationFailures.dart';
import 'package:budget/struct/external/notificationRuntime.dart';
import 'package:budget/struct/external/notificationSource.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/memory_notification_failures.dart';
import 'helpers/fake_notification_bridge.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// How the open app takes the listener's queue (notificationRuntime.dart). The listener runs in a process of its own: it
// tells an open app at once, and has a job enqueued that asks the app again (NotificationIntake.kt).

class _Listener extends FakeBridge {
  final StreamController<void> events = StreamController.broadcast();

  // What the store waits for before it answers, and how often it was asked.
  Completer<void>? held;
  int asked = 0;
  bool refusesAllowList = false;

  @override
  Stream<void> get queued => events.stream;

  @override
  Future<List<CapturedNotification>> pending() async {
    asked++;
    List<CapturedNotification> waiting = await super.pending();
    await held?.future;
    return waiting;
  }

  @override
  Future<void> setAllowList(List<String> packages) async {
    if (refusesAllowList) throw PlatformException(code: "store");
    return super.setAllowList(packages);
  }

  void post(String id) =>
      queue.add(CapturedNotification(id: id, key: id, package: "app", postTime: DateTime(2026, 3, 3), title: "", text: id));

  bool get isEmpty => queue.every((n) => acked.contains(n.id));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessenger messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final _Listener listener = _Listener();
  final MatchingFixture f = MatchingFixture();

  // Runs a task in the UI as the job does (CashcavalBackgroundSchedule.runInDart). Null when no one takes it.
  Future<void> runJob(String task) async {
    ByteData message = const StandardMethodCodec().encodeMethodCall(MethodCall("run", task));
    await messenger.handlePlatformMessage(backgroundScheduleChannel.name, message, (_) {});
  }

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await loadTestSettings();
    await f.setUp();
    global.database = f.db;
    notificationBridge = listener;
    notificationFailures = NotificationFailures(file: MemoryNotificationFailuresFile());
    listener.refusesAllowList = true;
    listener.post("before the start");
    await startNotificationSource(f.db);
  });
  tearDownAll(f.tearDown);

  test('the app takes what waits when it starts, also when the listener refuses its list of apps', () {
    expect(listener.isEmpty, isTrue);
  });

  test('the listener tells the open app, which takes the queue a moment later', () async {
    listener.post("while open");
    listener.events.add(null);
    await waitUntil(() => listener.isEmpty);
  });

  test('a job in the open app ends once the queue is taken, with what came while the app was at it', () async {
    listener.held = Completer();
    listener.post("first");
    int asked = listener.asked;
    Future<void> earlier = drainNotificationsNow();
    await waitUntil(() => listener.asked > asked);
    // The app has read the queue already when this one comes.
    listener.post("second");
    bool ended = false;
    Future<void> job = runJob(backgroundTaskNotifications).whenComplete(() => ended = true);
    await pumpEventQueue();
    expect(ended, isFalse);
    listener.held!.complete();
    listener.held = null;
    await job;
    expect(listener.isEmpty, isTrue);
    await earlier;
  });

  test('the tasks of the jobs keep to themselves', () async {
    int synced = 0;
    runBackgroundTaskInUi(backgroundTaskSync, () async => synced++);
    listener.post("for the other task");
    await runJob(backgroundTaskSync);
    await runJob("unknown");
    expect([synced, listener.isEmpty], [1, false]);
    await runJob(backgroundTaskNotifications);
    expect([synced, listener.isEmpty], [1, true]);
  });
}

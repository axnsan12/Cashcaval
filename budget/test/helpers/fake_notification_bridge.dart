import 'package:budget/struct/external/notificationSource.dart';
import 'package:budget/struct/external/notificationTemplate.dart';

// The native notification listener, faked: a queue to drain, kept samples, captured apps and
// notification access, all set by the test.
class FakeBridge implements NotificationBridge {
  List<CapturedNotification> queue = [];
  List<String> acked = [];
  List<String> allowList = [];
  List<CapturedApp> apps = [];
  List<CapturedNotification> kept = [];
  bool access = true;
  bool capturing = false;
  // Whether the app has ended, so that nothing reaches the listener.
  bool dead = false;

  @override
  bool get available => true;
  @override
  Future<List<CapturedNotification>> pending() async =>
      [for (CapturedNotification n in queue) if (!acked.contains(n.id)) n];
  @override
  Future<void> ack(List<String> ids) async {
    if (!dead) acked.addAll(ids);
  }
  @override
  Future<void> setAllowList(List<String> packages) async => allowList = packages;
  @override
  Future<bool> hasAccess() async => access;
  @override
  Future<void> openAccessSettings() async {}
  @override
  Future<bool> isIgnoringBatteryOptimizations() async => true;
  @override
  Future<void> openBatterySettings() async {}
  @override
  Future<void> startCapture() async => capturing = true;
  @override
  Future<void> stopCapture() async => capturing = false;
  @override
  Future<List<CapturedApp>> capturedApps() async => apps;
  @override
  Future<List<CapturedNotification>> samples(String package) async =>
      [for (CapturedNotification n in kept) if (n.package == package) n];
  @override
  Stream<void> get queued => const Stream.empty();
}


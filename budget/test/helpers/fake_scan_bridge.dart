import 'dart:async';

import 'package:budget/struct/external/scan/scanBridge.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:flutter/services.dart';

// The accessibility service's bridge, faked: the test sets the status and the apps, pushes
// snapshots as the service would and reads what the page asked for.
class FakeScanBridge implements ScanBridge {
  ScanServiceStatus serviceStatus = const ScanServiceStatus(supported: true, sdk: 34, installer: "com.android.vending");
  List<ScanApp> apps = const [ScanApp(package: "ro.example.meridian", label: "Meridian Pay")];
  // The versions that starting a scan reports, by package.
  Map<String, String> versions = {"ro.example.meridian": "5.2.0", "ro.example.zenit": "9.9.0"};
  int appRequests = 0;
  // Answers a request for the apps instead of `apps`, when set.
  Future<List<ScanApp>> Function()? appsAnswer;
  List<ScanSnapshot> buffered = [];
  bool doneWhileAway = false;
  // Thrown once by the next drain.
  Object? drainError;
  // What a start waits for, as it does for the service's process.
  Completer<void>? startHeld;
  int starts = 0;
  String? startedPackage;
  ScanOverlayLabels? startedLabels;
  int stops = 0;
  int openedSettings = 0;
  int openedDetails = 0;
  List<int> rowCounts = [];

  final StreamController<ScanSnapshot> _snapshots = StreamController.broadcast();
  final StreamController<void> _done = StreamController.broadcast();

  void push(ScanSnapshot snapshot) => _snapshots.add(snapshot);
  void tapDone() => _done.add(null);

  @override
  bool get available => true;
  @override
  Future<ScanServiceStatus> status() async => serviceStatus;
  @override
  Future<void> openAccessibilitySettings() async => openedSettings++;
  @override
  Future<void> openAppDetails() async => openedDetails++;
  @override
  Future<List<ScanApp>> launchableApps() {
    appRequests++;
    return appsAnswer?.call() ?? Future.value(apps);
  }

  // The icons asked for, in order; the test fills `icons` to give some a picture.
  List<String> iconRequests = [];
  Map<String, Uint8List> icons = {};
  @override
  Future<Uint8List?> appIcon(String package) async {
    iconRequests.add(package);
    return icons[package];
  }

  @override
  Future<String?> start(String package, ScanOverlayLabels labels) async {
    starts++;
    await startHeld?.future;
    if (!serviceStatus.enabled) throw PlatformException(code: "not_enabled");
    startedPackage = package;
    startedLabels = labels;
    return versions[package];
  }

  @override
  Future<void> setRows(int count) async => rowCounts.add(count);
  @override
  Future<void> stop() async => stops++;
  @override
  Future<ScanDrain> drain() async {
    Object? error = drainError;
    drainError = null;
    if (error != null) throw error;
    ScanDrain drain = ScanDrain(snapshots: List.of(buffered), done: doneWhileAway);
    buffered = [];
    return drain;
  }

  @override
  Stream<ScanSnapshot> get snapshots => _snapshots.stream;
  @override
  Stream<void> get done => _done.stream;
}

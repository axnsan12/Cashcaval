import 'dart:async';
import 'dart:convert';

import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

// Cashcaval's side of the accessibility service (CashcavalScanService.kt, docs/features/
// external-accounts.md §5.4). Tests replace `scanBridge` with a fake.

// What Android says about the service.
class ScanServiceStatus {
  const ScanServiceStatus({
    this.supported = false,
    this.enabled = false,
    this.connected = false,
    this.scanning = false,
    this.sdk = 0,
    this.installer,
  });

  // False off Android: there is no scan.
  final bool supported;
  // The user turned the service on in Android's accessibility settings.
  final bool enabled;
  // Android has bound the service.
  final bool connected;
  final bool scanning;
  final int sdk;
  // The store that installed Cashcaval. Null for an install from a file, which on Android 13 and
  // later needs "Allow restricted settings" before the service can be switched on.
  final String? installer;

  // Whether Android may ask for "Allow restricted settings" before it lets the app have accessibility
  // or notification access: an app installed from a file, on Android 13 or later.
  bool get installedFromFile => sdk >= 33 && installer == null;

  // The same, for the accessibility service while it is still off.
  bool get mayNeedRestrictedSettings => installedFromFile && !enabled;
}

// An app the user can pick for a scan.
class ScanApp {
  const ScanApp({required this.package, required this.label, this.version});

  final String package;
  final String label;
  final String? version;
}

// The words the overlay pill shows, in the user's language.
class ScanOverlayLabels {
  const ScanOverlayLabels({required this.reading, required this.rows, required this.done});

  final String reading;
  final String rows;
  final String done;
}

// What the service kept while Dart was away.
class ScanDrain {
  const ScanDrain({this.snapshots = const [], this.done = false});

  final List<ScanSnapshot> snapshots;
  // True when the user tapped "Done" while Dart was away.
  final bool done;
}

abstract class ScanBridge {
  // Whether this device can run a scan: Android only.
  bool get available;
  Future<ScanServiceStatus> status();
  Future<void> openAccessibilitySettings();
  Future<void> openAppDetails();
  Future<List<ScanApp>> launchableApps();

  // The app's icon as PNG bytes, or null when it has none. Android draws it off the main thread.
  Future<Uint8List?> appIcon(String package);

  // Starts reading `package` and opens it. Returns the app's version. Throws a PlatformException
  // with code `not_enabled` when the service is off.
  Future<String?> start(String package, ScanOverlayLabels labels);
  Future<void> setRows(int count);
  Future<void> stop();
  Future<ScanDrain> drain();

  // Snapshots as the service takes them while a scan runs.
  Stream<ScanSnapshot> get snapshots;
  // The user tapped "Done" in the overlay.
  Stream<void> get done;
}

class MethodChannelScanBridge implements ScanBridge {
  MethodChannelScanBridge() {
    _channel.setMethodCallHandler(_handle);
  }

  static const MethodChannel _channel = MethodChannel("me.cvjd.cashcaval/scan");

  final StreamController<ScanSnapshot> _snapshots = StreamController.broadcast();
  final StreamController<void> _done = StreamController.broadcast();

  bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  bool get available => _android;

  Future<Object?> _handle(MethodCall call) async {
    switch (call.method) {
      case "snapshot":
        _snapshots.add(_parse(call.arguments as String));
      case "done":
        _done.add(null);
    }
    return null;
  }

  static ScanSnapshot _parse(String json) => ScanSnapshot.fromJson(jsonDecode(json) as Map);

  @override
  Stream<ScanSnapshot> get snapshots => _snapshots.stream;

  @override
  Stream<void> get done => _done.stream;

  @override
  Future<ScanServiceStatus> status() async {
    if (!_android) return const ScanServiceStatus();
    Map? map = await _channel.invokeMethod<Map>("status");
    if (map == null) return const ScanServiceStatus();
    return ScanServiceStatus(
      supported: true,
      enabled: map["enabled"] == true,
      connected: map["connected"] == true,
      scanning: map["scanning"] == true,
      sdk: (map["sdk"] as num?)?.toInt() ?? 0,
      installer: map["installer"] as String?,
    );
  }

  @override
  Future<void> openAccessibilitySettings() async {
    if (_android) await _channel.invokeMethod("openAccessibilitySettings");
  }

  @override
  Future<void> openAppDetails() async {
    if (_android) await _channel.invokeMethod("openAppDetails");
  }

  @override
  Future<List<ScanApp>> launchableApps() async {
    if (!_android) return const [];
    List? list = await _channel.invokeMethod<List>("launchableApps");
    return [
      for (Object? item in list ?? const [])
        if (item is Map)
          ScanApp(
            package: item["package"] as String,
            label: item["label"] as String,
            version: item["version"] as String?,
          ),
    ];
  }

  @override
  Future<Uint8List?> appIcon(String package) async {
    if (!_android) return null;
    return _channel.invokeMethod<Uint8List>("appIcon", {"package": package, "size": 96});
  }

  @override
  Future<String?> start(String package, ScanOverlayLabels labels) async {
    Map? map = await _channel.invokeMethod<Map>("start", {
      "package": package,
      "reading": labels.reading,
      "rows": labels.rows,
      "done": labels.done,
    });
    return map?["version"] as String?;
  }

  @override
  Future<void> setRows(int count) async {
    if (_android) await _channel.invokeMethod("setRows", {"count": count});
  }

  @override
  Future<void> stop() async {
    if (_android) await _channel.invokeMethod("stop");
  }

  @override
  Future<ScanDrain> drain() async {
    if (!_android) return const ScanDrain();
    Map? map = await _channel.invokeMethod<Map>("drain");
    if (map == null) return const ScanDrain();
    return ScanDrain(
      snapshots: [
        for (Object? json in (map["snapshots"] as List?) ?? const [])
          if (json is String) _parse(json),
      ],
      done: map["done"] == true,
    );
  }
}

// The bridge the app uses. Tests replace it with a fake.
ScanBridge scanBridge = MethodChannelScanBridge();

import 'package:budget/struct/external/scan/scanBridge.dart';
import 'package:budget/struct/external/scan/scanRun.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_scan_bridge.dart';
import 'helpers/scan_fixtures.dart';

const ScanOverlayLabels labels = ScanOverlayLabels(reading: "reading", rows: "rows", done: "Done");

ScanRun newRun(FakeScanBridge bridge) => ScanRun(
      package: "ro.example.meridian",
      appLabel: "Meridian Pay",
      context: testScanContext(),
      labels: labels,
      bridge: bridge,
      newId: () => "s1",
    );

void main() {
  late FakeScanBridge bridge;

  setUp(() {
    bridge = FakeScanBridge();
    bridge.serviceStatus = const ScanServiceStatus(supported: true, enabled: true, sdk: 34, installer: "com.android.vending");
  });

  test("starting asks the service to read the app, with the overlay's words", () async {
    ScanRun run = newRun(bridge);
    await run.start();
    expect(bridge.startedPackage, "ro.example.meridian");
    expect(bridge.startedLabels!.done, "Done");
    expect(run.appVersion, "5.2.0");
  });

  test("a service that is off throws and leaves nothing running", () async {
    bridge.serviceStatus = const ScanServiceStatus(supported: true, sdk: 34);
    ScanRun run = newRun(bridge);
    await expectLater(run.start(), throwsA(isA<PlatformException>()));
    expect(run.started, false);
  });

  test("the row counter follows the snapshots and goes to the overlay", () async {
    ScanRun run = newRun(bridge);
    await run.start();
    bridge.push(listScreen(1, [
      ["Azi"],
      ["Cafe Luna", "-9,50 RON"],
      ["Sushi Bar", "-61,00 RON"],
    ]));
    await Future<void>.delayed(Duration.zero);
    expect(run.rows.value, 2);
    expect(bridge.rowCounts.last, 2);
  });

  test("snapshots of another app are ignored", () async {
    ScanRun run = newRun(bridge);
    await run.start();
    bridge.push(listScreen(1, [
      ["Azi"],
      ["Cafe Luna", "-9,50 RON"],
      ["Sushi Bar", "-61,00 RON"],
    ], package: "com.other"));
    await Future<void>.delayed(Duration.zero);
    expect(run.snapshotCount, 0);
  });

  test("the done tap completes the run's done future", () async {
    ScanRun run = newRun(bridge);
    await run.start();
    bool done = false;
    run.done.then((_) => done = true);
    bridge.tapDone();
    await Future<void>.delayed(Duration.zero);
    expect(done, true);
  });

  test("finishing replays buffered and live snapshots in the service's order", () async {
    ScanRun run = newRun(bridge);
    await run.start();
    // The service buffered the first screen while Dart was away and sent the second live.
    bridge.buffered = [
      listScreen(1, [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
      ]),
    ];
    bridge.push(listScreen(2, [
      ["Sushi Bar", "-61,00 RON"],
      ["Ieri"],
      ["Kaufland", "-140,00 RON"],
      ["Pharmacy", "-20,00 RON"],
    ]));
    await Future<void>.delayed(Duration.zero);
    ScanRunResult result = await run.finish();
    expect(result.snapshots.map((s) => s.sequence), [1, 2]);
    expect(result.readings.length, 2);
    expect(result.outcome.transactions.map((r) => r.fields!.merchant),
        ["Cafe Luna", "Sushi Bar", "Kaufland", "Pharmacy"]);
    expect(result.recorder.id, "s1");
    expect(result.recorder.appVersion, "5.2.0");
    expect(bridge.stops, 1);
  });

  test("nothing is recorded or kept once the scan has finished", () async {
    ScanRun run = newRun(bridge);
    await run.start();
    await run.finish();
    bridge.push(listScreen(1, [
      ["Azi"],
      ["Cafe Luna", "-9,50 RON"],
      ["Sushi Bar", "-61,00 RON"],
    ]));
    await Future<void>.delayed(Duration.zero);
    expect(run.snapshotCount, 0);
    await expectLater(run.finish(), throwsStateError);
  });

  test("cancel stops the service and returns no result", () async {
    ScanRun run = newRun(bridge);
    await run.start();
    await run.cancel();
    expect(bridge.stops, 1);
    expect(run.finished, true);
  });

  test("the run keeps at most the snapshot limit", () async {
    ScanRun run = newRun(bridge);
    await run.start();
    for (int i = 1; i <= scanRunSnapshotLimit + 5; i++) {
      bridge.push(listScreen(i, [
        ["Azi"],
        ["Cafe $i", "-9,50 RON"],
        ["Sushi $i", "-61,00 RON"],
      ]));
    }
    await Future<void>.delayed(Duration.zero);
    expect(run.snapshotCount, scanRunSnapshotLimit);
  });
}

import 'dart:async';

import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanBridge.dart';
import 'package:budget/struct/external/scan/scanDiagnostics.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanSession.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:flutter/foundation.dart';

// One scan as the page runs it, from "Start scan" to "Done" (docs/features/external-accounts.md
// §5.4). The run asks the service to read the chosen app, collects the snapshots, and keeps the
// overlay's row counter current. Finishing replays the snapshots in the order the service took them
// into a session that records the diagnostics, so snapshots that the service buffered while Dart was
// away land in their place. The run records nothing before `start` and nothing after `finish`.

// The most snapshots a run keeps. The service takes one per content change, and the oldest go first.
const int scanRunSnapshotLimit = 400;

// What a finished run gives the preview.
class ScanRunResult {
  const ScanRunResult({
    required this.outcome,
    required this.recorder,
    required this.snapshots,
    required this.readings,
  });

  final ScanOutcome outcome;
  // The diagnostics of the scan, not yet saved.
  final ScanDiagnosticsRecorder recorder;
  // The snapshots in the order the service took them, for reading the scan again with a template.
  final List<ScanSnapshot> snapshots;
  // What the classifier made of each snapshot.
  final List<ScreenReading> readings;
}

class ScanRun {
  ScanRun({
    required this.package,
    required this.context,
    required this.labels,
    this.sourcePk,
    this.appLabel,
    this.template,
    this.templateId,
    this.cashcavalVersion,
    ScanBridge? bridge,
    String Function()? newId,
  })  : _bridge = bridge ?? scanBridge,
        _newId = newId ?? (() => DateTime.now().microsecondsSinceEpoch.toRadixString(36)) {
    _live = ScanSession(context: context, reader: template ?? const GenericScanRowReader());
  }

  final String package;
  // The scan source that the scan is for, which the recording names.
  final String? sourcePk;
  final String? appLabel;
  final ScanContext context;
  final ScanOverlayLabels labels;
  // The template that reads this app's rows, when it has one.
  final ScanTemplate? template;
  final String? templateId;
  final String? cashcavalVersion;
  final ScanBridge _bridge;
  final String Function() _newId;

  late final ScanSession _live;
  final Map<int, ScanSnapshot> _snapshots = {};
  StreamSubscription<ScanSnapshot>? _snapshotSub;
  StreamSubscription<void>? _doneSub;
  final Completer<void> _done = Completer();
  String? appVersion;
  bool _started = false;
  bool _finished = false;

  // The number of transaction rows so far.
  final ValueNotifier<int> rows = ValueNotifier(0);

  // Completes when the user taps "Done" in the overlay.
  Future<void> get done => _done.future;
  bool get started => _started;
  bool get finished => _finished;
  int get snapshotCount => _snapshots.length;

  // Starts reading the app and opens it. Throws the bridge's PlatformException when the service is
  // off.
  Future<void> start() async {
    if (_started) return;
    _snapshotSub = _bridge.snapshots.listen(_take);
    _doneSub = _bridge.done.listen((_) {
      if (!_done.isCompleted) _done.complete();
    });
    try {
      appVersion = await _bridge.start(package, labels);
    } catch (_) {
      await _close();
      rethrow;
    }
    _started = true;
  }

  void _take(ScanSnapshot snapshot) {
    if (_finished || snapshot.package != package) return;
    _snapshots[snapshot.sequence] = snapshot;
    while (_snapshots.length > scanRunSnapshotLimit) {
      _snapshots.remove(_snapshots.keys.reduce((a, b) => a < b ? a : b));
    }
    _live.add(snapshot);
    int count = _live.rowCount;
    rows.value = count;
    _bridge.setRows(count);
  }

  // Takes what the service buffered while Dart was away.
  Future<void> collect() async {
    ScanDrain drained = await _bridge.drain();
    for (ScanSnapshot snapshot in drained.snapshots) {
      if (snapshot.package != package || _snapshots.containsKey(snapshot.sequence)) continue;
      _snapshots[snapshot.sequence] = snapshot;
    }
    if (drained.done && !_done.isCompleted) _done.complete();
  }

  Future<void> _close() async {
    await _snapshotSub?.cancel();
    await _doneSub?.cancel();
    _snapshotSub = null;
    _doneSub = null;
  }

  // Stops the service and returns the scan: every snapshot replayed in order into a session that
  // records the diagnostics.
  Future<ScanRunResult> finish() async {
    if (_finished) throw StateError("The scan has finished already.");
    await collect();
    try {
      await _bridge.stop();
    } finally {
      _finished = true;
      await _close();
    }
    ScanDiagnosticsRecorder recorder = ScanDiagnosticsRecorder(
      id: _newId(),
      package: package,
      sourcePk: sourcePk,
      appLabel: appLabel,
      appVersion: appVersion,
      cashcavalVersion: cashcavalVersion,
    );
    recorder.note("started", {"package": package});
    ScanSession session = ScanSession(
      context: context,
      reader: template ?? const GenericScanRowReader(),
      trace: recorder,
    );
    List<int> order = _snapshots.keys.toList()..sort();
    List<ScreenReading> readings = [
      for (int sequence in order) session.add(_snapshots[sequence]!),
    ];
    ScanOutcome outcome = session.outcome;
    if (template != null) {
      recorder.templateRun(
        templateId: templateId ?? "",
        rows: outcome.transactions.length,
        rejected: outcome.rejected.length,
      );
    }
    recorder.note("done", {"snapshots": order.length, "rows": outcome.transactions.length});
    return ScanRunResult(
      outcome: outcome,
      recorder: recorder,
      snapshots: [for (int sequence in order) _snapshots[sequence]!],
      readings: readings,
    );
  }

  // Stops without a result: the user left the scan.
  Future<void> cancel() async {
    if (_finished) return;
    _finished = true;
    try {
      await _bridge.stop();
    } catch (_) {}
    await _close();
  }
}

// Reads a finished scan again with `template`, from the snapshots it took. Nothing is recorded.
ScanOutcome readScanAgain(ScanRunResult result, ScanContext context, ScanTemplate template) =>
    readScanSnapshots(result.snapshots, context, template);

// Reads `snapshots` in their order with `reader`, the generic rules when it is null. Nothing is
// recorded.
ScanOutcome readScanSnapshots(List<ScanSnapshot> snapshots, ScanContext context, [ScanRowReader? reader]) =>
    readScanDetailed(snapshots, context, reader).outcome;

// What reading snapshots gave: the scan's outcome and what the classifier made of each snapshot.
class ScanReadback {
  const ScanReadback({required this.outcome, required this.readings});

  final ScanOutcome outcome;
  final List<ScreenReading> readings;
}

// Like readScanSnapshots, and also returns the reading of every snapshot. The readings show why a
// screen that no template row fits is not taken for a transaction list.
ScanReadback readScanDetailed(List<ScanSnapshot> snapshots, ScanContext context, [ScanRowReader? reader]) {
  ScanSession session = ScanSession(context: context, reader: reader ?? const GenericScanRowReader());
  List<ScreenReading> readings = [for (ScanSnapshot snapshot in snapshots) session.add(snapshot)];
  return ScanReadback(outcome: session.outcome, readings: readings);
}

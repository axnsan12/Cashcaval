import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanSession.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/external/scan/snapshotAligner.dart';
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

// Diagnostics of the scan (docs/diagnostics.md, docs/features/external-accounts.md §5.4). While a scan
// runs, the recorder keeps what the scan saw and decided, so a scan that misreads an app can be
// explained: the raw accessibility trees of the screens it looked at, what the classifier decided
// for each screen and row, what the aligner did, how a template fared and how long it took.
//
// Recording starts with the scan and ends with it: nothing is recorded outside a scan session. The
// latest three sessions are kept, on the device, capped by size and by age. A session that the user marked
// as not parsed properly stays past the count and the age. Nothing leaves the device unless the user sends
// or saves a bundle.

const int scanDiagnosticsFormat = 1;

// How a session ended up, in one word, for the list on the diagnostics page.
enum ScanSessionVerdict {
  // Rows were read and few were left out.
  ok,
  // The scan saw no screen it could use.
  noScreens,
  // Screens were read but no transaction rows came out.
  noRows,
  // More than 20 % of the rows of the transaction lists did not parse.
  someUnparsed,
  // The app hides its rows from the scan.
  hidden,
  // A Gemini template failed its self-check.
  templateFailed,
}

// The limits of the ring buffer.
class ScanDiagnosticsLimits {
  const ScanDiagnosticsLimits({
    this.maxSnapshotsPerSession = 80,
    this.maxBytesPerSession = 3 << 20,
    this.maxSessions = 3,
    this.maxTotalBytes = 20 << 20,
    this.maxAge = const Duration(days: 5),
  });

  // Raw snapshots kept in one session; the oldest go first.
  final int maxSnapshotsPerSession;
  final int maxBytesPerSession;
  // The latest sessions that are kept. Older ones stay only when they are marked.
  final int maxSessions;
  // The size of all sessions together, the marked ones included.
  final int maxTotalBytes;
  // Unmarked sessions older than this are deleted.
  final Duration maxAge;
}

// What the list shows of a stored session.
class ScanSessionMeta {
  const ScanSessionMeta({
    required this.id,
    required this.startedAt,
    required this.package,
    this.sourcePk,
    this.appLabel,
    this.appVersion,
    this.cashcavalVersion,
    this.rows = 0,
    this.rejected = 0,
    this.snapshots = 0,
    this.transactionScreens = 0,
    this.otherScreens = 0,
    this.gaps = 0,
    this.verdict = ScanSessionVerdict.ok,
    this.flagged = false,
    this.sizeBytes = 0,
    this.usedTemplate = false,
  });

  final String id;
  final DateTime startedAt;
  final String package;
  // The scan source that the scan was started for.
  final String? sourcePk;
  final String? appLabel;
  final String? appVersion;
  final String? cashcavalVersion;
  final int rows;
  final int rejected;
  final int snapshots;
  final int transactionScreens;
  final int otherScreens;
  final int gaps;
  final ScanSessionVerdict verdict;
  // The user said this scan did not parse properly.
  final bool flagged;
  final int sizeBytes;
  final bool usedTemplate;

  Map<String, Object?> toJson() => {
        "id": id,
        "startedAt": startedAt.toIso8601String(),
        "package": package,
        if (sourcePk != null) "source": sourcePk,
        if (appLabel != null) "appLabel": appLabel,
        if (appVersion != null) "appVersion": appVersion,
        if (cashcavalVersion != null) "cashcavalVersion": cashcavalVersion,
        "rows": rows,
        "rejected": rejected,
        "snapshots": snapshots,
        "transactionScreens": transactionScreens,
        "otherScreens": otherScreens,
        "gaps": gaps,
        "verdict": verdict.name,
        "flagged": flagged,
        "sizeBytes": sizeBytes,
        "usedTemplate": usedTemplate,
      };

  static ScanSessionMeta fromJson(Map json) => ScanSessionMeta(
        id: json["id"] as String,
        startedAt: DateTime.parse(json["startedAt"] as String),
        package: json["package"] as String? ?? "",
        sourcePk: json["source"] as String?,
        appLabel: json["appLabel"] as String?,
        appVersion: json["appVersion"] as String?,
        cashcavalVersion: json["cashcavalVersion"] as String?,
        rows: (json["rows"] as num?)?.toInt() ?? 0,
        rejected: (json["rejected"] as num?)?.toInt() ?? 0,
        snapshots: (json["snapshots"] as num?)?.toInt() ?? 0,
        transactionScreens: (json["transactionScreens"] as num?)?.toInt() ?? 0,
        otherScreens: (json["otherScreens"] as num?)?.toInt() ?? 0,
        gaps: (json["gaps"] as num?)?.toInt() ?? 0,
        verdict: ScanSessionVerdict.values.asNameMap()[json["verdict"]] ?? ScanSessionVerdict.ok,
        flagged: json["flagged"] == true,
        sizeBytes: (json["sizeBytes"] as num?)?.toInt() ?? 0,
        usedTemplate: json["usedTemplate"] == true,
      );

  ScanSessionMeta copyWith({bool? flagged, int? sizeBytes}) => ScanSessionMeta(
        id: id,
        startedAt: startedAt,
        package: package,
        sourcePk: sourcePk,
        appLabel: appLabel,
        appVersion: appVersion,
        cashcavalVersion: cashcavalVersion,
        rows: rows,
        rejected: rejected,
        snapshots: snapshots,
        transactionScreens: transactionScreens,
        otherScreens: otherScreens,
        gaps: gaps,
        verdict: verdict,
        flagged: flagged ?? this.flagged,
        sizeBytes: sizeBytes ?? this.sizeBytes,
        usedTemplate: usedTemplate,
      );
}

// Returns the verdict of a finished scan.
ScanSessionVerdict scanSessionVerdict(ScanOutcome outcome, {bool templateFailed = false}) {
  if (templateFailed) return ScanSessionVerdict.templateFailed;
  if (outcome.hidden) return ScanSessionVerdict.hidden;
  if (outcome.snapshots == 0 || (outcome.transactionScreens == 0 && outcome.transactions.isEmpty)) {
    return outcome.otherScreens > 0 || outcome.snapshots > 0
        ? ScanSessionVerdict.noRows
        : ScanSessionVerdict.noScreens;
  }
  if (outcome.transactions.isEmpty) return ScanSessionVerdict.noRows;
  if (outcome.unparsedShare > 0.2) return ScanSessionVerdict.someUnparsed;
  return ScanSessionVerdict.ok;
}

class _Entry {
  _Entry(this.type, this.atMs, this.json, this.size);
  final String type;
  final int atMs;
  // The entry as JSON text, encoded once.
  final String json;
  final int size;
}

// Records one scan session. Attach it to a ScanSession as its trace when the scan starts and
// finish it when the scan ends. Never create one outside a scan.
class ScanDiagnosticsRecorder extends ScanTrace {
  ScanDiagnosticsRecorder({
    required this.id,
    required this.package,
    this.sourcePk,
    this.appLabel,
    this.appVersion,
    this.cashcavalVersion,
    this.limits = const ScanDiagnosticsLimits(),
    DateTime? startedAt,
    int Function()? nowMs,
  })  : startedAt = startedAt ?? DateTime.now(),
        _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch) {
    _startMs = _nowMs();
  }

  final String id;
  final String package;
  // The scan source that the scan was started for.
  final String? sourcePk;
  final String? appLabel;
  final String? appVersion;
  final String? cashcavalVersion;
  final ScanDiagnosticsLimits limits;
  final DateTime startedAt;
  final int Function() _nowMs;
  late final int _startMs;

  final Queue<_Entry> _entries = Queue();
  int _bytes = 0;
  int _snapshotCount = 0;
  int _dropped = 0;
  bool templateFailed = false;
  bool usedTemplate = false;

  // How many entries are held, for tests.
  int get length => _entries.length;
  int get snapshotCount => _snapshotCount;
  int get bytes => _bytes;
  int get dropped => _dropped;

  void _add(String type, Map<String, Object?> data) {
    String json = jsonEncode(data);
    _Entry entry = _Entry(type, _nowMs() - _startMs, json, json.length);
    _entries.addLast(entry);
    _bytes += entry.size;
    if (type == "snapshot") _snapshotCount++;
    _trim();
  }

  // Drops the oldest raw snapshots first, so the decisions that explain a scan outlast the trees
  // they were made on. Only when no snapshot is left does an old decision go.
  void _trim() {
    while (_snapshotCount > limits.maxSnapshotsPerSession ||
        (_bytes > limits.maxBytesPerSession && _snapshotCount > 0)) {
      _Entry? oldest = _entries.cast<_Entry?>().firstWhere((e) => e!.type == "snapshot", orElse: () => null);
      if (oldest == null) break;
      _entries.remove(oldest);
      _bytes -= oldest.size;
      _snapshotCount--;
      _dropped++;
    }
    while (_bytes > limits.maxBytesPerSession && _entries.length > 1) {
      _Entry first = _entries.removeFirst();
      _bytes -= first.size;
      _dropped++;
    }
  }

  @override
  void snapshot(ScanSnapshot snapshot) => _add("snapshot", snapshot.toJson());

  @override
  void reading(ScreenReading reading) => _add("reading", reading.toJson());

  @override
  void alignment(int sequence, AlignDecision decision) =>
      _add("alignment", {"seq": sequence, ...decision.toJson()});

  // Records the result of the template interpreter on a screen's rows: how many rows it read and
  // how many it could not.
  void templateRun({required String templateId, required int rows, required int rejected}) {
    usedTemplate = true;
    _add("template", {"template": templateId, "rows": rows, "rejected": rejected});
  }

  // Records one step of a Gemini template request: the attempt number, whether it passed the
  // self-check and the disagreements. The data holds no key and no password.
  void aiAttempt({
    required int attempt,
    required bool passed,
    List<Map<String, Object?>> disagreements = const [],
    String? problem,
  }) {
    if (!passed) templateFailed = true;
    _add("gemini", {
      "attempt": attempt,
      "passed": passed,
      if (disagreements.isNotEmpty) "disagreements": disagreements,
      if (problem != null) "problem": problem,
    });
  }

  // Records a note: a timing or an event of the scan, such as "started" or "done".
  void note(String text, [Map<String, Object?> data = const {}]) =>
      _add("note", {"text": text, ...data});

  // Returns the session as JSON, with the outcome's summary.
  Map<String, Object?> toJson(ScanOutcome outcome, {bool flagged = false}) {
    ScanSessionVerdict verdict = scanSessionVerdict(outcome, templateFailed: templateFailed);
    return {
      "format": scanDiagnosticsFormat,
      "id": id,
      "startedAt": startedAt.toIso8601String(),
      "endedAt": DateTime.now().toIso8601String(),
      "package": package,
      if (sourcePk != null) "source": sourcePk,
      if (appLabel != null) "appLabel": appLabel,
      if (appVersion != null) "appVersion": appVersion,
      if (cashcavalVersion != null) "cashcavalVersion": cashcavalVersion,
      "usedTemplate": usedTemplate,
      "flagged": flagged,
      "verdict": verdict.name,
      "summary": {
        "rows": outcome.rowCount,
        "rejected": outcome.rejected.length,
        "snapshots": outcome.snapshots,
        "transactionScreens": outcome.transactionScreens,
        "otherScreens": outcome.otherScreens,
        "gaps": outcome.gaps,
        "unparsedShare": outcome.unparsedShare,
        "hidden": outcome.hidden,
        if (outcome.firstDay != null) "firstDay": outcome.firstDay!.toIso8601String(),
        if (outcome.lastDay != null) "lastDay": outcome.lastDay!.toIso8601String(),
        if (outcome.balance != null) "balance": outcome.balance!.toJson(),
        "droppedEntries": _dropped,
      },
      "result": {
        "accepted": [for (ScanRow r in outcome.transactions) r.toJson()],
        "rejected": [for (ScanRow r in outcome.rejected) r.toJson()],
      },
      "events": [
        for (_Entry e in _entries)
          {"t": e.atMs, "type": e.type, "data": jsonDecode(e.json)},
      ],
    };
  }

  ScanSessionMeta meta(ScanOutcome outcome, {bool flagged = false}) => ScanSessionMeta(
        id: id,
        startedAt: startedAt,
        package: package,
        sourcePk: sourcePk,
        appLabel: appLabel,
        appVersion: appVersion,
        cashcavalVersion: cashcavalVersion,
        rows: outcome.rowCount,
        rejected: outcome.rejected.length,
        snapshots: outcome.snapshots,
        transactionScreens: outcome.transactionScreens,
        otherScreens: outcome.otherScreens,
        gaps: outcome.gaps,
        verdict: scanSessionVerdict(outcome, templateFailed: templateFailed),
        flagged: flagged,
        usedTemplate: usedTemplate,
      );
}

// Stores finished sessions in a directory: `<id>.json` for the session and `<id>.meta.json` for
// what the list shows, so the list does not read the trees. A session without a readable entry for the list
// is what an app that was stopped in the middle of a save leaves behind. The cleanup deletes it.
class ScanDiagnosticsStore {
  ScanDiagnosticsStore(this.directory, {this.limits = const ScanDiagnosticsLimits(), DateTime Function()? now})
      : _now = now ?? DateTime.now;

  final Directory directory;
  final ScanDiagnosticsLimits limits;
  final DateTime Function() _now;

  // The store in the app's support directory.
  static Future<ScanDiagnosticsStore> open({ScanDiagnosticsLimits limits = const ScanDiagnosticsLimits()}) async {
    Directory support = await getApplicationSupportDirectory();
    return ScanDiagnosticsStore(Directory("${support.path}/scan_diagnostics"), limits: limits);
  }

  File _session(String id) => File("${directory.path}/$id.json");
  File _meta(String id) => File("${directory.path}/$id.meta.json");

  // The last change queued for each directory. Several stores can be open on the same one.
  static final Map<String, Future<void>> _changes = {};

  // Runs `change` once the earlier changes to the directory are done, so the cleanup never meets a session
  // that is half written.
  Future<T> _inTurn<T>(Future<T> Function() change) {
    Future<T> result = (_changes[directory.path] ?? Future<void>.value()).then((_) => change());
    _changes[directory.path] = result.then((_) {}, onError: (_) {});
    return result;
  }

  // Replaces the whole file at once, so a write that the system stops leaves the old content.
  Future<void> _write(File file, String text) async {
    File part = File("${file.path}.tmp");
    await part.writeAsString(text, flush: true);
    await part.rename(file.path);
  }

  // Saves a finished session and applies the limits. Never throws: a full disk loses the
  // diagnostics, not the scan.
  Future<void> save(ScanDiagnosticsRecorder recorder, ScanOutcome outcome, {bool flagged = false}) async {
    if (kIsWeb) return;
    try {
      await _inTurn(() async {
        await directory.create(recursive: true);
        String json = jsonEncode(recorder.toJson(outcome, flagged: flagged));
        await _write(_session(recorder.id), json);
        ScanSessionMeta meta = recorder.meta(outcome, flagged: flagged).copyWith(sizeBytes: json.length);
        await _write(_meta(recorder.id), jsonEncode(meta.toJson()));
        await _prune();
      });
    } catch (e) {
      debugPrint("Scan diagnostics: ${errorForLog(e)}");
    }
  }

  // Lists the stored sessions, the newest first, after applying the limits.
  Future<List<ScanSessionMeta>> list() => _inTurn(_prune);

  // Returns a session's full JSON, or null when it is gone or its file is cut off, as after a write that
  // the system stopped.
  Future<Map<String, Object?>?> read(String id) async {
    File file = _session(id);
    if (!await file.exists()) return null;
    try {
      return (jsonDecode(await file.readAsString()) as Map).cast<String, Object?>();
    } catch (_) {
      return null;
    }
  }

  // Marks a session as one that did not parse properly, or clears the mark.
  Future<void> flag(String id, bool flagged) => _inTurn(() async {
        Map<String, Object?>? session = await read(id);
        if (session == null) return;
        session["flagged"] = flagged;
        await _write(_session(id), jsonEncode(session));
        File meta = _meta(id);
        if (await meta.exists()) {
          ScanSessionMeta m = ScanSessionMeta.fromJson(jsonDecode(await meta.readAsString()) as Map);
          await _write(meta, jsonEncode(m.copyWith(flagged: flagged).toJson()));
        }
      });

  // Adds an event to a stored session: what happened after the scan ended, such as a Gemini
  // template attempt.
  Future<void> appendEvent(String id, String type, Map<String, Object?> data, {bool templateFailed = false}) async {
    try {
      await _inTurn(() async {
        Map<String, Object?>? session = await read(id);
        if (session == null) return;
        List events = (session["events"] as List?) ?? [];
        DateTime started = DateTime.parse(session["startedAt"] as String);
        events.add({"t": _now().difference(started).inMilliseconds, "type": type, "data": data});
        session["events"] = events;
        if (templateFailed) session["verdict"] = ScanSessionVerdict.templateFailed.name;
        String json = jsonEncode(session);
        await _write(_session(id), json);
        File meta = _meta(id);
        if (await meta.exists()) {
          ScanSessionMeta m = ScanSessionMeta.fromJson(jsonDecode(await meta.readAsString()) as Map);
          Map<String, Object?> updated = {
            ...m.copyWith(sizeBytes: json.length).toJson(),
            if (templateFailed) "verdict": ScanSessionVerdict.templateFailed.name,
          };
          await _write(meta, jsonEncode(updated));
        }
      });
    } catch (e) {
      debugPrint("Scan diagnostics: ${errorForLog(e)}");
    }
  }

  Future<void> delete(String id) => _inTurn(() => _delete(id));

  // The session goes first, so a stop in between leaves an entry of the list that can be deleted again.
  Future<void> _delete(String id) async {
    for (File file in [_session(id), _meta(id)]) {
      if (await file.exists()) await file.delete();
    }
  }

  // Deletes every stored session.
  Future<void> clear() => _inTurn(() async {
        if (!await directory.exists()) return;
        await for (FileSystemEntity entity in directory.list()) {
          if (entity is File) await entity.delete();
        }
      });

  // Applies the limits and deletes the files that belong to no session of the list.
  Future<void> prune() => _inTurn(_prune);

  // Sessions past the age or the count go, unless the user marked them. When the rest is larger than the total
  // size, the oldest go until it fits, the marked ones last. The latest session always stays. Returns the
  // sessions that are left, the newest first.
  Future<List<ScanSessionMeta>> _prune() async {
    if (!await directory.exists()) return [];
    List<File> files = [
      await for (FileSystemEntity entity in directory.list())
        if (entity is File) entity,
    ];
    List<ScanSessionMeta> metas = [];
    for (File file in files) {
      if (!file.path.endsWith(".meta.json")) continue;
      try {
        metas.add(ScanSessionMeta.fromJson(jsonDecode(await file.readAsString()) as Map));
      } catch (_) {}
    }
    Set<String> listed = {
      for (ScanSessionMeta m in metas) ...["${m.id}.json", "${m.id}.meta.json"],
    };
    for (File file in files) {
      if (!listed.contains(file.uri.pathSegments.last)) await file.delete();
    }
    DateTime cutoff = _now().subtract(limits.maxAge);
    // Newest first.
    metas.sort((a, b) => b.startedAt.compareTo(a.startedAt));
    List<ScanSessionMeta> kept = [];
    for (ScanSessionMeta m in metas) {
      if (m.flagged || (kept.length < limits.maxSessions && !m.startedAt.isBefore(cutoff))) {
        kept.add(m);
      } else {
        await _delete(m.id);
      }
    }
    int total = kept.fold(0, (sum, m) => sum + m.sizeBytes);
    List<ScanSessionMeta> oldestFirst = kept.skip(1).toList().reversed.toList();
    for (ScanSessionMeta m in [...oldestFirst.where((m) => !m.flagged), ...oldestFirst.where((m) => m.flagged)]) {
      if (total <= limits.maxTotalBytes) break;
      total -= m.sizeBytes;
      kept.remove(m);
      await _delete(m.id);
    }
    return kept;
  }
}

// Returns the raw snapshots a stored session holds, in the order the service took them. The ring
// buffer may have dropped the oldest.
List<ScanSnapshot> scanSnapshotsOfSession(Map<String, Object?> session) {
  List<ScanSnapshot> out = [];
  for (Object? event in (session["events"] as List?) ?? const []) {
    if (event is! Map || event["type"] != "snapshot") continue;
    Object? data = event["data"];
    if (data is Map) out.add(ScanSnapshot.fromJson(data));
  }
  out.sort((a, b) => a.sequence.compareTo(b.sequence));
  return out;
}

// Returns what the classifier made of the screens of a stored session, by the sequence of the screen. It can
// name screens whose snapshot the ring buffer dropped.
Map<int, ScreenReading> scanReadingsOfSession(Map<String, Object?> session) {
  Map<int, ScreenReading> out = {};
  for (Object? event in (session["events"] as List?) ?? const []) {
    if (event is! Map || event["type"] != "reading") continue;
    Object? data = event["data"];
    ScreenReading? reading = data is Map ? ScreenReading.fromJson(data) : null;
    if (reading != null) out[reading.sequence] = reading;
  }
  return out;
}

// Counts the screens of a stored session: those it still holds, and those that only left a reading because
// the ring buffer dropped their snapshot.
({int kept, int dropped}) scanScreenCounts(Map<String, Object?> session) {
  int kept = 0;
  int readings = 0;
  for (Object? event in (session["events"] as List?) ?? const []) {
    if (event is! Map) continue;
    if (event["type"] == "snapshot") kept++;
    if (event["type"] == "reading") readings++;
  }
  return (kept: kept, dropped: readings > kept ? readings - kept : 0);
}

// A group of rejected rows that share a reason, for the page that explains why rows were left out.
class ScanRejectionGroup {
  const ScanRejectionGroup({required this.reason, required this.count, required this.examples});

  final ScanRejectReason reason;
  final int count;
  // The texts of up to three rows, joined with " | ".
  final List<String> examples;
}

// Groups the rejected rows of a stored session by reason, the most frequent first.
List<ScanRejectionGroup> scanRejectionGroups(Map<String, Object?> session) {
  Map<ScanRejectReason, List<String>> by = {};
  List rejected = ((session["result"] as Map?)?["rejected"] as List?) ?? const [];
  for (Object? row in rejected) {
    if (row is! Map) continue;
    ScanRejectReason? reason = ScanRejectReason.values.asNameMap()[row["reason"]];
    if (reason == null) continue;
    by.putIfAbsent(reason, () => []).add(((row["texts"] as List?) ?? const []).join(" | "));
  }
  List<ScanRejectionGroup> groups = [
    for (MapEntry<ScanRejectReason, List<String>> e in by.entries)
      ScanRejectionGroup(reason: e.key, count: e.value.length, examples: e.value.take(3).toList()),
  ];
  groups.sort((a, b) => b.count.compareTo(a.count));
  return groups;
}

// Returns the verdicts of the screens of a stored session, as counts by verdict name.
Map<String, int> scanScreenVerdictCounts(Map<String, Object?> session) {
  Map<String, int> counts = {};
  for (Object? event in (session["events"] as List?) ?? const []) {
    if (event is! Map || event["type"] != "reading") continue;
    String? verdict = (event["data"] as Map?)?["verdict"] as String?;
    if (verdict != null) counts[verdict] = (counts[verdict] ?? 0) + 1;
  }
  return counts;
}

// Opens the store the app uses. Tests replace it with one in a temporary directory.
Future<ScanDiagnosticsStore> Function() openScanDiagnosticsStore = ScanDiagnosticsStore.open;

// Deletes the recordings and leftover files that the store no longer keeps. The app calls it at startup,
// because the limits otherwise apply only when a scan ends or the list of recordings opens.
Future<void> cleanUpScanRecordings() async {
  if (kIsWeb) return;
  try {
    await (await openScanDiagnosticsStore()).prune();
  } catch (e) {
    debugPrint("Scan diagnostics: ${errorForLog(e)}");
  }
}

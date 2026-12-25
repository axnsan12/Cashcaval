import 'dart:convert';
import 'dart:io';

import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanDiagnostics.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanSession.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/scan_fixtures.dart';

ScanDiagnosticsRecorder recorder(String id, {ScanDiagnosticsLimits? limits, DateTime? at}) =>
    ScanDiagnosticsRecorder(
      id: id,
      package: "ro.example.meridian",
      appLabel: "Meridian Pay",
      appVersion: "4.2.0",
      cashcavalVersion: "7.0.1",
      limits: limits ?? const ScanDiagnosticsLimits(),
      startedAt: at,
    );

ScanSession traced(ScanDiagnosticsRecorder r) => ScanSession(context: testScanContext(), trace: r);

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync("scan_diag"));
  tearDown(() => dir.deleteSync(recursive: true));

  List<List<String>> rows(int n) => [
        ["Azi"],
        for (int i = 0; i < n; i++) ["Shop $i", "-${10 + i},00 RON"],
      ];

  test("records the trees, decisions and alignments of a scan", () {
    ScanDiagnosticsRecorder r = recorder("a");
    ScanSession s = traced(r);
    s.add(listScreen(1, rows(3)));
    s.add(listScreen(2, [["Shop 2", "-12,00 RON"], ["Shop 3", "-13,00 RON"], ["Shop 4", "-14,00 RON"]]));
    Map<String, Object?> json = r.toJson(s.outcome);
    List events = json["events"] as List;
    expect(events.where((e) => e["type"] == "snapshot").length, 2);
    expect(events.where((e) => e["type"] == "reading").length, 2);
    expect(events.where((e) => e["type"] == "alignment").length, 2);
    Map snapshot = events.firstWhere((e) => e["type"] == "snapshot")["data"] as Map;
    expect(snapshot["package"], "ro.example.meridian");
    expect(jsonEncode(snapshot), contains("RecyclerView"));
    Map reading = events.firstWhere((e) => e["type"] == "reading")["data"] as Map;
    expect(reading["verdict"], "transactionList");
    expect((reading["rows"] as List).first["kind"], anyOf("heading", "transaction"));
    Map alignment = events.lastWhere((e) => e["type"] == "alignment")["data"] as Map;
    expect(alignment["overlap"], 1);
    expect(alignment["added"], 2);
    expect(json["package"], "ro.example.meridian");
    expect(json["appVersion"], "4.2.0");
    expect(json["cashcavalVersion"], "7.0.1");
    expect((json["summary"] as Map)["rows"], 5);
  });

  test("keeps at most the snapshot count and drops the oldest trees first", () {
    ScanDiagnosticsRecorder r = recorder("a", limits: const ScanDiagnosticsLimits(maxSnapshotsPerSession: 5));
    ScanSession s = traced(r);
    for (int i = 1; i <= 12; i++) {
      s.add(listScreen(i, [["Azi"], ["Shop $i", "-1,00 RON"], ["Shop ${i + 1}", "-2,00 RON"]]));
    }
    expect(r.snapshotCount, 5);
    expect(r.dropped, 7);
    List events = r.toJson(s.outcome)["events"] as List;
    List<int> seqs = [for (Map e in events.where((e) => e["type"] == "snapshot")) (e["data"] as Map)["seq"] as int];
    expect(seqs, [8, 9, 10, 11, 12]);
    // The decisions of every screen stay.
    expect(events.where((e) => e["type"] == "reading").length, 12);
  });

  test("keeps the session under its byte cap", () {
    ScanDiagnosticsRecorder r =
        recorder("a", limits: const ScanDiagnosticsLimits(maxBytesPerSession: 6000, maxSnapshotsPerSession: 100));
    ScanSession s = traced(r);
    for (int i = 1; i <= 30; i++) {
      s.add(listScreen(i, [["Azi"], ["Shop $i", "-1,00 RON"], ["Shop ${i + 1}", "-2,00 RON"]]));
    }
    expect(r.bytes, lessThanOrEqualTo(6000));
    expect(r.dropped, greaterThan(0));
  });

  test("records Gemini attempts and flags a failed template", () {
    ScanDiagnosticsRecorder r = recorder("a");
    ScanSession s = traced(r);
    s.add(listScreen(1, rows(3)));
    r.geminiAttempt(attempt: 1, passed: false, disagreements: [
      {"row": 1, "field": "amount", "expected": "-1.00", "actual": "none"},
    ]);
    r.geminiAttempt(attempt: 2, passed: false, problem: "still disagrees");
    r.templateRun(templateId: "t1", rows: 3, rejected: 1);
    Map<String, Object?> json = r.toJson(s.outcome);
    expect(json["verdict"], "templateFailed");
    expect(json["usedTemplate"], true);
    expect(jsonEncode(json), contains("still disagrees"));
  });

  test("the verdict follows the outcome", () {
    ScanSession empty = ScanSession(context: testScanContext());
    expect(scanSessionVerdict(empty.outcome), ScanSessionVerdict.noScreens);
    ScanSession other = ScanSession(context: testScanContext());
    other.add(listScreen(1, [["Notificări"], ["Securitate"], ["Limbă", "Română"]]));
    expect(scanSessionVerdict(other.outcome), ScanSessionVerdict.noRows);
    ScanSession ok = ScanSession(context: testScanContext());
    ok.add(listScreen(1, rows(4)));
    expect(scanSessionVerdict(ok.outcome), ScanSessionVerdict.ok);
    ScanSession some = ScanSession(context: testScanContext());
    some.add(listScreen(1, [
      ["Azi"],
      ["A", "-1,00 RON"],
      ["B", "-2,00 RON"],
      ["C", "-3,00 RON"],
      ["D", "-4,00 RON"],
      ["Two", "1,00 RON", "2,00 RON"],
      ["Two", "3,00 RON", "2,00 RON"],
      ["Two", "5,00 RON", "2,00 RON"],
    ]));
    expect(scanSessionVerdict(some.outcome), ScanSessionVerdict.someUnparsed);
  });

  group("store", () {
    ScanDiagnosticsStore store({ScanDiagnosticsLimits? limits, DateTime? now}) =>
        ScanDiagnosticsStore(dir, limits: limits ?? const ScanDiagnosticsLimits(), now: now == null ? null : () => now);

    Future<void> save(ScanDiagnosticsStore st, String id, DateTime at) async {
      ScanDiagnosticsRecorder r = recorder(id, at: at);
      ScanSession s = traced(r);
      s.add(listScreen(1, rows(3)));
      await st.save(r, s.outcome);
    }

    test("lists sessions newest first and reads one back", () async {
      ScanDiagnosticsStore st = store(limits: const ScanDiagnosticsLimits(maxSessions: 10));
      await save(st, "old", DateTime.now().subtract(const Duration(hours: 5)));
      await save(st, "new", DateTime.now());
      List<ScanSessionMeta> list = await st.list();
      expect(list.map((m) => m.id), ["new", "old"]);
      expect(list.first.rows, 3);
      expect(list.first.appLabel, "Meridian Pay");
      Map<String, Object?> session = (await st.read("new"))!;
      expect(session["package"], "ro.example.meridian");
      expect(await st.read("missing"), isNull);
    });

    test("deletes sessions after their age", () async {
      DateTime now = DateTime(2026, 12, 20);
      ScanDiagnosticsStore st = store(now: now);
      await save(st, "fresh", now.subtract(const Duration(days: 2)));
      await save(st, "stale", now.subtract(const Duration(days: 6)));
      expect((await st.list()).map((m) => m.id), ["fresh"]);
      expect(File("${dir.path}/stale.json").existsSync(), false);
    });

    test("keeps at most the session count, dropping the oldest", () async {
      ScanDiagnosticsStore st = store(limits: const ScanDiagnosticsLimits(maxSessions: 3));
      DateTime now = DateTime.now();
      for (int i = 0; i < 5; i++) {
        await save(st, "s$i", now.subtract(Duration(minutes: 50 - i)));
      }
      expect((await st.list()).map((m) => m.id).toSet(), {"s2", "s3", "s4"});
    });

    test("keeps the latest three sessions by default", () async {
      ScanDiagnosticsStore st = store();
      DateTime now = DateTime.now();
      for (int i = 0; i < 5; i++) {
        await save(st, "s$i", now.subtract(Duration(minutes: 50 - i)));
      }
      expect((await st.list()).map((m) => m.id), ["s4", "s3", "s2"]);
    });

    test("keeps the total size under its cap", () async {
      ScanDiagnosticsStore st = store(limits: const ScanDiagnosticsLimits(maxTotalBytes: 5000));
      DateTime now = DateTime.now();
      for (int i = 0; i < 6; i++) {
        await save(st, "s$i", now.subtract(Duration(minutes: 10 - i)));
      }
      List<ScanSessionMeta> list = await st.list();
      expect(list.fold(0, (sum, m) => sum + m.sizeBytes), lessThanOrEqualTo(5000));
      expect(list.first.id, "s5");
    });

    test("keeps a marked session past the age and the count", () async {
      DateTime now = DateTime(2026, 12, 20);
      ScanDiagnosticsStore st = store(now: now);
      await save(st, "marked", now.subtract(const Duration(days: 4)));
      await st.flag("marked", true);
      st = store(now: now.add(const Duration(days: 30)));
      for (int i = 0; i < 5; i++) {
        await save(st, "s$i", now.add(Duration(days: 29, minutes: i)));
      }
      expect((await st.list()).map((m) => m.id), ["s4", "s3", "s2", "marked"]);
      expect(await st.read("marked"), isNotNull);

      await st.flag("marked", false);
      expect((await st.list()).map((m) => m.id), ["s4", "s3", "s2"]);
      expect(File("${dir.path}/marked.json").existsSync(), false);
    });

    test("over the total size, drops the oldest unmarked session first and never the newest", () async {
      ScanDiagnosticsStore st = store();
      DateTime now = DateTime.now();
      for (int i = 0; i < 3; i++) {
        await save(st, "s$i", now.subtract(Duration(minutes: 10 - i)));
      }
      await st.flag("s0", true);
      int size = (await st.list()).first.sizeBytes;
      Future<List<String>> listWithin(int bytes) async => [
            for (ScanSessionMeta m in await store(limits: ScanDiagnosticsLimits(maxTotalBytes: bytes)).list()) m.id,
          ];
      expect(await listWithin(size * 5 ~/ 2), ["s2", "s0"]);
      await st.flag("s2", true);
      await save(st, "s3", now);
      expect(await listWithin(size * 5 ~/ 2), ["s3", "s2"]);
      expect(await listWithin(1), ["s3"]);
    });

    test("deletes the files of recordings that were never finished", () async {
      ScanDiagnosticsStore st = store();
      await save(st, "whole", DateTime.now());
      await save(st, "cut", DateTime.now().subtract(const Duration(minutes: 1)));
      File file(String name) => File("${dir.path}/$name");
      // The app was stopped before the entry of the list was written, while it was written, or while the
      // recording itself was written.
      await file("whole.json").copy(file("alone.json").path);
      await file("cut.meta.json").writeAsString('{"id": "cu');
      await file("half.json.tmp").writeAsString('{"format": 1, "ev');
      expect((await st.list()).map((m) => m.id), ["whole"]);
      expect({for (FileSystemEntity e in dir.listSync()) e.uri.pathSegments.last}, {"whole.json", "whole.meta.json"});
      expect(await st.read("whole"), isNotNull);
    });

    test("leaves a recording alone while it is being written", () async {
      List<Future> work = [];
      for (int i = 0; i < 3; i++) {
        work.add(save(store(), "s$i", DateTime.now().subtract(Duration(minutes: 3 - i))));
        for (int j = 0; j < 20; j++) {
          work.add(store().list());
        }
      }
      await Future.wait(work);
      expect((await store().list()).map((m) => m.id), ["s2", "s1", "s0"]);
      for (int i = 0; i < 3; i++) {
        expect(await store().read("s$i"), isNotNull);
      }
    });

    test("a mark and an event that arrive together are both kept", () async {
      ScanDiagnosticsStore st = store();
      await save(st, "a", DateTime.now());
      await Future.wait([
        st.flag("a", true),
        store().appendEvent("a", "gemini", {"attempt": 1, "passed": false}, templateFailed: true),
        store().list(),
      ]);
      ScanSessionMeta meta = (await st.list()).single;
      expect(meta.flagged, true);
      expect(meta.verdict, ScanSessionVerdict.templateFailed);
      Map<String, Object?> session = (await st.read("a"))!;
      expect(session["flagged"], true);
      expect(((session["events"] as List).last as Map)["type"], "gemini");
    });

    test("a deleted recording stays deleted when it was just marked", () async {
      ScanDiagnosticsStore st = store();
      await save(st, "a", DateTime.now());
      await Future.wait([st.flag("a", true), st.delete("a")]);
      expect(dir.listSync(), isEmpty);
    });

    test("the cleanup at startup deletes leftovers and old recordings", () async {
      await save(store(), "a", DateTime.now().subtract(const Duration(days: 1)));
      File("${dir.path}/alone.json").writeAsStringSync("{}");
      openScanDiagnosticsStore = () async => store(now: DateTime.now().add(const Duration(days: 10)));
      addTearDown(() => openScanDiagnosticsStore = ScanDiagnosticsStore.open);
      await cleanUpScanRecordings();
      expect(dir.listSync(), isEmpty);
    });

    test("flags a session and clears everything", () async {
      ScanDiagnosticsStore st = store();
      await save(st, "a", DateTime.now());
      await st.flag("a", true);
      expect((await st.list()).single.flagged, true);
      expect((await st.read("a"))!["flagged"], true);
      await st.clear();
      expect(await st.list(), isEmpty);
      expect(dir.listSync(), isEmpty);
    });

    test("appends an event after the scan, such as a failed template attempt", () async {
      ScanDiagnosticsStore st = store();
      await save(st, "a", DateTime.now());
      await st.appendEvent("a", "gemini", {"attempt": 1, "passed": false}, templateFailed: true);
      expect((await st.list()).single.verdict, ScanSessionVerdict.templateFailed);
      List events = (await st.read("a"))!["events"] as List;
      expect(events.last["type"], "gemini");
    });
  });

  test("groups the rejected rows by reason, most frequent first", () {
    ScanSession s = traced(recorder("a"));
    s.add(listScreen(1, [
      ["Azi"],
      ["A", "-1,00 RON"],
      ["B", "-2,00 RON"],
      ["C", "-3,00 RON"],
      ["D", "-4,00 RON"],
      ["E", "-4,00 RON"],
      ["Shop", "-5,00 ZZZ"],
      ["Shop two", "-5,00 ZZZ"],
      ["Mega", "-3,00 RON", "-4,00 RON"],
    ]));
    Map<String, Object?> json = jsonDecode(jsonEncode(recorder("a").toJson(s.outcome))) as Map<String, Object?>;
    List<ScanRejectionGroup> groups = scanRejectionGroups(json);
    expect(groups.first.reason, ScanRejectReason.unknownCurrency);
    expect(groups.first.count, 2);
    expect(groups.first.examples.first, "Shop | -5,00 ZZZ");
    expect(groups.last.reason, ScanRejectReason.twoAmounts);
  });

  test("the bridge's snapshot JSON round-trips through the model", () {
    ScanSnapshot s = listScreen(3, rows(2));
    ScanSnapshot back = ScanSnapshot.fromJson(jsonDecode(jsonEncode(s.toJson())) as Map);
    expect(back.toJson(), s.toJson());
    expect(scanRowTexts(findScanList(back.root)!.children[1]), ["Shop 0", "-10,00 RON"]);
  });
}

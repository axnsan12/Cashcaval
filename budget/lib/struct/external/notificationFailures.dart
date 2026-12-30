import 'dart:convert';
import 'dart:io';

import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The app-private file `externalNotificationFailures.json`. It holds the text of the user's notifications, so Android's
// backup rules (backup_rules.xml, data_extraction_rules.xml) leave it out. Tests keep the text in memory.
class NotificationFailuresFile {
  const NotificationFailuresFile();

  static const String fileName = "externalNotificationFailures.json";

  Future<File> _file() async => File("${(await getApplicationSupportDirectory()).path}/$fileName");

  Future<String?> read() async {
    File file = await _file();
    return await file.exists() ? file.readAsString() : null;
  }

  Future<void> write(String json) async {
    File file = await _file();
    await file.parent.create(recursive: true);
    // Takes the place of the old file in one step, because Android can end the app in the middle of a write.
    File next = File("${file.path}.new");
    await next.writeAsString(json, flush: true);
    await next.rename(file.path);
  }

  Future<void> delete() async {
    File file = await _file();
    if (await file.exists()) await file.delete();
  }
}

typedef _Failures = Map<String, List<CapturedNotification>>;

// Payments that made no row, on this device only (EA-35): those that no template could read, by the source of each
// account that a template of their app links, and those that no account takes, by the template that read them. They are
// kept for 30 days, at most 50 per source or template. The web app has no notification sources, so it keeps none.
class NotificationFailures {
  NotificationFailures({this.file = const NotificationFailuresFile(), DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  final NotificationFailuresFile file;
  final DateTime Function() _clock;
  static const Duration keepFor = Duration(days: 30);
  static const int maxPerSource = 50;

  // The key in SharedPreferences where versions up to 7.2.0 keep the same JSON. Android backs the preferences up.
  static const String oldPreference = "externalNotificationFailures";

  // Runs reads and writes one after another, so that none overwrites another.
  Future<void> _queue = Future.value();

  Future<T> _locked<T>(Future<T> Function() work) {
    Future<T> result = _queue.then((_) => work());
    _queue = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  _Failures _decode(String? json) {
    try {
      Object? decoded = jsonDecode(json ?? "{}");
      if (decoded is! Map) return {};
      DateTime cutoff = _clock().subtract(keepFor);
      return {
        for (MapEntry<dynamic, dynamic> e in decoded.entries)
          e.key.toString(): [
            for (Object? m in (e.value as List? ?? const []))
              if (m is Map) CapturedNotification.fromMap(m),
          ].where((n) => n.postTime.isAfter(cutoff)).toList(),
      };
    } catch (_) {
      return {};
    }
  }

  Future<_Failures> _read() async {
    if (kIsWeb) return {};
    try {
      return _decode(await file.read());
    } catch (e) {
      print("Error reading the notifications that failed: " + errorForLog(e));
      return {};
    }
  }

  Future<void> _write(_Failures all) => file.write(jsonEncode({
        for (MapEntry<String, List<CapturedNotification>> e in all.entries)
          if (e.value.isNotEmpty) e.key: [for (CapturedNotification n in e.value.take(maxPerSource)) n.toMap()],
      }));

  // Runs a change of the file. A full disk loses the change, never the drain that made it.
  Future<void> _change(Future<void> Function() work) => _locked(() async {
        if (kIsWeb) return;
        try {
          await work();
        } catch (e) {
          print("Error storing the notifications that failed: " + errorForLog(e));
        }
      });

  Future<List<CapturedNotification>> of(String pk) => _locked(() async => (await _read())[pk] ?? const []);

  // Every stored notification, each once.
  Future<List<CapturedNotification>> all() => _locked(() async {
        Set<String> seen = {};
        return [
          for (List<CapturedNotification> list in (await _read()).values)
            for (CapturedNotification n in list) if (seen.add(n.id)) n,
        ];
      });

  Future<void> add(String pk, CapturedNotification n) => _change(() async {
        _Failures all = await _read();
        List<CapturedNotification> list = all.putIfAbsent(pk, () => []);
        if (list.any((m) => m.id == n.id)) return;
        list.insert(0, n);
        await _write(all);
      });

  // Drops the notifications that `keep` returns false for.
  Future<void> keepWhere(bool Function(CapturedNotification) keep) => _change(() async => _write({
        for (MapEntry<String, List<CapturedNotification>> e in (await _read()).entries)
          e.key: e.value.where(keep).toList(),
      }));

  Future<void> deleteAll() => _change(file.delete);

  // Moves what the preferences hold into the file, at the start of the app. The preferences keep it until the file is
  // written. They hold it again after Android has restored a backup of an older version.
  Future<void> moveOutOfPreferences(SharedPreferences prefs) => _change(() async {
        String? old = prefs.getString(oldPreference);
        if (old == null) return;
        _Failures all = await _read();
        _decode(old).forEach((sourcePk, notifications) {
          List<CapturedNotification> list = all.putIfAbsent(sourcePk, () => []);
          Set<String> known = {for (CapturedNotification n in list) n.id};
          list.addAll(notifications.where((n) => !known.contains(n.id)));
        });
        await _write(all);
        await prefs.remove(oldPreference);
      });
}

// The notifications that the app couldn't read. Tests replace it with one that keeps them in memory.
NotificationFailures notificationFailures = NotificationFailures();

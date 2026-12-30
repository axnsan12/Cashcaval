import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/external/notificationSource.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

// Diagnostics of the notification source, for tracing duplicate or missing rows. The drain logs
// what it did with each notification here; the Android listener keeps its own log of every post
// and removal of the allowed apps. Both logs stay in the app's private files on the phone. The
// source page shares a report that joins them with the stored rows and their links.

// Receives the drain's events. `record` never throws.
abstract class NotificationDiagnostics {
  Future<void> record(Map<String, Object?> event);
}

// Appends events as JSON lines to `diagnostics/drain.jsonl` in the app's support directory. The
// file moves to `drain.1.jsonl` once it passes `maxBytes`, so the log holds between one and two
// files' worth of the latest events.
class FileNotificationDiagnostics implements NotificationDiagnostics {
  FileNotificationDiagnostics({this.maxBytes = 1 << 20});

  final int maxBytes;
  static const String _file = "drain.jsonl";
  static const String _oldFile = "drain.1.jsonl";

  static Future<Directory> _dir() async =>
      Directory("${(await getApplicationSupportDirectory()).path}/diagnostics");

  @override
  Future<void> record(Map<String, Object?> event) async {
    if (kIsWeb) return;
    try {
      Directory dir = await _dir();
      await dir.create(recursive: true);
      File file = File("${dir.path}/$_file");
      if (await file.exists() && await file.length() > maxBytes) {
        File old = File("${dir.path}/$_oldFile");
        if (await old.exists()) await old.delete();
        await file.rename(old.path);
      }
      String line = jsonEncode({"at": DateTime.now().millisecondsSinceEpoch, ...event});
      await file.writeAsString("$line\n", mode: FileMode.append, flush: true);
    } catch (e) {
      // A full disk loses the event, never the drain.
      debugPrint("Notification diagnostics: ${errorForLog(e)}");
    }
  }

  // Returns the logged events as JSON lines, oldest first.
  static Future<String> read() async {
    if (kIsWeb) return "";
    Directory dir = await _dir();
    StringBuffer out = StringBuffer();
    for (String name in [_oldFile, _file]) {
      File f = File("${dir.path}/$name");
      if (await f.exists()) out.write(await f.readAsString());
    }
    return out.toString();
  }

  static Future<void> clear() async {
    if (kIsWeb) return;
    Directory dir = await _dir();
    for (String name in [_oldFile, _file]) {
      File f = File("${dir.path}/$name");
      if (await f.exists()) await f.delete();
    }
  }
}

// The listener's log, as JSON lines, from the Android side. Empty where there is none.
Future<String> readListenerLog() async {
  if (kIsWeb) return "";
  try {
    return await const MethodChannel(
          "me.cvjd.cashcaval/notifications",
        ).invokeMethod<String>("diagnostics") ??
        "";
  } on MissingPluginException {
    return "";
  } on PlatformException {
    return "";
  }
}

Future<void> clearNotificationDiagnostics() async {
  await FileNotificationDiagnostics.clear();
  if (kIsWeb) return;
  try {
    await const MethodChannel("me.cvjd.cashcaval/notifications").invokeMethod("clearDiagnostics");
  } on MissingPluginException {
    // No listener on this platform.
  }
}

// Returns the parse of one template as the drain log shows it.
Map<String, Object?> parseDiagnostics(String templatePk, NotificationParse parse) => {
  "template": templatePk,
  "transaction": parse.isTransaction,
  "ok": parse.ok,
  if (parse.problem != null) "problem": parse.problem!.name,
  if (parse.amount != null) "amount": parse.signedAmount,
  if (parse.currency != null) "currency": parse.currency,
  if (parse.merchant != null) "merchant": parse.merchant,
  if (parse.number != null) "number": parse.number,
};

// Returns each line of a JSON-lines log as a map. A line that doesn't parse becomes
// {"unreadable": line}.
List<Object?> _lines(String log) => [
  for (String line in const LineSplitter().convert(log))
    if (line.trim().isNotEmpty)
      () {
        try {
          return jsonDecode(line);
        } catch (_) {
          return {"unreadable": line};
        }
      }(),
];

// Builds the report that the source page shares: the device's notification sources and their
// templates, both logs, the sources' rows of the last `days` days, their external transactions,
// the engine's matches and the user's decisions, and the linked Cashcaval transactions.
Future<Map<String, Object?>> notificationDiagnosticsReport(
  FinanceDatabase db, {
  required String deviceId,
  required String listenerLog,
  required String drainLog,
  int days = 60,
  DateTime? now,
}) async {
  DateTime at = now ?? DateTime.now();
  List<ExternalSource> sources = await db.externalAccountsDao.sourcesOfKind(
    ExternalSourceKind.notification,
  );
  Set<String> templatePks = {
    for (ExternalSource s in sources)
      if (NotificationSourceConfig.of(db.externalAccountsDao.configOf(s)).templatePk != null)
        NotificationSourceConfig.of(db.externalAccountsDao.configOf(s)).templatePk!,
  };
  List<Map<String, Object?>> templates = [];
  for (String pk in templatePks) {
    ExternalParseTemplate? t = await db.externalAccountsDao.getTemplate(pk);
    if (t == null) continue;
    Object? definition;
    try {
      definition = jsonDecode(t.definition);
    } catch (_) {
      definition = t.definition;
    }
    templates.add({"pk": pk, "name": t.name, "definition": definition});
  }

  List<String> sourcePks = [for (ExternalSource s in sources) s.externalSourcePk];
  DateTime since = at.subtract(Duration(days: days));
  List<ExternalSourceRow> rows = sourcePks.isEmpty
      ? const []
      : await (db.select(db.externalSourceRows)
              ..where((r) => r.externalSourceFk.isIn(sourcePks) & r.firstSeen.isBiggerOrEqualValue(since))
              ..orderBy([(r) => OrderingTerm.asc(r.firstSeen)]))
            .get();
  Set<String> externalPks = {
    for (ExternalSourceRow r in rows)
      if (r.externalTransactionFk != null) r.externalTransactionFk!,
  };
  List<ExternalTransaction> externals = externalPks.isEmpty
      ? const []
      : await (db.select(
          db.externalTransactions,
        )..where((x) => x.externalTransactionPk.isIn(externalPks))).get();
  List<ExternalMatch> matches = externalPks.isEmpty
      ? const []
      : await (db.select(
          db.externalMatches,
        )..where((m) => m.externalTransactionFk.isIn(externalPks))).get();
  List<ExternalMatchDecision> decisions = externalPks.isEmpty
      ? const []
      : await (db.select(
          db.externalMatchDecisions,
        )..where((d) => d.externalTransactionFk.isIn(externalPks))).get();
  Set<String> transactionPks = {
    for (CashcavalEntryRef? ref in [
      for (ExternalMatch m in matches) m.entryRef,
      for (ExternalMatchDecision d in decisions) d.entryRef,
    ])
      if (ref?.transactionPk != null) ref!.transactionPk!,
  };
  List<Transaction> transactions = transactionPks.isEmpty
      ? const []
      : await (db.select(
          db.transactions,
        )..where((t) => t.transactionPk.isIn(transactionPks))).get();

  return {
    "generated": at.toIso8601String(),
    "device": deviceId,
    "sources": [
      for (ExternalSource s in sources)
        {
          "pk": s.externalSourcePk,
          "account": s.externalAccountFk,
          "label": s.label,
          "paused": s.paused,
          "device": s.deviceId,
          "config": db.externalAccountsDao.configOf(s),
        },
    ],
    "templates": templates,
    "listener": _lines(listenerLog),
    "drain": _lines(drainLog),
    "rows": [
      for (ExternalSourceRow r in rows)
        {
          "pk": r.externalSourceRowPk,
          "source": r.externalSourceFk,
          "import": r.externalImportFk,
          "sourceRef": r.sourceRef,
          "status": r.status.name,
          "eventDate": r.eventDate.toIso8601String(),
          "amount": r.amount,
          "counterparty": r.counterparty,
          "note": r.note,
          "parserVersion": r.parserVersion,
          "external": r.externalTransactionFk,
          "firstSeen": r.firstSeen.toIso8601String(),
          "rawPayload": r.rawPayload,
        },
    ],
    "externalTransactions": [
      for (ExternalTransaction x in externals)
        {
          "pk": x.externalTransactionPk,
          "account": x.externalAccountFk,
          "status": x.status.name,
          "eventDate": x.eventDate.toIso8601String(),
          "amount": x.amount,
          "counterparty": x.counterparty,
          "displayName": x.displayName,
          "primaryRow": x.primaryRowFk,
          "dateCreated": x.dateCreated.toIso8601String(),
        },
    ],
    "matches": [
      for (ExternalMatch m in matches)
        {
          "external": m.externalTransactionFk,
          "kind": m.kind.name,
          "transaction": m.entryRef?.transactionPk,
          "composite": m.entryRef?.compositePk,
          "reason": m.reason,
        },
    ],
    "decisions": [
      for (ExternalMatchDecision d in decisions)
        {
          "external": d.externalTransactionFk,
          "kind": d.kind.name,
          "transaction": d.entryRef?.transactionPk,
          "composite": d.entryRef?.compositePk,
        },
    ],
    "transactions": [
      for (Transaction t in transactions)
        {
          "pk": t.transactionPk,
          "name": t.name,
          "amount": t.amount,
          "dateCreated": t.dateCreated.toIso8601String(),
          "dateTimeModified": t.dateTimeModified?.toIso8601String(),
          "category": t.categoryFk,
          "wallet": t.walletFk,
        },
    ],
  };
}

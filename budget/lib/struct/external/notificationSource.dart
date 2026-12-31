import 'dart:async';
import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeCategory.dart' show existingCategory;
import 'package:budget/struct/external/cleanSlates.dart' show rowsBeforeSlate;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/newRowAsks.dart';
import 'package:budget/struct/external/notificationBalances.dart';
import 'package:budget/struct/external/notificationDiagnostics.dart';
import 'package:budget/struct/external/notificationFailures.dart';
import 'package:budget/struct/external/notificationLinks.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

// The notification source (docs/features/external-accounts.md §5.4, §8.3, EA7): the notifications of
// bank and wallet apps, such as a bank's card alerts or a wallet app's payments. Cashcaval's own
// listener (CashcavalNotificationListener.kt) keeps the notifications of the apps on its allow-list in a
// queue on the device. `drainNotifications` takes the queue, reads each notification with the
// templates of its app, gives it to the account that a template links it to (notificationLinks.dart),
// imports the rows, and then applies each account's setting for new rows (EA-17). Payments that no
// template can read, and those that no account takes, stay on the device for 30 days (EA-35).
//
// Only the device whose clientID is the source's deviceId listens, and only while the source isn't paused. A payment for
// another account than those goes nowhere on this device.

// An app whose notifications the listener kept during a setup.
class CapturedApp {
  const CapturedApp({
    required this.package,
    required this.label,
    required this.count,
    this.latestText,
    this.latestPostTime,
  });

  factory CapturedApp.fromMap(Map<Object?, Object?> map) => CapturedApp(
    package: (map["package"] ?? "").toString(),
    label: (map["label"] ?? map["package"] ?? "").toString(),
    count: (map["count"] as num?)?.toInt() ?? 0,
    latestText: [
      map["latestTitle"],
      map["latestText"],
    ].where((v) => v != null && v.toString().trim().isNotEmpty).join(": "),
    latestPostTime: map["latestPostTime"] == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch((map["latestPostTime"] as num).toInt()),
  );

  final String package;
  final String label;
  final int count;
  final String? latestText;
  final DateTime? latestPostTime;
}

// Cashcaval's side of the native listener. Tests replace it with a fake.
abstract class NotificationBridge {
  // Whether this platform has the listener at all: Android only.
  bool get available;
  Future<bool> hasAccess();
  Future<void> openAccessSettings();
  Future<bool> isIgnoringBatteryOptimizations();
  Future<void> openBatterySettings();
  Future<void> setAllowList(List<String> packages);
  // Starts a setup: for 24 hours the listener keeps the recent notifications of every app.
  Future<void> startCapture();
  // Ends a setup and clears what it kept of apps outside the allow-list.
  Future<void> stopCapture();
  Future<List<CapturedApp>> capturedApps();
  // The kept notifications of an app, newest first.
  Future<List<CapturedNotification>> samples(String package);
  // The queue, oldest first. The entries stay until `ack` removes them.
  Future<List<CapturedNotification>> pending();
  Future<void> ack(List<String> ids);
  // An event each time the listener has queued something while Cashcaval is open.
  Stream<void> get queued;
}

class PlatformNotificationBridge implements NotificationBridge {
  const PlatformNotificationBridge();

  static const MethodChannel _channel = MethodChannel("me.cvjd.cashcaval/notifications");
  static const EventChannel _events = EventChannel("me.cvjd.cashcaval/notifications/events");

  @override
  bool get available => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<T?> _call<T>(String method, [Object? arguments]) async {
    if (!available) return null;
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    }
  }

  List<Map<Object?, Object?>> _maps(Object? value) => value is List
      ? [
          for (Object? v in value)
            if (v is Map) v,
        ]
      : const [];

  @override
  Future<bool> hasAccess() async => await _call<bool>("hasAccess") ?? false;
  @override
  Future<void> openAccessSettings() => _call<void>("openAccessSettings");
  @override
  Future<bool> isIgnoringBatteryOptimizations() async =>
      await _call<bool>("isIgnoringBatteryOptimizations") ?? true;
  @override
  Future<void> openBatterySettings() => _call<void>("openBatterySettings");
  @override
  Future<void> setAllowList(List<String> packages) => _call<void>("setAllowList", packages);
  @override
  Future<void> startCapture() => _call<void>("startCapture");
  @override
  Future<void> stopCapture() => _call<void>("stopCapture");
  @override
  Future<List<CapturedApp>> capturedApps() async => [
    for (Map<Object?, Object?> m in _maps(await _call<Object>("capturedApps")))
      CapturedApp.fromMap(m),
  ];
  @override
  Future<List<CapturedNotification>> samples(String package) async => [
    for (Map<Object?, Object?> m in _maps(await _call<Object>("samples", package)))
      CapturedNotification.fromMap(m),
  ];
  @override
  Future<List<CapturedNotification>> pending() async => [
    for (Map<Object?, Object?> m in _maps(await _call<Object>("pending")))
      CapturedNotification.fromMap(m),
  ];
  @override
  Future<void> ack(List<String> ids) => _call<void>("ack", ids);
  @override
  Stream<void> get queued => available ? _events.receiveBroadcastStream() : const Stream.empty();
}

NotificationBridge notificationBridge = const PlatformNotificationBridge();

class NotificationDrainResult {
  const NotificationDrainResult({
    this.read = 0,
    this.newRows = 0,
    this.failures = 0,
    this.unplaced = 0,
    this.ignored = 0,
    this.stopped = false,
  });
  // Notifications that became rows.
  final int read;
  // External transactions that the rows started.
  final int newRows;
  // Payments that couldn't be read.
  final int failures;
  // Payments that a template read and no account takes.
  final int unplaced;
  // Notifications that no template took for a payment, and payments of accounts that this device doesn't listen for.
  final int ignored;
  // Whether the drain stopped early because `shouldStop` said so.
  final bool stopped;
}

// Takes the queue and imports what the templates read. `deviceId` is this device's clientID; only
// its sources listen. `asks` asks the user about new rows; without it, they wait in the review list
// whatever the account's setting. `shouldStop` is checked before each account's import; when it says stop, the rest of the
// queue stays for the next drain. `diagnostics` receives an event per notification, import and new
// row. Returns what happened.
Future<NotificationDrainResult> drainNotifications(
  FinanceDatabase db, {
  required String deviceId,
  required NotificationBridge bridge,
  required NotificationFailures failures,
  NewRowAsks? asks,
  Future<bool> Function()? shouldStop,
  NotificationDiagnostics? diagnostics,
}) async {
  List<CapturedNotification> queue = await bridge.pending();
  if (queue.isEmpty) return const NotificationDrainResult();

  List<OpenTemplate> open = await openTemplates(db, (s) => !s.paused && s.deviceId == deviceId);
  Map<String, NotificationTemplate?> templates = {
    for (OpenTemplate t in open) t.linked.pk: t.linked.template,
  };
  Map<String, ExternalSource> sources = {
    for (OpenTemplate t in open)
      for (OpenLink l in t.links) l.source!.externalSourcePk: l.source!,
  };
  await diagnostics?.record({
    "event": "drain",
    "queued": queue.length,
    "listening": [
      for (OpenTemplate t in open)
        {
          "template": t.linked.pk,
          "package": t.linked.package,
          "links": [
            for (OpenLink l in t.links)
              {
                "source": l.source!.externalSourcePk,
                "currency": l.account.currency,
                "listens": l.listens,
                ...l.link.toJson(),
              },
          ],
        },
    ],
  });

  Map<String, List<ParsedRow>> rowsBySource = {};
  Map<String, List<String>> idsBySource = {};
  List<String> done = [];
  int read = 0, failed = 0, unplaced = 0, ignored = 0;
  for (CapturedNotification n in queue) {
    NotificationReading reading = readNotification(n, [
      for (OpenTemplate t in open)
        if (t.linked.package == n.package) t,
    ]);
    NotificationRoute? route = reading.route;
    bool repeats = false;
    String outcome;
    if (route != null && !route.link.listens) {
      // The user paused the account, or another device reads for it.
      done.add(n.id);
      ignored++;
      outcome = route.link.source!.paused ? "paused" : "elsewhere";
    } else if (route != null) {
      outcome = "rows";
      String sourcePk = route.link.source!.externalSourcePk;
      List<ParsedRow> rows = rowsBySource.putIfAbsent(sourcePk, () => []);
      // A repost in the same batch has the reference of the row it repeats.
      repeats = rows.any((r) => r.sourceId == n.sourceRef);
      if (!repeats) {
        rows.add(
          notificationRow(
            n,
            route.parse,
            accountCurrency: route.link.account.currency,
            parserVersion: "$_parserPrefix${route.template.linked.pk}",
          ),
        );
      }
      idsBySource.putIfAbsent(sourcePk, () => []).add(n.id);
      read++;
    } else {
      // Notifications that make no row are done at once; the others once their rows are written.
      done.add(n.id);
      Set<String> failedFor = {
        for (OpenTemplate t in reading.unreadBy)
          for (OpenLink l in t.links)
            if (l.listens) l.source!.externalSourcePk,
      };
      if (reading.unplaced case OpenTemplate template) {
        await failures.add(template.linked.pk, n);
        unplaced++;
        outcome = "noAccount";
      } else if (failedFor.isNotEmpty) {
        for (String sourcePk in failedFor) {
          await failures.add(sourcePk, n);
        }
        failed++;
        outcome = "failed";
      } else {
        ignored++;
        outcome = "ignored";
      }
    }
    await diagnostics?.record({
      "event": "notification",
      "id": n.id,
      "key": n.key,
      "package": n.package,
      "postTime": n.postTime.millisecondsSinceEpoch,
      "sourceRef": n.sourceRef,
      "title": n.title,
      "text": n.text,
      "parses": [
        for (var (OpenTemplate t, NotificationParse parse) in reading.parses)
          parseDiagnostics(t.linked.pk, parse),
      ],
      if (route != null) "source": route.link.source!.externalSourcePk,
      if (route != null) "routedBy": route.reason.name,
      if (repeats) "repeatInBatch": true,
      "outcome": outcome,
    });
  }
  if (done.isNotEmpty) await bridge.ack(done);

  int newRows = 0;
  ExternalImporter importer = ExternalImporter(db);
  for (MapEntry<String, List<ParsedRow>> entry in rowsBySource.entries) {
    if (shouldStop != null && await shouldStop()) {
      await diagnostics?.record({"event": "stopped", "remainingSources": rowsBySource.length});
      return NotificationDrainResult(
        read: read,
        newRows: newRows,
        failures: failed,
        unplaced: unplaced,
        ignored: ignored,
        stopped: true,
      );
    }
    ExternalSource source = sources[entry.key]!;
    // What came before. The listener gives a notification again only when the app ended before it acknowledged it, and
    // the account's setting may not have been applied then. A notification that its app posts again has another id in its
    // payload.
    Map<String, ExternalSourceRow> before = await _rowsByRef(db, source.externalSourcePk, entry.value);
    Set<String> unfinished = {
      for (ParsedRow r in entry.value)
        if (before[r.sourceId] case ExternalSourceRow row when row.rawPayload == jsonEncode(r.raw))
          row.externalSourceRowPk,
    };
    ExternalImportResult result = await db.transaction(() async {
      ExternalImportResult result = await importer.apply(
        ExternalImportRequest(
          accountPk: source.externalAccountFk,
          sourcePk: source.externalSourcePk,
          rows: entry.value,
          parserId: "notification",
        ),
      );
      await saveNotificationBalances(db, source, [
        for (ParsedRow r in entry.value) if (r.balanceAfter != null) r.eventDate,
      ]);
      return result;
    });
    try {
      await db.externalAccountsDao.recordSourceRun(
        source.externalSourcePk,
        status: ExternalSourceStatus.active,
      );
      await diagnostics?.record({
        "event": "import",
        "source": source.externalSourcePk,
        "import": result.importPk,
        "inserted": result.inserted,
        "updated": result.updated,
        "deleted": result.deleted,
        "newTransactions": result.newTransactions,
        if (unfinished.isNotEmpty) "again": unfinished.toList(),
        "rows": await _storedRows(db, source.externalSourcePk, entry.value),
      });
      if (result.importPk == null && unfinished.isEmpty) continue;
      await runMatchingForAccount(db, source.externalAccountFk);
      newRows += await _actOnNewRows(
        db,
        source,
        result.importPk,
        {for (ExternalSourceRow r in before.values) r.externalSourceRowPk}.difference(unfinished),
        unfinished,
        asks,
        templates,
        diagnostics,
      );
    } finally {
      // Comes last, because Android can end the app at any point. The notifications then come again, and the account's
      // setting is still applied.
      await bridge.ack(idsBySource[entry.key]!);
    }
  }
  return NotificationDrainResult(
    read: read,
    newRows: newRows,
    failures: failed,
    unplaced: unplaced,
    ignored: ignored,
  );
}

// Returns the stored rows with the references of the given ones, by reference.
Future<Map<String, ExternalSourceRow>> _rowsByRef(
  FinanceDatabase db,
  String sourcePk,
  List<ParsedRow> rows,
) async {
  List<String> refs = [for (ParsedRow r in rows) r.sourceId ?? ""];
  List<ExternalSourceRow> stored = await (db.select(
    db.externalSourceRows,
  )..where((r) => r.externalSourceFk.equals(sourcePk) & r.sourceRef.isIn(refs))).get();
  return {for (ExternalSourceRow r in stored) r.sourceRef: r};
}

// Returns, for each row of an import, the stored row that now holds its reference.
Future<List<Map<String, Object?>>> _storedRows(
  FinanceDatabase db,
  String sourcePk,
  List<ParsedRow> rows,
) async {
  Map<String, ExternalSourceRow> byRef = await _rowsByRef(db, sourcePk, rows);
  return [
    for (String ref in [for (ParsedRow r in rows) r.sourceId ?? ""])
      {
        "sourceRef": ref,
        "row": byRef[ref]?.externalSourceRowPk,
        "external": byRef[ref]?.externalTransactionFk,
        "firstSeen": byRef[ref]?.firstSeen.toIso8601String(),
      },
  ];
}

// The parser version of a row starts with this and ends with the key of the template that read it.
const String _parserPrefix = "notification:";

// Returns the key of the notification template that read a row, or null for a row of another kind.
String? _templateOfRow(ExternalSourceRow row) => (row.parserVersion ?? "").startsWith(_parserPrefix)
    ? row.parserVersion!.substring(_parserPrefix.length)
    : null;

// Returns the category for a payment that Cashcaval adds on its own, and its subcategory: the one its
// merchant has, else the template's default. Returns null when neither is known or exists.
Future<(String, String?)?> _knownCategory(
  FinanceDatabase db,
  ExternalDraft draft,
  NotificationTemplate? template,
) async {
  if (draft.categoryPk != null) return (draft.categoryPk!, draft.subCategoryPk);
  return existingCategory(db, template?.defaultCategoryFk, null);
}

// Returns the default categories of the notification templates that reported an external
// transaction, each with its subcategory. "Add directly" files a payment under one when nothing else
// gives it a category.
Future<Set<(String, String?)>> defaultCategoriesOf(
  FinanceDatabase db,
  String externalTransactionPk,
) async {
  Set<String> templatePks = {
    for (ExternalSourceRow row in await (db.select(db.externalSourceRows)
          ..where((r) => r.externalTransactionFk.equals(externalTransactionPk)))
        .get())
      ?_templateOfRow(row),
  };
  Set<(String, String?)> defaults = {};
  for (String pk in templatePks) {
    ExternalParseTemplate? stored = await db.externalAccountsDao.getTemplate(pk);
    if (stored == null) continue;
    NotificationTemplate? template = NotificationTemplate.fromDefinition(notificationDefinitionOf(stored));
    (String, String?)? category = await existingCategory(db, template?.defaultCategoryFk, null);
    if (category != null) defaults.add(category);
  }
  return defaults;
}

// Applies the account's setting to the external transactions that this import's new rows belong to:
// "Add directly" adds a transaction, "Ask me" asks the user, and "Review later" does nothing. "Add
// directly" asks as well about a payment without a known category, and about one that the matching engine
// has a suggestion for, because Cashcaval may have it already. The setting applies once, to the first
// notification of a payment, so a second app that reports it doesn't ask again. Leaves out a payment
// that is linked, that the user decided on or that the clean slate holds, and one in a currency without a known
// rate. `known` are the rows that this import only updated, and `unfinished` those of an earlier one after which the app
// may have ended before it did this.
// Returns how many external transactions the import started.
Future<int> _actOnNewRows(
  FinanceDatabase db,
  ExternalSource source,
  String? importPk,
  Set<String> known,
  Set<String> unfinished,
  NewRowAsks? asks,
  Map<String, NotificationTemplate?> templates,
  NotificationDiagnostics? diagnostics,
) async {
  List<ExternalSourceRow> rows =
      await (db.select(db.externalSourceRows)..where(
            (r) =>
                r.externalImportFk.equals(importPk ?? "") & r.externalSourceRowPk.isNotIn(known) |
                r.externalSourceRowPk.isIn(unfinished),
          ))
          .get();
  Set<String> externals = {
    for (ExternalSourceRow r in rows)
      if (r.externalTransactionFk != null) r.externalTransactionFk!,
  };
  if (externals.isEmpty) return 0;
  ExternalAccount? account = await db.externalAccountsDao.getAccount(source.externalAccountFk);
  if (account == null) return 0;
  // An external transaction is new when it consists of this import's rows alone. Another source may
  // have seen the payment first.
  Set<String> fresh = {};
  Set<String> notified = {};
  Set<String> notificationSources = {
    for (ExternalSource s in await db.externalAccountsDao.getSources(account.externalAccountPk))
      if (s.kind == ExternalSourceKind.notification) s.externalSourcePk,
  };
  for (String pk in externals) {
    List<ExternalSourceRow> earlier = [
      for (ExternalSourceRow r in await (db.select(
        db.externalSourceRows,
      )..where((r) => r.externalTransactionFk.equals(pk))).get())
        if (r.externalImportFk != importPk && !unfinished.contains(r.externalSourceRowPk)) r,
    ];
    if (earlier.isEmpty) fresh.add(pk);
    if (earlier.any((r) => notificationSources.contains(r.externalSourceFk))) notified.add(pk);
  }
  await diagnostics?.record({
    "event": "newRows",
    "source": source.externalSourcePk,
    "import": importPk,
    "touched": externals.toList(),
    "new": fresh.toList(),
    "setting": account.newRowAction.name,
  });
  if (account.newRowAction == ExternalNewRowAction.review || asks == null) return fresh.length;
  AccountLinkState state = await loadLinkState(db, account);
  Set<String> beforeSlate = await rowsBeforeSlate(db, account, linkState: state);
  Map<String, NotificationTemplate?> templateOf = {
    for (ExternalSourceRow r in rows)
      if (r.externalTransactionFk != null) r.externalTransactionFk!: templates[_templateOfRow(r)],
  };
  for (String pk in externals) {
    if (state.links.containsKey(pk)) {
      await diagnostics?.record({"event": "linked", "external": pk});
      continue;
    }
    if (state.decisions.containsKey(pk) || notified.contains(pk) || beforeSlate.contains(pk)) continue;
    ExternalTransaction? x = state.transactions[pk];
    if (x == null) continue;
    ExternalDraft? draft = await draftFromExternal(db, pk);
    if (draft == null) continue;
    bool candidate = state.matches[pk]?.kind.isSuggestion ?? false;
    (String, String?)? category =
        account.newRowAction == ExternalNewRowAction.addAtOnce && !candidate
        ? await _knownCategory(db, draft, templateOf[pk])
        : null;
    if (category == null) {
      await asks.ask(account, x, candidate: candidate);
      await diagnostics?.record({"event": "asked", "external": pk});
      continue;
    }
    String? added = await quickAddExternal(
      db,
      pk,
      categoryPk: category.$1,
      subCategoryPk: category.$2,
    );
    await diagnostics?.record({
      "event": "added",
      "external": pk,
      "transaction": added,
      "category": category.$1,
    });
  }
  return fresh.length;
}

// The device's allow-list: the apps of the templates that link an account whose notification source listens on this device.
Future<List<String>> notificationAllowList(FinanceDatabase db, String deviceId) async => {
  for (OpenTemplate t in await openTemplates(db, (s) => !s.paused && s.deviceId == deviceId))
    if ((t.linked.package ?? "").isNotEmpty && t.links.any((l) => l.listens)) t.linked.package!,
}.toList()..sort();

// A bridge whose queue holds the given notifications until the drain acknowledges them.
class _GivenNotifications implements NotificationBridge {
  _GivenNotifications(List<CapturedNotification> notifications) : left = [...notifications];

  final List<CapturedNotification> left;

  @override
  bool get available => true;
  @override
  Future<List<CapturedNotification>> pending() async => [...left];
  @override
  Future<void> ack(List<String> ids) async => left.removeWhere((n) => ids.contains(n.id));
  @override
  Future<bool> hasAccess() async => true;
  @override
  Future<void> openAccessSettings() async {}
  @override
  Future<bool> isIgnoringBatteryOptimizations() async => true;
  @override
  Future<void> openBatterySettings() async {}
  @override
  Future<void> setAllowList(List<String> packages) async {}
  @override
  Future<void> startCapture() async {}
  @override
  Future<void> stopCapture() async {}
  @override
  Future<List<CapturedApp>> capturedApps() async => const [];
  @override
  Future<List<CapturedNotification>> samples(String package) async => const [];
  @override
  Stream<void> get queued => const Stream.empty();
}

// Reads a message given by hand, such as an app link's messageToParse, with the templates of this
// device's notification sources, and imports what they read. Without a package, it tries the
// sources' apps in turn until one reads it. New rows wait in the review list whatever the account's
// setting, so a message from outside never adds a transaction by itself.
Future<NotificationDrainResult> importManualNotification(
  FinanceDatabase db,
  String message, {
  required String deviceId,
  required NotificationFailures failures,
  String? package,
  String title = "",
  DateTime? postTime,
  NotificationDiagnostics? diagnostics,
}) async {
  DateTime at = postTime ?? DateTime.now();
  List<String> packages = package != null ? [package] : await notificationAllowList(db, deviceId);
  NotificationDrainResult result = const NotificationDrainResult();
  for (String p in packages) {
    CapturedNotification n = CapturedNotification(
      id: "manual@${at.millisecondsSinceEpoch}",
      package: p,
      postTime: at,
      title: title,
      text: message,
    );
    result = await drainNotifications(
      db,
      deviceId: deviceId,
      bridge: _GivenNotifications([n]),
      failures: failures,
      diagnostics: diagnostics,
    );
    if (result.read > 0 || result.failures > 0 || result.unplaced > 0) return result;
  }
  return result;
}

// A notification that this device still holds from before its account got it: a template reads it and links it to the
// account, and the account's source has no row for it.
class EarlierNotification {
  const EarlierNotification(this.notification, this.parse);
  final CapturedNotification notification;
  final NotificationParse parse;
}

// Returns the earlier notifications of a source, newest first: those of its account's apps that the drain would give to it
// and that no account has a row for. They are in the bridge's recent list and samples, and among the payments that couldn't be
// read or placed when they came. Queued notifications are left out, since the next drain takes them.
Future<List<EarlierNotification>> earlierNotifications(
  FinanceDatabase db,
  ExternalSource source, {
  required NotificationBridge bridge,
  required NotificationFailures failures,
}) async {
  List<OpenTemplate> templates = await openTemplates(db, (s) => s.externalSourcePk == source.externalSourcePk);
  Set<String> apps = {
    for (OpenTemplate t in templates)
      if (t.linked.package != null && t.links.any((l) => l.listens)) t.linked.package!,
  };

  Set<String> queued = {for (CapturedNotification n in await bridge.pending()) n.id};
  List<CapturedNotification> stored = apps.isEmpty ? const [] : await failures.all();
  Set<String> refs = {};
  List<EarlierNotification> found = [];
  for (String app in apps) {
    List<OpenTemplate> forApp = [for (OpenTemplate t in templates) if (t.linked.package == app) t];
    for (CapturedNotification n in [
      ...await bridge.samples(app),
      for (CapturedNotification n in stored) if (n.package == app) n,
    ]) {
      if (queued.contains(n.id) || !refs.add(n.sourceRef)) continue;
      NotificationRoute? route = readNotification(n, forApp).route;
      if (route != null && route.link.listens) found.add(EarlierNotification(n, route.parse));
    }
  }
  if (found.isEmpty) return found;
  Set<String> kept = await _refsWithRows(db, refs);
  return [
    for (EarlierNotification e in found)
      if (!kept.contains(e.notification.sourceRef)) e,
  ]..sort((a, b) => b.notification.postTime.compareTo(a.notification.postTime));
}

// Returns the references that a row of any source has.
Future<Set<String>> _refsWithRows(FinanceDatabase db, Iterable<String> refs) async => {
  for (ExternalSourceRow r in await (db.select(db.externalSourceRows)..where((r) => r.sourceRef.isIn(refs))).get())
    r.sourceRef,
};

// The stored payments of a source's account that made no row.
typedef LeftNotifications = ({
  // Those that no template can read.
  List<CapturedNotification> unread,
  // Those that a template of the account reads and no account takes, each with that template.
  List<(CapturedNotification, LinkedTemplate)> unplaced,
});

// Returns what the templates, as they are now, can't read or place of the payments that a source's account missed.
Future<LeftNotifications> leftNotifications(
  FinanceDatabase db,
  ExternalSource source, {
  required NotificationFailures failures,
}) async {
  List<OpenTemplate> templates = await openTemplates(db, (s) => s.externalSourcePk == source.externalSourcePk);
  NotificationReading read(CapturedNotification n) => readNotification(n, [
    for (OpenTemplate t in templates)
      if (t.linked.package == n.package) t,
  ]);
  bool ofAccount(OpenTemplate t) => t.links.any((l) => l.listens);
  return (
    unread: [
      for (CapturedNotification n in await failures.of(source.externalSourcePk))
        if (read(n).unreadBy.any(ofAccount)) n,
    ],
    unplaced: [
      for (CapturedNotification n in await failures.all())
        if (read(n).unplaced case OpenTemplate t when ofAccount(t)) (n, t.linked),
    ],
  );
}

// Drops the stored payments that need no attention any more: those that have a row now, and those that the templates of
// their app no longer take for a payment.
Future<void> settleNotificationFailures(FinanceDatabase db, NotificationFailures failures) async {
  List<CapturedNotification> all = await failures.all();
  if (all.isEmpty) return;
  Set<String> kept = await _refsWithRows(db, {for (CapturedNotification n in all) n.sourceRef});
  List<OpenTemplate> templates = await openTemplates(db, (_) => true);
  await failures.keepWhere((n) {
    List<OpenTemplate> forApp = [for (OpenTemplate t in templates) if (t.linked.package == n.package) t];
    return !kept.contains(n.sourceRef) && (forApp.isEmpty || readNotification(n, forApp).isPayment);
  });
}

// Imports earlier notifications the way the drain imports new ones, but posts nothing: their rows
// wait under Unmatched unless they match a transaction. Returns the external transaction that
// each notification's row joined in `source`, by notification id.
Future<Map<String, String>> importEarlierNotifications(
  FinanceDatabase db,
  ExternalSource source,
  List<CapturedNotification> notifications, {
  required String deviceId,
  required NotificationFailures failures,
  NotificationDiagnostics? diagnostics,
}) async {
  if (notifications.isEmpty) return const {};
  await diagnostics?.record({
    "event": "importEarlier",
    "source": source.externalSourcePk,
    "ids": [for (CapturedNotification n in notifications) n.id],
  });
  await drainNotifications(
    db,
    deviceId: deviceId,
    bridge: _GivenNotifications(notifications),
    failures: failures,
    diagnostics: diagnostics,
  );
  await settleNotificationFailures(db, failures);
  List<String> refs = [for (CapturedNotification n in notifications) n.sourceRef];
  Map<String, String?> byRef = {
    for (ExternalSourceRow r in await (db.select(db.externalSourceRows)..where(
          (r) => r.externalSourceFk.equals(source.externalSourcePk) & r.sourceRef.isIn(refs),
        ))
        .get())
      r.sourceRef: r.externalTransactionFk,
  };
  return {
    for (CapturedNotification n in notifications)
      if (byRef[n.sourceRef] != null) n.id: byRef[n.sourceRef]!,
  };
}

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
import 'package:budget/struct/external/notificationDiagnostics.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The notification source (docs/features/external-accounts.md §5.4, §8.3, EA7): the notifications of
// bank and wallet apps, such as a bank's card alerts or a wallet app's payments. Cashcaval's own
// listener (CashcavalNotificationListener.kt) keeps the notifications of the apps on its allow-list in a
// queue on the device. `drainNotifications` takes the queue, reads each notification with the
// templates of the sources listening to its app, routes it by card number, imports the rows, and
// then applies each account's setting for new rows (EA-17). Notifications that pass a template's
// filter but can't be read stay on the device as parse failures for 30 days (EA-35).
//
// A notification source's config: {"package": "<app>", "templatePk": "<template>", "number":
// "4821"}. The number is optional; without it, the source takes every notification of its template.
// Only the device whose clientID is the source's deviceId listens.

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
  // Each notification the listener queues while Cashcaval is open.
  Stream<CapturedNotification> get queued;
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
  Stream<CapturedNotification> get queued => available
      ? _events
            .receiveBroadcastStream()
            .where((e) => e is Map)
            .map((e) => CapturedNotification.fromMap(e as Map<Object?, Object?>))
      : const Stream.empty();
}

NotificationBridge notificationBridge = const PlatformNotificationBridge();

// A notification source's settings.
class NotificationSourceConfig {
  const NotificationSourceConfig({required this.package, this.templatePk, this.number});

  factory NotificationSourceConfig.of(Map<String, dynamic> config) => NotificationSourceConfig(
    package: (config["package"] ?? "").toString(),
    templatePk: config["templatePk"]?.toString(),
    number: (config["number"]?.toString().trim().isEmpty ?? true)
        ? null
        : config["number"].toString().trim(),
  );

  final String package;
  final String? templatePk;
  // The card or account number this source takes, as the notification prints it (usually the last
  // four digits). Null: every notification of the template.
  final String? number;

  Map<String, Object?> toJson() => {
    "package": package,
    if (templatePk != null) "templatePk": templatePk,
    if (number != null) "number": number,
  };
}

// Returns whether a printed number names the same card as a source's number: one ends with the
// other, so "4821" matches "••4821" and "5704821".
bool notificationNumbersMatch(String printed, String configured) {
  String a = printed.replaceAll(RegExp(r'\D'), "");
  String b = configured.replaceAll(RegExp(r'\D'), "");
  if (a.isEmpty || b.isEmpty) return false;
  return a.endsWith(b) || b.endsWith(a);
}

// Picks the sources that take a notification of one template: those whose number matches the
// printed number; else those without a number; else, when only one source uses the template, that
// one.
List<ExternalSource> routeNotification(
  String? printedNumber,
  List<(ExternalSource, NotificationSourceConfig)> sources,
) {
  if (printedNumber != null) {
    List<ExternalSource> byNumber = [
      for (var (s, c) in sources)
        if (c.number != null && notificationNumbersMatch(printedNumber, c.number!)) s,
    ];
    if (byNumber.isNotEmpty) return byNumber;
  }
  List<ExternalSource> open = [
    for (var (s, c) in sources)
      if (c.number == null) s,
  ];
  if (open.isNotEmpty) return open;
  return sources.length == 1 && printedNumber == null ? [sources.single.$1] : const [];
}

// Notifications that passed a template's filter but couldn't be read, per source, on this device
// only (EA-35). They are kept for 30 days, at most 50 per source.
class NotificationFailures {
  NotificationFailures(this.prefs);

  final SharedPreferences prefs;
  static const String _key = "externalNotificationFailures";
  static const Duration keepFor = Duration(days: 30);
  static const int maxPerSource = 50;

  Map<String, List<CapturedNotification>> _read() {
    try {
      Object? decoded = jsonDecode(prefs.getString(_key) ?? "{}");
      if (decoded is! Map) return {};
      DateTime cutoff = DateTime.now().subtract(keepFor);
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

  Future<void> _write(Map<String, List<CapturedNotification>> all) => prefs.setString(
    _key,
    jsonEncode({
      for (MapEntry<String, List<CapturedNotification>> e in all.entries)
        if (e.value.isNotEmpty) e.key: [for (CapturedNotification n in e.value) n.toMap()],
    }),
  );

  List<CapturedNotification> of(String sourcePk) => _read()[sourcePk] ?? const [];

  Future<void> add(String sourcePk, CapturedNotification n) async {
    Map<String, List<CapturedNotification>> all = _read();
    List<CapturedNotification> list = all.putIfAbsent(sourcePk, () => []);
    if (list.any((m) => m.id == n.id)) return;
    list.insert(0, n);
    if (list.length > maxPerSource) list.removeRange(maxPerSource, list.length);
    await _write(all);
  }

  Future<void> clear(String sourcePk) async {
    Map<String, List<CapturedNotification>> all = _read()..remove(sourcePk);
    await _write(all);
  }
}

class NotificationDrainResult {
  const NotificationDrainResult({
    this.read = 0,
    this.newRows = 0,
    this.failures = 0,
    this.ignored = 0,
    this.stopped = false,
  });
  // Notifications that became rows.
  final int read;
  // External transactions that the rows started.
  final int newRows;
  // Notifications that passed a filter but couldn't be read.
  final int failures;
  // Notifications that no listening source's filter took.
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

  List<(ExternalSource, NotificationSourceConfig)> listening = [
    for (ExternalSource s in await db.externalAccountsDao.sourcesOfKind(
      ExternalSourceKind.notification,
    ))
      if (!s.paused && s.deviceId == deviceId)
        (s, NotificationSourceConfig.of(db.externalAccountsDao.configOf(s))),
  ];
  Map<String, NotificationTemplate?> templates = {};
  for (var (_, c) in listening) {
    if (c.templatePk == null || templates.containsKey(c.templatePk)) continue;
    ExternalParseTemplate? t = await db.externalAccountsDao.getTemplate(c.templatePk!);
    templates[c.templatePk!] = t == null ? null : _templateOf(t);
  }
  await diagnostics?.record({
    "event": "drain",
    "queued": queue.length,
    "listening": [
      for (var (s, c) in listening)
        {
          "source": s.externalSourcePk,
          "package": c.package,
          "template": c.templatePk,
          if (c.number != null) "number": c.number,
        },
    ],
  });

  Map<String, List<ParsedRow>> rowsBySource = {};
  Map<String, List<String>> idsBySource = {};
  List<String> done = [];
  int read = 0, failed = 0, ignored = 0;
  for (CapturedNotification n in queue) {
    List<(ExternalSource, NotificationSourceConfig)> forApp = [
      for (var entry in listening)
        if (entry.$2.package == n.package) entry,
    ];
    bool taken = false;
    List<Map<String, Object?>> parses = [];
    List<String> repeats = [];
    Set<String> byTemplate = {
      for (var (_, c) in forApp)
        if (c.templatePk != null) c.templatePk!,
    };
    for (String templatePk in byTemplate) {
      NotificationTemplate? template = templates[templatePk];
      if (template == null) continue;
      List<(ExternalSource, NotificationSourceConfig)> users = [
        for (var entry in forApp)
          if (entry.$2.templatePk == templatePk) entry,
      ];
      NotificationParse parse = template.parse(n);
      Map<String, Object?> parsed = parseDiagnostics(templatePk, parse);
      parses.add(parsed);
      if (!parse.isTransaction) continue;
      taken = true;
      if (!parse.ok) {
        for (var (s, _) in users) {
          await failures.add(s.externalSourcePk, n);
        }
        failed++;
        continue;
      }
      List<ExternalSource> targets = routeNotification(parse.number, users);
      parsed["sources"] = [for (ExternalSource s in targets) s.externalSourcePk];
      for (ExternalSource s in targets) {
        ExternalAccount? account = await db.externalAccountsDao.getAccount(s.externalAccountFk);
        if (account == null) continue;
        List<ParsedRow> rows = rowsBySource.putIfAbsent(s.externalSourcePk, () => []);
        // A repost in the same batch has the reference of the row it repeats.
        if (rows.any((r) => r.sourceId == n.sourceRef)) {
          repeats.add(s.externalSourcePk);
        } else {
          rows.add(
            notificationRow(
              n,
              parse,
              accountCurrency: account.currency,
              parserVersion: "notification:$templatePk",
            ),
          );
        }
        idsBySource.putIfAbsent(s.externalSourcePk, () => []).add(n.id);
      }
      if (targets.isNotEmpty) read++;
    }
    if (!taken) ignored++;
    // Notifications that make no rows are done at once; the others once their rows are written.
    bool makesRows = idsBySource.values.any((ids) => ids.contains(n.id));
    if (!makesRows) done.add(n.id);
    await diagnostics?.record({
      "event": "notification",
      "id": n.id,
      "key": n.key,
      "package": n.package,
      "postTime": n.postTime.millisecondsSinceEpoch,
      "sourceRef": n.sourceRef,
      "title": n.title,
      "text": n.text,
      "parses": parses,
      if (repeats.isNotEmpty) "repeatInBatch": repeats,
      "outcome": makesRows
          ? "rows"
          : !taken
          ? "ignored"
          : parses.any((p) => p["ok"] == false && p["transaction"] == true)
          ? "failed"
          : "noSource",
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
        ignored: ignored,
        stopped: true,
      );
    }
    ExternalSource source = listening.firstWhere((e) => e.$1.externalSourcePk == entry.key).$1;
    DateTime started = DateTime.now().subtract(const Duration(seconds: 1));
    ExternalImportResult result = await importer.apply(
      ExternalImportRequest(
        accountPk: source.externalAccountFk,
        sourcePk: source.externalSourcePk,
        rows: entry.value,
        parserId: "notification",
      ),
    );
    await db.externalAccountsDao.recordSourceRun(
      source.externalSourcePk,
      status: ExternalSourceStatus.active,
    );
    await bridge.ack(idsBySource[entry.key]!);
    if (diagnostics != null) {
      await diagnostics.record({
        "event": "import",
        "source": source.externalSourcePk,
        "import": result.importPk,
        "inserted": result.inserted,
        "updated": result.updated,
        "deleted": result.deleted,
        "newTransactions": result.newTransactions,
        "rows": await _storedRows(db, source.externalSourcePk, entry.value),
      });
    }
    if (result.importPk == null) continue;
    await runMatchingForAccount(db, source.externalAccountFk);
    newRows += await _actOnNewRows(
      db,
      source,
      result.importPk!,
      started,
      asks,
      templates,
      diagnostics,
    );
  }
  return NotificationDrainResult(read: read, newRows: newRows, failures: failed, ignored: ignored);
}

// Returns, for each row of an import, the stored row that now holds its reference.
Future<List<Map<String, Object?>>> _storedRows(
  FinanceDatabase db,
  String sourcePk,
  List<ParsedRow> rows,
) async {
  List<String> refs = [for (ParsedRow r in rows) r.sourceId ?? ""];
  List<ExternalSourceRow> stored = await (db.select(
    db.externalSourceRows,
  )..where((r) => r.externalSourceFk.equals(sourcePk) & r.sourceRef.isIn(refs))).get();
  Map<String, ExternalSourceRow> byRef = {for (ExternalSourceRow r in stored) r.sourceRef: r};
  return [
    for (String ref in refs)
      {
        "sourceRef": ref,
        "row": byRef[ref]?.externalSourceRowPk,
        "external": byRef[ref]?.externalTransactionFk,
        "firstSeen": byRef[ref]?.firstSeen.toIso8601String(),
      },
  ];
}

NotificationTemplate? _templateOf(ExternalParseTemplate t) {
  try {
    Object? definition = jsonDecode(t.definition);
    return definition is Map<String, Object?>
        ? NotificationTemplate.fromDefinition(definition)
        : null;
  } catch (_) {
    return null;
  }
}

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
  Set<String> sourcePks = {
    for (ExternalSourceRow row in await (db.select(db.externalSourceRows)
          ..where((r) => r.externalTransactionFk.equals(externalTransactionPk)))
        .get())
      row.externalSourceFk,
  };
  Set<(String, String?)> defaults = {};
  for (ExternalSource source in await db.externalAccountsDao.sourcesOfKind(
    ExternalSourceKind.notification,
  )) {
    if (!sourcePks.contains(source.externalSourcePk)) continue;
    String? templatePk =
        NotificationSourceConfig.of(db.externalAccountsDao.configOf(source)).templatePk;
    if (templatePk == null) continue;
    ExternalParseTemplate? stored = await db.externalAccountsDao.getTemplate(templatePk);
    NotificationTemplate? template = stored == null ? null : _templateOf(stored);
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
// that is linked, that the user decided on or that the clean slate holds, and one without an amount in the
// account's currency.
// Returns how many external transactions the import started.
Future<int> _actOnNewRows(
  FinanceDatabase db,
  ExternalSource source,
  String importPk,
  DateTime started,
  NewRowAsks? asks,
  Map<String, NotificationTemplate?> templates,
  NotificationDiagnostics? diagnostics,
) async {
  List<ExternalSourceRow> rows =
      await (db.select(db.externalSourceRows)..where(
            (r) => r.externalImportFk.equals(importPk) & r.firstSeen.isBiggerOrEqualValue(started),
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
        if (r.externalImportFk != importPk) r,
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
  NotificationTemplate? template =
      templates[NotificationSourceConfig.of(db.externalAccountsDao.configOf(source)).templatePk];
  for (String pk in externals) {
    if (state.links.containsKey(pk)) {
      await diagnostics?.record({"event": "linked", "external": pk});
      continue;
    }
    if (state.decisions.containsKey(pk) || notified.contains(pk) || beforeSlate.contains(pk)) continue;
    ExternalTransaction? x = state.transactions[pk];
    if (x == null || x.amount == null) continue;
    ExternalDraft? draft = await draftFromExternal(db, pk);
    if (draft == null) continue;
    bool candidate = state.matches[pk]?.kind.isSuggestion ?? false;
    (String, String?)? category =
        account.newRowAction == ExternalNewRowAction.addAtOnce && !candidate
        ? await _knownCategory(db, draft, template)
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

// The device's allow-list: the apps of the notification sources that listen on this device.
Future<List<String>> notificationAllowList(FinanceDatabase db, String deviceId) async => {
  for (ExternalSource s in await db.externalAccountsDao.sourcesOfKind(
    ExternalSourceKind.notification,
  ))
    if (!s.paused && s.deviceId == deviceId)
      NotificationSourceConfig.of(db.externalAccountsDao.configOf(s)).package,
}.where((p) => p.isNotEmpty).toList()..sort();

// A bridge that holds one notification, for messages given by hand.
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
  Stream<CapturedNotification> get queued => const Stream.empty();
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
    if (result.read > 0 || result.failures > 0) return result;
  }
  return result;
}

// A notification that the bridge still holds from before its source read it: the source's
// template reads it and routes it to the source, and the source has no row for it.
class EarlierNotification {
  const EarlierNotification(this.notification, this.parse);
  final CapturedNotification notification;
  final NotificationParse parse;
}

// Returns the earlier notifications of a source, newest first: those of the source's app in the
// bridge's recent list and samples that its template reads into it and that it has no row for.
// Queued notifications are left out, since the next drain takes them.
Future<List<EarlierNotification>> earlierNotifications(
  FinanceDatabase db,
  ExternalSource source, {
  required NotificationBridge bridge,
}) async {
  NotificationSourceConfig config = NotificationSourceConfig.of(
    db.externalAccountsDao.configOf(source),
  );
  if (config.templatePk == null) return const [];
  ExternalParseTemplate? stored = await db.externalAccountsDao.getTemplate(config.templatePk!);
  NotificationTemplate? template = stored == null ? null : _templateOf(stored);
  if (template == null) return const [];
  List<(ExternalSource, NotificationSourceConfig)> users = [
    for (ExternalSource s in await db.externalAccountsDao.sourcesOfKind(
      ExternalSourceKind.notification,
    ))
      if (s.externalSourcePk == source.externalSourcePk || (!s.paused && s.deviceId == source.deviceId))
        (s, NotificationSourceConfig.of(db.externalAccountsDao.configOf(s))),
  ]..retainWhere((e) => e.$2.package == config.package && e.$2.templatePk == config.templatePk);

  Set<String> queued = {for (CapturedNotification n in await bridge.pending()) n.id};
  Set<String> refs = {};
  List<EarlierNotification> found = [];
  for (CapturedNotification n in await bridge.samples(config.package)) {
    if (queued.contains(n.id) || !refs.add(n.sourceRef)) continue;
    NotificationParse parse = template.parse(n);
    if (!parse.ok) continue;
    List<ExternalSource> targets = routeNotification(parse.number, users);
    if (!targets.any((t) => t.externalSourcePk == source.externalSourcePk)) continue;
    found.add(EarlierNotification(n, parse));
  }
  if (found.isEmpty) return found;
  Set<String> kept = {
    for (ExternalSourceRow r in await (db.select(db.externalSourceRows)..where(
          (r) => r.externalSourceFk.equals(source.externalSourcePk) & r.sourceRef.isIn(refs),
        ))
        .get())
      r.sourceRef,
  };
  return [
    for (EarlierNotification e in found)
      if (!kept.contains(e.notification.sourceRef)) e,
  ]..sort((a, b) => b.notification.postTime.compareTo(a.notification.postTime));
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

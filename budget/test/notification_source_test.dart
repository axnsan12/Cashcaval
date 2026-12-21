import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/notificationDiagnostics.dart';
import 'package:budget/struct/external/notificationSource.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_notification_bridge.dart';
import 'helpers/matching_fixture.dart';

// The bank notification source (EA7): the queue drains into rows that merge with the bank's later
// booking, a repost makes no second row, card numbers route rows to their accounts, parse failures
// stay as samples, and each account's setting for new rows decides what Cashcaval posts. Every
// notification is invented.

class RecordingNotifier implements NewRowNotifier {
  List<String> asked = [];
  List<(String, String)> addedRows = [];

  @override
  Future<void> ask(ExternalAccount account, ExternalTransaction row) async =>
      asked.add(row.counterparty ?? "");
  @override
  Future<void> added(ExternalAccount account, ExternalTransaction row, String transactionPk) async =>
      addedRows.add((row.counterparty ?? "", transactionPk));
}

class MemoryDiagnostics implements NotificationDiagnostics {
  List<Map<String, Object?>> events = [];

  @override
  Future<void> record(Map<String, Object?> event) async => events.add(event);

  List<Map<String, Object?>> of(String kind) => [
        for (Map<String, Object?> e in events)
          if (e["event"] == kind) e,
      ];
}

void main() {
  const String device = "phone-1";
  const String app = "com.northbank.app";
  const String sample = "Card ••4821: 23.40 RON paid at ZIPRIDE*TRIP";

  late MatchingFixture f;
  late FakeBridge bridge;
  late RecordingNotifier notifier;
  late NotificationFailures failures;
  late String templatePk;
  int seq = 0;

  CapturedNotification note(String text, DateTime at) {
    seq++;
    return CapturedNotification(
      id: "k$seq@${at.millisecondsSinceEpoch}",
      key: "k$seq",
      package: app,
      postTime: at,
      title: "Northbank",
      text: text,
    );
  }

  Future<void> listen(ExternalSource source, {String? number}) async {
    await f.db.externalAccountsDao.updateSource(source.copyWith(
      deviceId: Value(device),
      config: jsonEncode(
        NotificationSourceConfig(package: app, templatePk: templatePk, number: number).toJson(),
      ),
    ));
  }

  Future<void> setAction(ExternalNewRowAction action) async {
    await f.db.externalAccountsDao.updateAccount(f.account.copyWith(newRowAction: action));
    f.account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
  }

  Future<NotificationDrainResult> drain({
    Future<bool> Function()? shouldStop,
    NotificationDiagnostics? diagnostics,
  }) =>
      drainNotifications(
        f.db,
        deviceId: device,
        bridge: bridge,
        failures: failures,
        notifier: notifier,
        shouldStop: shouldStop,
        diagnostics: diagnostics,
      );

  Future<List<ExternalTransaction>> externalsOf(String accountPk) =>
      (f.db.select(f.db.externalTransactions)..where((x) => x.externalAccountFk.equals(accountPk))).get();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    failures = NotificationFailures(await SharedPreferences.getInstance());
    f = MatchingFixture();
    await f.setUp();
    bridge = FakeBridge();
    notifier = RecordingNotifier();
    List<NotificationToken> tokens = notificationTokens("Northbank\n$sample");
    int at(String t) => tokens.indexWhere((x) => x.text == t);
    MarkedNotificationTemplate template = buildMarkedTemplate(
      "Northbank\n$sample",
      {
        NotificationField.number: (at("4821"), at("4821")),
        NotificationField.amount: (at("23.40"), at("23.40")),
        NotificationField.currency: (at("RON"), at("RON")),
        NotificationField.merchant: (at("ZIPRIDE*TRIP"), at("ZIPRIDE*TRIP")),
      },
      defaultCategoryFk: "transport",
    );
    templatePk = await f.db.externalAccountsDao.saveNotificationTemplate(
      name: "Northbank card payments",
      appPackage: app,
      definition: template.toDefinition(),
    );
    await listen(f.notifications, number: "4821");
  });
  tearDown(() => f.tearDown());

  test('the queue becomes rows that merge with the bank\'s later booking', () async {
    bridge.queue = [
      note(sample, DateTime(2026, 12, 3, 18, 42)),
      note("Card ••4821: 9.50 RON paid at CAFE LUNA", DateTime(2026, 12, 4, 8, 12)),
    ];
    NotificationDrainResult result = await drain();
    expect(result.read, 2);
    expect(result.newRows, 2);
    expect(bridge.acked, hasLength(2));
    expect(await bridge.pending(), isEmpty);

    List<ExternalTransaction> rows = await externalsOf(f.accountPk);
    expect(rows.map((x) => x.amount), unorderedEquals([-23.40, -9.50]));
    ExternalSourceState? state =
        await f.db.externalAccountsDao.getSourceState(f.notifications.externalSourcePk);
    expect(state?.status, ExternalSourceStatus.active);
    expect(state?.lastSuccess, isNotNull);

    // The bank books the ride a day later.
    ExternalSource bank = await f.db.externalAccountsDao
        .sourceOfKind(f.accountPk, ExternalSourceKind.psd2, label: "Northbank");
    await ExternalImporter(f.db).apply(ExternalImportRequest(
      accountPk: f.accountPk,
      sourcePk: bank.externalSourcePk,
      rows: [
        ParsedRow(
          eventDate: DateTime(2026, 12, 3),
          bookingDate: DateTime(2026, 12, 4),
          amount: -23.40,
          counterparty: "ZIPRIDE*TRIP",
          sourceId: "entry-1",
        ),
      ],
    ));
    rows = await externalsOf(f.accountPk);
    expect(rows, hasLength(2));
    ExternalTransaction ride = rows.firstWhere((x) => x.amount == -23.40);
    expect(ride.sourceKinds & (1 << ExternalSourceKind.notification.index), isNot(0));
    expect(ride.sourceKinds & (1 << ExternalSourceKind.psd2.index), isNot(0));
  });

  test('the same notification posted again within ten minutes makes one row', () async {
    bridge.queue = [
      note(sample, DateTime(2026, 12, 3, 18, 41)),
      note(sample, DateTime(2026, 12, 3, 18, 48)),
    ];
    await drain();
    expect(await externalsOf(f.accountPk), hasLength(1));
    expect(bridge.acked, hasLength(2));
  });

  test('card numbers route rows; other notifications are ignored or kept as failures', () async {
    ExternalAccount savings = await f.db.externalAccountsDao.createAccount(
      walletPk: "savings",
      currency: "ron",
      name: "Northbank second card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10, 1),
    );
    ExternalSource second = await f.db.externalAccountsDao.sourceOfKind(
        savings.externalAccountPk, ExternalSourceKind.notification,
        label: "Notifications");
    await listen(second, number: "7730");
    expect(await notificationAllowList(f.db, device), [app]);
    expect(await notificationAllowList(f.db, "another-phone"), isEmpty);

    bridge.queue = [
      note(sample, DateTime(2026, 12, 3, 18, 42)),
      note("Card ••7730: 61.18 RON paid at BOOKNOOK", DateTime(2026, 12, 3, 19, 0)),
      note("Your login code is 448210", DateTime(2026, 12, 3, 19, 5)),
      note("Card ••4821 paid at PETRO PLUS 112", DateTime(2026, 12, 3, 19, 10)),
      note("Card ••9999: 5.00 RON paid at UNKNOWN", DateTime(2026, 12, 3, 19, 20)),
    ];
    NotificationDrainResult result = await drain();
    expect(result.read, 2);
    expect(result.failures, 1);
    expect(result.ignored, 1);
    expect(bridge.acked, hasLength(5));

    expect((await externalsOf(f.accountPk)).map((x) => x.counterparty), ["ZIPRIDE*TRIP"]);
    expect((await externalsOf(savings.externalAccountPk)).map((x) => x.counterparty), ["BOOKNOOK"]);
    List<CapturedNotification> kept = failures.of(f.notifications.externalSourcePk);
    expect(kept.map((n) => n.text), ["Card ••4821 paid at PETRO PLUS 112"]);
    expect(failures.of(second.externalSourcePk).map((n) => n.text), kept.map((n) => n.text));
  });

  test('with Review later, a new row waits under Unmatched and nothing is posted', () async {
    expect(f.account.newRowAction, ExternalNewRowAction.review);
    bridge.queue = [note(sample, DateTime(2026, 12, 3, 18, 42))];
    NotificationDrainResult result = await drain();
    expect(result.newRows, 1);
    expect(notifier.asked, isEmpty);
    expect(notifier.addedRows, isEmpty);
    expect(await f.matchOf("ZIPRIDE"), isNull);
  });

  test('Ask me posts a new row; a payment typed first is linked silently', () async {
    await setAction(ExternalNewRowAction.ask);
    await f.cashcaval("typed", "ZIPRIDE*TRIP", -23.40, DateTime(2026, 12, 3, 18, 30), category: "transport");
    bridge.queue = [
      note(sample, DateTime(2026, 12, 3, 18, 42)),
      note("Card ••4821: 9.50 RON paid at CAFE LUNA", DateTime(2026, 12, 4, 8, 12)),
    ];
    await drain();
    expect(notifier.asked, ["CAFE LUNA"]);
    expect(notifier.addedRows, isEmpty);
    expect((await f.matchOf("ZIPRIDE"))?.entryRef, isNotNull);
  });

  test('Add at once adds the transaction with the template\'s category and posts it', () async {
    await setAction(ExternalNewRowAction.addAtOnce);
    bridge.queue = [note(sample, DateTime(2026, 12, 3, 18, 42))];
    await drain();
    expect(notifier.asked, isEmpty);
    expect(notifier.addedRows, hasLength(1));
    Transaction added = await (f.db.select(f.db.transactions)
          ..where((t) => t.transactionPk.equals(notifier.addedRows.single.$2)))
        .getSingle();
    expect(added.amount, -23.40);
    expect(added.categoryFk, "transport");
    expect(added.walletFk, "card");
    expect((await f.decisionOf("ZIPRIDE"))?.kind, ExternalDecisionKind.created);
  });

  test('a drain told to stop leaves the unwritten notifications queued', () async {
    bridge.queue = [note(sample, DateTime(2026, 12, 3, 18, 42))];
    NotificationDrainResult result = await drain(shouldStop: () async => true);
    expect(result.stopped, isTrue);
    expect(await bridge.pending(), hasLength(1));
    expect(await externalsOf(f.accountPk), isEmpty);
  });

  test('the drain logs each notification, import and new row, and the report joins them', () async {
    await setAction(ExternalNewRowAction.addAtOnce);
    MemoryDiagnostics log = MemoryDiagnostics();
    bridge.queue = [
      note(sample, DateTime(2026, 12, 3, 18, 41)),
      note(sample, DateTime(2026, 12, 3, 18, 48)),
      note("Your login code is 448210", DateTime(2026, 12, 3, 19, 5)),
      note("Card ••4821 paid at PETRO PLUS 112", DateTime(2026, 12, 3, 19, 10)),
    ];
    await drain(diagnostics: log);

    expect(log.of("drain").single["queued"], 4);
    List<Map<String, Object?>> notes = log.of("notification");
    expect(notes.map((e) => e["outcome"]), ["rows", "rows", "ignored", "failed"]);
    expect(notes[0]["sourceRef"], notes[1]["sourceRef"]);
    expect(notes[0]["repeatInBatch"], isNull);
    expect(notes[1]["repeatInBatch"], [f.notifications.externalSourcePk]);
    Map<String, Object?> parsed = (notes[0]["parses"] as List).single as Map<String, Object?>;
    expect(parsed["amount"], -23.40);
    expect(parsed["merchant"], "ZIPRIDE*TRIP");
    expect(parsed["sources"], [f.notifications.externalSourcePk]);
    expect(((notes[3]["parses"] as List).single as Map)["problem"], "noMatch");

    Map<String, Object?> import = log.of("import").single;
    expect(import["inserted"], 1);
    Map<String, Object?> stored = (import["rows"] as List).single as Map<String, Object?>;
    expect(stored["sourceRef"], notes[0]["sourceRef"]);
    expect(stored["external"], isNotNull);
    expect(log.of("newRows").single["new"], [stored["external"]]);
    expect(log.of("added").single["transaction"], notifier.addedRows.single.$2);

    Map<String, Object?> report = await notificationDiagnosticsReport(
      f.db,
      deviceId: device,
      listenerLog: '{"event":"posted","key":"k1"}\nnot json\n',
      drainLog: [for (Map<String, Object?> e in log.events) jsonEncode(e)].join("\n"),
      now: DateTime.now(),
    );
    expect(report["listener"], [
      {"event": "posted", "key": "k1"},
      {"unreadable": "not json"},
    ]);
    expect(report["drain"], hasLength(log.events.length));
    expect((report["sources"] as List).single["pk"], f.notifications.externalSourcePk);
    expect((report["templates"] as List).single["pk"], templatePk);
    expect((report["rows"] as List).single["sourceRef"], stored["sourceRef"]);
    expect((report["externalTransactions"] as List).single["pk"], stored["external"]);
    expect((report["transactions"] as List).single["pk"], notifier.addedRows.single.$2);
  });

  test('earlier notifications the template reads can be added without posting anything', () async {
    await setAction(ExternalNewRowAction.ask);
    bridge.queue = [note(sample, DateTime(2026, 12, 3, 18, 42))];
    await drain();
    expect(notifier.asked, hasLength(1));
    CapturedNotification imported = note(sample, DateTime(2026, 12, 3, 18, 42));
    CapturedNotification cafe = note("Card ••4821: 9.50 RON paid at CAFE LUNA", DateTime(2026, 12, 1, 8, 12));
    CapturedNotification otherCard = note("Card ••7730: 61.18 RON paid at BOOKNOOK", DateTime(2026, 12, 1, 9, 0));
    CapturedNotification code = note("Your login code is 448210", DateTime(2026, 12, 1, 9, 5));
    CapturedNotification queued = note("Card ••4821: 4.00 RON paid at KIOSK", DateTime(2026, 12, 4, 7, 0));
    bridge.kept = [
      CapturedNotification(
        id: imported.id,
        key: imported.key,
        package: app,
        postTime: DateTime(2026, 12, 3, 18, 42),
        title: "Northbank",
        text: sample,
      ),
      cafe,
      otherCard,
      code,
      queued,
    ];
    bridge.queue = [queued];

    List<EarlierNotification> earlier = await earlierNotifications(
      f.db,
      (await f.db.externalAccountsDao.getSource(f.notifications.externalSourcePk))!,
      bridge: bridge,
    );
    expect(earlier.map((e) => e.parse.merchant), ["CAFE LUNA"]);

    MemoryDiagnostics log = MemoryDiagnostics();
    Map<String, String> externals = await importEarlierNotifications(
      f.db,
      f.notifications,
      [cafe],
      deviceId: device,
      failures: failures,
      diagnostics: log,
    );
    expect(externals.keys, [cafe.id]);
    ExternalTransaction row = (await externalsOf(f.accountPk))
        .firstWhere((x) => x.externalTransactionPk == externals[cafe.id]);
    expect(row.amount, -9.50);
    expect(notifier.asked, hasLength(1));
    expect(log.of("importEarlier").single["ids"], [cafe.id]);
    expect(await bridge.pending(), [queued]);
    expect(
      await earlierNotifications(
        f.db,
        (await f.db.externalAccountsDao.getSource(f.notifications.externalSourcePk))!,
        bridge: bridge,
      ),
      isEmpty,
    );
  });
}

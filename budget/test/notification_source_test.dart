import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadDatedRates;
import 'package:budget/struct/external/decisions.dart'
    show ExternalDraft, draftFromExternal, ignoreExternal;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/notificationDiagnostics.dart';
import 'package:budget/struct/external/newRowAsks.dart';
import 'package:budget/struct/external/notificationFailures.dart';
import 'package:budget/struct/external/notificationLinks.dart';
import 'package:budget/struct/external/notificationMarks.dart';
import 'package:budget/struct/external/notificationSource.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/struct/external/notificationText.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reviewQueue.dart'
    show ReviewQueue, SuggestionCard, loadReviewQueue;
import 'package:budget/struct/settings.dart' show appStateSettings;
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/memory_notification_failures.dart';
import 'helpers/fake_notification_bridge.dart';
import 'helpers/matching_fixture.dart';

// The bank notification source (EA7): the queue drains into rows that merge with the bank's later
// booking, a repost makes no second row, card numbers route rows to their accounts, parse failures
// stay as samples, and each account's setting for new rows decides whether Cashcaval adds a payment,
// asks about it or leaves it for later. Every notification is invented.

class RecordingNotifier implements NewRowNotifier {
  List<String> asked = [];
  // The asked ones that Cashcaval may have already.
  List<String> candidates = [];
  List<String> withdrawn = [];

  @override
  Future<void> post(
    ExternalAccount account,
    ExternalTransaction row, {
    required bool candidate,
  }) async {
    asked.add(row.counterparty ?? "");
    if (candidate) candidates.add(row.counterparty ?? "");
  }

  @override
  Future<void> withdraw(String externalTransactionPk) async =>
      withdrawn.add(externalTransactionPk);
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

// The app ends when the drain has recorded its first event of a kind.
class _Ended implements Exception {}

class _EndsAt implements NotificationDiagnostics {
  _EndsAt(this.event);
  final String event;

  @override
  Future<void> record(Map<String, Object?> recorded) async {
    if (recorded["event"] == event) throw _Ended();
  }
}

void main() {
  const String device = "phone-1";
  const String app = "com.northbank.app";
  const String sample = "Card ••4821: 23.40 RON paid at ZIPRIDE*TRIP";

  late MatchingFixture f;
  late FakeBridge bridge;
  late RecordingNotifier notifier;
  late NewRowAsks asks;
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

  Future<void> listen(
    ExternalSource source, {
    String? number,
    String? template,
    String package = app,
  }) async {
    await f.db.externalAccountsDao.updateSource(source.copyWith(
      deviceId: Value(device),
      config: jsonEncode({
        "package": package,
        "templatePk": template ?? templatePk,
        if (number != null) "number": number,
      }),
    ));
  }

  // Adds a second account, in euros, and returns its notification source.
  Future<ExternalSource> euroSource() async {
    ExternalAccount euros = await f.db.externalAccountsDao.createAccount(
      walletPk: "savings",
      currency: "eur",
      name: "Northbank euros",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10, 1),
    );
    return f.db.externalAccountsDao.sourceOfKind(
      euros.externalAccountPk,
      ExternalSourceKind.notification,
      label: "Notifications",
    );
  }

  // Saves a template whose pattern is `pattern`, with its links, and returns its key.
  Future<String> saveTemplate(String pattern, List<NotificationLink> links, {String name = "Another template"}) =>
      saveLinkedTemplate(
        f.db,
        name: name,
        package: app,
        appLabel: "Northbank",
        template: MarkedNotificationTemplate(pattern: pattern, contains: const ["paid at"]),
        links: links,
        deviceId: device,
        sourceLabel: "Notifications",
      );
  NotificationLink linkTo(ExternalSource source, {String? card, bool ownCurrencyOnly = false}) =>
      NotificationLink(accountPk: source.externalAccountFk, card: card, ownCurrencyOnly: ownCurrencyOnly);

  Future<void> setAction(ExternalNewRowAction action) async {
    await f.db.externalAccountsDao.updateAccount(f.account.copyWith(newRowAction: action));
    f.account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
  }

  // Saves the template again without a default category, as the template builder does.
  Future<void> useTemplateWithoutCategory() async {
    ExternalParseTemplate stored = (await f.db.externalAccountsDao.getTemplate(templatePk))!;
    await f.db.externalAccountsDao.saveNotificationTemplate(
      templatePk: templatePk,
      name: stored.name,
      appPackage: app,
      definition: Map<String, Object?>.from(jsonDecode(stored.definition) as Map)
        ..remove("defaultCategoryFk"),
    );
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
        asks: asks,
        shouldStop: shouldStop,
        diagnostics: diagnostics,
      );

  Future<List<ExternalTransaction>> externalsOf(String accountPk) =>
      (f.db.select(f.db.externalTransactions)..where((x) => x.externalAccountFk.equals(accountPk))).get();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    failures = NotificationFailures(file: MemoryNotificationFailuresFile(), clock: () => DateTime(2026, 12, 5));
    f = MatchingFixture();
    await f.setUp();
    bridge = FakeBridge();
    notifier = RecordingNotifier();
    asks = NewRowAsks(await SharedPreferences.getInstance(), notifier);
    List<NotificationToken> tokens = notificationTokens("Northbank\n$sample");
    int at(String t) => tokens.indexWhere((x) => x.text == t);
    MarkedNotificationTemplate template = buildMarkedTemplate(
      "Northbank\n$sample",
      NotificationMarks(
        amount: at("23.40 RON"),
        merchant: (at("ZIPRIDE*TRIP"), at("ZIPRIDE*TRIP")),
        card: (at("4821"), at("4821")),
      ),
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

  for (bool known in [true, false]) {
    test('a payment in euros joins a booking in lei ${known ? "by its converted amount" : "only with a known rate"}', () async {
      if (known) appStateSettings["cachedCurrencyExchange"] = {"eur": 1.0, "ron": 5.0};
      currentDatedRates = await loadDatedRates(f.db);
      addTearDown(() => currentDatedRates = DatedRates.empty());
      // Without a rate, 12 euros are no 12 lei either.
      double booked = known ? -61.20 : -12;
      await f.statement([MatchingFixture.row(DateTime(2026, 12, 3), booked, "BOOKNOOK LISBOA")],
          DateTime(2026, 12, 1), DateTime(2026, 12, 5));
      bridge.queue = [
        note("Card ••4821: 12.00 EUR paid at BOOKNOOK LISBOA", DateTime(2026, 12, 3, 19, 5)),
      ];
      await drain();
      List<ExternalTransaction> rows = await externalsOf(f.accountPk);
      expect([for (ExternalTransaction x in rows) (x.amount, x.originalAmount)],
          unorderedEquals(known ? [(-61.20, -12.0)] : [(-12.0, null), (null, -12.0)]));
    });
  }

  // Android can end the app at any point of a drain. The listener then gives the notifications again.
  for (ExternalNewRowAction action in [ExternalNewRowAction.addAtOnce, ExternalNewRowAction.ask]) {
    for (String last in ["drain", "notification", "import", "newRows", "added", "asked"]) {
      test('a payment is taken once, set to ${action.name}, when the app ends after "$last"', () async {
        await setAction(action);
        bridge.queue = [note(sample, DateTime(2026, 12, 3, 18, 41))];
        bridge.dead = true;
        try {
          await drain(diagnostics: _EndsAt(last));
        } on _Ended {
          // Nothing runs after this in the real app, and what still runs here can't reach the listener.
        }
        expect(bridge.acked, isEmpty);
        bridge.dead = false;
        await drain();
        await drain();
        expect(bridge.acked, hasLength(1));
        ExternalTransaction x = (await externalsOf(f.accountPk)).single;
        List<Transaction> added = await (f.db.select(f.db.transactions)..where((t) => t.amount.equals(-23.40))).get();
        if (action == ExternalNewRowAction.addAtOnce) {
          expect(added, hasLength(1));
          expect(await asks.waiting(), isEmpty);
        } else {
          expect(added, isEmpty);
          expect(await asks.waiting(), [x.externalTransactionPk]);
          expect(notifier.asked.toSet(), hasLength(1));
        }
      });
    }
  }

  test('a payment that the user has put off isn\'t asked about again when its app repeats it', () async {
    await setAction(ExternalNewRowAction.ask);
    bridge.queue = [note(sample, DateTime(2026, 12, 3, 18, 41))];
    await drain();
    await asks.answered((await externalsOf(f.accountPk)).single.externalTransactionPk);
    bridge.queue = [note(sample, DateTime(2026, 12, 3, 18, 45))];
    await drain();
    expect(await asks.waiting(), isEmpty);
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
      note("Your login code is 448251", DateTime(2026, 12, 3, 19, 5)),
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
    List<CapturedNotification> kept = await failures.of(f.notifications.externalSourcePk);
    expect(kept.map((n) => n.text), ["Card ••4821 paid at PETRO PLUS 112"]);
    expect((await failures.of(second.externalSourcePk)).map((n) => n.text), kept.map((n) => n.text));
  });

  group('one notification goes to one account', () {
    late ExternalSource euros;
    DateTime at = DateTime(2026, 12, 3, 18, 42);
    // Reads "Card ••4821: 9.50 EUR paid at BOOKNOOK", with and without its card.
    const String withCard =
        r"••(?<number>\d+): (?<amount>[\d.]+) (?<currency>[A-Z]{3} )?paid at (?<merchant>.+)";
    const String withoutCard = r"(?<amount>[\d.]+) (?<currency>[A-Z]{3} )?paid at (?<merchant>.+)";

    // Returns what each account received: the merchant, the amount and the original amount.
    Future<List<(String?, double?, double?)>> rowsOf(ExternalSource source) async => [
          for (ExternalTransaction x in await externalsOf(source.externalAccountFk))
            (x.counterparty, x.amount, x.originalAmount),
        ];
    CapturedNotification payment(String amount, String merchant, {String card = "4821"}) =>
        note("Card ••$card: $amount paid at $merchant", at);

    setUp(() async {
      await setAction(ExternalNewRowAction.review);
      euros = await euroSource();
      // The template of the other tests goes, so that only those of a test are asked.
      await deleteNotificationTemplate(f.db, templatePk);
    });

    test('the account in the printed currency, else the first one', () async {
      await saveTemplate(withoutCard, [linkTo(f.notifications), linkTo(euros)]);
      bridge.queue = [
        payment("23.40 RON", "ZIPRIDE"),
        payment("9.50 EUR", "BOOKNOOK"),
        payment("7.00 GBP", "MUSEUM"),
        payment("5.00", "KIOSK"),
      ];
      MemoryDiagnostics log = MemoryDiagnostics();
      NotificationDrainResult result = await drain(diagnostics: log);
      expect((result.read, result.failures), (4, 0));
      expect(await rowsOf(f.notifications),
          unorderedEquals([("ZIPRIDE", -23.40, null), ("MUSEUM", null, -7.00), ("KIOSK", -5.00, null)]));
      expect(await rowsOf(euros), [("BOOKNOOK", -9.50, null)]);
      expect([for (Map<String, Object?> e in log.of("notification")) (e["source"], e["routedBy"])], [
        (f.notifications.externalSourcePk, "currency"),
        (euros.externalSourcePk, "currency"),
        (f.notifications.externalSourcePk, "first"),
        (f.notifications.externalSourcePk, "first"),
      ]);
    });

    test('the order of the accounts decides what the currency doesn\'t', () async {
      await saveTemplate(withoutCard, [linkTo(euros), linkTo(f.notifications)]);
      bridge.queue = [payment("7.00 GBP", "MUSEUM"), payment("23.40 RON", "ZIPRIDE")];
      await drain();
      expect(await rowsOf(euros), [("MUSEUM", null, -7.00)]);
      expect(await rowsOf(f.notifications), [("ZIPRIDE", -23.40, null)]);
    });

    test('a named card goes before the currency', () async {
      await saveTemplate(withCard, [linkTo(euros), linkTo(f.notifications, card: "4821")]);
      bridge.queue = [payment("12.00 EUR", "HOSTEL"), payment("3.00 EUR", "KIOSK", card: "7730")];
      await drain();
      expect(await rowsOf(f.notifications), [("HOSTEL", null, -12.00)]);
      expect(await rowsOf(euros), [("KIOSK", -3.00, null)]);
    });

    test('the currency picks between two accounts with the same card', () async {
      await saveTemplate(withCard, [linkTo(f.notifications, card: "4821"), linkTo(euros, card: "4821")]);
      bridge.queue = [payment("23.40 RON", "ZIPRIDE"), payment("9.50 EUR", "BOOKNOOK")];
      await drain();
      expect(await rowsOf(f.notifications), [("ZIPRIDE", -23.40, null)]);
      expect(await rowsOf(euros), [("BOOKNOOK", -9.50, null)]);
    });

    test('a card that no account takes stays out, and isn\'t a failure', () async {
      await saveTemplate(withCard, [linkTo(f.notifications, card: "4821")]);
      CapturedNotification other = payment("9.50 RON", "BOOKNOOK", card: "7730");
      bridge.queue = [other];
      MemoryDiagnostics log = MemoryDiagnostics();
      NotificationDrainResult result = await drain(diagnostics: log);
      expect((result.read, result.failures, result.unplaced, result.ignored), (0, 0, 1, 0));
      expect(log.of("notification").single["outcome"], "noAccount");
      expect(bridge.acked, [other.id]);
      expect(await rowsOf(f.notifications), isEmpty);
    });

    test('cards are told apart by their names', () async {
      const String wallet = r"^(?<merchant>.+)\n(?<amount>[\d.]+) (?<currency>[A-Z]{3}) paid at till with (?<number>.+)$";
      await saveTemplate(wallet, [
        linkTo(f.notifications, card: "northbank  direct"),
        linkTo(euros, card: "Meridian Visa"),
      ]);
      CapturedNotification from(String shop, String card) => CapturedNotification(
          id: shop, package: app, postTime: at, title: shop, text: "5.00 EUR paid at till with $card");
      bridge.queue = [from("HOSTEL", "Northbank Direct"), from("MUSEUM", "Meridian Visa"), from("KIOSK", "Northbank")];
      await drain();
      expect(await rowsOf(f.notifications), [("HOSTEL", null, -5.00)]);
      expect(await rowsOf(euros), [("MUSEUM", -5.00, null)]);
    });

    test('an account set to its own currency leaves the others out', () async {
      await saveTemplate(withoutCard, [linkTo(euros, ownCurrencyOnly: true), linkTo(f.notifications)]);
      bridge.queue = [payment("7.00 GBP", "MUSEUM"), payment("5.00", "KIOSK")];
      await drain();
      expect(await rowsOf(f.notifications), [("MUSEUM", null, -7.00)]);
      expect(await rowsOf(euros), [("KIOSK", -5.00, null)]);
    });

    test('the first template that reads a notification and has an account for it takes it', () async {
      String first = await saveTemplate(withCard, [linkTo(f.notifications, card: "4821")], name: "First");
      String second = await saveTemplate(withoutCard, [linkTo(euros)], name: "Second");
      bridge.queue = [payment("23.40 RON", "ZIPRIDE"), payment("9.50 RON", "BOOKNOOK", card: "7730")];
      await drain();
      expect(await rowsOf(f.notifications), [("ZIPRIDE", -23.40, null)]);
      expect(await rowsOf(euros), [("BOOKNOOK", null, -9.50)]);

      // In the other order, the second one takes everything.
      await orderNotificationTemplates(f.db, [second, first]);
      bridge.queue = [payment("4.00 RON", "KIOSK")];
      await drain();
      expect(await rowsOf(euros), unorderedEquals([("BOOKNOOK", null, -9.50), ("KIOSK", null, -4.00)]));
      expect(await rowsOf(f.notifications), hasLength(1));
    });

    test('one account reads two wordings of an app, and only what no template reads is a failure', () async {
      await saveTemplate(r"(?<amount>[\d.]+) RON paid at (?<merchant>.+)", [linkTo(f.notifications)]);
      await saveTemplate(r"refund of (?<amount>[\d.]+) (?<currency>[A-Z]{3}) paid at (?<merchant>.+)", [linkTo(f.notifications)]);
      bridge.queue = [
        payment("23.40 RON", "ZIPRIDE"),
        note("A refund of 9.50 EUR paid at BOOKNOOK", at),
        note("Something else was paid at KIOSK 24", at),
      ];
      NotificationDrainResult result = await drain();
      expect((result.read, result.failures), (2, 1));
      expect(await rowsOf(f.notifications), unorderedEquals([("ZIPRIDE", -23.40, null), ("BOOKNOOK", null, -9.50)]));
      expect((await failures.of(f.notifications.externalSourcePk)).map((n) => n.text), ["Something else was paid at KIOSK 24"]);
    });

    test('earlier notifications are offered in the account that would get them', () async {
      await saveTemplate(withoutCard, [linkTo(f.notifications), linkTo(euros)]);
      CapturedNotification ride = payment("23.40 RON", "ZIPRIDE");
      CapturedNotification book = payment("9.50 EUR", "BOOKNOOK");
      bridge.kept = [ride, book];
      Future<List<String?>> earlier(ExternalSource source) async => [
            for (EarlierNotification e in await earlierNotifications(
              f.db,
              (await f.db.externalAccountsDao.getSource(source.externalSourcePk))!,
              bridge: bridge,
              failures: failures,
            ))
              e.parse.merchant,
          ];
      expect(await earlier(f.notifications), ["ZIPRIDE"]);
      expect(await earlier(euros), ["BOOKNOOK"]);

      Map<String, String> added =
          await importEarlierNotifications(f.db, euros, [book], deviceId: device, failures: failures);
      expect(added.keys, [book.id]);
      expect(await rowsOf(euros), [("BOOKNOOK", -9.50, null)]);
      expect(await rowsOf(f.notifications), isEmpty);
      expect(await earlier(euros), isEmpty);
    });

    test('"Add directly" takes the default category of the template that read the payment', () async {
      Future<void> save(String pattern, String category) => saveLinkedTemplate(
            f.db,
            name: category,
            package: app,
            appLabel: "Northbank",
            template: MarkedNotificationTemplate(
                pattern: pattern, contains: const ["paid at"], defaultCategoryFk: category),
            links: [linkTo(f.notifications)],
            deviceId: device,
            sourceLabel: "Notifications",
          );
      await setAction(ExternalNewRowAction.addAtOnce);
      await save(r"refund of (?<amount>[\d.]+) RON paid at (?<merchant>.+)", "food");
      await save(r"(?<amount>[\d.]+) RON paid at (?<merchant>.+)", "transport");
      bridge.queue = [payment("23.40 RON", "ZIPRIDE"), note("A refund of 9.50 RON paid at BOOKNOOK", at)];
      await drain();
      expect({for (Transaction t in await f.db.select(f.db.transactions).get()) t.name.toLowerCase(): t.categoryFk},
          {"zipride": "transport", "booknook": "food"});
      expect(await defaultCategoriesOf(f.db, (await f.external("BOOKNOOK")).externalTransactionPk), {("food", null)});
    });
  });

  group('links that only the sources name', () {
    Future<Map<String, dynamic>> configOf(ExternalSource source) async => f.db.externalAccountsDao.configOf(
        (await f.db.externalAccountsDao.getSource(source.externalSourcePk))!);
    Future<LinkedTemplate> linked(String pk) async =>
        (await loadNotificationTemplates(f.db)).firstWhere((t) => t.pk == pk);

    test('are the template\'s links, and are written into it on the first change', () async {
      expect((await linked(templatePk)).links, [linkTo(f.notifications, card: "4821")]);
      ExternalSource euros = await euroSource();
      await setTemplateLink(f.db, templatePk,
          replaced: null, link: linkTo(euros), deviceId: device, sourceLabel: "Notifications");
      LinkedTemplate stored = await linked(templatePk);
      expect(stored.links, [linkTo(f.notifications, card: "4821"), linkTo(euros)]);
      expect(notificationDefinitionOf(stored.row)["links"], hasLength(2));
      // Older versions find each account's first link where they look for it.
      Map<String, dynamic> named(Map<String, dynamic> config) => {...config}..remove("named");
      expect(named(await configOf(euros)), {"package": app, "templatePk": templatePk});
      expect(named(await configOf(f.notifications)), {"package": app, "templatePk": templatePk, "number": "4821"});
      expect(await notificationAllowList(f.db, device), [app]);
    });

    test('come back when an older version saved the template', () async {
      await saveLinkedTemplate(f.db,
          templatePk: templatePk,
          name: "Northbank card payments",
          package: app,
          appLabel: "Northbank",
          template: const MarkedNotificationTemplate(pattern: "x"),
          links: [linkTo(f.notifications, card: "7730")],
          deviceId: device,
          sourceLabel: "Notifications");
      await f.db.externalAccountsDao.saveNotificationTemplate(
          templatePk: templatePk, name: "Old", appPackage: app, definition: {"type": "marked", "pattern": "y"});
      expect((await linked(templatePk)).links, [linkTo(f.notifications, card: "7730")]);
    });

    test('of two apps make two templates', () async {
      ExternalSource euros = await euroSource();
      await listen(euros, package: "com.meridian.app");
      List<LinkedTemplate> both = await loadNotificationTemplates(f.db);
      expect(both.map((t) => t.package), unorderedEquals([app, "com.meridian.app"]));
      await orderNotificationTemplates(f.db, []);
      both = await loadNotificationTemplates(f.db);
      expect({for (LinkedTemplate t in both) t.package: t.links}, {
        app: [linkTo(f.notifications, card: "4821")],
        "com.meridian.app": [linkTo(euros)],
      });
      expect(both.map((t) => t.pk).toSet(), hasLength(2));
      expect((await configOf(euros))["templatePk"], both.firstWhere((t) => t.package != app).pk);
    });

    test('go when the template or the account goes', () async {
      ExternalSource euros = await euroSource();
      await setTemplateLink(f.db, templatePk,
          replaced: null, link: linkTo(euros), deviceId: device, sourceLabel: "Notifications");
      await f.db.externalAccountsDao.unlinkAccount(euros.externalAccountFk);
      expect((await linked(templatePk)).links, [linkTo(f.notifications, card: "4821")]);
      await deleteNotificationTemplate(f.db, templatePk);
      expect(await loadNotificationTemplates(f.db), isEmpty);
      expect(await configOf(f.notifications), isEmpty);
      expect(await f.db.externalAccountsDao.getSource(f.notifications.externalSourcePk), isNotNull);
    });
  });

  test('the same card', () {
    for (var (String printed, String named, bool same) in [
      ("4821", "4821", true),
      ("••4821", "4821", true),
      ("5704821", "4821", true),
      ("4821", "RO49 4821", true),
      ("4821", "Visa 4821", true),
      ("••4821", "x4821", true),
      ("4821", "Visa 7730", false),
      ("1", "Visa 4821", false),
      ("Meridian 4821", "Visa 4821", false),
      ("Visa ••4821", "4821", true),
      ("7730", "4821", false),
      ("Northbank Direct", "northbank direct", true),
      ("Northbank-Direct", "Northbank  Direct", true),
      ("Northbank", "Northbank Direct", false),
      ("Northbank Direct", "Northbank", false),
      ("Northbank Direct", "4821", false),
      ("Căciulă Visa", "căciulă visa", true),
      ("••", "4821", false),
      ("4821", "", false),
    ]) {
      expect(sameNotificationCard(printed, named), same, reason: "$printed / $named");
    }
  });

  test('with Review later, a new row stays in the external account and nothing is posted', () async {
    await setAction(ExternalNewRowAction.review);
    bridge.queue = [note(sample, DateTime(2026, 12, 3, 18, 42))];
    NotificationDrainResult result = await drain();
    expect(result.newRows, 1);
    expect(notifier.asked, isEmpty);
    expect(await f.db.select(f.db.transactions).get(), isEmpty);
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
    expect(await f.db.select(f.db.transactions).get(), hasLength(1));
    expect((await f.matchOf("ZIPRIDE"))?.entryRef, isNotNull);
  });

  test('a new account adds payments directly with the template\'s category, and posts nothing',
      () async {
    expect(f.account.newRowAction, ExternalNewRowAction.addAtOnce);
    bridge.queue = [note(sample, DateTime(2026, 12, 3, 18, 42))];
    await drain();
    expect(notifier.asked, isEmpty);
    Transaction added = await f.db.select(f.db.transactions).getSingle();
    expect(added.amount, -23.40);
    expect(added.categoryFk, "transport");
    expect(added.walletFk, "card");
    expect((await f.decisionOf("ZIPRIDE"))?.kind, ExternalDecisionKind.created);
  });

  test('Add directly adds a payment in another currency, and leaves one without a rate', () async {
    appStateSettings["cachedCurrencyExchange"] = {"eur": 1.0, "ron": 4.97};
    currentDatedRates = await loadDatedRates(f.db);
    addTearDown(() => currentDatedRates = DatedRates.empty());
    bridge.queue = [
      note(sample.replaceFirst("23.40 RON", "12.00 EUR"), DateTime(2026, 12, 3, 18, 42)),
      note(sample.replaceFirst("23.40 RON", "9.99 GBP"), DateTime(2026, 12, 4, 9, 0)),
    ];
    await drain();
    expect(notifier.asked, isEmpty);
    Transaction added = await f.db.select(f.db.transactions).getSingle();
    expect((added.originalAmount, added.originalCurrency, added.amount, added.amountSource),
        (-12, "eur", -59.64, AccountAmountSource.dayRate));
    expect((await loadReviewQueue(f.db, f.account)).unmatched.single.x.originalCurrency, "gbp");
  });

  test('Add directly asks about a payment whose category isn\'t known, and adds the others', () async {
    await useTemplateWithoutCategory();
    await f.db.into(f.db.associatedTitles).insert(
          AssociatedTitlesCompanion.insert(title: "Cafe Luna", categoryFk: "food", order: 0),
        );
    bridge.queue = [
      note(sample, DateTime(2026, 12, 3, 18, 42)),
      note("Card ••4821: 9.50 RON paid at CAFE LUNA", DateTime(2026, 12, 4, 8, 12)),
    ];
    await drain();
    expect(notifier.asked, ["ZIPRIDE*TRIP"]);
    Transaction added = await f.db.select(f.db.transactions).getSingle();
    expect((added.amount, added.categoryFk), (-9.50, "food"));
    ExternalTransaction ride = await f.external("ZIPRIDE");
    expect(await asks.waiting(), [ride.externalTransactionPk]);
    // Without an answer, it waits like a row of "Review later".
    expect((await loadReviewQueue(f.db, f.account)).unmatched.single.pk, ride.externalTransactionPk);
  });

  test('Add directly asks about a payment that Cashcaval may have already, and adds the others',
      () async {
    DateTime now = DateTime.now();
    DateTime noon = DateTime(now.year, now.month, now.day, 12);
    // A bill that is due, a payment typed under another title, and one leg of a transfer.
    await f.cashcaval("bill", "Ride pass", -23.40, noon,
        paid: false, type: TransactionSpecialType.upcoming);
    await f.cashcaval("typed", "Breakfast", -9.50, noon);
    ExternalAccount savings = await f.db.externalAccountsDao.createAccount(
      walletPk: "savings",
      currency: "ron",
      name: "Northbank savings",
      kind: ExternalAccountKind.bankAccount,
      matchFrom: DateTime(2026, 10, 1),
    );
    await f.notify([MatchingFixture.row(noon, 500, "TRANSFER IN")],
        accountPk: savings.externalAccountPk);
    bridge.queue = [
      note(sample, noon),
      note("Card ••4821: 9.50 RON paid at CAFE LUNA", noon),
      note("Card ••4821: 500.00 RON paid at OWN TRANSFER", noon),
      note("Card ••4821: 61.18 RON paid at BOOKNOOK", noon),
    ];
    await drain();
    expect((await f.matchOf("ZIPRIDE"))?.kind, ExternalMatchKind.markPaidSuggested);
    expect((await f.matchOf("CAFE LUNA"))?.kind, ExternalMatchKind.suggested);
    expect((await f.matchOf("OWN TRANSFER"))?.kind, ExternalMatchKind.transferSuggested);
    List<String> asked = ["ZIPRIDE*TRIP", "CAFE LUNA", "OWN TRANSFER"];
    expect(notifier.asked, unorderedEquals(asked));
    expect(notifier.candidates, unorderedEquals(asked));
    // The sheet shows the suggestion of the review queue, so each of them needs one there.
    ReviewQueue queue = await loadReviewQueue(f.db, f.account);
    expect([for (SuggestionCard card in queue.suggested) card.row.x.counterparty], unorderedEquals(asked));
    List<Transaction> added = await f.db.select(f.db.transactions).get();
    expect({for (Transaction t in added) t.name.toLowerCase()}, {"ride pass", "breakfast", "booknook"});
  });

  test('Add directly asks about a bill that is paid days before its due date', () async {
    DateTime now = DateTime.now();
    await f.cashcaval("pass", "Ride pass", -23.40, DateTime(now.year, now.month, now.day + 6, 9),
        paid: false, type: TransactionSpecialType.subscription);
    bridge.queue = [note(sample, now)];
    await drain();
    expect((await f.matchOf("ZIPRIDE"))?.kind, ExternalMatchKind.markPaidSuggested);
    expect(notifier.asked, ["ZIPRIDE*TRIP"]);
    expect(notifier.candidates, ["ZIPRIDE*TRIP"]);
    Transaction only = await f.db.select(f.db.transactions).getSingle();
    expect((only.transactionPk, only.paid), ("pass", false));
    expect(await f.db.select(f.db.externalMatchDecisions).get(), isEmpty);
  });

  test('Add directly asks when the known category was deleted', () async {
    await (f.db.delete(f.db.categories)..where((c) => c.categoryPk.equals("transport"))).go();
    bridge.queue = [note(sample, DateTime(2026, 12, 3, 18, 42))];
    await drain();
    expect(notifier.asked, ["ZIPRIDE*TRIP"]);
    expect(await f.db.select(f.db.transactions).get(), isEmpty);
  });

  test('a row waits for an answer until the user gives one, here or elsewhere', () async {
    await setAction(ExternalNewRowAction.ask);
    bridge.queue = [
      note(sample, DateTime(2026, 12, 3, 18, 42)),
      note("Card ••4821: 9.50 RON paid at CAFE LUNA", DateTime(2026, 12, 4, 8, 12)),
      note("Card ••4821: 61.18 RON paid at BOOKNOOK", DateTime(2026, 12, 4, 9, 0)),
    ];
    await drain();
    String ride = (await f.external("ZIPRIDE")).externalTransactionPk;
    String cafe = (await f.external("CAFE LUNA")).externalTransactionPk;
    String book = (await f.external("BOOKNOOK")).externalTransactionPk;
    expect((await asks.open(f.db)).map((a) => a.pk), unorderedEquals([ride, cafe, book]));
    expect(notifier.withdrawn, isEmpty);

    // Ignored in the review queue: it needs no answer anymore, and its notification goes.
    await ignoreExternal(f.db, cafe);
    expect((await asks.open(f.db)).map((a) => a.pk), unorderedEquals([ride, book]));
    expect(notifier.withdrawn, [cafe]);

    await asks.answered(ride);
    expect(await asks.waiting(), [book]);
    expect(notifier.withdrawn, [cafe, ride]);
    expect(await asks.isOpen(f.db, ride), isFalse);
    expect(await asks.isOpen(f.db, book), isTrue);
  });

  test('a row that the background job adds stays when the app answers another', () async {
    await setAction(ExternalNewRowAction.ask);
    bridge.queue = [note(sample, DateTime(2026, 12, 3, 18, 42))];
    await drain();
    String ride = (await f.external("ZIPRIDE")).externalTransactionPk;
    // The app read the list, and then the job, which has a cache of its own, adds a row.
    expect(await asks.waiting(), [ride]);
    SharedPreferences.resetStatic();
    NewRowAsks job = NewRowAsks(await SharedPreferences.getInstance(), notifier);
    expect(identical(job.prefs, asks.prefs), isFalse);
    await job.keep("from-the-job");
    await asks.answered(ride);
    expect(await asks.waiting(), ["from-the-job"]);
    expect(await job.waiting(), ["from-the-job"]);
  });

  test('a skipped payment isn\'t asked about again when a second app reports it', () async {
    await setAction(ExternalNewRowAction.ask);
    ExternalSource wallet = await f.db.into(f.db.externalSources).insertReturning(
          ExternalSourcesCompanion.insert(
            externalAccountFk: f.accountPk,
            kind: ExternalSourceKind.notification,
            label: "Wallet app",
          ),
        );
    await listen(f.notifications, number: "4821");
    bridge.queue = [note(sample, DateTime(2026, 12, 3, 18, 42))];
    await drain();
    String ride = (await f.external("ZIPRIDE")).externalTransactionPk;
    expect(notifier.asked, ["ZIPRIDE*TRIP"]);
    await asks.answered(ride);

    await listen(wallet, number: "4821");
    await f.db.externalAccountsDao.updateSource(f.notifications.copyWith(deviceId: const Value(null)));
    bridge.queue = [note(sample, DateTime(2026, 12, 3, 18, 55))];
    await drain();
    expect(await externalsOf(f.accountPk), hasLength(1));
    expect(notifier.asked, ["ZIPRIDE*TRIP"]);
    expect(await asks.waiting(), isEmpty);
  });

  test('a draft has no deleted category, and a subcategory comes with its main one', () async {
    await f.db.into(f.db.categories).insert(CategoriesCompanion.insert(
        categoryPk: const Value("taxi"),
        name: "Taxi",
        order: 0,
        mainCategoryPk: const Value("transport")));
    Future<void> title(String categoryPk) async {
      await f.db.delete(f.db.associatedTitles).go();
      await f.db.into(f.db.associatedTitles).insert(
          AssociatedTitlesCompanion.insert(title: "ZIPRIDE", categoryFk: categoryPk, order: 0));
    }

    await f.notify([MatchingFixture.row(DateTime(2026, 12, 3), -23.40, "ZIPRIDE")]);
    ExternalTransaction ride = await f.external("ZIPRIDE");
    Future<(String?, String?)> category() async {
      ExternalDraft draft = (await draftFromExternal(f.db, ride.externalTransactionPk))!;
      return (draft.categoryPk, draft.subCategoryPk);
    }

    await title("taxi");
    expect(await category(), ("transport", "taxi"));
    // A rename rule wins over the title until its category is deleted.
    Future<void> rule(String categoryPk, String? subCategoryPk) async {
      await f.db.into(f.db.merchantRenameRules).insertOnConflictUpdate(
            MerchantRenameRulesCompanion.insert(
              merchantRenameRulePk: const Value("rule"),
              pattern: "ZIPRIDE",
              displayName: "ZIPRIDE",
              origin: RenameRuleOrigin.manual,
              categoryFk: Value(categoryPk),
              subCategoryFk: Value(subCategoryPk),
            ),
          );
      await (f.db.update(f.db.externalTransactions)).write(
        const ExternalTransactionsCompanion(renameRuleFk: Value("rule")),
      );
    }

    await rule("food", "taxi");
    expect(await category(), ("food", null));
    await rule("gone", null);
    expect(await category(), ("transport", "taxi"));
    await title("gone");
    expect(await category(), (null, null));
  });

  test('Add directly adds a payment that the bank listed before the notification came', () async {
    ExternalSource bank = await f.db.externalAccountsDao
        .sourceOfKind(f.accountPk, ExternalSourceKind.psd2, label: "Northbank");
    Future<void> fetch(ExternalRowStatus status) async {
      await ExternalImporter(f.db).apply(ExternalImportRequest(
        accountPk: f.accountPk,
        sourcePk: bank.externalSourcePk,
        rows: [
          ParsedRow(
            eventDate: DateTime(2026, 12, 3),
            bookingDate: status == ExternalRowStatus.booked ? DateTime(2026, 12, 5) : null,
            amount: -23.40,
            counterparty: "ZIPRIDE*TRIP",
            sourceId: "entry-1",
            status: status,
          ),
        ],
      ));
    }

    await fetch(ExternalRowStatus.pending);
    bridge.queue = [note(sample, DateTime(2026, 12, 3, 18, 42))];
    NotificationDrainResult result = await drain();
    expect(result.newRows, 0);
    String added = (await f.db.select(f.db.transactions).getSingle()).transactionPk;

    // The booked row joins them, and the transaction stays the only one.
    await fetch(ExternalRowStatus.booked);
    ExternalTransaction ride = (await externalsOf(f.accountPk)).single;
    expect(ride.status, ExternalRowStatus.booked);
    expect((await f.decisionOf("ZIPRIDE"))?.entryRef?.transactionPk, added);
    expect(await f.db.select(f.db.transactions).get(), hasLength(1));
  });

  test('Add directly leaves a payment that the user ignored alone', () async {
    ExternalSource bank = await f.db.externalAccountsDao
        .sourceOfKind(f.accountPk, ExternalSourceKind.psd2, label: "Northbank");
    await ExternalImporter(f.db).apply(ExternalImportRequest(
      accountPk: f.accountPk,
      sourcePk: bank.externalSourcePk,
      rows: [
        ParsedRow(
          eventDate: DateTime(2026, 12, 3),
          amount: -23.40,
          counterparty: "ZIPRIDE*TRIP",
          sourceId: "entry-1",
        ),
      ],
    ));
    await ignoreExternal(f.db, (await externalsOf(f.accountPk)).single.externalTransactionPk);
    bridge.queue = [note(sample, DateTime(2026, 12, 3, 18, 42))];
    await drain();
    expect(await f.db.select(f.db.transactions).get(), isEmpty);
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
      note("Your login code is 448251", DateTime(2026, 12, 3, 19, 5)),
      note("Card ••4821 paid at PETRO PLUS 112", DateTime(2026, 12, 3, 19, 10)),
    ];
    await drain(diagnostics: log);

    expect(log.of("drain").single["queued"], 4);
    List<Map<String, Object?>> notes = log.of("notification");
    expect(notes.map((e) => e["outcome"]), ["rows", "rows", "ignored", "failed"]);
    expect(notes[0]["sourceRef"], notes[1]["sourceRef"]);
    expect(notes[0]["repeatInBatch"], isNull);
    expect(notes[1]["repeatInBatch"], isTrue);
    Map<String, Object?> parsed = (notes[0]["parses"] as List).single as Map<String, Object?>;
    expect(parsed["amount"], -23.40);
    expect(parsed["merchant"], "ZIPRIDE*TRIP");
    expect((notes[0]["source"], notes[0]["routedBy"]), (f.notifications.externalSourcePk, "card"));
    expect(((notes[3]["parses"] as List).single as Map)["problem"], "noMatch");

    Map<String, Object?> import = log.of("import").single;
    expect(import["inserted"], 1);
    Map<String, Object?> stored = (import["rows"] as List).single as Map<String, Object?>;
    expect(stored["sourceRef"], notes[0]["sourceRef"]);
    expect(stored["external"], isNotNull);
    expect(log.of("newRows").single["new"], [stored["external"]]);
    String added = (await f.db.select(f.db.transactions).getSingle()).transactionPk;
    expect(log.of("added").single["transaction"], added);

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
    expect((report["transactions"] as List).single["pk"], added);
  });

  test('earlier notifications the template reads can be added without posting anything', () async {
    await setAction(ExternalNewRowAction.ask);
    bridge.queue = [note(sample, DateTime(2026, 12, 3, 18, 42))];
    await drain();
    expect(notifier.asked, hasLength(1));
    CapturedNotification imported = note(sample, DateTime(2026, 12, 3, 18, 42));
    CapturedNotification cafe = note("Card ••4821: 9.50 RON paid at CAFE LUNA", DateTime(2026, 12, 1, 8, 12));
    CapturedNotification otherCard = note("Card ••7730: 61.18 RON paid at BOOKNOOK", DateTime(2026, 12, 1, 9, 0));
    CapturedNotification code = note("Your login code is 448251", DateTime(2026, 12, 1, 9, 5));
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
      failures: failures,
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
        failures: failures,
      ),
      isEmpty,
    );
  });
}

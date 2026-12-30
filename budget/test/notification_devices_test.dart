import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/notificationFailures.dart';
import 'package:budget/struct/external/notificationLinks.dart';
import 'package:budget/struct/external/notificationRuntime.dart';
import 'package:budget/struct/external/notificationSource.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/memory_notification_failures.dart';
import 'helpers/fake_notification_bridge.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/passing_time.dart';
import 'helpers/settle_io.dart';
import 'helpers/sync_harness.dart';

// Which device reads for an account, what a paused account does with its payments, what becomes of those that no account
// takes, and what the templates and links keep when several devices or versions change them
// (docs/features/notification-templates.md §3, §5). Every notification is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const String app = "com.northbank.app";
  const String pattern = r"Card (?<number>\d+): (?<amount>[\d.]+) (?<currency>[A-Z]{3}) at (?<merchant>.+)";
  DateTime at = DateTime(2026, 12, 3, 18, 42);
  int seq = 0;
  CapturedNotification note(String text, {String package = app}) =>
      CapturedNotification(id: "k${seq++}", package: package, postTime: at, title: "Northbank", text: text);

  group('on one device', () {
    late MatchingFixture f;
    late FakeBridge bridge;
    late NotificationFailures failures;
    late ExternalAccount euros;

    NotificationLink to(ExternalAccount account, {String? card}) =>
        NotificationLink(accountPk: account.externalAccountPk, card: card);
    Future<String> save(
      List<NotificationLink> links, {
      String? pk,
      String name = "Card payments",
      String text = pattern,
      String? device = "phone",
    }) =>
        saveLinkedTemplate(
          f.db,
          templatePk: pk,
          name: name,
          package: app,
          appLabel: "Northbank",
          template: MarkedNotificationTemplate(pattern: text, contains: const ["Card"]),
          links: links,
          deviceId: device,
          sourceLabel: "Notifications",
        );
    Future<LinkedTemplate> stored(String pk) async =>
        (await loadNotificationTemplates(f.db)).firstWhere((t) => t.pk == pk);
    Future<ExternalSource> sourceOf(ExternalAccount account) async =>
        (await f.db.externalAccountsDao.getSources(account.externalAccountPk))
            .firstWhere((s) => s.kind == ExternalSourceKind.notification);
    Future<NotificationDrainResult> drain({String device = "phone"}) => drainNotifications(
          f.db,
          deviceId: device,
          bridge: bridge,
          failures: failures,
        );
    Future<List<(String?, double?)>> rowsOf(ExternalAccount account) async => [
          for (ExternalTransaction x in await (f.db.select(f.db.externalTransactions)
                ..where((x) => x.externalAccountFk.equals(account.externalAccountPk)))
              .get())
            (x.counterparty, x.amount ?? x.originalAmount),
        ];

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      f = MatchingFixture();
      await f.setUp();
      bridge = FakeBridge();
      failures = NotificationFailures(file: MemoryNotificationFailuresFile(), clock: () => DateTime(2026, 12, 5));
      euros = await f.db.externalAccountsDao.createAccount(
        walletPk: "euro",
        currency: "eur",
        name: "Euro card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      );
      global.clientID = "phone";
    });
    tearDown(() => f.tearDown());

    test('a template added on the web or on another phone leaves the listening and the pause alone', () async {
      await save([to(f.account), to(euros)]);
      await f.db.externalAccountsDao.updateSource((await sourceOf(euros)).copyWith(paused: true));
      for (String? device in [null, "tablet"]) {
        await save([to(f.account), to(euros)], name: "From $device", device: device);
        expect((await sourceOf(f.account)).deviceId, "phone", reason: "$device");
        expect(((await sourceOf(euros)).deviceId, (await sourceOf(euros)).paused), ("phone", true), reason: "$device");
      }
      expect(await notificationAllowList(f.db, "phone"), [app]);
      expect(await notificationAllowList(f.db, "tablet"), isEmpty);
      bridge.queue = [note("Card 4821: 23.40 RON at COOP")];
      await drain();
      expect(await rowsOf(f.account), [("COOP", -23.40)]);
    });

    test('an account that no device listens for waits for one', () async {
      await save([to(euros)], device: null);
      expect((await sourceOf(euros)).deviceId, isNull);
      await save([to(euros)], name: "From the phone");
      expect((await sourceOf(euros)).deviceId, "phone");
    });

    test('a payment of a paused account, or of one that another phone reads for, goes to no other account', () async {
      await save([to(f.account), to(euros)]);
      for (ExternalSource Function(ExternalSource) close in [
        (s) => s.copyWith(paused: true),
        (s) => s.copyWith(paused: false, deviceId: const Value("tablet")),
      ]) {
        await f.db.externalAccountsDao.updateSource(close(await sourceOf(euros)));
        bridge.queue = [note("Card 4821: 24.00 EUR at HOSTEL"), note("Card 4821: 5.00 RON at KIOSK")];
        NotificationDrainResult result = await drain();
        expect((result.read, result.ignored, result.failures), (1, 1, 0));
        expect(bridge.acked, containsAll([for (CapturedNotification n in bridge.queue) n.id]));
        expect(await rowsOf(euros), isEmpty);
      }
      expect((await rowsOf(f.account)).toSet(), {("KIOSK", -5.00)});
    });

    test('an account takes nothing from another one only because it is higher in a list', () async {
      ExternalAccount second = await f.db.externalAccountsDao.createAccount(
        walletPk: "savings",
        currency: "ron",
        name: "Second card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      );
      // Two accounts of 7.4.0 on one app, first with one template and then with one each.
      for (bool shared in [true, false]) {
        if (shared) {
          await save([to(second), to(f.account)]);
        } else {
          for (LinkedTemplate t in await loadNotificationTemplates(f.db)) {
            await deleteNotificationTemplate(f.db, t.pk);
          }
          await save([to(second)], name: "First");
          await save([to(f.account)], name: "Second");
        }
        for (ExternalSource Function(ExternalSource) close in [
          (s) => s.copyWith(paused: true, deviceId: const Value("phone")),
          (s) => s.copyWith(paused: false, deviceId: const Value("tablet")),
        ]) {
          await f.db.externalAccountsDao.updateSource(close(await sourceOf(second)));
          bridge.queue = [note("Card 4821: 5.00 RON at KIOSK $seq"), note("Card 4821: 6.00 GBP at MUSEUM $seq")];
          NotificationDrainResult result = await drain();
          expect((result.read, result.ignored), (2, 0), reason: "shared: $shared");
        }
      }
      expect(await rowsOf(second), isEmpty);
      expect(await rowsOf(f.account), hasLength(8));
    });

    test('a paused account still takes the payments in its currency before a later template', () async {
      await save([to(euros)], name: "First");
      await save([to(f.account)], name: "Second");
      await f.db.externalAccountsDao.updateSource((await sourceOf(euros)).copyWith(paused: true));
      bridge.queue = [note("Card 4821: 24.00 EUR at HOSTEL")];
      await drain();
      expect(await rowsOf(f.account), isEmpty);
    });

    test('an older template keeps its place when it is saved', () async {
      String older = await f.db.externalAccountsDao.saveNotificationTemplate(
          name: "Older", appPackage: app, definition: {"type": "marked", "pattern": pattern, "contains": <String>[]});
      await f.db.externalAccountsDao.updateSource((await sourceOf(f.account)).copyWith(
          deviceId: const Value("phone"), config: jsonEncode({"package": app, "templatePk": older})));
      await letTimePass([f.db]);
      String newer = await save([to(euros)], name: "Newer");
      expect([for (LinkedTemplate t in await loadNotificationTemplates(f.db)) t.pk], [older, newer]);
      await save([to(f.account)], pk: older, name: "Renamed");
      expect([for (LinkedTemplate t in await loadNotificationTemplates(f.db)) t.pk], [older, newer]);
    });

    test('an older template that has never had a place keeps it too', () async {
      List<String> pks = [];
      for (String name in ["A", "B"]) {
        pks.add(await f.db.externalAccountsDao.saveNotificationTemplate(
            name: name, appPackage: app, definition: {"type": "marked", "pattern": pattern, "links": <Object>[]}));
        await letTimePass([f.db]);
      }
      await save([to(f.account)], pk: pks.first, name: "A2");
      expect([for (LinkedTemplate t in await loadNotificationTemplates(f.db)) t.name], ["A2", "B"]);
    });

    group('a change by a version that knows no links', () {
      Map<String, Object?> config(String template, {String? number}) =>
          {"package": app, "templatePk": template, if (number != null) "number": number, "appLabel": "Northbank"};

      test('to the card replaces the card of the link', () async {
        String pk = await save([to(f.account, card: "4821"), to(euros, card: "7730")]);
        // 7.4.0 writes the number alone.
        await f.db.externalAccountsDao.setSourceConfig((await sourceOf(f.account)).externalSourcePk, "number", "1111");
        expect((await stored(pk)).links, [to(f.account, card: "1111"), to(euros, card: "7730")]);
        // It stays after a change here, and the source keeps naming it.
        await setTemplateLink(f.db, pk,
            replaced: to(euros, card: "7730"), link: to(euros), deviceId: "phone", sourceLabel: "Notifications");
        expect((await stored(pk)).links, [to(f.account, card: "1111"), to(euros)]);
        expect(f.db.externalAccountsDao.configOf(await sourceOf(f.account)),
            allOf(containsPair("templatePk", pk), containsPair("number", "1111")));
        bridge.queue = [note("Card 1111: 5.00 RON at KIOSK")];
        await drain();
        expect(await rowsOf(f.account), [("KIOSK", -5.00)]);
      });

      test('to the template moves the account', () async {
        String first = await save([to(f.account, card: "4821"), to(euros)], name: "First");
        String second = await save([to(euros)], name: "Second");
        // It writes a new config over the old one.
        await f.db.externalAccountsDao
            .updateSource((await sourceOf(f.account)).copyWith(config: jsonEncode(config(second, number: "4821"))));
        await save([to(euros)], name: "Third");
        expect((await stored(first)).links, [to(euros)]);
        expect((await stored(second)).links, [to(euros), to(f.account, card: "4821")]);
        expect(f.db.externalAccountsDao.configOf(await sourceOf(f.account)), containsPair("templatePk", second));
      });

      test('shows from the first start on, and nothing names a template that was deleted first', () async {
        String older = await f.db.externalAccountsDao.saveNotificationTemplate(
            name: "Older", appPackage: app, definition: {"type": "marked", "pattern": pattern, "contains": <String>[]});
        await f.db.externalAccountsDao.updateSource((await sourceOf(f.account))
            .copyWith(deviceId: const Value("phone"), config: jsonEncode(config(older, number: "4821"))));
        await keepNotificationLinks(f.db);
        // The first change after the update is made here, and reaches the older version through the config.
        await setTemplateLink(f.db, older,
            replaced: to(f.account, card: "4821"),
            link: to(f.account, card: "7730"),
            deviceId: null,
            sourceLabel: "Notifications");
        expect((await stored(older)).links, [to(f.account, card: "7730")]);
        expect(f.db.externalAccountsDao.configOf(await sourceOf(f.account)), containsPair("number", "7730"));

        // A template that is deleted right after the update leaves no key behind.
        await f.db.externalAccountsDao
            .updateSource((await sourceOf(f.account)).copyWith(config: jsonEncode(config(older, number: "7730"))));
        await deleteNotificationTemplate(f.db, older);
        expect(f.db.externalAccountsDao.configOf(await sourceOf(f.account)), isEmpty);
      });

      test('that names a template from another device waits for it', () async {
        await save([to(euros)]);
        await f.db.externalAccountsDao
            .updateSource((await sourceOf(f.account)).copyWith(config: jsonEncode(config("on-its-way"))));
        await save([to(euros)], name: "Another");
        expect(f.db.externalAccountsDao.configOf(await sourceOf(f.account)), config("on-its-way"));
      });
    });

    test('a card typed with letters still takes the digits that a notification prints', () async {
      await save([to(f.account, card: "Visa 4821"), to(euros, card: "x7730")]);
      bridge.queue = [note("Card 4821: 5.00 RON at KIOSK"), note("Card 7730: 6.00 EUR at HOSTEL")];
      await drain();
      expect(await rowsOf(f.account), [("KIOSK", -5.00)]);
      expect(await rowsOf(euros), [("HOSTEL", -6.00)]);
    });

    group('payments that made no row', () {
      Future<List<String>> earlierOf(ExternalAccount account) async => [
            for (EarlierNotification e
                in await earlierNotifications(f.db, await sourceOf(account), bridge: bridge, failures: failures))
              "${e.parse.merchant} ${e.parse.signedAmount}",
          ];
      Future<LeftNotifications> leftOf(ExternalAccount account) async =>
          leftNotifications(f.db, await sourceOf(account), failures: failures);

      test('are kept when no account takes them, and are offered once one does', () async {
        String pk = await save([to(f.account, card: "4821")]);
        // Another template of the app can't read it. That is no failure, because this one does.
        await save([to(f.account)], name: "Other", text: r"Card of (?<merchant>.+) (?<amount>[\d.]+)");
        bridge.queue = [note("Card 7730: 9.50 EUR at BOOKNOOK")];
        NotificationDrainResult result = await drain();
        expect((result.read, result.failures, result.unplaced), (0, 0, 1));
        LeftNotifications left = await leftOf(f.account);
        expect(left.unread, isEmpty);
        expect([for (var (CapturedNotification n, LinkedTemplate t) in left.unplaced) (n.text, t.pk)],
            [("Card 7730: 9.50 EUR at BOOKNOOK", pk)]);

        await setTemplateLink(f.db, pk,
            replaced: null, link: to(euros, card: "7730"), deviceId: "phone", sourceLabel: "Notifications");
        await settleNotificationFailures(f.db, failures);
        expect((await leftOf(f.account)).unplaced, isEmpty);
        expect(await earlierOf(euros), ["BOOKNOOK -9.5"]);
        await importEarlierNotifications(f.db, await sourceOf(euros), await failures.all(),
            deviceId: "phone", failures: failures);
        expect(await rowsOf(euros), [("BOOKNOOK", -9.50)]);
        expect(await earlierOf(euros), isEmpty);
        expect(await failures.all(), isEmpty);
      });

      test('are offered to no account when another one has them', () async {
        String pk = await save([to(f.account)]);
        CapturedNotification ride = note("Card 4821: 5.00 RON at KIOSK");
        bridge.queue = [ride];
        await drain();
        bridge.kept = [ride];
        await setTemplateLink(f.db, pk,
            replaced: to(f.account), link: to(euros), deviceId: "phone", sourceLabel: "Notifications");
        expect(await earlierOf(euros), isEmpty);
      });

      test('stay when a template changes, until it reads them or takes them for none', () async {
        String pk = await save([to(f.account)]);
        bridge.queue = [note("Card used for 5.00 RON at KIOSK"), note("Card blocked after 3 tries")];
        await drain();
        await save([to(f.account)], pk: pk, name: "Renamed");
        await settleNotificationFailures(f.db, failures);
        expect((await leftOf(f.account)).unread, hasLength(2));

        await saveLinkedTemplate(
          f.db,
          templatePk: pk,
          name: "Renamed",
          package: app,
          appLabel: "Northbank",
          template: const MarkedNotificationTemplate(
              pattern: r"used for (?<amount>[\d.]+) RON at (?<merchant>.+)", contains: ["used for"]),
          links: [to(f.account)],
          deviceId: "phone",
          sourceLabel: "Notifications",
        );
        await settleNotificationFailures(f.db, failures);
        expect((await leftOf(f.account)).unread, isEmpty);
        expect(await earlierOf(f.account), ["KIOSK -5.0"]);
        expect([for (CapturedNotification n in await failures.all()) n.text], ["Card used for 5.00 RON at KIOSK"]);
      });

      test('are listed when the account can\'t tell the currency', () async {
        await save([to(f.account)], text: r"Card (?<amount>[\d.]+) (?<currency>kr) at (?<merchant>.+)");
        bridge.queue = [note("Card 45.00 kr at KIOSK")];
        NotificationDrainResult result = await drain();
        expect((result.read, result.failures), (0, 1));
        expect((await leftOf(f.account)).unread, hasLength(1));
      });
    });

    test('a sign that several currencies share is the account\'s own', () async {
      ExternalAccount canada = await f.db.externalAccountsDao.createAccount(
        walletPk: "savings",
        currency: "cad",
        name: "Maple card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      );
      String pk = await save([to(canada)], text: r"Card (?<currency>\$)(?<amount>[\d.]+) at (?<merchant>.+)");
      bridge.queue = [note(r"Card $24.50 at COOP")];
      await drain();
      ExternalTransaction x = await f.db.select(f.db.externalTransactions).getSingle();
      expect((x.amount, x.originalAmount), (-24.50, null));

      // An account in none of these currencies takes it for US dollars.
      await save([to(f.account)], pk: pk, text: r"Card (?<currency>\$)(?<amount>[\d.]+) at (?<merchant>.+)");
      bridge.queue = [note(r"Card $9.00 at KIOSK")];
      await drain();
      x = (await f.db.select(f.db.externalTransactions).get()).firstWhere((x) => x.counterparty == "KIOSK");
      expect((x.amount, x.originalAmount, x.originalCurrency), (null, -9.00, "usd"));
    });

    test('a Cashew template that was deleted stays deleted', () async {
      await f.db.into(f.db.scannerTemplates).insert(ScannerTemplatesCompanion.insert(
            scannerTemplatePk: const Value("s1"),
            templateName: "Bank",
            contains: "paid at",
            titleTransactionBefore: "at ",
            titleTransactionAfter: "",
            amountTransactionBefore: ": ",
            amountTransactionAfter: " RON",
            defaultCategoryFk: "food",
            walletFk: const Value("card"),
          ));
      expect(await f.db.externalAccountsDao.convertCashewScannerTemplates(), 1);
      await deleteNotificationTemplate(f.db, ExternalAccountsDao.cashewTemplatePk("s1"));
      expect(await f.db.externalAccountsDao.convertCashewScannerTemplates(), 0);
      expect(await loadNotificationTemplates(f.db), isEmpty);
    });

    test('the allow-list follows a change of a template', () async {
      String pk = await save([to(f.account)]);
      var following = followNotificationTemplates(f.db, bridge: bridge, delay: Duration.zero);
      addTearDown(following.cancel);
      // As a sync writes the template of another phone.
      await f.db.customUpdate(
        "UPDATE external_parse_templates SET app_package = 'com.meridian.app' WHERE external_parse_template_pk = ?",
        variables: [Variable(pk)],
        updates: {f.db.externalParseTemplates},
      );
      await waitUntil(() => bridge.allowList.contains("com.meridian.app"));
      expect(bridge.allowList, ["com.meridian.app"]);
    });
  });

  group('on two devices', () {
    late Directory folder;
    late FakeRemote remote;
    late Device phone;
    late Device tablet;

    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      global.sharedPreferences = await SharedPreferences.getInstance();
    });
    setUp(() async {
      folder = Directory.systemTemp.createTempSync('cashcaval_notification_devices');
      remote = FakeRemote(DateTime.now);
      phone = Device("Phone", folder);
      tablet = Device("Tablet", folder);
    });
    tearDown(() async {
      await phone.db.close();
      await tablet.db.close();
      try {
        folder.deleteSync(recursive: true);
      } on FileSystemException catch (e) {
        print("Could not remove ${folder.path}: $e");
      }
    });

    // Writes a template and a source as version 7.4.0 did, and brings them to both devices.
    Future<String> earlier() async {
      global.database = phone.db;
      ExternalAccount account = await phone.db.externalAccountsDao.createAccount(
        walletPk: "0",
        currency: "ron",
        name: "Northbank card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      );
      String pk = await phone.db.externalAccountsDao.saveNotificationTemplate(
          name: "Northbank", appPackage: app, definition: {"type": "marked", "pattern": pattern, "contains": <String>[]});
      ExternalSource source = await phone.db.externalAccountsDao
          .sourceOfKind(account.externalAccountPk, ExternalSourceKind.notification, label: "Notifications");
      await phone.db.externalAccountsDao.updateSource(source.copyWith(
          deviceId: const Value("phone"),
          config: jsonEncode({"package": app, "templatePk": pk, "number": "4821", "appLabel": "Northbank"})));
      for (Device device in [phone, tablet]) {
        await device.sync(remote);
      }
      await letTimePass([phone.db, tablet.db], remote: remote);
      return pk;
    }

    test('the first start after the update doesn\'t undo a change of another phone', () async {
      String pk = await earlier();
      LinkedTemplate before = (await loadNotificationTemplates(phone.db)).single;
      await keepNotificationLinks(phone.db);
      await saveLinkedTemplate(
        phone.db,
        templatePk: pk,
        name: "Edited",
        package: app,
        appLabel: "Northbank",
        template: const MarkedNotificationTemplate(pattern: "edited", contains: ["edited"]),
        links: [NotificationLink(accountPk: before.links.single.accountPk, card: "7730")],
        deviceId: "phone",
        sourceLabel: "Notifications",
      );
      await phone.sync(remote);
      // The tablet starts for the first time after the update, long after that, and before it syncs.
      await letTimePass([phone.db], remote: remote);
      await keepNotificationLinks(tablet.db);
      for (Device device in [tablet, phone, tablet]) {
        await device.sync(remote);
      }
      for (Device device in [phone, tablet]) {
        LinkedTemplate t = (await loadNotificationTemplates(device.db)).single;
        expect((t.name, t.links.single.card), ("Edited", "7730"), reason: device.name);
      }
      expect(await tablet.content(), await phone.content());
    });

    test('a template of two apps becomes the same two templates on both', () async {
      String pk = await earlier();
      await phone.db.into(phone.db.wallets).insert(
          WalletsCompanion.insert(walletPk: const Value("euro"), name: "Euro", order: 1, currency: const Value("eur")));
      ExternalAccount euros = await phone.db.externalAccountsDao.createAccount(
        walletPk: "euro",
        currency: "eur",
        name: "Euro card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      );
      ExternalSource source = await phone.db.externalAccountsDao
          .sourceOfKind(euros.externalAccountPk, ExternalSourceKind.notification, label: "Notifications");
      await phone.db.externalAccountsDao
          .updateSource(source.copyWith(config: jsonEncode({"package": "com.meridian.app", "templatePk": pk})));
      await phone.sync(remote);
      await tablet.sync(remote);
      for (Device device in [phone, tablet]) {
        await keepNotificationLinks(device.db);
      }
      for (Device device in [phone, tablet, phone]) {
        await device.sync(remote);
      }
      for (Device device in [phone, tablet]) {
        expect({for (LinkedTemplate t in await loadNotificationTemplates(device.db)) t.package: t.links.length},
            {app: 1, "com.meridian.app": 1}, reason: device.name);
      }
      expect(await tablet.content(), await phone.content());
    });
  });
}

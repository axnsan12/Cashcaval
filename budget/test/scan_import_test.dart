import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/postingDelay.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/scan/scanSession.dart';
import 'package:budget/struct/external/scan/scanSnapshot.dart';
import 'package:budget/struct/external/scan/scanSource.dart';
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/slate_fixture.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/scan_fixtures.dart';

// A scan's rows enter the merge engine as an appScreen source (§5.4, §7.3). All data is invented.

void main() {
  late MatchingFixture f;
  late ExternalSource source;

  setUp(() async {
    f = MatchingFixture();
    await f.setUp();
    source = await f.db.externalAccountsDao
        .sourceOfKind(f.accountPk, ExternalSourceKind.scan, label: "Scan");
  });
  tearDown(() => f.tearDown());

  ScanSession scan(List<List<List<String>>> screens, {List<String> header = const []}) {
    ScanSession s = ScanSession(context: testScanContext());
    for (int i = 0; i < screens.length; i++) {
      s.add(listScreen(i + 1, screens[i], header: header));
    }
    return s;
  }

  Future<ExternalImportResult> import(ScanSession s) async {
    ScanPreview preview = await previewScan(f.db,
        account: f.account, source: source, outcome: s.outcome);
    return importScan(f.db, account: f.account, source: source, preview: preview);
  }

  Future<List<ExternalSourceRow>> rows() => f.db.externalAccountsDao.rowsOfSource(source.externalSourcePk);

  test("a scan's rows become source rows with scan references", () async {
    ScanSession s = scan([
      [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
        ["Ieri"],
        ["Kaufland", "-140,00 RON"],
      ],
    ]);
    ExternalImportResult r = await import(s);
    expect(r.inserted, 4);
    List<ExternalSourceRow> stored = await rows();
    expect(stored.map((x) => x.sourceRef).toSet(), {
      "a:2026-12-14|-9.50|CAFE LUNA#1",
      "a:2026-12-14|-9.50|CAFE LUNA#2",
      "a:2026-12-14|-61.00|SUSHI BAR#1",
      "a:2026-12-13|-140.00|KAUFLAND#1",
    });
    expect((await f.db.externalAccountsDao.getAccount(f.accountPk)) != null, true);
    List<ExternalTransaction> externals = await (f.db.select(f.db.externalTransactions)).get();
    expect(externals.length, 4);
  });

  // Four days, the newest first: the 14th to the 11th.
  List<List<String>> fourDays({bool sushi = true, bool bolt = true, bool books = true, bool pharmacy = true}) => [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        if (sushi) ["Sushi Bar", "-61,00 RON"],
        ["Ieri"],
        ["Kaufland", "-140,00 RON"],
        if (bolt) ["Bolt", "-20,00 RON"],
        ["12 decembrie"],
        ["Mega Image", "-30,00 RON"],
        if (books) ["Libris", "-45,00 RON"],
        ["11 decembrie"],
        ["Lidl", "-70,00 RON"],
        if (pharmacy) ["Pharmacy", "-15,00 RON"],
      ];

  Future<Set<String?>> names() async => (await rows()).map((x) => x.counterparty).toSet();

  test("a second scan deletes rows only on the days between its oldest and its newest", () async {
    await import(scan([fourDays()]));
    ScanSession again = scan([fourDays(sushi: false, bolt: false, books: false, pharmacy: false)]);
    expect(again.outcome.readDays, {DateTime(2026, 12, 13), DateTime(2026, 12, 12)});
    ExternalImportResult r = await import(again);
    expect(r.deleted, 2);
    expect(await names(), {"Cafe Luna", "Sushi Bar", "Kaufland", "Mega Image", "Lidl", "Pharmacy"});
  });

  test("a scan stopped partway into a day keeps the rest of that day with its transactions", () async {
    await import(scan([fourDays()]));
    int before = (await (f.db.select(f.db.externalTransactions)).get()).length;
    ExternalImportResult r = await import(scan([
      [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
        ["Ieri"],
        ["Kaufland", "-140,00 RON"],
      ],
    ]));
    expect(r.deleted, 0);
    expect(await names(), contains("Bolt"));
    expect((await (f.db.select(f.db.externalTransactions)).get()).length, before);
  });

  test("a scan of one day adds and updates rows and deletes none", () async {
    await import(scan([fourDays()]));
    ExternalImportResult r = await import(scan([
      [
        ["Ieri"],
        ["Kaufland", "-140,00 RON"],
        ["Uber", "-18,00 RON"],
      ],
    ]));
    expect(r.deleted, 0);
    expect(r.inserted, 1);
    expect(await names(), containsAll(["Kaufland", "Uber", "Bolt"]));
  });

  test("a day with a row that did not parse keeps its stored rows", () async {
    await import(scan([fourDays()]));
    List<List<String>> screen = fourDays(bolt: false, books: false);
    screen.insert(screen.indexWhere((r) => r.first == "Mega Image"), ["Libris", "procesare 7"]);
    ScanSession again = scan([screen]);
    expect(again.outcome.rejected, hasLength(1));
    expect(again.outcome.readDays, isEmpty);
    expect((await import(again)).deleted, 0);
    expect(await names(), containsAll(["Bolt", "Libris"]));
  });

  test("a list out of date order deletes nothing", () async {
    await import(scan([fourDays()]));
    // The app prints a pending payment of the 11th above the booked rows.
    ScanSession again = scan([
      [
        ["11 decembrie"],
        ["Pharmacy", "-15,00 RON"],
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Ieri"],
        ["Kaufland", "-140,00 RON"],
      ],
    ]);
    expect(again.outcome.readDays, isEmpty);
    expect((await import(again)).deleted, 0);
  });

  group("a scan of two weeks is not a complete source", () {
    // The 14th down to the 1st, one payment a day.
    ScanSession twoWeeks() => scan([
          [
            for (int day = 14; day >= 1; day--) ...[
              ["$day decembrie"],
              ["Shop $day", "-$day,50 RON"],
            ],
          ],
        ]);

    Future<Map<String, PostingState>> states() async {
      AccountLinkState state =
          await loadLinkState(f.db, (await f.db.externalAccountsDao.getAccount(f.accountPk))!);
      return {
        for (MapEntry<String, PostingStatus> e in state.posting.entries)
          state.transactions[e.key]!.counterparty!: e.value.state,
      };
    }

    Future<void> completeStatement() => f.statement(
          [MatchingFixture.row(DateTime(2026, 12, 8, 12), -950, "GROCER")],
          DateTime(2026, 12, 1),
          DateTime(2026, 12, 14),
        );

    setUp(() => f.notify([
          MatchingFixture.row(DateTime(2026, 12, 2, 12), -200, "BOOKNOOK"),
          MatchingFixture.row(DateTime(2026, 12, 13, 12), -300, "ZIPRIDE"),
        ]));

    test("so its payments and those of the notifications have no posting state", () async {
      ScanSession s = twoWeeks();
      expect(s.outcome.gaps, 0);
      expect((await import(s)).inserted, 14);
      List<ExternalImport> imports = await (f.db.select(f.db.externalImports)
            ..where((i) => i.externalSourceFk.equals(source.externalSourcePk)))
          .get();
      expect(imports.single.complete, false);
      expect(await completePeriodsOf(f.db, f.accountPk), isEmpty);
      expect(await states(), isEmpty);
      ReviewQueue queue = await loadReviewQueue(f.db, (await f.db.externalAccountsDao.getAccount(f.accountPk))!);
      expect(queue.conflicts, isEmpty);
    });

    test("and a complete statement over the same days sets the states by itself", () async {
      await import(twoWeeks());
      await completeStatement();
      Map<String, PostingState> found = await states();
      expect(found["BOOKNOOK"], PostingState.notConfirmed);
      expect(found["Shop 1"], PostingState.notConfirmed);
      expect(found["ZIPRIDE"], PostingState.awaiting);
      expect(found["Shop 14"], PostingState.awaiting);
      expect(found, hasLength(16));
    });

    test("even when a stored import says that it is complete", () async {
      for (ExternalSource s in [source, f.notifications]) {
        await ExternalImporter(f.db).apply(ExternalImportRequest(
          accountPk: f.accountPk,
          sourcePk: s.externalSourcePk,
          rows: [MatchingFixture.row(DateTime(2026, 12, 3, 12), -7, "CAFE ${s.label}")],
          periodStart: DateTime(2026, 12, 1),
          periodEnd: DateTime(2026, 12, 14),
          complete: true,
        ));
      }
      expect(await completePeriodsOf(f.db, f.accountPk), isEmpty);
      expect(await states(), isEmpty);
    });

    test("so the balance check says that rows may be missing on the scanned days", () async {
      await import(twoWeeks());
      await f.db.externalAccountsDao.saveSourceBalance(
        accountPk: f.accountPk,
        sourcePk: source.externalSourcePk,
        type: ExternalBalanceType.appScreen,
        amount: -500,
        referenceDate: DateTime(2026, 12, 5, 10),
      );
      Future<BalanceCheckData> check() async => loadBalanceCheck(
            f.db,
            (await f.db.externalAccountsDao.getAccount(f.accountPk))!,
            now: DateTime(2026, 12, 14, 12),
          );
      BalanceCheckData scanned = await check();
      expect(scanned.input.periods, isEmpty);
      expect(scanned.check.kind, BalanceCheckKind.difference);
      expect(scanned.check.mayMissRows, isTrue);
      await completeStatement();
      expect((await check()).input.periods, hasLength(1));
    });
  });

  group("the days a list was read in full", () {
    DateTime d(int day) => DateTime(2026, 12, day);

    test("leave out the oldest and the newest, in either order", () {
      expect(scanReadDays([]), isEmpty);
      expect(scanReadDays([d(14)]), isEmpty);
      expect(scanReadDays([d(14), d(13)]), isEmpty);
      expect(scanReadDays([d(14), d(13), d(13), d(12)]), {d(13)});
      expect(scanReadDays([d(12), d(13), d(14)]), {d(13)});
    });

    test("include days without rows, across the end of a month", () {
      expect(scanReadDays([DateTime(2026, 12, 2), DateTime(2026, 11, 29)]),
          {DateTime(2026, 12, 1), DateTime(2026, 11, 30)});
    });

    test("leave out the days that a row without a day may belong to", () {
      expect(scanReadDays([d(14), d(13), null, d(13), d(12), d(11), d(10)]), {d(11)});
      expect(scanReadDays([d(14), null, d(11), d(10), d(9)]), {d(10)});
      expect(scanReadDays([null, d(14), d(13), d(12), d(11)]), {d(12)});
      expect(scanReadDays([d(14), d(13), d(12), d(11), null]), {d(13), d(12)});
    });
  });

  test("a scan that skipped rows deletes nothing", () async {
    await import(scan([
      [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
      ],
    ]));
    // Two disconnected screens: a fling skipped what lies between them.
    ScanSession flung = scan([
      [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Mega Image", "-30,00 RON"],
      ],
      [
        ["Ieri"],
        ["Kaufland", "-140,00 RON"],
        ["Bolt", "-20,00 RON"],
      ],
    ]);
    expect(flung.outcome.gaps, 1);
    ExternalImportResult r = await import(flung);
    expect(r.deleted, 0);
    expect((await rows()).map((x) => x.counterparty).toSet(),
        {"Cafe Luna", "Sushi Bar", "Mega Image", "Kaufland", "Bolt"});
  });

  test("saves the balance a screen showed as an app-screen balance", () async {
    await import(scan([
      [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
      ],
    ], header: ["Sold disponibil", "1.481,10 RON"]));
    List<ExternalBalance> balances = await balancesWithoutSlates(f.db);
    expect(balances.single.type, ExternalBalanceType.appScreen);
    expect(balances.single.amount, 1481.1);
    expect(balances.single.externalSourceFk, source.externalSourcePk);
  });

  test("a foreign-currency row keeps its original amount", () async {
    await import(scan([
      [
        ["Azi"],
        ["Hotel Alpen", "-12,00 EUR"],
        ["Cafe Luna", "-9,50 RON"],
      ],
    ]));
    ExternalSourceRow hotel = (await rows()).firstWhere((x) => x.counterparty == "Hotel Alpen");
    expect(hotel.originalAmount, -12);
    expect(hotel.originalCurrency, "eur");
  });

  group("templates", () {
    ScanTemplate template() => ScanTemplate(
          fields: {"amount": r"(?<amount>[\d.]+) (?<currency>[A-Z]{3})", "merchant": r"^(?<merchant>[^|]+?) \|"},
          decimalSeparator: ".",
        );

    test("are stored per app and version and found again", () async {
      await f.db.externalAccountsDao.setSourceConfig(
          source.externalSourcePk, "package", "ro.example.meridian");
      await f.db.externalAccountsDao.setSourceConfig(source.externalSourcePk, "appLabel", "Meridian Pay");
      source = (await f.db.externalAccountsDao.getSource(source.externalSourcePk))!;
      String pk = await useScanTemplate(f.db, source,
          template: template(), appVersion: "4.2.0", samples: [["Cafe", "9.50 RON"]]);
      source = (await f.db.externalAccountsDao.getSource(source.externalSourcePk))!;
      StoredScanTemplate? found = await scanTemplateOfSource(f.db, source);
      expect(found!.pk, pk);
      expect(found.appVersion, "4.2.0");
      expect(found.template.toJson()["fields"], template().toJson()["fields"]);
      ExternalParseTemplate row = (await f.db.externalAccountsDao.getTemplate(pk))!;
      expect(row.kind, ExternalTemplateKind.scan);
      expect(row.appPackage, "ro.example.meridian");
      expect(row.samples, contains("Cafe | 9.50 RON"));
      expect(row.origin, ExternalTemplateOrigin.gemini);
    });

    test("the newest template of the app is used when the config names none", () async {
      await f.db.externalAccountsDao.setSourceConfig(
          source.externalSourcePk, "package", "ro.example.meridian");
      source = (await f.db.externalAccountsDao.getSource(source.externalSourcePk))!;
      expect(await scanTemplateOfSource(f.db, source), isNull);
      await f.db.externalAccountsDao.saveScanTemplate(
        name: "Meridian",
        appPackage: "ro.example.meridian",
        definition: scanTemplateDefinition(template(), appVersion: "4.1.0"),
      );
      expect((await scanTemplateOfSource(f.db, source))!.appVersion, "4.1.0");
    });

    // Returns the scan source of `accountPk` as it is stored now, or of the test's account.
    Future<ExternalSource> sourceNow([String? accountPk]) =>
        f.db.externalAccountsDao.sourceOfKind(accountPk ?? f.accountPk, ExternalSourceKind.scan, label: "Scan");

    Future<String?> templateNow([String? accountPk]) async =>
        (await scanTemplateOfSource(f.db, await sourceNow(accountPk)))?.pk;

    Future<ExternalSource> readsMeridian([String? accountPk]) async {
      await f.db.externalAccountsDao
          .setSourceConfig((await sourceNow(accountPk)).externalSourcePk, "package", "ro.example.meridian");
      return sourceNow(accountPk);
    }

    Future<List<String>> storedTemplates() async => [
          for (ExternalParseTemplate row in await f.db.externalAccountsDao.scanTemplatesOf("ro.example.meridian"))
            row.externalParseTemplatePk,
        ];

    // Stores a template that no source names, as Cashcaval 7.1.1 left the earlier versions of one.
    Future<String> leftover() => f.db.externalAccountsDao.saveScanTemplate(
          name: "Meridian",
          appPackage: "ro.example.meridian",
          definition: scanTemplateDefinition(template(), appVersion: "4.0.0"),
        );

    Future<String> write(ExternalSource source, {String version = "4.2.0"}) => useScanTemplate(f.db, source,
        template: template(), appVersion: version, samples: const [], origin: ExternalTemplateOrigin.user);

    test("a removed template leaves none behind until the user saves one again", () async {
      await leftover();
      await leftover();
      String current = await write(await readsMeridian());
      expect(await templateNow(), current);

      await removeScanTemplate(f.db, await sourceNow());
      expect(await templateNow(), isNull);
      expect(await storedTemplates(), isEmpty);
      // A template of the app that comes later, such as from another device, isn't taken either.
      await leftover();
      expect(await templateNow(), isNull);

      String next = await write(await sourceNow(), version: "4.3.0");
      expect(await templateNow(), next);
      expect(await storedTemplates(), [next]);
    });

    test("saving a template again replaces it, and drops the ones that nothing reads with", () async {
      await leftover();
      String first = await write(await readsMeridian());
      expect(await storedTemplates(), [first]);
      String second = await write(await sourceNow(), version: "4.3.0");
      expect(second, first);
      expect(await storedTemplates(), [first]);
      expect((await scanTemplateOfSource(f.db, await sourceNow()))!.appVersion, "4.3.0");
    });

    test("removing a template leaves the ones that another account reads with", () async {
      Future<String> account(String name) async => (await f.db.externalAccountsDao.createAccount(
            walletPk: "card",
            currency: "ron",
            name: name,
            kind: ExternalAccountKind.card,
            matchFrom: DateTime(2026, 12, 1),
          ))
              .externalAccountPk;
      String other = await account("Other");
      String third = await account("Third");
      String mine = await write(await readsMeridian());
      String theirs = await write(await readsMeridian(other));
      expect(await storedTemplates(), unorderedEquals([mine, theirs]));

      await removeScanTemplate(f.db, await sourceNow());
      expect(await templateNow(), isNull);
      expect(await templateNow(other), theirs);
      expect(await storedTemplates(), [theirs]);

      // An account that never had a template of its own reads with the one of the app.
      await readsMeridian(third);
      expect(await templateNow(third), theirs);
      await removeScanTemplate(f.db, await sourceNow(other));
      expect(await templateNow(other), isNull);
      expect(await templateNow(third), theirs);
      await removeScanTemplate(f.db, await sourceNow(third));
      expect(await storedTemplates(), isEmpty);
    });

    test("a re-ask is offered only after an app update with many unparsed rows", () {
      StoredScanTemplate stored = StoredScanTemplate(pk: "t", template: template(), appVersion: "4.1.0");
      ScanSession bad = scan([
        [
          ["Azi"],
          ["A", "-1,00 RON"],
          ["B", "-2,00 RON"],
          ["C", "-3,00 RON"],
          ["Two", "1,00 RON", "2,00 RON"],
          ["Two", "3,00 RON", "2,00 RON"],
        ],
      ]);
      expect(offerScanTemplateRefresh(bad.outcome, stored, "4.2.0"), true);
      expect(offerScanTemplateRefresh(bad.outcome, stored, "4.1.0"), false);
      expect(offerScanTemplateRefresh(bad.outcome, null, "4.2.0"), false);
      expect(offerScanTemplate(bad.outcome), true);
    });

    test("a template is offered when no screen reads as a list and one looks like it", () {
      ScanOutcome read(List<ScanSnapshot> screens) {
        ScanSession session = ScanSession(context: testScanContext());
        screens.forEach(session.add);
        return session.outcome;
      }

      ScanSnapshot unreadable = describedScreen(2, [
        "Corner Shop paid 12.34 on 13 dec. 2026",
        "Books & Co paid 99.90 on 12 dec. 2026",
      ]);
      ScanOutcome none = read([pinPadScreen(1), unreadable]);
      expect(none.transactions, isEmpty);
      expect(none.rejected, isEmpty);
      expect(offerScanTemplate(none), true);
      expect(offerScanTemplate(read([pinPadScreen(1)])), false);
      // A list that reads needs no template, whatever the other screens show.
      expect(
          offerScanTemplate(read([
            unreadable,
            describedScreen(3, [
              "Corner Shop, -12.34 RON, 13 dec. 2026",
              "Books & Co, +99.90 RON, 12 dec. 2026",
            ]),
          ])),
          false);
    });
  });
}

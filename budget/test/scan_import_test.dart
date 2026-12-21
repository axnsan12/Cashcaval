import 'package:budget/database/externalEnums.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/scan/scanSession.dart';
import 'package:budget/struct/external/scan/scanSource.dart';
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:flutter_test/flutter_test.dart';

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

  test("a second scan replaces the source's rows on the days it covered", () async {
    await import(scan([
      [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
        ["Ieri"],
        ["Kaufland", "-140,00 RON"],
        ["Bolt", "-20,00 RON"],
      ],
    ]));
    // The second scan covers only today and no longer shows the sushi bar.
    ExternalImportResult r = await import(scan([
      [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Mega Image", "-30,00 RON"],
      ],
    ]));
    expect(r.deleted, 1);
    expect(r.inserted, 1);
    expect((await rows()).map((x) => x.counterparty).toSet(),
        {"Cafe Luna", "Mega Image", "Kaufland", "Bolt"});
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

  test("the preview counts the rows that the import replaces", () async {
    await import(scan([
      [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
        ["Ieri"],
        ["Kaufland", "-140,00 RON"],
      ],
    ]));
    ScanPreview preview = await previewScan(f.db,
        account: f.account,
        source: source,
        outcome: scan([
          [
            ["Azi"],
            ["Cafe Luna", "-9,50 RON"],
            ["Mega Image", "-30,00 RON"],
          ],
        ]).outcome);
    expect(preview.replacedRows, 2);
  });

  test("saves the balance a screen showed as an app-screen balance", () async {
    await import(scan([
      [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Sushi Bar", "-61,00 RON"],
      ],
    ], header: ["Sold disponibil", "1.481,10 RON"]));
    List<ExternalBalance> balances = await (f.db.select(f.db.externalBalances)).get();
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
  });
}

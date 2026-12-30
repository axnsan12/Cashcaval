import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart' show splitExternalSources;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/manualMerge.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/passing_time.dart';
import 'helpers/sync_harness.dart';

// Merges by hand on several devices (EA-71, docs/features/external-accounts.md §7.2.5): the merged transaction and the
// picked title reach every device, stay after an import on any of them, and an import that ran at the same time as the
// merge leaves no second row. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory folder;
  late FakeRemote remote;
  late Device phone;
  late Device laptop;
  late String accountPk;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  ParsedRow row(String merchant) => ParsedRow(
        eventDate: DateTime(2026, 12, 3),
        bookingDate: DateTime(2026, 12, 3),
        amount: -500,
        counterparty: merchant,
        lineText: merchant,
        sourceId: merchant,
      );

  Future<void> importInto(Device device, ExternalSourceKind kind, List<ParsedRow> rows) async {
    await letTimePass([phone.db, laptop.db], remote: remote);
    global.database = device.db;
    ExternalSource source = (await device.db.externalAccountsDao.getSources(accountPk))
        .firstWhere((s) => s.kind == kind);
    bool statement = kind == ExternalSourceKind.statement;
    await ExternalImporter(device.db).apply(ExternalImportRequest(
      accountPk: accountPk,
      sourcePk: source.externalSourcePk,
      rows: rows,
      periodStart: statement ? DateTime(2026, 12, 1) : null,
      periodEnd: statement ? DateTime(2026, 12, 19) : null,
      complete: statement,
    ));
    await runMatchingForAll(device.db);
  }

  Future<List<ExternalTransaction>> on(Device device) =>
      device.db.select(device.db.externalTransactions).get();

  // Merges everything on a device under the title of the row that `title` names.
  Future<ManualMerge> mergeOn(Device device, String title) async {
    await letTimePass([phone.db, laptop.db], remote: remote);
    global.database = device.db;
    List<ExternalTransaction> all = await on(device);
    return (await mergeExternals(
      device.db,
      [for (ExternalTransaction x in all) x.externalTransactionPk],
      primaryPk: all.firstWhere((x) => x.counterparty == title).externalTransactionPk,
    ))!;
  }

  // Exchanges twice, and then checks that both devices hold the same and that a third exchange changes nothing.
  Future<void> exchange() async {
    for (int i = 0; i < 2; i++) {
      await phone.sync(remote);
      await laptop.sync(remote);
    }
    expect(await laptop.content(), await phone.content());
    for (Device device in [phone, laptop]) {
      SyncResult result = await device.sync(remote);
      expect((result.appliedChanges, result.uploaded), (0, false), reason: device.name);
    }
  }

  // Checks that both devices hold one external transaction with this title and this many source rows.
  Future<void> expectOne(String title, int rows) async {
    for (Device device in [phone, laptop]) {
      ExternalTransaction x = (await on(device)).single;
      expect(x.counterparty, title, reason: device.name);
      List<ExternalSourceRow> own = await device.db.select(device.db.externalSourceRows).get();
      expect(own, hasLength(rows), reason: device.name);
      expect({for (ExternalSourceRow r in own) r.externalTransactionFk}, {x.externalTransactionPk},
          reason: device.name);
    }
  }

  setUp(() async {
    folder = Directory.systemTemp.createTempSync("manual_merge");
    remote = FakeRemote(DateTime.now);
    phone = Device("phone", folder);
    laptop = Device("laptop", folder);
    global.database = phone.db;
    accountPk = (await phone.db.externalAccountsDao.createAccount(
      walletPk: "0",
      currency: "ron",
      name: "Northbank card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 11, 1),
    ))
        .externalAccountPk;
    for (ExternalSourceKind kind in ExternalSourceKind.values) {
      await phone.db.externalAccountsDao.sourceOfKind(accountPk, kind, label: kind.name);
    }
    await importInto(phone, ExternalSourceKind.psd2, [row("ANA MARIN")]);
    await importInto(phone, ExternalSourceKind.scan, [row("Credit Refund")]);
    await exchange();
    expect(await on(laptop), hasLength(2));
  });
  tearDown(() async {
    await phone.db.close();
    await laptop.db.close();
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      print("Could not remove ${folder.path}: $e");
    }
  });

  for (String title in ["ANA MARIN", "Credit Refund"]) {
    test("the title $title reaches the other device and stays after an import there", () async {
      await mergeOn(phone, title);
      await exchange();
      await expectOne(title, 2);
      await importInto(laptop, ExternalSourceKind.statement, [row("ANA MARIN TRANSFER")]);
      await exchange();
      await expectOne(title, 3);
    });

    test("a statement that names $title, imported while the phone merges, joins the merged one", () async {
      await mergeOn(phone, "ANA MARIN");
      await importInto(laptop, ExternalSourceKind.statement, [row(title)]);
      await exchange();
      await expectOne("ANA MARIN", 3);
    });

    test("a merge after the other device read a statement that names $title leaves no row behind", () async {
      await importInto(laptop, ExternalSourceKind.statement, [row(title)]);
      await mergeOn(phone, "ANA MARIN");
      await exchange();
      await expectOne("ANA MARIN", 3);
    });
  }

  test("two devices that pick different titles come to the later one", () async {
    await mergeOn(phone, "ANA MARIN");
    await mergeOn(laptop, "Credit Refund");
    await exchange();
    await expectOne("Credit Refund", 2);
  });

  for (bool syncedFirst in [true, false]) {
    test("a split stays when the other device imports ${syncedFirst ? "after" : "before"} it hears of it", () async {
      await mergeOn(phone, "ANA MARIN");
      await exchange();
      await letTimePass([phone.db, laptop.db], remote: remote);
      global.database = laptop.db;
      ExternalSource scan = (await laptop.db.externalAccountsDao.getSources(accountPk))
          .firstWhere((s) => s.kind == ExternalSourceKind.scan);
      ExternalSourceRow scanned = (await laptop.db.select(laptop.db.externalSourceRows).get())
          .firstWhere((r) => r.externalSourceFk == scan.externalSourcePk);
      await splitExternalSources(laptop.db, scanned.externalTransactionFk!, {scanned.externalSourceRowPk});
      if (syncedFirst) await exchange();
      await importInto(phone, ExternalSourceKind.statement, [row("ANA MARIN")]);
      await exchange();
      for (Device device in [phone, laptop]) {
        expect([for (ExternalTransaction x in await on(device)) x.counterparty],
            unorderedEquals(["ANA MARIN", "Credit Refund"]), reason: device.name);
      }
    });
  }

  test("Undo after a sync brings both rows back on both devices", () async {
    ManualMerge merge = await mergeOn(phone, "ANA MARIN");
    await exchange();
    await expectOne("ANA MARIN", 2);
    await letTimePass([phone.db, laptop.db], remote: remote);
    global.database = phone.db;
    await undoManualMerge(phone.db, merge);
    await exchange();
    for (Device device in [phone, laptop]) {
      expect({for (ExternalTransaction x in await on(device)) x.counterparty}, {"ANA MARIN", "Credit Refund"},
          reason: device.name);
    }
  });
}

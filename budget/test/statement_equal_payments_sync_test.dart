import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/passing_time.dart';
import 'helpers/sync_harness.dart';

// Two card statements that follow one another, each with a tram ticket of the same day, imported on two devices before
// they sync (docs/features/external-accounts.md §7.3). Data is invented.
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

  setUp(() async {
    folder = Directory.systemTemp.createTempSync("equal_payments");
    remote = FakeRemote(DateTime.now);
    phone = Device("phone", folder);
    laptop = Device("laptop", folder);
    global.database = phone.db;
    accountPk = (await phone.db.externalAccountsDao.createAccount(
      walletPk: "0",
      currency: "ron",
      name: "Northbank card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10, 1),
    ))
        .externalAccountPk;
    await phone.db.externalAccountsDao.sourceOfKind(accountPk, ExternalSourceKind.statement, label: "Statements");
    await exchange();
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

  ParsedRow row(int month, int day, double amount, String text, int line) => ParsedRow(
        eventDate: DateTime(2026, month, day),
        amount: amount,
        counterparty: text,
        lineText: text,
        raw: {"line": line},
        parserVersion: "btDirect@1",
      );

  Future<void> import(Device device, List<ParsedRow> rows, DateTime start, DateTime end, double opening) async {
    await letTimePass([phone.db, laptop.db], remote: remote);
    global.database = device.db;
    ExternalSource source = (await device.db.externalAccountsDao.getSources(accountPk)).single;
    await ExternalImporter(device.db).apply(ExternalImportRequest(
      accountPk: accountPk,
      sourcePk: source.externalSourcePk,
      rows: rows,
      periodStart: start,
      periodEnd: end,
      complete: true,
      totals: ImportTotals(
        openingBalance: opening,
        closingBalance: rows.fold(opening, (sum, row) => sum! + row.amount!),
        check: ExternalTotalsCheck.passed,
      ),
    ));
  }

  Future<void> october(Device device) => import(device, [row(10, 6, -20, "Bakery", 1), row(11, 4, -3, "Tram", 2)],
      DateTime(2026, 10, 6), DateTime(2026, 11, 5), -100);
  Future<void> november(Device device) => import(device, [row(11, 4, -3, "Tram", 11), row(11, 18, -79.5, "Market", 12)],
      DateTime(2026, 11, 6), DateTime(2026, 12, 5), -123);

  // Checks that both devices count both tickets, once each.
  Future<void> expectTwoTickets() async {
    for (Device device in [phone, laptop]) {
      List<ExternalTransaction> all = await device.db.select(device.db.externalTransactions).get();
      expect([for (ExternalTransaction x in all) if (x.counterparty == "Tram") x.amount], [-3, -3],
          reason: device.name);
      expect(all, hasLength(4), reason: device.name);
    }
  }

  test("each device imports one of them", () async {
    await october(phone);
    await november(laptop);
    await exchange();
    await expectTwoTickets();
  });

  for (bool octoberFirst in [true, false]) {
    test("the laptop has only the later one, and the phone imports ${octoberFirst ? "it last" : "it first"}", () async {
      await november(laptop);
      if (octoberFirst) await october(phone);
      await november(phone);
      if (!octoberFirst) await october(phone);
      await exchange();
      await expectTwoTickets();
      // Neither device takes a ticket for a third one when the statements are uploaded again.
      await october(phone);
      await november(laptop);
      await october(laptop);
      await exchange();
      await expectTwoTickets();
    });
  }
}

import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/editExternal.dart';
import 'package:budget/struct/external/editedValues.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/passing_time.dart';
import 'helpers/sync_harness.dart';

// Edits of external transactions on several devices (EA-72, docs/features/external-accounts.md §7.2.6): an edit and its
// way back reach every device, stay after an import on any of them, and what a device without them writes is put
// right. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory folder;
  late FakeRemote remote;
  late Device phone;
  late Device laptop;
  late ExternalAccount account;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  ParsedRow row(double amount) => ParsedRow(
        eventDate: DateTime(2026, 12, 3),
        bookingDate: DateTime(2026, 12, 3),
        amount: amount,
        counterparty: "TUDOR SAVA",
        lineText: "TUDOR SAVA $amount",
        sourceId: "TUDOR SAVA $amount",
      );

  Future<void> importInto(Device device, ExternalSourceKind kind, List<ParsedRow> rows) async {
    await letTimePass([phone.db, laptop.db], remote: remote);
    global.database = device.db;
    ExternalSource source = (await device.db.externalAccountsDao.getSources(account.externalAccountPk))
        .firstWhere((s) => s.kind == kind);
    bool statement = kind == ExternalSourceKind.statement;
    await ExternalImporter(device.db).apply(ExternalImportRequest(
      accountPk: account.externalAccountPk,
      sourcePk: source.externalSourcePk,
      rows: rows,
      periodStart: statement ? DateTime(2026, 12, 1) : null,
      periodEnd: statement ? DateTime(2026, 12, 19) : null,
      complete: statement,
      readDays: {if (kind == ExternalSourceKind.scan) DateTime(2026, 12, 3)},
    ));
    await runMatchingForAll(device.db);
  }

  Future<List<ExternalTransaction>> on(Device device) =>
      device.db.select(device.db.externalTransactions).get();

  Future<void> editOn(Device device, EditedValues edits) async {
    await letTimePass([phone.db, laptop.db], remote: remote);
    global.database = device.db;
    await storeEdits(device.db, account, (await on(device)).first.externalTransactionPk, edits);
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

  // Checks that both devices hold one external transaction with this amount, name and number of source rows.
  Future<void> expectOne(double amount, String name, int rows) async {
    for (Device device in [phone, laptop]) {
      ExternalTransaction x = (await on(device)).single;
      expect((x.amount, x.displayName), (amount, name), reason: device.name);
      expect(await device.db.select(device.db.externalSourceRows).get(), hasLength(rows), reason: device.name);
    }
  }

  const EditedValues edits = EditedValues(amount: 50, name: "Tudor");

  setUp(() async {
    folder = Directory.systemTemp.createTempSync("external_edit");
    remote = FakeRemote(DateTime.now);
    phone = Device("phone", folder);
    laptop = Device("laptop", folder);
    global.database = phone.db;
    account = await phone.db.externalAccountsDao.createAccount(
      walletPk: "0",
      currency: "ron",
      name: "Northbank card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 11, 1),
    );
    for (ExternalSourceKind kind in ExternalSourceKind.values) {
      await phone.db.externalAccountsDao.sourceOfKind(account.externalAccountPk, kind, label: kind.name);
    }
    await importInto(phone, ExternalSourceKind.scan, [row(-50)]);
    await exchange();
    await expectOne(-50, "Tudor Sava", 1);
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

  test("an edit and its way back reach the other device", () async {
    await editOn(phone, edits);
    await exchange();
    await expectOne(50, "Tudor", 1);
    await editOn(laptop, EditedValues.none);
    await exchange();
    await expectOne(-50, "Tudor Sava", 1);
  });

  for (double reported in [50, -50]) {
    test("a statement with $reported, imported on the other device, joins the edited one", () async {
      await editOn(phone, edits);
      await exchange();
      await importInto(laptop, ExternalSourceKind.statement, [row(reported)]);
      await importInto(laptop, ExternalSourceKind.scan, [row(-50)]);
      await exchange();
      await expectOne(50, "Tudor", 2);
    });
  }

  test("a statement with the right sign, imported before the edit arrives, joins it", () async {
    await importInto(laptop, ExternalSourceKind.statement, [row(50)]);
    await editOn(phone, edits);
    await exchange();
    await expectOne(50, "Tudor", 2);
  });

  test("the later one of two edits counts on both devices", () async {
    await editOn(phone, edits);
    await editOn(laptop, const EditedValues(amount: -45));
    await exchange();
    await expectOne(-45, "Tudor Sava", 1);
  });

  test("the values that a device without the edits writes are put right", () async {
    await editOn(phone, edits);
    await exchange();
    // Cashcaval 7.3.0 works the values out from the source rows alone. It leaves the decision as it is.
    await letTimePass([phone.db, laptop.db], remote: remote);
    await (laptop.db.update(laptop.db.externalTransactions)).write(ExternalTransactionsCompanion(
      amount: const Value(-50),
      displayName: const Value("Tudor Sava"),
      dateTimeModified: Value(DateTime.now()),
    ));
    await exchange();
    await expectOne(50, "Tudor", 1);
  });
}

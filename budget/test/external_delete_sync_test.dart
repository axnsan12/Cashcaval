import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/deletedRows.dart';
import 'package:budget/struct/external/deletion.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/passing_time.dart';
import 'helpers/sync_harness.dart';

// A deleted external transaction stays deleted on every device, whichever of them syncs first
// (docs/features/external-accounts.md §7.9.6). Data is invented.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  late Directory folder;
  late DateTime now;
  late FakeRemote remote;
  late Device phone;
  late Device tablet;
  late String accountPk;

  Future<void> sync(Device device) async {
    global.database = device.db;
    await device.sync(remote, clock: () => now);
    now = now.add(const Duration(minutes: 1));
  }

  Future<void> import(Device device, ExternalSourceKind kind, List<ParsedRow> rows) async {
    global.database = device.db;
    ExternalSource source = (await device.db.externalAccountsDao.getSources(accountPk)).firstWhere((s) => s.kind == kind);
    await ExternalImporter(device.db).apply(ExternalImportRequest(
      accountPk: accountPk,
      sourcePk: source.externalSourcePk,
      rows: rows,
      periodStart: kind == ExternalSourceKind.notification ? null : DateTime(2026, 12, 1),
      periodEnd: kind == ExternalSourceKind.notification ? null : DateTime(2026, 12, 20),
    ));
  }

  ParsedRow row(int day, double amount, String name, String id) => ParsedRow(
      eventDate: DateTime(2026, 12, day),
      bookingDate: DateTime(2026, 12, day),
      amount: amount,
      counterparty: name,
      lineText: name,
      sourceId: id);

  Future<void> remove(Device device) async {
    global.database = device.db;
    String pk = (await device.db.select(device.db.externalTransactions).get())
        .singleWhere((x) => x.amount == -50)
        .externalTransactionPk;
    await deleteExternals(device.db, await planExternalDelete(device.db, [pk]));
  }

  // The amounts that a device lists, and those that it has as deleted.
  Future<String> held(Device device) async {
    global.database = device.db;
    Set<String> gone = {
      for (ExternalMatchDecision d in await device.db.externalAccountsDao.deletionsOf(accountPk).get())
        d.externalTransactionFk,
    };
    List<ExternalTransaction> all = await device.db.select(device.db.externalTransactions).get();
    List<double?> of(bool deleted) =>
        [for (ExternalTransaction x in all) if (gone.contains(x.externalTransactionPk) == deleted) x.amount]
          ..sort((a, b) => a!.compareTo(b!));
    return "${of(false)} without ${of(true)}";
  }

  setUp(() async {
    folder = Directory.systemTemp.createTempSync('cashcaval-delete-sync');
    now = DateTime(2026, 12, 20, 10);
    remote = FakeRemote(() => now);
    phone = Device("phone", folder);
    tablet = Device("tablet", folder);
    global.database = phone.db;
    accountPk = (await phone.db.externalAccountsDao.createAccount(
      walletPk: "0",
      currency: "ron",
      name: "Northbank card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10, 1),
    )).externalAccountPk;
    for (ExternalSourceKind kind in [
      ExternalSourceKind.psd2,
      ExternalSourceKind.statement,
      ExternalSourceKind.notification,
    ]) {
      await phone.db.externalAccountsDao.sourceOfKind(accountPk, kind, label: kind.name);
    }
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

  final List<ParsedRow> Function() bankRows = () => [row(12, -50, "SOFA STORE", "rate"), row(15, -20, "KIOSK", "k")];

  for (bool phoneFirst in [true, false]) {
    List<Device> order() => phoneFirst ? [phone, tablet, phone, tablet] : [tablet, phone, tablet, phone];
    String first = phoneFirst ? "the deletion" : "the other device";

    Future<void> syncAll() async {
      for (Device device in order()) {
        await sync(device);
      }
      for (Device device in [phone, tablet]) {
        expect(await held(device), "[-20.0] without [-50.0]", reason: device.name);
        expect(await repairExternalAccounts(device.db), isFalse);
      }
    }

    test("while another device updates the row and adds its statement, with $first first", () async {
      await import(phone, ExternalSourceKind.psd2, bankRows());
      await sync(phone);
      await sync(tablet);
      await remove(phone);
      await import(tablet, ExternalSourceKind.psd2, [row(12, -50, "SOFA STORE 2/12", "rate"), bankRows().last]);
      await import(tablet, ExternalSourceKind.statement, bankRows());
      await syncAll();
      // The next import of either device changes nothing.
      for (Device device in [phone, tablet]) {
        await import(device, ExternalSourceKind.psd2, bankRows());
        await import(device, ExternalSourceKind.statement, bankRows());
      }
      await syncAll();
    });

    for (bool phoneOlder in [true, false]) {
      test("when both read the bank before they synced, the ${phoneOlder ? "phone" : "tablet"} earlier, with $first first",
          () async {
        await sync(phone);
        await sync(tablet);
        for (Device device in phoneOlder ? [phone, tablet] : [tablet, phone]) {
          await import(device, ExternalSourceKind.psd2, bankRows());
          await letTimePass([phone.db, tablet.db]);
        }
        // The phone has another source of the payment too, so its transaction outlives the row that is stored twice.
        await import(phone, ExternalSourceKind.notification, [row(12, -50, "SOFA STORE", "n")]);
        await remove(phone);
        await syncAll();
      });
    }

    test("a restore on one device reaches the other, with $first first", () async {
      await import(phone, ExternalSourceKind.psd2, bankRows());
      await remove(phone);
      await sync(phone);
      await sync(tablet);
      expect(await held(tablet), "[-20.0] without [-50.0]");
      global.database = tablet.db;
      String pk = (await tablet.db.externalAccountsDao.deletionsOf(accountPk).get()).single.externalTransactionFk;
      expect(deletedAtOf(await tablet.db.externalAccountsDao.decisionOf(pk)), isNotNull);
      await restoreDeleted(tablet.db, [pk]);
      for (Device device in order()) {
        await sync(device);
      }
      for (Device device in [phone, tablet]) {
        expect(await held(device), "[-50.0, -20.0] without []", reason: device.name);
      }
    });
  }
}

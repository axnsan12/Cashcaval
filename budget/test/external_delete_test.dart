import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/deletion.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/slate_fixture.dart' show bankListsSince;
import 'helpers/sync_harness.dart';

// Deleting external transactions for good (docs/features/external-accounts.md §7.9.6): what the sheet
// says before, what goes, and what a source that reports the row again brings back. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  DateTime day(int d, [int hour = 12, int minute = 0]) => DateTime(2026, 12, d, hour, minute);

  group("on one device", () {
    late MatchingFixture f;
    setUp(() async {
      f = MatchingFixture();
      await f.setUp(matchFrom: DateTime(2026, 11, 1));
    });
    tearDown(() => f.db.close());

    Future<ExternalTransaction> rowOf(double amount) async =>
        (await f.db.select(f.db.externalTransactions).get()).firstWhere((x) => x.amount == amount);
    Future<List<Object>> leftOf(String pk) async => [
          ...(await f.db.select(f.db.externalTransactions).get())
              .where((x) => x.externalTransactionPk == pk),
          ...(await f.db.select(f.db.externalSourceRows).get())
              .where((r) => r.externalTransactionFk == pk),
          ...(await f.db.select(f.db.externalMatches).get())
              .where((m) => m.externalTransactionFk == pk),
          ...(await f.db.select(f.db.externalMatchDecisions).get())
              .where((d) => d.externalTransactionFk == pk),
        ];
    Future<void> read(double amount, DateTime at) => f.db.externalAccountsDao
        .saveReading(accountPk: f.accountPk, amount: amount, referenceDate: at);
    Future<BalanceCheckData> check() async => loadBalanceCheck(
        f.db, (await f.db.externalAccountsDao.getAccount(f.accountPk))!,
        now: day(20));

    test("removes the row, what sources said, its match and its decision, with delete logs", () async {
      await f.notify([MatchingFixture.row(day(5), -23.40, "ZIPRIDE")]);
      await f.cashcaval("ride", "ZipRide", -23.40, day(5));
      await f.run();
      ExternalTransaction x = await rowOf(-23.40);
      String pk = x.externalTransactionPk;
      ExternalSourceRow row = (await f.db.select(f.db.externalSourceRows).get()).single;

      ExternalDeletePlan plan = await planExternalDelete(f.db, [pk]);
      expect(plan.links.single.entry.name, "ZipRide");
      expect(plan.links.single.others, 0);
      expect(plan.links.single.addedFromRow, isFalse);
      await deleteExternals(f.db, plan);
      expect(await leftOf(pk), isEmpty);
      expect(await f.db.tryGetTransactionFromPk("ride"), isNotNull);
      List<(DeleteLogType, String)> logs = [
        for (DeleteLog l in await f.db.select(f.db.deleteLogs).get()) (l.type, l.entryPk),
      ];
      expect(logs, containsAll([
        (DeleteLogType.ExternalTransaction, pk),
        (DeleteLogType.ExternalSourceRow, row.externalSourceRowPk),
      ]));
      expect(logs.where((l) => l.$1 == DeleteLogType.Transaction), isEmpty);

      // The same payment reported again is a new row, and takes the entry that is free now.
      await f.notify([MatchingFixture.row(day(5), -23.40, "ZIPRIDE")]);
      await f.run();
      ExternalTransaction back = await rowOf(-23.40);
      expect(back.externalTransactionPk, isNot(pk));
      expect((await check()).linkState.links[back.externalTransactionPk]?.key, "t:ride");
    });

    test("deletes the Cashcaval transaction too when asked", () async {
      await f.notify([MatchingFixture.row(day(5), -23.40, "ZIPRIDE")]);
      await f.cashcaval("ride", "ZipRide", -23.40, day(5));
      await f.run();
      ExternalDeletePlan plan =
          await planExternalDelete(f.db, [(await rowOf(-23.40)).externalTransactionPk]);
      await deleteExternals(f.db, plan, entries: true);
      expect(await f.db.tryGetTransactionFromPk("ride"), isNull);
    });

    test("names the other rows that are linked to the same transaction", () async {
      await f.notify([
        MatchingFixture.row(day(5), 10, "INTEREST"),
        MatchingFixture.row(day(5), -1.50, "INTEREST TAX"),
      ]);
      await f.cashcaval("interest", "Interest", 8.50, day(5));
      List<String> pks = [
        (await rowOf(10)).externalTransactionPk,
        (await rowOf(-1.50)).externalTransactionPk,
      ];
      for (String pk in pks) {
        await f.db.into(f.db.externalMatchDecisions).insertOnConflictUpdate(
              ExternalMatchDecisionsCompanion.insert(
                externalTransactionFk: pk,
                externalAccountFk: f.accountPk,
                kind: ExternalDecisionKind.confirmed,
                entryRef: Value(CashcavalEntryRef(transactionPk: "interest")),
              ),
            );
      }
      expect((await planExternalDelete(f.db, [pks.first])).links.single.others, 1);
      expect((await planExternalDelete(f.db, pks)).links.single.others, 0);
    });

    test("says what happens to the balance after the row", () async {
      await bankListsSince(f.db, f.accountPk, DateTime(2026, 11, 1), to: day(31));
      await read(-100, day(1, 9));
      await f.notify([
        MatchingFixture.row(day(4), -20, "FRESHMART"),
        MatchingFixture.row(day(5), -9.50, "CAFE LUNA"),
        MatchingFixture.row(day(12), -7, "KIOSK"),
      ]);
      await read(-120, day(10, 9));
      await read(-127, day(14, 9));
      Future<List<(DateTime, double)>> effects(double amount) async => [
            for (DeletedLineEffect e in (await planExternalDelete(
                    f.db, [(await rowOf(amount)).externalTransactionPk]))
                .effects)
              (e.row.referenceDate, e.gapAfter),
          ];
      // The café is the extra row: without it the reading of Dec 10 matches.
      expect(await effects(-9.50), [(day(10, 9), 0)]);
      expect(await effects(-20), [(day(10, 9), 10.50)]);
      expect(await effects(-7), [(day(14, 9), 7.0)]);
      // Nothing checks a row before Match from, or one newer than the last balance.
      await f.notify([MatchingFixture.row(day(18), -3, "BAKERY")]);
      expect(await effects(-3), isEmpty);
    });

    test("says which rows the bank connection reports again", () async {
      ExternalSource bank = await f.db.externalAccountsDao
          .sourceOfKind(f.accountPk, ExternalSourceKind.psd2, label: "Bank");
      ParsedRow booked(int d, double amount) => ParsedRow(
            eventDate: DateTime(2026, 12, d),
            bookingDate: DateTime(2026, 12, d),
            amount: amount,
            counterparty: "SHOP $d",
            sourceId: "b$d",
          );
      List<ParsedRow> rows = [booked(2, -2), booked(8, -8), booked(18, -18)];
      Future<void> fetch(List<ParsedRow> rows) => ExternalImporter(f.db).apply(
          ExternalImportRequest(accountPk: f.accountPk, sourcePk: bank.externalSourcePk, rows: rows));
      await fetch(rows);
      Future<int> returning(double amount) async =>
          (await planExternalDelete(f.db, [(await rowOf(amount)).externalTransactionPk])).returning;
      // The next update starts 10 days before the newest booked row.
      expect(await returning(-2), 0);
      expect(await returning(-8), 1);
      expect(await returning(-18), 1);

      String pk = (await rowOf(-8)).externalTransactionPk;
      await deleteExternals(f.db, await planExternalDelete(f.db, [pk]));
      await fetch(rows);
      expect((await f.db.select(f.db.externalTransactions).get()).where((x) => x.amount == -8),
          hasLength(1));
    });

    test("rows that were marked void count in no balance", () async {
      await read(-100, day(1, 9));
      await f.notify([
        MatchingFixture.row(day(4), -20, "FRESHMART"),
        MatchingFixture.row(day(5), -9.50, "CAFE LUNA"),
      ]);
      await read(-120, day(10, 9));
      expect((await check()).reconciler.lines.last!.status, BalanceLineStatus.differs);
      String pk = (await rowOf(-9.50)).externalTransactionPk;
      await ignoreExternal(f.db, pk, note: "a reason");
      expect((await check()).reconciler.lines.last!.status, BalanceLineStatus.differs);
      await ignoreExternal(f.db, pk, note: voidDecisionNote);
      expect((await check()).reconciler.lines.last!.status, BalanceLineStatus.matches);
      expect(await f.db.externalAccountsDao.getTransaction(pk), isNotNull);
    });
  });

  test("a deletion reaches the other device, and the row doesn't come back from it", () async {
    Directory folder = Directory.systemTemp.createTempSync('cashcaval-delete');
    addTearDown(() {
      try {
        folder.deleteSync(recursive: true);
      } on FileSystemException catch (e) {
        print("Could not remove ${folder.path}: $e");
      }
    });
    DateTime now = DateTime(2026, 12, 14, 10);
    FakeRemote remote = FakeRemote(() => now);
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    Future<void> sync(Device device) async {
      global.database = device.db;
      await device.sync(remote, clock: () => now);
      now = now.add(const Duration(minutes: 1));
    }

    global.database = a.db;
    ExternalAccount account = await a.db.externalAccountsDao.createAccount(
      walletPk: "0",
      currency: "ron",
      name: "Northbank card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10, 1),
    );
    ExternalSource source = await a.db.externalAccountsDao
        .sourceOfKind(account.externalAccountPk, ExternalSourceKind.notification, label: "N");
    await ExternalImporter(a.db).apply(ExternalImportRequest(
      accountPk: account.externalAccountPk,
      sourcePk: source.externalSourcePk,
      rows: [
        for (int i = 1; i <= 2; i++)
          ParsedRow(
            eventDate: DateTime(2026, 12, 13, 18, 40 + i),
            eventTimeKnown: true,
            status: ExternalRowStatus.pending,
            amount: -23.4 * i,
            counterparty: "ZIPRIDE",
            sourceId: "n:$i",
          ),
      ],
    ));
    await sync(a);
    await sync(b);
    expect(await b.db.select(b.db.externalTransactions).get(), hasLength(2));

    global.database = a.db;
    String pk = (await a.db.select(a.db.externalTransactions).get())
        .firstWhere((x) => x.amount == -23.4)
        .externalTransactionPk;
    await deleteExternals(a.db, await planExternalDelete(a.db, [pk]));
    for (Device device in [a, b, a, b]) {
      await sync(device);
    }
    for (Device device in [a, b]) {
      expect((await device.db.select(device.db.externalTransactions).get()).single.amount, -46.8);
      expect(await device.db.select(device.db.externalSourceRows).get(), hasLength(1));
      await device.db.close();
    }
  });
}

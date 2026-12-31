import 'dart:io';

import 'package:budget/database/searchFunctions.dart' show registerSearchFunctions;
import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/deletion.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/throwaway_database.dart';

// A deleted external transaction counts nowhere, and stays away when a source reports it again
// (docs/features/external-accounts.md §7.9.6). Data is invented.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  late MatchingFixture f;
  late ExternalSource bank;
  setUp(() async {
    f = MatchingFixture();
    await f.setUp(matchFrom: DateTime(2026, 11, 1));
    bank = await f.db.externalAccountsDao.sourceOfKind(f.accountPk, ExternalSourceKind.psd2, label: "Bank");
  });
  tearDown(() => f.db.close());

  DateTime day(int d, {int month = 12}) => DateTime(2026, month, d);
  ParsedRow booked(DateTime date, double amount, String name, String id) => ParsedRow(
      eventDate: date, bookingDate: date, amount: amount, counterparty: name, sourceId: id);
  Future<void> update(List<ParsedRow> rows, DateTime from) => ExternalImporter(f.db).apply(ExternalImportRequest(
      accountPk: f.accountPk, sourcePk: bank.externalSourcePk, rows: rows, periodStart: from, periodEnd: day(20)));
  Future<void> reports(double amount, DateTime at) => f.db.externalAccountsDao.saveSourceBalance(
      accountPk: f.accountPk,
      sourcePk: bank.externalSourcePk,
      type: ExternalBalanceType.closingBooked,
      amount: amount,
      referenceDate: at);
  Future<List<BalanceLineStatus>> lines() async => [
        for (BalanceLine line in (await loadBalanceCheck(f.db, f.account, now: day(20))).reconciler.lines.lines)
          line.status,
      ];
  Future<String> keyOf(double amount) async => (await f.db.select(f.db.externalTransactions).get())
      .singleWhere((x) => x.amount == amount)
      .externalTransactionPk;

  test("an installment that the balance has held since the purchase", () async {
    List<ParsedRow> december = [
      booked(day(10), -45, "BAKERY", "b"),
      booked(day(12), -50, "SOFA STORE 2/12", "rate2"),
      booked(day(15), -20, "KIOSK", "k"),
    ];
    await update([booked(day(20, month: 11), -600, "SOFA STORE", "sofa"), ...december], day(1, month: 11));
    await reports(-600, day(20, month: 11));
    await reports(-645, day(13));
    await reports(-665, day(16));
    expect(await lines(), contains(BalanceLineStatus.differs));
    await f.cashcaval("sofa", "Sofa", -600, day(20, month: 11));
    await f.cashcaval("bakery", "Bakery", -45, day(10));
    await f.cashcaval("kiosk", "Kiosk", -20, day(15));
    Future<List<bool>> flags() async {
      BalanceCheckData check = await loadBalanceCheck(f.db, f.account, now: day(20));
      return [for (int d in [11, 12, 13, 16]) check.reconciler.matchingDays.matches(day(d))];
    }

    // The day before the installment goes by the balance after it.
    expect(await flags(), [false, true, true, true]);
    // An ignored payment did happen, so it still counts.
    String rate = await keyOf(-50);
    await ignoreExternal(f.db, rate);
    expect(await lines(), contains(BalanceLineStatus.differs));

    await deleteExternals(f.db, await planExternalDelete(f.db, [rate]));
    expect(await lines(), isNot(contains(BalanceLineStatus.differs)));
    // The next update reads the last days again.
    await update(december, day(5));
    expect(await lines(), isNot(contains(BalanceLineStatus.differs)));
    // Every day from the purchase on has the bank's balance, also those before the installment.
    expect(await flags(), everyElement(isTrue));
  });

  // The external transactions of an amount: those that the list shows, and those that the user deleted.
  Future<(int listed, int deleted)> count(double amount) async {
    Set<String> gone = {
      for (ExternalMatchDecision d in await f.db.externalAccountsDao.deletionsOf(f.accountPk).get())
        d.externalTransactionFk,
    };
    List<ExternalTransaction> all = [
      for (ExternalTransaction x in await f.db.select(f.db.externalTransactions).get())
        if (x.amount == amount) x,
    ];
    int deleted = all.where((x) => gone.contains(x.externalTransactionPk)).length;
    return (all.length - deleted, deleted);
  }

  Future<DeletedExternals> remove(String pk, {bool entries = false}) async =>
      deleteExternals(f.db, await planExternalDelete(f.db, [pk]), entries: entries);
  ParsedRow pending(DateTime date, double amount, String name, String id) => ParsedRow(
      eventDate: date, amount: amount, counterparty: name, sourceId: id, status: ExternalRowStatus.pending);

  group("the bank connection", () {
    test("lists a booked payment under another reference", () async {
      await update([booked(day(12), -50, "SOFA STORE 2/12", "a")], day(1));
      await remove(await keyOf(-50));
      await update([booked(day(12), -50, "SOFA STORE 2/12", "b")], day(5));
      expect(await count(-50), (0, 1));
      await update([booked(day(12), -50, "SOFA STORE 2/12", "b")], day(5));
      expect(await count(-50), (0, 1));
    });

    test("books a pending payment, at once or after days without it", () async {
      for (bool gap in [false, true]) {
        double amount = gap ? -51 : -50;
        await update([pending(day(12), amount, "SOFA STORE", "p$gap")], day(5));
        await remove(await keyOf(amount));
        if (gap) await update([booked(day(13), -9, "KIOSK", "k")], day(5));
        expect(await count(amount), (0, 1));
        await update([
          ParsedRow(
              eventDate: day(14),
              eventDateFromBooking: true,
              bookingDate: day(14),
              amount: amount,
              counterparty: "SOFA STORE SRL",
              sourceId: "b$gap"),
        ], day(5));
        expect(await count(amount), (0, 1));
        expect((await f.db.externalAccountsDao.rowsOfSource(bank.externalSourcePk)).where((r) => r.amount == amount),
            hasLength(1));
      }
    });

    test("reports other payments of the same amount at the same shop", () async {
      ParsedRow second = booked(day(12), -50, "SOFA STORE 2/12", "rate2");
      await update([second], day(5));
      await remove(await keyOf(-50));
      // An equal one of the same day, the one of the day after, and the next installment.
      await update([second, booked(day(12), -50, "SOFA STORE 2/12", "twin")], day(5));
      expect(await count(-50), (1, 1));
      await update([second, booked(day(13), -50, "SOFA STORE 2/12", "later")], day(5));
      expect(await count(-50), (2, 1));
      await update([booked(day(12, month: 1).add(const Duration(days: 365)), -50, "SOFA STORE 3/12", "rate3")], day(25));
      expect(await count(-50), (3, 1));
    });

    test("books the payment that the user kept, not the one that was listed twice", () async {
      await update([pending(day(12), -50, "SOFA STORE", "p1"), pending(day(12), -50, "SOFA STORE", "p2")], day(5));
      List<ExternalTransaction> both = await f.db.select(f.db.externalTransactions).get();
      for (ExternalTransaction gone in both) {
        // Whichever of the two went.
        DeletedExternals deleted = await remove(gone.externalTransactionPk);
        try {
          await f.db.transaction(() async {
            await update([booked(day(12), -50, "SOFA STORE", "b1")], day(5));
            expect(await count(-50), (1, 1));
            expect((await f.db.select(f.db.externalTransactions).get())
                .singleWhere((x) => x.status == ExternalRowStatus.booked).externalTransactionPk,
                isNot(gone.externalTransactionPk));
            throw const _TakenBack();
          });
        } on _TakenBack {
          await undoDeleteExternals(f.db, deleted);
        }
        expect(await count(-50), (2, 0));
      }
    });
  });

  group("a statement", () {
    List<ParsedRow> december() => [
          MatchingFixture.row(day(10), -45, "BAKERY", booked: day(10)),
          MatchingFixture.row(day(12), -50, "SOFA STORE 2/12", booked: day(12)),
        ];

    test("is imported again, for the same days and for others", () async {
      await f.statement(december(), day(1), day(20));
      await remove(await keyOf(-50));
      await f.statement(december(), day(1), day(20));
      expect(await count(-50), (0, 1));
      await f.statement(december(), day(8), day(28));
      expect(await count(-50), (0, 1));
      // One that leaves it out, then one that has it again.
      await f.statement([december().first], day(8), day(28));
      expect(await count(-50), (0, 1));
      await f.statement(december(), day(1), day(20));
      expect(await count(-50), (0, 1));
      expect(await count(-45), (1, 0));
    });

    test("is removed and imported again", () async {
      await f.statement(december(), day(1), day(20));
      await remove(await keyOf(-50));
      String importPk = (await f.db.select(f.db.externalImports).get()).single.externalImportPk;
      expect((await f.db.externalAccountsDao.importRemovalCounts(importPk)).rows, 1);
      expect(await ExternalImporter(f.db).removeImport(importPk), 1);
      expect(await count(-45), (0, 0));
      await f.statement(december(), day(1), day(20));
      expect(await count(-50), (0, 1));
      expect(await count(-45), (1, 0));
    });

    test("lists a payment that the bank connection reported, and a second equal one", () async {
      await update([booked(day(12), -50, "SOFA STORE 2/12", "rate2")], day(1));
      await remove(await keyOf(-50));
      await f.statement(december(), day(1), day(20));
      expect(await count(-50), (0, 1));
      await f.statement([...december(), december().last], day(1), day(20));
      expect(await count(-50), (1, 1));
    });

    test("lists the payment of another day, or of another shop", () async {
      await update([booked(day(12), -50, "SOFA STORE", "rate2")], day(1));
      await remove(await keyOf(-50));
      await f.statement([
        MatchingFixture.row(day(13), -50, "SOFA STORE", booked: day(13)),
        MatchingFixture.row(day(12), -50, "GREEN MARKET", booked: day(12)),
        MatchingFixture.row(day(12), -50, "", booked: day(12)),
      ], day(1), day(20));
      expect(await count(-50), (3, 1));
    });
  });

  test("a scan reads the bank's app again", () async {
    ExternalSource scan = await f.db.externalAccountsDao.sourceOfKind(f.accountPk, ExternalSourceKind.scan, label: "App");
    ParsedRow listed(int d, double amount, String name) =>
        ParsedRow(eventDate: day(d), amount: amount, counterparty: name, lineText: name);
    Future<void> read(List<ParsedRow> rows) => ExternalImporter(f.db).apply(ExternalImportRequest(
        accountPk: f.accountPk, sourcePk: scan.externalSourcePk, rows: rows, fullDays: {day(12), day(13)}));
    await read([listed(12, -50, "Sofa Store"), listed(13, -9, "Kiosk")]);
    await remove(await keyOf(-50));
    await read([listed(12, -50, "Sofa Store"), listed(13, -9, "Kiosk")]);
    expect(await count(-50), (0, 1));
    await read([listed(13, -9, "Kiosk")]);
    await read([listed(12, -50, "Sofa Store"), listed(13, -9, "Kiosk")]);
    expect(await count(-50), (0, 1));
    // The app lists two of them now.
    await read([listed(12, -50, "Sofa Store"), listed(12, -50, "Sofa Store"), listed(13, -9, "Kiosk")]);
    expect(await count(-50), (1, 1));
  });

  test("the bank books what a notification reported, days later", () async {
    await f.notify([MatchingFixture.row(day(12), -50, "SOFA STORE", status: ExternalRowStatus.pending)]);
    await remove(await keyOf(-50));
    await update([
      ParsedRow(eventDate: day(12), bookingDate: day(14), amount: -50, counterparty: "SOFA STORE", sourceId: "b"),
    ], day(5));
    expect(await count(-50), (0, 1));
    // The next one of that shop is another payment.
    await f.notify([MatchingFixture.row(day(13), -50, "SOFA STORE", status: ExternalRowStatus.pending)]);
    expect(await count(-50), (1, 1));
  });

  test("a restored backup keeps it deleted", () async {
    List<ParsedRow> rows = [booked(day(12), -50, "SOFA STORE", "a"), booked(day(13), -9, "KIOSK", "k")];
    await update(rows, day(5));
    await remove(await keyOf(-50));
    Directory folder = Directory.systemTemp.createTempSync("cashcaval-delete-backup");
    File backup = File("${folder.path}/backup.sqlite");
    await f.db.customStatement("VACUUM INTO ?", [backup.path]);
    await f.db.close();
    f.db = FinanceDatabase(throwawayDatabase(backup, setup: registerSearchFunctions));
    global.database = f.db;
    addTearDown(() async {
      await f.db.close();
      try {
        folder.deleteSync(recursive: true);
      } on FileSystemException catch (e) {
        print("Could not remove ${folder.path}: $e");
      }
    });
    expect(await count(-50), (0, 1));
    await update(rows, day(5));
    expect(await count(-50), (0, 1));
    expect(await count(-9), (1, 0));
  });

  group("coming back", () {
    test("Restore counts it again and lets it match", () async {
      await update([booked(day(12), -50, "SOFA STORE", "a")], day(1));
      await f.cashcaval("sofa", "Sofa Store", -50, day(12));
      String pk = await keyOf(-50);
      await remove(pk);
      AccountLinkState state = await loadLinkState(f.db, f.account);
      expect(state.links, isEmpty);
      expect(state.transactions[pk]!.status, ExternalRowStatus.voided);
      expect(await f.db.externalAccountsDao.watchTransactionCount(f.accountPk).first, 0);
      expect(await f.db.externalAccountsDao.listedTransactions(f.accountPk), isEmpty);
      await restoreDeleted(f.db, [pk]);
      state = await loadLinkState(f.db, f.account);
      expect(state.links[pk]?.key, "t:sofa");
      expect(state.transactions[pk]!.status, ExternalRowStatus.booked);
      expect((await f.db.externalAccountsDao.decisionOf(pk))!.rejectedEntryRefs ?? const [], isEmpty);
      expect(await f.db.externalAccountsDao.watchTransactionCount(f.accountPk).first, 1);
    });

    test("Undo puts back the link and the Cashcaval transaction", () async {
      await update([booked(day(12), -50, "SOFA STORE", "a")], day(1));
      await f.cashcaval("sofa", "My sofa", -50, day(12), note: "for the hall");
      String pk = await keyOf(-50);
      await linkExternal(f.db, pk, CashcavalEntryRef(transactionPk: "sofa"));
      DeletedExternals deleted = await remove(pk, entries: true);
      expect(deleted.canUndo, isTrue);
      expect(await f.db.tryGetTransactionFromPk("sofa"), isNull);
      await undoDeleteExternals(f.db, deleted);
      expect((await f.db.tryGetTransactionFromPk("sofa"))!.note, "for the hall");
      expect((await loadLinkState(f.db, f.account)).links[pk]?.origin, LinkOrigin.confirmed);
      expect(await f.db.select(f.db.deleteLogs).get(), isEmpty);
    });

    test("one that only the user inserted goes for good, and Undo brings it back", () async {
      String pk = await ExternalImporter(f.db)
          .insertTyped(f.accountPk, ParsedRow(eventDate: day(12), amount: -50, counterparty: "Sofa"));
      DeletedExternals deleted = await remove(pk);
      expect(await count(-50), (0, 0));
      await undoDeleteExternals(f.db, deleted);
      expect(await count(-50), (1, 0));
      expect(await f.db.select(f.db.deleteLogs).get(), isEmpty);
      // Nothing remembers it, so the payment of the bank shows.
      await remove(pk);
      await update([booked(day(12), -50, "SOFA", "a")], day(1));
      expect(await count(-50), (1, 0));
    });
  });
}

class _TakenBack implements Exception {
  const _TakenBack();
}

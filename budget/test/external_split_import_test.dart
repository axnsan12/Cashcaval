import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/manualMerge.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/statementRates.dart' show linkOf;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';

// What imports do to external transactions that the user split (docs/features/external-accounts.md §7.2.2, §7.2.5): each
// half takes what other sources report about its payment, as long as it is certain that the row isn't the other half's
// own one, and the split stays. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late MatchingFixture f;
  late Map<ExternalSourceKind, ExternalSource> sources;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    f = MatchingFixture();
    await f.setUp(matchFrom: DateTime(2026, 11, 1));
    sources = {
      for (ExternalSourceKind kind in ExternalSourceKind.values)
        kind: await f.db.externalAccountsDao.sourceOfKind(f.accountPk, kind, label: kind.name),
    };
  });
  tearDown(() => f.tearDown());

  DateTime dec(int day) => DateTime(2026, 12, day);
  ParsedRow row(int day, double amount, String merchant, {String? id, bool pending = false}) => ParsedRow(
        eventDate: dec(day),
        bookingDate: pending ? null : dec(day),
        amount: amount,
        counterparty: merchant,
        status: pending ? ExternalRowStatus.pending : ExternalRowStatus.booked,
        lineText: "$merchant $day $amount",
        sourceId: id ?? "$merchant:$day:$amount",
      );

  Future<void> import(ExternalSourceKind kind, List<ParsedRow> rows, {Set<int> readDays = const {}}) async {
    await ExternalImporter(f.db).apply(ExternalImportRequest(
      accountPk: f.accountPk,
      sourcePk: sources[kind]!.externalSourcePk,
      rows: rows,
      periodStart: dec(1),
      periodEnd: dec(19),
      complete: kind == ExternalSourceKind.statement,
      readDays: {for (int day in readDays) dec(day)},
      fullDays: {for (int day in readDays) dec(day)},
    ));
    await f.run();
  }

  Future<void> notify(List<ParsedRow> rows) => import(ExternalSourceKind.notification, rows);
  Future<void> bank(List<ParsedRow> rows) => import(ExternalSourceKind.psd2, rows);
  Future<void> statement(List<ParsedRow> rows) => import(ExternalSourceKind.statement, rows);
  Future<void> scan(List<ParsedRow> rows, {Set<int> readDays = const {}}) =>
      import(ExternalSourceKind.scan, rows, readDays: readDays);

  Future<List<ExternalTransaction>> all() => (f.db.select(f.db.externalTransactions)
        ..orderBy([(x) => OrderingTerm.asc(x.dateCreated), (x) => OrderingTerm.asc(x.externalTransactionPk)]))
      .get();
  Set<ExternalSourceKind> kindsOf(ExternalTransaction x) => {
        for (ExternalSourceKind kind in ExternalSourceKind.values)
          if (x.sourceKinds & 1 << kind.index != 0) kind,
      };
  Future<List<Set<ExternalSourceKind>>> kinds() async => [for (ExternalTransaction x in await all()) kindsOf(x)];
  Future<ExternalTransaction> withOnly(ExternalSourceKind kind) async =>
      (await all()).singleWhere((x) => x.sourceKinds == 1 << kind.index);
  Future<ExternalSourceRow> rowOf(ExternalSourceKind kind) => (f.db.select(f.db.externalSourceRows)
        ..where((r) => r.externalSourceFk.equals(sources[kind]!.externalSourcePk)))
      .getSingle();
  Future<void> lock(ExternalTransaction x) => (f.db.update(f.db.externalTransactions)
        ..where((t) => t.externalTransactionPk.equals(x.externalTransactionPk)))
      .write(const ExternalTransactionsCompanion(mergeLocked: Value(true)));

  // Moves the row of `kind` out of the only external transaction.
  Future<void> split(ExternalSourceKind kind) async {
    String pk = (await all()).single.externalTransactionPk;
    expect(await splitExternalSources(f.db, pk, {(await rowOf(kind)).externalSourceRowPk}), isNotNull);
    expect(await all(), hasLength(2));
  }

  // Gives half of a split the key that versions up to 7.4.0 gave it, which doesn't name the other half. Returns it.
  Future<String> withoutName(ExternalTransaction half, ExternalSourceRow row) async {
    String key = "e-" + row.externalSourceRowPk;
    await (f.db.update(f.db.externalTransactions)
          ..where((t) => t.externalTransactionPk.equals(half.externalTransactionPk)))
        .write(ExternalTransactionsCompanion(externalTransactionPk: Value(key)));
    await (f.db.update(f.db.externalSourceRows)
          ..where((r) => r.externalTransactionFk.equals(half.externalTransactionPk)))
        .write(ExternalSourceRowsCompanion(externalTransactionFk: Value(key)));
    return key;
  }

  ParsedRow coffee(String id, {bool pending = false}) => row(3, -12, "CAFE LUNA", id: id, pending: pending);

  const ExternalSourceKind notification = ExternalSourceKind.notification;
  const ExternalSourceKind psd2 = ExternalSourceKind.psd2;
  const ExternalSourceKind pdf = ExternalSourceKind.statement;

  group("a payment that was split", () {
    test("takes the row of the next source, and the other half the one after it", () async {
      await notify([coffee("n1")]);
      await bank([coffee("b1")]);
      await split(notification);
      // The statement lists both coffees.
      await statement([coffee("s1"), coffee("s2")]);
      expect(await kinds(), unorderedEquals([{notification, pdf}, {psd2, pdf}]));
    });

    test("takes a single row once, and the split stays", () async {
      await notify([coffee("n1")]);
      await bank([coffee("b1")]);
      await split(notification);
      await statement([coffee("s1")]);
      expect(await all(), hasLength(2));
      await repairExternalAccounts(f.db);
      expect(await all(), hasLength(2));
      expect((await all()).fold(0.0, (sum, x) => sum + x.amount!), -24);
    });

    test("keeps its link when the bank books it", () async {
      await notify([coffee("n1")]);
      await bank([coffee("b1", pending: true)]);
      await split(psd2);
      ExternalTransaction pending = await withOnly(psd2);
      await f.cashcaval("luna", "Coffee", -12, dec(3));
      await linkExternal(f.db, pending.externalTransactionPk, const CashcavalEntryRef(transactionPk: "luna"));
      await bank([coffee("b2")]);
      expect(await all(), hasLength(2));
      ExternalTransaction booked = await withOnly(psd2);
      expect(booked.externalTransactionPk, pending.externalTransactionPk);
      expect(booked.status, ExternalRowStatus.booked);
      expect((await linkOf(f.db, booked.externalTransactionPk))?.key, "t:luna");
    });

    test("stays split when the app shows another name for one half", () async {
      // One name that the bank's row has too, and one that only the day and the amount join with it.
      for (String name in ["CAFE LUNA CENTRAL", "Card Payment"]) {
        await bank([coffee("b1")]);
        await scan([coffee("a1")], readDays: {3});
        await split(ExternalSourceKind.scan);
        await scan([row(3, -12, name, id: "a2")], readDays: {1, 2, 3, 4});
        await repairExternalAccounts(f.db);
        expect(await kinds(), unorderedEquals([{psd2}, {ExternalSourceKind.scan}]), reason: name);
        await f.db.delete(f.db.externalSourceRows).go();
        await f.db.delete(f.db.externalTransactions).go();
      }
    });

    test("takes nothing while a part that an earlier version split off loses its row", () async {
      const ExternalSourceKind app = ExternalSourceKind.scan;
      await notify([coffee("n1")]);
      await bank([coffee("b1")]);
      await scan([coffee("a1")], readDays: {3});
      await split(app);
      await withoutName(await withOnly(app), await rowOf(app));
      ExternalTransaction rest = (await all()).singleWhere((x) => kindsOf(x).contains(psd2));
      await splitExternalSources(f.db, rest.externalTransactionPk, {(await rowOf(psd2)).externalSourceRowPk});
      await scan([row(3, -12, "CAFE LUNA CENTRAL", id: "a2")], readDays: {1, 2, 3, 4});
      expect(await kinds(), unorderedEquals([{notification}, {psd2}, {app}]));
    });

    test("stays split when the bank's pending row goes some time before the booked one comes", () async {
      await notify([coffee("n1")]);
      await bank([coffee("b1", pending: true)]);
      await split(psd2);
      await bank([]);
      expect(await kinds(), [{notification}]);
      await bank([coffee("b2")]);
      expect(await kinds(), unorderedEquals([{notification}, {psd2}]));
    });

    test("stays split after one half was merged by hand with another row", () async {
      await notify([coffee("n1")]);
      await bank([coffee("b1")]);
      await split(notification);
      await scan([row(3, -12, "Card Payment", id: "a1")]);
      ExternalTransaction scanned = await withOnly(ExternalSourceKind.scan);
      ExternalTransaction seen = await withOnly(notification);
      await mergeExternals(f.db, [seen.externalTransactionPk, scanned.externalTransactionPk],
          primaryPk: seen.externalTransactionPk);
      await repairExternalAccounts(f.db);
      expect(await all(), hasLength(2));
    });
  });

  // Versions up to 7.4.0 didn't note which two transactions a split made, and up to 7.3.0 a merge by hand locked too.
  group("a transaction that an earlier version locked", () {
    test("takes the booked row in the place of its pending one", () async {
      await notify([coffee("n1")]);
      await bank([coffee("b1", pending: true)]);
      ExternalTransaction merged = (await all()).single;
      await lock(merged);
      await bank([coffee("b2")]);
      ExternalTransaction now = (await all()).single;
      expect((now.externalTransactionPk, now.status), (merged.externalTransactionPk, ExternalRowStatus.booked));
      // The row of another source may as well be another payment.
      await statement([coffee("s1")]);
      expect(await all(), hasLength(2));
    });

    test("stays apart from its other half, which the user merged with the statement's row", () async {
      await notify([coffee("n1")]);
      await bank([row(4, -12, "CAFE LUNA", id: "b1")]);
      await split(psd2);
      String key = await withoutName(await withOnly(psd2), await rowOf(psd2));

      await statement([row(4, -12, "CAFE LUNA", id: "s1")]);
      expect(await kinds(), unorderedEquals([{notification}, {psd2}, {pdf}]));
      await mergeExternals(f.db, [key, (await withOnly(pdf)).externalTransactionPk], primaryPk: key);
      await repairExternalAccounts(f.db);
      await scan([row(9, -30, "MARKET")], readDays: {9});
      expect(await kinds(), unorderedEquals([{notification}, {psd2, pdf}, {ExternalSourceKind.scan}]));
    });
  });
}

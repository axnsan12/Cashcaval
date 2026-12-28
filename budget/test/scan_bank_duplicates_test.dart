import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/merge.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/scan/scanSession.dart';
import 'package:budget/struct/external/scan/scanSource.dart';
import 'package:budget/struct/external/scannedDays.dart';
import 'package:budget/struct/external/statementRates.dart' show linkOf;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/scan_fixtures.dart';

// Payments that the bank connection and a scan of the bank's app list under different names (§7.2.3), and the
// days that a scan shows in full (§5.4). All data is invented.

void main() {
  DateTime d(int day) => DateTime(2026, 12, day);

  group("the days that a scan shows in full", () {
    // The rows of a part from the top of the list, null for one that was not read.
    List<int> full(List<List<int?>> parts, {bool top = true, int today = 14, Set<int> pending = const {}}) => [
          for (DateTime day in scanFullDays([
            for (var (int i, List<int?> part) in parts.indexed)
              (
                [for (int? day in part) (day == null ? null : d(day), day != null && pending.contains(day))],
                top && i == 0 ? DateTime(2026, 12, today, 10) : null,
              ),
          ], d(today)))
            day.day,
        ]..sort();

    test("reach from the oldest day to the day of the scan when it saw the top", () {
      expect(full([[12, 12, 10]]), [11, 12, 13, 14]);
      expect(full([[12, 12, 10]], top: false), [11]);
      expect(full([[14, 13, 10]]), [11, 12, 13, 14]);
      expect(full([[14, 13, 10]], top: false), [11, 12, 13]);
      // The day at the bottom may go on.
      expect(full([[12, 12]]), [13, 14]);
      expect(full([[]]), isEmpty);
    });

    test("leave out the days around a place where rows may be missing", () {
      expect(full([[13, 12, 10], [6, 4]]), [5, 11, 12, 13, 14]);
      expect(full([[13, 12, 10], [10, 9, 6]]), [7, 8, 9, 11, 12, 13, 14]);
    });

    test("leave out the days around a row that was not read", () {
      expect(full([[13, null, 11, 9]]), [10, 14]);
      expect(full([[null, 13, 11, 9]]), [10, 11, 12]);
    });

    test("are none in a list that is not in date order", () {
      expect(full([[11, 14, 13, 10]]), isEmpty);
      expect(full([[10, 12, 13]]), isEmpty);
      // The app prints a payment of the 11th above the others, and the scan skipped what follows it.
      expect(full([[11], [13, 12, 11, 10, 8]], top: false), [9, 10, 12]);
    });

    test("don't rest on pending rows, which can stand above newer payments", () {
      expect(full([[13, 10, 9]], pending: {13, 10, 9}), isEmpty);
      expect(full([[13, 12, 10, 9]], pending: {13, 10, 9}), [13, 14]);
    });

    test("end with the day of the scan, also below payments that are planned", () {
      expect(full([[20, 13, 10]]), [11, 12, 13, 14]);
      expect(full([[20, 13, 10]], top: false), [11, 12, 13, 14]);
    });
  });

  group("a scan", () {
    List<List<String>> rows = [
      ["Azi"],
      ["Cafe Luna", "-9,50 RON"],
      ["12 decembrie"],
      ["Bakery", "-4,00 RON"],
      ["10 decembrie"],
      ["Book Corner", "-70,00 RON"],
    ];
    ScanOutcome read(List<List<List<String>>> screens, {Set<int> atTop = const {}, Set<int> unsteady = const {}}) {
      ScanSession s = ScanSession(context: testScanContext());
      for (int i = 0; i < screens.length; i++) {
        s.add(listScreen(i + 1, screens[i], atTop: atTop.contains(i), unsteady: i == 0 ? unsteady : const {}));
      }
      return s.outcome;
    }

    test("shows its own day up to when it last saw the top of the list", () {
      ScanOutcome o = read([rows, rows.sublist(2), rows], atTop: {0, 2});
      expect(o.shownUntil, DateTime(2026, 12, 14, 10, 0, 3));
      expect(o.fullDays, {d(11), d(12), d(13)});
      // What a scan replaces stays between its oldest and its newest day.
      expect(o.readDays, {d(11), d(12), d(13)});
      expect(read([rows]).shownUntil, null);
    });

    test("knows nothing of the top when its first row was not read whole", () {
      expect(read([rows], atTop: {0}, unsteady: {1}).shownUntil, null);
      expect(read([rows], atTop: {0}, unsteady: {3}).shownUntil, null);
      expect(read([rows], atTop: {0}, unsteady: {5}).shownUntil, isNotNull);
    });

    test("sees a payment that came in while it ran", () {
      ScanOutcome o = read([rows, [rows.first, ["Pharmacy Nova", "-30,00 RON"], ...rows.sublist(1)]], atTop: {0, 1});
      expect(o.transactions, hasLength(4));
      expect(o.gaps, 0);
      expect(o.shownUntil, DateTime(2026, 12, 14, 10, 0, 2));
      // A payment above the row that was the first one hides nothing only when the list was at its top again.
      o = read([rows, [rows.first, ["Pharmacy Nova", "-30,00 RON"], ...rows.sublist(1)]], atTop: {0});
      expect(o.shownUntil, null);
    });
  });

  // A notification reported one of two equal payments of the scan too, and a statement confirms the bank's. Which
  // of the two sides is compared row by row depends on their keys.
  for (bool bankFirst in [true, false]) {
    test("a payment that a notification reported too counts as what the bank's may be, ${bankFirst ? "after" : "before"} it",
        () {
      MerchantName names(MergeRow row) => MerchantName(row.counterparty);
      ConsolidationEntry entry(String pk, String name, List<ExternalSourceKind> kinds) {
        List<MergeRow> rows = [
          for (ExternalSourceKind kind in kinds)
            MergeRow(
              pk: "$pk-${kind.name}",
              sourcePk: kind.name,
              sourceKind: kind,
              status: ExternalRowStatus.booked,
              eventDate: d(12),
              eventDateFromBooking: isBankKind(kind),
              bookingDate: isBankKind(kind) ? d(12) : null,
              amount: -500,
              counterparty: name,
              merchantKey: merchantKeyOf(name),
              firstSeen: d(12),
            ),
        ];
        return ConsolidationEntry(
            pk: pk, rows: rows, values: mergeValues(rows, names: names, decimals: 2), dateCreated: d(12));
      }

      List<ConsolidationMerge> merges = findConsolidations([
        entry(bankFirst ? "a" : "c", "ANA POPESCU", [ExternalSourceKind.psd2, ExternalSourceKind.statement]),
        entry("b", "Rambursare Card", [ExternalSourceKind.scan, ExternalSourceKind.notification]),
        entry("d", "Transfer Economii", [ExternalSourceKind.scan]),
      ], MergeContext(
        decimals: 2,
        scanned: ScannedDays.none.including([for (int day = 1; day <= 14; day++) d(day)]),
        names: names,
      ));
      expect(merges, isEmpty);
    });
  }

  group("a payment that the bank and the app name differently", () {
    late MatchingFixture f;
    late ExternalSource app;
    late ExternalSource bank;
    setUp(() async {
      f = MatchingFixture();
      await f.setUp();
      app = await f.db.externalAccountsDao.sourceOfKind(f.accountPk, ExternalSourceKind.scan, label: "Scan");
      bank = await f.db.externalAccountsDao.sourceOfKind(f.accountPk, ExternalSourceKind.psd2, label: "Bank");
    });
    tearDown(() => f.tearDown());

    // A row of the bank connection. With `dated` it states the day of the payment, otherwise only the booking day.
    ParsedRow booked(int day, double amount, {bool dated = false}) {
      String name = amount < 0 ? "ANA POPESCU" : "ANA MARIA POPESCU";
      return ParsedRow(
        eventDate: d(day),
        eventDateFromBooking: !dated,
        bookingDate: d(day),
        amount: amount,
        counterparty: name,
        sourceId: "$name $day $amount",
      );
    }

    // The bank connection brings `rows`, and Cashcaval first sees them at `seen`.
    Future<void> fetch(List<ParsedRow> rows, {DateTime? seen}) async {
      await ExternalImporter(f.db).apply(ExternalImportRequest(
        accountPk: f.accountPk,
        sourcePk: bank.externalSourcePk,
        rows: rows,
        periodStart: d(1),
        periodEnd: d(14),
      ));
      if (seen == null) return;
      await f.db.update(f.db.externalSourceRows).write(ExternalSourceRowsCompanion(firstSeen: Value(seen)));
      await f.db.update(f.db.externalTransactions).write(ExternalTransactionsCompanion(dateCreated: Value(seen)));
    }

    Future<ExternalImportResult> scan(
      List<List<List<String>>> screens, {
      bool top = true,
      DateTime? at,
      ImportChoices choices = ImportChoices.all,
    }) async {
      ScanSession s = ScanSession(context: testScanContext(today: at));
      for (int i = 0; i < screens.length; i++) {
        s.add(listScreen(i + 1, screens[i], atTop: top && i == 0, at: at));
      }
      ScanPreview preview =
          await previewScan(f.db, account: f.account, source: app, outcome: s.outcome, choices: choices);
      return importScan(f.db, account: f.account, source: app, preview: preview, choices: choices);
    }

    // Two own transfers of one day, as the app names them, and one payment on each of `days`.
    List<List<String>> transfers(int day) => [
          ["$day decembrie"],
          ["Instant", "+500,00 RON"],
          ["Rambursare Card", "-500,00 RON"],
        ];
    List<List<String>> on(List<int> days) => [
          for (int day in days) ...[
            ["$day decembrie"],
            ["Shop $day", "-$day,10 RON"],
          ],
        ];
    List<ParsedRow> bothOf(int day, {bool dated = false}) => [booked(day, -500, dated: dated), booked(day, 500, dated: dated)];

    Future<List<ExternalTransaction>> of500() async =>
        (await f.db.select(f.db.externalTransactions).get()).where((x) => x.amount?.abs() == 500).toList();

    for (bool dated in [false, true]) {
      group(dated ? "and the bank dates by the payment" : "and the bank dates by the booking", () {
        test("is one on the newest day of a scan that saw the top of the list", () async {
          await fetch(bothOf(12, dated: dated));
          await scan([[...transfers(12), ...on([10, 8, 6, 4])]]);
          List<ExternalTransaction> joined = await of500();
          expect(joined, hasLength(2));
          expect(joined.map((x) => x.displayName), unorderedEquals(["Instant", "Rambursare Card"]));
        });

        test("stays two when payments above it may be missing", () async {
          await fetch(bothOf(12, dated: dated));
          await scan([[...transfers(12), ...on([10, 8, 6, 4])]], top: false);
          expect(await of500(), hasLength(4));
        });

        test("is one on the day of the scan when the bank listed it before", () async {
          await fetch(bothOf(14, dated: dated), seen: DateTime(2026, 12, 14, 9));
          await scan([[...transfers(14), ...on([10, 8, 6])]]);
          expect(await of500(), hasLength(2));
        });

        test("waits for the next scan when the bank listed it after the one of that day", () async {
          // The bank may mean a payment that was made after the scan.
          List<List<String>> list = [...transfers(14), ...on([10, 8, 6])];
          await fetch(bothOf(14, dated: dated), seen: DateTime(2026, 12, 14, 18));
          await scan([list]);
          expect(await of500(), hasLength(4));
          ExternalImportResult next = await scan([list], at: DateTime(2026, 12, 15, 9));
          expect(await of500(), hasLength(2));
          // It brought no row, and still changed something.
          expect((next.importPk, next.changedNothing), (null, false));
        });

        test("is one when the scan skipped rows further down", () async {
          await fetch(bothOf(12, dated: dated));
          await scan([
            [...on([13]), ...transfers(12), ...on([10, 8, 6, 4])],
            on([2, 1]),
          ]);
          expect(await of500(), hasLength(2));
        });

        test("stays two when the scan skipped rows of that day", () async {
          await fetch(bothOf(12, dated: dated));
          await scan([
            [...on([13]), ...transfers(12)],
            on([10, 8, 6, 4]),
          ]);
          expect(await of500(), hasLength(4));
        });

        test("is one each time when the same amount comes back within days", () async {
          await fetch([for (int day in [12, 8, 4]) ...bothOf(day, dated: dated)]);
          await scan([
            [
              ...transfers(12), ...on([10]), ...transfers(8), ...on([6]), ...transfers(4), ...on([3, 2]),
              ["28 noiembrie"], ["Bakery", "-4,00 RON"], ["27 noiembrie"], ["Cafe Luna", "-9,50 RON"],
            ],
          ]);
          expect((await of500()).map((x) => x.eventDate.day), unorderedEquals([12, 12, 8, 8, 4, 4]));
        });
      });
    }

    test("stays two when the scan stops short of the days that a booking can stand for", () async {
      await fetch(bothOf(12));
      await scan([[...transfers(12), ...on([10, 9])]]);
      expect(await of500(), hasLength(4));
    });

    test("stays apart from a second one of that day that only the bank lists", () async {
      await fetch([booked(12, -500), ParsedRow(
        eventDate: d(12),
        eventDateFromBooking: true,
        bookingDate: d(12),
        amount: -500,
        counterparty: "NORDWIND RETAIL SRL",
        sourceId: "nordwind",
      )]);
      await scan([[...transfers(12), ...on([10, 8, 6, 4])]]);
      expect((await of500()).where((x) => x.amount == -500), hasLength(3));
    });

    test("stays apart from one of the days before that may be the same booking", () async {
      await fetch([booked(12, -500)]);
      await scan([[...transfers(12), ...on([10]), ...transfers(9), ...on([8, 6, 4])]]);
      expect((await of500()).where((x) => x.amount == -500), hasLength(3));
    });

    // The scan lists two payments of one amount and day, and the bank lists one of the two.
    group("stays apart from both payments of the scan that it may be", () {
      List<List<String>> two = [
        ["12 decembrie"],
        ["Rambursare Card", "-500,00 RON"],
        ["Transfer Economii", "-500,00 RON"],
        ...on([10, 8, 6, 4]),
      ];
      Future<ExternalTransaction> named(String name) async =>
          (await of500()).singleWhere((x) => x.counterparty == name);
      Future<void> link(String name, String entry, {required bool byUser}) async {
        String pk = (await named(name)).externalTransactionPk;
        await f.cashcaval(entry, entry, -500, d(12));
        CashcavalEntryRef ref = CashcavalEntryRef(transactionPk: entry);
        if (byUser) {
          await f.db.into(f.db.externalMatchDecisions).insert(ExternalMatchDecisionsCompanion.insert(
              externalTransactionFk: pk,
              externalAccountFk: f.accountPk,
              kind: ExternalDecisionKind.confirmed,
              entryRef: Value(ref)));
        } else {
          await f.db.into(f.db.externalMatches).insertOnConflictUpdate(ExternalMatchesCompanion.insert(
              externalTransactionFk: pk,
              externalAccountFk: f.accountPk,
              kind: ExternalMatchKind.autoLinked,
              entryRef: Value(ref)));
        }
      }

      Future<void> consolidate() => ExternalImporter(f.db).consolidateAccount(f.accountPk);

      test("also when one of them is locked", () async {
        await fetch([booked(12, -500)]);
        await scan([two]);
        expect(await of500(), hasLength(3));
        // The user split it off from something else.
        await (f.db.update(f.db.externalTransactions)
              ..where((t) => t.counterparty.equals("Rambursare Card")))
            .write(const ExternalTransactionsCompanion(mergeLocked: Value(true)));
        await consolidate();
        expect(await of500(), hasLength(3));
      });

      test("also when another payment of the bank's is locked", () async {
        await fetch([booked(12, -500), ParsedRow(
          eventDate: d(12),
          eventDateFromBooking: true,
          bookingDate: d(12),
          amount: -500,
          counterparty: "NORDWIND RETAIL SRL",
          sourceId: "nordwind",
        )]);
        await scan([[...transfers(12), ...on([10, 8, 6, 4])]]);
        await (f.db.update(f.db.externalTransactions)
              ..where((t) => t.counterparty.equals("NORDWIND RETAIL SRL")))
            .write(const ExternalTransactionsCompanion(mergeLocked: Value(true)));
        await consolidate();
        expect((await of500()).where((x) => x.amount == -500), hasLength(3));
      });

      test("also when the app linked one of them and the bank's to different entries", () async {
        await fetch([booked(12, -500)]);
        await scan([two]);
        await link("Rambursare Card", "card", byUser: false);
        await link("ANA POPESCU", "savings", byUser: false);
        await consolidate();
        expect(await of500(), hasLength(3));
      });

      test("unless the user linked that one and the bank's to different entries", () async {
        await fetch([booked(12, -500)]);
        await scan([two]);
        await link("Rambursare Card", "card", byUser: true);
        await link("ANA POPESCU", "savings", byUser: true);
        await consolidate();
        List<ExternalTransaction> left = await of500();
        expect(left.map((x) => x.counterparty), unorderedEquals(["Rambursare Card", "Transfer Economii"]));
        expect((await linkOf(f.db, (await named("Transfer Economii")).externalTransactionPk))?.ref.transactionPk, "savings");
      });
    });

    test("stays two when the user left out a payment of that day", () async {
      await fetch(bothOf(14), seen: DateTime(2026, 12, 14, 9));
      await scan([[...on([14]), ...transfers(14).sublist(1), ...on([10, 8, 6])]], choices: const ImportChoices(leftOut: {0}));
      expect(await of500(), hasLength(4));
    });

    group("that is stored twice", () {
      List<List<String>> list = [...transfers(12), ...on([10, 8, 6, 4])];

      // The scan that brought the second copies didn't see the top of the list, and the next one does.
      Future<void> storeTwice() async {
        await fetch(bothOf(12), seen: DateTime(2026, 12, 12, 18));
        await scan([list], top: false);
        expect(await of500(), hasLength(4));
      }

      Future<ExternalTransaction> named(String name) async =>
          (await of500()).singleWhere((x) => x.counterparty == name);
      Future<void> decide(ExternalTransaction x, ExternalDecisionKind kind, {String? entry}) =>
          f.db.into(f.db.externalMatchDecisions).insertOnConflictUpdate(ExternalMatchDecisionsCompanion.insert(
                externalTransactionFk: x.externalTransactionPk,
                externalAccountFk: f.accountPk,
                kind: kind,
                entryRef: entry == null ? const Value.absent() : Value(CashcavalEntryRef(transactionPk: entry)),
              ));

      test("becomes one with the next scan, and stays ignored", () async {
        await storeTwice();
        await decide(await named("ANA POPESCU"), ExternalDecisionKind.ignored);
        await decide(await named("ANA MARIA POPESCU"), ExternalDecisionKind.ignored);
        await scan([list]);
        List<ExternalTransaction> joined = await of500();
        expect(joined, hasLength(2));
        for (ExternalTransaction x in joined) {
          expect((await f.db.externalAccountsDao.decisionOf(x.externalTransactionPk))!.kind, ExternalDecisionKind.ignored);
        }
      });

      test("keeps the user's link when the other copy is ignored", () async {
        await f.cashcaval("repayment", "Card repayment", -500, d(12));
        await storeTwice();
        await decide(await named("ANA POPESCU"), ExternalDecisionKind.ignored);
        await decide(await named("Rambursare Card"), ExternalDecisionKind.confirmed, entry: "repayment");
        await scan([list]);
        ExternalTransaction joined = (await of500()).singleWhere((x) => x.amount == -500);
        ExternalMatchDecision decision = (await f.db.externalAccountsDao.decisionOf(joined.externalTransactionPk))!;
        expect((decision.kind, decision.entryRef!.transactionPk), (ExternalDecisionKind.confirmed, "repayment"));
      });

      test("keeps an automatic link, although the scan brings no new row", () async {
        await f.cashcaval("repayment", "Rambursare Card", -500, d(12));
        await storeTwice();
        await f.run();
        expect((await linkOf(f.db, (await named("Rambursare Card")).externalTransactionPk))?.ref.transactionPk, "repayment");
        expect((await scan([list])).importPk, null);
        ExternalTransaction joined = (await of500()).singleWhere((x) => x.amount == -500);
        expect((await linkOf(f.db, joined.externalTransactionPk))?.ref.transactionPk, "repayment");
      });
    });
  });
}

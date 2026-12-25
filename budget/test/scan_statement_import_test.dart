import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanSession.dart';
import 'package:budget/struct/external/scan/scanSource.dart';
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/scan_fixtures.dart';

// A scan of the bank's app over days that a statement covers (§7.2, §7.3): the statement's transactions
// always stay, and a payment that both list is one transaction. All data is invented.

void main() {
  late MatchingFixture f;
  late ExternalSource source;

  setUp(() async {
    f = MatchingFixture();
    await f.setUp();
    source = await f.db.externalAccountsDao.sourceOfKind(f.accountPk, ExternalSourceKind.scan, label: "Scan");
  });
  tearDown(() => f.tearDown());

  DateTime d(int day) => DateTime(2026, 12, day);

  // Reads the screens. With `cutFirst`, the first row of every screen after the first shows only its last text.
  ScanOutcome scan(
    List<List<List<String>>> screens, {
    ScanRowReader reader = const GenericScanRowReader(),
    bool cutFirst = false,
  }) {
    ScanSession s = ScanSession(context: testScanContext(), reader: reader);
    for (int i = 0; i < screens.length; i++) {
      s.add(listScreen(i + 1, screens[i], cutFirst: cutFirst && i > 0));
    }
    return s.outcome;
  }

  Future<ScanPreview> preview(ScanOutcome outcome) =>
      previewScan(f.db, account: f.account, source: source, outcome: outcome);

  Future<ExternalImportResult> import(ScanOutcome outcome) async =>
      importScan(f.db, account: f.account, source: source, preview: await preview(outcome));

  Future<void> statement(List<ParsedRow> rows, {int from = 1, int to = 14}) => f.statement(rows, d(from), d(to));

  Future<List<ExternalTransaction>> externals() async =>
      (await f.db.select(f.db.externalTransactions).get())..sort((a, b) => a.eventDate.compareTo(b.eventDate));
  Future<int> deleteLogs() async => (await f.db.select(f.db.deleteLogs).get()).length;
  Future<int> statementRows() async =>
      (await f.db.externalAccountsDao.rowsOfSource(f.statements.externalSourcePk)).length;

  // The payments of the 14th to the 11th, as a statement prints them.
  List<ParsedRow> fourDays() => [
        MatchingFixture.row(d(14), -9.5, "CAFE LUNA BUCURESTI RO"),
        MatchingFixture.row(d(13), -140, "GREEN MARKET 0031 BUCURESTI"),
        MatchingFixture.row(d(12), -30, "PHARMACY NOVA SRL"),
        MatchingFixture.row(d(11), -70, "BOOK CORNER"),
      ];
  List<List<String>> appDays({bool pharmacy = true}) => [
        ["Azi"],
        ["Cafe Luna", "-9,50 RON"],
        ["Ieri"],
        ["Green Market", "-140,00 RON"],
        ["12 decembrie"],
        if (pharmacy) ["Pharmacy Nova", "-30,00 RON"] else ["Bakery", "-4,00 RON"],
        ["11 decembrie"],
        ["Book Corner", "-70,00 RON"],
      ];

  // The counts of new, matched, changed and deleted transactions that the preview shows.
  Future<List<int>> counts(ScanOutcome outcome) async {
    ImportEffect effect = (await preview(outcome)).effect;
    return [for (ImportChange change in ImportChange.values) effect.count(change)];
  }

  group("the preview counts what the import does", () {
    test("and writes nothing", () async {
      await statement(fourDays());
      List<ExternalTransaction> before = await externals();
      int logs = await deleteLogs();
      ScanPreview p = await preview(scan([appDays(pharmacy: false)]));
      expect(p.effect.rows, hasLength(4));
      expect(await externals(), before);
      expect(await f.db.externalAccountsDao.rowsOfSource(source.externalSourcePk), isEmpty);
      expect(await f.db.select(f.db.externalImports).get(), hasLength(1));
      expect(await deleteLogs(), logs);
    });

    test("for a first scan, a second one and one over a statement", () async {
      // Nothing is stored yet.
      expect(await counts(scan([appDays()])), [4, 0, 0, 0]);
      await import(scan([appDays()]));
      // The same list again.
      expect(await counts(scan([appDays()])), [0, 4, 0, 0]);
      // A payment that only the first scan saw is gone, and another is new.
      ImportEffect effect = (await preview(scan([appDays(pharmacy: false)]))).effect;
      expect([for (ImportChange c in ImportChange.values) effect.count(c)], [1, 3, 0, 1]);
      expect(effect.others.single.before!.displayName, "Pharmacy Nova");
      // With the statement it stays, and looks the same: both sources give the name Pharmacy Nova.
      await statement(fourDays());
      expect(await counts(scan([appDays(pharmacy: false)])), [1, 3, 0, 0]);
      await import(scan([appDays(pharmacy: false)]));
      expect(await externals(), hasLength(5));
    });

    test("for a scan over a statement that it knows more about", () async {
      await statement([
        MatchingFixture.row(d(13), -140, "NORDWIND RETAIL SRL"),
        MatchingFixture.row(d(12), -30, "Pharmacy Nova"),
      ]);
      ImportEffect effect = (await preview(scan([
        [
          ["Azi"],
          ["Book Corner", "-70,00 RON"],
          ["Ieri"],
          ["Green Market", "-140,00 RON"],
          ["12 decembrie"],
          ["Pharmacy Nova", "-30,00 RON"],
          ["Bakery", "-4,00 RON"],
        ],
      ]))).effect;
      expect(effect.rows.map((r) => r.change),
          [ImportChange.added, ImportChange.changed, ImportChange.matched, ImportChange.added]);
      expect(effect.rows[1].after!.displayName, "Green Market");
      expect(effect.others, isEmpty);
    });

    test("for two stored transactions that the scan shows to be one", () async {
      // A notification and a statement named the payment differently.
      await f.notify([MatchingFixture.row(d(13), -140, "GREEN MARKET")]);
      await statement([MatchingFixture.row(d(13), -140, "NORDWIND RETAIL SRL")]);
      expect(await externals(), hasLength(2));
      ScanOutcome outcome = scan([
        [
          ["Ieri"],
          ["Green Market", "-140,00 RON"],
          ["Bakery", "-4,00 RON"],
        ],
      ]);
      List<int> said = await counts(outcome);
      expect(said.last, 0);
      await import(outcome);
      expect(await statementRows(), 1);
    });
  });

  group("a scan never deletes what a statement lists", () {
    test("on a day that it read in full without the payment", () async {
      await statement(fourDays());
      ScanOutcome outcome = scan([appDays(pharmacy: false)]);
      expect(outcome.readDays, contains(d(12)));
      ExternalImportResult r = await import(outcome);
      expect(r.deleted, 0);
      expect(await statementRows(), 4);
      expect((await externals()).map((x) => x.amount), containsAll([-9.5, -140, -30, -70, -4]));
    });

    test("when an earlier scan saw the payment too and the next one doesn't", () async {
      await statement(fourDays());
      await import(scan([appDays()]));
      expect(await externals(), hasLength(4));
      ExternalImportResult r = await import(scan([appDays(pharmacy: false)]));
      expect(r.deleted, 0);
      expect(await statementRows(), 4);
      expect(await externals(), hasLength(5));
    });

    // The app calls the payment of the 12th Green Market, and the statement calls it Nordwind Retail.
    List<ParsedRow> nordwind() => [
          MatchingFixture.row(d(13), -140, "BOOK CORNER"),
          MatchingFixture.row(d(12), -30, "NORDWIND RETAIL SRL"),
          MatchingFixture.row(d(11), -70, "CAFE LUNA"),
        ];
    List<List<String>> app(String? name) => [
          ["Ieri"],
          ["Book Corner", "-140,00 RON"],
          ["12 decembrie"],
          if (name != null) [name, "-30,00 RON"],
          ["Bakery", "-4,00 RON"],
          ["11 decembrie"],
          ["Cafe Luna", "-70,00 RON"],
        ];

    test("nor changes it when an earlier scan named it and the next one lacks it", () async {
      await statement(nordwind());
      await import(scan([app("Green Market")]));
      List<ExternalTransaction> before = await externals();
      expect(before.singleWhere((x) => x.amount == -30).displayName, "Green Market");
      int imports = (await f.db.select(f.db.externalImports).get()).length;
      int logs = await deleteLogs();
      for (int i = 0; i < 2; i++) {
        ScanOutcome outcome = scan([app(null)]);
        expect(outcome.readDays, contains(d(12)));
        expect((await preview(outcome)).effect.others, isEmpty);
        expect((await import(outcome)).changedNothing, true);
      }
      expect(await externals(), before);
      expect(await f.db.select(f.db.externalImports).get(), hasLength(imports));
      expect(await deleteLogs(), logs);
    });

    test("also when the scan brings other payments", () async {
      await statement(nordwind());
      await import(scan([app("Green Market")]));
      int logs = await deleteLogs();
      ExternalImportResult r = await import(scan([
        [
          ...app(null).sublist(0, 4),
          ["City Transport", "-3,00 RON"],
          ...app(null).sublist(4),
        ],
      ]));
      expect((r.inserted, r.deleted), (1, 0));
      expect((await externals()).singleWhere((x) => x.amount == -30).displayName, "Green Market");
      expect(await deleteLogs(), logs);
    });

    test("and a new name in the app takes the place of the old one", () async {
      await statement(nordwind());
      await import(scan([app("Green Market")]));
      ExternalImportResult r = await import(scan([app("Corner Shop")]));
      expect((r.inserted, r.deleted), (1, 1));
      expect(await externals(), hasLength(4));
      expect((await externals()).singleWhere((x) => x.amount == -30).displayName, "Corner Shop");
      expect((await f.db.externalAccountsDao.rowsOfSource(source.externalSourcePk)), hasLength(4));
    });

    // Bakery on the 14th, the payments of the 12th, and Book Corner on the 11th.
    List<List<String>> with12th(List<List<String>> payments, {bool more = false}) => [
          ["Azi"],
          ["Bakery", "-4,00 RON"],
          if (more) ["City Transport", "-3,00 RON"],
          ["12 decembrie"],
          ...payments,
          ["11 decembrie"],
          ["Book Corner", "-70,00 RON"],
        ];

    test("nor gives its place to another payment that is stored already", () async {
      // Two payments of 30 on one day, and the app stops listing the one of the statement.
      await statement([MatchingFixture.row(d(12), -30, "GREEN MARKET")], to: 12);
      await import(scan([
        with12th([["Green Market", "-30,00 RON"], ["Corner Shop", "-30,00 RON"]]),
      ]));
      expect(await externals(), hasLength(4));
      ScanOutcome next = scan([with12th([["Corner Shop", "-30,00 RON"]], more: true)]);
      expect(await counts(next), [1, 3, 0, 0]);
      await import(next);
      expect(await externals(), hasLength(5));
      expect((await externals()).where((x) => x.amount == -30).map((x) => x.displayName),
          unorderedEquals(["Green Market", "Corner Shop"]));
    });

    test("nor to the same payment of the next day", () async {
      await statement([MatchingFixture.row(d(12), -9.5, "CAFE LUNA")], to: 12);
      List<List<String>> screen(List<List<String>> payments, {bool more = false}) {
        List<List<String>> all = with12th(payments, more: more);
        all.insertAll(all.indexWhere((r) => r.first == "12 decembrie"), [
          ["Ieri"],
          ["Cafe Luna", "-9,50 RON"],
        ]);
        return all;
      }

      await import(scan([screen([["Cafe Luna", "-9,50 RON"]])]));
      expect(await externals(), hasLength(4));
      await import(scan([screen([["Pharmacy Nova", "-30,00 RON"]], more: true)]));
      expect(await externals(), hasLength(6));
      expect((await externals()).where((x) => x.amount == -9.5).map((x) => x.eventDate), [d(12), d(13)]);
    });

    test("and doesn't write it when nothing about it changes", () async {
      await statement(nordwind());
      await import(scan([app("Green Market")]));
      ExternalTransaction before = (await externals()).singleWhere((x) => x.amount == -30);
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      await import(scan([
        [
          ...app(null).sublist(0, 4),
          ["City Transport", "-3,00 RON"],
          ...app(null).sublist(4),
        ],
      ]));
      expect((await externals()).singleWhere((x) => x.amount == -30), before);
    });

    test("but what only a notification confirms loses what the scan said", () async {
      ParsedRow hold = MatchingFixture.row(d(12), -30, "GREEN MARKET")..status = ExternalRowStatus.pending;
      await f.notify([hold]);
      await import(scan([app("Green Market")]));
      expect((await externals()).singleWhere((x) => x.amount == -30).status, ExternalRowStatus.booked);
      ImportEffect effect = (await preview(scan([app(null)]))).effect;
      expect(effect.others.single.change, ImportChange.changed);
      await import(scan([app(null)]));
      expect((await externals()).singleWhere((x) => x.amount == -30).status, ExternalRowStatus.pending);
    });
  });

  // Two devices that import the same file before they sync store its rows twice (§7.9.6).
  group("rows that are stored twice", () {
    Future<void> copy(ExternalSourceRow row, {required bool ownTransaction}) async {
      String pk = "zzz-${row.externalSourceRowPk}";
      String transaction = row.externalTransactionFk!;
      if (ownTransaction) {
        ExternalTransaction t = (await f.db.externalAccountsDao.getTransaction(transaction))!;
        transaction = "e-$pk";
        await f.db
            .into(f.db.externalTransactions)
            .insert(t.copyWith(externalTransactionPk: transaction, primaryRowFk: pk));
      }
      await f.db.into(f.db.externalSourceRows).insert(row.copyWith(
            externalSourceRowPk: pk,
            firstSeen: row.firstSeen.add(const Duration(hours: 1)),
            externalTransactionFk: Value(transaction),
          ));
    }

    List<List<String>> app({bool payment = true}) => [
          ["Azi"],
          ["Bakery", "-4,00 RON"],
          if (!payment) ["City Transport", "-3,00 RON"],
          ["12 decembrie"],
          if (payment) ["Green Market", "-30,00 RON"],
          ["Pharmacy Nova", "-12,00 RON"],
          ["11 decembrie"],
          ["Book Corner", "-70,00 RON"],
        ];

    setUp(() async {
      await statement([MatchingFixture.row(d(12), -30, "GREEN MARKET")]);
      await import(scan([app()]));
      expect(await externals(), hasLength(4));
    });

    test("of the statement, with the scan's row at the later copy", () async {
      ExternalSourceRow row =
          (await f.db.externalAccountsDao.rowsOfSource(f.statements.externalSourcePk)).single;
      await copy(row, ownTransaction: true);
      await (f.db.update(f.db.externalSourceRows)
            ..where((r) => r.externalSourceFk.equals(source.externalSourcePk) & r.amount.equals(-30)))
          .write(ExternalSourceRowsCompanion(externalTransactionFk: Value("e-zzz-${row.externalSourceRowPk}")));
      await import(scan([app(payment: false)]));
      expect(await statementRows(), 1);
      expect((await externals()).where((x) => x.amount == -30), hasLength(1));
    });

    test("of the scan", () async {
      ExternalSourceRow row = (await f.db.externalAccountsDao.rowsOfSource(source.externalSourcePk))
          .firstWhere((r) => r.amount == -30);
      await copy(row, ownTransaction: false);
      await import(scan([app(payment: false)]));
      expect(await externals(), hasLength(5));
      expect((await externals()).where((x) => x.amount == -30), hasLength(1));
    });
  });

  test("a link wins over the ignored copy of a payment when the two become one", () async {
    await f.cashcaval("groceries", "Groceries", -140, d(13));
    List<List<String>> app = [
      ["Azi"],
      ["Bakery", "-4,00 RON"],
      ["Ieri"],
      ["Green Market", "-140,00 RON"],
    ];
    await import(scan([app]));
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    await statement([MatchingFixture.row(d(13), -140, "NORDWIND RETAIL SRL")]);
    for (ExternalTransaction t in (await externals()).where((x) => x.amount == -140)) {
      bool scanned = t.displayName == "Green Market";
      await f.db.into(f.db.externalMatchDecisions).insert(ExternalMatchDecisionsCompanion.insert(
            externalTransactionFk: t.externalTransactionPk,
            externalAccountFk: f.accountPk,
            kind: scanned ? ExternalDecisionKind.ignored : ExternalDecisionKind.confirmed,
            entryRef: scanned ? const Value.absent() : const Value(CashcavalEntryRef(transactionPk: "groceries")),
          ));
    }
    expect(await f.db.select(f.db.externalMatchDecisions).get(), hasLength(2));
    // The scan's copy is the older one and stays. A scan that reads the whole day joins the two.
    await import(scan([
      [
        ...app,
        ["12 decembrie"],
        ["Pharmacy Nova", "-30,00 RON"],
      ],
    ]));
    expect((await externals()).where((x) => x.amount == -140), hasLength(1));
    ExternalMatchDecision decision = (await f.db.select(f.db.externalMatchDecisions).get()).single;
    expect(decision.kind, ExternalDecisionKind.confirmed);
    expect(decision.entryRef!.transactionPk, "groceries");
  });

  group("a payment that both list is one transaction", () {
    test("whichever comes first", () async {
      await statement(fourDays());
      await import(scan([appDays()]));
      expect(await externals(), hasLength(4));
    });

    test("when the statement comes after the scan", () async {
      await import(scan([appDays()]));
      await statement(fourDays());
      expect(await externals(), hasLength(4));
    });

    test("when it happened twice on one day, two", () async {
      await statement([
        MatchingFixture.row(d(13), -9.5, "CAFE LUNA"),
        MatchingFixture.row(d(13), -9.5, "CAFE LUNA"),
      ]);
      await import(scan([
        [
          ["Ieri"],
          ["Cafe Luna", "-9,50 RON"],
          ["Cafe Luna", "-9,50 RON"],
        ],
      ]));
      expect(await externals(), hasLength(2));
    });

    // The statement prints the day of the payment and the day of the booking, and the app lists the second. The
    // scan goes back to `last`.
    List<ParsedRow> booked() => [
          MatchingFixture.row(d(8), -140, "GREEN MARKET 0031", booked: d(11)),
          MatchingFixture.row(d(9), -30, "PHARMACY NOVA", booked: d(12)),
        ];
    List<List<String>> byBooking({int last = 7}) => [
          ["12 decembrie"],
          ["Pharmacy Nova", "-30,00 RON"],
          ["11 decembrie"],
          ["Green Market", "-140,00 RON"],
          ["$last decembrie"],
          ["Bakery", "-4,00 RON"],
        ];

    test("when the app lists it by its booking day", () async {
      await statement(booked());
      await import(scan([byBooking()]));
      expect(await externals(), hasLength(3));
    });

    test("when the app lists it by its booking day and the statement comes later", () async {
      await import(scan([byBooking()]));
      await statement(booked());
      expect(await externals(), hasLength(3));
    });

    test("but not by the booking day when the scan didn't read the day of the payment", () async {
      await statement(booked());
      // The oldest day of a scan may go on below, so the 8th counts as read only from the 7th on.
      await import(scan([byBooking(last: 8)]));
      expect(await externals(), hasLength(4));
      // The next scan reads further back and finds nothing on the 8th.
      ExternalImportResult r = await import(scan([byBooking(last: 7)]));
      // The Bakery that only the earlier scan had on the 8th goes, and the one of the 7th comes.
      expect((r.inserted, r.deleted), (1, 1));
      expect(await externals(), hasLength(3));
      expect((await externals()).where((x) => x.amount == -140), hasLength(1));
    });

    test("and a second payment of that price on the booking day is another one", () async {
      // Lunch on Friday the 11th, booked on Monday the 14th, and lunch on Monday.
      List<ParsedRow> friday() => [MatchingFixture.row(d(11), -35, "LUNCH BAR", booked: d(14))];
      List<List<String>> fromThe12th = [
        ["Azi"],
        ["Lunch Bar", "-35,00 RON"],
        ["Bakery", "-4,00 RON"],
        ["12 decembrie"],
        ["City Transport", "-3,00 RON"],
      ];
      await statement(friday());
      await import(scan([fromThe12th]));
      expect(await externals(), hasLength(4));
      await statement([...friday(), MatchingFixture.row(d(14), -35, "LUNCH BAR", booked: d(16))], to: 20);
      await import(scan([
        [
          ...fromThe12th,
          ["11 decembrie"],
          ["Lunch Bar", "-35,00 RON"],
          ["9 decembrie"],
          ["City Transport", "-3,00 RON"],
        ],
      ]));
      expect(await externals(), hasLength(5));
      expect((await externals()).where((x) => x.amount == -35).map((x) => x.eventDate), [d(11), d(14)]);
    });

    test("also when that statement comes after the scan", () async {
      await import(scan([
        [
          ["Azi"],
          ["City Transport", "-3,00 RON"],
          ["Bakery", "-4,00 RON"],
          ["12 decembrie"],
          ["Pharmacy Nova", "-12,00 RON"],
        ],
      ]));
      await statement([MatchingFixture.row(d(11), -3, "CITY TRANSPORT", booked: d(14))]);
      expect(await externals(), hasLength(4));
    });

    test("and another name on the booking day is another payment", () async {
      await statement([MatchingFixture.row(d(8), -50, "NORDWIND RETAIL SRL", booked: d(11))], to: 11);
      for (int last in [10, 3]) {
        await import(scan([
          [
            ["12 decembrie"],
            ["Book Corner", "-70,00 RON"],
            ["11 decembrie"],
            ["Green Market", "-50,00 RON"],
            ["$last decembrie"],
            ["Bakery", "-4,00 RON"],
          ],
        ]));
        expect((await externals()).where((x) => x.amount == -50), hasLength(2), reason: "back to $last");
      }
    });

    test("when the statement and the app name the merchant differently", () async {
      await statement([
        MatchingFixture.row(d(13), -140, "NORDWIND RETAIL SRL"),
        MatchingFixture.row(d(12), -30, "PHARMACY NOVA"),
      ]);
      List<List<String>> app = [
        ["Azi"],
        ["Bakery", "-4,00 RON"],
        ["Ieri"],
        ["Green Market", "-140,00 RON"],
        ["12 decembrie"],
        ["Pharmacy Nova", "-30,00 RON"],
      ];
      await import(scan([app]));
      expect(await externals(), hasLength(3));
    });

    test("but not on the oldest day of the scan, which may go on below", () async {
      await statement([MatchingFixture.row(d(13), -140, "NORDWIND RETAIL SRL")]);
      List<List<String>> app = [
        ["Azi"],
        ["Bakery", "-4,00 RON"],
        ["Ieri"],
        ["Green Market", "-140,00 RON"],
      ];
      await import(scan([app]));
      expect(await externals(), hasLength(3));
      // A scan that reads on proves that nothing else of that amount is there, although it brings no new row
      // of that day.
      await import(scan([
        [
          ...app,
          ["12 decembrie"],
          ["Pharmacy Nova", "-30,00 RON"],
        ],
      ]));
      expect((await externals()).where((x) => x.amount == -140), hasLength(1));
    });

    test("nor when a row of that day could not be read", () async {
      await statement([MatchingFixture.row(d(13), -140, "NORDWIND RETAIL SRL")]);
      await import(scan([
        [
          ["Azi"],
          ["Bakery", "-4,00 RON"],
          ["Ieri"],
          ["Green Market", "-140,00 RON"],
          ["Nordwind", "procesare 140"],
          ["12 decembrie"],
          ["Pharmacy Nova", "-30,00 RON"],
        ],
      ]));
      expect((await externals()).where((x) => x.amount == -140), hasLength(2));
    });

    test("but two payments of one amount on one day under other names stay as they are", () async {
      await statement([
        MatchingFixture.row(d(13), -50, "NORDWIND RETAIL SRL"),
        MatchingFixture.row(d(13), -50, "ACME SERVICES SRL"),
      ]);
      await import(scan([
        [
          ["Ieri"],
          ["Green Market", "-50,00 RON"],
          ["Bakery", "-4,00 RON"],
        ],
      ]));
      // Nothing says which of the two it is.
      expect(await externals(), hasLength(4));
    });

    test("and payments of one amount on two days under other names stay two", () async {
      await statement([MatchingFixture.row(d(12), -50, "NORDWIND RETAIL SRL")]);
      await import(scan([
        [
          ["Ieri"],
          ["Green Market", "-50,00 RON"],
          ["Bakery", "-4,00 RON"],
        ],
      ]));
      expect(await externals(), hasLength(3));
    });

    // A statement with one date column, which is the booking day.
    Future<void> bookedOnly(int day, double amount, String name) => statement([
          ParsedRow(
            eventDate: d(day),
            eventDateFromBooking: true,
            bookingDate: d(day),
            amount: amount,
            counterparty: name,
            lineText: name,
          ),
        ]);
    List<List<String>> on7(String name, String amount, {int last = 1}) => [
          ["Azi"],
          ["Book Corner", "-70,00 RON"],
          ["7 decembrie"],
          [name, amount],
          ["$last decembrie"],
          ["Bakery", "-4,00 RON"],
        ];

    for (int gap in [0, 1, 2, 3, 5, 6]) {
      test("and one that is booked $gap days later under another name is ${gap == 0 ? "the same" : "another"}",
          () async {
        await bookedOnly(7 + gap, -50, "NORDWIND RETAIL SRL");
        await import(scan([on7("Green Market", "-50,00 RON")]));
        expect(await externals(), hasLength(gap == 0 ? 3 : 4));
      });
    }

    test("and one booked on that day may be a payment of the days before, unless the scan read them", () async {
      await bookedOnly(7, -50, "NORDWIND RETAIL SRL");
      await import(scan([on7("Green Market", "-50,00 RON", last: 3)]));
      expect(await externals(), hasLength(4));
      // Another payment of that amount in those days leaves it open which one the bank means.
      List<List<String>> screen = on7("Green Market", "-50,00 RON");
      await import(scan([
        [
          ...screen.sublist(0, 4),
          ["5 decembrie"],
          ["Corner Shop", "-50,00 RON"],
          ...screen.sublist(4),
        ],
      ]));
      expect((await externals()).where((x) => x.amount == -50), hasLength(3));
    });

    test("and one that is booked days later under its own name is the same", () async {
      await bookedOnly(10, -50, "GREEN MARKET 0031");
      await import(scan([on7("Green Market", "-50,00 RON")]));
      expect(await externals(), hasLength(3));
    });

    test("and a cash withdrawal is joined on its own day only", () async {
      await bookedOnly(9, -200, "ATM NORTHBANK 0042");
      await import(scan([on7("Retragere numerar", "-200,00 RON")]));
      expect(await externals(), hasLength(4));
      await bookedOnly(7, -200, "ATM NORTHBANK 0042");
      expect((await externals()).where((x) => x.amount == -200), hasLength(1));
    });

    test("and keeps the statement's day of the payment", () async {
      await statement(booked());
      await import(scan([byBooking()]));
      expect((await externals()).map((x) => x.eventDate), [d(7), d(8), d(9)]);
      // Reading both again changes nothing.
      await import(scan([byBooking()]));
      await statement(booked());
      expect((await externals()).map((x) => x.eventDate), [d(7), d(8), d(9)]);
    });

    test("and the same coffee every other day keeps its days", () async {
      await statement([
        for (int day in [7, 9, 11]) MatchingFixture.row(d(day), -9.5, "CAFE LUNA", booked: d(day + 2)),
      ], to: 13);
      await import(scan([
        [
          for (int day in [11, 9, 7]) ...[
            ["$day decembrie"],
            ["Cafe Luna", "-9,50 RON"],
          ],
        ],
      ]));
      expect((await externals()).map((x) => x.eventDate), [d(7), d(9), d(11)]);
    });

    test("when it is cut by the edge of the screen in one of the snapshots", () async {
      await statement(fourDays());
      ScanTemplate template = ScanTemplate(
        fields: {
          "amount": r"(?<sign>[-+])(?<amount>[\d.,]+) RON$",
          "merchant": r"^(?<merchant>[^|]+?) \|",
        },
        headingPattern: r"^(?<date>Azi|Ieri|\d+ \w+)$",
        decimalSeparator: ",",
      );
      for (ScanRowReader reader in [const GenericScanRowReader(), template]) {
        ScanOutcome outcome = scan([appDays().sublist(0, 6), appDays().sublist(3)], reader: reader, cutFirst: true);
        expect(outcome.transactions, hasLength(4), reason: "$reader");
        expect(outcome.gaps, 0, reason: "$reader");
      }
    });
  });
}

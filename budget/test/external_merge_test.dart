import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// The merge engine (EA2) on the worked examples of docs/features/external-accounts.md §7.6. Data is
// invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late ExternalAccount account;
  late Map<ExternalSourceKind, ExternalSource> sources;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "0"});
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    await db.into(db.wallets).insert(WalletsCompanion.insert(
        walletPk: Value("0"), name: "Card", order: 0, currency: Value("ron")));
    account = await db.externalAccountsDao.createAccount(
      walletPk: "0",
      currency: "ron",
      name: "Northbank card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10, 1),
    );
    sources = {};
    for (ExternalSourceKind kind in ExternalSourceKind.values) {
      sources[kind] = await db.externalAccountsDao
          .sourceOfKind(account.externalAccountPk, kind, label: kind.name);
    }
  });
  tearDown(() => db.close());

  // Converts euros at 4.97 lei, the day's rate of Example 3.
  ExternalImporter importer({bool withRates = true}) => ExternalImporter(db,
      convert: withRates
          ? (amount, currency, day) => currency.toLowerCase() == "eur" ? amount * 4.97 : null
          : null);

  Future<ExternalImportResult> import(ExternalSourceKind kind, List<ParsedRow> rows,
          {DateTime? periodStart, DateTime? periodEnd, ExternalImporter? using}) =>
      (using ?? importer()).apply(ExternalImportRequest(
        accountPk: account.externalAccountPk,
        sourcePk: sources[kind]!.externalSourcePk,
        rows: rows,
        periodStart: periodStart,
        periodEnd: periodEnd,
        complete: kind == ExternalSourceKind.statement,
      ));

  Future<List<ExternalTransaction>> transactions() => (db.select(db.externalTransactions)
        ..orderBy([(t) => OrderingTerm.asc(t.eventDate), (t) => OrderingTerm.asc(t.externalTransactionPk)]))
      .get();

  Future<List<ExternalSourceRow>> rowsOf(String pk) => (db.select(db.externalSourceRows)
        ..where((r) => r.externalTransactionFk.equals(pk)))
      .get();

  int bits(Iterable<ExternalSourceKind> kinds) =>
      kinds.fold(0, (sum, kind) => sum | 1 << kind.index);

  test('example 1: a notification, a bank row and a statement line become one transaction',
      () async {
    await db.externalAccountsDao.saveRule(MerchantRenameRulesCompanion.insert(
      pattern: "ZIPRIDE*",
      displayName: "ZipRide",
      origin: RenameRuleOrigin.manual,
    ));
    await import(ExternalSourceKind.notification, [
      ParsedRow(
        eventDate: DateTime(2026, 11, 3, 18, 42),
        eventTimeKnown: true,
        status: ExternalRowStatus.pending,
        amount: -23.4,
        counterparty: "ZIPRIDE*TRIP",
        sourceId: "n:card-4821@2026-11-03T18:40",
      ),
    ]);
    List<ExternalTransaction> after = await transactions();
    expect(after, hasLength(1));
    String founder = after.single.externalTransactionPk;
    expect(founder, startsWith("e-"));
    expect(after.single.status, ExternalRowStatus.pending);

    await import(ExternalSourceKind.psd2, [
      ParsedRow(
        eventDate: DateTime(2026, 11, 3),
        bookingDate: DateTime(2026, 11, 5),
        amount: -23.4,
        counterparty: "POS 03/11/2026 ZIPRIDE*TRIP AMSTERDAM NL",
        sourceId: "771204",
      ),
    ]);
    await import(
      ExternalSourceKind.statement,
      [
        ParsedRow(
          eventDate: DateTime(2026, 11, 3),
          bookingDate: DateTime(2026, 11, 5),
          amount: -23.4,
          counterparty: "ZIPRIDE*TRIP AMSTERDAM",
          lineText: "03.11 05.11 ZIPRIDE*TRIP AMSTERDAM 23.40",
        ),
      ],
      periodStart: DateTime(2026, 10, 6),
      periodEnd: DateTime(2026, 12, 5),
    );
    ExternalTransaction e1 = (await transactions()).single;
    expect(e1.externalTransactionPk, founder);
    expect(e1.status, ExternalRowStatus.booked);
    expect([e1.amount, e1.eventDate, e1.eventTimeKnown, e1.bookingDate],
        [-23.4, DateTime(2026, 11, 3, 18, 42), true, DateTime(2026, 11, 5)]);
    expect(e1.sourceKinds, bits([
      ExternalSourceKind.notification,
      ExternalSourceKind.psd2,
      ExternalSourceKind.statement,
    ]));
    expect(e1.displayName, "ZipRide");
    expect(await rowsOf(founder), hasLength(3));
  });

  test('example 2: two equal coffees stay two transactions, one bank row each', () async {
    ParsedRow coffee(int hour, int minute) => ParsedRow(
          eventDate: DateTime(2026, 11, 4, hour, minute),
          eventTimeKnown: true,
          status: ExternalRowStatus.pending,
          amount: -9.5,
          counterparty: "CAFE LUNA",
          sourceId: "n:cafe@$hour:$minute",
        );
    await import(ExternalSourceKind.notification, [coffee(8, 10), coffee(8, 55)]);
    expect(await transactions(), hasLength(2));
    ParsedRow bank(String ref) => ParsedRow(
          eventDate: DateTime(2026, 11, 4),
          bookingDate: DateTime(2026, 11, 5),
          amount: -9.5,
          counterparty: "CAFE LUNA",
          sourceId: ref,
        );
    await import(ExternalSourceKind.psd2, [bank("P2"), bank("P3")]);
    List<ExternalTransaction> after = await transactions();
    expect(after, hasLength(2));
    for (ExternalTransaction t in after) {
      expect(t.sourceKinds, bits([ExternalSourceKind.notification, ExternalSourceKind.psd2]));
      expect(t.status, ExternalRowStatus.booked);
    }
  });

  test('equal payments with known times join by closest time', () async {
    ParsedRow coffee(int hour, int minute, String ref) => ParsedRow(
          eventDate: DateTime(2026, 11, 4, hour, minute),
          eventTimeKnown: true,
          amount: -9.5,
          counterparty: "CAFE LUNA",
          sourceId: ref,
          lineText: ref,
        );
    await import(ExternalSourceKind.notification, [
      for (int hour = 8; hour < 16; hour++) coffee(hour, 10, "n$hour"),
    ]);
    await import(ExternalSourceKind.scan, [
      for (int hour = 15; hour >= 8; hour--) coffee(hour, 11, "a$hour"),
    ]);
    List<ExternalTransaction> after = await transactions();
    expect(after, hasLength(8));
    for (ExternalTransaction t in after) {
      List<ExternalSourceRow> rows = await rowsOf(t.externalTransactionPk);
      expect(rows, hasLength(2));
      expect(rows.map((r) => r.eventDate.hour).toSet(), hasLength(1));
    }
  });

  test('example 3: a foreign purchase joins by its original amount, or by the day\'s rate',
      () async {
    for (bool bankKnowsOriginal in [true, false]) {
      await db.delete(db.externalSourceRows).go();
      await db.delete(db.externalTransactions).go();
      await import(ExternalSourceKind.notification, [
        ParsedRow(
          eventDate: DateTime(2026, 11, 12, 19, 5),
          eventTimeKnown: true,
          status: ExternalRowStatus.pending,
          originalAmount: -12,
          originalCurrency: "EUR",
          counterparty: "BOOKNOOK LISBOA",
          sourceId: "n:booknook",
        ),
      ]);
      await import(ExternalSourceKind.psd2, [
        ParsedRow(
          eventDate: DateTime(2026, 11, 12),
          bookingDate: DateTime(2026, 11, 14),
          amount: -61.18,
          originalAmount: bankKnowsOriginal ? -12 : null,
          originalCurrency: bankKnowsOriginal ? "EUR" : null,
          counterparty: "BOOKNOOK LISBOA",
          sourceId: "P4",
        ),
      ]);
      ExternalTransaction t = (await transactions()).single;
      expect([t.amount, t.eventDate, t.originalAmount, t.originalCurrency],
          [-61.18, DateTime(2026, 11, 12, 19, 5), -12, "eur"],
          reason: "bank knows the original: $bankKnowsOriginal");
    }
  });

  group('a payment of 12.00 EUR, 59.64 lei at the rate of its day,', () {
    ParsedRow notified({double? amount, String id = "n:booknook"}) => ParsedRow(
          eventDate: DateTime(2026, 11, 12, 19, 5),
          eventTimeKnown: true,
          amount: amount,
          originalAmount: amount == null ? -12 : null,
          originalCurrency: amount == null ? "EUR" : null,
          counterparty: "BOOKNOOK LISBOA",
          sourceId: id,
        );
    ParsedRow booked(double amount, {String merchant = "BOOKNOOK LISBOA", String id = "P4"}) => ParsedRow(
          eventDate: DateTime(2026, 11, 12),
          amount: amount,
          counterparty: merchant,
          sourceId: id,
        );

    // The rate that the bank used may be up to 5 % off, on either side.
    for ((double, bool) c in [(-62.77, true), (-62.78, false), (-56.81, true), (-56.79, false)]) {
      test('${c.$2 ? "is" : "isn't"} the one that the bank books at ${c.$1}', () async {
        await import(ExternalSourceKind.notification, [notified()]);
        await import(ExternalSourceKind.psd2, [booked(c.$1)]);
        expect(await transactions(), hasLength(c.$2 ? 1 : 2));
      });
    }

    // 57.50 is 3.7 % away from the rate of the day, and 59.40 is 0.4 %.
    for ((double, String, int, bool) c in [
      (-57.50, "BOOKNOOK LISBOA 0123", 12, true),
      (-57.50, "BOOKNOOKS LISBOA", 13, true),
      (-57.50, "BOOK CORNER", 12, false),
      (-57.50, "BOOKNOOK LISBOA", 11, false),
      (-59.40, "BOOKNOOK LISBOA", 11, true),
    ]) {
      test('${c.$4 ? "is" : "isn't"} ${c.$2} at ${c.$1} on the ${c.$3}th', () async {
        await import(ExternalSourceKind.notification, [notified()]);
        await import(ExternalSourceKind.psd2, [
          ParsedRow(
              eventDate: DateTime(2026, 11, c.$3), amount: c.$1, counterparty: c.$2, sourceId: "P4"),
        ]);
        expect(await transactions(), hasLength(c.$4 ? 1 : 2));
      });
    }

    test('is no payment of the same size at another shop', () async {
      await import(ExternalSourceKind.notification, [notified()]);
      await import(ExternalSourceKind.psd2, [booked(-61.18, merchant: "GADGETHUB")]);
      expect(await transactions(), hasLength(2));
    });

    test('takes the closer of two at one shop, and leaves one that a notification reported', () async {
      await import(ExternalSourceKind.notification, [notified(), notified(amount: -59.80, id: "n:lei")]);
      await import(ExternalSourceKind.psd2, [booked(-62.40, id: "P4"), booked(-59.80, id: "P5")]);
      List<ExternalTransaction> all = await transactions();
      expect({for (ExternalTransaction t in all) t.amount: t.originalAmount}, {-62.40: -12.0, -59.80: null});

      await db.delete(db.externalSourceRows).go();
      await db.delete(db.externalTransactions).go();
      await import(ExternalSourceKind.notification, [notified()]);
      await import(ExternalSourceKind.psd2, [booked(-62.40, id: "P4"), booked(-60.10, id: "P5")]);
      all = await transactions();
      expect({for (ExternalTransaction t in all) t.amount: t.originalAmount}, {-60.10: -12.0, -62.40: null});
    });
  });

  test('example 4: a statement after a CSV export keeps the transactions and their decisions',
      () async {
    List<String> merchants = [
      for (int i = 0; i < 12; i++) "MERCHANT ${String.fromCharCode(65 + i)}${String.fromCharCode(65 + i)}${String.fromCharCode(65 + i)}"
    ];
    List<ParsedRow> csv = [
      for (int i = 0; i < 12; i++)
        ParsedRow(
          eventDate: DateTime(2026, 10, 7 + i),
          amount: -(10.0 + i),
          counterparty: merchants[i],
          lineText: "${merchants[i]} csv",
        ),
    ];
    await import(ExternalSourceKind.statement, csv,
        periodStart: DateTime(2026, 10, 6), periodEnd: DateTime(2026, 10, 20));
    List<ExternalTransaction> first = await transactions();
    expect(first, hasLength(12));
    for (ExternalTransaction t in first) {
      await db.into(db.externalMatchDecisions).insert(ExternalMatchDecisionsCompanion.insert(
            externalTransactionFk: t.externalTransactionPk,
            externalAccountFk: account.externalAccountPk,
            kind: ExternalDecisionKind.ignored,
          ));
    }
    int logsBefore = (await db.select(db.deleteLogs).get()).length;

    List<ParsedRow> pdf = [
      for (int i = 0; i < 12; i++)
        ParsedRow(
          eventDate: DateTime(2026, 10, 7 + i),
          amount: -(10.0 + i),
          counterparty: merchants[i],
          lineText: "${merchants[i]} pdf line",
        ),
      for (int i = 0; i < 16; i++)
        ParsedRow(
          eventDate: DateTime(2026, 10, 20 + i ~/ 2),
          amount: -(50.0 + i),
          counterparty: "OTHER SHOP ${String.fromCharCode(65 + i)}",
          lineText: "OTHER SHOP ${String.fromCharCode(65 + i)}",
        ),
    ];
    ExternalImportResult second = await import(ExternalSourceKind.statement, pdf,
        periodStart: DateTime(2026, 10, 6), periodEnd: DateTime(2026, 11, 5));
    expect([second.inserted, second.deleted, second.newTransactions], [28, 12, 16]);
    List<DeleteLog> logs = (await db.select(db.deleteLogs).get()).skip(logsBefore).toList();
    expect(logs.where((l) => l.type == DeleteLogType.ExternalSourceRow), hasLength(12));
    expect(logs.where((l) => l.type == DeleteLogType.ExternalTransaction), isEmpty);
    List<ExternalTransaction> after = await transactions();
    expect(after, hasLength(28));
    expect(
        after.map((t) => t.externalTransactionPk).toSet()
            .containsAll(first.map((t) => t.externalTransactionPk)),
        isTrue);
    expect(await db.select(db.externalMatchDecisions).get(), hasLength(12));

    // The same statement again finds the same references with the same values.
    int rowsModified = (await db.select(db.externalSourceRows).get())
        .where((r) => r.dateTimeModified != null)
        .length;
    ExternalImportResult again = await import(ExternalSourceKind.statement, pdf,
        periodStart: DateTime(2026, 10, 6), periodEnd: DateTime(2026, 11, 5));
    expect(again.changedNothing, isTrue);
    expect(again.importPk, isNull);
    expect((await db.select(db.externalImports).get()), hasLength(2));
    expect(
        (await db.select(db.externalSourceRows).get())
            .where((r) => r.dateTimeModified != null)
            .length,
        rowsModified);
  });

  test('a merge-locked transaction takes no new rows', () async {
    await import(ExternalSourceKind.notification, [
      ParsedRow(
        eventDate: DateTime(2026, 11, 3, 18, 42),
        eventTimeKnown: true,
        amount: -23.4,
        counterparty: "ZIPRIDE*TRIP",
        sourceId: "n:1",
      ),
    ]);
    ExternalTransaction t = (await transactions()).single;
    await (db.update(db.externalTransactions)
          ..where((x) => x.externalTransactionPk.equals(t.externalTransactionPk)))
        .write(const ExternalTransactionsCompanion(mergeLocked: Value(true)));
    await import(ExternalSourceKind.psd2, [
      ParsedRow(
        eventDate: DateTime(2026, 11, 3),
        amount: -23.4,
        counterparty: "ZIPRIDE*TRIP",
        sourceId: "P1",
      ),
    ]);
    expect(await transactions(), hasLength(2));
  });

  test('rows whose account amounts differ join by their original amounts, and disagree',
      () async {
    await import(ExternalSourceKind.notification, [
      ParsedRow(
        eventDate: DateTime(2026, 11, 12, 19, 5),
        eventTimeKnown: true,
        amount: -61,
        originalAmount: -12,
        originalCurrency: "EUR",
        counterparty: "BOOKNOOK LISBOA",
        sourceId: "n:booknook",
      ),
    ]);
    await import(ExternalSourceKind.psd2, [
      ParsedRow(
        eventDate: DateTime(2026, 11, 12),
        amount: -61.18,
        originalAmount: -12,
        originalCurrency: "EUR",
        counterparty: "BOOKNOOK LISBOA",
        sourceId: "P4",
      ),
    ]);
    ExternalTransaction t = (await transactions()).single;
    expect([t.amount, t.sourcesDisagree], [-61.18, true]);
  });

  test('a statement row outside the period stays, and other sources\' rows always stay',
      () async {
    await import(ExternalSourceKind.notification, [
      ParsedRow(
        eventDate: DateTime(2026, 11, 4, 9),
        eventTimeKnown: true,
        amount: -12,
        counterparty: "CAFE LUNA",
        sourceId: "n:luna",
      ),
    ]);
    await import(
      ExternalSourceKind.statement,
      [
        ParsedRow(eventDate: DateTime(2026, 9, 30), amount: -5, counterparty: "OLD", lineText: "OLD"),
        ParsedRow(eventDate: DateTime(2026, 10, 10), amount: -7, counterparty: "MID", lineText: "MID"),
      ],
      periodStart: DateTime(2026, 9, 6),
      periodEnd: DateTime(2026, 10, 31),
    );
    // The next statement covers Oct 6 – Nov 5 and lists neither row nor the coffee.
    await import(ExternalSourceKind.statement, [
      ParsedRow(eventDate: DateTime(2026, 11, 1), amount: -9, counterparty: "NEW", lineText: "NEW"),
    ], periodStart: DateTime(2026, 10, 6), periodEnd: DateTime(2026, 11, 5));
    List<String> names = [for (ExternalTransaction t in await transactions()) t.counterparty!];
    expect(names, ["OLD", "NEW", "CAFE LUNA"]);
  });
}

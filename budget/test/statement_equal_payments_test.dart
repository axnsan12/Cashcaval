import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';

// Payments of the same day, amount and text on several statements (docs/features/external-accounts.md §7.3): a statement
// that follows another one lists other payments, and one that overlaps it lists the same ones. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late MatchingFixture f;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });
  setUp(() async {
    f = MatchingFixture();
    await f.setUp(matchFrom: DateTime(2026, 10, 1));
  });
  tearDown(() => f.tearDown());

  // The page and the line of a row, which differ between two statements.
  int line = 0;
  ParsedRow row(int month, int day, double amount, String text) => ParsedRow(
        eventDate: DateTime(2026, month, day),
        amount: amount,
        counterparty: text,
        lineText: text,
        raw: {"line": "${line++} $text"},
        parserVersion: "btDirect@1",
      );

  ExternalImportRequest request(List<ParsedRow> rows, DateTime start, DateTime end, double? opening, double? closing,
          {ExternalTotalsCheck check = ExternalTotalsCheck.passed, Set<int> leftOut = const {}}) =>
      ExternalImportRequest(
        accountPk: f.accountPk,
        sourcePk: f.statements.externalSourcePk,
        rows: rows,
        periodStart: start,
        periodEnd: end,
        complete: true,
        totals: ImportTotals(openingBalance: opening, closingBalance: closing, check: check),
        choices: ImportChoices(leftOut: leftOut),
      );
  Future<ExternalImportResult> import(List<ParsedRow> rows, DateTime start, DateTime end,
          {double? opening, double? closing, ExternalTotalsCheck check = ExternalTotalsCheck.passed}) =>
      ExternalImporter(f.db).apply(request(rows, start, end, opening, closing, check: check));

  Future<List<double>> amountsOf(String name) async => [
        for (ExternalTransaction x in await f.db.select(f.db.externalTransactions).get())
          if (x.counterparty == name) x.amount!,
      ];
  Future<double> total() async => [
        for (ExternalTransaction x in await f.db.select(f.db.externalTransactions).get()) x.amount!,
      ].fold<double>(0, (a, b) => a + b);

  // Two card statements that list payments by the day they were made. A tram ticket of November 4 is on the first, and
  // another one, which posted later, on the second.
  Future<ExternalImportResult> october() {
    line = 100;
    return import([
      row(10, 6, -20, "Bakery"),
      row(11, 4, -3, "Tram"),
      row(11, 5, -48, "Bookshop"),
    ], DateTime(2026, 10, 6), DateTime(2026, 11, 5), opening: -100, closing: -171);
  }

  ExternalImportRequest novembers() {
    line = 200;
    return request([
      row(11, 4, -3, "Tram"),
      row(11, 18, -79.5, "Market"),
      row(12, 4, -6, "Kiosk"),
    ], DateTime(2026, 11, 6), DateTime(2026, 12, 5), -171, -259.5);
  }

  Future<ExternalImportResult> november() => ExternalImporter(f.db).apply(novembers());

  test("two statements that follow one another each count their own payment", () async {
    await october();
    await november();
    expect(await amountsOf("Tram"), [-3, -3]);
    expect(await total(), -159.5);
    // The same files again change nothing.
    expect((await october()).changedNothing, isTrue);
    expect((await november()).changedNothing, isTrue);
  });

  test("the preview shows the second payment as a new one", () async {
    await october();
    ImportEffect effect = await ExternalImporter(f.db).tryOut(novembers());
    expect([for (ImportedTransaction t in effect.rows) t.change], everyElement(ImportChange.added));
    expect(effect.others, isEmpty);
    await november();
    effect = await ExternalImporter(f.db).tryOut(novembers());
    expect([for (ImportedTransaction t in effect.rows) t.change], everyElement(ImportChange.matched));
  });

  test("also when the later one is imported first", () async {
    await november();
    await october();
    expect(await amountsOf("Tram"), [-3, -3]);
    expect((await november()).changedNothing, isTrue);
    expect((await october()).changedNothing, isTrue);
  });

  test("two exports whose rows overlap by a few days, and whose balances follow one another", () async {
    Future<void> first() => import([
          row(10, 6, -20, "Bakery"),
          row(11, 4, -3, "Tram"),
          row(11, 5, -48, "Bookshop"),
        ], DateTime(2026, 10, 6), DateTime(2026, 11, 5), opening: -100, closing: -171);
    Future<void> second() => import([
          row(11, 4, -3, "Tram"),
          row(11, 18, -79.5, "Market"),
          row(12, 4, -6, "Kiosk"),
        ], DateTime(2026, 11, 4), DateTime(2026, 12, 4), opening: -171, closing: -259.5);
    await first();
    await second();
    expect(await amountsOf("Tram"), [-3, -3]);
    // The first one's other rows of the days they share stay.
    expect(await amountsOf("Bookshop"), [-48]);
    await first();
    await second();
    expect(await total(), -159.5);
  });

  test("an overlapping export counts its payments once", () async {
    await import([
      row(11, 2, -20, "Bakery"),
      row(11, 14, -3, "Tram"),
      row(11, 14, -3, "Tram"),
    ], DateTime(2026, 11, 2), DateTime(2026, 11, 14), opening: 500, closing: 474);
    await import([
      row(11, 14, -3, "Tram"),
      row(11, 14, -3, "Tram"),
      row(11, 28, -79.5, "Market"),
    ], DateTime(2026, 11, 14), DateTime(2026, 11, 28), opening: 480, closing: 394.5);
    expect(await amountsOf("Tram"), [-3, -3]);
    expect(await total(), -105.5);
  });

  test("overlapping exports whose shared payments cancel each other out count them once", () async {
    // The second one opens at the balance at which the first one closed, because the refund undid the payment.
    await import([
      row(11, 2, -20, "Bakery"),
      row(11, 14, -50, "Shop"),
      row(11, 14, 50, "Shop"),
    ], DateTime(2026, 11, 2), DateTime(2026, 11, 14), opening: 500, closing: 480);
    await import([
      row(11, 14, -50, "Shop"),
      row(11, 14, 50, "Shop"),
      row(11, 28, -79.5, "Market"),
    ], DateTime(2026, 11, 14), DateTime(2026, 11, 28), opening: 480, closing: 400.5);
    expect(await amountsOf("Shop"), unorderedEquals([-50, 50]));
  });

  // Two exports that share the last day of the first one, on which a refund undid a payment. The second one prints the
  // refund on another page, so it takes over the row of the refund alone.
  group("a payment and its refund on two overlapping exports", () {
    ParsedRow at(int page, int day, double amount, String text) =>
        row(11, day, amount, text)..raw = {"page": page, "line": text};
    ExternalImportRequest first({Set<int> leftOut = const {}}) => request(
        [at(1, 2, -20, "Bakery"), at(1, 14, -50, "Shop"), at(2, 14, 50, "Shop")],
        DateTime(2026, 11, 2), DateTime(2026, 11, 14), 500, 480, leftOut: leftOut);
    ExternalImportRequest second({bool evening = false}) => request([
          at(1, 14, -50, "Shop"),
          at(1, 14, 50, "Shop"),
          if (evening) at(1, 14, -9, "Cafe"),
          at(1, 28, -79.5, "Market"),
        ], DateTime(2026, 11, 14), DateTime(2026, 11, 28), 480, evening ? 391.5 : 400.5);

    for (bool evening in [false, true]) {
      test("count once each, in any order and again${evening ? ", with a payment of the same evening" : ""}", () async {
        for (List<ExternalImportRequest Function()> order in [
          [first, () => second(evening: evening), () => second(evening: evening), first],
          [() => second(evening: evening), first, first, () => second(evening: evening)],
        ]) {
          for (ExternalImportRequest Function() statement in order) {
            await ExternalImporter(f.db).apply(statement());
          }
          expect(await amountsOf("Shop"), unorderedEquals([-50, 50]));
          await f.db.delete(f.db.externalSourceRows).go();
          await f.db.delete(f.db.externalTransactions).go();
          await f.db.delete(f.db.externalImports).go();
        }
      });
    }

    test("count once each when the user left one out of the first export", () async {
      await ExternalImporter(f.db).apply(first(leftOut: {2}));
      expect(await amountsOf("Shop"), [-50]);
      await ExternalImporter(f.db).apply(second());
      await ExternalImporter(f.db).apply(first());
      expect(await amountsOf("Shop"), unorderedEquals([-50, 50]));
    });
  });

  group("the later statement's ticket, after the user deleted the earlier one's", () {
    late ExternalSourceRow second;
    setUp(() async {
      await october();
      await november();
      List<ExternalSourceRow> trams = (await f.db.select(f.db.externalSourceRows).get())
          .where((r) => r.counterparty == "Tram")
          .toList();
      ExternalSourceRow first = trams.singleWhere((r) => r.sourceRef.endsWith("#1"));
      second = trams.singleWhere((r) => r != first);
      await f.db.externalAccountsDao.deleteRow(first.externalSourceRowPk);
      await f.db.externalAccountsDao.deleteEmptyTransactions([first.externalTransactionFk!]);
    });

    test("stays one when Cashcaval 7.4.0 imports the statement again", () async {
      // That version knows no marks, so it stores the ticket with a plain number.
      ExternalImport import = (await (f.db.select(f.db.externalImports)
                ..where((i) => i.externalImportPk.equals(second.externalImportFk!)))
              .getSingle())
          .copyWith(externalImportPk: "of 7.4.0");
      await f.db.into(f.db.externalImports).insert(import);
      ExternalTransaction ticket =
          (await f.db.externalAccountsDao.getTransaction(second.externalTransactionFk!))!;
      await f.db.into(f.db.externalTransactions).insert(ticket.copyWith(externalTransactionPk: "e-copy"));
      await f.db.into(f.db.externalSourceRows).insert(second.copyWith(
            externalSourceRowPk: "copy",
            sourceRef: second.sourceRef.split("@").first,
            externalImportFk: const Value("of 7.4.0"),
            externalTransactionFk: const Value("e-copy"),
          ));
      expect(await amountsOf("Tram"), [-3, -3]);
      await ExternalImporter(f.db).consolidateAccount(f.accountPk);
      expect(await amountsOf("Tram"), [-3]);
    });

    test("stays one when the end of the period was changed, and a second one is added", () async {
      ExternalImportRequest shorter(int tickets) {
        line = 200;
        return request([
          for (int i = 0; i < tickets; i++) row(11, 4, -3, "Tram"),
          row(11, 18, -79.5, "Market"),
          row(12, 4, -6, "Kiosk"),
        ], DateTime(2026, 11, 6), DateTime(2026, 12, 4), -171, -259.5);
      }

      await ExternalImporter(f.db).apply(shorter(1));
      expect(await amountsOf("Tram"), [-3]);
      await ExternalImporter(f.db).apply(shorter(2));
      await ExternalImporter(f.db).consolidateAccount(f.accountPk);
      expect(await amountsOf("Tram"), [-3, -3]);
    });
  });

  test("a payment that the day's later export lists as well is added", () async {
    await import([row(11, 2, -20, "Bakery"), row(11, 14, -3, "Tram")], DateTime(2026, 11, 2), DateTime(2026, 11, 14),
        opening: 500, closing: 477);
    await import([row(11, 14, -3, "Tram"), row(11, 14, -3, "Tram"), row(11, 28, -79.5, "Market")],
        DateTime(2026, 11, 14), DateTime(2026, 11, 28), opening: 480, closing: 394.5);
    expect(await amountsOf("Tram"), [-3, -3]);
  });

  test("a card statement after an export in the middle of its cycle counts its payments once", () async {
    // The statement prints only its end, so its start is the day after the export.
    await import([row(11, 7, -20, "Bakery"), row(11, 14, -3, "Tram")], DateTime(2026, 11, 6), DateTime(2026, 11, 20),
        opening: -171, closing: -194);
    await import([row(11, 7, -20, "Bakery"), row(11, 14, -3, "Tram"), row(11, 28, -79.5, "Market")],
        DateTime(2026, 11, 21), DateTime(2026, 12, 5), opening: -171, closing: -273.5);
    expect(await amountsOf("Tram"), [-3]);
    expect(await total(), -102.5);
  });

  test("the two statements uploaded again bring back a payment that an earlier version left out", () async {
    await october();
    await november();
    // Up to 7.4.0, the second ticket took the row of the first one.
    ExternalSourceRow first = (await f.db.select(f.db.externalSourceRows).get())
        .singleWhere((r) => r.counterparty == "Tram" && r.sourceRef.endsWith("#1"));
    await f.db.externalAccountsDao.deleteRow(first.externalSourceRowPk);
    await f.db.externalAccountsDao.deleteEmptyTransactions([first.externalTransactionFk!]);
    await (f.db.update(f.db.externalSourceRows)..where((r) => r.counterparty.equals("Tram")))
        .write(ExternalSourceRowsCompanion(sourceRef: Value(first.sourceRef)));
    expect(await amountsOf("Tram"), [-3]);

    expect((await november()).changedNothing, isTrue);
    await october();
    expect(await amountsOf("Tram"), [-3, -3]);
    expect((await november()).changedNothing, isTrue);
    expect((await october()).changedNothing, isTrue);
  });

  test("balances that failed their check prove nothing", () async {
    // The second export starts at the last day of the first one, and its balance column was read wrong.
    List<ParsedRow> tram() => [row(11, 14, -3, "Tram")];
    for (ExternalTotalsCheck check in [ExternalTotalsCheck.acceptedByUser, ExternalTotalsCheck.notApplicable]) {
      await import([row(11, 2, -20, "Bakery"), ...tram()], DateTime(2026, 11, 2), DateTime(2026, 11, 14),
          opening: 500, closing: 477);
      await import([...tram(), row(11, 28, -79.5, "Market")], DateTime(2026, 11, 14), DateTime(2026, 11, 28),
          opening: 477, closing: 394.5, check: check);
      expect(await amountsOf("Tram"), [-3], reason: check.name);
    }
  });
}

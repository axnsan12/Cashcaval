import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/statementRates.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';

// The bank's rate on linked Cashcaval transactions (docs/features/external-accounts.md §9, item 5):
// written for confirmed, created and automatic links to booked foreign-currency rows, kept when the
// user set a rate, refused when implausible, and cleared when the link goes. Data is invented. The
// day's rate is 0.20 EUR per RON; 12.00 EUR booked as 61.18 RON is 0.196.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  MatchingFixture f = MatchingFixture();
  DateTime dec(int day) => DateTime(2026, 12, day, 12);
  const double bankRate = 12 / 61.18;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });
  setUp(() async {
    await f.setUp();
    currentDatedRates =
        DatedRates(snapshots: {}, customChanges: {}, todaysRates: {"usd": 1, "ron": 5, "eur": 1});
  });
  tearDown(() async {
    currentDatedRates = DatedRates.empty();
    await f.tearDown();
  });

  ParsedRow fx(double amount, double original, {String currency = "EUR", String name = "BOOKNOOK LISBOA"}) =>
      MatchingFixture.row(dec(12), amount, name,
          booked: dec(14), originalAmount: original, originalCurrency: currency);

  Future<void> statement(List<ParsedRow> rows) =>
      f.statement(rows, DateTime(2026, 11, 6), DateTime(2026, 12, 31));

  Future<Transaction> t(String pk) async => (await f.db.tryGetTransactionFromPk(pk))!;

  test("an automatic link writes the rate, and the same amounts again change nothing", () async {
    await f.cashcaval("book", "Booknook", -61.18, dec(12));
    await statement([fx(-61.18, -12)]);
    await f.run();
    Transaction book = await t("book");
    expect(book.exchangeRate, closeTo(bankRate, 1e-9));
    expect(book.exchangeRateCurrency, "eur");
    expect(book.exchangeRateOrigin, FixedRateOrigin.statement);
    ExternalTransaction x = await f.external("BOOKNOOK");
    expect(await syncStatementRate(f.db, x.externalTransactionPk), StatementRateResult.unchanged);
  });

  test("a confirmed and a created link write the rate", () async {
    await statement([fx(-61.18, -12), fx(-30.59, -6, name: "GALLERY SHOP")]);
    await f.cashcaval("other", "Lisbon books", -61.18, DateTime(2026, 12, 20));
    ExternalTransaction book = await f.external("BOOKNOOK");
    await linkExternal(f.db, book.externalTransactionPk, const CashcavalEntryRef(transactionPk: "other"));
    expect((await t("other")).exchangeRateOrigin, FixedRateOrigin.statement);
    ExternalTransaction shop = await f.external("GALLERY");
    String? added = await quickAddExternal(f.db, shop.externalTransactionPk, categoryPk: "food");
    expect((await t(added!)).exchangeRate, closeTo(6 / 30.59, 1e-9));
  });

  test("a rate the user set stays", () async {
    await f.cashcaval("book", "Booknook", -61.18, dec(12));
    await setFixedRate(f.db, "book", rate: 0.21, currency: "eur", origin: FixedRateOrigin.user);
    await statement([fx(-61.18, -12)]);
    await f.run();
    expect((await t("book")).exchangeRate, 0.21);
    ExternalTransaction x = await f.external("BOOKNOOK");
    expect(await syncStatementRate(f.db, x.externalTransactionPk), StatementRateResult.keptUserRate);
    await unlinkExternal(f.db, x.externalTransactionPk);
    expect((await t("book")).exchangeRateOrigin, FixedRateOrigin.user);
  });

  test("a row in the account's currency has no rate", () async {
    await f.cashcaval("book", "Booknook", -61.18, dec(12));
    await statement([fx(-61.18, -61.18, currency: "RON")]);
    await f.run();
    ExternalTransaction x = await f.external("BOOKNOOK");
    expect(await syncStatementRate(f.db, x.externalTransactionPk), StatementRateResult.notApplicable);
    expect((await t("book")).exchangeRate, isNull);
  });

  test("a rate far from the day's is implausible: nothing written, the note shows", () async {
    await f.cashcaval("book", "Booknook", -61.18, dec(12));
    await statement([fx(-61.18, -15)]);
    await f.run();
    ExternalTransaction x = await f.external("BOOKNOOK");
    expect(await syncStatementRate(f.db, x.externalTransactionPk), StatementRateResult.implausible);
    expect((await t("book")).exchangeRate, isNull);
    expect(await statementRateImplausible(f.db, x, const CashcavalEntryRef(transactionPk: "book")), isTrue);
  });

  test("notification amounts never set a rate", () async {
    await f.cashcaval("book", "Booknook", -61.18, dec(12));
    await f.notify([fx(-61.18, -12)]);
    await f.run();
    expect((await t("book")).exchangeRate, isNull);
  });

  test("a booked row joining a pending one writes the rate", () async {
    // A notification saw 12.00 EUR with no amount in the account's currency; the statement books
    // 61.18 RON for it and joins the same external transaction.
    await f.notify([
      ParsedRow(
        eventDate: dec(12),
        eventTimeKnown: true,
        status: ExternalRowStatus.pending,
        originalAmount: -12,
        originalCurrency: "EUR",
        counterparty: "BOOKNOOK LISBOA",
        sourceId: "n-1",
      ),
    ]);
    await f.cashcaval("book", "Booknook", -61.18, dec(12));
    ExternalTransaction x = await f.external("BOOKNOOK");
    await linkExternal(f.db, x.externalTransactionPk, const CashcavalEntryRef(transactionPk: "book"));
    expect((await t("book")).exchangeRate, isNull);
    await statement([fx(-61.18, -12)]);
    await f.run();
    expect(await f.db.select(f.db.externalTransactions).get(), hasLength(1));
    expect((await t("book")).exchangeRate, closeTo(bankRate, 1e-9));
  });

  test("every item of a composite gets the rate", () async {
    await f.cashcaval("a", "Book", -41.18, dec(12));
    await f.cashcaval("b", "Bookmark", -20, dec(12));
    CashcavalEntryRef ref = await combineIntoComposite(f.db, ["a", "b"], name: "Booknook");
    await statement([fx(-61.18, -12)]);
    ExternalTransaction x = await f.external("BOOKNOOK");
    await linkExternal(f.db, x.externalTransactionPk, ref);
    for (String pk in ["a", "b"]) {
      expect((await t(pk)).exchangeRate, closeTo(bankRate, 1e-9));
    }
  });

  test("Not this and Unlink clear a statement rate", () async {
    await f.cashcaval("book", "Booknook", -61.18, dec(12));
    await statement([fx(-61.18, -12)]);
    await f.run();
    ExternalTransaction x = await f.external("BOOKNOOK");
    expect((await t("book")).exchangeRate, isNotNull);
    await rejectCandidate(f.db, x.externalTransactionPk, const CashcavalEntryRef(transactionPk: "book"));
    expect((await t("book")).exchangeRate, isNull);
    await linkExternal(f.db, x.externalTransactionPk, const CashcavalEntryRef(transactionPk: "book"));
    expect((await t("book")).exchangeRate, isNotNull);
    await unlinkExternal(f.db, x.externalTransactionPk);
    expect((await t("book")).exchangeRate, isNull);
  });
}

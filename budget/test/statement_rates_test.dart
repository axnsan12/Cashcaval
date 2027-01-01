import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/statementRates.dart';
import 'package:budget/struct/transactionCurrency.dart';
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

  List<Object?> amounts(Transaction t) => [t.amount, t.originalAmount, t.originalCurrency, t.amountSource, t.exchangeRateOrigin];
  const AccountAmountSource booked = AccountAmountSource.bankBooked, typed = AccountAmountSource.userAmount;
  const FixedRateOrigin fromBank = FixedRateOrigin.statement;

  test("an automatic link writes the original amount, and the same amounts again change nothing", () async {
    await f.cashcaval("book", "Booknook", -61.18, dec(12));
    await statement([fx(-61.18, -12)]);
    await f.run();
    Transaction book = await t("book");
    expect(book.exchangeRate, closeTo(bankRate, 1e-9));
    expect(book.exchangeRateCurrency, "eur");
    expect(book.exchangeRateOrigin, FixedRateOrigin.statement);
    ExternalTransaction x = await f.external("BOOKNOOK");
    expect(amounts(book), [-61.18, -12, "eur", booked, fromBank]);
    expect(await syncStatementRate(f.db, x.externalTransactionPk), StatementRateResult.asOriginalAmount);
    expect((await f.run()).writes, 0);
    expect(await t("book"), book);
    expect(await repairTransactionCurrencies(f.db), isFalse);
  });

  test("the original amount goes with the link, and what the account paid stays", () async {
    for (double amount in [-61.18, -61]) {
      await f.cashcaval("book", "Booknook", amount, dec(12));
      Transaction before = await t("book");
      await statement([fx(-61.18, -12)]);
      ExternalTransaction x = await f.external("BOOKNOOK");
      await linkExternal(f.db, x.externalTransactionPk, const CashcavalEntryRef(transactionPk: "book"));
      expect(amounts(await t("book")), [amount, -12, "eur", amount == -61 ? typed : booked, fromBank]);
      await unlinkExternal(f.db, x.externalTransactionPk);
      expect(await t("book"), before);
      await f.db.deleteTransaction("book");
    }
  });

  test("two rows give their sum, and a share of a payment its share", () async {
    await f.cashcaval("both", "Booknook", -61.18, dec(12));
    await f.cashcaval("half", "Gallery", -50, dec(12));
    await statement([
      fx(-30.59, -6, name: "FIRST PART"),
      fx(-30.59, -6.1, name: "SECOND PART"),
      fx(-100, -20, name: "GALLERY SHOP"),
    ]);
    Future<String> pk(String name) async => (await f.external(name)).externalTransactionPk;
    await linkGroup(f.db, [await pk("FIRST"), await pk("SECOND")], const CashcavalEntryRef(transactionPk: "both"));
    await linkExternal(f.db, await pk("GALLERY"), const CashcavalEntryRef(transactionPk: "half"));
    expect(amounts(await t("both")), [-61.18, -12.1, "eur", booked, fromBank]);
    expect(amounts(await t("half")), [-50, -10, "eur", typed, fromBank]);
    expect((await f.run()).writes, 0);
  });

  test("a currency that the user took off a linked payment stays off", () async {
    await f.cashcaval("book", "Booknook", -61.18, dec(12));
    await statement([fx(-61.18, -12)]);
    await f.run();
    // What the edit page saves then.
    await f.db.createOrUpdateTransaction(withoutTransactionCurrency(await t("book"))
        .copyWith(exchangeRateOrigin: const Value(FixedRateOrigin.user)));
    await f.run();
    expect(amounts(await t("book")), [-61.18, null, null, null, FixedRateOrigin.user]);
  });

  test("payments with only a statement's rate get their original amount, and no amount moves", () async {
    DateTime saved = DateTime(2026, 12, 20, 8);
    Future<void> old(String pk, double amount, double rate, {String category = "food"}) async {
      await f.cashcaval(pk, pk, amount, dec(12), category: category);
      await setFixedRate(f.db, pk, rate: rate, currency: "eur", origin: fromBank);
    }

    await old("exact", -61.18, bankRate);
    await old("income", 61.18, bankRate);
    await old("another amount", -61, bankRate);
    await old("transfer", -61.18, bankRate, category: "0");
    await f.cashcaval("a", "Book", -41.18, dec(12));
    await f.cashcaval("b", "Bookmark", -20, dec(12));
    await combineIntoComposite(f.db, ["a", "b"], name: "Booknook");
    await setFixedRate(f.db, "a", rate: bankRate, currency: "eur", origin: fromBank);
    await f.cashcaval("own", "Own rate", -61.18, dec(12));
    await setFixedRate(f.db, "own", rate: bankRate, currency: "eur", origin: FixedRateOrigin.user);
    await f.db.update(f.db.transactions).write(TransactionsCompanion(dateTimeModified: Value(saved)));
    Map<String, Transaction> before = {
      for (Transaction row in await f.db.select(f.db.transactions).get()) row.transactionPk: row,
    };

    expect(await convertStatementRates(f.db), isTrue);
    expect(amounts(await t("exact")), [-61.18, -12, "eur", booked, fromBank]);
    expect(amounts(await t("income")), [61.18, 12, "eur", booked, fromBank]);
    expect(amounts(await t("another amount")), [-61, -11.96, "eur", typed, fromBank]);
    for (String pk in ["transfer", "a", "b", "own"]) {
      expect(await t(pk), before[pk], reason: pk);
    }
    for (Transaction row in await f.db.select(f.db.transactions).get()) {
      expect((row.amount, row.dateTimeModified), (before[row.transactionPk]!.amount, saved));
      expect(shownOriginalAmount(row, accountCurrency: "ron"),
          shownOriginalAmount(before[row.transactionPk]!, accountCurrency: "ron"));
    }
    expect(await convertStatementRates(f.db), isFalse);
    expect(await repairTransactionCurrencies(f.db), isFalse);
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

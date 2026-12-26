import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadDatedRates, storeSnapshot;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';

// Payments in another currency that a refund cancels out: docs/features/cancelled-pairs.md §3 beside
// docs/features/transaction-currency.md §5.3 and §5.4. 1 EUR is 4.97 RON. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  MatchingFixture f = MatchingFixture();

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });
  setUp(() async {
    await f.setUp();
    appStateSettings["cachedCurrencyExchange"] = {"eur": 4.5 / 4.97, "ron": 4.5, "usd": 1.0};
    await storeSnapshot(
        f.db, "2026-11-11", {"ron": 4.5, "eur": 4.5 / 4.97, "usd": 1.0}, {"ron", "eur", "usd"});
    currentDatedRates = await loadDatedRates(f.db);
  });
  tearDown(() async {
    currentDatedRates = DatedRates.empty();
    await f.tearDown();
  });

  // Adds a transaction of `euros` at the rate of the day.
  Future<void> typed(String pk, double euros, int day) async {
    await f.cashcaval(pk, "Taverna Lisboa", euros * 4.97, DateTime(2026, 11, day, 20));
    await setTransactionCurrency(f.db, await f.db.getTransactionFromPk(pk),
        TransactionCurrency.atRate(originalAmount: euros, originalCurrency: "eur", rate: 4.97));
  }

  ParsedRow bank(int day, double? amount, {double? euros}) => MatchingFixture.row(
        DateTime(2026, 11, day),
        amount,
        "TAVERNA LISBOA",
        booked: DateTime(2026, 11, 14),
        originalAmount: euros,
        originalCurrency: euros == null ? null : "EUR",
      );
  final ParsedRow payment = bank(12, -61.18, euros: -12);
  final ParsedRow refund = bank(13, 61.18, euros: 12);
  Future<void> book(List<ParsedRow> rows) async {
    await f.statement(rows, DateTime(2026, 11, 1), DateTime(2026, 11, 30));
    await f.run();
  }

  Future<String> rowOf(bool income) async => (await f.db.select(f.db.externalTransactions).get())
      .firstWhere((x) => (x.amount ?? x.originalAmount!) > 0 == income)
      .externalTransactionPk;
  Future<List<Object?>> amounts(String pk) async {
    Transaction t = await f.db.getTransactionFromPk(pk);
    return [t.originalAmount, t.originalCurrency, t.amount, t.amountSource];
  }

  // What the engine says about the payment and the refund: the kind, and the entry it names.
  Future<List<(ExternalMatchKind, String?)>> matches() async {
    Map<String, ExternalMatch> all = {
      for (ExternalMatch m in await f.db.select(f.db.externalMatches).get()) m.externalTransactionFk: m,
    };
    return [
      for (String pk in [await rowOf(false), await rowOf(true)])
        (all[pk]?.kind ?? ExternalMatchKind.none, all[pk]?.entryRef?.transactionPk),
    ];
  }

  Future<ReviewQueue> queue() async => loadReviewQueue(f.db, f.account);
  Future<LinkedPair> pairUp() async => (await linkPair(f.db, await rowOf(false), await rowOf(true)))!;

  test("without a transaction, both rows are one pair, also beside another dinner at the same price", () async {
    await typed("next", -12, 14);
    await book([payment, refund]);
    expect(await matches(), [(ExternalMatchKind.pairSuggested, null), (ExternalMatchKind.pairSuggested, null)]);
    expect((await queue()).suggested.single.kind, ExternalMatchKind.pairSuggested);
    await pairUp();
    expect((await queue()).badgeCount, 0);
    expect((await f.run()).writes, 0);
    expect(await amounts("next"), [-12, "eur", -59.64, AccountAmountSource.dayRate]);
  });

  test("the same euros at another rate, or without the account's amounts, are suggested as nothing", () async {
    for (List<ParsedRow> rows in [
      [payment, bank(13, 60.31, euros: 12)],
      [bank(12, null, euros: -12), bank(13, null, euros: 12)],
    ]) {
      await f.tearDown();
      await f.setUp();
      await book(rows);
      expect(await matches(), [(ExternalMatchKind.none, null), (ExternalMatchKind.none, null)]);
      expect((await queue()).suggested, isEmpty);
    }
  });

  test("a payment and a refund that the user typed both of keep their automatic links", () async {
    await typed("dinner", -12, 12);
    await typed("back", 12, 13);
    // The bank names no euros, so the estimates are all there is to go by.
    await book([bank(12, -61.18), bank(13, 61.18)]);
    expect(await matches(), [(ExternalMatchKind.autoLinked, "dinner"), (ExternalMatchKind.autoLinked, "back")]);
    expect(await amounts("dinner"), [-12, "eur", -61.18, AccountAmountSource.bankBooked]);
    expect(await amounts("back"), [12, "eur", 61.18, AccountAmountSource.bankBooked]);
  });

  test("a typed payment waits for the bank again once it is cancelled, and Undo settles it", () async {
    await typed("dinner", -12, 12);
    await book([payment]);
    expect(await amounts("dinner"), [-12, "eur", -61.18, AccountAmountSource.bankBooked]);
    await book([payment, refund]);
    SuggestionCard card = (await queue()).suggested.single;
    expect((card.kind, card.entry?.key, card.removesEntry), (ExternalMatchKind.pairSuggested, "t:dinner", false));

    LinkedPair pair = await pairUp();
    expect(await amounts("dinner"), [-12, "eur", -59.64, AccountAmountSource.dayRate]);
    expect((await f.run()).writes, 0);

    await undoLinkedPair(f.db, pair);
    expect(await amounts("dinner"), [-12, "eur", -61.18, AccountAmountSource.bankBooked]);
    expect((await queue()).suggested.single.kind, ExternalMatchKind.pairSuggested);
  });

  test("Undo brings back both amounts and the rate of a transaction that the pair removed", () async {
    await book([payment]);
    String added = (await quickAddExternal(f.db, await rowOf(false), categoryPk: "food"))!;
    Transaction before = await f.db.getTransactionFromPk(added);
    expect(await amounts(added), [-12, "eur", -61.18, AccountAmountSource.bankBooked]);
    expect(before.exchangeRate, closeTo(12 / 61.18, 1e-9));
    await book([payment, refund]);

    LinkedPair pair = await pairUp();
    expect(await f.db.tryGetTransactionFromPk(added), isNull);
    await undoLinkedPair(f.db, pair);
    Transaction after = await f.db.getTransactionFromPk(added);
    expect(after.copyWith(dateTimeModified: Value(before.dateTimeModified)), before);
  });

  test("a pair that the bank ended takes no transaction by itself", () async {
    await book([payment, refund]);
    await pairUp();
    await typed("dinner", -12, 12);
    await (f.db.update(f.db.externalTransactions)
          ..where((x) => x.amount.equals(-61.18)))
        .write(const ExternalTransactionsCompanion(amount: Value(-61.5)));
    await f.run();
    expect((await matches()).first, (ExternalMatchKind.suggested, "dinner"));
    expect(await amounts("dinner"), [-12, "eur", -59.64, AccountAmountSource.dayRate]);
  });
}

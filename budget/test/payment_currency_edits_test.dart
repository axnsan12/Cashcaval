import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/transactionFilters.dart' show SearchFilters;
import 'package:budget/struct/accountMerge.dart';
import 'package:budget/struct/appLinkRoutes.dart';
import 'package:budget/struct/bulkEdit.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/widgets/selectedTransactionsAppBar.dart';
import 'package:budget/widgets/util/appLinks.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart' show RangeValues;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// The edits of a payment in another currency that other pages and links make (§5.1).
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late AllWallets allWallets;
  final DateTime nov12 = DateTime(2026, 11, 12, 19, 5);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });
  setUp(() async {
    await loadTestSettings({
      "selectedWalletPk": "0",
      "cachedCurrencyExchange": {"eur": 4.5 / 4.97, "ron": 4.5, "usd": 1.0},
    });
    db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
    global.database = db;
    for ((String, String) w in [("0", "ron"), ("1", "eur"), ("2", "usd"), ("3", "ron")]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(w.$1), name: w.$2, order: int.parse(w.$1), currency: Value(w.$2)));
    }
    await db.into(db.categories).insert(
        CategoriesCompanion.insert(categoryPk: const Value("food"), name: "Food", order: 0));
    List<TransactionWallet> wallets = await db.getAllWallets();
    allWallets = AllWallets(
        list: wallets, indexedByPk: {for (TransactionWallet w in wallets) w.walletPk: w});
    for ((String, double) day in [("2026-11-11", 4.96), ("2026-11-12", 4.97)]) {
      await storeSnapshot(db, day.$1, {"ron": 4.5, "eur": 4.5 / day.$2, "usd": 1.0}, {"ron", "eur", "usd"});
    }
    currentDatedRates = await loadDatedRates(db);
  });
  tearDown(() async {
    currentDatedRates = DatedRates.empty();
    await db.close();
  });

  Future<Transaction> add(String pk, {TransactionCurrency? currency, double amount = -10}) async {
    await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value(pk),
          name: pk,
          amount: amount,
          note: "",
          categoryFk: "food",
          walletFk: const Value("0"),
          dateCreated: Value(nov12),
          income: Value(amount > 0),
        ));
    Transaction t = await db.getTransactionFromPk(pk);
    if (currency == null) return t;
    await setTransactionCurrency(db, t, currency);
    return db.getTransactionFromPk(pk);
  }

  TransactionCurrency dinner() =>
      TransactionCurrency.atRate(originalAmount: -12, originalCurrency: "eur", rate: 4.97);
  List<Object?> amounts(Transaction t) => [t.amount, t.originalAmount, t.originalCurrency, t.amountSource];

  test("another day moves only a payment at the rate of its day", () async {
    List<Transaction> rows = [
      await add("day", currency: dinner()),
      await add("typed", currency: dinner().withTypedRate(5.1)),
      await add("charged", currency: dinner().withAccountAmount(61.18)),
      await add("plain"),
    ];
    await db.updateDateTimeCreatedOfTransactions(rows, DateTime(2026, 11, 11), keepTime: true);
    Future<List<Object?>> of(String pk) async => amounts(await db.getTransactionFromPk(pk));
    expect(await of("day"), [-59.52, -12, "eur", AccountAmountSource.dayRate]);
    expect(await of("typed"), [-61.2, -12, "eur", AccountAmountSource.userRate]);
    expect(await of("charged"), [-61.18, -12, "eur", AccountAmountSource.userAmount]);
    expect(await of("plain"), [-10, null, null, null]);
  });

  test("a duplicate starts at the rate of its day", () async {
    await add("charged", currency: dinner().withAccountAmount(61.18));
    await add("typed", currency: dinner().withTypedRate(5.1));
    Transaction? copy = await duplicateTransaction(null, "charged", showDuplicatedMessage: false);
    expect(amounts(copy!), [-59.64, -12, "eur", AccountAmountSource.dayRate]);
    for (String pk in await duplicateMultipleTransactions(null, ["charged", "typed"])) {
      expect(amounts(await db.getTransactionFromPk(pk)), [-59.64, -12, "eur", AccountAmountSource.dayRate]);
    }
  });

  test("moving to other accounts keeps what was paid", () async {
    Future<Transaction> moved(String to) async {
      Transaction t = await add("to$to", currency: dinner().withAccountAmount(61.18));
      await db.moveWalletTransactions(allWallets, null, to, transactionsToMove: [t]);
      return db.getTransactionFromPk("to$to");
    }

    expect(amounts(await moved("3")), [-61.18, -12, "eur", AccountAmountSource.userAmount]);
    Transaction euros = await moved("1");
    expect(amounts(euros), [-12, null, null, null]);
    expect(euros.exchangeRate, isNull);
    expect(amounts(await moved("2")), [-13.25, -12, "eur", AccountAmountSource.dayRate]);
  });

  test("merging an account into one in another currency keeps what was paid", () async {
    await add("dinner", currency: dinner().withAccountAmount(61.18));
    await add("coffee", currency: dinner().withTypedRate(5.1));
    await add("plain", amount: -45);
    await (db.update(db.transactions)).write(const TransactionsCompanion(walletFk: Value("3")));
    await mergeAccounts(db,
        from: await db.getWalletInstance("3"), to: await db.getWalletInstance("2"));
    for (String pk in ["dinner", "coffee"]) {
      Transaction t = await db.getTransactionFromPk(pk);
      expect([t.walletFk, ...amounts(t)], ["2", -13.25, -12, "eur", AccountAmountSource.dayRate]);
    }
    Transaction plain = await db.getTransactionFromPk("plain");
    expect(plain.amount, closeTo(-10, 1e-9));
    // Nothing is left for the repair of the next sync.
    expect(await repairTransactionCurrencies(db), isFalse);
  });

  test("merging the main account into another one of its currency changes no amount", () async {
    Transaction before = await add("dinner", currency: dinner());
    await mergeAccounts(db,
        from: await db.getWalletInstance("0"), to: await db.getWalletInstance("3"));
    Transaction t = await db.getTransactionFromPk("dinner");
    expect([t.walletFk, ...amounts(t), t.exchangeRate], ["0", ...amounts(before), before.exchangeRate]);
    expect(await repairTransactionCurrencies(db), isFalse);
  });

  test("a new amount for the selection is what the accounts paid", () async {
    Transaction t = await add("day", currency: dinner());
    await db.changeTransactionsAmount([t, await add("plain")], 61.18);
    expect(amounts(await db.getTransactionFromPk("day")), [-61.18, -12, "eur", AccountAmountSource.userAmount]);
    expect(amounts(await db.getTransactionFromPk("plain")), [-61.18, null, null, null]);
    expect(await repairTransactionCurrencies(db), isFalse);
  });

  test("the tool that fixes signs changes both amounts", () async {
    Transaction t = await add("wrong", currency: dinner());
    await db.into(db.transactions).insert(t.copyWith(income: true), mode: InsertMode.insertOrReplace);
    expect(await db.fixTransactionPolarity(), 1);
    expect(amounts(await db.getTransactionFromPk("wrong")), [59.64, 12, "eur", AccountAmountSource.dayRate]);
    expect(await repairTransactionCurrencies(db), isFalse);
  });

  test("income and expense change the sign of both amounts", () async {
    Transaction t = await add("day", currency: dinner());
    Transaction income = withIncome(t, true);
    expect([...amounts(income), income.income], [59.64, 12, "eur", AccountAmountSource.dayRate, true]);
    expect(withIncome(income, false), t);
  });

  test("the amount filter finds what was paid", () async {
    await add("dinner", currency: dinner());
    await add("plain", amount: -30);
    Future<List<String>> inRange(double from, double to) async => [
          for (TransactionWithCategory t
              in await db.getAllTransactionsWithCategoryWalletBudgetObjectiveSubCategory((tbl) =>
                  db.onlyShowIfFollowsSearchFilters(
                      tbl, SearchFilters(amountRange: RangeValues(from, to)),
                      joinedWithSubcategoriesTable: null,
                      joinedWithObjectiveLoans: null,
                      joinedWithBudgets: false,
                      joinedWithCategories: false,
                      joinedWithObjectives: false)))
            t.transaction.transactionPk
        ];
    expect(await inRange(-13, -11), ["dinner"]);
    expect(await inRange(-60, -59), ["dinner"]);
    expect(await inRange(-31, -29), ["plain"]);
  });

  test("the recent currencies come last used first", () async {
    await add("euro", currency: dinner());
    await add("dollar",
        currency: TransactionCurrency.atRate(originalAmount: -5, originalCurrency: "usd", rate: 4.5));
    await (db.update(db.transactions)..where((t) => t.transactionPk.equals("dollar")))
        .write(TransactionsCompanion(dateCreated: Value(DateTime(2026, 11, 20))));
    expect(await recentOriginalCurrencies(db, since: DateTime(2026, 11, 1)), ["usd", "eur"]);
    expect(await recentOriginalCurrencies(db, since: DateTime(2026, 11, 15)), ["usd"]);
    expect(await recentOriginalCurrencies(db, since: DateTime(2026, 11, 1), limit: 1), ["usd"]);
  });

  group("a missing rate of a day", () {
    MockClient client(List<Uri> asked, {int status = 200}) => MockClient((request) async {
          asked.add(request.url);
          return http.Response('{"usd": {"eur": 0.9, "ron": 4.4, "huf": 340}}', status);
        });

    test("is downloaded for the currencies that lack it", () async {
      List<Uri> asked = [];
      expect(
          await fetchMissingRatesOn(db, nov12, {"huf", "ron"},
              client: client(asked), now: DateTime(2026, 11, 20)),
          isTrue);
      expect(asked, hasLength(1));
      DatedRates rates = await loadDatedRates(db);
      expect(accountRateOn(nov12, currency: "huf", accountCurrency: "ron", rates: rates),
          closeTo(4.5 / 340, 1e-12));
      // It is there now.
      expect(
          await fetchMissingRatesOn(db, nov12, {"huf", "ron"},
              client: client(asked), now: DateTime(2026, 11, 20)),
          isFalse);
      expect(asked, hasLength(1));
    });

    test("is not asked for today, and a failed download stores nothing", () async {
      List<Uri> asked = [];
      expect(await fetchMissingRatesOn(db, nov12, {"huf"}, client: client(asked), now: nov12), isFalse);
      expect(asked, isEmpty);
      expect(
          await fetchMissingRatesOn(db, nov12, {"huf"},
              client: client(asked, status: 500), now: DateTime(2026, 11, 20)),
          isFalse);
    });
  });

  group("app links", () {
    LinkTransactionFields fields(String query) =>
        LinkTransactionFields.fromParams(normalizeLinkParams(Uri.parse("x:?$query").queryParameters));

    Future<Transaction?> linked(String query) async {
      LinkTransactionFields f = fields(query);
      Transaction t = (await add("plain$query")).copyWith(amount: f.amount);
      return withLinkCurrency(t, f);
    }

    test("read the currency and what the account was charged", () {
      LinkTransactionFields f = fields("amount=-12&currency=EUR&accountAmount=-61.18");
      expect([f.amount, f.currency, f.accountAmount], [-12, "eur", -61.18]);
      expect(fields("amount=-12").currency, isNull);
    });

    test("take the amount as what was paid", () async {
      expect(amounts((await linked("amount=-12&currency=EUR"))!),
          [-59.64, -12, "eur", AccountAmountSource.dayRate]);
      expect(amounts((await linked("amount=-12&currency=eur&accountAmount=61.18"))!),
          [-61.18, -12, "eur", AccountAmountSource.userAmount]);
      expect(amounts((await linked("amount=-12&currency=RON"))!), [-12, null, null, null]);
      expect(amounts((await linked("amount=-12"))!), [-12, null, null, null]);
    });
  });
}

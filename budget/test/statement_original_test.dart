import 'dart:io';

import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/deletion.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/matchRunner.dart' show runMatchingForAll;
import 'package:budget/struct/loansPage.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/settingsTables.dart' show dayOf;
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart' show updatePredictableKey;
import 'package:budget/widgets/selectedTransactionsAppBar.dart' show duplicateTransaction;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/large_data.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/sync_harness.dart';
import 'helpers/widget_harness.dart';

// Payments from before 7.6.3 that have only the rate of a statement, when they get their original amount
// (docs/features/transaction-currency.md §5.8). Data is invented. One euro is 5.00 lei and one dollar 4.50.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const FixedRateOrigin fromBank = FixedRateOrigin.statement;
  const AccountAmountSource booked = AccountAmountSource.bankBooked, typed = AccountAmountSource.userAmount;
  const Map<String, double> units = {"usd": 1, "ron": 4.5, "eur": 0.9};

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });
  tearDown(() => currentDatedRates = DatedRates.empty());

  List<Object?> amounts(Transaction t) => [t.amount, t.originalAmount, t.amountSource, t.exchangeRateOrigin];
  Future<List<Object?>> versions(FinanceDatabase db) async => [
        for (QueryRow row in await db
            .customSelect("SELECT row_pk, changed_at FROM row_versions WHERE synced_table = 'transactions' ORDER BY row_pk")
            .get())
          row.data.toString(),
      ];

  test("no total changes on the data of years", () async {
    await loadTestSettings({
      "selectedWalletPk": "0",
      "cachedCurrencyExchange": {"usd": 1.0, "ron": 4.7, "eur": 0.92},
    });
    FinanceDatabase db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
    global.database = db;
    await LargeData().fill(db);
    List<TransactionWallet> wallets = await db.getAllWallets();
    AllWallets all = AllWallets(list: wallets, indexedByPk: {for (TransactionWallet w in wallets) w.walletPk: w});
    // Goals and loans in each currency, and rates that move.
    await db.customStatement(
        "UPDATE objectives SET wallet_fk = CASE CAST(substr(objective_pk, 5) AS INTEGER) % 3 WHEN 0 THEN '0' WHEN 1 THEN '3' ELSE '4' END");
    DateTime now = DateTime.now();
    await storeSnapshots(db, {
      for (int month = 0; month < 50; month++)
        dayOf(DateTime(now.year, now.month - month, 1)): {"usd": 1.0, "ron": 4.4 + month % 7 / 20, "eur": 0.88 + month % 5 / 100},
    }, {"usd", "ron", "eur"});

    // Two thirds of all rows get the rate of a statement, as 7.6.2 wrote it. A bank row that is linked names the amount.
    List<Transaction> rows = await (db.select(db.transactions)
          ..where((t) => t.paid.equals(true))
          ..orderBy([(t) => OrderingTerm.asc(t.transactionPk)]))
        .get();
    Map<String, (double, String)> named = {};
    await db.batch((batch) {
      for (int i = 0; i < rows.length; i++) {
        Transaction t = rows[i];
        String account = all.indexedByPk[t.walletFk]!.currency!;
        String currency = ["eur", "usd", "ron"].where((c) => c != account).elementAt(i % 2);
        // The items of a receipt share the rate of the first one.
        if (t.compositeFk == null && i % 3 == 2) continue;
        double rate = units[currency]! / units[account]!;
        double original = roundAmount(t.amount * rate * (0.97 + i % 7 / 100), 2);
        if (t.compositeFk == null) rate = original / t.amount;
        if (t.compositeFk == null) named[t.transactionPk] = (original, t.compositeFk == null ? currency : "");
        batch.update(
            db.transactions,
            TransactionsCompanion(
              exchangeRate: Value(rate),
              exchangeRateCurrency: Value(t.compositeFk == null ? currency : account == "usd" ? "eur" : "usd"),
              exchangeRateOrigin: const Value(fromBank),
            ),
            where: (x) => x.transactionPk.equals(t.transactionPk));
      }
    });
    for (ExternalMatch match in await db.select(db.externalMatches).get()) {
      var original = named[match.entryRef?.transactionPk];
      if (original == null) continue;
      await (db.update(db.externalTransactions)
            ..where((x) => x.externalTransactionPk.equals(match.externalTransactionFk)))
          .write(ExternalTransactionsCompanion(
              originalAmount: Value(original.$1), originalCurrency: Value(original.$2.toUpperCase())));
    }

    Future<Map<String, double>> totals() async {
      Map<String, double> found = {};
      void add(String name, double? total) => found[name] = total ?? 0;
      for (QueryRow row in await db
          .customSelect("SELECT wallet_fk, SUM(amount) AS total FROM transactions WHERE paid GROUP BY wallet_fk")
          .get()) {
        add("balance " + row.read<String>("wallet_fk"), row.read<double>("total"));
      }
      for (bool byDate in [true, false]) {
        appStateSettings["exchangeRatesByDate"] = byDate;
        for (String to in units.keys) {
          for (int year = now.year - 3; year <= now.year; year++) {
            add(
                "budget $to $year $byDate",
                await db
                    .watchTotalOfBudget(
                      allWallets: all,
                      start: DateTime(year),
                      end: DateTime(year, 12, 31),
                      categoryFks: null,
                      categoryFksExclude: null,
                      budgetTransactionFilters: null,
                      memberTransactionFilters: null,
                      toCurrency: to,
                    )
                    .first);
          }
          for (bool? income in [true, false, null]) {
            add("flows $to $income $byDate",
                (await db.watchTotalWithCountOfWallet(allWallets: all, isIncome: income, toCurrency: to).first)?.total);
          }
          add(
              "net worth $to $byDate",
              (await db
                      .watchTotalWithCountOfWallet(
                          allWallets: all, asBalance: true, includeBalanceCorrection: true, toCurrency: to)
                      .first)
                  ?.total);
        }
        for (Objective objective in await db.select(db.objectives).get()) {
          add("goal ${objective.objectivePk} $byDate", await db.watchTotalTowardsObjective(all, objective).first);
          if (objective.type == ObjectiveType.loan) {
            add("loan ${objective.objectivePk} $byDate", await db.watchTotalAmountObjectiveLoan(all, objective).first);
          }
        }
        for (LoanFilter filter in LoanFilter.values) {
          add(
              "loans ${filter.name} $byDate",
              (await db
                      .watchLoanTransactionsTotal(allWallets: all, filter: filter, search: null, longTermLoanPks: [
                for (Objective o in await db.select(db.objectives).get())
                  if (o.type == ObjectiveType.loan) o.objectivePk,
              ]).first)
                  .total);
        }
      }
      for (MapEntry<String, MoneyBack> back in (await loadAllLinks(db)).backByTarget.entries) {
        add("money back " + back.key, back.value.account);
      }
      return found;
    }

    Map<String, double> before = await totals();
    expect(before.length, greaterThan(300));
    expect(await convertStatementRates(db), isTrue);
    Map<String, double> after = await totals();
    expect(after.keys, before.keys);
    for (String name in before.keys) {
      expect(after[name], closeTo(before[name]!, 1e-6), reason: name);
    }
    List<Transaction> converted = await (db.select(db.transactions)..where((t) => t.originalAmount.isNotNull())).get();
    List<Transaction> left = await (db.select(db.transactions)
          ..where((t) => t.originalAmount.isNull() & t.exchangeRateOrigin.equalsValue(fromBank) & t.compositeFk.isNull()))
        .get();
    expect(converted.length, greaterThan(4000));
    expect(converted.length + left.length, named.length);
    expect({for (Transaction t in converted) (t.amountSource, t.compositeFk)}, {(booked, null)});
    for (Transaction t in converted) {
      expect((t.originalAmount, t.originalCurrency), named[t.transactionPk]);
    }
    // Only what counts toward a goal or a loan in the other currency keeps the rate alone.
    expect(left, isNotEmpty);
    expect(left.every((t) => t.objectiveFk != null || t.objectiveLoanFk != null), isTrue);
    // A second run, as after one that was cut off, finds nothing.
    List<Object?> once = await versions(db);
    expect(await convertStatementRates(db), isFalse);
    expect(await versions(db), once);
    await db.close();
  });

  group("with a shadow account", () {
    MatchingFixture f = MatchingFixture();
    DateTime dec(int day) => DateTime(2026, 12, day, 12);
    setUp(() async {
      await f.setUp();
      currentDatedRates = DatedRates(snapshots: {}, customChanges: {}, todaysRates: units);
    });
    tearDown(() => f.tearDown());
    Future<Transaction> t(String pk) => f.db.getTransactionFromPk(pk);
    const CashcavalEntryRef book = CashcavalEntryRef(transactionPk: "book");

    // A payment in lei as 7.6.2 left it: linked to a bank row of 12.00 EUR, with the bank's rate alone.
    Future<String> linked({double amount = -61.18}) async {
      await f.cashcaval("book", "Booknook", amount, dec(12));
      await f.statement([
        MatchingFixture.row(dec(12), -61.18, "BOOKNOOK LISBOA",
            booked: dec(14), originalAmount: -12, originalCurrency: "EUR"),
      ], DateTime(2026, 11, 6), DateTime(2026, 12, 31));
      String pk = (await f.external("BOOKNOOK")).externalTransactionPk;
      await linkExternal(f.db, pk, book);
      await f.db.update(f.db.transactions).replace(withoutTransactionCurrency(await t("book")).copyWith(
          exchangeRate: const Value(-12 / -61.18),
          exchangeRateCurrency: const Value("eur"),
          exchangeRateOrigin: const Value(fromBank)));
      return pk;
    }

    test("the original amount is the bank's, also when the account paid another amount", () async {
      await linked(amount: -61);
      expect(shownOriginalAmount(await t("book"), accountCurrency: "ron"), (amount: -11.96, currency: "eur"));
      expect(await convertStatementRates(f.db), isTrue);
      expect(amounts(await t("book")), [-61, -12, typed, fromBank]);
      expect((await f.run()).writes, 0);
    });

    test("without its bank row, it is the one that the rate gives, and the account's amount stays", () async {
      for (double amount in [-61.18, -61, -0.03, 1999.99]) {
        await f.cashcaval("alone", "Booknook", amount, dec(12));
        await setFixedRate(f.db, "alone", rate: 12 / 61.18, currency: "eur", origin: fromBank);
        await convertStatementRates(f.db);
        Transaction converted = await t("alone");
        expect([converted.amount, converted.originalAmount], [amount, roundAmount(amount * 12 / 61.18, 2)]);
        expect(await repairTransactionCurrencies(f.db), isFalse, reason: "$amount");
        expect((await t("alone")).amount, amount);
        await f.db.deleteTransaction("alone");
      }
    });

    // Each way to take a bank row off a payment.
    Map<String, Future<void> Function(String pk)> ways = {
      "Unlink": (pk) => unlinkExternal(f.db, pk),
      "Undo": (pk) => rejectCandidate(f.db, pk, book),
      "Ignore": (pk) => ignoreExternal(f.db, pk),
      "Change": (pk) async {
        await f.cashcaval("other", "Another shop", -61.18, dec(13));
        await linkRowsToEntry(f.db, [pk], const CashcavalEntryRef(transactionPk: "other"), markPaid: (_, __, ___) async {});
      },
      "Delete": (pk) async => deleteExternals(f.db, await planExternalDelete(f.db, [pk])),
      "removing the shadow account": (pk) => f.db.externalAccountsDao.unlinkAccount(f.accountPk),
    };
    for (String way in ways.keys) {
      test("$way keeps what the account paid", () async {
        for (double amount in [-61.18, -61]) {
          String pk = await linked(amount: amount);
          await convertStatementRates(f.db);
          expect((await t("book")).originalAmount, -12);
          await ways[way]!(pk);
          Transaction after = await t("book");
          expect(after.amount, amount);
          expect(hasEstimatedAmount(after), isFalse);
          // The original amount goes with the link. Without the whole account, it stays as the payment's own.
          expect(after.originalAmount, way == "removing the shadow account" ? -12 : null);
          if (way == "removing the shadow account") return;
          await f.db.delete(f.db.externalSourceRows).go();
          await f.db.delete(f.db.externalTransactions).go();
          await f.db.delete(f.db.externalMatchDecisions).go();
          await f.db.delete(f.db.externalMatches).go();
          await f.db.delete(f.db.transactions).go();
        }
      });
    }

    test("the next payment of a series stays in lei, and a copy repeats the euros", () async {
      await f.cashcaval("pod", "Podcast", -61.18, dec(12), type: TransactionSpecialType.subscription);
      await (f.db.update(f.db.transactions)).write(
          const TransactionsCompanion(createdAnotherFutureTransaction: Value(true)));
      await setFixedRate(f.db, "pod", rate: 12 / 61.18, currency: "eur", origin: fromBank);
      String next = updatePredictableKey("pod");
      await f.cashcaval(next, "Podcast", -61.18, DateTime(2027, 1, 12, 12),
          type: TransactionSpecialType.subscription, paid: false);
      Transaction scheduled = await t(next);
      await convertStatementRates(f.db);
      expect(amounts(await t("pod")), [-61.18, -12, booked, fromBank]);
      expect(await t(next), scheduled);
      Transaction copy = (await duplicateTransaction(null, "pod", showDuplicatedMessage: false))!;
      expect(amounts(copy), [-60, -12, AccountAmountSource.dayRate, FixedRateOrigin.user]);
    });

    test("a payment toward a goal in euros keeps the rate alone, when it is linked now too", () async {
      await f.db.into(f.db.objectives).insert(ObjectivesCompanion.insert(
          objectivePk: const Value("trip"), name: "Trip", amount: 100, order: 0, walletFk: const Value("euro")));
      await linked();
      await (f.db.update(f.db.transactions)).write(const TransactionsCompanion(objectiveFk: Value("trip")));
      expect(await convertStatementRates(f.db), isFalse);
      expect((await f.run()).writes, 0);
      expect(amounts(await t("book")), [-61.18, null, null, fromBank]);
      expect((await t("book")).exchangeRate, -12 / -61.18);
    });
  });

  test("two devices agree, and one that 7.6.2 still runs on starts no fight", () async {
    Directory folder = Directory.systemTemp.createTempSync("cashcaval-statement-sync");
    DateTime clock() => DateTime(2026, 12, 20, 10);
    FakeRemote remote = FakeRemote(clock);
    Device a = Device("a", folder), b = Device("b", folder);
    currentDatedRates = DatedRates(snapshots: {}, customChanges: {}, todaysRates: units);
    DateTime added = DateTime(2026, 12, 12, 12);
    global.database = a.db;
    await a.db.into(a.db.wallets).insert(WalletsCompanion.insert(
        walletPk: const Value("card"), name: "Card", order: 1, currency: const Value("ron"), dateTimeModified: Value(added)));
    await a.db.into(a.db.categories).insert(
        CategoriesCompanion.insert(categoryPk: const Value("food"), name: "Food", order: 1, dateTimeModified: Value(added)));
    ExternalAccount account = await a.db.externalAccountsDao.createAccount(
        walletPk: "card", currency: "ron", name: "Northbank", kind: ExternalAccountKind.card, matchFrom: DateTime(2026, 10, 1));
    ExternalSource source = await a.db.externalAccountsDao
        .sourceOfKind(account.externalAccountPk, ExternalSourceKind.statement, label: "Statements");
    await a.db.into(a.db.transactions).insert(TransactionsCompanion.insert(
        transactionPk: const Value("book"), name: "Booknook", amount: -61.18, note: "", categoryFk: "food",
        walletFk: const Value("card"), dateCreated: Value(added), paid: const Value(true), dateTimeModified: Value(added)));
    await ExternalImporter(a.db).apply(ExternalImportRequest(
        accountPk: account.externalAccountPk,
        sourcePk: source.externalSourcePk,
        rows: [MatchingFixture.row(added, -61.18, "BOOKNOOK", booked: added, originalAmount: -12, originalCurrency: "EUR")]));
    await runMatchingForAll(a.db);
    // What 7.6.2 stored.
    Future<void> old(Device d, {required bool whole}) => d.db.customStatement(whole
        ? "UPDATE transactions SET original_amount = NULL, original_currency = NULL, amount_source = NULL"
        : "UPDATE transactions SET exchange_rate_origin = ${FixedRateOrigin.user.index}");
    await old(a, whole: true);
    await a.sync(remote, clock: clock, repairs: const []);
    await b.sync(remote, clock: clock, repairs: const []);

    Future<List<Object?>> on(Device d) async {
      Transaction t = await d.db.getTransactionFromPk("book");
      return [...amounts(t), t.exchangeRate, t.dateTimeModified];
    }

    Future<void> settle() async {
      for (int round = 0; round < 3; round++) {
        for (Device d in [a, b]) {
          global.database = d.db;
          await convertStatementRates(d.db);
          await runMatchingForAll(d.db);
          await d.sync(remote, clock: clock);
        }
      }
      for (Device d in [a, b]) {
        expect((await d.sync(remote, clock: clock)).uploaded, isFalse, reason: d.name);
      }
    }

    await settle();
    // The rate is the one that 7.6.2 works out from the bank's amounts, to the last digit, so it has nothing to write.
    expect(await on(a), [-61.18, -12, booked, fromBank, -12 / -61.18, added]);
    expect(await on(b), await on(a));
    // Its repair after a merge knows no original amount from a statement, and makes it the user's.
    await old(b, whole: false);
    await settle();
    expect(await on(a), [-61.18, -12, booked, FixedRateOrigin.user, -12 / -61.18, added]);
    expect(await on(b), await on(a));
    for (Device d in [a, b]) {
      await d.db.close();
    }
    folder.deleteSync(recursive: true);
  });
}

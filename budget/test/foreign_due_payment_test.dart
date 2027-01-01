import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/reviewActions.dart' show reviewLinkRows;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadDatedRates, storeSnapshot;
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/settlement.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/settingsTables.dart' show dayOf;
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart' show updatePredictableKey;
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart' show snackbarKey;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/scheduled_rows.dart' show billItem, monthly;
import 'helpers/widget_harness.dart';

// A payment in another currency that is due takes what the bank rows say that pay it (docs/features/transaction-currency.md
// §5.3). The account is in lei, and one euro is 5.00 lei on each day. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });
  tearDown(() => currentDatedRates = DatedRates.empty());

  const AccountAmountSource booked = AccountAmountSource.bankBooked, pending = AccountAmountSource.bankPending;
  const AccountAmountSource dayRate = AccountAmountSource.dayRate;
  final DateTime due = daysAgo(3).add(const Duration(hours: 12));

  // Opens an empty page on the fixture.
  Future<MatchingFixture> open(WidgetTester tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    appStateSettings["notificationsUpcomingTransactions"] = false;
    await pumpAndRun(tester, (_) async {});
    await dbWork(tester, () async {
      appStateSettings["cachedCurrencyExchange"] = {"eur": 0.9, "ron": 4.5, "usd": 1.0};
      await storeSnapshot(f.db, dayOf(daysAgo(60)), {"ron": 4.5, "eur": 0.9, "usd": 1.0}, {"ron", "eur", "usd"});
      currentDatedRates = await loadDatedRates(f.db);
    });
    return f;
  }

  ParsedRow bank(String name, double amount,
          {double? original, String currency = "EUR", ExternalRowStatus status = ExternalRowStatus.booked}) =>
      MatchingFixture.row(daysAgo(1), amount, name,
          originalAmount: original, originalCurrency: original == null ? null : currency, status: status);

  Future<void> subscription(MatchingFixture f) async {
    await f.cashcaval("plan", "Streamly", -60, due, paid: false, type: TransactionSpecialType.subscription);
    await setTransactionCurrency(f.db, await f.db.getTransactionFromPk("plan"),
        TransactionCurrency.atRate(originalAmount: -12, originalCurrency: "eur", rate: 5));
  }

  Future<List<Object?>> amounts(MatchingFixture f, String pk) async {
    Transaction t = await f.db.getTransactionFromPk(pk);
    return [t.paid, t.originalAmount, t.originalCurrency, t.amount, t.amountSource];
  }

  // Every transaction, without the modification times.
  Future<List<Transaction>> content(MatchingFixture f) async => [
        for (Transaction t in await (f.db.select(f.db.transactions)
              ..orderBy([(t) => OrderingTerm.asc(t.transactionPk)]))
            .get())
          t.copyWith(dateTimeModified: const Value(null)),
      ];

  // Imports the rows as a statement, links them to the entry, and checks that no conflict is left. Then checks `paid`,
  // and that Undo brings everything back.
  Future<void> payWith(
    WidgetTester tester,
    MatchingFixture f,
    List<ParsedRow> rows,
    CashcavalEntryRef ref,
    Future<void> Function() paid,
  ) async {
    late List<Transaction> before;
    await dbWork(tester, () async {
      await f.statement(rows, daysAgo(30), daysAgo(0));
      await f.run();
      before = await content(f);
      List<String> pks = [
        for (ParsedRow row in rows) (await f.external(row.counterparty!)).externalTransactionPk,
      ];
      expect(await reviewLinkRows(pks, ref, name: "Streamly"), isTrue);
      expect((await loadReviewQueue(f.db, f.account)).conflicts, isEmpty);
      await paid();
      expect(await repairTransactionCurrencies(f.db), isFalse);
      expect((await f.run()).writes, 0);
    });
    SnackbarMessage snackbar = snackbarKey.currentState!.currentQueue.single;
    await dbWork(tester, () async => snackbar.onTap!());
    await settleLong(tester);
    expect(await dbWork(tester, () => content(f)), before);
    await dismissSnackbars(tester);
  }

  const CashcavalEntryRef plan = CashcavalEntryRef(transactionPk: "plan");
  // The rows that pay 12.00 EUR, and the original amount, its currency, the amount and its source that it gets.
  for ((String, List<ParsedRow>, double, String, double, AccountAmountSource) c in [
    ("another amount in euros", [bank("STREAMLY", -45.90, original: -9)], -9, "eur", -45.90, booked),
    ("a row without euros at an unusual rate", [bank("STREAMLY", -75)], -12, "eur", -75, booked),
    ("a row that names a third currency", [bank("STREAMLY", -61.20, original: -13.4, currency: "USD")], -13.4, "usd",
        -61.20, booked),
    ("a pending row", [bank("STREAMLY", -45.90, original: -9, status: ExternalRowStatus.pending)], -9, "eur", -45.90,
        pending),
    ("two rows", [bank("FIRST PART", -30.60, original: -6), bank("SECOND PART", -31.50, original: -6.2)], -12.2, "eur",
        -62.10, booked),
    ("two rows in two currencies", [
      bank("FIRST PART", -30.60, original: -6),
      bank("SECOND PART", -31.50, original: -7, currency: "USD"),
    ], -12, "eur", -62.10, booked),
  ]) {
    testWidgets("${c.$1}: a due subscription takes what the bank says", (tester) async {
      MatchingFixture f = await open(tester);
      await dbWork(tester, () => subscription(f));
      await payWith(tester, f, c.$2, plan, () async {
        expect(await amounts(f, "plan"), [true, c.$3, c.$4, c.$5, c.$6]);
        // The next one costs what was scheduled.
        expect(await amounts(f, updatePredictableKey("plan")), [false, -12, "eur", -60, dayRate]);
      });
    });
  }

  for ((String, double?, String, List<double>) c in [
    ("the same euros", -12, "EUR", [-7, -5]),
    ("more euros, as a rest", -13.5, "EUR", [-7, -5, -1.5]),
    ("no euros", null, "EUR", [-7, -5]),
    ("another currency", -13.4, "USD", [-7, -5]),
  ]) {
    testWidgets("a due bill with items takes the bank's amount: ${c.$1}", (tester) async {
      MatchingFixture f = await open(tester);
      late String bill;
      await dbWork(tester, () async {
        bill = (await saveComposite(
            f.db,
            CompositeDraft(
              name: "Hosting",
              walletPk: "card",
              date: due,
              paid: false,
              schedule: monthly(due),
              currency: TransactionCurrency.atRate(originalAmount: -12, originalCurrency: "eur", rate: 5),
              items: [billItem("Server", -7, "food"), billItem("Domain", -5, "fees")],
            )))!;
      });
      await payWith(tester, f, [bank("HOSTING", -71.30, original: c.$2, currency: c.$3)],
          CashcavalEntryRef(compositePk: bill), () async {
        List<Transaction> items = await itemsOf(f.db, bill);
        expect([for (Transaction t in items) t.originalAmount], c.$4);
        expect(sumOf(items.map((t) => t.amount)), -71.30);
        expect({for (Transaction t in items) (t.paid, t.amountSource)}, {(true, booked)});
        List<Transaction> next = await itemsOf(f.db, updatePredictableKey(bill));
        expect([for (Transaction t in next) (t.paid, t.originalAmount, t.amount)],
            [(false, -7.0, -35.0), (false, -5.0, -25.0)]);
      });
    });
  }

  for (bool otherPaid in [false, true]) {
    testWidgets("a due transfer: the other side ${otherPaid ? "was paid before and stays" : "gets the bank's euros"}",
        (tester) async {
      MatchingFixture f = await open(tester);
      await dbWork(tester, () async {
        await f.cashcaval("in", "Euro savings", 100, due.add(const Duration(seconds: 31)),
            wallet: "euro", category: "0", paid: otherPaid, type: TransactionSpecialType.upcoming);
        await f.cashcaval("out", "Euro savings", -500, due.add(const Duration(seconds: 30)),
            category: "0", paired: "in", paid: false, type: TransactionSpecialType.upcoming);
        await setTransactionCurrency(f.db, await f.db.getTransactionFromPk("out"),
            TransactionCurrency.atRate(originalAmount: -100, originalCurrency: "eur", rate: 5));
      });
      await payWith(tester, f, [bank("EURO SAVINGS", -571.20, original: -102)],
          const CashcavalEntryRef(transactionPk: "out"), () async {
        expect(await amounts(f, "out"), [true, -102, "eur", -571.20, booked]);
        expect(await amounts(f, "in"), [true, null, null, otherPaid ? 100 : 102, null]);
      });
    });
  }

  test("a pending amount that the bank books unchanged is final, also at an unusual rate", () {
    TransactionCurrency payment = TransactionCurrency.atRate(originalAmount: -12, originalCurrency: "eur", rate: 5)
        .withAccountAmount(-75, source: pending);
    TransactionCurrency? settled(double amount, {bool isBooked = true}) =>
        settledBy(payment, BankPayment(amount: amount, booked: isBooked), dayRate: 5);
    expect((settled(-75)?.accountAmount, settled(-75)?.source), (-75, booked));
    expect(settled(-75, isBooked: false), isNull);
    expect(settled(-76), isNull);
  });
}

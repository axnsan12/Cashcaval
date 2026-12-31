import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadDatedRates, storeSnapshot;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/links.dart' show entryKey;
import 'package:budget/struct/external/matching.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/settlement.dart';
import 'package:budget/struct/external/statementRates.dart' show linkOf;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';

// The bank's amount on a payment in another currency (docs/features/transaction-currency.md §5.3, §5.4, and the worked
// examples 2 to 6): 1 EUR is 4.96 RON on November 11 and 4.97 RON after it. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  MatchingFixture f = MatchingFixture();
  final DateTime nov12 = DateTime(2026, 11, 12);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });
  setUp(() async {
    await f.setUp();
    appStateSettings["cachedCurrencyExchange"] = {"eur": 4.5 / 4.97, "ron": 4.5, "usd": 1.0};
    for ((String, double) day in [("2026-11-11", 4.96), ("2026-11-12", 4.97)]) {
      await storeSnapshot(
          f.db, day.$1, {"ron": 4.5, "eur": 4.5 / day.$2, "usd": 1.0}, {"ron", "eur", "usd"});
    }
    currentDatedRates = await loadDatedRates(f.db);
  });
  tearDown(() async {
    currentDatedRates = DatedRates.empty();
    await f.tearDown();
  });

  const CashcavalEntryRef dinnerRef = CashcavalEntryRef(transactionPk: "dinner");

  // Adds a dinner of 12.00 EUR on November 12, at the rate of the day.
  Future<void> dinner({TransactionCurrency Function(TransactionCurrency)? edit}) async {
    await f.cashcaval("dinner", "Taverna Lisboa", -59.64, DateTime(2026, 11, 12, 20));
    TransactionCurrency currency =
        TransactionCurrency.atRate(originalAmount: -12, originalCurrency: "eur", rate: 4.97);
    await setTransactionCurrency(f.db, await f.db.getTransactionFromPk("dinner"),
        edit == null ? currency : edit(currency));
  }

  ParsedRow bank(double? amount,
          {double? euros, String currency = "EUR", String name = "TAVERNA LISBOA", ExternalRowStatus? status}) =>
      ParsedRow(
        eventDate: nov12,
        bookingDate: status == ExternalRowStatus.pending ? null : DateTime(2026, 11, 14),
        amount: amount,
        counterparty: name,
        originalAmount: euros,
        originalCurrency: euros == null ? null : currency,
        status: status ?? ExternalRowStatus.booked,
        lineText: "$name $amount $euros",
        sourceId: "$name:$amount:$euros",
      );
  Future<void> book(List<ParsedRow> rows) async {
    await f.statement(rows, DateTime(2026, 11, 1), DateTime(2026, 11, 30));
    await f.run();
  }

  Future<Transaction> stored([String pk = "dinner"]) => f.db.getTransactionFromPk(pk);
  Future<List<Object?>> amounts([String pk = "dinner"]) async {
    Transaction t = await stored(pk);
    return [t.originalAmount, t.originalCurrency, t.amount, t.amountSource];
  }

  Future<String> pkOf(String name) async => (await f.external(name)).externalTransactionPk;
  Future<List<ExternalTransaction>> externals() => f.db.select(f.db.externalTransactions).get();
  Future<ReviewQueue> queue() async => loadReviewQueue(f.db, f.account);

  group("the rule", () {
    TransactionCurrency payment =
        TransactionCurrency.atRate(originalAmount: -12, originalCurrency: "eur", rate: 4.97);
    TransactionCurrency? settle(TransactionCurrency p, double amount,
            {bool booked = true, double? euros, String currency = "eur", double? dayRate = 4.97}) =>
        settledBy(
          p,
          BankPayment(
              amount: amount,
              booked: booked,
              originalAmount: euros,
              originalCurrency: euros == null ? null : currency),
          dayRate: dayRate,
        );

    test("an estimate takes an amount whose rate is at most 10 % off the day's", () {
      expect(settle(payment, -61.18)!.accountAmount, -61.18);
      expect(settle(payment, -61.18)!.source, AccountAmountSource.bankBooked);
      expect(settle(payment, -61.18, booked: false)!.source, AccountAmountSource.bankPending);
      for ((double, bool) c in [(-54.22, false), (-53.60, true), (-65.60, false), (-65.61, true)]) {
        expect(settle(payment, c.$1) == null, c.$2, reason: "${c.$1}");
      }
    });

    test("without a rate of the day, the rate of the payment decides", () {
      expect(settle(payment, -61.18, dayRate: null)!.accountAmount, -61.18);
      expect(settle(payment, -90, dayRate: null), isNull);
      TransactionCurrency unknown =
          TransactionCurrency.atRate(originalAmount: -12, originalCurrency: "eur", rate: 0);
      expect(settle(unknown, -90, dayRate: null)!.accountAmount, -90);
    });

    test("an original amount of the bank that differs settles nothing", () {
      expect(settle(payment, -61.18, euros: -12)!.accountAmount, -61.18);
      expect(settle(payment, -61.18, euros: -12.3), isNull);
      expect(settle(payment, -61.18, euros: -12, currency: "usd"), isNull);
      expect(settle(payment, 61.18), isNull);
    });

    test("the bank corrects its own amount, and an amount that the user typed stays", () {
      TransactionCurrency booked = settle(payment, -61.18)!;
      expect(settle(booked, -61.18), isNull);
      expect(settle(booked, -61.18, booked: false), isNull);
      expect(settle(booked, -61.5, booked: false), isNull);
      expect(settle(booked, -61.5)!.accountAmount, -61.5);
      TransactionCurrency typed = payment.withAccountAmount(-61);
      expect(settle(typed, -61.18), isNull);
      expect(settle(typed, -61, booked: false), isNull);
      expect(settle(typed, -61)!.source, AccountAmountSource.bankBooked);
    });
  });

  test("example 2: a booked row that names the euros settles the dinner", () async {
    await dinner();
    await book([bank(-61.18, euros: -12)]);
    expect((await f.matchOf("TAVERNA"))!.kind, ExternalMatchKind.autoLinked);
    expect(await amounts(), [-12, "eur", -61.18, AccountAmountSource.bankBooked]);
    Transaction t = await stored();
    expect(t.exchangeRate, closeTo(12 / 61.18, 1e-9));
    expect(t.exchangeRateOrigin, FixedRateOrigin.user);
    expect((await f.run()).writes, 0);
  });

  test("a row that names the euros matches a typed 12 euros whatever the lei say", () async {
    await dinner();
    await book([bank(-68, euros: -12)]);
    ExternalMatch match = (await f.matchOf("TAVERNA"))!;
    expect((match.kind, match.pass), (ExternalMatchKind.autoLinked, 1));
    // The rate is 14 % off, so "Amounts differ" asks.
    expect(await amounts(), [-12, "eur", -59.64, AccountAmountSource.dayRate]);
    expect((await queue()).conflicts.single.kind, ExternalConflict.amountsDiffer);
  });

  test("example 3: a pending amount is an estimate until the bank books it", () async {
    await dinner();
    ExternalSource connection = await f.db.externalAccountsDao
        .sourceOfKind(f.accountPk, ExternalSourceKind.psd2, label: "Bank");
    Future<void> fetch(ParsedRow row) async {
      await ExternalImporter(f.db).apply(ExternalImportRequest(
          accountPk: f.accountPk,
          sourcePk: connection.externalSourcePk,
          rows: [row],
          periodStart: DateTime(2026, 11, 1)));
      await f.run();
    }

    await fetch(bank(-60.95, status: ExternalRowStatus.pending));
    ExternalMatch match = (await f.matchOf("TAVERNA"))!;
    expect((match.kind, match.pass), (ExternalMatchKind.autoLinked, estimatePass));
    expect(await amounts(), [-12, "eur", -60.95, AccountAmountSource.bankPending]);
    // A fetch replaces the pending row, so the dinner links to a new external transaction.
    await fetch(bank(-61.18));
    expect(await externals(), hasLength(1));
    expect((await f.matchOf("TAVERNA"))!.kind, ExternalMatchKind.autoLinked);
    expect(await amounts(), [-12, "eur", -61.18, AccountAmountSource.bankBooked]);
  });

  test("a typed dinner 7.5 % under the bank's amount is suggested", () async {
    await dinner();
    await book([bank(-64.1)]);
    ExternalMatch match = (await f.matchOf("TAVERNA"))!;
    expect((match.kind, match.pass), (ExternalMatchKind.suggested, amountDiffersPass));
    await linkExternal(f.db, await pkOf("TAVERNA"), dinnerRef);
    expect((await amounts()).sublist(2), [-64.1, AccountAmountSource.bankBooked]);
  });

  group("a payment that only one side states in another currency", () {
    Future<(ExternalMatchKind, int?, String?)?> matched([String name = "TAVERNA"]) async {
      ExternalMatch? match = await f.matchOf(name);
      return match == null
          ? null
          : (match.kind, match.pass, match.entryRef == null ? null : entryKey(match.entryRef!));
    }

    const (ExternalMatchKind, int?, String?) suggested =
        (ExternalMatchKind.suggested, otherCurrencyPass, "t:dinner");

    // Adds the dinner as the user typed it in lei.
    Future<void> typedInLei() async {
      await f.cashcaval("dinner", "Taverna Lisboa", -59.64, DateTime(2026, 11, 12, 20));
    }

    test("is suggested up to 25 % off, and never linked by itself", () async {
      await dinner();
      for (double amount in [-67.0, -74.5, -46.0]) {
        await book([bank(amount)]);
        expect(await matched(), suggested, reason: "$amount");
        expect((await queue()).unmatched, isEmpty, reason: "$amount");
      }
      for (double amount in [-74.6, -44.0, 59.64]) {
        await book([bank(amount)]);
        expect((await matched())?.$1 ?? ExternalMatchKind.none, ExternalMatchKind.none, reason: "$amount");
      }
    });

    test("is suggested when the bank dates it four days later", () async {
      await dinner();
      ParsedRow late = bank(-64.1)..eventDate = DateTime(2026, 11, 16);
      await book([late]);
      expect(await matched(), suggested);
    });

    test("is suggested when the user typed it in lei and a source names the euros", () async {
      await typedInLei();
      await book([bank(-64.1, euros: -12)]);
      expect(await matched(), suggested);
      await linkExternal(f.db, await pkOf("TAVERNA"), dinnerRef);
      ReviewQueue after = await queue();
      expect(after.unmatched, isEmpty);
      expect(after.conflicts.single.kind, ExternalConflict.amountsDiffer);
    });

    test("is suggested when a notification gives only the euros, and then waits for the bank's row", () async {
      await typedInLei();
      await f.notify([bank(null, euros: -12)]);
      await f.run();
      expect(await matched(), suggested);
      await linkExternal(f.db, await pkOf("TAVERNA"), dinnerRef);
      await book([bank(-64.1)]);
      ExternalTransaction row = (await externals()).firstWhere((x) => x.amount != null);
      ExternalMatch match = await (f.db.select(f.db.externalMatches)
            ..where((m) => m.externalTransactionFk.equals(row.externalTransactionPk)))
          .getSingle();
      expect((match.kind, match.pass), (ExternalMatchKind.suggested, otherCurrencyPass));
      await linkExternal(f.db, row.externalTransactionPk, dinnerRef);
      expect(await externals(), hasLength(1));
    });

    // Links notifications of -12.00 euros, and one of a fee, to an entry in lei, and then the bank's row of -64.00.
    Future<int> rowsAfterLinking(double entry, List<ParsedRow> notified) async {
      await f.cashcaval("dinner", "Taverna Lisboa", entry, DateTime(2026, 11, 12, 20));
      await f.notify(notified);
      for (ExternalTransaction x in await externals()) {
        await linkExternal(f.db, x.externalTransactionPk, dinnerRef);
      }
      await book([bank(-64)]);
      ExternalTransaction row = (await externals()).firstWhere((x) => x.amount != null);
      await linkExternal(f.db, row.externalTransactionPk, dinnerRef);
      return (await externals()).length;
    }

    test("keeps two payments of one entry apart when the bank's row of one is linked", () async {
      ParsedRow second = bank(null, euros: -12)
        ..eventDate = DateTime(2026, 11, 13)
        ..sourceId = "second";
      expect(await rowsAfterLinking(-120, [bank(null, euros: -12), second]), 3);
    });

    test("merges only the row of the payment when a fee is linked too", () async {
      ParsedRow fee = bank(null, euros: -0.5, name: "TAVERNA LISBOA FEE");
      expect(await rowsAfterLinking(-60, [fee, bank(null, euros: -12)]), 2);
      expect({for (ExternalTransaction x in await externals()) (x.amount, x.originalAmount)}, {(-64, -12), (null, -0.5)});
    });

    test("isn't suggested under another name, for other euros, or without a sign of another currency", () async {
      await dinner();
      await book([bank(-67, name: "SUNRISE RESTAURANTS")]);
      expect((await matched("SUNRISE"))?.$1 ?? ExternalMatchKind.none, ExternalMatchKind.none);
      await book([bank(-68.83, euros: -13.5)]);
      expect((await matched())?.$1 ?? ExternalMatchKind.none, ExternalMatchKind.none);
      await f.db.deleteTransaction("dinner");
      await typedInLei();
      await book([bank(-67)]);
      expect((await matched())?.$1 ?? ExternalMatchKind.none, ExternalMatchKind.none);
    });

    test("leaves the payment to a row that fits it better", () async {
      await dinner();
      await book([bank(-67), bank(-61.18)]);
      ExternalTransaction near = (await externals()).firstWhere((x) => x.amount == -61.18);
      ExternalMatch match = await (f.db.select(f.db.externalMatches)
            ..where((m) => m.entryRef.isNotNull()))
          .getSingle();
      expect((match.externalTransactionFk, match.kind), (near.externalTransactionPk, ExternalMatchKind.autoLinked));
      expect((await queue()).unmatched, hasLength(1));
    });
  });

  test("an estimate without a similar name is only suggested", () async {
    await dinner();
    await book([bank(-61.18, name: "SUNRISE RESTAURANTS")]);
    ExternalMatch match = (await f.matchOf("SUNRISE"))!;
    expect((match.kind, match.pass), (ExternalMatchKind.suggested, estimatePass));
    expect((await amounts()).last, AccountAmountSource.dayRate);
  });

  for (double? lei in [null, -61.18]) {
    test("a bill in euros is paid by a row ${lei == null ? "without" : "with"} an amount in lei", () async {
      await f.cashcaval("bill", "Streambox", -59.52, DateTime(2026, 11, 11),
          paid: false, type: TransactionSpecialType.subscription);
      await setTransactionCurrency(f.db, await stored("bill"),
          TransactionCurrency.atRate(originalAmount: -12, originalCurrency: "eur", rate: 4.96));
      await book([bank(lei, euros: -12, name: "STREAMBOX")]);
      expect((await f.matchOf("STREAMBOX"))!.kind, ExternalMatchKind.markPaidSuggested);
      List<double?> paid = [];
      await linkRowsToEntry(
        f.db,
        [await pkOf("STREAMBOX")],
        const CashcavalEntryRef(transactionPk: "bill"),
        markPaid: (due, amount, date) async {
          paid.add(amount);
          Transaction now = due.copyWith(paid: true, dateCreated: date);
          await f.db.createOrUpdateTransaction(
              atRateOfItsDay(now, account: await f.db.getWalletInstance("card"), copied: false));
        },
      );
      expect(paid, [null]);
      expect((await amounts("bill")).sublist(2),
          lei == null ? [-59.64, AccountAmountSource.dayRate] : [-61.18, AccountAmountSource.bankBooked]);
    });
  }

  group("example 4: a notification in euros adds the dinner", () {
    Future<String> added() async {
      await f.notify([bank(null, euros: -12)]);
      return (await quickAddExternal(f.db, await pkOf("TAVERNA"), categoryPk: "food"))!;
    }

    test("at the rate of the day, without a balance difference", () async {
      String pk = await added();
      expect(await amounts(pk), [-12, "eur", -59.64, AccountAmountSource.dayRate]);
      await setTransactionCurrency(f.db, await stored(pk),
          currencyOfTransaction(await stored(pk), decimals: 2)!.withTypedRate(5.3));
      BalanceCheckData check = await loadBalanceCheck(f.db, f.account);
      expect(check.input.externals.single.estimate, -63.6);
    });

    test("a row 2.6 % off merges with it and settles", () async {
      String pk = await added();
      await book([bank(-61.18)]);
      expect(await externals(), hasLength(1));
      expect(await amounts(pk), [-12, "eur", -61.18, AccountAmountSource.bankBooked]);
    });

    test("a row 7.5 % off is suggested, and Link merges the rows and settles", () async {
      String pk = await added();
      await book([bank(-64.1)]);
      expect(await externals(), hasLength(2));
      ExternalTransaction row = (await externals()).firstWhere((x) => x.amount != null);
      ExternalMatch match = await (f.db.select(f.db.externalMatches)
            ..where((m) => m.externalTransactionFk.equals(row.externalTransactionPk)))
          .getSingle();
      expect((match.kind, match.pass, entryKey(match.entryRef!)),
          (ExternalMatchKind.suggested, openEntryPass, "t:" + pk));
      expect((await queue()).suggested.map((s) => s.row.pk), contains(row.externalTransactionPk));
      expect((await amounts(pk)).last, AccountAmountSource.dayRate);

      await linkExternal(f.db, row.externalTransactionPk, CashcavalEntryRef(transactionPk: pk));
      expect(await externals(), hasLength(1));
      expect(await amounts(pk), [-12, "eur", -64.1, AccountAmountSource.bankBooked]);
    });

    test("a row 12.3 % off is suggested, and Link merges the rows and asks about the amount", () async {
      String pk = await added();
      await book([bank(-67)]);
      ExternalTransaction row = (await externals()).firstWhere((x) => x.amount != null);
      ReviewQueue before = await queue();
      expect(before.unmatched, isEmpty);
      expect(before.suggested.single.row.pk, row.externalTransactionPk);

      await linkExternal(f.db, row.externalTransactionPk, CashcavalEntryRef(transactionPk: pk));
      expect(await externals(), hasLength(1));
      expect((await queue()).conflicts.single.kind, ExternalConflict.amountsDiffer);
      expect(await amounts(pk), [-12, "eur", -59.64, AccountAmountSource.dayRate]);
    });

    test("a rate that the user typed decides what the notification is worth", () async {
      String pk = await added();
      await setTransactionCurrency(f.db, await stored(pk),
          currencyOfTransaction(await stored(pk), decimals: 2)!.withTypedRate(5.3));
      await book([bank(-64.1)]);
      expect(await externals(), hasLength(1));
      expect(await amounts(pk), [-12, "eur", -64.1, AccountAmountSource.bankBooked]);
    });

    test("a row 27.4 % off stays unmatched", () async {
      await added();
      await book([bank(-76)]);
      ExternalTransaction row = (await externals()).firstWhere((x) => x.amount != null);
      ExternalMatch? match = await (f.db.select(f.db.externalMatches)
            ..where((m) => m.externalTransactionFk.equals(row.externalTransactionPk)))
          .getSingleOrNull();
      expect(match?.kind ?? ExternalMatchKind.none, ExternalMatchKind.none);
    });

    test("an exchange fee that is linked to the dinner stays a row of its own", () async {
      String pk = await added();
      await book([bank(-1.5, name: "EXCHANGE FEE")]);
      await linkExternal(f.db, await pkOf("EXCHANGE"), CashcavalEntryRef(transactionPk: pk));
      expect(await externals(), hasLength(2));
      expect((await amounts(pk)).sublist(2), [-59.64, AccountAmountSource.dayRate]);
      // Both settle the dinner together, once the bank gives the amount of the payment too.
      await book([bank(-1.5, name: "EXCHANGE FEE"), bank(-60, euros: -12)]);
      expect(await externals(), hasLength(2));
      expect((await amounts(pk)).sublist(2), [-61.5, AccountAmountSource.bankBooked]);
    });
  });

  test("example 5: an amount that the user typed asks", () async {
    await dinner(edit: (c) => c.withAccountAmount(-61));
    await book([bank(-61.18, euros: -12)]);
    expect((await f.matchOf("TAVERNA"))!.kind, ExternalMatchKind.autoLinked);
    expect(await amounts(), [-12, "eur", -61, AccountAmountSource.userAmount]);
    expect((await queue()).conflicts.single.kind, ExternalConflict.amountsDiffer);
    expect(await useBankAmount(f.db, [await pkOf("TAVERNA")]), isTrue);
    expect(await amounts(), [-12, "eur", -61.18, AccountAmountSource.bankBooked]);
    expect((await queue()).conflicts, isEmpty);
  });

  test("example 6: a tip settles only with Use Bank Amount", () async {
    await dinner();
    await book([bank(-68.83, euros: -13.5)]);
    String pk = await pkOf("TAVERNA");
    expect(await linkOf(f.db, pk), isNull);
    await linkExternal(f.db, pk, dinnerRef);
    expect((await amounts()).sublist(2), [-59.64, AccountAmountSource.dayRate]);
    expect(await useBankAmount(f.db, [pk]), isTrue);
    expect(await amounts(), [-13.5, "eur", -68.83, AccountAmountSource.bankBooked]);
    expect((await f.run()).writes, 0);
  });

  test("a row that repeats the account's own amount names no original one", () async {
    await dinner();
    await book([bank(-61.18, euros: -61.18, currency: "RON")]);
    ExternalMatch match = (await f.matchOf("TAVERNA"))!;
    expect((match.kind, match.pass), (ExternalMatchKind.autoLinked, estimatePass));
    expect(await amounts(), [-12, "eur", -61.18, AccountAmountSource.bankBooked]);
  });

  test("Use Bank Amount keeps the euros when the bank names lei", () async {
    await dinner(edit: (c) => c.withAccountAmount(-61));
    await book([bank(-61.18, euros: -61.18, currency: "RON")]);
    await linkExternal(f.db, await pkOf("TAVERNA"), dinnerRef);
    expect(await useBankAmount(f.db, [await pkOf("TAVERNA")]), isTrue);
    expect(await amounts(), [-12, "eur", -61.18, AccountAmountSource.bankBooked]);
  });

  test("Unlink turns the bank's amount back into an estimate", () async {
    await dinner();
    await book([bank(-61.18, euros: -12)]);
    await unlinkExternal(f.db, await pkOf("TAVERNA"));
    expect(await amounts(), [-12, "eur", -59.64, AccountAmountSource.dayRate]);
    await linkExternal(f.db, await pkOf("TAVERNA"), dinnerRef);
    expect(await amounts(), [-12, "eur", -61.18, AccountAmountSource.bankBooked]);
  });

  test("Unlink keeps an amount that the user typed", () async {
    await dinner(edit: (c) => c.withAccountAmount(-61));
    await book([bank(-61.18, euros: -12)]);
    await unlinkExternal(f.db, await pkOf("TAVERNA"));
    expect((await amounts()).sublist(2), [-61, AccountAmountSource.userAmount]);
  });

  test("Add on a booked row makes a payment with both amounts", () async {
    await book([bank(-61.18, euros: -12)]);
    String pk = (await quickAddExternal(f.db, await pkOf("TAVERNA"), categoryPk: "food"))!;
    expect(await amounts(pk), [-12, "eur", -61.18, AccountAmountSource.bankBooked]);
  });

  test("an estimate that another row fits exactly is left to that row", () async {
    await dinner();
    await f.cashcaval("lunch", "Taverna Lisboa", -60, DateTime(2026, 11, 12, 13));
    await book([bank(-60), bank(-61.18, euros: -12)]);
    Map<double?, String?> links = {
      for (ExternalTransaction x in await externals())
        x.amount: (await linkOf(f.db, x.externalTransactionPk))?.key,
    };
    expect(links, {-60.0: "t:lunch", -61.18: "t:dinner"});
  });
}

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadDatedRates;
import 'package:budget/struct/external/aiReconcile.dart';
import 'package:budget/struct/external/aiSuggestionActions.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/statementRates.dart' show linkOf;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';

// Use Bank Amount on the conflict "Group doesn't add up" (docs/features/external-accounts.md §5.6): an entry gets the sum
// of the external transactions that are linked to it, by the rules for one of them. One euro is 5 lei on every day.
// Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  MatchingFixture f = MatchingFixture();
  final DateTime day = DateTime(2026, 11, 12, 12);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });
  setUp(() async {
    await f.setUp();
    appStateSettings["cachedCurrencyExchange"] = {"eur": 1.0, "ron": 5.0, "usd": 1.25};
    currentDatedRates = await loadDatedRates(f.db);
  });
  tearDown(() async {
    currentDatedRates = DatedRates.empty();
    await f.tearDown();
  });

  int rows = 0;
  ParsedRow bank(double? amount, {double? original, String currency = "EUR", String? name}) => MatchingFixture.row(
      day, amount, name ?? "NORTHWIND ${++rows}",
      originalAmount: original, originalCurrency: original == null ? null : currency);

  // Imports bank rows and returns their keys.
  Future<List<String>> book(List<ParsedRow> rows) async {
    await f.statement(rows, DateTime(2026, 11, 1), DateTime(2026, 11, 30));
    await f.run();
    return [for (ParsedRow row in rows) (await f.external(row.counterparty!)).externalTransactionPk];
  }

  // Imports bank rows and links all of them to `ref`.
  Future<List<String>> link(CashcavalEntryRef ref, List<ParsedRow> rows) async {
    List<String> pks = await book(rows);
    await linkGroup(f.db, pks, ref);
    return pks;
  }

  CashcavalEntryRef entry(String pk) => CashcavalEntryRef(transactionPk: pk);
  Future<Transaction> stored(String pk) => f.db.getTransactionFromPk(pk);
  Future<List<ConflictCard>> conflicts([ExternalAccount? account]) async =>
      (await loadReviewQueue(f.db, account ?? f.account)).conflicts;

  // Uses the bank's amount on the group's card, and checks that the card goes, doesn't come back with the next run, and
  // that every link is the user's own.
  Future<void> settle(CashcavalEntryRef ref, List<String> pks, {ExternalAccount? account}) async {
    ConflictCard card = (await conflicts(account)).single;
    expect(card.kind, ExternalConflict.groupDoesntAddUp);
    expect([for (ReviewRow r in card.groupRows) r.pk], unorderedEquals(pks));
    expect(groupAmountFits([for (ReviewRow r in card.groupRows) r.x], card.entry!.resolved, account?.currency ?? "ron"),
        isTrue);
    expect(await useBankAmount(f.db, pks), isTrue);
    for (int run = 0; run < 2; run++) {
      expect(await conflicts(account), isEmpty, reason: "after $run runs");
      await runMatchingForAccount(f.db, (account ?? f.account).externalAccountPk);
    }
    for (String pk in pks) {
      EffectiveLink link = (await linkOf(f.db, pk))!;
      expect((link.key, link.origin), (entryKey(ref), LinkOrigin.confirmed));
    }
  }

  group("sets", () {
    test("a transaction to the sum of its rows", () async {
      await f.cashcaval("tiles", "Tiles", -60, day);
      await settle(entry("tiles"), await link(entry("tiles"), [bank(-45.1), bank(-20.2)]));
      expect(((await stored("tiles")).amount, (await stored("tiles")).income), (-65.3, false));
    });

    test("a transaction in the account's currency, whatever currencies its rows name", () async {
      await f.cashcaval("tiles", "Tiles", -60, day);
      await settle(entry("tiles"),
          await link(entry("tiles"), [bank(-50, original: -10), bank(-20, original: -5, currency: "USD")]));
      expect(((await stored("tiles")).amount, (await stored("tiles")).originalAmount), (-70, null));
    });

    test("an income to the sum of three rows", () async {
      await f.cashcaval("salary", "Salary", 3000, day);
      await settle(entry("salary"), await link(entry("salary"), [bank(1500), bank(1600), bank(-20)]));
      expect(((await stored("salary")).amount, (await stored("salary")).income), (3080, true));
    });

    test("a transaction, and keeps the row that the matching linked by itself", () async {
      await f.cashcaval("tiles", "Tile Market", -60, day);
      List<String> pks = await book([bank(-60, name: "TILE MARKET"), bank(-3.5, name: "DELIVERY")]);
      expect((await linkOf(f.db, pks.first))!.origin, LinkOrigin.automatic);
      // The link of another device arrives with a sync, before the matching runs here.
      await f.db.into(f.db.externalMatchDecisions).insert(ExternalMatchDecisionsCompanion.insert(
          externalTransactionFk: pks.last,
          externalAccountFk: f.accountPk,
          kind: ExternalDecisionKind.confirmed,
          entryRef: Value(entry("tiles"))));
      await settle(entry("tiles"), pks);
      expect((await stored("tiles")).amount, -63.5);
    });

    test("a transaction with a fee and money back beside it, which stay as they are", () async {
      await f.cashcaval("tiles", "Tiles", -55, day);
      await f.cashcaval("fee", "Card fee", -3, day);
      await f.cashcaval("back", "Voucher", 1, day);
      await (f.db.update(f.db.transactions)..where((t) => t.transactionPk.isIn(["fee", "back"])))
          .write(const TransactionsCompanion(linkedTransactionFk: Value("tiles")));
      await settle(entry("tiles"), await link(entry("tiles"), [bank(-30), bank(-31)]));
      expect((await stored("tiles")).amount, -61);
      expect(((await stored("fee")).amount, (await stored("back")).amount), (-3, 1));
    });

    test("a receipt, whose Rest takes the difference", () async {
      for (double paid in [-65, -52.5]) {
        String pk = (await saveComposite(
          f.db,
          CompositeDraft(name: "Garden Depot", walletPk: "card", date: day, total: -60, categoryPk: "food", items: [
            CompositeItemDraft(name: "Shovel", amount: -40, kind: CompositeItemKind.expense, categoryPk: "transport"),
          ]),
        ))!;
        CashcavalEntryRef ref = CashcavalEntryRef(compositePk: pk);
        await settle(ref, await link(ref, [bank(-20), bank(paid + 20)]));
        expect([for (Transaction t in await itemsOf(f.db, pk)) t.amount], [-40, paid + 40]);
        expect((await resolveEntry(f.db, ref))!.total, paid);
        expect(await repairComposites(f.db), isFalse);
      }
    });
  });

  group("in another currency, sets", () {
    // Adds a dinner of `euros` for which the user typed what the card paid.
    Future<void> dinner(double euros, double lei) async {
      await f.cashcaval("dinner", "Casa do Rio", lei, day);
      await setTransactionCurrency(f.db, await stored("dinner"),
          TransactionCurrency.atRate(originalAmount: euros, originalCurrency: "eur", rate: 5).withAccountAmount(lei));
    }

    Future<List<Object?>> amounts(String pk) async {
      Transaction t = await stored(pk);
      return [t.originalAmount, t.originalCurrency, t.amount, t.amountSource];
    }

    test("a payment to both sums", () async {
      await dinner(-55, -275);
      await settle(entry("dinner"),
          await link(entry("dinner"), [bank(-251.1, original: -50.1), bank(-50.2, original: -10.2)]));
      expect(await amounts("dinner"), [-60.3, "eur", -301.3, AccountAmountSource.bankBooked]);
    });

    test("a payment with its exchange fee, which names no euros", () async {
      await dinner(-12, -61);
      await settle(entry("dinner"), await link(entry("dinner"), [bank(-61.2, original: -12), bank(-1.5)]));
      expect(await amounts("dinner"), [-12, "eur", -62.7, AccountAmountSource.bankBooked]);
    });

    test("a payment that the bank gives in lei alone", () async {
      await dinner(-12, -61);
      await settle(entry("dinner"), await link(entry("dinner"), [bank(-50.1), bank(-12.2)]));
      expect(await amounts("dinner"), [-12, "eur", -62.3, AccountAmountSource.bankBooked]);
    });

    test("a receipt, whose items keep their euros and whose Rest takes the tip", () async {
      String pk = (await saveComposite(
        f.db,
        CompositeDraft(
          name: "Casa do Rio",
          walletPk: "card",
          date: day,
          total: -40,
          categoryPk: "food",
          currency: TransactionCurrency.atRate(originalAmount: -40, originalCurrency: "eur", rate: 5),
          items: [
            for ((String, double) item in [("Mains", -25), ("Drinks", -10)])
              CompositeItemDraft(
                  name: item.$1, amount: item.$2, kind: CompositeItemKind.expense, categoryPk: "transport"),
          ],
        ),
      ))!;
      CashcavalEntryRef ref = CashcavalEntryRef(compositePk: pk);
      await settle(ref, await link(ref, [bank(-150, original: -30), bank(-67.5, original: -13.5)]));
      expect([for (Transaction t in await itemsOf(f.db, pk)) t.originalAmount], [-25, -10, -8.5]);
      ResolvedEntry entry = (await resolveEntry(f.db, ref))!;
      expect((entry.originalAmount, entry.total), (-43.5, -217.5));
      expect(await repairComposites(f.db), isFalse);
      expect(await repairTransactionCurrencies(f.db), isFalse);
    });

    test("one side of a transfer, and the euros of the other side", () async {
      await f.cashcaval("in", "Exchange", 100, day, wallet: "euro", category: "0");
      await f.cashcaval("out", "Exchange", -500, day, category: "0", paired: "in");
      await setTransactionCurrency(f.db, await stored("out"),
          TransactionCurrency.atRate(originalAmount: -100, originalCurrency: "eur", rate: 5));
      await settle(entry("out"), await link(entry("out"), [bank(-400, original: -80), bank(-203, original: -40)]));
      expect(await amounts("out"), [-120, "eur", -603, AccountAmountSource.bankBooked]);
      expect(await amounts("in"), [null, null, 120, null]);
    });
  });

  group("of a transfer, sets", () {
    Future<void> transfer() async {
      await f.cashcaval("in", "Savings", 100, day, wallet: "savings", category: "0");
      await f.cashcaval("out", "Savings", -100, day, category: "0", paired: "in");
    }

    test("both sides", () async {
      await transfer();
      await settle(entry("out"), await link(entry("out"), [bank(-60.1), bank(-45.2)]));
      expect(((await stored("out")).amount, (await stored("in")).amount), (-105.3, 105.3));
    });

    test("one side, when a bank row of its own accounts for the other", () async {
      await transfer();
      ExternalAccount savings = await f.db.externalAccountsDao.createAccount(
          walletPk: "savings", currency: "ron", name: "Savings bank", kind: ExternalAccountKind.bankAccount,
          matchFrom: DateTime(2026, 10));
      await _notify(f.db, savings, [bank(100, name: "FROM CARD")]);
      ExternalTransaction own = await (f.db.select(f.db.externalTransactions)
            ..where((x) => x.externalAccountFk.equals(savings.externalAccountPk)))
          .getSingle();
      await linkExternal(f.db, own.externalTransactionPk, entry("in"));
      await settle(entry("out"), await link(entry("out"), [bank(-60), bank(-45)]));
      expect(((await stored("out")).amount, (await stored("in")).amount), (-105, 100));
    });
  });

  group("of a purchase that two accounts paid, sets", () {
    late String pk;
    setUp(() async {
      // Garden Depot for 340: the card paid 300, and Cash 40.
      pk = (await saveComposite(
        f.db,
        CompositeDraft(name: "Garden Depot", walletPk: "card", date: day, total: -300, categoryPk: "food", items: [
          CompositeItemDraft(amount: 40, kind: CompositeItemKind.transfer, transfersIn: true, transferWalletPk: "cash"),
        ]),
      ))!;
      expect(purchasePrice(await itemsOf(f.db, pk)), -340);
    });
    Future<Transaction> part() =>
        (f.db.select(f.db.transactions)..where((t) => t.walletFk.equals("cash"))).getSingle();

    test("what the other account paid, and leaves the price", () async {
      ExternalAccount cash = await f.db.externalAccountsDao.createAccount(
          walletPk: "cash", currency: "ron", name: "Cash bank", kind: ExternalAccountKind.bankAccount,
          matchFrom: DateTime(2026, 10));
      await _notify(f.db, cash, [bank(-25.1), bank(-18.2)]);
      List<String> pks = [
        for (ExternalTransaction x in await (f.db.select(f.db.externalTransactions)
              ..where((x) => x.externalAccountFk.equals(cash.externalAccountPk)))
            .get())
          x.externalTransactionPk,
      ];
      CashcavalEntryRef ref = entry((await part()).transactionPk);
      await linkGroup(f.db, pks, ref);
      await settle(ref, pks, account: cash);
      expect((await part()).amount, -43.3);
      expect(purchasePrice(await itemsOf(f.db, pk)), -340);
      expect((await resolveEntry(f.db, CashcavalEntryRef(compositePk: pk)))!.total, -300);
    });

    test("what the main account paid, and leaves the other account", () async {
      CashcavalEntryRef ref = CashcavalEntryRef(compositePk: pk);
      await settle(ref, await link(ref, [bank(-200), bank(-110)]));
      expect((await resolveEntry(f.db, ref))!.total, -310);
      expect((await part()).amount, -40);
    });
  });

  group("changes nothing for", () {
    // Every Cashcaval transaction and every decision, without the times of the change.
    Future<List<Object>> state() async => [
          for (Transaction t in await f.db.select(f.db.transactions).get()) (t.transactionPk, t.amount, t.originalAmount),
          for (ExternalMatchDecision d in await f.db.select(f.db.externalMatchDecisions).get())
            (d.externalTransactionFk, d.kind, d.entryRef),
        ];
    Future<void> declines(List<String> pks) async {
      List<Object> before = await state();
      expect(await useBankAmount(f.db, pks), isFalse);
      expect(await state(), before);
    }

    // Checks that the card of the group offers no Use Bank Amount either.
    Future<void> hides(List<String> pks) async {
      ConflictCard card = (await conflicts()).singleWhere((c) => c.kind == ExternalConflict.groupDoesntAddUp);
      expect(groupAmountFits([for (ReviewRow r in card.groupRows) r.x], card.entry!.resolved, "ron"), isFalse);
      await declines(pks);
    }

    for ((String, double) back in [("comes to nothing", 60), ("goes the other way", 75)]) {
      test("a sum that ${back.$1}", () async {
        await f.cashcaval("tiles", "Tiles", -60, day);
        await hides(await link(entry("tiles"), [bank(-60), bank(back.$2)]));
      });
    }

    test("rows in several currencies, on a payment in another currency", () async {
      await f.cashcaval("dinner", "Casa do Rio", -61, day);
      await setTransactionCurrency(f.db, await stored("dinner"),
          TransactionCurrency.atRate(originalAmount: -12, originalCurrency: "eur", rate: 5).withAccountAmount(-61));
      await hides(await link(entry("dinner"), [bank(-50, original: -10), bank(-20, original: -5, currency: "USD")]));
    });

    test("original amounts that go the other way than the sum", () async {
      await f.cashcaval("dinner", "Casa do Rio", -61, day);
      await setTransactionCurrency(f.db, await stored("dinner"),
          TransactionCurrency.atRate(originalAmount: -12, originalCurrency: "eur", rate: 5).withAccountAmount(-61));
      await hides(await link(entry("dinner"), [bank(-50, original: -10), bank(48, original: 10)]));
    });

    test("a row without an amount in the account's currency", () async {
      await f.cashcaval("tiles", "Tiles", -60, day);
      List<String> pks = await link(entry("tiles"), [bank(-45), bank(null, original: -4)]);
      expect(await conflicts(), isEmpty);
      await declines(pks);
    });

    test("rows that aren't linked to one entry", () async {
      await f.cashcaval("tiles", "Tiles", -60, day);
      await f.cashcaval("paint", "Paint", -30, day);
      List<String> pks = await book([bank(-45), bank(-35), bank(-7)]);
      await linkExternal(f.db, pks[0], entry("tiles"));
      await linkExternal(f.db, pks[1], entry("paint"));
      await declines(pks.sublist(0, 2));
      await declines([pks[0], pks[2]]);
      await declines([]);
    });
  });

  group("a voided row doesn't count", () {
    Future<void> release(String pk) => (f.db.update(f.db.externalTransactions)
          ..where((x) => x.externalTransactionPk.equals(pk)))
        .write(const ExternalTransactionsCompanion(status: Value(ExternalRowStatus.voided)));
    // Adds a transaction of `amount` with rows of 40, 20 and 5, and voids the last one.
    Future<List<String>> tiles(double amount) async {
      await f.cashcaval("tiles", "Tiles", amount, day);
      List<String> pks = await link(entry("tiles"), [bank(-40), bank(-20), bank(-5)]);
      await release(pks.last);
      return pks;
    }

    test("in the review queue", () async {
      List<String> pks = await tiles(-65);
      await settle(entry("tiles"), pks.sublist(0, 2));
      expect((await stored("tiles")).amount, -60);
      // With one row left, the amounts of the two differ.
      await release(pks[1]);
      ConflictCard card = (await conflicts()).single;
      expect((card.kind, card.row.pk), (ExternalConflict.amountsDiffer, pks.first));
      expect(await useBankAmount(f.db, [card.row.pk]), isTrue);
      expect((await stored("tiles")).amount, -40);
      expect(await conflicts(), isEmpty);
    });

    test("in what AI is asked about", () async {
      Future<List<List<String>>> gaps() async => [
            for (ReconcileGap gap in (await loadReconcileInput(f.db, f.account, now: DateTime(2026, 12, 5))).gaps)
              [for (ReconcileRow row in gap.banks) row.key],
          ];
      List<String> pks = await tiles(-60);
      expect(await gaps(), isEmpty);
      await release(pks[1]);
      expect(await gaps(), [[pks.first]]);
      await release(pks.first);
      expect(await gaps(), isEmpty);
    });

    test("for a suggestion of the AI", () async {
      List<String> pks = await tiles(-60);
      await f.cashcaval("paint", "Paint", -40, day);
      AiSuggestion to(String pk) => AiSuggestion(
          kind: ReconcileKind.link, accountPk: f.accountPk, certainty: 0.9, daysApart: 0, createdAt: day,
          externalPks: [pks.first], entryKeys: [entryKey(entry(pk))]);
      Future<List<AiSuggestion>> open(AiSuggestion s) => applicableSuggestions(f.db, f.account, [s]);
      // The two rows add up to their transaction, so none of them looks for another one.
      expect(await open(to("paint")), isEmpty);
      // The row that is left alone corrects its transaction.
      await release(pks[1]);
      AiSuggestion correct = to("tiles");
      expect(await open(correct), [correct]);
      await confirmLinkSuggestion(f.db, correct);
      expect((await stored("tiles")).amount, -40);
      expect(await conflicts(), isEmpty);
    });

    test("in the row that has a fee in it", () async {
      await f.cashcaval("tiles", "Tiles", -500, day);
      await f.cashcaval("fee", "Card fee", -2, day);
      await (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals("fee")))
          .write(const TransactionsCompanion(linkedTransactionFk: Value("tiles")));
      List<String> pks = await link(entry("tiles"), [bank(-502), bank(-5)]);
      await release(pks.last);
      // A later row of the fee's name and amount doesn't take it out of the first one.
      await f.notify([bank(-2, name: "CARD FEE")]);
      await f.run();
      expect((await f.matchOf("CARD FEE"))?.entryRef, isNull);
    });
  });
}

// Adds rows that the notifications of `account` report, and runs its matching.
Future<void> _notify(FinanceDatabase db, ExternalAccount account, List<ParsedRow> rows) async {
  ExternalSource source = await db.externalAccountsDao
      .sourceOfKind(account.externalAccountPk, ExternalSourceKind.notification, label: "Notifications");
  await ExternalImporter(db).apply(ExternalImportRequest(
      accountPk: account.externalAccountPk, sourcePk: source.externalSourcePk, rows: rows));
  await runMatchingForAccount(db, account.externalAccountPk);
}

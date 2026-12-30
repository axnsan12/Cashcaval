import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/cleanSlates.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/slateActions.dart' as actions;
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/two_accounts.dart';

// The automatic links before a clean slate (docs/features/external-accounts.md §7.9.5): which pairs the match run links
// there, which it leaves to the user, and that a link moves no balance. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  DateTime dec(int d, [int hour = 12, int minute = 0]) => DateTime(2026, 12, d, hour, minute);
  late MatchingFixture f;

  Future<void> open({bool autoLink = true}) async {
    f = MatchingFixture();
    await f.setUp(matchFrom: DateTime(2026, 11, 1), autoLink: autoLink);
    await f.db.externalAccountsDao
        .updateAccount(f.account.copyWith(shownBalanceMode: ExternalShownBalanceMode.balance));
    f.account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
    await f.cashcaval("opening", "Opening", 500, dec(1, 8));
  }

  setUp(open);
  tearDown(() => f.db.close());

  Future<String> setSlate(double amount, DateTime at, [ExternalBalanceType type = ExternalBalanceType.reading]) =>
      f.db.externalAccountsDao
          .saveSlate(accountPk: f.accountPk, type: type, amount: amount, referenceDate: at);
  Future<BalanceCheckData> load() => loadBalanceCheck(f.db, f.account, now: dec(28));
  Future<ReviewQueue> stretch(String slate) async => (await loadStretchQueue(f.db, f.account, slate))!;
  // The entry of each linked bank row, by the row's counterparty and day.
  Future<Map<String, String>> links() async {
    BalanceCheckData data = await load();
    return {
      for (MapEntry<String, EffectiveLink> l in data.linkState.links.entries)
        if (data.external(l.key) case ExternalTransaction x) "${x.counterparty} ${x.eventDate.day}": l.value.key,
    };
  }

  // The account today, and what each clean slate lacks.
  Future<List<Object>> balances() async {
    BalanceCheckData data = await load();
    return [
      data.reconciler.cashcavalAt(data.now).toStringAsFixed(2),
      data.reconciler.slateCorrections().toString(),
      data.reconciler.slateDifferences().toString(),
    ];
  }

  ParsedRow shop(int day, [double amount = -70, String name = "FRESHMART"]) => MatchingFixture.row(dec(day), amount, name);

  group("a sure pair", () {
    late String slate;
    setUp(() async {
      slate = await setSlate(417.50, dec(10, 9));
      await f.cashcaval("groceries", "Freshmart", -70, dec(5));
      await f.run(correcting: {slate});
      await f.notify([shop(5), MatchingFixture.row(dec(3), -12.50, "MONTHLY FEE")]);
    });

    test("of an older import is linked, and no balance moves", () async {
      expect((await stretch(slate)).badgeCount, 2);
      List<Object> before = await balances();
      // The preview of an import counts it as well.
      expect(await linkedByMatching(f.db, f.accountPk), {(await f.external("FRESHMART")).externalTransactionPk});
      await f.run();
      expect(await links(), {"FRESHMART 5": "t:groceries"});
      expect(await balances(), before);
      ReviewQueue queue = await stretch(slate);
      expect([for (var (ReviewRow row, ReviewEntry entry) in queue.matched) (row.x.eventDate.day, entry.key)],
          [(5, "t:groceries")]);
      expect([queue.badgeCount, queue.unmatched.single.x.amount], [1, -12.50]);
      // Cashcaval has what it had, and the next run finds nothing to do.
      expect(await f.db.tryGetTransactionFromPk(correctionKey(slate)), isNotNull);
      expect(await f.db.select(f.db.transactions).get(), hasLength(3));
      expect((await f.run()).writes, 0);
    });

    test("that the user unlinks stays apart", () async {
      await f.run();
      await unlinkExternal(f.db, (await f.external("FRESHMART")).externalTransactionPk);
      for (int i = 0; i < 2; i++) {
        await f.run();
        expect(await links(), isEmpty);
      }
      ReviewQueue queue = await stretch(slate);
      expect([queue.matched.length, queue.suggested.length, queue.unmatched.length], [0, 0, 2]);
    });

    test("keeps its link when its clean slate goes, and when the transaction changes", () async {
      await f.run();
      Transaction t = (await f.db.tryGetTransactionFromPk("groceries"))!;
      await f.db.createOrUpdateTransaction(t.copyWith(amount: -65), originalTransaction: t);
      await f.run();
      expect(await links(), {"FRESHMART 5": "t:groceries"});
      await f.db.createOrUpdateTransaction(t, originalTransaction: t.copyWith(amount: -65));
      await actions.removeSlateOf(f.db, await load(), slate);
      expect(await links(), {"FRESHMART 5": "t:groceries"});
      expect((await f.run()).writes, 0);
    });

    test("is a suggestion while the account doesn't link automatically", () async {
      await f.db.externalAccountsDao.updateAccount(f.account.copyWith(autoLink: false));
      expect((await f.run()).writes, 0);
      expect([await links(), (await stretch(slate)).suggested.single.entry!.key], [{}, "t:groceries"]);
      await f.db.externalAccountsDao.updateAccount(f.account.copyWith(autoLink: true));
      await f.run();
      expect(await links(), {"FRESHMART 5": "t:groceries"});
    });

    test("is left alone where the user ignores the stretch, until they take that back", () async {
      await f.db.externalAccountsDao.ignoreBeforeSlate(slate, true);
      expect([(await f.run()).writes, await links()], [0, {}]);
      // A newer clean slate starts a stretch of its own, and the older one stays ignored.
      await setSlate(300, dec(20, 9));
      await f.cashcaval("later", "Booknook", -20, dec(15));
      await f.notify([shop(15, -20, "BOOKNOOK")]);
      await f.run();
      expect(await links(), {"BOOKNOOK 15": "t:later"});
      await f.db.externalAccountsDao.ignoreBeforeSlate(slate, false);
      await f.run();
      expect(await links(), {"BOOKNOOK 15": "t:later", "FRESHMART 5": "t:groceries"});
    });
  });

  test("before a start without a balance nothing is linked", () async {
    await f.db.externalAccountsDao.saveSlate(
        balancePk: firstSlateKey(f.accountPk),
        accountPk: f.accountPk,
        type: ExternalBalanceType.other,
        referenceDate: dec(8));
    await f.cashcaval("groceries", "Freshmart", -70, dec(5));
    await f.notify([shop(5)]);
    await f.run();
    expect(await links(), isEmpty);
    // The same with a real clean slate after it.
    await setSlate(430, dec(10, 9));
    await f.run();
    expect(await links(), isEmpty);
  });

  group("a pair stays a suggestion", () {
    for (ExternalBalanceType type in [
      ExternalBalanceType.reading,
      ExternalBalanceType.closingBooked,
      ExternalBalanceType.cashcaval,
    ]) {
      // The day of the bank's row, that of the transaction, and whether a clean slate lies between them.
      for (var (int row, int entry, bool crosses) in [(9, 11, true), (6, 4, true), (4, 6, true), (7, 9, false)]) {
        test("${crosses ? "across" : "unless both are on one side of"} a clean slate of the type ${type.name}: "
            "the bank's row on Dec $row, the transaction on Dec $entry", () async {
          Set<String> slates = {await setSlate(430, dec(5), type), await setSlate(300, dec(10), type)};
          await f.cashcaval("groceries", "Freshmart", -70, dec(entry));
          await f.statement([MatchingFixture.row(dec(row, 0), -70, "FRESHMART", booked: dec(row, 0))], dec(1, 0), dec(20, 0));
          for (Set<String> correcting in [<String>{}, slates]) {
            await f.run(correcting: correcting);
            await f.db.delete(f.db.externalMatches).go();
            List<Object> before = await balances();
            await f.run();
            expect(await links(), crosses ? <String, String>{} : {"FRESHMART $row": "t:groceries"});
            expect(await balances(), before);
          }
        });
      }
    }

    test("when the names or the days are too far apart, or two transactions fit", () async {
      String slate = await setSlate(300, dec(20, 9));
      await f.cashcaval("name", "Lunch", -10, dec(3));
      await f.cashcaval("day", "Freshmart", -20, dec(8));
      await f.cashcaval("one", "Freshmart", -30, dec(12, 9));
      await f.cashcaval("two", "Freshmart groceries", -30, dec(12, 18));
      await f.cashcaval("amount", "Freshmart", -40.50, dec(15));
      await f.cashcaval("due", "Freshmart", -50, dec(17), paid: false, type: TransactionSpecialType.upcoming);
      await f.notify([shop(3, -10), shop(4, -20), shop(12, -30), shop(15, -40), shop(17, -50)]);
      expect([(await f.run()).writes, await links()], [0, {}]);
      ReviewQueue queue = await stretch(slate);
      expect([for (SuggestionCard card in queue.suggested) card.row.x.amount], [-50, -40, -30, -20, -10]);
      expect(queue.unmatched, isEmpty);
    });

    test("when a refund cancels the payment out", () async {
      await setSlate(300, dec(20, 9));
      await f.cashcaval("groceries", "Freshmart", -70, dec(5));
      await f.notify([shop(5), shop(6, 70)]);
      expect([(await f.run()).writes, await links()], [0, {}]);
    });

    test("when the bank's amount would settle a payment in another currency", () async {
      String slate = await setSlate(300, dec(20, 9));
      await f.cashcaval("hotel", "Harbor Hotel", -50, dec(5));
      Future<void> estimate(double amount) async => setTransactionCurrency(
            f.db,
            await f.db.getTransactionFromPk("hotel"),
            TransactionCurrency(
              originalAmount: -10,
              originalCurrency: "eur",
              accountAmount: amount,
              rate: amount / -10,
              source: AccountAmountSource.dayRate,
            ),
          );
      await estimate(-50);
      await f.notify([
        MatchingFixture.row(dec(5), -50, "HARBOR HOTEL", originalAmount: -10, originalCurrency: "EUR"),
      ]);
      Transaction before = await f.db.getTransactionFromPk("hotel");
      expect([(await f.run()).writes, await links()], [0, {}]);
      expect(await f.db.getTransactionFromPk("hotel"), before);
      expect((await stretch(slate)).suggested.single.entry!.key, "t:hotel");

      // A transaction in the account's currency has nothing to settle. Beside one with the same original amount it
      // isn't sure, whatever that one is estimated at.
      await estimate(-49);
      await f.cashcaval("typed", "Harbor Hotel", -50, dec(6));
      expect([(await f.run()).writes, await links()], [0, {}]);
      await f.db.deleteTransaction("hotel");
      await f.run();
      expect(await links(), {"HARBOR HOTEL 5": "t:typed"});
      expect((await f.db.getTransactionFromPk("typed")).amount, -50);
    });
  });

  test("a transaction that a row after the clean slate could take isn't lost to an older row", () async {
    // Another name keeps the later pair a suggestion.
    await setSlate(430, dec(10, 23));
    await f.cashcaval("groceries", "Freshmart", -70, dec(10));
    await f.notify([shop(10), shop(13, -70, "BOOKNOOK")]);
    await f.run();
    expect((await f.matchOf("BOOKNOOK"))!.entryRef, CashcavalEntryRef(transactionPk: "groceries"));
    expect(await links(), isEmpty);
    // Once the later row has its own transaction, the older pair is sure.
    await f.cashcaval("books", "Booknook", -70, dec(13));
    await f.run();
    expect(await links(), {"FRESHMART 10": "t:groceries", "BOOKNOOK 13": "t:books"});
  });

  test("a transaction that a row of another account links goes to no older row", () async {
    SecondAccount other = await SecondAccount.open(f);
    await setSlate(430, dec(10, 9));
    await f.cashcaval("groceries", "Freshmart", -70, dec(5));
    await other.notify([shop(5)]);
    await linkExternal(f.db, (await other.external("FRESHMART")).externalTransactionPk,
        CashcavalEntryRef(transactionPk: "groceries"));
    await f.notify([shop(5)]);
    expect([(await f.run()).writes, await links()], [0, {}]);
  });

  test("equal payments pair one to one, and a receipt goes by its total", () async {
    await setSlate(300, dec(20, 9));
    await f.cashcaval("tram1", "Tram ticket", -5, dec(4, 8));
    await f.cashcaval("tram2", "Tram ticket", -5, dec(4, 18));
    await f.db.into(f.db.compositeTransactions).insert(
        CompositeTransactionsCompanion.insert(compositePk: const Value("receipt"), name: "Freshmart"));
    for (var (String pk, double amount) in [("milk", -30.0), ("bread", -40.0)]) {
      await f.cashcaval(pk, pk, amount, dec(5));
      await (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals(pk)))
          .write(const TransactionsCompanion(compositeFk: Value("receipt")));
    }
    await f.statement([
      MatchingFixture.row(dec(4, 0), -5, "TRAM TICKET", note: "first"),
      MatchingFixture.row(dec(4, 0), -5, "TRAM TICKET", note: "second"),
      MatchingFixture.row(dec(5, 0), -70, "FRESHMART"),
    ], dec(1, 0), dec(8, 0));
    await f.run();
    BalanceCheckData data = await load();
    expect([for (EffectiveLink link in data.linkState.links.values) link.key],
        unorderedEquals(["t:tram1", "t:tram2", "c:receipt"]));
  });

  test("a clean slate that is set while suggestions wait leaves alone as many as its sheet says", () async {
    await f.cashcaval("groceries", "Freshmart", -70, dec(5));
    await f.cashcaval("lunch", "Lunch", -10, dec(6));
    await f.notify([shop(5), shop(6, -10, "BOOKNOOK"), MatchingFixture.row(dec(3), -12.50, "MONTHLY FEE")]);
    await f.run();
    BalanceCheckData data = await load();
    BalanceRowInput slate = BalanceRowInput(
        key: "new",
        type: ExternalBalanceType.reading,
        amount: 400,
        referenceDate: dec(10, 9),
        enteredByUser: true,
        cleanSlate: true);
    int leftAlone = previewSlate(data, slate).leftAlone.toReview;
    String key = await actions.setSlate(f.db, data, slate);
    Future<void> expectLeft() async {
      ReviewQueue queue = await stretch(key);
      expect([leftAlone, queue.badgeCount, queue.matched.length], [2, 2, 1]);
      expect(await links(), {"FRESHMART 5": "t:groceries"});
    }

    await expectLeft();
    await f.run();
    await expectLeft();
    // Everything comes back with the links it had.
    data = await load();
    expect(previewSlateRemoval(data, key).back.toReview, 2);
    await actions.removeSlateOf(f.db, data, key);
    expect([(await loadReviewQueue(f.db, f.account)).badgeCount, await links()], [2, {"FRESHMART 5": "t:groceries"}]);
  });

  test("whatever the clean slates are, a link moves no balance and no transaction is linked twice", () async {
    int made = 0;
    for (int seed = 0; seed < 40; seed++) {
      await f.db.close();
      await open();
      Random random = Random(seed);
      T pick<T>(List<T> of) => of[random.nextInt(of.length)];
      List<ParsedRow> bank = [];
      for (int i = 0; i < 12; i++) {
        int day = 2 + random.nextInt(20);
        double amount = pick([-10, -20, -35, 40]);
        String name = pick(["Freshmart", "Booknook"]);
        bank.add(MatchingFixture.row(dec(day, random.nextInt(24)), amount, name.toUpperCase(),
            booked: random.nextBool() ? dec(day + random.nextInt(5), 0) : null, note: "$i"));
        if (random.nextInt(4) > 0) {
          await f.cashcaval("t$i", name, amount, dec(max(1, day + pick([0, 0, 0, -1, 1, 2])), random.nextInt(24)));
        }
      }
      await f.notify(bank);
      Set<String> slates = {};
      for (int i = 0; i < 1 + random.nextInt(3); i++) {
        String slate = await setSlate(
          400.0 - random.nextInt(90),
          dec(4 + random.nextInt(18), random.nextInt(24)),
          pick([ExternalBalanceType.reading, ExternalBalanceType.closingBooked, ExternalBalanceType.cashcaval]),
        );
        // An ignored stretch shows the balances without the new links.
        await f.db.externalAccountsDao.ignoreBeforeSlate(slate, true);
        if (random.nextBool()) slates.add(slate);
      }
      await f.run(correcting: slates);
      while ((await f.run()).writes > 0) {}
      List<Object> before = await balances();
      Map<String, EffectiveLink> had = (await load()).linkState.links;
      await (f.db.update(f.db.externalBalances)..where((b) => b.cleanSlate.equals(true)))
          .write(const ExternalBalancesCompanion(note: Value(null)));
      await f.run();
      expect(await balances(), before, reason: "seed $seed");
      Map<String, EffectiveLink> has = (await load()).linkState.links;
      expect({for (String pk in had.keys) has[pk]?.key}, {for (EffectiveLink link in had.values) link.key});
      expect({for (EffectiveLink link in has.values) link.key}, hasLength(has.length), reason: "seed $seed");
      made += has.length - had.length;
    }
    expect(made, greaterThan(20));
  });
}

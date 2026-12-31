import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/matching.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/transactionItems.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';

// The banks of a purchase that several accounts paid: each of them has what left its own account, and none has the price.
// Garden Depot cost 340, of which the card paid 300 and the cash account 40.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late MatchingFixture f;
  late ExternalAccount cash;
  final DateTime now = DateTime(2026, 11, 20, 12);
  final DateTime day = DateTime(2026, 11, 10, 10, 12);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    f = MatchingFixture();
    await f.setUp();
    cash = await f.db.externalAccountsDao.createAccount(
      walletPk: "cash",
      currency: "ron",
      name: "Southbank card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10, 1),
    );
    await f.cashcaval("salary", "Salary", 1000, DateTime(2026, 10, 3));
    await f.cashcaval("pocket", "Pocket money", 200, DateTime(2026, 10, 3), wallet: "cash");
  });
  tearDown(() => f.tearDown());

  Future<void> bankRow(ExternalAccount account, double amount, String shop) async {
    ExternalSource source = await f.db.externalAccountsDao
        .sourceOfKind(account.externalAccountPk, ExternalSourceKind.notification, label: "Notifications");
    await ExternalImporter(f.db).apply(ExternalImportRequest(
      accountPk: account.externalAccountPk,
      sourcePk: source.externalSourcePk,
      rows: [MatchingFixture.row(DateTime(2026, 11, 10), amount, shop)],
    ));
    await runMatchingForAccount(f.db, account.externalAccountPk, now: now);
  }

  // The amounts of the bank rows that are linked by themselves, and what each is linked to.
  Future<Map<double, CashcavalEntryRef>> links() async => {
        for (ExternalMatch m in await f.db.select(f.db.externalMatches).get())
          if (m.kind == ExternalMatchKind.autoLinked)
            (await (f.db.select(f.db.externalTransactions)
                      ..where((x) => x.externalTransactionPk.equals(m.externalTransactionFk)))
                    .getSingle())
                .amount!: m.entryRef!,
      };

  // How far Cashcaval is from `balance`, which the bank of `account` shows.
  Future<BalanceCheck> checkAt(ExternalAccount account, double balance) async {
    await f.db.externalAccountsDao
        .saveReading(accountPk: account.externalAccountPk, amount: balance, referenceDate: DateTime(2026, 11, 19));
    ExternalAccount stored = (await f.db.externalAccountsDao.getAccount(account.externalAccountPk))!;
    return (await loadBalanceCheck(f.db, stored, now: now)).check;
  }

  CompositeItemDraft bought(double amount, [String name = ""]) => CompositeItemDraft(
      name: name, amount: amount, kind: CompositeItemKind.expense, categoryPk: "food");
  CompositeItemDraft paidFrom(String wallet, double amount, {double? leg}) => CompositeItemDraft(
      amount: amount, kind: CompositeItemKind.transfer, transferWalletPk: wallet, legAmount: leg);

  Future<CompositeDraft> purchase({List<CompositeItemDraft>? items}) async {
    CompositeDraft draft = CompositeDraft(
      name: "Garden Depot",
      walletPk: "card",
      date: day,
      total: -300,
      categoryPk: "food",
      items: items ?? [bought(-340), paidFrom("cash", 40)],
    );
    await saveComposite(f.db, draft);
    return draft;
  }

  for (var (String what, List<CompositeItemDraft> Function()? items) in [
    ("without items", null),
    ("with items", () => [bought(-90, "Flowers"), bought(-250), paidFrom("cash", 40)]),
  ]) {
    test("the bank row of each account links to what that account paid, $what", () async {
      CompositeDraft draft = await purchase(items: items?.call());
      await bankRow(f.account, -300, "Garden Depot");
      await bankRow(cash, -40, "Garden Depot");
      expect(await links(), {
        -300: CashcavalEntryRef(compositePk: draft.compositePk),
        -40: CashcavalEntryRef(transactionPk: draft.items.last.legPk),
      });
      expect((await checkAt(f.account, 700)).allMatch, isTrue);
      expect((await checkAt(cash, 160)).allMatch, isTrue);
    });
  }

  test("the balances agree while the review only suggests the links", () async {
    CompositeDraft draft = await purchase();
    f.account = f.account.copyWith(autoLink: false);
    cash = cash.copyWith(autoLink: false);
    for (ExternalAccount account in [f.account, cash]) {
      await f.db.externalAccountsDao.updateAccount(account);
    }
    await bankRow(f.account, -300, "Garden Depot");
    await bankRow(cash, -40, "Garden Depot");
    expect(await links(), isEmpty);
    for (var (ExternalAccount account, double balance, CashcavalEntryRef ref) in [
      (f.account, 700.0, CashcavalEntryRef(compositePk: draft.compositePk)),
      (cash, 160.0, CashcavalEntryRef(transactionPk: draft.items.last.legPk)),
    ]) {
      expect((await checkAt(account, balance)).kind, BalanceCheckKind.ok);
      ReviewQueue queue = await loadReviewQueue(f.db, account, now: now);
      expect([for (SuggestionCard card in queue.suggested) card.entry?.ref], [ref]);
    }
  });

  test("a bank row with the price is another payment", () async {
    await purchase();
    await bankRow(f.account, -340, "Garden Depot");
    expect(await links(), isEmpty);
    // The bank took 40 more from the card than Cashcaval has.
    BalanceCheck check = await checkAt(f.account, 660);
    expect((check.kind, check.difference), (BalanceCheckKind.difference, -40));
  });

  test("another account that pays a part leaves the bank row linked, and raises the price", () async {
    await f.cashcaval("shop", "Garden Depot", -300, day);
    await bankRow(f.account, -300, "Garden Depot");
    expect(await links(), {-300: const CashcavalEntryRef(transactionPk: "shop")});

    TransactionItems items = TransactionItems.split(await f.db.getTransactionFromPk("shop"))..chargeIsFixed = true;
    items.setPayers(["cash"]);
    items.setPayment(items.payments.single, 40);
    expect((items.total, items.paidByMain), (-340, -300));
    Transaction saved = await items.save(f.db);
    await runMatchingForAccount(f.db, f.accountPk, now: now);
    await bankRow(cash, -40, "Garden Depot");
    List<Transaction> legs = await (f.db.select(f.db.transactions)..where((t) => t.amount.equals(-40))).get();
    expect(await links(), {
      -300: CashcavalEntryRef(compositePk: saved.compositeFk),
      -40: CashcavalEntryRef(transactionPk: legs.single.transactionPk),
    });
    expect((await checkAt(f.account, 700)).allMatch, isTrue);
    expect((await checkAt(cash, 160)).allMatch, isTrue);
  });

  test("the bank of an account in another currency has the amount in that currency", () async {
    await f.cashcaval("trip", "Trip money", 120, DateTime(2026, 10, 3), wallet: "euro");
    ExternalAccount euro = await f.db.externalAccountsDao.createAccount(
      walletPk: "euro",
      currency: "eur",
      name: "Westbank euro",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10, 1),
    );
    CompositeDraft draft = await purchase(items: [bought(-440), paidFrom("cash", 40), paidFrom("euro", 100, leg: 20)]);
    await bankRow(f.account, -300, "Garden Depot");
    await bankRow(cash, -40, "Garden Depot");
    await bankRow(euro, -20, "Garden Depot");
    expect(await links(), {
      -300: CashcavalEntryRef(compositePk: draft.compositePk),
      -40: CashcavalEntryRef(transactionPk: draft.items[1].legPk),
      -20: CashcavalEntryRef(transactionPk: draft.items[2].legPk),
    });
    expect((await checkAt(euro, 100)).allMatch, isTrue);
  });

  group("a fee that the bank takes together with", () {
    // The bank of each account: the wallet, what it paid, its fee and the balance before.
    for (var (String what, String wallet, double fee, double row, double balance) in [
      ("the main account's part", "card", -2, -302, 698),
      ("another account's part", "cash", -1.5, -41.5, 158.5),
      ("the part of an account in another currency", "euro", -0.2, -20.2, 99.8),
    ]) {
      test("$what fits that account's net", () async {
        await f.cashcaval("trip", "Trip money", 120, DateTime(2026, 10, 3), wallet: "euro");
        ExternalAccount euro = await f.db.externalAccountsDao.createAccount(
          walletPk: "euro",
          currency: "eur",
          name: "Westbank euro",
          kind: ExternalAccountKind.card,
          matchFrom: DateTime(2026, 10, 1),
        );
        ExternalAccount account = {"card": f.account, "cash": cash, "euro": euro}[wallet]!;
        CompositeDraft draft =
            await purchase(items: [bought(-440), paidFrom("cash", 40), paidFrom("euro", 100, leg: 20)]);
        await f.cashcaval("fee", "Card fee", fee, day, wallet: wallet);
        await (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals("fee"))).write(TransactionsCompanion(
            linkedCompositeFk: Value(draft.compositePk), linkType: const Value(TransactionLinkType.fee)));
        CashcavalEntryRef part = switch (wallet) {
          "card" => CashcavalEntryRef(compositePk: draft.compositePk),
          "cash" => CashcavalEntryRef(transactionPk: draft.items[1].legPk),
          _ => CashcavalEntryRef(transactionPk: draft.items[2].legPk),
        };

        await bankRow(account, row, "Garden Depot");
        ExternalMatch match = await f.db.select(f.db.externalMatches).getSingle();
        expect((match.kind, match.pass, match.entryRef), (ExternalMatchKind.suggested, netPass, part));
        expect((await checkAt(account, balance)).kind, BalanceCheckKind.ok);

        String pk = (await f.db.select(f.db.externalTransactions).get()).single.externalTransactionPk;
        await linkExternal(f.db, pk, part);
        await runMatchingForAccount(f.db, account.externalAccountPk, now: now);
        expect((await checkAt(account, balance)).allMatch, isTrue);
        ReviewQueue queue = await loadReviewQueue(f.db, account, now: now);
        expect(queue.conflicts, isEmpty);
        expect(queue.suggested, isEmpty);

        await unlinkExternal(f.db, pk);
        expect((await checkAt(account, balance)).kind, isNot(BalanceCheckKind.difference));
      });
    }
  });

  test("the bank rows before a clean slate link to what each account paid", () async {
    CompositeDraft draft = await purchase();
    for (var (ExternalAccount account, double balance) in [(f.account, 700.0), (cash, 160.0)]) {
      await f.db.externalAccountsDao.saveSlate(
          accountPk: account.externalAccountPk,
          type: ExternalBalanceType.reading,
          amount: balance,
          referenceDate: DateTime(2026, 11, 14, 9));
    }
    await bankRow(f.account, -300, "Garden Depot");
    await bankRow(cash, -40, "Garden Depot");
    expect(await links(), {
      -300: CashcavalEntryRef(compositePk: draft.compositePk),
      -40: CashcavalEntryRef(transactionPk: draft.items.last.legPk),
    });
    expect((await checkAt(f.account, 700)).allMatch, isTrue);
    expect((await checkAt(cash, 160)).allMatch, isTrue);
  });

  test("an account's part is never combined with another payment, which would take the purchase apart", () async {
    CompositeDraft draft = await purchase();
    String part = draft.items.last.legPk!;
    await f.cashcaval("sms", "SMS alerts", -1.5, day, wallet: "cash");
    await bankRow(cash, -41.5, "Garden Depot");
    expect((await f.db.select(f.db.externalMatches).getSingle()).kind, isNot(ExternalMatchKind.splitSuggested));

    await expectLater(combineIntoComposite(f.db, [part, "sms"]), throwsA(isA<CompositeError>()));
    AllComposites after = await loadAllComposites(f.db);
    expect(after.prices, {draft.compositePk: -340});
    expect((await itemOfLeg(f.db, part))?.compositeFk, draft.compositePk);
  });

  for (var (String wallet, bool moves) in [("card", false), ("savings", true)]) {
    test("a bank row of ${wallet == "card" ? "the main account" : "a third account"} "
        "${moves ? "can take" : "doesn't take"} another account's part", () async {
      CompositeDraft draft = await purchase();
      String part = draft.items.last.legPk!;
      ExternalAccount account = moves
          ? await f.db.externalAccountsDao.createAccount(
              walletPk: "savings",
              currency: "ron",
              name: "Eastbank savings",
              kind: ExternalAccountKind.bankAccount,
              matchFrom: DateTime(2026, 10, 1),
            )
          : f.account;
      await bankRow(account, -40, "Garden Depot");
      ExternalMatch? match = await f.db.select(f.db.externalMatches).getSingleOrNull();
      expect(match?.kind, moves ? ExternalMatchKind.otherAccountSuggested : null);

      String row = (await f.db.select(f.db.externalTransactions).getSingle()).externalTransactionPk;
      await moveAndLink(f.db, row, CashcavalEntryRef(transactionPk: part));
      expect((await f.db.getTransactionFromPk(part)).walletFk, moves ? "savings" : "cash");
      await repairComposites(f.db);
      expect((await f.db.getTransactionFromPk(part)).amount, -40);
      expect((await loadAllComposites(f.db)).prices, {draft.compositePk: -340});
    });
  }
}

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/entryCallbacks.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/manualMerge.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/statementRates.dart' show linkOf;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/slate_fixture.dart';

// The matching engine against the database (docs/features/external-accounts.md §7.4, §5.6, §9):
// what qualifies as a candidate, writes on change, decisions over matches, the queue's conflicts,
// settle-ups, and links that follow a split or a merge. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  MatchingFixture f = MatchingFixture();
  DateTime nov(int day, [int hour = 12]) => DateTime(2026, 11, day, hour);
  DateTime dec(int day, [int hour = 12]) => DateTime(2026, 12, day, hour);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    registerExternalEntryCallbacks(() => f.db);
  });
  setUp(() => f.setUp());
  tearDown(() => f.tearDown());

  test("writes the matches once and nothing on a second run", () async {
    await f.notify([MatchingFixture.row(nov(3), -23.4, "ZIPRIDE *TRIP")]);
    await f.cashcaval("t1", "Zipride", -23.4, nov(3));
    MatchRunResult first = await f.run();
    expect(first.writes, 1);
    ExternalMatch? m = await f.matchOf("ZIPRIDE");
    expect(m!.kind, ExternalMatchKind.autoLinked);
    expect(entryKey(m.entryRef!), "t:t1");
    MatchRunResult second = await f.run();
    expect(second.writes, 0);
  });

  test("a composite is one candidate with its total, and its items never match alone", () async {
    await f.cashcaval("p1", "Pizza", -30, dec(6));
    await f.cashcaval("p2", "Drinks", -60, dec(6));
    CashcavalEntryRef composite = await combineIntoComposite(f.db, ["p1", "p2"], name: "Pizzeria");
    await f.notify([
      MatchingFixture.row(dec(6), -90, "PIZZERIA NAPOLI"),
      MatchingFixture.row(dec(6, 20), -30, "PIZZA CORNER"),
    ]);
    await f.run();
    expect((await f.matchOf("NAPOLI"))!.entryRef, composite);
    expect((await f.matchOf("CORNER"))?.kind ?? ExternalMatchKind.none, ExternalMatchKind.none);
  });

  test("transfer legs are candidates, other balance corrections are not", () async {
    await f.cashcaval("leg-dest", "Settle up", 60, dec(8, 12), wallet: "pending", category: "0");
    await f.cashcaval("leg-src", "Settle up", -60, dec(8, 12), wallet: "card", category: "0",
        paired: "leg-dest");
    await f.cashcaval("fix", "Correction", -15, dec(9), category: "0");
    await f.notify([
      MatchingFixture.row(dec(8), -60, "TUDOR SAVA", kindHint: "transfer"),
      MatchingFixture.row(dec(9), -15, "ADJUSTMENT"),
    ]);
    await f.run();
    expect(entryKey((await f.matchOf("TUDOR"))!.entryRef!), "t:leg-src");
    expect((await f.matchOf("ADJUSTMENT"))?.kind ?? ExternalMatchKind.none, ExternalMatchKind.none);
  });

  test("a paired leg in a mirrored pending reimbursements account matches as a plain transaction",
      () async {
    await f.cashcaval("leg-dest", "Pizza share", 60, dec(8, 12), wallet: "pending", category: "0");
    await f.cashcaval("leg-src", "Pizza share", -60, dec(8, 12), wallet: "card", category: "0",
        paired: "leg-dest");
    ExternalAccount mirror = await f.db.externalAccountsDao.createAccount(
      walletPk: "pending",
      currency: "ron",
      name: "Friends ledger",
      kind: ExternalAccountKind.other,
      matchFrom: DateTime(2026, 10, 1),
    );
    ExternalSource api = await f.db.externalAccountsDao
        .sourceOfKind(mirror.externalAccountPk, ExternalSourceKind.api, label: "Ledger");
    await ExternalImporter(f.db).apply(ExternalImportRequest(
      accountPk: mirror.externalAccountPk,
      sourcePk: api.externalSourcePk,
      rows: [MatchingFixture.row(dec(8), 60, "Pizza share")],
    ));
    await runMatchingForAccount(f.db, mirror.externalAccountPk);
    ExternalMatch m = await (f.db.select(f.db.externalMatches)
          ..where((m) => m.externalAccountFk.equals(mirror.externalAccountPk)))
        .getSingle();
    expect(m.kind, ExternalMatchKind.autoLinked);
    expect(entryKey(m.entryRef!), "t:leg-dest");
  });

  test("a decision wins over the engine, and its entry is taken for other rows", () async {
    await f.notify([
      MatchingFixture.row(nov(4, 8), -9.5, "CAFE LUNA"),
      MatchingFixture.row(nov(4, 9), -9.5, "CAFE LUNA BAR"),
    ]);
    await f.cashcaval("c1", "Cafe Luna", -9.5, nov(4));
    await f.cashcaval("c2", "Coffee", -9.5, nov(4));
    await f.run();
    ExternalTransaction bar = await f.external("LUNA BAR");
    await linkExternal(f.db, bar.externalTransactionPk, const CashcavalEntryRef(transactionPk: "c1"));
    ExternalMatchDecision? d = await f.db.externalAccountsDao.decisionOf(bar.externalTransactionPk);
    expect(d!.kind, ExternalDecisionKind.confirmed);
    List<ExternalTransaction> all = await f.db.select(f.db.externalTransactions).get();
    ExternalTransaction other = all.firstWhere((x) => x.externalTransactionPk != bar.externalTransactionPk);
    ExternalMatch? m = await (f.db.select(f.db.externalMatches)
          ..where((m) => m.externalTransactionFk.equals(other.externalTransactionPk)))
        .getSingleOrNull();
    expect(entryKey(m!.entryRef!), "t:c2");
  });

  test("Not this rejects the candidate, and the engine tries the next one", () async {
    await f.notify([MatchingFixture.row(nov(10), -52.1, "TELCO PLUS")]);
    await f.cashcaval("a", "Telco", -52.1, nov(10));
    await f.cashcaval("b", "Phone", -52.1, nov(11));
    await f.run();
    ExternalTransaction x = await f.external("TELCO");
    expect(entryKey((await f.matchOf("TELCO"))!.entryRef!), "t:a");
    await rejectCandidate(f.db, x.externalTransactionPk, const CashcavalEntryRef(transactionPk: "a"));
    expect(entryKey((await f.matchOf("TELCO"))!.entryRef!), "t:b");
    expect((await f.decisionOf("TELCO"))!.rejectedEntryRefs, ["t:a"]);
  });

  group("conflicts", () {
    test("deleting a linked Cashcaval transaction makes its bank row unmatched", () async {
      await f.notify([MatchingFixture.row(nov(20), -15, "CITY PARKING")]);
      await f.cashcaval("park", "Parking", -15, nov(20));
      await f.run();
      ExternalTransaction x = await f.external("PARKING");
      await linkExternal(f.db, x.externalTransactionPk, const CashcavalEntryRef(transactionPk: "park"));
      Transaction park = (await f.db.tryGetTransactionFromPk("park"))!;
      await f.db.deleteTransaction("park");
      ReviewQueue queue = await loadReviewQueue(f.db, f.account);
      expect(queue.conflicts, isEmpty);
      expect([for (ReviewRow r in queue.unmatched) r.pk], [x.externalTransactionPk]);

      // The engine looks for another transaction, as for any open row.
      await f.cashcaval("other", "Garage", -15, nov(21));
      await f.run();
      queue = await loadReviewQueue(f.db, f.account);
      expect([for (SuggestionCard c in queue.suggested) c.entry?.key], ["t:other"]);

      // The link holds again when the transaction comes back.
      await f.db.createOrUpdateTransaction(park);
      expect((await linkOf(f.db, x.externalTransactionPk))?.key, "t:park");
      queue = await loadReviewQueue(f.db, f.account);
      expect([queue.suggested, queue.unmatched, queue.conflicts], [isEmpty, isEmpty, isEmpty]);
    });

    test("a difference that the user accepted counts for that transaction alone", () async {
      await f.notify([MatchingFixture.row(nov(20), -15, "CITY PARKING")]);
      await f.cashcaval("park", "Parking", -14, nov(20));
      await f.cashcaval("other", "Garage", -12, nov(21));
      ExternalTransaction x = await f.external("PARKING");
      await linkExternal(f.db, x.externalTransactionPk, const CashcavalEntryRef(transactionPk: "park"));
      await acceptDifference(f.db, x.externalTransactionPk);
      expect((await loadReviewQueue(f.db, f.account)).conflicts, isEmpty);
      await f.db.deleteTransaction("park");
      await linkExternal(f.db, x.externalTransactionPk, const CashcavalEntryRef(transactionPk: "other"));
      ReviewQueue queue = await loadReviewQueue(f.db, f.account);
      expect(queue.conflicts.map((c) => c.kind), [ExternalConflict.amountsDiffer]);
    });

    test("each dismissed conflict keeps the bit that is stored for it", () {
      expect({for (ExternalConflict c in ExternalConflict.values) c.name: c.bit}, {
        "amountsDiffer": 0,
        "notConfirmed": 1,
        "sourcesDisagree": 2,
        "groupDoesntAddUp": 4,
        "duplicateInCashcaval": 5,
        "duplicateFromBank": 6,
      });
    });

    test("editing a linked amount raises Amounts differ until the user keeps it", () async {
      // An automatic link whose amounts stop agreeing drops back to a suggestion; a link the user
      // confirmed stays and shows the conflict.
      await f.notify([MatchingFixture.row(dec(12), -61.18, "BOOKNOOK LISBOA")]);
      await f.cashcaval("book", "Booknook", -61.18, dec(12));
      await f.run();
      await linkExternal(f.db, (await f.external("BOOKNOOK")).externalTransactionPk,
          const CashcavalEntryRef(transactionPk: "book"));
      Transaction t = (await f.db.tryGetTransactionFromPk("book"))!;
      await f.db.createOrUpdateTransaction(t.copyWith(amount: -59.64), originalTransaction: t);
      await f.run();
      ReviewQueue queue = await loadReviewQueue(f.db, f.account);
      expect(queue.conflicts.map((c) => c.kind), [ExternalConflict.amountsDiffer]);
      await acceptDifference(f.db, (await f.external("BOOKNOOK")).externalTransactionPk);
      expect((await loadReviewQueue(f.db, f.account)).conflicts, isEmpty);
    });

    test("two Cashcaval entries with one name fit one bank row", () async {
      await f.notify([MatchingFixture.row(dec(9), -84, "FRESHMART 0423")]);
      await f.cashcaval("f1", "FreshMart", -84, dec(9, 10));
      await f.cashcaval("f2", "FreshMart", -84, dec(9, 18));
      await f.run();
      ReviewQueue queue = await loadReviewQueue(f.db, f.account);
      expect(queue.conflicts.single.kind, ExternalConflict.duplicateInCashcaval);
      expect(queue.conflicts.single.duplicates.map((e) => e.key), ["t:f1", "t:f2"]);
    });

    group("identical payments", () {
      ParsedRow coffee(int hour, int minute) =>
          MatchingFixture.row(DateTime(2026, 12, 4, hour, minute), -9.5, "CAFE LUNA")
            ..eventTimeKnown = true;
      Future<void> typed(String pk, int hour, int minute, {String name = "Cafe Luna"}) =>
          f.cashcaval(pk, name, -9.5, DateTime(2026, 12, 4, hour, minute));
      Future<Map<int, String?>> linksByHour() async => {
            for (ExternalTransaction x in await f.db.select(f.db.externalTransactions).get())
              x.eventDate.hour: (await linkOf(f.db, x.externalTransactionPk))?.key,
          };

      test("two on each side pair one to one, and none is a conflict", () async {
        await f.notify([coffee(8, 10), coffee(16, 55)]);
        await typed("late", 16, 57);
        await typed("early", 8, 12);
        await f.run();
        expect(await linksByHour(), {8: "t:early", 16: "t:late"});
        ReviewQueue queue = await loadReviewQueue(f.db, f.account);
        expect(queue.conflicts, isEmpty);
        expect(queue.badgeCount, 0);
        expect(queue.matched, hasLength(2));
      });

      test("matches stored as suggestions show no conflict before the engine runs", () async {
        await f.notify([coffee(8, 10), coffee(16, 55)]);
        await typed("a", 8, 12);
        await typed("b", 16, 57);
        List<ExternalTransaction> rows = await f.db.select(f.db.externalTransactions).get();
        for (int i = 0; i < 2; i++) {
          await f.db.into(f.db.externalMatches).insertOnConflictUpdate(ExternalMatchesCompanion.insert(
                externalTransactionFk: rows[i].externalTransactionPk,
                externalAccountFk: f.accountPk,
                kind: ExternalMatchKind.suggested,
                entryRef: Value(CashcavalEntryRef(transactionPk: ["a", "b"][i])),
                pass: const Value(1),
                cost: const Value(-3),
                reason: const Value("gap=0;sim=1.00;names=equal"),
                dateTimeModified: Value(DateTime(2026, 12, 4)),
              ));
        }
        ReviewQueue queue = await loadReviewQueue(f.db, f.account);
        expect(queue.conflicts, isEmpty);
        expect(queue.suggested, hasLength(2));
      });

      test("they stay suggestions without conflicts when nothing links automatically", () async {
        await f.db.externalAccountsDao.updateAccount(f.account.copyWith(autoLink: false));
        f.account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
        await f.notify([coffee(8, 10), coffee(16, 55)]);
        await typed("a", 8, 12, name: "Coffee");
        await typed("b", 16, 57, name: "Coffee");
        await f.run();
        ReviewQueue queue = await loadReviewQueue(f.db, f.account);
        expect(queue.conflicts, isEmpty);
        expect(queue.suggested.map((c) => c.entry!.key), unorderedEquals(["t:a", "t:b"]));
      });

      test("one entry too many is the only conflict, on the closest bank row", () async {
        await f.notify([coffee(8, 10), coffee(16, 55)]);
        await typed("early", 8, 12);
        await typed("late", 16, 57);
        await typed("twice", 17, 10);
        await f.run();
        ReviewQueue queue = await loadReviewQueue(f.db, f.account);
        ConflictCard card = queue.conflicts.single;
        expect(card.kind, ExternalConflict.duplicateInCashcaval);
        expect(card.row.x.eventDate.hour, 16);
        expect(card.duplicates.map((e) => e.key), ["t:late", "t:twice"]);

        // Keeping both settles it, and the entry doesn't move on to the other bank row.
        await linkExternal(f.db, card.row.pk, card.duplicates.first.ref);
        await dismissConflict(f.db, card.row.pk, card.kind);
        expect((await loadReviewQueue(f.db, f.account)).conflicts, isEmpty);

        // Without the keep, deleting the entry settles it too.
        await f.db.deleteTransaction("twice");
        await f.run();
        expect((await loadReviewQueue(f.db, f.account)).badgeCount, 0);
      });

      test("a bank row too many is unmatched, not a conflict", () async {
        await f.notify([coffee(8, 10), coffee(12, 30), coffee(16, 55)]);
        await typed("early", 8, 12);
        await typed("late", 16, 57);
        await f.run();
        ReviewQueue queue = await loadReviewQueue(f.db, f.account);
        expect(queue.conflicts, isEmpty);
        expect(queue.unmatched.single.x.eventDate.hour, 12);
      });

      test("an entry that only another merchant's row could take is still a duplicate", () async {
        await f.notify([
          coffee(8, 10),
          MatchingFixture.row(DateTime(2026, 12, 4, 9), -9.5, "ZIPRIDE *TRIP"),
        ]);
        await typed("a", 8, 12);
        await typed("b", 8, 20);
        await f.run();
        ReviewQueue queue = await loadReviewQueue(f.db, f.account);
        ConflictCard card = queue.conflicts.single;
        expect(card.row.x.counterparty, "CAFE LUNA");
        expect(card.duplicates.map((e) => e.key), ["t:a", "t:b"]);
      });
    });
  });

  test("the queue sorts rows into Suggested, Unmatched and Matched", () async {
    await f.notify([
      MatchingFixture.row(nov(2), -1500, "ILINCA BRAD", note: "november"),
      MatchingFixture.row(nov(2, 13), -1500, "AUTOFIX SERVICE SRL"),
      MatchingFixture.row(dec(1), -12.5, "MONTHLY CARD FEE"),
    ]);
    await f.cashcaval("rent", "Rent Ilinca", -1500, nov(1));
    await f.cashcaval("car", "Car service", -1500, nov(2));
    await f.run();
    ReviewQueue queue = await loadReviewQueue(f.db, f.account);
    expect(queue.suggested.single.entry!.key, "t:rent");
    expect(queue.unmatched.single.x.counterparty, "MONTHLY CARD FEE");
    expect(queue.matched.single.$2.key, "t:car");
    expect(queue.badgeCount, 2);
  });

  test("a friend's payment becomes a settle-up with the pending reimbursements account", () async {
    await f.notify([
      MatchingFixture.row(dec(8), 60, "TUDOR SAVA", note: "pizza friday", kindHint: "transfer"),
    ]);
    await f.run();
    ReviewQueue queue = await loadReviewQueue(f.db, f.account);
    ReviewRow row = queue.unmatched.single;
    expect(row.fromPerson, isTrue);
    String? leg = await settleUp(f.db, row.pk, pendingWalletPk: "pending");
    Transaction here = (await f.db.tryGetTransactionFromPk(leg!))!;
    expect(here.walletFk, "card");
    expect(here.amount, 60);
    Transaction there = await (f.db.select(f.db.transactions)
          ..where((t) => t.walletFk.equals("pending")))
        .getSingle();
    expect(there.amount, -60);
    expect(there.pairedTransactionFk, here.transactionPk);
    ExternalMatchDecision d = (await f.db.externalAccountsDao.decisionOf(row.pk))!;
    expect(d.kind, ExternalDecisionKind.created);
    expect(entryKey(d.entryRef!), "t:" + leg);
    expect((await loadReviewQueue(f.db, f.account)).badgeCount, 0);
  });

  test("quick add uses the rename rule's category and records the row as created", () async {
    await f.db.externalAccountsDao.saveRule(MerchantRenameRulesCompanion.insert(
      pattern: "MONTHLY CARD FEE*",
      displayName: "Card fee",
      categoryFk: const Value("fees"),
      origin: RenameRuleOrigin.manual,
    ));
    await f.notify([MatchingFixture.row(dec(1), -12.5, "MONTHLY CARD FEE")]);
    ExternalTransaction x = await f.external("CARD FEE");
    String? pk = await quickAddExternal(f.db, x.externalTransactionPk);
    Transaction t = (await f.db.tryGetTransactionFromPk(pk!))!;
    expect(t.name, "Card fee");
    expect(t.categoryFk, "fees");
    expect(t.dateCreated, dec(1, 12));
    expect((await f.db.externalAccountsDao.decisionOf(x.externalTransactionPk))!.kind,
        ExternalDecisionKind.created);
  });

  test("a clean slate leaves out of the queue what is dated before it", () async {
    await f.notify([MatchingFixture.row(nov(3), -5, "KIOSK"), MatchingFixture.row(dec(3), -7, "KIOSK B")]);
    await f.run();
    await startAccountOn(f.db, f.accountPk, dec(1));
    ReviewQueue queue = await loadReviewQueue(f.db, f.account);
    expect(queue.unmatched.map((r) => r.x.counterparty), ["KIOSK B"]);
  });

  test("Undo puts back the decision a link replaced", () async {
    await f.notify([MatchingFixture.row(nov(10), -52.1, "TELCO PLUS")]);
    await f.cashcaval("a", "Phone", -52.1, nov(12));
    await f.run();
    ExternalTransaction x = await f.external("TELCO");
    ExternalMatchDecision? before = await f.db.externalAccountsDao.decisionOf(x.externalTransactionPk);
    await linkExternal(f.db, x.externalTransactionPk, const CashcavalEntryRef(transactionPk: "a"));
    expect((await loadReviewQueue(f.db, f.account)).badgeCount, 0);
    await restoreDecision(f.db, x.externalTransactionPk, before);
    ReviewQueue queue = await loadReviewQueue(f.db, f.account);
    expect(queue.suggested.single.entry!.key, "t:a");
  });

  test("rows merged and split by hand stay that way", () async {
    await f.notify([MatchingFixture.row(nov(5), -12, "CAFE LUNA")]);
    await f.statement([MatchingFixture.row(nov(5), -12.5, "LUNA COFFEE BAR", booked: nov(7))],
        DateTime(2026, 11, 1), DateTime(2026, 11, 30));
    List<ExternalTransaction> two = await f.db.select(f.db.externalTransactions).get();
    expect(two, hasLength(2));
    ExternalTransaction luna = await f.external("CAFE LUNA");
    ExternalTransaction bar = await f.external("COFFEE BAR");
    await mergeExternals(f.db, [bar.externalTransactionPk, luna.externalTransactionPk],
        primaryPk: bar.externalTransactionPk);
    ExternalTransaction merged = (await f.db.select(f.db.externalTransactions).get()).single;
    expect(merged.amount, -12.5);
    List<ExternalSourceRow> rows = await (f.db.select(f.db.externalSourceRows)
          ..where((r) => r.externalTransactionFk.equals(merged.externalTransactionPk)))
        .get();
    expect(rows, hasLength(2));
    ExternalSourceRow notification =
        rows.firstWhere((r) => r.externalSourceFk == f.notifications.externalSourcePk);
    String? split = await splitExternalSources(
        f.db, merged.externalTransactionPk, {notification.externalSourceRowPk});
    expect(split, isNotNull);
    List<ExternalTransaction> after = await f.db.select(f.db.externalTransactions).get();
    expect(after.map((x) => x.amount).toSet(), {-12.0, -12.5});
    expect(after.every((x) => x.mergeLocked), isTrue);
    await repairExternalAccounts(f.db);
    expect(await f.db.select(f.db.externalTransactions).get(), hasLength(2));
  });

  group("links follow splits and merges", () {
    test("splitting a linked transaction moves its decision and rejected refs to the composite",
        () async {
      await f.notify([MatchingFixture.row(dec(6), -90, "PIZZERIA NAPOLI")]);
      await f.cashcaval("pz", "Pizzeria", -90, dec(6));
      await f.cashcaval("other", "Pizza place", -90, dec(7));
      await f.run();
      ExternalTransaction x = await f.external("NAPOLI");
      await rejectCandidate(f.db, x.externalTransactionPk, const CashcavalEntryRef(transactionPk: "other"));
      await linkExternal(f.db, x.externalTransactionPk, const CashcavalEntryRef(transactionPk: "pz"));
      Transaction t = (await f.db.tryGetTransactionFromPk("pz"))!;
      CompositeDraft draft = draftFromTransaction(t)
        ..items = [
          CompositeItemDraft(name: "Pizza", amount: -30, kind: CompositeItemKind.expense, categoryPk: "food"),
          CompositeItemDraft(name: "Share", amount: -60, kind: CompositeItemKind.expense, categoryPk: "food"),
        ];
      String? compositePk = await saveComposite(f.db, draft);
      ExternalMatchDecision d = (await f.db.externalAccountsDao.decisionOf(x.externalTransactionPk))!;
      expect(entryKey(d.entryRef!), "c:" + compositePk!);
      expect(d.rejectedEntryRefs, ["t:other"]);

      String? survivor = await mergeComposite(f.db, compositePk, "food");
      d = (await f.db.externalAccountsDao.decisionOf(x.externalTransactionPk))!;
      expect(entryKey(d.entryRef!), "t:" + survivor!);
    });

    test("deleting a linked composite makes its bank row unmatched", () async {
      await f.cashcaval("p1", "Pizza", -30, dec(6));
      await f.cashcaval("p2", "Share", -60, dec(6));
      CashcavalEntryRef ref = await combineIntoComposite(f.db, ["p1", "p2"], name: "Pizzeria");
      await f.notify([MatchingFixture.row(dec(6), -90, "PIZZERIA NAPOLI")]);
      ExternalTransaction x = await f.external("NAPOLI");
      await linkExternal(f.db, x.externalTransactionPk, ref);
      await deleteComposite(f.db, ref.compositePk!);
      ReviewQueue queue = await loadReviewQueue(f.db, f.account);
      expect(queue.conflicts, isEmpty);
      expect([for (ReviewRow r in queue.unmatched) r.pk], [x.externalTransactionPk]);
    });

    test("Combine stores the ref that combineIntoComposite returns", () async {
      await f.notify([MatchingFixture.row(dec(6), -90, "PIZZERIA NAPOLI")]);
      await f.cashcaval("p1", "Pizza", -30, dec(6));
      await f.cashcaval("p2", "Share", -60, dec(6));
      await f.run();
      ExternalMatch m = (await f.matchOf("NAPOLI"))!;
      expect(m.kind, ExternalMatchKind.splitSuggested);
      CashcavalEntryRef ref = await combineAndLink(
          f.db, m.externalTransactionFk, m.entryRefs!.map((k) => entryRefOfKey(k).transactionPk!).toList());
      ExternalMatchDecision d = (await f.db.externalAccountsDao.decisionOf(m.externalTransactionFk))!;
      expect(d.entryRef, ref);
      expect(ref.compositePk, isNotNull);
    });
  });
}

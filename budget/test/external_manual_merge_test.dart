import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/cancelledPairs.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/manualMerge.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/statementRates.dart' show linkOf;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';

// Merging external transactions by hand (EA-71, docs/features/external-accounts.md §7.2.5), in the database: what the
// merged transaction holds, what a later import does to it, which decision stays, what is refused, and both ways
// back. Data is invented. external_manual_merge_sync_test.dart covers several devices.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late MatchingFixture f;
  late Map<ExternalSourceKind, ExternalSource> sources;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    f = MatchingFixture();
    await f.setUp(matchFrom: DateTime(2026, 11, 1));
    sources = {
      for (ExternalSourceKind kind in ExternalSourceKind.values)
        kind: await f.db.externalAccountsDao.sourceOfKind(f.accountPk, kind, label: kind.name),
    };
  });
  tearDown(() => f.tearDown());

  DateTime dec(int day, [int hour = 0]) => DateTime(2026, 12, day, hour);
  ParsedRow row(
    int day,
    double? amount,
    String merchant, {
    String? id,
    String? note,
    bool pending = false,
    double? originalAmount,
    String? originalCurrency,
  }) =>
      ParsedRow(
        eventDate: dec(day),
        bookingDate: pending ? null : dec(day),
        amount: amount,
        originalAmount: originalAmount,
        originalCurrency: originalCurrency,
        counterparty: merchant,
        note: note,
        status: pending ? ExternalRowStatus.pending : ExternalRowStatus.booked,
        lineText: "$merchant $day $amount",
        sourceId: id ?? "$merchant:$day:$amount",
      );

  Future<void> import(ExternalSourceKind kind, List<ParsedRow> rows,
      {Set<int> readDays = const {}, int? from, int? to}) async {
    await ExternalImporter(f.db).apply(ExternalImportRequest(
      accountPk: f.accountPk,
      sourcePk: sources[kind]!.externalSourcePk,
      rows: rows,
      periodStart: from == null ? null : dec(from),
      periodEnd: to == null ? null : dec(to),
      complete: kind == ExternalSourceKind.statement,
      readDays: {for (int day in readDays) dec(day)},
    ));
    await f.run();
  }

  Future<void> bank(List<ParsedRow> rows, {int from = 1}) =>
      import(ExternalSourceKind.psd2, rows, from: from);
  Future<void> scan(List<ParsedRow> rows, {Set<int> readDays = const {}}) =>
      import(ExternalSourceKind.scan, rows, readDays: readDays);
  Future<void> statement(List<ParsedRow> rows) =>
      import(ExternalSourceKind.statement, rows, from: 1, to: 19);

  Future<List<ExternalTransaction>> all() => (f.db.select(f.db.externalTransactions)
        ..orderBy([(x) => OrderingTerm.asc(x.eventDate), (x) => OrderingTerm.asc(x.displayName)]))
      .get();
  Future<String> pkOf(String name) async => (await f.external(name)).externalTransactionPk;
  Future<List<ExternalSourceRow>> rowsOf(String pk) => (f.db.select(f.db.externalSourceRows)
        ..where((r) => r.externalTransactionFk.equals(pk)))
      .get();
  Set<ExternalSourceKind> kindsOf(ExternalTransaction x) => {
        for (ExternalSourceKind kind in ExternalSourceKind.values)
          if (x.sourceKinds & 1 << kind.index != 0) kind,
      };

  // Merges the external transactions with these names. The first name gives the title, and `link` the link.
  Future<ManualMerge?> merge(List<String> names, {String? link}) async => mergeExternals(
        f.db,
        [for (String name in names) await pkOf(name)],
        primaryPk: await pkOf(names.first),
        linkPk: link == null ? null : await pkOf(link),
      );

  // What Cashcaval stores about the external transactions, without the times of the changes.
  Future<Map<String, Object?>> stored() async => {
        for (ExternalTransaction x in await all())
          x.externalTransactionPk: [
            x.displayName,
            x.amount,
            x.eventDate,
            x.sourceKinds,
            x.mergeLocked,
            {for (ExternalSourceRow r in await rowsOf(x.externalTransactionPk)) r.externalSourceRowPk},
            (await linkOf(f.db, x.externalTransactionPk))?.key,
          ],
      };

  // One payment that the bank connection lists under a person, and the bank's app as a refund.
  ParsedRow byBank({String? note}) => row(3, -500, "ANA MARIN", note: note);
  ParsedRow byApp() => row(3, -500, "Credit Refund");
  Future<void> twoNames() async {
    await bank([byBank()]);
    await scan([byApp()]);
    expect(await all(), hasLength(2));
  }

  group("one payment", () {
    test("two sources with different names become one transaction with the title that the user picked",
        () async {
      for (String title in ["ANA MARIN", "Credit Refund"]) {
        await f.db.delete(f.db.externalSourceRows).go();
        await f.db.delete(f.db.externalMatchDecisions).go();
        await f.db.delete(f.db.externalMatches).go();
        await f.db.delete(f.db.externalTransactions).go();
        await twoNames();
        expect(await merge([title, title == "ANA MARIN" ? "Credit Refund" : "ANA"]), isNotNull);
        ExternalTransaction x = (await all()).single;
        expect(x.counterparty, title);
        expect(x.displayName?.toUpperCase(), title.toUpperCase());
        expect((x.amount, x.status, x.mergeLocked), (-500, ExternalRowStatus.booked, false));
        expect(kindsOf(x), {ExternalSourceKind.psd2, ExternalSourceKind.scan});
        expect(await rowsOf(x.externalTransactionPk), hasLength(2));
        expect(await f.db.select(f.db.externalMatchDecisions).get(), hasLength(1));
        // The merge says nothing about Cashcaval, so the row still waits in the queue, once.
        expect((await loadReviewQueue(f.db, f.account, now: dec(4))).unmatched, hasLength(1));
      }
    });

    test("the sheet starts with the title that the automatic merge would show", () async {
      await twoNames();
      List<String> pks = [await pkOf("ANA"), await pkOf("Credit Refund")];
      expect((await planManualMerge(f.db, pks))!.primaryPk, await pkOf("Credit Refund"));
      // A rename rule wins over the order of the sources.
      await f.db.externalAccountsDao.saveRule(MerchantRenameRulesCompanion.insert(
        pattern: "ANA MARIN",
        displayName: "Rent",
        origin: RenameRuleOrigin.manual,
      ));
      await bank([byBank(note: "December")]);
      expect((await planManualMerge(f.db, pks))!.primaryPk, await pkOf("Rent"));
    });

    test("the title and the note stay when each source reports the payment again", () async {
      await bank([row(3, -500, "ANA MARIN", note: "Rent December")]);
      await scan([row(3, -500, "Credit Refund", note: "Card")]);
      await merge(["ANA", "Credit Refund"]);
      Future<void> expectOne(String when, int sources) async {
        ExternalTransaction x = (await all()).single;
        expect(x.counterparty, "ANA MARIN", reason: when);
        expect(x.note, "Rent December", reason: when);
        expect(kindsOf(x), hasLength(sources), reason: when);
      }

      await expectOne("after the merge", 2);
      await scan([row(3, -500, "Credit Refund", note: "Card")], readDays: {2, 3, 4});
      await expectOne("after a scan", 2);
      await bank([row(3, -500, "ANA MARIN", note: "Rent December")]);
      await expectOne("after a bank update", 2);
      await repairExternalAccounts(f.db);
      await expectOne("after the repairs of a sync", 2);
    });

    for (String title in ["ANA", "Credit Refund"]) {
      test("a statement joins under either name when $title gives the title", () async {
        await twoNames();
        await merge([title, title == "ANA" ? "Credit Refund" : "ANA"]);
        await statement([row(3, -500, "MARIN ANA TRANSFER"), row(5, -20, "BOOK CORNER")]);
        List<ExternalTransaction> two = await all();
        expect(two, hasLength(2));
        expect(kindsOf(two.first),
            {ExternalSourceKind.psd2, ExternalSourceKind.scan, ExternalSourceKind.statement});
        expect(two.first.displayName, contains(title == "ANA" ? "Ana" : "Credit Refund"));
      });
    }

    test("the booked row takes the place of a pending one, although the title is the app's", () async {
      await bank([row(3, -500, "ANA MARIN", id: "pending-1", pending: true)]);
      await scan([row(3, -500, "Credit Refund", pending: true)]);
      await merge(["Credit Refund", "ANA"]);
      await bank([row(3, -500, "ANA MARIN", id: "booked-7")]);
      ExternalTransaction x = (await all()).single;
      expect((x.status, x.counterparty), (ExternalRowStatus.booked, "Credit Refund"));
      expect(await rowsOf(x.externalTransactionPk), hasLength(2));
    });

    test("the title of a pending row stays when the booked one has another text", () async {
      await bank([row(3, -500, "ANA MARIN", id: "pending-1", pending: true)]);
      await scan([row(3, -500, "Credit Refund", pending: true)]);
      await merge(["ANA", "Credit Refund"]);
      await bank([row(3, -500, "ANA MARIN SRL 0042", id: "booked-7")]);
      expect((await all()).single.counterparty, "ANA MARIN");
    });

    test("another payment of the same amount stays one of its own", () async {
      await twoNames();
      await merge(["ANA", "Credit Refund"]);
      await statement([row(3, -500, "ANA MARIN"), row(3, -500, "GADGETHUB"), row(5, -500, "Credit Refund")]);
      expect(await all(), hasLength(3));
    });

    test("a rename rule follows the picked name, and the other name's rule doesn't count", () async {
      await twoNames();
      for ((String, String) rule in [("ANA MARIN", "Rent"), ("CREDIT*", "Card Fees")]) {
        await f.db.externalAccountsDao.saveRule(MerchantRenameRulesCompanion.insert(
          pattern: rule.$1,
          displayName: rule.$2,
          origin: RenameRuleOrigin.manual,
        ));
      }
      await scan([row(3, -500, "Credit Refund", note: "again")]);
      await bank([row(3, -500, "ANA MARIN", note: "again")]);
      await merge(["Rent", "Card Fees"]);
      ExternalTransaction x = (await all()).single;
      expect((x.displayName, x.counterparty), ("Rent", "ANA MARIN"));
    });

    test("a name that the user typed stays as they typed it", () async {
      await bank([byBank()]);
      await ExternalImporter(f.db).insertTyped(f.accountPk, row(6, -500, "lunch with ANA & co"));
      expect(await all(), hasLength(2));
      await merge(["lunch", "ANA MARIN"]);
      expect((await all()).single.displayName, "lunch with ANA & co");
      await bank([row(3, -500, "ANA MARIN", note: "again")]);
      expect((await all()).single.displayName, "lunch with ANA & co");
    });

    test("three at once, and a merge of a merged one, keep the title of the last choice", () async {
      await bank([byBank()]);
      await scan([byApp()]);
      await f.notify([row(4, -500, "NORTHBANK ALERT")]);
      expect(await all(), hasLength(3));
      await merge(["NORTHBANK", "ANA", "Credit Refund"]);
      expect((await all()).single.counterparty, "NORTHBANK ALERT");
      await statement([row(9, -500, "OVERDRAFT")]);
      await merge(["OVERDRAFT", "NORTHBANK"]);
      ExternalTransaction x = (await all()).single;
      expect(x.counterparty, "OVERDRAFT");
      expect(await rowsOf(x.externalTransactionPk), hasLength(4));
      ExternalMatchDecision d = (await f.db.externalAccountsDao.decisionOf(x.externalTransactionPk))!;
      expect(d.rejectedEntryRefs, ["title:OVERDRAFT"]);
    });

    test("the automatic merge of a merged one takes the title along", () async {
      await twoNames();
      await merge(["ANA", "Credit Refund"]);
      ExternalTransaction merged = (await all()).single;
      // An older external transaction of the same payment, which the user turned an entry down for.
      await f.notify([row(3, -500, "NIGHT OWL")]);
      ExternalTransaction other = await f.external("NIGHT OWL");
      await (f.db.update(f.db.externalTransactions)
            ..where((x) => x.externalTransactionPk.equals(other.externalTransactionPk)))
          .write(ExternalTransactionsCompanion(dateCreated: Value(DateTime(2026, 12, 1))));
      await (f.db.update(f.db.externalSourceRows)
            ..where((r) => r.externalTransactionFk.equals(other.externalTransactionPk)))
          .write(const ExternalSourceRowsCompanion(
              counterparty: Value("ANA MARIN"), merchantKey: Value("ana marin")));
      await f.cashcaval("wrong", "Wrong", -500, dec(3));
      await rejectCandidate(f.db, other.externalTransactionPk, const CashcavalEntryRef(transactionPk: "wrong"));
      await repairExternalAccounts(f.db);
      ExternalTransaction x = (await all()).single;
      expect(x.externalTransactionPk, isNot(merged.externalTransactionPk));
      expect(x.counterparty, "ANA MARIN");
      ExternalMatchDecision d = (await f.db.externalAccountsDao.decisionOf(x.externalTransactionPk))!;
      expect(d.rejectedEntryRefs, ["t:wrong", "title:ANA MARIN"]);
    });
  });

  group("two rows of one source", () {
    test("two scans of one payment count once, also after the next scan", () async {
      await scan([row(3, -80, "Green Market", pending: true)]);
      await scan([row(5, -80, "GREENMARKET 0423")]);
      expect(await all(), hasLength(2));
      ManualMergePlan plan =
          (await planManualMerge(f.db, [for (ExternalTransaction x in await all()) x.externalTransactionPk]))!;
      expect([for (RepeatedSource s in plan.repeated) (s.kind, s.rows)], [(ExternalSourceKind.scan, 2)]);
      await merge(["GREENMARKET", "Green Market"]);
      expect((await all()).single.amount, -80);

      // The app still lists both, so both rows stay in the one transaction.
      await scan([row(3, -80, "Green Market", pending: true), row(5, -80, "GREENMARKET 0423")],
          readDays: {2, 3, 4, 5, 6});
      expect(await rowsOf((await all()).single.externalTransactionPk), hasLength(2));
      // The app lists one of them.
      await scan([row(5, -80, "GREENMARKET 0423")], readDays: {2, 3, 4, 5, 6});
      expect(await rowsOf((await all()).single.externalTransactionPk), hasLength(1));
      expect((await all()).single.displayName?.toUpperCase(), contains("GREENMARKET"));
    });
  });

  group("other amounts", () {
    test("the amount of the bank counts, and the queue doesn't ask about it again", () async {
      await f.notify([row(3, -200, "FUEL HOLD", pending: true)]);
      await bank([row(4, -143.5, "ROADSIDE FUEL")]);
      ManualMergePlan plan = (await planManualMerge(
          f.db, [await pkOf("FUEL HOLD"), await pkOf("ROADSIDE")]))!;
      expect((plan.refusal, plan.merged.sourcesDisagree, plan.merged.amount), (null, true, -143.5));
      await merge(["ROADSIDE", "FUEL HOLD"]);
      ExternalTransaction x = (await all()).single;
      expect((x.amount, x.sourcesDisagree), (-143.5, true));
      expect((await loadReviewQueue(f.db, f.account, now: dec(5))).conflicts, isEmpty);
    });

    test("money out and money in, and two foreign currencies, don't merge", () async {
      await bank([row(3, -500, "ANA MARIN"), row(3, 500, "BOGDAN MARIN")]);
      await f.notify([
        row(8, null, "CAFE AMSTEL", originalAmount: -12, originalCurrency: "eur"),
        row(8, null, "CAFE HUDSON", originalAmount: -12, originalCurrency: "usd"),
      ]);
      Map<String, Object?> before = await stored();
      for ((String, String, MergeRefusal) c in [
        ("ANA", "BOGDAN", MergeRefusal.direction),
        ("AMSTEL", "HUDSON", MergeRefusal.currency),
      ]) {
        expect((await planManualMerge(f.db, [await pkOf(c.$1), await pkOf(c.$2)]))!.refusal, c.$3);
        expect(await merge([c.$1, c.$2]), isNull);
      }
      expect(await stored(), before);
    });

    test("one that is gone, one alone, and rows of two accounts have no plan", () async {
      await twoNames();
      String ana = await pkOf("ANA");
      expect(await planManualMerge(f.db, [ana, ana]), isNull);
      expect(await planManualMerge(f.db, [ana, "gone"]), isNull);
      ExternalAccount cash = await f.db.externalAccountsDao.createAccount(
          walletPk: "cash", currency: "ron", name: "Cash card", kind: ExternalAccountKind.card,
          matchFrom: DateTime(2026, 11, 1));
      String other = await ExternalImporter(f.db).insertTyped(cash.externalAccountPk, row(3, -500, "ANA MARIN"));
      expect(await planManualMerge(f.db, [ana, other]), isNull);
      expect(await mergeExternals(f.db, [ana, other], primaryPk: ana), isNull);
    });
  });

  group("decisions", () {
    Future<ExternalMatchDecision> decision() async =>
        (await f.db.externalAccountsDao.decisionOf((await all()).single.externalTransactionPk))!;

    for (String linked in ["ANA", "Credit Refund"]) {
      test("the link of $linked wins over ignored, whichever came first", () async {
        await twoNames();
        await f.cashcaval("rent", "Rent", -500, dec(3));
        String other = linked == "ANA" ? "Credit Refund" : "ANA";
        await linkExternal(f.db, await pkOf(linked), const CashcavalEntryRef(transactionPk: "rent"));
        await ignoreExternal(f.db, await pkOf(other), note: "twice");
        await merge([other, linked]);
        expect((await linkOf(f.db, await pkOf(other)))?.key, "t:rent");
        ExternalMatchDecision d = await decision();
        expect((d.kind, d.note), (ExternalDecisionKind.confirmed, null));
      });

      test("ignored stays when $linked is ignored and the other one is open", () async {
        await twoNames();
        await ignoreExternal(f.db, await pkOf(linked), note: "not mine");
        await merge(["ANA", "Credit Refund"]);
        ExternalMatchDecision d = await decision();
        expect((d.kind, d.note), (ExternalDecisionKind.ignored, "not mine"));
      });

      test("the user picks the link of $linked when both have one", () async {
        await twoNames();
        await f.cashcaval("rent", "Rent", -500, dec(3));
        await f.cashcaval("card", "Card", -500, dec(3));
        await linkExternal(f.db, await pkOf("ANA"), const CashcavalEntryRef(transactionPk: "rent"));
        await linkExternal(f.db, await pkOf("Credit Refund"), const CashcavalEntryRef(transactionPk: "card"));
        ManualMergePlan plan =
            (await planManualMerge(f.db, [await pkOf("ANA"), await pkOf("Credit Refund")]))!;
        expect({for (MergeLink l in plan.links) l.key}, {"t:rent", "t:card"});
        await merge(["ANA", "Credit Refund"], link: linked);
        expect((await linkOf(f.db, await pkOf("ANA")))?.key, linked == "ANA" ? "t:rent" : "t:card");
        // The other transaction stays in Cashcaval, free for another bank row.
        expect(await f.db.select(f.db.transactions).get(), hasLength(2));
        expect((await loadReviewQueue(f.db, f.account, now: dec(4))).conflicts, isEmpty);
      });
    }

    test("an automatic link stays under a title that the matching wouldn't link", () async {
      await bank([byBank()]);
      await f.cashcaval("rent", "Ana Marin", -500, dec(3));
      await f.run();
      expect((await linkOf(f.db, await pkOf("ANA")))?.origin, LinkOrigin.automatic);
      await scan([byApp()]);
      await merge(["Credit Refund", "ANA"]);
      expect((await linkOf(f.db, await pkOf("Credit Refund")))?.key, "t:rent");
      expect(await f.db.select(f.db.externalMatches).get(), hasLength(lessThan(2)));
      await scan([byApp()], readDays: {2, 3, 4});
      expect((await linkOf(f.db, await pkOf("Credit Refund")))?.key, "t:rent");
    });

    test("two rows of one entry become one, and the group's conflict goes", () async {
      await twoNames();
      await f.cashcaval("rent", "Rent", -500, dec(3));
      await linkGroup(f.db, [await pkOf("ANA"), await pkOf("Credit Refund")],
          const CashcavalEntryRef(transactionPk: "rent"));
      ReviewQueue queue = await loadReviewQueue(f.db, f.account, now: dec(4));
      expect(queue.conflicts.map((c) => c.kind), contains(ExternalConflict.groupDoesntAddUp));
      await merge(["ANA", "Credit Refund"]);
      expect((await linkOf(f.db, await pkOf("ANA")))?.key, "t:rent");
      expect((await loadReviewQueue(f.db, f.account, now: dec(4))).conflicts, isEmpty);
    });

    test("what the user turned down for either one stays turned down", () async {
      await twoNames();
      await f.cashcaval("a", "Dinner", -500, dec(2));
      await f.cashcaval("b", "Books", -500, dec(4));
      await rejectCandidate(f.db, await pkOf("ANA"), const CashcavalEntryRef(transactionPk: "a"));
      await rejectCandidate(f.db, await pkOf("Credit Refund"), const CashcavalEntryRef(transactionPk: "b"));
      await merge(["ANA", "Credit Refund"]);
      expect((await decision()).rejectedEntryRefs, unorderedEquals(["t:a", "t:b", "title:ANA MARIN"]));
      expect((await loadReviewQueue(f.db, f.account, now: dec(4))).suggested, isEmpty);
    });

    for (String half in ["ANA", "Credit Refund"]) {
      test("a cancelled payment stays cancelled when $half is the half of the pair", () async {
        await bank([byBank()]);
        await scan([byApp(), row(4, 500, "Credit Return")]);
        expect(await linkPair(f.db, await pkOf(half), await pkOf("Return")), isNotNull);
        await merge(["ANA", half == "ANA" ? "Credit Refund" : half]);
        ExternalTransaction x = await f.external("ANA");
        expect((await counterpartOf(f.db, x.externalTransactionPk))?.amount, 500);
        expect((await counterpartOf(f.db, await pkOf("Return")))?.externalTransactionPk, x.externalTransactionPk);
      });
    }

    test("a pair and a transaction are two links to pick from", () async {
      await bank([byBank()]);
      await scan([byApp(), row(4, 500, "Credit Return")]);
      await linkPair(f.db, await pkOf("Credit Refund"), await pkOf("Return"));
      await f.cashcaval("rent", "Rent", -500, dec(3));
      await linkExternal(f.db, await pkOf("ANA"), const CashcavalEntryRef(transactionPk: "rent"));
      await merge(["ANA", "Credit Refund"], link: "ANA");
      expect((await linkOf(f.db, await pkOf("ANA")))?.key, "t:rent");
      // The money that came back is open again.
      expect(await counterpartOf(f.db, await pkOf("Return")), isNull);
      ReviewQueue queue = await loadReviewQueue(f.db, f.account, now: dec(5));
      expect([
        for (ReviewRow r in queue.unmatched) r.amount,
        for (SuggestionCard c in queue.suggested) ...c.rows.map((r) => r.amount),
      ], [500]);
    });
  });

  group("the way back", () {
    test("Undo puts back both rows, their links and their decisions", () async {
      await twoNames();
      await f.cashcaval("rent", "Rent", -500, dec(3));
      await f.cashcaval("card", "Card", -500, dec(3));
      await linkExternal(f.db, await pkOf("ANA"), const CashcavalEntryRef(transactionPk: "rent"));
      await linkExternal(f.db, await pkOf("Credit Refund"), const CashcavalEntryRef(transactionPk: "card"));
      Map<String, Object?> before = await stored();
      ManualMerge done = (await merge(["ANA", "Credit Refund"], link: "ANA"))!;
      expect(await all(), hasLength(1));
      await undoManualMerge(f.db, done);
      expect(await stored(), before);
      expect(
          (await f.db.select(f.db.deleteLogs).get()).where((l) => l.type == DeleteLogType.ExternalTransaction),
          isEmpty);
      await repairExternalAccounts(f.db);
      expect(await stored(), before);
    });

    // After the first Undo, the transaction that stayed has a decision that says nothing. The next Undo has to empty it
    // again.
    test("Undo takes the picked title and note back each time", () async {
      await bank([byBank(note: "Rent")]);
      await scan([byApp()]);
      Map<String, Object?> before = await stored();
      for (int round = 0; round < 2; round++) {
        for (List<String> names in [["ANA", "Credit Refund"], ["Credit Refund", "ANA"]]) {
          await undoManualMerge(f.db, (await merge(names))!);
          expect(await stored(), before, reason: "round $round, ${names.first}");
          expect((await f.external("Credit Refund")).note, isNull);
        }
      }
    });

    test("Undo opens a row again that had no decision, and pairs a cancelled payment again", () async {
      await bank([byBank()]);
      await scan([byApp(), row(4, 500, "Credit Return")]);
      await linkPair(f.db, await pkOf("Credit Refund"), await pkOf("Return"));
      Map<String, Object?> before = await stored();
      ManualMerge done = (await merge(["ANA", "Credit Refund"]))!;
      await undoManualMerge(f.db, done);
      expect(await stored(), before);
      expect((await counterpartOf(f.db, await pkOf("Return")))?.externalTransactionPk,
          await pkOf("Credit Refund"));
      expect(await counterpartOf(f.db, await pkOf("ANA")), isNull);
      ReviewQueue queue = await loadReviewQueue(f.db, f.account, now: dec(4));
      expect([for (ReviewRow r in queue.unmatched) r.pk], [await pkOf("ANA")]);
    });

    test("Undo after an import keeps what the import brought", () async {
      await bank([row(3, -500, "ANA MARIN", id: "pending-1", pending: true)]);
      await scan([byApp()]);
      ManualMerge done = (await merge(["ANA", "Credit Refund"]))!;
      await bank([row(3, -500, "ANA MARIN", id: "booked-7")]);
      await undoManualMerge(f.db, done);
      List<ExternalSourceRow> rows = await f.db.select(f.db.externalSourceRows).get();
      expect(rows, hasLength(2));
      Set<String> living = {for (ExternalTransaction x in await all()) x.externalTransactionPk};
      expect(rows.every((r) => living.contains(r.externalTransactionFk)), isTrue);
    });

    test("Split Sources gives each row its own name back, and the link stays with the first", () async {
      await twoNames();
      await f.cashcaval("rent", "Rent", -500, dec(3));
      await linkExternal(f.db, await pkOf("Credit Refund"), const CashcavalEntryRef(transactionPk: "rent"));
      await merge(["ANA", "Credit Refund"]);
      ExternalTransaction merged = (await all()).single;
      ExternalSourceRow ana = (await rowsOf(merged.externalTransactionPk))
          .firstWhere((r) => r.counterparty == "ANA MARIN");
      await splitExternalSources(f.db, merged.externalTransactionPk, {ana.externalSourceRowPk});
      expect({for (ExternalTransaction x in await all()) x.counterparty}, {"ANA MARIN", "Credit Refund"});
      expect((await linkOf(f.db, await pkOf("Credit Refund")))?.key, "t:rent");
      expect(await linkOf(f.db, await pkOf("ANA")), isNull);
      await bank([byBank(note: "again")]);
      await scan([byApp()], readDays: {2, 3, 4});
      expect(await all(), hasLength(2));
    });

    test("Split Sources keeps the picked title with the rows that have it", () async {
      await twoNames();
      await merge(["ANA", "Credit Refund"]);
      ExternalTransaction merged = (await all()).single;
      ExternalSourceRow app = (await rowsOf(merged.externalTransactionPk))
          .firstWhere((r) => r.counterparty == "Credit Refund");
      await splitExternalSources(f.db, merged.externalTransactionPk, {app.externalSourceRowPk});
      expect((await f.db.externalAccountsDao.getTransaction(merged.externalTransactionPk))!.counterparty, "ANA MARIN");
      expect({for (ExternalTransaction x in await all()) x.counterparty}, {"ANA MARIN", "Credit Refund"});
    });
  });
}

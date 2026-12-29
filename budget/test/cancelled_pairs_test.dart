import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/cancelledPairs.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/manualMerge.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/statementRates.dart' show linkOf;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';

// Payments that a refund cancels out (docs/features/cancelled-pairs.md), in the database: linking and
// undoing, what keeps a pair and what ends it, the balance check and the statements. Data is invented.
// cancelled_pairs_sync_test.dart covers several devices.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  DateTime at(int day, [int hour = 0, int minute = 0]) => DateTime(2026, 12, day, hour, minute);
  ParsedRow row(DateTime time, double amount, {String merchant = "ZIPRIDE*TRIP"}) => ParsedRow(
        eventDate: time,
        eventTimeKnown: time.hour != 0,
        amount: amount,
        counterparty: merchant,
        status: ExternalRowStatus.pending,
        sourceId: "$merchant:$time:$amount",
      );
  ParsedRow booked(int day, double amount, {String merchant = "ZIPRIDE*TRIP"}) =>
      MatchingFixture.row(at(day), amount, merchant, booked: at(day + 1));
  final ParsedRow payment = row(at(3, 18, 2), -14.12);
  final ParsedRow refund = row(at(3, 18, 31), 14.12);
  final ParsedRow fare = row(at(3, 18, 31), -14.99);

  group("on one device", () {
    late MatchingFixture f;
    setUp(() async {
      f = MatchingFixture();
      await f.setUp(matchFrom: DateTime(2026, 11, 1));
    });
    tearDown(() => f.tearDown());

    Future<String> pkOf(double amount) async => (await f.db.select(f.db.externalTransactions).get())
        .firstWhere((x) => x.amount == amount)
        .externalTransactionPk;
    Future<ReviewQueue> queue() async => loadReviewQueue(
        f.db, (await f.db.externalAccountsDao.getAccount(f.accountPk))!,
        now: at(20));
    Future<LinkedPair> pairUp() async {
      LinkedPair? pair = await linkPair(f.db, await pkOf(-14.12), await pkOf(14.12));
      expect(pair, isNotNull);
      return pair!;
    }

    // The amounts of the rows in Suggested, Unmatched and Conflicts.
    Future<List<List<double>>> waiting() async {
      ReviewQueue q = await queue();
      return [
        [for (SuggestionCard c in q.suggested) ...c.rows.map((r) => r.amount)],
        [for (ReviewRow r in q.unmatched) r.amount],
        [for (ConflictCard c in q.conflicts) c.row.amount],
      ];
    }

    Future<List<double>> entries() async =>
        [for (Transaction t in await f.db.select(f.db.transactions).get()) t.amount]..sort();
    Future<BalanceCheck> balance() async => (await loadBalanceCheck(
            f.db, (await f.db.externalAccountsDao.getAccount(f.accountPk))!,
            now: at(20)))
        .reconciler
        .check();
    Future<void> read(double amount, DateTime time) => f.db.externalAccountsDao
        .saveReading(accountPk: f.accountPk, amount: amount, referenceDate: time);

    test("Link Both settles both rows, and Unlink puts them back for good", () async {
      await f.notify([payment, refund, fare]);
      await f.run();
      ReviewQueue q = await queue();
      SuggestionCard card = q.suggested.single;
      expect(card.kind, ExternalMatchKind.pairSuggested);
      expect((card.payment.amount, card.refund.amount, card.entry), (-14.12, 14.12, null));
      expect(q.unmatched.single.amount, -14.99);
      // The pair is one question, although it has two rows.
      expect(q.badgeCount, 2);

      await pairUp();
      expect(await waiting(), [[], [-14.99], []]);
      expect((await queue()).state.pairs, hasLength(2));
      expect((await counterpartOf(f.db, await pkOf(-14.12)))?.amount, 14.12);
      expect(await entries(), isEmpty);

      await unlinkPair(f.db, await pkOf(14.12));
      expect(await counterpartOf(f.db, await pkOf(-14.12)), isNull);
      List<List<double>> now = await waiting();
      expect(now[0], isEmpty);
      expect(now[1], unorderedEquals([-14.12, 14.12, -14.99]));
    });

    test("Not a Pair turns the proposal down", () async {
      await f.notify([payment, refund]);
      await f.run();
      await rejectPair(f.db, await pkOf(-14.12), await pkOf(14.12));
      expect((await waiting())[0], isEmpty);
      expect((await waiting())[1], hasLength(2));
    });

    test("a transaction that Cashcaval made from the payment goes, and Undo brings it back", () async {
      await f.notify([payment, fare]);
      String added = (await quickAddExternal(f.db, await pkOf(-14.12), categoryPk: "transport"))!;
      await quickAddExternal(f.db, await pkOf(-14.99), categoryPk: "transport");
      await f.db.into(f.db.tags).insert(TagsCompanion.insert(tagPk: Value("work"), name: "work", order: 0));
      await f.db
          .into(f.db.transactionToTagLinks)
          .insert(TransactionToTagLink(transactionPk: added, tagPk: "work"));
      await f.notify([refund]);
      await f.run();
      SuggestionCard card = (await queue()).suggested.single;
      expect(card.kind, ExternalMatchKind.pairSuggested);
      // Only the refund waits. The card shows the payment and its transaction with it.
      expect(card.rows.map((r) => r.amount), [14.12]);
      expect((card.payment.amount, card.entry?.key, card.removesEntry), (-14.12, "t:" + added, true));

      LinkedPair pair = await pairUp();
      expect(pair.removedTransaction, isTrue);
      expect(await entries(), [-14.99]);
      expect(await waiting(), [[], [], []]);

      await undoLinkedPair(f.db, pair);
      expect(await entries(), [-14.99, -14.12]);
      expect((await linkOf(f.db, await pkOf(-14.12)))?.key, "t:" + added);
      expect((await f.db.select(f.db.transactionToTagLinks).getSingle()).transactionPk, added);
      expect(
          (await f.db.select(f.db.deleteLogs).get()).where((l) => l.entryPk == added), isEmpty);
      expect((await queue()).suggested.single.kind, ExternalMatchKind.pairSuggested);
    });

    test("a transaction that the user typed stays, and is offered for the final fare", () async {
      await f.cashcaval("typed", "ZipRide", -14.12, at(3, 18, 5), category: "transport");
      await f.notify([payment]);
      await f.run();
      expect((await linkOf(f.db, await pkOf(-14.12)))?.origin, LinkOrigin.automatic);
      await f.notify([refund, fare]);
      await f.run();
      SuggestionCard card = (await queue()).suggested.single;
      expect((card.kind, card.removesEntry), (ExternalMatchKind.pairSuggested, false));
      LinkedPair pair = await pairUp();
      expect(pair.removedTransaction, isFalse);
      expect(await entries(), [-14.12]);
      card = (await queue()).suggested.single;
      expect((card.row.amount, card.entry?.key), (-14.99, "t:typed"));

      await undoLinkedPair(f.db, pair);
      expect((await linkOf(f.db, await pkOf(-14.12)))?.key, "t:typed");
    });

    test("a purchase with a refund and a receipt keep their bank row", () async {
      await f.notify([payment]);
      String added = (await quickAddExternal(f.db, await pkOf(-14.12), categoryPk: "transport"))!;
      await f.notify([refund]);
      await f.run();
      await addRefundAndLink(f.db, await pkOf(14.12), added);
      expect(await entries(), [-14.12, 14.12]);
      expect(await waiting(), [[], [], []]);
      expect(await linkPair(f.db, await pkOf(-14.12), await pkOf(14.12)), isNull);
      expect(await entries(), [-14.12, 14.12]);
    });

    test("a statement and its second import with other texts keep the pair", () async {
      await f.notify([payment, refund, fare]);
      await f.run();
      await pairUp();
      for (String merchant in ["ZIPRIDE*TRIP", "ZIPRIDE TRIP AMSTERDAM"]) {
        await f.statement([
          for (double amount in [-14.12, 14.12, -14.99]) booked(3, amount, merchant: merchant),
        ], at(1), at(19));
        await f.run();
        expect(await f.db.select(f.db.externalTransactions).get(), hasLength(3));
        expect((await queue()).state.pairs, hasLength(2), reason: merchant);
        expect(await waiting(), [[], [-14.99], []]);
      }
    });

    test("a merge of two external transactions takes the pair along", () async {
      await f.notify([payment, refund]);
      await f.run();
      await pairUp();
      // The statement prints another name, so its row founds an external transaction of its own.
      await f.statement([booked(3, -14.12, merchant: "MOBILITY SERVICES BV")], at(1), at(4));
      ExternalTransaction own = await f.external("MOBILITY");
      ExternalTransaction paired = await f.external("ZIPRIDE");
      await mergeExternals(f.db, [own.externalTransactionPk, paired.externalTransactionPk],
          primaryPk: own.externalTransactionPk);
      String merged = await pkOf(-14.12);
      expect((await counterpartOf(f.db, merged))?.amount, 14.12);
      expect((await counterpartOf(f.db, await pkOf(14.12)))?.externalTransactionPk, merged);
    });

    test("a pair ends when one half gets another amount, is voided, deleted or linked", () async {
      Future<void> ends(String why, Future<void> Function(String paymentPk) change) async {
        await f.db.delete(f.db.externalSourceRows).go();
        await f.db.delete(f.db.externalTransactions).go();
        await f.db.delete(f.db.externalMatchDecisions).go();
        await f.db.delete(f.db.externalMatches).go();
        await f.notify([payment, refund]);
        await f.run();
        await pairUp();
        String refundPk = await pkOf(14.12);
        await change(await pkOf(-14.12));
        await f.run();
        ReviewQueue q = await queue();
        expect(q.state.pairs, isEmpty, reason: why);
        expect(await counterpartOf(f.db, refundPk), isNull, reason: why);
        expect(await settledRowOf(f.db, refundPk), isNull, reason: why);
        expect([
          for (ReviewRow r in q.unmatched) r.pk,
          for (SuggestionCard c in q.suggested) ...c.rows.map((r) => r.pk),
        ], contains(refundPk), reason: why);
      }

      Future<void> write(String pk, ExternalTransactionsCompanion values) =>
          (f.db.update(f.db.externalTransactions)
                ..where((x) => x.externalTransactionPk.equals(pk)))
              .write(values);
      await ends("amount", (pk) => write(pk, const ExternalTransactionsCompanion(amount: Value(-14.99))));
      await ends("voided",
          (pk) => write(pk, const ExternalTransactionsCompanion(status: Value(ExternalRowStatus.voided))));
      await ends("deleted", (pk) => f.db.externalAccountsDao.deleteTransactions([pk]));
      await ends("linked", (pk) async {
        await f.cashcaval("other", "Dinner", -14.12, at(3, 20));
        await linkExternal(f.db, pk, entryRefOfKey("t:other"));
      });
      await ends("ignored alone", (pk) => ignoreExternal(f.db, pk));
    });

    test("no transaction takes the place of a pair that ended without asking", () async {
      await f.notify([payment, refund]);
      await f.run();
      await pairUp();
      await f.cashcaval("typed", "ZipRide", -14.12, at(3, 19), category: "transport");
      await f.db.externalAccountsDao.deleteTransactions([await pkOf(14.12)]);
      await f.run();
      expect(await linkOf(f.db, await pkOf(-14.12)), isNull);
      expect((await queue()).suggested.single.entry?.key, "t:typed");
    });

    test("a clean slate between the two ends the pair", () async {
      await f.notify([row(at(3, 18, 2), -14.12), row(at(5, 9), 14.12)]);
      await f.run();
      await pairUp();
      await f.db.externalAccountsDao.saveReading(
          accountPk: f.accountPk, amount: 985.88, referenceDate: at(4, 12));
      await (f.db.update(f.db.externalBalances)..where((b) => b.amount.equals(985.88)))
          .write(const ExternalBalancesCompanion(cleanSlate: Value(true)));
      ExternalBalance slate = await (f.db.select(f.db.externalBalances)..where((b) => b.amount.equals(985.88))).getSingle();
      await f.run(correcting: {slate.externalBalancePk});
      ReviewQueue q = await queue();
      expect(q.state.pairs, isEmpty);
      // The clean slate's balance holds the payment, and the refund is still to be added.
      expect(q.unmatched.single.amount, 14.12);
      expect(await counterpartOf(f.db, await pkOf(14.12)), isNull);
      expect(await pairCandidates(f.db, f.account, q.unmatched.single.x), isEmpty);
      BalanceCheck check = await balance();
      expect(check.difference, closeTo(14.12, 1e-9));
      expect(check.explanations.single.single.kind, BalanceCandidateKind.missingInCashcaval);
    });

    test("the pair counts in the bank's balance, and explains no difference", () async {
      await f.cashcaval("start", "Salary", 1000, at(1, 8));
      await read(1000, at(1, 9));
      await f.notify([payment, refund, fare]);
      await quickAddExternal(f.db, await pkOf(-14.99), categoryPk: "transport");
      await pairUp();
      await read(985.01, at(4, 9));
      BalanceCheck check = await balance();
      expect((check.kind, check.transactionsMatch), (BalanceCheckKind.ok, true));

      // A lunch that the user entered by mistake costs as much as the cancelled payment.
      await f.cashcaval("lunch", "Lunch", -14.12, at(3, 13));
      check = await balance();
      expect(check.kind, BalanceCheckKind.difference);
      expect(check.explanations.single.single.entryKey, "t:lunch");
      expect(check.unmatchedExternals, 0);
    });

    test("a balance between the two compares with the payment on Cashcaval's side", () async {
      await f.cashcaval("start", "Salary", 1000, at(1, 8));
      await read(1000, at(1, 9));
      Future<void> statement(List<ParsedRow> rows, int from, int to, double closing) async =>
          ExternalImporter(f.db).apply(ExternalImportRequest(
            accountPk: f.accountPk,
            sourcePk: f.statements.externalSourcePk,
            rows: rows,
            periodStart: at(from),
            periodEnd: at(to),
            complete: true,
            totals: ImportTotals(closingBalance: closing),
          ));
      ParsedRow posted(int day, double amount) =>
          MatchingFixture.row(at(day), amount, "ZIPRIDE*TRIP", booked: at(day));
      await statement([posted(5, -14.12)], 2, 5, 985.88);
      await statement([posted(6, 14.12)], 6, 12, 1000);
      Future<List<StatementCheckpoint>> checkpoints() async => (await loadBalanceCheck(
              f.db, (await f.db.externalAccountsDao.getAccount(f.accountPk))!,
              now: at(20)))
          .reconciler
          .statementCheckpoints();
      expect((await checkpoints()).map((c) => c.agrees), [true, false]);
      await f.run();
      await pairUp();
      List<StatementCheckpoint> after = await checkpoints();
      expect(after.map((c) => c.agrees), [true, true]);
      expect(after.last.point.halfPairs, closeTo(-14.12, 1e-9));
      expect(after.last.point.cashcavalWithAll, closeTo(1000, 1e-9));
    });

    test("the statements ask about a pair only when they list one of the two", () async {
      // They list neither: the bank released the payment.
      await f.notify([payment, refund, fare]);
      await f.statement([booked(3, -14.99)], at(1), at(19));
      await f.run();
      expect(await waiting(), [[-14.12, 14.12], [-14.99], []]);
      await pairUp();
      expect(await waiting(), [[], [-14.99], []]);

      // They list the payment alone: the money didn't come back.
      await f.statement([booked(3, -14.99), booked(3, -14.12)], at(1), at(19));
      await f.run();
      ReviewQueue q = await queue();
      expect(q.conflicts.single.kind, ExternalConflict.notConfirmed);
      expect(q.conflicts.single.row.amount, 14.12);
      // Keep leaves the pair.
      await dismissConflict(f.db, await pkOf(14.12), ExternalConflict.notConfirmed);
      q = await queue();
      expect(q.conflicts, isEmpty);
      expect(q.state.pairs, hasLength(2));
    });

    test("the picker lists the rows of the opposite amount, the nearest first", () async {
      await f.notify([
        row(at(1), -249, merchant: "GADGETHUB"),
        row(at(13), 249, merchant: "PAYFLOW REFUND"),
        row(at(15), 249, merchant: "GADGETHUB"),
        row(at(14), 248, merchant: "GADGETHUB"),
        row(DateTime(2026, 11, 20), 249, merchant: "GADGETHUB"),
      ]);
      await f.run();
      ExternalTransaction bought = (await f.db.select(f.db.externalTransactions).get())
          .firstWhere((x) => x.amount == -249);
      List<PairCandidate> found = await pairCandidates(f.db, f.account, bought);
      expect(found.map((c) => c.transaction.eventDate.day), [13, 15]);
      expect(await linkPair(f.db, bought.externalTransactionPk, found.first.transaction.externalTransactionPk),
          isNotNull);
      // A row in a pair is no candidate for another one.
      expect(await pairCandidates(f.db, f.account, found.last.transaction), isEmpty);
    });
  });
}

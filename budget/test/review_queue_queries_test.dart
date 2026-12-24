import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/external/decisions.dart' show ExternalConflict;
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';

// How many queries a load of the review queue makes (docs/features/external-accounts.md §5.6). The home
// page loads the queue again after every change to the transactions, so the number must not grow with
// the account. Data is invented.

class _SelectCounter extends QueryInterceptor {
  int selects = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
      QueryExecutor executor, String statement, List<Object?> args) {
    selects++;
    return executor.runSelect(statement, args);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  DateTime day(int i) => DateTime(2026, 11, 1 + i, 12);

  // Adds a bank row, its source row, and the match that the engine would store for it.
  Future<void> bankRow(MatchingFixture f, String pk, DateTime date, double amount,
      ExternalMatchKind kind,
      {CashcavalEntryRef? entry,
      List<String>? entries,
      String? reason,
      double? originalAmount}) async {
    await f.db.into(f.db.externalSourceRows).insert(ExternalSourceRowsCompanion.insert(
          externalSourceRowPk: Value("row-" + pk),
          externalSourceFk: f.statements.externalSourcePk,
          externalAccountFk: f.accountPk,
          sourceRef: pk,
          status: ExternalRowStatus.booked,
          eventDate: date,
          kindHint: Value(kind == ExternalMatchKind.refundSuggested ? "refund" : null),
        ));
    await f.db.into(f.db.externalTransactions).insert(ExternalTransactionsCompanion.insert(
          externalTransactionPk: pk,
          externalAccountFk: f.accountPk,
          status: ExternalRowStatus.booked,
          eventDate: date,
          amount: Value(amount),
          originalAmount: Value(originalAmount),
          originalCurrency: Value(originalAmount == null ? null : "eur"),
          sourceKinds: 1 << ExternalSourceKind.statement.index,
          primaryRowFk: "row-" + pk,
          dateCreated: date,
        ));
    await f.db.into(f.db.externalMatches).insert(ExternalMatchesCompanion.insert(
          externalTransactionFk: pk,
          externalAccountFk: f.accountPk,
          kind: kind,
          entryRef: Value(entry),
          entryRefs: Value(entries),
          reason: Value(reason),
          dateTimeModified: Value(DateTime(2026, 11, 28)),
        ));
  }

  // Fills an account with `days` days that each hold every kind of row the queue looks something up
  // for: a link, a suggestion in another currency, a composite, a split, a transfer, a refund and a
  // possible duplicate.
  Future<MatchingFixture> accountOf(int days) async {
    MatchingFixture f = MatchingFixture();
    await f.setUp(matchFrom: day(0));
    addTearDown(f.tearDown);
    for (int i = 0; i < days; i++) {
      DateTime date = day(i);
      CashcavalEntryRef entry(String pk) => CashcavalEntryRef(transactionPk: pk);
      await f.cashcaval("linked$i", "Taxi", -23.4, date);
      await bankRow(f, "linked$i", date, -23.4, ExternalMatchKind.autoLinked,
          entry: entry("linked$i"));
      await f.cashcaval("abroad$i", "Museum", -50, date);
      await bankRow(f, "abroad$i", date, -50, ExternalMatchKind.suggested,
          entry: entry("abroad$i"), originalAmount: -10);
      await f.db.into(f.db.compositeTransactions).insert(CompositeTransactionsCompanion.insert(
          compositePk: Value("receipt$i"), name: "Market", total: const Value(-9)));
      await f.cashcaval("item$i", "Apples", -9, date);
      await (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals("item$i")))
          .write(TransactionsCompanion(compositeFk: Value("receipt$i")));
      await bankRow(f, "receipt$i", date, -9, ExternalMatchKind.suggested,
          entry: CashcavalEntryRef(compositePk: "receipt$i"));
      await f.cashcaval("half$i", "Half", -30, date);
      await f.cashcaval("rest$i", "Rest", -31, date);
      await bankRow(f, "split$i", date, -61, ExternalMatchKind.splitSuggested,
          entries: ["t:half$i", "t:rest$i"]);
      await bankRow(f, "transfer$i", date, -200, ExternalMatchKind.transferSuggested,
          reason: "other=split$i");
      await f.cashcaval("bought$i", "Shoes", -80, date);
      await bankRow(f, "refund$i", date, 80, ExternalMatchKind.refundSuggested,
          entry: entry("bought$i"));
      await f.cashcaval("kiosk$i", "Kiosk", -5, date);
      await f.cashcaval("again$i", "Kiosk", -5, date.add(const Duration(hours: 1)));
      await bankRow(f, "kiosk$i", date, -5, ExternalMatchKind.none);
    }
    return f;
  }

  Future<(T, int)> counting<T>(MatchingFixture f, Future<T> Function() load) async {
    _SelectCounter counter = _SelectCounter();
    T result = await f.db.runWithInterceptor(load, interceptor: counter);
    return (result, counter.selects);
  }

  test('a load makes as many queries for a full account as for a small one', () async {
    MatchingFixture small = await accountOf(1);
    var (ReviewQueue one, int selects) =
        await counting(small, () => loadReviewQueue(small.db, small.account));
    // The kinds are all there, so every lookup runs.
    expect(one.suggested.map((c) => c.kind).toSet(), {
      ExternalMatchKind.suggested,
      ExternalMatchKind.splitSuggested,
      ExternalMatchKind.transferSuggested,
      ExternalMatchKind.refundSuggested,
    });
    expect(one.conflicts.single.kind, ExternalConflict.duplicateInCashcaval);
    expect(one.suggestedCount, 5);

    MatchingFixture full = await accountOf(25);
    var (ReviewQueue many, int manySelects) =
        await counting(full, () => loadReviewQueue(full.db, full.account));
    expect(many.suggestedCount, 5 * 25);
    expect(many.conflictCount, 25);
    expect(manySelects, selects);
    expect(selects, lessThan(20));
  });

  test('so does the combined queue, which also reads the refunds\' kind hints', () async {
    MatchingFixture small = await accountOf(1);
    var (_, int selects) = await counting(small, () => loadReviewQueues(small.db));
    MatchingFixture full = await accountOf(25);
    var (ReviewQueues many, int manySelects) =
        await counting(full, () => loadReviewQueues(full.db));
    expect(many.queues.single.kindHints,
        {for (int i = 0; i < 25; i++) "refund$i": "refund"});
    expect(manySelects, selects);
  });
}

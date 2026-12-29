import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/external/aiReconcile.dart';
import 'package:budget/struct/external/aiSuggestionActions.dart';
import 'package:budget/struct/external/aiSuggestionStore.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/reconcile.dart' show dayOfTime;
import 'package:budget/struct/external/reconcilePairs.dart' show ReconcileBreakdown, ReconcileShare;
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/two_accounts.dart';

// A transfer between two linked accounts that Cashcaval lacks (docs/features/external-accounts.md §5.6): the matching's
// suggestion and the AI's one stand in the queues of both accounts, and once in the queue of every account. Data is
// invented.

// Counts the queries.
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

  DateTime dec(int day) => DateTime(2026, 12, day);

  late MatchingFixture f;
  late SecondAccount savings;

  setUp(() async {
    f = MatchingFixture();
    await f.setUp();
    addTearDown(f.tearDown);
    savings = await SecondAccount.open(f);
  });

  // 500.00 leaves the card on Dec 1 and reaches the savings on Dec 2.
  Future<void> moveMoney() async {
    await f.notify([MatchingFixture.row(dec(1), -500, "TO SAVINGS")]);
    await savings.notify([MatchingFixture.row(dec(2), 500, "FROM CARD")]);
  }

  // The queue of the card, of the savings and of every account, as three screens show them.
  late Map<String, ReviewQueues> shown;
  Future<void> openScreens() async {
    shown = {};
    for ((String, String?) screen in [("card", f.accountPk), ("savings", savings.pk), ("all", null)]) {
      StreamSubscription<ReviewQueues> watch =
          ReviewStore.of(f.db).watch(accountPk: screen.$2).listen((queues) => shown[screen.$1] = queues);
      addTearDown(watch.cancel);
    }
  }

  // Waits until the store has looked at every change so far.
  Future<void> settled() async {
    await pumpEventQueue();
    await ReviewStore.of(f.db).load(accountPk: "none");
    await pumpEventQueue();
  }

  // Returns the transfer cards of a screen, as "own row > other row".
  List<String> transfersOn(String screen) => [
        for (var (_, SuggestionCard card) in shown[screen]!.suggested)
          if (card.kind == ExternalMatchKind.transferSuggested)
            "${card.row.x.counterparty} > ${card.otherExternal!.counterparty}",
      ];
  Map<String, int> counts() => {for (MapEntry<String, ReviewQueues> s in shown.entries) s.key: s.value.badgeCount};
  Map<String, List<String>> transfers() => {for (String screen in shown.keys) screen: transfersOn(screen)};

  const Map<String, List<String>> onEveryScreen = {
    "card": ["TO SAVINGS > FROM CARD"],
    "savings": ["FROM CARD > TO SAVINGS"],
    "all": ["TO SAVINGS > FROM CARD"],
  };
  const Map<String, List<String>> nowhere = {"card": [], "savings": [], "all": []};

  test("a transfer is a card of both accounts, and one card of all of them", () async {
    await moveMoney();
    await runMatchingForAll(f.db);
    await openScreens();
    await settled();
    expect(transfers(), onEveryScreen);
    expect(counts(), {"card": 1, "savings": 1, "all": 1});
    expect(shown["all"]!.countOf(ReviewSegment.suggested), 1);
  });

  test("it is there although one side has a proposal of its own", () async {
    await f.cashcaval("deposit", "Deposit", 500, dec(5), wallet: "savings");
    await moveMoney();
    await runMatchingForAll(f.db);
    await openScreens();
    await settled();
    expect(transfers(), onEveryScreen);
    // The savings also ask whether the row is the deposit.
    expect(shown["savings"]!.suggested.map((c) => c.$2.entry?.key), unorderedEquals(["t:deposit", null]));
    expect(counts(), {"card": 1, "savings": 2, "all": 2});
    expect({for (var (_, SuggestionCard card) in shown["savings"]!.suggested) card.id}, hasLength(2));
  });

  test("a row without a proposal of its own leaves Unmatched for the transfer of the other account", () async {
    await moveMoney();
    await runMatchingForAll(f.db);
    // The run of the savings found nothing yet, as on a device that got the rows of the card from a sync.
    await (f.db.delete(f.db.externalMatches)..where((m) => m.externalAccountFk.equals(savings.pk))).go();
    await openScreens();
    await settled();
    expect(transfers(), onEveryScreen);
    expect(shown["savings"]!.countOf(ReviewSegment.unmatched), 0);
    expect(counts(), {"card": 1, "savings": 1, "all": 1});
  });

  test("it is there although one side has a conflict", () async {
    await moveMoney();
    await (f.db.update(f.db.externalTransactions)..where((x) => x.counterparty.equals("TO SAVINGS")))
        .write(const ExternalTransactionsCompanion(sourcesDisagree: Value(true)));
    await runMatchingForAll(f.db);
    await openScreens();
    await settled();
    expect(transfers(), onEveryScreen);
    expect(counts(), {"card": 2, "savings": 1, "all": 2});
  });

  // Whether one side has a proposal of its own decides which runs find the transfer.
  for (bool typed in [false, true]) {
    for (String side in ["card", "savings"]) {
      String title = typed ? "$side, with a proposal for one side" : side;

      Future<void> open() async {
        if (typed) await f.cashcaval("deposit", "Deposit", 500, dec(5), wallet: "savings");
        await moveMoney();
        await runMatchingForAll(f.db);
        await openScreens();
        await settled();
      }

      test("accepting it goes for every queue: $title", () async {
        await open();
        SuggestionCard card = shown[side]!.suggested.map((c) => c.$2).firstWhere((c) => c.otherExternal != null);
        await createTransferAndLink(f.db, card.row.pk, card.otherExternal!.externalTransactionPk, title: "Moved");
        await settled();
        expect(transfers(), nowhere);
        expect(counts(), {"card": 0, "savings": 0, "all": 0});

        // The money leaves the card on its own day, whichever side the user accepted it on.
        List<Transaction> legs = await (f.db.select(f.db.transactions)..where((t) => t.name.equals("Moved"))).get();
        expect({for (Transaction t in legs) t.walletFk: t.amount}, {"card": -500, "savings": 500});
        expect(dayOfTime(legs.singleWhere((t) => t.walletFk == "card").dateCreated), dec(1));

        // Deleting the transfer asks again, before any other run.
        await (f.db.delete(f.db.transactions)..where((t) => t.name.equals("Moved"))).go();
        await settled();
        expect(transfers(), onEveryScreen);
        await runMatchingForAll(f.db);
        await settled();
        expect(transfers(), onEveryScreen);
      });

      test("ignoring its row goes for every queue, and so does the way back: $title", () async {
        await open();
        ExternalTransaction row =
            side == "card" ? await f.external("TO SAVINGS") : await savings.external("FROM CARD");
        String other = side == "card" ? "savings" : "card";
        await ignoreExternal(f.db, row.externalTransactionPk);
        await settled();
        for (int run = 0; run < 2; run++) {
          expect(transfers(), nowhere);
          expect(shown[side]!.badgeCount, 0);
          // The other row still waits.
          expect(shown[other]!.badgeCount, 1);
          expect(shown["all"]!.badgeCount, 1);
          await runMatchingForAll(f.db);
          await settled();
        }
        await unignoreExternal(f.db, row.externalTransactionPk);
        await runMatchingForAll(f.db);
        await settled();
        expect(transfers(), onEveryScreen);
      });
    }
  }

  test("taking an ignored row back shows it on every screen before the run of the other account", () async {
    await moveMoney();
    await runMatchingForAll(f.db);
    await openScreens();
    String pk = (await savings.external("FROM CARD")).externalTransactionPk;
    await ignoreExternal(f.db, pk);
    await runMatchingForAll(f.db);
    await unignoreExternal(f.db, pk);
    await settled();
    expect(transfers(), onEveryScreen);
    expect(counts(), {"card": 1, "savings": 1, "all": 1});
  });

  test("linking one side to another entry takes it off every queue", () async {
    await f.cashcaval("deposit", "Deposit", 500, dec(5), wallet: "savings");
    await moveMoney();
    await runMatchingForAll(f.db);
    await openScreens();
    await linkExternal(f.db, (await savings.external("FROM CARD")).externalTransactionPk,
        const CashcavalEntryRef(transactionPk: "deposit"));
    await settled();
    expect(transfers(), nowhere);
    expect(counts(), {"card": 1, "savings": 0, "all": 1});
    expect(shown["card"]!.countOf(ReviewSegment.unmatched), 1);
  });

  // Sets a clean slate, without a balance unless `amount` is given, and returns its key.
  Future<String> cleanSlate(String accountPk, DateTime time, {double? amount}) async {
    String key =
        await f.db.externalAccountsDao.saveReading(accountPk: accountPk, amount: amount ?? 0, referenceDate: time);
    await (f.db.update(f.db.externalBalances)..where((b) => b.externalBalancePk.equals(key))).write(
        ExternalBalancesCompanion(
            cleanSlate: const Value(true),
            type: amount == null ? const Value(ExternalBalanceType.other) : const Value.absent()));
    return key;
  }

  for (bool stored in [false, true]) {
    for (String side in ["card", "savings"]) {
      test(
          "a side before its clean slate asks nowhere: $side, "
          "${stored ? "set after" : "set before"} the transfer was found", () async {
        await moveMoney();
        if (stored) await runMatchingForAll(f.db);
        String slate = await cleanSlate(side == "card" ? f.accountPk : savings.pk, DateTime(2026, 12, 3));
        await runMatchingForAll(f.db);
        await openScreens();
        await settled();
        expect(transfers(), nowhere);
        expect(shown[side]!.badgeCount, 0);
        expect(shown[side == "card" ? "savings" : "card"]!.countOf(ReviewSegment.unmatched), 1);

        // It comes back with the clean slate gone.
        await (f.db.delete(f.db.externalBalances)..where((b) => b.externalBalancePk.equals(slate))).go();
        await runMatchingForAll(f.db);
        await settled();
        expect(transfers(), onEveryScreen);
      });
    }
  }

  test("a clean slate before both sides changes nothing", () async {
    await moveMoney();
    await cleanSlate(savings.pk, DateTime(2026, 11, 29));
    await runMatchingForAll(f.db);
    await openScreens();
    await settled();
    expect(transfers(), onEveryScreen);
  });

  test("the review of what lies before a clean slate still proposes transfers of that time", () async {
    await moveMoney();
    String card = await cleanSlate(f.accountPk, DateTime(2026, 12, 3), amount: -500);
    String there = await cleanSlate(savings.pk, DateTime(2026, 12, 3), amount: 500);
    await runMatchingForAll(f.db);
    ReviewQueue queue = (await loadStretchQueue(f.db, savings.account, there))!;
    expect(queue.suggested.single.otherExternal!.counterparty, "TO SAVINGS");
    queue = (await loadStretchQueue(f.db, f.account, card))!;
    expect(queue.suggested.single.otherExternal!.counterparty, "FROM CARD");
  });

  test("the runs of both accounts pair the same rows of several equal transfers", () async {
    await f.notify([
      MatchingFixture.row(dec(1), -100, "OUT MONDAY"),
      MatchingFixture.row(dec(2), -100, "OUT TUESDAY"),
    ]);
    await savings.notify([
      MatchingFixture.row(dec(2), 100, "IN TUESDAY"),
      MatchingFixture.row(dec(3), 100, "IN WEDNESDAY"),
    ]);
    await runMatchingForAll(f.db);
    await openScreens();
    await settled();
    expect(transfersOn("all"), unorderedEquals(["OUT TUESDAY > IN TUESDAY", "OUT MONDAY > IN WEDNESDAY"]));
    expect(counts(), {"card": 2, "savings": 2, "all": 2});
  });

  test("an exchange on the same day between two currencies stands in both queues", () async {
    SecondAccount euro = await SecondAccount.open(f, wallet: "euro", currency: "eur", name: "Southbank euro");
    await f.notify([MatchingFixture.row(dec(4), -497.5, "EXCHANGED TO EUR", kindHint: "exchange")]);
    await euro.notify([MatchingFixture.row(dec(4), 100, "EXCHANGED FROM RON", kindHint: "exchange")]);
    await runMatchingForAll(f.db);
    ReviewStore store = ReviewStore.of(f.db);
    for ((String?, String) queue in [
      (f.accountPk, "EXCHANGED FROM RON"),
      (euro.pk, "EXCHANGED TO EUR"),
      (null, "EXCHANGED FROM RON"),
    ]) {
      ReviewQueues loaded = await store.load(accountPk: queue.$1);
      expect(loaded.suggested.single.$2.otherExternal!.counterparty, queue.$2);
      expect(loaded.badgeCount, 1);
    }
  });

  test("a queue makes as many queries with one other account as with several", () async {
    await moveMoney();
    await runMatchingForAll(f.db);
    Future<int> selects() async {
      _SelectCounter counter = _SelectCounter();
      ReviewQueue queue = await f.db.runWithInterceptor(() => loadReviewQueue(f.db, f.account), interceptor: counter);
      expect(queue.suggestedCount, 1);
      return counter.selects;
    }

    int one = await selects();
    for ((String, String) wallet in [("cash", "Cash box"), ("pending", "Shared")]) {
      SecondAccount another = await SecondAccount.open(f, wallet: wallet.$1, name: wallet.$2);
      await another.notify([MatchingFixture.row(dec(6), -12, "${wallet.$2} payment")]);
    }
    await runMatchingForAll(f.db);
    expect(await selects(), one);
  });

  group("a suggestion of the AI", () {
    late AiSuggestion transfer;

    // An answer about `about` that found the transfer.
    Future<void> answer(String about) async {
      aiSuggestionStore = AiSuggestionStore(storage: MemorySuggestionStorage());
      transfer = AiSuggestion(
        kind: ReconcileKind.transfer,
        accountPk: about,
        certainty: 0.9,
        daysApart: 1,
        createdAt: dec(5),
        externalPks: [
          (await f.external("TO SAVINGS")).externalTransactionPk,
          (await savings.external("FROM CARD")).externalTransactionPk,
        ],
      );
      await aiSuggestionStore.replacePending(about, [transfer], _run(dec(5)));
    }

    Future<List<String>> about(String accountPk) async =>
        [for (AiSuggestion s in await suggestionsAbout(f.db, accountPk)) s.fingerprint];

    setUp(moveMoney);

    test("is about both accounts, whichever the answer was about", () async {
      SecondAccount cash = await SecondAccount.open(f, wallet: "cash", name: "Cash box");
      for (String asked in [f.accountPk, savings.pk]) {
        await answer(asked);
        expect(await about(f.accountPk), [transfer.fingerprint]);
        expect(await about(savings.pk), [transfer.fingerprint]);
        expect(await about(cash.pk), isEmpty);
        // The store has it once.
        expect(await aiSuggestionStore.pending(), hasLength(1));
      }
    });

    test("goes for both once it is rejected, cleared or found again", () async {
      await answer(f.accountPk);
      await aiSuggestionStore.reject(transfer);
      expect([await about(f.accountPk), await about(savings.pk)], [isEmpty, isEmpty]);

      await answer(f.accountPk);
      await aiSuggestionStore.clear(savings.pk, further: await suggestionsAbout(f.db, savings.pk));
      expect([await about(f.accountPk), await about(savings.pk)], [isEmpty, isEmpty]);

      await answer(f.accountPk);
      AiSuggestion again = AiSuggestion.fromJson({...transfer.toJson(), "account": savings.pk})!;
      await aiSuggestionStore.replacePending(savings.pk, [again], _run(dec(6)));
      expect((await aiSuggestionStore.pending()).single.accountPk, savings.pk);
      expect(await about(f.accountPk), [transfer.fingerprint]);
    });

    test("no longer fits when either side is ignored, linked or before its clean slate", () async {
      ExternalTransaction out = await f.external("TO SAVINGS"), into = await savings.external("FROM CARD");
      for (String asked in [f.accountPk, savings.pk]) {
        await answer(asked);
        Future<List<int>> fitting() async => [
              for (ExternalAccount account in [f.account, savings.account])
                (await applicableSuggestions(f.db, account, [transfer])).length,
            ];
        expect(await fitting(), [1, 1]);
        for (ExternalTransaction side in [out, into]) {
          await ignoreExternal(f.db, side.externalTransactionPk);
          expect(await fitting(), [0, 0]);
          await unignoreExternal(f.db, side.externalTransactionPk);
          String slate = await cleanSlate(side.externalAccountFk, DateTime(2026, 12, 3));
          expect(await fitting(), [0, 0]);
          await (f.db.delete(f.db.externalBalances)..where((b) => b.externalBalancePk.equals(slate))).go();
          expect(await fitting(), [1, 1]);
        }
      }
    });
  });
}

ReconcileRun _run(DateTime at) => ReconcileRun(
      at: at,
      bankRows: 1,
      cashcavalRows: 0,
      asked: 1,
      missing: const [],
      breakdown: const ReconcileBreakdown(
        duplicates: ReconcileShare(0, 0),
        wrongAccount: ReconcileShare(0, 0),
        missing: ReconcileShare(0, 0),
        extra: ReconcileShare(0, 0),
      ),
    );

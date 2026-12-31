import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/recordedReads.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';

// The review queues that every screen shares (docs/features/external-accounts.md §7.10): how often they are worked
// out after a change, and what a screen gets when it opens. Data is invented.

// Counts the queries, and makes them fail on demand.
class _Queries extends QueryInterceptor {
  final List<String> selects = [];
  bool fail = false;

  @override
  Future<List<Map<String, Object?>>> runSelect(
      QueryExecutor executor, String statement, List<Object?> args) {
    selects.add(statement);
    if (fail) throw StateError("The database is closed");
    return executor.runSelect(statement, args);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  DateTime day(int i) => DateTime(2026, 11, i, 12);

  late MatchingFixture f;
  late _Queries queries;
  late ExternalAccount savings;
  late ReviewStore store;

  // Two accounts with a bank row each: "card", with a transaction for its row, and "savings".
  setUp(() async {
    f = MatchingFixture();
    queries = _Queries();
    await f.setUp(matchFrom: DateTime(2026, 11, 1), interceptor: queries);
    addTearDown(f.tearDown);
    savings = await f.db.externalAccountsDao.createAccount(
      walletPk: "savings",
      currency: "ron",
      name: "Northbank savings",
      kind: ExternalAccountKind.bankAccount,
      matchFrom: DateTime(2026, 11, 1),
    );
    await f.notify([MatchingFixture.row(day(3), -23.4, "Zipride"), MatchingFixture.row(day(4), -7, "Kiosk")]);
    await f.cashcaval("ride", "Zipride", -23.4, day(3));
    await f.run();
    store = ReviewStore.of(f.db);
  });

  // Listens like a screen and keeps what it was given.
  List<ReviewQueues> screen({String? accountPk, String? walletPk, String? beforeSlate}) {
    List<ReviewQueues> shown = [];
    StreamSubscription<ReviewQueues> watch =
        store.watch(accountPk: accountPk, walletPk: walletPk, beforeSlate: beforeSlate).listen(shown.add);
    addTearDown(watch.cancel);
    return shown;
  }

  // Waits until the store has looked at every change so far.
  Future<void> settled() async {
    await pumpEventQueue();
    await store.load(accountPk: "none");
    await pumpEventQueue();
  }

  test("several screens share one result for each account", () async {
    List<ReviewQueues> all = screen(), card = screen(accountPk: f.accountPk), again = screen(accountPk: f.accountPk);
    List<ReviewQueues> wallet = screen(walletPk: "card"), unlinked = screen(walletPk: "cash");
    await settled();
    expect(store.computed, {f.accountPk: 1, savings.externalAccountPk: 1});
    expect(all.single.queues, hasLength(2));
    expect(card.single, same(again.single));
    expect(card.single.queues.single, same(all.single.queues.first));
    expect(wallet.single.queues.single, same(all.single.queues.first));
    expect(unlinked.single.queues, isEmpty);
    expect(all.single.badgeCount, 1);
  });

  test("a change is worked out once, for the account that it touches", () async {
    List<ReviewQueues> all = screen(), card = screen(accountPk: f.accountPk);
    List<ReviewQueues> other = screen(accountPk: savings.externalAccountPk);
    await settled();
    store.computed.clear();

    // One write, for a transaction that nothing in "savings" reads.
    await f.cashcaval("kiosk", "Kiosk", -7, day(4));
    await settled();
    expect(store.computed, {f.accountPk: 1});
    expect(card, hasLength(2));
    expect(other, hasLength(1));
    expect(all, hasLength(2));
    expect(all.last.queues.last, same(all.first.queues.last));

    // A decision is one write, and the run after it finds nothing to write.
    store.computed.clear();
    await ignoreExternal(f.db, (await f.external("Kiosk")).externalTransactionPk);
    await settled();
    expect(store.computed.keys, [f.accountPk]);
    expect(card.last.badgeCount, 0);
    expect(other, hasLength(1));
  });

  test("a change that no account reads works nothing out and shows nothing new", () async {
    List<ReviewQueues> all = screen();
    await settled();
    store.computed.clear();
    await f.cashcaval("market", "Market", -12, day(5), wallet: "cash");
    await (f.db.update(f.db.wallets)..where((w) => w.walletPk.equals("cash")))
        .write(const WalletsCompanion(iconName: Value("piggy.png")));
    await settled();
    expect(all, hasLength(1));
    expect(store.computed.keys, isNot(contains(f.accountPk)));
  });

  test("a screen that opens gets the last result at once, then what changed since", () async {
    List<ReviewQueues> first = [];
    StreamSubscription<ReviewQueues> watch = store.watch(accountPk: f.accountPk).listen(first.add);
    await settled();
    await watch.cancel();
    expect(store.last(accountPk: f.accountPk), same(first.single));
    store.computed.clear();

    // Nothing changed.
    List<ReviewQueues> second = screen(accountPk: f.accountPk);
    await Future<void>.value();
    expect(second.single, same(first.single));
    await settled();
    expect(second, hasLength(1));
    expect(store.computed, isEmpty);
  });

  test("a change while no screen shows an account is found when one opens", () async {
    StreamSubscription<ReviewQueues> watch = store.watch(accountPk: f.accountPk).listen((_) {});
    await settled();
    await watch.cancel();
    // With another account on the screen, and without any.
    for (int i = 0; i < 2; i++) {
      StreamSubscription<ReviewQueues>? other =
          i == 0 ? store.watch(accountPk: savings.externalAccountPk).listen((_) {}) : null;
      await settled();
      await f.notify([MatchingFixture.row(day(6 + i), -3.0 - i, "Bakery $i")]);
      await settled();
      await other?.cancel();
      List<ReviewQueues> shown = [];
      watch = store.watch(accountPk: f.accountPk).listen(shown.add);
      await settled();
      expect([for (ReviewQueues q in shown) q.badgeCount], [1 + i, 2 + i]);
      await watch.cancel();
    }
  });

  test("a question gets what the database has at that moment", () async {
    expect((await store.load(accountPk: f.accountPk)).badgeCount, 1);
    await f.notify([MatchingFixture.row(day(6), -3, "Bakery")]);
    expect((await store.load(accountPk: f.accountPk)).badgeCount, 2);
    // Also while a job is running already.
    Future<ReviewQueues> running = store.load();
    await f.notify([MatchingFixture.row(day(7), -4, "Bakery Two")]);
    expect((await store.load(accountPk: f.accountPk)).badgeCount, 3);
    await running;
  });

  test("a new and an unlinked account reach the screens", () async {
    List<ReviewQueues> all = screen(), euro = screen(walletPk: "euro");
    await settled();
    ExternalAccount account = await f.db.externalAccountsDao.createAccount(
        walletPk: "euro", currency: "eur", name: "Southbank euro", kind: ExternalAccountKind.bankAccount);
    await settled();
    expect(all.last.queues, hasLength(3));
    expect(euro.last.queues.single.account.storedName, "Southbank euro");
    await (f.db.delete(f.db.externalAccounts)
          ..where((a) => a.externalAccountPk.equals(account.externalAccountPk)))
        .go();
    await settled();
    expect(all.last.queues, hasLength(2));
    expect(euro.last.queues, isEmpty);
    expect(store.last(walletPk: "euro")!.queues, isEmpty);
  });

  test("the stretch before a clean slate goes with the clean slate", () async {
    String slate = await f.db.externalAccountsDao
        .saveReading(accountPk: f.accountPk, amount: -30.4, referenceDate: day(10));
    Future<void> setSlate(bool on) => (f.db.update(f.db.externalBalances)
          ..where((b) => b.externalBalancePk.equals(slate)))
        .write(ExternalBalancesCompanion(cleanSlate: Value(on)));
    await setSlate(true);
    List<ReviewQueues> stretch = screen(accountPk: f.accountPk, beforeSlate: slate);
    List<ReviewQueues> current = screen(accountPk: f.accountPk);
    await settled();
    expect(stretch.last.queues.single.queue.stretch!.key, slate);
    expect(stretch.last.badgeCount, 1);
    expect(current.last.badgeCount, 0);
    await setSlate(false);
    await settled();
    expect(stretch.last.queues, isEmpty);
    expect(current.last.badgeCount, 1);
  });

  test("after an error, the next change tries again", () async {
    List<ReviewQueues> card = screen(accountPk: f.accountPk);
    await settled();
    queries.fail = true;
    await expectLater(store.load(accountPk: f.accountPk), throwsStateError);
    // A change that only a failed job looked at.
    await f.cashcaval("kiosk", "Kiosk", -7, day(4)).catchError((_) => "");
    await pumpEventQueue();
    int made = queries.selects.length;
    await pumpEventQueue();
    expect(queries.selects, hasLength(made), reason: "nothing tries again by itself");
    expect(card, hasLength(1));
    // The next one touches another table, and the store still finds the first.
    queries.fail = false;
    await (f.db.update(f.db.wallets)..where((w) => w.walletPk.equals("cash")))
        .write(const WalletsCompanion(name: Value("Coins")));
    await settled();
    expect(card.last.queues.single.queue.balances.input.cashcaval.map((k) => k.key), containsAll(["ride", "kiosk"]));
  });

  test("a matching run reads the account's transactions for the balance check once", () async {
    int reads() => queries.selects.where((sql) => sql.contains("FROM transactions WHERE wallet_fk = ?")).length;
    // With changes to write, and without.
    await f.notify([MatchingFixture.row(day(8), -50, "Museum")]);
    await f.cashcaval("museum", "Museum", -50, day(8));
    for (int writes in [1, 0]) {
      queries.selects.clear();
      expect((await f.run()).writes, writes);
      expect(reads(), 1);
    }
  });

  group("a recording", () {
    Future<List<String>> names() async => [
          for (Transaction t in await (f.db.select(f.db.transactions)
                ..where((t) => t.walletFk.equals("card")))
              .get())
            t.name,
        ];

    test("holds until one of its queries returns something else", () async {
      var (List<String> read, RecordedReads reads) = await ReadSession(f.db).record(names);
      expect(read, ["Zipride"]);
      expect(await ReadSession(f.db).unchanged(reads), true);
      await f.cashcaval("cash", "Kiosk", -7, day(4), wallet: "cash");
      expect(await ReadSession(f.db).unchanged(reads), true);
      await f.cashcaval("card", "Kiosk", -7, day(4));
      expect(await ReadSession(f.db).unchanged(reads, tables: {"wallets"}), true);
      expect(await ReadSession(f.db).unchanged(reads, tables: {"transactions"}), false);
      expect(await ReadSession(f.db).unchanged(reads), false);
    });

    test("makes a query once for a whole session", () async {
      ReadSession session = ReadSession(f.db);
      queries.selects.clear();
      var (_, RecordedReads first) = await session.record(names);
      var (_, RecordedReads second) = await session.record(() async => [...await names(), ...await names()]);
      expect(queries.selects, hasLength(1));
      expect(first, hasLength(1));
      expect(second, hasLength(2));
    });

    test("refuses writes", () async {
      ReadSession session = ReadSession(f.db);
      Future<void> write() => f.cashcaval("new", "New", -1, day(9));
      await expectLater(session.record(write), throwsA(isA<WriteRefused>()));
      expect(await session.writesNothing(names), true);
      expect(await session.writesNothing(write), false);
      expect(await session.writesNothing(() => f.db.transaction(write)), false);
      expect(await session.writesNothing(() => f.db.batch((b) => b.deleteAll(f.db.transactions))), false);
      // Also when something swallows the error.
      expect(await session.writesNothing(() => write().catchError((_) {})), false);
      expect(await names(), ["Zipride"]);
    });
  });
}

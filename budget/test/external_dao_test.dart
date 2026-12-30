import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/aiReconcile.dart';
import 'package:budget/struct/external/aiReconcileDiagnostics.dart';
import 'package:budget/struct/external/aiSuggestionStore.dart';
import 'package:budget/struct/external/recordedReads.dart';
import 'package:budget/struct/external/reconcilePairs.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// The external accounts DAO: accounts, sources, unlinking and removing a source (EA1), and the rename
// rules that unlinking turns global (R2). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late ExternalAccountsDao dao;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "0"});
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    dao = db.externalAccountsDao;
    for ((String, String, int) w in [("0", "Card", 0), ("cash", "Cash", 1)]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(w.$1), name: w.$2, order: w.$3, currency: Value("ron")));
    }
    await db.into(db.categories).insert(
        CategoriesCompanion.insert(categoryPk: Value("food"), name: "Food", order: 0));
  });
  tearDown(() => db.close());

  Future<ExternalAccount> card() => dao.createAccount(
        walletPk: "0",
        currency: "RON",
        name: "Meridian Card",
        kind: ExternalAccountKind.card,
        institution: "Meridian",
        matchFrom: DateTime(2026, 10, 1),
      );

  // Adds a source row and, when `transactionPk` is new, its external transaction.
  Future<void> row(ExternalAccount account, ExternalSource source, String pk,
      String transactionPk, double amount) async {
    if (await dao.getTransaction(transactionPk) == null) {
      await db.into(db.externalTransactions).insert(ExternalTransactionsCompanion.insert(
            externalTransactionPk: transactionPk,
            externalAccountFk: account.externalAccountPk,
            status: ExternalRowStatus.booked,
            eventDate: DateTime(2026, 11, 3),
            amount: Value(amount),
            sourceKinds: 1 << source.kind.index,
            primaryRowFk: pk,
            dateCreated: DateTime(2026, 11, 3),
          ));
    }
    await db.into(db.externalSourceRows).insert(ExternalSourceRowsCompanion.insert(
          externalSourceRowPk: Value(pk),
          externalSourceFk: source.externalSourcePk,
          externalAccountFk: account.externalAccountPk,
          sourceRef: "s:$pk",
          status: ExternalRowStatus.booked,
          eventDate: DateTime(2026, 11, 3),
          amount: Value(amount),
          externalTransactionFk: Value(transactionPk),
        ));
  }

  Future<List<DeleteLog>> logs() => db.select(db.deleteLogs).get();

  test('a card account shows available credit, and a source of a kind is added once', () async {
    ExternalAccount account = await card();
    expect([account.currency, account.shownBalanceMode, account.order, account.walletFk],
        ["ron", ExternalShownBalanceMode.availableCredit, 0, "0"]);
    ExternalSource first = await dao.sourceOfKind(
        account.externalAccountPk, ExternalSourceKind.statement,
        label: "Statements", config: {"keepFiles": "original"});
    ExternalSource again = await dao.sourceOfKind(
        account.externalAccountPk, ExternalSourceKind.statement,
        label: "Other");
    expect(again.externalSourcePk, first.externalSourcePk);
    expect(first.config, '{"keepFiles":"original"}');
    expect((await dao.accountOfWallet("0"))?.externalAccountPk, account.externalAccountPk);
    expect(await dao.accountOfWallet("cash"), isNull);
  });

  // The review queue is worked out in read sessions, which keep the answer of each query. A page that watches the same
  // rows must not end up with those answers.
  test('a page sees new rows although a read session reads the same ones', () async {
    ExternalAccount account = await card();
    String pk = account.externalAccountPk;
    for (var (String name, Future<Object?> Function() read, Stream<Object?> Function() watch, Future<void> Function() write) in [
      (
        "sources",
        () => dao.getSources(pk),
        () => dao.watchSources(pk).map((all) => all.length),
        () => dao.sourceOfKind(pk, ExternalSourceKind.notification, label: "Notifications"),
      ),
      (
        "rules",
        dao.getRules,
        () => dao.watchRules().map((all) => all.length),
        () => dao.saveRule(MerchantRenameRulesCompanion.insert(
            pattern: "SHOP", displayName: "Shop", origin: RenameRuleOrigin.manual)),
      ),
      (
        "accounts",
        () => dao.accountOfWallet("cash"),
        () => dao.watchAccountOfWallet("cash").map((a) => a == null ? 0 : 1),
        () => dao.createAccount(
            walletPk: "cash", currency: "RON", name: "Cash", kind: ExternalAccountKind.other, matchFrom: DateTime(2026)),
      ),
    ]) {
      ReadSession session = ReadSession(db);
      List<Object?> shown = [];
      // The page opens while the session reads.
      Future<Object?> reading = session.record(read);
      await Future<void>.value();
      StreamSubscription<Object?> page = watch().listen(shown.add);
      await reading;
      await pumpEventQueue();
      expect(shown.last, 0, reason: name);
      await write();
      await pumpEventQueue();
      expect(shown.last, 1, reason: name);
      await page.cancel();
    }
    // With the old answer, a second source of the kind would be added here.
    await dao.sourceOfKind(pk, ExternalSourceKind.notification, label: "Notifications");
    expect(await dao.getSources(pk), hasLength(1));
  });

  test('unlinking writes one delete log, removes everything below and keeps Cashcaval transactions',
      () async {
    ExternalAccount account = await card();
    String accountPk = account.externalAccountPk;
    ExternalSource statement = await dao.sourceOfKind(
        accountPk, ExternalSourceKind.statement, label: "Statements");
    await db.into(db.externalSourceStates).insert(ExternalSourceStatesCompanion.insert(
        externalSourceFk: statement.externalSourcePk, status: ExternalSourceStatus.active));
    await db.into(db.externalImports).insert(ExternalImportsCompanion.insert(
          externalSourceFk: statement.externalSourcePk,
          externalAccountFk: accountPk,
          periodStart: DateTime(2026, 10, 6),
          periodEnd: DateTime(2026, 11, 5),
          complete: true,
          status: ExternalImportStatus.applied,
          totalsCheck: ExternalTotalsCheck.passed,
          rowCount: 2,
        ));
    await row(account, statement, "r1", "e-r1", -23.4);
    await row(account, statement, "r2", "e-r2", -9.5);
    await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value("t1"),
          name: "ZipRide",
          amount: -23.4,
          note: "",
          categoryFk: "food",
          walletFk: Value("0"),
          dateCreated: Value(DateTime(2026, 11, 3)),
        ));
    await db.into(db.externalMatchDecisions).insert(ExternalMatchDecisionsCompanion.insert(
        externalTransactionFk: "e-r1",
        externalAccountFk: accountPk,
        kind: ExternalDecisionKind.created,
        entryRef: Value(CashcavalEntryRef(transactionPk: "t1"))));
    await db.into(db.externalMatches).insert(ExternalMatchesCompanion.insert(
        externalTransactionFk: "e-r2", externalAccountFk: accountPk, kind: ExternalMatchKind.none));
    await db.into(db.externalBalances).insert(ExternalBalancesCompanion.insert(
          externalAccountFk: accountPk,
          type: ExternalBalanceType.reading,
          amount: 3715.4,
          referenceDate: DateTime(2026, 12, 14, 9, 30),
          enteredByUser: Value(true),
        ));
    await db.into(db.externalBalanceOffsets).insert(ExternalBalanceOffsetsCompanion.insert(
        externalAccountFk: accountPk, effectiveFrom: DateTime(2026, 3, 1), amount: 5000));
    await dao.saveRule(MerchantRenameRulesCompanion.insert(
      merchantRenameRulePk: Value("rule1"),
      pattern: "ZIPRIDE*",
      displayName: "ZipRide",
      externalAccountFk: Value(accountPk),
      origin: RenameRuleOrigin.manual,
    ));

    ExternalUnlinkCounts counts = await dao.unlinkCounts(accountPk);
    expect([
      counts.sources,
      counts.externalTransactions,
      counts.readings,
      counts.offsets,
      counts.createdTransactions,
      counts.accountRules.map((r) => r.pattern).toList(),
    ], [1, 2, 1, 1, 1, ["ZIPRIDE*"]]);

    await dao.unlinkAccount(accountPk);
    expect((await logs()).map((l) => [l.type, l.entryPk]), [
      [DeleteLogType.ExternalAccount, accountPk]
    ]);
    for (TableInfo table in [
      db.externalAccounts,
      db.externalSources,
      db.externalSourceStates,
      db.externalImports,
      db.externalSourceRows,
      db.externalTransactions,
      db.externalMatches,
      db.externalMatchDecisions,
      db.externalBalances,
      db.externalBalanceOffsets,
    ]) {
      expect(await db.select(table).get(), isEmpty, reason: table.actualTableName);
    }
    expect((await db.select(db.transactions).get()).map((t) => t.name), ["ZipRide"]);
    MerchantRenameRule rule = (await dao.getRules()).single;
    expect([rule.pattern, rule.externalAccountFk], ["ZIPRIDE*", null]);
  });

  group('what the device keeps for Gemini', () {
    late MemorySuggestionStorage storage;

    setUp(() {
      storage = MemorySuggestionStorage();
      aiSuggestionStore = AiSuggestionStore(storage: storage);
      reconcileAttempts = ReconcileAttempts();
    });
    tearDown(() {
      aiSuggestionStore = AiSuggestionStore();
      reconcileAttempts = ReconcileAttempts();
    });

    // Stores a suggestion, a run and an attempt for an account, as a request leaves them.
    Future<void> asked(String accountPk) async {
      DateTime now = DateTime.now();
      await aiSuggestionStore.replacePending(
        accountPk,
        [
          AiSuggestion(
              kind: ReconcileKind.link,
              accountPk: accountPk,
              certainty: 0.9,
              daysApart: 0,
              createdAt: now,
              externalPks: ["e-$accountPk"]),
        ],
        ReconcileRun(
          at: now,
          bankRows: 1,
          cashcavalRows: 0,
          asked: 1,
          missing: const [],
          breakdown: ReconcileBreakdown.fromJson(const {})!,
        ),
      );
      reconcileAttempts.record(
        accountPk,
        ReconcileAttempt(
          request: const AiRequest(
              purpose: AiPurpose.reconcileRows, instructions: "", data: [], model: "m"),
          bankRows: 1,
          cashcavalRows: 0,
          hadDifference: false,
          at: now,
        ),
      );
    }

    Future<ExternalAccount> cash() => dao.createAccount(
          walletPk: "cash",
          currency: "RON",
          name: "Northbank Cash",
          kind: ExternalAccountKind.card,
          institution: "Northbank",
          matchFrom: DateTime(2026, 10, 1),
        );

    test('goes with an unlinked account, and stays for the others', () async {
      String unlinked = (await card()).externalAccountPk;
      String kept = (await cash()).externalAccountPk;
      await asked(unlinked);
      await asked(kept);
      await dao.unlinkAccount(unlinked);
      expect(await aiSuggestionStore.pending(unlinked), isEmpty);
      expect(await aiSuggestionStore.runOf(unlinked), isNull);
      expect(reconcileAttempts.of(unlinked), isNull);
      expect(storage.json, isNot(contains(unlinked)));
      expect(await aiSuggestionStore.pending(kept), hasLength(1));
      expect(reconcileAttempts.of(kept), isNotNull);
    });

    test('goes with the external account of a deleted wallet', () async {
      String accountPk = (await cash()).externalAccountPk;
      await asked(accountPk);
      await dao.unlinkAccountsOfWallet("cash");
      expect(await dao.getAccount(accountPk), isNull);
      expect(storage.json, isNot(contains(accountPk)));
      expect(reconcileAttempts.of(accountPk), isNull);
    });

    test('a store that can\'t be written does not fail the unlink', () async {
      _ReadOnlyStorage readOnly = _ReadOnlyStorage();
      String accountPk = (await card()).externalAccountPk;
      await asked(accountPk);
      readOnly.json = storage.json;
      aiSuggestionStore = AiSuggestionStore(storage: readOnly);
      await dao.unlinkAccount(accountPk);
      expect(await dao.getAccount(accountPk), isNull);
      expect(readOnly.writes, 1);
    });
  });

  test('removing a source keeps what other sources saw and deletes what only it saw', () async {
    ExternalAccount account = await card();
    ExternalSource statement = await dao.sourceOfKind(
        account.externalAccountPk, ExternalSourceKind.statement, label: "Statements");
    ExternalSource notifications = await dao.sourceOfKind(
        account.externalAccountPk, ExternalSourceKind.notification, label: "Notifications");
    await row(account, statement, "s1", "e-s1", -23.4);
    await row(account, notifications, "n1", "e-s1", -23.4);
    await row(account, statement, "s2", "e-s2", -9.5);
    await db.into(db.externalMatches).insert(ExternalMatchesCompanion.insert(
        externalTransactionFk: "e-s2",
        externalAccountFk: account.externalAccountPk,
        kind: ExternalMatchKind.none));

    ExternalSourceRemovalCounts counts =
        await dao.sourceRemovalCounts(statement.externalSourcePk);
    expect([counts.rows, counts.onlyThisSource], [2, 1]);

    Set<String> kept = await dao.removeSource(statement.externalSourcePk);
    expect(kept, {"e-s1"});
    expect((await logs()).map((l) => [l.type, l.entryPk]).toSet(), {
      [DeleteLogType.ExternalSource, statement.externalSourcePk],
      [DeleteLogType.ExternalTransaction, "e-s2"],
    });
    expect((await db.select(db.externalTransactions).get()).map((t) => t.externalTransactionPk),
        ["e-s1"]);
    expect((await db.select(db.externalSourceRows).get()).map((r) => r.externalSourceRowPk),
        ["n1"]);
    expect(await db.select(db.externalMatches).get(), isEmpty);
    expect((await dao.getSources(account.externalAccountPk)).map((s) => s.kind),
        [ExternalSourceKind.notification]);
  });

  test('deleting a wallet unlinks its external account first', () async {
    ExternalAccount account = await dao.createAccount(
      walletPk: "cash",
      currency: "ron",
      name: "Cash",
      kind: ExternalAccountKind.other,
      matchFrom: DateTime(2026, 10, 1),
    );
    await db.deleteWallet("cash", 1);
    expect(await dao.getAccounts(), isEmpty);
    expect((await logs()).map((l) => l.type),
        containsAll([DeleteLogType.ExternalAccount, DeleteLogType.TransactionWallet]));
    expect((await logs()).where((l) => l.type == DeleteLogType.ExternalAccount).single.entryPk,
        account.externalAccountPk);
  });

  test('merging accounts moves the link, and keeps the target\'s when both are linked', () async {
    ExternalAccount moved = await dao.createAccount(
      walletPk: "cash",
      currency: "ron",
      name: "Cash",
      kind: ExternalAccountKind.other,
      matchFrom: DateTime(2026, 10, 1),
    );
    await dao.moveAccountsToWallet("cash", "0");
    expect((await dao.accountOfWallet("0"))?.externalAccountPk, moved.externalAccountPk);

    ExternalAccount other = await dao.createAccount(
      walletPk: "cash",
      currency: "ron",
      name: "Second",
      kind: ExternalAccountKind.other,
      matchFrom: DateTime(2026, 10, 1),
    );
    await dao.moveAccountsToWallet("cash", "0");
    expect((await dao.getAccounts()).map((a) => a.externalAccountPk),
        [moved.externalAccountPk]);
    expect((await logs()).single.entryPk, other.externalAccountPk);

    // Keeping the moved one unlinks the target's.
    ExternalAccount kept = await dao.createAccount(
      walletPk: "cash",
      currency: "ron",
      name: "Kept",
      kind: ExternalAccountKind.other,
      matchFrom: DateTime(2026, 10, 1),
    );
    await dao.moveAccountsToWallet("cash", "0", keepMoved: true);
    expect((await dao.accountOfWallet("0"))?.externalAccountPk, kept.externalAccountPk);
    expect((await dao.getAccounts()).length, 1);
  });

  test('merging into an account of another currency unlinks the moved account', () async {
    await db.into(db.wallets).insert(WalletsCompanion.insert(
        walletPk: Value("eur"), name: "Euro", order: 2, currency: Value("eur")));
    ExternalAccount account = await dao.createAccount(
      walletPk: "cash",
      currency: "ron",
      name: "Cash",
      kind: ExternalAccountKind.other,
      matchFrom: DateTime(2026, 10, 1),
    );
    await dao.moveAccountsToWallet("cash", "eur");
    expect(await dao.getAccounts(), isEmpty);
    expect((await logs()).single.entryPk, account.externalAccountPk);
  });
}

// Holds a store's JSON and refuses every write.
class _ReadOnlyStorage extends MemorySuggestionStorage {
  int writes = 0;

  @override
  Future<void> write(String value) async {
    writes++;
    throw StateError("read-only");
  }
}

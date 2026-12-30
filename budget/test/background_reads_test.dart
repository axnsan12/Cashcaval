import 'dart:async';
import 'dart:io';

import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/activityPage.dart' show recentlyDeletedTransactions;
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/external/backgroundReads.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart' show repairExternalAccounts;
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/recordedReads.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' show Database;

import 'helpers/matching_fixture.dart';
import 'helpers/two_accounts.dart';

// The review queue and the matching in an isolate of their own, as on Android (docs/features/external-accounts.md
// §7.10), against the same work in place. Data is invented.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // Only this isolate has them, as in the app.
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  late Directory folder;
  setUp(() {
    folder = Directory.systemTemp.createTempSync("background-reads");
    recentlyDeletedTransactions = [];
  });
  tearDown(() {
    currentDatedRates = DatedRates.empty();
    folder.deleteSync(recursive: true);
  });

  DateTime day(int i) => DateTime(2026, 11, i, 12);

  // A database whose queries run in isolates, or one in memory.
  Future<MatchingFixture> open({required bool isolates}) async {
    MatchingFixture f = MatchingFixture();
    await f.setUp(
      matchFrom: DateTime(2026, 11, 1),
      executor: !isolates
          ? null
          : NativeDatabase.createInBackground(
              File("${folder.path}/db.sqlite"),
              setup: _setUp,
              readPool: 1,
            ),
    );
    addTearDown(f.tearDown);
    appStateSettings["cachedCurrencyExchange"] = {"ron": 4.5, "eur": 0.9, "usd": 1.0};
    currentDatedRates = DatedRates.fromRows(
      snapshotRows: [("ron", "2026-11-01", 4.5), ("eur", "2026-11-01", 0.9)],
      customRows: const [],
    );
    expect(await canReadInBackground(f.db), isolates);
    return f;
  }

  // Fills an account with a row to link, one that only a rate gives a value to, a bill, and a duplicate.
  Future<void> fill(MatchingFixture f) async {
    await f.cashcaval("ride", "Zipride", -23.4, day(3));
    await f.cashcaval("kiosk", "Kiosk", -7, day(4));
    await f.cashcaval("again", "Kiosk", -7, day(4));
    await f.cashcaval("bill", "Phone", -52, day(9), paid: false, type: TransactionSpecialType.upcoming);
    await f.notify([
      MatchingFixture.row(day(3), -23.4, "Zipride"),
      MatchingFixture.row(day(4), -7, "Kiosk"),
      MatchingFixture.row(day(5), null, "Museum", originalAmount: -10, originalCurrency: "eur"),
      MatchingFixture.row(day(8), -52, "Phone"),
      MatchingFixture.row(day(9), -80, "Shoes"),
      MatchingFixture.row(day(10), 80, "Shoes"),
    ]);
  }

  // What differs between two databases is the keys, so the rows go by their name and day.
  List<String> facts(ReviewQueue q) {
    String row(ReviewRow r) =>
        "${r.x.counterparty} ${r.x.eventDate.day} ${r.match?.kind.name} ${r.link?.key} ${r.link?.origin.name}";
    return [
      for (SuggestionCard c in q.suggested) "suggested ${c.kind.name} ${c.rows.map(row)} ${c.entry?.key}",
      for (ReviewRow r in q.unmatched) "unmatched ${row(r)}",
      for (ConflictCard c in q.conflicts) "conflict ${c.kind.name} ${row(c.row)} ${c.duplicates.map((e) => e.key)}",
      for (var (ReviewRow r, ReviewEntry e) in q.matched) "matched ${row(r)} ${e.key}",
      "balance ${q.balances.check.kind.name} ${q.balances.check.cashcaval}",
      for (var x in q.balances.input.externals) "${x.amount} ${x.estimate} ${x.linkKey} ${x.pendingKey}",
    ];
  }

  Future<List<String>> story(MatchingFixture f) async {
    List<String> told = [];
    Future<void> tell(String what) async {
      ReviewQueues queues = await ReviewStore.of(f.db).load(accountPk: f.accountPk);
      told.add(what);
      told.addAll(facts(queues.queues.single.queue));
      expect(facts(await loadReviewQueue(f.db, f.account)), facts(queues.queues.single.queue));
    }

    await fill(f);
    MatchRunResult run = await f.run();
    await tell("run ${run.writes} ${run.changedExternals.length}");
    told.add("again ${(await f.run()).writes}");
    await ignoreExternal(f.db, (await f.external("Phone")).externalTransactionPk);
    await tell("ignored");
    await linkExternal(
        f.db, (await f.external("Museum")).externalTransactionPk, CashcavalEntryRef(transactionPk: "kiosk"));
    await tell("linked");
    told.add("all ${await runMatchingForAll(f.db)}");
    await f.cashcaval("museum", "Museum", -50, day(5));
    told.add("all ${await runMatchingForAll(f.db)}");
    await tell("end");
    return told;
  }

  test("the isolate comes to the same results as the work in place", () async {
    List<String> inPlace = await story(await open(isolates: false));
    List<String> background = await story(await open(isolates: true));
    expect(background, inPlace);
    // The rate reached the isolate: 10 euros are 50 lei.
    expect(background.where((fact) => fact.startsWith("null -50.0 ")), isNotEmpty);
  });

  for (bool isolates in [false, true]) {
    group(isolates ? "in the isolate" : "in place", () {
      late MatchingFixture f;
      late String slate;
      setUp(() async {
        f = await open(isolates: isolates);
        await f.cashcaval("opening", "Opening", 500, day(2));
        slate = await f.db.externalAccountsDao.saveSlate(
            accountPk: f.accountPk, type: ExternalBalanceType.reading, amount: 500, referenceDate: day(5));
        await repairExternalAccounts(f.db);
      });

      Future<double?> correction() async => (await f.db.tryGetTransactionFromPk(correctionKey(slate)))?.amount;
      Future<int> deletionsOfIt() async => [
            for (DeleteLog l in await f.db.getAllDeleteLogs())
              if (l.entryPk == correctionKey(slate)) l,
          ].length;

      test("the correction of a clean slate goes once nothing is left to correct", () async {
        await f.cashcaval("fee", "Fee", -2, day(3), category: "fees");
        // The user corrects the account to its clean slate.
        await f.run(correcting: {slate});
        expect(await correction(), 2);
        await f.db.deleteTransaction("fee");

        expect(await repairExternalAccounts(f.db), true);
        expect(await correction(), isNull);
        expect(await deletionsOfIt(), 1);
        expect([for (var deleted in recentlyDeletedTransactions) deleted.key], ["fee", correctionKey(slate)]);
        expect(await repairExternalAccounts(f.db), false);
      });

      test("an account that fails doesn't keep the others from being repaired", () async {
        // After the clean slate of the account.
        await f.cashcaval("ride", "Zipride", -23.4, day(8));
        await f.notify([MatchingFixture.row(day(8), -23.4, "Zipride")]);
        List<SecondAccount> others = [
          await SecondAccount.open(f, name: "Second"),
          await SecondAccount.open(f, name: "Third", wallet: "euro", currency: "eur"),
        ];
        await f.cashcaval("tea", "Tea", -4, day(4), wallet: "savings");
        await f.cashcaval("book", "Book", -9, day(5), wallet: "euro");
        await others.first.notify([MatchingFixture.row(day(4), -4, "Tea")]);
        await others.last.notify([MatchingFixture.row(day(5), -9, "Book")]);
        // The account that comes first can't store its matches.
        await f.db.customStatement("CREATE TRIGGER refuse BEFORE INSERT ON external_matches "
            "WHEN NEW.external_account_fk = '${f.accountPk}' BEGIN SELECT RAISE(ABORT, 'refused'); END");
        for (Future<bool> Function(FinanceDatabase) repair in [runMatchingForAll, repairExternalAccounts]) {
          await f.db.delete(f.db.externalMatches).go();
          await expectLater(repair(f.db), throwsA(anything));
          Map<String, ExternalMatchKind> kinds = {
            for (ExternalMatch m in await f.db.select(f.db.externalMatches).get()) m.externalAccountFk: m.kind,
          };
          expect(kinds, {for (SecondAccount a in others) a.pk: ExternalMatchKind.autoLinked});
        }
      });

      test("the correction of a clean slate that is gone goes too", () async {
        await f.cashcaval("fee", "Fee", -2, day(3), category: "fees");
        // The user corrects the account to its clean slate.
        await f.run(correcting: {slate});
        // What a sync leaves when the other device deleted the clean slate and this one changed the correction since.
        await f.db.createDeleteLog(DeleteLogType.ExternalBalance, slate);
        await (f.db.delete(f.db.externalBalances)..where((b) => b.externalBalancePk.equals(slate))).go();

        expect(await repairExternalAccounts(f.db), true);
        expect(await correction(), isNull);
        expect(await repairExternalAccounts(f.db), false);
      });
    });
  }

  test("a trial run leaves nothing behind", () async {
    MatchingFixture f = await open(isolates: false);
    await f.cashcaval("ride", "Zipride", -23.4, day(3));
    for (Future<Object?> Function() delete in [
      () => f.db.deleteTransaction("ride"),
      () => f.db.deleteTransactions(["ride"]),
    ]) {
      expect(await ReadSession(f.db).writesNothing(delete), false);
      expect(await f.db.tryGetTransactionFromPk("ride"), isNotNull);
      expect(recentlyDeletedTransactions, isEmpty);
    }
  });

  test("an error counts as a write in a trial run, whether the work waits for it or not", () async {
    MatchingFixture f = await open(isolates: true);
    expect(await runReads(f.db, _trialOf(_countWallets)), true);
    expect(await runReads(f.db, _trialOf(_fails)), false);
    expect(await runReads(f.db, _trialOf(_failsUnawaited)), false);
  });

  test("work inside a transaction stays in it", () async {
    MatchingFixture f = await open(isolates: true);
    await f.db.transaction(() async {
      expect(await canReadInBackground(f.db), false);
      await f.cashcaval("ride", "Zipride", -23.4, day(3));
      int seen = await runReads(f.db, _countTransactions);
      expect(seen, 1);
    });
    expect(await runReads(f.db, _countTransactions), 1);
  });

  test("the app's own database can be read in the background", () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel("plugins.flutter.io/path_provider"), (_) async => folder.path);
    FinanceDatabase db = await constructDb("other");
    addTearDown(db.close);
    global.database = db;
    // Nothing has opened it yet.
    expect(await canReadInBackground(db), true);
    expect(await runReads(db, _countTransactions), 0);
  });
}

void _setUp(Database db) {
  db.execute("PRAGMA journal_mode = MEMORY; PRAGMA synchronous = OFF;");
  registerSearchFunctions(db);
}

Future<bool> Function(ReadSession session) _trialOf(Future<void> Function(FinanceDatabase db) work) =>
    (session) => session.writesNothing(() => work(session.db));

Future<void> _countWallets(FinanceDatabase db) => db.getAllWallets();

Future<void> _fails(FinanceDatabase db) async => throw StateError("invented");

Future<void> _failsUnawaited(FinanceDatabase db) async {
  unawaited(_fails(db));
  await _countWallets(db);
}

Future<int> _countTransactions(ReadSession session) async =>
    (await session.db.select(session.db.transactions).get()).length;

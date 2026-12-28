import 'dart:io';

import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/external/backgroundReads.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/recordedReads.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' show Database;

import 'helpers/matching_fixture.dart';

// The review queue and the matching in an isolate of their own, as on Android (docs/features/external-accounts.md
// §7.10), against the same work in place. Data is invented.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync("background-reads"));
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

Future<int> _countTransactions(ReadSession session) async =>
    (await session.db.select(session.db.transactions).get()).length;

import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show localizedMonthNames;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/external/recordedReads.dart';
import 'package:budget/struct/logging.dart' show logService;
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' show Table, TableInfo, TableUpdateQuery;
import 'package:flutter/foundation.dart' show kIsWeb;

// Runs computing that only reads the database away from the UI thread (docs/features/external-accounts.md §7.10). On
// Android it runs in an isolate that is connected to the database by itself, so neither the rows nor the computing
// pass through the UI thread, and the result arrives without a copy. The web app has one thread, so there the work
// lets the page draw before each query.
//
// `work` and its result go to another isolate: they hold plain data, and `work` comes from a top-level function.
Future<T> runReads<T>(FinanceDatabase db, Future<T> Function(ReadSession session) work) async =>
    await canReadInBackground(db)
        ? await db.computeWithDatabase(
            computation: _withGlobals(work, currentDatedRates, appStateSettings, localizedMonthNames),
            connect: FinanceDatabase.new,
          )
        : await runZoned(
            () => work(ReadSession(db, beforeQuery: kIsWeb ? _letPageDraw : null)),
            zoneValues: {backgroundRead: true},
          );

// Marks the queries of `runReads` in their zone. A test has no other isolate, and tells them that way from the queries
// whose rows come to the UI thread.
const Object backgroundRead = #backgroundRead;

// Gives the other isolate the globals that the queries and converting an amount read, because each isolate has its own.
// The current period of a cycle needs the database, and a search text can name a month.
Future<T> Function(FinanceDatabase db) _withGlobals<T>(
  Future<T> Function(ReadSession session) work,
  DatedRates rates,
  Map<String, dynamic> settings,
  List<String> monthNames,
) =>
    (db) {
      global.database = db;
      currentDatedRates = rates;
      appStateSettings = settings;
      localizedMonthNames = monthNames;
      return work(ReadSession(db));
    };

Future<void> _letPageDraw() => Future.delayed(Duration.zero);

// The tables that a query of transactions reads, whatever filters it has. A search text also finds a receipt by its name.
// The rates are left out: a widget that converts amounts takes them from `watchDatedRatesOf`, and asks again with new ones.
List<TableInfo<Table, Object?>> tablesOfTransactionQueries(FinanceDatabase db) => [
      db.transactions,
      db.compositeTransactions,
      db.transactionToTagLinks,
      db.transactionToPersonLinks,
    ];

// Gives the result of `work`, and a new one after each write to one of `tables`. For what a page computes from many
// rows: a stream of the rows themselves turns each into an object on the UI thread, again after every write. Writes that
// come while `work` runs lead to one more run, and its result is left out for the newer one. The first result always
// comes, because the app can write for a long time without a pause. While the listener is paused, nothing runs.
Stream<T> watchReads<T>(
  FinanceDatabase db,
  List<TableInfo<Table, Object?>> tables,
  Future<T> Function(ReadSession session) work,
) {
  late StreamController<T> controller;
  StreamSubscription<void>? writes;
  bool running = false;
  bool again = false;
  bool first = true;

  Future<void> run() async {
    again = true;
    if (running) return;
    running = true;
    while (again && controller.hasListener) {
      again = false;
      try {
        T result = await runReads(db, work);
        if (controller.hasListener && (first || !again)) {
          first = false;
          controller.add(result);
        }
      } catch (error, stackTrace) {
        // A page only shows that nothing came.
        logService.logError(error, stackTrace);
        if (controller.hasListener) controller.addError(error, stackTrace);
      }
    }
    running = false;
  }

  controller = StreamController<T>(
    onListen: () {
      writes = db.tableUpdates(TableUpdateQuery.onAllTables(tables)).listen((_) => run());
      run();
    },
    onPause: () => writes?.pause(),
    onResume: () => writes?.resume(),
    onCancel: () => writes?.cancel(),
  );
  return controller.stream;
}

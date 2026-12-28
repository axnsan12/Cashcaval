import 'package:budget/database/tables.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/external/recordedReads.dart';
import 'package:budget/struct/settings.dart';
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
            computation: _withGlobals(work, currentDatedRates, appStateSettings),
            connect: FinanceDatabase.new,
          )
        : await work(ReadSession(db, beforeQuery: kIsWeb ? _letPageDraw : null));

// Gives the other isolate the globals that converting an amount reads.
Future<T> Function(FinanceDatabase db) _withGlobals<T>(
  Future<T> Function(ReadSession session) work,
  DatedRates rates,
  Map<String, dynamic> settings,
) =>
    (db) {
      currentDatedRates = rates;
      appStateSettings = settings;
      return work(ReadSession(db));
    };

Future<void> _letPageDraw() => Future.delayed(Duration.zero);

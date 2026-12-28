import 'dart:async';

import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

class _Rows extends QueryInterceptor {
  int read = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) async {
    List<Map<String, Object?>> rows = await executor.runSelect(statement, args);
    read += rows.length;
    return rows;
  }
}

// The month selector and the graphs ask for the first and the last day with a transaction, again after every change.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  final _Rows rows = _Rows();

  Future<void> add(String pk, DateTime date, {String walletPk = "card", bool paid = true}) =>
      db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value(pk),
            name: pk,
            amount: -1,
            note: "",
            categoryFk: "food",
            walletFk: Value(walletPk),
            dateCreated: Value(date),
            paid: Value(paid),
          ));

  setUp(() async {
    await loadTestSettings();
    db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions).interceptWith(rows));
    global.database = db;
    for (String pk in ["card", "cash"]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(walletPk: Value(pk), name: pk, order: 0));
    }
    await db.into(db.categories).insert(
        CategoriesCompanion.insert(categoryPk: const Value("food"), name: "Food", order: 0));
  });
  tearDown(() => db.close());

  test("gives the first and the last date that match", () async {
    Future<EarliestLatestDateTime?> dates({SearchFilters? filters, bool? paid = true}) =>
        db.watchEarliestLatestTransactionDateTime(searchFilters: filters, paid: paid).first;
    expect(await dates(), null);

    await add("lunch", DateTime(2026, 3, 4, 12));
    await add("dinner", DateTime(2026, 3, 9, 19, 30));
    await add("taxi", DateTime(2026, 5, 1, 8), walletPk: "cash");
    await add("rent", DateTime(2027, 1, 1), paid: false);
    for (int i = 0; i < 40; i++) await add("coffee$i", DateTime(2026, 4, 1, 9, i));
    rows.read = 0;
    expect(await dates(),
        EarliestLatestDateTime(earliest: DateTime(2026, 3, 4, 12), latest: DateTime(2026, 5, 1, 8)));
    expect(rows.read, 1);
    expect((await dates(paid: null))!.latest, DateTime(2027, 1, 1));
    expect(await dates(filters: SearchFilters(walletPks: ["cash"])),
        EarliestLatestDateTime(earliest: DateTime(2026, 5, 1, 8), latest: DateTime(2026, 5, 1, 8)));
  });

  test("emits again only when one of the two moves", () async {
    await add("lunch", DateTime(2026, 3, 4));
    await add("dinner", DateTime(2026, 3, 9));
    List<EarliestLatestDateTime?> seen = [];
    StreamSubscription<EarliestLatestDateTime?> subscription =
        db.watchEarliestLatestTransactionDateTime(searchFilters: null).listen(seen.add);
    addTearDown(subscription.cancel);
    await pumpEventQueue();
    await add("coffee", DateTime(2026, 3, 6));
    await pumpEventQueue();
    expect(seen.length, 1);
    await add("taxi", DateTime(2026, 3, 10));
    await pumpEventQueue();
    expect(seen.length, 2);
    expect(seen.last!.latest, DateTime(2026, 3, 10));
    await (db.delete(db.transactions)).go();
    await pumpEventQueue();
    expect(seen.last, null);
  });
}

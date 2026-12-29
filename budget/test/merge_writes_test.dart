import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/sharedSync.dart';
import 'package:budget/struct/syncRegistry.dart' show rowsPerBatch;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// Counts what a merge sends to the database.
class _Writes extends QueryInterceptor {
  final List<int> batches = [];
  final List<String> single = [];
  // How many batches go through before one fails. Null lets all of them through.
  int? failAfter;

  int get inBatches => batches.fold(0, (sum, statements) => sum + statements);

  void clear() {
    batches.clear();
    single.clear();
  }

  @override
  Future<void> runBatched(QueryExecutor executor, BatchedStatements statements) {
    if (failAfter == batches.length) throw StateError("The device is full");
    batches.add(statements.arguments.length);
    return super.runBatched(executor, statements);
  }

  @override
  Future<void> runCustom(QueryExecutor executor, String statement, List<Object?> args) {
    single.add(statement);
    return super.runCustom(executor, statement, args);
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const int count = 2 * rowsPerBatch + 20;
  late FinanceDatabase local;
  late _Writes writes;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await loadTestSettings();
  });

  setUp(() async {
    writes = _Writes();
    local = global.database = FinanceDatabase(NativeDatabase.memory().interceptWith(writes), isMainDatabase: true);
    await local.customSelect("SELECT 1").get();
    writes.clear();
  });
  tearDown(() => local.close());

  // Another device with `count` transactions and bank rows, all changed on day `day`. Every tenth transaction, from
  // `day` on, has a tag, a person and a hidden hashtag, with their words in the note.
  Future<FinanceDatabase> otherDevice(int day) async {
    FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    DateTime time = DateTime(2030, 1, day);
    await db.batch((batch) {
      batch.insert(db.tags,
          TagsCompanion.insert(tagPk: const Value("tag"), name: "trip", order: 0, dateTimeModified: Value(time)));
      batch.insert(db.people,
          PeopleCompanion.insert(personPk: const Value("person"), name: "Dan", order: 0, dateTimeModified: Value(time)));
      for (int i = 0; i < count; i++) {
        batch.insert(
          db.transactions,
          TransactionsCompanion.insert(
            transactionPk: Value("t$i"),
            name: "Transaction $i of day $day",
            amount: -1.0 * i,
            note: i % 10 == day ? "Invented #trip @dan #lunch" : "",
            categoryFk: "1",
            exchangeRate: Value(day == 1 ? 4.9 : null),
            dateTimeModified: Value(time),
          ),
        );
        batch.insert(
          db.externalTransactions,
          ExternalTransactionsCompanion.insert(
            externalTransactionPk: "e$i",
            externalAccountFk: "account",
            status: ExternalRowStatus.booked,
            eventDate: time,
            sourceKinds: 1,
            primaryRowFk: "row$i",
            dateCreated: time,
            dateTimeModified: Value(time),
          ),
        );
        if (i % 10 != day) continue;
        batch.insert(db.transactionToTagLinks,
            TransactionToTagLinksCompanion.insert(transactionPk: Value("t$i"), tagPk: const Value("tag")));
        batch.insert(db.transactionToPersonLinks,
            TransactionToPersonLinksCompanion.insert(transactionPk: Value("t$i"), personPk: const Value("person")));
        batch.insert(
            db.transactionDismissedHashtags,
            TransactionDismissedHashtagsCompanion.insert(
                transactionPk: "t$i", kind: HashtagKind.tag, token: "lunch"));
      }
    });
    return db;
  }

  Future<List<Map<String, Object?>>> rowsOf(FinanceDatabase db, String table, String order) async => [
    for (QueryRow row in await db.customSelect("SELECT * FROM $table ORDER BY $order").get()) row.data,
  ];

  Future<void> expectSame(FinanceDatabase other) async {
    for (var (String table, String order) in [
      ("transactions", "transaction_pk"),
      ("external_transactions", "external_transaction_pk"),
      ("transaction_to_tag_links", "transaction_pk"),
      ("transaction_to_person_links", "transaction_pk"),
      ("transaction_dismissed_hashtags", "transaction_pk"),
    ]) {
      expect(await rowsOf(local, table, order), await rowsOf(other, table, order), reason: table);
    }
  }

  test('a large merge writes each new row and its version once, in small batches', () async {
    FinanceDatabase other = await otherDevice(1);
    List<String> lines = [];
    await runZoned(
      () => mergeSharedDatabase(local, other),
      zoneSpecification: ZoneSpecification(print: (_, _, _, line) => lines.add(line)),
    );
    await expectSame(other);

    // A transaction and a bank row, each with a version, and three links on every tenth transaction. The default
    // rows of the two databases come on top.
    expect(writes.inBatches, inInclusiveRange(4 * count, 4.5 * count));
    expect(writes.batches, everyElement(lessThanOrEqualTo(2 * rowsPerBatch)));
    expect(writes.single.where((statement) => statement.contains("INSERT")), isEmpty);
    expect(lines, isEmpty);
  });

  test('a large merge replaces the rows that it changes, with their tags, people and hidden hashtags', () async {
    await mergeSharedDatabase(local, await otherDevice(1));
    FinanceDatabase other = await otherDevice(2);
    await mergeSharedDatabase(local, other);
    await expectSame(other);
    // The rate that the newer version doesn't have is gone.
    expect((await local.getTransactionFromPk("t1")).exchangeRate, isNull);
  });

  test('a large merge that fails between two batches leaves everything as it was', () async {
    await mergeSharedDatabase(local, await otherDevice(1));
    Future<List<Object>> everything() async => [
      for (var (String table, String order) in [
        ("transactions", "transaction_pk"),
        ("external_transactions", "external_transaction_pk"),
        ("transaction_to_tag_links", "transaction_pk"),
        ("row_versions", "synced_table, row_pk"),
      ])
        await rowsOf(local, table, order),
    ];
    List<Object> before = await everything();
    FinanceDatabase other = await otherDevice(2);
    writes.clear();
    writes.failAfter = 2;
    await expectLater(mergeSharedDatabase(local, other), throwsStateError);
    expect(writes.batches, hasLength(2));
    writes.failAfter = null;
    expect(await everything(), before);

    // A change after the failure counts as one of this device, and the next merge brings the rest.
    await local.customStatement(
        "UPDATE transactions SET name = 'Changed here', date_time_modified = ? WHERE transaction_pk = 't5'",
        [DateTime(2030, 1, 3).millisecondsSinceEpoch ~/ 1000]);
    await mergeSharedDatabase(local, other);
    expect((await local.getTransactionFromPk("t5")).name, "Changed here");
    expect((await local.getTransactionFromPk("t6")).name, "Transaction 6 of day 2");
  });
}

import 'package:budget/database/tables.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<String> addTransaction(FinanceDatabase db, String name) async {
  await db.into(db.transactions).insert(TransactionsCompanion.insert(
        transactionPk: Value(name),
        name: name,
        amount: -1,
        note: "",
        categoryFk: "0",
      ));
  return name;
}

Future<String> addTag(FinanceDatabase db, String name) async {
  await db.createOrUpdateTag(
    Tag(
        tagPk: "-1",
        name: name,
        dateCreated: DateTime.now(),
        order: 0,
        archived: false),
    insert: true,
  );
  return (await db.select(db.tags).get())
      .firstWhere((tag) => tag.name == name)
      .tagPk;
}

Future<List<String>> transactionsMatching(
    FinanceDatabase db, SearchFilters filters) async {
  return (await (db.select(db.transactions)
            ..where((t) => db.onlyShowIfFollowsSearchFilters(t, filters,
                joinedWithSubcategoriesTable: null,
                joinedWithObjectiveLoans: null,
                joinedWithCategories: false,
                joinedWithBudgets: false,
                joinedWithObjectives: false)))
          .get())
      .map((t) => t.transactionPk)
      .toList()
    ..sort();
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // Deleting a transaction keeps a copy in the app's shared preferences.
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() {
    db = FinanceDatabase(NativeDatabase.memory());
    // createDeleteLog uses the app's global database.
    global.database = db;
  });
  tearDown(() => db.close());

  test('links tags to transactions and filters by them', () async {
    String groceries = await addTag(db, "groceries");
    String work = await addTag(db, "work");
    await addTransaction(db, "a");
    await addTransaction(db, "b");
    await addTransaction(db, "c");
    await db.setTransactionTags("a", [groceries]);
    await db.setTransactionTags("b", [groceries, work, work]);

    expect(await db.getTagPksOfTransaction("b"),
        unorderedEquals([groceries, work]));
    expect(await transactionsMatching(db, SearchFilters(tagPks: [work])),
        ["b"]);
    expect(await transactionsMatching(db, SearchFilters(tagPks: [groceries])),
        ["a", "b"]);
    expect(await transactionsMatching(db, SearchFilters()), ["a", "b", "c"]);

    AllTags allTags = await db.watchAllTagsIndexed().first;
    expect(allTags.forTransaction("a").map((tag) => tag.name), ["groceries"]);
    expect(allTags.forTransaction("c"), isEmpty);
  });

  test('a new tag or person comes back as itself after a deletion left a gap in the order', () async {
    for (LabelKind kind in LabelKind.values) {
      LabelStore store = labelSpecOf(kind).store;
      Future<Label> create(String name) => insertLabel(db, kind, store.draft(name));
      Label a = await create("A");
      await create("B");
      await create("C");
      await deleteLabel(db, kind, a);
      Label d = await create("D");
      expect(d.name, "D");
      expect((await store.getAll()).map((l) => (l.name, l.order)), [("B", 1), ("C", 2), ("D", 3)]);
      expect((await store.getAll()).last.pk, d.pk);
    }
  });

  test('deleting a tag or a transaction removes its links', () async {
    String groceries = await addTag(db, "groceries");
    String work = await addTag(db, "work");
    await addTransaction(db, "a");
    await addTransaction(db, "b");
    await db.setTransactionTags("a", [groceries, work]);
    await db.setTransactionTags("b", [work]);

    await db.deleteTag(work);
    expect(await db.getTagPksOfTransaction("a"), [groceries]);
    expect(await db.getTagPksOfTransaction("b"), isEmpty);
    List<DeleteLog> logs = await db.select(db.deleteLogs).get();
    expect(logs.map((log) => [log.type, log.entryPk]), [
      [DeleteLogType.Tag, work]
    ]);

    await db.deleteTransaction("a");
    expect(await db.select(db.transactionToTagLinks).get(), isEmpty);
  });

  test('sync merges tags and replaces the tags of updated transactions',
      () async {
    String local = await addTag(db, "local");
    await addTransaction(db, "a");
    await db.setTransactionTags("a", [local]);
    Transaction remoteTransaction = (await db.select(db.transactions).get())
        .single
        .copyWith(name: "a from another device");
    Tag remoteTag = Tag(
        tagPk: "remote",
        name: "remote",
        dateCreated: DateTime(2026),
        dateTimeModified: DateTime(2026),
        order: 1,
        archived: false);

    await db.processSyncLogs([
      SyncLog(
        updateLogType: UpdateLogType.Tag,
        pk: remoteTag.tagPk,
        itemToUpdate: remoteTag,
        transactionDateTime: remoteTag.dateTimeModified,
      ),
      SyncLog(
        updateLogType: UpdateLogType.Transaction,
        pk: "a",
        itemToUpdate: remoteTransaction,
        transactionDateTime: DateTime.now(),
        tagPks: ["remote", "missing"],
      ),
    ]);

    // The link to a tag that never arrived is dropped once the merge ends.
    expect(await db.getTagPksOfTransaction("a"), ["remote"]);

    await db.processSyncLogs([
      SyncLog(
        deleteLogType: DeleteLogType.Tag,
        pk: "remote",
        transactionDateTime: DateTime.now(),
      ),
    ]);
    expect(
        (await db.select(db.tags).get()).map((tag) => tag.tagPk), [local]);
    expect(await db.getTagPksOfTransaction("a"), isEmpty);
  });
}

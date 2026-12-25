import 'dart:io';

import 'package:budget/database/placeholderTransaction.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' show Database, sqlite3;

import 'helpers/sync_harness.dart';
import 'helpers/throwaway_database.dart';
import 'helpers/widget_harness.dart';

// A transaction stored under the key of unsaved transactions gets a key of its own when its database
// opens, with everything that names it. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;
  final DateTime march3 = DateTime(2026, 3, 3, 18, 20);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });
  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    folder = Directory.systemTemp.createTempSync('cashcaval-placeholder');
  });
  tearDown(() => folder.deleteSync(recursive: true));

  FinanceDatabase open(String name) {
    FinanceDatabase db = FinanceDatabase(throwawayDatabase(File('${folder.path}/$name.sqlite')));
    global.database = db;
    return db;
  }

  Future<void> basics(FinanceDatabase db) async {
    await db.into(db.wallets).insert(WalletsCompanion.insert(
        walletPk: Value("card"), name: "Card", order: 0, currency: Value("ron")));
    await db.into(db.categories).insert(
        CategoriesCompanion.insert(categoryPk: Value("food"), name: "Food", order: 0));
  }

  Future<void> row(FinanceDatabase db, String pk,
          {String? composite,
          double amount = 10,
          String? linkedTo,
          String? pairedWith,
          DateTime? modified}) =>
      db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value(pk),
            name: composite == null ? pk : "$pk of $composite",
            amount: amount,
            note: "",
            categoryFk: "food",
            walletFk: Value("card"),
            dateCreated: Value(march3),
            dateTimeModified: Value(modified ?? march3),
            income: Value(amount > 0),
            compositeFk: Value(composite),
            compositeOrder: Value(composite == null ? null : 0),
            linkedTransactionFk: Value(linkedTo),
            linkType: Value(linkedTo == null ? null : TransactionLinkType.refund),
            pairedTransactionFk: Value(pairedWith),
          ));

  // Stores the receipt `pk` as 7.1.0 did for a new refund: one item under the placeholder.
  Future<void> refund(FinanceDatabase db, String pk, {DateTime? modified}) async {
    await db.into(db.compositeTransactions).insert(CompositeTransactionsCompanion.insert(
        compositePk: Value(pk), name: pk, dateTimeModified: Value(modified ?? march3)));
    await row(db, unsavedTransactionPk, composite: pk, modified: modified);
    await row(db, "$pk-other", composite: pk, modified: modified);
  }

  Future<List<String>> keysOf(FinanceDatabase db, String composite) async =>
      [for (Transaction t in await itemsOf(db, composite)) t.transactionPk];

  // Every row that the move touches, in a stable form.
  Future<Map<String, List<String>>> contents(FinanceDatabase db) async => {
        for (String table in [
          "transactions",
          "transaction_to_tag_links",
          "transaction_to_person_links",
          "transaction_dismissed_hashtags",
          "pinned_transactions",
          "external_match_decisions",
          "external_matches",
          "delete_logs",
        ])
          table: [
            for (QueryRow r in await db.customSelect("SELECT * FROM $table").get())
              r.data.toString()
          ]..sort(),
      };

  // A plain transaction under the placeholder that everything points to.
  Future<void> named(FinanceDatabase db) async {
    await basics(db);
    await row(db, unsavedTransactionPk, amount: -10);
    await row(db, "back", linkedTo: unsavedTransactionPk);
    await row(db, "leg", pairedWith: unsavedTransactionPk);
    await db.into(db.transactionToTagLinks).insert(TransactionToTagLinksCompanion.insert(
        transactionPk: Value(unsavedTransactionPk), tagPk: Value("trip")));
    await db.into(db.transactionToPersonLinks).insert(TransactionToPersonLinksCompanion.insert(
        transactionPk: Value(unsavedTransactionPk), personPk: Value("dan")));
    await db.into(db.transactionDismissedHashtags).insert(
        TransactionDismissedHashtagsCompanion.insert(
            transactionPk: unsavedTransactionPk, kind: HashtagKind.tag, token: "sale"));
    await db.into(db.pinnedTransactions).insert(PinnedTransactionsCompanion.insert(
        transactionPk: unsavedTransactionPk, order: 0, dateTimeModified: Value(march3)));
    const CashcavalEntryRef ref = CashcavalEntryRef(transactionPk: unsavedTransactionPk);
    await db.into(db.externalMatchDecisions).insert(ExternalMatchDecisionsCompanion.insert(
        externalTransactionFk: "e1",
        externalAccountFk: "a",
        kind: ExternalDecisionKind.values.first,
        entryRef: Value(ref),
        rejectedEntryRefs: Value(["t:other"]),
        dateTimeModified: Value(march3)));
    await db.into(db.externalMatches).insert(ExternalMatchesCompanion.insert(
        externalTransactionFk: "e2",
        externalAccountFk: "a",
        kind: ExternalMatchKind.values.first,
        entryRefs: Value(["t:-1", "t:-10"]),
        dateTimeModified: Value(march3)));
  }

  test('everything that names the row follows it to its new key', () async {
    FinanceDatabase db = open("a");
    await named(db);
    await db.close();
    db = open("a");
    expect(await db.tryGetTransactionFromPk(unsavedTransactionPk), isNull);
    Transaction moved = (await db.select(db.transactions).get()).singleWhere((t) => t.amount == -10);
    String key = moved.transactionPk;
    expect(moved.dateTimeModified, march3);
    DateTime later = march3.add(const Duration(seconds: 1));
    Transaction back = (await db.tryGetTransactionFromPk("back"))!;
    expect([back.linkedTransactionFk, back.dateTimeModified], [key, later]);
    expect((await db.tryGetTransactionFromPk("leg"))!.pairedTransactionFk, key);
    expect(await db.getTagPksOfTransaction(key), ["trip"]);
    expect(await db.getPersonPksOfTransaction(key), ["dan"]);
    expect((await db.select(db.transactionDismissedHashtags).getSingle()).transactionPk, key);
    expect((await db.select(db.pinnedTransactions).getSingle()).transactionPk, key);
    ExternalMatchDecision decision = await db.select(db.externalMatchDecisions).getSingle();
    expect([decision.entryRef, decision.rejectedEntryRefs, decision.dateTimeModified],
        [CashcavalEntryRef(transactionPk: key), ["t:other"], later]);
    ExternalMatch match = await db.select(db.externalMatches).getSingle();
    expect([match.entryRef, match.entryRefs], [null, ["t:$key", "t:-10"]]);
    DeleteLog log = (await db.getAllDeleteLogs()).single;
    expect([log.entryPk, log.type, log.dateTimeModified],
        [unsavedTransactionPk, DeleteLogType.Transaction, later]);
    expect(await db.watchAllTransactionDeleteActivityLog().first, isEmpty,
        reason: "the user deleted nothing");

    Map<String, List<String>> once = await contents(db);
    await db.close();
    db = open("a");
    expect(await contents(db), once, reason: "the next start changes nothing");
    await db.close();
  });

  // Copies the database `from`, as another device or another run has it.
  void copy(String from, String to) =>
      File('${folder.path}/$from.sqlite').copySync('${folder.path}/$to.sqlite');

  void execute(String name, String sql) {
    Database raw = sqlite3.open('${folder.path}/$name.sqlite');
    raw.execute(sql);
    raw.close();
  }

  test('two devices come to the same rows on their own, also when one was cut off', () async {
    FinanceDatabase seed = open("seed");
    await named(seed);
    await seed.close();
    copy("seed", "a");
    FinanceDatabase a = open("a");
    Map<String, List<String>> expected = await contents(a);
    await a.close();

    // Each trigger fails one of the statements, in the order they run.
    for (String event in [
      "UPDATE OF linked_transaction_fk ON transactions",
      "UPDATE OF paired_transaction_fk ON transactions",
      "UPDATE ON transaction_to_tag_links",
      "UPDATE ON transaction_to_person_links",
      "UPDATE ON transaction_dismissed_hashtags",
      "UPDATE ON pinned_transactions",
      "UPDATE ON external_match_decisions",
      "UPDATE ON external_matches",
      "INSERT ON delete_logs",
      "UPDATE OF transaction_pk ON transactions",
    ]) {
      copy("seed", "b");
      execute("b", "CREATE TRIGGER cut_off BEFORE $event BEGIN SELECT RAISE(ABORT, 'cut off'); END");
      FinanceDatabase b = open("b");
      expect(await b.tryGetTransactionFromPk(unsavedTransactionPk), isNotNull, reason: event);
      await b.close();
      execute("b", "DROP TRIGGER cut_off");
      b = open("b");
      expect(await contents(b), expected, reason: event);
      await b.close();
    }
  });

  group('a sync', () {
    late FakeRemote remote;
    DateTime now = DateTime(2026, 12, 1);
    setUp(() => remote = FakeRemote(() => now));

    Future<void> sync(Device device) async {
      now = now.add(const Duration(minutes: 1));
      await device.sync(remote, clock: () => now);
    }

    // Closes the device and opens it again, as the start after an update does.
    Future<Device> restart(Device device) async {
      await device.db.close();
      return Device(device.name, folder);
    }

    Future<void> expectReceipts(Device device, List<String> receipts) async {
      List<Transaction> rows = await device.db.select(device.db.transactions).get();
      expect(rows, hasLength(receipts.length * 2), reason: device.name);
      for (String pk in receipts) {
        expect(await itemsOf(device.db, pk), hasLength(2), reason: "$pk on ${device.name}");
      }
    }

    test('keeps the items that two devices each stored under the placeholder', () async {
      Device a = Device("a", folder), b = Device("b", folder);
      await basics(a.db);
      await sync(a);
      await sync(b);
      await refund(a.db, "r1", modified: DateTime(2026, 4, 2));
      await refund(b.db, "r2", modified: DateTime(2026, 4, 1));
      a = await restart(a);
      b = await restart(b);
      for (Device device in [a, b, a]) {
        await sync(device);
      }
      await expectReceipts(a, ["r1", "r2"]);
      await expectReceipts(b, ["r1", "r2"]);
      await a.db.close();
      await b.db.close();
    });

    test('keeps an item of another device that only the shared copy holds', () async {
      Device a = Device("a", folder), b = Device("b", folder);
      await basics(b.db);
      await refund(b.db, "r2", modified: DateTime(2026, 4, 1));
      await sync(b);
      await basics(a.db);
      await refund(a.db, "r1", modified: DateTime(2026, 4, 2));
      a = await restart(a);
      await sync(a);
      await expectReceipts(a, ["r1", "r2"]);
      // The other device has not updated yet. It gets the new keys and drops the placeholder.
      await sync(b);
      await expectReceipts(b, ["r1", "r2"]);
      expect(await b.db.tryGetTransactionFromPk(unsavedTransactionPk), isNull);
      await a.db.close();
      await b.db.close();
    });

    test('an edit after the move wins over a device that moves the same row later', () async {
      Device a = Device("a", folder), b = Device("b", folder);
      await basics(a.db);
      await refund(a.db, "r1");
      await sync(a);
      await sync(b);
      a = await restart(a);
      Transaction moved =
          (await itemsOf(a.db, "r1")).singleWhere((t) => t.transactionPk != "r1-other");
      global.database = a.db;
      await a.db.createOrUpdateTransaction(moved.copyWith(name: "Edited"));
      b = await restart(b);
      for (Device device in [b, a, b]) {
        await sync(device);
      }
      for (Device device in [a, b]) {
        await expectReceipts(device, ["r1"]);
        expect((await device.db.tryGetTransactionFromPk(moved.transactionPk))!.name, "Edited");
        await device.db.close();
      }
    });
  });

  test('an older version of the row that comes back does not replace the moved one', () async {
    FinanceDatabase db = open("a");
    await basics(db);
    await refund(db, "r1");
    await db.close();
    db = open("a");
    String key = (await keysOf(db, "r1")).firstWhere((pk) => pk != "r1-other");
    await db.createOrUpdateTransaction(
        (await db.tryGetTransactionFromPk(key))!.copyWith(name: "Edited"));
    await db.setTransactionTags(key, ["trip"]);
    await row(db, unsavedTransactionPk, composite: "r1");
    await db.close();
    db = open("a");
    expect(await keysOf(db, "r1"), unorderedEquals([key, "r1-other"]));
    expect((await db.tryGetTransactionFromPk(key))!.name, "Edited");
    expect(await db.getTagPksOfTransaction(key), ["trip"]);

    // A newer one does.
    await row(db, unsavedTransactionPk, composite: "r1", modified: DateTime(2100));
    await db.close();
    db = open("a");
    expect(await keysOf(db, "r1"), unorderedEquals([key, "r1-other"]));
    expect((await db.tryGetTransactionFromPk(key))!.name, "-1 of r1");
    await db.close();
  });
}

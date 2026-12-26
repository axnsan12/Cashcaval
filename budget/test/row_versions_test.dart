import 'dart:io';
import 'dart:math';

import 'package:budget/database/initializeDefaultDatabase.dart';
import 'package:budget/database/rowVersions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart' show addAssociatedTitles;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/sharedSync.dart';
import 'package:budget/struct/syncRegistry.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart' show updatePredictableKey;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' show OpenMode, sqlite3;

import 'generated_migrations/schema.dart';
import 'helpers/passing_time.dart';
import 'helpers/sync_harness.dart';
import 'helpers/throwaway_database.dart';
import 'helpers/widget_harness.dart';

// Row versions and the merge that goes by them (docs/features/storage.md §5.1, §5.2). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;
  int files = 0;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });
  setUp(() => folder = Directory.systemTemp.createTempSync('cashcaval-versions'));
  tearDown(() {
    // A failed test can leave a database open, and Windows keeps open files.
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      print("Could not remove ${folder.path}: $e");
    }
  });

  DateTime at(int minute) => DateTime(2026, 1, 1, 9, minute);
  int secondsOf(DateTime time) => time.millisecondsSinceEpoch ~/ 1000;

  Future<RowVersion?> versionOf(Device d, String table, String pk) async =>
      (await readRowVersions(d.db))[table]?[pk];

  group("the triggers", () {
    // Writes a row with only its key, its modification time and a value for each column that needs one.
    Future<void> write(Device d, SyncedTable table, DateTime modified) async {
      List<QueryRow> columns =
          await d.db.customSelect('PRAGMA table_info("${table.name}")').get();
      Map<String, Object?> row = {
        for (QueryRow column in columns)
          if (column.read<String>("name") == table.primaryKey)
            table.primaryKey: "k"
          else if (column.read<String>("name") == "date_time_modified")
            "date_time_modified": secondsOf(modified)
          else if (column.read<int>("notnull") == 1 && column.data["dflt_value"] == null)
            column.read<String>("name"): column.read<String>("type") == "TEXT" ? "" : 0,
      };
      await insertRawRows(d.db, table.name, [row]);
    }

    test("version each change and deletion of every synced table", () async {
      Device a = Device("a", folder);
      global.database = a.db;
      DateTime now() => DateTime.now();
      for (SyncedTable table in syncedTables) {
        RowVersion? last;
        Future<void> expectNewer(String after, {bool deleted = false}) async {
          RowVersion? version = await versionOf(a, table.name, "k");
          expect(version, isNotNull, reason: "${table.name} after $after");
          expect(version!.deleted, deleted, reason: "${table.name} after $after");
          if (last != null) {
            expect(version > last!, isTrue, reason: "${table.name} after $after: $last, $version");
          }
          last = version;
        }

        await write(a, table, now());
        await expectNewer("an insert");
        await a.db.customStatement(
            "UPDATE ${table.name} SET date_time_modified = ?", [secondsOf(now())]);
        await expectNewer("an update");
        await write(a, table, now());
        await expectNewer("a replace");
        await a.db.createDeleteLog(DeleteLogType.values[table.deleteLogType], "k");
        await a.db.customStatement("DELETE FROM ${table.name}");
        await expectNewer("a deletion", deleted: true);
        await write(a, table, now());
        await expectNewer("a restored row");
      }
      await a.db.close();
    });

    // The time lies ahead, because a write counts as made now only for a few seconds after its time.
    test("mark what this run of the app writes", () async {
      Device a = Device("a", folder), b = Device("b", folder);
      DateTime soon = DateTime.now().add(const Duration(hours: 1));
      for (Device d in [a, b]) {
        await d.addTransaction("t1", soon);
        await d.addTransaction("t2", soon);
      }
      String origin = (await versionOf(a, "transactions", "t1"))!.origin;
      expect(origin, isNotEmpty);
      expect((await versionOf(a, "transactions", "t2"))!.origin, origin);
      expect((await versionOf(b, "transactions", "t1"))!.origin, isNot(origin));
      await a.db.close();
      await b.db.close();
    });

    test("take the time of a new row as it is", () async {
      Device a = Device("a", folder);
      await a.addTransaction("t1", at(1));
      RowVersion version = (await versionOf(a, "transactions", "t1"))!;
      expect((version.changedAt, version.origin), (at(1).millisecondsSinceEpoch, ""));
      await a.addTransaction("t1", at(5));
      expect((await versionOf(a, "transactions", "t1"))!.changedAt, at(5).millisecondsSinceEpoch);
      await a.db.close();
    });

    // An import takes the time once and can write its last row long after that.
    test("count a change whose time was taken long before the write", () async {
      Device a = Device("a", folder);
      await a.addTransaction("t1", DateTime.now(), name: "first");
      RowVersion last = (await versionOf(a, "transactions", "t1"))!;
      Future<void> expectNewer(String after) async {
        RowVersion version = (await versionOf(a, "transactions", "t1"))!;
        expect(version > last, isTrue, reason: "after $after: $last, $version");
        last = version;
      }

      await a.addTransaction("t1", DateTime.now().subtract(const Duration(seconds: 30)),
          name: "late");
      await expectNewer("a late write");
      await a.db.customStatement("UPDATE transactions SET unit_price = 1");
      await expectNewer("a write that leaves the time alone");
      await a.db.close();
    });

    test("put a row back to its default when the app writes it with the oldest time", () async {
      Device a = Device("a", folder);
      await a.addTransaction("t1", DateTime.now(), name: "from the demo");
      await a.addTransaction("t1", DateTime(0), name: "default");
      RowVersion version = (await versionOf(a, "transactions", "t1"))!;
      expect((version.changedAt, version.origin), (DateTime(0).millisecondsSinceEpoch, ""));
      await a.addTransaction("t1", DateTime.now(), name: "changed");
      expect((await versionOf(a, "transactions", "t1"))! > version, isTrue);
      await a.db.close();
    });

    test("leave a deleted row deleted when the app writes it with a fixed old time", () async {
      Device a = Device("a", folder);
      await a.addTransaction("t1", DateTime(0));
      await a.deleteTransaction("t1");
      await a.addTransaction("t1", DateTime(0));
      expect((await versionOf(a, "transactions", "t1"))!.deleted, isTrue);
      await a.db.close();
    });

    test("never reach a copy of the file", () async {
      Device a = Device("a", folder);
      await a.addTransaction("t1", DateTime.now());
      String path = '${folder.path}/copy.sqlite';
      await a.db.customStatement('VACUUM INTO ?', [path]);
      await a.db.close();
      for (String file in [path, '${folder.path}/a.sqlite']) {
        var copy = sqlite3.open(file, mode: OpenMode.readOnly);
        expect(copy.select("SELECT name FROM sqlite_master WHERE type = 'trigger'"), isEmpty);
        expect(copy.select("SELECT row_pk FROM row_versions"), hasLength(1));
        copy.close();
      }
    });

    test("work again after a merge, and after one that failed", () async {
      Device a = Device("a", folder), b = Device("b", folder);
      await a.addTransaction("t1", at(1));
      await b.addTransaction("t2", at(1));
      await mergeSharedDatabase(a.db, b.db);
      await expectLater(
        a.db.transaction(() async {
          await pauseRowVersionTriggers(a.db, true);
          throw "stopped";
        }),
        throwsA("stopped"),
      );
      await a.addTransaction("t3", DateTime.now());
      expect(await versionOf(a, "transactions", "t3"), isNotNull);
      await a.db.close();
      await b.db.close();
    });
  });

  // Every synced row of a device, without its modification time.
  Future<Map<String, String>> content(Device d) async => {
        for (SyncedTable t in syncedTables)
          for (QueryRow r in await d.db.customSelect('SELECT * FROM ${t.name}').get())
            "${t.name} ${r.data[t.primaryKey]}":
                (Map.of(r.data)..remove("date_time_modified")).toString(),
      };

  // Every device publishes its data, then merges what the others published, as without a lock. Returns whether
  // anything changed.
  Future<bool> exchange(List<Device> devices) async {
    Map<Device, File> published = {};
    for (Device d in devices) {
      File file = File('${folder.path}/published-${files++}.sqlite');
      await d.db.customStatement('VACUUM INTO ?', [file.path]);
      published[d] = file;
    }
    bool changed = false;
    for (Device d in devices) {
      global.database = d.db;
      for (Device other in devices.where((other) => other != d)) {
        File copy = published[other]!.copySync('${folder.path}/read-${files++}.sqlite');
        FinanceDatabase shared = FinanceDatabase(throwawayDatabase(copy));
        MergeResult merge = await mergeSharedDatabase(d.db, shared);
        await shared.close();
        changed = merge.appliedChanges > 0 || changed;
      }
      changed = await repairComposites(d.db) || changed;
      changed = await repairLinks(d.db) || changed;
      changed = await repairTransactionCurrencies(d.db) || changed;
      changed = await repairExternalAccounts(d.db) || changed;
    }
    return changed;
  }

  // Exchanges until nothing changes, and expects the same data everywhere. The first exchange brings the changes
  // and starts repairs on every device, each at its own time. The second one settles the repairs.
  Future<void> expectSame(List<Device> devices) async {
    int rounds = 0;
    while (await exchange(devices)) {
      expect(++rounds, lessThanOrEqualTo(2), reason: "the devices don't settle");
    }
    Map<String, String> first = await content(devices.first);
    for (Device d in devices.skip(1)) {
      expect(await content(d), first, reason: "${d.name} differs");
    }
  }

  group("two devices without a lock", () {
    late Device a, b;
    setUp(() {
      a = Device("a", folder);
      b = Device("b", folder);
    });
    tearDown(() async {
      await a.db.close();
      await b.db.close();
    });

    test("agree on two versions of the same second", () async {
      await a.addTransaction("t1", at(1), name: "from a");
      await b.addTransaction("t1", at(1), name: "from b");
      await expectSame([a, b]);
    });

    test("agree on a row that one deleted in the second in which it changed", () async {
      await a.addTransaction("t1", DateTime.now());
      await exchange([a, b]);
      await b.deleteTransaction("t1");
      await expectSame([a, b]);
      expect(await a.transactionNames(), isEmpty);
    });

    test("keep a change made after seeing one from a clock that is ahead", () async {
      await a.addTransaction("t1", DateTime.now().add(const Duration(hours: 1)), name: "ahead");
      await exchange([a, b]);
      expect(await b.transactionNames(), {"t1": "ahead"});
      await b.addTransaction("t1", DateTime.now(), name: "later");
      await expectSame([a, b]);
      expect(await a.transactionNames(), {"t1": "later"});
    });

    // A cleanup leaves the modification time alone, because every device makes it by itself.
    for ((String, Duration) clock in [
      ("", Duration.zero),
      (" on a device whose clock is behind", const Duration(days: -1)),
    ]) {
      test("keep a change${clock.$1} that a later cleanup on the other device hasn't seen", () async {
        DateTime before = DateTime.now().subtract(const Duration(hours: 1));
        await a.addTransaction("t1", before, name: "old name");
        await a.db.customStatement("UPDATE transactions SET quantity = 2");
        await exchange([a, b]);

        await a.addTransaction("t1", DateTime.now().add(clock.$2), name: "renamed");
        await a.db.customStatement("UPDATE transactions SET quantity = 2");
        await letTimePass([a.db, b.db]);
        await b.db.releaseLeftoverItems();
        expect((await b.db.tryGetTransactionFromPk("t1"))!.quantity, isNull);
        await expectSame([a, b]);
        expect(await a.transactionNames(), {"t1": "renamed"});
        expect(await b.transactionNames(), {"t1": "renamed"});
      });
    }

    test("don't hand each other a cleanup that both made", () async {
      await a.addTransaction("t1", at(1));
      await a.db.customStatement("UPDATE transactions SET quantity = 2");
      await exchange([a, b]);
      for (Device d in [a, b]) {
        await d.db.releaseLeftoverItems();
        await letTimePass([a.db, b.db]);
      }
      expect(await exchange([a, b]), isFalse);
      expect((await b.db.tryGetTransactionFromPk("t1"))!.quantity, isNull);
    });

    test("keep a change that a repair of the original amount on the other device hasn't seen", () async {
      await a.addTransaction("t1", at(1), name: "old name");
      await exchange([a, b]);
      await a.addTransaction("t1", at(5), name: "renamed");
      // Only one of the three columns, as after a change by other code.
      await b.db.customStatement("UPDATE transactions SET original_currency = 'eur'");
      expect(await repairTransactionCurrencies(b.db), isTrue);
      expect((await b.db.getTransactionFromPk("t1")).originalCurrency, isNull);
      await expectSame([a, b]);
      expect(await b.transactionNames(), {"t1": "renamed"});
    });

    test("keep a change that a cleanup right after the last one hasn't seen", () async {
      await a.addTransaction("t1", DateTime.now(), name: "old name");
      await exchange([a, b]);
      await letTimePass([a.db, b.db], by: const Duration(seconds: 1));
      await a.addTransaction("t1", DateTime.now(), name: "renamed");
      await letTimePass([a.db, b.db], by: const Duration(seconds: 1));
      await b.db.customStatement("UPDATE transactions SET unit_price = 1");
      await expectSame([a, b]);
      expect(await b.transactionNames(), {"t1": "renamed"});
    });

    test("keep a renamed default category when a new device brings its own", () async {
      Future<void> put(Device d, String name, DateTime modified) => d.db
          .into(d.db.categories)
          .insert(
              CategoriesCompanion.insert(
                  categoryPk: Value("1"), name: name, order: 0, dateTimeModified: Value(modified)),
              mode: InsertMode.insertOrReplace);
      await put(a, "Dining", DateTime(0));
      await put(a, "Restaurants", DateTime.now());
      await letTimePass([a.db]);
      await put(b, "Dining", DateTime(0));
      await expectSame([a, b]);
      expect((await b.db.select(b.db.categories).get()).single.name, "Restaurants");
    });

    test("keep a change made while the merge runs", () async {
      await a.addTransaction("t1", at(1), name: "old");
      await b.addTransaction("t1", at(5), name: "from b");
      await mergeSharedDatabase(a.db, b.db,
          beforeApplying: (_) => a.addTransaction("t1", DateTime.now(), name: "just now"));
      expect(await a.transactionNames(), {"t1": "just now"});
      expect(await hasUnsentVersions(a.db), isTrue);
      await expectSame([a, b]);
      expect(await b.transactionNames(), {"t1": "just now"});
    });

    test("keep the version that a merge received, and don't hand it back", () async {
      // The change is still fresh when b merges it.
      await a.addTransaction("t1", DateTime.now());
      await a.deleteTransaction("t2");
      await mergeSharedDatabase(b.db, a.db);
      for (String pk in ["t1", "t2"]) {
        RowVersion original = (await versionOf(a, "transactions", pk))!;
        expect((await versionOf(b, "transactions", pk))!.compareTo(original), 0, reason: pk);
      }
      expect(await hasUnsentVersions(b.db), isFalse);
      for ((Device, Device) pair in [(a, b), (b, a)]) {
        expect((await mergeSharedDatabase(pair.$1.db, pair.$2.db)).appliedChanges, 0);
      }
    });

    test("bring a restored backup up to date by its versions", () async {
      for (String pk in ["edited", "deleted", "kept"]) {
        await a.addTransaction(pk, DateTime.now());
      }
      await a.db.customStatement('VACUUM INTO ?', ['${folder.path}/restored.sqlite']);
      Map<String, RowVersion> backedUp = (await readRowVersions(a.db))["transactions"]!;
      // Both changes can fall into the second of the backup.
      await a.addTransaction("edited", DateTime.now(), name: "after the backup");
      await a.deleteTransaction("deleted");

      Device restored = Device("restored", folder);
      Map<String, RowVersion> versions = (await readRowVersions(restored.db))["transactions"]!;
      expect(versions.keys, unorderedEquals(backedUp.keys));
      for (String pk in versions.keys) {
        expect(versions[pk]!.compareTo(backedUp[pk]!), 0, reason: pk);
      }
      await expectSame([restored, a]);
      expect(await restored.transactionNames(), {"edited": "after the backup", "kept": "kept"});
      await restored.db.close();
    });

    test("bring a new device the rows that came back in the second of their deletion", () async {
      // Saving a transaction with a known title deletes the title and adds it again. The older app stored both in
      // whole seconds.
      final older = await SchemaVerifier(GeneratedHelper()).schemaAt(1009);
      older.rawDatabase.execute(
        "INSERT INTO associated_titles (associated_title_pk, category_fk, title, date_created, "
        "date_time_modified, \"order\", is_exact_match) VALUES ('title', '1', 'Coffee', 0, ?, 0, 0)",
        [secondsOf(at(1))],
      );
      older.rawDatabase.execute(
        "INSERT INTO delete_logs (delete_log_pk, entry_pk, type, date_time_modified) VALUES ('l', 'title', ?, ?)",
        [DeleteLogType.TransactionAssociatedTitle.index, secondsOf(at(1))],
      );
      older.rawDatabase.execute('PRAGMA user_version = 1009');
      older.rawDatabase.execute('VACUUM INTO ?', ['${folder.path}/updated.sqlite']);
      older.rawDatabase.close();
      Device updated = Device("updated", folder);
      await expectSame([updated, a]);
      expect((await a.db.select(a.db.associatedTitles).get()).map((t) => t.title), ["Coffee"]);
      await updated.db.close();
    });

    test("agree on a row that one deleted and one changed in the same second before the update", () async {
      // Each file has only its own side: a row without a log, or a log without a row.
      Future<Device> updated(String name, String sql, List<Object?> values) async {
        final older = await SchemaVerifier(GeneratedHelper()).schemaAt(1009);
        older.rawDatabase.execute(sql, values);
        older.rawDatabase.execute('PRAGMA user_version = 1009');
        older.rawDatabase.execute('VACUUM INTO ?', ['${folder.path}/$name.sqlite']);
        older.rawDatabase.close();
        return Device(name, folder);
      }

      Device changed = await updated(
          "changed",
          "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, date_created, "
              "date_time_modified) VALUES ('t1', 'changed', -1, '', '0', 0, ?)",
          [secondsOf(at(1))]);
      Device deleted = await updated(
          "deleted",
          "INSERT INTO delete_logs (delete_log_pk, entry_pk, type, date_time_modified) VALUES ('l', 't1', ?, ?)",
          [DeleteLogType.Transaction.index, secondsOf(at(1))]);
      await expectSame([changed, deleted]);
      expect(await changed.transactionNames(), isEmpty);
      await changed.db.close();
      await deleted.db.close();
    });

    test("agree on a title that was used twice within a second", () async {
      await loadTestSettings({"autoAddAssociatedTitles": true});
      global.database = a.db;
      await createDefaultCategories();
      TransactionCategory dining = (await a.db.getCategoryInstanceOrNull("1"))!;
      for (String title in ["Coffee", "Tea", "Juice"]) {
        await addAssociatedTitles(title, dining);
      }
      await exchange([a, b]);
      Future<List<String>> titles(Device d) async => [
            for (TransactionAssociatedTitle t in await (d.db.select(d.db.associatedTitles)
                  ..orderBy([(t) => OrderingTerm.asc(t.order)]))
                .get())
              t.title
          ];
      expect(await titles(b), ["Coffee", "Tea", "Juice"]);

      // Each use moves the title to the last place, by deleting it and adding it again.
      global.database = a.db;
      await addAssociatedTitles("Coffee", dining);
      await addAssociatedTitles("Tea", dining);
      await addAssociatedTitles("Coffee", dining);
      expect(await titles(a), ["Juice", "Tea", "Coffee"]);
      await expectSame([a, b]);
      expect(await titles(b), ["Juice", "Tea", "Coffee"]);
    });

    test("compare an imported Cashew file by its modification times", () async {
      final cashew = await SchemaVerifier(GeneratedHelper()).schemaAt(newestCashewSchemaVersion);
      for ((String, String, DateTime) row in [
        ("older", "from Cashew", at(1)),
        ("newer", "from Cashew", at(9)),
        ("only", "from Cashew", at(1)),
        ("deleted", "from Cashew", at(1)),
      ]) {
        cashew.rawDatabase.execute(
          "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, date_created, "
          "date_time_modified) VALUES (?, ?, -1, '', '0', 0, ?)",
          [row.$1, row.$2, secondsOf(row.$3)],
        );
      }
      cashew.rawDatabase.execute('PRAGMA user_version = $newestCashewSchemaVersion');
      cashew.rawDatabase.execute('VACUUM INTO ?', ['${folder.path}/imported.sqlite']);
      cashew.rawDatabase.close();
      Device imported = Device("imported", folder);
      for (String pk in ["older", "newer", "deleted"]) {
        await a.addTransaction(pk, at(5), name: "from a");
      }
      await a.deleteTransaction("deleted");
      await expectSame([imported, a]);
      expect(await a.transactionNames(),
          {"older": "from a", "newer": "from Cashew", "only": "from Cashew"});
      await imported.db.close();
    });

    test("take the next occurrence that both created as one transaction", () async {
      String next = updatePredictableKey("rent");
      await a.addTransaction(next, DateTime.now(), name: "Rent, paid on a");
      await b.addTransaction(next, DateTime.now(), name: "Rent, paid on b");
      await expectSame([a, b]);
      expect((await a.transactionNames()).keys, [next]);
    });

    for (bool seen in [true, false]) {
      test("bring back an occurrence that was undone and paid again"
          "${seen ? ", after the other device saw the undo" : ""}", () async {
        String next = updatePredictableKey("rent");
        await a.addTransaction(next, DateTime.now(), name: "first");
        await exchange([a, b]);
        await a.deleteTransaction(next);
        if (seen) {
          await exchange([a, b]);
          expect(await b.transactionNames(), isEmpty);
        }
        await a.addTransaction(next, DateTime.now(), name: "again");
        await expectSame([a, b]);
        expect(await b.transactionNames(), {next: "again"});
      });
    }

    test("give a row that each derives from the same change the same version", () async {
      for (Device d in [a, b]) {
        await d.addTransaction("derived", at(3));
        RowVersion version = (await versionOf(d, "transactions", "derived"))!;
        expect((version.changedAt, version.origin), (at(3).millisecondsSinceEpoch, ""));
      }
      expect(await exchange([a, b]), isFalse);
    });

    test("settle a link that both remove after its purchase was deleted", () async {
      await a.addTransaction("purchase", at(1));
      await a.addTransaction("refund", at(1));
      await exchange([a, b]);
      await (b.db.update(b.db.transactions)..where((t) => t.transactionPk.equals("refund"))).write(
          TransactionsCompanion(
              amount: Value(1),
              income: Value(true),
              linkedTransactionFk: Value("purchase"),
              linkType: Value(TransactionLinkType.refund),
              dateTimeModified: Value(DateTime.now())));
      await a.deleteTransaction("purchase");
      await expectSame([a, b]);
      Transaction refund = (await a.db.tryGetTransactionFromPk("refund"))!;
      expect((refund.linkedTransactionFk, refund.linkType), (null, null));
    });

    test("agree on a receipt that both changed", () async {
      for (Device d in [a, b]) {
        await d.db.into(d.db.wallets).insert(WalletsCompanion.insert(
            walletPk: Value("card"), name: "card", order: 0, dateTimeModified: Value(at(0))));
        for (String category in ["0", "groceries", "household"]) {
          await d.db.into(d.db.categories).insert(CategoriesCompanion.insert(
              categoryPk: Value(category), name: category, order: 0,
              dateTimeModified: Value(at(0))));
        }
      }
      CompositeItemDraft item(String name, double amount, String category) => CompositeItemDraft(
          name: name, amount: amount, kind: CompositeItemKind.expense, categoryPk: category);
      global.database = a.db;
      String pk = (await saveComposite(
          a.db,
          CompositeDraft(
            name: "Supermarket",
            walletPk: "card",
            date: DateTime(2026, 3, 3, 18),
            total: -30,
            items: [item("Soap", -10, "household"), item("", -20, "groceries")],
          ),
          modifiedAt: at(1)))!;
      await exchange([a, b]);
      global.database = a.db;
      await saveComposite(
          a.db, (await loadCompositeDraft(a.db, pk))!..date = DateTime(2026, 3, 4, 9),
          modifiedAt: at(2));
      global.database = b.db;
      CompositeDraft added = (await loadCompositeDraft(b.db, pk))!;
      added.items.add(item("Gum", -2, "groceries"));
      applyKeepTotal(added, added.items.length - 1);
      await saveComposite(b.db, added, modifiedAt: at(3));
      await expectSame([a, b]);
      expect(await itemsOf(a.db, pk), hasLength(3));
    });

    test("agree on payments that each imported from another source", () async {
      global.database = a.db;
      String account = (await a.db.externalAccountsDao.createAccount(
        walletPk: "0",
        currency: "ron",
        name: "Northbank card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      ))
          .externalAccountPk;
      for (ExternalSourceKind kind in [
        ExternalSourceKind.notification,
        ExternalSourceKind.statement,
      ]) {
        await a.db.externalAccountsDao.sourceOfKind(account, kind, label: kind.name);
      }
      await exchange([a, b]);
      Future<void> import(Device d, ExternalSourceKind kind, List<ParsedRow> rows) async {
        global.database = d.db;
        bool statement = kind == ExternalSourceKind.statement;
        ExternalSource source = (await d.db.externalAccountsDao.getSources(account))
            .firstWhere((source) => source.kind == kind);
        await ExternalImporter(d.db).apply(ExternalImportRequest(
          accountPk: account,
          sourcePk: source.externalSourcePk,
          rows: rows,
          periodStart: statement ? DateTime(2026, 10, 6) : null,
          periodEnd: statement ? DateTime(2026, 11, 5) : null,
          complete: statement,
        ));
      }

      await import(a, ExternalSourceKind.notification, [
        for ((int, double, String) row in [
          (3, -23.4, "ZIPRIDE TRIP"),
          (4, -9.5, "CAFE LUNA"),
          (4, -84, "FRESHMART 0423"),
        ])
          ParsedRow(
              eventDate: DateTime(2026, 11, row.$1, 12, 5),
              eventTimeKnown: true,
              status: ExternalRowStatus.pending,
              amount: row.$2,
              counterparty: row.$3,
              sourceId: "n:${row.$3}"),
      ]);
      await import(b, ExternalSourceKind.statement, [
        for ((double, String) row in [
          (-84, "FRESHMART 0423"),
          (-9.5, "CAFE LUNA"),
          (-23.4, "ZIPRIDE TRIP"),
        ])
          ParsedRow(
              eventDate: DateTime(2026, 11, 5),
              eventDateFromBooking: true,
              bookingDate: DateTime(2026, 11, 5),
              amount: row.$1,
              counterparty: row.$2,
              lineText: "05.11 ${row.$2} ${row.$1}"),
      ]);
      await expectSame([a, b]);
      expect(await b.db.select(b.db.externalTransactions).get(), hasLength(3));
    });
  });

  test("three devices agree after random changes, deletions and merges", () async {
    List<Device> devices = [for (String name in ["a", "b", "c"]) Device(name, folder)];
    // How far each device's clock is off.
    Map<Device, Duration> skew = {
      devices[0]: Duration.zero,
      devices[1]: const Duration(days: 1),
      devices[2]: const Duration(days: -1),
    };
    Random random = Random(7);
    for (int step = 0; step < 90; step++) {
      Device d = devices[random.nextInt(3)];
      String pk = "t${random.nextInt(4)}";
      int action = random.nextInt(10);
      if (action < 6) {
        await d.addTransaction(pk, DateTime.now().add(skew[d]!), name: "${d.name}$step");
      } else if (action < 8) {
        if ((await d.transactionNames()).containsKey(pk)) await d.deleteTransaction(pk);
      } else {
        Device other = devices[random.nextInt(3)];
        if (other != d) await mergeSharedDatabase(d.db, other.db);
      }
    }
    await expectSame(devices);
    for (Device d in devices) {
      await d.db.close();
    }
  });
}

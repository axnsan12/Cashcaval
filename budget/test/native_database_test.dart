@Timeout(Duration(minutes: 2))
library;

import 'dart:async';
import 'dart:io';

import 'package:budget/database/rowVersions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

// The database as the app opens it on Android (database/platform/native.dart).

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel paths = MethodChannel('plugins.flutter.io/path_provider');
  TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory folder;
  setUp(() {
    folder = Directory.systemTemp.createTempSync('cashcaval-native');
    messenger.setMockMethodCallHandler(paths, (call) async => folder.path);
  });
  tearDown(() => messenger.setMockMethodCallHandler(paths, null));

  test('a read and a write wait for another connection\'s lock, off the UI thread', () async {
    FinanceDatabase db = await constructDb("locked");
    await db.into(db.wallets).insert(WalletsCompanion.insert(name: "Account", order: 0));
    await db.select(db.wallets).get();
    // Stands in for a background job that writes to the same file.
    sqlite.Database other = sqlite.sqlite3.open('${folder.path}/locked.sqlite');
    for (Future<Object?> Function() query in [
      () => db.select(db.wallets).get(),
      () => db.into(db.wallets).insert(WalletsCompanion.insert(name: "Later", order: 1)),
    ]) {
      other.execute("BEGIN EXCLUSIVE");
      bool answered = false;
      Future<Object?> result = query().whenComplete(() => answered = true);
      // This delay only ends while the UI thread is free, and the lock is only released after it.
      await Future.delayed(const Duration(seconds: 1));
      expect(answered, isFalse);
      other.execute("COMMIT");
      await result;
    }
    other.close();
    expect(await db.select(db.wallets).get(), hasLength(2));
    await db.close();
  });

  test('the app and a background job each version what they write', () async {
    FinanceDatabase app = await constructDb("db");
    // Ahead of the clock, because a write counts as made now only for a few seconds after its time.
    DateTime soon = DateTime.now().add(const Duration(hours: 1));
    Future<void> write(FinanceDatabase db, String name) => db.into(db.wallets).insertOnConflictUpdate(
        WalletsCompanion.insert(
            walletPk: Value("w"), name: name, order: 0, dateTimeModified: Value(soon)));
    Future<RowVersion> version() async => (await readRowVersions(app))["wallets"]!["w"]!;
    await write(app, "from the app");
    RowVersion first = await version();
    FinanceDatabase job = await constructDb("db");
    await write(job, "from the job");
    RowVersion second = await version();
    expect(second > first, isTrue, reason: "$first, $second");
    expect(second.origin, isNot(first.origin));
    await job.close();
    await write(app, "from the app again");
    expect(await version() > second, isTrue);
    await app.close();
  });

  test('reads go on during a long write, and none fails on a lock', () async {
    FinanceDatabase db = await constructDb("busy");
    await db.into(db.wallets).insert(WalletsCompanion.insert(name: "Account", order: 0));
    // Reads and writes are two connections on a rollback journal, without write-ahead logging: a read
    // waits only while a write commits.
    expect((await db.customSelect("PRAGMA journal_mode").getSingle()).data.values.single, "delete");
    bool writing = true;
    Future<void> write = () async {
      for (int round = 0; round < 10; round++) {
        await db.batch((batch) {
          for (int i = 0; i < 3000; i++) {
            batch.insert(
                db.exchangeRates,
                ExchangeRatesCompanion.insert(
                    currency: "c$round",
                    day: "2026-${i.toString().padLeft(5, '0')}",
                    unitsPerUsd: 1.5,
                    source: ExchangeRateSource.snapshot));
          }
        });
      }
    }()
        .whenComplete(() => writing = false);
    int reads = 0;
    while (writing) {
      expect(await db.select(db.wallets).get(), hasLength(1));
      reads++;
    }
    await write;
    expect(reads, greaterThan(0));
    expect(await db.select(db.exchangeRates).get(), hasLength(30000));
    await db.close();
  });

  test('a read during a large transaction gets the data from before it', () async {
    FinanceDatabase db = await constructDb("large");
    await db.into(db.wallets).insert(WalletsCompanion.insert(name: "Account", order: 0));
    // Reads outside of the transaction, as a page does.
    Completer<void> written = Completer();
    Future<List<TransactionWallet>> read = written.future.then((_) => db.select(db.wallets).get());
    late List<TransactionWallet> seen;
    await db.transaction(() async {
      await db.into(db.wallets).insert(WalletsCompanion.insert(name: "Later", order: 1));
      // 8 MB, several times what SQLite keeps in memory by default.
      await db.batch((batch) {
        for (int i = 0; i < 4000; i++) {
          batch.insert(db.transactions,
              TransactionsCompanion.insert(name: "Row $i", amount: -1, note: "n" * 2000, categoryFk: "0"));
        }
      });
      written.complete();
      // The transaction ends only after the read, so a read that waits for its end fails.
      seen = await read;
    });
    expect([for (TransactionWallet wallet in seen) wallet.name], ["Account"]);
    expect(await db.select(db.wallets).get(), hasLength(2));
    await db.close();
  });

  test('closing ends both isolates and lets go of the file', () async {
    FinanceDatabase db = await constructDb("closed");
    await db.into(db.wallets).insert(WalletsCompanion.insert(name: "Account", order: 0));
    await db.select(db.wallets).get();
    await db.executor.close();
    await expectLater(db.select(db.wallets).get(), throwsA(anything));
    await expectLater(
        db.into(db.wallets).insert(WalletsCompanion.insert(name: "Late", order: 1)),
        throwsA(anything));
    // Windows refuses to delete a file that is still open.
    File file = File('${folder.path}/closed.sqlite');
    file.deleteSync();
    expect(file.existsSync(), isFalse);
  });

  test('a snapshot for a backup is written to its file, and leaves none behind', () async {
    FinanceDatabase db = await constructDb("db");
    database = db;
    await db.into(db.wallets).insert(WalletsCompanion.insert(name: "Account", order: 0));
    File target = File("${folder.path}/backups/copy.sqlite")..parent.createSync();
    target.writeAsStringSync("an older file");
    await writeDatabaseSnapshot(target);
    expect(target.readAsBytesSync(), await readDatabaseSnapshot());
    sqlite.Database copy = sqlite.sqlite3.open(target.path);
    expect(copy.select("SELECT name FROM wallets").single["name"], "Account");
    copy.close();
    expect(folder.listSync().where((f) => f.path.contains("snapshot")), isEmpty);
    await db.close();
  });

  test('both connections know the search functions', () async {
    FinanceDatabase db = await constructDb("search");
    await db.into(db.wallets).insert(WalletsCompanion.insert(name: "Ședință", order: 0));
    Future<List<String>> found() async =>
        [for (TransactionWallet wallet in await db.watchAllWallets(searchFor: "sedinta").first) wallet.name];
    // The first query runs on the connection for reads, and the second one on the connection for writes.
    expect(await found(), ["Ședință"]);
    expect(await db.transaction(found), ["Ședință"]);
    await db.close();
  });

  test('a read sees the write before it', () async {
    FinanceDatabase db = await constructDb("order");
    for (int i = 0; i < 20; i++) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(name: "Account $i", order: i));
      expect(await db.select(db.wallets).get(), hasLength(i + 1));
    }
    await db.close();
  });
}

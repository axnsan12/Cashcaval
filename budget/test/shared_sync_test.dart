import 'dart:async';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/matchRunner.dart' show runMatchingForAll;
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reconcile.dart' show offsetBeginning;
import 'package:budget/struct/external/scan/scanSource.dart';
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:budget/struct/repeatDay.dart';
import 'package:budget/struct/sync/sharedDatabaseFolder.dart' show sharedDatabaseName;
import 'package:budget/struct/syncRegistry.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

import 'generated_migrations/schema.dart';
import 'helpers/old_database.dart';
import 'helpers/passing_time.dart';
import 'helpers/settle_io.dart';
import 'helpers/sync_harness.dart';
import 'helpers/widget_harness.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;
  late DateTime now;
  late FakeRemote remote;
  DateTime clock() => now;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // Deleting a transaction keeps a copy in the app's shared preferences.
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() {
    folder = Directory.systemTemp.createTempSync('cashcaval-sync');
    now = DateTime(2026, 12, 14, 10);
    remote = FakeRemote(clock);
  });
  tearDown(() {
    // A failed test can leave a database open, and Windows keeps open files.
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      print("Could not remove ${folder.path}: $e");
    }
  });

  // Row times well in the past, so that real deletions are newer.
  DateTime at(int minute) => DateTime(2026, 1, 1, 9, minute);

  test('devices exchange changes, and an unchanged device does not upload',
      () async {
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    await a.addTransaction("t1", at(1));
    await a.sync(remote, clock: clock);
    await b.addTransaction("t2", at(2));
    expect((await b.sync(remote, clock: clock)).uploaded, isTrue);
    expect(await b.transactionNames(), {"t1": "t1", "t2": "t2"});

    SyncResult result = await a.sync(remote, clock: clock);
    expect(await a.transactionNames(), {"t1": "t1", "t2": "t2"});
    expect(result.uploaded, isFalse);
    await a.db.close();
    await b.db.close();
  });

  test('the newer version of a row wins on both devices', () async {
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    await a.addTransaction("t1", at(1));
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);

    await a.addTransaction("t1", at(5), name: "edited on a later");
    await b.addTransaction("t1", at(3), name: "edited on b earlier");
    await b.sync(remote, clock: clock);
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);
    expect((await a.transactionNames())["t1"], "edited on a later");
    expect((await b.transactionNames())["t1"], "edited on a later");
    await a.db.close();
    await b.db.close();
  });

  test('deletions propagate and deleted rows do not come back', () async {
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    await a.addTransaction("t1", at(1));
    await a.addTransaction("t2", at(1));
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);

    // b deletes t2 before it ever merges again: the older t2 in the shared database must not return.
    await b.deleteTransaction("t2");
    expect((await b.sync(remote, clock: clock)).uploaded, isTrue);
    expect(await b.transactionNames(), {"t1": "t1"});

    await a.deleteTransaction("t1");
    await a.sync(remote, clock: clock);
    expect(await a.transactionNames(), isEmpty);
    await b.sync(remote, clock: clock);
    expect(await b.transactionNames(), isEmpty);
    await a.db.close();
    await b.db.close();
  });

  test('a row from before 1970 reaches a device that lacks it', () async {
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    // The seeded default rows carry the time DateTime(0), the year 0.
    await a.addTransaction("seeded", DateTime(0));
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);
    expect(await b.transactionNames(), {"seeded": "seeded"});
    await a.db.close();
    await b.db.close();
  });

  for (String deleted in ["budget", "category"]) {
    test('the category limits of a deleted $deleted are gone everywhere', () async {
      await loadTestSettings({"selectedWalletPk": "0"});
      Device a = Device("a", folder);
      Device b = Device("b", folder);
      for (String pk in ["food", "travel"]) {
        await a.db.into(a.db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value(pk), name: pk, order: 0, dateTimeModified: Value(at(1))));
      }
      for (String pk in ["home", "holiday"]) {
        await a.db.into(a.db.budgets).insert(BudgetsCompanion.insert(
            budgetPk: Value(pk),
            name: pk,
            amount: 100,
            startDate: DateTime(2026),
            endDate: DateTime(2026, 2),
            periodLength: 1,
            order: 0,
            dateTimeModified: Value(at(1))));
      }
      for ((String, String, String) limit in [
        ("goes", "home", "food"),
        ("stays", "holiday", "travel"),
      ]) {
        await a.db.into(a.db.categoryBudgetLimits).insert(CategoryBudgetLimitsCompanion.insert(
            categoryLimitPk: Value(limit.$1),
            budgetFk: limit.$2,
            categoryFk: limit.$3,
            amount: 10,
            dateTimeModified: Value(at(1))));
      }
      await a.sync(remote, clock: clock);
      await b.sync(remote, clock: clock);

      global.database = a.db;
      if (deleted == "budget") {
        await a.db.deleteBudget(null, await a.db.getBudgetInstance("home"));
      } else {
        await a.db.deleteCategory("food", 0);
      }
      // The other device syncs first, so the first one could get the limit back from it.
      for (Device device in [b, a, b, a]) {
        await device.sync(remote, clock: clock);
      }
      for (Device device in [a, b]) {
        expect(
          [for (CategoryBudgetLimit limit in await device.db.select(device.db.categoryBudgetLimits).get()) limit.categoryLimitPk],
          ["stays"],
          reason: device.name,
        );
        await device.db.close();
      }
    });
  }

  test('the subcategories of a deleted category are gone everywhere, with their limits and titles', () async {
    await loadTestSettings({"selectedWalletPk": "0"});
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    for ((String, String?, int) category in [
      ("food", null, 0),
      ("travel", null, 1),
      ("snacks", "food", 0),
      ("coffee", "food", 1),
      ("trains", "travel", 0),
    ]) {
      await a.db.into(a.db.categories).insert(CategoriesCompanion.insert(
          categoryPk: Value(category.$1),
          name: category.$1,
          mainCategoryPk: Value(category.$2),
          order: category.$3,
          dateTimeModified: Value(at(1))));
    }
    await a.db.into(a.db.budgets).insert(BudgetsCompanion.insert(
        budgetPk: const Value("home"),
        name: "home",
        amount: 100,
        startDate: DateTime(2026),
        endDate: DateTime(2026, 2),
        periodLength: 1,
        order: 0,
        dateTimeModified: Value(at(1))));
    for (String category in ["coffee", "trains"]) {
      await a.db.into(a.db.categoryBudgetLimits).insert(CategoryBudgetLimitsCompanion.insert(
          categoryLimitPk: Value("limit $category"),
          budgetFk: "home",
          categoryFk: category,
          amount: 10,
          dateTimeModified: Value(at(1))));
      await a.db.into(a.db.associatedTitles).insert(AssociatedTitlesCompanion.insert(
          associatedTitlePk: Value("title $category"),
          title: category,
          categoryFk: category,
          order: category == "coffee" ? 0 : 1,
          dateTimeModified: Value(at(1))));
    }
    await a.addTransaction("t1", at(1));
    await a.db.customStatement("UPDATE transactions SET category_fk = 'food', sub_category_fk = 'coffee'");
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);

    global.database = a.db;
    await a.db.deleteCategory("food", 0);
    for (Device device in [b, a, b, a]) {
      await device.sync(remote, clock: clock);
    }
    for (Device device in [a, b]) {
      Future<Set<String>> keys(String table, String key) async => {
            for (QueryRow row in await device.db.customSelect("SELECT $key AS k FROM $table").get())
              row.read<String>("k"),
          };
      expect(await keys("categories", "category_pk"), {"travel", "trains"}, reason: device.name);
      expect(await keys("category_budget_limits", "category_limit_pk"), {"limit trains"}, reason: device.name);
      expect(await keys("associated_titles", "associated_title_pk"), {"title trains"}, reason: device.name);
      expect(await device.transactionNames(), isEmpty, reason: device.name);
      await device.db.close();
    }
  });

  test('scanner templates sync, and a deleted template is gone everywhere', () async {
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    global.database = a.db;
    await a.db.into(a.db.scannerTemplates).insert(ScannerTemplatesCompanion.insert(
          scannerTemplatePk: Value("s1"),
          templateName: "Bank",
          contains: "paid",
          titleTransactionBefore: "at ",
          titleTransactionAfter: " on",
          amountTransactionBefore: "paid ",
          amountTransactionAfter: " EUR",
          defaultCategoryFk: "0",
          dateTimeModified: Value(at(1)),
        ));
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);
    expect((await b.db.select(b.db.scannerTemplates).get()).map((t) => t.templateName),
        ["Bank"]);

    global.database = b.db;
    await b.db.deleteScannerTemplate("s1");
    await b.sync(remote, clock: clock);
    await a.sync(remote, clock: clock);
    expect(await a.db.select(a.db.scannerTemplates).get(), isEmpty);
    await a.db.close();
    await b.db.close();
  });

  test('a pin syncs and goes away with its transaction', () async {
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    await a.addTransaction("t1", at(1));
    await a.db.into(a.db.pinnedTransactions).insert(PinnedTransactionsCompanion.insert(
        transactionPk: "t1", order: 0, dateTimeModified: Value(at(1))));
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);
    expect((await b.db.select(b.db.pinnedTransactions).get()).map((p) => p.transactionPk),
        ["t1"]);

    await b.deleteTransaction("t1");
    await b.sync(remote, clock: clock);
    await a.sync(remote, clock: clock);
    expect(await a.db.select(a.db.pinnedTransactions).get(), isEmpty);
    expect((await a.sync(remote, clock: clock)).uploaded, isFalse);
    await a.db.close();
    await b.db.close();
  });

  test("a credit limit that applies from the beginning reaches the other device", () async {
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    global.database = a.db;
    await a.db.into(a.db.wallets).insert(WalletsCompanion.insert(
        walletPk: const Value("card"), name: "Card", order: 1, dateTimeModified: Value(at(0))));
    ExternalAccount account = await a.db.externalAccountsDao
        .createAccount(walletPk: "card", currency: "ron", name: "Northbank card", kind: ExternalAccountKind.card);
    await a.db.externalAccountsDao
        .saveOffset(accountPk: account.externalAccountPk, effectiveFrom: offsetBeginning, amount: 25000);
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);
    ExternalBalanceOffset limit = (await b.db.externalAccountsDao.getOffsets(account.externalAccountPk)).single;
    expect([limit.effectiveFrom, limit.amount], [offsetBeginning, 25000]);
    await a.db.close();
    await b.db.close();
  });

  test('a merge reports how many local rows its deletions remove before it writes', () async {
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    for (int i = 0; i < 25; i++) {
      await a.addTransaction("t$i", at(1));
    }
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);
    for (int i = 0; i < 21; i++) {
      await b.deleteTransaction("t$i");
    }
    await b.sync(remote, clock: clock);

    int? reported;
    int? rowsWhenReported;
    await a.sync(remote, clock: clock, beforeApplying: (deletions) async {
      reported = deletions;
      rowsWhenReported = (await a.transactionNames()).length;
    });
    expect(reported, 21);
    expect(rowsWhenReported, 25);
    expect((await a.transactionNames()).length, 4);
    await a.db.close();
    await b.db.close();
  });

  test('the place of a file stays when another device adds the same file later', () async {
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    Future<void> add(Device device, String path, DateTime modified, {String provider = "", String? driveFileId}) =>
        device.db.into(device.db.namedFiles).insert(NamedFilesCompanion.insert(
              filePk: "4oymiquy7qobjgx36tejs35zeq",
              provider: provider,
              path: path,
              size: 120,
              driveFileId: Value(driveFileId),
              dateTimeModified: Value(modified),
            ));
    await add(a, "bill.pdf", at(1), provider: "cloud.example.org / Cashcaval", driveFileId: "drive-1");
    // Device b hasn't uploaded it, so its newer row has no place.
    await add(b, "copy.pdf", at(5));
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);
    await a.sync(remote, clock: clock);
    for (Device device in [a, b]) {
      NamedFile file = (await device.db.select(device.db.namedFiles).get()).single;
      expect((file.provider, file.path, file.driveFileId), ("cloud.example.org / Cashcaval", "bill.pdf", "drive-1"));
    }
    for (Device device in [b, a]) {
      expect((await device.sync(remote, clock: clock)).uploaded, isFalse, reason: device.name);
    }
    await a.db.close();
    await b.db.close();
  });

  test('tags and the tags of transactions sync', () async {
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    await a.db.into(a.db.tags).insert(TagsCompanion.insert(
        tagPk: Value("g1"),
        name: "trip",
        order: 0,
        dateTimeModified: Value(at(1))));
    await a.addTransaction("t1", at(1), note: "Taxi #trip");
    await a.db.setTransactionTags("t1", ["g1"]);
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);
    expect(await b.db.getTagPksOfTransaction("t1"), ["g1"]);
    expect((await b.db.select(b.db.tags).get()).single.name, "trip");
    await a.db.close();
    await b.db.close();
  });

  test('the repeat day of a transaction syncs, and so does its removal', () async {
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    await a.db.into(a.db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value("rent"),
          name: "Rent",
          amount: -900,
          note: "",
          categoryFk: "0",
          dateCreated: Value(DateTime(2027, 2, 28, 9)),
          dateTimeModified: Value(at(1)),
          type: Value(TransactionSpecialType.repetitive),
          reoccurrence: Value(BudgetReoccurence.monthly),
          periodLength: Value(1),
          repeatDay: Value(31),
        ));
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);
    expect((await b.db.getTransactionFromPk("rent")).repeatDay, 31);

    await (b.db.update(b.db.transactions)..where((t) => t.transactionPk.equals("rent"))).write(
        TransactionsCompanion(repeatDay: Value(followsDate), dateTimeModified: Value(at(2))));
    await b.sync(remote, clock: clock);
    await a.sync(remote, clock: clock);
    expect((await a.db.getTransactionFromPk("rent")).repeatDay, followsDate);
    await a.db.close();
    await b.db.close();
  });

  group('a device on a version without the repeat day', () {
    const int version = 1005;

    // Writes the file of a device on the old version: its rent was last changed at `modified`.
    Future<File> oldFile(String path, DateTime modified,
        {String name = "Rent", int reoccurrence = 3, DateTime? date}) async {
      final schema = await SchemaVerifier(GeneratedHelper()).schemaAt(version);
      int seconds(DateTime date) => date.millisecondsSinceEpoch ~/ 1000;
      schema.rawDatabase.execute(
        "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, date_created, "
        "date_time_modified, type, reoccurrence, period_length) "
        "VALUES ('rent', ?, -900, '', '0', ?, ?, ?, ?, 1)",
        [
          name,
          seconds(date ?? DateTime(2027, 2, 28, 9)),
          seconds(modified),
          TransactionSpecialType.repetitive.index,
          reoccurrence,
        ],
      );
      schema.rawDatabase.execute('PRAGMA user_version = $version');
      schema.rawDatabase.execute('VACUUM INTO ?', [path]);
      schema.rawDatabase.close();
      return File(path);
    }

    Future<void> addRent(Device d, DateTime modified, int? repeatDay) =>
        d.db.into(d.db.transactions).insert(
              TransactionsCompanion.insert(
                transactionPk: Value("rent"),
                name: "Rent",
                amount: -900,
                note: "",
                categoryFk: "0",
                dateCreated: Value(DateTime(2027, 2, 28, 9)),
                dateTimeModified: Value(modified),
                type: Value(TransactionSpecialType.repetitive),
                reoccurrence: Value(BudgetReoccurence.monthly),
                periodLength: Value(1),
                repeatDay: Value(repeatDay),
              ),
              mode: InsertMode.insertOrReplace,
            );

    Future<(String, int?)> rentOn(Device d) async {
      Transaction rent = await d.db.getTransactionFromPk("rent");
      return (rent.name, rent.repeatDay);
    }

    test('that uploads a newer change does not remove the day', () async {
      Device a = Device("a", folder);
      await addRent(a, at(1), 31);
      File shared = await oldFile('${folder.path}/old-upload.sqlite', at(5), name: "Flat");
      await remote.shared.upload(sharedDatabaseName, "", shared.readAsBytesSync());
      await a.sync(remote, clock: clock);
      expect(await rentOn(a), ("Flat", 31));
      // The day reaches the other devices too.
      Device c = Device("c", folder);
      await c.sync(remote, clock: clock);
      expect(await rentOn(c), ("Flat", 31));
      expect((await a.sync(remote, clock: clock)).uploaded, isFalse);
      await a.db.close();
      await c.db.close();
    });

    test('that changes a row, upgrades and then syncs does not remove the day', () async {
      Device a = Device("a", folder);
      await addRent(a, at(1), 31);
      await a.sync(remote, clock: clock);
      await oldFile('${folder.path}/b.sqlite', at(5), name: "Flat");
      Device b = Device("b", folder);
      expect(await rentOn(b), ("Flat", null));
      await b.sync(remote, clock: clock);
      await a.sync(remote, clock: clock);
      expect(await rentOn(b), ("Flat", 31));
      expect(await rentOn(a), ("Flat", 31));
      expect((await b.sync(remote, clock: clock)).uploaded, isFalse);
      await a.db.close();
      await b.db.close();
    });

    test('that changes the date moves the series', () async {
      Device a = Device("a", folder);
      await addRent(a, at(1), 31);
      File shared = await oldFile('${folder.path}/old-upload.sqlite', at(5),
          date: DateTime(2027, 2, 26, 9));
      await remote.shared.upload(sharedDatabaseName, "", shared.readAsBytesSync());
      await a.sync(remote, clock: clock);
      Transaction rent = await a.db.getTransactionFromPk("rent");
      expect(rent.dateCreated, DateTime(2027, 2, 26, 9));
      expect(repeatDayOn(rent.dateCreated, rent.repeatDay), 26);
      await a.db.close();
    });

    test('keeps no day for a repeat that has none any more', () async {
      Device a = Device("a", folder);
      await addRent(a, at(1), 31);
      File shared = await oldFile('${folder.path}/old-upload.sqlite', at(5),
          reoccurrence: BudgetReoccurence.weekly.index);
      await remote.shared.upload(sharedDatabaseName, "", shared.readAsBytesSync());
      await a.sync(remote, clock: clock);
      expect(await rentOn(a), ("Rent", null));
      await a.db.close();
    });
  });

  group('a device on a version without the original amount', () {
    const int version = 1014;

    Transaction dinner(DateTime modified) => withTransactionCurrency(
          Transaction(
            transactionPk: "dinner",
            name: "Dinner",
            amount: 0,
            note: "",
            categoryFk: "0",
            walletFk: "0",
            dateCreated: DateTime(2026, 11, 12, 19),
            dateTimeModified: modified,
            income: false,
            paid: true,
            skipPaid: true,
          ),
          TransactionCurrency.atRate(originalAmount: -12, originalCurrency: "eur", rate: 4.97),
        );

    // The shared file of a device on the old version, which last changed the dinner at `modified`.
    Future<Uint8List> oldFile(DateTime modified,
        {String name = "Dinner", double amount = -59.64, double? rate = 12 / 59.64, String? currency = "eur"}) async {
      final schema = await SchemaVerifier(GeneratedHelper()).schemaAt(version);
      int seconds(DateTime date) => date.millisecondsSinceEpoch ~/ 1000;
      schema.rawDatabase.execute(
        "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, date_created, "
        "date_time_modified, exchange_rate, exchange_rate_currency, exchange_rate_origin) "
        "VALUES ('dinner', ?, ?, '', '0', ?, ?, ?, ?, 0)",
        [name, amount, seconds(DateTime(2026, 11, 12, 19)), seconds(modified), rate, currency],
      );
      schema.rawDatabase.execute('PRAGMA user_version = $version');
      File file = File('${folder.path}/old-upload.sqlite');
      schema.rawDatabase.execute('VACUUM INTO ?', [file.path]);
      schema.rawDatabase.close();
      return file.readAsBytesSync();
    }

    // The dinner on a device that has it since the start, after a sync with the old device's newer change.
    Future<Transaction> afterSyncWith(Uint8List upload) async {
      Device a = Device("a", folder);
      await a.db.into(a.db.transactions).insert(dinner(at(1)));
      await remote.shared.upload(sharedDatabaseName, "", upload);
      await a.sync(remote, clock: clock);
      Transaction merged = await a.db.getTransactionFromPk("dinner");
      // Every device ends with the same row, and nothing goes back and forth.
      Device c = Device("c", folder);
      await c.sync(remote, clock: clock);
      expect(await c.db.getTransactionFromPk("dinner"), merged);
      expect((await a.sync(remote, clock: clock)).uploaded, isFalse);
      await a.db.close();
      await c.db.close();
      return merged;
    }

    test('that renames a payment keeps what was paid', () async {
      Transaction merged = await afterSyncWith(await oldFile(at(5), name: "Supper"));
      expect([merged.name, merged.amount, merged.originalAmount, merged.originalCurrency, merged.amountSource],
          ["Supper", -59.64, -12, "eur", AccountAmountSource.dayRate]);
    });

    test('that changes the amount makes it final', () async {
      Transaction merged = await afterSyncWith(await oldFile(at(5), amount: -61.18));
      expect([merged.amount, merged.originalAmount, merged.amountSource],
          [-61.18, -12, AccountAmountSource.userAmount]);
      expect(merged.exchangeRate, closeTo(12 / 61.18, 1e-12));
    });

    test('that takes the rate off ends the original amount', () async {
      Transaction merged = await afterSyncWith(await oldFile(at(5), rate: null, currency: null));
      expect([merged.originalAmount, merged.originalCurrency, merged.amountSource], [null, null, null]);
    });

    test('that fixes a rate in another currency ends the original amount', () async {
      Transaction merged = await afterSyncWith(await oldFile(at(5), rate: 0.25, currency: "usd"));
      expect([merged.originalAmount, merged.exchangeRate, merged.exchangeRateCurrency], [null, 0.25, "usd"]);
    });
  });

  test('cached exchange rates reach another device without an upload of its own',
      () async {
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    await a.addTransaction("t1", at(1));
    await storeSnapshot(a.db, "2025-03-03", {"eur": 0.92, "ron": 4.554}, {"eur", "ron"});
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);
    await storeSnapshot(b.db, "2025-03-03", {"eur": 0.5}, {"eur"});
    await b.sync(remote, clock: clock);
    List<DatedExchangeRate> rates = await (b.db.select(b.db.exchangeRates)
          ..orderBy([(r) => OrderingTerm.asc(r.currency)]))
        .get();
    expect(rates.map((r) => [r.currency, r.day]), [
      ["eur", "2025-03-03"],
      ["ron", "2025-03-03"],
    ]);
    // A device whose only news is rates does not upload.
    Device c = Device("c", folder);
    await c.sync(remote, clock: clock);
    await storeSnapshot(c.db, "2025-06-10", {"eur": 0.9}, {"eur"});
    expect((await c.sync(remote, clock: clock)).uploaded, isFalse);
    await a.db.close();
    await b.db.close();
    await c.db.close();
  });

  group('external accounts', () {
    // Adds an external account with a statement source, one row, its external transaction and the
    // user's decision, all dated well before any deletion.
    Future<ExternalAccount> mirror(FinanceDatabase db) async {
      ExternalAccount account = await db.externalAccountsDao.createAccount(
        walletPk: "0",
        currency: "ron",
        name: "Northbank card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      );
      ExternalSource source = await db.externalAccountsDao.sourceOfKind(
          account.externalAccountPk, ExternalSourceKind.statement,
          label: "Statements");
      await db.into(db.externalTransactions).insert(ExternalTransactionsCompanion.insert(
            externalTransactionPk: "e-r1",
            externalAccountFk: account.externalAccountPk,
            status: ExternalRowStatus.booked,
            eventDate: DateTime(2026, 11, 3),
            amount: Value(-23.4),
            sourceKinds: 1 << ExternalSourceKind.statement.index,
            primaryRowFk: "r1",
            dateCreated: at(1),
            dateTimeModified: Value(at(1)),
          ));
      await db.into(db.externalSourceRows).insert(ExternalSourceRowsCompanion.insert(
            externalSourceRowPk: Value("r1"),
            externalSourceFk: source.externalSourcePk,
            externalAccountFk: account.externalAccountPk,
            sourceRef: "s:2026-11-03|-23.40|ZIPRIDE TRIP#1",
            status: ExternalRowStatus.booked,
            eventDate: DateTime(2026, 11, 3),
            amount: Value(-23.4),
            externalTransactionFk: Value("e-r1"),
            dateTimeModified: Value(at(1)),
          ));
      await db.into(db.externalMatchDecisions).insert(ExternalMatchDecisionsCompanion.insert(
            externalTransactionFk: "e-r1",
            externalAccountFk: account.externalAccountPk,
            kind: ExternalDecisionKind.ignored,
            dateTimeModified: Value(at(1)),
          ));
      return account;
    }

    test('accounts, rows and decisions sync, and an unlinked account is gone everywhere',
        () async {
      Device a = Device("a", folder);
      Device b = Device("b", folder);
      global.database = a.db;
      ExternalAccount account = await mirror(a.db);
      await a.sync(remote, clock: clock);
      await b.sync(remote, clock: clock);
      expect((await b.db.externalAccountsDao.getAccounts()).map((x) => x.storedName),
          ["Northbank card"]);
      expect((await b.db.select(b.db.externalSourceRows).get()).map((r) => r.amount), [-23.4]);
      expect((await b.db.externalAccountsDao.decisionOf("e-r1"))?.kind,
          ExternalDecisionKind.ignored);

      // Device a adds a row while b unlinks the account; the unlink wins on both.
      await a.db.into(a.db.externalSourceRows).insert(ExternalSourceRowsCompanion.insert(
            externalSourceRowPk: Value("r2"),
            externalSourceFk: (await a.db.externalAccountsDao
                    .getSources(account.externalAccountPk))
                .single
                .externalSourcePk,
            externalAccountFk: account.externalAccountPk,
            sourceRef: "s:2026-11-04|-9.50|CAFE LUNA#1",
            status: ExternalRowStatus.booked,
            eventDate: DateTime(2026, 11, 4),
            amount: Value(-9.5),
            dateTimeModified: Value(at(2)),
          ));
      global.database = b.db;
      await b.db.externalAccountsDao.unlinkAccount(account.externalAccountPk);
      expect((await b.db.select(b.db.deleteLogs).get()).length, 1);
      await b.sync(remote, clock: clock);
      await a.sync(remote, clock: clock);
      await b.sync(remote, clock: clock);
      for (Device device in [a, b]) {
        for (TableInfo table in [
          device.db.externalAccounts,
          device.db.externalSources,
          device.db.externalSourceRows,
          device.db.externalTransactions,
          device.db.externalMatchDecisions,
        ]) {
          expect(await device.db.select(table).get(), isEmpty,
              reason: "${device.name} ${table.actualTableName}");
        }
      }
      expect((await a.sync(remote, clock: clock)).uploaded, isFalse);
      await a.db.close();
      await b.db.close();
    });

    group('a scan template', () {
      late Device a;
      late Device b;
      late ExternalAccount account;
      ScanTemplate template = ScanTemplate(fields: {"amount": r"(?<amount>[\d.]+) RON"});

      Future<ExternalSource> sourceOn(Device device) =>
          device.db.externalAccountsDao.sourceOfKind(account.externalAccountPk, ExternalSourceKind.scan, label: "Scan");
      Future<void> write(Device device, String version) async => useScanTemplate(device.db, await sourceOn(device),
          template: template, appVersion: version, samples: const []);
      Future<void> sync(List<Device> devices) async {
        for (Device device in devices) {
          await device.sync(remote, clock: clock);
        }
      }

      // Returns the app versions of the templates a device holds, the one its scans use first.
      Future<List<String?>> versionsOn(Device device) async {
        StoredScanTemplate? used = await scanTemplateOfSource(device.db, await sourceOn(device));
        return [
          used?.appVersion,
          for (ExternalParseTemplate row in await device.db.select(device.db.externalParseTemplates).get())
            if (row.externalParseTemplatePk != used?.pk) storedScanTemplate(row)!.appVersion,
        ];
      }

      // Notes the days of a scan in the source's settings, a few seconds after what the other device did.
      Future<void> scanLaterOn(Device device) async {
        ExternalSource source = await sourceOn(device);
        await device.db.externalAccountsDao.setSourceConfig(source.externalSourcePk, "readDays", ["2026-12-01/2026-12-02"]);
        await device.db.update(device.db.externalSources).write(
            ExternalSourcesCompanion(dateTimeModified: Value(DateTime.now().add(const Duration(seconds: 5)))));
      }

      // Both devices start with the same template, and with an earlier one that Cashcaval 7.1.1 left.
      setUp(() async {
        a = Device("a", folder);
        b = Device("b", folder);
        account = await mirror(a.db);
        await a.db.externalAccountsDao
            .setSourceConfig((await sourceOn(a)).externalSourcePk, "package", "ro.example.meridian");
        await write(a, "4.1.0");
        await a.db.externalAccountsDao.saveScanTemplate(
            name: "Meridian", appPackage: "ro.example.meridian", definition: scanTemplateDefinition(template, appVersion: "4.0.0"));
        await letTimePass([a.db]);
        await sync([a, b]);
        expect(await versionsOn(b), ["4.1.0", "4.0.0"]);
      });
      tearDown(() async {
        await a.db.close();
        await b.db.close();
      });

      test('that one device removed is used by none, also when the other scanned meanwhile', () async {
        await removeScanTemplate(a.db, await sourceOn(a));
        await scanLaterOn(b);
        await sync([a, b, a]);
        for (Device device in [a, b]) {
          expect(await versionsOn(device), [null], reason: device.name);
          expect(device.db.externalAccountsDao.configOf(await sourceOn(device))["readDays"], isNotNull);
        }
      });

      test('that one device changed reaches the other, also when that one scanned meanwhile', () async {
        await write(a, "4.2.0");
        await scanLaterOn(b);
        await sync([a, b, a]);
        for (Device device in [a, b]) {
          expect(await versionsOn(device), ["4.2.0"], reason: device.name);
        }
      });
    });
  });

  group('composite transactions', () {
    // Both devices start with the same accounts and categories.
    Future<Device> device(String name) async {
      Device d = Device(name, folder);
      for (String wallet in ["card", "pending"]) {
        await d.db.into(d.db.wallets).insert(WalletsCompanion.insert(
            walletPk: Value(wallet), name: wallet, order: 0,
            dateTimeModified: Value(at(0))));
      }
      int order = 0;
      for (String category in ["0", "groceries", "household", "restaurants"]) {
        await d.db.into(d.db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value(category), name: category, order: order++,
            dateTimeModified: Value(at(0))));
      }
      return d;
    }

    CompositeItemDraft item(String name, double amount, String category) =>
        CompositeItemDraft(
            name: name, amount: amount, kind: CompositeItemKind.expense, categoryPk: category);

    CompositeDraft receipt() => CompositeDraft(
          name: "Supermarket",
          walletPk: "card",
          date: DateTime(2026, 3, 3, 18),
          total: -30,
          items: [item("Soap", -10, "household"), item("", -20, "groceries")],
        );

    Future<List<String>> rows(Device d) async => [
          for (Transaction t in await (d.db.select(d.db.transactions)
                ..orderBy([(t) => OrderingTerm.asc(t.transactionPk)]))
              .get())
            "${t.transactionPk} ${t.walletFk} ${t.dateCreated} ${t.amount} "
                "${t.compositeFk} ${t.compositeOrder} ${t.pairedTransactionFk}"
        ];

    test('a split on one device reaches the other as a composite', () async {
      Device a = await device("a");
      Device b = await device("b");
      await a.db.into(a.db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value("shop"), name: "Supermarket", amount: -30, note: "",
          categoryFk: "groceries", walletFk: Value("card"),
          dateCreated: Value(DateTime(2026, 3, 3, 18)), dateTimeModified: Value(at(1))));
      await a.sync(remote, clock: clock);
      await b.sync(remote, clock: clock);
      global.database = a.db;
      CompositeDraft draft =
          draftFromTransaction((await a.db.tryGetTransactionFromPk("shop"))!);
      draft.items.add(item("Soap", -10, "household"));
      String pk = (await saveComposite(a.db, draft, modifiedAt: at(2)))!;
      await a.sync(remote, clock: clock);
      await b.sync(remote, clock: clock);
      expect((await b.db.select(b.db.compositeTransactions).get()).map((c) => c.name),
          ["Supermarket"]);
      expect((await itemsOf(b.db, pk)).map((t) => t.amount), [-10, -20]);
      expect(await rows(b), await rows(a));
      await a.db.close();
      await b.db.close();
    });

    test('a date moved on one device and an item added on the other converge', () async {
      Device a = await device("a");
      Device b = await device("b");
      global.database = a.db;
      String pk = (await saveComposite(a.db, receipt(), modifiedAt: at(1)))!;
      await a.sync(remote, clock: clock);
      await b.sync(remote, clock: clock);

      CompositeDraft moved = (await loadCompositeDraft(a.db, pk))!
        ..date = DateTime(2026, 3, 4, 9);
      await saveComposite(a.db, moved, modifiedAt: at(2));
      global.database = b.db;
      CompositeDraft added = (await loadCompositeDraft(b.db, pk))!;
      added.items.add(item("Gum", -2, "groceries"));
      applyKeepTotal(added, added.items.length - 1);
      await saveComposite(b.db, added, modifiedAt: at(3));

      await a.sync(remote, clock: clock);
      await b.sync(remote, clock: clock);
      await a.sync(remote, clock: clock);
      expect(await rows(a), await rows(b));
      List<Transaction> items = await itemsOf(a.db, pk);
      expect(items, hasLength(3));
      expect(items.map((t) => t.dateCreated).toSet(), hasLength(1));
      expect(items.map((t) => t.compositeOrder), [0, 1, 2]);
      expect(sumOf(items.map((t) => t.amount)), -30);
      await a.db.close();
      await b.db.close();
    });

    test('a transfer item arrives with its leg, and a deletion removes both', () async {
      Device a = await device("a");
      Device b = await device("b");
      global.database = a.db;
      String pk = (await saveComposite(
          a.db,
          CompositeDraft(
            name: "Bistro",
            walletPk: "card",
            date: DateTime(2026, 3, 5, 21),
            items: [
              item("My share", -45, "restaurants"),
              CompositeItemDraft(
                  name: "Friends", amount: -135, kind: CompositeItemKind.transfer,
                  transferWalletPk: "pending"),
            ],
          ),
          modifiedAt: at(1)))!;
      await a.sync(remote, clock: clock);
      await b.sync(remote, clock: clock);
      expect(await rows(b), await rows(a));
      expect((await b.db.select(b.db.transactions).get())
          .where((t) => t.walletFk == "pending").map((t) => t.amount), [135]);

      global.database = b.db;
      await deleteComposite(b.db, pk);
      await b.sync(remote, clock: clock);
      await a.sync(remote, clock: clock);
      expect(await a.db.select(a.db.transactions).get(), isEmpty);
      expect(await a.db.select(a.db.compositeTransactions).get(), isEmpty);
      await a.db.close();
      await b.db.close();
    });

    // The name and the chosen category of each composite of a device.
    Future<List<(String, String?, String?)>> headers(Device d) async => [
          for (CompositeTransaction c in await d.db.select(d.db.compositeTransactions).get())
            (c.name, c.categoryFk, c.subCategoryFk)
        ];

    // Adds the main category "travel" and its subcategory "flights".
    Future<void> addTravel(Device d) async {
      for ((String, String?) c in [("travel", null), ("flights", "travel")]) {
        await d.db.into(d.db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value(c.$1), name: c.$1, order: 9,
            mainCategoryPk: Value(c.$2), dateTimeModified: Value(at(1))));
      }
    }

    // Chooses "travel" › "flights" for the composite "r" on a device at minute 2.
    Future<void> chooseTravel(Device d) async {
      global.database = d.db;
      CompositeDraft draft = (await loadCompositeDraft(d.db, "r"))!
        ..categoryPk = "travel"
        ..subCategoryPk = "flights";
      await saveComposite(d.db, draft, modifiedAt: at(2));
    }

    Future<void> settle(List<Device> devices) async {
      for (Device d in devices) {
        expect((await d.sync(remote, clock: clock)).uploaded, isFalse, reason: d.name);
      }
    }

    test('a chosen category survives a newer version of the receipt from an older app', () async {
      await databaseBeforeCompositeCategories('${folder.path}/a.sqlite',
          compositePk: "r", name: "Market", modified: at(1));
      Device a = Device("a", folder);
      await addTravel(a);
      await chooseTravel(a);
      // A device that is not upgraded renamed the receipt later and uploaded its file.
      File old = await databaseBeforeCompositeCategories('${folder.path}/old.sqlite',
          compositePk: "r", name: "Market renamed", modified: at(5));
      await remote.shared.upload(sharedDatabaseName, "application/x-sqlite3", old.readAsBytesSync());

      expect((await a.sync(remote, clock: clock)).uploaded, isTrue);
      expect(await headers(a), [("Market renamed", "travel", "flights")]);

      // The old device upgrades: its own version has no category either.
      Device b = Device("old", folder);
      expect(await headers(b), [("Market renamed", null, null)]);
      await b.sync(remote, clock: clock);
      expect(await headers(b), [("Market renamed", "travel", "flights")]);
      await settle([a, b]);
      await a.db.close();
      await b.db.close();
    });

    test('an edit made before the upgrade keeps the category that another device chose', () async {
      await databaseBeforeCompositeCategories('${folder.path}/a.sqlite',
          compositePk: "r", name: "Market", modified: at(1));
      await databaseBeforeCompositeCategories('${folder.path}/b.sqlite',
          compositePk: "r", name: "Market renamed", modified: at(5));
      Device a = Device("a", folder);
      await addTravel(a);
      await chooseTravel(a);
      await a.sync(remote, clock: clock);

      Device b = Device("b", folder);
      expect((await b.sync(remote, clock: clock)).uploaded, isTrue);
      expect(await headers(b), [("Market renamed", "travel", "flights")]);
      await a.sync(remote, clock: clock);
      expect(await headers(a), [("Market renamed", "travel", "flights")]);
      await settle([b, a]);
      await a.db.close();
      await b.db.close();
    });

    test('a newer choice replaces an older one', () async {
      await databaseBeforeCompositeCategories('${folder.path}/a.sqlite',
          compositePk: "r", name: "Market", modified: at(1));
      Device a = Device("a", folder);
      await addTravel(a);
      await chooseTravel(a);
      Device b = Device("b", folder);
      await a.sync(remote, clock: clock);
      await b.sync(remote, clock: clock);
      global.database = b.db;
      CompositeDraft draft = (await loadCompositeDraft(b.db, "r"))!
        ..categoryPk = "household"
        ..subCategoryPk = null;
      await saveComposite(b.db, draft, modifiedAt: at(6));
      await b.sync(remote, clock: clock);
      await a.sync(remote, clock: clock);
      expect(await headers(a), [("Market", "household", null)]);
      await a.db.close();
      await b.db.close();
    });

    test('a chosen category and a repeat day both survive one file from an older app', () async {
      const String repeatingRent =
          "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, wallet_fk, "
          "date_created, date_time_modified, type, reoccurrence, period_length) "
          "VALUES ('rent', ?, -900, '', 'household', 'card', 0, ?, ?, ?, 1)";
      List<Object?> rent(String name, DateTime modified) => [
            name,
            modified.millisecondsSinceEpoch ~/ 1000,
            TransactionSpecialType.repetitive.index,
            BudgetReoccurence.monthly.index,
          ];
      await databaseBeforeCompositeCategories('${folder.path}/a.sqlite',
          compositePk: "r", name: "Market", modified: at(1));
      Device a = Device("a", folder);
      await addTravel(a);
      await chooseTravel(a);
      await a.db.customStatement(repeatingRent, rent("Rent", at(1)));
      await (a.db.update(a.db.transactions)..where((t) => t.transactionPk.equals("rent")))
          .write(const TransactionsCompanion(repeatDay: Value(31)));

      // The older app changed both rows later.
      File old = await databaseBeforeCompositeCategories('${folder.path}/old.sqlite',
          compositePk: "r", name: "Market renamed", modified: at(5));
      Database raw = sqlite3.open(old.path);
      raw.execute(repeatingRent, rent("Flat", at(5)));
      raw.close();
      await remote.shared.upload(sharedDatabaseName, "application/x-sqlite3", old.readAsBytesSync());

      expect((await a.sync(remote, clock: clock)).uploaded, isTrue);
      Device c = Device("c", folder);
      await c.sync(remote, clock: clock);
      for (Device device in [a, c]) {
        expect(await headers(device), [("Market renamed", "travel", "flights")],
            reason: device.name);
        Transaction flat = await device.db.getTransactionFromPk("rent");
        expect([flat.name, flat.repeatDay], ["Flat", 31], reason: device.name);
      }
      await settle([a, c]);
      await a.db.close();
      await c.db.close();
    });

    for (final (String deleted, (String?, String?) left) in [
      ("travel", (null, null)),
      ("flights", ("travel", null)),
    ]) {
      test('a kept category ends when another device deleted "$deleted"', () async {
        await databaseBeforeCompositeCategories('${folder.path}/a.sqlite',
            compositePk: "r", name: "Market", modified: at(1));
        await databaseBeforeCompositeCategories('${folder.path}/b.sqlite',
            compositePk: "r", name: "Market renamed", modified: at(5));
        Device a = Device("a", folder);
        await addTravel(a);
        await chooseTravel(a);
        // The choice comes before the deletion.
        await (a.db.update(a.db.categories))
            .write(CategoriesCompanion(dateTimeModified: Value(at(2))));
        Device b = Device("b", folder);
        await addTravel(b);
        global.database = b.db;
        await b.db.deleteCategory(deleted, 9);
        await b.sync(remote, clock: clock);
        await a.sync(remote, clock: clock);
        await b.sync(remote, clock: clock);
        for (Device device in [a, b]) {
          expect(await headers(device), [("Market renamed", left.$1, left.$2)],
              reason: device.name);
        }
        await settle([a, b]);
        await a.db.close();
        await b.db.close();
      });
    }

    test('a category deleted on one device leaves the receipts of every device', () async {
      await databaseBeforeCompositeCategories('${folder.path}/a.sqlite',
          compositePk: "r", name: "Market", modified: at(1));
      Device a = Device("a", folder);
      await addTravel(a);
      await chooseTravel(a);
      // Using the category stamps it with the real time. Only a deletion after that second syncs.
      await (a.db.update(a.db.categories))
          .write(CategoriesCompanion(dateTimeModified: Value(at(2))));
      Device b = Device("b", folder);
      await a.sync(remote, clock: clock);
      await b.sync(remote, clock: clock);
      expect(await headers(b), [("Market", "travel", "flights")]);

      global.database = a.db;
      await a.db.deleteCategory("travel", 9);
      await a.sync(remote, clock: clock);
      await b.sync(remote, clock: clock);
      expect(await headers(a), [("Market", null, null)]);
      expect(await headers(b), [("Market", null, null)]);
      expect(await itemsOf(b.db, "r"), hasLength(2));
      await settle([a, b]);
      await a.db.close();
      await b.db.close();
    });
  });

  test('a purchase deleted on one device loses the refund another device linked to it', () async {
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    Future<void> insert(Device d, String pk, double amount, {String? linkedTo}) =>
        d.db.into(d.db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: Value(pk),
              name: pk,
              amount: amount,
              note: "",
              categoryFk: "clothing",
              income: Value(amount > 0),
              dateTimeModified: Value(at(2)),
              linkedTransactionFk: Value(linkedTo),
              linkType: Value(linkedTo == null ? null : TransactionLinkType.refund),
            ));
    for (Device d in [a, b]) {
      await d.db.into(d.db.categories).insert(CategoriesCompanion.insert(
          categoryPk: Value("clothing"), name: "Clothing", order: 0,
          dateTimeModified: Value(at(0))));
    }
    await insert(a, "shoes", -120);
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);

    await a.deleteTransaction("shoes");
    await insert(b, "back", 40, linkedTo: "shoes");
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);
    await a.sync(remote, clock: clock);
    for (Device d in [a, b]) {
      Transaction back = (await d.db.tryGetTransactionFromPk("back"))!;
      expect([back.linkedTransactionFk, back.linkType, back.amount], [null, null, 40],
          reason: d.name);
      expect(await d.db.tryGetTransactionFromPk("shoes"), isNull);
    }
    await a.db.close();
    await b.db.close();
  });

  group('the two sides of a transfer', () {
    Future<void> insert(Device d, String pk, double amount, String wallet,
            {String? names, DateTime? modified, int second = 0}) =>
        d.db.into(d.db.transactions).insert(
              TransactionsCompanion.insert(
                transactionPk: Value(pk),
                name: pk,
                amount: amount,
                note: "",
                categoryFk: "0",
                walletFk: Value(wallet),
                income: Value(amount > 0),
                pairedTransactionFk: Value(names),
                dateCreated: Value(DateTime(2026, 1, 1, 8, 0, second + (amount > 0 ? 31 : 30))),
                originalDateDue: Value(at(0)),
                dateTimeModified: Value(modified ?? at(1)),
              ),
              mode: InsertMode.insertOrReplace,
            );

    Future<Map<String, String?>> linksOf(Device d) async => {
          for (Transaction t in await d.db.select(d.db.transactions).get())
            t.transactionPk: t.pairedTransactionFk,
        };

    Future<void> prepare(List<Device> devices) async {
      for (Device d in devices) {
        for (String wallet in ["card", "cash", "trip"]) {
          await d.db.into(d.db.wallets).insert(WalletsCompanion.insert(
              walletPk: Value(wallet), name: wallet, order: 0, dateTimeModified: Value(at(0))));
        }
        await d.db.into(d.db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value("0"), name: "Balance Correction", order: 0,
            dateTimeModified: Value(at(0))));
      }
    }

    // Syncs the devices in turn until one round uploads nothing, and returns the number of rounds with an upload.
    Future<int> settleSync(List<Device> devices) async {
      for (int round = 0; ; round++) {
        bool uploaded = false;
        for (Device d in devices) {
          uploaded = (await d.sync(remote, clock: clock)).uploaded || uploaded;
        }
        if (!uploaded) return round;
        expect(round, lessThan(3), reason: "the devices keep answering each other");
      }
    }

    test('stay one to one when two devices link the same row', () async {
      Device a = Device("a", folder);
      Device b = Device("b", folder);
      await prepare([a, b]);
      await insert(a, "in", 100, "cash");
      await a.sync(remote, clock: clock);
      await b.sync(remote, clock: clock);
      await insert(a, "out-a", -100, "card", names: "in");
      await insert(b, "out-b", -40, "trip", names: "in");
      expect(await settleSync([a, b]), lessThanOrEqualTo(2));
      for (Device d in [a, b]) {
        expect(await linksOf(d), {"in": null, "out-a": "in", "out-b": null}, reason: d.name);
      }
      await a.db.close();
      await b.db.close();
    });

    test('lose the link on every device when one side is deleted, and keep a change of the other', () async {
      Device a = Device("a", folder);
      Device b = Device("b", folder);
      await prepare([a, b]);
      await insert(a, "in", 100, "cash");
      await insert(a, "out", -100, "card", names: "in");
      await a.sync(remote, clock: clock);
      await b.sync(remote, clock: clock);
      await insert(b, "out", -90, "card", names: "in", modified: at(5));
      await a.deleteTransaction("in");
      expect(await linksOf(a), {"out": null});
      expect(await settleSync([a, b]), lessThanOrEqualTo(2));
      for (Device d in [a, b]) {
        expect(await linksOf(d), {"out": null}, reason: d.name);
        expect((await d.db.getTransactionFromPk("out")).amount, -90, reason: d.name);
      }
      await a.db.close();
      await b.db.close();
    });

    // Two devices that upgraded with different rows linked "both" to a row that only they had.
    for (bool bothIsNamed in [false, true]) {
      test('stay one to one when two upgrades link different rows, '
          '${bothIsNamed ? "to the same one" : "from the same one"}', () async {
        for (String name in ["a", "b"]) {
          await databaseWithTransfers('${folder.path}/$name.sqlite', modified: at(1), rows: [
            bothIsNamed ? ("both", 900, "cash", 1, null) : ("both", -900, "cash", 0, null),
            bothIsNamed ? ("only-$name", -900, "card", 0, null) : ("only-$name", 900, "card", 1, null),
          ]);
        }
        Device a = Device("a", folder);
        Device b = Device("b", folder);
        for (Device d in [a, b]) {
          expect((await linksOf(d)).values.nonNulls, hasLength(1), reason: d.name);
        }
        expect(await settleSync([a, b]), lessThanOrEqualTo(2));
        Map<String, String?> links = await linksOf(a);
        expect(links.values.nonNulls, hasLength(1));
        expect(links, hasLength(3));
        expect(await linksOf(b), links);
        await a.db.close();
        await b.db.close();
      });
    }

    test('get the same links on two devices that upgrade, also with different rows', () async {
      // Each device has the same old transfers. The second one also holds a correction that it never synced, so the
      // sides of one transfer have two candidates there.
      Future<File> oldFile(String name, {bool withAnother = false}) => databaseWithTransfers(
            '${folder.path}/$name.sqlite',
            modified: at(1),
            rows: [
              ("rent-out", -900, "card", 0, null),
              ("rent-in", 900, "cash", 1, null),
              ("trip-out", -50, "card", 3600, null),
              ("trip-in", 50, "cash", 3601, null),
              if (withAnother) ("trip-too", 50, "trip", 3601, null),
            ],
          );
      await oldFile("a");
      await oldFile("b", withAnother: true);
      File shared = await oldFile("old-upload");
      await remote.shared.upload(sharedDatabaseName, "", shared.readAsBytesSync());
      Device a = Device("a", folder);
      Device b = Device("b", folder);
      expect((await linksOf(a))["trip-out"], "trip-in");
      expect((await linksOf(b))["trip-out"], isNull);
      expect(await settleSync([a, b]), lessThanOrEqualTo(2));
      for (Device d in [a, b]) {
        expect(await linksOf(d), {
          "rent-out": "rent-in",
          "rent-in": null,
          "trip-out": "trip-in",
          "trip-in": null,
          "trip-too": null,
        }, reason: d.name);
      }
      await a.db.close();
      await b.db.close();
    });
  });

  group("an open list", () {
    late Device a, b;
    late ExternalAccount account;
    late String bankRow;

    // Two devices that hold the same purchase and the same bank row, which nothing links yet.
    setUp(() async {
      await loadTestSettings({});
      a = Device("a", folder);
      b = Device("b", folder);
      global.database = a.db;
      await a.db.into(a.db.wallets).insert(
          WalletsCompanion.insert(
              walletPk: const Value("card"),
              name: "Card",
              order: 0,
              currency: const Value("ron"),
              dateTimeModified: Value(at(0))),
          mode: InsertMode.insertOrReplace);
      await a.db.into(a.db.categories).insert(CategoriesCompanion.insert(
          categoryPk: const Value("food"),
          name: "Food",
          order: 0,
          dateTimeModified: Value(at(0))));
      account = await a.db.externalAccountsDao.createAccount(
          walletPk: "card",
          currency: "ron",
          name: "Northbank",
          kind: ExternalAccountKind.card,
          matchFrom: DateTime(2026, 10, 1));
      ExternalSource source = await a.db.externalAccountsDao.sourceOfKind(
          account.externalAccountPk, ExternalSourceKind.notification,
          label: "Notifications");
      await a.db.into(a.db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: const Value("lunch"),
          name: "Lunch",
          amount: -30,
          note: "",
          categoryFk: "food",
          walletFk: const Value("card"),
          dateCreated: Value(DateTime(2026, 12, 3, 12)),
          dateTimeModified: Value(at(1))));
      await ExternalImporter(a.db).apply(ExternalImportRequest(
          accountPk: account.externalAccountPk,
          sourcePk: source.externalSourcePk,
          rows: [
            ParsedRow(
                eventDate: DateTime(2026, 12, 3),
                amount: -30,
                counterparty: "PAYPOINT",
                sourceId: "n1",
                status: ExternalRowStatus.booked),
          ]));
      bankRow = (await a.db.select(a.db.externalTransactions).getSingle()).externalTransactionPk;
    });
    tearDown(() async {
      await a.db.close();
      await b.db.close();
    });

    for (bool made in [true, false]) {
      test("follows a link ${made ? "made" : "removed"} on another device", () async {
        if (!made) {
          await linkExternal(a.db, bankRow, const CashcavalEntryRef(transactionPk: "lunch"));
          // The removal below is newer.
          await a.db.update(a.db.externalMatchDecisions).write(
              ExternalMatchDecisionsCompanion(dateTimeModified: Value(at(5))));
        }
        await a.sync(remote, clock: clock);
        await b.sync(remote, clock: clock);
        List<Set<String>> seen = [];
        StreamSubscription<LinkedEntries> watch =
            watchLinkedEntries(b.db).listen((l) => seen.add(l.keys));
        await waitUntil(() => seen.isNotEmpty);
        expect(seen, [made ? <String>{} : {"t:lunch"}]);

        global.database = a.db;
        if (made) {
          await linkExternal(a.db, bankRow, const CashcavalEntryRef(transactionPk: "lunch"));
        } else {
          await unlinkExternal(a.db, bankRow);
        }
        await a.sync(remote, clock: clock);
        await b.sync(remote, clock: clock);
        await waitUntil(() => seen.length > 1);
        expect(seen.last, made ? {"t:lunch"} : <String>{});
        await watch.cancel();
      });
    }

    test("follows an external account that another device unlinked, with its rows", () async {
      await a.sync(remote, clock: clock);
      await b.sync(remote, clock: clock);
      List<int> accounts = [];
      List<int> rows = [];
      List<StreamSubscription> watches = [
        b.db.select(b.db.externalAccounts).watch().listen((l) => accounts.add(l.length)),
        b.db.select(b.db.externalSourceRows).watch().listen((l) => rows.add(l.length)),
      ];
      await waitUntil(() => accounts.isNotEmpty && rows.isNotEmpty);
      expect((accounts, rows).toString(), ([1], [1]).toString());

      global.database = a.db;
      await a.db.externalAccountsDao.unlinkAccount(account.externalAccountPk);
      await a.sync(remote, clock: clock);
      await b.sync(remote, clock: clock);
      await waitUntil(() => accounts.last == 0 && rows.last == 0);
      expect((accounts.last, rows.last), (0, 0));
      for (StreamSubscription watch in watches) {
        await watch.cancel();
      }
    });

    test("hears nothing of a merge without changes", () async {
      await a.sync(remote, clock: clock);
      await b.sync(remote, clock: clock);
      await a.sync(remote, clock: clock);
      Set<String> updated = {};
      StreamSubscription<Set<TableUpdate>> updates = b.db
          .tableUpdates()
          .listen((tables) => updated.addAll([for (TableUpdate t in tables) t.table]));
      expect((await b.sync(remote, clock: clock)).appliedChanges, 0);
      await pumpEventQueue();
      expect(updated.intersection({for (SyncedTable t in syncedTables) t.name}), isEmpty);
      await updates.cancel();
    });

    test("refreshes during the sync, so the merge starts neither a sync nor endless matching",
        () async {
      await a.sync(remote, clock: clock);
      await b.sync(remote, clock: clock);
      bool syncing = false;
      int during = 0;
      int after = 0;
      // The app starts a sync for each of these, but not while one runs.
      StreamSubscription<dynamic> changes = b.db
          .watchAllForAutoSync()
          .listen((_) => syncing ? during++ : after++);
      // One event for what was written before.
      await waitUntil(() => after == 1);
      after = 0;

      global.database = a.db;
      await a.db.into(a.db.pinnedTransactions).insert(
          PinnedTransactionsCompanion.insert(transactionPk: "lunch", order: 0));
      await linkExternal(a.db, bankRow, const CashcavalEntryRef(transactionPk: "lunch"));
      await a.sync(remote, clock: clock);
      syncing = true;
      SyncResult result = await b.sync(remote, clock: clock);
      syncing = false;
      expect(result.uploaded, isFalse);
      Set<String> updated = {};
      StreamSubscription<Set<TableUpdate>> updates = b.db
          .tableUpdates()
          .listen((tables) => updated.addAll([for (TableUpdate t in tables) t.table]));
      // The run that the merge schedules finds nothing to write, so it schedules no other one.
      expect(await runMatchingForAll(b.db), isFalse);
      await pumpEventQueue();
      expect(updated, isEmpty);
      expect((during > 0, after), (true, 0));
      await updates.cancel();
      await changes.cancel();
    });
  });
}

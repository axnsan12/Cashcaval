import 'dart:convert';
import 'dart:io';

import 'package:budget/database/rowVersions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/reconcile.dart' show balanceTypeBit;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'generated_migrations/schema.dart';
import 'helpers/old_database.dart';
import 'helpers/schema_helpers.dart';
import 'helpers/throwaway_database.dart';

// The columns Cashcaval adds to Cashew's tables.
const Map<String, List<String>> cashcavalColumns = {
  'transactions': [
    'exchange_rate',
    'exchange_rate_currency',
    'exchange_rate_origin',
    'composite_fk',
    'composite_order',
    'quantity',
    'quantity_unit',
    'unit_price',
    'linked_transaction_fk',
    'linked_composite_fk',
    'link_type',
    'repeat_day',
    'original_amount',
    'original_currency',
    'amount_source',
  ],
};

// The indexes Cashcaval adds on columns that Cashew's tables already have.
const Set<String> cashcavalIndexes = {'transaction_to_tag_links_tag'};

// Returns a table's description without the columns Cashcaval adds to it, and without the indexes and
// foreign keys on those columns.
Map withoutCashcavalColumns(String table, Map description) {
  List<String> added = cashcavalColumns[table] ?? [];
  bool onCashcavalColumn(String entry, String separator) =>
      added.contains(entry.split(separator).last.split(' ').first) ||
      added.contains(entry.split(' ').first);
  return {
    ...description,
    'columns': [
      for (String column in description['columns'] as List)
        if (!added.contains(column.split(' ').first)) column,
    ],
    'indexes': [
      for (String index in description['indexes'] as List)
        if (!onCashcavalColumn(index, ': ') &&
            !cashcavalIndexes.contains(index.split(': ').first))
          index,
    ],
    'foreignKeys': [
      for (String key in description['foreignKeys'] as List)
        if (!onCashcavalColumn(key, ' -> ')) key,
    ],
  };
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late SchemaVerifier verifier;

  setUpAll(() {
    verifier = SchemaVerifier(GeneratedHelper());
  });

  Future<Map<String, Object?>> expectedSchema() async =>
      describeSchema(rawQuery((await verifier.schemaAt(schemaVersionGlobal))
          .rawDatabase));

  // Every schema version Cashcaval or Cashew may hand us, from the oldest stored dump. Upgrades from
  // before v45 keep two quirks of upstream's old migrations: budgets keeps the dropped
  // all_category_fks column, and budgets.wallet_fk has no default. For those versions, check that
  // every expected table, column and index exists.
  for (int from in GeneratedHelper.versions.where((v) => v < schemaVersionGlobal)) {
    test('migrates from v$from to v$schemaVersionGlobal', () async {
      FinanceDatabase db = FinanceDatabase(await verifier.startAt(from));
      Map<String, Object?> actual = await describeSchema(driftQuery(db));
      Map<String, Object?> expected = await expectedSchema();
      if (from >= 45) {
        expect(actual, expected);
      } else {
        String columnName(String column) => column.split(' ').first;
        for (MapEntry<String, Object?> table in expected.entries) {
          Map expectedTable = table.value as Map;
          Map? actualTable = actual[table.key] as Map?;
          expect(actualTable, isNotNull, reason: 'table ${table.key}');
          expect(
              (actualTable!['columns'] as List).map((c) => columnName(c)),
              containsAll(
                  (expectedTable['columns'] as List).map((c) => columnName(c))),
              reason: 'columns of ${table.key}');
          expect(actualTable['indexes'], expectedTable['indexes'],
              reason: 'indexes of ${table.key}');
        }
      }
      expect(
          (await db.customSelect('PRAGMA user_version').getSingle())
              .read<int>('user_version'),
          schemaVersionGlobal);
      await db.close();
    });
  }

  for (final (String file, int version) in [
    ('cashew_schema_v46.sql', 46),
    ('cashew_schema_v48.sql', 48),
  ]) {
    test('migrates Cashew\'s real v$version schema to its real v49 tables and Cashcaval\'s own',
        () async {
      // A real timestamp for Cashew's frozen defaults, as drift's own tables have.
      Database cashew = cashewSchema('cashew_schema_v49.sql', 49,
          frozenTimestamp: '1767225600');
      // Cashew's exports leave out the v49 indexes, so add them as the app creates them.
      for (String index in File('test/fixtures/cashew_schema_v49_indexes.sql')
          .readAsLinesSync()) {
        if (index.trim().isNotEmpty) cashew.execute(index);
      }
      FinanceDatabase db = FinanceDatabase(
          NativeDatabase.opened(cashewSchema(file, version,
              frozenTimestamp: '1767225600')));
      Map<String, Object?> actual = await describeSchema(driftQuery(db));
      Map<String, Object?> cashewTables = await describeSchema(rawQuery(cashew));
      expect({
        for (String table in cashewTables.keys)
          table: withoutCashcavalColumns(table, actual[table] as Map),
      }, cashewTables);
      expect(actual, await expectedSchema());
      await db.close();
      cashew.dispose();
    });
  }

  test('renumbers delete logs to the Cashew 6.x enum order', () async {
    final schema = await verifier.schemaAt(46);
    // Types in 5.4.3 numbering: 4 Transaction, 6 ScannerTemplate, 7 Objective, 8 Unused.
    schema.rawDatabase.execute(
      'INSERT INTO delete_logs (delete_log_pk, entry_pk, type, date_time_modified) VALUES '
      "('a', 'transaction', 4, 0), ('b', 'template', 6, 0), "
      "('c', 'objective', 7, 0), ('d', 'unused', 8, 0)",
    );
    FinanceDatabase db = FinanceDatabase(schema.newConnection());
    List<DeleteLog> logs = await (db.select(db.deleteLogs)
          ..orderBy([(log) => OrderingTerm.asc(log.deleteLogPk)]))
        .get();
    expect(
      logs.map((log) => [log.deleteLogPk, log.type]).toList(),
      [
        ['a', DeleteLogType.Transaction],
        ['c', DeleteLogType.Objective],
        ['d', DeleteLogType.Unused],
      ],
    );
    await db.close();
  });

  test('a Cashew v49 file becomes a Cashcaval file with empty Cashcaval tables', () async {
    final schema = await verifier.schemaAt(49);
    schema.rawDatabase.execute(
        "INSERT INTO categories (category_pk, name, date_created, \"order\", income) "
        "VALUES ('c1', 'Food', 0, 0, 0)");
    FinanceDatabase db = FinanceDatabase(schema.newConnection());
    expect((await db.select(db.categories).get()).map((c) => c.name), ["Food"]);
    expect(await db.select(db.customCurrencies).get(), isEmpty);
    expect(await db.select(db.customRates).get(), isEmpty);
    expect(await db.select(db.pinnedTransactions).get(), isEmpty);
    expect(await db.select(db.exchangeRates).get(), isEmpty);
    expect(await db.select(db.compositeTransactions).get(), isEmpty);
    expect(await db.select(db.externalAccounts).get(), isEmpty);
    expect(await db.select(db.externalSourceRows).get(), isEmpty);
    expect(await db.select(db.merchantRenameRules).get(), isEmpty);
    expect(
        (await db.customSelect('PRAGMA application_id').getSingle())
            .read<int>('application_id'),
        cashcavalApplicationId);
    await db.close();
  });

  test('v1000 transactions keep their data and get no fixed rate', () async {
    final schema = await verifier.schemaAt(1000);
    schema.rawDatabase.execute(
        "INSERT INTO categories (category_pk, name, date_created, \"order\", income) "
        "VALUES ('c1', 'Food', 0, 0, 0)");
    schema.rawDatabase.execute(
        "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, "
        "wallet_fk, date_created, income, paid, skip_paid) "
        "VALUES ('t1', 'Lunch', -12.5, 'with friends', 'c1', '0', 1700000000, 0, 1, 0)");
    FinanceDatabase db = FinanceDatabase(schema.newConnection());
    Transaction t = await (db.select(db.transactions)).getSingle();
    expect([t.name, t.amount, t.note], ['Lunch', -12.5, 'with friends']);
    expect([t.exchangeRate, t.exchangeRateCurrency, t.exchangeRateOrigin],
        [null, null, null]);
    expect(await db.select(db.exchangeRates).get(), isEmpty);
    await db.close();
  });

  test('v1001 transactions keep their data and are not items', () async {
    final schema = await verifier.schemaAt(1001);
    schema.rawDatabase.execute(
        "INSERT INTO categories (category_pk, name, date_created, \"order\", income) "
        "VALUES ('c1', 'Food', 0, 0, 0)");
    schema.rawDatabase.execute(
        "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, "
        "wallet_fk, date_created, income, paid, skip_paid, exchange_rate, "
        "exchange_rate_currency) "
        "VALUES ('t1', 'Groceries', -84.2, '', 'c1', '0', 1700000000, 0, 1, 0, 4.97, 'ron')");
    FinanceDatabase db = FinanceDatabase(schema.newConnection());
    Transaction t = await (db.select(db.transactions)).getSingle();
    expect([t.name, t.amount, t.exchangeRate, t.exchangeRateCurrency],
        ['Groceries', -84.2, 4.97, 'ron']);
    expect([t.compositeFk, t.compositeOrder, t.quantity, t.quantityUnit, t.unitPrice],
        [null, null, null, null, null]);
    expect(await db.select(db.compositeTransactions).get(), isEmpty);
    await db.close();
  });

  test('v1002 transactions keep their data and have no links', () async {
    final schema = await verifier.schemaAt(1002);
    schema.rawDatabase.execute(
        "INSERT INTO categories (category_pk, name, date_created, \"order\", income) "
        "VALUES ('c1', 'Clothing', 0, 0, 0)");
    schema.rawDatabase.execute(
        "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, "
        "wallet_fk, date_created, income, paid, skip_paid, quantity) "
        "VALUES ('t1', 'Running shoes', -120, '', 'c1', '0', 1700000000, 0, 1, 0, 1)");
    FinanceDatabase db = FinanceDatabase(schema.newConnection());
    Transaction t = await (db.select(db.transactions)).getSingle();
    expect([t.name, t.amount, t.quantity], ['Running shoes', -120, 1]);
    expect([t.linkedTransactionFk, t.linkType], [null, null]);
    await db.close();
  });

  test('v1003 scanner templates become notification templates, once', () async {
    final schema = await verifier.schemaAt(1003);
    schema.rawDatabase.execute(
        "INSERT INTO categories (category_pk, name, date_created, \"order\", income) "
        "VALUES ('c1', 'Transport', 0, 0, 0)");
    schema.rawDatabase.execute(
        "INSERT INTO scanner_templates (scanner_template_pk, date_created, date_time_modified, "
        "template_name, contains, title_transaction_before, title_transaction_after, "
        "amount_transaction_before, amount_transaction_after, default_category_fk, wallet_fk, "
        "\"ignore\") VALUES ('s1', 0, 0, 'Northbank card', 'Northbank', 'at ', '.', "
        "'paid ', ' RON', 'c1', '0', 0)");
    FinanceDatabase db = FinanceDatabase(schema.newConnection());
    List<ExternalParseTemplate> templates = await db.select(db.externalParseTemplates).get();
    expect(templates, hasLength(1));
    ExternalParseTemplate template = templates.single;
    expect([template.kind, template.origin, template.scannerTemplateFk, template.name], [
      ExternalTemplateKind.notification,
      ExternalTemplateOrigin.cashewImport,
      's1',
      'Northbank card',
    ]);
    expect(jsonDecode(template.definition), {
      "type": "delimiters",
      "contains": "Northbank",
      "titleBefore": "at ",
      "titleAfter": ".",
      "amountBefore": "paid ",
      "amountAfter": " RON",
      "defaultTitle": null,
      "defaultCategoryFk": "c1",
      "walletFk": "0",
    });
    // Cashew's table stays as it was, for Export to Cashew.
    expect((await db.select(db.scannerTemplates).get()).single.scannerTemplatePk, 's1');
    expect(await db.externalAccountsDao.convertCashewScannerTemplates(), 0);
    expect(await db.select(db.externalParseTemplates).get(), hasLength(1));
    expect(template.externalParseTemplatePk, "cashew-s1");

    // A copy that another device converted under its own key arrives by sync, and a source uses it.
    await db.customStatement(
      "INSERT INTO external_parse_templates (external_parse_template_pk, kind, name, definition, "
      "origin, scanner_template_fk, date_created) VALUES ('other-device', ?, 'Northbank card', ?, ?, "
      "'s1', 0)",
      [
        ExternalTemplateKind.notification.index,
        template.definition,
        ExternalTemplateOrigin.cashewImport.index,
      ],
    );
    ExternalAccount account = await db.externalAccountsDao.createAccount(
      walletPk: "0",
      currency: "ron",
      name: "Northbank card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10, 1),
    );
    ExternalSource source = await db.externalAccountsDao.sourceOfKind(
      account.externalAccountPk,
      ExternalSourceKind.notification,
      label: "Notifications",
    );
    await db.externalAccountsDao.setSourceConfig(source.externalSourcePk, "templatePk", "other-device");
    expect(await db.externalAccountsDao.convertCashewScannerTemplates(), 0);
    expect(
      (await db.select(db.externalParseTemplates).get()).map((t) => t.externalParseTemplatePk),
      ["cashew-s1"],
    );
    ExternalSource moved = (await db.externalAccountsDao.getSource(source.externalSourcePk))!;
    expect(db.externalAccountsDao.configOf(moved)["templatePk"], "cashew-s1");
    expect(
      (await db.select(db.deleteLogs).get()).map((l) => (l.type, l.entryPk)),
      contains((DeleteLogType.ExternalParseTemplate, "other-device")),
    );
    await db.close();
  });

  test('a v1004 file keeps its tags and links and gets empty people tables', () async {
    final schema = await verifier.schemaAt(1004);
    schema.rawDatabase.execute(
        "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, date_created) "
        "VALUES ('t1', 'Lunch', -5, 'with @ana #trip', '0', 0)");
    schema.rawDatabase.execute(
        "INSERT INTO tags (tag_pk, name, \"order\", date_created) VALUES ('g1', 'trip', 0, 0)");
    schema.rawDatabase.execute(
        "INSERT INTO transaction_to_tag_links (transaction_pk, tag_pk) VALUES ('t1', 'g1')");
    FinanceDatabase db = FinanceDatabase(schema.newConnection());
    expect(await db.getTagPksOfTransaction('t1'), ['g1']);
    expect(await db.select(db.people).get(), isEmpty);
    expect(await db.select(db.transactionToPersonLinks).get(), isEmpty);
    expect(await db.select(db.transactionDismissedHashtags).get(), isEmpty);
    expect(
        (await db.select(db.transactions).getSingle()).note, 'with @ana #trip');
    await db.close();
  });

  test('a v1005 file keeps the dates of its repeating transactions and gets no repeat day', () async {
    final schema = await verifier.schemaAt(1005);
    int seconds(DateTime date) => date.millisecondsSinceEpoch ~/ 1000;
    DateTime january = DateTime(2027, 1, 31, 9);
    // Started on January 31 and moved to March 3 by the month arithmetic of schema 1005.
    DateTime drifted = DateTime(2027, 3, 3, 9);
    for (final (String pk, DateTime date) in [('rent', january), ('gym', drifted)]) {
      schema.rawDatabase.execute(
          "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, date_created, "
          "type, reoccurrence, period_length) VALUES (?, ?, -5, '', '0', ?, ?, ?, 1)",
          [
            pk,
            pk,
            seconds(date),
            TransactionSpecialType.repetitive.index,
            BudgetReoccurence.monthly.index,
          ]);
    }
    FinanceDatabase db = FinanceDatabase(schema.newConnection());
    Map<String, Transaction> rows = {
      for (Transaction t in await db.select(db.transactions).get()) t.transactionPk: t,
    };
    expect([rows['rent']!.dateCreated, rows['rent']!.repeatDay], [january, null]);
    expect([rows['gym']!.dateCreated, rows['gym']!.repeatDay], [drifted, null]);
    await db.close();
  });

  // drift stores the version once the upgrade is done, so an upgrade that is cut off runs again on a file
  // that has some of the changes, under its old version.
  group('an upgrade that was cut off', () {
    List<int> repeatableVersions =
        GeneratedHelper.versions.where((v) => v >= newestCashewSchemaVersion).toList();

    Future<void> insertRent(InitializedSchema schema) async => schema.rawDatabase.execute(
        "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, date_created) "
        "VALUES ('rent', 'Rent', -900, '', '0', 0)");

    Future<void> expectUpgraded(FinanceDatabase db, String reason) async {
      expect(await describeSchema(driftQuery(db)), await expectedSchema(), reason: reason);
      Transaction rent = await db.select(db.transactions).getSingle();
      expect([rent.name, rent.amount], ['Rent', -900], reason: reason);
      expect((await db.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'),
          schemaVersionGlobal, reason: reason);
      await db.close();
    }

    for (int from in repeatableVersions.where((v) => v < schemaVersionGlobal)) {
      test('after the last step from v$from opens again', () async {
        final schema = await verifier.schemaAt(from);
        await insertRent(schema);
        FinanceDatabase db = FinanceDatabase(schema.newConnection());
        await db.customSelect('SELECT 1').get();
        await db.close();
        schema.rawDatabase.execute('PRAGMA user_version = $from');
        await expectUpgraded(FinanceDatabase(schema.newConnection()), 'from v$from');
      });
    }

    // Every new column of a step makes one more half-done file.
    for (int i = 0; i + 1 < repeatableVersions.length; i++) {
      int from = repeatableVersions[i], to = repeatableVersions[i + 1];
      test('between the columns of the step from v$from to v$to opens again', () async {
        List<Map<String, Object?>> tables = await rawQuery(
                (await verifier.schemaAt(to)).rawDatabase)(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'");
        final before = await verifier.schemaAt(from);
        final after = await verifier.schemaAt(to);
        // The SQL that adds each new column to a table that exists in the old version.
        List<String> additions = [];
        for (String table in tables.map((row) => row['name'] as String)) {
          Set<Object?> old = before.rawDatabase
              .select('PRAGMA table_info("$table")').map((row) => row['name']).toSet();
          if (old.isEmpty) continue;
          for (final row in after.rawDatabase.select('PRAGMA table_info("$table")')) {
            if (old.contains(row['name'])) continue;
            Iterable<String> target = after.rawDatabase
                .select('PRAGMA foreign_key_list("$table")')
                .where((key) => key['from'] == row['name'])
                .map((key) => ' REFERENCES ${key['table']} (${key['to']})');
            String filled =
                row['notnull'] == 1 ? 'NOT NULL DEFAULT ${row['dflt_value']}' : 'NULL';
            additions.add('ALTER TABLE "$table" ADD COLUMN "${row['name']}" ${row['type']} $filled'
                '${target.join()}');
          }
        }
        for (int done = 1; done <= additions.length; done++) {
          final schema = await verifier.schemaAt(from);
          await insertRent(schema);
          additions.take(done).forEach(schema.rawDatabase.execute);
          await expectUpgraded(
              FinanceDatabase(schema.newConnection()), '$done of ${additions.length} columns');
        }
      });
    }
  });

  test('a v1005 file keeps its composites, which follow their items', () async {
    Directory folder = Directory.systemTemp.createTempSync('cashcaval-migration');
    addTearDown(() => folder.deleteSync(recursive: true));
    File file = await databaseBeforeCompositeCategories('${folder.path}/old.sqlite',
        compositePk: "r", name: "Market", modified: DateTime(2026, 1, 2));
    FinanceDatabase db = FinanceDatabase(throwawayDatabase(file));
    CompositeTransaction header = await db.select(db.compositeTransactions).getSingle();
    expect([header.name, header.categoryFk, header.subCategoryFk], ["Market", null, null]);
    // The migration is no edit, so the row does not win over another device's version.
    expect(header.dateTimeModified, DateTime(2026, 1, 2));
    expect((await itemsOf(db, "r")).map((t) => (t.amount, t.categoryFk)),
        [(-10, "groceries"), (-20, "household")]);
    expect((await loadAllComposites(db)).categoryByComposite["r"]?.categoryPk, "household");
    await db.close();
  });

  test('a v1006 file keeps its repeat days and its composites', () async {
    final schema = await verifier.schemaAt(1006);
    schema.rawDatabase.execute(
        "INSERT INTO composite_transactions (composite_pk, name, total, date_created) "
        "VALUES ('r', 'Market', -12, 0)");
    for (final (String pk, String? composite, int? day) in [
      ('rent', null, 31),
      ('bread', 'r', null),
      ('soap', 'r', null),
    ]) {
      schema.rawDatabase.execute(
          "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, date_created, "
          "repeat_day, composite_fk) VALUES (?, ?, -6, '', '0', 0, ?, ?)",
          [pk, pk, day, composite]);
    }
    FinanceDatabase db = FinanceDatabase(schema.newConnection());
    expect((await db.tryGetTransactionFromPk('rent'))!.repeatDay, 31);
    CompositeTransaction header = await db.select(db.compositeTransactions).getSingle();
    expect([header.name, header.total, header.categoryFk, header.subCategoryFk],
        ['Market', -12, null, null]);
    expect(await itemsOf(db, 'r'), hasLength(2));
    await db.close();
  });

  test('a v1008 file gets a clean slate without a balance for each external account', () async {
    final schema = await verifier.schemaAt(1008);
    int seconds(DateTime d) => d.millisecondsSinceEpoch ~/ 1000;
    DateTime created = DateTime(2026, 11, 20, 9);
    schema.rawDatabase.execute(
      "INSERT INTO wallets (wallet_pk, name, date_created, \"order\", currency, decimals) "
      "VALUES ('card', 'Card', ${seconds(created)}, 0, 'ron', 2)",
    );
    schema.rawDatabase.execute(
      "INSERT INTO external_accounts (external_account_pk, name, kind, currency, wallet_fk, match_from, "
      "\"order\", date_created, date_time_modified) VALUES ('acc', 'Northbank', 1, 'ron', 'card', "
      "${seconds(DateTime(2026, 11, 14))}, 0, ${seconds(created)}, ${seconds(DateTime(2026, 12, 1))})",
    );
    schema.rawDatabase.execute(
      "INSERT INTO external_balances (external_balance_pk, external_account_fk, type, amount, "
      "reference_date, entered_by_user) VALUES ('r1', 'acc', 6, 10, ${seconds(created)}, 1)",
    );
    // An upgrade that is cut off after its last step starts over.
    for (int run = 0; run < 2; run++) {
      FinanceDatabase db = FinanceDatabase(schema.newConnection());
      Map<String, ExternalBalance> balances = {
        for (ExternalBalance b in await db.select(db.externalBalances).get()) b.externalBalancePk: b,
      };
      expect(balances.keys, unorderedEquals(["r1", "slate-acc"]), reason: "run $run");
      expect(balances["r1"]!.cleanSlate, isFalse);
      ExternalBalance slate = balances["slate-acc"]!;
      expect([slate.cleanSlate, slate.enteredByUser, slate.type, slate.amount, slate.referenceDate],
          [true, true, ExternalBalanceType.other, 0, DateTime(2026, 11, 14)]);
      // The date of the account, so that one which another device changed or deleted wins.
      expect(slate.dateTimeModified, created);
      expect(await db.select(db.transactions).get(), isEmpty);
      await db.close();
      schema.rawDatabase.execute('PRAGMA user_version = 1008');
    }
  });

  test('a v1009 file gives its rows and deletions their modification time as version', () async {
    final schema = await verifier.schemaAt(1009);
    for ((String, Object?) row in [
      ('old', 100),
      ('undated', null),
      ('returned', 300),
      ('readded', 200),
      ('leftover', 100),
    ]) {
      schema.rawDatabase.execute(
        "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, date_created, "
        "date_time_modified) VALUES (?, 'Rent', -900, '', '0', 0, ?)",
        [row.$1, row.$2],
      );
    }
    // 'gone' was deleted twice. 'returned' came back after its deletion, and 'readded' in the same second. The deletion
    // of 'leftover' is newer than the row.
    for ((String, String, int, int) log in [
      ('l1', 'gone', DeleteLogType.Transaction.index, 150),
      ('l2', 'gone', DeleteLogType.Transaction.index, 200),
      ('l3', 'returned', DeleteLogType.Transaction.index, 250),
      ('l4', 'old', DeleteLogType.Budget.index, 400),
      ('l5', 'readded', DeleteLogType.Transaction.index, 200),
      ('l6', 'leftover', DeleteLogType.Transaction.index, 150),
    ]) {
      schema.rawDatabase.execute(
        "INSERT INTO delete_logs (delete_log_pk, entry_pk, type, date_time_modified) VALUES (?, ?, ?, ?)",
        [log.$1, log.$2, log.$3, log.$4],
      );
    }
    // An upgrade that is cut off after its last step starts over.
    for (int run = 0; run < 2; run++) {
      FinanceDatabase db = FinanceDatabase(schema.newConnection());
      Map<String, Map<String, RowVersion>> versions = await readRowVersions(db);
      expect(versions["transactions"]!.map((pk, v) => MapEntry(pk, (v.changedAt, v.deleted))), {
        'old': (100000, false),
        'undated': (0, false),
        'returned': (300000, false),
        'gone': (200000, true),
        'readded': (200001, false),
        'leftover': (150000, true),
      }, reason: "run $run");
      expect(versions["budgets"]!["old"]!.deleted, isTrue);
      expect(versions["transactions"]!.values.map((v) => v.origin).toSet(), {""});
      await db.close();
      schema.rawDatabase.execute('PRAGMA user_version = 1009');
    }
  });

  test('a v1010 file keeps its budgets as they are, and no past period gets values of its own', () async {
    final schema = await verifier.schemaAt(1010);
    schema.rawDatabase.execute(
      "INSERT INTO budgets (budget_pk, name, amount, start_date, end_date, period_length, reoccurrence, "
      "date_created, date_time_modified, \"order\") VALUES ('b', 'Household', 1000, 0, 0, 1, 3, 0, 100, 0)",
    );
    schema.rawDatabase.execute(
      "INSERT INTO row_versions (synced_table, row_pk, changed_at, origin, deleted, unsent) "
      "VALUES ('budgets', 'b', 100250, 'other', 0, 0)",
    );
    FinanceDatabase db = FinanceDatabase(schema.newConnection());
    expect(await db.select(db.budgetSpans).get(), isEmpty);
    Budget budget = await db.select(db.budgets).getSingle();
    expect((budget.amount, budget.dateTimeModified), (1000, DateTime.fromMillisecondsSinceEpoch(100000)));
    expect((await readRowVersions(db)).map((table, rows) => MapEntry(table, rows.toString())),
        {"budgets": {"b": const RowVersion(100250, origin: "other")}.toString()});
    await db.close();
  });

  test('a v1011 file keeps its row versions, and none of them is there to correct', () async {
    final schema = await verifier.schemaAt(1011);
    schema.rawDatabase.execute(
      "INSERT INTO row_versions (synced_table, row_pk, changed_at, origin, deleted, unsent) "
      "VALUES ('transactions', 't', 100250, 'mine', 0, 1)",
    );
    FinanceDatabase db = FinanceDatabase(schema.newConnection());
    StoredRowVersion version = await db.select(db.rowVersions).getSingle();
    expect((version.changedAt, version.origin, version.unsent), (100250, "mine", true));
    expect((version.writtenAt, version.replacedAt), (null, null));
    await db.close();
  });

  test('a file from before the links of old transfers gets them once', () async {
    Directory folder = Directory.systemTemp.createTempSync('cashcaval-migration');
    addTearDown(() => folder.deleteSync(recursive: true));
    DateTime modified = DateTime(2025, 6, 2);
    File file = await databaseWithTransfers('${folder.path}/old.sqlite', modified: modified, rows: [
      // An old transfer, and one with a link.
      ("old-out", -900, "card", 0, null),
      ("old-in", 900, "cash", 1, null),
      ("new-out", -20, "card", 60, "new-in"),
      ("new-in", 20, "cash", 61, null),
      // A copy of its outgoing side in the same minute.
      ("copy", -20, "card", 60, null),
      // An old transfer of which one side was edited to another amount.
      ("fee-out", -100.51, "card", 120, null),
      ("fee-in", 100, "cash", 121, null),
      // Two rows that name the same one.
      ("wrong", -40, "trip", 180, "both"),
      ("right", -70, "trip", 180, "both"),
      ("both", 70, "cash", 181, null),
      // A row that names a missing one.
      ("lone", 12.5, "cash", 240, "gone"),
    ]);
    // An upgrade that is cut off after its last step starts over.
    for (int run = 0; run < 2; run++) {
      FinanceDatabase db =
          FinanceDatabase(throwawayDatabase(file), isMainDatabase: true);
      List<Transaction> rows = await db.select(db.transactions).get();
      expect({
        for (Transaction t in rows)
          if (t.pairedTransactionFk != null) t.transactionPk: t.pairedTransactionFk,
      }, {"old-out": "old-in", "new-out": "new-in", "right": "both"}, reason: "run $run");
      expect(rows.map((t) => t.dateTimeModified).toSet(), {modified});
      // A changed row has the next version, as a cleanup gives it, so another device takes it over the row without
      // the change.
      Map<String, RowVersion> versions = (await readRowVersions(db))["transactions"]!;
      int before = modified.millisecondsSinceEpoch;
      expect({
        for (MapEntry<String, RowVersion> version in versions.entries)
          if (version.value.changedAt != before || version.value.origin != "older")
            version.key: (version.value.changedAt - before, version.value.origin),
      }, {for (String pk in ["old-out", "wrong", "lone"]) pk: (1, "")}, reason: "run $run");
      await db.close();
      Database raw = sqlite3.open(file.path);
      raw.execute('PRAGMA user_version = 1012');
      raw.close();
    }
  });

  test('a file from another device gets links for old transfers and keeps the ones it has', () async {
    Directory folder = Directory.systemTemp.createTempSync('cashcaval-migration');
    addTearDown(() => folder.deleteSync(recursive: true));
    File file = await databaseWithTransfers('${folder.path}/shared.sqlite',
        modified: DateTime(2025, 6, 2),
        rows: [
          ("old-out", -900, "card", 0, null),
          ("old-in", 900, "cash", 1, null),
          ("lone", 12.5, "cash", 240, "not-here"),
        ]);
    FinanceDatabase db = FinanceDatabase(throwawayDatabase(file), isMainDatabase: false);
    expect({
      for (Transaction t in await db.select(db.transactions).get())
        if (t.pairedTransactionFk != null) t.transactionPk: t.pairedTransactionFk,
    }, {"old-out": "old-in", "lone": "not-here"});
    await db.close();
  });

  test('a v1013 file keeps its decisions, and none of them is half of a pair', () async {
    final schema = await verifier.schemaAt(1013);
    schema.rawDatabase.execute(
      "INSERT INTO external_match_decisions (external_transaction_fk, external_account_fk, kind, "
      "rejected_entry_refs, note, date_time_modified) "
      "VALUES ('e-1', 'a', ?, '[\"t:other\"]', 'A gift', 100)",
      [ExternalDecisionKind.ignored.index],
    );
    FinanceDatabase db = FinanceDatabase(schema.newConnection());
    ExternalMatchDecision decision = await db.select(db.externalMatchDecisions).getSingle();
    expect((decision.kind, decision.pairedExternalFk), (ExternalDecisionKind.ignored, null));
    expect(decision.rejectedEntryRefs, ["t:other"]);
    expect(decision.note, "A gift");
    expect(decision.dateTimeModified, DateTime.fromMillisecondsSinceEpoch(100000));
    await db.close();
  });

  test('a v1014 file keeps its transactions in the currency of their account', () async {
    final schema = await verifier.schemaAt(1014);
    schema.rawDatabase.execute(
      "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, date_created, date_time_modified, "
      "exchange_rate, exchange_rate_currency, exchange_rate_origin) "
      "VALUES ('boat', 'Boat trip', -101.8, '', '0', 100, 200, 0.19646, 'eur', 1)",
    );
    FinanceDatabase db = FinanceDatabase(schema.newConnection());
    Transaction boat = await db.getTransactionFromPk("boat");
    expect([boat.originalAmount, boat.originalCurrency, boat.amountSource], [null, null, null]);
    expect([boat.amount, boat.exchangeRate, boat.exchangeRateOrigin],
        [-101.8, 0.19646, FixedRateOrigin.statement]);
    expect(boat.dateTimeModified, DateTime.fromMillisecondsSinceEpoch(200000));
    await db.close();
  });

  test('a v1015 file keeps its links as they are, and nothing is linked to a whole composite', () async {
    final schema = await verifier.schemaAt(1015);
    for (final (String pk, double amount, String? link) in [("shoes", -80.0, null), ("back", 20.0, "shoes")]) {
      schema.rawDatabase.execute(
        "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, wallet_fk, date_created, "
        "date_time_modified, income, paid, skip_paid, linked_transaction_fk, link_type) "
        "VALUES (?, ?, ?, '', 'c', '0', 1000, 100, ?, 1, 0, ?, ?)",
        [pk, pk, amount, amount > 0 ? 1 : 0, link, link == null ? null : 0],
      );
    }
    FinanceDatabase db = FinanceDatabase(schema.newConnection());
    Map<String, Transaction> rows = {
      for (Transaction t in await db.select(db.transactions).get()) t.transactionPk: t
    };
    expect((rows["back"]!.linkedTransactionFk, rows["back"]!.linkType), ("shoes", TransactionLinkType.refund));
    for (Transaction t in rows.values) {
      expect(t.linkedCompositeFk, isNull);
      expect(t.dateTimeModified, DateTime.fromMillisecondsSinceEpoch(100000));
    }
    await db.close();
  });

  test('a v1016 file keeps the id of its statement file, and has no named files', () async {
    final schema = await verifier.schemaAt(1016);
    schema.rawDatabase.execute(
      "INSERT INTO external_imports (external_import_pk, external_source_fk, external_account_fk, period_start, "
      "period_end, complete, status, totals_check, row_count, drive_file_id, date_created) "
      "VALUES ('i1', 's', 'a', 1000, 2000, 1, 0, 0, 3, 'drive-1', 1000)",
    );
    FinanceDatabase db = FinanceDatabase(schema.newConnection());
    ExternalImport import = (await db.select(db.externalImports).get()).single;
    expect((import.driveFileId, import.namedFileFk), ("drive-1", null));
    expect(await db.select(db.namedFiles).get(), isEmpty);
    await db.close();
  });

  test('a v1017 file has no turned-off words on its receipts, and keeps its notes and links', () async {
    final schema = await verifier.schemaAt(1017);
    schema.rawDatabase
      ..execute("INSERT INTO composite_transactions (composite_pk, name, note, date_created, date_time_modified) "
          "VALUES ('c1', 'Market', 'with #trip', 1000, 100)")
      ..execute("INSERT INTO tags (tag_pk, name, \"order\", date_created, date_time_modified) "
          "VALUES ('g1', 'road trip', 0, 1000, 100)")
      ..execute("INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, wallet_fk, date_created, "
          "date_time_modified, income, paid, skip_paid) VALUES ('t1', 'Fuel', -80, '#kfc', 'c', '0', 1000, 100, 0, 1, 0)")
      ..execute("INSERT INTO transaction_to_tag_links (transaction_pk, tag_pk) VALUES ('t1', 'g1')");
    FinanceDatabase db = FinanceDatabase(schema.newConnection(), isMainDatabase: false);
    CompositeTransaction receipt = await db.select(db.compositeTransactions).getSingle();
    expect((receipt.note, receipt.dismissedHashtags), ("with #trip", null));
    expect(receipt.dateTimeModified, DateTime.fromMillisecondsSinceEpoch(100000));
    // Reading the notes is a step of its own, after the upgrade.
    expect((await db.getTransactionFromPk("t1")).note, "#kfc");
    expect((await db.select(db.tags).getSingle()).name, "road trip");
    expect(await db.getTagPksOfTransaction("t1"), ["g1"]);
    await db.close();
  });

  test('a v1018 file has no frequency of the balance checks, which stands for the default', () async {
    final schema = await verifier.schemaAt(1018);
    schema.rawDatabase.execute("INSERT INTO external_accounts (external_account_pk, name, kind, currency, wallet_fk, "
        "match_from, \"order\", date_created, date_time_modified) VALUES ('x', 'Northbank', 1, 'ron', 'w', 1000, 3, 900, 100)");
    FinanceDatabase db = FinanceDatabase(schema.newConnection(), isMainDatabase: false);
    ExternalAccount account = await db.select(db.externalAccounts).getSingle();
    expect((account.storedName, account.order, account.checkEveryDays), ("Northbank", 3, null));
    expect(account.dateTimeModified, DateTime.fromMillisecondsSinceEpoch(100000));
    await db.close();
  });

  test('from v1019, the balances of notifications follow the setting of the readings', () async {
    final schema = await verifier.schemaAt(1019);
    void account(String pk, int appliesTo) => schema.rawDatabase.execute(
        "INSERT INTO external_accounts (external_account_pk, name, kind, currency, wallet_fk, match_from, \"order\", "
        "date_created, date_time_modified, offset_applies_to) VALUES ('$pk', '$pk', 1, 'ron', 'w', 1000, 0, 900, 100, $appliesTo)");
    // Readings and scans, the bank connection alone, and nothing.
    account("card", 64 | 16 | 2);
    account("bank", 2);
    account("none", 0);
    FinanceDatabase db = FinanceDatabase(schema.newConnection(), isMainDatabase: false);
    List<ExternalAccount> accounts = await db.select(db.externalAccounts).get();
    expect({for (ExternalAccount a in accounts) a.externalAccountPk: a.offsetAppliesTo},
        {"card": 512 | 64 | 16 | 2, "bank": 2, "none": 0});
    expect(balanceTypeBit(ExternalBalanceType.notification), 512);
    // It is no change of the user's, so it doesn't win over one on another device.
    expect({for (ExternalAccount a in accounts) a.dateTimeModified}, {DateTime.fromMillisecondsSinceEpoch(100000)});
    await db.close();
  });

  test('recreates indexes that an imported file lacks', () async {
    final schema = await verifier.schemaAt(schemaVersionGlobal);
    for (final row in schema.rawDatabase
        .select("SELECT name FROM sqlite_master WHERE type = 'index' "
            "AND name LIKE 'transactions_%'")) {
      schema.rawDatabase.execute('DROP INDEX "${row['name']}"');
    }
    FinanceDatabase db = FinanceDatabase(schema.newConnection());
    expect(await describeSchema(driftQuery(db)), await expectedSchema());
    await db.close();
  });
}

import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/deletedRows.dart' show isDeletedExternal;
import 'package:budget/struct/external/deletion.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/statementRates.dart' show linkOf;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' show Database, sqlite3;

import 'helpers/passing_time.dart';
import 'helpers/sync_harness.dart';

// Payments that a refund cancels out on several devices (docs/features/cancelled-pairs.md §4): a pair
// reaches every device, is mutual or gone on all of them after a merge, follows its external transactions, ends with
// either of them, and survives what an older version of the app writes on its own. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory folder;
  late FakeRemote remote;
  late Device phone;
  late Device laptop;
  late String accountPk;
  // The external transactions by a name of the test.
  late Map<String, String> pks;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  ParsedRow row(String id, int hour, double amount) => ParsedRow(
        eventDate: DateTime(2026, 12, 3, hour),
        eventTimeKnown: true,
        amount: amount,
        counterparty: "ZIPRIDE*TRIP",
        status: ExternalRowStatus.pending,
        sourceId: id,
      );

  Future<void> importInto(Device device, ExternalSourceKind kind, List<ParsedRow> rows,
      {bool complete = false}) async {
    global.database = device.db;
    ExternalSource source = (await device.db.externalAccountsDao.getSources(accountPk))
        .firstWhere((s) => s.kind == kind);
    await ExternalImporter(device.db).apply(ExternalImportRequest(
      accountPk: accountPk,
      sourcePk: source.externalSourcePk,
      rows: rows,
      periodStart: complete ? DateTime(2026, 12, 1) : null,
      periodEnd: complete ? DateTime(2026, 12, 19) : null,
      complete: complete,
    ));
    await runMatchingForAll(device.db);
  }

  // Exchanges twice, and then checks that both devices hold the same and that a third exchange changes nothing.
  Future<void> exchange() async {
    for (int i = 0; i < 2; i++) {
      await phone.sync(remote);
      await laptop.sync(remote);
    }
    expect(await laptop.content(), await phone.content());
    for (Device device in [phone, laptop]) {
      SyncResult result = await device.sync(remote);
      expect((result.appliedChanges, result.uploaded), (0, false), reason: device.name);
    }
  }

  Future<Map<String, String>> pairsOn(Device device) async => (await loadLinkState(
          device.db, (await device.db.externalAccountsDao.getAccount(accountPk))!))
      .pairs;

  Future<void> onDevice(Device device, Future<void> Function(FinanceDatabase db) work) async {
    await letTimePass([phone.db, laptop.db], remote: remote);
    global.database = device.db;
    await work(device.db);
  }

  // Checks that both devices have the same pairs, and that nothing settles the rows in `open`.
  Future<void> expectPairs(Map<String, String> expected, {List<String> open = const []}) async {
    for (Device device in [phone, laptop]) {
      global.database = device.db;
      expect(
          await pairsOn(device),
          {
            for (MapEntry<String, String> p in expected.entries) ...{
              pks[p.key]!: pks[p.value]!,
              pks[p.value]!: pks[p.key]!,
            },
          },
          reason: device.name);
      for (String name in open) {
        expect(await settledRowOf(device.db, pks[name]!), isNull, reason: "$name on ${device.name}");
      }
    }
  }

  setUp(() async {
    folder = Directory.systemTemp.createTempSync("cancelled_pairs");
    remote = FakeRemote(DateTime.now);
    phone = Device("phone", folder);
    laptop = Device("laptop", folder);
    global.database = phone.db;
    accountPk = (await phone.db.externalAccountsDao.createAccount(
      walletPk: "0",
      currency: "ron",
      name: "Northbank card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 11, 1),
    ))
        .externalAccountPk;
    for (ExternalSourceKind kind in [ExternalSourceKind.notification, ExternalSourceKind.statement]) {
      await phone.db.externalAccountsDao.sourceOfKind(accountPk, kind, label: kind.name);
    }
    // One payment, and two refunds of its amount.
    await importInto(phone, ExternalSourceKind.notification,
        [row("paid", 9, -14.12), row("back", 10, 14.12), row("again", 11, 14.12)]);
    pks = {
      for (ExternalSourceRow r in await phone.db.select(phone.db.externalSourceRows).get())
        ["paid", "back", "again"][r.eventDate.hour - 9]: r.externalTransactionFk!,
    };
    await phone.sync(remote);
    await laptop.sync(remote);
  });

  tearDown(() async {
    await phone.db.close();
    await laptop.db.close();
    folder.deleteSync(recursive: true);
  });

  Future<void> pairOn(Device device, String refund) => onDevice(
      device, (db) async => expect(await linkPair(db, pks["paid"]!, pks[refund]!), isNotNull));

  test("a pair, its end and a new pair reach the other device", () async {
    await pairOn(phone, "back");
    await exchange();
    await expectPairs({"paid": "back"}, open: ["again"]);

    await onDevice(laptop, (db) => unlinkPair(db, pks["back"]!));
    await exchange();
    await expectPairs({}, open: ["paid", "back", "again"]);

    await pairOn(laptop, "again");
    await exchange();
    await expectPairs({"paid": "again"}, open: ["back"]);
  });

  test("two devices that pair one payment with different refunds keep the later pair", () async {
    await pairOn(phone, "back");
    await pairOn(laptop, "again");
    await exchange();
    await expectPairs({"paid": "again"}, open: ["back"]);
  });

  test("a pair ends when another device links one half later, and wins when it is the later one", () async {
    Future<void> linkElsewhere(FinanceDatabase db) async {
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: const Value("other"), name: "Dinner", amount: -14.12, note: "", categoryFk: "0"));
      await linkExternal(db, pks["paid"]!, entryRefOfKey("t:other"));
    }

    await pairOn(phone, "back");
    await onDevice(laptop, linkElsewhere);
    await exchange();
    await expectPairs({}, open: ["back", "again"]);
    for (Device device in [phone, laptop]) {
      expect((await linkOf(device.db, pks["paid"]!))?.key, "t:other", reason: device.name);
    }

    await onDevice(phone, (db) => unlinkExternal(db, pks["paid"]!));
    await pairOn(phone, "back");
    await exchange();
    await expectPairs({"paid": "back"}, open: ["again"]);
  });

  // The phone reads the notifications of an order and its refund and pairs them. The laptop imports the
  // statement that lists both. Each has external transactions of its own until they sync.
  for (bool statementFirst in [false, true]) {
    test("a pair follows its rows into the external transactions of another device's statement, "
        "${statementFirst ? "which came first" : "which came later"}", () async {
      Future<void> notifications() => importInto(phone, ExternalSourceKind.notification,
          [row("order", 13, -249), row("cancelled", 14, 249)]);
      Future<void> statement() => importInto(
            laptop,
            ExternalSourceKind.statement,
            [
              for ((String, double) r in [("s1", -249), ("s2", 249)])
                ParsedRow(
                  eventDate: DateTime(2026, 12, 3),
                  bookingDate: DateTime(2026, 12, 4),
                  amount: r.$2,
                  counterparty: "ZIPRIDE*TRIP",
                  lineText: r.$1,
                  sourceId: r.$1,
                ),
            ],
            complete: true,
          );
      for (Future<void> Function() read
          in statementFirst ? [statement, notifications] : [notifications, statement]) {
        await read();
        await letTimePass([phone.db, laptop.db], remote: remote);
      }
      Map<double?, String> ofPhone = {
        for (ExternalTransaction x in await phone.db.select(phone.db.externalTransactions).get())
          x.amount: x.externalTransactionPk,
      };
      await onDevice(phone,
          (db) async => expect(await linkPair(db, ofPhone[-249]!, ofPhone[249]!), isNotNull));
      await exchange();
      for (Device device in [phone, laptop]) {
        List<ExternalTransaction> paired = [
          for (String pk in (await pairsOn(device)).keys)
            (await device.db.externalAccountsDao.getTransaction(pk))!,
        ];
        expect(paired.map((x) => x.amount), unorderedEquals([-249, 249]), reason: device.name);
        // Each half has the row of the notification and the one of the statement.
        int both =
            1 << ExternalSourceKind.notification.index | 1 << ExternalSourceKind.statement.index;
        expect(paired.map((x) => x.sourceKinds), [both, both], reason: device.name);
      }
      expect(await pairsOn(phone), await pairsOn(laptop));
    });
  }

  // Two orders in which the phone pairs the payment with a refund and the laptop then deletes that refund.
  for (String order in ["after it got the pair", "after the pair, which it doesn't know"]) {
    test("the payment of a pair is open again when another device deletes the refund $order", () async {
      Future<void> delete() => onDevice(laptop,
          (db) async => deleteExternals(db, await planExternalDelete(db, [pks["back"]!])));
      await pairOn(phone, "back");
      if (order == "after it got the pair") await exchange();
      await delete();
      await exchange();
      await expectPairs({}, open: ["paid", "again"]);
      for (Device device in [phone, laptop]) {
        expect(isDeletedExternal(await device.db.externalAccountsDao.decisionOf(pks["back"]!)), isTrue,
            reason: device.name);
      }

      // The payment can go with the other refund, on the device that deleted the first one too.
      await pairOn(laptop, "again");
      await exchange();
      await expectPairs({"paid": "again"});
    });
  }

  test("a pair that is made after another device deleted the refund wins over the deletion", () async {
    await onDevice(laptop, (db) async => deleteExternals(db, await planExternalDelete(db, [pks["back"]!])));
    await pairOn(phone, "back");
    await exchange();
    await expectPairs({"paid": "back"}, open: ["again"]);
  });

  // Takes the laptop back to version 7.2.0, runs `write` on its file, and updates it. The update starts the sync files
  // of the device anew.
  Future<void> writeWithOlderVersion(void Function(Database file) write) async {
    await laptop.db.close();
    Database file = sqlite3.open("${folder.path}/laptop.sqlite");
    file.execute("ALTER TABLE external_match_decisions DROP COLUMN paired_external_fk");
    file.execute("DROP TABLE row_versions");
    file.execute("DROP TABLE budget_spans");
    file.execute("PRAGMA user_version = 1009");
    write(file);
    file.close();
    File("${folder.path}/laptop-sync.json").deleteSync();
    laptop = Device("laptop", folder);
  }

  void writeDecision(Database file, ExternalDecisionKind kind, {String? entryRef}) => file.execute(
        "INSERT OR REPLACE INTO external_match_decisions (external_transaction_fk, external_account_fk, "
        "kind, entry_ref, rejected_entry_refs, date_time_modified) VALUES (?, ?, ?, ?, ?, ?)",
        [
          pks["paid"],
          accountPk,
          kind.index,
          entryRef,
          '["t:other"]',
          DateTime.now().millisecondsSinceEpoch ~/ 1000 + 5,
        ],
      );

  test("a decision that an older app writes again on its own doesn't end a pair", () async {
    await pairOn(phone, "back");
    // The laptop had turned a suggestion down before the update, and a cleanup writes that decision again.
    await writeWithOlderVersion((file) => writeDecision(file, ExternalDecisionKind.rejected));
    await exchange();
    await expectPairs({"paid": "back"}, open: ["again"]);
    // What the user turned down there is kept as well.
    for (Device device in [phone, laptop]) {
      expect((await device.db.externalAccountsDao.decisionOf(pks["paid"]!))?.rejectedEntryRefs, ["t:other"],
          reason: device.name);
    }
    // The end of the pair is a decision, and no older one brings it back.
    await onDevice(phone, (db) => unlinkPair(db, pks["paid"]!));
    await exchange();
    await expectPairs({}, open: ["paid", "back"]);
  });

  test("a link that the user made with an older app ends the pair", () async {
    await pairOn(phone, "back");
    await writeWithOlderVersion((file) {
      file.execute(
        "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, wallet_fk, date_created, "
        "date_time_modified) VALUES ('other', 'Dinner', -14.12, '', '0', '0', 0, 100)",
      );
      writeDecision(file, ExternalDecisionKind.confirmed, entryRef: "t:other");
    });
    await exchange();
    await expectPairs({}, open: ["back", "again"]);
    expect((await linkOf(phone.db, pks["paid"]!))?.key, "t:other");
  });
}

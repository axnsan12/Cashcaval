import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/sync_harness.dart';

// The automatic links before a clean slate on two devices (docs/features/external-accounts.md §7.9.5). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late SyncTestDevices devices;
  late Device a, b;
  late String account;
  late String slate;
  DateTime dec(int d, [int hour = 12]) => DateTime(2026, 12, d, hour);

  setUpAll(SyncTestDevices.setUpAll);

  Future<void> run(Device device) async {
    global.database = device.db;
    await runMatchingForAll(device.db);
  }

  // Each device matches after its sync, as the app does.
  Future<void> syncBoth() async {
    for (Device device in [a, b, a, b]) {
      await device.sync(devices.remote);
      await run(device);
    }
  }

  Future<void> import(Device device, List<ParsedRow> rows, {int from = 1, int to = 8}) async {
    global.database = device.db;
    ExternalSource source =
        await device.db.externalAccountsDao.sourceOfKind(account, ExternalSourceKind.statement, label: "Statements");
    await ExternalImporter(device.db).apply(ExternalImportRequest(
      accountPk: account,
      sourcePk: source.externalSourcePk,
      rows: rows,
      periodStart: dec(from, 0),
      periodEnd: dec(to, 0),
      complete: true,
    ));
  }

  Future<void> add(Device device, String pk, String name, double amount, DateTime date) =>
      device.db.into(device.db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value(pk),
            name: name,
            amount: amount,
            note: "",
            categoryFk: "food",
            walletFk: const Value("card"),
            dateCreated: Value(date),
            paid: const Value(true),
            skipPaid: const Value(true),
          ));

  // The entry of each linked bank row, by its counterparty.
  Future<Map<String, String>> links(Device device) async {
    ExternalAccount stored = (await device.db.externalAccountsDao.getAccount(account))!;
    AccountLinkState state = await loadLinkState(device.db, stored);
    return {
      for (MapEntry<String, EffectiveLink> l in state.links.entries)
        state.transactions[l.key]!.counterparty!: l.value.key,
    };
  }

  Future<ExternalTransaction> external(Device device, String counterparty) =>
      (device.db.select(device.db.externalTransactions)..where((x) => x.counterparty.equals(counterparty))).getSingle();

  setUp(() async {
    devices = SyncTestDevices();
    a = devices.device("a");
    b = devices.device("b");
    global.database = a.db;
    await a.db.into(a.db.wallets).insertOnConflictUpdate(WalletsCompanion.insert(
        walletPk: const Value("card"), name: "Card", order: 0, currency: const Value("ron")));
    await a.db
        .into(a.db.categories)
        .insert(CategoriesCompanion.insert(categoryPk: const Value("food"), name: "Food", order: 0));
    ExternalAccount created = await a.db.externalAccountsDao.createAccount(
      walletPk: "card",
      currency: "ron",
      name: "Northbank",
      kind: ExternalAccountKind.bankAccount,
      matchFrom: DateTime(2026, 11, 1),
    );
    account = created.externalAccountPk;
    slate = await a.db.externalAccountsDao.saveSlate(
        accountPk: account, type: ExternalBalanceType.reading, amount: 400, referenceDate: dec(10));
    await add(a, "groceries", "Freshmart", -70, dec(5));
    await add(a, "books", "Booknook", -20, dec(6));
    await syncBoth();
  });
  tearDown(() => devices.close());

  test("both come to the same links, and then write nothing", () async {
    await import(a, [
      MatchingFixture.row(dec(5, 0), -70, "FRESHMART", booked: dec(5, 0)),
      MatchingFixture.row(dec(6, 0), -20, "BOOKNOOK", booked: dec(6, 0)),
    ]);
    // The other device gets the rows before anything is linked, so each works the links out by itself.
    await a.sync(devices.remote);
    await b.sync(devices.remote);
    await run(a);
    await run(b);
    Map<String, String> both = {"FRESHMART": "t:groceries", "BOOKNOOK": "t:books"};
    expect([await links(a), await links(b)], [both, both]);
    await syncBoth();
    expect([await links(a), await links(b)], [both, both]);
    for (Device device in [a, b]) {
      global.database = device.db;
      expect((await runMatchingForAccount(device.db, account)).writes, 0, reason: device.name);
    }
  });

  test("a device that leaves these rows alone keeps the links of the other one", () async {
    // Cashcaval 7.5.0 never links before a clean slate. An ignored stretch does the same here.
    await import(a, [MatchingFixture.row(dec(5, 0), -70, "FRESHMART", booked: dec(5, 0))]);
    await run(a);
    await b.db.externalAccountsDao.ignoreBeforeSlate(slate, true);
    await syncBoth();
    for (Device device in [a, b]) {
      expect(await links(device), {"FRESHMART": "t:groceries"}, reason: device.name);
    }
  });

  test("a pair that one device unlinks stays apart on both", () async {
    await import(a, [MatchingFixture.row(dec(5, 0), -70, "FRESHMART", booked: dec(5, 0))]);
    await run(a);
    await syncBoth();
    global.database = b.db;
    await unlinkExternal(b.db, (await external(b, "FRESHMART")).externalTransactionPk);
    // The other device still matches with the link before it hears of that.
    await run(a);
    await syncBoth();
    expect([await links(a), await links(b)], [<String, String>{}, <String, String>{}]);
  });

  test("one statement that both import becomes one link", () async {
    for (Device device in [a, b]) {
      await import(device, [MatchingFixture.row(dec(5, 0), -70, "FRESHMART", booked: dec(5, 0))]);
      await run(device);
    }
    await syncBoth();
    for (Device device in [a, b]) {
      expect((await external(device, "FRESHMART")).amount, -70);
      expect(await links(device), {"FRESHMART": "t:groceries"}, reason: device.name);
    }
  });

  test("a transaction that each device linked to another row keeps both, and the review asks", () async {
    // Two payments and one transaction between them. Neither device knows the row of the other one yet.
    await add(a, "tram", "Tram ticket", -5, dec(6));
    await syncBoth();
    for (var (Device device, int day) in [(a, 4), (b, 8)]) {
      await import(device, [MatchingFixture.row(dec(day, 0), -5, "TRAM TICKET $day", booked: dec(day, 0))],
          from: day, to: day);
      await run(device);
    }
    await syncBoth();
    for (Device device in [a, b]) {
      global.database = device.db;
      expect(await links(device), {"TRAM TICKET 4": "t:tram", "TRAM TICKET 8": "t:tram"}, reason: device.name);
      ExternalAccount stored = (await device.db.externalAccountsDao.getAccount(account))!;
      ReviewQueue queue = (await loadStretchQueue(device.db, stored, slate))!;
      expect(queue.conflicts.single.kind, ExternalConflict.groupDoesntAddUp);
    }
    // Unlinking one of them settles it.
    await unlinkExternal(a.db, (await external(a, "TRAM TICKET 8")).externalTransactionPk);
    await syncBoth();
    expect([await links(a), await links(b)], [{"TRAM TICKET 4": "t:tram"}, {"TRAM TICKET 4": "t:tram"}]);
  });
}

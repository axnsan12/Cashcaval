import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/passing_time.dart';
import 'helpers/sync_harness.dart';

// Consolidation after sync (EA2, docs/features/external-accounts.md §7.2.3): two devices import
// different sources of the same purchases, in either order, and end with the same external
// transactions after syncing. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;
  late DateTime now;
  late FakeRemote remote;
  DateTime clock() => now;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() {
    folder = Directory.systemTemp.createTempSync('cashcaval-consolidation');
    now = DateTime(2026, 12, 14, 10);
    remote = FakeRemote(clock);
  });
  tearDown(() {
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      print("Could not remove ${folder.path}: $e");
    }
  });

  List<ParsedRow> notifications() => [
    ParsedRow(
      eventDate: DateTime(2026, 11, 3, 18, 42),
      eventTimeKnown: true,
      status: ExternalRowStatus.pending,
      amount: -23.4,
      counterparty: "ZIPRIDE*TRIP",
      sourceId: "n:1",
    ),
    ParsedRow(
      eventDate: DateTime(2026, 11, 4, 8, 12),
      eventTimeKnown: true,
      status: ExternalRowStatus.pending,
      amount: -9.5,
      counterparty: "CAFE LUNA SRL",
      sourceId: "n:2",
    ),
    ParsedRow(
      eventDate: DateTime(2026, 11, 4, 12, 5),
      eventTimeKnown: true,
      status: ExternalRowStatus.pending,
      amount: -84,
      counterparty: "FRESHMART 0423",
      sourceId: "n:3",
    ),
  ];

  // The statement lists the same purchases by posting date, newest first.
  List<ParsedRow> statement() => [
    ParsedRow(
      eventDate: DateTime(2026, 11, 5),
      eventDateFromBooking: true,
      bookingDate: DateTime(2026, 11, 5),
      amount: -84,
      counterparty: "FRESHMART 0423 LAKESIDE",
      lineText: "05.11 FRESHMART 0423 LAKESIDE 84.00",
    ),
    ParsedRow(
      eventDate: DateTime(2026, 11, 5),
      eventDateFromBooking: true,
      bookingDate: DateTime(2026, 11, 5),
      amount: -9.5,
      counterparty: "CAFE LUNA",
      lineText: "05.11 CAFE LUNA 9.50",
    ),
    ParsedRow(
      eventDate: DateTime(2026, 11, 5),
      eventDateFromBooking: true,
      bookingDate: DateTime(2026, 11, 5),
      amount: -23.4,
      counterparty: "ZIPRIDE*TRIP AMSTERDAM",
      lineText: "05.11 ZIPRIDE*TRIP AMSTERDAM 23.40",
    ),
  ];

  Future<void> importInto(
    Device device,
    String accountPk,
    ExternalSourceKind kind,
    List<ParsedRow> rows, {
    Set<DateTime> fullDays = const {},
  }) async {
    global.database = device.db;
    ExternalSource source = (await device.db.externalAccountsDao.getSources(accountPk))
        .firstWhere((s) => s.kind == kind);
    await ExternalImporter(device.db).apply(ExternalImportRequest(
      accountPk: accountPk,
      sourcePk: source.externalSourcePk,
      rows: rows,
      periodStart: kind == ExternalSourceKind.statement ? DateTime(2026, 10, 6) : null,
      periodEnd: kind == ExternalSourceKind.statement ? DateTime(2026, 11, 5) : null,
      complete: kind == ExternalSourceKind.statement,
      fullDays: fullDays,
    ));
  }

  Future<void> sync(Device device) async {
    global.database = device.db;
    await device.sync(remote, clock: clock);
    now = now.add(const Duration(minutes: 1));
  }

  // What a device holds: each external transaction with its merged values, and each row's
  // transaction.
  Future<Map<String, Object?>> state(Device device) async {
    FinanceDatabase db = device.db;
    return {
      "transactions": {
        for (ExternalTransaction t in await db.select(db.externalTransactions).get())
          t.externalTransactionPk: [
            t.status,
            t.eventDate,
            t.bookingDate,
            t.amount,
            t.displayName,
            t.sourceKinds,
            t.primaryRowFk,
            t.sourcesDisagree,
          ],
      },
      "rows": {
        for (ExternalSourceRow r in await db.select(db.externalSourceRows).get())
          r.externalSourceRowPk: r.externalTransactionFk,
      },
      "decisions": {
        for (ExternalMatchDecision d in await db.select(db.externalMatchDecisions).get())
          d.externalTransactionFk: d.kind,
      },
    };
  }

  for (bool statementFirst in [false, true]) {
    test(
        'two devices converge when ${statementFirst ? "the statement" : "the notifications"} '
        'arrive first', () async {
      Device a = Device("a", folder);
      Device b = Device("b", folder);
      global.database = a.db;
      ExternalAccount account = await a.db.externalAccountsDao.createAccount(
        walletPk: "0",
        currency: "ron",
        name: "Northbank card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      );
      String accountPk = account.externalAccountPk;
      for (ExternalSourceKind kind in [
        ExternalSourceKind.notification,
        ExternalSourceKind.statement,
      ]) {
        await a.db.externalAccountsDao.sourceOfKind(accountPk, kind, label: kind.name);
      }
      await sync(a);
      await sync(b);

      // Device a reads the notifications and device b the statement, each on its own. The first
      // import founds the external transactions that survive.
      Device notified = statementFirst ? b : a;
      Device uploaded = statementFirst ? a : b;
      Future<void> notify() =>
          importInto(notified, accountPk, ExternalSourceKind.notification, notifications());
      Future<void> upload() =>
          importInto(uploaded, accountPk, ExternalSourceKind.statement, statement());
      if (statementFirst) {
        await upload();
        await letTimePass([a.db, b.db], remote: remote);
        await notify();
      } else {
        await notify();
        await letTimePass([a.db, b.db], remote: remote);
        await upload();
      }
      for (Device device in [a, b]) {
        expect(await device.db.select(device.db.externalTransactions).get(), hasLength(3));
      }

      // The later device ignores FreshMart before it ever syncs.
      Device later = statementFirst ? notified : uploaded;
      global.database = later.db;
      ExternalTransaction freshMart =
          (await later.db.select(later.db.externalTransactions).get())
              .firstWhere((t) => t.amount == -84);
      await later.db.into(later.db.externalMatchDecisions).insert(
            ExternalMatchDecisionsCompanion.insert(
              externalTransactionFk: freshMart.externalTransactionPk,
              externalAccountFk: accountPk,
              kind: ExternalDecisionKind.ignored,
              dateTimeModified: Value(DateTime.now()),
            ),
          );

      await sync(a);
      await sync(b);
      await sync(a);
      await sync(b);

      Map<String, Object?> onA = await state(a);
      expect(onA, await state(b));
      Map transactions = onA["transactions"] as Map;
      expect(transactions, hasLength(3));
      for (List values in transactions.values) {
        // Each transaction holds a notification and a statement row.
        expect(values[5], 1 << ExternalSourceKind.notification.index |
            1 << ExternalSourceKind.statement.index);
        // The statement's booked row decides the status and the booking date.
        expect(values[0], ExternalRowStatus.booked);
        expect(values[2], DateTime(2026, 11, 5));
      }
      // The founders survive: the external transactions of the first import's rows.
      ExternalSourceKind firstKind =
          statementFirst ? ExternalSourceKind.statement : ExternalSourceKind.notification;
      String firstSource = (await a.db.externalAccountsDao.getSources(accountPk))
          .firstWhere((s) => s.kind == firstKind)
          .externalSourcePk;
      expect(transactions.keys.toSet(), {
        for (ExternalSourceRow r in await a.db.select(a.db.externalSourceRows).get())
          if (r.externalSourceFk == firstSource) "e-${r.externalSourceRowPk}",
      });
      // The decision went to FreshMart's survivor.
      String survivor = (onA["transactions"] as Map)
          .entries
          .firstWhere((e) => (e.value as List)[3] == -84)
          .key;
      expect(onA["decisions"], {survivor: ExternalDecisionKind.ignored});

      // Another sync changes nothing.
      for (Device device in [a, b]) {
        global.database = device.db;
        expect(await repairExternalAccounts(device.db), isFalse);
      }
      await a.db.close();
      await b.db.close();
    });
  }

  // A sync takes the other device's version of a row only when it is newer, in whole seconds.
  test('a merge makes a newer version of what it changes, also within the same second', () async {
    Device phone = Device("phone", folder);
    global.database = phone.db;
    FinanceDatabase db = phone.db;
    String accountPk = (await db.externalAccountsDao.createAccount(
      walletPk: "0",
      currency: "ron",
      name: "Northbank card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10, 1),
    )).externalAccountPk;
    for (ExternalSourceKind kind in [ExternalSourceKind.scan, ExternalSourceKind.statement]) {
      await db.externalAccountsDao.sourceOfKind(accountPk, kind, label: kind.name);
    }
    ParsedRow row(String name) =>
        ParsedRow(eventDate: DateTime(2026, 11, 4), amount: -50, counterparty: name, lineText: name);
    await importInto(phone, accountPk, ExternalSourceKind.scan, [row("Green Market")]);
    await importInto(phone, accountPk, ExternalSourceKind.statement, [row("NORDWIND RETAIL SRL")]);
    expect(await db.select(db.externalTransactions).get(), hasLength(2));

    // Versions from a moment that the merge can't be later than.
    DateTime before = DateTime.fromMillisecondsSinceEpoch(
        (DateTime.now().millisecondsSinceEpoch ~/ 1000 + 60) * 1000);
    await db.update(db.externalSourceRows).write(ExternalSourceRowsCompanion(dateTimeModified: Value(before)));
    await db.update(db.externalTransactions).write(ExternalTransactionsCompanion(dateTimeModified: Value(before)));

    // The scan read the day in full, which proves that both are one payment.
    await importInto(phone, accountPk, ExternalSourceKind.scan, [row("Green Market")],
        fullDays: {DateTime(2026, 11, 4)});
    ExternalTransaction merged = await db.select(db.externalTransactions).getSingle();
    expect(merged.dateTimeModified!.isAfter(before), isTrue);
    List<ExternalSourceRow> rows = await db.select(db.externalSourceRows).get();
    expect(rows.map((r) => r.externalTransactionFk).toSet(), {merged.externalTransactionPk});
    ExternalSourceRow moved = rows.firstWhere((r) => "e-" + r.externalSourceRowPk != merged.externalTransactionPk);
    expect(moved.dateTimeModified!.isAfter(before), isTrue);
    await db.close();
  });

  test('a row that a device imported into a payment that another one deleted shows again', () async {
    Device phone = Device("phone", folder);
    Device computer = Device("computer", folder);
    global.database = phone.db;
    String accountPk = (await phone.db.externalAccountsDao.createAccount(
      walletPk: "0",
      currency: "ron",
      name: "Northbank card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10, 1),
    )).externalAccountPk;
    for (ExternalSourceKind kind in [ExternalSourceKind.notification, ExternalSourceKind.statement]) {
      await phone.db.externalAccountsDao.sourceOfKind(accountPk, kind, label: kind.name);
    }
    await importInto(phone, accountPk, ExternalSourceKind.notification, notifications());
    await sync(phone);
    await sync(computer);

    await importInto(computer, accountPk, ExternalSourceKind.statement, statement());
    await letTimePass([phone.db, computer.db], remote: remote);
    global.database = phone.db;
    ExternalTransaction luna = (await phone.db.select(phone.db.externalTransactions).get())
        .firstWhere((t) => t.amount == -9.5);
    await phone.db.externalAccountsDao.deleteTransactions([luna.externalTransactionPk]);
    for (int i = 0; i < 2; i++) {
      await sync(phone);
      await sync(computer);
    }
    expect(await state(phone), await state(computer));
    for (Device device in [phone, computer]) {
      List<ExternalTransaction> all = await device.db.select(device.db.externalTransactions).get();
      expect(all, hasLength(3), reason: device.name);
      expect(all.firstWhere((t) => t.amount == -9.5).sourceKinds, 1 << ExternalSourceKind.statement.index);
      global.database = device.db;
      expect(await repairExternalAccounts(device.db), isFalse);
      await device.db.close();
    }
  });

  // A phone scans the bank's app, a computer reads the statement, and the app names two payments differently.
  for (bool statementFirst in [false, true]) {
    test(
        'a scan and a statement of two devices converge when ${statementFirst ? "the statement" : "the scan"} '
        'is synced first', () async {
      Device phone = Device("phone", folder);
      Device computer = Device("computer", folder);
      global.database = phone.db;
      String accountPk = (await phone.db.externalAccountsDao.createAccount(
        walletPk: "0",
        currency: "ron",
        name: "Northbank card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      )).externalAccountPk;
      for (ExternalSourceKind kind in [ExternalSourceKind.scan, ExternalSourceKind.statement]) {
        await phone.db.externalAccountsDao.sourceOfKind(accountPk, kind, label: kind.name);
      }
      for (String pk in ["lamp", "chair"]) {
        await phone.db.into(phone.db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: Value(pk),
              name: pk,
              amount: -80,
              note: "",
              categoryFk: "1",
              walletFk: const Value("0"),
              dateCreated: Value(DateTime(2026, 11, 3)),
              dateTimeModified: Value(DateTime.now()),
            ));
      }
      await sync(phone);
      await sync(computer);

      ParsedRow row(int day, double amount, String name, {int? booked}) => ParsedRow(
            eventDate: DateTime(2026, 11, day),
            bookingDate: booked == null ? null : DateTime(2026, 11, booked),
            amount: amount,
            counterparty: name,
            lineText: name,
          );
      // The app lists the lunch by its booking day, and the phone read the 2nd to the 4th in full. The other
      // payment of 60 is on the 1st, which it may have read only in part.
      await importInto(phone, accountPk, ExternalSourceKind.scan, [
        row(4, -30, "Pharmacy Nova"),
        row(4, -50, "Green Market"),
        row(3, -80, "Corner Shop"),
        row(4, -35, "Lunch Bar"),
        row(1, -60, "Bakery"),
      ], fullDays: {
        for (int day in [2, 3, 4]) DateTime(2026, 11, day),
      });
      await importInto(computer, accountPk, ExternalSourceKind.statement, [
        row(4, -30, "PHARMACY NOVA"),
        row(4, -50, "NORDWIND RETAIL SRL"),
        row(3, -80, "ACME SERVICES SRL"),
        row(2, -35, "LUNCH BAR", booked: 4),
        row(1, -60, "NORDWIND FOODS SRL"),
      ]);
      // The user links the payment of 80 to another entry on each device, so they are two payments.
      for ((Device, String) link in [(phone, "lamp"), (computer, "chair")]) {
        FinanceDatabase db = link.$1.db;
        global.database = db;
        ExternalTransaction t = (await db.select(db.externalTransactions).get()).firstWhere((t) => t.amount == -80);
        await db.into(db.externalMatchDecisions).insert(ExternalMatchDecisionsCompanion.insert(
              externalTransactionFk: t.externalTransactionPk,
              externalAccountFk: accountPk,
              kind: ExternalDecisionKind.confirmed,
              entryRef: Value(CashcavalEntryRef(transactionPk: link.$2)),
              dateTimeModified: Value(DateTime.now()),
            ));
      }

      List<Device> order = statementFirst ? [computer, phone] : [phone, computer];
      for (Device device in [...order, ...order]) {
        await sync(device);
      }
      Map<String, Object?> onPhone = await state(phone);
      expect(onPhone, await state(computer));
      List<Object?> values = (onPhone["transactions"] as Map).values.map((v) => (v as List)[3]).toList();
      expect(values, unorderedEquals([-30, -50, -80, -80, -35, -60, -60]));
      expect((onPhone["decisions"] as Map), hasLength(2));
      for (Device device in [phone, computer]) {
        global.database = device.db;
        expect(await repairExternalAccounts(device.db), isFalse);
        await device.db.close();
      }
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  test("one statement imported on two devices before they sync leaves each payment once", () async {
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    global.database = a.db;
    String accountPk = (await a.db.externalAccountsDao.createAccount(
      walletPk: "0",
      currency: "ron",
      name: "Northbank card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10, 1),
    )).externalAccountPk;
    await a.db.externalAccountsDao
        .sourceOfKind(accountPk, ExternalSourceKind.statement, label: "Statements");
    await sync(a);
    await sync(b);

    // Two equal purchases of one day are two rows on every device.
    List<ParsedRow> rows = [...statement(), statement()[1]];
    await importInto(a, accountPk, ExternalSourceKind.statement, rows);
    await importInto(b, accountPk, ExternalSourceKind.statement, rows);
    for (Device device in [a, b, a, b]) {
      await sync(device);
    }
    for (Device device in [a, b]) {
      expect(await device.db.select(device.db.externalSourceRows).get(), hasLength(4));
      expect(await device.db.select(device.db.externalTransactions).get(), hasLength(4));
    }
    expect(await state(a), await state(b));

    // The statement updates the rows that are left, and adds none.
    await importInto(b, accountPk, ExternalSourceKind.statement, rows);
    expect(await b.db.select(b.db.externalSourceRows).get(), hasLength(4));
    await a.db.close();
    await b.db.close();
  });
}

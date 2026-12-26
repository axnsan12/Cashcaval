import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/matchRunner.dart' show runMatchingForAll;
import 'package:budget/struct/transactionCurrency.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/passing_time.dart';
import 'helpers/sync_harness.dart';

// Payments in another currency that one device settles while another one changes them
// (docs/features/transaction-currency.md §4.3). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;
  late FakeRemote remote;
  late Device a, b;
  DateTime clock() => DateTime(2026, 12, 14, 10);
  // Row times well in the past, as of changes that were made before the bank's row came.
  DateTime at(int minute) => DateTime(2026, 11, 13, 9, minute);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });
  setUp(() async {
    folder = Directory.systemTemp.createTempSync('cashcaval-settlement-sync');
    remote = FakeRemote(clock);
    a = Device("a", folder);
    b = Device("b", folder);
    global.database = a.db;
    await a.db.into(a.db.wallets).insert(WalletsCompanion.insert(
        walletPk: const Value("card"),
        name: "Card",
        order: 1,
        currency: const Value("ron"),
        dateTimeModified: Value(at(0))));
    await a.db.into(a.db.categories).insert(CategoriesCompanion.insert(
        categoryPk: const Value("food"), name: "Food", order: 1, dateTimeModified: Value(at(0))));
    await a.db.externalAccountsDao.createAccount(
      walletPk: "card",
      currency: "ron",
      name: "Northbank card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10, 1),
    );
  });
  tearDown(() async {
    await a.db.close();
    await b.db.close();
    folder.deleteSync(recursive: true);
  });

  // The bank's row of a payment on November 12 reaches a device.
  Future<void> book(Device d, String name, double amount, double euros) async {
    global.database = d.db;
    ExternalAccount account = (await d.db.externalAccountsDao.getAccounts()).single;
    ExternalSource source = await d.db.externalAccountsDao
        .sourceOfKind(account.externalAccountPk, ExternalSourceKind.statement, label: "Statements");
    await ExternalImporter(d.db).apply(ExternalImportRequest(
      accountPk: account.externalAccountPk,
      sourcePk: source.externalSourcePk,
      rows: [
        MatchingFixture.row(DateTime(2026, 11, 12), amount, name,
            booked: DateTime(2026, 11, 14), originalAmount: euros, originalCurrency: "EUR"),
      ],
      periodStart: DateTime(2026, 11, 1),
      periodEnd: DateTime(2026, 11, 30),
      complete: true,
    ));
    await runMatchingForAll(d.db);
  }

  Future<void> syncAll() async {
    for (Device d in [b, a, b, a]) {
      await d.sync(remote, clock: clock);
    }
    for (Device d in [a, b]) {
      expect((await d.sync(remote, clock: clock)).uploaded, isFalse, reason: d.name);
    }
  }

  test("a new name from the other device stays, and so does the bank's amount", () async {
    await a.db.into(a.db.transactions).insert(withTransactionCurrency(
          Transaction(
            transactionPk: "dinner",
            name: "Taverna Lisboa",
            amount: 0,
            note: "",
            categoryFk: "food",
            walletFk: "card",
            dateCreated: DateTime(2026, 11, 12, 20),
            dateTimeModified: at(1),
            income: false,
            paid: true,
            skipPaid: true,
          ),
          TransactionCurrency.atRate(originalAmount: -12, originalCurrency: "eur", rate: 4.97),
        ));
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);

    await (a.db.update(a.db.transactions)..where((t) => t.transactionPk.equals("dinner")))
        .write(TransactionsCompanion(name: const Value("Dinner with Ana"), dateTimeModified: Value(at(5))));
    await book(b, "TAVERNA LISBOA", -61.18, -12);
    expect((await b.db.getTransactionFromPk("dinner")).amount, -61.18);
    await syncAll();
    for (Device d in [a, b]) {
      Transaction t = await d.db.getTransactionFromPk("dinner");
      expect([t.name, t.amount, t.originalAmount, t.amountSource],
          ["Dinner with Ana", -61.18, -12, AccountAmountSource.bankBooked], reason: d.name);
    }
  });

  test("a new name of an item from the other device stays, and the items share the bank's amount", () async {
    CompositeItemDraft item(String name, double amount) => CompositeItemDraft(
        name: name, amount: amount, kind: CompositeItemKind.expense, categoryPk: "food");
    String pk = (await saveComposite(
      a.db,
      CompositeDraft(
        name: "Taverna Lisboa",
        walletPk: "card",
        date: DateTime(2026, 11, 12, 20),
        total: -12,
        currency: TransactionCurrency.atRate(originalAmount: -12, originalCurrency: "eur", rate: 4.97),
        items: [item("Mains", -9), item("Drinks", -3)],
      ),
    ))!;
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);

    await letTimePass([a.db, b.db], remote: remote);
    await (a.db.update(a.db.transactions)..where((t) => t.name.equals("Mains")))
        .write(TransactionsCompanion(name: const Value("Grilled fish"), dateTimeModified: Value(DateTime.now())));
    await book(b, "TAVERNA LISBOA", -61.18, -12);
    expect((await itemsOf(b.db, pk)).map((t) => t.amount), [-45.89, -15.29]);
    await syncAll();
    for (Device d in [a, b]) {
      List<Transaction> items = await itemsOf(d.db, pk);
      expect(items.map((t) => (t.name, t.amount, t.originalAmount)),
          [("Grilled fish", -45.89, -9), ("Drinks", -15.29, -3)], reason: d.name);
      expect((await d.db.select(d.db.compositeTransactions).getSingle()).total, -61.18);
    }
  });
}

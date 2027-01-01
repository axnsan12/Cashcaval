import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/dayRateFollow.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadDatedRates, storeSnapshot;
import 'package:budget/struct/exchangeRateUpdates.dart';
import 'package:budget/struct/settingsTables.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/scheduled_rows.dart';
import 'helpers/sync_harness.dart';
import 'helpers/widget_harness.dart';

// An amount at the rate of its day follows once the rate of that day arrives (docs/features/transaction-currency.md
// §5.7). Accounts are in lei. Rates and transactions are invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });
  setUp(() => loadTestSettings({
        "selectedWalletPk": "card",
        "notificationsUpcomingTransactions": false,
        "cachedCurrencyExchange": {"eur": 0.9, "ron": 4.5, "usd": 1.0},
        "cachedCurrencyExchangeRetrievedDate": DateTime(2027, 1, 20, 9).toString(),
      }).then((_) => global.sharedPreferences.remove(dayRateFollowPreference)));
  tearDown(() => currentDatedRates = DatedRates.empty());

  // One euro is 5.00 lei on January 20, and 5.20 lei on each later day.
  final http.Client api = MockClient((request) async => http.Response(
      json.encode({
        "usd": {"eur": 4.5 / 5.2, "ron": 4.5, "usd": 1.0},
      }),
      200));
  final DateTime due = DateTime(2027, 1, 28, 9);

  // Adds a subscription of 10.00 EUR that is due on January 28, at the rate of January 20.
  Future<FinanceDatabase> open(WidgetTester tester) async {
    FinanceDatabase db = await openScheduled(tester);
    await dbRun(tester, () async {
      await storeSnapshot(db, "2027-01-20", {"ron": 4.5, "eur": 0.9, "usd": 1.0}, {"ron", "eur", "usd"});
      currentDatedRates = await loadDatedRates(db);
      await addRow(db, "plan", -50, date: due);
      await setTransactionCurrency(db, await db.getTransactionFromPk("plan"),
          TransactionCurrency.atRate(originalAmount: -10, originalCurrency: "eur", rate: 5));
    });
    return db;
  }

  Future<void> check(FinanceDatabase db, DateTime now) =>
      ExchangeRateUpdates(db, client: api, now: () => now).check();

  for ((String, DateTime) c in [("on its day", due), ("after the app was closed for a week", DateTime(2027, 2, 4, 9))]) {
    testWidgets("a due payment gets the rate of its day, ${c.$1}", (tester) async {
      FinanceDatabase db = await open(tester);
      await dbRun(tester, () async {
        await check(db, c.$2);
        expect((await loadDatedRates(db)).isExact("eur", dayOf(due)), isTrue);
        expect((await db.getTransactionFromPk("plan")).amount, -52);
      });
    });
  }

  testWidgets("a payment that was paid before the rate of its day arrived gets it", (tester) async {
    FinanceDatabase db = await open(tester);
    await dbRun(tester, () async {
      await markAsPaid(transaction: await db.getTransactionFromPk("plan"), paidDate: due, showMessage: false);
      expect((await db.getTransactionFromPk("plan")).amount, -50);
      await check(db, due.add(const Duration(hours: 2)));
      expect((await db.getTransactionFromPk("plan")).amount, -52);
    });
  });

  // The rates of a day, as units of lei per euro.
  Future<void> rate(FinanceDatabase db, String day, double lei) =>
      storeSnapshot(db, day, {"ron": 4.5, "eur": 4.5 / lei, "usd": 1.0}, {"ron", "eur", "usd"});
  Future<int> follow(FinanceDatabase db, DateTime now) =>
      followDayRates(db, loadRates: () => loadDatedRates(db), now: now);
  final TransactionCurrency euros = TransactionCurrency.atRate(originalAmount: -10, originalCurrency: "eur", rate: 5);
  // Adds an ordinary payment of 10.00 EUR with these amounts.
  Future<void> paid(FinanceDatabase db, String pk, {DateTime? date, TransactionCurrency? currency}) async {
    await addRow(db, pk, -50, date: date ?? due, repeats: false);
    await setTransactionCurrency(db, await db.getTransactionFromPk(pk), currency ?? euros);
  }

  Future<Map<String, double>> all(FinanceDatabase db) async =>
      {for (Transaction t in await db.select(db.transactions).get()) t.transactionPk: t.amount};
  Future<List<Object?>> versions(FinanceDatabase db) async => [
        for (QueryRow row in await db
            .customSelect("SELECT row_pk, changed_at FROM row_versions WHERE synced_table = 'transactions' ORDER BY row_pk")
            .get())
          row.data.toString(),
      ];
  // Runs `body` on a database that knows the rate of January 20, as the app ran on January 21 for the first time.
  void known(String name, Future<void> Function(FinanceDatabase db) body) => testWidgets(name, (tester) async {
        FinanceDatabase db = await openScheduled(tester);
        await dbRun(tester, () async {
          await rate(db, "2027-01-20", 5);
          await follow(db, DateTime(2027, 1, 21, 9));
          await body(db);
        });
      });

  known("only an estimate at the rate of an earlier day follows, once, and keeps its modification time", (db) async {
    DateTime saved = DateTime(2027, 1, 28, 10);
    await paid(db, "day");
    await paid(db, "typed", currency: euros.withTypedRate(5));
    await paid(db, "charged", currency: euros.withAccountAmount(50));
    await paid(db, "pending", currency: euros.withAccountAmount(50, source: AccountAmountSource.bankPending));
    await paid(db, "booked", currency: euros.withAccountAmount(50, source: AccountAmountSource.bankBooked));
    await paid(db, "other", currency: euros.atDayRate(5.07));
    await db.update(db.transactions).write(TransactionsCompanion(dateTimeModified: Value(saved)));
    await rate(db, "2027-01-28", 5.2);
    expect(await follow(db, due), 1);
    Map<String, double> expected = {
      "day": -52, "typed": -50, "charged": -50, "pending": -50, "booked": -50, "other": -50.7, //
    };
    expect(await all(db), expected);
    expect({for (Transaction t in await db.select(db.transactions).get()) t.dateTimeModified}, {saved});
    expect(await repairTransactionCurrencies(db), isFalse);
    // The day gets a newer rate: what was paid stays, and nothing is written again.
    List<Object?> before = await versions(db);
    await rate(db, "2027-01-28", 5.3);
    expect(await follow(db, due), 0);
    expect(await all(db), expected);
    expect(await versions(db), before);
  });

  known("the rates of earlier days are searched once, for a paid payment with another rate", (db) async {
    await paid(db, "other", currency: euros.atDayRate(5.07));
    await paid(db, "same", currency: euros.atDayRate(5.2));
    await addRow(db, "due", -50, date: due);
    await setTransactionCurrency(db, await db.getTransactionFromPk("due"), euros);
    _CountedRates rates = _CountedRates();
    for (int run = 0; run < 3; run++) {
      await followDayRates(db, loadRates: () async => rates, now: due);
      expect(rates.searches, 1, reason: "run $run");
    }
    expect(await all(db), {"other": -50.7, "same": -52, "due": -52});
  });

  known("old payments stay when rates of past months arrive, and after an update of the app", (db) async {
    await paid(db, "before the first run", date: DateTime(2027, 1, 20, 23));
    await paid(db, "31 days ago", date: DateTime(2027, 1, 28, 9));
    await paid(db, "32 days ago", date: DateTime(2027, 1, 27, 9));
    await rate(db, "2027-01-19", 5);
    for (String day in ["2027-01-20", "2027-01-27", "2027-01-28"]) {
      await rate(db, day, day == "2027-01-20" ? 5.1 : 5.2);
    }
    await rate(db, "2027-01-21", 5);
    expect(await follow(db, DateTime(2027, 2, 28, 9)), 1);
    expect(await all(db), {"before the first run": -50, "31 days ago": -52, "32 days ago": -50});
  });

  known("a custom rate moves what is due, and nothing that was paid", (db) async {
    await paid(db, "paid");
    await addRow(db, "due", -50, date: due);
    await setTransactionCurrency(db, await db.getTransactionFromPk("due"), euros);
    await rate(db, "2027-01-28", 5);
    await db.into(db.customRates).insert(CustomRatesCompanion.insert(
        customRatePk: "eur-28", currencyCode: "eur", day: "2027-01-28", unitsPerUsd: const Value(4.5 / 6)));
    await follow(db, due);
    expect(await all(db), {"paid": -50, "due": -60});
  });

  known("a payment that is dated ahead gets the rate of its day when that comes", (db) async {
    await paid(db, "ahead");
    await follow(db, DateTime(2027, 1, 22, 9));
    // The rate that it has is replaced later, so no day has it anymore.
    await rate(db, "2027-01-20", 5.05);
    await rate(db, "2027-01-27", 5.1);
    expect(await follow(db, DateTime(2027, 1, 27, 9)), 0);
    await rate(db, "2027-01-28", 5.2);
    expect(await follow(db, due), 1);
    expect(await all(db), {"ahead": -52});
  });

  known("a bill with items, both sides of a transfer and a linked fee follow", (db) async {
    await db.into(db.wallets).insert(WalletsCompanion.insert(
        walletPk: const Value("euro"), name: "Euro", order: 9, currency: const Value("eur")));
    String bill = (await saveComposite(
        db,
        CompositeDraft(
          name: "Hosting",
          walletPk: "card",
          date: due,
          total: -55,
          items: [
            billItem("Server", -50, "phone")..payment = euros,
            billItem("Exchange fee", -5, "fees"),
          ],
        )))!;
    await addRow(db, "in", 100, category: "0", wallet: "euro", repeats: false);
    await addRow(db, "out", -500, category: "0", repeats: false, paired: "in");
    await setTransactionCurrency(db, await db.getTransactionFromPk("out"),
        TransactionCurrency.atRate(originalAmount: -100, originalCurrency: "eur", rate: 5));
    await addRow(db, "fee", -5, to: "out", repeats: false);
    await setTransactionCurrency(db, await db.getTransactionFromPk("fee"),
        TransactionCurrency.atRate(originalAmount: -1, originalCurrency: "eur", rate: 5));
    await rate(db, "2027-01-28", 5.2);
    expect(await follow(db, due), 3);
    expect([for (Transaction t in await itemsOf(db, bill)) t.amount], [-52, -5]);
    expect((await loadCompositeDraft(db, bill))!.total, -57);
    Map<String, double> amounts = await all(db);
    expect([amounts["in"], amounts["out"], amounts["fee"]], [100, -520, -5.2]);
    expect(await repairComposites(db), isFalse);
    expect(await repairTransactionCurrencies(db), isFalse);
  });

  known("without a payment at the rate of its day, no rates are read and nothing is written", (db) async {
    await addRow(db, "plain", -50, repeats: false);
    await paid(db, "booked", currency: euros.withAccountAmount(50, source: AccountAmountSource.bankBooked));
    List<Object?> before = await versions(db);
    expect(await followDayRates(db, loadRates: () => throw StateError("read"), now: due), 0);
    expect(await versions(db), before);
  });

  test("two devices that know different rates for today agree after a few syncs", () async {
    Directory folder = Directory.systemTemp.createTempSync("cashcaval-day-rate-sync");
    DateTime clock() => DateTime(2027, 1, 28, 12);
    FakeRemote remote = FakeRemote(clock);
    List<Device> devices = [Device("a", folder), Device("b", folder)];
    // Each device remembers on its own what it did.
    Map<Device, String?> memories = {};
    Future<int> followOn(Device d) async {
      global.database = d.db;
      String? memory = memories[d];
      await (memory == null
          ? global.sharedPreferences.remove(dayRateFollowPreference)
          : global.sharedPreferences.setString(dayRateFollowPreference, memory));
      int changed = await follow(d.db, due);
      memories[d] = global.sharedPreferences.getString(dayRateFollowPreference);
      return changed;
    }

    FinanceDatabase first = global.database = devices.first.db;
    DateTime added = DateTime(2027, 1, 21, 9);
    await first.into(first.wallets).insert(WalletsCompanion.insert(
        walletPk: const Value("card"), name: "Card", order: 1, currency: const Value("ron"), dateTimeModified: Value(added)));
    await first.into(first.categories).insert(CategoriesCompanion.insert(
        categoryPk: const Value("games"), name: "Games", order: 1, dateTimeModified: Value(added)));
    await rate(first, "2027-01-20", 5);
    await paid(first, "paid");
    await addRow(first, "due", -50, date: due);
    await setTransactionCurrency(first, await first.getTransactionFromPk("due"), euros);
    for (Device d in devices) {
      await d.sync(remote, clock: clock);
    }
    await rate(devices.last.db, "2027-01-20", 5);
    for (Device d in devices) {
      await rate(d.db, "2027-01-28", d == devices.first ? 5.2 : 5.3);
    }
    int writes = 0;
    for (int round = 0; round < 4; round++) {
      for (Device d in devices) {
        writes += await followOn(d);
        await d.sync(remote, clock: clock);
      }
    }
    expect(writes, lessThanOrEqualTo(4));
    Map<String, double> amounts = await all(devices.first.db);
    expect(await all(devices.last.db), amounts);
    expect(amounts.values, everyElement(anyOf(-52, -53)));
    for (Device d in devices) {
      expect(await followOn(d), 0);
      expect((await d.sync(remote, clock: clock)).uploaded, isFalse);
      await d.db.close();
    }
    folder.deleteSync(recursive: true);
  });
}

// The rates of January 20 and 28, which count the searches through earlier days.
class _CountedRates extends DatedRates {
  _CountedRates()
      : super(snapshots: {
          "ron": SplayTreeMap.of({"2027-01-20": 4.5, "2027-01-28": 4.5}),
          "eur": SplayTreeMap.of({"2027-01-20": 0.9, "2027-01-28": 4.5 / 5.2}),
        }, customChanges: {}, todaysRates: {});
  int searches = 0;

  @override
  bool isRateOfEarlierDay(double rate, String day, String from, String to) {
    searches++;
    return super.isRateOfEarlierDay(rate, day, from, to);
  }
}

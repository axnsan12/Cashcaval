import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/initializeNotifications.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz;

import 'fakes/recording_notifications.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// Paying a repeating transfer: both legs, the amount entered at payment, and the next occurrence.
// Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    currenciesJSON = jsonDecode(File("assets/static/generated/currencies.json").readAsStringSync());
  });
  tearDownAll(() => currenciesJSON = {});

  setUp(() => loadTestSettings({
        "selectedWalletPk": "card",
        "notificationsUpcomingTransactions": false,
        "confirmUpcomingAmount": 2,
      }));

  Future<void> insertLeg(FinanceDatabase db, String pk, double amount,
          {required String wallet, String? paired, bool? income, DateTime? endDate}) =>
      db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value(pk),
            name: "Savings",
            amount: amount,
            note: "",
            categoryFk: "0",
            walletFk: Value(wallet),
            income: Value(income ?? amount > 0),
            type: Value(TransactionSpecialType.repetitive),
            reoccurrence: Value(BudgetReoccurence.monthly),
            periodLength: Value(1),
            paid: Value(false),
            createdAnotherFutureTransaction: Value(false),
            pairedTransactionFk: Value(paired),
            endDate: Value(endDate),
            dateCreated: Value(DateTime(2027, 1, 10, 9, 0, (income ?? amount > 0) ? 31 : 30)),
          ));

  Future<List<Transaction>> rows(FinanceDatabase db, {required bool paid}) =>
      (db.select(db.transactions)
            ..where((t) => t.paid.equals(paid))
            ..orderBy([(t) => OrderingTerm.asc(t.amount)]))
          .get();

  Future<void> payThroughPopup(WidgetTester tester, Transaction leg, String amount) async {
    openPayPopup(navigatorKey.currentContext!, leg);
    await settle(tester);
    await tester.tap(find.text(leg.income ? "Deposit" : "Pay").last);
    await settle(tester);
    // The sheet opens with the scheduled amount in it, which the first digit replaces.
    for (String key in amount.split("")) {
      await tester.tap(find.text(key).last);
      await tester.pump();
    }
    await tester.tap(find.byKey(const Key("addSuccess")));
    await settle(tester);
    await settle(tester);
  }

  for (bool payIncoming in [false, true]) {
    for (String link in ["incoming", "outgoing"]) {
      testWidgets(
          "the amount entered for the ${payIncoming ? "incoming" : "outgoing"} leg reaches the "
          "other one, linked from the $link leg", (tester) async {
        phoneScreen(tester);
        FinanceDatabase db = await openTestDatabase(tester);
        await pumpExternalApp(tester, const Scaffold());
        await dbRun(tester, () async {
          await db.into(db.categories).insert(
              CategoriesCompanion.insert(categoryPk: Value("0"), name: "Transfer", order: 1));
          await insertLeg(db, "in", 100,
              wallet: "cash", paired: link == "incoming" ? "out" : null);
          await insertLeg(db, "out", -100,
              wallet: "card", paired: link == "outgoing" ? "in" : null);
        });
        for (int i = 1; i <= 3; i++) {
          List<Transaction> due = await dbRun(tester, () => rows(db, paid: false));
          expect(due.map((t) => t.amount), [-100, 100], reason: "occurrence $i");
          await payThroughPopup(tester, payIncoming ? due.last : due.first, "7$i");
          List<Transaction> paid = await dbRun(tester, () => rows(db, paid: true));
          expect(paid.map((t) => t.amount).toSet(),
              {for (int k = 1; k <= i; k++) ...[-70.0 - k, 70.0 + k]},
              reason: "occurrence $i");
        }
        await dismissSnackbars(tester);
      });
    }
  }

  // Opens the app with the Balance Correction category and the two legs of a transfer.
  Future<FinanceDatabase> openWithLegs(
    WidgetTester tester, {
    double outgoing = -100,
    double incoming = 100,
    DateTime? incomingEnds,
    AllWallets? wallets,
  }) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await pumpExternalApp(tester, const Scaffold(), allWallets: wallets);
    await dbRun(tester, () async {
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value("0"), name: "Transfer", order: 1));
      await insertLeg(db, "in", incoming, wallet: "cash", income: true, endDate: incomingEnds);
      await insertLeg(db, "out", outgoing, wallet: "card", income: false, paired: "in");
    });
    return db;
  }

  Future<Transaction> read(WidgetTester tester, FinanceDatabase db, String pk) =>
      dbRun(tester, () => db.getTransactionFromPk(pk));

  // The titles of the snackbar on screen and of the ones waiting behind it.
  List<String> snackbarTitles() =>
      [for (var message in snackbarKey.currentState!.currentQueue) message.title];

  for ((double, double) amounts in [(-100, 0), (0, 100), (0, 0)]) {
    testWidgets("the amount reaches the other leg with legs scheduled at $amounts", (tester) async {
      FinanceDatabase db =
          await openWithLegs(tester, outgoing: amounts.$1, incoming: amounts.$2);
      await payThroughPopup(tester, await read(tester, db, "out"), "71");
      expect((await read(tester, db, "out")).amount, -71);
      expect((await read(tester, db, "in")).amount, 71);
      // The next occurrences keep their scheduled amounts.
      expect((await read(tester, db, "out::predict::1")).amount, amounts.$1);
      expect((await read(tester, db, "in::predict::1")).amount, amounts.$2);
      await dismissSnackbars(tester);
    });
  }

  testWidgets("a leg scheduled at 0 in another currency gets the amount at the current rate",
      (tester) async {
    appStateSettings["customCurrencyAmounts"] = {"eur": 0.8, "ron": 4.0};
    TransactionWallet euro = testWallets.last.copyWith(currency: Value("eur"));
    AllWallets wallets = AllWallets(
      list: [testWallets.first, euro],
      indexedByPk: {"card": testWallets.first, "cash": euro},
    );
    FinanceDatabase db = await openWithLegs(tester, incoming: 0, wallets: wallets);
    await payThroughPopup(tester, await read(tester, db, "out"), "75");
    expect((await read(tester, db, "out")).amount, -75);
    expect((await read(tester, db, "in")).amount, closeTo(15, 1e-9));
    await dismissSnackbars(tester);
  });

  // The accounts of the legs in other currencies, next to the one selected on Home, which is in lei with two decimals.
  AllWallets accountsIn(String outgoing, String incoming, {int decimals = 2}) {
    List<TransactionWallet> accounts = [
      testWallet("home", "Main", 0),
      testWallet("card", "Card", 1).copyWith(currency: Value(outgoing), decimals: decimals),
      testWallet("cash", "Savings", 2).copyWith(currency: Value(incoming), decimals: decimals),
    ];
    appStateSettings.addAll({
      "selectedWalletPk": "home",
      "customNumberFormat": true,
      "cachedCurrencyExchange": {"eur": 0.8, "ron": 4.0, "btc": 0.00001},
    });
    return AllWallets(
        list: accounts, indexedByPk: {for (TransactionWallet w in accounts) w.walletPk: w});
  }

  for (var (String name, String from, String to, double incoming, String leg, String scheduled, String typed,
          (double, double) paid) in [
    ("two EUR accounts", "eur", "eur", 150.0, "out", "€150", "120.55", (-120.55, 120.55)),
    ("two EUR accounts", "eur", "eur", 150.0, "in", "€150", "120.55", (-120.55, 120.55)),
    // The legs keep their rate, 5 lei for a euro.
    ("a EUR and a RON account", "eur", "ron", 750.0, "out", "€150", "120.5", (-120.5, 602.5)),
    ("a EUR and a RON account", "eur", "ron", 750.0, "in", "lei750", "601", (-120.2, 601)),
    // The other leg is rounded to the decimals of its account.
    ("a EUR and a RON account", "eur", "ron", 746.38, "out", "€150", "75.55", (-75.55, 375.93)),
    ("a EUR and a RON account", "eur", "ron", 746.38, "in", "lei746.38", "380", (-76.37, 380)),
  ]) {
    testWidgets("$typed typed for the ${leg == "in" ? "incoming" : "outgoing"} leg of $scheduled between $name", (tester) async {
      FinanceDatabase db = await openWithLegs(tester,
          outgoing: -150, incoming: incoming, wallets: accountsIn(from, to));
      openPayPopup(navigatorKey.currentContext!, await read(tester, db, leg));
      await settle(tester);
      await tester.tap(find.text(leg == "in" ? "Deposit" : "Pay").last);
      await settle(tester);
      expect(find.descendant(of: find.byType(SelectAmount), matching: find.text(scheduled)), findsOneWidget);
      for (String key in typed.split("")) {
        await tester.tap(find.text(key).last);
        await tester.pump();
      }
      await tester.tap(find.byKey(const Key("addSuccess")));
      await settle(tester);
      expect(((await read(tester, db, "out")).amount, (await read(tester, db, "in")).amount), paid);
      // The next occurrences keep their scheduled amounts.
      expect((await read(tester, db, "out::predict::1")).amount, -150);
      expect((await read(tester, db, "in::predict::1")).amount, incoming);
      await dismissSnackbars(tester);
    });
  }

  testWidgets("the scheduled amount keeps the decimals that only its account has", (tester) async {
    FinanceDatabase db = await openWithLegs(tester,
        outgoing: -0.00123456, incoming: 0.00123456, wallets: accountsIn("btc", "btc", decimals: 8));
    await payThroughPopup(tester, await read(tester, db, "out"), "");
    expect(((await read(tester, db, "out")).amount, (await read(tester, db, "in")).amount),
        (-0.00123456, 0.00123456));
    await dismissSnackbars(tester);
  });

  // Runs `change` and returns how many times it refreshes an open list of transactions. The list
  // listens outside the fake clock, where its query can't hold up the writes of `change`.
  Future<int> refreshes(
      WidgetTester tester, FinanceDatabase db, Future<void> Function() change) async {
    int count = 0;
    late StreamSubscription<List<Transaction>> subscription;
    await dbRun(tester, () async {
      subscription = db.select(db.transactions).watch().listen((_) => count++);
      // The list as it is when the listening starts.
      await waitUntil(() => count > 0);
    });
    count = 0;
    await change();
    await settle(tester);
    await dbRun(tester, () => subscription.cancel());
    return count;
  }

  testWidgets("a payment and a skip each refresh the lists once and show one snackbar",
      (tester) async {
    FinanceDatabase db = await openWithLegs(tester);
    Transaction due = await read(tester, db, "out");
    expect(await refreshes(tester, db, () => dbRun(tester, () => markAsPaid(transaction: due))), 1);
    expect(snackbarTitles(), ["Paid: Savings"]);
    await dismissSnackbars(tester);
    due = await read(tester, db, "out::predict::1");
    expect(
        await refreshes(tester, db, () => dbRun(tester, () => markAsSkipped(transaction: due))), 1);
    expect(snackbarTitles(), hasLength(1));
    await dismissSnackbars(tester);
    List<Transaction> open = await dbRun(
        tester, () async => (await rows(db, paid: false)).where((t) => !t.skipPaid).toList());
    expect(open.map((t) => t.transactionPk), ["out::predict::2", "in::predict::2"]);
    expect(open.first.pairedTransactionFk, "in::predict::2");
  });

  testWidgets("removing a payment refreshes the lists once", (tester) async {
    FinanceDatabase db = await openWithLegs(tester);
    await dbRun(tester, () async => markAsPaid(transaction: await db.getTransactionFromPk("out")));
    await dismissSnackbars(tester);
    Transaction paid = await read(tester, db, "out");
    expect(await refreshes(tester, db, () async {
      openUnpayPopup(navigatorKey.currentContext!, paid);
      await settle(tester);
      await tester.tap(find.text("Remove").last);
    }), 1);
    expect((await read(tester, db, "out")).paid, isFalse);
  });

  testWidgets("a payment that fails changes neither leg", (tester) async {
    FinanceDatabase db = await openWithLegs(tester);
    await dbRun(tester, () async {
      await db.customStatement("CREATE TRIGGER refuse BEFORE INSERT ON transactions "
          "WHEN NEW.transaction_pk = 'out::predict::1' BEGIN SELECT RAISE(ABORT, 'refused'); END");
      Transaction due = await db.getTransactionFromPk("out");
      await expectLater(markAsPaid(transaction: due), throwsA(anything));
      List<Transaction> all = await db.select(db.transactions).get();
      expect({for (Transaction t in all) t.transactionPk: t.paid}, {"in": false, "out": false});
    });
    expect(snackbarTitles(), isEmpty);
  });

  testWidgets("a transfer ends as a whole when the series of one leg ends", (tester) async {
    FinanceDatabase db = await openWithLegs(tester, incomingEnds: DateTime(2027, 1, 20));
    await dbRun(tester, () async {
      await markAsPaid(transaction: await db.getTransactionFromPk("out"));
      expect(await rows(db, paid: false), isEmpty);
      expect(await rows(db, paid: true), hasLength(2));
    });
    expect(snackbarTitles(), ["End Date Reached"]);
    await dismissSnackbars(tester);
  });

  // Pays the incoming leg alone, as automatic payment does when only that leg is due.
  Future<Map<String, Transaction>> payIncomingAlone(WidgetTester tester, FinanceDatabase db) =>
      dbRun(tester, () async {
        appStateSettings["automaticallyPayRepetitive"] = true;
        DateTime now = DateTime.now();
        for ((String, int) leg in [("in", -3), ("out", 2)]) {
          await (db.update(db.transactions)..where((t) => t.transactionPk.equals(leg.$1))).write(
              TransactionsCompanion(
                  dateCreated: Value(DateTime(now.year, now.month, now.day + leg.$2, 9))));
        }
        await markSubscriptionsAsPaid(navigatorKey.currentContext!);
        return {for (Transaction t in await db.select(db.transactions).get()) t.transactionPk: t};
      });

  for (bool skip in [false, true]) {
    testWidgets("${skip ? "skipping" : "paying"} a leg leaves the other one as it was paid before",
        (tester) async {
      FinanceDatabase db = await openWithLegs(tester);
      Map<String, Transaction> before = await payIncomingAlone(tester, db);
      expect((before["in"]!.paid, before["out"]!.paid), (true, false));
      OccurrencePayment? payment;
      await dbRun(tester, () async {
        if (skip) {
          await markAsSkipped(transaction: before["out"]!);
        } else {
          payment = await markAsPaid(transaction: before["out"]!, paidAmount: -98);
        }
      });
      expect(await read(tester, db, "in"), before["in"]);
      // The series goes on, and its next occurrence names the one that the other leg has.
      Transaction next = await read(tester, db, "out::predict::1");
      expect((next.paid, next.amount, next.pairedTransactionFk), (false, -100, "in::predict::1"));
      expect(await read(tester, db, "in::predict::1"), before["in::predict::1"]);
      if (payment != null) {
        expect((await read(tester, db, "out")).amount, -98);
        await dbRun(tester, () => undoPayment(payment!));
        expect(await read(tester, db, "in"), before["in"]);
        Transaction out = await read(tester, db, "out");
        expect((out.paid, out.amount), (false, -100));
        // The seconds put the outgoing leg first.
        expect(out.dateCreated.difference(before["out"]!.dateCreated).inMinutes, 0);
        expect(await dbRun(tester, () => db.tryGetTransactionFromPk("out::predict::1")), isNull);
        expect(await read(tester, db, "in::predict::1"), before["in::predict::1"]);
      }
      await dismissSnackbars(tester);
    });
  }

  testWidgets("a repeating correction in the minute of a transfer is paid alone", (tester) async {
    FinanceDatabase db = await openWithLegs(tester);
    await dbRun(tester, () async {
      await insertLeg(db, "lone", -40, wallet: "cash");
      await markAsPaid(transaction: await db.getTransactionFromPk("lone"));
      expect((await rows(db, paid: true)).map((t) => t.transactionPk), ["lone"]);
      expect((await db.getTransactionFromPk("lone::predict::1")).pairedTransactionFk, isNull);
      expect(await db.tryGetTransactionFromPk("in::predict::1"), isNull);
    });
    await dismissSnackbars(tester);
  });

  testWidgets("a paid leg without a next occurrence gets one, and keeps its payment", (tester) async {
    FinanceDatabase db = await openWithLegs(tester);
    await dbRun(
        tester,
        () => (db.update(db.transactions)..where((t) => t.transactionPk.equals("in")))
            .write(const TransactionsCompanion(paid: Value(true))));
    Transaction before = await read(tester, db, "in");
    Transaction due = await read(tester, db, "out");
    OccurrencePayment payment =
        await dbRun(tester, () => markAsPaid(transaction: due, paidAmount: -98));
    Transaction after = await read(tester, db, "in");
    expect((after.paid, after.amount, after.dateCreated), (true, 100, before.dateCreated));
    expect(payment.added, ["out::predict::1", "in::predict::1"]);
    expect((await read(tester, db, "out::predict::1")).pairedTransactionFk, "in::predict::1");
    await dbRun(tester, () => undoPayment(payment));
    after = await read(tester, db, "in");
    expect((after.paid, after.createdAnotherFutureTransaction), (true, false));
    expect((await read(tester, db, "out")).paid, isFalse);
    await dismissSnackbars(tester);
  });

  for (bool unpaidAgain in [false, true]) {
    testWidgets(
        "Undo keeps a next occurrence that was paid${unpaidAgain ? " and unpaid again" : ""}, and "
        "paying again leaves it alone", (tester) async {
      FinanceDatabase db = await openWithLegs(tester);
      await dbRun(tester, () async {
        OccurrencePayment first =
            await markAsPaid(transaction: await db.getTransactionFromPk("out"), paidAmount: -101);
        await markAsPaid(
            transaction: await db.getTransactionFromPk("out::predict::1"), paidAmount: -102);
        if (unpaidAgain) await removePayment(await db.getTransactionFromPk("out::predict::1"));
        await undoPayment(first);
      });
      Transaction next = await read(tester, db, "out::predict::1");
      expect((next.paid, next.amount), (!unpaidAgain, -102));
      expect((await read(tester, db, "out")).paid, isFalse);
      await dbRun(tester, () async => markAsPaid(transaction: await db.getTransactionFromPk("out")));
      expect((await read(tester, db, "out")).paid, isTrue);
      expect(await read(tester, db, "out::predict::1"), next);
      await dismissSnackbars(tester);
    });
  }

  testWidgets("a payment reschedules once, and only the notifications of its legs", (tester) async {
    tz.initializeTimeZones();
    RecordingNotifications notifications = RecordingNotifications();
    FlutterLocalNotificationsPlatform.instance = notifications;
    int alarmChecks = 0;
    const MethodChannel alarms = MethodChannel("me.cvjd.cashcaval/alarms");
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(alarms, (call) async {
      alarmChecks++;
      return true;
    });
    addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(alarms, null));
    appStateSettings["notificationsUpcomingTransactions"] = true;
    appStateSettings["confirmUpcomingAmount"] = 0;
    FinanceDatabase db = await openWithLegs(tester);
    DateTime now = DateTime.now();
    await dbRun(tester, () async {
      await (db.update(db.transactions)).write(TransactionsCompanion(
          dateCreated: Value(DateTime(now.year, now.month, now.day + 2, 9))));
      for (int i = 0; i < 10; i++) {
        await insertLeg(db, "other$i", -5, wallet: "card");
        await (db.update(db.transactions)..where((t) => t.transactionPk.equals("other$i"))).write(
            TransactionsCompanion(
                name: Value("Other $i"),
                categoryFk: Value("food"),
                dateCreated: Value(DateTime(now.year, now.month, now.day + 3 + i, 9))));
      }
    });
    watchUpcomingNotifications(db);
    await setUpcomingNotifications(navigatorKey.currentContext);
    await settle(tester);
    expect(notifications.scheduled, hasLength(12));
    notifications.clear();
    alarmChecks = 0;

    openPayPopup(navigatorKey.currentContext!, await read(tester, db, "out"));
    await settle(tester);
    await tester.tap(find.text("Pay").last);
    await settle(tester);
    await settle(tester);
    expect(alarmChecks, 0);
    expect(notifications.cancelled, hasLength(2));
    expect(notifications.scheduled, hasLength(2));
    expect(notifications.bodies.values, ["Savings", "Savings"]);
    expect(notifications.pending, hasLength(12));
    await dismissSnackbars(tester);
  });
}

import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/scheduled_rows.dart';
import 'helpers/sync_harness.dart';
import 'helpers/widget_harness.dart';

// Repeating bills, fees and links to a whole bill on two devices that sync. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;
  late FakeRemote remote;
  late DateTime now;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  setUp(() async {
    await loadTestSettings({
      "selectedWalletPk": "card",
      "notificationsUpcomingTransactions": false,
      "markAsPaidOnOriginalDay": true,
    });
    folder = Directory.systemTemp.createTempSync('cashcaval-linked-sync');
    now = DateTime.now();
    remote = FakeRemote(() => now);
  });
  tearDown(() {
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      print("Could not remove ${folder.path}: $e");
    }
  });

  Future<void> syncAll(List<Device> devices, {int rounds = 2}) async {
    for (int i = 0; i < rounds; i++) {
      for (Device d in devices) {
        now = now.add(const Duration(minutes: 1));
        await d.sync(remote, clock: () => now);
      }
    }
  }

  // Every transaction of a device: its amount, payment, day and main transaction, by key.
  Future<Map<String, Object>> state(Device d) async => {
        for (Transaction t in await d.db.select(d.db.transactions).get())
          t.transactionPk: (t.amount, t.paid, t.dateCreated, mainKeyOf(t), t.linkType, t.compositeFk,
              t.createdAnotherFutureTransaction)
      };

  Future<void> seed(Device d) async {
    global.database = d.db;
    for (TransactionWallet w in testWallets) {
      await d.db.into(d.db.wallets).insert(
          WalletsCompanion.insert(walletPk: Value(w.walletPk), name: w.name, order: w.order, currency: Value("ron")),
          mode: InsertMode.insertOrReplace);
    }
    for (String c in ["0", "phone", "tv", "fees", "games"]) {
      await d.db.into(d.db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value(c), name: c, order: 1),
          mode: InsertMode.insertOrReplace);
    }
  }

  // Opens the app, which a payment needs, and runs `body` with two devices in sync.
  void twoDevices(String name, Future<void> Function(Device a, Device b) body) =>
      testWidgets(name, (tester) async {
        await openScheduled(tester, home: const Scaffold());
        await dbRun(tester, () async {
          Device a = Device("a", folder), b = Device("b", folder);
          await seed(a);
          await body(a, b);
          expect(await state(b), await state(a));
          for (Device d in [a, b]) {
            now = now.add(const Duration(minutes: 1));
            expect((await d.sync(remote, clock: () => now)).uploaded, isFalse, reason: "${d.name} has nothing new");
            await d.db.close();
          }
        });
        await dismissSnackbars(tester);
      });

  Future<void> on(Device d, Future<void> Function(FinanceDatabase db) work) async {
    global.database = d.db;
    await work(d.db);
  }

  twoDevices('a bill and a transfer with a fee, paid on both devices, get one next occurrence', (a, b) async {
    late String bill;
    await on(a, (db) async {
      bill = await addBill(db);
      await addTransfer(db);
      await addRow(db, "fee", -0.51, category: "fees", to: "out");
      await addRow(db, "cashback", 1, to: wholeCompositeKey(bill), type: TransactionLinkType.cashback);
    });
    await syncAll([a, b], rounds: 1);
    for (Device d in [a, b]) {
      await on(d, (db) async {
        await markAsPaid(transaction: (await itemsOf(db, bill)).first, paidAmount: d == a ? -66 : null);
        await markAsPaid(transaction: await db.getTransactionFromPk("out"));
      });
    }
    await syncAll([a, b]);
    await on(a, (db) async {
      List<Transaction> rows = await db.select(db.transactions).get();
      expect([for (Transaction t in rows) if (!t.paid) t.transactionPk].toSet(), {
        for (String pk in ["out", "in", "fee", "cashback"]) updatePredictableKey(pk),
        for (Transaction t in await itemsOf(db, updatePredictableKey(bill))) t.transactionPk,
      });
      expect(await billOf(db, updatePredictableKey(bill)), [("Plan", -45, "phone"), ("TV", -20, "tv")]);
      expect(mainKeyOf(await db.getTransactionFromPk(updatePredictableKey("fee"))), updatePredictableKey("out"));
      expect(mainKeyOf(await db.getTransactionFromPk(updatePredictableKey("cashback"))),
          wholeCompositeKey(updatePredictableKey(bill)));
      expect(await repairLinks(db), isFalse);
      expect(await repairComposites(db), isFalse);
    });
  });

  twoDevices('money back for a transfer keeps its link on both devices', (a, b) async {
    await on(a, (db) async {
      await addTransfer(db);
      await addRow(db, "points", 3, category: "fees", to: "out", type: TransactionLinkType.cashback);
    });
    await syncAll([a, b], rounds: 1);
    await on(b, (db) async => markAsPaid(transaction: await db.getTransactionFromPk("out")));
    await syncAll([a, b]);
    for (Device d in [a, b]) {
      Transaction points = await d.db.getTransactionFromPk("points");
      expect((mainKeyOf(points), points.linkType, points.paid), ("out", TransactionLinkType.cashback, true));
      expect(mainKeyOf(await d.db.getTransactionFromPk(updatePredictableKey("points"))), updatePredictableKey("out"));
    }
  });

  for (bool withRest in [true, false]) {
    twoDevices('a kept total adds up after an edit on one device and a payment on the other, '
        '${withRest ? "with" : "without"} a rest', (a, b) async {
      late String bill;
      await on(a, (db) async => bill = await addBill(db, total: -1850, items: [
            billItem("Rent", -1700, "phone"),
            billItem(withRest ? "" : "Water", -150, "phone"),
          ]));
      await syncAll([a, b], rounds: 1);
      await on(b, (db) async =>
          markAsPaid(transaction: (await itemsOf(db, bill)).first, paidAmount: withRest ? -1862.4 : -1840));
      now = now.add(const Duration(hours: 1));
      await on(a, (db) async {
        CompositeDraft draft = (await loadCompositeDraft(db, bill))!..name = "Flat";
        draft.items.first.amount = -1650;
        applyKeepTotal(draft, 0);
        if (!withRest) draft.total = draft.itemsSum;
        await saveComposite(db, draft, modifiedAt: now);
      });
      await syncAll([a, b], rounds: 3);
      for (Device d in [a, b]) {
        CompositeDraft draft = (await loadCompositeDraft(d.db, bill))!;
        expect(draft.notItemized, 0, reason: d.name);
        expect(draft.items, hasLength(2));
      }
    });
  }

  twoDevices('a bill split on one device keeps a refund that the other one linked to the purchase', (a, b) async {
    await on(a, (db) => addRow(db, "mart", -165, repeats: false));
    await syncAll([a, b], rounds: 1);
    await on(b, (db) => addRow(db, "back", 30, to: "mart", type: TransactionLinkType.refund, repeats: false));
    await syncAll([b, a], rounds: 1);
    await on(a, (db) async {
      CompositeDraft draft = draftFromTransaction(await db.getTransactionFromPk("mart"))
        ..items = [billItem("Food", -120, "phone"), billItem("Game", -45, "games")];
      String pk = (await saveComposite(db, draft))!;
      expect(mainKeyOf(await db.getTransactionFromPk("back")), wholeCompositeKey(pk));
    });
    await syncAll([a, b]);
    await on(b, (db) async {
      Transaction back = await db.getTransactionFromPk("back");
      expect((await mainTransaction(db, mainKeyOf(back)))!.amount, -165);
    });
  });

  twoDevices('a bill deleted on one device leaves the fee of the other one as an expense', (a, b) async {
    late String bill;
    await on(a, (db) async => bill = await addBill(db, repeats: false));
    await syncAll([a, b], rounds: 1);
    await on(b, (db) => addRow(db, "fee", -1, category: "fees", to: wholeCompositeKey(bill), repeats: false));
    await on(a, (db) => deleteComposite(db, bill));
    await syncAll([a, b], rounds: 3);
    await on(b, (db) async {
      List<Transaction> rows = await db.select(db.transactions).get();
      expect([for (Transaction t in rows) (t.transactionPk, mainKeyOf(t), t.linkType)], [("fee", null, null)]);
    });
  });

  group('a link to a whole bill', () {
    late String bill;
    Future<void> linkedOnBoth(Device a, Device b) async {
      await on(a, (db) async {
        bill = await addBill(db, repeats: false);
        await addRow(db, "back", 5, to: wholeCompositeKey(bill), type: TransactionLinkType.refund, repeats: false);
      });
      await syncAll([a, b], rounds: 1);
      now = now.add(const Duration(hours: 1));
    }

    twoDevices('survives a change that a version without the column made', (a, b) async {
      await linkedOnBoth(a, b);
      // The row as such a version writes it, before the device upgrades.
      await b.db.customStatement(
          "UPDATE transactions SET note = 'edited', linked_composite_fk = NULL, link_type = NULL, "
          "date_time_modified = ? WHERE transaction_pk = 'back'",
          [now.millisecondsSinceEpoch ~/ 1000]);
      await syncAll([b, a]);
      for (Device d in [a, b]) {
        Transaction back = await d.db.getTransactionFromPk("back");
        expect((back.note, mainKeyOf(back), back.linkType),
            ("edited", wholeCompositeKey(bill), TransactionLinkType.refund), reason: d.name);
      }
    });

    twoDevices('that one device takes off stays off', (a, b) async {
      await linkedOnBoth(a, b);
      await on(b, (db) async => unlinkTransaction(db, await db.getTransactionFromPk("back")));
      await syncAll([b, a]);
      for (Device d in [a, b]) {
        Transaction back = await d.db.getTransactionFromPk("back");
        expect((mainKeyOf(back), back.linkType), (null, null), reason: d.name);
      }
    });

    twoDevices('that one device moves to an item stays there', (a, b) async {
      await linkedOnBoth(a, b);
      late String item;
      await on(b, (db) async {
        Transaction plan = (await itemsOf(db, bill)).first;
        item = plan.transactionPk;
        await linkTransaction(db, await db.getTransactionFromPk("back"), plan, TransactionLinkType.cashback);
      });
      await syncAll([b, a]);
      for (Device d in [a, b]) {
        Transaction back = await d.db.getTransactionFromPk("back");
        expect((mainKeyOf(back), back.linkType), (item, TransactionLinkType.cashback), reason: d.name);
      }
    });
  });
}

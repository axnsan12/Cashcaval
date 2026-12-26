import 'package:budget/database/tables.dart';
import 'package:budget/database/transferLinks.dart';
import 'package:budget/pages/activityPage.dart' show getTransactionFromRecentlyDeleted;
import 'package:budget/struct/compositeTransactions.dart' show restoreDeletedTransaction;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/struct/transferPairs.dart';
import 'package:budget/widgets/selectedTransactionsAppBar.dart'
    show duplicateMultipleTransactions, duplicateTransaction;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// The link between the two sides of a transfer: who counts as the other side, when a row loses its link, and the
// functions that link old transfers and repair the links. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // Deleting a transaction keeps a copy in the app's shared preferences.
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    for ((String, String) wallet in [("card", "ron"), ("cash", "ron"), ("trip", "eur")]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(wallet.$1), name: wallet.$1, order: 5, currency: Value(wallet.$2)));
    }
    for (String category in ["0", "food"]) {
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value(category), name: category, order: 0));
    }
  });
  tearDown(() => db.close());

  final DateTime nine = DateTime(2026, 12, 10, 9, 0, 30);
  final DateTime changed = DateTime(2026, 12, 10, 12);

  Future<void> add(
    String pk,
    double amount,
    String wallet, {
    DateTime? date,
    String? names,
    String category = "0",
    TransactionSpecialType? type,
    bool paid = true,
    bool skipPaid = false,
    String? composite,
    String note = "",
  }) =>
      db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value(pk),
            name: pk,
            amount: amount,
            note: note,
            categoryFk: category,
            walletFk: Value(wallet),
            income: Value(amount > 0),
            paid: Value(paid),
            skipPaid: Value(skipPaid),
            type: Value(type),
            compositeFk: Value(composite),
            pairedTransactionFk: Value(names),
            dateCreated: Value(date ?? nine.add(Duration(seconds: amount > 0 ? 1 : 0))),
            dateTimeModified: Value(changed),
          ));

  Future<Transaction> read(String pk) => db.getTransactionFromPk(pk);

  Future<String?> otherSide(String pk) async =>
      (await db.getCloselyRelatedBalanceCorrectionTransaction(await read(pk)))?.transactionPk;

  // The stored links, by the key of the row that holds one.
  Future<Map<String, String>> links() async => {
        for (Transaction t in await db.select(db.transactions).get())
          if (t.pairedTransactionFk != null) t.transactionPk: t.pairedTransactionFk!,
      };

  // A transfer of 1,000.00 from the card to cash.
  Future<void> addTransfer() async {
    await add("in", 1000, "cash");
    await add("out", -1000, "card", names: "in");
  }

  group("the other side of a transfer", () {
    test("is the row that a side names, or that names it", () async {
      await addTransfer();
      expect(await otherSide("out"), "in");
      expect(await otherSide("in"), "out");
    });

    for (String side in ["out", "in"]) {
      test("is missing for a copy of \"$side\" with its own date", () async {
        await addTransfer();
        Transaction copy = (await duplicateTransaction(null, side, showDuplicatedMessage: false))!;
        expect(copy.pairedTransactionFk, isNull);
        expect(await otherSide(copy.transactionPk), isNull);
        expect(await otherSide("out"), "in");
      });
    }

    test("is the other copy when both sides are copied", () async {
      await addTransfer();
      List<String> copies = await duplicateMultipleTransactions(null, ["in", "out"]);
      expect(await otherSide(copies.first), copies.last);
      expect(await otherSide(copies.last), copies.first);
    });

    test("is missing for a correction moved to the minute of a transfer", () async {
      await addTransfer();
      await add("lone", 12.5, "trip", date: DateTime(2026, 12, 11, 15, 4, 31));
      await db.createOrUpdateTransaction(
          (await read("lone")).copyWith(dateCreated: DateTime(2026, 12, 10, 9)));
      expect((await read("lone")).dateCreated, DateTime(2026, 12, 10, 9, 0, 31));
      expect(await otherSide("lone"), isNull);
      expect(await otherSide("out"), "in");
    });

    test("is missing for two corrections of one account in the same minute", () async {
      await add("less", -40, "card");
      await add("more", 7, "card");
      expect([await otherSide("less"), await otherSide("more")], [null, null]);
      List<Transaction> day = [await read("more"), await read("less")];
      expect(groupTransferPairs<Transaction>(day, (t) => t).map((e) => e.role).toSet(),
          {TransferRole.single});
    });

    test("is missing for every row of a link that three rows share", () async {
      await addTransfer();
      await add("wrong", -40, "trip", names: "in");
      expect([for (String pk in ["out", "in", "wrong"]) await otherSide(pk)], [null, null, null]);
    });

    test("is missing for every row of a chain", () async {
      await add("c", 3, "trip");
      await add("b", 2, "cash", names: "c");
      await add("a", -1, "card", names: "b");
      expect([for (String pk in ["a", "b", "c"]) await otherSide(pk)], [null, null, null]);
    });
  });

  group("a side loses its link", () {
    for ((String, String) sides in [("out", "in"), ("in", "out")]) {
      test("when \"${sides.$1}\" gets another category", () async {
        await addTransfer();
        await db.createOrUpdateTransaction((await read(sides.$1)).copyWith(categoryFk: "food"));
        expect(await links(), isEmpty);
        // A change of the other side on another device still wins over this.
        expect((await read(sides.$2)).dateTimeModified, changed);
      });

      test("when a bulk edit gives \"${sides.$1}\" another category", () async {
        await addTransfer();
        await db.moveTransactionsToCategory([await read(sides.$1)], "food", null, true);
        expect(await links(), isEmpty);
      });

      test("when \"${sides.$1}\" is deleted, and gets it back when that one is restored", () async {
        await addTransfer();
        await db.deleteTransaction(sides.$1);
        expect(await links(), isEmpty);
        expect((await read(sides.$2)).dateTimeModified, changed);
        await restoreDeletedTransaction(db, getTransactionFromRecentlyDeleted(sides.$1)!);
        expect(await otherSide(sides.$1), sides.$2);
        expect(await otherSide(sides.$2), sides.$1);
      });
    }

    test("and does not get it back when the other side has a new partner by then", () async {
      await addTransfer();
      await db.deleteTransaction("out");
      await add("new", -1000, "trip", names: "in");
      await restoreDeletedTransaction(db, getTransactionFromRecentlyDeleted("out")!);
      expect(await links(), {"new": "in"});
    });

    for (List<String> order in [
      ["in", "out"],
      ["out", "in"],
    ]) {
      test("but finds its partner when both are deleted and restored, ${order.first} first", () async {
        await addTransfer();
        await db.deleteTransaction("in");
        await db.deleteTransaction("out");
        for (String pk in order) {
          await restoreDeletedTransaction(db, getTransactionFromRecentlyDeleted(pk)!);
        }
        expect(await links(), hasLength(1));
        expect(await otherSide("out"), "in");
      });
    }

    test("and keeps it when an unrelated transaction changes or goes", () async {
      await addTransfer();
      await add("lunch", -20, "card", category: "food");
      await db.createOrUpdateTransaction((await read("lunch")).copyWith(amount: -25));
      await db.deleteTransaction("lunch");
      expect(await links(), {"out": "in"});
    });
  });

  group("linking by time", () {
    test("makes one link from the outgoing side and leaves the modification time", () async {
      await add("out", -1000, "card");
      await add("in", 1000, "cash");
      expect(await linkTransfersByTime(db), 1);
      expect(await links(), {"out": "in"});
      expect((await read("out")).dateTimeModified, changed);
      expect(await linkTransfersByTime(db), 0);
    });

    // What a transfer writes on both sides.
    const String transfer = "Transferred Balance\nCard → Trip";

    test("takes two currencies with the same note", () async {
      await add("out", -500, "card", note: transfer);
      await add("in", 100.40, "trip", note: transfer);
      expect(await linkTransfersByTime(db), 1);
      expect(await links(), {"out": "in"});
    });

    for ((String, String, String) notes in [
      ("notes of their own", "Updated Total Balance\nCard: -500", "Updated Total Balance\nTrip: 500"),
      ("one note", transfer, ""),
      ("no notes", "", ""),
    ]) {
      // Also with opposite numbers, which mean nothing between two currencies.
      for (double amount in [100.40, 500]) {
        test("leaves two currencies with ${notes.$1} alone, at $amount", () async {
          await add("out", -500, "card", note: notes.$2);
          await add("in", amount, "trip", note: notes.$3);
          expect(await linkTransfersByTime(db), 0);
        });
      }
    }

    test("takes amounts that differ in one currency with the same note", () async {
      await add("out", -100.51, "card", note: transfer);
      await add("in", 100, "cash", note: transfer);
      expect(await linkTransfersByTime(db), 1);
      expect(await links(), {"out": "in"});
    });

    test("leaves amounts that differ in one currency alone with notes of their own", () async {
      await add("out", -100.51, "card", note: "Updated Total Balance\nCard: 20");
      await add("in", 100, "cash", note: "Updated Total Balance\nCash: 300");
      expect(await linkTransfersByTime(db), 0);
    });

    test("tells the transfers of one minute with the same note apart by their amounts", () async {
      await add("a-out", -10, "card", note: transfer);
      await add("a-in", 10, "cash", note: transfer);
      await add("b-out", -20.51, "card", note: transfer);
      await add("b-in", 20, "cash", note: transfer);
      expect(await linkTransfersByTime(db), 2);
      expect(await links(), {"a-out": "a-in", "b-out": "b-in"});
      expect(await linkTransfersByTime(db), 0);
    });

    test("leaves a row alone that the amount and the note join with different rows", () async {
      await add("out", -100, "card", note: transfer);
      await add("by-amount", 100, "cash");
      await add("by-note", 99, "cash", note: transfer);
      expect(await linkTransfersByTime(db), 0);
    });

    test("comes to the same links in any order of the table", () async {
      List<(String, double, String, String)> rows = [
        ("a-out", -10, "card", transfer),
        ("a-in", 10, "cash", transfer),
        ("b-out", -20, "card", transfer),
        ("b-in", 21, "cash", transfer),
        ("lone", 7, "trip", ""),
      ];
      List<Map<String, String>> results = [];
      for (List<(String, double, String, String)> order in [rows, rows.reversed.toList()]) {
        await db.delete(db.transactions).go();
        for ((String, double, String, String) row in order) {
          await add(row.$1, row.$2, row.$3, note: row.$4);
        }
        await linkTransfersByTime(db);
        results.add(await links());
      }
      expect(results.first, {"a-out": "a-in", "b-out": "b-in"});
      expect(results.last, results.first);
    });

    test("tells the transfers of one minute apart by their amounts", () async {
      await add("a-out", -10, "card");
      await add("a-in", 10, "cash");
      await add("b-out", -20, "card");
      await add("b-in", 20, "cash");
      expect(await linkTransfersByTime(db), 2);
      expect(await links(), {"a-out": "a-in", "b-out": "b-in"});
    });

    for ((String, Future<void> Function()) other in [
      ("another amount in the same currency", () => add("in", 990, "cash")),
      ("the same account", () => add("in", 1000, "card")),
      ("the same direction", () => add("in", -1000, "cash")),
      ("another type", () => add("in", 1000, "cash", type: TransactionSpecialType.repetitive)),
      ("another payment state", () => add("in", 1000, "cash", paid: false)),
      ("two seconds between them", () => add("in", 1000, "cash", date: nine.add(const Duration(seconds: 2)))),
      ("another category", () => add("in", 1000, "cash", category: "food")),
      ("a clean slate's correction", () => add(correctionKey("slate"), 1000, "cash")),
      ("an item of a receipt", () => add("in", 1000, "cash", composite: "receipt")),
    ]) {
      test("leaves two rows alone with ${other.$1}", () async {
        await add("out", -1000, "card");
        await other.$2();
        expect(await linkTransfersByTime(db), 0);
        expect(await links(), isEmpty);
      });
    }

    test("needs opposite amounts when the currency of an account is unknown", () async {
      await db.update(db.wallets).write(const WalletsCompanion(currency: Value(null)));
      await add("out", -500, "card");
      await add("in", 100.40, "trip");
      expect(await linkTransfersByTime(db), 0);
    });

    test("leaves a due and a skipped side alone", () async {
      await add("out", -1000, "card", paid: false);
      await add("in", 1000, "cash", paid: false, skipPaid: true);
      expect(await linkTransfersByTime(db), 0);
    });

    test("leaves rows with several candidates alone", () async {
      await add("out", -1000, "card");
      await add("in", 1000, "cash");
      await add("in-too", 1000, "cash");
      expect(await linkTransfersByTime(db), 0);
    });

    test("takes no row that is in a pair already", () async {
      await addTransfer();
      await add("in-too", 1000, "card");
      await add("out-too", -1000, "cash");
      expect(await linkTransfersByTime(db), 1);
      expect(await links(), {"out": "in", "out-too": "in-too"});
    });

    test("stays within the given rows", () async {
      await add("out", -1000, "card");
      await add("in", 1000, "cash");
      expect(await linkTransfersByTime(db, among: {"out"}), 0);
      expect(await linkTransfersByTime(db, among: {"out", "in"}), 1);
    });
  });

  group("the repair", () {
    test("changes nothing when every row has one partner", () async {
      await addTransfer();
      expect(await repairTransferLinks(db), isFalse);
      expect(await links(), {"out": "in"});
    });

    test("keeps the older of two rows that name the same one", () async {
      await add("in", 1000, "trip");
      await add("b", -200, "cash", names: "in", date: nine.subtract(const Duration(days: 1)));
      await add("a", -100, "card", names: "in");
      expect(await repairTransferLinks(db), isTrue);
      expect(await links(), {"b": "in"});
      expect((await read("a")).dateTimeModified, changed);
      expect(await repairTransferLinks(db), isFalse);
    });

    test("goes by the key when both have the same date", () async {
      await add("in", 1000, "trip");
      await add("b", -200, "cash", names: "in");
      await add("a", -100, "card", names: "in");
      expect(await repairTransferLinks(db), isTrue);
      expect(await links(), {"a": "in"});
    });

    test("prefers the row whose amount fits", () async {
      await addTransfer();
      await add("a", -40, "card", names: "in", date: nine.subtract(const Duration(days: 1)));
      expect(await repairTransferLinks(db), isTrue);
      expect(await links(), {"out": "in"});
    });

    test("prefers the item of a receipt", () async {
      await add("leg", 60, "cash");
      await add("item", -60, "card", names: "leg", composite: "receipt");
      await add("a", -60, "card", names: "leg", date: nine.subtract(const Duration(days: 1)));
      expect(await repairTransferLinks(db), isTrue);
      expect(await links(), {"item": "leg"});
    });

    test("leaves one pair of a chain", () async {
      await add("c", 30, "trip");
      await add("b", 20, "cash", names: "c");
      await add("a", -20, "card", names: "b");
      expect(await repairTransferLinks(db), isTrue);
      expect(await links(), {"a": "b"});
      expect(await repairTransferLinks(db), isFalse);
    });

    test("leaves one link of two rows that name each other", () async {
      await add("a", -10, "card", names: "b");
      await add("b", 10, "cash", names: "a");
      expect(await repairTransferLinks(db), isTrue);
      expect(await links(), {"a": "b"});
    });

    test("clears links to rows that can't be the other side", () async {
      await add("lunch", -20, "card", category: "food");
      await add("to-lunch", 20, "cash", names: "lunch");
      await add("to-nothing", 20, "cash", names: "gone");
      await add("to-itself", 20, "cash", names: "to-itself");
      await add("in", 20, "cash");
      await add("dinner", -20, "card", category: "food", names: "in");
      expect(await repairTransferLinks(db), isTrue);
      expect(await links(), isEmpty);
    });

    test("leaves an item of a receipt the key of its missing side", () async {
      await add("item", -60, "card", names: "gone", composite: "receipt");
      expect(await repairTransferLinks(db), isFalse);
      expect(await links(), {"item": "gone"});
    });
  });

  test("matching counts exactly the linked corrections as sides of a transfer", () async {
    await addTransfer();
    await add("lone", 12.5, "trip");
    await add("to-nothing", 20, "cash", names: "gone");
    expect(await transferSideKeys(db), {"out", "in"});
  });
}

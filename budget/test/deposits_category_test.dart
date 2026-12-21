import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/depositWords.dart';
import 'package:budget/struct/depositsCategory.dart';
import 'package:budget/struct/receiptScan.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/receiptScanFlow.dart' show depositsCategoryIn;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/sync_harness.dart';
import 'helpers/widget_harness.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    folder = Directory.systemTemp.createTempSync('cashcaval-deposits');
  });
  tearDown(() {
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      print("Could not remove ${folder.path}: $e");
    }
  });

  Future<FinanceDatabase> seeded() async {
    FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    await db.into(db.wallets).insert(WalletsCompanion.insert(
        walletPk: Value("card"), name: "Card", order: 0, currency: Value("usd")));
    int order = 0;
    for (String c in ["0", "groceries"]) {
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value(c), name: c, order: order++));
    }
    return db;
  }

  Future<List<TransactionCategory>> depositRows(FinanceDatabase db) =>
      (db.select(db.categories)..where((c) => c.categoryPk.like("cashcaval-deposits%"))).get();

  test('creating twice leaves one category with Bottles, Cups and Rentals', () async {
    FinanceDatabase db = await seeded();
    TransactionCategory first = await createDepositsCategory(db);
    await createDepositsCategory(db);
    List<TransactionCategory> rows = await depositRows(db);
    expect(rows.map((c) => c.categoryPk).toSet(),
        {depositsCategoryPk, depositsBottlesPk, depositsCupsPk, depositsRentalsPk});
    expect(first.income, isFalse);
    expect(first.order, 2);
    expect(rows.where((c) => c.mainCategoryPk == depositsCategoryPk), hasLength(3));
    // The oldest modification time lets any later edit win.
    expect(rows.every((c) => c.dateTimeModified == DateTime(0)), isTrue);
    expect(depositsCategoryIn(await db.select(db.categories).get())?.categoryPk,
        depositsCategoryPk);
    await db.close();
  });

  test('two devices that each create it end up with one, and a rename wins', () async {
    DateTime now = DateTime(2026, 12, 14, 10);
    FakeRemote remote = FakeRemote(() => now);
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    await createDepositsCategory(a.db);
    await createDepositsCategory(b.db);
    TransactionCategory created = (await a.db.getCategoryInstanceOrNull(depositsCategoryPk))!;
    await a.db.createOrUpdateCategory(created.copyWith(name: "Bottle money"),
        customDateTimeModified: DateTime(2026, 12, 14, 9));
    await a.sync(remote, clock: () => now);
    await b.sync(remote, clock: () => now);
    for (Device d in [a, b]) {
      List<TransactionCategory> rows = await depositRows(d.db);
      expect(rows, hasLength(4), reason: d.name);
      expect(rows.firstWhere((c) => c.categoryPk == depositsCategoryPk).name, "Bottle money",
          reason: d.name);
    }
    await a.db.close();
    await b.db.close();
  });

  test('deposit lines take the subcategory of the merchant\'s newest deposit item', () async {
    FinanceDatabase db = await seeded();
    await createDepositsCategory(db);
    Future<void> receipt(String merchant, DateTime date, String sub) => saveComposite(
        db,
        CompositeDraft(name: merchant, walletPk: "card", date: date, items: [
          CompositeItemDraft(
              name: "Water", amount: -15, kind: CompositeItemKind.expense, categoryPk: "groceries"),
          CompositeItemDraft(
              name: "Deposit",
              amount: -3,
              kind: CompositeItemKind.expense,
              categoryPk: depositsCategoryPk,
              subCategoryPk: sub),
        ]));
    await receipt("Market", DateTime(2026, 2, 26), depositsCupsPk);
    await receipt("Market", DateTime(2026, 3, 2), depositsBottlesPk);
    await receipt("Arena", DateTime(2026, 3, 14), depositsCupsPk);
    expect(await lastDepositSubcategoryOf(db, " market "), depositsBottlesPk);
    expect(await lastDepositSubcategoryOf(db, "Arena"), depositsCupsPk);
    expect(await lastDepositSubcategoryOf(db, "Bakery"), isNull);
    await db.close();
  });

  test('deposit words from each country match at a word start, short ones only as whole words',
      () {
    for (String text in [
      "Deposit",
      "Bottle deposit refund",
      "BTL DEP .10",
      "CRV",
      "Garantie SGR",
      "SGR",
      "Voucher RetuRO",
      "Pfand 0,25",
      "Flaschenpfand",
      "PFANDBON",
      "Leergut",
      "Statiegeld",
      "Pant 2,00",
      "Pantbon",
      "Pullopantti",
      "Užstatas",
      "Depozīts",
      "Kaucja",
      "Zálohovaný obal",
      "Betétdíj",
      "Povratna naknada",
      "Consigne",
      "Depósito",
      "Vuoto a rendere",
    ]) {
      expect(mentionsDeposit(text), isTrue, reason: text);
    }
    for (String text in [
      "Redeposited",
      "Water",
      "Pantofi",
      "Pantene",
      "Pants",
      "Pantry",
      "Záloha elektřina",
      "Garanție extinsă",
      "Sgrafitto",
    ]) {
      expect(mentionsDeposit(text), isFalse, reason: text);
    }
  });

  test('the scan reads a product line with a deposit word as a deposit or a voucher', () {
    ReceiptScanResult r = parseReceipt({
      "is_receipt": true,
      "total": 1.75,
      "lines": [
        {"text": "Water 1.5L", "kind": "item", "amount": 2.00},
        {"text": "Pfand", "kind": "item", "amount": 0.25},
        {"text": "Pfandbon", "kind": "item", "amount": -0.50},
      ],
    });
    expect(r.lines.map((l) => l.kind).toList(),
        [ReceiptLineKind.item, ReceiptLineKind.deposit, ReceiptLineKind.depositRefund]);
  });

  group('created once', () {
    test('on a new install, after the default categories', () async {
      FinanceDatabase db = await seeded();
      await createDepositsCategoryOnce(db);
      expect((await depositRows(db)).map((c) => c.categoryPk).toSet(),
          {depositsCategoryPk, depositsBottlesPk, depositsCupsPk, depositsRentalsPk});
      expect(appStateSettings[depositsCategoryCreatedSetting], isTrue);
      await db.close();
    });

    test('not again after the user deletes it', () async {
      FinanceDatabase db = await seeded();
      await createDepositsCategoryOnce(db);
      await db.delete(db.categories).go();
      await createDepositsCategoryOnce(db);
      expect(await depositRows(db), isEmpty);
      await db.close();
    });

    test('not when the user has a category named Deposits', () async {
      FinanceDatabase db = await seeded();
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value("mine"), name: " deposits ", order: 2));
      await createDepositsCategoryOnce(db);
      expect(await depositRows(db), isEmpty);
      expect(depositsCategoryIn(await db.select(db.categories).get())?.categoryPk, "mine");
      expect(appStateSettings[depositsCategoryCreatedSetting], isTrue);
      await db.close();
    });
  });

  test('worked example 3: deposits paid, a voucher on a receipt and a cup refund', () async {
    FinanceDatabase db = await seeded();
    await createDepositsCategory(db);
    List<TransactionWallet> wallets = await db.select(db.wallets).get();
    AllWallets allWallets =
        AllWallets(list: wallets, indexedByPk: {for (var w in wallets) w.walletPk: w});
    CompositeItemDraft item(String name, double amount, String category, [String? sub]) =>
        CompositeItemDraft(
            name: name,
            amount: amount,
            kind: amount > 0 ? CompositeItemKind.income : CompositeItemKind.expense,
            categoryPk: category,
            subCategoryPk: sub);
    Future<void> receipt(String name, DateTime date, List<CompositeItemDraft> items) =>
        saveComposite(db, CompositeDraft(name: name, walletPk: "card", date: date, items: items));
    await receipt("A", DateTime(2026, 2, 26, 12), [
      item("Water 6×", -15, "groceries"),
      item("Deposit", -3, depositsCategoryPk, depositsBottlesPk),
    ]);
    await receipt("B", DateTime(2026, 3, 2, 12), [
      item("Juice 4×", -8, "groceries"),
      item("Deposit", -2, depositsCategoryPk, depositsBottlesPk),
    ]);
    await receipt("C", DateTime(2026, 3, 10, 12), [
      item("Groceries", -45.6, "groceries"),
      item("Deposit refund", 3, depositsCategoryPk, depositsBottlesPk),
    ]);
    for ((String, double, int) row in [("Cup deposit", -10, 18), ("Cup back", 5, 23)]) {
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
            name: row.$1,
            amount: row.$2,
            note: "",
            categoryFk: depositsCategoryPk,
            subCategoryFk: Value(depositsCupsPk),
            walletFk: Value("card"),
            dateCreated: Value(DateTime(2026, 3, 14, row.$3)),
            income: Value(row.$2 > 0),
            paid: Value(true),
          ));
    }
    Future<double> summary(String category, DateTime start, DateTime end,
        {required bool income}) async {
      List<CategoryWithTotal> totals = await db
          .watchTotalSpentInEachCategoryInTimeRangeFromCategories(
            allWallets: allWallets,
            start: start,
            end: end,
            categoryFks: null,
            categoryFksExclude: null,
            budgetTransactionFilters: null,
            memberTransactionFilters: null,
            isIncome: income,
          )
          .first;
      return totals
          .where((t) => t.category.categoryPk == category)
          .fold<double>(0, (sum, t) => sum + t.total);
    }

    DateTime feb = DateTime(2026, 2, 1), endFeb = DateTime(2026, 2, 28);
    DateTime mar = DateTime(2026, 3, 1), endMar = DateTime(2026, 3, 31);
    for (bool on in [true, false]) {
      appStateSettings["linkedCountWithOriginal"] = on;
      expect(await summary("groceries", feb, endFeb, income: false), closeTo(-15, 1e-9));
      expect(await summary(depositsCategoryPk, feb, endFeb, income: false), closeTo(-3, 1e-9));
      expect(await summary("groceries", mar, endMar, income: false), closeTo(-53.6, 1e-9));
      // 2.00 + 10.00 paid, less the 3.00 voucher and the 5.00 card refund.
      expect(await summary(depositsCategoryPk, mar, endMar, income: false), closeTo(-4, 1e-9));
      expect(await summary(depositsCategoryPk, mar, endMar, income: true), closeTo(0, 1e-9));
      // Still out: 2.00 in bottles and the lost cup's 5.00.
      expect(await summary(depositsCategoryPk, feb, endMar, income: false), closeTo(-7, 1e-9));
    }
    expect((await db.watchTotalOfWalletNoConversion("card").first)!, closeTo(-75.6, 1e-9));
    await db.close();
  });
}

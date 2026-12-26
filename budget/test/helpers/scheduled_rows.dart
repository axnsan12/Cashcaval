import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';

import 'external_pages_harness.dart';

// Rows for the tests of scheduled transactions with items and links, in the accounts "card" and "cash". Data is
// invented.

final DateTime dueDay = DateTime(2027, 1, 28, 9);

// Opens the app on an empty page, with the categories that the rows below use.
Future<FinanceDatabase> openScheduled(WidgetTester tester, {Widget? home, AllWallets? wallets}) async {
  phoneScreen(tester);
  FinanceDatabase db = await openTestDatabase(tester);
  await dbRun(tester, () async {
    int order = 1;
    for (String c in ["0", "phone", "tv", "fees", "games"]) {
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: Value(c), name: c, order: order++));
    }
  });
  await pumpExternalApp(tester, home ?? const Scaffold(), allWallets: wallets);
  return db;
}

CompositeSchedule monthly(DateTime date, {DateTime? end, bool created = false}) => CompositeSchedule(
      type: TransactionSpecialType.repetitive,
      reoccurrence: BudgetReoccurence.monthly,
      periodLength: 1,
      repeatDay: date.day,
      endDate: end,
      createdAnotherFutureTransaction: created,
    );

// Adds a transaction. It is due and repeats each month unless `repeats` is off. `to` is the key of its main
// transaction, a row or a whole composite.
Future<Transaction> addRow(
  FinanceDatabase db,
  String pk,
  double amount, {
  String category = "games",
  String wallet = "card",
  DateTime? date,
  bool repeats = true,
  DateTime? end,
  String? paired,
  String? to,
  TransactionLinkType type = TransactionLinkType.fee,
}) async {
  DateTime day = date ?? dueDay;
  Transaction row = Transaction(
    transactionPk: pk,
    pairedTransactionFk: paired,
    name: pk,
    amount: amount,
    note: "",
    categoryFk: category,
    walletFk: wallet,
    dateCreated: day,
    income: amount > 0,
    paid: !repeats,
    skipPaid: false,
  );
  if (repeats) row = monthly(day, end: end).on(row);
  await db.into(db.transactions).insert(
      withLink(row, await mainTransaction(db, to), to == null ? null : type));
  return db.getTransactionFromPk(pk);
}

// Adds a transfer of 1,000 from "card" to "cash", with the sides "out" and "in".
Future<void> addTransfer(FinanceDatabase db, {bool repeats = true, DateTime? date, DateTime? end}) async {
  DateTime day = date ?? dueDay;
  await addRow(db, "in", 1000,
      category: "0", wallet: "cash", date: day.add(const Duration(seconds: 1)), repeats: repeats, end: end);
  await addRow(db, "out", -1000, category: "0", date: day, repeats: repeats, end: end, paired: "in");
}

CompositeItemDraft billItem(String name, double amount, String category) => CompositeItemDraft(
    name: name,
    amount: amount,
    kind: amount > 0 ? CompositeItemKind.income : CompositeItemKind.expense,
    categoryPk: category);

// Adds a phone bill of 65: a plan of 45 and TV for 20. Returns its key.
Future<String> addBill(FinanceDatabase db,
        {List<CompositeItemDraft>? items, double? total, bool repeats = true, DateTime? date, DateTime? end}) async =>
    (await saveComposite(
        db,
        CompositeDraft(
          name: "Phone bill",
          walletPk: "card",
          date: date ?? dueDay,
          paid: !repeats,
          total: total,
          schedule: repeats ? monthly(date ?? dueDay, end: end) : const CompositeSchedule(),
          items: items ?? [billItem("Plan", -45, "phone"), billItem("TV", -20, "tv")],
        )))!;

// What a composite's items are: their names, amounts and categories, in order.
Future<List<(String, double, String)>> billOf(FinanceDatabase db, String pk) async =>
    [for (Transaction t in await itemsOf(db, pk)) (t.name, t.amount, t.categoryFk)];

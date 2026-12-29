import 'dart:convert';
import 'dart:typed_data';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/widgets/exportCSV.dart';
import 'package:csv/csv.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

// Export CSV: the file that the transactions make.

void main() {
  late FinanceDatabase db;

  setUp(() async {
    db = FinanceDatabase(NativeDatabase.memory());
    await db.into(db.wallets).insert(
        WalletsCompanion.insert(walletPk: Value("card"), name: "Card", order: 0, currency: Value("ron")));
    await db.into(db.categories).insert(CategoriesCompanion.insert(categoryPk: Value("food"), name: "Food", order: 0));
  });
  tearDown(() => db.close());

  Future<void> add(String pk, String name, double amount, {String note = ""}) => db.into(db.transactions).insert(
      TransactionsCompanion.insert(
          transactionPk: Value(pk),
          name: name,
          amount: amount,
          note: note,
          categoryFk: "food",
          walletFk: Value("card"),
          paid: Value(true),
          dateCreated: Value(DateTime(2026, 3, 3, 18, int.parse(pk)))));

  Future<String> export() async {
    BytesBuilder file = transactionsCsv(
      await db.getAllTransactionsWithCategoryWalletBudgetObjectiveSubCategory((t) => t.paid.equals(true)),
      composites: await loadAllComposites(db),
      categoryNames: {"food": "Food"},
      driveFileIds: {},
    );
    return utf8.decode(file.takeBytes());
  }

  test('every transaction gets a line under the names of the columns', () async {
    await add("1", "Bread, milk and \"eggs\"", -12.5, note: "Two lines:\nțuică și brânză");
    await add("2", "Tea", -3);
    await add("3", "", 4);
    String text = await export();
    expect(text, startsWith("account,amount,currency,title,note,date,income,type,category name,"));
    expect(text, isNot(endsWith("\r\n")));
    List<List<dynamic>> lines = Csv().decode(text);
    expect(lines, hasLength(4));
    expect(lines.map((l) => l.length).toSet(), hasLength(1));
    List<dynamic> header = lines.first;
    expect(header.toSet(), hasLength(header.length));
    Map<String, List<Object?>> column(String name) => {name: [for (var l in lines.skip(1)) l[header.indexOf(name)]]};
    Map<dynamic, dynamic> bread = {
      for (var l in lines.skip(1))
        if (l[header.indexOf("amount")].toString() == "-12.5")
          for (int i = 0; i < header.length; i++) header[i]: l[i],
    };
    expect(bread["title"], "Bread, milk and \"eggs\"");
    expect(bread["note"], "Two lines:\nțuică și brânză");
    expect(bread["account"], "Card");
    expect(bread["currency"], "RON");
    expect(bread["category name"], "Food");
    expect(bread["date"], "2026-03-03 18:01:00.000");
    expect(column("title")["title"], unorderedEquals(["Bread, milk and \"eggs\"", "Tea", ""]));
  });

  test('no transactions make an empty file', () async {
    expect(await export(), "");
  });
}

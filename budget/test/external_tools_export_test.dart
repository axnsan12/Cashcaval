import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/widgets/exportExternalTools.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

const ExternalToolsData sample = ExternalToolsData(
  accounts: [
    ExternalToolsAccount(name: "Cash", currency: "EUR"),
    ExternalToolsAccount(name: "Card"),
  ],
  categories: [
    ExternalToolsCategory(
      name: "Food",
      income: false,
      subcategories: ["Groceries", "Dining"],
    ),
    ExternalToolsCategory(name: "Salary", income: true),
  ],
  budgets: ["Holiday"],
  loans: ["Car"],
);

TransactionWallet wallet(String pk, String name, {bool archived = false}) {
  return TransactionWallet(
    walletPk: pk,
    name: name,
    dateCreated: DateTime(2026),
    order: int.parse(pk),
    currency: "eur",
    decimals: 2,
    archived: archived,
  );
}

Budget budget(
  String pk,
  String name, {
  required bool manual,
  bool archived = false,
}) {
  return Budget(
    budgetPk: pk,
    name: name,
    amount: 100,
    startDate: DateTime(2026, 1, 1),
    endDate: DateTime(2026, 1, 31),
    income: false,
    archived: archived,
    addedTransactionsOnly: manual,
    periodLength: 1,
    reoccurrence: BudgetReoccurence.monthly,
    dateCreated: DateTime(2026),
    pinned: true,
    order: int.parse(pk),
    walletFk: "0",
    isAbsoluteSpendingLimit: false,
  );
}

Objective loan(String pk, String name, {bool archived = false}) {
  return Objective(
    objectivePk: pk,
    type: ObjectiveType.loan,
    name: name,
    amount: 100,
    order: int.parse(pk),
    dateCreated: DateTime(2026),
    income: false,
    pinned: false,
    archived: archived,
    walletFk: "0",
  );
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('buildExternalToolsExport', () {
    DateTime exportedAt = DateTime.utc(2026, 12, 14, 10, 30);

    test('describes the file and holds only the lists switched on', () {
      Map<String, dynamic> document = buildExternalToolsExport(
        sample,
        ExternalToolsExportOptions(accounts: true, loans: true),
        appVersion: "5.4.3+416",
        exportedAt: exportedAt,
      );
      expect(document, {
        "format": "cashcaval-external-tools",
        "formatVersion": 1,
        "app": "Cashcaval",
        "appVersion": "5.4.3+416",
        "exportedAt": "2026-12-14T10:30:00.000Z",
        "accounts": [
          {"name": "Cash", "currency": "EUR"},
          {"name": "Card", "currency": null},
        ],
        "loans": [
          {"name": "Car"},
        ],
      });
    });

    test('lists categories with their type and subcategories', () {
      Map<String, dynamic> document = buildExternalToolsExport(
        sample,
        ExternalToolsExportOptions(categories: true, budgets: true),
        appVersion: "",
        exportedAt: exportedAt,
      );
      expect(document["categories"], [
        {
          "name": "Food",
          "type": "expense",
          "subcategories": ["Groceries", "Dining"],
        },
        {"name": "Salary", "type": "income", "subcategories": []},
      ]);
      expect(document["budgets"], [
        {"name": "Holiday"},
      ]);
      expect(document.containsKey("accounts"), isFalse);
      expect(document.containsKey("loans"), isFalse);
    });

    test('encodes as indented JSON that reads back the same', () {
      Map<String, dynamic> document = buildExternalToolsExport(
        sample,
        ExternalToolsExportOptions(
          accounts: true,
          categories: true,
          budgets: true,
          loans: true,
        ),
        appVersion: "5.4.3+416",
        exportedAt: exportedAt,
      );
      String json = encodeExternalToolsExport(document);
      expect(json, startsWith('{\n  "format": "cashcaval-external-tools",'));
      expect(jsonDecode(json), document);
    });
  });

  test('categoriesPreview puts subcategories in brackets', () {
    expect(
      categoriesPreview(sample.categories),
      "Food: [Groceries, Dining], Salary",
    );
    expect(categoriesPreview([]), "none");
  });

  test('ExternalToolsExportOptions.any is true once a list is on', () {
    ExternalToolsExportOptions options = ExternalToolsExportOptions();
    expect(options.any, isFalse);
    expect(options.copyWith(budgets: true).any, isTrue);
    expect(options.copyWith(budgets: true).accounts, isFalse);
  });

  test(
    'loadExternalToolsData skips archived items and automatic budgets',
    () async {
      FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.into(db.wallets).insert(wallet("1", "Cash"));
      await db.into(db.wallets).insert(wallet("2", "Old", archived: true));
      await db
          .into(db.categories)
          .insert(
            CategoriesCompanion.insert(
              categoryPk: Value("food"),
              name: "Food",
              order: 0,
            ),
          );
      await db
          .into(db.categories)
          .insert(
            CategoriesCompanion.insert(
              categoryPk: Value("groceries"),
              name: "Groceries",
              order: 1,
              mainCategoryPk: Value("food"),
            ),
          );
      await db
          .into(db.categories)
          .insert(
            CategoriesCompanion.insert(
              categoryPk: Value("snacks"),
              name: "Snacks",
              order: 2,
              mainCategoryPk: Value("food"),
              archived: Value(true),
            ),
          );
      await db
          .into(db.categories)
          .insert(
            CategoriesCompanion.insert(
              categoryPk: Value("salary"),
              name: "Salary",
              order: 3,
              income: Value(true),
            ),
          );
      await db
          .into(db.categories)
          .insert(
            CategoriesCompanion.insert(
              categoryPk: Value("gone"),
              name: "Gone",
              order: 4,
              archived: Value(true),
            ),
          );
      await db.into(db.budgets).insert(budget("1", "Holiday", manual: true));
      await db.into(db.budgets).insert(budget("2", "Monthly", manual: false));
      await db
          .into(db.budgets)
          .insert(budget("3", "Past trip", manual: true, archived: true));
      await db.into(db.objectives).insert(loan("1", "Car"));
      await db
          .into(db.objectives)
          .insert(loan("2", "Paid off", archived: true));

      ExternalToolsData data = await loadExternalToolsData(db);
      expect([for (ExternalToolsAccount a in data.accounts) a.name], ["Cash"]);
      expect(data.accounts.single.currency, "EUR");
      expect(
        [for (ExternalToolsCategory c in data.categories) c.name],
        ["Food", "Salary"],
      );
      expect(data.categories.first.subcategories, ["Groceries"]);
      expect(data.categories.first.income, isFalse);
      expect(data.categories.last.income, isTrue);
      expect(data.budgets, ["Holiday"]);
      expect(data.loans, ["Car"]);
    },
  );
}

import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/externalImporter.dart' show renameRuleOf;
import 'package:budget/struct/itemRenameRules.dart';
import 'package:budget/struct/receiptScan.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

// The user's own names for the lines of scanned receipts. Items are invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;

  setUp(() async {
    db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
    for (String pk in ["food", "home"]) {
      await db.into(db.categories).insert(CategoriesCompanion.insert(categoryPk: Value(pk), name: pk, order: 0));
    }
    await db.into(db.categories).insert(CategoriesCompanion.insert(
        categoryPk: const Value("dairy"), name: "dairy", order: 0, mainCategoryPk: const Value("food")));
  });
  tearDown(() => db.close());

  Future<void> save(String printed, String name, {String? category, String? sub}) => saveItemRenameRule(
      db, ItemRenameRule(printed: printed, name: name, categoryPk: category, subCategoryPk: sub));

  Future<List<MerchantRenameRule>> rows() => db.externalAccountsDao.getItemRules();

  test('a rule names its whole printed text, without case and extra spaces', () async {
    await save("MILK  1.5% 1L", "Milk");
    await save("WAFER*VANILLA", "Wafers");
    ItemRenameRules rules = await loadItemRenameRules(db);
    expect(rules.of("MILK 1.5% 1L")?.name, "Milk");
    expect(rules.of(" milk 1.5%  1l ")?.name, "Milk");
    // Another size, a longer text and one that the '*' would match as a pattern are other items.
    for (String other in ["MILK 1.5% 2L", "MILK 1.5%", "MILK 1.5% 1L BIO", "WAFER DARK VANILLA", "WAFER VANILLA"]) {
      expect(rules.of(other), isNull, reason: other);
    }
    expect(rules.of("Wafer*Vanilla")?.name, "Wafers");
  });

  test('a second name takes the place of the first one', () async {
    await save("MILK 1L", "Milk", category: "food", sub: "dairy");
    await save("milk 1L", "Low-fat milk", category: "home");
    MerchantRenameRule row = (await rows()).single;
    expect((row.pattern, row.displayName, row.categoryFk, row.subCategoryFk), ("MILK 1L", "Low-fat milk", "home", null));
  });

  test('of two rules from two devices, the newest counts, and deleting removes both', () async {
    for ((String, String, int) rule in [("b", "Newer", 5), ("a", "Older", 4)]) {
      await db.into(db.merchantRenameRules).insert(MerchantRenameRulesCompanion.insert(
          merchantRenameRulePk: Value(rule.$1),
          pattern: "MILK 1L",
          displayName: rule.$2,
          origin: RenameRuleOrigin.learned,
          appliesTo: const Value(itemRenameRuleBits),
          dateTimeModified: Value(DateTime(2026, 1, rule.$3))));
    }
    expect((await loadItemRenameRules(db)).of("MILK 1L")?.name, "Newer");
    await deleteItemRenameRule(db, "milk 1l");
    expect(await rows(), isEmpty);
    expect((await db.select(db.deleteLogs).get()).map((log) => log.entryPk), unorderedEquals(["a", "b"]));
  });

  test('saving a rule keeps the newest row and deletes the other ones of the same printed name', () async {
    for ((String, int) rule in [("a", 4), ("b", 5)]) {
      await db.into(db.merchantRenameRules).insert(MerchantRenameRulesCompanion.insert(
          merchantRenameRulePk: Value(rule.$1),
          pattern: "MILK 1L",
          displayName: "Milk",
          categoryFk: const Value("food"),
          origin: RenameRuleOrigin.learned,
          appliesTo: const Value(itemRenameRuleBits),
          dateTimeModified: Value(DateTime(2026, 1, rule.$2))));
    }
    await save("MILK 1L", "Low-fat milk");
    MerchantRenameRule row = (await rows()).single;
    expect((row.merchantRenameRulePk, row.displayName, row.categoryFk), ("b", "Low-fat milk", null));
    expect((await db.select(db.deleteLogs).get()).single.entryPk, "a");
  });

  test('an empty name, and a printed text without two letters or too long to store, make no rule', () async {
    await save("MILK 1L", " ");
    for (String printed in ["1", "A", "12.50 X", "4011", "M" * (NAME_LIMIT + 1)]) {
      expect(canNameItem(printed), isFalse, reason: printed);
      await save(printed, "Milk");
    }
    expect(await rows(), isEmpty);
    expect(["TV", "DEPT 1", "牛奶"].map(canNameItem), everyElement(isTrue));
    await save("MILK 1L", "M" * (NAME_LIMIT + 1));
    expect((await rows()).single.displayName, hasLength(NAME_LIMIT));
  });

  test('an item rule renames no merchant, also in a version that takes it for one', () async {
    await save("FRESHMART", "Bag");
    await db.externalAccountsDao.saveRule(MerchantRenameRulesCompanion.insert(
        pattern: "ZIPRIDE*", displayName: "ZipRide", origin: RenameRuleOrigin.manual));
    expect((await db.externalAccountsDao.getRules()).map((r) => r.displayName), ["ZipRide"]);
    expect((await db.externalAccountsDao.watchRules().first).map((r) => r.displayName), ["ZipRide"]);
    expect((await rows()).map((r) => r.displayName), ["Bag"]);

    MerchantRenameRule row = (await rows()).single;
    // The first two bits are the only targets that versions up to 7.4.0 know, and those versions skip rules that are off.
    expect(row.appliesTo & (renameRuleAppliesToExternalRows | renameRuleAppliesToCsvImport), 0);
    expect(row.enabled, isFalse);
    RenameRule asMerchant = renameRuleOf(row);
    for (int target in [renameRuleAppliesToExternalRows, renameRuleAppliesToCsvImport, renameRuleAppliesToReceipts]) {
      expect(asMerchant.appliesToTarget(target), isFalse);
      expect(winningRule("FRESHMART", null, target, [asMerchant]), isNull);
    }
    expect(conflicts([asMerchant, renameRuleOf(row.copyWith(displayName: "Sack"))], ["FRESHMART"]), isEmpty);
  });

  test('a rule whose category is archived or gone comes without it', () async {
    await save("MILK 1L", "Milk", category: "food", sub: "dairy");
    await save("SOAP", "Soap", category: "gone");
    await (db.update(db.categories)..where((c) => c.categoryPk.equals("dairy")))
        .write(const CategoriesCompanion(archived: Value(true)));
    ItemRenameRules rules =
        await loadItemRenameRules(db, categories: await db.getAllCategories(includeSubCategories: true));
    expect((rules.of("MILK 1L")!.categoryPk, rules.of("MILK 1L")!.subCategoryPk), ("food", null));
    expect(rules.of("SOAP")!.categoryPk, isNull);
  });

  test('rules are listed by the own names', () async {
    await save("YOG NAT", "yoghurt");
    await save("CHEESE 250G", "Cheese");
    await save("CHEESE 150G", "Cheese");
    expect((await loadItemRenameRules(db)).sorted().map((r) => r.printed), ["CHEESE 150G", "CHEESE 250G", "YOG NAT"]);
  });

  group('the lines of a receipt', () {
    ReceiptLine line(String text, double amount, {ReceiptLineKind kind = ReceiptLineKind.item, String? key}) =>
        ReceiptLine(text: text, kind: kind, amount: amount, categoryKey: key);

    Future<List<ReceiptItemLine>> read(
      List<ReceiptLine> lines, {
      List<ReceiptTitleRule> titles = const [],
      Map<int, ReceiptCategoryChoice> overrides = const {},
    }) async {
      ItemRenameRules rules = await loadItemRenameRules(db);
      return receiptItemLines(
        ReceiptScanResult(lines: lines),
        categoryFor: (line) => resolveReceiptCategory(line,
            ownName: rules.of(line.text)?.name, rules: titles, fallback: const ReceiptCategoryChoice("other")),
        itemRules: rules,
        deposits: const ReceiptCategoryChoice("deposits"),
        categoryOverrides: overrides,
      );
    }

    test('take the name and the category of their rule, and keep the printed text', () async {
      await save("MILK 1L", "Milk", category: "food", sub: "dairy");
      List<ReceiptItemLine> rows = await read(
        [line("MILK 1L", 6.40), line("CLUB CARD", -1, kind: ReceiptLineKind.discount), line("SOAP", 3)],
        titles: const [ReceiptTitleRule("MILK 1L", ReceiptCategoryChoice("home"))],
      );
      expect((rows[0].item.name, rows[0].sourceText, rows[0].item.amount), ("Milk", "MILK 1L", -5.40));
      expect((rows[0].item.categoryPk, rows[0].item.subCategoryPk), ("food", "dairy"));
      expect((rows[0].categorySource, rows[0].namedByRule), (ReceiptCategorySource.itemRule, true));
      expect((rows[1].item.name, rows[1].namedByRule), ("SOAP", false));
    });

    test('without a category in the rule, go by the saved title of the printed text, then of the own name', () async {
      await save("MILK 1L", "Milk");
      await save("BREAD", "Rye bread");
      List<ReceiptItemLine> rows = await read(
        [line("MILK 1L", 6.40), line("BREAD", 3)],
        titles: const [
          ReceiptTitleRule("Milk", ReceiptCategoryChoice("home")),
          ReceiptTitleRule("MILK 1L", ReceiptCategoryChoice("food")),
          ReceiptTitleRule("rye bread", ReceiptCategoryChoice("home")),
        ],
      );
      expect(rows.map((row) => row.item.categoryPk), ["food", "home"]);
      expect(rows.map((row) => row.categorySource), everyElement(ReceiptCategorySource.title));
    });

    test('of a discount take the name of a rule and no category', () async {
      await save("DISCOUNT", "Club card", category: "home");
      ItemRenameRules rules = await loadItemRenameRules(db);
      List<ReceiptItemLine> rows = receiptItemLines(
        ReceiptScanResult(lines: [
          line("MILK 1L", 6.40),
          line("DISCOUNT", -1, kind: ReceiptLineKind.discount),
        ]),
        categoryFor: (line) =>
            const ResolvedReceiptCategory(ReceiptCategoryChoice("food"), source: ReceiptCategorySource.model),
        mergeDiscounts: false,
        itemRules: rules,
      );
      expect((rows[1].item.name, rows[1].item.categoryPk), ("Club card", "food"));
      expect(rows[1].categorySource, ReceiptCategorySource.discountedLine);
    });

    test('folded by category are listed by the own names', () async {
      await save("MILK 1L", "Milk", category: "food");
      List<ReceiptItemLine> rows = await read(
        [line("MILK 1L", 6.40), line("CLUB CARD", -1, kind: ReceiptLineKind.discount), line("BREAD", 3)],
        titles: const [ReceiptTitleRule("BREAD", ReceiptCategoryChoice("food"))],
      );
      ReceiptItemLine folded = foldReceiptLines(rows, categoryName: (_) => "Groceries").single;
      expect(folded.item.note, "Milk (6.40, discount −1.00)\nBREAD");
    });

    test('of a deposit follow the rule, and a correction in the review wins over it', () async {
      await save("DEPOSIT 0.50", "Bottle deposit", category: "home");
      List<ReceiptLine> lines = [
        for (int i = 0; i < 2; i++) line("DEPOSIT 0.50", 0.50, kind: ReceiptLineKind.deposit),
        line("DEPOSIT 1.00", 1, kind: ReceiptLineKind.deposit),
      ];
      List<ReceiptItemLine> rows = await read(lines, overrides: const {1: ReceiptCategoryChoice("food")});
      expect(rows.map((row) => row.item.categoryPk), ["home", "food", "deposits"]);
      expect(rows.map((row) => row.item.name), ["Bottle deposit", "Bottle deposit", "DEPOSIT 1.00"]);
    });
  });
}

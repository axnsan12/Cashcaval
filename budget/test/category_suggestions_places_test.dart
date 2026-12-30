import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/pages/receiptReviewPage.dart';
import 'package:budget/pages/renameRules/editRenameRulePage.dart';
import 'package:budget/struct/ai/categoryRequestStore.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/receiptScan.dart';
import 'package:budget/struct/receiptScanRecord.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/notificationRuntime.dart' show newRowNotifier;
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/categorySuggestion.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/category_answers.dart';
import 'helpers/category_picker.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart';

// The category suggestions outside the add page (docs/features/ai-categories.md §5.2): bank rows that are added without a
// known category, and the editor of a rename rule. Data is invented, and a fake client stands in for Gemini.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(setUpStatementTests);

  late CategoryAnswers gemini;
  setUp(() {
    gemini = CategoryAnswers();
    newRowNotifier = SilentNewRowNotifier();
  });

  Future<MatchingFixture> open(WidgetTester tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.db.into(f.db.categories).insert(
          CategoriesCompanion.insert(categoryPk: const Value("car"), name: "Car", order: 5));
      await f.db.into(f.db.categories).insert(CategoriesCompanion.insert(
          categoryPk: const Value("service"), name: "Service", order: 0, mainCategoryPk: const Value("car")));
      await gemini.install();
    });
    return f;
  }

  Future<List<(ExternalTransaction, ExternalAccount)>> rows(
    WidgetTester tester,
    MatchingFixture f,
    List<(String, double)> payments,
  ) =>
      dbWork(tester, () async {
        await f.notify([
          for (var (int i, (String name, double amount)) in payments.indexed)
            MatchingFixture.row(daysAgo(1).add(Duration(hours: 9, minutes: i)), amount, name)..eventTimeKnown = true,
        ]);
        return [for ((String, double) p in payments) (await f.external(p.$1), f.account)];
      });

  testWidgets('several bank rows are asked about together, and each sheet has its suggestion', (tester) async {
    MatchingFixture f = await open(tester);
    List<(ExternalTransaction, ExternalAccount)> added =
        await rows(tester, f, [("Harbor Tyres", -640), ("Noodle Bar", -38)]);
    String tyres = (await dbWork(tester, () => f.db.externalAccountsDao.getTransaction(added[0].$1.externalTransactionPk)))!
            .displayName ??
        "Harbor Tyres";
    gemini.answers[tyres] = ("Car › Service", 0.9);
    gemini.answers["Noodle Bar"] = ("Food", 0.4);
    int? count;
    await pumpAndRun(tester, (context) async => count = await reviewAddSeveral(context, added));
    expect(gemini.asked, hasLength(1));
    expect(gemini.questions, hasLength(2));
    expect(gemini.questions.first, contains("of about 600 RON"));

    await tester.tap(find.byKey(const ValueKey("category-suggestion")));
    await settleLong(tester);
    // The second sheet offers its own, and the user picks another category.
    expect(tester.widget<SuggestedCategoryTile>(find.byType(SuggestedCategoryTile)).suggestion!.option.name, "Food");
    await tester.tap(categoryInPicker("transport"));
    await settleLong(tester);
    expect(count, 2);
    List<Transaction> saved = await dbWork(tester, () => f.db.select(f.db.transactions).get());
    expect({for (Transaction t in saved) (t.categoryFk, t.subCategoryFk)}, {("car", "service"), ("transport", null)});
    expect([for (SentTitle t in (await dbWork(tester, categoryRequestStore.all)).single.titles) t.saved],
        [null, "Transport"]);
    await dismissSnackbars(tester);
  });

  testWidgets('a bank row that the user adds alone has a suggestion, of its own direction only', (tester) async {
    MatchingFixture f = await open(tester);
    List<(ExternalTransaction, ExternalAccount)> added = await rows(tester, f, [("Noodle Bar", -38)]);
    gemini.answers["Noodle Bar"] = ("Food", 0.9);
    await pumpAndRun(tester, (context) async => reviewAdd(context, added.single.$1, added.single.$2));
    await tester.tap(find.byKey(const ValueKey("category-suggestion")));
    await settleLong(tester);
    expect((await dbWork(tester, () => f.db.select(f.db.transactions).get())).single.categoryFk, "food");
    await dismissSnackbars(tester);
  });

  group('a scanned receipt', () {
    ReceiptScanResult receipt(String? food) => ReceiptScanResult(
      merchant: "Harbor Market",
      currency: "RON",
      total: 171,
      lines: [
        ReceiptLine(text: "Bread", kind: ReceiptLineKind.item, amount: 8, categoryKey: food),
        const ReceiptLine(text: "Wiper blades", kind: ReceiptLineKind.item, amount: 85),
        const ReceiptLine(text: "Mystery item", kind: ReceiptLineKind.item, amount: 12),
        ReceiptLine(
            text: "Night bus ticket", kind: ReceiptLineKind.item, amount: 66, categoryKey: food, lowConfidence: true),
      ],
    );

    Future<ReceiptReviewResult? Function()> review(WidgetTester tester, {double textScale = 1}) async {
      ReceiptReviewResult? popped;
      ReceiptCategoryKeys keys = await dbWork(
          tester, () async => ReceiptCategoryKeys.of(await global.database.getAllCategories(includeSubCategories: true)));
      String food = keys.byKey.entries.firstWhere((entry) => entry.value.categoryPk == "food").key;
      await pumpAndRun(
        tester,
        (context) async {
          dynamic result = await pushRoute(
            context,
            ReceiptReviewPage(
              result: receipt(food),
              request: categoryRequestAbout("a receipt"),
              record: ReceiptScanRecord(),
              draft: CompositeDraft(walletPk: "card", date: DateTime(2026, 12, 20)),
              keys: keys,
              fallback: const ReceiptCategoryChoice("food"),
            ),
          );
          popped = result is ReceiptReviewResult ? result : null;
        },
        textScale: textScale,
        size: const Size(360, 1600),
      );
      return () => popped;
    }

    void answer() => gemini.answers.addAll({
          "Wiper blades": ("Car › Service", 0.88),
          "Mystery item": ("Fees", 0.4),
          "Night bus ticket": ("Transport", 0.9),
        });

    testWidgets('leaves a line that the scan placed when the suggestion is not sure', (tester) async {
      await open(tester);
      gemini.answers["Night bus ticket"] = ("Transport", 0.5);
      await review(tester);
      expect(find.text("Transport?"), findsNothing);
      expect(find.byKey(const ValueKey("receipt-suggestion-3")), findsNothing);
    });

    for (double scale in [1.0, 1.5]) {
      testWidgets('gets suggestions for the lines that have only a guess, at text scale $scale', (tester) async {
        await tester.runAsync(loadAppFonts);
        await open(tester);
        answer();
        ReceiptReviewResult? Function() popped = await review(tester, textScale: scale);
        expect(gemini.asked, hasLength(1));
        expect(gemini.questions, hasLength(3), reason: "the scan was sure of the bread");
        Finder icon(int line) => find.byKey(ValueKey("receipt-suggestion-$line"));
        expect([for (int i = 0; i < 4; i++) icon(i).evaluate().length], [0, 1, 1, 1]);
        expect(find.text("Car · Service"), findsOneWidget);
        expect(find.text("Fees?"), findsOneWidget, reason: "one that isn't sure stays marked as a guess");
        expect(find.text("Transport"), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tapKey(tester, "receipt-use-items");
        expect([for (CompositeItemDraft item in popped()!.items!) (item.categoryPk, item.subCategoryPk)],
            [("food", null), ("car", "service"), ("fees", null), ("transport", null)]);
        expect(popped()!.learned, isEmpty, reason: "only the user's own corrections are learned");
      });
    }

    testWidgets('keeps a category that the user picks, and offers the suggestion in the list of a line', (tester) async {
      await open(tester);
      answer();
      ReceiptReviewResult? Function() popped = await review(tester);
      await tapKey(tester, "receipt-line-2");
      await tester.tap(find.descendant(of: find.byType(CompositeItemSheet), matching: find.byType(CategoryIcon)).first);
      await settleLong(tester);
      expect(tester.widget<SuggestedCategoryTile>(find.byType(SuggestedCategoryTile)).suggestion!.option.name, "Fees");
      expect(gemini.asked, hasLength(1), reason: "the line was asked about already");
      await tester.tap(find.byKey(const ValueKey("category-suggestion")));
      await settleLong(tester);
      await tester.tap(find.text("Done"));
      await settleLong(tester);
      expect(popped(), isNull);
      await tapKey(tester, "receipt-line-1");
      await tester.tap(find.descendant(of: find.byType(CompositeItemSheet), matching: find.byType(CategoryIcon)).first);
      await settleLong(tester);
      await tester.tap(categoryInPicker("food"));
      await settleLong(tester);
      await tester.tap(find.text("Done"));
      await settleLong(tester);
      expect(find.byKey(const ValueKey("receipt-suggestion-1")), findsNothing);
      await tapKey(tester, "receipt-use-items");
      expect(popped()!.items![1].categoryPk, "food");
      expect(popped()!.learned.keys, contains("Wiper blades"));
    });
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('a rename rule offers the category and never fills it in by itself, at text scale $scale',
        (tester) async {
      await tester.runAsync(loadAppFonts);
      await open(tester);
      gemini.answers["Harbor Tyres"] = ("Car › Service", 0.95);
      await pumpAndPush(
        tester,
        const EditRenameRulePage(initialPattern: "HARBOR TYRES*", initialName: "Harbor Tyres"),
        textScale: scale,
        size: const Size(360, 1800),
      );
      expect(gemini.questions.single, startsWith('Which category does this person put the transaction "Harbor Tyres" in?'));
      Finder row = find.byKey(const ValueKey("rename-rule-category"));
      Finder chip = find.byKey(const ValueKey("category-suggestion-chip"));
      expect(find.descendant(of: row, matching: find.text("None")), findsOneWidget);
      expect(tester.getRect(chip).right, lessThanOrEqualTo(360));
      expect(tester.getRect(chip).left,
          greaterThanOrEqualTo(tester.getRect(find.descendant(of: row, matching: find.text("Category"))).left));

      await tester.tap(chip);
      await settleLong(tester);
      expect(chip, findsNothing);
      expect(find.descendant(of: row, matching: find.text("Car")), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('opening a stored rename rule sends nothing until its grid opens', (tester) async {
    MatchingFixture f = await open(tester);
    gemini.answers["Harbor Tyres"] = ("Car › Service", 0.95);
    await dbWork(tester, () => f.db.into(f.db.merchantRenameRules).insert(MerchantRenameRulesCompanion.insert(
        merchantRenameRulePk: const Value("tyres"),
        pattern: "HARBOR TYRES*",
        displayName: "Harbor Tyres",
        origin: RenameRuleOrigin.manual)));
    await pumpAndPush(tester, const EditRenameRulePage(rulePk: "tyres"), size: const Size(360, 1800));
    expect(find.text("Harbor Tyres"), findsWidgets);
    expect(gemini.asked, isEmpty);
    expect(find.byKey(const ValueKey("category-suggestion-chip")), findsNothing);

    await tapKey(tester, "rename-rule-category");
    expect(gemini.asked, hasLength(1));
    await tester.tap(find.byKey(const ValueKey("category-suggestion")));
    await settleLong(tester);
    expect(
        find.descendant(of: find.byKey(const ValueKey("rename-rule-category")), matching: find.text("Car")),
        findsOneWidget);
  });

  testWidgets('another name drops the suggestion of a rename rule', (tester) async {
    await open(tester);
    gemini.answers["Harbor Tyres"] = ("Car › Service", 0.95);
    await pumpAndPush(
      tester,
      const EditRenameRulePage(initialPattern: "HARBOR TYRES*", initialName: "Harbor Tyres"),
      size: const Size(360, 1800),
    );
    expect(find.byKey(const ValueKey("category-suggestion-chip")), findsOneWidget);
    await tester.enterText(
        find.descendant(of: find.byKey(const ValueKey("rename-rule-name")), matching: find.byType(TextField)), "Tyre");
    await settleLong(tester);
    expect(find.byKey(const ValueKey("category-suggestion-chip")), findsNothing);
    expect(gemini.asked, hasLength(1), reason: "nothing goes out while the user types");
  });
}

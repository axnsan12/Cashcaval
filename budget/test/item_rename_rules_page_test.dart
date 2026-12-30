import 'package:budget/database/tables.dart';
import 'package:budget/pages/renameRules/itemRenameRulesPage.dart';
import 'package:budget/pages/renameRules/renameRulesPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/itemRenameRules.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/category_picker.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The page of the item rename rules (RR-13) and its sheet. Items are invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
    await loadAppFonts();
  });

  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  Future<FinanceDatabase> seed(WidgetTester tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      await db.into(db.categories).insert(
          CategoriesCompanion.insert(categoryPk: const Value("home"), name: "Household", order: 1));
      await saveItemRenameRule(
          db, const ItemRenameRule(printed: "MILK 1.5% 1L", name: "Milk", categoryPk: "food"));
      await saveItemRenameRule(db, const ItemRenameRule(printed: "DISH SOAP LEMON", name: "Dish soap"));
    });
    return db;
  }

  Finder row(String printed) => find.byKey(ValueKey("item-rule-$printed"));
  Finder named(String key) => find.byKey(ValueKey(key));

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await settle(tester);
  }

  Future<List<ItemRenameRule>> stored(WidgetTester tester, FinanceDatabase db) =>
      dbRun(tester, () async => (await loadItemRenameRules(db)).sorted());

  testWidgets('lists the names with their categories, and a search narrows them', (tester) async {
    phoneScreen(tester);
    await seed(tester);
    await pumpExternalApp(tester, const ItemRenameRulesPage());
    expect(find.text("Receipt Items"), findsWidgets);
    expect(find.descendant(of: row("MILK 1.5% 1L"), matching: find.text("Food")), findsOneWidget);
    expect(tester.getTopLeft(row("DISH SOAP LEMON")).dy, lessThan(tester.getTopLeft(row("MILK 1.5% 1L")).dy));

    await tester.enterText(find.byType(EditableText), "milk");
    await settle(tester);
    expect(row("MILK 1.5% 1L"), findsOneWidget);
    expect(row("DISH SOAP LEMON"), findsNothing);
    await tester.enterText(find.byType(EditableText), "bread");
    await settle(tester);
    expect(find.text("No rules match your search."), findsOneWidget);
  });

  testWidgets('without names, says where they come from', (tester) async {
    phoneScreen(tester);
    await openTestDatabase(tester);
    await pumpExternalApp(tester, const ItemRenameRulesPage());
    expect(find.text("No rules yet. Rename a line of a scanned receipt to add one."), findsOneWidget);
    expect(named("item-rules-search"), findsNothing);
  });

  testWidgets('the sheet changes the name and the category of a rule', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await seed(tester);
    await pumpExternalApp(tester, const ItemRenameRulesPage());
    await tap(tester, row("DISH SOAP LEMON"));
    expect(find.text("Edit Rule"), findsOneWidget);
    await tester.enterText(
        find.descendant(of: named("item-rule-name"), matching: find.byType(EditableText)), "Washing-up liquid");
    await settle(tester);
    await tap(tester, named("item-rule-category"));
    await tap(tester, categoryInPicker("home"));
    await tap(tester, named("item-rule-save"));
    expect(find.text("Edit Rule"), findsNothing);
    ItemRenameRule rule = (await stored(tester, db)).singleWhere((r) => r.printed == "DISH SOAP LEMON");
    expect((rule.name, rule.categoryPk), ("Washing-up liquid", "home"));
    // The page follows the change.
    expect(find.descendant(of: row("DISH SOAP LEMON"), matching: find.text("Household")), findsOneWidget);
  });

  testWidgets('the sheet removes the category of a rule, and leaves one alone that is gone', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await seed(tester);
    await dbRun(tester,
        () => saveItemRenameRule(db, const ItemRenameRule(printed: "OLD LAMP", name: "Lamp", categoryPk: "gone")));
    await pumpExternalApp(tester, const ItemRenameRulesPage());
    await tap(tester, row("MILK 1.5% 1L"));
    await tap(tester, named("item-rule-remove-category"));
    expect(named("item-rule-remove-category"), findsNothing);
    await tap(tester, named("item-rule-save"));

    await tap(tester, row("OLD LAMP"));
    expect(named("item-rule-remove-category"), findsNothing);
    await tester.enterText(
        find.descendant(of: named("item-rule-name"), matching: find.byType(EditableText)), "Desk lamp");
    await settle(tester);
    await tap(tester, named("item-rule-save"));
    expect({for (ItemRenameRule r in await stored(tester, db)) r.name: r.categoryPk},
        {"Milk": null, "Dish soap": null, "Desk lamp": "gone"});
  });

  testWidgets('Delete on the sheet asks, then removes the rule', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await seed(tester);
    await pumpExternalApp(tester, const ItemRenameRulesPage());
    await tap(tester, row("MILK 1.5% 1L"));
    await tap(tester, named("item-rule-delete"));
    expect(find.text("Delete Rule?"), findsOneWidget);
    expect(find.text("MILK 1.5% 1L → Milk"), findsOneWidget);
    await tap(tester, find.text("Cancel"));
    expect(await stored(tester, db), hasLength(2));

    await tap(tester, named("item-rule-delete"));
    await tap(tester, find.text("Delete").last);
    expect((await stored(tester, db)).map((r) => r.name), ["Dish soap"]);
    expect(find.text("Edit Rule"), findsNothing);
    expect(row("MILK 1.5% 1L"), findsNothing);
  });

  testWidgets('the merchant rules leave the item rules out', (tester) async {
    phoneScreen(tester);
    await seed(tester);
    await pumpExternalApp(tester, const RenameRulesPage());
    expect(find.text("No rules yet. Tap + to add one."), findsOneWidget);
    expect(find.textContaining("Off and Declined"), findsNothing);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('the page and the sheet fit 360 dp at text scale $scale', (tester) async {
      phoneScreen(tester, width: 360, height: 800);
      FinanceDatabase db = await seed(tester);
      await dbRun(
          tester,
          () => saveItemRenameRule(
              db,
              const ItemRenameRule(
                  printed: "ORGANIC WHOLEGRAIN CRISPBREAD WITH SESAME 2X250G",
                  name: "Wholegrain crispbread with sesame seeds",
                  categoryPk: "food")));
      await pumpExternalApp(tester, const ItemRenameRulesPage(), textScale: scale);
      await tap(tester, row("ORGANIC WHOLEGRAIN CRISPBREAD WITH SESAME 2X250G"));
      expect(tester.takeException(), isNull);
      Rect delete = tester.getRect(named("item-rule-delete"));
      Rect save = tester.getRect(named("item-rule-save"));
      expect(delete.right, lessThan(save.left));
      expect(delete.top, save.top);
      expect(save.right, lessThanOrEqualTo(360));
      expect(save.bottom, lessThanOrEqualTo(800));
    });
  }
}

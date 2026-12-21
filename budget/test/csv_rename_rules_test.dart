import 'package:budget/database/tables.dart';
import 'package:budget/struct/csvDateFormat.dart';
import 'package:budget/struct/csvRenameRules.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/renameRules.dart';
import 'package:budget/widgets/importCSV.dart';
import 'package:budget/widgets/importCSVRenameRules.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart' show pumpExternalApp, phoneScreen;
import 'helpers/widget_harness.dart';

// Rename rules on the titles of a CSV import of Cashcaval transactions (R5, RR-10): which rows the rules
// rename, the switch on the column screen, and the import with and without it. Merchants and
// amounts are invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
  });

  setUp(() => loadTestSettings());

  RenameRule rule(
    String pk,
    String pattern,
    String name, {
    String? category,
    String? subCategory,
    String? account,
    int appliesTo = renameRuleAppliesToExternalRows | renameRuleAppliesToCsvImport,
    bool enabled = true,
  }) => RenameRule(
    pk: pk,
    pattern: pattern,
    displayName: name,
    categoryFk: category,
    subCategoryFk: subCategory,
    externalAccountFk: account,
    appliesTo: appliesTo,
    enabled: enabled,
    dateCreated: DateTime(2026, 11, 1),
  );

  List<RenameRule> rules = [
    rule("zip", "ZIPRIDE*", "ZipRide", category: "transport"),
    rule("fresh", "FRESHMART*", "FreshMart"),
    // Limited to one account: a CSV row has none.
    rule("luna", "*LUNA*", "Café Luna", account: "northbank"),
    // External rows only.
    rule("cafe", "CAFE*", "Cafe", appliesTo: renameRuleAppliesToExternalRows),
    rule("petro", "PETRO*", "Petro", enabled: false),
  ];

  group('which rows the rules rename', () {
    test('only global CSV rules count, and a title that already holds the name stays', () {
      CsvRenamePlan plan = planCsvRenames([
        "ZIPRIDE *TRIP",
        "Zipride*trip 2611",
        "FRESHMART 0423 LAKESIDE",
        "ZIPRIDE *TRIP",
        "Cafe Luna SRL",
        "PETRO PLUS 112",
        "ZipRide",
        "Groceries",
        "",
      ], rules);
      expect(
        [for (CsvRowRename? row in plan.rows) row?.name],
        ["ZipRide", "ZipRide", "FreshMart", "ZipRide", null, null, null, null, null],
      );
      expect(plan.rowCount, 4);
      expect(plan.ruleCount, 2);
      expect(plan.anyCategory, isTrue);
      // The preview shows each title once.
      expect(
        [for (CsvRowRename row in plan.preview()) row.title],
        ["ZIPRIDE *TRIP", "Zipride*trip 2611", "FRESHMART 0423 LAKESIDE"],
      );
      expect(planCsvRenames(["Groceries"], rules).isEmpty, isTrue);
    });

    test('titles the user wrote stay; merchant text and capitals are renamed', () {
      expect(csvTitleLooksRaw("ZipRide to the airport"), isFalse);
      expect(csvTitleLooksRaw("Zipride*trip"), isTrue);
      expect(csvTitleLooksRaw("ZIPRIDE TRIP CLUJ"), isTrue);
      expect(csvTitleLooksRaw("Freshmart 0423"), isTrue);
      expect(
        [
          for (CsvRowRename? row in planCsvRenames(
            ["ZipRide to the airport", "Zipride trip", "ZIPRIDE TRIP CLUJ"],
            rules,
          ).rows)
            row?.name,
        ],
        [null, null, "ZipRide"],
      );
    });

    test('a category in the file wins over the rule\'s category', () {
      CsvRowRename blank = csvRowRename("ZIPRIDE *TRIP", rules, fileCategory: " ")!;
      expect([blank.name, blank.categoryFk], ["ZipRide", "transport"]);
      CsvRowRename noColumn = csvRowRename("ZIPRIDE *TRIP", rules)!;
      expect(noColumn.categoryFk, "transport");
      CsvRowRename fromFile = csvRowRename("ZIPRIDE *TRIP", rules, fileCategory: "Dining")!;
      expect([fromFile.name, fromFile.categoryFk], ["ZipRide", isNull]);
      // A rule without a category leaves the row's category to the file.
      expect(csvRowRename("FRESHMART 0423", rules)!.categoryFk, isNull);
      expect(csvRowRename("Groceries", rules), isNull);

      CsvRenamePlan plan = planCsvRenames(
        ["ZIPRIDE *TRIP", "ZIPRIDE *TRIP"],
        rules,
        categories: ["", "Dining"],
      );
      expect([for (CsvRowRename? row in plan.rows) row!.categoryFk], ["transport", null]);
    });
  });

  group('the switch on the column screen', () {
    testWidgets('shows the counts and a preview, is on at first, and hides when no rule matches', (
      tester,
    ) async {
      phoneScreen(tester);
      CsvRenameRulesController controller = CsvRenameRulesController(
        rules: rules,
        titles: ["ZIPRIDE *TRIP", "FRESHMART 0423 LAKESIDE", "Zipride*trip", "Groceries"],
      );
      await pumpExternalApp(
        tester,
        Scaffold(
          body: CsvRenameRulesCard(controller: controller, color: Colors.white),
        ),
      );
      expect(find.text("Apply rename rules to titles"), findsOneWidget);
      expect(find.text("2 rules match 3 rows"), findsOneWidget);
      expect(find.text("ZIPRIDE *TRIP"), findsOneWidget);
      expect(find.text("→ ZipRide"), findsNWidgets(2));
      expect(find.text("→ FreshMart"), findsOneWidget);
      expect(find.text("The file's category column wins over a rule's category."), findsOneWidget);
      expect(controller.rulesForImport, hasLength(2));

      await tester.tap(find.byType(Switch));
      await tester.pump();
      expect(controller.on, isFalse);
      expect(controller.rulesForImport, isNull);

      controller.setTitles(["FRESHMART 0423"]);
      await tester.pump();
      expect(find.text("1 rule matches 1 row"), findsOneWidget);
      expect(find.text("The file's category column wins over a rule's category."), findsNothing);

      controller.setTitles(["Groceries"]);
      await tester.pump();
      expect(find.byKey(const ValueKey("csv-rename-rules")), findsNothing);
      expect(controller.rulesForImport, isNull);
    });

    testWidgets('loads the user\'s rules from the database', (tester) async {
      FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
      addTearDown(() => tester.runAsync(() => db.close()));
      CsvRenameRulesController controller = CsvRenameRulesController(
        titles: ["ZIPRIDE *TRIP", "Groceries"],
      );
      expect(controller.visible, isFalse);
      await tester.runAsync(() async {
        await db
            .into(db.merchantRenameRules)
            .insert(
              MerchantRenameRulesCompanion.insert(
                merchantRenameRulePk: const Value("zip"),
                pattern: "ZIPRIDE*",
                displayName: "ZipRide",
                origin: RenameRuleOrigin.manual,
              ),
            );
        await db
            .into(db.merchantRenameRules)
            .insert(
              MerchantRenameRulesCompanion.insert(
                merchantRenameRulePk: const Value("declined"),
                pattern: "GROCERIES*",
                displayName: "Groceries Shop",
                origin: RenameRuleOrigin.declined,
                enabled: const Value(false),
              ),
            );
        await controller.load(db);
      });
      expect(controller.visible, isTrue);
      expect([for (RenameRule r in controller.rulesForImport!) r.pk], ["zip"]);
      expect(controller.plan.rowCount, 1);
    });
  });

  group('importing', () {
    late FinanceDatabase db;
    setUp(() async {
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
    });
    tearDown(() => db.close());

    const List<List<String>> fileRows = [
      ["Date", "Amount", "Category", "Title", "Note", "Account"],
      // A row needs four filled cells to count as an entry.
      ["13/12/2026", "-23.40", "", "ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL", "trip", ""],
      ["14/12/2026", "-19.80", "Dining", "Zipride*trip", "", ""],
      ["15/12/2026", "-5.00", "Dining", "Sample Cafe", "", ""],
    ];

    Map<String, Map<String, dynamic>> columns() {
      Map<String, dynamic> column(String header, int index) => {
        "setHeaderValue": header,
        "setHeaderIndex": index,
      };
      return {
        "date": column("Date", 0),
        "amount": column("Amount", 1),
        "category": column("Category", 2),
        "name": column("Title", 3),
        "note": column("Note", 4),
        "wallet": column("~Current Wallet~", -1),
      };
    }

    // Imports the file and returns the rows by date, as title and category name.
    Future<List<(String, String)>> runImport(
      WidgetTester tester, {
      List<RenameRule>? renameRules,
    }) async {
      await tester.runAsync(
        () => db
            .into(db.categories)
            .insert(
              CategoriesCompanion.insert(
                categoryPk: const Value("transport"),
                name: "Transport",
                order: 0,
              ),
            ),
      );
      int? errors;
      await tester.pumpWidget(
        Provider<AllWallets>.value(
          value: AllWallets(list: [], indexedByPk: {}),
          child: cashcavalTestApp(
            ImportingEntriesPopup(
              assignedColumns: columns(),
              dateFormat: "",
              dateGuess: guessCsvDateFormat([for (List<String> row in fileRows.skip(1)) row[0]]),
              dateLocale: "en",
              fileContents: fileRows,
              renameRules: renameRules,
              next: (numberOfErrors) => errors = numberOfErrors,
            ),
          ),
        ),
      );
      for (int i = 0; i < 20 && errors == null; i++) {
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(errors, 0);
      List<(String, String)> imported = (await tester.runAsync(() async {
        List<Transaction> rows = await db.select(db.transactions).get();
        rows.sort((a, b) => a.dateCreated.compareTo(b.dateCreated));
        return [
          for (Transaction t in rows) (t.name, (await db.getCategoryInstance(t.categoryFk)).name),
        ];
      }))!;
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 1));
      return imported;
    }

    testWidgets('with the switch on, rules name the rows and a file category wins', (tester) async {
      expect(await runImport(tester, renameRules: rules), [
        ("ZipRide", "Transport"),
        ("ZipRide", "Dining"),
        ("Sample Cafe", "Dining"),
      ]);
    });

    testWidgets('with the switch off, titles stay as the file has them', (tester) async {
      List<(String, String)> imported = await runImport(tester);
      expect(
        [for ((String, String) row in imported) row.$1],
        ["ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL", "Zipride*trip", "Sample Cafe"],
      );
    });
  });
}

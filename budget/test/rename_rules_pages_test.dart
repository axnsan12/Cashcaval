import 'package:budget/database/tables.dart';
import 'package:budget/pages/editPeoplePage.dart';
import 'package:budget/pages/editTagsPage.dart';
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/morePageTiles.dart' show EditDataGrid, openEditDataSheet, otherDataEditors;
import 'package:budget/pages/renameRules/editRenameRulePage.dart';
import 'package:budget/pages/renameRules/itemRenameRulesPage.dart';
import 'package:budget/pages/renameRules/renameRuleConflictPage.dart';
import 'package:budget/pages/renameRules/renameRuleEditorParts.dart';
import 'package:budget/pages/renameRules/renameRuleWidgets.dart';
import 'package:budget/pages/renameRules/renameRulesPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/renameRuleService.dart';
import 'package:budget/struct/merchantNames.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:budget/struct/settings.dart' show appStateSettings;
import 'package:budget/widgets/navigationFramework.dart' show snackbarKey;
import 'package:budget/widgets/navigationSidebar.dart' show EditDataButtons;
import 'package:budget/widgets/tappable.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// The rule list (RR-01) and the rule editor (RR-05) of R3, with the guards of RR-11. The tester,
// conflict and past-transactions screens are swapped for fakes that record how they were opened.
// Merchants and amounts are invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
  });

  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));
  tearDown(RenameRuleScreens.reset);

  // Links Meridian Card and imports its notifications: two ZipRide trips, FreshMart Lakeside and
  // FreshMart Express. Their keys are ZIPRIDE *TRIP, FRESHMART 0423 LAKESIDE and FRESHMART EXPRESS.
  Future<ExternalAccount> seedMerchants(
    WidgetTester tester,
    FinanceDatabase db,
  ) => dbRun(tester, () async {
    ExternalAccount account = (await seedCardAccount(db)).$1;
    ExternalSource source = await db.externalAccountsDao.sourceOfKind(
      account.externalAccountPk,
      ExternalSourceKind.notification,
      label: "Notifications",
    );
    ParsedRow row(int day, double amount, String text) => ParsedRow(
      eventDate: DateTime(2026, 11, day, 12),
      eventTimeKnown: true,
      amount: amount,
      counterparty: text,
      sourceId: "n:$day:$text",
    );
    await ExternalImporter(db).apply(
      ExternalImportRequest(
        accountPk: account.externalAccountPk,
        sourcePk: source.externalSourcePk,
        rows: [
          row(3, -23.4, "ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL"),
          row(10, -19.8, "ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL"),
          row(4, -84, "FRESHMART 0423 LAKESIDE"),
          row(20, -54, "FRESHMART EXPRESS 0412"),
        ],
      ),
    );
    return account;
  });

  Future<void> seedRule(
    WidgetTester tester,
    FinanceDatabase db,
    String pk,
    String pattern,
    String name, {
    RenameRuleOrigin origin = RenameRuleOrigin.manual,
    bool enabled = true,
    String? accountPk,
    String? categoryPk,
  }) => dbRun(
    tester,
    () => saveRenameRule(
      db,
      MerchantRenameRulesCompanion.insert(
        merchantRenameRulePk: Value(pk),
        pattern: pattern,
        displayName: name,
        origin: origin,
        enabled: Value(enabled),
        externalAccountFk: Value(accountPk),
        categoryFk: Value(categoryPk),
      ),
    ),
  );

  Future<void> seedTitle(
    WidgetTester tester,
    FinanceDatabase db,
    String pk,
    String title,
  ) => dbRun(
    tester,
    () => db
        .into(db.transactions)
        .insert(
          TransactionsCompanion.insert(
            transactionPk: Value(pk),
            name: title,
            amount: -10,
            note: "",
            categoryFk: "food",
            walletFk: const Value("card"),
            dateCreated: Value(DateTime(2026, 9, 1)),
          ),
        ),
  );

  Future<Map<String, String?>> displayNames(
    WidgetTester tester,
    FinanceDatabase db,
  ) => dbRun(tester, () async {
    return {
      for (ExternalTransaction t
          in await db.select(db.externalTransactions).get())
        t.counterparty!: t.displayName,
    };
  });

  Future<List<MerchantRenameRule>> storedRules(
    WidgetTester tester,
    FinanceDatabase db,
  ) => dbRun(tester, () => db.externalAccountsDao.getRules());

  Finder field(String key) => find.descendant(
    of: find.byKey(ValueKey(key)),
    matching: find.byType(EditableText),
  );

  Future<void> type(WidgetTester tester, String key, String text) async {
    await tester.enterText(field(key), text);
    await tester.pump();
  }

  // Lets the app's database work finish: saving a rule refreshes display names over many queries,
  // more than `settle` waits for. A query of the test that starts before then would wait on the
  // app's transaction forever.
  Future<void> finishWork(WidgetTester tester) =>
      settle(tester, rounds: 30, step: const Duration(milliseconds: 50));

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(ValueKey(key)));
    await finishWork(tester);
  }

  // Taps the editor's Save button, which sits in a full-height overlay.
  Future<void> tapSave(WidgetTester tester) async {
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey("rename-rule-save")),
        matching: find.text("Save"),
      ),
    );
    await finishWork(tester);
  }

  // Opens the editor on a page of its own and returns the list its pops land in.
  Future<List<Object?>> openEditor(
    WidgetTester tester, {
    String? rulePk,
    double textScale = 1,
  }) async {
    List<Object?> popped = [];
    await pumpAndOpen(
      tester,
      (context) async => popped.add(
        await Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => EditRenameRulePage(rulePk: rulePk)),
        ),
      ),
      textScale: textScale,
    );
    return popped;
  }

  List<Object> snackbarQueue() =>
      List.of(snackbarKey.currentState?.currentQueue ?? const []);

  test('the pattern field shows what is typed, in capitals and without diacritics', () {
    expect(patternAsTyped("zipride*"), "ZIPRIDE*");
    expect(patternAsTyped("café "), "CAFE ");
    expect(patternAsTyped("ref:t*café"), "REF:T*CAFE");
    // The ':' counts as a space, in the pattern and in the bank's text.
    expect(patternMatches(normalizePattern("REF:T*CAFE"), normalizeMerchant("Ref:T/15DEC26 Café")), true);
    TextEditingValue typed = RenamePatternFormatter().formatEditUpdate(
      TextEditingValue.empty,
      const TextEditingValue(
        text: "zip ride",
        selection: TextSelection.collapsed(offset: 3),
      ),
    );
    expect(typed.text, "ZIP RIDE");
    expect(typed.selection.extentOffset, 3);
  });

  testWidgets('saving a new rule renames the matching external transactions', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seedMerchants(tester, db);
    await pumpExternalApp(tester, const RenameRulesPage());
    expect(find.text("No rules yet. Tap + to add one."), findsOneWidget);

    await tapKey(tester, "rename-rules-add");
    expect(find.text("New Rule"), findsOneWidget);
    await type(tester, "rename-rule-pattern", "zipride*");
    expect(
      tester.widget<EditableText>(field("rename-rule-pattern")).controller.text,
      "ZIPRIDE*",
    );
    await type(tester, "rename-rule-name", "ZipRide");
    await settle(tester);
    expect(find.text("Matches 2"), findsOneWidget);
    await tapSave(tester);

    MerchantRenameRule rule = (await storedRules(tester, db)).single;
    expect(rule.pattern, "ZIPRIDE*");
    expect(rule.displayName, "ZipRide");
    expect(rule.origin, RenameRuleOrigin.manual);
    expect(rule.externalAccountFk, isNull);
    expect(rule.appliesTo, 3);
    Map<String, String?> names = await displayNames(tester, db);
    expect(names["ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL"], "ZipRide");
    expect(names["FRESHMART 0423 LAKESIDE"], "Freshmart 0423 Lakeside");

    // Back on the list, the rule shows with its chips, and no snackbar: no past title qualifies.
    expect(find.text("ZIPRIDE* → ZipRide"), findsOneWidget);
    Finder row = find.byKey(
      ValueKey("rename-rule-row-" + rule.merchantRenameRulePk),
    );
    for (String chip in ["All accounts", "Manual", "Matches 2"]) {
      expect(
        find.descendant(of: row, matching: find.text(chip)),
        findsOneWidget,
      );
    }
    expect(snackbarQueue(), isEmpty);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('a rule for receipts alone says so in the list, at text scale $scale', (tester) async {
      phoneScreen(tester, width: 360);
      FinanceDatabase db = await openTestDatabase(tester);
      await seedMerchants(tester, db);
      await pumpExternalApp(tester, const RenameRulesPage(), textScale: scale);
      await tapKey(tester, "rename-rules-add");
      await type(tester, "rename-rule-pattern", "zipride*");
      await type(tester, "rename-rule-name", "ZipRide");
      await settle(tester);
      Finder chip(String label) => find.descendant(
          of: find.byKey(const ValueKey("rename-rule-applies-to")), matching: find.text(label)).first;
      for (String label in ["Shadow accounts", "CSV imports", "Receipts"]) {
        await tester.ensureVisible(chip(label));
        await tester.tap(chip(label));
        await settle(tester);
      }
      // The last one stays on.
      await tapSave(tester);
      MerchantRenameRule rule = (await storedRules(tester, db)).single;
      expect(renameRuleTargets(rule.appliesTo), renameRuleAppliesToReceipts);
      expect((await displayNames(tester, db)).values, isNot(contains("ZipRide")));
      Finder row = find.byKey(ValueKey("rename-rule-row-" + rule.merchantRenameRulePk));
      expect(find.descendant(of: row, matching: find.text("Receipts")), findsOneWidget);
      expect(find.descendant(of: row, matching: find.textContaining("Matches")), findsNothing);
    });
  }

  testWidgets('a pattern that is too short is refused', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seedMerchants(tester, db);
    List<Object?> popped = await openEditor(tester);
    await type(tester, "rename-rule-pattern", "zi*");
    await type(tester, "rename-rule-name", "Zi");
    await tapSave(tester);

    expect(
      find.text("Too short to be safe. Use at least 3 letters or digits."),
      findsOneWidget,
    );
    expect(popped, isEmpty);
    expect(await storedRules(tester, db), isEmpty);
  });

  testWidgets('a pattern that is too broad needs a second tap on Save', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seedMerchants(tester, db);
    // The share guard counts from 5 matched merchants.
    await dbRun(tester, () async {
      ExternalSource source = await db.externalAccountsDao.sourceOfKind(
        account.externalAccountPk,
        ExternalSourceKind.notification,
        label: "Notifications",
      );
      await ExternalImporter(db).apply(
        ExternalImportRequest(
          accountPk: account.externalAccountPk,
          sourcePk: source.externalSourcePk,
          rows: [
            for (String text in ["FRESHMART GARA", "FRESHMART CENTRAL", "FRESHMART PARK"])
              ParsedRow(
                eventDate: DateTime(2026, 11, 25, 12),
                amount: -12,
                counterparty: text,
                sourceId: "n:25:$text",
              ),
          ],
        ),
      );
    });
    List<Object?> popped = await openEditor(tester);
    await type(tester, "rename-rule-pattern", "freshmart*");
    await type(tester, "rename-rule-name", "FreshMart");
    String broad = "Would rename 5 merchants, 83 % of yours.";
    expect(find.text(broad), findsOneWidget);
    await tapSave(tester);

    expect(find.text(broad + " Tap Save again to keep it."), findsOneWidget);
    expect(await storedRules(tester, db), isEmpty);

    await tapSave(tester);
    MerchantRenameRule rule = (await storedRules(tester, db)).single;
    expect(rule.pattern, "FRESHMART*");
    expect(popped, [rule.merchantRenameRulePk]);
  });

  // Returns the texts of the chips that are chosen in the pattern.
  List<String> chosenWords(WidgetTester tester) {
    Finder word(int i) => find.byKey(ValueKey("rename-pattern-token-$i"));
    return [
      for (int i = 0; word(i).evaluate().isNotEmpty; i++)
        if (tester.widget<Tappable>(word(i)).color != Colors.transparent)
          tester.widget<Text>(find.descendant(of: word(i), matching: find.byType(Text))).data!,
    ];
  }

  Finder asWords = find.byKey(const ValueKey("rename-pattern-as-words"));

  testWidgets('a new rule starts with the pattern as text, and offers the words of a merchant it matches', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seedMerchants(tester, db);
    await openEditor(tester);
    expect(field("rename-rule-pattern"), findsOneWidget);
    expect(asWords, findsNothing);
    await type(tester, "rename-rule-pattern", "swimclub");
    expect(asWords, findsNothing);
    // The two FreshMart shops, the first of them with its words.
    await type(tester, "rename-rule-pattern", "freshmart*");
    expect(find.text("Matches 2"), findsOneWidget);
    expect(find.text("FRESHMART EXPRESS"), findsOneWidget);
    expect(find.text("now Freshmart Express"), findsOneWidget);
    await tapKey(tester, "rename-pattern-as-words");
    expect(field("rename-rule-pattern"), findsNothing);
    expect(chosenWords(tester), ["FRESHMART"]);

    // The words and the text edit the same pattern.
    await tapKey(tester, "rename-pattern-token-1");
    expect(find.text("Matches 1"), findsOneWidget);
    await tapKey(tester, "rename-pattern-as-text");
    TextEditingValue shown = tester
        .widget<EditableText>(field("rename-rule-pattern"))
        .controller
        .value;
    expect(tester.widget<EditableText>(field("rename-rule-pattern")).focusNode.hasFocus, isTrue);
    expect(shown.selection.extentOffset, shown.text.length);
    await type(tester, "rename-rule-pattern", "zipride:*trip*");
    expect(find.text("Matches 2"), findsOneWidget);
    expect(find.text("ZIPRIDE *TRIP"), findsOneWidget);
    await tapKey(tester, "rename-pattern-as-words");
    expect(chosenWords(tester), ["ZIPRIDE", "TRIP"]);
    await type(tester, "rename-rule-name", "ZipRide");
    await tapSave(tester);
    expect((await storedRules(tester, db)).single.pattern, "ZIPRIDE *TRIP*");
  });

  testWidgets('a pattern that no choice of words makes opens as text and stays until a word is tapped', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seedMerchants(tester, db);
    await seedRule(tester, db, "fresh", "FRESH*LAKE*", "FreshMart");
    await openEditor(tester, rulePk: "fresh");
    expect(
      tester.widget<EditableText>(field("rename-rule-pattern")).controller.text,
      "FRESH*LAKE*",
    );

    await tapKey(tester, "rename-pattern-as-words");
    Finder value = find.byKey(const ValueKey("rename-pattern-value"));
    String pattern() => tester.widget<Text>(value).data!.replaceAll("\u200B", "");
    expect(chosenWords(tester), isEmpty);
    expect(pattern(), "FRESH*LAKE*");
    // The mode that is already picked changes nothing.
    await tester.tap(find.text("Starts with").last);
    await finishWork(tester);
    expect(pattern(), "FRESH*LAKE*");
    await tapKey(tester, "rename-pattern-as-text");
    expect(
      tester.widget<EditableText>(field("rename-rule-pattern")).controller.text,
      "FRESH*LAKE*",
    );

    await tapKey(tester, "rename-pattern-as-words");
    await tapKey(tester, "rename-pattern-token-0");
    expect(chosenWords(tester), ["FRESHMART"]);
    expect(pattern(), "FRESHMART*");
    await tapSave(tester);
    expect((await storedRules(tester, db)).single.pattern, "FRESHMART*");
  });

  testWidgets('a conflict on save shows the conflict page before saving', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seedMerchants(tester, db);
    await seedRule(tester, db, "fresh", "FRESHMART*", "FreshMart");
    List<(RenameRuleConflict, bool)> opened = [];
    List<RenameConflictChoice?> answers = [null, RenameConflictChoice.useLoser];
    RenameRuleScreens.conflict =
        (
          context, {
          required conflict,
          required data,
          beforeSave = false,
        }) async {
          opened.add((conflict, beforeSave));
          return answers.removeAt(0);
        };
    List<Object?> popped = await openEditor(tester);
    await type(tester, "rename-rule-pattern", "*express*");
    await type(tester, "rename-rule-name", "Express Fuel");

    // Going back from the conflict page saves nothing and keeps the editor open.
    await tapSave(tester);
    expect(opened, hasLength(1));
    expect(opened.single.$2, isTrue);
    expect(opened.single.$1.winner.pk, "fresh");
    expect(opened.single.$1.keys, ["FRESHMART EXPRESS"]);
    expect((await storedRules(tester, db)).map((r) => r.pattern), [
      "FRESHMART*",
    ]);
    expect(find.text("New Rule"), findsOneWidget);
    expect(popped, isEmpty);

    // Using the new rule for these raises its priority and saves it.
    await tapSave(tester);
    expect(opened, hasLength(2));
    MerchantRenameRule express = (await storedRules(
      tester,
      db,
    )).firstWhere((r) => r.pattern == "*EXPRESS*");
    expect(express.priority, 1);
    expect(popped, [express.merchantRenameRulePk]);
    Map<String, String?> names = await displayNames(tester, db);
    expect(names["FRESHMART EXPRESS 0412"], "Express Fuel");
    expect(names["FRESHMART 0423 LAKESIDE"], "FreshMart");
  });

  testWidgets(
    'with the app\'s own screens, a conflict opens the conflict page',
    (tester) async {
      phoneScreen(tester);
      FinanceDatabase db = await openTestDatabase(tester);
      await seedMerchants(tester, db);
      await seedRule(tester, db, "fresh", "FRESHMART*", "FreshMart");
      await openEditor(tester);
      await type(tester, "rename-rule-pattern", "*express*");
      await type(tester, "rename-rule-name", "Express Fuel");
      await tapSave(tester);

      Finder page = find.byType(RenameRuleConflictPage);
      expect(page, findsOneWidget);
      expect(tester.widget<RenameRuleConflictPage>(page).beforeSave, isTrue);
      Navigator.of(tester.element(page)).pop();
      await finishWork(tester);
      expect(await storedRules(tester, db), hasLength(1));
      expect(find.text("New Rule"), findsOneWidget);
    },
  );

  testWidgets('picking the other rule on save raises the other rule', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seedMerchants(tester, db);
    await seedRule(tester, db, "fresh", "FRESHMART*", "FreshMart");
    RenameRuleScreens.conflict = (
      context, {
      required conflict,
      required data,
      beforeSave = false,
    }) async => RenameConflictChoice.useWinner;
    await openEditor(tester);
    await type(tester, "rename-rule-pattern", "*express*");
    await type(tester, "rename-rule-name", "Express Fuel");
    await tapSave(tester);

    Map<String, MerchantRenameRule> rules = {
      for (MerchantRenameRule r in await storedRules(tester, db)) r.pattern: r,
    };
    expect(rules["FRESHMART*"]!.priority, 1);
    expect(rules["*EXPRESS*"]!.priority, 0);
    expect(
      (await displayNames(tester, db))["FRESHMART EXPRESS 0412"],
      "FreshMart",
    );
  });

  testWidgets(
    'the list shows chips, conflicts and the off and declined section',
    (tester) async {
      phoneScreen(tester);
      FinanceDatabase db = await openTestDatabase(tester);
      ExternalAccount account = await seedMerchants(tester, db);
      await seedRule(
        tester,
        db,
        "fresh",
        "FRESHMART*",
        "FreshMart",
        origin: RenameRuleOrigin.learned,
        categoryPk: "food",
      );
      await seedRule(
        tester,
        db,
        "express",
        "*EXPRESS*",
        "Express Fuel",
        accountPk: account.externalAccountPk,
      );
      await seedRule(
        tester,
        db,
        "zip",
        "ZIPRIDE*",
        "ZipRide",
        origin: RenameRuleOrigin.fromHistory,
        enabled: false,
      );
      await seedRule(
        tester,
        db,
        "trip",
        "*TRIP*",
        "Trip",
        origin: RenameRuleOrigin.declined,
        enabled: false,
      );
      List<RenameRuleConflict> opened = [];
      RenameRuleScreens.conflict =
          (
            context, {
            required conflict,
            required data,
            beforeSave = false,
          }) async {
            opened.add(conflict);
            return RenameConflictChoice.useLoser;
          };
      await pumpExternalApp(tester, const RenameRulesPage());

      Finder chipsOf(String pk, String text) => find.descendant(
        of: find.byKey(ValueKey("rename-rule-row-" + pk)),
        matching: find.text(text),
      );
      for (String chip in [
        "All accounts",
        "Food",
        "Learned",
        "Matches 2",
        "Conflict",
      ]) {
        expect(chipsOf("fresh", chip), findsOneWidget, reason: chip);
      }
      for (String chip in [
        "Meridian Card",
        "Manual",
        "Matches 1",
        "Conflict",
      ]) {
        expect(chipsOf("express", chip), findsOneWidget, reason: chip);
      }

      // Off and declined rules wait in a collapsed section.
      expect(find.text("Off and Declined (2)"), findsOneWidget);
      expect(find.byKey(const ValueKey("rename-rule-row-zip")), findsNothing);
      await tapKey(tester, "rename-rules-off-header");
      for (String chip in ["From history", "Off", "Matches 2"]) {
        expect(chipsOf("zip", chip), findsOneWidget, reason: chip);
      }
      expect(chipsOf("trip", "Declined"), findsOneWidget);
      expect(
        find.byKey(const ValueKey("rename-rule-matches-trip")),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey("rename-rule-conflict-zip")),
        findsNothing,
      );

      // The search finds rules by the merchants they match.
      await tester.enterText(field("rename-rules-search"), "lakeside");
      await settle(tester);
      expect(
        find.byKey(const ValueKey("rename-rule-row-fresh")),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey("rename-rule-row-express")),
        findsNothing,
      );
      await tester.enterText(field("rename-rules-search"), "");
      await settle(tester);

      // The red chip opens the conflict page, and the choice raises the picked rule.
      await tapKey(tester, "rename-rule-conflict-fresh");
      expect(opened, hasLength(1));
      String picked = opened.single.loser.pk;
      expect(
        (await storedRules(
          tester,
          db,
        )).firstWhere((r) => r.merchantRenameRulePk == picked).priority,
        1,
      );
    },
  );

  testWidgets('a long press turns a rule off and deletes it after asking', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seedMerchants(tester, db);
    await seedRule(tester, db, "zip", "ZIPRIDE*", "ZipRide");
    await pumpExternalApp(tester, const RenameRulesPage());

    await tester.longPress(find.byKey(const ValueKey("rename-rule-row-zip")));
    await settle(tester);
    await tester.tap(find.text("Turn Off"));
    await finishWork(tester);
    expect((await storedRules(tester, db)).single.enabled, isFalse);
    expect(
      (await displayNames(tester, db))["ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL"],
      "Zipride",
    );
    expect(find.text("Off and Declined (1)"), findsOneWidget);
    expect(find.byKey(const ValueKey("rename-rule-row-zip")), findsNothing);

    await tapKey(tester, "rename-rules-off-header");
    await tester.longPress(find.byKey(const ValueKey("rename-rule-row-zip")));
    await settle(tester);
    expect(find.text("Turn On"), findsOneWidget);
    await tester.tap(find.text("Delete"));
    await settle(tester);
    expect(find.text("Delete Rule?"), findsOneWidget);
    expect(await storedRules(tester, db), hasLength(1));
    await tester.tap(find.text("Delete"));
    await finishWork(tester);
    expect(await storedRules(tester, db), isEmpty);
    expect(find.text("No rules yet. Tap + to add one."), findsOneWidget);
  });

  testWidgets(
    'every save offers to rename past titles, also one that changed nothing',
    (tester) async {
      phoneScreen(tester);
      FinanceDatabase db = await openTestDatabase(tester);
      await seedMerchants(tester, db);
      await seedTitle(tester, db, "t1", "Zipride*trip");
      await seedTitle(tester, db, "t2", "ZipRide to the airport");
      List<(String, bool)> reviews = [];
      RenameRuleScreens.pastTransactions =
          (context, {required rule, required data, saveFirst}) async {
            reviews.add((rule.pattern, saveFirst != null));
            return null;
          };
      await pumpExternalApp(tester, const RenameRulesPage());

      await tapKey(tester, "rename-rules-add");
      await type(tester, "rename-rule-pattern", "zipride*");
      await type(tester, "rename-rule-name", "ZipRide");
      await tapSave(tester);
      String offer = "Rule saved. Rename 1 past transaction too?";
      expect(find.text(offer), findsOneWidget);
      expect(find.text("Tap to review"), findsOneWidget);
      await tester.tap(find.text(offer));
      await finishWork(tester);
      expect(reviews, [("ZIPRIDE*", false)]);
      expect(snackbarQueue(), isEmpty);

      // Opening the rule and saving it unchanged offers it again.
      String pk = (await storedRules(tester, db)).single.merchantRenameRulePk;
      await tapKey(tester, "rename-rule-row-" + pk);
      expect(find.text("Edit Rule"), findsOneWidget);
      expect(
        find.text("1 title still looks like merchant text"),
        findsOneWidget,
      );
      await tapSave(tester);
      expect(snackbarQueue(), hasLength(1));
      await tester.tap(find.text(offer));
      await finishWork(tester);
      expect(reviews, hasLength(2));
      // The snackbar finishes sliding away before the widgets go.
      for (int i = 0; i < 4; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
    },
  );

  testWidgets('Apply to past transactions saves unsaved changes first', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seedMerchants(tester, db);
    await seedTitle(tester, db, "t1", "Zipride*trip");
    await seedRule(tester, db, "zip", "ZIPRIDE*", "ZipRide");
    List<bool> savedFirst = [];
    RenameRuleScreens.pastTransactions =
        (context, {required rule, required data, saveFirst}) async {
          if (saveFirst != null) savedFirst.add(await saveFirst());
          return null;
        };
    await openEditor(tester, rulePk: "zip");

    // Unchanged, the preview gets no save step.
    await tapKey(tester, "rename-rule-past");
    expect(savedFirst, isEmpty);

    await type(tester, "rename-rule-name", "Zip Ride");
    await tapKey(tester, "rename-rule-past");
    expect(savedFirst, [true]);
    expect((await storedRules(tester, db)).single.displayName, "Zip Ride");
  });

  testWidgets('no snackbar after a save when no past title qualifies', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seedMerchants(tester, db);
    await seedTitle(tester, db, "t1", "ZipRide to the airport");
    await seedRule(tester, db, "zip", "ZIPRIDE*", "ZipRide");
    await pumpExternalApp(tester, const RenameRulesPage());
    await tapKey(tester, "rename-rule-row-zip");
    expect(find.text("No past titles to rename"), findsOneWidget);
    await tapSave(tester);
    expect(find.text("ZIPRIDE* → ZipRide"), findsOneWidget);
    expect(snackbarQueue(), isEmpty);
  });

  testWidgets('the external account page opens its rules', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seedMerchants(tester, db);
    await seedRule(tester, db, "zip", "ZIPRIDE*", "ZipRide");
    await seedRule(
      tester,
      db,
      "express",
      "*EXPRESS*",
      "Express Fuel",
      accountPk: account.externalAccountPk,
    );
    await seedRule(
      tester,
      db,
      "trip",
      "*TRIP*",
      "Trip",
      origin: RenameRuleOrigin.declined,
      enabled: false,
    );
    await pumpExternalApp(
      tester,
      ExternalAccountPage(externalAccountPk: account.externalAccountPk),
    );
    await settleIo(tester, until: appears(find.byKey(const ValueKey("external-account-rename-rules"))));
    Finder row = find.byKey(const ValueKey("external-account-rename-rules"));
    expect(
      find.descendant(of: row, matching: find.text("Rename Rules")),
      findsOneWidget,
    );
    expect(
      find.descendant(of: row, matching: find.text("2 rules")),
      findsOneWidget,
    );
    await tester.tap(row);
    await settle(tester);
    expect(
      find.text("Rules for Meridian Card and for all accounts"),
      findsOneWidget,
    );
    expect(find.text("*EXPRESS* → Express Fuel"), findsOneWidget);
    expect(find.text("ZIPRIDE* → ZipRide"), findsOneWidget);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('Edit Data opens the names, tags and people, two per row at text scale $scale', (tester) async {
      phoneScreen(tester, width: 360);
      await openTestDatabase(tester);
      await pumpExternalApp(
        tester,
        Scaffold(body: ListView(children: const [EditDataGrid()])),
        textScale: scale,
      );
      expect(tester.takeException(), isNull);
      Rect at(String label) => tester.getRect(find.text(label));
      for ((String, String) row in [("Merchant Names", "Receipt Items"), ("Tags", "People")]) {
        expect(at(row.$1).right, lessThan(at(row.$2).left));
        expect(at(row.$1).center.dy, at(row.$2).center.dy);
      }
      expect(at("Goals").bottom, lessThan(at("Merchant Names").top));
      await tester.tap(find.text("Receipt Items"));
      await settle(tester);
      expect(find.byType(ItemRenameRulesPage), findsOneWidget);
    });
  }

  testWidgets('Edit Data in the sidebar of a wide layout has the names, tags and people too', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await openTestDatabase(tester);
    appStateSettings["expandedNavigationSidebar"] = true;
    await pumpExternalApp(tester, const Scaffold(body: SizedBox(width: 280, child: EditDataButtons(selectedIndex: 0))));
    await tester.tap(find.text("Edit Data"));
    await settle(tester);
    expect([for (var editor in otherDataEditors()) editor.page.runtimeType],
        [RenameRulesPage, ItemRenameRulesPage, EditTagsPage, EditPeoplePage]);
    for (String label in ["Merchant Names", "Receipt Items", "Tags", "People"]) {
      expect(find.text(label), findsOneWidget);
    }
    await tester.tap(find.text("Receipt Items"));
    await settle(tester);
    expect(find.byType(ItemRenameRulesPage), findsOneWidget);
  });

  testWidgets('the Edit Data sheet opens with all of its tiles on the screen', (tester) async {
    phoneScreen(tester, width: 360, height: 780);
    await openTestDatabase(tester);
    await pumpExternalApp(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(onPressed: () => openEditDataSheet(context), child: const Text("open")),
        ),
      ),
    );
    await tester.tap(find.text("open"));
    await settle(tester);
    expect(tester.getRect(find.text("People")).bottom, lessThan(780));
  });

  testWidgets('the list and the editor hold at large text', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await seedMerchants(tester, db);
    await seedRule(
      tester,
      db,
      "fresh",
      "FRESHMART*",
      "FreshMart Supermarkets Lakeside",
      origin: RenameRuleOrigin.learned,
      categoryPk: "food",
    );
    await seedRule(
      tester,
      db,
      "express",
      "*EXPRESS*",
      "Express Fuel",
      accountPk: account.externalAccountPk,
    );
    await pumpExternalApp(tester, const RenameRulesPage(), textScale: 2);
    expect(
      find.byKey(const ValueKey("rename-rule-conflict-fresh")),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    await tapKey(tester, "rename-rule-row-fresh");
    expect(find.text("Edit Rule"), findsOneWidget);
    await tapKey(tester, "rename-pattern-as-text");
    await type(tester, "rename-rule-pattern", "fr*");
    await tapSave(tester);
    expect(
      find.text("Too short to be safe. Use at least 3 letters or digits."),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}

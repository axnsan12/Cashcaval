import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/renameRules/editRenameRulePage.dart';
import 'package:budget/pages/renameRules/renamePastTransactionsPage.dart';
import 'package:budget/pages/renameRules/renameRuleConflictPage.dart';
import 'package:budget/pages/renameRules/renameRuleLabels.dart';
import 'package:budget/pages/renameRules/renameRuleTesterPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/merchantNames.dart';
import 'package:budget/struct/renameRuleService.dart';
import 'package:budget/struct/renameRuleTester.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:budget/widgets/balanceCheckCard.dart' show balanceDayText;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The rename rule screens of R3 and R5: the tester (RR-06), the conflict page (RR-07), renaming past
// transactions (RR-12) and the name's source on the external transaction detail (RR-09). Merchants,
// accounts and amounts are invented.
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

  RenameRule rule(
    String pk,
    String pattern,
    String name, {
    String? category,
    String? account,
    RenameRuleOrigin origin = RenameRuleOrigin.manual,
  }) => RenameRule(
    pk: pk,
    pattern: pattern,
    displayName: name,
    categoryFk: category,
    externalAccountFk: account,
    origin: origin,
    dateCreated: DateTime(2026, 11, 1),
  );

  // The text of every Text widget under `finder`, rich ones included.
  List<String> textsUnder(WidgetTester tester, Finder finder) => [
    for (Text text in tester.widgetList<Text>(
      find.descendant(of: finder, matching: find.byType(Text)),
    ))
      text.data ?? text.textSpan!.toPlainText(),
  ];

  // Adds an external account linked to Card with notification rows of the given texts, newest
  // last, and the categories Other and Transport.
  Future<ExternalAccount> seedExternal(
    WidgetTester tester,
    FinanceDatabase db,
    List<String> texts,
  ) => dbRun(tester, () async {
    for ((String, String) c in [("other", "Other"), ("transport", "Transport")]) {
      await db
          .into(db.categories)
          .insert(CategoriesCompanion.insert(categoryPk: Value(c.$1), name: c.$2, order: 0));
    }
    ExternalAccount account = await db.externalAccountsDao.createAccount(
      walletPk: "card",
      currency: "ron",
      name: "Northbank card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10, 1),
    );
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
          for (int i = 0; i < texts.length; i++)
            ParsedRow(
              eventDate: DateTime(2026, 11, 3 + i, 12),
              eventTimeKnown: true,
              amount: -10.0 - i,
              counterparty: texts[i],
              sourceId: "n:$i",
            ),
        ],
      ),
    );
    return account;
  });

  test('a pattern may wrap after each "*" and "." between two words', () {
    expect(
      wrappablePattern("VEL*LAKESIDE CENTRE*C5*"),
      "VEL*\u200BLAKESIDE CENTRE*\u200BC5*",
    );
    expect(wrappablePattern("PAYFLOW*GADGETHUB.RO*"), "PAYFLOW*\u200BGADGETHUB.\u200BRO*");
    for (String pattern in ["ZIPRIDE*", "*EXPRESS*", "ZIPRIDE *TRIP"]) {
      expect(wrappablePattern(pattern), pattern);
    }
  });

  group('the tester\'s pure parts', () {
    test('the matched parts of a key', () {
      expect(patternMatchRanges("ZIPRIDE*EATS*", "ZIPRIDE*EATS"), [(0, 7), (8, 12)]);
      expect(patternMatchRanges("*EXPRESS*", "FRESHMART EXPRESS"), [(10, 17)]);
      // A '?' in the key stands for a letter the bank couldn't encode.
      expect(patternMatchRanges("CAFE LUNA*", "CAF? LUNA"), [(0, 9)]);
      expect(patternMatchRanges("FRESHMART", "FRESHMART"), [(0, 9)]);
      expect(patternMatchRanges("ZIPRIDE*", "FRESHMART"), isNull);
    });

    test('the words normalising drops, with what they looked like', () {
      List<String> dropped(String text) => [
        for (DroppedToken token in droppedMerchantTokens(text, normalizeMerchant(text)))
          "${token.text}:${token.kind.name}",
      ];
      expect(dropped("ZipRide*Eats 2611"), ["2611:number"]);
      expect(dropped("ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL"), [
        "HELP.ZIPRIDE.COM:webAddress",
        "NL:countryCode",
      ]);
      expect(dropped("EPOS 03/11/2026 CAFE LUNA"), ["EPOS:paymentWord", "03/11/2026:date"]);
      expect(dropped("CAFE LUNA"), isEmpty);
    });

    test('the verdict names the winner and why each other rule loses', () {
      RenameRule zip = rule("zip", "ZIPRIDE*", "ZipRide");
      RenameRule eats = rule("eats", "ZIPRIDE*EATS*", "ZipRide Eats");
      RenameRule elsewhere = rule("else", "*EATS*", "Eats", account: "other");
      RenameRule off = RenameRule(
        pk: "off",
        pattern: "ZIP*",
        displayName: "Zip",
        enabled: false,
        dateCreated: DateTime(2026),
      );
      RenameRuleVerdict verdict = testRenameRules("ZIPRIDE*EATS", null, [
        zip,
        eats,
        elsewhere,
        off,
      ]);
      expect(verdict.winner, eats);
      expect(
        [
          for (RenameRuleLoss loss in verdict.losers)
            "${loss.rule.pk}:${loss.reason.name}:${loss.step?.name}",
        ],
        ["zip:order:specificity", "else:otherAccount:null", "off:off:null"],
      );
      // On its own account, a limited rule comes before global ones (§6.3 step 2).
      RenameRuleVerdict onOther = testRenameRules("ZIPRIDE*EATS", "other", [zip, eats, elsewhere]);
      expect(onOther.winner, elsewhere);
      expect(
        [for (RenameRuleLoss loss in onOther.losers) loss.step],
        [RenameRuleOrderStep.account, RenameRuleOrderStep.account],
      );
      expect(testRenameRules("TECHNOVA SRL", null, [zip]).winner, isNull);
    });
  });

  group('the tester (RR-06)', () {
    RenameRule zip = rule("r1", "ZIPRIDE*", "ZipRide");
    RenameRule eats = rule("r2", "ZIPRIDE*EATS*", "ZipRide Eats");
    RenameRule elsewhere = rule("r3", "*EATS*", "Eats", account: "other-account");
    RenameRuleData data = RenameRuleData(
      rules: [eats, elsewhere],
      merchants: const [
        RenameMerchant(
          key: "ZIPRIDE *TRIP",
          counterparty: "ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL",
          displayName: "Zipride",
          rows: 14,
          accountPks: {"acc"},
        ),
        RenameMerchant(
          key: "ZIPRIDE*EATS",
          counterparty: "ZipRide*Eats 2611",
          displayName: "ZipRide Eats",
          rows: 3,
          accountPks: {"acc"},
        ),
      ],
      titles: const [],
      walletOfAccount: const {"acc": "card"},
      locationTokens: const {"LAKESIDE"},
    );

    Future<void> openTester(WidgetTester tester, {double textScale = 1}) => pumpAndOpen(
      tester,
      (context) => openRenameRuleTester(context, rule: zip, data: data),
      textScale: textScale,
    );

    Future<void> typeText(WidgetTester tester, String text) async {
      await tester.enterText(
        find.descendant(
          of: find.byKey(const ValueKey("rename-tester-text")),
          matching: find.byType(EditableText),
        ),
        text,
      );
      await settle(tester);
    }

    // The highlighted parts of the merchant key.
    List<String> highlighted(WidgetTester tester) {
      Text key = tester.widget<Text>(find.byKey(const ValueKey("rename-tester-key")));
      return [
        for (InlineSpan span in (key.textSpan! as TextSpan).children!)
          if (span is TextSpan && span.style?.backgroundColor != null) span.text!,
      ];
    }

    testWidgets('shows the key, the winner, the losing rules and the merchants', (tester) async {
      phoneScreen(tester);
      FinanceDatabase db = await openTestDatabase(tester);
      await seedExternal(tester, db, ["ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL", "TECHNOVA SRL 0091"]);
      await openTester(tester);
      expect(find.text("Test Rule"), findsOneWidget);

      // It starts with the newest recent text the rule matches.
      expect(find.text("ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL"), findsOneWidget);
      expect(find.text("ZIPRIDE *TRIP"), findsOneWidget);
      expect(highlighted(tester), ["ZIPRIDE"]);
      expect(
        find.text("Dropped: HELP.ZIPRIDE.COM (a web address), NL (a country code)"),
        findsOneWidget,
      );
      expect(find.text("Result: ZipRide, from ZIPRIDE*"), findsOneWidget);
      expect(find.text("This rule wins."), findsOneWidget);

      // Your merchants: what the rule does to each one it matches.
      Finder trip = find.byKey(const ValueKey("rename-tester-merchant-ZIPRIDE *TRIP"));
      expect(textsUnder(tester, trip), [
        "ZIPRIDE *TRIP · 14 rows",
        "now Zipride → will be ZipRide",
      ]);
      Finder eatsRow = find.byKey(const ValueKey("rename-tester-merchant-ZIPRIDE*EATS"));
      expect(textsUnder(tester, eatsRow), [
        "ZIPRIDE*EATS · 3 rows",
        "stays ZipRide Eats: rule ZIPRIDE*EATS* wins",
      ]);

      // A text that a more specific rule names.
      await typeText(tester, "ZipRide*Eats 2611");
      expect(find.text("ZIPRIDE*EATS"), findsOneWidget);
      expect(highlighted(tester), ["ZIPRIDE"]);
      expect(find.text("Dropped: 2611 (a number)"), findsOneWidget);
      expect(find.text("Result: ZipRide Eats, from ZIPRIDE*EATS*"), findsOneWidget);
      expect(find.text("This rule wins."), findsNothing);
      expect(
        find.text(
          "This rule, ZIPRIDE*, also matches but loses: less specific (7 characters against 11).",
        ),
        findsOneWidget,
      );
      expect(
        find.text("*EATS* → Eats also matches but loses: limited to another account."),
        findsOneWidget,
      );

      // A recent text that no rule names shows the fallback name.
      await tester.tap(find.byKey(const ValueKey("rename-tester-recent")));
      await settle(tester);
      expect(find.text("Recent Merchant Texts"), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey("rename-tester-recent-TECHNOVA SRL 0091")));
      await settle(tester);
      expect(find.text("TECHNOVA SRL"), findsOneWidget);
      expect(find.text("No rule matches: Cashcaval shows Technova"), findsOneWidget);
      expect(find.text("ZIPRIDE* doesn't match this key."), findsOneWidget);
    });

    testWidgets('tests a text as the bank rows have it, with a place at its end', (tester) async {
      phoneScreen(tester);
      await openTestDatabase(tester);
      RenameRule toll = RenameRule(
        pk: "toll",
        pattern: normalizePattern("ref:t*lakeside"),
        displayName: "Toll",
        dateCreated: DateTime(2026),
      );
      const String text = "REF:T/15DEC26 LAKESIDE";
      RenameRuleData withPlace = RenameRuleData(
        rules: const [],
        merchants: [
          RenameMerchant(key: normalizeMerchant(text), counterparty: text, rows: 1, accountPks: const {"acc"}),
        ],
        titles: const [],
        walletOfAccount: const {"acc": "card"},
        locationTokens: const {"LAKESIDE"},
      );
      await pumpAndOpen(
        tester,
        (context) => openRenameRuleTester(context, rule: toll, data: withPlace),
      );
      await typeText(tester, text);
      expect(find.text("REF T/15DEC26 LAKESIDE"), findsOneWidget);
      expect(find.text("Result: Toll, from REF T*LAKESIDE"), findsOneWidget);
    });

    testWidgets('holds at twice the text size on a narrow phone', (tester) async {
      phoneScreen(tester, width: 360, height: 2400);
      await openTestDatabase(tester);
      await openTester(tester, textScale: 2);
      await typeText(tester, "ZipRide*Eats 2611");
      expect(tester.takeException(), isNull);
      expect(find.text("Result: ZipRide Eats, from ZIPRIDE*EATS*"), findsOneWidget);
      expect(find.text("Your Merchants"), findsOneWidget);
    });
  });

  group('the conflict page (RR-07)', () {
    testWidgets('shows both rules and why one wins, and returns each choice', (tester) async {
      phoneScreen(tester);
      FinanceDatabase db = await openTestDatabase(tester);
      ExternalAccount account = await seedExternal(tester, db, []);
      RenameRule fresh = rule("fresh", "FRESHMART*", "FreshMart", origin: RenameRuleOrigin.learned);
      RenameRule express = rule(
        "express",
        "*EXPRESS*",
        "Express Fuel",
        account: account.externalAccountPk,
      );
      RenameRuleConflict conflict = RenameRuleConflict(
        winner: fresh,
        loser: express,
        keys: const ["FRESHMART EXPRESS"],
        reason: RenameRuleOrderStep.specificity,
      );
      RenameRuleData data = RenameRuleData(
        rules: [fresh, express],
        merchants: const [
          RenameMerchant(
            key: "FRESHMART EXPRESS",
            displayName: "FreshMart",
            rows: 6,
            accountPks: {},
          ),
        ],
        titles: const [],
        walletOfAccount: const {},
      );

      List<RenameConflictChoice?> choices = [];
      Future<void> open({bool beforeSave = false}) => pumpAndOpen(
        tester,
        (context) async => choices.add(
          await openRenameRuleConflict(
            context,
            conflict: conflict,
            data: data,
            beforeSave: beforeSave,
          ),
        ),
      );

      await open();
      expect(find.text("Rule Conflict"), findsOneWidget);
      expect(find.text("2 rules name FRESHMART EXPRESS differently"), findsOneWidget);
      expect(find.byKey(const ValueKey("rename-conflict-not-saved")), findsNothing);
      Finder winner = find.byKey(const ValueKey("rename-conflict-winner"));
      expect(textsUnder(tester, winner), [
        "FRESHMART* → FreshMart",
        "wins today",
        "All accounts · Learned",
      ]);
      Finder loser = find.byKey(const ValueKey("rename-conflict-loser"));
      expect(textsUnder(tester, loser), ["*EXPRESS* → Express Fuel", "Card · Manual"]);
      expect(
        find.text(
          "FreshMart wins because its pattern is longer. "
          "Neither rule is a narrower version of the other.",
        ),
        findsOneWidget,
      );
      expect(find.text("Merchants Both Match (1)"), findsOneWidget);
      expect(find.text("FRESHMART EXPRESS · 6 rows"), findsOneWidget);
      expect(find.text("Use FreshMart for These"), findsOneWidget);
      expect(find.text("Use Express Fuel for These"), findsOneWidget);
      expect(find.text("Edit FRESHMART*"), findsOneWidget);
      expect(find.text("Edit *EXPRESS*"), findsOneWidget);

      Map<String, RenameConflictChoice> buttons = {
        "rename-conflict-use-winner": RenameConflictChoice.useWinner,
        "rename-conflict-use-loser": RenameConflictChoice.useLoser,
        "rename-conflict-edit-winner": RenameConflictChoice.editWinner,
        "rename-conflict-edit-loser": RenameConflictChoice.editLoser,
      };
      for (MapEntry<String, RenameConflictChoice> button in buttons.entries) {
        if (choices.isNotEmpty) await open();
        await tester.tap(find.byKey(ValueKey(button.key)));
        await settle(tester);
        expect(choices.last, button.value);
        expect(find.text("Rule Conflict"), findsNothing);
      }

      // Before a save, the page says the rule isn't saved yet.
      await open(beforeSave: true);
      expect(find.byKey(const ValueKey("rename-conflict-not-saved")), findsOneWidget);
    });
  });

  group('renaming past transactions (RR-12)', () {
    late FinanceDatabase db;

    Future<RenameRuleData> seedPast(WidgetTester tester) async {
      db = await openTestDatabase(tester);
      await seedExternal(tester, db, ["ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL"]);
      return dbRun(tester, () async {
        Future<void> add(
          String pk,
          String title,
          String category,
          DateTime date,
          double amount, {
          String wallet = "card",
        }) => db
            .into(db.transactions)
            .insert(
              TransactionsCompanion.insert(
                transactionPk: Value(pk),
                name: title,
                amount: amount,
                note: "",
                categoryFk: category,
                walletFk: Value(wallet),
                dateCreated: Value(date),
              ),
            );
        await add("t1", "Zipride*trip", "other", DateTime(2026, 11, 1), -19.8);
        await add("t2", "Zipride*trip", "transport", DateTime(2026, 10, 27), -23.1);
        await add("t3", "ZipRide to the airport", "other", DateTime(2026, 10, 20), -131.25);
        await add("t4", "zipride", "other", DateTime(2026, 10, 19), -14.6, wallet: "cash");
        return loadRenameRuleData(db);
      });
    }

    Future<Map<String, Transaction>> stored(WidgetTester tester) => dbRun(
      tester,
      () async => {
        for (Transaction t in await db.select(db.transactions).get()) t.transactionPk: t,
      },
    );

    // With its year once that is over.
    String day(int month, int day) => balanceDayText(DateTime(2026, month, day));

    Finder row(String pk) => find.byKey(ValueKey("rename-past-row-" + pk));

    RenameRule zip({String? category}) => rule("r1", "ZIPRIDE*", "ZipRide", category: category);

    testWidgets('renames the ticked raw titles and their category, and Undo restores them', (
      tester,
    ) async {
      phoneScreen(tester);
      RenameRuleData data = await seedPast(tester);
      PastRename? renamed;
      await pumpAndOpen(
        tester,
        (context) async => renamed = await openRenamePastTransactions(
          context,
          rule: zip(category: "transport"),
          data: data,
        ),
      );
      expect(find.text("Past Transactions"), findsOneWidget);
      expect(textsUnder(tester, find.byKey(const ValueKey("rename-past-rule"))), [
        "ZIPRIDE* → ZipRide",
        "All accounts",
        '3 past titles still look like merchant text. Each ticked one becomes "ZipRide" in Transport.',
      ]);
      // Only raw-looking titles are listed, newest first.
      expect(row("t1"), findsOneWidget);
      expect(row("t2"), findsOneWidget);
      expect(row("t4"), findsOneWidget);
      expect(row("t3"), findsNothing);
      expect(tester.getTopLeft(row("t1")).dy, lessThan(tester.getTopLeft(row("t2")).dy));
      List<String> first = textsUnder(tester, row("t1"));
      expect(first.sublist(0, 2), [
        "Zipride*trip",
        "${day(11, 1)} · Card · Other → Transport",
      ]);
      expect(first.last, allOf(startsWith("−"), contains("19.80")));
      expect(textsUnder(tester, row("t2"))[1], "${day(10, 27)} · Card");
      expect(textsUnder(tester, row("t4"))[1], "${day(10, 19)} · Cash · Other → Transport");
      expect(
        find.text('Titles you wrote yourself, such as "ZipRide to the airport", are never listed.'),
        findsOneWidget,
      );
      expect(find.text("Rename 3"), findsOneWidget);

      // Unticking a row keeps its title.
      await tester.tap(row("t2"));
      await settle(tester);
      expect(find.text("Rename 2"), findsOneWidget);
      await tester.tap(find.text("Rename 2"));
      await settle(tester);
      expect(renamed?.count, 2);
      expect(find.text("Past Transactions"), findsNothing);
      Map<String, Transaction> after = await stored(tester);
      expect([after["t1"]!.name, after["t1"]!.categoryFk], ["ZipRide", "transport"]);
      expect([after["t2"]!.name, after["t2"]!.categoryFk], ["Zipride*trip", "transport"]);
      expect([after["t3"]!.name, after["t3"]!.categoryFk], ["ZipRide to the airport", "other"]);
      expect([after["t4"]!.name, after["t4"]!.categoryFk], ["ZipRide", "transport"]);

      // Undo, from the snackbar, restores titles and categories.
      expect(find.text("Renamed 2 transactions"), findsOneWidget);
      await tester.tap(find.text("Renamed 2 transactions"));
      await settle(tester);
      Map<String, Transaction> undone = await stored(tester);
      expect([undone["t1"]!.name, undone["t1"]!.categoryFk], ["Zipride*trip", "other"]);
      expect([undone["t4"]!.name, undone["t4"]!.categoryFk], ["zipride", "other"]);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    });

    testWidgets('a rule without a category leaves the categories alone', (tester) async {
      phoneScreen(tester);
      RenameRuleData data = await seedPast(tester);
      await pumpAndOpen(
        tester,
        (context) => openRenamePastTransactions(context, rule: zip(), data: data),
      );
      expect(
        find.text(
          '3 past titles still look like merchant text. Each ticked one becomes "ZipRide".',
        ),
        findsOneWidget,
      );
      expect(textsUnder(tester, row("t1"))[1], "${day(11, 1)} · Card");
      await tester.tap(find.text("Rename 3"));
      await settle(tester);
      Map<String, Transaction> after = await stored(tester);
      expect([after["t1"]!.name, after["t1"]!.categoryFk], ["ZipRide", "other"]);
      expect([after["t2"]!.name, after["t2"]!.categoryFk], ["ZipRide", "transport"]);
      expect([after["t4"]!.name, after["t4"]!.categoryFk], ["ZipRide", "other"]);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    });

    testWidgets('Save and Rename saves first and stops when the save fails', (tester) async {
      phoneScreen(tester);
      RenameRuleData data = await seedPast(tester);
      bool saveWorks = false;
      List<String> titleAtSave = [];
      PastRename? renamed;
      await pumpAndOpen(
        tester,
        (context) async => renamed = await openRenamePastTransactions(
          context,
          rule: zip(),
          data: data,
          saveFirst: () async {
            titleAtSave.add((await db.getTransactionFromPk("t1")).name);
            return saveWorks;
          },
        ),
      );
      expect(find.text("Save and Rename 3"), findsOneWidget);
      await tester.tap(find.text("Save and Rename 3"));
      await settle(tester);
      expect(titleAtSave, ["Zipride*trip"]);
      expect(find.text("Past Transactions"), findsOneWidget);
      expect((await stored(tester))["t1"]!.name, "Zipride*trip");

      saveWorks = true;
      await tester.tap(find.text("Save and Rename 3"));
      await settle(tester);
      expect(titleAtSave, ["Zipride*trip", "Zipride*trip"]);
      expect(renamed?.count, 3);
      expect((await stored(tester))["t1"]!.name, "ZipRide");
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    });

    testWidgets('holds at twice the text size on a narrow phone', (tester) async {
      phoneScreen(tester, width: 360, height: 2400);
      RenameRuleData data = await seedPast(tester);
      await pumpAndOpen(
        tester,
        (context) => openRenamePastTransactions(
          context,
          rule: zip(category: "transport"),
          data: data,
        ),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
      List<double> rightEdges = [
        for (Element e in find.byKey(const ValueKey("rename-past-amount")).evaluate())
          tester.getTopRight(find.byElementPredicate((other) => other == e)).dx,
      ];
      expect(rightEdges, hasLength(3));
      for (double edge in rightEdges) {
        expect(edge, closeTo(rightEdges.first, 0.5));
      }
      expect(rightEdges.first, greaterThan(300));
      // The buttons stack, the main one on top.
      expect(
        tester.getTopLeft(find.text("Rename 3")).dy,
        lessThan(tester.getTopLeft(find.text("Cancel")).dy),
      );
    });
  });

  group('the name\'s source on the external transaction detail (RR-09)', () {
    // Adds ZipRide, named by a rule, and Technova, named from its merchant text, and opens the
    // detail of `pk`.
    Future<void> openDetail(
      WidgetTester tester,
      String pk, {
      String pattern = "ZIPRIDE*",
    }) async {
      phoneScreen(tester);
      FinanceDatabase db = await openTestDatabase(tester);
      ExternalAccount account = await seedExternal(tester, db, []);
      await dbRun(tester, () async {
        await db
            .into(db.merchantRenameRules)
            .insert(
              MerchantRenameRulesCompanion.insert(
                merchantRenameRulePk: const Value("rule-zip"),
                pattern: pattern,
                displayName: "ZipRide",
                origin: RenameRuleOrigin.manual,
              ),
            );
        Future<void> add(String pk, String raw, String key, String name, String? rulePk) => db
            .into(db.externalTransactions)
            .insert(
              ExternalTransactionsCompanion.insert(
                externalTransactionPk: pk,
                externalAccountFk: account.externalAccountPk,
                status: ExternalRowStatus.booked,
                eventDate: DateTime(2026, 11, 13),
                amount: const Value(-23.4),
                counterparty: Value(raw),
                merchantKey: Value(key),
                displayName: Value(name),
                renameRuleFk: Value(rulePk),
                sourceKinds: 1 << ExternalSourceKind.notification.index,
                primaryRowFk: pk + "-row",
                dateCreated: DateTime(2026, 11, 13),
              ),
            );
        await add(
          "e-zip",
          "ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL",
          "ZIPRIDE *TRIP",
          "ZipRide",
          "rule-zip",
        );
        await add("e-tech", "TECHNOVA SRL 0091", "TECHNOVA SRL", "Technova", null);
      });
      await pumpAndOpen(
        tester,
        (context) => pushRoute(context, ExternalTransactionPage(externalTransactionPk: pk)),
      );
    }

    testWidgets('a renamed merchant shows its rule, and Edit Rule opens it', (tester) async {
      await openDetail(tester, "e-zip");
      Finder line = find.byKey(const ValueKey("external-merged-rule"));
      expect(textsUnder(tester, line), ["Renamed by rule ZIPRIDE* → ZipRide", "Edit Rule"]);
      expect(find.text("ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL"), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey("external-rule-edit")));
      await settle(tester);
      EditRenameRulePage edit = tester.widget(find.byType(EditRenameRulePage));
      expect(edit.rulePk, "rule-zip");
    });

    testWidgets('the rule\'s pattern may wrap between its words', (tester) async {
      await openDetail(tester, "e-zip", pattern: "ZIPRIDE*TRIP*");
      Finder line = find.byKey(const ValueKey("external-merged-rule"));
      expect(textsUnder(tester, line), [
        "Renamed by rule ZIPRIDE*\u200BTRIP* → ZipRide",
        "Edit Rule",
      ]);
    });

    testWidgets('a merchant without a rule shows its text, and Add a Rule opens a new rule', (
      tester,
    ) async {
      await openDetail(tester, "e-tech");
      Finder line = find.byKey(const ValueKey("external-merged-rule"));
      expect(textsUnder(tester, line), ["Name from merchant text TECHNOVA SRL 0091", "Add a Rule"]);
      // The raw text shows once, in that line.
      expect(find.text("TECHNOVA SRL 0091"), findsNothing);
      await tester.tap(find.byKey(const ValueKey("external-rule-add")));
      await settle(tester);
      EditRenameRulePage edit = tester.widget(find.byType(EditRenameRulePage));
      expect(edit.rulePk, isNull);
      expect(edit.initialPattern, "TECHNOVA*");
      expect(edit.initialName, "Technova");
      expect(edit.externalAccountPk, isNull);
      expect(edit.examples, ["TECHNOVA SRL 0091"]);

      // The save offers to rename past titles here too.
      await dbRun(
        tester,
        () => global.database
            .into(global.database.transactions)
            .insert(
              TransactionsCompanion.insert(
                transactionPk: const Value("past"),
                name: "TECHNOVA SRL 0091",
                amount: -23.4,
                note: "",
                categoryFk: "other",
                walletFk: const Value("card"),
              ),
            ),
      );
      Navigator.of(tester.element(find.byType(EditRenameRulePage))).pop();
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey("external-rule-add")));
      await settle(tester);
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey("rename-rule-save")),
          matching: find.text("Save"),
        ),
      );
      await settle(tester, rounds: 30);
      expect(find.byType(EditRenameRulePage), findsNothing);
      expect(find.text("Rule saved. Rename 1 past transaction too?"), findsOneWidget);
      await dismissSnackbars(tester);
    });
  });
}

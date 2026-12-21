import 'package:budget/database/tables.dart';
import 'package:budget/pages/renameRules/historySuggestionsPage.dart';
import 'package:budget/pages/renameRules/renameRulesPage.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/renameRulePromptStore.dart';
import 'package:budget/struct/renameRuleService.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// Suggestions from history (R6): the links they read, example 5 of the plan, the cases that
// suggest nothing, the suggested rules page (RR-08), its row on the rule list (RR-01) and the
// review queue's one-time card. Merchants, people and amounts are invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  const String gadgetKey = "PAYFLOW*GADGETHUB.RO";
  const String streamText = "STREAMBOX.COM AMSTERDAM";

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    await global.sharedPreferences.clear();
  });

  // Imports rows of Meridian Card, one external transaction per row, and creates a Cashcaval
  // transaction from each with the given title. `merchants` maps a counterparty to the titles of its
  // rows; a counterparty in `transfers` is a transfer.
  Future<ExternalAccount> seedLinks(
    FinanceDatabase db,
    Map<String, List<String>> merchants, {
    Set<String> transfers = const {},
    ExternalAccount? account,
  }) async {
    ExternalAccount linked = account ?? (await seedCardAccount(db)).$1;
    ExternalSource source = await db.externalAccountsDao.sourceOfKind(
      linked.externalAccountPk,
      ExternalSourceKind.notification,
      label: "Notifications",
    );
    List<ParsedRow> rows = [];
    int day = 0;
    for (MapEntry<String, List<String>> merchant in merchants.entries) {
      for (int i = 0; i < merchant.value.length; i++) {
        day++;
        rows.add(
          ParsedRow(
            eventDate: DateTime(2026, 10, 1).add(Duration(days: day)),
            eventTimeKnown: true,
            amount: -10.0 - day,
            counterparty: merchant.key,
            kindHint: transfers.contains(merchant.key) ? "transfer" : "card",
            sourceId: "n:$day:${merchant.key}",
          ),
        );
      }
    }
    await ExternalImporter(db).apply(
      ExternalImportRequest(
        accountPk: linked.externalAccountPk,
        sourcePk: source.externalSourcePk,
        rows: rows,
      ),
    );
    List<ExternalTransaction> externals = await (db.select(db.externalTransactions)
          ..orderBy([(x) => OrderingTerm.asc(x.eventDate)]))
        .get();
    for (MapEntry<String, List<String>> merchant in merchants.entries) {
      List<ExternalTransaction> own = [
        for (ExternalTransaction x in externals)
          if (x.counterparty == merchant.key) x,
      ];
      for (int i = 0; i < merchant.value.length; i++) {
        String pk = "${merchant.key}-$i";
        await db
            .into(db.transactions)
            .insert(
              TransactionsCompanion.insert(
                transactionPk: Value(pk),
                name: merchant.value[i],
                amount: own[i].amount!,
                note: "",
                categoryFk: "food",
                walletFk: const Value("card"),
                dateCreated: Value(own[i].eventDate),
              ),
            );
        await recordCreated(
          db,
          own[i].externalTransactionPk,
          CashcavalEntryRef(transactionPk: pk),
          rerun: false,
        );
      }
    }
    return linked;
  }

  // Example 5 of the plan, a subscription named the same way 4 times, and a café linked twice.
  Future<void> seedHistory(FinanceDatabase db) => seedLinks(
    db,
    {
      gadgetKey: [...List.filled(8, "GadgetHub"), "Phone case"],
      "TUDOR SAVA": ["Pizza", "Cinema", "Rent share", "Fuel", "Pizza", "Concert"],
      streamText: List.filled(4, "Streambox"),
      "CAFE LUNA SRL": ["Café Luna", "Café Luna"],
    },
    transfers: {"TUDOR SAVA"},
  );

  group('suggestions', () {
    late FinanceDatabase db;

    setUp(() async {
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      for (String w in ["card", "cash"]) {
        await db
            .into(db.wallets)
            .insert(
              WalletsCompanion.insert(
                walletPk: Value(w),
                name: w,
                order: 0,
                currency: const Value("ron"),
              ),
            );
      }
      await db
          .into(db.categories)
          .insert(
            CategoriesCompanion.insert(
              categoryPk: const Value("food"),
              name: "Food",
              order: 0,
            ),
          );
    });
    tearDown(() => db.close());

    test('the links carry the entry title, the merchant text and the kind hint', () async {
      await seedHistory(db);
      List<RenameLink> links = await loadRenameLinks(db);
      expect(links, hasLength(21));
      RenameLink gadget = links.firstWhere((l) => l.link.key == gadgetKey);
      expect(gadget.entryKey, startsWith("t:"));
      expect(gadget.link.title, "GadgetHub");
      expect(gadget.link.counterparty, gadgetKey);
      expect(gadget.link.displayName, "Gadgethub.ro");
      expect(gadget.link.kindHint, "card");
      expect(
        links.firstWhere((l) => l.link.key == "TUDOR SAVA").link.kindHint,
        "transfer",
      );
      expect(await loadRenameLinks(db, merchantKey: "CAFE LUNA SRL"), hasLength(2));
    });

    test('a composite linked to a bank row counts by its name', () async {
      ExternalAccount account = await seedLinks(db, {gadgetKey: ["GadgetHub"]});
      await seedLinks(db, {"TECHNOVA SRL 0091": []}, account: account);
      ExternalTransaction x = (await db.select(db.externalTransactions).get()).single;
      await db
          .into(db.compositeTransactions)
          .insert(
            CompositeTransactionsCompanion.insert(
              compositePk: const Value("order"),
              name: "GadgetHub order",
            ),
          );
      await db
          .into(db.transactions)
          .insert(
            TransactionsCompanion.insert(
              transactionPk: const Value("item"),
              name: "Phone case",
              amount: x.amount!,
              note: "",
              categoryFk: "food",
              compositeFk: const Value("order"),
            ),
          );
      await recordCreated(
        db,
        x.externalTransactionPk,
        const CashcavalEntryRef(compositePk: "order"),
        rerun: false,
      );
      RenameLink link = (await loadRenameLinks(db)).single;
      expect(link.entryKey, "c:order");
      expect(link.link.title, "GadgetHub order");
    });

    test('example 5: GadgetHub is suggested, Tudor Sava and links below 3 are not', () async {
      await seedHistory(db);
      List<HistorySuggestion> suggestions = await loadHistorySuggestions(db);
      expect(
        [for (HistorySuggestion s in suggestions) (s.key, s.pattern, s.displayName, s.count, s.total)],
        [
          (gadgetKey, "*GADGETHUB*", "GadgetHub", 8, 9),
          ("STREAMBOX.COM AMSTERDAM", "STREAMBOX*", "Streambox", 4, 4),
        ],
      );
    });

    test('a person is never suggested, even when one name holds every link', () async {
      await seedLinks(
        db,
        {
          "MARA POPA": List.filled(4, "Rent"),
          "ALEX DOBRE": List.filled(3, "Football"),
        },
        transfers: {"MARA POPA"},
      );
      List<HistorySuggestion> suggestions = await loadHistorySuggestions(db);
      // ALEX DOBRE is no transfer, so only the transfer to MARA POPA looks like a person.
      expect([for (HistorySuggestion s in suggestions) s.key], ["ALEX DOBRE"]);
    });

    test('keys that a rule or a declined rule covers are not suggested', () async {
      await seedHistory(db);
      await saveRenameRule(
        db,
        MerchantRenameRulesCompanion.insert(
          pattern: "*GADGETHUB*",
          displayName: "Gadget Hub",
          origin: RenameRuleOrigin.manual,
        ),
      );
      await declineRenamePattern(db, pattern: "STREAMBOX*", name: "Streambox");
      expect(await loadHistorySuggestions(db), isEmpty);
    });
  });

  // Lets the app's database work finish: saving rules refreshes display names over many queries.
  Future<void> finishWork(WidgetTester tester) async {
    for (int i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(ValueKey(key)));
    await finishWork(tester);
  }

  Future<List<MerchantRenameRule>> storedRules(
    WidgetTester tester,
    FinanceDatabase db,
  ) => dbRun(tester, () => db.externalAccountsDao.getRules());

  Future<void> drainSnackbars(WidgetTester tester) async {
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
  }

  testWidgets('Add saves a rule from history and Dismiss a declined rule', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () => seedHistory(db));
    await pumpExternalApp(tester, const HistorySuggestionsPage());
    await finishWork(tester);
    expect(find.text("Suggested Rules"), findsOneWidget);
    expect(find.text("Merchants you named the same way at least 3 times."), findsOneWidget);
    expect(find.text("*GADGETHUB* → GadgetHub"), findsOneWidget);
    expect(find.text("8 of 9 named this way · from PAYFLOW*GADGETHUB.RO"), findsOneWidget);
    expect(find.text("STREAMBOX* → Streambox"), findsOneWidget);
    expect(find.text("Add All 2"), findsOneWidget);
    expect(
      find.text("Transfers to people aren't suggested: you name them by what they were for."),
      findsOneWidget,
    );

    await tapKey(tester, "rename-history-add-" + gadgetKey);
    MerchantRenameRule rule = (await storedRules(tester, db)).single;
    expect(rule.pattern, "*GADGETHUB*");
    expect(rule.displayName, "GadgetHub");
    expect(rule.origin, RenameRuleOrigin.fromHistory);
    expect(rule.enabled, isTrue);
    expect(rule.examples, [gadgetKey]);
    List<ExternalTransaction> gadgets = await dbRun(
      tester,
      () => (db.select(db.externalTransactions)
            ..where((x) => x.merchantKey.equals(gadgetKey)))
          .get(),
    );
    expect({for (ExternalTransaction x in gadgets) x.displayName}, {"GadgetHub"});
    expect(find.text("*GADGETHUB* → GadgetHub"), findsNothing);
    expect(find.text("Add All 2"), findsNothing);

    await tapKey(tester, "rename-history-dismiss-" + streamText);
    MerchantRenameRule declined = (await storedRules(tester, db))
        .firstWhere((r) => r.pattern == "STREAMBOX*");
    expect(declined.origin, RenameRuleOrigin.declined);
    expect(declined.enabled, isFalse);
    expect(declined.displayName, "Streambox");
    expect(find.text("STREAMBOX* → Streambox"), findsNothing);
    expect(
      find.text(
        "No suggestions right now. Cashcaval suggests a rule once you've named a merchant the same "
        "way at least 3 times.",
      ),
      findsOneWidget,
    );
  });

  testWidgets('Add All adds every suggestion shown', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () => seedHistory(db));
    await pumpExternalApp(tester, const HistorySuggestionsPage());
    await finishWork(tester);
    await tapKey(tester, "rename-history-add-all");
    List<MerchantRenameRule> rules = await storedRules(tester, db);
    expect(
      {for (MerchantRenameRule r in rules) (r.pattern, r.displayName, r.origin)},
      {
        ("*GADGETHUB*", "GadgetHub", RenameRuleOrigin.fromHistory),
        ("STREAMBOX*", "Streambox", RenameRuleOrigin.fromHistory),
      },
    );
    expect(find.text("Added 2 rules"), findsOneWidget);
    await drainSnackbars(tester);
  });

  testWidgets('the rule list shows the suggestions row, which opens the page', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () => seedHistory(db));
    await pumpExternalApp(tester, const RenameRulesPage());
    await finishWork(tester);
    expect(find.text("2 suggested from your history"), findsOneWidget);
    expect(find.text("Merchants you already name the same way"), findsOneWidget);
    await tapKey(tester, "rename-rules-suggestions");
    expect(find.text("Suggested Rules"), findsOneWidget);
    await tapKey(tester, "rename-history-add-" + gadgetKey);
    navigatorKey.currentState!.pop();
    await finishWork(tester);
    expect(find.text("1 suggested from your history"), findsOneWidget);
    expect(find.text("*GADGETHUB* → GadgetHub"), findsOneWidget);
  });

  testWidgets('the review queue card shows once per device', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () => seedHistory(db));
    Widget queue() => Scaffold(body: ListView(children: [HistorySuggestionsCard()]));

    // Below the links it waits for, it shows nothing and records nothing.
    await pumpExternalApp(
      tester,
      Scaffold(body: ListView(children: [HistorySuggestionsCard(minLinks: 100)])),
    );
    await finishWork(tester);
    expect(find.byKey(const ValueKey("rename-history-card")), findsNothing);
    expect(historySuggestionsCardShown(), isFalse);

    await tester.pumpWidget(Container());
    await pumpExternalApp(tester, queue());
    await finishWork(tester);
    expect(find.text("2 suggested from your history"), findsOneWidget);
    expect(historySuggestionsCardShown(), isTrue);
    await tapKey(tester, "rename-history-card-close");
    expect(find.byKey(const ValueKey("rename-history-card")), findsNothing);

    await tester.pumpWidget(Container());
    await pumpExternalApp(tester, queue());
    await finishWork(tester);
    expect(find.byKey(const ValueKey("rename-history-card")), findsNothing);
  });

  testWidgets('the suggestions hold at 1.3 text on a narrow phone', (tester) async {
    phoneScreen(tester, width: 360, height: 2400);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () => seedHistory(db));
    await pumpExternalApp(tester, const RenameRulesPage(), textScale: 1.3);
    await finishWork(tester);
    expect(find.text("2 suggested from your history"), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tapKey(tester, "rename-rules-suggestions");
    expect(find.text("Add All 2"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

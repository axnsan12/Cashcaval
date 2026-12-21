import 'package:budget/database/tables.dart';
import 'package:budget/pages/renameRules/renameRuleConflictPage.dart';
import 'package:budget/pages/renameRules/renameRuleWidgets.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/renameRulePromptStore.dart';
import 'package:budget/struct/renameRuleService.dart' show saveRenameRule;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/navigationFramework.dart' show snackbarKey;
import 'package:budget/widgets/renameRulePrompt.dart';
import 'package:budget/widgets/settingsContainers.dart' show PlatformSwitch;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// Learning rename rules from edits (R4): the prompt after creating from an external transaction
// (RR-02), the snackbar after editing a linked title (RR-03), the pattern editor (RR-04), "Just this
// one", "Never for this merchant", "Rename merchant", and the cases that offer nothing. Merchants
// and amounts are invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  const String zipText = "ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL";
  const String zipKey = "ZIPRIDE *TRIP";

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

  // Links Meridian Card and imports its notifications: two ZipRide trips, two FreshMart visits, a
  // transfer to a person and a GadgetHub order paid through a facilitator. Adds the Transport
  // category.
  Future<ExternalAccount> seed(WidgetTester tester, FinanceDatabase db) =>
      dbRun(tester, () async {
        await db
            .into(db.categories)
            .insert(
              CategoriesCompanion.insert(
                categoryPk: const Value("transport"),
                name: "Transport",
                order: 1,
              ),
            );
        ExternalAccount account = (await seedCardAccount(db)).$1;
        ExternalSource source = await db.externalAccountsDao.sourceOfKind(
          account.externalAccountPk,
          ExternalSourceKind.notification,
          label: "Notifications",
        );
        ParsedRow row(int day, double amount, String text, {String? kindHint}) =>
            ParsedRow(
              eventDate: DateTime(2026, 11, day, 12),
              eventTimeKnown: true,
              amount: amount,
              counterparty: text,
              kindHint: kindHint,
              sourceId: "n:$day:$text",
            );
        await ExternalImporter(db).apply(
          ExternalImportRequest(
            accountPk: account.externalAccountPk,
            sourcePk: source.externalSourcePk,
            rows: [
              row(3, -23.4, zipText),
              row(10, -19.8, zipText),
              row(4, -84, "FRESHMART 0423 LAKESIDE"),
              row(12, -61, "FRESHMART 0423 LAKESIDE"),
              row(5, -1500, "ILINCA BRAD", kindHint: "transfer"),
              row(6, -49.9, "PAYFLOW*GADGETHUB.RO"),
            ],
          ),
        );
        return account;
      });

  Future<void> cashcaval(
    WidgetTester tester,
    FinanceDatabase db,
    String pk,
    String title, {
    String category = "food",
    double amount = -10,
  }) => dbRun(
    tester,
    () => db
        .into(db.transactions)
        .insert(
          TransactionsCompanion.insert(
            transactionPk: Value(pk),
            name: title,
            amount: amount,
            note: "",
            categoryFk: category,
            walletFk: const Value("card"),
            dateCreated: Value(DateTime(2026, 9, 1)),
          ),
        ),
  );

  // Returns the external transaction of a counterparty, on a day of November when given.
  Future<String> externalOf(
    WidgetTester tester,
    FinanceDatabase db,
    String text, {
    int? day,
  }) => dbRun(tester, () async {
    List<ExternalTransaction> all = await db.select(db.externalTransactions).get();
    return all
        .firstWhere(
          (x) => x.counterparty == text && (day == null || x.eventDate.day == day),
        )
        .externalTransactionPk;
  });

  // Records that the user created a Cashcaval transaction from an external transaction.
  Future<void> created(
    WidgetTester tester,
    FinanceDatabase db,
    String externalPk,
    String transactionPk,
  ) => dbRun(
    tester,
    () => recordCreated(
      db,
      externalPk,
      CashcavalEntryRef(transactionPk: transactionPk),
      rerun: false,
    ),
  );

  Future<List<MerchantRenameRule>> storedRules(
    WidgetTester tester,
    FinanceDatabase db,
  ) => dbRun(tester, () => db.externalAccountsDao.getRules());

  Future<Transaction> transaction(
    WidgetTester tester,
    FinanceDatabase db,
    String pk,
  ) => dbRun(tester, () => db.getTransactionFromPk(pk));

  Future<List<String?>> displayNamesOf(
    WidgetTester tester,
    FinanceDatabase db,
    String text,
  ) => dbRun(tester, () async {
    return [
      for (ExternalTransaction x in await db.select(db.externalTransactions).get())
        if (x.counterparty == text) x.displayName,
    ];
  });

  // Lets the app's database work finish: saving a rule refreshes display names over many queries.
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

  // Pumps a page whose "open" button runs `open`, taps it and lets the work finish.
  Future<void> openWith(
    WidgetTester tester,
    Future<void> Function(BuildContext context) open, {
    double textScale = 1,
  }) async {
    await pumpAndOpen(tester, open, textScale: textScale);
    await finishWork(tester);
  }

  Future<void> tapOpenAgain(WidgetTester tester) async {
    await tester.tap(find.text("open"));
    await finishWork(tester);
  }

  // Lets the snackbars slide away before the widgets go.
  Future<void> drainSnackbars(WidgetTester tester) async {
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
  }

  bool switchOf(WidgetTester tester, String key) => tester
      .widget<PlatformSwitch>(
        find.descendant(
          of: find.byKey(ValueKey(key)),
          matching: find.byType(PlatformSwitch),
        ),
      )
      .value;

  List<Object> snackbarQueue() =>
      List.of(snackbarKey.currentState?.currentQueue ?? const []);

  // Sheet titles are title-cased, as every sheet of the app.
  const String zipPrompt = "Rename All ZIPRIDE* To ZipRide?";

  // Seeds the merchants, two raw past titles and a title the user wrote, and creates "ZipRide" in
  // Transport from the trip of November 3. Returns that trip.
  Future<String> createZipRide(WidgetTester tester, FinanceDatabase db) async {
    await seed(tester, db);
    await cashcaval(tester, db, "old1", "Zipride*trip");
    await cashcaval(tester, db, "old2", "Zipride*trip");
    await cashcaval(tester, db, "own", "ZipRide to the airport");
    String trip = await externalOf(tester, db, zipText, day: 3);
    await cashcaval(tester, db, "new", "ZipRide", category: "transport");
    await created(tester, db, trip, "new");
    return trip;
  }

  Future<void> offerZipRide(
    WidgetTester tester,
    String trip, {
    double textScale = 1,
  }) => openWith(
    tester,
    (context) => offerRenameRule(
      context,
      externalTransactionPk: trip,
      oldTitle: "Zipride",
      newTitle: "ZipRide",
      categoryPk: "transport",
    ),
    textScale: textScale,
  );

  testWidgets(
    'creating from an external transaction offers a rule; with the switch off no past title changes',
    (tester) async {
      phoneScreen(tester);
      FinanceDatabase db = await openTestDatabase(tester);
      String trip = await createZipRide(tester, db);
      expect(await displayNamesOf(tester, db, zipText), ["Zipride", "Zipride"]);

      await offerZipRide(tester, trip);
      expect(find.text(zipPrompt), findsOneWidget);
      expect(find.text(zipText), findsOneWidget);
      expect(find.text("ZIPRIDE*"), findsOneWidget);
      expect(find.text("Matches 2 bank and statement rows."), findsOneWidget);
      expect(find.text("Also Rename 2 Past Transactions"), findsOneWidget);
      expect(find.text('Titled "Zipride*trip" · '), findsOneWidget);
      expect(switchOf(tester, "rename-prompt-past-switch"), isFalse);
      // Associated titles pick nothing for "ZipRide", so the chosen category is offered.
      expect(find.text("Transport, as you chose here"), findsOneWidget);
      expect(switchOf(tester, "rename-prompt-category-switch"), isTrue);
      // SelectChips measures its first chip with a hidden copy.
      expect(find.text("All accounts"), findsWidgets);
      expect(find.text("Only Meridian Card"), findsOneWidget);
      expect(find.text("Just This One"), findsOneWidget);
      expect(find.text("Never for This Merchant"), findsOneWidget);

      await tapKey(tester, "rename-prompt-create");
      expect(find.text(zipPrompt), findsNothing);
      MerchantRenameRule rule = (await storedRules(tester, db)).single;
      expect(rule.pattern, "ZIPRIDE*");
      expect(rule.displayName, "ZipRide");
      expect(rule.origin, RenameRuleOrigin.learned);
      expect(rule.enabled, isTrue);
      expect(rule.categoryFk, "transport");
      expect(rule.externalAccountFk, isNull);
      expect(rule.examples, [zipText]);
      expect(await displayNamesOf(tester, db, zipText), ["ZipRide", "ZipRide"]);
      for (String pk in ["old1", "old2"]) {
        expect((await transaction(tester, db, pk)).name, "Zipride*trip");
      }
      expect((await transaction(tester, db, "own")).name, "ZipRide to the airport");
      expect(find.text("Rule created"), findsOneWidget);
      await drainSnackbars(tester);
    },
  );

  testWidgets('with the switch on, only the ticked past transactions are renamed', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    String trip = await createZipRide(tester, db);
    await offerZipRide(tester, trip);

    // Show opens the list of RR-12; unticking a row carries back to the switch.
    await tapKey(tester, "rename-prompt-show-past");
    expect(find.text("Use These"), findsOneWidget);
    expect(find.byKey(const ValueKey("rename-past-row-own")), findsNothing);
    await tester.tap(find.byKey(const ValueKey("rename-past-row-old2")));
    await tester.pump();
    await tapKey(tester, "rename-past-rename");
    expect(find.text("Also Rename 1 Past Transaction"), findsOneWidget);
    expect(switchOf(tester, "rename-prompt-past-switch"), isTrue);

    await tapKey(tester, "rename-prompt-create");
    Transaction renamed = await transaction(tester, db, "old1");
    expect(renamed.name, "ZipRide");
    expect(renamed.categoryFk, "transport");
    Transaction kept = await transaction(tester, db, "old2");
    expect(kept.name, "Zipride*trip");
    expect(kept.categoryFk, "food");
    expect((await transaction(tester, db, "own")).name, "ZipRide to the airport");
    expect(find.text("Renamed 1 transaction"), findsOneWidget);
    await drainSnackbars(tester);
  });

  testWidgets('turning the switch on renames every listed past transaction', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    String trip = await createZipRide(tester, db);
    await offerZipRide(tester, trip);
    // Without the category, the past transactions keep theirs.
    await tapKey(tester, "rename-prompt-category");
    expect(switchOf(tester, "rename-prompt-category-switch"), isFalse);
    await tapKey(tester, "rename-prompt-past");
    expect(switchOf(tester, "rename-prompt-past-switch"), isTrue);
    await tapKey(tester, "rename-prompt-create");
    expect((await storedRules(tester, db)).single.categoryFk, isNull);
    for (String pk in ["old1", "old2"]) {
      Transaction t = await transaction(tester, db, pk);
      expect(t.name, "ZipRide");
      expect(t.categoryFk, "food");
    }
    expect(find.text("Renamed 2 transactions"), findsOneWidget);
    await drainSnackbars(tester);
  });

  testWidgets('"Just this one" stores no rule and waits 30 days before asking again', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    String trip = await createZipRide(tester, db);
    await offerZipRide(tester, trip);
    await tapKey(tester, "rename-prompt-just-this-one");
    expect(find.text(zipPrompt), findsNothing);
    expect(await storedRules(tester, db), isEmpty);
    expect(await displayNamesOf(tester, db, zipText), ["Zipride", "Zipride"]);
    DateTime now = DateTime.now();
    expect(renamePromptSnoozed(zipKey), isTrue);
    expect(renamePromptSnoozed(zipKey, now: now.add(const Duration(days: 29))), isTrue);
    expect(renamePromptSnoozed(zipKey, now: now.add(const Duration(days: 31))), isFalse);
    expect(renamePromptSnoozed("FRESHMART 0423 LAKESIDE"), isFalse);

    // Within the 30 days, the same rename offers nothing.
    await tapOpenAgain(tester);
    expect(find.text(zipPrompt), findsNothing);

    // An answer older than 30 days asks again.
    await snoozeRenamePrompt(zipKey, now: now.subtract(const Duration(days: 31)));
    await tapOpenAgain(tester);
    expect(find.text(zipPrompt), findsOneWidget);
  });

  testWidgets('"Never for this merchant" stores a declined rule, and no offer follows', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    String trip = await createZipRide(tester, db);
    await offerZipRide(tester, trip);
    await tapKey(tester, "rename-prompt-never");
    MerchantRenameRule rule = (await storedRules(tester, db)).single;
    expect(rule.pattern, "ZIPRIDE*");
    expect(rule.displayName, "ZipRide");
    expect(rule.origin, RenameRuleOrigin.declined);
    expect(rule.enabled, isFalse);
    expect(rule.externalAccountFk, isNull);
    expect(await displayNamesOf(tester, db, zipText), ["Zipride", "Zipride"]);
    expect(find.text("Cashcaval won't offer a rule for this merchant again."), findsOneWidget);
    expect(renamePromptSnoozed(zipKey), isFalse);

    await drainSnackbars(tester);
    await tapOpenAgain(tester);
    expect(find.text(zipPrompt), findsNothing);
  });

  testWidgets('no offer for a person, a typed title, or a raw title without an external row', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(tester, db);
    // A transfer to a person, created as "Rent".
    String transfer = await externalOf(tester, db, "ILINCA BRAD");
    await cashcaval(tester, db, "rent", "Rent", amount: -1500);
    await created(tester, db, transfer, "rent");
    // A title the user wrote, on a transaction linked to FreshMart.
    String fresh = await externalOf(tester, db, "FRESHMART 0423 LAKESIDE", day: 4);
    await cashcaval(tester, db, "groceries", "Food shop", amount: -84);
    await dbRun(
      tester,
      () => linkExternal(db, fresh, const CashcavalEntryRef(transactionPk: "groceries")),
    );
    // A raw title from Cashew that no bank row links to.
    await cashcaval(tester, db, "cashew", "ZipRide");

    await openWith(tester, (context) async {
      await offerRenameRule(
        context,
        externalTransactionPk: transfer,
        oldTitle: "Ilinca Brad",
        newTitle: "Rent",
      );
      await offerRenameRuleForTransaction(
        context,
        transactionPk: "groceries",
        oldTitle: "Groceries",
        newTitle: "Food shop",
      );
      await offerRenameRuleForTransaction(
        context,
        transactionPk: "cashew",
        oldTitle: "Zipride*trip",
        newTitle: "ZipRide",
      );
    });
    expect(find.textContaining("Rename All"), findsNothing);
    expect(find.textContaining("Rename all"), findsNothing);
    expect(snackbarQueue(), isEmpty);
    expect(await storedRules(tester, db), isEmpty);
  });

  testWidgets('editing a linked raw title shows "Rename all", which opens the prompt', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(tester, db);
    await cashcaval(tester, db, "old1", "ZipRide");
    await cashcaval(tester, db, "old2", "Zipride*trip");
    String trip = await externalOf(tester, db, zipText, day: 10);
    await dbRun(
      tester,
      () => linkExternal(db, trip, const CashcavalEntryRef(transactionPk: "old1")),
    );

    // The title was "Zipride*trip" before the edit saved "ZipRide".
    await openWith(
      tester,
      (context) => offerRenameRuleForTransaction(
        context,
        transactionPk: "old1",
        oldTitle: "Zipride*trip",
        newTitle: "ZipRide",
        categoryPk: "food",
      ),
    );
    expect(find.text(zipPrompt), findsNothing);
    String offer = "Renamed to ZipRide. Rename all ZIPRIDE*?";
    expect(find.text(offer), findsOneWidget);
    expect(find.text("Tap to rename all"), findsOneWidget);
    await tester.tap(find.text(offer));
    await finishWork(tester);
    expect(find.text(zipPrompt), findsOneWidget);
    expect(find.text("Also Rename 1 Past Transaction"), findsOneWidget);
    await drainSnackbars(tester);
  });

  testWidgets('a merchant named several ways starts on "Just this one"', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(tester, db);
    String first = await externalOf(tester, db, "FRESHMART 0423 LAKESIDE", day: 4);
    String second = await externalOf(tester, db, "FRESHMART 0423 LAKESIDE", day: 12);
    await cashcaval(tester, db, "fm1", "FreshMart");
    await created(tester, db, first, "fm1");
    await cashcaval(tester, db, "fm2", "Supermarket");
    await created(tester, db, second, "fm2");
    // Associated titles put "Supermarket" in Food.
    await dbRun(
      tester,
      () => db
          .into(db.associatedTitles)
          .insert(
            AssociatedTitlesCompanion.insert(
              categoryFk: "food",
              title: "Supermarket",
              order: 0,
            ),
          ),
    );
    await openWith(
      tester,
      (context) => offerRenameRule(
        context,
        externalTransactionPk: second,
        oldTitle: "Freshmart 0423 Lakeside",
        newTitle: "Supermarket",
        categoryPk: "food",
      ),
    );
    expect(find.text("Rename All FRESHMART* To Supermarket?"), findsOneWidget);
    expect(find.text("You've named this merchant 2 different ways."), findsOneWidget);
    // Just This One is the filled button, Create Rule the tinted one.
    expect(
      tester.widget<Button>(find.byKey(const ValueKey("rename-prompt-just-this-one"))).color,
      isNull,
    );
    expect(
      tester.widget<Button>(find.byKey(const ValueKey("rename-prompt-create"))).color,
      isNotNull,
    );
    // The chosen category is what associated titles would pick, so it starts unchecked.
    expect(switchOf(tester, "rename-prompt-category-switch"), isFalse);
  });

  testWidgets('Edit Pattern builds the pattern from the key\'s tokens, with the guards inline', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(tester, db);
    String order = await externalOf(tester, db, "PAYFLOW*GADGETHUB.RO");
    await cashcaval(tester, db, "gh", "GadgetHub");
    await created(tester, db, order, "gh");
    await openWith(
      tester,
      (context) => offerRenameRule(
        context,
        externalTransactionPk: order,
        oldTitle: "Gadgethub.ro",
        newTitle: "GadgetHub",
      ),
    );
    expect(find.text("Rename All *GADGETHUB* To GadgetHub?"), findsOneWidget);
    // No category was chosen, so the prompt offers none.
    expect(find.byKey(const ValueKey("rename-prompt-category")), findsNothing);

    await tapKey(tester, "rename-prompt-edit-pattern");
    String pattern() =>
        tester.widget<Text>(find.byKey(const ValueKey("rename-pattern-value"))).data!;
    expect(pattern(), "*GADGETHUB*");
    expect(find.text("Matches 1 merchant"), findsOneWidget);
    expect(find.text("now Gadgethub.ro"), findsOneWidget);
    expect(
      find.text("PAYFLOW is a payment service, so Cashcaval never starts a pattern there."),
      findsOneWidget,
    );

    await tapKey(tester, "rename-pattern-token-2");
    expect(pattern(), "*GADGETHUB.RO*");
    // Dropping GADGETHUB leaves RO, too short to be safe.
    await tapKey(tester, "rename-pattern-token-1");
    expect(pattern(), "*RO*");
    expect(
      find.text("Too short to be safe. Use at least 3 letters or digits."),
      findsOneWidget,
    );
    expect(
      tester.widget<Button>(find.byKey(const ValueKey("rename-pattern-use"))).disabled,
      isTrue,
    );
    await tester.tap(find.text("Starts with").last);
    await finishWork(tester);
    expect(pattern(), "PAYFLOW*GADGETHUB.RO*");
    await tapKey(tester, "rename-pattern-use");
    expect(find.text("Rename All PAYFLOW*GADGETHUB.RO* To GadgetHub?"), findsOneWidget);

    await tapKey(tester, "rename-prompt-create");
    expect((await storedRules(tester, db)).single.pattern, "PAYFLOW*GADGETHUB.RO*");
    await drainSnackbars(tester);
  });

  testWidgets('"Rename merchant" asks for the name, then offers the rule without "Just this one"', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(tester, db);
    String fresh = await externalOf(tester, db, "FRESHMART 0423 LAKESIDE", day: 4);
    await openWith(
      tester,
      (context) => renameMerchant(context, externalTransactionPk: fresh),
    );
    expect(find.text("Rename Merchant"), findsOneWidget);
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey("rename-merchant-name")),
        matching: find.byType(EditableText),
      ),
      "FreshMart",
    );
    await tester.tap(find.text("Next"));
    await finishWork(tester);
    expect(find.text("Rename All FRESHMART* To FreshMart?"), findsOneWidget);
    expect(find.text("Matches 2 bank and statement rows."), findsOneWidget);
    expect(find.text("Just This One"), findsNothing);
    expect(find.text("Never for This Merchant"), findsNothing);
    expect(find.text("Cancel"), findsOneWidget);
    await tapKey(tester, "rename-prompt-create");
    MerchantRenameRule rule = (await storedRules(tester, db)).single;
    expect(rule.pattern, "FRESHMART*");
    expect(rule.displayName, "FreshMart");
    expect(rule.origin, RenameRuleOrigin.learned);
    expect(await displayNamesOf(tester, db, "FRESHMART 0423 LAKESIDE"), [
      "FreshMart",
      "FreshMart",
    ]);
    await drainSnackbars(tester);
  });

  testWidgets('an existing rule of the same pattern takes the new name instead of a second rule', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    String trip = await createZipRide(tester, db);
    // The rule names the trips "Zip", so the transaction created from one started as "Zip".
    await dbRun(
      tester,
      () => saveRenameRule(
        db,
        MerchantRenameRulesCompanion.insert(
          merchantRenameRulePk: const Value("zip"),
          pattern: "ZIPRIDE*",
          displayName: "Zip",
          origin: RenameRuleOrigin.manual,
        ),
      ),
    );
    expect(await displayNamesOf(tester, db, zipText), ["Zip", "Zip"]);
    await openWith(
      tester,
      (context) => offerRenameRule(
        context,
        externalTransactionPk: trip,
        oldTitle: "Zip",
        newTitle: "ZipRide",
      ),
    );
    expect(find.text(zipPrompt), findsOneWidget);
    await tapKey(tester, "rename-prompt-create");
    MerchantRenameRule rule = (await storedRules(tester, db)).single;
    expect(rule.merchantRenameRulePk, "zip");
    expect(rule.displayName, "ZipRide");
    expect(rule.origin, RenameRuleOrigin.manual);
    expect(await displayNamesOf(tester, db, zipText), ["ZipRide", "ZipRide"]);
    await drainSnackbars(tester);
  });

  testWidgets('a conflict shows the conflict page before the rule is created', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    String trip = await createZipRide(tester, db);
    await dbRun(
      tester,
      () => saveRenameRule(
        db,
        MerchantRenameRulesCompanion.insert(
          merchantRenameRulePk: const Value("trip"),
          pattern: "*TRIP*",
          displayName: "Trip",
          origin: RenameRuleOrigin.manual,
        ),
      ),
    );
    List<(String, String, bool)> shown = [];
    RenameRuleScreens.conflict =
        (context, {required conflict, required data, beforeSave = false}) async {
          shown.add((conflict.winner.pattern, conflict.loser.pattern, beforeSave));
          return conflict.winner.pattern == "ZIPRIDE*"
              ? RenameConflictChoice.useWinner
              : RenameConflictChoice.useLoser;
        };
    addTearDown(RenameRuleScreens.reset);
    await openWith(
      tester,
      (context) => offerRenameRule(
        context,
        externalTransactionPk: trip,
        oldTitle: "Trip",
        newTitle: "ZipRide",
      ),
    );
    expect(find.text(zipPrompt), findsOneWidget);
    await tapKey(tester, "rename-prompt-create");
    expect(shown, hasLength(1));
    expect(shown.single.$3, isTrue);
    MerchantRenameRule rule = (await storedRules(tester, db))
        .firstWhere((r) => r.pattern == "ZIPRIDE*");
    expect(rule.priority, 1);
    expect(await displayNamesOf(tester, db, zipText), ["ZipRide", "ZipRide"]);
    await drainSnackbars(tester);
  });

  testWidgets('the prompt and the pattern editor hold at 1.3 text on a narrow phone', (
    tester,
  ) async {
    phoneScreen(tester, width: 360, height: 2400);
    FinanceDatabase db = await openTestDatabase(tester);
    String trip = await createZipRide(tester, db);
    await offerZipRide(tester, trip, textScale: 1.3);
    expect(find.text(zipPrompt), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tapKey(tester, "rename-prompt-edit-pattern");
    expect(find.text("Use This Pattern"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

import 'dart:io' show File;

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/renameRules/renameRuleConflictPage.dart';
import 'package:budget/pages/renameRules/renameRuleWidgets.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/renameRulePromptStore.dart';
import 'package:budget/struct/renameRuleService.dart'
    show loadRenameRuleData, saveRenameRule;
import 'package:budget/struct/renameRules.dart' show RenameRule;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/navigationFramework.dart' show snackbarKey;
import 'package:budget/widgets/renameRulePrompt.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/settingsContainers.dart' show PlatformSwitch;
import 'package:budget/widgets/tappable.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show ByteData, FontLoader;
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
  // transfer to a person and a GadgetHub order paid through a facilitator, then a payment on
  // November 20 at each merchant of `more`. Adds the Transport category.
  Future<ExternalAccount> seed(
    WidgetTester tester,
    FinanceDatabase db, {
    List<String> more = const [],
  }) =>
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
              for (String text in more) row(20, -35.5, text),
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
    String? subCategory,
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
            subCategoryFk: Value(subCategory),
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
  Future<void> finishWork(WidgetTester tester) =>
      settle(tester, rounds: 30, step: const Duration(milliseconds: 50));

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

  // Finds a text, whatever the places where its pattern may wrap.
  Finder patternText(String text) => find.byWidgetPredicate(
    (widget) => widget is Text && widget.data?.replaceAll("\u200B", "") == text,
  );

  // Returns the lines that a text is laid out in, without the places where a pattern may wrap.
  List<String> linesOf(WidgetTester tester, Finder text) {
    RenderParagraph paragraph = tester.renderObject(
      find.descendant(of: text, matching: find.byType(RichText), matchRoot: true),
    );
    String shown = paragraph.text.toPlainText();
    List<String> lines = [];
    double? middle;
    for (int i = 0; i < shown.length; i++) {
      if (shown[i] == "\u200B") continue;
      TextBox box = paragraph
          .getBoxesForSelection(TextSelection(baseOffset: i, extentOffset: i + 1))
          .first;
      if (middle == null || box.top > middle) lines.add("");
      middle = (box.top + box.bottom) / 2;
      lines.last += shown[i];
    }
    return lines;
  }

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
      // The category the user chose starts on.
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
        entry: const CashcavalEntryRef(transactionPk: "groceries"),
        oldTitle: "Groceries",
        newTitle: "Food shop",
      );
      await offerRenameRuleForTransaction(
        context,
        entry: const CashcavalEntryRef(transactionPk: "cashew"),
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
        entry: const CashcavalEntryRef(transactionPk: "old1"),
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
    // The chosen category starts on, also when associated titles would pick the same one.
    expect(switchOf(tester, "rename-prompt-category-switch"), isTrue);
    await tapKey(tester, "rename-prompt-create");
    expect((await storedRules(tester, db)).single.categoryFk, "food");
    await drainSnackbars(tester);
  });

  // Links the trip of November 10 to "old1", whose title the user changed from "Zipride*trip" to
  // "ZipRide", and opens the prompt from the snackbar.
  Future<void> editLinkedTitle(
    WidgetTester tester,
    FinanceDatabase db, {
    required String oldCategory,
    String? oldSubCategory,
    required String category,
    String? subCategory,
  }) async {
    await cashcaval(
      tester,
      db,
      "old1",
      "ZipRide",
      category: category,
      subCategory: subCategory,
    );
    String trip = await externalOf(tester, db, zipText, day: 10);
    await dbRun(
      tester,
      () => linkExternal(db, trip, const CashcavalEntryRef(transactionPk: "old1")),
    );
    await openWith(
      tester,
      (context) => offerRenameRuleForTransaction(
        context,
        entry: const CashcavalEntryRef(transactionPk: "old1"),
        oldTitle: "Zipride*trip",
        newTitle: "ZipRide",
        oldCategoryPk: oldCategory,
        oldSubCategoryPk: oldSubCategory,
        categoryPk: category,
        subCategoryPk: subCategory,
      ),
    );
    await tester.tap(find.text("Renamed to ZipRide. Rename all ZIPRIDE*?"));
    await finishWork(tester);
    expect(find.text(zipPrompt), findsOneWidget);
  }

  testWidgets('an edited title offers the category the user chose, on at first', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(tester, db);
    await editLinkedTitle(tester, db, oldCategory: "transport", category: "transport");
    expect(find.text("Transport, as you chose here"), findsOneWidget);
    expect(switchOf(tester, "rename-prompt-category-switch"), isTrue);
    await drainSnackbars(tester);
  });

  testWidgets('a transfer leg offers no category: Balance Correction names no merchant', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(tester, db);
    await dbRun(
      tester,
      () => db
          .into(db.categories)
          .insert(
            CategoriesCompanion.insert(
              categoryPk: const Value("0"),
              name: "Balance Correction",
              order: 2,
            ),
          ),
    );
    await editLinkedTitle(tester, db, oldCategory: "0", category: "0");
    expect(find.byKey(const ValueKey("rename-prompt-category")), findsNothing);
    await tapKey(tester, "rename-prompt-create");
    expect((await storedRules(tester, db)).single.categoryFk, isNull);
    await drainSnackbars(tester);
  });

  // Adds Snacks under Food, and gives the notifications of Meridian Card a template whose default
  // category is Food, or `category` when given.
  Future<void> defaultToFood(
    WidgetTester tester,
    FinanceDatabase db,
    ExternalAccount account, {
    String category = "food",
  }) => dbRun(tester, () async {
    await db
        .into(db.categories)
        .insert(
          CategoriesCompanion.insert(
            categoryPk: const Value("snacks"),
            name: "Snacks",
            order: 3,
            mainCategoryPk: const Value("food"),
          ),
        );
    String template = await db.externalAccountsDao.saveNotificationTemplate(
      name: "Meridian",
      appPackage: "com.example.meridian",
      definition: {"type": "marked", "pattern": "", "defaultCategoryFk": category},
    );
    ExternalSource source = await db.externalAccountsDao.sourceOfKind(
      account.externalAccountPk,
      ExternalSourceKind.notification,
      label: "Notifications",
    );
    await db.externalAccountsDao.setSourceConfig(
      source.externalSourcePk,
      "templatePk",
      template,
    );
  });

  testWidgets('a category that the notification template filled in is not offered', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await defaultToFood(tester, db, await seed(tester, db));
    await editLinkedTitle(tester, db, oldCategory: "food", category: "food");
    expect(find.byKey(const ValueKey("rename-prompt-category")), findsNothing);
    await drainSnackbars(tester);
  });

  testWidgets('the template\'s category is offered once the edit chooses it', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await defaultToFood(tester, db, await seed(tester, db));
    await editLinkedTitle(tester, db, oldCategory: "transport", category: "food");
    expect(find.text("Food, as you chose here"), findsOneWidget);
    expect(switchOf(tester, "rename-prompt-category-switch"), isTrue);
    await drainSnackbars(tester);
  });

  testWidgets('a subcategory that the edit chooses under the template\'s category is offered', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await defaultToFood(tester, db, await seed(tester, db));
    await editLinkedTitle(
      tester,
      db,
      oldCategory: "food",
      category: "food",
      subCategory: "snacks",
    );
    expect(find.text("Food › Snacks, as you chose here"), findsOneWidget);
    expect(switchOf(tester, "rename-prompt-category-switch"), isTrue);
    await tapKey(tester, "rename-prompt-create");
    MerchantRenameRule rule = (await storedRules(tester, db)).single;
    expect((rule.categoryFk, rule.subCategoryFk), ("food", "snacks"));
    await drainSnackbars(tester);
  });

  for ((String, String?) filled in [("food", null), ("food", "snacks")]) {
    String category = filled.$2 ?? filled.$1;
    testWidgets('the edit page offers no category when it keeps the template\'s $category', (
      tester,
    ) async {
      phoneScreen(tester, height: 2600);
      FinanceDatabase db = await openTestDatabase(tester);
      await defaultToFood(tester, db, await seed(tester, db), category: category);
      await cashcaval(
        tester,
        db,
        "old1",
        "Zipride*trip",
        category: filled.$1,
        subCategory: filled.$2,
      );
      String trip = await externalOf(tester, db, zipText, day: 10);
      await dbRun(
        tester,
        () => linkExternal(db, trip, const CashcavalEntryRef(transactionPk: "old1")),
      );
      Transaction linked = await transaction(tester, db, "old1");
      await openWith(
        tester,
        (context) => pushRoute(
          context,
          AddTransactionPage(
            transaction: linked,
            routesToPopAfterDelete: RoutesToPopAfterDelete.One,
          ),
        ),
      );
      await tester.enterText(
        find
            .descendant(of: find.byType(TitleInput), matching: find.byType(EditableText))
            .first,
        "ZipRide",
      );
      await finishWork(tester);
      await tester.tap(find.text("Save Changes").last);
      await finishWork(tester);
      Transaction saved = await transaction(tester, db, "old1");
      expect((saved.name, saved.categoryFk, saved.subCategoryFk), ("ZipRide", filled.$1, filled.$2));
      await tester.tap(find.text("Renamed to ZipRide. Rename all ZIPRIDE*?"));
      await finishWork(tester);
      expect(find.text(zipPrompt), findsOneWidget);
      expect(find.byKey(const ValueKey("rename-prompt-category")), findsNothing);
      await drainSnackbars(tester);
    });
  }

  // Returns the pattern that the editor shows, without the places where it may wrap.
  String patternValue(WidgetTester tester) => tester
      .widget<Text>(find.byKey(const ValueKey("rename-pattern-value")))
      .data!
      .replaceAll("\u200B", "");

  // Returns the texts of the filled chips of the pattern editor.
  List<String> chosenTokens(WidgetTester tester) => [
    for (int i = 0; find.byKey(ValueKey("rename-pattern-token-$i")).evaluate().isNotEmpty; i++)
      if (tester.widget<Tappable>(find.byKey(ValueKey("rename-pattern-token-$i"))).color !=
          Colors.transparent)
        tester
            .widget<Text>(
              find.descendant(
                of: find.byKey(ValueKey("rename-pattern-token-$i")),
                matching: find.byType(Text),
              ),
            )
            .data!,
  ];

  testWidgets('a pattern of separate words is offered, edited, opened again and created', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(
      tester,
      db,
      more: ["VEL 0047 LAKESIDE C5", "VEL 0112 LAKESIDE C2", "VELVET ROOM", "CINEMA LAKESIDE"],
    );
    String visit = await externalOf(tester, db, "VEL 0047 LAKESIDE C5");
    await cashcaval(tester, db, "vm", "Velmart");
    await created(tester, db, visit, "vm");
    await openWith(
      tester,
      (context) => offerRenameRule(
        context,
        externalTransactionPk: visit,
        oldTitle: "Vel 0047 Lakeside C5",
        newTitle: "Velmart",
        categoryPk: "food",
      ),
    );
    expect(patternText("Rename All VEL*LAKESIDE* To Velmart?"), findsOneWidget);
    expect(find.text("Matches 2 bank and statement rows."), findsOneWidget);

    await tapKey(tester, "rename-prompt-edit-pattern");
    expect(patternValue(tester), "VEL*LAKESIDE*");
    expect(chosenTokens(tester), ["VEL", "LAKESIDE"]);
    expect(find.text("Matches 2 merchants"), findsOneWidget);

    // Leaving the first token out turns the pattern into "Contains" until it is chosen again.
    await tapKey(tester, "rename-pattern-token-0");
    expect(patternValue(tester), "*LAKESIDE*");
    expect(find.text("Matches 4 merchants"), findsOneWidget);
    // The last chosen token stays.
    await tapKey(tester, "rename-pattern-token-2");
    expect(patternValue(tester), "*LAKESIDE*");
    await tapKey(tester, "rename-pattern-token-0");
    expect(patternValue(tester), "VEL*LAKESIDE*");
    await tester.tap(find.text("Contains").last);
    await finishWork(tester);
    expect(patternValue(tester), "*VEL*LAKESIDE*");

    await tapKey(tester, "rename-pattern-token-3");
    await tapKey(tester, "rename-pattern-token-2");
    expect(patternValue(tester), "*VEL*C5*");
    await tapKey(tester, "rename-pattern-use");
    expect(patternText("Rename All *VEL*C5* To Velmart?"), findsOneWidget);
    await tapKey(tester, "rename-prompt-edit-pattern");
    expect(patternValue(tester), "*VEL*C5*");
    expect(chosenTokens(tester), ["VEL", "C5"]);

    await tapKey(tester, "rename-pattern-token-2");
    await tapKey(tester, "rename-pattern-token-3");
    await tester.tap(find.text("Starts with").last);
    await finishWork(tester);
    expect(patternValue(tester), "VEL*LAKESIDE*");
    await tapKey(tester, "rename-pattern-use");
    await tapKey(tester, "rename-prompt-create");
    expect((await storedRules(tester, db)).single.pattern, "VEL*LAKESIDE*");
    expect(await displayNamesOf(tester, db, "VEL 0047 LAKESIDE C5"), ["Velmart"]);
    expect(await displayNamesOf(tester, db, "VEL 0112 LAKESIDE C2"), ["Velmart"]);
    expect(await displayNamesOf(tester, db, "VELVET ROOM"), ["Velvet Room"]);
    expect(await displayNamesOf(tester, db, "CINEMA LAKESIDE"), ["Cinema Lakeside"]);
    await drainSnackbars(tester);
  });

  testWidgets('a pattern that no choice of tokens makes stays until a token is tapped', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(tester, db, more: ["VEL 0047 LAKESIDE C5"]);
    var data = await dbRun(tester, () => loadRenameRuleData(db));
    Object? popped;
    await openWith(tester, (context) async {
      popped = await openBottomSheet(
        context,
        RenamePatternSheet(
          merchantKey: "VEL 0047 LAKESIDE C5",
          rule: RenameRule(
            pk: "r",
            pattern: "VEL*LAKE*",
            displayName: "Velmart",
            dateCreated: DateTime(2026, 11, 20),
          ),
          data: data,
        ),
      );
    });
    expect(patternValue(tester), "VEL*LAKE*");
    expect(chosenTokens(tester), isEmpty);
    // The mode that is already picked changes nothing.
    await tester.tap(find.text("Starts with").last);
    await finishWork(tester);
    expect(patternValue(tester), "VEL*LAKE*");
    await tapKey(tester, "rename-pattern-use");
    expect(popped, "VEL*LAKE*");

    await tapOpenAgain(tester);
    await tapKey(tester, "rename-pattern-token-0");
    expect(patternValue(tester), "VEL*");
    expect(chosenTokens(tester), ["VEL"]);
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
    expect(patternValue(tester), "*GADGETHUB*");
    expect(find.text("Matches 1 merchant"), findsOneWidget);
    expect(find.text("now Gadgethub.ro"), findsOneWidget);
    expect(
      find.text("PAYFLOW is a payment service, so Cashcaval never starts a pattern there."),
      findsOneWidget,
    );

    await tapKey(tester, "rename-pattern-token-2");
    expect(patternValue(tester), "*GADGETHUB.RO*");
    // Dropping GADGETHUB leaves RO, too short to be safe.
    await tapKey(tester, "rename-pattern-token-1");
    expect(patternValue(tester), "*RO*");
    expect(
      find.text("Too short to be safe. Use at least 3 letters or digits."),
      findsOneWidget,
    );
    expect(
      tester.widget<Button>(find.byKey(const ValueKey("rename-pattern-use"))).disabled,
      isTrue,
    );
    // "Starts with" chooses the first token.
    await tester.tap(find.text("Starts with").last);
    await finishWork(tester);
    expect(patternValue(tester), "PAYFLOW*RO*");
    await tapKey(tester, "rename-pattern-token-1");
    expect(patternValue(tester), "PAYFLOW*GADGETHUB.RO*");
    await tapKey(tester, "rename-pattern-use");
    expect(patternText("Rename All PAYFLOW*GADGETHUB.RO* To GadgetHub?"), findsOneWidget);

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

  for (double scale in [1.0, 1.5]) {
    testWidgets('"Rename merchant" suggests the names that the user has, at text scale $scale', (tester) async {
      phoneScreen(tester, width: 360, height: 800);
      FinanceDatabase db = await openTestDatabase(tester);
      await seed(tester, db);
      await cashcaval(tester, db, "one", "Fresh Corner");
      await cashcaval(tester, db, "two", "FRESHMART*0423");
      await dbRun(
        tester,
        () => db
            .into(db.associatedTitles)
            .insert(AssociatedTitlesCompanion.insert(categoryFk: "food", title: "Fresh Juice", order: 0)),
      );
      String fresh = await externalOf(tester, db, "FRESHMART 0423 LAKESIDE", day: 4);
      await openWith(
        tester,
        (context) => renameMerchant(context, externalTransactionPk: fresh),
        textScale: scale,
      );
      Finder field = find.descendant(
        of: find.byKey(const ValueKey("rename-merchant-name")),
        matching: find.byType(EditableText),
      );
      Finder suggestion(int i) => find.byKey(ValueKey("rename-rule-name-suggestion-$i"));
      List<String> suggested() => [
        for (int i = 0; suggestion(i).evaluate().isNotEmpty; i++)
          tester
              .widget<Text>(find.descendant(of: suggestion(i), matching: find.byType(Text)))
              .textSpan!
              .toPlainText(),
      ];
      // The keyboard is up from the start, so an empty field suggests the merchant's own name.
      await tester.enterText(field, "");
      await finishWork(tester);
      expect(suggested(), isNotEmpty);

      // Titles of transactions, then associated titles. Merchant text is never a name.
      await tester.enterText(field, "fresh");
      await finishWork(tester);
      expect(suggested(), ["Fresh Corner", "Fresh Juice"]);
      // The sheet grows with the list, so Next stays on the screen below it.
      Rect next = tester.getRect(find.widgetWithText(Button, "Next"));
      expect(next.top, greaterThanOrEqualTo(tester.getRect(suggestion(1)).bottom));
      expect(next.bottom, lessThanOrEqualTo(800));

      await tester.tap(suggestion(0));
      await finishWork(tester);
      expect(tester.widget<EditableText>(field).controller.text, "Fresh Corner");
      expect(suggested(), isEmpty);
      await tester.tap(find.text("Next"));
      await finishWork(tester);
      expect(patternText("Rename All FRESHMART* To Fresh Corner?"), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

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

  for (double scale in [1.0, 1.3]) {
    testWidgets('a long merchant fits a narrow phone at $scale text', (tester) async {
      phoneScreen(tester, width: 360, height: 2400);
      const String long =
          "VEL 0047 LAKESIDE SHOPPINGCENTRE GROUNDFLOOR INTERNATIONALDEPARTURES TERMINAL C5";
      FinanceDatabase db = await openTestDatabase(tester);
      await seed(tester, db, more: [long]);
      String visit = await externalOf(tester, db, long);
      await cashcaval(tester, db, "vm", "Velmart");
      await created(tester, db, visit, "vm");
      await openWith(
        tester,
        (context) => offerRenameRule(
          context,
          externalTransactionPk: visit,
          oldTitle: "Vel 0047",
          newTitle: "Velmart",
          categoryPk: "transport",
        ),
        textScale: scale,
      );
      expect(find.text("Transport, as you chose here"), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tapKey(tester, "rename-prompt-edit-pattern");
      expect(patternValue(tester), "VEL*INTERNATIONALDEPARTURES*");
      for (int i in [2, 4, 7]) {
        await tapKey(tester, "rename-pattern-token-$i");
      }
      String pattern = "VEL*LAKESIDE*GROUNDFLOOR INTERNATIONALDEPARTURES*C5*";
      expect(patternValue(tester), pattern);
      for (Finder part in [
        for (int i = 0; i < 8; i++) find.byKey(ValueKey("rename-pattern-token-$i")),
        find.byKey(const ValueKey("rename-pattern-value")),
        find.byKey(const ValueKey("rename-pattern-use")),
      ]) {
        Rect rect = tester.getRect(part);
        expect(rect.left, greaterThanOrEqualTo(0), reason: "$part");
        expect(rect.right, lessThanOrEqualTo(360), reason: "$part");
      }
      expect(tester.takeException(), isNull);
      await tapKey(tester, "rename-pattern-use");
      Rect chip = tester.getRect(find.byKey(const ValueKey("rename-prompt-pattern")));
      expect(chip.left, greaterThanOrEqualTo(0));
      expect(chip.right, lessThanOrEqualTo(360));
      expect(tester.takeException(), isNull);
    });

    testWidgets('a long pattern wraps between its words at $scale text', (tester) async {
      phoneScreen(tester, width: 360, height: 2400);
      await tester.runAsync(loadAppFonts);
      // Stands in for the phone's monospace font, whose letters are narrower than Inter's capitals.
      await tester.runAsync(
        () => (FontLoader("monospace")..addFont(
              Future.value(
                ByteData.sublistView(File("assets/fonts/Inter-Bold.ttf").readAsBytesSync()),
              ),
            ))
            .load(),
      );
      const String long =
          "WESTBROOK INTERNATIONAL DEPARTMENT STORES 00471 RIVERSIDE SHOPPING CENTRE TILL 14";
      FinanceDatabase db = await openTestDatabase(tester);
      await seed(tester, db, more: [long]);
      String visit = await externalOf(tester, db, long);
      await cashcaval(tester, db, "ws", "West Stores");
      await created(tester, db, visit, "ws");
      await openWith(
        tester,
        (context) => offerRenameRule(
          context,
          externalTransactionPk: visit,
          oldTitle:
              "Westbrook International Department Stores 00471 Riverside Shopping Centre Till 14",
          newTitle: "West Stores",
        ),
        textScale: scale,
      );
      await tapKey(tester, "rename-prompt-edit-pattern");
      for (int i in [1, 3, 5, 7]) {
        await tapKey(tester, "rename-pattern-token-$i");
      }
      const String pattern = "WESTBROOK*DEPARTMENT*RIVERSIDE*CENTRE*";
      expect(patternValue(tester), pattern);
      List<String> value = linesOf(tester, find.byKey(const ValueKey("rename-pattern-value")));
      await tapKey(tester, "rename-pattern-use");
      List<String> title = linesOf(
        tester,
        patternText("Rename All $pattern To West Stores?"),
      );
      for (List<String> lines in [value, title]) {
        expect(lines.length, greaterThan(1));
        for (String line in lines.take(lines.length - 1)) {
          expect(line, matches(RegExp(r"[\s*]$")), reason: "$lines");
        }
      }
    });
  }
}

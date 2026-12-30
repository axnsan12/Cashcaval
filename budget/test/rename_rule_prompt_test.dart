import 'dart:io' show File;

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/renameRules/editRenameRulePage.dart';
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
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/settingsContainers.dart' show SettingsContainer;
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
// (RR-02), the "Rename all" snackbar after a title edit (RR-03), the rule editor that the prompt and "Rename
// merchant" open, with the pattern as words or as text (RR-04), "Just this one", "Never for this
// merchant", leaving the editor without a rule, and the cases that offer nothing. Merchants and amounts
// are invented.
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

  Finder editor = find.byType(EditRenameRulePage);

  Finder field(String key) =>
      find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(EditableText));

  String textOf(WidgetTester tester, String key) =>
      tester.widget<EditableText>(field(key)).controller.text;

  // Taps Create Rule on the prompt, which opens the rule editor.
  Future<void> createRule(WidgetTester tester) async {
    await tapKey(tester, "rename-prompt-create");
    expect(editor, findsOneWidget);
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

  Future<void> leaveEditor(WidgetTester tester) async {
    Navigator.of(tester.element(editor)).pop();
    await finishWork(tester);
    expect(editor, findsNothing);
  }

  // Returns the category that the editor shows.
  String categoryOf(WidgetTester tester) => tester
      .widget<SettingsContainer>(
        find.descendant(
          of: find.byKey(const ValueKey("rename-rule-category")),
          matching: find.byType(SettingsContainer),
          matchRoot: true,
        ),
      )
      .description!;

  // Returns the pattern that the editor shows under the words, without the places where it may wrap.
  String patternValue(WidgetTester tester) => tester
      .widget<Text>(find.byKey(const ValueKey("rename-pattern-value")))
      .data!
      .replaceAll("\u200B", "");

  Finder word(int i) => find.byKey(ValueKey("rename-pattern-token-$i"));

  // Returns the texts of the filled chips of the pattern.
  List<String> chosenWords(WidgetTester tester) => [
    for (int i = 0; word(i).evaluate().isNotEmpty; i++)
      if (tester.widget<Tappable>(word(i)).color != Colors.transparent)
        tester.widget<Text>(find.descendant(of: word(i), matching: find.byType(Text))).data!,
  ];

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

  testWidgets('creating from an external transaction offers a rule, which the full editor makes', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    String trip = await createZipRide(tester, db);
    expect(await displayNamesOf(tester, db, zipText), ["Zipride", "Zipride"]);

    await offerZipRide(tester, trip);
    expect(find.text(zipPrompt), findsOneWidget);
    expect(find.text(zipText), findsOneWidget);
    expect(find.text("Matches 2 bank and statement rows."), findsOneWidget);
    expect(find.text("Just This One"), findsOneWidget);
    expect(find.text("Never for This Merchant"), findsOneWidget);
    expect(find.text("Manage Rules"), findsOneWidget);

    await createRule(tester);
    expect(find.text("New Rule"), findsOneWidget);
    expect(patternValue(tester), "ZIPRIDE*");
    expect(chosenWords(tester), ["ZIPRIDE"]);
    expect(textOf(tester, "rename-rule-name"), "ZipRide");
    // The category the user chose for the transaction.
    expect(categoryOf(tester), "Transport");
    expect(find.text(zipText), findsWidgets);
    expect(find.text("2 titles still look like merchant text"), findsOneWidget);
    expect(await storedRules(tester, db), isEmpty);

    await tapSave(tester);
    expect(editor, findsNothing);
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

    // Past titles stay until the user picks them from the offer.
    for (String pk in ["old1", "old2"]) {
      expect((await transaction(tester, db, pk)).name, "Zipride*trip");
    }
    expect((await transaction(tester, db, "own")).name, "ZipRide to the airport");
    expect(find.text("Rule saved. Rename 2 past transactions too?"), findsOneWidget);
    await drainSnackbars(tester);
  });

  testWidgets('the offer after a save renames only the ticked past transactions', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    String trip = await createZipRide(tester, db);
    await offerZipRide(tester, trip);
    await createRule(tester);
    await tapSave(tester);
    await tester.tap(find.text("Rule saved. Rename 2 past transactions too?"));
    await finishWork(tester);

    expect(find.byKey(const ValueKey("rename-past-row-own")), findsNothing);
    await tester.tap(find.byKey(const ValueKey("rename-past-row-old2")));
    await tester.pump();
    await tapKey(tester, "rename-past-rename");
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

  testWidgets('a rule saved by renaming past transactions closes the prompt when the editor closes', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    String trip = await createZipRide(tester, db);
    await offerZipRide(tester, trip);
    await createRule(tester);
    // Without the category, the past transactions keep theirs.
    await tapKey(tester, "rename-rule-remove-category");
    await tapKey(tester, "rename-rule-past");
    await tapKey(tester, "rename-past-rename");
    expect((await storedRules(tester, db)).single.categoryFk, isNull);
    for (String pk in ["old1", "old2"]) {
      Transaction t = await transaction(tester, db, pk);
      expect(t.name, "ZipRide");
      expect(t.categoryFk, "food");
    }
    expect(find.text("Renamed 2 transactions"), findsOneWidget);

    await leaveEditor(tester);
    expect(find.text(zipPrompt), findsNothing);
    expect(await storedRules(tester, db), hasLength(1));
    await drainSnackbars(tester);
  });

  testWidgets('leaving the editor makes no rule and comes back to the prompt', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    String trip = await createZipRide(tester, db);
    await offerZipRide(tester, trip);
    await createRule(tester);
    await tester.enterText(field("rename-rule-name"), "Zip");
    await leaveEditor(tester);
    expect(find.text(zipPrompt), findsOneWidget);
    expect(await storedRules(tester, db), isEmpty);
    expect(renamePromptSnoozed(zipKey), isFalse);
    // The transaction keeps the title that the user typed.
    expect((await transaction(tester, db, "new")).name, "ZipRide");

    // The other answers are still there.
    await tapKey(tester, "rename-prompt-just-this-one");
    expect(find.text(zipPrompt), findsNothing);
    expect(renamePromptSnoozed(zipKey), isTrue);
    expect(await storedRules(tester, db), isEmpty);
    expect((await transaction(tester, db, "new")).name, "ZipRide");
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
    await createRule(tester);
    expect(patternValue(tester), "ZIPRIDE*");
    expect(textOf(tester, "rename-rule-name"), "ZipRide");
    expect(find.text("1 title still looks like merchant text"), findsOneWidget);
    await tapSave(tester);
    expect((await storedRules(tester, db)).single.origin, RenameRuleOrigin.learned);
    expect(await displayNamesOf(tester, db, zipText), ["ZipRide", "ZipRide"]);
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
    // The chosen category is filled in, also when associated titles would pick the same one.
    await createRule(tester);
    expect(categoryOf(tester), "Food");
    await tapSave(tester);
    expect((await storedRules(tester, db)).single.categoryFk, "food");
    await drainSnackbars(tester);
  });

  // Links the trip of November 10 to "old1", whose title the user changed from "Zipride*trip" to
  // "ZipRide", and opens the rule editor through the snackbar and the prompt.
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
    await createRule(tester);
  }

  testWidgets('an edited title fills in the category the user chose', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(tester, db);
    await editLinkedTitle(tester, db, oldCategory: "transport", category: "transport");
    expect(categoryOf(tester), "Transport");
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
    expect(categoryOf(tester), "None");
    await tapSave(tester);
    expect((await storedRules(tester, db)).single.categoryFk, isNull);
    // No past title qualifies, so the message only says that the rule is saved.
    expect(find.text("Rule saved"), findsOneWidget);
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
    // Each payment names the template that read it.
    await db
        .update(db.externalSourceRows)
        .write(ExternalSourceRowsCompanion(parserVersion: Value("notification:$template")));
  });

  testWidgets('a category that the notification template filled in is not offered', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await defaultToFood(tester, db, await seed(tester, db));
    await editLinkedTitle(tester, db, oldCategory: "food", category: "food");
    expect(categoryOf(tester), "None");
    await drainSnackbars(tester);
  });

  testWidgets('the template\'s category is offered once the edit chooses it', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await defaultToFood(tester, db, await seed(tester, db));
    await editLinkedTitle(tester, db, oldCategory: "transport", category: "food");
    expect(categoryOf(tester), "Food");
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
    expect(categoryOf(tester), "Food");
    await tapSave(tester);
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
      await createRule(tester);
      expect(categoryOf(tester), "None");
      await drainSnackbars(tester);
    });
  }

  // Picks "Starts with" or "Contains". SelectChips measures its first chip with a hidden copy.
  Future<void> pickMode(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).last);
    await finishWork(tester);
  }

  testWidgets('a pattern of separate words is offered, edited, saved and opened again', (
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

    await createRule(tester);
    expect(patternValue(tester), "VEL*LAKESIDE*");
    expect(chosenWords(tester), ["VEL", "LAKESIDE"]);
    expect(find.text("Matches 2"), findsOneWidget);
    expect(find.text("VEL 0112 LAKESIDE C2"), findsOneWidget);
    expect(find.text("now Vel 0112 Lakeside C2"), findsOneWidget);
    expect(find.text("CINEMA LAKESIDE"), findsNothing);

    // Leaving the first word out turns the pattern into "Contains" until it is chosen again.
    await tapKey(tester, "rename-pattern-token-0");
    expect(patternValue(tester), "*LAKESIDE*");
    expect(find.text("Matches 5"), findsOneWidget);
    expect(find.text("and 1 more"), findsOneWidget);
    // The last chosen word stays.
    await tapKey(tester, "rename-pattern-token-2");
    expect(patternValue(tester), "*LAKESIDE*");
    await tapKey(tester, "rename-pattern-token-0");
    expect(patternValue(tester), "VEL*LAKESIDE*");
    await pickMode(tester, "Contains");
    expect(patternValue(tester), "*VEL*LAKESIDE*");

    await tapKey(tester, "rename-pattern-token-3");
    await tapKey(tester, "rename-pattern-token-2");
    expect(patternValue(tester), "*VEL*C5*");
    await tapKey(tester, "rename-pattern-token-2");
    await tapKey(tester, "rename-pattern-token-3");
    await pickMode(tester, "Starts with");
    expect(patternValue(tester), "VEL*LAKESIDE*");
    await tapSave(tester);
    MerchantRenameRule rule = (await storedRules(tester, db)).single;
    expect(rule.pattern, "VEL*LAKESIDE*");
    expect(await displayNamesOf(tester, db, "VEL 0047 LAKESIDE C5"), ["Velmart"]);
    expect(await displayNamesOf(tester, db, "VEL 0112 LAKESIDE C2"), ["Velmart"]);
    expect(await displayNamesOf(tester, db, "VELVET ROOM"), ["Velvet Room"]);
    expect(await displayNamesOf(tester, db, "CINEMA LAKESIDE"), ["Cinema Lakeside"]);
    await drainSnackbars(tester);

    // The saved rule opens with the words of its example.
    await openWith(
      tester,
      (context) => pushRoute(context, EditRenameRulePage(rulePk: rule.merchantRenameRulePk)),
    );
    expect(chosenWords(tester), ["VEL", "LAKESIDE"]);
  });

  testWidgets('the words of a facilitator\'s merchant make a pattern, with the guards inline', (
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

    await createRule(tester);
    // No category was chosen, so the editor starts without one.
    expect(categoryOf(tester), "None");
    expect(patternValue(tester), "*GADGETHUB*");
    expect(find.text("Matches 1"), findsOneWidget);
    expect(find.text("now Gadgethub.ro"), findsOneWidget);

    await tapKey(tester, "rename-pattern-token-2");
    expect(patternValue(tester), "*GADGETHUB.RO*");
    // Dropping GADGETHUB leaves RO, too short to be safe.
    await tapKey(tester, "rename-pattern-token-1");
    expect(patternValue(tester), "*RO*");
    expect(
      find.text("Too short to be safe. Use at least 3 letters or digits."),
      findsOneWidget,
    );
    await tapSave(tester);
    expect(editor, findsOneWidget);
    expect(await storedRules(tester, db), isEmpty);
    // "Starts with" chooses the first word.
    await pickMode(tester, "Starts with");
    expect(patternValue(tester), "PAYFLOW*RO*");
    await tapKey(tester, "rename-pattern-token-1");
    expect(patternValue(tester), "PAYFLOW*GADGETHUB.RO*");
    expect(find.byKey(const ValueKey("rename-rule-too-short")), findsNothing);

    await tapSave(tester);
    expect((await storedRules(tester, db)).single.pattern, "PAYFLOW*GADGETHUB.RO*");
    await drainSnackbars(tester);
  });

  // Types a name in the sheet of "Rename merchant" and taps Next.
  Future<void> nameMerchant(WidgetTester tester, String name) async {
    expect(find.text("Rename Merchant"), findsOneWidget);
    await tester.enterText(field("rename-merchant-name"), name);
    await tester.tap(find.text("Next"));
    await finishWork(tester);
  }

  Finder prompt = find.byType(RenameRulePromptSheet);

  testWidgets('"Rename merchant" asks for the name, then makes the rule in the full editor', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(tester, db);
    String fresh = await externalOf(tester, db, "FRESHMART 0423 LAKESIDE", day: 4);
    await openWith(
      tester,
      (context) => pushRoute(context, ExternalTransactionPage(externalTransactionPk: fresh)),
    );
    Finder nameSource(String text) => find.descendant(
      of: find.byKey(const ValueKey("external-merged-rule")),
      matching: find.text(text, findRichText: true),
    );
    expect(nameSource("Name from merchant text FRESHMART 0423 LAKESIDE"), findsOneWidget);
    await tester.tap(find.byIcon(Icons.more_vert_rounded).last);
    await finishWork(tester);
    await tester.tap(find.text("Rename Merchant"));
    await finishWork(tester);
    await nameMerchant(tester, "FreshMart");

    expect(prompt, findsNothing);
    expect(editor, findsOneWidget);
    expect(find.text("New Rule"), findsOneWidget);
    expect(patternValue(tester), "FRESHMART*");
    expect(chosenWords(tester), ["FRESHMART"]);
    expect(textOf(tester, "rename-rule-name"), "FreshMart");
    expect(categoryOf(tester), "None");
    await tapSave(tester);
    expect(editor, findsNothing);
    expect(find.text("Rename Merchant"), findsNothing);
    MerchantRenameRule rule = (await storedRules(tester, db)).single;
    expect(rule.pattern, "FRESHMART*");
    expect(rule.displayName, "FreshMart");
    expect(rule.origin, RenameRuleOrigin.learned);
    expect(rule.externalAccountFk, isNull);
    expect(rule.examples, ["FRESHMART 0423 LAKESIDE"]);
    expect(await displayNamesOf(tester, db, "FRESHMART 0423 LAKESIDE"), [
      "FreshMart",
      "FreshMart",
    ]);
    // Without past titles to rename, no message shows: the page behind the editor shows the new name and its rule.
    expect(snackbarQueue(), isEmpty);
    expect(nameSource("Renamed by rule FRESHMART* → FreshMart"), findsOneWidget);
    expect(find.text("FreshMart"), findsWidgets);
  });

  testWidgets('leaving the editor after "Rename merchant" asks for the name again', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(tester, db);
    String fresh = await externalOf(tester, db, "FRESHMART 0423 LAKESIDE", day: 4);
    await openWith(tester, (context) => renameMerchant(context, externalTransactionPk: fresh));
    await nameMerchant(tester, "FreshMart");
    await leaveEditor(tester);
    expect(prompt, findsNothing);
    expect(textOf(tester, "rename-merchant-name"), "FreshMart");
    expect(await storedRules(tester, db), isEmpty);
    expect(await displayNamesOf(tester, db, "FRESHMART 0423 LAKESIDE"), [
      "Freshmart 0423 Lakeside",
      "Freshmart 0423 Lakeside",
    ]);

    // Closing the sheet ends it, with nothing stored.
    Navigator.of(tester.element(field("rename-merchant-name"))).pop();
    await finishWork(tester);
    expect(find.text("Rename Merchant"), findsNothing);
    expect(await storedRules(tester, db), isEmpty);
    expect(renamePromptSnoozed("FRESHMART 0423 LAKESIDE"), isFalse);
  });

  testWidgets('"Rename merchant" on a person makes a manual rule', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(tester, db);
    String transfer = await externalOf(tester, db, "ILINCA BRAD");
    await openWith(tester, (context) => renameMerchant(context, externalTransactionPk: transfer));
    await nameMerchant(tester, "Ilinca");
    expect(editor, findsOneWidget);
    expect(patternValue(tester), "ILINCA*");
    await leaveEditor(tester);
    expect(await storedRules(tester, db), isEmpty);
    expect(find.text("Rename Merchant"), findsOneWidget);
    expect(textOf(tester, "rename-merchant-name"), "Ilinca");

    await tester.tap(find.text("Next"));
    await finishWork(tester);
    await tapSave(tester);
    expect(find.text("Rename Merchant"), findsNothing);
    MerchantRenameRule rule = (await storedRules(tester, db)).single;
    expect((rule.pattern, rule.displayName), ("ILINCA*", "Ilinca"));
    expect(rule.origin, RenameRuleOrigin.manual);
    expect(await displayNamesOf(tester, db, "ILINCA BRAD"), ["Ilinca"]);
    await drainSnackbars(tester);
  });

  testWidgets('the name fields start no new capital after a space', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await seed(tester, db);
    // Like the title field of a transaction, they ask the keyboard for a capital at the start only.
    void expectSentences(String key) => expect(
      tester.widget<EditableText>(field(key)).textCapitalization,
      TextCapitalization.sentences,
    );
    String fresh = await externalOf(tester, db, "FRESHMART 0423 LAKESIDE", day: 4);
    await openWith(tester, (context) => renameMerchant(context, externalTransactionPk: fresh));
    expectSentences("rename-merchant-name");
    await nameMerchant(tester, "FreshMart");
    expectSentences("rename-rule-name");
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
      expect(patternValue(tester), "FRESHMART*");
      expect(textOf(tester, "rename-rule-name"), "Fresh Corner");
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
          categoryFk: const Value("food"),
          origin: RenameRuleOrigin.manual,
          examples: const Value(["ZIPRIDE *TRIP AMSTERDAM"]),
        ),
      ),
    );
    expect(await displayNamesOf(tester, db, zipText), ["Zip", "Zip"]);
    await cashcaval(tester, db, "old3", "Zip");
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
    await createRule(tester);
    expect(find.text("Edit Rule"), findsOneWidget);
    expect(textOf(tester, "rename-rule-name"), "ZipRide");
    expect(categoryOf(tester), "Food");
    await leaveEditor(tester);
    expect((await storedRules(tester, db)).single.displayName, "Zip");

    await createRule(tester);
    await tapSave(tester);
    MerchantRenameRule rule = (await storedRules(tester, db)).single;
    expect(rule.merchantRenameRulePk, "zip");
    expect(rule.displayName, "ZipRide");
    expect(rule.categoryFk, "food");
    expect(rule.origin, RenameRuleOrigin.manual);
    expect(rule.examples, ["ZIPRIDE *TRIP AMSTERDAM", zipText]);
    // A title that equals the merchant's old name counts.
    expect(find.text("Rule saved. Rename 3 past transactions too?"), findsOneWidget);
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
    await createRule(tester);
    await tapSave(tester);
    expect(shown, hasLength(1));
    expect(shown.single.$3, isTrue);
    MerchantRenameRule rule = (await storedRules(tester, db))
        .firstWhere((r) => r.pattern == "ZIPRIDE*");
    expect(rule.priority, 1);
    expect(await displayNamesOf(tester, db, zipText), ["ZipRide", "ZipRide"]);
    await drainSnackbars(tester);
  });

  for (double scale in [1.0, 1.5]) {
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
      void expectInside(List<Finder> parts) {
        for (Finder part in parts) {
          Rect rect = tester.getRect(part);
          expect(rect.left, greaterThanOrEqualTo(0), reason: "$part");
          expect(rect.right, lessThanOrEqualTo(360), reason: "$part");
        }
        expect(tester.takeException(), isNull);
      }

      expectInside([
        for (String key in [
          "rename-prompt-merchant-text",
          "rename-prompt-just-this-one",
          "rename-prompt-create",
          "rename-prompt-never",
          "rename-prompt-manage",
        ])
          find.byKey(ValueKey(key)),
      ]);
      await createRule(tester);
      expect(patternValue(tester), "VEL*INTERNATIONALDEPARTURES*");
      for (int i in [2, 4, 7]) {
        await tapKey(tester, "rename-pattern-token-$i");
      }
      String pattern = "VEL*LAKESIDE*GROUNDFLOOR INTERNATIONALDEPARTURES*C5*";
      expect(patternValue(tester), pattern);
      expectInside([
        for (int i = 0; i < 8; i++) word(i),
        find.byKey(const ValueKey("rename-pattern-value")),
        find.byKey(const ValueKey("rename-pattern-as-text")),
      ]);

      await tapKey(tester, "rename-pattern-as-text");
      expect(textOf(tester, "rename-rule-pattern"), pattern);
      expectInside([
        field("rename-rule-pattern"),
        find.byKey(const ValueKey("rename-pattern-as-words")),
      ]);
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
      const String pattern = "WESTBROOK*DEPARTMENT*RIVERSIDE*CENTRE*";
      FinanceDatabase db = await openTestDatabase(tester);
      await seed(tester, db, more: [long]);
      await dbRun(
        tester,
        () => saveRenameRule(
          db,
          MerchantRenameRulesCompanion.insert(
            merchantRenameRulePk: const Value("ws"),
            pattern: pattern,
            displayName: "West Stores",
            origin: RenameRuleOrigin.manual,
          ),
        ),
      );
      await openWith(
        tester,
        (context) => pushRoute(context, const EditRenameRulePage(rulePk: "ws")),
        textScale: scale,
      );
      expect(chosenWords(tester), ["WESTBROOK", "DEPARTMENT", "RIVERSIDE", "CENTRE"]);
      expect(patternValue(tester), pattern);
      List<String> lines = linesOf(tester, find.byKey(const ValueKey("rename-pattern-value")));
      if (scale > 1) expect(lines.length, greaterThan(1));
      for (String line in lines.take(lines.length - 1)) {
        expect(line, matches(RegExp(r"[\s*]$")), reason: "$lines");
      }
      expect(tester.takeException(), isNull);
    });
  }
}

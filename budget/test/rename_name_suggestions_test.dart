import 'package:budget/database/tables.dart';
import 'package:budget/pages/renameRules/editRenameRulePage.dart';
import 'package:budget/pages/renameRules/renameNameField.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/merchantNames.dart';
import 'package:budget/struct/titleSuggestions.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// Suggestions for the name of a rename rule (docs/features/merchant-rename-rules.md §4.3, "Name
// suggestions"): the index and its ranking, the field on a 360 dp phone, and the editor around it.
// Titles and merchants are invented.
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

  List<String> titles(List<TitleSuggestion> found) => [for (TitleSuggestion s in found) s.title];

  group('TitleSuggestionIndex', () {
    // Seven uses of "ZipRide" over two spellings, a rule name, an associated title and some others.
    TitleSuggestionIndex index() => TitleSuggestionIndex(
      ruleNames: ['Zip Car', 'Freshmart Express'],
      titles: [
        for (int i = 0; i < 5; i++) ('ZipRide', DateTime(2026, 10, i + 1)),
        ('Zipride', DateTime(2026, 11, 1)),
        ('zipride', DateTime(2026, 11, 2)),
        ('Café Luna', DateTime(2026, 11, 3)),
        ('Cafe Luna', DateTime(2026, 11, 4)),
        ('Cafe Luna', DateTime(2026, 11, 5)),
        ('Lazy Zip', DateTime(2026, 9, 1)),
        ('Pizza', DateTime(2026, 11, 6)),
      ],
      associatedTitles: ['Zipline Park', 'Pizza', 'Cinema'],
    );

    test('puts names that start with the text before names that contain it', () {
      expect(titles(index().suggest('zip')), ['Zip Car', 'ZipRide', 'Zipline Park', 'Lazy Zip']);
    });

    test('ranks rules first, then transactions by use and recency, then associated titles', () {
      TitleSuggestionIndex ranked = TitleSuggestionIndex(
        ruleNames: ['Gym Pass'],
        titles: [
          ('Gym Bag', DateTime(2026, 11, 1)),
          ('Gym Day', DateTime(2026, 11, 9)),
          ('Gym Day', DateTime(2026, 11, 8)),
          ('Gym Shoes', DateTime(2026, 11, 20)),
          ('Gym Towel', DateTime(2026, 11, 2)),
          ('Gym Towel', DateTime(2026, 11, 3)),
        ],
        associatedTitles: ['Gym Ball'],
      );
      List<TitleSuggestion> found = ranked.suggest('gym');
      expect(titles(found), [
        'Gym Pass',
        // Two uses each: the more recent last use first.
        'Gym Day',
        'Gym Towel',
        // One use each: the more recent first.
        'Gym Shoes',
        'Gym Bag',
        'Gym Ball',
      ]);
      expect(
        [for (TitleSuggestion s in found) s.source],
        [
          TitleSuggestionSource.rule,
          TitleSuggestionSource.transaction,
          TitleSuggestionSource.transaction,
          TitleSuggestionSource.transaction,
          TitleSuggestionSource.transaction,
          TitleSuggestionSource.associated,
        ],
      );
    });

    test('ignores case, diacritics and extra spaces when matching', () {
      expect(titles(index().suggest('CAFE')), ['Cafe Luna']);
      expect(titles(index().suggest('café lu')), ['Cafe Luna']);
      expect(titles(index().suggest('  mart   ex ')), ['Freshmart Express']);
      expect(titles(index().suggest('ZIPLINE')), ['Zipline Park']);
    });

    test('shows one entry for case variants, in the spelling used most', () {
      expect(titles(index().suggest('zipr')), ['ZipRide']);
      expect(titles(index().suggest('luna')), ['Cafe Luna']);
    });

    test('hides the name that equals the text, but not one that differs in case', () {
      expect(titles(index().suggest('Zip Car')), isEmpty);
      expect(titles(index().suggest('zip car')), ['Zip Car']);
      expect(titles(index().suggest('ZipRide')), isEmpty);
    });

    test('caps the list', () {
      TitleSuggestionIndex many = TitleSuggestionIndex(
        titles: [for (int i = 0; i < 40; i++) ('Snack $i', DateTime(2026, 1, 1))],
      );
      expect(many.suggest('snack'), hasLength(6));
      expect(many.suggest('snack', limit: 3), hasLength(3));
    });

    test('never suggests merchant text', () {
      TitleSuggestionIndex raw = TitleSuggestionIndex(
        titles: [
          ('ZIPRIDE *TRIP', null),
          ('barshaker.ro', null),
          ('EA*BARSHAKER.RO', null),
          ('ZipRide', null),
        ],
      );
      expect(titles(raw.suggest('zip')), ['ZipRide']);
      expect(raw.suggest('bar'), isEmpty);
    });

    test('offers the merchant names while the text is empty, without repeats', () {
      List<TitleSuggestion> found = index().suggest(
        '  ',
        merchantNames: ['Barshaker.ro', 'Barshaker', 'barshaker.ro', ''],
      );
      expect(titles(found), ['Barshaker.ro', 'Barshaker']);
      expect(found.every((s) => s.source == TitleSuggestionSource.merchant), isTrue);
      expect(index().suggest(''), isEmpty);
    });

    group('categories', () {
      const food = (main: 'food', sub: null);
      const taxi = (main: 'transport', sub: 'taxi');
      const bus = (main: 'transport', sub: 'bus');

      TitleSuggestion only(TitleSuggestionIndex index, String typed) => index.suggest(typed).single;

      test('takes the category of a rule name', () {
        TitleSuggestionIndex index = TitleSuggestionIndex(
          ruleNames: ['Zip Car', 'Zip Plain'],
          ruleCategories: {'Zip Car': taxi},
        );
        expect(only(index, 'zip c').category, taxi);
        expect(only(index, 'zip p').category, isNull);
      });

      test('takes the category its transactions use most', () {
        TitleSuggestionIndex index = TitleSuggestionIndex(
          titles: [('Zip Ride', null), ('zip ride', null), ('ZIP RIDE', null), ('Zip Snack', null)],
          titleCategories: [
            ('Zip Ride', taxi),
            ('zip ride', bus),
            ('ZIP RIDE', bus),
            ('Zip Snack', food),
          ],
        );
        expect(only(index, 'zip r').category, bus);
        expect(only(index, 'zip s').category, food);
      });

      test('prefers the rule, then the transactions, then the associated title', () {
        TitleSuggestionIndex index = TitleSuggestionIndex(
          ruleNames: ['Zip Car'],
          titles: [('Zip Car', null), ('Zip Bus', null)],
          associatedTitles: ['Zip Car', 'Zip Bus', 'Zip Pie'],
          ruleCategories: {'Zip Car': taxi},
          titleCategories: [('Zip Car', food), ('Zip Bus', bus)],
          associatedCategories: {'Zip Car': food, 'Zip Bus': food, 'Zip Pie': food},
        );
        expect(only(index, 'zip c').category, taxi);
        expect(only(index, 'zip b').category, bus);
        expect(only(index, 'zip p').category, food);
      });

      test('ignores categories of titles the index does not hold', () {
        TitleSuggestionIndex index = TitleSuggestionIndex(
          titles: [('Zip Ride', null)],
          titleCategories: [('ZIPRIDE *TRIP', taxi), ('Elsewhere', food)],
        );
        expect(only(index, 'zip').category, isNull);
        expect(index.suggest('else'), isEmpty);
      });

      test('has none for merchant names', () {
        expect(
          TitleSuggestionIndex().suggest('', merchantNames: ['Barshaker']).single.category,
          isNull,
        );
      });
    });

    test('has nothing for text that no title holds', () {
      expect(index().suggest('xylophone'), isEmpty);
    });

    test('marks where the text occurs', () {
      TitleSuggestion found = index().suggest('LUNA').single;
      expect(
        found.title.substring(found.matchStart!, found.matchStart! + found.matchLength),
        'Luna',
      );
    });

    test('stays quick with thousands of titles', () {
      TitleSuggestionIndex big = TitleSuggestionIndex(
        titles: [for (int i = 0; i < 20000; i++) ('Shop number $i item', DateTime(2026, 1, 1))],
      );
      Stopwatch watch = Stopwatch()..start();
      for (int i = 0; i < 50; i++) {
        big.suggest('number 1$i');
      }
      expect(watch.elapsedMilliseconds / 50, lessThan(60));
    });
  });

  group('merchantNameChoices', () {
    test('offers a domain with and without its suffix', () {
      expect(merchantNameChoices('EA*BARSHAKER.RO'), ['Barshaker.ro', 'Barshaker']);
      expect(merchantNameChoices('BOOKNOOK.IO AMSTERDAM NL'), [
        'Booknook.io Amsterdam',
        'Booknook Amsterdam',
      ]);
      expect(merchantNameChoices('PAYPAL *WEBSHOP.CO.UK'), ['Webshop.co.uk', 'Webshop']);
    });

    test('offers one name for other texts', () {
      expect(merchantNameChoices('ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL'), ['Zipride']);
      expect(merchantNameChoices(''), isEmpty);
    });
  });

  group('RenameNameField', () {
    TitleSuggestionIndex phoneIndex() => TitleSuggestionIndex(
      ruleNames: ['Zip Car'],
      titles: [
        for (int i = 0; i < 3; i++) ('ZipRide', DateTime(2026, 10, i + 1)),
        ('Zipline Park', DateTime(2026, 9, 1)),
        ('Zip Code Class', DateTime(2026, 9, 2)),
        ('Lazy Zip Day', DateTime(2026, 9, 3)),
        ('Quick Zip Order', DateTime(2026, 9, 4)),
        ('Another Zip Thing', DateTime(2026, 9, 5)),
      ],
    );

    // A field above enough content that the page scrolls, as the editor does.
    Future<TextEditingController> pumpField(
      WidgetTester tester, {
      double textScale = 1,
      double keyboard = 0,
      List<String> merchantNames = const [],
    }) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      addTearDown(tester.view.reset);
      TextEditingController controller = TextEditingController();
      addTearDown(controller.dispose);
      await pumpExternalApp(
        tester,
        Scaffold(
          body: ListView(
            children: [
              const SizedBox(height: 60),
              RenameNameField(
                key: const ValueKey("name"),
                controller: controller,
                index: phoneIndex(),
                labelText: "Name",
                merchantNames: merchantNames,
              ),
              const SizedBox(height: 900),
            ],
          ),
        ),
        textScale: textScale,
      );
      return controller;
    }

    Finder suggestion(int i) => find.byKey(ValueKey("rename-rule-name-suggestion-$i"));

    // The list grows over an animation that starts on the frame after the text changes.
    Future<void> pumpList(WidgetTester tester) async {
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> focusAndType(WidgetTester tester, String text) async {
      await tester.tap(find.byType(EditableText));
      await tester.pump();
      if (text.isNotEmpty) await tester.enterText(find.byType(EditableText), text);
      await pumpList(tester);
    }

    testWidgets('lists suggestions in rank order while the field has focus', (tester) async {
      await pumpField(tester);
      expect(suggestion(0), findsNothing);
      await focusAndType(tester, 'zip');
      expect(
        [
          for (int i = 0; i < 6; i++)
            tester
                .widget<Text>(find.descendant(of: suggestion(i), matching: find.byType(Text)))
                .textSpan!
                .toPlainText(),
        ],
        [
          'Zip Car',
          'ZipRide',
          'Zip Code Class',
          'Zipline Park',
          'Another Zip Thing',
          'Quick Zip Order',
        ],
      );
      expect(suggestion(6), findsNothing);
    });

    testWidgets('tapping a suggestion fills the field, keeps focus and hides the list', (
      tester,
    ) async {
      TextEditingController controller = await pumpField(tester);
      await focusAndType(tester, 'zip');
      await tester.tap(suggestion(1));
      await pumpList(tester);
      expect(controller.text, 'ZipRide');
      expect(controller.selection, const TextSelection.collapsed(offset: 7));
      expect(suggestion(0), findsNothing);
      expect(
        tester.state<EditableTextState>(find.byType(EditableText)).widget.focusNode.hasFocus,
        isTrue,
      );
      // Typing again brings the list back.
      await tester.enterText(find.byType(EditableText), 'Zip');
      await pumpList(tester);
      expect(suggestion(0), findsOneWidget);
    });

    testWidgets('shows nothing when no title matches or the field loses focus', (tester) async {
      await pumpField(tester);
      await focusAndType(tester, 'xylophone');
      expect(suggestion(0), findsNothing);
      await tester.enterText(find.byType(EditableText), 'zip');
      await pumpList(tester);
      expect(suggestion(0), findsOneWidget);
      FocusManager.instance.primaryFocus?.unfocus();
      await pumpList(tester);
      expect(suggestion(0), findsNothing);
    });

    testWidgets('suggests the merchant names while the field is empty', (tester) async {
      TextEditingController controller = await pumpField(
        tester,
        merchantNames: ['Barshaker.ro', 'Barshaker'],
      );
      await focusAndType(tester, '');
      expect(suggestion(0), findsOneWidget);
      expect(suggestion(1), findsOneWidget);
      expect(suggestion(2), findsNothing);
      await tester.tap(suggestion(1));
      await pumpList(tester);
      expect(controller.text, 'Barshaker');
    });

    for (double scale in [1.0, 1.3, 1.5]) {
      testWidgets('keeps the list above the keyboard at 360 dp, text scale $scale', (tester) async {
        await pumpField(tester, textScale: scale, keyboard: 300);
        await focusAndType(tester, 'zip');
        expect(tester.takeException(), isNull);
        // The room is the 340 dp above the keyboard. The field stays in view with its rows.
        expect(tester.getRect(find.byType(EditableText)).top, greaterThanOrEqualTo(0));
        int rows = 0;
        while (suggestion(rows).evaluate().isNotEmpty) {
          rows++;
        }
        expect(rows, inInclusiveRange(3, 6));
        Rect first = tester.getRect(suggestion(0));
        Rect last = tester.getRect(suggestion(rows - 1));
        expect(last.bottom, lessThanOrEqualTo(340.5));
        expect(first.left, greaterThanOrEqualTo(0));
        expect(first.right, lessThanOrEqualTo(360));
        for (int i = 1; i < rows; i++) {
          expect(
            tester.getRect(suggestion(i)).top,
            greaterThanOrEqualTo(tester.getRect(suggestion(i - 1)).bottom - 0.5),
          );
        }
      });
    }

    testWidgets('shows the full 6 rows when the keyboard is down', (tester) async {
      await pumpField(tester);
      await focusAndType(tester, 'zip');
      expect(suggestion(5), findsOneWidget);
      expect(suggestion(6), findsNothing);
    });
  });

  group('the rule editor', () {
    Future<void> seed(WidgetTester tester, FinanceDatabase db) => dbRun(tester, () async {
      ExternalAccount account = (await seedCardAccount(db)).$1;
      await db
          .into(db.categories)
          .insert(
            CategoriesCompanion.insert(
              categoryPk: const Value("transport"),
              name: "Transport",
              order: 1,
            ),
          );
      await db
          .into(db.categories)
          .insert(
            CategoriesCompanion.insert(
              categoryPk: const Value("taxi"),
              name: "Taxi",
              order: 0,
              mainCategoryPk: const Value("transport"),
            ),
          );
      ExternalSource source = await db.externalAccountsDao.sourceOfKind(
        account.externalAccountPk,
        ExternalSourceKind.notification,
        label: "Notifications",
      );
      ParsedRow row(int day, String text) => ParsedRow(
        eventDate: DateTime(2026, 11, day, 12),
        eventTimeKnown: true,
        amount: -10.0 * day,
        counterparty: text,
        sourceId: "n:$day:$text",
      );
      await ExternalImporter(db).apply(
        ExternalImportRequest(
          accountPk: account.externalAccountPk,
          sourcePk: source.externalSourcePk,
          rows: [
            row(3, "EA*BARSHAKER.RO"),
            row(4, "EA*BARSHAKER.RO"),
            row(5, "ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL"),
          ],
        ),
      );
      await db
          .into(db.associatedTitles)
          .insert(
            AssociatedTitlesCompanion.insert(
              associatedTitlePk: const Value("t1"),
              title: "Barbecue Night",
              categoryFk: "food",
              order: 0,
            ),
          );
      for (int i = 0; i < 3; i++) {
        await db
            .into(db.transactions)
            .insert(
              TransactionsCompanion.insert(
                transactionPk: Value("tx$i"),
                name: "Bar Tab",
                amount: -10,
                note: "",
                categoryFk: "food",
                walletFk: const Value("card"),
                dateCreated: Value(DateTime(2026, 9, i + 1)),
              ),
            );
      }
      await db.externalAccountsDao.saveRule(
        MerchantRenameRulesCompanion.insert(
          merchantRenameRulePk: const Value("r1"),
          pattern: "BOOKNOOK*",
          displayName: "Bar Books",
          categoryFk: const Value("transport"),
          subCategoryFk: const Value("taxi"),
          origin: RenameRuleOrigin.manual,
        ),
      );
      await db.externalAccountsDao.saveRule(
        MerchantRenameRulesCompanion.insert(
          merchantRenameRulePk: const Value("r2"),
          pattern: "GYMCLUB*",
          displayName: "Gym Club",
          categoryFk: const Value("food"),
          origin: RenameRuleOrigin.manual,
        ),
      );
    });

    Future<void> openEditor(WidgetTester tester, {String? pattern, double textScale = 1}) async {
      await pumpAndOpen(
        tester,
        (context) async => Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => EditRenameRulePage(initialPattern: pattern))),
        textScale: textScale,
      );
    }

    Finder nameField() => find.descendant(
      of: find.byKey(const ValueKey("rename-rule-name")),
      matching: find.byType(EditableText),
    );

    Finder suggestion(int i) => find.byKey(ValueKey("rename-rule-name-suggestion-$i"));

    testWidgets(
      'suggests the name of the merchant the pattern matches, with and without the domain',
      (tester) async {
        phoneScreen(tester, width: 360, height: 1200);
        FinanceDatabase db = await openTestDatabase(tester);
        await seed(tester, db);
        await openEditor(tester, pattern: "EA*BARSHAKER*");
        await tester.tap(nameField());
        await settle(tester);
        expect(
          find.descendant(of: suggestion(0), matching: find.text("Barshaker.ro")),
          findsOneWidget,
        );
        expect(
          find.descendant(of: suggestion(1), matching: find.text("Barshaker")),
          findsOneWidget,
        );
        await tester.tap(suggestion(1));
        await settle(tester);
        expect(tester.widget<EditableText>(nameField()).controller.text, "Barshaker");
      },
    );

    testWidgets('ranks rule names, then transaction titles, then associated titles while typing', (
      tester,
    ) async {
      phoneScreen(tester, width: 360, height: 1200);
      FinanceDatabase db = await openTestDatabase(tester);
      await seed(tester, db);
      await openEditor(tester, pattern: "NORTHGYM*");
      await tester.tap(nameField());
      await tester.enterText(nameField(), "bar");
      await settle(tester);
      expect(
        find.descendant(
          of: suggestion(0),
          matching: find.textContaining("Bar Books", findRichText: true),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: suggestion(1),
          matching: find.textContaining("Bar Tab", findRichText: true),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: suggestion(2),
          matching: find.textContaining("Barbecue Night", findRichText: true),
        ),
        findsOneWidget,
      );
      expect(suggestion(3), findsNothing);
    });

    group('category of a picked name', () {
      Finder categoryText(String text) => find.descendant(
        of: find.byKey(const ValueKey("rename-rule-category")),
        matching: find.text(text),
      );

      Future<void> typeAndPick(WidgetTester tester, String typed, String title) async {
        await tester.tap(nameField());
        await tester.enterText(nameField(), typed);
        await settle(tester);
        Finder row = find.ancestor(
          of: find.textContaining(title, findRichText: true),
          matching: find.byWidgetPredicate(
            (w) =>
                w.key is ValueKey &&
                '${(w.key as ValueKey).value}'.startsWith("rename-rule-name-suggestion-"),
          ),
        );
        await tester.tap(row.first);
        await settle(tester);
      }

      Future<void> open(WidgetTester tester, {String? rulePk}) async {
        phoneScreen(tester, width: 360, height: 1200);
        FinanceDatabase db = await openTestDatabase(tester);
        await seed(tester, db);
        await pumpAndOpen(
          tester,
          (context) async => Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => EditRenameRulePage(initialPattern: "NORTHGYM*", rulePk: rulePk),
            ),
          ),
        );
      }

      testWidgets('fills the category and subcategory of a rule name', (tester) async {
        await open(tester);
        expect(categoryText("Transport"), findsNothing);
        expect(categoryText("Food"), findsNothing);
        await typeAndPick(tester, "bar b", "Bar Books");
        expect(categoryText("Transport"), findsOneWidget);
        expect(tester.widget<EditableText>(nameField()).controller.text, "Bar Books");
        expect(find.text("Taxi"), findsWidgets);
      });

      testWidgets('fills the category of a transaction title', (tester) async {
        await open(tester);
        await typeAndPick(tester, "bar t", "Bar Tab");
        expect(categoryText("Food"), findsOneWidget);
      });

      testWidgets('fills the category of an associated title', (tester) async {
        await open(tester);
        await typeAndPick(tester, "barbe", "Barbecue Night");
        expect(categoryText("Food"), findsOneWidget);
      });

      testWidgets('replaces a category that an earlier pick filled', (tester) async {
        await open(tester);
        await typeAndPick(tester, "bar b", "Bar Books");
        expect(categoryText("Transport"), findsOneWidget);
        await typeAndPick(tester, "bar t", "Bar Tab");
        expect(categoryText("Food"), findsOneWidget);
        expect(categoryText("Transport"), findsNothing);
      });

      testWidgets('keeps a category that was already set', (tester) async {
        await open(tester, rulePk: "r2");
        expect(categoryText("Food"), findsOneWidget);
        await typeAndPick(tester, "bar b", "Bar Books");
        expect(categoryText("Food"), findsOneWidget);
        expect(categoryText("Transport"), findsNothing);
      });

      testWidgets('leaves the category alone for a merchant name', (tester) async {
        phoneScreen(tester, width: 360, height: 1200);
        FinanceDatabase db = await openTestDatabase(tester);
        await seed(tester, db);
        await openEditor(tester, pattern: "EA*BARSHAKER*");
        await tester.tap(nameField());
        await settle(tester);
        await tester.tap(suggestion(0));
        await settle(tester);
        expect(categoryText("Transport"), findsNothing);
        expect(categoryText("Food"), findsNothing);
      });
    });

    testWidgets('keeps the field and its suggestions above the keyboard on a 360 dp phone', (
      tester,
    ) async {
      phoneScreen(tester, width: 360, height: 640);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      FinanceDatabase db = await openTestDatabase(tester);
      await seed(tester, db);
      await openEditor(tester, pattern: "NORTHGYM*", textScale: 1.3);
      await tester.tap(nameField());
      await tester.enterText(nameField(), "bar");
      await settle(tester);
      expect(tester.takeException(), isNull);
      int rows = 0;
      while (suggestion(rows).evaluate().isNotEmpty) {
        rows++;
      }
      expect(rows, 3);
      expect(tester.getRect(nameField()).top, greaterThanOrEqualTo(0));
      expect(tester.getRect(suggestion(rows - 1)).bottom, lessThanOrEqualTo(340.5));
    });

    testWidgets('holds up at text scale 1.5 on a 360 dp phone', (tester) async {
      phoneScreen(tester, width: 360, height: 640);
      FinanceDatabase db = await openTestDatabase(tester);
      await seed(tester, db);
      await openEditor(tester, pattern: "EA*BARSHAKER*", textScale: 1.5);
      await tester.tap(nameField());
      await settle(tester);
      expect(suggestion(0), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

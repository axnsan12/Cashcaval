import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart' show TitleInput;
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/labels.dart';
import 'package:budget/widgets/browsableChips.dart';
import 'package:budget/widgets/linearGradientFadedEdges.dart';
import 'package:budget/widgets/openBottomSheet.dart' show getPopupBackgroundColor;
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// Filtering by people, next to tags (TP-32, TP-23): the query, the filter string, the filter sheet's
// row, the applied chips and the list setting. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  Future<List<String>> matching(FinanceDatabase db, SearchFilters filters) async =>
      (await (db.select(db.transactions)
                ..where((t) => db.onlyShowIfFollowsSearchFilters(t, filters,
                    joinedWithSubcategoriesTable: null,
                    joinedWithObjectiveLoans: null,
                    joinedWithCategories: false,
                    joinedWithBudgets: false,
                    joinedWithObjectives: false)))
              .get())
          .map((t) => t.transactionPk)
          .toList()
        ..sort();

  Person person(String pk, String name) => Person(
        personPk: pk,
        name: name,
        order: 0,
        archived: false,
        dateCreated: DateTime(2026),
      );

  group('the query', () {
    late FinanceDatabase db;
    setUp(() async {
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      for (String pk in ["a", "b", "c", "d"]) {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: Value(pk),
              name: pk,
              amount: -1,
              note: "",
              categoryFk: "0",
            ));
      }
      await db.into(db.tags).insert(TagsCompanion.insert(tagPk: Value("work"), name: "work", order: 0));
      for (var (String pk, String name) in [("dan", "Dan"), ("maria", "Maria")]) {
        await db.into(db.people).insert(PeopleCompanion.insert(personPk: Value(pk), name: name, order: 0));
      }
      await db.setTransactionPeople("a", ["dan"]);
      await db.setTransactionPeople("b", ["dan", "maria"]);
      await db.setTransactionPeople("c", ["maria"]);
      await db.setTransactionTags("a", ["work"]);
      await db.setTransactionTags("d", ["work"]);
    });
    tearDown(() => db.close());

    test('by one person', () async {
      expect(await matching(db, SearchFilters(personPks: ["dan"])), ["a", "b"]);
    });

    test('by any of several people', () async {
      expect(await matching(db, SearchFilters(personPks: ["dan", "maria"])), ["a", "b", "c"]);
    });

    test('by a tag', () async {
      expect(await matching(db, SearchFilters(tagPks: ["work"])), ["a", "d"]);
    });

    test('by a tag and a person, which both must match', () async {
      expect(await matching(db, SearchFilters(tagPks: ["work"], personPks: ["dan"])), ["a"]);
      expect(await matching(db, SearchFilters(tagPks: ["work"], personPks: ["maria"])), isEmpty);
    });

    test('with no people, nothing is left out', () async {
      expect(await matching(db, SearchFilters()), ["a", "b", "c", "d"]);
    });
  });

  group('the filter object', () {
    test('keeps the people through the string, copyWith and clearing', () {
      SearchFilters filters = SearchFilters(tagPks: ["work"], personPks: ["dan", "maria"]);
      expect(filters.isClear(), isFalse);
      SearchFilters loaded = SearchFilters()..loadFilterString(filters.getFilterString());
      expect(loaded.personPks, ["dan", "maria"]);
      expect(loaded.tagPks, ["work"]);
      expect(filters.copyWith(tagPks: ["x"]).personPks, ["dan", "maria"]);
      expect(filters.copyWith(personPks: ["maria"]).tagPks, ["work"]);
      filters.clearSearchFilters();
      expect(filters.personPks, isEmpty);
      expect(filters.isClear(), isTrue);
    });

    test('a filter with only people is not clear', () {
      expect(SearchFilters(personPks: ["dan"]).isClear(), isFalse);
    });

    test('an older filter string without people loads with none', () {
      SearchFilters loaded = SearchFilters()..loadFilterString("tagPks:-:work:-:");
      expect(loaded.personPks, isEmpty);
      expect(loaded.tagPks, ["work"]);
    });
  });

  group('the filter sheet and the applied chips', () {
    Widget providers(Widget child, {List<Person> people = const []}) => MultiProvider(
          providers: [
            Provider<AllTags>.value(value: AllTags(list: [], byTransactionPk: {})),
            Provider<AllPeople>.value(value: AllPeople(list: people, byTransactionPk: {})),
          ],
          child: child,
        );

    testWidgets('a People row sits in the sheet and toggles a person', (tester) async {
      await openTestDatabase(tester);
      phoneScreen(tester, width: 360, height: 2400);
      SearchFilters filters = SearchFilters();
      List<Person> people = [person("dan", "Dan"), person("maria", "Maria")];
      await pumpExternalApp(
        tester,
        Scaffold(
          body: SingleChildScrollView(
            child: providers(
              TransactionFiltersSelection(
                searchFilters: filters,
                setSearchFilters: (f) => filters = f,
                clearSearchFilters: () {},
              ),
              people: people,
            ),
          ),
        ),
      );
      Finder row = find.byWidgetPredicate((w) => w is BrowsableChips<Label>);
      expect(row, findsOneWidget);
      // The row is the one a transaction shows: choosing an item toggles it in the filters.
      BrowsableChips<Label> chips = tester.widget<BrowsableChips<Label>>(row);
      expect(chips.items.map((p) => p.name), ["Dan", "Maria"]);
      expect(chips.compact, isTrue);
      expect(find.text("@Dan"), findsWidgets);
      chips.onSelected(chips.items.first);
      await settle(tester);
      expect(filters.personPks, ["dan"]);
      expect(tester.widget<BrowsableChips<Label>>(row).getSelected(chips.items.first), isTrue);
      expect(tester.widget<BrowsableChips<Label>>(row).getSelected(chips.items.last), isFalse);
      chips.onSelected(chips.items.first);
      await settle(tester);
      expect(filters.personPks, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the tags and people rows are the last rows, above the text fields, and look the same',
        (tester) async {
      await openTestDatabase(tester);
      phoneScreen(tester, width: 360, height: 2400);
      await pumpExternalApp(
        tester,
        Scaffold(
          body: SingleChildScrollView(
            child: MultiProvider(
              providers: [
                Provider<AllTags>.value(
                  value: AllTags(list: [
                    Tag(tagPk: "g", name: "trip", dateCreated: DateTime(2026), order: 0, archived: false),
                  ], byTransactionPk: {}),
                ),
                Provider<AllPeople>.value(
                  value: AllPeople(list: [person("dan", "Dan")], byTransactionPk: {}),
                ),
              ],
              child: TransactionFiltersSelection(
                searchFilters: SearchFilters(),
                setSearchFilters: (f) {},
                clearSearchFilters: () {},
              ),
            ),
          ),
        ),
      );
      tester.takeException();
      Rect tags = tester.getRect(find.byKey(const ValueKey("filter-row-tag")));
      Rect people = tester.getRect(find.byKey(const ValueKey("filter-row-person")));
      Rect title = tester.getRect(find.byType(TitleInput).first);
      expect(tags.bottom, lessThanOrEqualTo(people.top));
      expect(people.bottom, lessThanOrEqualTo(title.top));
      // No other chip row sits between the people row and the text fields.
      int chips = find.byType(ChoiceChip).evaluate().length;
      for (int i = 0; i < chips; i++) {
        if (tester.getRect(find.byType(ChoiceChip).at(i)).top > people.bottom) {
          fail("a chip below the people row");
        }
      }
      Finder tagChip = find.descendant(
        of: find.byKey(const ValueKey("filter-row-tag")),
        matching: find.byType(ChoiceChip),
      );
      Finder personChip = find.descendant(
        of: find.byKey(const ValueKey("filter-row-person")),
        matching: find.byType(ChoiceChip),
      );
      expect(tester.getSize(tagChip.last).height, closeTo(28, 3));
      expect(tester.getSize(personChip.last).height, closeTo(28, 3));
      expect(find.text("#trip"), findsWidgets);
      expect(find.text("@Dan"), findsWidgets);
    });

    testWidgets('the sheet fits 360 dp at a larger text size', (tester) async {
      await openTestDatabase(tester);
      phoneScreen(tester, width: 360, height: 2400);
      await pumpExternalApp(
        tester,
        Scaffold(
          body: SingleChildScrollView(
            child: providers(
              TransactionFiltersSelection(
                searchFilters: SearchFilters(personPks: ["dan"]),
                setSearchFilters: (f) {},
                clearSearchFilters: () {},
              ),
              people: [person("dan", "Dan"), person("maria", "Maria")],
            ),
          ),
        ),
        textScale: 1.3,
      );
      Finder row = find.byWidgetPredicate((w) => w is BrowsableChips<Label>);
      expect(row, findsOneWidget);
      expect(tester.takeException(), isNull);
      Rect box = tester.getRect(row);
      expect(box.left, greaterThanOrEqualTo(0));
      expect(box.right, lessThanOrEqualTo(360));
    });

    testWidgets('the rows fade into the sheet colour, not the page colour', (tester) async {
      await openTestDatabase(tester);
      phoneScreen(tester, width: 360, height: 2400);
      await pumpExternalApp(
        tester,
        Scaffold(
          body: SingleChildScrollView(
            child: providers(
              TransactionFiltersSelection(
                searchFilters: SearchFilters(),
                setSearchFilters: (f) {},
                clearSearchFilters: () {},
              ),
              people: [person("dan", "Dan")],
            ),
          ),
        ),
      );
      BuildContext context = tester.element(find.byType(TransactionFiltersSelection));
      Finder fades = find.descendant(
          of: find.byType(BrowsableChips<Label>),
          matching: find.byType(LinearGradientFadedEdges));
      expect(fades, findsOneWidget);
      LinearGradientFadedEdges fade = tester.widget(fades);
      expect(fade.enableStart, isTrue);
      expect(fade.gradientColor, getPopupBackgroundColor(context));
    });

    testWidgets('the sheet has no People row without people', (tester) async {
      await openTestDatabase(tester);
      phoneScreen(tester, width: 360, height: 2400);
      await pumpExternalApp(
        tester,
        Scaffold(
          body: SingleChildScrollView(
            child: providers(
              TransactionFiltersSelection(
                searchFilters: SearchFilters(),
                setSearchFilters: (f) {},
                clearSearchFilters: () {},
              ),
            ),
          ),
        ),
      );
      expect(find.byWidgetPredicate((w) => w is BrowsableChips<Label>), findsNothing);
    });

    testWidgets('the applied chips show an @name for each chosen person', (tester) async {
      await openTestDatabase(tester);
      phoneScreen(tester, width: 360, height: 800);
      await pumpExternalApp(
        tester,
        Scaffold(
          body: providers(
            AppliedFilterChips(
              searchFilters: SearchFilters(personPks: ["dan"]),
              openFiltersSelection: () {},
              clearSearchFilters: () {},
            ),
            people: [person("dan", "Dan"), person("maria", "Maria")],
          ),
        ),
        textScale: 1.5,
      );
      await settle(tester);
      expect(find.text("@Dan"), findsOneWidget);
      expect(find.text("@Maria"), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('the list setting', () {
    testWidgets('people chips show unless the setting is off', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      Transaction t = await dbRun(tester, () async {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: Value("t"),
              name: "Lunch",
              amount: -5,
              note: "",
              categoryFk: "food",
              walletFk: Value("card"),
              dateCreated: Value(DateTime(2026, 3, 1)),
            ));
        return db.getTransactionFromPk("t");
      });
      AllPeople people = AllPeople(
        list: [person("dan", "Dan")],
        byTransactionPk: {"t": [person("dan", "Dan")]},
      );
      Widget build() => MultiProvider(
            providers: [
              Provider<AllWallets>.value(value: testAllWallets),
              Provider<AllTags>.value(value: AllTags(list: [], byTransactionPk: {})),
              Provider<AllPeople>.value(value: people),
            ],
            child: cashcavalTestApp(TransactionEntryTag(transaction: t)),
          );
      await loadTestSettings({"transactionEntryShowPeople": true});
      await tester.pumpWidget(build());
      expect(find.textContaining("Dan"), findsWidgets);
      await loadTestSettings({"transactionEntryShowPeople": false});
      await tester.pumpWidget(Container());
      await tester.pumpWidget(build());
      expect(find.textContaining("Dan"), findsNothing);
    });
  });
}

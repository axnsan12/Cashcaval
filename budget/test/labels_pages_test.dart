import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/editPeoplePage.dart';
import 'package:budget/pages/editTagsPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/widgets/fab.dart';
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

// The tags and people pages (TP-20 … TP-22, TP-40, TP-46 … TP-48, TP-50) and the chips of an entry (TP-23).
// Data is invented.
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

  Future<void> addPerson(
    FinanceDatabase db,
    WidgetTester tester,
    String pk,
    String name, {
    bool archived = false,
    int order = 0,
  }) => dbRun(
    tester,
    () => db.into(db.people).insert(
          PeopleCompanion.insert(
            personPk: Value(pk),
            name: name,
            order: order,
            archived: Value(archived),
            dateTimeModified: Value(DateTime(2026, 1, 1)),
          ),
        ),
  );

  Future<void> addTag(
    FinanceDatabase db,
    WidgetTester tester,
    String pk,
    String name, {
    int order = 0,
  }) => dbRun(
    tester,
    () => db.into(db.tags).insert(
          TagsCompanion.insert(
            tagPk: Value(pk),
            name: name,
            order: order,
            dateTimeModified: Value(DateTime(2026, 1, 1)),
          ),
        ),
  );

  Finder rowText(String text) => find.text(text);

  Future<void> openEditor(WidgetTester tester) async {
    await settle(tester);
    await tester.tap(find.byType(AddFAB).first);
    await settle(tester);
  }

  testWidgets('the people page lists the people with their usage, a count and a search', (tester) async {
    phoneScreen(tester, width: 400);
    FinanceDatabase db = await openTestDatabase(tester);
    await addPerson(db, tester, "p1", "Ana", order: 0);
    await addPerson(db, tester, "p2", "Bob", order: 1);
    await addPerson(db, tester, "p3", "Carl", order: 2, archived: true);
    await dbRun(tester, () async {
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value("t1"), name: "Dinner", amount: -5, note: "", categoryFk: "food"));
      await db.setTransactionPeople("t1", ["p1"]);
    });
    await pumpExternalApp(tester, const EditPeoplePage());

    expect(find.text("People"), findsWidgets);
    expect(rowText("@Ana"), findsOneWidget);
    expect(rowText("@Bob"), findsOneWidget);
    // Each row has room above and below its name.
    double pitch = tester.getTopLeft(rowText("@Bob")).dy - tester.getTopLeft(rowText("@Ana")).dy;
    expect(pitch, greaterThanOrEqualTo(56));
    // The sigil keeps clear of the rounded edge of its row.
    expect(tester.getTopLeft(rowText("@Ana")).dx, greaterThanOrEqualTo(33));
    expect(find.byKey(const ValueKey("labels-count")), findsOneWidget);
    expect(find.text("3 people · 1 archived"), findsOneWidget);
    // Ana's row ends with the number of transactions that use her.
    expect(find.text("1"), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey("labels-search")), "an");
    await settle(tester);
    expect(find.text("@Ana"), findsOneWidget);
    expect(find.text("@Bob"), findsNothing);
    expect(find.text("1 of 3"), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey("labels-search")), "@car");
    await settle(tester);
    expect(find.text("@Carl"), findsOneWidget);
  });

  testWidgets('the people page shows its empty state', (tester) async {
    phoneScreen(tester);
    await openTestDatabase(tester);
    await pumpExternalApp(tester, const EditPeoplePage());
    expect(find.text("No people found."), findsOneWidget);
  });

  testWidgets('a new person with a name that exists is refused, ignoring case', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await addPerson(db, tester, "p1", "Ana");
    await pumpExternalApp(tester, const EditPeoplePage());
    await openEditor(tester);

    await tester.enterText(find.byKey(const ValueKey("label-name")), "ana");
    await settle(tester);
    expect(find.text("A person with this name already exists"), findsOneWidget);
    await tester.tap(find.text("Add person").last);
    await settle(tester);
    expect(await dbRun(tester, () => db.select(db.people).get()), hasLength(1));
  });

  testWidgets('two quick taps save a new tag once and close only the editor', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await pumpExternalApp(tester, const EditTagsPage());
    await openEditor(tester);
    await tester.enterText(find.byType(EditableText).last, "spring");
    await settle(tester);
    Finder save = find.text("Add Tag").last;
    await tester.tap(save);
    await tester.tap(save, warnIfMissed: false);
    await settle(tester);
    expect((await dbRun(tester, () => db.select(db.tags).get())).map((tag) => tag.name), ["spring"]);
    expect(find.byType(EditTagsPage), findsOneWidget);
    expect(find.text("#spring"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a name that starts with a symbol is refused', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await pumpExternalApp(tester, const EditPeoplePage());
    await openEditor(tester);

    for (String bad in ["@dan", "#kfc", "_x", "-x"]) {
      await tester.enterText(find.byKey(const ValueKey("label-name")), bad);
      await settle(tester);
      expect(find.text("A name starts with a letter or a number"), findsOneWidget,
          reason: bad);
    }
    await tester.enterText(find.byKey(const ValueKey("label-name")), "Dan");
    await settle(tester);
    expect(find.text("A name starts with a letter or a number"), findsNothing);
    await tester.tap(find.text("Add person").last);
    await settle(tester);
    expect(
      (await dbRun(tester, () => db.select(db.people).get())).map((p) => p.name),
      ["Dan"],
    );
  });

  testWidgets('a name from old data that starts with a symbol keeps its colour edit, and a case edit saves',
      (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await addTag(db, tester, "g1", "!old", order: 0);
    await addTag(db, tester, "g2", "trip", order: 1);
    await pumpExternalApp(tester, const EditTagsPage());

    // Opening the editor of "!old" and saving leaves the name alone.
    await tester.tap(find.text("#!old"));
    await settle(tester);
    expect(find.text("A name starts with a letter or a number"), findsNothing);
    await tester.tap(find.text("Save Changes"));
    await settle(tester);
    expect((await dbRun(tester, () => db.select(db.tags).get())).map((t) => t.name),
        containsAll(["!old", "trip"]));

    // A change of case is a change of the same tag.
    await tester.tap(find.text("#trip"));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey("label-name")), "Trip");
    await settle(tester);
    expect(find.text("A tag with this name already exists"), findsNothing);
    await tester.tap(find.text("Save Changes"));
    await settle(tester);
    expect((await dbRun(tester, () => db.select(db.tags).get())).map((t) => t.name),
        containsAll(["!old", "Trip"]));
  });

  testWidgets('the editor shows how many transactions use the label', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await addTag(db, tester, "g1", "trip");
    await dbRun(tester, () async {
      for (String pk in ["t1", "t2"]) {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value(pk), name: pk, amount: -1, note: "#trip", categoryFk: "food"));
        await db.setTransactionTags(pk, ["g1"]);
      }
    });
    await pumpExternalApp(tester, const EditTagsPage());
    await tester.tap(find.text("#trip"));
    await settle(tester);
    expect(find.text("Used by 2 transactions"), findsOneWidget);
  });

  // Two transactions with "#trip" in their notes, and one without.
  Future<void> seedTrips(FinanceDatabase db, WidgetTester tester) async {
    await addTag(db, tester, "g1", "trip");
    await dbRun(tester, () async {
      for (var (String pk, String note) in [("t1", "Bus #trip, late"), ("t2", "#trip"), ("t3", "Bread")]) {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value(pk), name: pk, amount: -1, note: note, categoryFk: "food"));
      }
      await linkNotes(db, ["t1", "t2", "t3"]);
    });
  }

  Future<List<String>> notesOf(FinanceDatabase db, WidgetTester tester) => dbRun(tester, () async => [
        for (String pk in ["t1", "t2", "t3"]) (await db.getTransactionFromPk(pk)).note,
      ]);

  for (double scale in [1.0, 1.5]) {
    for (NotesChoice choice in NotesChoice.values) {
      testWidgets('deleting a tag asks about the notes that have it (${choice.name}, scale $scale)', (tester) async {
        phoneScreen(tester, width: 360);
        FinanceDatabase db = await openTestDatabase(tester);
        await seedTrips(db, tester);
        await pumpExternalApp(tester, const EditTagsPage(), textScale: scale);
        await tester.tap(find.text("#trip"));
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey("label-delete")));
        await settle(tester);
        expect(find.text("Delete tag?"), findsOneWidget);
        expect(find.text("It is in 2 notes."), findsOneWidget);
        for (String button in ["Cancel", "Unlink", "Edit Notes"]) {
          Rect rect = tester.getRect(find.text(button));
          expect((rect.left >= 0, rect.right <= 360), (true, true), reason: button);
        }
        await tester.tap(find.text("Cancel"));
        await settle(tester);
        expect(await dbRun(tester, () => db.select(db.tags).get()), hasLength(1));
        await tester.tap(find.byKey(const ValueKey("label-delete")));
        await settle(tester);
        await tester.tap(find.text(choice == NotesChoice.edit ? "Edit Notes" : "Unlink"));
        await settle(tester);
        expect(find.byKey(const ValueKey("label-name")), findsNothing);
        expect(await dbRun(tester, () => db.select(db.tags).get()), isEmpty);
        expect(await dbRun(tester, () => db.select(db.transactionToTagLinks).get()), isEmpty);
        expect(await notesOf(db, tester),
            choice == NotesChoice.edit ? ["Bus, late", "", "Bread"] : ["Bus #trip, late", "#trip", "Bread"]);
        expect(await dbRun(tester, () => db.getDismissedTokens("t1", HashtagKind.tag)),
            choice == NotesChoice.edit ? isEmpty : {"trip"});
        expect(tester.takeException(), isNull);
      });

      testWidgets('renaming a tag asks about the notes that have it (${choice.name}, scale $scale)', (tester) async {
        phoneScreen(tester, width: 360);
        FinanceDatabase db = await openTestDatabase(tester);
        await seedTrips(db, tester);
        await pumpExternalApp(tester, const EditTagsPage(), textScale: scale);
        await tester.tap(find.text("#trip"));
        await settle(tester);
        await tester.enterText(find.byKey(const ValueKey("label-name")), "summer trip");
        await settle(tester);
        await tester.tap(find.text("Save Changes"));
        await settle(tester);
        expect(find.text("Rename tag?"), findsOneWidget);
        expect(find.text("#trip → #summer_trip"), findsOneWidget);
        expect(find.text("#trip is in 2 notes."), findsOneWidget);
        await tester.tap(find.text(choice == NotesChoice.edit ? "Edit Notes" : "Unlink"));
        await settle(tester);
        expect(find.byKey(const ValueKey("label-name")), findsNothing);
        expect(find.text("#summer_trip"), findsOneWidget);
        expect(
          await notesOf(db, tester),
          choice == NotesChoice.edit
              ? ["Bus #summer_trip, late", "#summer_trip", "Bread"]
              : ["Bus #trip, late", "#trip", "Bread"],
        );
        expect(await dbRun(tester, () => db.getTagPksOfTransaction("t2")),
            choice == NotesChoice.edit ? ["g1"] : isEmpty);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('a rename says how many notes have no room for the new name', (tester) async {
    phoneScreen(tester, width: 360);
    FinanceDatabase db = await openTestDatabase(tester);
    await seedTrips(db, tester);
    await dbRun(tester, () async {
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value("full"),
          name: "full",
          amount: -1,
          note: "${"x" * (NOTE_LIMIT - 6)} #trip",
          categoryFk: "food"));
      await linkNotes(db, ["full"]);
    });
    await pumpExternalApp(tester, const EditTagsPage());
    await tester.tap(find.text("#trip"));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey("label-name")), "holiday");
    await settle(tester);
    await tester.tap(find.text("Save Changes"));
    await settle(tester);
    expect(find.textContaining("1 note is full and is unlinked instead."), findsOneWidget);
    await tester.tap(find.text("Edit Notes"));
    await settle(tester);
    expect(await dbRun(tester, () => db.getTagPksOfTransaction("t1")), ["g1"]);
    expect(await dbRun(tester, () => db.getTagPksOfTransaction("full")), isEmpty);
    expect((await dbRun(tester, () => db.getTransactionFromPk("full"))).note, endsWith("x #trip"));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tag that no note has is renamed and deleted without that question', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await addTag(db, tester, "g1", "trip");
    await pumpExternalApp(tester, const EditTagsPage());
    await tester.tap(find.text("#trip"));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey("label-name")), "holiday");
    await settle(tester);
    await tester.tap(find.text("Save Changes"));
    await settle(tester);
    expect(find.text("#holiday"), findsOneWidget);
    await tester.tap(find.text("#holiday"));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("label-delete")));
    await settle(tester);
    expect(find.text("Edit Notes"), findsNothing);
    await tester.tap(find.text("Delete"));
    await settle(tester);
    expect(await dbRun(tester, () => db.select(db.tags).get()), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the button of a row that archives has the archive box, and the eye is in the menu alone',
      (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await addTag(db, tester, "g1", "trip");
    await pumpExternalApp(tester, const EditTagsPage());
    expect(find.byIcon(Icons.archive_rounded), findsOneWidget);
    expect(find.byIcon(Icons.visibility_rounded), findsNothing);
    await tester.tap(find.byIcon(Icons.archive_rounded));
    await settle(tester);
    expect((await dbRun(tester, () => db.select(db.tags).get())).single.archived, isTrue);
    expect(find.byIcon(Icons.unarchive_rounded), findsOneWidget);
    expect(find.text("1 tags · 1 archived"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the name field writes a _ for a space and refuses other characters', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    await pumpExternalApp(tester, const EditTagsPage());
    await openEditor(tester);
    await tester.enterText(find.byKey(const ValueKey("label-name")), "summer camp");
    await settle(tester);
    expect(find.text("summer_camp"), findsOneWidget);
    expect(find.byKey(const ValueKey("label-name-error")), findsNothing);
    await tester.enterText(find.byKey(const ValueKey("label-name")), "summer.camp");
    await settle(tester);
    expect(find.text("Letters, numbers, _ and - only"), findsOneWidget);
    await tester.tap(find.text("Add Tag").last);
    await settle(tester);
    expect(await dbRun(tester, () => db.select(db.tags).get()), isEmpty);
    await tester.enterText(find.byKey(const ValueKey("label-name")), "summer camp ");
    await settle(tester);
    await tester.tap(find.text("Add Tag").last);
    await settle(tester);
    expect((await dbRun(tester, () => db.select(db.tags).get())).single.name, "summer_camp");
    expect(tester.takeException(), isNull);
  });

  for (double scale in [1.0, 1.3]) {
    testWidgets('the delete button sits level with the title and in line with the content (scale $scale)',
        (tester) async {
      await tester.runAsync(loadAppFonts);
      phoneScreen(tester, width: 360, height: 900);
      FinanceDatabase db = await openTestDatabase(tester);
      await addTag(db, tester, "g1", "trip");
      await pumpExternalApp(tester, const EditTagsPage(), textScale: scale);
      await tester.tap(find.text("#trip"));
      await settle(tester);
      Finder button = find.byKey(const ValueKey("label-delete"));
      Rect icon = tester.getRect(find.descendant(of: button, matching: find.byType(Icon)));
      Rect title = tester.getRect(find.text("Edit Tag"));
      expect(icon.center.dy, moreOrLessEquals(title.center.dy, epsilon: 1));
      expect(icon.height, greaterThanOrEqualTo(30));
      // The bin is drawn 5 / 24 of the icon's width inside its edge. "Save Changes" ends at 342.
      expect(icon.right - icon.width * 5 / 24, moreOrLessEquals(342, epsilon: 4));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('on a wide screen the close button is level with the delete button, and closes the editor',
      (tester) async {
    phoneScreen(tester, width: 1200, height: 900);
    FinanceDatabase db = await openTestDatabase(tester);
    await addTag(db, tester, "g1", "trip");
    await pumpExternalApp(tester, const EditTagsPage());
    await tester.tap(find.text("#trip"));
    await settle(tester);
    Rect delete = tester.getRect(find.byKey(const ValueKey("label-delete")));
    Finder close = find.byTooltip("Close");
    expect(close, findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsOneWidget);
    expect(tester.getRect(close).center.dy, moreOrLessEquals(delete.center.dy, epsilon: 1));
    expect(tester.getRect(close).left, greaterThanOrEqualTo(delete.right));
    await tester.tap(close);
    await settle(tester);
    expect(find.byKey(const ValueKey("label-name")), findsNothing);
    expect(await dbRun(tester, () => db.select(db.tags).get()), hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the pages fit a 360 dp screen at text scale 1.3 and 1.5', (tester) async {
    phoneScreen(tester, width: 360, height: 900);
    FinanceDatabase db = await openTestDatabase(tester);
    await addPerson(db, tester, "p1", "Ana Maria Popescu-Ionescu with a very long name that wraps");
    await addPerson(db, tester, "p2", "Bob", order: 1, archived: true);
    for (double scale in [1.3, 1.5]) {
      await pumpExternalApp(tester, const EditPeoplePage(), textScale: scale);
      expect(tester.takeException(), isNull, reason: "page at $scale");
      await openEditor(tester);
      expect(tester.takeException(), isNull, reason: "editor at $scale");
      expect(find.byKey(const ValueKey("label-name")), findsOneWidget);
      await tester.pumpWidget(Container());
    }
  });

  testWidgets('an entry shows its people after its tags', (tester) async {
    await loadTestSettings({"transactionEntryLayoutType": 2});
    phoneScreen(tester);
    Tag tag = Tag(
      tagPk: "g1",
      name: "trip",
      dateCreated: DateTime(2026),
      order: 0,
      archived: false,
    );
    Person person = Person(
      personPk: "p1",
      name: "Ana",
      dateCreated: DateTime(2026),
      order: 0,
      archived: false,
    );
    Transaction transaction = Transaction(
      transactionPk: "t1",
      name: "Dinner",
      amount: -5,
      note: "",
      categoryFk: "food",
      walletFk: "card",
      dateCreated: DateTime(2026, 3, 4),
      income: false,
      paid: true,
      skipPaid: false,
    );
    await tester.pumpWidget(
      EasyLocalization(
        supportedLocales: const [Locale("en")],
        startLocale: const Locale("en"),
        saveLocale: false,
        path: "unused",
        assetLoader: const EnglishTranslations(),
        child: Builder(
          builder: (context) => MultiProvider(
            providers: [
              Provider<AllWallets>.value(value: testAllWallets),
              Provider<AllTags>.value(
                value: AllTags(list: [tag], byTransactionPk: {"t1": [tag]}),
              ),
              Provider<AllPeople>.value(
                value: AllPeople(list: [person], byTransactionPk: {"t1": [person]}),
              ),
            ],
            child: MaterialApp(
              theme: getLightTheme(),
              localizationsDelegates: context.localizationDelegates,
              supportedLocales: context.supportedLocales,
              locale: context.locale,
              home: Scaffold(body: TransactionEntryTag(transaction: transaction)),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    // Neither has an icon, so the chips show with `#` and `@`.
    expect(find.text("#trip"), findsOneWidget);
    expect(find.text("@Ana"), findsOneWidget);
    expect(tester.getTopLeft(find.text("#trip")).dx,
        lessThan(tester.getTopLeft(find.text("@Ana")).dx));
  });

  for (LabelKind kind in LabelKind.values) {
    test('a ${kind.name} is created, edited, counted and deleted', () async {
      FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      LabelStore store = labelSpecOf(kind).store;
      String sigil = labelSpecOf(kind).sigil;
      Label first = await insertLabel(db, kind, store.draft("Ana"));
      Label second = await insertLabel(db, kind, store.draft("Bob"));
      expect(first.order, 0);
      expect(second.order, 1);
      await updateLabel(db, kind, first, const LabelChanges(emojiIconName: "🙂", colour: "#ff0000"));
      Label edited = (await store.getAll()).firstWhere((l) => l.pk == first.pk);
      expect(edited.emojiIconName, "🙂");
      expect(edited.iconName, isNull);
      expect(edited.colour, "#ff0000");
      await updateLabel(db, kind, edited, const LabelChanges(iconName: "image.png", clearColour: true));
      edited = (await store.getAll()).firstWhere((l) => l.pk == first.pk);
      expect(edited.iconName, "image.png");
      expect(edited.emojiIconName, isNull);
      expect(edited.colour, isNull);

      for (String pk in ["t1", "t2"]) {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value(pk), name: pk, amount: -1, note: "with ${sigil}ana", categoryFk: "0"));
      }
      await linkNotes(db, ["t1", "t2"]);
      expect(await store.usageCounts(), {first.pk: 2});
      expect(await store.pksOfTransactions(["t1"]), {"t1": [first.pk]});

      await deleteLabel(db, kind, first);
      expect((await store.getAll()).map((l) => l.name), ["Bob"]);
      expect(await store.usageCounts(), isEmpty);
      expect((await db.getTransactionFromPk("t1")).note, "with");
      await db.close();
    });
  }

  test('labelNameProblem checks the characters, the length and duplicates', () {
    List<Label> others = [
      TagLabel(Tag(
        tagPk: "g1",
        name: "Trip",
        dateCreated: DateTime(2026),
        order: 0,
        archived: false,
      )),
    ];
    expect(labelNameProblem(nameFromInput("  "), others), LabelNameProblem.empty);
    expect(labelNameProblem("#x", others), LabelNameProblem.start);
    expect(labelNameProblem("road.trip", others), LabelNameProblem.characters);
    expect(labelNameProblem("road trip", others), LabelNameProblem.characters);
    expect(labelNameProblem("x" * 51, others), LabelNameProblem.tooLong);
    expect(labelNameProblem("tríp", others), LabelNameProblem.duplicate);
    expect(labelNameProblem("trip", others), LabelNameProblem.duplicate);
    expect(labelNameProblem("trip", others, exceptPk: "g1"), isNull);
    expect(labelNameProblem("!old", others, nameChanged: false), isNull);
    expect(labelNameProblem("Ștefan", others), isNull);
    expect(labelNameProblem("5pm", others), isNull);
  });
}

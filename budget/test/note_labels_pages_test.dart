import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/compositeTransactionPage.dart';
import 'package:budget/pages/editLabelsPage.dart' show EditLabelPopup;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/hashtags.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/noteLabels.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/browsableChips.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/noteLabelWidgets.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The tags and people rows, the notes box and the chips under it on the transaction page and in the
// composite editor (TP-04 … TP-12). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  Future<void> seedLabels(FinanceDatabase db, WidgetTester tester) =>
      dbRun(tester, () async {
        for (var (String pk, String name, int order) in [
          ("t-pebble", "pebble burger", 0),
          ("t-road", "road trip", 1),
          ("t-fuel", "fuel", 2),
        ]) {
          await db.into(db.tags).insert(
                TagsCompanion.insert(tagPk: Value(pk), name: name, order: order),
              );
        }
        for (var (String pk, String name, int order) in [
          ("p-dan", "dan", 0),
          ("p-maria", "maria", 1),
        ]) {
          await db.into(db.people).insert(
                PeopleCompanion.insert(personPk: Value(pk), name: name, order: order),
              );
        }
        await db.into(db.transactions).insert(
              TransactionsCompanion.insert(
                transactionPk: Value("lunch"),
                name: "Lunch",
                amount: -25,
                note: "",
                categoryFk: "food",
                walletFk: Value("card"),
                dateCreated: Value(DateTime(2026, 3, 1, 12)),
                paid: Value(true),
              ),
            );
      });

  Future<Transaction> lunch(FinanceDatabase db, WidgetTester tester) =>
      dbRun(tester, () => db.getTransactionFromPk("lunch"));

  Future<void> openLunch(WidgetTester tester, FinanceDatabase db,
      {double textScale = 1, double width = 400}) async {
    Transaction t = await lunch(db, tester);
    phoneScreen(tester, width: width, height: 2400);
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        AddTransactionPage(
          transaction: t,
          routesToPopAfterDelete: RoutesToPopAfterDelete.One,
        ),
      ),
      textScale: textScale,
    );
    await settle(tester);
  }

  Finder noteField() => find.descendant(
        of: find.byType(TransactionNotesTextInput),
        matching: find.byType(TextField),
      );

  NoteLabels labelsOfPage(WidgetTester tester) =>
      tester.widget<NoteLabelRow>(find.byType(NoteLabelRow).first).labels;

  Finder inRow(LabelKind kind, String text) => find.descendant(
        of: find.byKey(ValueKey("labels-row-${kind.name}")),
        matching: find.text(text),
      );

  Future<void> saveChanges(WidgetTester tester) async {
    Finder save = find.text("Save Changes");
    await tester.ensureVisible(save);
    await settle(tester);
    await tester.tap(save);
    await settle(tester);
  }

  testWidgets('the page shows a row of tags and a row of people, each with the box',
      (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seedLabels(db, tester);
    await openLunch(tester, db);
    expect(find.byKey(const ValueKey("labels-row-tag")), findsOneWidget);
    expect(find.byKey(const ValueKey("labels-row-person")), findsOneWidget);
    expect(find.byKey(const ValueKey("browse-box")), findsNWidgets(2));
    expect(inRow(LabelKind.tag, "#pebble burger"), findsWidgets);
    expect(inRow(LabelKind.person, "@dan"), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a kind with no label shows the "Add a tag" line, and the box stays', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () => db.into(db.transactions).insert(
          TransactionsCompanion.insert(
            transactionPk: Value("lunch"),
            name: "Lunch",
            amount: -25,
            note: "",
            categoryFk: "food",
            walletFk: Value("card"),
            dateCreated: Value(DateTime(2026, 3, 1, 12)),
          ),
        ));
    await openLunch(tester, db);
    expect(find.text("Add a tag"), findsWidgets);
    expect(find.text("Add a person"), findsWidgets);
    expect(find.byKey(const ValueKey("browse-box")), findsNWidgets(2));
    await tester.tap(find.text("Add a tag").last);
    await settle(tester);
    expect(find.byType(EditLabelPopup), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('typing a tag and a space selects it, and saving writes the link', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seedLabels(db, tester);
    await openLunch(tester, db);
    await tester.enterText(noteField(), "Lunch #pebble burger @maria ");
    await settle(tester);
    NoteLabels labels = labelsOfPage(tester);
    expect(labels.selectedPks(LabelKind.tag), ["t-pebble"]);
    expect(labels.selectedPks(LabelKind.person), ["p-maria"]);
    await saveChanges(tester);
    expect(await dbRun(tester, () => db.getTagPksOfTransaction("lunch")), ["t-pebble"]);
    expect(
      await dbRun(tester, () => db.getPersonPksOfTransactions(["lunch"])),
      {"lunch": ["p-maria"]},
    );
    expect((await lunch(db, tester)).note, "Lunch #pebble burger @maria ");
  });

  testWidgets('unselecting a tag from the text keeps the text, stores the dismissal and survives a reopen',
      (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seedLabels(db, tester);
    await openLunch(tester, db);
    await tester.enterText(noteField(), "Lunch #pebble burger ");
    await settle(tester);
    await tester.tap(inRow(LabelKind.tag, "#pebble burger").last);
    await settle(tester);
    expect(labelsOfPage(tester).selectedPks(LabelKind.tag), isEmpty);
    expect(find.byKey(const ValueKey("off-chip-tag-pebble burger")), findsOneWidget);
    await saveChanges(tester);
    expect(await dbRun(tester, () => db.getTagPksOfTransaction("lunch")), isEmpty);
    expect(
      await dbRun(tester, () => db.getDismissedTokens("lunch", HashtagKind.tag)),
      {"pebble burger"},
    );
    // Reopened, the note still names the tag and the tag stays off, also after another edit.
    await tester.pumpWidget(Container());
    await openLunch(tester, db);
    await tester.enterText(noteField(), "Lunch #pebble burger with fries");
    await settle(tester);
    expect(labelsOfPage(tester).selectedPks(LabelKind.tag), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the tags row sits as far below the notes box as the people row below the tags', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seedLabels(db, tester);
    await openLunch(tester, db);
    Rect notes = tester.getRect(find.byType(TransactionNotesTextInput));
    List<Rect> boxes = [
      for (Element e in find.byKey(const ValueKey("browse-box")).evaluate())
        tester.getRect(find.byWidget(e.widget)),
    ];
    boxes.sort((a, b) => a.top.compareTo(b.top));
    expect(boxes.length, greaterThanOrEqualTo(2));
    double notesToTags = boxes[0].top - notes.bottom;
    double tagsToPeople = boxes[1].top - boxes[0].bottom;
    expect(notesToTags, greaterThanOrEqualTo(tagsToPeople));
    // A chip of the note between them takes the room instead, and the rows move closer to the note.
    await tester.enterText(noteField(), "Snack #kfc ");
    await settle(tester);
    Rect chip = tester.getRect(find.byKey(const ValueKey("create-chip-tag-kfc")));
    Rect tagsBox = tester
        .getRect(find.byKey(const ValueKey("browse-box")).first);
    expect(tagsBox.top - chip.bottom, lessThan(notesToTags));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a create chip creates only on its tap', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seedLabels(db, tester);
    await openLunch(tester, db);
    await tester.enterText(noteField(), "Snack #kfc ");
    await settle(tester);
    Finder chip = find.byKey(const ValueKey("create-chip-tag-kfc"));
    expect(chip, findsOneWidget);
    expect(find.text("+ #kfc"), findsOneWidget);
    // The chip is as tall as the chips of the rows and sits at the left of the box.
    expect(tester.getSize(chip).height, 28);
    expect(tester.getTopLeft(chip).dx, lessThan(40));
    // The chip sits below the attachment row, not between it and the notes box.
    expect(
      tester.getTopLeft(chip).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.text("Add attachment")).dy),
    );
    expect(await dbRun(tester, () => db.select(db.tags).get()), hasLength(3));
    await tester.tap(find.descendant(of: chip, matching: find.text("+ #kfc")));
    await settle(tester);
    List<Tag> tags = await dbRun(tester, () => db.select(db.tags).get());
    expect(tags.map((t) => t.name), contains("kfc"));
    expect(chip, findsNothing);
    expect(
      labelsOfPage(tester).selectedPks(LabelKind.tag),
      [tags.firstWhere((t) => t.name == "kfc").tagPk],
    );
    expect(tester.takeException(), isNull);
  });

  String noteText(WidgetTester tester) => tester.widget<TextField>(noteField()).controller!.text;

  group('a tap on a chip writes the name in the note', () {
    testWidgets('a tag is appended and taken out again by the next tap', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      await openLunch(tester, db);
      await tester.enterText(noteField(), "Lunch");
      await settle(tester);
      await tester.tap(inRow(LabelKind.tag, "#pebble burger").last);
      await settle(tester);
      expect(noteText(tester), "Lunch #pebble burger");
      expect(labelsOfPage(tester).selectedPks(LabelKind.tag), ["t-pebble"]);
      await tester.tap(inRow(LabelKind.tag, "#pebble burger").last);
      await settle(tester);
      expect(noteText(tester), "Lunch");
      expect(labelsOfPage(tester).selectedPks(LabelKind.tag), isEmpty);
      // The words were taken out, so nothing is dismissed and nothing waits as an "off" chip.
      expect(find.byKey(const ValueKey("off-chip-tag-pebble burger")), findsNothing);
      expect(labelsOfPage(tester).dismissedKeys(LabelKind.tag), isEmpty);
    });

    testWidgets('a person is appended with an @ in an empty note', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      await openLunch(tester, db);
      await tester.tap(inRow(LabelKind.person, "@dan").last);
      await settle(tester);
      expect(noteText(tester), "@dan");
      await tester.tap(inRow(LabelKind.person, "@dan").last);
      await settle(tester);
      expect(noteText(tester), "");
    });

    testWidgets('the text stays when the note was edited in between', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      await openLunch(tester, db);
      await tester.tap(inRow(LabelKind.tag, "#pebble burger").last);
      await settle(tester);
      await tester.enterText(noteField(), "${noteText(tester)} with fries");
      await settle(tester);
      await tester.tap(inRow(LabelKind.tag, "#pebble burger").last);
      await settle(tester);
      expect(noteText(tester), "#pebble burger with fries");
      expect(labelsOfPage(tester).selectedPks(LabelKind.tag), isEmpty);
    });

    testWidgets('several taps are taken out from the end, and a label inside the note stays',
        (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      await openLunch(tester, db);
      await tester.tap(inRow(LabelKind.tag, "#pebble burger").last);
      await settle(tester);
      // The second chip can lie outside the test screen, so the tap is made on the labels.
      labelsOfPage(tester).toggle(LabelKind.tag, "t-road");
      await settle(tester);
      expect(noteText(tester), "#pebble burger #road trip");
      // #pebble burger is not at the end, so its text stays.
      await tester.tap(inRow(LabelKind.tag, "#pebble burger").last);
      await settle(tester);
      expect(noteText(tester), "#pebble burger #road trip");
      labelsOfPage(tester).toggle(LabelKind.tag, "t-road");
      await settle(tester);
      expect(noteText(tester), "#pebble burger");
    });

    testWidgets('a label that the note names already adds nothing', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      await openLunch(tester, db);
      await tester.enterText(noteField(), "Lunch #pebble burger ");
      await settle(tester);
      // The words selected it, so the tap unselects it and leaves the words.
      await tester.tap(inRow(LabelKind.tag, "#pebble burger").last);
      await settle(tester);
      expect(noteText(tester), "Lunch #pebble burger ");
      expect(find.byKey(const ValueKey("off-chip-tag-pebble burger")), findsOneWidget);
      // Selecting it again does not repeat the words.
      await tester.tap(inRow(LabelKind.tag, "#pebble burger").last);
      await settle(tester);
      expect(noteText(tester), "Lunch #pebble burger ");
      expect(labelsOfPage(tester).selectedPks(LabelKind.tag), ["t-pebble"]);
    });

    testWidgets('the setting turns it off', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      await openLunch(tester, db);
      appStateSettings["appendLabelToNote"] = false;
      await tester.tap(inRow(LabelKind.tag, "#pebble burger").last);
      await settle(tester);
      expect(noteText(tester), "");
      expect(labelsOfPage(tester).selectedPks(LabelKind.tag), ["t-pebble"]);
    });
  });

  testWidgets('the unselected tags come most recently used first, and the chips are compact',
      (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seedLabels(db, tester);
    await dbRun(tester, () async {
      for (var (String pk, String tag, DateTime date) in [
        ("old", "t-fuel", DateTime(2026, 1, 5)),
        ("new", "t-road", DateTime(2026, 2, 20)),
      ]) {
        await db.into(db.transactions).insert(
              TransactionsCompanion.insert(
                transactionPk: Value(pk),
                name: pk,
                amount: -1,
                note: "",
                categoryFk: "food",
                walletFk: Value("card"),
                dateCreated: Value(date),
              ),
            );
        await db.setTransactionTags(pk, [tag]);
      }
    });
    await openLunch(tester, db, width: 360);
    BrowsableChips<Label> chips = tester.widget<BrowsableChips<Label>>(
      find.descendant(
        of: find.byKey(const ValueKey("labels-row-tag")),
        matching: find.byWidgetPredicate((w) => w is BrowsableChips<Label>),
      ),
    );
    expect(chips.items.map((l) => l.name), ["road trip", "fuel", "pebble burger"]);
    Finder chip = find.descendant(
      of: find.byKey(const ValueKey("labels-row-tag")),
      matching: find.byType(ChoiceChip),
    );
    expect(tester.getSize(chip.first).height, closeTo(28, 3));
  });

  testWidgets('the bar above the keyboard lists the matching tags and a tap inserts the name',
      (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seedLabels(db, tester);
    await openLunch(tester, db);
    expect(find.byKey(const ValueKey("hashtag-suggestion-bar")), findsNothing);
    await tester.enterText(noteField(), "Lunch #pe");
    await settle(tester);
    expect(find.byKey(const ValueKey("hashtag-suggestion-bar")), findsOneWidget);
    Finder suggestion = find.byKey(const ValueKey("suggestion-t-pebble"));
    expect(suggestion, findsOneWidget);
    await tester.tap(suggestion);
    await settle(tester);
    expect(
      tester.widget<TextField>(noteField()).controller!.text,
      "Lunch #pebble burger ",
    );
    expect(labelsOfPage(tester).selectedPks(LabelKind.tag), ["t-pebble"]);
    expect(find.byKey(const ValueKey("hashtag-suggestion-bar")), findsNothing);
  });

  testWidgets('a person is picked from the people sheet and shows selected in the row', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seedLabels(db, tester);
    await openLunch(tester, db);
    await tester.tap(inRow(LabelKind.person, "@dan").last);
    await settle(tester);
    expect(labelsOfPage(tester).selectedPks(LabelKind.person), ["p-dan"]);
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey("labels-row-person")),
        matching: find.byKey(const ValueKey("browse-box")),
      ),
    );
    await settle(tester);
    expect(find.text("All people (2)"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the tags sheet lists the tags A to Z and starts right under its count', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seedLabels(db, tester);
    await openLunch(tester, db);
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey("labels-row-tag")),
        matching: find.byKey(const ValueKey("browse-box")),
      ),
    );
    await settle(tester);
    Finder inList(String text) => find.descendant(
          of: find.byKey(const ValueKey("picker-list")),
          matching: find.textContaining(text),
        );
    double top(String text) => tester.getTopLeft(inList(text).first).dy;
    expect(top("fuel"), lessThan(top("pebble")));
    expect(top("pebble"), lessThan(top("road")));
    expect(tester.widget<ListView>(find.byKey(const ValueKey("picker-list"))).padding, EdgeInsets.zero);
    expect(tester.takeException(), isNull);
  });

  for (double scale in [1.0, 1.3, 1.5]) {
    testWidgets('the rows fit 360 dp at text scale $scale, also with a long name', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      await dbRun(tester, () async {
        await db.into(db.tags).insert(
              TagsCompanion.insert(
                tagPk: Value("t-long"),
                name: "a very long tag name that goes on and on and on past the row",
                order: 9,
              ),
            );
        await db.setTransactionTags("lunch", ["t-long"]);
      });
      await openLunch(tester, db, textScale: scale, width: 360);
      Rect row = tester.getRect(find.byKey(const ValueKey("labels-row-tag")));
      expect(row.width, lessThanOrEqualTo(360));
      Rect box = tester.getRect(find.byKey(const ValueKey("browse-box")).first);
      expect(box.left, greaterThanOrEqualTo(0));
      expect(box.right, lessThan(360));
      expect(tester.takeException(), isNull);
    });
  }

  group('the composite editor', () {
    Future<CompositeDraft> twoItems(FinanceDatabase db, WidgetTester tester) =>
        dbRun(tester, () async {
          CompositeDraft draft = CompositeDraft(
            name: "Mall",
            walletPk: "card",
            date: DateTime(2026, 3, 2, 12),
            items: [
              CompositeItemDraft(
                name: "Jacket",
                amount: -80,
                kind: CompositeItemKind.expense,
                categoryPk: "food",
              ),
              CompositeItemDraft(
                name: "Snack",
                amount: -5,
                kind: CompositeItemKind.expense,
                categoryPk: "food",
              ),
            ],
          );
          await saveComposite(db, draft);
          return (await loadCompositeDraft(db, draft.compositePk!))!;
        });

    testWidgets('the shared tags and people come from the note and go on every item', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      CompositeDraft draft = await twoItems(db, tester);
      phoneScreen(tester, height: 2400);
      await pumpAndOpen(
        tester,
        (context) => pushRoute(context, CompositeTransactionPage(draft: draft)),
      );
      await settle(tester);
      Finder note = find.descendant(
        of: find.byType(TransactionNotesTextInput),
        matching: find.byType(TextField),
      );
      await tester.ensureVisible(note);
      await settle(tester);
      await tester.enterText(note, "Mall run #road trip with @dan ");
      await settle(tester);
      expect(draft.items.map((i) => i.tagPks), [
        ["t-road"],
        ["t-road"],
      ]);
      expect(draft.items.map((i) => i.personPks), [
        ["p-dan"],
        ["p-dan"],
      ]);
      Finder save = find.byKey(const ValueKey("composite-save"));
      await tester.ensureVisible(save);
      await settle(tester);
      await tester.tap(save);
      await settle(tester);
      List<Transaction> rows = await dbRun(
        tester,
        () => itemsOf(db, draft.compositePk!),
      );
      for (Transaction row in rows) {
        expect(await dbRun(tester, () => db.getTagPksOfTransaction(row.transactionPk)), ["t-road"]);
        expect(
          await dbRun(tester, () => db.getPersonPksOfTransactions([row.transactionPk])),
          {row.transactionPk: ["p-dan"]},
        );
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tag removed from one item stays off it while the shared note names the tag', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      CompositeDraft draft = await twoItems(db, tester);
      phoneScreen(tester, height: 2400);
      await pumpAndOpen(
        tester,
        (context) => pushRoute(context, CompositeTransactionPage(draft: draft)),
      );
      await settle(tester);
      Finder note = find.descendant(
        of: find.byType(TransactionNotesTextInput),
        matching: find.byType(TextField),
      );
      await tester.ensureVisible(note);
      await tester.enterText(note, "Mall run #road trip ");
      await settle(tester);

      Finder snack = find.text("Snack");
      await tester.ensureVisible(snack);
      await settle(tester);
      await tester.tap(snack);
      await settle(tester);
      Finder sheet = find.byType(CompositeItemSheet);
      Finder chip = find.descendant(of: sheet, matching: find.text("#road trip"));
      await tester.ensureVisible(chip.last);
      await settle(tester);
      await tester.tap(chip.last);
      await settle(tester);
      Finder done = find.descendant(of: sheet, matching: find.text("Done"));
      await tester.ensureVisible(done);
      await settle(tester);
      await tester.tap(done);
      await settle(tester);
      expect(sheet, findsNothing);
      expect(draft.items.map((i) => i.tagPks), [
        ["t-road"],
        <String>[],
      ]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the note of one item selects for that item only', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      CompositeDraft draft = await twoItems(db, tester);
      phoneScreen(tester, height: 2400);
      await pumpAndOpen(
        tester,
        (context) => pushRoute(
          context,
          CompositeTransactionPage(draft: draft, openItemPk: draft.items.first.transactionPk),
        ),
      );
      await settle(tester);
      Finder note = find.widgetWithText(TextField, "Notes");
      expect(note, findsWidgets);
      await tester.enterText(note.last, "Zip broke #fuel ");
      await settle(tester);
      expect(
        find.byKey(const ValueKey("labels-row-tag")).evaluate().length,
        greaterThan(0),
      );
      NoteLabels labels = tester
          .widgetList<NoteLabelRow>(find.byType(NoteLabelRow))
          .last
          .labels;
      expect(labels.selectedPks(LabelKind.tag), ["t-fuel"]);
      expect(draft.items.last.tagPks, isEmpty);
      expect(tester.takeException(), isNull);
    });
  });
}

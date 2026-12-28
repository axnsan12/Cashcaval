import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/compositeTransactionPage.dart';
import 'package:budget/pages/editLabelsPage.dart' show EditLabelPopup;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/noteLabels.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/browsableChips.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/noteLabelWidgets.dart';
import 'package:budget/widgets/textInput.dart' show TextInput;
import 'package:budget/widgets/textWidgets.dart' show TextFont;
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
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
      {double textScale = 1, double width = 400, double height = 2400}) async {
    Transaction t = await lunch(db, tester);
    phoneScreen(tester, width: width, height: height);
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
    expect((await lunch(db, tester)).note, "Lunch #pebble burger @maria");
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

  testWidgets('a create chip selects the tag, and saving creates it', (tester) async {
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
    expect(chip, findsNothing);
    expect(inRow(LabelKind.tag, "#kfc"), findsWidgets);
    String pk = labelsOfPage(tester).selectedPks(LabelKind.tag).single;
    // The tag is on the page only.
    expect(await dbRun(tester, () => db.select(db.tags).get()), hasLength(3));
    await saveChanges(tester);
    List<Tag> tags = await dbRun(tester, () => db.select(db.tags).get());
    expect(tags.firstWhere((t) => t.name == "kfc").tagPk, pk);
    expect(await dbRun(tester, () => db.getTagPksOfTransaction("lunch")), [pk]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a new tag asks to discard changes, and discarding creates nothing', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seedLabels(db, tester);
    await dbRun(
      tester,
      () => (db.update(db.transactions)..where((t) => t.transactionPk.equals("lunch")))
          .write(const TransactionsCompanion(note: Value("Snack #kfc"))),
    );
    await openLunch(tester, db);
    await tester.tap(find.text("+ #kfc"));
    await settle(tester);
    expect(labelsOfPage(tester).selectedPks(LabelKind.tag), hasLength(1));
    await tester.binding.handlePopRoute();
    await settle(tester);
    await tester.tap(find.text("Discard"));
    await settle(tester);
    expect(find.byType(AddTransactionPage), findsNothing);
    expect(await dbRun(tester, () => db.select(db.tags).get()), hasLength(3));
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
    // It sits below the attachment row, which stays joined to the notes box, and starts where a create chip does.
    Rect attachments = tester.getRect(
        find.ancestor(of: find.text("Add attachment"), matching: find.byType(LinkInNotes)));
    double boxBottom = tester
        .getRect(find.ancestor(of: noteField(), matching: find.byType(TextInput)))
        .bottom;
    expect(attachments.top - boxBottom, lessThanOrEqualTo(2));
    expect(tester.getRect(suggestion).top, closeTo(attachments.bottom + 8, 0.5));
    expect(tester.getRect(suggestion).left, closeTo(attachments.left + 2, 0.5));
    expect(tester.getCenter(find.descendant(of: suggestion, matching: find.byType(TextFont))).dy,
        closeTo(tester.getCenter(suggestion).dy, 0.5));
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

  // Shows the keyboard, or closes it, without touching the focus.
  Future<void> showKeyboard(WidgetTester tester, bool shown) async {
    tester.view.viewInsets = FakeViewPadding(bottom: shown ? 300 : 0);
    await settle(tester);
  }

  // Types `text` with the caret after it.
  Future<void> typeIn(WidgetTester tester, Finder field, String text) async {
    await tester.enterText(field, text);
    await settle(tester);
  }

  // Holds a chip or a row until the prompt opens.
  Future<void> hold(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await settle(tester);
    await tester.longPress(finder);
    await settle(tester);
  }

  group('a long press on a chip', () {
    // "lunch" and "taxi" have the tag "fuel", and "lunch" has "road trip" and Dan too.
    Future<void> seedUse(FinanceDatabase db, WidgetTester tester) async {
      await seedLabels(db, tester);
      await dbRun(tester, () async {
        await db.into(db.transactions).insert(
              TransactionsCompanion.insert(
                transactionPk: Value("taxi"),
                name: "Taxi",
                amount: -9,
                note: "",
                categoryFk: "food",
                walletFk: Value("card"),
              ),
            );
        await db.setTransactionTags("lunch", ["t-fuel", "t-road"]);
        await db.setTransactionTags("taxi", ["t-fuel"]);
        await db.setTransactionPeople("lunch", ["p-dan"]);
      });
    }

    final Finder deleteButton = find.byKey(const ValueKey("label-delete"));

    for (double scale in [1.0, 1.3]) {
      testWidgets('opens the editor, which can not delete a tag that is used (scale $scale)', (tester) async {
        FinanceDatabase db = await openTestDatabase(tester);
        await seedUse(db, tester);
        await openLunch(tester, db, textScale: scale, width: 360);
        await hold(tester, inRow(LabelKind.tag, "#fuel").last);
        expect(find.byType(EditLabelPopup), findsOneWidget);
        Finder usage = find.text("Used by 2 transactions\nTo delete it, open the Tags page.");
        expect(usage, findsOneWidget);
        expect(tester.getRect(usage).right, lessThanOrEqualTo(360));
        expect(deleteButton, findsNothing);
        expect(tester.takeException(), isNull);
      });

      testWidgets('offers to delete a tag that no saved transaction uses (scale $scale)', (tester) async {
        FinanceDatabase db = await openTestDatabase(tester);
        await seedUse(db, tester);
        // Leaves room for the chip in the row.
        await dbRun(tester, () => db.setTransactionTags("lunch", ["t-fuel"]));
        await openLunch(tester, db, textScale: scale, width: 360);
        // The tag is selected here and the transaction is not saved.
        await tester.tap(inRow(LabelKind.tag, "#pebble burger").last);
        await settle(tester);
        expect(noteText(tester), "#pebble burger");
        await hold(tester, inRow(LabelKind.tag, "#pebble burger").last);
        expect(tester.getRect(deleteButton).right, lessThanOrEqualTo(360));
        await tester.tap(deleteButton);
        await settle(tester);
        expect(find.text("Delete tag?"), findsOneWidget);
        expect(find.text("No saved transaction uses this tag."), findsOneWidget);
        await tester.tap(find.text("Delete"));
        await settle(tester);
        expect(find.byType(EditLabelPopup), findsNothing);
        expect(inRow(LabelKind.tag, "#pebble burger"), findsNothing);
        expect(noteText(tester), "");
        expect(labelsOfPage(tester).selectedPks(LabelKind.tag), ["t-fuel"]);
        expect(
          (await dbRun(tester, () => db.select(db.tags).get())).map((t) => t.tagPk),
          isNot(contains("t-pebble")),
        );
        // The deletion is saved already, so leaving asks nothing.
        await tester.binding.handlePopRoute();
        await settle(tester);
        expect(find.byType(AddTransactionPage), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('renames a tag that the note selected, which stays selected', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      await openLunch(tester, db);
      await typeIn(tester, noteField(), "Snack #fuel ");
      expect(labelsOfPage(tester).selectedPks(LabelKind.tag), ["t-fuel"]);
      await hold(tester, inRow(LabelKind.tag, "#fuel").last);
      await typeIn(tester, find.byKey(const ValueKey("label-name")), "petrol");
      await tester.tap(find.descendant(
          of: find.byType(EditLabelPopup), matching: find.text("Save Changes")));
      await settle(tester);
      expect(inRow(LabelKind.tag, "#petrol"), findsWidgets);
      expect(labelsOfPage(tester).selectedPks(LabelKind.tag), ["t-fuel"]);
      await saveChanges(tester);
      expect(await dbRun(tester, () => db.getTagPksOfTransaction("lunch")), ["t-fuel"]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('on a new tag edits it on the page, and deletes it without a question', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedUse(db, tester);
      await openLunch(tester, db);
      await typeIn(tester, noteField(), "Snack @zoe ");
      Finder create = find.text("+ @zoe");
      await tester.tap(create);
      await settle(tester);
      await hold(tester, inRow(LabelKind.person, "@zoe").last);
      expect(find.text("It is created when you save the transaction."), findsOneWidget);
      // A name that another person has is refused.
      await typeIn(tester, find.byKey(const ValueKey("label-name")), "Dan");
      expect(find.text("A person with this name already exists"), findsOneWidget);
      await typeIn(tester, find.byKey(const ValueKey("label-name")), "Zoe");
      await tester.tap(find.descendant(
          of: find.byType(EditLabelPopup), matching: find.text("Save Changes")));
      await settle(tester);
      expect(inRow(LabelKind.person, "@Zoe"), findsWidgets);
      expect(await dbRun(tester, () => db.select(db.people).get()), hasLength(2));

      await hold(tester, inRow(LabelKind.person, "@Zoe").last);
      await tester.tap(deleteButton);
      await settle(tester);
      expect(find.byType(EditLabelPopup), findsNothing);
      expect(inRow(LabelKind.person, "@Zoe"), findsNothing);
      expect(create, findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('works the same in the list behind the row, which then lacks a deleted tag', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedUse(db, tester);
      await openLunch(tester, db);
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey("labels-row-tag")),
          matching: find.byKey(const ValueKey("browse-box")),
        ),
      );
      await settle(tester);
      Finder row = find.byKey(const ValueKey("picker-row-#pebble burger"));
      await tester.longPress(row);
      await settle(tester);
      await tester.tap(deleteButton);
      await settle(tester);
      await tester.tap(find.text("Delete"));
      await settle(tester);
      expect(row, findsNothing);
      expect(find.text("All tags (2)"), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    for (bool delete in [true, false]) {
      testWidgets('that ${delete ? "deletes" : "renames"} a tag keeps a scrolled list where it is', (tester) async {
        FinanceDatabase db = await openTestDatabase(tester);
        await seedLabels(db, tester);
        await dbRun(tester, () async {
          for (int i = 10; i < 50; i++) {
            await db.into(db.tags).insert(
                  TagsCompanion.insert(tagPk: Value("t-$i"), name: "thing $i", order: i),
                );
          }
        });
        await openLunch(tester, db, width: 360, height: 800);
        Finder box = find.descendant(
          of: find.byKey(const ValueKey("labels-row-tag")),
          matching: find.byKey(const ValueKey("browse-box")),
        );
        await tester.ensureVisible(box);
        await settle(tester);
        await tester.tap(box);
        await settle(tester);
        Finder list = find.byKey(const ValueKey("picker-list"));
        Finder row(String name) => find.byKey(ValueKey("picker-row-#$name"));
        double top(String name) => tester.getRect(row(name)).top;
        // The drag starts above the list and moves the sheet. The next ones scroll the list, until the row is
        // the first one in it.
        await tester.dragFrom(Offset(5, tester.getRect(list).top - 12), const Offset(0, -150));
        await settle(tester);
        await tester.dragUntilVisible(row("thing 32"), list, const Offset(0, -120));
        await settle(tester);
        double listTop = tester.getRect(list).top;
        double before = top("thing 33");
        double held = top("thing 34");

        await tester.longPress(row("thing 34"));
        await settle(tester);
        if (delete) {
          await tester.tap(deleteButton);
          await settle(tester);
          await tester.tap(find.text("Delete"));
        } else {
          await typeIn(tester, find.byKey(const ValueKey("label-name")), "thing 34b");
          await tester.tap(find.descendant(
              of: find.byType(EditLabelPopup), matching: find.text("Save Changes")));
        }
        await settle(tester);
        await settle(tester);
        expect(row("thing 34"), findsNothing);
        expect(find.text(delete ? "All tags (42)" : "All tags (43)"), findsOneWidget);
        expect(tester.getRect(list).top, closeTo(listTop, 0.1));
        expect(top("thing 33"), closeTo(before, 0.1));
        // The next tag moves up, or the new name takes the place of the old one.
        expect(top(delete ? "thing 35" : "thing 34b"), closeTo(held, 0.1));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('that deletes the only selected tag leaves the list at the bottom of the screen', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      await openLunch(tester, db, width: 360, height: 800);
      Finder box = find.descendant(
        of: find.byKey(const ValueKey("labels-row-tag")),
        matching: find.byKey(const ValueKey("browse-box")),
      );
      await tester.ensureVisible(box);
      await settle(tester);
      await tester.tap(box);
      await settle(tester);
      Finder row = find.byKey(const ValueKey("picker-row-#pebble burger"));
      double gap = 800 - tester.getRect(find.byKey(const ValueKey("picker-list"))).bottom;
      await tester.tap(row);
      await settle(tester);
      expect(find.byKey(const ValueKey("picker-clear")), findsOneWidget);
      await tester.longPress(row);
      await settle(tester);
      await tester.tap(deleteButton);
      await settle(tester);
      await tester.tap(find.text("Delete"));
      await settle(tester);
      await settle(tester);
      expect(row, findsNothing);
      expect(find.byKey(const ValueKey("picker-clear")), findsNothing);
      expect(labelsOfPage(tester).selectedPks(LabelKind.tag), isEmpty);
      expect(800 - tester.getRect(find.byKey(const ValueKey("picker-list"))).bottom, closeTo(gap, 1));
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('the New person chip adds a person to the page, and saving creates them', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seedLabels(db, tester);
    await openLunch(tester, db);
    await tester.ensureVisible(find.byKey(const ValueKey("new-label-person")).last);
    await tester.tap(find.byKey(const ValueKey("new-label-person")).last);
    await settle(tester);
    expect(find.text("It is created when you save the transaction."), findsOneWidget);
    await typeIn(tester, find.byKey(const ValueKey("label-name")), "zoe");
    await tester.tap(find.text("Add person").last);
    await settle(tester);
    expect(noteText(tester), "@zoe");
    expect(await dbRun(tester, () => db.select(db.people).get()), hasLength(2));
    await saveChanges(tester);
    List<Person> people = await dbRun(tester, () => db.select(db.people).get());
    expect(people.map((p) => p.name), ["dan", "maria", "zoe"]);
    expect(people.last.order, 2);
    expect(
      await dbRun(tester, () => db.getPersonPksOfTransaction("lunch")),
      [people.last.personPk],
    );
    expect(tester.takeException(), isNull);
  });

  group('closing the keyboard', () {
    testWidgets('selects the tag of the word under the caret, and keeps the text, the caret and the focus',
        (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      await openLunch(tester, db);
      await tester.showKeyboard(noteField());
      await showKeyboard(tester, true);
      await typeIn(tester, noteField(), "Lunch #road trip");
      TextEditingController note = tester.widget<TextField>(noteField()).controller!;
      TextSelection caret = note.selection;
      expect(labelsOfPage(tester).selectedPks(LabelKind.tag), isEmpty);
      await showKeyboard(tester, false);
      expect(labelsOfPage(tester).selectedPks(LabelKind.tag), ["t-road"]);
      expect(note.text, "Lunch #road trip");
      expect(note.selection, caret);
      expect(tester.widget<EditableText>(
        find.descendant(of: noteField(), matching: find.byType(EditableText)),
      ).focusNode.hasFocus, isTrue);
      expect(tester.takeException(), isNull);
    });

    for (double scale in [1.0, 1.3]) {
      testWidgets('offers the create chip, and typing on takes it back (scale $scale)', (tester) async {
        FinanceDatabase db = await openTestDatabase(tester);
        await seedLabels(db, tester);
        await openLunch(tester, db, textScale: scale, width: 360);
        await tester.showKeyboard(noteField());
        await showKeyboard(tester, true);
        await typeIn(tester, noteField(), "Snack @zoe");
        Finder chip = find.byKey(const ValueKey("create-chip-person-zoe"));
        expect(chip, findsNothing);
        await showKeyboard(tester, false);
        expect(chip, findsOneWidget);
        expect(tester.getRect(chip).right, lessThanOrEqualTo(360));
        await showKeyboard(tester, true);
        await typeIn(tester, noteField(), "Snack @zoey");
        expect(find.byType(NoteHashtagChips), findsOneWidget);
        expect(find.textContaining("+ @"), findsNothing);
        await showKeyboard(tester, false);
        expect(find.text("+ @zoey"), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('a keyboard without an inset leaves the word open while the user types', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      await openLunch(tester, db);
      await tester.showKeyboard(noteField());
      await typeIn(tester, noteField(), "Lunch #fuel");
      // Turning the screen changes the metrics and not the keyboard.
      tester.view.physicalSize = const Size(2400, 1000);
      await settle(tester);
      expect(labelsOfPage(tester).selectedPks(LabelKind.tag), isEmpty);
      expect(labelsOfPage(tester).caretQuery?.query, "fuel");
    });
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

    // Opens the editor of a composite whose first item has the tags "fuel" and "road trip" and whose
    // second has "fuel", with the sheet of the first item when `sheet` is set.
    Future<CompositeDraft> openTagged(FinanceDatabase db, WidgetTester tester, {bool sheet = false}) async {
      await seedLabels(db, tester);
      CompositeDraft draft = await twoItems(db, tester);
      await dbRun(tester, () async {
        await db.setTransactionTags(draft.items.first.transactionPk!, ["t-fuel", "t-road"]);
        await db.setTransactionTags(draft.items.last.transactionPk!, ["t-fuel"]);
      });
      draft = await dbRun(tester, () async => (await loadCompositeDraft(db, draft.compositePk!))!);
      phoneScreen(tester, height: 2400);
      await pumpAndOpen(
        tester,
        (context) => pushRoute(
          context,
          CompositeTransactionPage(
            draft: draft,
            openItemPk: sheet ? draft.items.first.transactionPk : null,
          ),
        ),
      );
      await settle(tester);
      return draft;
    }

    testWidgets('a tag deleted elsewhere leaves every item, also one that alone has it', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      CompositeDraft draft = await openTagged(db, tester);
      // Runs in the page's own zone, as a delete from another page does.
      unawaited(tagStore.delete("t-fuel").then((_) => tagStore.delete("t-road")));
      await settle(tester);
      await settle(tester);
      expect(draft.items.map((i) => i.tagPks), [<String>[], <String>[]]);
      expect(inRow(LabelKind.tag, "#fuel"), findsNothing);
      // The deletion is saved already, so leaving asks nothing.
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(CompositeTransactionPage), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a new shared tag shows on every item, and saving creates it once', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      CompositeDraft draft = await openTagged(db, tester);
      Finder shared = find.descendant(
        of: find.byType(TransactionNotesTextInput),
        matching: find.byType(TextField),
      );
      await tester.ensureVisible(shared);
      await typeIn(tester, shared, "Mall run #kfc ");
      await tester.tap(find.text("+ #kfc"));
      await settle(tester);
      String pk = draft.items.first.tagPks.last;
      expect(draft.items.map((i) => i.tagPks), [
        ["t-fuel", "t-road", pk],
        ["t-fuel", pk],
      ]);
      // What every item has shows on the page, and not on the rows of the items.
      expect(inRow(LabelKind.tag, "#kfc"), findsOneWidget);
      expect(find.descendant(of: find.byType(UserTagChip), matching: find.text("#kfc")), findsNothing);
      expect(await dbRun(tester, () => db.select(db.tags).get()), hasLength(3));
      Finder save = find.byKey(const ValueKey("composite-save"));
      await tester.ensureVisible(save);
      await settle(tester);
      await tester.tap(save);
      await settle(tester);
      expect(
        (await dbRun(tester, () => db.select(db.tags).get())).where((t) => t.name == "kfc").map((t) => t.tagPk),
        [pk],
      );
      expect(await dbRun(tester, tagStore.usageCounts), {"t-fuel": 2, "t-road": 1, pk: 2});
      expect(tester.takeException(), isNull);
    });

    testWidgets('a save that fails creates no tag, and the next one creates it once', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      CompositeDraft draft = await openTagged(db, tester);
      Finder shared = find.descendant(
        of: find.byType(TransactionNotesTextInput),
        matching: find.byType(TextField),
      );
      await tester.ensureVisible(shared);
      await typeIn(tester, shared, "Mall run #kfc ");
      await tester.tap(find.text("+ #kfc"));
      await settle(tester);
      String pk = draft.items.first.tagPks.last;
      Future<Iterable<String>> stored() async => (await dbRun(tester, () => db.select(db.tags).get()))
          .where((t) => t.name == "kfc")
          .map((t) => t.tagPk);
      // The links are written after the tags.
      await dbRun(
        tester,
        () => db.customStatement("CREATE TRIGGER invented_failure BEFORE INSERT ON transaction_to_tag_links "
            "BEGIN SELECT RAISE(ABORT, 'invented failure'); END"),
      );
      Finder save = find.byKey(const ValueKey("composite-save"));
      await tester.ensureVisible(save);
      await settle(tester);
      await tester.tap(save);
      await settle(tester);
      expect(find.text("Couldn't Save the Transaction"), findsOneWidget);
      expect(await stored(), isEmpty);
      await tester.tap(find.text("OK"));
      await settle(tester);
      expect(inRow(LabelKind.tag, "#kfc"), findsWidgets);
      await dbRun(tester, () => db.customStatement("DROP TRIGGER invented_failure"));
      await tester.tap(save);
      await settle(tester);
      expect(find.byType(CompositeTransactionPage), findsNothing);
      expect(await stored(), [pk]);
      expect((await dbRun(tester, tagStore.usageCounts))[pk], 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a new shared tag gives way to one that got its name in the meantime', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      CompositeDraft draft = await openTagged(db, tester);
      Finder shared = find.descendant(
        of: find.byType(TransactionNotesTextInput),
        matching: find.byType(TextField),
      );
      await tester.ensureVisible(shared);
      await typeIn(tester, shared, "Mall run #kfc ");
      await tester.tap(find.text("+ #kfc"));
      await settle(tester);
      late Label synced;
      unawaited(tagStore.create("KFC").then((label) => synced = label));
      await settle(tester);
      Finder save = find.byKey(const ValueKey("composite-save"));
      await tester.ensureVisible(save);
      await settle(tester);
      await tester.tap(save);
      await settle(tester);
      expect(await dbRun(tester, () => db.select(db.tags).get()), hasLength(4));
      for (CompositeItemDraft item in draft.items) {
        expect(
          await dbRun(tester, () => db.getTagPksOfTransaction(item.transactionPk!)),
          contains(synced.pk),
        );
      }
      expect((await dbRun(tester, tagStore.usageCounts))[synced.pk], 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tap on a chip in the sheet of an item writes the name in its note', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      CompositeDraft draft = await openTagged(db, tester, sheet: true);
      Finder sheet = find.byType(CompositeItemSheet);
      Finder chip = find.descendant(of: sheet, matching: find.text("@maria")).last;
      await tester.ensureVisible(chip);
      await settle(tester);
      await tester.tap(chip);
      await settle(tester);
      Finder done = find.descendant(of: sheet, matching: find.text("Done"));
      await tester.ensureVisible(done);
      await settle(tester);
      await tester.tap(done);
      await settle(tester);
      expect(draft.items.first.personPks, ["p-maria"]);
      expect(draft.items.first.note, "@maria");
      expect(tester.takeException(), isNull);
    });

    testWidgets('a new tag made in the sheet of an item stays only with Done', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      CompositeDraft draft = await openTagged(db, tester, sheet: true);
      Finder sheet = find.byType(CompositeItemSheet);
      Finder note = find.descendant(
        of: sheet,
        matching: find.widgetWithText(TextField, "Notes"),
      );
      Future<void> makeTag() async {
        await tester.ensureVisible(note);
        await typeIn(tester, note, "Zip broke #kfc ");
        await tester.tap(find.descendant(of: sheet, matching: find.text("+ #kfc")));
        await settle(tester);
        expect(find.descendant(of: sheet, matching: find.text("#kfc")), findsWidgets);
      }

      await makeTag();
      await tester.binding.handlePopRoute();
      await settle(tester);
      await tester.tap(find.text("Discard"));
      await settle(tester);
      expect(sheet, findsNothing);
      expect(draft.unsavedLabels.of(LabelKind.tag), isEmpty);
      expect(inRow(LabelKind.tag, "#kfc"), findsNothing);

      await tester.ensureVisible(find.text("Jacket"));
      await settle(tester);
      await tester.tap(find.text("Jacket"));
      await settle(tester);
      await makeTag();
      Finder done = find.descendant(of: sheet, matching: find.text("Done"));
      await tester.ensureVisible(done);
      await settle(tester);
      await tester.tap(done);
      await settle(tester);
      String pk = draft.unsavedLabels.of(LabelKind.tag).single.pk;
      expect(draft.items.map((i) => i.tagPks.contains(pk)), [true, false]);
      expect(await dbRun(tester, () => db.select(db.tags).get()), hasLength(3));
      Finder save = find.byKey(const ValueKey("composite-save"));
      await tester.ensureVisible(save);
      await settle(tester);
      await tester.tap(save);
      await settle(tester);
      expect(
        await dbRun(tester, () => db.getTagPksOfTransaction(draft.items.first.transactionPk!)),
        unorderedEquals(["t-fuel", "t-road", pk]),
      );
      expect(await dbRun(tester, () => db.select(db.tags).get()), hasLength(4));
      expect(tester.takeException(), isNull);
    });

    testWidgets('closing the keyboard applies the last word of the shared note and of an item', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      CompositeDraft draft = await openTagged(db, tester);
      Finder shared = find.descendant(
        of: find.byType(TransactionNotesTextInput),
        matching: find.byType(TextField),
      );
      await tester.ensureVisible(shared);
      await tester.showKeyboard(shared);
      await showKeyboard(tester, true);
      await typeIn(tester, shared, "Mall run @dan");
      expect(draft.items.map((i) => i.personPks), [<String>[], <String>[]]);
      await showKeyboard(tester, false);
      expect(draft.items.map((i) => i.personPks), [
        ["p-dan"],
        ["p-dan"],
      ]);

      await tester.ensureVisible(find.text("Jacket"));
      await settle(tester);
      await tester.tap(find.text("Jacket"));
      await settle(tester);
      Finder sheet = find.byType(CompositeItemSheet);
      Finder note = find.descendant(
        of: find.descendant(of: sheet, matching: find.byType(NoteLabelsFocus)),
        matching: find.byType(TextField),
      );
      await tester.ensureVisible(note);
      await tester.showKeyboard(note);
      await showKeyboard(tester, true);
      await typeIn(tester, note, "Zip broke @maria");
      NoteLabels labels = tester
          .widget<NoteLabelRow>(find.descendant(of: sheet, matching: find.byType(NoteLabelRow)).first)
          .labels;
      expect(labels.selectedPks(LabelKind.person), ["p-dan"]);
      await showKeyboard(tester, false);
      expect(labels.selectedPks(LabelKind.person), ["p-dan", "p-maria"]);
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

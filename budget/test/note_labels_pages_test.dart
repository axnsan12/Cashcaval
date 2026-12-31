import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/editLabelsPage.dart' show EditLabelPopup;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/noteLabels.dart';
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

import 'helpers/itemized_page.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The tags and people rows and the notes box on the transaction page and in the editor of a receipt
// (TP-04 … TP-08, TP-12, TP-43 … TP-45, TP-48, TP-49). Data is invented.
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
          ("t-pebble", "pebble_burger", 0),
          ("t-road", "road_trip", 1),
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

  // The boxes that browse tags and people. The row of accounts has one too.
  final Finder labelBoxes = find.descendant(
    of: find.byWidgetPredicate((w) =>
        w.key == const ValueKey("labels-row-tag") || w.key == const ValueKey("labels-row-person")),
    matching: find.byKey(const ValueKey("browse-box")),
  );

  Future<String> nameOf(FinanceDatabase db, WidgetTester tester, String tagPk) async =>
      (await dbRun(tester, () => (db.select(db.tags)..where((t) => t.tagPk.equals(tagPk))).getSingle())).name;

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
    expect(labelBoxes, findsNWidgets(2));
    expect(inRow(LabelKind.tag, "#pebble_burger"), findsWidgets);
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
    expect(labelBoxes, findsNWidgets(2));
    await tester.tap(find.text("Add a tag").last);
    await settle(tester);
    expect(find.byType(EditLabelPopup), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('typing a tag and a space selects it, and saving writes the link', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seedLabels(db, tester);
    await openLunch(tester, db);
    await tester.enterText(noteField(), "Lunch #pebble_burger @maria ");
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
    expect((await lunch(db, tester)).note, "Lunch #pebble_burger @maria");
  });

  // The names on the chips of a row. The list behind it can build a chip twice while it scrolls.
  List<String> chipsOfRow(WidgetTester tester, LabelKind kind) => [
        for (Label label in tester
            .widget<BrowsableChips<Label>>(find.descendant(
              of: find.byKey(ValueKey("labels-row-${kind.name}")),
              matching: find.byWidgetPredicate((w) => w is BrowsableChips<Label>),
            ))
            .items)
          label.name,
      ];

  Finder chipOf(LabelKind kind, String text) =>
      find.ancestor(of: inRow(kind, text), matching: find.byType(ChoiceChip)).first;

  testWidgets('a tag that was typed goes off with its text, also after a reopen', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seedLabels(db, tester);
    await openLunch(tester, db);
    await tester.enterText(noteField(), "Lunch #pebble_burger ");
    await settle(tester);
    await tester.tap(inRow(LabelKind.tag, "#pebble_burger").last);
    await settle(tester);
    expect(labelsOfPage(tester).selectedPks(LabelKind.tag), isEmpty);
    // The chip of the word that is off comes before the suggested tags.
    expect(inRow(LabelKind.tag, "#pebble_burger"), findsWidgets);
    expect(
      tester.getRect(chipOf(LabelKind.tag, "#pebble_burger")).left,
      lessThan(tester.getRect(chipOf(LabelKind.tag, "#road_trip")).left),
    );
    await saveChanges(tester);
    expect(await dbRun(tester, () => db.getTagPksOfTransaction("lunch")), isEmpty);
    expect(
      await dbRun(tester, () => db.getDismissedTokens("lunch", HashtagKind.tag)),
      {"pebble_burger"},
    );
    // Reopened, the note still names the tag and the tag stays off, also after another edit.
    await tester.pumpWidget(Container());
    await openLunch(tester, db);
    await tester.enterText(noteField(), "Lunch #pebble_burger with fries");
    await settle(tester);
    expect(labelsOfPage(tester).selectedPks(LabelKind.tag), isEmpty);
    // A tap turns the word on, and the next one takes it out, because it wasn't typed since the page opened.
    await tester.tap(inRow(LabelKind.tag, "#pebble_burger").last);
    await settle(tester);
    expect(labelsOfPage(tester).selectedPks(LabelKind.tag), ["t-pebble"]);
    expect(tester.widget<TextField>(noteField()).controller!.text, "Lunch #pebble_burger with fries");
    await tester.tap(inRow(LabelKind.tag, "#pebble_burger").last);
    await settle(tester);
    expect(tester.widget<TextField>(noteField()).controller!.text, "Lunch with fries");
    expect(tester.takeException(), isNull);
  });

  testWidgets('the tags row sits as far below the notes box as the people row below the tags', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seedLabels(db, tester);
    await openLunch(tester, db);
    Rect notes = tester.getRect(find.byType(TransactionNotesTextInput));
    List<Rect> boxes = [
      for (int i = 0; i < labelBoxes.evaluate().length; i++) tester.getRect(labelBoxes.at(i)),
    ];
    boxes.sort((a, b) => a.top.compareTo(b.top));
    expect(boxes.length, greaterThanOrEqualTo(2));
    double notesToTags = boxes[0].top - notes.bottom;
    double tagsToPeople = boxes[1].top - boxes[0].bottom;
    expect(notesToTags, greaterThanOrEqualTo(tagsToPeople));
    // A new tag stands in the row, so nothing moves.
    await tester.enterText(noteField(), "Snack #kfc ");
    await settle(tester);
    Rect tagsBox = tester.getRect(labelBoxes.first);
    expect(tagsBox, boxes[0]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a typed word makes a tag on the page, and saving creates it', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seedLabels(db, tester);
    await openLunch(tester, db);
    await tester.enterText(noteField(), "Snack #kfc ");
    await settle(tester);
    expect(find.text("+ #kfc"), findsNothing);
    expect(inRow(LabelKind.tag, "#kfc"), findsWidgets);
    String pk = labelsOfPage(tester).selectedPks(LabelKind.tag).single;
    // The tag is on the page only.
    expect(await dbRun(tester, () => db.select(db.tags).get()), hasLength(3));
    // Unselected, its chip stays, and a tap on it selects it again.
    await tester.tap(inRow(LabelKind.tag, "#kfc").last);
    await settle(tester);
    expect(labelsOfPage(tester).selectedPks(LabelKind.tag), isEmpty);
    expect(tester.widget<TextField>(noteField()).controller!.text, "Snack #kfc ");
    await tester.tap(inRow(LabelKind.tag, "#kfc").last);
    await settle(tester);
    expect(labelsOfPage(tester).selectedPks(LabelKind.tag), [pk]);
    await saveChanges(tester);
    List<Tag> tags = await dbRun(tester, () => db.select(db.tags).get());
    expect(tags.firstWhere((t) => t.name == "kfc").tagPk, pk);
    expect(await dbRun(tester, () => db.getTagPksOfTransaction("lunch")), [pk]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a new tag that is turned off is not created', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await seedLabels(db, tester);
    await openLunch(tester, db);
    await tester.enterText(noteField(), "We are #winning ");
    await settle(tester);
    await tester.tap(inRow(LabelKind.tag, "#winning").last);
    await settle(tester);
    await saveChanges(tester);
    expect(await dbRun(tester, () => db.select(db.tags).get()), hasLength(3));
    expect((await lunch(db, tester)).note, "We are #winning");
    expect(await dbRun(tester, () => db.getDismissedTokens("lunch", HashtagKind.tag)), {"winning"});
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
    // The word makes no tag before the note is edited.
    expect(labelsOfPage(tester).selectedPks(LabelKind.tag), isEmpty);
    await tester.enterText(noteField(), "Snacks #kfc ");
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
      await tester.tap(inRow(LabelKind.tag, "#pebble_burger").last);
      await settle(tester);
      expect(noteText(tester), "Lunch #pebble_burger");
      expect(labelsOfPage(tester).selectedPks(LabelKind.tag), ["t-pebble"]);
      await tester.tap(inRow(LabelKind.tag, "#pebble_burger").last);
      await settle(tester);
      expect(noteText(tester), "Lunch");
      expect(labelsOfPage(tester).selectedPks(LabelKind.tag), isEmpty);
      expect(labelsOfPage(tester).offWords, isEmpty);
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

    testWidgets('a word that a tap wrote is taken out also after other text was typed', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      await openLunch(tester, db);
      await tester.tap(inRow(LabelKind.tag, "#pebble_burger").last);
      await settle(tester);
      await tester.enterText(noteField(), "${noteText(tester)} with fries");
      await settle(tester);
      await tester.tap(inRow(LabelKind.tag, "#pebble_burger").last);
      await settle(tester);
      expect(noteText(tester), "with fries");
      expect(labelsOfPage(tester).selectedPks(LabelKind.tag), isEmpty);
    });

    testWidgets('a word is taken out from the middle of the note', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      await openLunch(tester, db);
      await tester.tap(inRow(LabelKind.tag, "#pebble_burger").last);
      await settle(tester);
      // The second chip can lie outside the test screen, so the tap is made on the labels.
      NoteLabels labels = labelsOfPage(tester);
      labels.toggle(LabelKind.tag, labels.labelOf(LabelKind.tag, "t-road")!);
      await settle(tester);
      expect(noteText(tester), "#pebble_burger #road_trip");
      await tester.tap(inRow(LabelKind.tag, "#pebble_burger").last);
      await settle(tester);
      expect(noteText(tester), "#road_trip");
      expect(labels.selectedPks(LabelKind.tag), ["t-road"]);
    });

    testWidgets('a typed name is not repeated', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      await openLunch(tester, db);
      await tester.enterText(noteField(), "Lunch #pebble_burger ");
      await settle(tester);
      // The user typed the words, so the tap unselects the tag and leaves them.
      await tester.tap(inRow(LabelKind.tag, "#pebble_burger").last);
      await settle(tester);
      expect(noteText(tester), "Lunch #pebble_burger ");
      expect(labelsOfPage(tester).offWords, {"#pebble_burger"});
      // Selecting it again does not repeat them.
      await tester.tap(inRow(LabelKind.tag, "#pebble_burger").last);
      await settle(tester);
      expect(noteText(tester), "Lunch #pebble_burger ");
      expect(labelsOfPage(tester).selectedPks(LabelKind.tag), ["t-pebble"]);
    });

    testWidgets('a full note takes no name, and a message says so', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      await openLunch(tester, db);
      String full = "x" * (NOTE_LIMIT - 3);
      await tester.enterText(noteField(), full);
      await settle(tester);
      await tester.ensureVisible(inRow(LabelKind.tag, "#pebble_burger").last);
      await settle(tester);
      await tester.tap(inRow(LabelKind.tag, "#pebble_burger").last);
      await settle(tester);
      expect(noteText(tester), full);
      expect(labelsOfPage(tester).selectedPks(LabelKind.tag), isEmpty);
      expect(find.text("Note is full"), findsOneWidget);
      await dismissSnackbars(tester);
      // The box takes the text up to the limit.
      await tester.enterText(noteField(), "${full}abcdef");
      await settle(tester);
      expect(noteText(tester), "${full}abc");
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
    expect(chips.items.map((l) => l.name), ["road_trip", "fuel", "pebble_burger"]);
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
      "Lunch #pebble_burger ",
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
    Future<void> setNote(FinanceDatabase db, String pk, String note) =>
        (db.update(db.transactions)..where((t) => t.transactionPk.equals(pk)))
            .write(TransactionsCompanion(note: Value(note)));

    // "lunch" and "taxi" have the tag "fuel", and "lunch" has "road_trip" and Dan too.
    Future<void> seedUse(FinanceDatabase db, WidgetTester tester) async {
      await seedLabels(db, tester);
      await dbRun(tester, () async {
        await db.into(db.transactions).insert(
              TransactionsCompanion.insert(
                transactionPk: Value("taxi"),
                name: "Taxi",
                amount: -9,
                note: "#fuel",
                categoryFk: "food",
                walletFk: Value("card"),
              ),
            );
        await setNote(db, "lunch", "#fuel #road_trip @dan");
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
        await dbRun(tester, () async {
          await setNote(db, "lunch", "#fuel @dan");
          await db.setTransactionTags("lunch", ["t-fuel"]);
        });
        await openLunch(tester, db, textScale: scale, width: 360);
        // The tag is selected here and the transaction is not saved.
        await tester.tap(inRow(LabelKind.tag, "#pebble_burger").last);
        await settle(tester);
        expect(noteText(tester), "#fuel @dan #pebble_burger");
        await hold(tester, inRow(LabelKind.tag, "#pebble_burger").last);
        expect(tester.getRect(deleteButton).right, lessThanOrEqualTo(360));
        await tester.tap(deleteButton);
        await settle(tester);
        expect(find.text("Delete tag?"), findsOneWidget);
        expect(find.text("No saved transaction uses this tag."), findsOneWidget);
        await tester.tap(find.text("Delete"));
        await settle(tester);
        expect(find.byType(EditLabelPopup), findsNothing);
        // The word stays in the note that is open, as plain text.
        expect(noteText(tester), "#fuel @dan #pebble_burger");
        expect(labelsOfPage(tester).selectedPks(LabelKind.tag), ["t-fuel"]);
        expect(labelsOfPage(tester).offWords, {"#pebble_burger"});
        expect(
          (await dbRun(tester, () => db.select(db.tags).get())).map((t) => t.tagPk),
          isNot(contains("t-pebble")),
        );
        // A save makes no new tag of it.
        await saveChanges(tester);
        expect(await dbRun(tester, () => db.select(db.tags).get()), hasLength(2));
        expect(await dbRun(tester, () => db.getTagPksOfTransaction("lunch")), ["t-fuel"]);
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
      expect(noteText(tester), "Snack #petrol ");
      expect(labelsOfPage(tester).selectedPks(LabelKind.tag), ["t-fuel"]);
      await saveChanges(tester);
      expect(await dbRun(tester, () => db.getTagPksOfTransaction("lunch")), ["t-fuel"]);
      expect(tester.takeException(), isNull);
    });

    for (bool edit in [true, false]) {
      testWidgets('renames a tag that saved notes have, and asks what to do with them (${edit ? "edit" : "unlink"})',
          (tester) async {
        FinanceDatabase db = await openTestDatabase(tester);
        await seedUse(db, tester);
        await openLunch(tester, db, width: 360);
        await hold(tester, inRow(LabelKind.tag, "#fuel").last);
        await typeIn(tester, find.byKey(const ValueKey("label-name")), "petrol");
        Finder save = find.descendant(
            of: find.byType(EditLabelPopup), matching: find.text("Save Changes"));
        await tester.tap(save);
        await settle(tester);
        expect(find.text("Rename tag?"), findsOneWidget);
        expect(find.text("#fuel → #petrol"), findsOneWidget);
        await tester.tap(find.text("Cancel"));
        await settle(tester);
        // Nothing is saved, and the editor is still open.
        expect(await nameOf(db, tester, "t-fuel"), "fuel");
        expect(save, findsOneWidget);
        await tester.tap(save);
        await settle(tester);
        await tester.tap(find.text(edit ? "Edit Notes" : "Unlink"));
        await settle(tester);
        expect(find.byType(EditLabelPopup), findsNothing);
        expect(await nameOf(db, tester, "t-fuel"), "petrol");
        expect(noteText(tester), edit ? "#petrol #road_trip @dan" : "#fuel #road_trip @dan");
        expect(labelsOfPage(tester).selectedPks(LabelKind.tag), edit ? ["t-fuel", "t-road"] : ["t-road"]);
        expect((await dbRun(tester, () => db.getTransactionFromPk("taxi"))).note, edit ? "#petrol" : "#fuel");
        expect(await dbRun(tester, () => db.getTagPksOfTransaction("taxi")), edit ? ["t-fuel"] : isEmpty);
        // The saved note changed the same way, so leaving asks nothing.
        await tester.binding.handlePopRoute();
        await settle(tester);
        expect(find.byType(AddTransactionPage), findsNothing);
        expect(await dbRun(tester, () => db.select(db.tags).get()), hasLength(3));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('on a new tag edits it on the page, and deletes it without a question', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedUse(db, tester);
      await openLunch(tester, db);
      await typeIn(tester, noteField(), "Snack @zoe ");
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
      expect(noteText(tester), startsWith("Snack"));
      expect(noteText(tester), isNot(contains("zoe")));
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
      Finder row = find.byKey(const ValueKey("picker-row-#pebble_burger"));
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
                  TagsCompanion.insert(tagPk: Value("t-$i"), name: "thing_$i", order: i),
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
        await tester.dragUntilVisible(row("thing_32"), list, const Offset(0, -120));
        await settle(tester);
        double listTop = tester.getRect(list).top;
        double before = top("thing_33");
        double held = top("thing_34");

        await tester.longPress(row("thing_34"));
        await settle(tester);
        if (delete) {
          await tester.tap(deleteButton);
          await settle(tester);
          await tester.tap(find.text("Delete"));
        } else {
          await typeIn(tester, find.byKey(const ValueKey("label-name")), "thing_34b");
          await tester.tap(find.descendant(
              of: find.byType(EditLabelPopup), matching: find.text("Save Changes")));
        }
        await settle(tester);
        await settle(tester);
        expect(row("thing_34"), findsNothing);
        expect(find.text(delete ? "All tags (42)" : "All tags (43)"), findsOneWidget);
        expect(tester.getRect(list).top, closeTo(listTop, 0.1));
        expect(top("thing_33"), closeTo(before, 0.1));
        // The next tag moves up, or the new name takes the place of the old one.
        expect(top(delete ? "thing_35" : "thing_34b"), closeTo(held, 0.1));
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
      Finder row = find.byKey(const ValueKey("picker-row-#pebble_burger"));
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
      await typeIn(tester, noteField(), "Lunch #road_trip");
      TextEditingController note = tester.widget<TextField>(noteField()).controller!;
      TextSelection caret = note.selection;
      expect(labelsOfPage(tester).selectedPks(LabelKind.tag), isEmpty);
      await showKeyboard(tester, false);
      expect(labelsOfPage(tester).selectedPks(LabelKind.tag), ["t-road"]);
      expect(note.text, "Lunch #road_trip");
      expect(note.selection, caret);
      expect(tester.widget<EditableText>(
        find.descendant(of: noteField(), matching: find.byType(EditableText)),
      ).focusNode.hasFocus, isTrue);
      expect(tester.takeException(), isNull);
    });

    for (double scale in [1.0, 1.3]) {
      testWidgets('makes a new person, and typing on takes them back (scale $scale)', (tester) async {
        FinanceDatabase db = await openTestDatabase(tester);
        await seedLabels(db, tester);
        await openLunch(tester, db, textScale: scale, width: 360);
        await tester.showKeyboard(noteField());
        await showKeyboard(tester, true);
        await typeIn(tester, noteField(), "Snack @zoe");
        expect(inRow(LabelKind.person, "@zoe"), findsNothing);
        await showKeyboard(tester, false);
        expect(inRow(LabelKind.person, "@zoe"), findsWidgets);
        expect(tester.getRect(chipOf(LabelKind.person, "@zoe")).right, lessThanOrEqualTo(360));
        await showKeyboard(tester, true);
        await typeIn(tester, noteField(), "Snack @zoey");
        expect(inRow(LabelKind.person, "@zoe"), findsNothing);
        expect(labelsOfPage(tester).unsaved.of(LabelKind.person), isEmpty);
        await showKeyboard(tester, false);
        expect(inRow(LabelKind.person, "@zoey"), findsWidgets);
        expect(labelsOfPage(tester).unsaved.of(LabelKind.person), hasLength(1));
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
                name: "a_very_long_tag_name_that_goes_on_and_on_and_on_past_the_row",
                order: 9,
              ),
            );
        await (db.update(db.transactions)..where((t) => t.transactionPk.equals("lunch"))).write(
          const TransactionsCompanion(
            note: Value("#a_very_long_tag_name_that_goes_on_and_on_and_on_past_the_row"),
          ),
        );
        await db.setTransactionTags("lunch", ["t-long"]);
      });
      await openLunch(tester, db, textScale: scale, width: 360);
      Rect row = tester.getRect(find.byKey(const ValueKey("labels-row-tag")));
      expect(row.width, lessThanOrEqualTo(360));
      Rect box = tester.getRect(labelBoxes.first);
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

    testWidgets('the tags and people of the note go on every item', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      CompositeDraft draft = await twoItems(db, tester);
      phoneScreen(tester, height: 2400);
      await pumpAndOpen(
        tester,
        (context) => openDraft(context, draft),
      );
      await settle(tester);
      Finder note = find.descendant(
        of: find.byType(TransactionNotesTextInput),
        matching: find.byType(TextField),
      );
      await tester.ensureVisible(note);
      await settle(tester);
      await tester.enterText(note, "Mall run #road_trip with @dan ");
      await settle(tester);
      expect([draft.tagPks, draft.personPks], [["t-road"], ["p-dan"]]);
      // The notes of the items don't have the words.
      expect(draft.items.map((i) => [...i.tagPks, ...i.personPks]), [isEmpty, isEmpty]);
      Finder save = find.byKey(const ValueKey("save-transaction"));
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

    testWidgets('a tag of the whole receipt stands first in the sheet of an item, and stays on', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      CompositeDraft draft = await twoItems(db, tester);
      phoneScreen(tester, height: 2400);
      await pumpAndOpen(
        tester,
        (context) => openDraft(context, draft),
      );
      await settle(tester);
      Finder note = find.descendant(
        of: find.byType(TransactionNotesTextInput),
        matching: find.byType(TextField),
      );
      await tester.ensureVisible(note);
      await tester.enterText(note, "Mall run #road_trip ");
      await settle(tester);

      Finder snack = find.text("Snack");
      await tester.ensureVisible(snack);
      await settle(tester);
      await tester.tap(snack);
      await settle(tester);
      Finder sheet = find.byType(CompositeItemSheet);
      Finder tagsOfItem = find.descendant(of: sheet, matching: find.byKey(const ValueKey("labels-row-tag")));
      Finder chips = find.descendant(of: tagsOfItem, matching: find.byType(ChoiceChip));
      expect(tester.widget<ChoiceChip>(chips.first).selected, isTrue);
      expect(find.descendant(of: chips.first, matching: find.byIcon(Icons.receipt_long_rounded)), findsOneWidget);
      Finder chip = find.descendant(of: sheet, matching: find.text("#road_trip"));
      await tester.ensureVisible(chip.last);
      await settle(tester);
      await tester.tap(chip.last);
      await settle(tester);
      expect(tester.widget<ChoiceChip>(chips.first).selected, isTrue);
      expect(find.text("In the receipt's note"), findsOneWidget);
      await dismissSnackbars(tester);
      Finder done = find.descendant(of: sheet, matching: find.text("Done"));
      await tester.ensureVisible(done);
      await settle(tester);
      await tester.tap(done);
      await settle(tester);
      expect(sheet, findsNothing);
      expect(draft.tagPks, ["t-road"]);
      expect(draft.items.map((i) => (i.note, i.tagPks.length)), [("", 0), ("", 0)]);
      expect(tester.takeException(), isNull);
    });

    // Opens the editor of a composite whose first item has the tags "fuel" and "road_trip" and whose
    // second has "fuel", with the sheet of the first item when `sheet` is set.
    Future<CompositeDraft> openTagged(FinanceDatabase db, WidgetTester tester, {bool sheet = false}) async {
      await seedLabels(db, tester);
      CompositeDraft draft = await twoItems(db, tester);
      await dbRun(tester, () async {
        for (var (CompositeItemDraft item, String note, List<String> tags) in [
          (draft.items.first, "#fuel #road_trip", ["t-fuel", "t-road"]),
          (draft.items.last, "#fuel", ["t-fuel"]),
        ]) {
          await (db.update(db.transactions)..where((t) => t.transactionPk.equals(item.transactionPk!)))
              .write(TransactionsCompanion(note: Value(note)));
          await db.setTransactionTags(item.transactionPk!, tags);
        }
      });
      draft = await dbRun(tester, () async => (await loadCompositeDraft(db, draft.compositePk!))!);
      phoneScreen(tester, height: 2400);
      await pumpAndOpen(
        tester,
        (context) => openDraft(context, draft, openItemPk: sheet ? draft.items.first.transactionPk : null),
      );
      await settle(tester);
      return draft;
    }

    for (NotesChoice choice in NotesChoice.values) {
      testWidgets('a tag deleted elsewhere leaves every item, and a save does not make it again (${choice.name})',
          (tester) async {
        FinanceDatabase db = await openTestDatabase(tester);
        CompositeDraft draft = await openTagged(db, tester);
        List<Label> tags = await dbRun(tester, tagStore.getAll);
        Label tag(String pk) => tags.firstWhere((label) => label.pk == pk);
        // Runs in the page's own zone, as a delete from another page does.
        unawaited(deleteLabel(db, LabelKind.tag, tag("t-fuel"), choice: choice)
            .then((_) => deleteLabel(db, LabelKind.tag, tag("t-road"), choice: choice)));
        await settle(tester);
        await settle(tester);
        expect(draft.items.map((i) => i.tagPks), [<String>[], <String>[]]);
        expect(draft.items.map((i) => i.offWords), [
          {"#fuel", "#road_trip"},
          {"#fuel"},
        ]);
        expect(inRow(LabelKind.tag, "#fuel"), findsNothing);
        await typeIn(
          tester,
          find.descendant(of: find.byType(TransactionNotesTextInput), matching: find.byType(TextField)),
          "Mall run",
        );
        Finder save = find.byKey(const ValueKey("save-transaction"));
        await tester.ensureVisible(save);
        await settle(tester);
        await tester.tap(save);
        await settle(tester);
        expect(find.byType(AddTransactionPage), findsNothing);
        expect((await dbRun(tester, () => db.select(db.tags).get())).map((t) => t.tagPk), ["t-pebble"]);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('a tag deleted elsewhere is no change to ask about', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await openTagged(db, tester);
      List<Label> tags = await dbRun(tester, tagStore.getAll);
      unawaited(deleteLabel(db, LabelKind.tag, tags.firstWhere((label) => label.pk == "t-fuel")));
      await settle(tester);
      await settle(tester);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(AddTransactionPage), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tag renamed elsewhere is renamed in the notes of the open items', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      CompositeDraft draft = await openTagged(db, tester);
      List<Label> tags = await dbRun(tester, tagStore.getAll);
      unawaited(updateLabel(db, LabelKind.tag, tags.firstWhere((label) => label.pk == "t-fuel"),
          const LabelChanges(name: "petrol")));
      await settle(tester);
      await settle(tester);
      expect(draft.items.map((i) => i.note), ["#petrol #road_trip", "#petrol"]);
      expect(draft.items.map((i) => i.tagPks), [
        ["t-fuel", "t-road"],
        ["t-fuel"],
      ]);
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
      String pk = draft.tagPks.single;
      expect(draft.items.map((i) => i.tagPks), [
        ["t-fuel", "t-road"],
        ["t-fuel"],
      ]);
      // What every item has shows on the page, and not on the rows of the items.
      expect(chipsOfRow(tester, LabelKind.tag).where((name) => name == "kfc"), hasLength(1));
      expect(find.descendant(of: find.byType(UserTagChip), matching: find.text("#kfc")), findsNothing);
      expect(await dbRun(tester, () => db.select(db.tags).get()), hasLength(3));
      Finder save = find.byKey(const ValueKey("save-transaction"));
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
      String pk = draft.tagPks.single;
      Future<Iterable<String>> stored() async => (await dbRun(tester, () => db.select(db.tags).get()))
          .where((t) => t.name == "kfc")
          .map((t) => t.tagPk);
      // The links are written after the tags.
      await dbRun(
        tester,
        () => db.customStatement("CREATE TRIGGER invented_failure BEFORE INSERT ON transaction_to_tag_links "
            "BEGIN SELECT RAISE(ABORT, 'invented failure'); END"),
      );
      Finder save = find.byKey(const ValueKey("save-transaction"));
      await tester.ensureVisible(save);
      await settle(tester);
      await tester.tap(save);
      await settle(tester);
      expect(find.text("Cannot Create Transaction"), findsOneWidget);
      expect(await stored(), isEmpty);
      await dismissSnackbars(tester);
      expect(inRow(LabelKind.tag, "#kfc"), findsWidgets);
      await dbRun(tester, () => db.customStatement("DROP TRIGGER invented_failure"));
      await tester.tap(save);
      await settle(tester);
      expect(find.byType(AddTransactionPage), findsNothing);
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
      late Label synced;
      unawaited(insertLabel(db, LabelKind.tag, tagStore.draft("KFC")).then((label) => synced = label));
      await settle(tester);
      Finder save = find.byKey(const ValueKey("save-transaction"));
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
      expect(draft.items.first.note, "#fuel #road_trip @maria");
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
      Finder save = find.byKey(const ValueKey("save-transaction"));
      await tester.ensureVisible(save);
      await settle(tester);
      await tester.tap(save);
      await settle(tester);
      expect(
        await dbRun(tester, () => db.getTagPksOfTransaction(draft.items.first.transactionPk!)),
        [pk],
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
      expect(draft.personPks, isEmpty);
      await showKeyboard(tester, false);
      expect(draft.personPks, ["p-dan"]);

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
      expect(labels.fixedPks(LabelKind.person), ["p-dan"]);
      expect(labels.selectedPks(LabelKind.person), isEmpty);
      await showKeyboard(tester, false);
      expect(labels.selectedPks(LabelKind.person), ["p-maria"]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the note of one item selects for that item only', (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await seedLabels(db, tester);
      CompositeDraft draft = await twoItems(db, tester);
      phoneScreen(tester, height: 2400);
      await pumpAndOpen(
        tester,
        (context) => openDraft(context, draft, openItemPk: draft.items.first.transactionPk),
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

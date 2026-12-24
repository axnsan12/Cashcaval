import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/noteLabels.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// What a note does to the tags and people of its transaction (TP-07 … TP-11): the words select, a
// tap unselects and remembers it, and saving writes the links and the dismissals. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  late FinanceDatabase db;
  setUp(() {
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
  });
  tearDown(() => db.close());

  Label tag(String pk, String name, {bool archived = false}) => TagLabel(
    Tag(
      tagPk: pk,
      name: name,
      dateCreated: DateTime(2026),
      order: 0,
      archived: archived,
    ),
  );
  Label person(String pk, String name) => PersonLabel(
    Person(
      personPk: pk,
      name: name,
      dateCreated: DateTime(2026),
      order: 0,
      archived: false,
    ),
  );

  // A note box with the labels of §6.7, the way a page holds them.
  (TextEditingController, NoteLabels) open({
    String text = "",
    Iterable<String> tagPks = const [],
    Iterable<String> dismissedTags = const [],
    bool loaded = true,
  }) {
    TextEditingController controller = TextEditingController(text: text);
    NoteLabels labels = NoteLabels(
      noteController: controller,
      tagPks: tagPks,
      dismissedTags: dismissedTags,
      loaded: loaded,
      watchLabels: false,
    );
    labels.setLabels(LabelKind.tag, [
      tag("t-pebble", "pebble burger"),
      tag("t-road", "road trip"),
      tag("t-old", "old", archived: true),
    ]);
    labels.setLabels(LabelKind.person, [
      person("p-dan", "dan"),
      person("p-maria", "maria"),
    ]);
    addTearDown(labels.dispose);
    return (controller, labels);
  }

  // Types `text` at the end of the note, the way the keyboard does.
  void type(TextEditingController controller, NoteLabels labels, String text) {
    labels.setNoteFocused(true);
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  test('typing a tag and a space selects it, and the word under the caret selects nothing', () {
    var (controller, labels) = open();
    type(controller, labels, "Lunch #pebble bur");
    expect(labels.selectedPks(LabelKind.tag), isEmpty);
    type(controller, labels, "Lunch #pebble burger");
    expect(labels.selectedPks(LabelKind.tag), isEmpty);
    type(controller, labels, "Lunch #pebble burger ");
    expect(labels.selectedPks(LabelKind.tag), ["t-pebble"]);
  });

  test('people work like tags', () {
    var (controller, labels) = open();
    type(controller, labels, "Dinner with @dan and @maria ");
    expect(labels.selectedPks(LabelKind.person), ["p-dan", "p-maria"]);
    expect(labels.selectedPks(LabelKind.tag), isEmpty);
  });

  test('unselecting keeps the text, and editing the note elsewhere does not select it again', () {
    var (controller, labels) = open();
    type(controller, labels, "Lunch #pebble burger ");
    labels.toggle(LabelKind.tag, "t-pebble");
    expect(labels.selectedPks(LabelKind.tag), isEmpty);
    expect(controller.text, "Lunch #pebble burger ");
    expect(labels.dismissedKeys(LabelKind.tag), {"pebble burger"});
    type(controller, labels, "Lunch #pebble burger with fries ");
    expect(labels.selectedPks(LabelKind.tag), isEmpty);
    expect(
      labels.readoutOf(LabelKind.tag).dismissedChips.map((h) => h.key),
      ["pebble burger"],
    );
  });

  test('selecting again from the chip removes the dismissal', () {
    var (controller, labels) = open();
    type(controller, labels, "Lunch #pebble burger ");
    labels.toggle(LabelKind.tag, "t-pebble");
    labels.select(LabelKind.tag, "t-pebble");
    expect(labels.selectedPks(LabelKind.tag), ["t-pebble"]);
    expect(labels.dismissedKeys(LabelKind.tag), isEmpty);
  });

  test('deleting the text drops the dismissal and the tag that the text selected', () {
    var (controller, labels) = open();
    type(controller, labels, "Lunch #pebble burger ");
    labels.toggle(LabelKind.tag, "t-pebble");
    type(controller, labels, "Lunch ");
    expect(labels.dismissedKeys(LabelKind.tag), isEmpty);
    type(controller, labels, "Lunch #pebble burger ");
    expect(labels.selectedPks(LabelKind.tag), ["t-pebble"]);
    type(controller, labels, "Lunch ");
    expect(labels.selectedPks(LabelKind.tag), isEmpty);
  });

  test('a tag selected by a tap stays when its text goes', () {
    var (controller, labels) = open();
    labels.select(LabelKind.tag, "t-road");
    type(controller, labels, "Fuel #road trip ");
    type(controller, labels, "Fuel ");
    expect(labels.selectedPks(LabelKind.tag), ["t-road"]);
  });

  test('opening a saved transaction selects nothing from its note until the note is edited', () {
    var (controller, labels) = open(text: "Lunch #pebble burger");
    expect(labels.selectedPks(LabelKind.tag), isEmpty);
    labels.setNoteFocused(true);
    controller.selection = TextSelection.collapsed(offset: 3);
    expect(labels.selectedPks(LabelKind.tag), isEmpty);
    type(controller, labels, "Lunch #pebble burger ");
    expect(labels.selectedPks(LabelKind.tag), ["t-pebble"]);
  });

  test('a saved dismissal keeps the tag off when the note is reopened and edited', () {
    var (controller, labels) = open(
      text: "Lunch #pebble burger",
      dismissedTags: ["pebble burger"],
    );
    type(controller, labels, "Lunch #pebble burger and more");
    expect(labels.selectedPks(LabelKind.tag), isEmpty);
    expect(labels.dismissedKeys(LabelKind.tag), {"pebble burger"});
  });

  group('a new label', () {
    Future<List<String>> tagNames() async =>
        [for (Tag tag in await db.select(db.tags).get()) tag.name];

    test('from a create chip is selected, and only saving creates it', () async {
      var (controller, labels) = open();
      type(controller, labels, "Snack #kfc with @ioana ");
      expect(
        labels.readoutOf(LabelKind.tag).createChips.map((h) => h.token.name),
        ["kfc"],
      );
      Label kfc = labels.createAndSelect(LabelKind.tag, "kfc", fromNote: true);
      Label ioana = labels.createAndSelect(LabelKind.person, "ioana", fromNote: true);
      expect(labels.selectedPks(LabelKind.tag), [kfc.pk]);
      expect(labels.isUnsaved(LabelKind.tag, kfc.pk), isTrue);
      expect(labels.hasHashtagChips, isFalse);
      expect(controller.text, "Snack #kfc with @ioana ");
      expect(await tagNames(), isEmpty);
      expect(await db.select(db.people).get(), isEmpty);

      await labels.save("t1");
      expect(await tagNames(), ["kfc"]);
      expect((await db.select(db.people).get()).map((p) => p.name), ["ioana"]);
      expect(await db.getTagPksOfTransaction("t1"), [kfc.pk]);
      expect(await db.getPersonPksOfTransaction("t1"), [ioana.pk]);
      // A second save finds the label it created.
      await labels.save("t1");
      expect(await tagNames(), ["kfc"]);
      expect(await db.getTagPksOfTransaction("t1"), [kfc.pk]);
    });

    test('that is unselected again leaves nothing behind but its create chip', () async {
      var (controller, labels) = open();
      type(controller, labels, "Snack #kfc ");
      Label kfc = labels.createAndSelect(LabelKind.tag, "kfc", fromNote: true);
      labels.toggle(LabelKind.tag, kfc.pk);
      expect(labels.selectedPks(LabelKind.tag), isEmpty);
      expect(labels.labelOf(LabelKind.tag, kfc.pk), isNull);
      expect(labels.readoutOf(LabelKind.tag).createChips.single.key, "kfc");
      await labels.save("t1");
      expect(await tagNames(), isEmpty);
    });

    test('from a create chip goes when its word goes', () {
      for (String text in ["Snack #kfcs ", "Snack "]) {
        var (controller, labels) = open();
        type(controller, labels, "Snack #kfc ");
        Label kfc = labels.createAndSelect(LabelKind.tag, "kfc", fromNote: true);
        type(controller, labels, "Snack #kfc today ");
        expect(labels.selectedPks(LabelKind.tag), [kfc.pk]);
        type(controller, labels, text);
        expect(labels.selectedPks(LabelKind.tag), isEmpty, reason: text);
        expect(labels.labelOf(LabelKind.tag, kfc.pk), isNull, reason: text);
      }
    });

    test('made by name is written in the note, and taken out again by the next tap', () {
      var (controller, labels) = open(text: "Snack");
      Label kfc = labels.createAndSelect(LabelKind.tag, "kfc");
      expect(controller.text, "Snack #kfc");
      labels.toggle(LabelKind.tag, kfc.pk);
      expect(controller.text, "Snack");
      expect(labels.labelsOf(LabelKind.tag), hasLength(3));
      expect(labels.hasHashtagChips, isFalse);
    });

    test('stays selected under another name, and is saved with it', () async {
      var (controller, labels) = open();
      type(controller, labels, "Snack #kfc ");
      Label kfc = labels.createAndSelect(LabelKind.tag, "kfc", fromNote: true);
      labels.unsaved.put(
        LabelKind.tag,
        tagStore.changed(kfc, const LabelChanges(name: "Fried chicken", colour: "#ff0000")),
      );
      expect(labels.selectedPks(LabelKind.tag), [kfc.pk]);
      await labels.save("t1");
      Tag saved = (await db.select(db.tags).get()).single;
      expect((saved.tagPk, saved.name, saved.colour), (kfc.pk, "Fried chicken", "#ff0000"));
    });

    test('that is removed is not created, and its word offers it again', () async {
      var (controller, labels) = open();
      type(controller, labels, "Snack #kfc ");
      Label kfc = labels.createAndSelect(LabelKind.tag, "kfc", fromNote: true);
      labels.removeLabel(LabelKind.tag, kfc.pk);
      expect(labels.selectedPks(LabelKind.tag), isEmpty);
      expect(labels.readoutOf(LabelKind.tag).createChips.single.key, "kfc");
      await labels.save("t1");
      expect(await tagNames(), isEmpty);
    });

    test('is a change to save, also when the note is as it was', () {
      var (_, labels) = open(text: "Snack #kfc");
      expect(labels.selectionChanged, isFalse);
      Label kfc = labels.createAndSelect(LabelKind.tag, "kfc", fromNote: true);
      expect(labels.selectedPks(LabelKind.tag), [kfc.pk]);
      expect(labels.selectionChanged, isTrue);
      labels.toggle(LabelKind.tag, kfc.pk);
      expect(labels.selectionChanged, isFalse);
    });

    test('gives way to a label that got its name in the meantime', () async {
      var (controller, labels) = open();
      type(controller, labels, "Snack #kfc ");
      labels.createAndSelect(LabelKind.tag, "kfc", fromNote: true);
      Label synced = await tagStore.create("KFC");
      await labels.save("t1");
      expect(await tagNames(), ["KFC"]);
      expect(await db.getTagPksOfTransaction("t1"), [synced.pk]);
    });
  });

  test('the x on a create chip dismisses the word and leaves the text', () {
    var (controller, labels) = open();
    type(controller, labels, "Snack #kfc ");
    labels.dismiss(LabelKind.tag, "kfc");
    expect(labels.readoutOf(LabelKind.tag).createChips, isEmpty);
    expect(controller.text, "Snack #kfc ");
    expect(labels.dismissedKeys(LabelKind.tag), {"kfc"});
  });

  group('closing the keyboard', () {
    test('selects the label of the word under the caret, and leaves the text and the caret', () {
      var (controller, labels) = open();
      type(controller, labels, "Lunch #road trip");
      expect(labels.selectedPks(LabelKind.tag), isEmpty);
      TextEditingValue before = controller.value;
      labels.setKeyboardShown(false);
      expect(labels.selectedPks(LabelKind.tag), ["t-road"]);
      expect(controller.value, before);
      expect(labels.caretQuery, isNull);
    });

    test('offers the create chip for an unknown name', () {
      var (controller, labels) = open();
      type(controller, labels, "Lunch @zoe");
      expect(labels.readoutOf(LabelKind.person).createChips, isEmpty);
      labels.setKeyboardShown(false);
      expect(labels.readoutOf(LabelKind.person).createChips.single.key, "zoe");
    });

    test('typing on in the same word opens it again, with and without the keyboard', () {
      for (bool shown in [true, false]) {
        var (controller, labels) = open();
        type(controller, labels, "Lunch @dan");
        labels.setKeyboardShown(false);
        expect(labels.selectedPks(LabelKind.person), ["p-dan"]);
        if (shown) {
          labels.setKeyboardShown(true);
          // The keyboard alone takes nothing back, and the bar has the word again.
          expect(labels.selectedPks(LabelKind.person), ["p-dan"]);
          expect(labels.caretQuery?.query, "dan");
        }
        type(controller, labels, "Lunch @dani");
        expect(labels.selectedPks(LabelKind.person), isEmpty);
        expect(labels.readoutOf(LabelKind.person).createChips, isEmpty);
        type(controller, labels, "Lunch @dani ");
        expect(labels.readoutOf(LabelKind.person).createChips.single.key, "dani");
      }
    });

    test('keeps the word applied while the keyboard only finishes its composing text', () {
      var (controller, labels) = open();
      labels.setNoteFocused(true);
      controller.value = const TextEditingValue(
        text: "Lunch @dan",
        selection: TextSelection.collapsed(offset: 10),
        composing: TextRange(start: 6, end: 10),
      );
      labels.setKeyboardShown(false);
      controller.value = controller.value.copyWith(composing: TextRange.empty);
      expect(labels.selectedPks(LabelKind.person), ["p-dan"]);
      expect(labels.caretQuery, isNull);
    });

    test('does nothing to a note that was not edited, or that has no focus', () {
      var (_, labels) = open(text: "Lunch #road trip");
      labels.setKeyboardShown(false);
      labels.setNoteFocused(true);
      labels.setKeyboardShown(false);
      expect(labels.selectedPks(LabelKind.tag), isEmpty);
    });
  });

  test('a tag that the words selected stays selected under a new name', () {
    var (controller, labels) = open();
    type(controller, labels, "Lunch #road trip ");
    expect(labels.selectedPks(LabelKind.tag), ["t-road"]);
    labels.setLabels(LabelKind.tag, [tag("t-road", "holiday")]);
    expect(labels.selectedPks(LabelKind.tag), ["t-road"]);
    // The words name nothing now, so an edit of them does not unselect it either.
    type(controller, labels, "Lunch ");
    expect(labels.selectedPks(LabelKind.tag), ["t-road"]);
  });

  test('a new case of the name leaves the tag to the words that selected it', () {
    var (controller, labels) = open();
    type(controller, labels, "Lunch #road trip ");
    labels.setLabels(LabelKind.tag, [tag("t-road", "Road Trip")]);
    expect(labels.selectedPks(LabelKind.tag), ["t-road"]);
    type(controller, labels, "Lunch ");
    expect(labels.selectedPks(LabelKind.tag), isEmpty);
  });

  group('deleting a label', () {
    test('takes it out of the selection and dismisses its words, and the text stays', () {
      var (controller, labels) = open();
      type(controller, labels, "Lunch #road trip with @dan ");
      expect(labels.selectedPks(LabelKind.tag), ["t-road"]);
      labels.removeLabel(LabelKind.tag, "t-road");
      expect(controller.text, "Lunch #road trip with @dan ");
      expect(labels.selectedPks(LabelKind.tag), isEmpty);
      expect(labels.selectedPks(LabelKind.person), ["p-dan"]);
      expect(labels.hasHashtagChips, isFalse);
      // An edit elsewhere in the note neither selects nor offers it.
      type(controller, labels, "Lunch #road trip with @dan today ");
      expect(labels.selectedPks(LabelKind.tag), isEmpty);
      expect(labels.hasHashtagChips, isFalse);
    });

    test('does not select a label with a shorter name instead', () {
      var (controller, labels) = open();
      labels.setLabels(LabelKind.tag, [tag("t-road", "road trip"), tag("t-short", "road")]);
      type(controller, labels, "Lunch #road trip ");
      expect(labels.selectedPks(LabelKind.tag), ["t-road"]);
      labels.removeLabel(LabelKind.tag, "t-road");
      expect(labels.selectedPks(LabelKind.tag), isEmpty);
    });

    test('takes the text that its tap wrote out of the note', () {
      var (controller, labels) = open(text: "Lunch");
      labels.toggle(LabelKind.tag, "t-road");
      expect(controller.text, "Lunch #road trip");
      labels.removeLabel(LabelKind.tag, "t-road");
      expect(controller.text, "Lunch");
      expect(labels.dismissedKeys(LabelKind.tag), isEmpty);
    });

    test('is no change of the selection to save', () {
      var (_, labels) = open(tagPks: ["t-road", "t-pebble"]);
      labels.removeLabel(LabelKind.tag, "t-road");
      expect(labels.selectedPks(LabelKind.tag), ["t-pebble"]);
      expect(labels.selectionChanged, isFalse);
      labels.toggle(LabelKind.tag, "t-pebble");
      expect(labels.selectionChanged, isTrue);
    });
  });

  test('an archived tag is offered by a chip and selected only by its tap', () {
    var (controller, labels) = open();
    type(controller, labels, "Fix #old ");
    expect(labels.selectedPks(LabelKind.tag), isEmpty);
    expect(
      labels.readoutOf(LabelKind.tag).archivedChips.map((h) => h.label!.id),
      ["t-old"],
    );
    labels.select(LabelKind.tag, "t-old");
    expect(labels.selectedPks(LabelKind.tag), ["t-old"]);
  });

  group('the suggestion bar', () {
    test('lists the tags that match the word after the sigil', () {
      var (controller, labels) = open();
      type(controller, labels, "Lunch #pe");
      CaretQuery query = labels.caretQuery!;
      expect(query.kind, LabelKind.tag);
      expect(query.query, "pe");
      expect(labels.suggestionsFor(query).map((l) => l.pk), ["t-pebble"]);
    });

    test('inserts the name with its spaces and a space, and selects the tag', () {
      var (controller, labels) = open();
      type(controller, labels, "Lunch #pe");
      String text = labels.applySuggestion(
        labels.caretQuery!,
        labels.labelOf(LabelKind.tag, "t-pebble")!,
      );
      expect(text, "Lunch #pebble burger ");
      expect(controller.text, "Lunch #pebble burger ");
      expect(controller.selection.baseOffset, text.length);
      expect(labels.selectedPks(LabelKind.tag), ["t-pebble"]);
    });

    test('a bare sigil offers labels, and people have their own bar', () {
      var (controller, labels) = open();
      type(controller, labels, "With @");
      CaretQuery query = labels.caretQuery!;
      expect(query.kind, LabelKind.person);
      expect(labels.suggestionsFor(query).map((l) => l.pk).toSet(), {
        "p-dan",
        "p-maria",
      });
    });

    test('is off away from a sigil, in a link and after a space with no match', () {
      var (controller, labels) = open();
      type(controller, labels, "Lunch with friends");
      expect(labels.caretQuery, isNull);
      type(controller, labels, "see https://example.com/page#to");
      expect(labels.caretQuery, isNull);
      type(controller, labels, "Lunch #zzz ");
      CaretQuery? query = labels.caretQuery;
      expect(query == null || labels.suggestionsFor(query).isEmpty, isTrue);
    });

    test('offers at most five', () {
      var (controller, labels) = open();
      labels.setLabels(LabelKind.tag, [
        for (int i = 0; i < 9; i++) tag("t$i", "trip $i"),
      ]);
      type(controller, labels, "#tr");
      expect(labels.suggestionsFor(labels.caretQuery!), hasLength(5));
    });
  });

  group('saving', () {
    Future<void> addTransaction(String pk) =>
        db.into(db.transactions).insert(
          TransactionsCompanion.insert(
            transactionPk: Value(pk),
            name: "Lunch",
            amount: -10,
            note: "",
            categoryFk: "food",
            walletFk: Value("card"),
            dateCreated: Value(DateTime(2026, 3, 1)),
          ),
        );

    Future<void> seed() async {
      await db
          .into(db.wallets)
          .insert(WalletsCompanion.insert(walletPk: Value("card"), name: "Card", order: 0));
      await db
          .into(db.categories)
          .insert(CategoriesCompanion.insert(categoryPk: Value("food"), name: "Food", order: 0));
      await db.into(db.tags).insert(TagsCompanion.insert(tagPk: Value("t-pebble"), name: "pebble burger", order: 0));
      await db.into(db.people).insert(PeopleCompanion.insert(personPk: Value("p-dan"), name: "dan", order: 0));
      await addTransaction("t1");
    }

    test('writes the tags, the people and the dismissals of both kinds', () async {
      await seed();
      var (controller, labels) = open();
      type(controller, labels, "Lunch #pebble burger @dan #kfc ");
      labels.dismiss(LabelKind.tag, "kfc");
      labels.toggle(LabelKind.tag, "t-pebble");
      await labels.save("t1");
      expect(await db.getTagPksOfTransaction("t1"), isEmpty);
      expect(await db.getPersonPksOfTransactions(["t1"]), {"t1": ["p-dan"]});
      expect(
        await db.getDismissedTokens("t1", HashtagKind.tag),
        {"pebble burger", "kfc"},
      );
      expect(await db.getDismissedTokens("t1", HashtagKind.person), isEmpty);
    });

    test('reopening reads the saved selection and the dismissals back', () async {
      await seed();
      await db.setTransactionTags("t1", ["t-pebble"]);
      await db.setDismissedHashtags("t1", HashtagKind.tag, ["kfc"]);
      TextEditingController controller = TextEditingController(text: "Lunch");
      NoteLabels labels = NoteLabels(
        noteController: controller,
        loaded: false,
        watchLabels: false,
      );
      addTearDown(labels.dispose);
      await loadNoteLabels(labels, "t1");
      expect(labels.loaded, isTrue);
      expect(labels.selectedPks(LabelKind.tag), ["t-pebble"]);
      expect(labels.dismissedKeys(LabelKind.tag), {"kfc"});
    });

    test('does nothing before the saved selection is read', () async {
      await seed();
      await db.setTransactionTags("t1", ["t-pebble"]);
      var (_, labels) = open(loaded: false);
      await labels.save("t1");
      expect(await db.getTagPksOfTransaction("t1"), ["t-pebble"]);
    });
  });

  group('a composite', () {
    test('the tags and people that every item shares come and go with the draft', () {
      CompositeDraft draft = CompositeDraft(walletPk: "card", date: DateTime(2026, 3, 1));
      draft.items = [
        CompositeItemDraft(amount: -3, kind: CompositeItemKind.expense, tagPks: ["a"], personPks: ["p"]),
        CompositeItemDraft(amount: -4, kind: CompositeItemKind.expense, tagPks: ["a", "b"]),
      ];
      expect(sharedTags(draft.items), ["a"]);
      expect(sharedPeople(draft.items), isEmpty);
      setSharedPeopleOf(draft, ["p", "q"]);
      expect(draft.items.map((i) => i.personPks), [
        ["p", "q"],
        ["p", "q"],
      ]);
      setSharedPeopleOf(draft, ["q"]);
      expect(draft.items.map((i) => i.personPks), [
        ["q"],
        ["q"],
      ]);
      setSharedTagsOf(draft, []);
      expect(draft.items.map((i) => i.tagPks), [<String>[], ["b"]]);
    });

    test('a tag that one item drops stays off while the note names it, and comes back when shared', () {
      CompositeDraft draft = CompositeDraft(walletPk: "card", date: DateTime(2026, 3, 1));
      draft.items = [
        CompositeItemDraft(amount: -3, kind: CompositeItemKind.expense),
        CompositeItemDraft(amount: -4, kind: CompositeItemKind.expense),
      ];
      TextEditingController controller = TextEditingController();
      late NoteLabels labels;
      labels = NoteLabels(
        noteController: controller,
        watchLabels: false,
        onSelectionChanged: () {
          setSharedTagsOf(draft, labels.selectedPks(LabelKind.tag));
          setSharedPeopleOf(draft, labels.selectedPks(LabelKind.person));
        },
      );
      labels.setLabels(LabelKind.tag, [tag("t-road", "road trip")]);
      labels.setLabels(LabelKind.person, [person("p-dan", "dan")]);
      addTearDown(labels.dispose);
      void showShared() => labels.showSelection(
            tagPks: sharedTags(draft.items),
            personPks: sharedPeople(draft.items),
          );
      type(controller, labels, "Mall #road trip with @dan ");
      expect(draft.items.map((i) => i.tagPks), [["t-road"], ["t-road"]]);

      draft.items.first.tagPks = [];
      showShared();
      type(controller, labels, "Mall #road trip with @dan today ");
      expect(draft.items.map((i) => i.tagPks), [<String>[], ["t-road"]]);
      expect(draft.items.map((i) => i.personPks), [["p-dan"], ["p-dan"]]);
      expect(labels.selectedPks(LabelKind.tag), isEmpty);
      expect(labels.dismissedKeys(LabelKind.tag), {"road trip"});

      draft.items.removeAt(0);
      showShared();
      expect(labels.selectedPks(LabelKind.tag), ["t-road"]);
      expect(labels.dismissedKeys(LabelKind.tag), isEmpty);
    });

    // A draft whose two items have no tags, with the labels of its note and of the sheet of an item.
    (CompositeDraft, NoteLabels, NoteLabels) pageAndSheet() {
      CompositeItemDraft item(String name) => CompositeItemDraft(
        name: name,
        amount: -5,
        kind: CompositeItemKind.expense,
        categoryPk: "food",
      );
      CompositeDraft draft = CompositeDraft(
        walletPk: "0",
        date: DateTime(2026),
        items: [item("Jacket"), item("Snack")],
      );
      LabelHolder items = LabelHolder(
        has: (pk) => draftHasLabel(draft, pk),
        drop: (pk) => dropDeletedLabel(draft, pk),
      );
      draft.unsavedLabels.addHolder(items);
      late NoteLabels page;
      page = NoteLabels(
        noteController: TextEditingController(),
        watchLabels: false,
        unsaved: draft.unsavedLabels,
        follower: items,
        onSelectionChanged: () =>
            setSharedTagsOf(draft, page.selectedPks(LabelKind.tag)),
      );
      NoteLabels sheet = NoteLabels(
        noteController: TextEditingController(),
        watchLabels: false,
        unsaved: draft.unsavedLabels,
      );
      for (NoteLabels labels in [page, sheet]) {
        labels.setLabels(LabelKind.tag, []);
        labels.setLabels(LabelKind.person, []);
        addTearDown(labels.dispose);
      }
      return (draft, page, sheet);
    }

    test('a new shared tag goes on every item, and off all of them again', () {
      var (draft, page, sheet) = pageAndSheet();
      Label kfc = page.createAndSelect(LabelKind.tag, "kfc");
      expect(draft.items.map((i) => i.tagPks), [[kfc.pk], [kfc.pk]]);
      // The sheet of an item can pick it too.
      expect(sheet.labelsOf(LabelKind.tag).map((l) => l.name), ["kfc"]);
      page.toggle(LabelKind.tag, kfc.pk);
      expect(draft.items.map((i) => i.tagPks), [isEmpty, isEmpty]);
      expect(sheet.labelsOf(LabelKind.tag), isEmpty);
    });

    test('a new tag that another item has stays when one item drops it', () {
      var (draft, page, sheet) = pageAndSheet();
      Label kfc = page.createAndSelect(LabelKind.tag, "kfc");
      sheet.select(LabelKind.tag, kfc.pk);
      sheet.toggle(LabelKind.tag, kfc.pk);
      expect(sheet.selectedPks(LabelKind.tag), isEmpty);
      expect(draft.items.map((i) => i.tagPks), [[kfc.pk], [kfc.pk]]);
      expect(page.selectedPks(LabelKind.tag), [kfc.pk]);
    });

    test('a new tag of a sheet that was closed without Done is dropped', () {
      var (draft, page, sheet) = pageAndSheet();
      sheet.createAndSelect(LabelKind.tag, "kfc");
      expect(page.labelsOf(LabelKind.tag), hasLength(1));
      draft.unsavedLabels.dropUnheld();
      expect(page.labelsOf(LabelKind.tag), isEmpty);
    });

    test('the words of an item note select for that item only', () {
      CompositeItemDraft first = CompositeItemDraft(amount: -3, kind: CompositeItemKind.expense);
      CompositeItemDraft second = CompositeItemDraft(amount: -4, kind: CompositeItemKind.expense);
      TextEditingController controller = TextEditingController(text: first.note);
      late NoteLabels labels;
      labels = NoteLabels(
        noteController: controller,
        tagPks: first.tagPks,
        personPks: first.personPks,
        watchLabels: false,
        onSelectionChanged: () {
          first.tagPks = labels.selectedPks(LabelKind.tag);
          first.personPks = labels.selectedPks(LabelKind.person);
        },
      );
      labels.setLabels(LabelKind.tag, [tag("t-road", "road trip")]);
      labels.setLabels(LabelKind.person, [person("p-dan", "dan")]);
      addTearDown(labels.dispose);
      type(controller, labels, "Fuel #road trip with @dan ");
      expect(first.tagPks, ["t-road"]);
      expect(first.personPks, ["p-dan"]);
      expect(second.tagPks, isEmpty);
      expect(second.personPks, isEmpty);
    });
  });
}

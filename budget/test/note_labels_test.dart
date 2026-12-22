import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/hashtags.dart';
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

  test('a word with no tag offers a create chip, and nothing is created without the tap', () async {
    var (controller, labels) = open();
    type(controller, labels, "Snack #kfc ");
    expect(
      labels.readoutOf(LabelKind.tag).createChips.map((h) => h.token.name),
      ["kfc"],
    );
    expect(await db.select(db.tags).get(), isEmpty);
    await labels.createAndSelect(LabelKind.tag, "kfc");
    List<Tag> tags = await db.select(db.tags).get();
    expect(tags.map((t) => t.name), ["kfc"]);
    expect(labels.selectedPks(LabelKind.tag), [tags.single.tagPk]);
    expect(labels.readoutOf(LabelKind.tag).createChips, isEmpty);
  });

  test('creating a person from a chip makes the person and selects them', () async {
    var (controller, labels) = open();
    type(controller, labels, "Paid back @ioana ");
    expect(
      labels.readoutOf(LabelKind.person).createChips.map((h) => h.token.name),
      ["ioana"],
    );
    await labels.createAndSelect(LabelKind.person, "ioana");
    List<Person> people = await db.select(db.people).get();
    expect(people.map((p) => p.name), ["ioana"]);
    expect(labels.selectedPks(LabelKind.person), [people.single.personPk]);
  });

  test('the x on a create chip dismisses the word and leaves the text', () {
    var (controller, labels) = open();
    type(controller, labels, "Snack #kfc ");
    labels.dismiss(LabelKind.tag, "kfc");
    expect(labels.readoutOf(LabelKind.tag).createChips, isEmpty);
    expect(controller.text, "Snack #kfc ");
    expect(labels.dismissedKeys(LabelKind.tag), {"kfc"});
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

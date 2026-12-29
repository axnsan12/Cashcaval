import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/noteLabels.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The note of a page and its tags and people (docs/features/tags-and-people.md §4.1, §4.3 and §6.3): the note decides,
// and a tap on a chip changes the note. Data is invented.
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
    Tag(tagPk: pk, name: name, dateCreated: DateTime(2026), order: 0, archived: archived),
  );
  Label person(String pk, String name) => PersonLabel(
    Person(personPk: pk, name: name, dateCreated: DateTime(2026), order: 0, archived: false),
  );
  List<Label> tags() => [
    tag("t-kfc", "kfc"),
    tag("t-trip", "road_trip"),
    tag("t-road", "road"),
    tag("t-car", "mașină"),
    tag("t-old", "old", archived: true),
  ];

  // A note box with some labels, the way a page holds them.
  (TextEditingController, NoteLabels) open({
    String text = "",
    Iterable<String> tagPks = const [],
    Iterable<String> personPks = const [],
    Set<String> offWords = const {},
    List<String> fixedTagPks = const [],
    bool loaded = true,
    VoidCallback? onFull,
    VoidCallback? onChanged,
    UnsavedLabels? unsaved,
  }) {
    TextEditingController controller = TextEditingController(text: text);
    NoteLabels labels = NoteLabels(
      noteController: controller,
      tagPks: tagPks,
      personPks: personPks,
      offWords: offWords,
      fixedTagPks: fixedTagPks,
      loaded: loaded,
      onFull: onFull,
      onChanged: onChanged,
      unsaved: unsaved,
      watchLabels: false,
    );
    labels.setLabels(LabelKind.tag, tags());
    labels.setLabels(LabelKind.person, [person("p-dan", "dan"), person("p-maria", "maria")]);
    addTearDown(labels.dispose);
    return (controller, labels);
  }

  // Types `text` at the caret, one character after the other, as a keyboard does.
  void type(TextEditingController controller, String text) {
    for (String character in text.characters) {
      int caret = controller.selection.isValid ? controller.selection.baseOffset : controller.text.length;
      controller.value = TextEditingValue(
        text: controller.text.replaceRange(caret, caret, character),
        selection: TextSelection.collapsed(offset: caret + character.length),
      );
    }
  }

  void backspace(TextEditingController controller, [int count = 1]) {
    for (int i = 0; i < count; i++) {
      int caret = controller.selection.baseOffset;
      controller.value = TextEditingValue(
        text: controller.text.replaceRange(caret - 1, caret, ""),
        selection: TextSelection.collapsed(offset: caret - 1),
      );
    }
  }

  List<String> tagNames(NoteLabels labels) => [
    for (String pk in labels.selectedPks(LabelKind.tag)) labels.labelOf(LabelKind.tag, pk)!.name,
  ];
  Label tagOf(NoteLabels labels, String name) =>
      labels.labelsOf(LabelKind.tag).firstWhere((label) => label.name == name);
  void tap(NoteLabels labels, String name) => labels.toggle(LabelKind.tag, tagOf(labels, name));

  group('typing', () {
    test('a word selects its tag once it is finished', () {
      var (controller, labels) = open();
      labels.setNoteFocused(true);
      type(controller, "Lunch #kfc");
      expect(tagNames(labels), isEmpty);
      type(controller, " with @dan.");
      expect(tagNames(labels), ["kfc"]);
      expect(labels.selectedPks(LabelKind.person), ["p-dan"]);
    });

    test('a word that names nothing makes a tag, which the start of the word does not', () {
      var (controller, labels) = open();
      labels.setNoteFocused(true);
      for (String part in ["#m", "o", "v", "i", "e", "_night"]) {
        type(controller, part);
        expect(labels.unsaved.of(LabelKind.tag), isEmpty);
      }
      type(controller, " ");
      expect(tagNames(labels), ["movie_night"]);
      expect(labels.isUnsaved(LabelKind.tag, labels.selectedPks(LabelKind.tag).single), isTrue);
    });

    test('leaving the box finishes the word', () {
      var (controller, labels) = open();
      labels.setNoteFocused(true);
      type(controller, "#ski");
      expect(tagNames(labels), isEmpty);
      labels.setNoteFocused(false);
      expect(tagNames(labels), ["ski"]);
    });

    test('closing the keyboard finishes the word, and typing on opens it again', () {
      var (controller, labels) = open();
      labels
        ..setNoteFocused(true)
        ..setKeyboardShown(true);
      type(controller, "#kf");
      labels.setKeyboardShown(false);
      expect(tagNames(labels), ["kf"]);
      expect(controller.text, "#kf");
      labels.setKeyboardShown(true);
      type(controller, "cs");
      expect(tagNames(labels), isEmpty);
      expect(labels.unsaved.of(LabelKind.tag), isEmpty, reason: "no half-typed tag stays");
      type(controller, " ");
      expect(tagNames(labels), ["kfcs"]);
      expect(labels.unsaved.of(LabelKind.tag).map((label) => label.name), ["kfcs"]);
    });

    test('numbers, links and the middle of a word make nothing', () {
      var (controller, labels) = open();
      type(controller, "Order #4821, https://shop.example/a#top a@b.com #_x ");
      expect(labels.selectedPks(LabelKind.tag), isEmpty);
      expect(labels.selectedPks(LabelKind.person), isEmpty);
    });

    test('case and accents name the same tag, and the text stays', () {
      var (controller, labels) = open();
      type(controller, "#masina #KFC ");
      expect(tagNames(labels), ["mașină", "kfc"]);
      expect(controller.text, "#masina #KFC ");
    });

    test('an archived tag is selected like any other', () {
      var (controller, labels) = open();
      type(controller, "#old ");
      expect(labels.selectedPks(LabelKind.tag), ["t-old"]);
    });

    test('deleting the word takes the tag off', () {
      var (controller, labels) = open(text: "Lunch #kfc", tagPks: ["t-kfc"]);
      controller.selection = const TextSelection.collapsed(offset: 10);
      backspace(controller);
      expect(tagNames(labels), ["kf"]);
      backspace(controller, 3);
      expect(tagNames(labels), isEmpty);
    });
  });

  group('a tap on a chip', () {
    for (var (String before, String after) in [
      ("", "#kfc"),
      ("Lunch", "Lunch #kfc"),
      ("Lunch ", "Lunch #kfc"),
      ("Lunch\n", "Lunch\n#kfc"),
    ]) {
      test('writes the word at the end of "${before.replaceAll("\n", "⏎")}", and the next tap takes it out', () {
        var (controller, labels) = open(text: before);
        tap(labels, "kfc");
        expect(controller.text, after);
        expect(tagNames(labels), ["kfc"]);
        tap(labels, "kfc");
        expect(controller.text, before);
        expect(tagNames(labels), isEmpty);
        expect(labels.offWords, isEmpty);
      });
    }

    test('counts at once, also with the caret at the end of the word, and is reported', () {
      int changes = 0;
      var (controller, labels) = open(onChanged: () => changes++);
      labels.setNoteFocused(true);
      type(controller, "Lunch");
      tap(labels, "kfc");
      expect(controller.text, "Lunch #kfc");
      expect(tagNames(labels), ["kfc"]);
      expect(changes, 1);
      // Typing on makes another word.
      type(controller, "s");
      expect(tagNames(labels), isEmpty);
      expect(changes, 2);
    });

    test('takes out every word that the user did not type', () {
      var (controller, labels) = open(text: "Lunch #kfc with @dan, #KFC again", tagPks: ["t-kfc"], personPks: ["p-dan"]);
      tap(labels, "kfc");
      expect(controller.text, "Lunch with @dan, again");
      expect(labels.offWords, isEmpty);
      expect(labels.selectedPks(LabelKind.person), ["p-dan"]);
    });

    test('leaves a typed word as text, and the next tap counts it again', () {
      var (controller, labels) = open();
      type(controller, "We are #winning today");
      String pk = labels.selectedPks(LabelKind.tag).single;
      tap(labels, "winning");
      expect(controller.text, "We are #winning today");
      expect(tagNames(labels), isEmpty);
      expect(labels.offWords, {"#winning"});
      expect(labels.offLabelsOf(LabelKind.tag).map((label) => label.name), ["winning"]);
      labels.toggle(LabelKind.tag, labels.offLabelsOf(LabelKind.tag).single);
      expect(tagNames(labels), ["winning"]);
      expect(labels.selectedPks(LabelKind.tag), [pk]);
      expect(labels.offWords, isEmpty);
      expect(controller.text, "We are #winning today");
    });

    test('takes the old word out and leaves the typed one', () {
      var (controller, labels) = open(text: "Old #kfc", tagPks: ["t-kfc"]);
      controller.selection = const TextSelection.collapsed(offset: 8);
      type(controller, " and new #kfc today");
      tap(labels, "kfc");
      expect(controller.text, "Old and new #kfc today");
      expect(labels.offWords, {"#kfc"});
    });

    test('a changed letter makes an old word a typed one', () {
      var (controller, labels) = open(text: "Lunch #kfs", tagPks: const []);
      controller.selection = const TextSelection.collapsed(offset: 10);
      backspace(controller);
      type(controller, "c today");
      expect(tagNames(labels), ["kfc"]);
      tap(labels, "kfc");
      expect(controller.text, "Lunch #kfc today");
      expect(labels.offWords, {"#kfc"});
    });

    test('says that the note is full, and changes nothing', () {
      int told = 0;
      String text = "a" * (NOTE_LIMIT - 3);
      var (controller, labels) = open(text: text, onFull: () => told++);
      tap(labels, "kfc");
      expect(told, 1);
      expect(controller.text, text);
      expect(tagNames(labels), isEmpty);
    });

    test('does not touch a tag of the whole receipt', () {
      var (controller, labels) = open(text: "Cake", fixedTagPks: ["t-trip"]);
      tap(labels, "road_trip");
      expect(controller.text, "Cake");
      expect(labels.isFixed(LabelKind.tag, "t-trip"), isTrue);
    });
  });

  group('a word that is turned off', () {
    test('stays off when the note is edited elsewhere, or in its case', () {
      var (controller, labels) = open(text: "We are #winning", offWords: {"#winning"});
      controller.selection = const TextSelection.collapsed(offset: 0);
      type(controller, "Today: ");
      expect(tagNames(labels), isEmpty);
      controller.value = const TextEditingValue(text: "Today: We are #WINNING");
      expect(tagNames(labels), isEmpty);
      expect(labels.offWords, {"#winning"});
    });

    test('counts again when it is deleted and typed again', () {
      var (controller, labels) = open(text: "#winning", offWords: {"#winning"});
      controller.value = const TextEditingValue(text: "");
      expect(labels.offWords, isEmpty);
      type(controller, "#winning ");
      expect(tagNames(labels), ["winning"]);
    });

    test('is on no list, but on the row', () {
      var (_, labels) = open(text: "#winning", offWords: {"#winning"});
      expect(labels.labelsOf(LabelKind.tag).map((label) => label.name), isNot(contains("winning")));
      expect(labels.offLabelsOf(LabelKind.tag).map((label) => label.name), ["winning"]);
    });
  });

  group('opening a saved transaction', () {
    test('makes nothing of a word that names nothing, until the note is edited', () {
      var (controller, labels) = open(text: "At #home");
      expect(tagNames(labels), isEmpty);
      expect(labels.offWordsChanged, isFalse);
      type(controller, " ");
      expect(tagNames(labels), ["home"]);
    });

    test('writes the word of a saved tag that the note lacks', () {
      var (controller, labels) = open(text: "Hotel", tagPks: ["t-trip"]);
      expect(controller.text, "Hotel #road_trip");
      expect(labels.selectedPks(LabelKind.tag), ["t-trip"]);
    });

    test('keeps the order of the note', () {
      var (_, labels) = open(text: "#road and #kfc", tagPks: ["t-kfc", "t-road"]);
      expect(labels.selectedPks(LabelKind.tag), ["t-road", "t-kfc"]);
    });
  });

  group('a label that changes while the page is open', () {
    test('its words follow a new name, which is no change of the user', () {
      var (controller, labels) = open(text: "Lunch #kfc", tagPks: ["t-kfc"]);
      labels.setLabels(LabelKind.tag, [tag("t-kfc", "chicken")]);
      expect(controller.text, "Lunch #chicken");
      expect(labels.selectedPks(LabelKind.tag), ["t-kfc"]);
      expect(labels.withOwnChanges("Lunch #kfc"), "Lunch #chicken");
    });

    test('its words stay as text when the user unlinks them', () {
      var (controller, labels) = open(text: "Lunch #kfc", tagPks: ["t-kfc"]);
      labels.turnOff(LabelKind.tag, "t-kfc");
      labels.setLabels(LabelKind.tag, [tag("t-kfc", "chicken")]);
      expect(controller.text, "Lunch #kfc");
      expect(tagNames(labels), isEmpty);
      expect(labels.offWords, {"#kfc"});
    });

    test('its words are turned off when it is deleted', () {
      var (controller, labels) = open(text: "Lunch #kfc", tagPks: ["t-kfc"]);
      labels.removeLabel(LabelKind.tag, "t-kfc");
      expect(controller.text, "Lunch #kfc");
      type(controller, " today");
      expect(tagNames(labels), isEmpty);
      expect(labels.offWords, {"#kfc"});
    });
  });

  group('a new tag', () {
    test('made by name gets its word, and goes with it', () {
      var (controller, labels) = open(text: "Lunch");
      labels.createAndSelect(LabelKind.tag, "ski");
      expect(controller.text, "Lunch #ski");
      expect(tagNames(labels), ["ski"]);
      tap(labels, "ski");
      expect(controller.text, "Lunch");
      expect(labels.unsaved.of(LabelKind.tag), isEmpty);
    });

    test('finds the tag that has the name', () {
      var (controller, labels) = open();
      labels.createAndSelect(LabelKind.tag, "KFC");
      expect(controller.text, "#kfc");
      expect(labels.selectedPks(LabelKind.tag), ["t-kfc"]);
    });

    test('that is removed takes its word along', () {
      var (controller, labels) = open(text: "Lunch");
      labels.createAndSelect(LabelKind.tag, "ski");
      labels.removeLabel(LabelKind.tag, labels.selectedPks(LabelKind.tag).single);
      expect(controller.text, "Lunch");
      expect(labels.unsaved.of(LabelKind.tag), isEmpty);
    });

    test('is made in one note of the page while the others lack its word', () {
      UnsavedLabels unsaved = UnsavedLabels();
      var (_, pageLabels) = open(unsaved: unsaved);
      var (item, itemLabels) = open(unsaved: unsaved);
      type(item, "#ski ");
      expect(tagNames(itemLabels), ["ski"]);
      expect(tagNames(pageLabels), isEmpty);
      expect(unsaved.of(LabelKind.tag), hasLength(1));
    });

    test('stays while another note of the page has its word', () {
      UnsavedLabels unsaved = UnsavedLabels();
      var (page, pageLabels) = open(unsaved: unsaved);
      type(page, "#ski ");
      var (item, itemLabels) = open(unsaved: unsaved);
      type(item, "#ski ");
      expect(itemLabels.selectedPks(LabelKind.tag), pageLabels.selectedPks(LabelKind.tag));
      item.value = TextEditingValue.empty;
      expect(unsaved.of(LabelKind.tag).map((label) => label.name), ["ski"]);
      page.value = TextEditingValue.empty;
      expect(unsaved.of(LabelKind.tag), isEmpty);
    });
  });

  group('the suggestion bar', () {
    List<String>? offered(NoteLabels labels) {
      CaretQuery? query = labels.caretQuery;
      return query == null ? null : [for (Label label in labels.suggestionsFor(query)) label.name];
    }

    test('lists the tags that match the word under the caret', () {
      var (controller, labels) = open();
      labels.setNoteFocused(true);
      type(controller, "Lunch #ro");
      expect(offered(labels), ["road_trip", "road"]);
      type(controller, "x");
      expect(offered(labels), isEmpty);
      type(controller, " ");
      expect(offered(labels), isNull);
    });

    test('puts the name and a space in the place of the word', () {
      var (controller, labels) = open();
      labels.setNoteFocused(true);
      type(controller, "Lunch #ro");
      labels.applySuggestion(labels.caretQuery!, tagOf(labels, "road_trip"));
      expect(controller.text, "Lunch #road_trip ");
      expect(tagNames(labels), ["road_trip"]);
    });
  });

  test('a note box takes no more than the limit, and a longer note can only get shorter', () {
    TextEditingValue at(String text, [int? caret]) =>
        TextEditingValue(text: text, selection: TextSelection.collapsed(offset: caret ?? text.length));
    const NoteLimitFormatter formatter = NoteLimitFormatter();
    String full = "a" * NOTE_LIMIT;
    expect(formatter.formatEditUpdate(at("ab"), at("abc")).text, "abc");
    expect(formatter.formatEditUpdate(at(full), at("${full}b")).text, full);
    String nearly = "a" * (NOTE_LIMIT - 2);
    expect(formatter.formatEditUpdate(at(nearly), at("${nearly}bcde")).text, "${nearly}bc");
    String long = "a" * (NOTE_LIMIT + 50);
    expect(formatter.formatEditUpdate(at(long), at("${long}b")).text, long);
    expect(formatter.formatEditUpdate(at(long), at(long.substring(1))).text.length, NOTE_LIMIT + 49);
  });

  group('saving', () {
    Future<void> addTransaction(String pk, String note) => db.into(db.transactions).insert(
      TransactionsCompanion.insert(
        transactionPk: Value(pk),
        name: "Lunch",
        amount: -10,
        note: note,
        categoryFk: "food",
      ),
    );

    test('writes the links and the words that are off, and creates only what is on', () async {
      await insertLabel(db, LabelKind.tag, tagStore.draft("kfc", pk: "t-kfc"));
      var (controller, labels) = open();
      type(controller, "#kfc #ski #winning @dan ");
      tap(labels, "winning");
      await insertLabel(db, LabelKind.person, personStore.draft("dan", pk: "p-dan"));
      await addTransaction("t1", controller.text);
      await labels.save("t1");
      expect((await tagStore.getAll()).map((label) => label.name), unorderedEquals(["kfc", "ski"]));
      EntryNotes saved = (await loadEntryNotes(db, transactionPks: ["t1"])).single;
      LabelNames names = await LabelNames.load(db);
      expect(saved.rows.single.links, names.linksOf(saved.rows.single.note, saved.rows.single.off));
      expect(saved.rows.single.links, hasLength(3));
      expect(saved.rows.single.off, {"#winning"});
    });

    test('finishes the word under the caret', () async {
      var (controller, labels) = open();
      labels.setNoteFocused(true);
      type(controller, "Off to #ski");
      await addTransaction("t1", controller.text);
      await labels.save("t1");
      expect((await tagStore.getAll()).map((label) => label.name), ["ski"]);
    });

    test('links the tag that got the name in the meantime', () async {
      var (controller, labels) = open();
      type(controller, "#ski ");
      await insertLabel(db, LabelKind.tag, tagStore.draft("Ski", pk: "other"));
      await addTransaction("t1", controller.text);
      await labels.save("t1");
      expect(await db.getTagPksOfTransaction("t1"), ["other"]);
    });

    // A save waits for a merge that runs, and the page doesn't know yet what the merge did to its tags.
    test('follows what a sync did to its tags in the meantime', () async {
      for (Label label in [tag("t-kfc", "kfc"), tag("t-road", "road"), tag("t-car", "mașină")]) {
        await insertLabel(db, LabelKind.tag, label);
      }
      var (controller, labels) = open();
      type(controller, "#kfc on the #road by #mașină ");
      await db.customStatement("UPDATE tags SET tag_pk = 'other' WHERE tag_pk = 't-kfc'");
      await db.customStatement("UPDATE tags SET name = 'street' WHERE tag_pk = 't-road'");
      await db.customStatement("DELETE FROM tags WHERE tag_pk = 't-car'");
      await addTransaction("t1", controller.text);
      await labels.save("t1");
      RowNote saved = (await loadEntryNotes(db, transactionPks: ["t1"])).single.rows.single;
      expect(saved.note.trim(), "#kfc on the #street by #mașină");
      expect(saved.links, {"#other", "#t-road"});
      expect(saved.off, {"#masina"});
      expect(await tagStore.getAll(), hasLength(2));
    });

    test('does nothing before the saved selection is read', () async {
      await addTransaction("t1", "#kfc");
      await db.setTransactionTags("t1", ["t-kfc"]);
      var (_, labels) = open(text: "#kfc", loaded: false);
      await labels.save("t1");
      expect(await db.getTagPksOfTransaction("t1"), ["t-kfc"]);
    });
  });

  test('the draft of a receipt keeps the tags of its note apart from those of an item', () async {
    CompositeItemDraft cake = CompositeItemDraft(
      amount: -5,
      kind: CompositeItemKind.expense,
      note: "#cake",
      tagPks: ["cake"],
    );
    CompositeDraft draft = CompositeDraft(
      walletPk: "0",
      date: DateTime(2026),
      tagPks: ["trip"],
      items: [cake],
    );
    expect(itemsHaveLabel(draft, "cake"), isTrue);
    expect(itemsHaveLabel(draft, "trip"), isFalse);
    Label tag(String pk, String name) => tagStore.draft(name, pk: pk);
    replaceLabel(draft, tag("trip", "trip"), null);
    expect(draft.tagPks, isEmpty);
    expect(cake.tagPks, ["cake"]);
    // Another name stands in the note of the item too.
    replaceLabel(draft, tag("cake", "cake"), tag("cake", "pie"));
    expect([cake.note, cake.tagPks], ["#pie", ["cake"]]);
    // The word of a deleted tag stays, and makes no tag anymore.
    replaceLabel(draft, tag("cake", "pie"), null);
    expect([cake.note, cake.tagPks, cake.offWords], ["#pie", <String>[], {"#pie"}]);
  });
}

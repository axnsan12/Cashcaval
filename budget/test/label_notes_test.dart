import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/activityPage.dart';
import 'package:budget/struct/compositePayments.dart';
import 'package:budget/struct/compositeSelection.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/labels.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/note_state.dart';
import 'helpers/widget_harness.dart';

// Changes to saved notes and names (docs/features/tags-and-people.md §4.5, §4.9, §4.10 and §5.3): after each of them, a
// transaction has the tags that its notes name. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await loadTestSettings();
  });

  late FinanceDatabase db;
  setUp(() async {
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    await db.into(db.wallets).insert(
        WalletsCompanion.insert(walletPk: const Value("card"), name: "Card", order: 0, currency: const Value("eur")));
    await db.into(db.categories).insert(
        CategoriesCompanion.insert(categoryPk: const Value("food"), name: "Food", order: 0));
  });
  tearDown(() => db.close());

  Future<void> transaction(String pk, String note) async {
    await db.into(db.transactions).insert(TransactionsCompanion.insert(
      transactionPk: Value(pk),
      name: pk,
      amount: -10,
      note: note,
      categoryFk: "food",
      walletFk: const Value("card"),
      dateTimeModified: Value(DateTime(2026)),
    ));
    await linkNotes(db, [pk]);
  }

  // The note of the receipt, or of the transaction, with its tags and people and the words that are off.
  Future<NoteState> noteOf(String pk) async {
    LabelNames names = await LabelNames.load(db);
    for (EntryNotes entry in await loadEntryNotes(db, transactionPks: [pk])) {
      for (RowNote row in entry.rows) {
        if (row.transactionPk != pk) continue;
        return NoteState(row.note, {for (String link in row.links) link[0] + names.linked(link)!.name}, row.off);
      }
    }
    throw "No $pk";
  }

  Future<NoteState> receiptNote(String pk) async {
    EntryNotes entry = (await loadEntryNotes(db, compositePks: [pk])).single;
    return NoteState(entry.sharedNote, {}, entry.sharedOff);
  }

  Future<Label> label(String word) async => (await LabelNames.load(db)).named(word)!;

  // Two items, "a" and "b", of one receipt.
  Future<String> receipt(String note, {String a = "", String b = ""}) async {
    String? pk = await saveComposite(db, CompositeDraft(
      name: "Shop",
      note: note,
      walletPk: "card",
      date: DateTime(2026, 5),
      items: [
        CompositeItemDraft(name: "A", amount: -1, kind: CompositeItemKind.expense, categoryPk: "food", note: a),
        CompositeItemDraft(name: "B", amount: -2, kind: CompositeItemKind.expense, categoryPk: "food", note: b),
      ],
    ));
    return pk!;
  }

  Future<List<String>> itemsOfReceipt(String pk) async =>
      [for (Transaction item in await itemsOf(db, pk)) item.transactionPk];

  group('linkNotes', () {
    test('makes the tags that a saved note names, and finds the ones there are', () async {
      await transaction("t1", "Lunch #kfc with @dan");
      await transaction("t2", "#KFC #4821");
      expect((await noteOf("t2")).labels, {"#kfc"});
      expect((await tagStore.getAll()).map((l) => l.name), ["kfc"]);
      expect((await personStore.getAll()).map((l) => l.name), ["dan"]);
    });

    test('follows a note that lost its words', () async {
      await transaction("t1", "Lunch #kfc");
      await db.changeTransactionsNote([await db.getTransactionFromPk("t1")], "Lunch");
      await linkNotes(db, ["t1"]);
      expect((await noteOf("t1")).labels, isEmpty);
    });
  });

  test('turnOffNotes leaves the text of a machine without tags, for good', () async {
    await transaction("t1", "");
    await db.changeTransactionsNote([await db.getTransactionFromPk("t1")], "REF #A1B2 @shop");
    await turnOffNotes(db, ["t1"]);
    await linkNotes(db, ["t1"]);
    expect(await noteOf("t1"), NoteState("REF #A1B2 @shop", <String>{}, {"#a1b2", "@shop"}));
    expect(await tagStore.getAll(), isEmpty);
  });

  group('renaming', () {
    test('changes the notes that have the word', () async {
      await transaction("t1", "Trip (#lisbon), #Lisbon again");
      await transaction("t2", "#lisbon_2025 @lisbon");
      await updateLabel(db, LabelKind.tag, await label("#lisbon"), const LabelChanges(name: "portugal"));
      expect(await noteOf("t1"), NoteState("Trip (#portugal), #portugal again", {"#portugal"}, <String>{}));
      expect(await noteOf("t2"), NoteState("#lisbon_2025 @lisbon", {"#lisbon_2025", "@lisbon"}, <String>{}));
      expect((await db.getTransactionFromPk("t1")).dateTimeModified!.isAfter(DateTime(2026)), isTrue);
      expect((await db.getTransactionFromPk("t2")).dateTimeModified, DateTime(2026));
    });

    test('with Unlink leaves the notes alone and takes the tag off', () async {
      await transaction("t1", "Trip #lisbon");
      await updateLabel(db, LabelKind.tag, await label("#lisbon"), const LabelChanges(name: "portugal"),
          choice: NotesChoice.unlink);
      expect(await noteOf("t1"), NoteState("Trip #lisbon", <String>{}, {"#lisbon"}));
      expect((await tagStore.getAll()).map((l) => l.name), ["portugal"]);
      await transaction("t2", "#lisbon");
      expect((await noteOf("t2")).labels, {"#lisbon"});
    });

    test('of the case or the accents only leaves the notes alone', () async {
      await transaction("t1", "#masina");
      await updateLabel(db, LabelKind.tag, await label("#masina"), const LabelChanges(name: "Mașină"));
      expect(await noteOf("t1"), NoteState("#masina", {"#Mașină"}, <String>{}));
      expect((await db.getTransactionFromPk("t1")).dateTimeModified, DateTime(2026));
    });

    test('unlinks a note without room for the new word', () async {
      String full = "#ab ${"x" * (NOTE_LIMIT - 4)}";
      await transaction("t1", full);
      await transaction("t2", "#ab");
      Label tag = await label("#ab");
      LabelUse use = await useOfLabel(db, LabelKind.tag, tag);
      expect((use.count, use.fullFor("abc"), use.fullFor("a")), (2, 1, 0));
      await updateLabel(db, LabelKind.tag, tag, const LabelChanges(name: "abc"));
      expect(await noteOf("t1"), NoteState(full, {}, {"#ab"}));
      expect(await noteOf("t2"), NoteState("#abc", {"#abc"}, <String>{}));
    });

    test('changes the note of a receipt once, for all of its items', () async {
      String pk = await receipt("Dinner #lisbon", b: "Cake #lisbon");
      LabelUse use = await useOfLabel(db, LabelKind.tag, await label("#lisbon"));
      // The one of the receipt and the one of the item.
      expect(use.count, 2);
      await updateLabel(db, LabelKind.tag, await label("#lisbon"), const LabelChanges(name: "portugal"));
      expect(await receiptNote(pk), NoteState("Dinner #portugal", <String>{}));
      List<String> items = await itemsOfReceipt(pk);
      expect((await noteOf(items[0])).labels, {"#portugal"});
      expect(await noteOf(items[1]), NoteState("Cake #portugal", {"#portugal"}, <String>{}));
    });
  });

  group('deleting', () {
    test('takes the word out of the notes', () async {
      await transaction("t1", "Lunch #kfc with @dan");
      await deleteLabel(db, LabelKind.tag, await label("#kfc"));
      expect(await noteOf("t1"), NoteState("Lunch with @dan", {"@dan"}, <String>{}));
      expect(await tagStore.getAll(), isEmpty);
    });

    test('works for a word that begins a link', () async {
      await transaction("t1", "#www.shop.example,#deals");
      await deleteLabel(db, LabelKind.tag, await label("#www"));
      expect(await noteOf("t1"), NoteState("www.shop.example,#deals", {}));
      expect(await tagStore.getAll(), isEmpty);
    });

    test('with Unlink keeps the text, which makes no tag again', () async {
      String pk = await receipt("Dinner #kfc", a: "#kfc too");
      await deleteLabel(db, LabelKind.tag, await label("#kfc"), choice: NotesChoice.unlink);
      expect(await receiptNote(pk), NoteState("Dinner #kfc", {}, {"#kfc"}));
      List<String> items = await itemsOfReceipt(pk);
      await linkNotes(db, items);
      expect(await noteOf(items[0]), NoteState("#kfc too", <String>{}, {"#kfc"}));
      expect(await tagStore.getAll(), isEmpty);
    });
  });

  group('several transactions', () {
    test('get a tag, lose another, and a turned-off word counts again', () async {
      await transaction("t1", "Lunch #kfc");
      await transaction("t2", "#work");
      await transaction("t3", "Off #work");
      await turnOffNotes(db, ["t3"]);
      LabelsChange change = await changeLabelsOf(db, ["t1", "t2", "t3"],
          add: [(LabelKind.tag, await label("#work"))], remove: [(LabelKind.tag, await label("#kfc"))]);
      expect((change.changed, change.full), (2, 0));
      expect(await noteOf("t1"), NoteState("Lunch #work", {"#work"}, <String>{}));
      expect(await noteOf("t2"), NoteState("#work", {"#work"}, <String>{}));
      expect(await noteOf("t3"), NoteState("Off #work", {"#work"}, <String>{}));
    });

    test('stay as they are when their note is full', () async {
      await transaction("t1", "x" * NOTE_LIMIT);
      await transaction("t2", "#work");
      LabelsChange change =
          await changeLabelsOf(db, ["t1", "t2"], add: [(LabelKind.tag, await label("#work"))]);
      expect((change.changed, change.full), (0, 1));
      expect((await noteOf("t1")).labels, isEmpty);
    });

    test('a receipt gets the tag of all its items in its own note, and one item in that of the item', () async {
      await transaction("t1", "#work #home");
      String pk = await receipt("Dinner");
      List<String> items = await itemsOfReceipt(pk);
      await changeLabelsOf(db, items, add: [(LabelKind.tag, await label("#work"))]);
      await changeLabelsOf(db, [items[1]], add: [(LabelKind.tag, await label("#home"))]);
      expect(await receiptNote(pk), NoteState("Dinner #work", <String>{}));
      expect(await noteOf(items[0]), NoteState("", {"#work"}, <String>{}));
      expect(await noteOf(items[1]), NoteState("#home", {"#work", "#home"}, <String>{}));
      await changeLabelsOf(db, [items[0]], remove: [(LabelKind.tag, await label("#work"))]);
      expect(await receiptNote(pk), NoteState("Dinner", <String>{}));
      expect((await noteOf(items[1])).labels, {"#home"});
    });
  });

  group('receipts', () {
    test('a saved receipt names its tags in its own note and those of its items', () async {
      String pk = await receipt("Dinner #lisbon", b: "Cake for @ana");
      CompositeDraft draft = (await loadCompositeDraft(db, pk))!;
      expect(draft.tagPks, [(await label("#lisbon")).pk]);
      expect(draft.items[0].tagPks, isEmpty);
      expect(draft.items[1].personPks, [(await label("@ana")).pk]);
      await saveComposite(db, draft);
      List<String> items = await itemsOfReceipt(pk);
      expect((await noteOf(items[1])).labels, {"#lisbon", "@ana"});
    });

    test('a tag that a caller gives without its word gets it', () async {
      await transaction("t1", "#kfc #work");
      String? pk = await saveComposite(db, CompositeDraft(
        name: "Shop",
        walletPk: "card",
        date: DateTime(2026, 5),
        tagPks: [(await label("#kfc")).pk],
        items: [
          CompositeItemDraft(
              name: "A", amount: -1, kind: CompositeItemKind.expense, categoryPk: "food", tagPks: [(await label("#work")).pk]),
          CompositeItemDraft(name: "B", amount: -2, kind: CompositeItemKind.expense, categoryPk: "food"),
        ],
      ));
      expect(await receiptNote(pk!), NoteState("#kfc", <String>{}));
      List<String> items = await itemsOfReceipt(pk);
      expect(await noteOf(items[0]), NoteState("#work", {"#kfc", "#work"}, <String>{}));
    });

    test('words that are off stay off when the receipt is merged into one payment', () async {
      String pk = await receipt("Dinner #lisbon #winning", b: "Cake #cake");
      CompositeDraft draft = (await loadCompositeDraft(db, pk))!..offWords = {"#winning"};
      draft.tagPks = [(await label("#lisbon")).pk];
      await saveComposite(db, draft);
      String? merged = await mergeComposite(db, pk, "food");
      expect(await noteOf(merged!), NoteState("Dinner #lisbon #winning #cake", {"#lisbon", "#cake"}, {"#winning"}));
    });

    test('payments that are combined keep their tags on their items', () async {
      await transaction("t1", "#kfc");
      await transaction("t2", "Fee #off");
      await turnOffNotes(db, ["t2"]);
      CashcavalEntryRef ref = await combineIntoComposite(db, ["t1", "t2"]);
      expect((await receiptNote(ref.compositePk!)).note, "");
      expect(await noteOf("t1"), NoteState("#kfc", {"#kfc"}, <String>{}));
      expect(await noteOf("t2"), NoteState("Fee #off", <String>{}, {"#off"}));
    });
  });

  group('a copy of a receipt keeps its words that are off', () {
    Future<CompositeDraft> withOffWords({CompositeSchedule schedule = const CompositeSchedule()}) async {
      String pk = await receipt("We are #winning at #lisbon", a: "Soup @here", b: "#cake");
      CompositeDraft draft = (await loadCompositeDraft(db, pk))!;
      draft
        ..offWords = {"#winning"}
        ..schedule = schedule;
      draft.items[0].offWords = {"@here"};
      await saveComposite(db, draft);
      // Saving the receipt for the first time made them.
      for (String word in ["#winning", "@here"]) {
        await deleteLabel(db, kindOfSigil(word[0]), await label(word), choice: NotesChoice.unlink);
      }
      return (await loadCompositeDraft(db, pk))!;
    }

    Future<void> expectSame(String pk) async {
      expect(await receiptNote(pk), NoteState("We are #winning at #lisbon", {}, {"#winning"}));
      List<String> items = await itemsOfReceipt(pk);
      expect(await noteOf(items[0]), NoteState("Soup @here", {"#lisbon"}, {"@here"}));
      expect(await noteOf(items[1]), NoteState("#cake", {"#lisbon", "#cake"}));
      expect((await tagStore.getAll()).map((l) => l.name), unorderedEquals(["lisbon", "cake"]));
      expect(await personStore.getAll(), isEmpty);
    }

    test('a duplicate', () async {
      CompositeDraft draft = await withOffWords();
      await expectSame((await duplicateWholeComposite(db, draft.compositePk!))!);
      await expectSame(draft.compositePk!);
    });

    test('the next one of a repeating receipt', () async {
      CompositeDraft draft = await withOffWords(
        schedule: const CompositeSchedule(
          type: TransactionSpecialType.repetitive,
          reoccurrence: BudgetReoccurence.monthly,
          periodLength: 1,
        ),
      );
      CompositeDraft next =
          await nextComposite(draft, (_) async => null, account: await db.getWalletInstanceOrNull("card"));
      await expectSame((await saveComposite(db, next))!);
    });
  });

  // A page can hold a tag that a merge replaces with another one of the same name, while its change waits.
  test('a change of a tag that a sync merged into another one goes to that one', () async {
    await transaction("t1", "Lunch #kfc");
    Label old = await label("#kfc");
    await db.customStatement("UPDATE tags SET tag_pk = 'other'");
    await db.customStatement("UPDATE transaction_to_tag_links SET tag_pk = 'other'");
    await updateLabel(db, LabelKind.tag, old, const LabelChanges(colour: "0xff0000ff"));
    expect([for (Label tag in await tagStore.getAll()) (tag.pk, tag.colour)], [("other", "0xff0000ff")]);
    await deleteLabel(db, LabelKind.tag, old);
    expect(await tagStore.getAll(), isEmpty);
    expect(await noteOf("t1"), NoteState("Lunch", {}));
  });

  test('a deleted transaction comes back with its words that are off', () async {
    await transaction("t1", "#work");
    for (String pk in ["t2", "t3"]) {
      await transaction(pk, "Lunch #work and #kfc");
      await setOffWords(db, pk, {"#work"});
      await linkNotes(db, [pk]);
    }
    await db.deleteTransaction("t2");
    await db.deleteTransactions(["t3"]);
    // As after a new start of the app.
    await saveRecentlyDeletedTransactions();
    deletedOffWords = {};
    await loadRecentlyDeletedTransactions();
    for (String pk in ["t2", "t3"]) {
      await restoreDeletedTransaction(db, getTransactionFromRecentlyDeleted(pk)!);
      expect(await noteOf(pk), NoteState("Lunch #work and #kfc", {"#kfc"}, {"#work"}));
    }
  });

  test('the items of a deleted receipt come back with the tags of its note', () async {
    String pk = await receipt("Dinner #lisbon", a: "Soup #work");
    var [String soup, String bread] = await itemsOfReceipt(pk);
    await deleteComposite(db, pk);
    // As after a new start of the app.
    await saveRecentlyDeletedTransactions();
    deletedLinks = {};
    await loadRecentlyDeletedTransactions();
    for (String item in [soup, bread]) {
      await restoreDeletedTransaction(db, getTransactionFromRecentlyDeleted(item)!);
    }
    expect(await noteOf(soup), NoteState("Soup #work #lisbon", {"#work", "#lisbon"}));
    expect(await noteOf(bread), NoteState("#lisbon", {"#lisbon"}));
  });

  test('a copy of an item gets the words of the tags that it had from the receipt', () async {
    String pk = await receipt("Dinner #lisbon", a: "Soup #work");
    List<String> items = await itemsOfReceipt(pk);
    await transaction("copy", "");
    await db.changeTransactionsNote([await db.getTransactionFromPk("copy")], "Soup #work");
    await db.copyTransactionLabels({items[0]: "copy"});
    expect((await noteOf("copy")).labels, {"#lisbon", "#work"});
    expect((await noteOf("copy")).note, "Soup #work #lisbon");
  });

  // A tag on a transaction whose note doesn't have its word breaks the rule that the note decides. The files below keep
  // the two together, and nothing else writes the links or the words that are off.
  test('only the code that also reads the note writes the tags and people of a transaction', () {
    const Set<String> writers = {
      "lib/database/tables.dart",
      "lib/struct/labelNotes.dart",
      // Puts an entry back as it was, with its note.
      "lib/struct/external/decisions.dart",
    };
    RegExp write = RegExp(
      r"\b(setTransactionTags|setTransactionPeople|setDismissedHashtags)\(|"
      r"\b(into|insert\w*)\(\s*(\w+\.)?(transactionToTagLinks|transactionToPersonLinks|transactionDismissedHashtags)\b|"
      r"(INTO|UPDATE|IGNORE|REPLACE) transaction_(to_tag_links|to_person_links|dismissed_hashtags)",
    );
    Set<String> found = {
      for (File file in Directory("lib").listSync(recursive: true).whereType<File>())
        if (file.path.endsWith(".dart") && !file.path.endsWith(".g.dart") && write.hasMatch(file.readAsStringSync()))
          file.path.replaceAll("\\", "/"),
    };
    expect(found, writers);
  });
}

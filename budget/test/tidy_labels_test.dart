import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/sharedSync.dart' show mergeSharedDatabase;
import 'package:budget/struct/tidyLabels.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/note_state.dart';
import 'helpers/widget_harness.dart';

// Reading old notes and merging tags with the same name (docs/features/tags-and-people.md §6.2 and §6.4). Data is
// invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await loadTestSettings();
  });

  late FinanceDatabase db;
  FinanceDatabase newDatabase() => FinanceDatabase(NativeDatabase.memory());
  setUp(() {
    db = newDatabase();
    global.database = db;
  });
  tearDown(() => db.close());

  Future<void> transaction(
    String pk,
    String note, {
    List<String> tags = const [],
    List<String> people = const [],
    List<String> offTags = const [],
    String? receipt,
    FinanceDatabase? into,
  }) async {
    FinanceDatabase to = into ?? db;
    await to.into(to.transactions).insert(TransactionsCompanion.insert(
      transactionPk: Value(pk),
      name: pk,
      amount: -1,
      note: note,
      categoryFk: "c",
      compositeFk: Value(receipt),
      dateTimeModified: Value(DateTime(2026, 5)),
    ));
    await to.setTransactionTags(pk, tags);
    await to.setTransactionPeople(pk, people);
    await to.setDismissedHashtags(pk, HashtagKind.tag, offTags);
  }

  Future<void> tag(
    String pk,
    String name, {
    DateTime? modified,
    String? colour,
    String? emoji,
    bool archived = false,
    int order = 0,
    FinanceDatabase? into,
  }) async {
    FinanceDatabase to = into ?? db;
    await to.into(to.tags).insert(TagsCompanion.insert(
      tagPk: Value(pk),
      name: name,
      order: order,
      colour: Value(colour),
      emojiIconName: Value(emoji),
      archived: Value(archived),
      dateTimeModified: Value(modified ?? DateTime(2026)),
    ));
  }

  Future<void> person(String pk, String name) => db.into(db.people).insert(
    PeopleCompanion.insert(personPk: Value(pk), name: name, order: 0, dateTimeModified: Value(DateTime(2026))),
  );

  Future<void> receipt(String pk, String note, {String? off}) =>
      db.into(db.compositeTransactions).insert(CompositeTransactionsCompanion.insert(
        compositePk: Value(pk),
        name: pk,
        note: Value(note),
        dismissedHashtags: Value(off),
      ));

  // Each note with the names of its tags and people, and the words that are off.
  Future<Map<String, NoteState>> notes([FinanceDatabase? of]) async {
    FinanceDatabase from = of ?? db;
    LabelNames names = await LabelNames.load(from);
    Map<String, NoteState> found = {};
    for (EntryNotes entry in await loadEntryNotes(from, transactionPks: [
      for (Transaction t in await from.select(from.transactions).get()) t.transactionPk,
    ])) {
      if (entry.isReceipt) found[entry.compositePk!] = NoteState(entry.sharedNote, {}, entry.sharedOff);
      for (RowNote row in entry.rows) {
        found[row.transactionPk] = NoteState(
          row.note,
          {for (String link in row.links) link[0] + (names.linked(link)?.name ?? "gone")},
          row.off,
        );
      }
    }
    return found;
  }

  Future<List<String>> tagNames([FinanceDatabase? of]) async =>
      [for (Tag tag in await (of ?? db).select((of ?? db).tags).get()) tag.name]..sort();

  test('every word makes a tag or a person, also one that is used once', () async {
    await transaction("t1", "Lunch #kfc with @dan");
    await transaction("t2", "#KFC, #kfc and #oneday");
    await transaction("t3", "Order #4821, https://a.example/#top");
    TidyResult result = await tidyLabels(db);
    expect(await notes(), {
      "t1": NoteState("Lunch #kfc with @dan", {"#kfc", "@dan"}, <String>{}),
      "t2": NoteState("#KFC, #kfc and #oneday", {"#kfc", "#oneday"}, <String>{}),
      "t3": NoteState("Order #4821, https://a.example/#top", <String>{}, <String>{}),
    });
    expect((result.tagsCreated, result.peopleCreated, result.transactionsTagged), (2, 1, 2));
    expect((result.notesCompleted, result.merged, result.full), (0, 0, 0));
  });

  test('a tag without its word gets it, and the modification time stays', () async {
    await tag("b", "work");
    await tag("a", "gifts");
    await person("p", "ana");
    await transaction("t1", "Hotel", tags: ["b", "a"], people: ["p"]);
    await transaction("t2", "", tags: ["b"]);
    TidyResult result = await tidyLabels(db);
    expect((await notes())["t1"]!.note, "Hotel #gifts #work @ana");
    expect((await notes())["t2"]!.note, "#work");
    expect((result.notesCompleted, result.transactionsTagged), (2, 0));
    expect((await db.getTransactionFromPk("t1")).dateTimeModified, DateTime(2026, 5));
  });

  test('a name with a space gets a _, in the notes too', () async {
    await tag("trip", "road trip");
    await tag("mom", "Mom & Dad");
    await transaction("t1", "To Rome #road trip", tags: ["trip"]);
    await transaction("t2", "#road_trip fuel", tags: ["trip"]);
    await transaction("t3", "Hotel", tags: ["trip"]);
    await transaction("t4", "For #mom & dad, thanks", tags: ["mom"]);
    await transaction("t5", "#road trips and #road  trip");
    TidyResult result = await tidyLabels(db);
    expect(await notes(), {
      "t1": NoteState("To Rome #road_trip", {"#road_trip"}, <String>{}),
      "t2": NoteState("#road_trip fuel", {"#road_trip"}, <String>{}),
      "t3": NoteState("Hotel #road_trip", {"#road_trip"}, <String>{}),
      "t4": NoteState("For #Mom_Dad, thanks", {"#Mom_Dad"}, <String>{}),
      "t5": NoteState("#road trips and #road_trip", {"#road", "#road_trip"}, <String>{}),
    });
    expect(result.notesCompleted, 1);
  });

  test('a name of which nothing can be typed gets one from its key', () async {
    await tag("ab-12-cd", "🍕");
    await transaction("t1", "Dinner", tags: ["ab-12-cd"]);
    await tidyLabels(db);
    expect((await notes())["t1"]!.note, "Dinner #tag_ab12");
  });

  test('the names that change are counted, without the ones that go into another tag', () async {
    await tag("a", "Beach 🏖");
    await tag("b", "road trip");
    await tag("c", "kfc");
    await tag("d", "ski");
    await tag("e", "Ski!");
    await person("p", "Ana Maria");
    TidyResult result = await tidyLabels(db);
    expect(await tagNames(), ["Beach", "kfc", "road_trip", "ski"]);
    expect((result.renamed, result.merged), (3, 1));
    expect(TidyResult.tryParse(jsonEncode(result.toJson()))!.renamed, 3);
    TidyResult again = await tidyLabels(db);
    expect(again.isEmpty, isTrue);
  });

  test('two such names stay two tags when their keys begin alike', () async {
    await tag("ab12-cdef-1", "🍕");
    await tag("ab12-cd99-2", "🍔");
    await transaction("t1", "Dinner", tags: ["ab12-cdef-1"]);
    await transaction("t2", "Lunch", tags: ["ab12-cd99-2"]);
    TidyResult result = await tidyLabels(db);
    expect((await notes())["t1"]!.note, "Dinner #tag_ab12cdef");
    expect((await notes())["t2"]!.note, "Lunch #tag_ab12cd99");
    expect(result.merged, 0);
  });

  test('a name that ends in a possessive once its other characters are gone keeps its transactions', () async {
    await tag("m", "McDonald's 🍔");
    await tag("x", "McDonald");
    await transaction("t1", "Lunch", tags: ["m"]);
    await tidyLabels(db);
    expect((await notes())["t1"], NoteState("Lunch #McDonalds", {"#McDonalds"}, <String>{}));
  });

  test('a new tag never takes the key of one that was renamed', () async {
    await tag(labelPkOfWord(LabelKind.tag, "lisbon"), "portugal", colour: "0xff0000ff");
    await transaction("t1", "Tram #lisbon");
    await tidyLabels(db, scope: TidyScope(transactionPks: {"t1"}), oldData: false);
    expect((await notes())["t1"]!.labels, {"#lisbon"});
    expect({for (Tag tag in await db.select(db.tags).get()) tag.name: tag.colour},
        {"portugal": "0xff0000ff", "lisbon": null});
  });

  test('a word that was declined stays off, under its new key', () async {
    await tag("trip", "road trip");
    await transaction("t1", "#road trip, #oneday and #kfc", offTags: ["road trip", "oneday"]);
    await tidyLabels(db);
    expect((await notes())["t1"], NoteState("#road_trip, #oneday and #kfc", {"#kfc"}, {"#road_trip", "#oneday"}));
    expect(await tagNames(), ["kfc", "road_trip"]);
  });

  test('a word of a linked bank row makes nothing, unless the transaction has the tag', () async {
    await tag("ref", "ref");
    for (String pk in ["t1", "t2"]) {
      await transaction(pk, "Card #ref #A1B2 #mine", tags: pk == "t2" ? ["ref"] : []);
      await db.into(db.externalTransactions).insert(ExternalTransactionsCompanion.insert(
        externalTransactionPk: "x-$pk",
        externalAccountFk: "a",
        status: ExternalRowStatus.booked,
        eventDate: DateTime(2026),
        sourceKinds: 1,
        primaryRowFk: "row-$pk",
        dateCreated: DateTime(2026),
        note: const Value("Card #ref #A1B2"),
      ));
      await db.into(db.externalMatchDecisions).insert(ExternalMatchDecisionsCompanion.insert(
        externalTransactionFk: "x-$pk",
        externalAccountFk: "a",
        kind: ExternalDecisionKind.confirmed,
        entryRef: Value(CashcavalEntryRef(transactionPk: pk)),
      ));
    }
    await tidyLabels(db);
    expect((await notes())["t1"]!.labels, {"#mine"});
    expect((await notes())["t1"]!.off, {"#ref", "#a1b2"});
    expect((await notes())["t2"]!.labels, {"#ref", "#mine"});
  });

  group('tags with the same name', () {
    test('become one, with the newest colour, icon and spelling', () async {
      await tag("b", "KFC", modified: DateTime(2026, 3), emoji: "🍗", order: 4);
      await tag("a", "kfc", modified: DateTime(2026, 2), colour: "0xff0000ff", order: 7);
      await tag("c", "kfc", modified: DateTime(2026), colour: "0xffff0000", emoji: "🍟", order: 5);
      await transaction("t1", "#kfc", tags: ["a"]);
      await transaction("t2", "#kfc", tags: ["b", "c"]);
      await transaction("t3", "Late", tags: ["c"]);
      TidyResult result = await tidyLabels(db);
      Tag kept = await db.select(db.tags).getSingle();
      expect((kept.tagPk, kept.name, kept.colour, kept.emojiIconName, kept.order),
          ("a", "KFC", "0xff0000ff", "🍗", 4));
      expect(kept.dateTimeModified, DateTime(2026, 3));
      expect(await notes(), {
        "t1": NoteState("#kfc", {"#KFC"}, <String>{}),
        "t2": NoteState("#kfc", {"#KFC"}, <String>{}),
        "t3": NoteState("Late #KFC", {"#KFC"}, <String>{}),
      });
      expect(result.merged, 2);
      expect({for (DeleteLog log in await db.select(db.deleteLogs).get()) (log.type, log.entryPk)},
          {(DeleteLogType.Tag, "b"), (DeleteLogType.Tag, "c")});
    });

    test('are the ones that differ in case, accents or in what can not be typed', () async {
      await tag("a", "café");
      await tag("b", "Cafe");
      await tag("c", "road trip");
      await tag("d", "road_trip");
      await tag("e", "roadtrip");
      await tidyLabels(db);
      expect((await tagNames()).map((name) => name.toLowerCase()), hasLength(3));
    });

    test('stay archived only when all of them are', () async {
      await tag("a", "old", archived: true);
      await tag("b", "old", archived: true);
      await tag("c", "used", archived: true);
      await tag("d", "used");
      await tidyLabels(db);
      expect({for (Tag tag in await db.select(db.tags).get()) tag.tagPk: tag.archived}, {"a": true, "c": false});
    });

    test('come to the same row in any order', () async {
      List<(String, DateTime, String?)> all = [
        ("b", DateTime(2026, 3), null),
        ("a", DateTime(2026, 2), "0xff0000ff"),
        ("c", DateTime(2026, 2), "0xffff0000"),
      ];
      Set<String> results = {};
      for (List<int> order in [[0, 1, 2], [2, 1, 0], [1, 0, 2]]) {
        FinanceDatabase other = newDatabase();
        for (int i in order) {
          await tag(all[i].$1, "kfc", modified: all[i].$2, colour: all[i].$3, into: other);
        }
        await tidyLabels(other);
        results.add((await other.select(other.tags).getSingle()).copyWith(dateCreated: DateTime(2026)).toString());
        await other.close();
      }
      expect(results, hasLength(1));
    });

    test('are followed by the stored filters', () async {
      await tag("a", "kfc");
      await tag("b", "kfc");
      appStateSettings["calendarPageSetFiltersString"] = "tagPks:-:b:-:tagPks:-:gone:-:walletPks:-:w:-:";
      await tidyLabels(db);
      expect(appStateSettings["calendarPageSetFiltersString"], contains("tagPks:-:a:-:"));
      await dropGoneFromStoredFilters(db);
      expect(appStateSettings["calendarPageSetFiltersString"], "tagPks:-:a:-:walletPks:-:w:-:");
      appStateSettings["calendarPageSetFiltersString"] = null;
    });
  });

  group('a receipt', () {
    test('gives the words of its note to every item, and an item keeps its own', () async {
      await receipt("r", "Dinner #lisbon");
      await transaction("i1", "", receipt: "r");
      await transaction("i2", "Cake for @ana", receipt: "r");
      TidyResult result = await tidyLabels(db);
      expect((await notes())["i1"]!.labels, {"#lisbon"});
      expect((await notes())["i2"]!.labels, {"#lisbon", "@ana"});
      expect(result.transactionsTagged, 1);
    });

    test('gets the word of a tag that all items have, and an item that of its own', () async {
      await tag("trip", "lisbon");
      await tag("cake", "cake");
      await receipt("r", "Dinner");
      await transaction("i1", "", receipt: "r", tags: ["trip"]);
      await transaction("i2", "", receipt: "r", tags: ["trip", "cake"]);
      TidyResult result = await tidyLabels(db);
      expect((await notes())["r"]!.note, "Dinner #lisbon");
      expect((await notes())["i1"], NoteState("", {"#lisbon"}, <String>{}));
      expect((await notes())["i2"], NoteState("#cake", {"#lisbon", "#cake"}, <String>{}));
      expect(result.notesCompleted, 1);
    });

    test('leaves a tag off the item that the user took it off', () async {
      await tag("trip", "lisbon");
      await receipt("r", "Dinner #lisbon");
      await transaction("i1", "", receipt: "r", tags: ["trip"]);
      await transaction("i2", "Taxi", receipt: "r");
      await tidyLabels(db);
      Map<String, NoteState> found = await notes();
      expect(found["r"], NoteState("Dinner #lisbon", <String>{}, {"#lisbon"}));
      expect(found["i1"], NoteState("#lisbon", {"#lisbon"}, <String>{}));
      expect(found["i2"], NoteState("Taxi", <String>{}, <String>{}));
    });

    test('keeps a word off that was declined before the transaction was split into items', () async {
      await tag("trip", "road trip");
      await receipt("r", "We are #winning on a #road trip");
      await transaction("i1", "", receipt: "r", offTags: ["winning", "road trip"]);
      await transaction("i2", "Tea", receipt: "r");
      await tidyLabels(db);
      expect((await notes())["r"], NoteState("We are #winning on a #road_trip", {}, {"#winning", "#road_trip"}));
      expect((await notes())["i1"]!.labels, isEmpty);
      expect(await tagNames(), ["road_trip"]);
    });

    test('keeps a word that an item has declined for itself', () async {
      await receipt("r", "Dinner #lisbon");
      await transaction("i1", "Cake #lisbon", receipt: "r", offTags: ["lisbon"]);
      await transaction("i2", "", receipt: "r");
      await tidyLabels(db);
      expect((await notes())["r"], NoteState("Dinner #lisbon", <String>{}, <String>{}));
      expect((await notes())["i1"], NoteState("Cake #lisbon", {"#lisbon"}, {"#lisbon"}));
    });
  });

  test('what a user changes while the pass runs stays', () async {
    await tag("a", "trip");
    await tag("b", "Trip", colour: "0xffff0000");
    for (int i = 0; i < 600; i++) {
      await transaction("t${i.toString().padLeft(4, "0")}", "Taxi", tags: ["b"]);
    }
    int pages = 0;
    await tidyLabels(
      db,
      scope: TidyScope(transactionPks: {for (Transaction t in await db.select(db.transactions).get()) t.transactionPk}),
      onPage: (_) async {
        if (++pages != 2) return;
        await db.customStatement("UPDATE transactions SET note = 'My own words #trip' WHERE transaction_pk = 't0599'");
        await db.customStatement("UPDATE tags SET colour = '0xff0000ff' WHERE tag_pk = 'b'");
      },
    );
    expect((await notes())["t0599"], NoteState("My own words #trip", {"#trip"}, <String>{}));
    expect((await notes())["t0598"]!.note, "Taxi #trip");
    expect((await db.select(db.tags).getSingle()).colour, "0xff0000ff");
  });

  test('an app that ends between the last step and the end of the pass leaves the notes alone', () async {
    await tag("mom", "Mom & Dad");
    await transaction("t1", "Lunch", tags: ["mom"]);
    await transaction("t2", "#mom dad");
    await markLabelsFromNotesPending();
    await tidyLabels(db, onNotesDone: () => global.sharedPreferences.setBool(labelsFromNotesWrittenKey, true));
    Map<String, NoteState> before = await notes();
    expect(before["t2"], NoteState("#mom dad", {"#mom"}, <String>{}));
    expect(labelsFromNotesPending, isTrue);
    await tidyLabelsIfPending(db);
    expect(labelsFromNotesPending, isFalse);
    expect(await notes(), before);
  });

  test('a full note loses the tag that has no room', () async {
    await tag("work", "work");
    await transaction("t1", "a" * (NOTE_LIMIT - 2), tags: ["work"]);
    await transaction("t2", "a" * (NOTE_LIMIT + 100), tags: ["work"]);
    TidyResult result = await tidyLabels(db);
    expect((await notes())["t1"]!.labels, isEmpty);
    expect((await notes())["t2"]!.note.length, NOTE_LIMIT + 100);
    expect(result.full, 2);
  });

  test('a person that an earlier version made keeps the name that the user gave them', () async {
    await person(labelPkOfWord(LabelKind.person, "dan"), "Daniel");
    await transaction("t1", "With @dan", people: [labelPkOfWord(LabelKind.person, "dan")]);
    await transaction("t2", "@dan too");
    await tidyLabels(db);
    expect(await notes(), {
      "t1": NoteState("With @Daniel", {"@Daniel"}, <String>{}),
      "t2": NoteState("@Daniel too", {"@Daniel"}, <String>{}),
    });
  });

  test('a person that the user deleted is not made again', () async {
    await db.into(db.deleteLogs).insert(DeleteLogsCompanion.insert(
      entryPk: labelPkOfWord(LabelKind.person, "home"),
      type: DeleteLogType.Person,
      dateTimeModified: Value(DateTime(2026)),
    ));
    await transaction("t1", "At @home with @dan");
    await tidyLabels(db);
    expect((await notes())["t1"], NoteState("At @home with @dan", {"@dan"}, {"@home"}));
  });

  Future<void> oldData(FinanceDatabase into) async {
    await tag("trip", "road trip", into: into);
    await tag("k2", "kfc", colour: "0xff0000ff", into: into);
    await tag("k1", "KFC", into: into);
    for (int i = 0; i < 1300; i++) {
      await transaction("t${i.toString().padLeft(4, "0")}", switch (i % 5) {
        0 => "Lunch #kfc",
        1 => "#road trip",
        2 => "Plain",
        3 => "@dan and #new$i",
        _ => "",
      }, tags: switch (i % 5) { 0 => ["k2"], 1 => ["trip"], 4 => ["k1"], _ => [] }, into: into);
    }
  }

  Future<String> contentOf(FinanceDatabase of) async => [
    for (String sql in [
      "SELECT tag_pk, name, colour, archived FROM tags ORDER BY 1",
      "SELECT person_pk, name FROM people ORDER BY 1",
      "SELECT transaction_pk, note FROM transactions ORDER BY 1",
      "SELECT * FROM transaction_to_tag_links ORDER BY 1, 2",
      "SELECT * FROM transaction_to_person_links ORDER BY 1, 2",
    ])
      for (QueryRow row in await of.customSelect(sql).get()) row.data.toString(),
  ].join("\n");

  test('two devices with the same data come to the same result', () async {
    FinanceDatabase other = newDatabase();
    await oldData(db);
    await oldData(other);
    await tidyLabels(db);
    await tidyLabels(other);
    expect(await contentOf(other), await contentOf(db));
    await other.close();
  });

  test('a pass that is cut off after any page goes on at the next start, and a second one changes nothing', () async {
    await oldData(db);
    await tidyLabels(db);
    String whole = await contentOf(db);
    TidyResult again = await tidyLabels(db);
    expect(again.isEmpty, isTrue);
    expect(await contentOf(db), whole);

    for (int stopAt = 1; stopAt <= 4; stopAt++) {
      FinanceDatabase other = newDatabase();
      await oldData(other);
      int pages = 0;
      TidyResult? left;
      await expectLater(
        tidyLabels(other, onPage: (result) async {
          left = TidyResult.tryParse(jsonEncode(result.toJson()));
          if (++pages == stopAt) throw const _Stopped();
        }),
        throwsA(isA<_Stopped>()),
      );
      TidyResult result = await tidyLabels(other, before: left);
      expect(await contentOf(other), whole, reason: "stopped after page $stopAt");
      expect((result.tagsCreated, result.peopleCreated, result.merged), (260, 1, 1));
      await other.close();
    }
  });

  test('the pass reports how far it is, up to the end', () async {
    for (int i = 0; i < 1100; i++) {
      await transaction("t${i.toString().padLeft(4, "0")}", "#kfc");
    }
    List<double> progress = [];
    await tidyLabels(db, onProgress: progress.add);
    expect(progress, hasLength(6), reason: "three pages, read and then written");
    expect(progress, [...progress]..sort());
    expect((progress.first, progress.last), (1 / 4, 1.0));

    progress.clear();
    await tidyLabels(db, onProgress: progress.add);
    expect(progress, hasLength(3), reason: "the notes have no new name, so one reading is enough");
    expect(progress.last, 1.0);
  });

  test('a merge reads only the notes that can have a tag or a person', () async {
    _NoteReads reads = _NoteReads();
    FinanceDatabase here = global.database = FinanceDatabase(NativeDatabase.memory().interceptWith(reads));
    for (int i = 0; i < 1200; i++) {
      await transaction("t$i", i == 7 ? "Lunch #kfc" : "Lunch $i");
    }
    await tag("k", "kfc");
    await tag("s", "ski");
    await receipt("plain", "");
    await transaction("p1", "Bread", receipt: "plain");
    await receipt("tagged", "Market");
    await transaction("g1", "Cheese", receipt: "tagged");
    await transaction("g2", "Skis #ski", receipt: "tagged");
    await tidyLabels(db);
    await mergeSharedDatabase(here, db, remoteVersion: labelNotesSchemaVersion);
    expect(reads.transactions, {"t7"});
    expect(reads.receipts, {"tagged"});
    expect(await notes(here), await notes());
    await here.close();
  });

  test('the pass runs once after an upgrade, and keeps its counts for the card', () async {
    await transaction("t1", "#kfc");
    await tidyLabelsIfPending(db);
    expect(await tagNames(), isEmpty);
    await markLabelsFromNotesPending();
    await tidyLabelsIfPending(db);
    expect(labelsFromNotesPending, isFalse);
    expect(labelsFromNotesResult!.tagsCreated, 1);
    await markLabelsFromNotesPending();
    expect(labelsFromNotesResult, isNull, reason: "the counts of the pass before are no part of the next one");
    await tidyLabelsIfPending(db);
    expect(labelsFromNotesResult, isNull, reason: "nothing happened");
  });
}

class _Stopped implements Exception {
  const _Stopped();
}

// The keys of the transactions and receipts whose notes the tidying reads.
class _NoteReads extends QueryInterceptor {
  final Set<Object?> transactions = {};
  final Set<Object?> receipts = {};

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) {
    if (statement.contains("composite_fk AS receipt")) {
      (statement.contains("WHERE composite_fk") ? receipts : transactions).addAll(args);
    }
    return executor.runSelect(statement, args);
  }
}

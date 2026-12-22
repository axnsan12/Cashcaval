import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/hashtags.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/tagsFromNotes.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/old_database.dart';

// Reading the notes that exist: the offer of tags and the pass that adds people (TP-27 … TP-30, TP-39).
// Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  final DateTime old = DateTime(2025, 1, 1, 9);
  late FinanceDatabase db;

  Future<FinanceDatabase> openDb() async {
    FinanceDatabase database = FinanceDatabase(NativeDatabase.memory());
    await database.into(database.wallets).insert(
          WalletsCompanion.insert(walletPk: const Value("card"), name: "Card", order: 0),
        );
    await database.into(database.categories).insert(
          CategoriesCompanion.insert(categoryPk: const Value("food"), name: "Food", order: 0),
        );
    return database;
  }

  setUp(() async {
    db = await openDb();
    global.database = db;
  });
  tearDown(() => db.close());

  Future<void> add(FinanceDatabase target, String pk, String note, {String name = "Row"}) =>
      target.into(target.transactions).insert(
            TransactionsCompanion.insert(
              transactionPk: Value(pk),
              name: name,
              amount: -10,
              note: note,
              categoryFk: "food",
              walletFk: const Value("card"),
              dateCreated: Value(DateTime(2026, 3, 1)),
              dateTimeModified: Value(old),
            ),
          );

  Future<void> addTag(String pk, String name) => db.into(db.tags).insert(
        TagsCompanion.insert(tagPk: Value(pk), name: name, order: 0),
      );

  Future<DateTime?> modifiedOf(String pk, [FinanceDatabase? target]) async {
    FinanceDatabase d = target ?? db;
    return (await (d.select(d.transactions)..where((t) => t.transactionPk.equals(pk))).getSingle())
        .dateTimeModified;
  }

  group('the scan of tags', () {
    Future<void> seed() async {
      await addTag("coffee", "coffee");
      await add(db, "t1", "Lunch #coffee #kfc");
      await add(db, "t2", "Snack #KFC");
      await add(db, "t3", "Fix #oneday");
      await add(db, "t4", "Order #4821");
      await add(db, "t5", "see https://example.com/page#top");
      await add(db, "t6", "Dinner with @dan");
      await add(db, "t7", "again #coffee");
      await add(db, "t8", "plain");
      await add(db, "t9", "linked #coffee");
      await db.setTransactionTags("t9", ["coffee"]);
    }

    test('links existing tags, offers names used twice, and leaves the rest out', () async {
      await seed();
      NoteScan scan = await scanNotes(db, LabelKind.tag);
      expect(scan.transactionCount, 9);
      expect(scan.rowsWithSigil, 6);
      expect(scan.existing.map((g) => g.name), ["coffee"]);
      expect(scan.existing.single.hits.map((h) => h.transactionPk), ["t1", "t7"]);
      expect(scan.existingTransactionCount, 2);
      expect(scan.offered.map((g) => g.key), ["kfc"]);
      expect(scan.offered.single.hits.map((h) => h.transactionPk), ["t1", "t2"]);
      expect(scan.leftOut.map((g) => g.key), ["oneday"]);
      expect(scan.ignored, 1);
      expect(scan.leftOutCount, 2);
    });

    test('a new name takes the spelling used most often, ties by code point', () async {
      await add(db, "a", "#Kfc here");
      await add(db, "b", "#Kfc there");
      await add(db, "c", "#kfc");
      await add(db, "d", "#KFC");
      NoteScan scan = await scanNotes(db, LabelKind.tag);
      expect(scan.offered.single.name, "Kfc");
      await db.delete(db.transactions).go();
      await add(db, "a", "#kfc");
      await add(db, "b", "#KFC");
      scan = await scanNotes(db, LabelKind.tag);
      expect(scan.offered.single.name, "KFC");
    });

    test('a dismissed word and an archived tag are skipped, and a # word never matches a person', () async {
      await db.into(db.tags).insert(
            TagsCompanion.insert(tagPk: const Value("old"), name: "old", order: 1, archived: const Value(true)),
          );
      await db.into(db.people).insert(PeopleCompanion.insert(personPk: const Value("dan"), name: "dan", order: 0));
      await add(db, "a", "#old and #dan #dan");
      await add(db, "b", "#kfc");
      await add(db, "c", "#kfc");
      await db.setDismissedHashtags("c", HashtagKind.tag, ["kfc"]);
      NoteScan scan = await scanNotes(db, LabelKind.tag);
      expect(scan.existing, isEmpty);
      expect(scan.offered, isEmpty);
      expect(scan.leftOut.map((g) => g.key).toSet(), {"dan", "kfc"});
    });

    test('reads 3,000 notes in pages and counts them all', () async {
      await db.batch((batch) {
        for (int i = 0; i < 3000; i++) {
          batch.insert(
            db.transactions,
            TransactionsCompanion.insert(
              transactionPk: Value("row-${i.toString().padLeft(4, '0')}"),
              name: "Row",
              amount: -1,
              note: i % 10 == 0 ? "trip #road $i" : "note $i",
              categoryFk: "food",
              walletFk: const Value("card"),
            ),
          );
        }
      });
      NoteScan scan = await scanNotes(db, LabelKind.tag);
      expect(scan.transactionCount, 3000);
      expect(scan.rowsWithSigil, 300);
      expect(scan.offered.single.key, "road");
      expect(scan.offered.single.hits, hasLength(300));
    });
  });

  group('applying a tag run', () {
    Future<void> seed() async {
      await addTag("coffee", "coffee");
      await add(db, "t1", "Lunch #coffee #kfc");
      await add(db, "t2", "Snack #kfc");
      await add(db, "t3", "Fix #oneday");
      await add(db, "t4", "untouched");
    }

    test('creates the ticked tags, writes the links and bumps only those transactions', () async {
      await seed();
      NoteScan scan = await scanNotes(db, LabelKind.tag);
      ScanRun run = await applyTagScan(db, scan, ScanSelection.all(scan));
      expect(run.links, hasLength(3));
      expect(run.created.values, ["kfc"]);
      List<Tag> tags = await db.select(db.tags).get();
      String kfc = tags.firstWhere((t) => t.name == "kfc").tagPk;
      expect(await db.getTagPksOfTransaction("t1"), unorderedEquals(["coffee", kfc]));
      expect(await db.getTagPksOfTransaction("t2"), [kfc]);
      expect(await db.getTagPksOfTransaction("t3"), isEmpty);
      expect((await modifiedOf("t1"))!.isAfter(old), isTrue);
      expect((await modifiedOf("t2"))!.isAfter(old), isTrue);
      expect(await modifiedOf("t3"), old);
      expect(await modifiedOf("t4"), old);
      expect((await db.select(db.transactions).get()).map((t) => t.note), contains("Lunch #coffee #kfc"));
    });

    test('an unticked name and an unticked transaction are left alone', () async {
      await seed();
      NoteScan scan = await scanNotes(db, LabelKind.tag);
      ScanSelection selection = ScanSelection(
        createKeys: {},
        skippedPairs: {ScanSelection.pairOf("coffee", "t1")},
      );
      ScanRun run = await applyTagScan(db, scan, selection);
      expect(run.links, isEmpty);
      expect(await db.select(db.tags).get(), hasLength(1));
      expect(await modifiedOf("t1"), old);
    });

    test('Cancel keeps the chunks that were finished', () async {
      await addTag("coffee", "coffee");
      for (int i = 0; i < 6; i++) {
        await add(db, "r$i", "#coffee");
      }
      NoteScan scan = await scanNotes(db, LabelKind.tag);
      int chunks = 0;
      ScanRun run = await applyTagScan(
        db,
        scan,
        ScanSelection.all(scan),
        chunkSize: 2,
        isCancelled: () => chunks >= 2,
        onProgress: (done, total, links) => chunks++,
      );
      expect(run.links, hasLength(4));
      expect((await db.select(db.transactionToTagLinks).get()), hasLength(4));
    });

    test('Undo removes the links and the created tags', () async {
      await seed();
      NoteScan scan = await scanNotes(db, LabelKind.tag);
      ScanRun run = await applyTagScan(db, scan, ScanSelection.all(scan));
      await undoScanRun(db, run);
      expect(await db.select(db.transactionToTagLinks).get(), isEmpty);
      expect((await db.select(db.tags).get()).map((t) => t.name), ["coffee"]);
    });

    test('Undo keeps a created tag that was renamed or used since, and only unlinks it', () async {
      await seed();
      NoteScan scan = await scanNotes(db, LabelKind.tag);
      ScanRun run = await applyTagScan(db, scan, ScanSelection.all(scan));
      String kfc = run.created.keys.single;
      await add(db, "later", "other");
      await db.setTransactionTags("later", [kfc]);
      await undoScanRun(db, run);
      expect((await db.select(db.tags).get()).map((t) => t.tagPk), contains(kfc));
      expect(await db.getTagPksOfTransaction("t2"), isEmpty);
      expect(await db.getTagPksOfTransaction("later"), [kfc]);
    });
  });

  group('the people pass', () {
    test('creates every name once, links its transactions and skips words that are not names', () async {
      await add(db, "a", "Dinner with @dan and @ana_maria");
      await add(db, "b", "paid @Dan back");
      await add(db, "c", "meet at @5pm");
      await add(db, "d", "#dan is a tag, not a person");
      await add(db, "e", "mail a@b.com");
      int created = await runPeopleFromNotes(db);
      expect(created, 2);
      List<Person> people = await db.select(db.people).get();
      // The two spellings tie, and the lower code point order picks "Dan".
      expect(people.map((p) => p.name).toSet(), {"Dan", "ana maria"});
      String dan = people.firstWhere((p) => p.name == "Dan").personPk;
      Map<String, List<String>> links = await db.getPersonPksOfTransactions(["a", "b", "c", "d", "e"]);
      expect(links["a"], hasLength(2));
      expect(links["b"], [dan]);
      expect(links.containsKey("c"), isFalse);
      expect(links.containsKey("d"), isFalse);
      expect(await db.select(db.tags).get(), isEmpty);
    });

    test('the most used spelling names the person', () async {
      await add(db, "a", "@Dan");
      await add(db, "b", "@Dan");
      await add(db, "c", "@dan");
      await runPeopleFromNotes(db);
      expect((await db.select(db.people).get()).single.name, "Dan");
    });

    test('leaves the modification date of the transactions alone', () async {
      await add(db, "a", "@dan");
      await runPeopleFromNotes(db);
      expect(await modifiedOf("a"), old);
    });

    test('is safe to run twice and adds only what is missing', () async {
      await add(db, "a", "@dan");
      expect(await runPeopleFromNotes(db), 1);
      expect(await runPeopleFromNotes(db), 0);
      await add(db, "b", "@dan @maria");
      expect(await runPeopleFromNotes(db), 1);
      expect(await db.select(db.people).get(), hasLength(2));
      expect(await db.select(db.transactionToPersonLinks).get(), hasLength(3));
    });

    test('a later run follows a rename and leaves out deleted and archived people', () async {
      await add(db, "a", "@dan @maria @ion");
      await runPeopleFromNotes(db);
      Map<String, Label> byName = {for (Label p in await personStore.getAll()) p.name: p};
      await personStore.update(byName["dan"]!, const LabelChanges(name: "Daniel"));
      await personStore.update(byName["ion"]!, const LabelChanges(name: "Ionel", archived: true));
      await personStore.delete(byName["maria"]!.pk);
      await add(db, "b", "@dan @maria @ion");
      expect(await runPeopleFromNotes(db), 0);
      expect((await personStore.getAll()).map((p) => p.name).toSet(), {"Daniel", "Ionel"});
      expect(await db.getPersonPksOfTransaction("b"), [byName["dan"]!.pk]);
    });

    test('two databases with the same notes make the same people keys', () async {
      FinanceDatabase other = await openDb();
      addTearDown(other.close);
      await add(db, "a", "@dan @ana_maria");
      await add(other, "a", "@dan @ana_maria");
      await runPeopleFromNotes(db);
      global.database = other;
      await runPeopleFromNotes(other);
      global.database = db;
      Set<String> keys(List<Person> p) => p.map((x) => x.personPk).toSet();
      expect(keys(await db.select(db.people).get()), keys(await other.select(other.people).get()));
    });

    test('shows nothing for a database with no @', () async {
      await add(db, "a", "plain note #tag");
      expect(await runPeopleFromNotes(db), 0);
      expect(await db.select(db.people).get(), isEmpty);
    });

    test('runs only when the upgrade set the flag, and clears it after the pass', () async {
      await add(db, "a", "@dan");
      await global.sharedPreferences.setBool(peopleFromNotesPendingKey, false);
      await runPeopleFromNotesIfPending(db);
      expect(await db.select(db.people).get(), isEmpty);
      await markNotesReadPending();
      expect(peopleFromNotesPending, isTrue);
      expect(tagsFromNotesOfferPending, isTrue);
      await runPeopleFromNotesIfPending(db);
      expect(await db.select(db.people).get(), hasLength(1));
      expect(peopleFromNotesPending, isFalse);
      expect(peopleAddedFromNotes, 1);
      expect(tagsFromNotesOfferPending, isTrue);
    });

    test('the upgrade of the app database asks for the pass, and that of a downloaded one does not', () async {
      Directory folder = Directory.systemTemp.createTempSync('cashcaval-notes-flags');
      addTearDown(() => folder.deleteSync(recursive: true));
      const MethodChannel paths = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(paths, (call) async => folder.path);
      for (String key in [peopleFromNotesPendingKey, tagsFromNotesOfferPendingKey]) {
        await global.sharedPreferences.setBool(key, false);
      }
      for ((String, bool) file in [("syncdb", false), ("db", true)]) {
        await databaseBeforePeople('${folder.path}/${file.$1}.sqlite', []);
        FinanceDatabase opened = await constructDb(file.$1);
        expect(await opened.select(opened.people).get(), isEmpty);
        expect(peopleFromNotesPending, file.$2, reason: file.$1);
        expect(tagsFromNotesOfferPending, file.$2, reason: file.$1);
        await opened.close();
      }
    });
  });
}

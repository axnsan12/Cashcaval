import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show mergeComposite;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/hashtags.dart';
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/sync/sharedDatabaseFolder.dart' show sharedDatabaseName;
import 'package:budget/struct/tidyLabels.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'generated_migrations/schema.dart';
import 'helpers/old_database.dart';
import 'helpers/sync_harness.dart';
import 'helpers/note_state.dart';
import 'helpers/passing_time.dart';
import 'helpers/widget_harness.dart';

// Tags, people and the words of the notes across devices, reinstallations and versions
// (docs/features/tags-and-people.md §7). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;
  late DateTime now;
  late FakeRemote remote;
  late List<Device> devices;
  DateTime clock() => now;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await loadTestSettings();
  });

  setUp(() {
    folder = Directory.systemTemp.createTempSync('cashcaval-people-sync');
    now = DateTime(2026, 12, 14, 10);
    remote = FakeRemote(clock);
    devices = [];
  });
  tearDown(() async {
    for (Device device in devices) {
      await device.db.close();
    }
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      print("Could not remove ${folder.path}: $e");
    }
  });

  DateTime at(int minute) => DateTime(2026, 1, 1, 9, minute);

  Device open(String name) {
    Device device = Device(name, folder, time: clock);
    devices.add(device);
    return device;
  }

  // Saves a transaction as the app does, with the tags and people that its note names.
  Future<void> write(Device device, String pk, String note, DateTime modified) async {
    global.database = device.db;
    await device.db.transaction(() async {
      await device.addTransaction(pk, modified, note: note);
      await linkNotes(device.db, [pk]);
    });
  }

  // Writes a receipt with the items `items`, by their key and note, as the app does.
  Future<void> writeReceipt(Device device, String note, Map<String, String> items, DateTime modified) async {
    FinanceDatabase db = global.database = device.db;
    await db.transaction(() async {
      await db.into(db.compositeTransactions).insert(CompositeTransactionsCompanion.insert(
        compositePk: const Value("r"),
        name: "Shop",
        note: Value(note),
        dismissedHashtags: const Value("[]"),
        dateTimeModified: Value(modified),
      ));
      for (MapEntry<String, String> item in items.entries) {
        await device.addTransaction(item.key, modified, note: item.value);
        await db.customStatement(
            "UPDATE transactions SET composite_fk = 'r', category_fk = 'food' WHERE transaction_pk = ?", [item.key]);
      }
      await linkNotes(db, items.keys);
    });
  }

  // Attaches a file to the receipt, which changes nothing but its header.
  Future<void> attachFile(Device device) => device.db.customStatement(
    "UPDATE composite_transactions SET note = note || ' https://files.example/a.pdf', date_time_modified = ?",
    [now.millisecondsSinceEpoch ~/ 1000],
  );

  Future<NoteState> receiptNote(Device device) async {
    CompositeTransaction header = await device.db.select(device.db.compositeTransactions).getSingle();
    return NoteState(header.note, {}, decodeOffWords(header.dismissedHashtags));
  }

  Future<Label> label(Device device, String word) async => (await LabelNames.load(device.db)).named(word)!;

  // The note of each transaction with its tags and people, and the words that are off.
  Future<Map<String, NoteState>> notes(Device device) async {
    LabelNames names = await LabelNames.load(device.db);
    return {
      for (EntryNotes entry in await loadEntryNotes(device.db,
          transactionPks: (await device.transactionNames()).keys))
        for (RowNote row in entry.rows)
          row.transactionPk: NoteState(
            row.note,
            {for (String link in row.links) link[0] + (names.linked(link)?.name ?? "gone")},
            row.off,
          ),
    };
  }

  Future<List<String>> labelNames(Device device) async => [
    for (Tag tag in await device.db.select(device.db.tags).get()) "#${tag.name}",
    for (Person person in await device.db.select(device.db.people).get()) "@${person.name}",
  ]..sort();

  // Syncs until every device has what the others wrote, and checks that nothing changes after that.
  Future<void> settle() async {
    for (int round = 0; round < 3; round++) {
      for (Device device in devices) {
        now = now.add(const Duration(minutes: 1));
        await device.sync(remote, clock: clock);
      }
    }
    Map<String, String> content = await devices.first.content();
    for (Device device in devices) {
      expect(await device.content(), content, reason: device.name);
      expect(await notes(device), await notes(devices.first), reason: device.name);
      now = now.add(const Duration(minutes: 1));
      expect((await device.sync(remote, clock: clock)).uploaded, isFalse, reason: "${device.name} has nothing to send");
    }
    global.database = devices.first.db;
  }

  group('reinstalling the app and importing the same old backup', () {
    List<OldTransaction> rows = [
      ("t1", "Lunch", "#kfc with @dan", at(1)),
      ("t2", "Dinner", "#kfc", at(2)),
      ("t3", "Bus", "#trip @dan", at(3)),
      ("t4", "Tea", "#once", at(4)),
    ];
    Map<String, NoteState> expected = {
      "t1": NoteState("#kfc with @dan", {"#kfc", "@dan"}, {}),
      "t2": NoteState("#kfc", {"#kfc"}, {}),
      "t3": NoteState("#trip @dan", {"#trip", "@dan"}, {}),
      "t4": NoteState("#once", {"#once"}, {}),
    };

    Future<Device> install(String name) async {
      await databaseBeforePeople('${folder.path}/$name.sqlite', rows);
      Device device = open(name);
      global.database = device.db;
      await device.db.customSelect("SELECT 1").get();
      expect(labelsFromNotesPending, isTrue);
      return device;
    }

    for (bool syncsFirst in [false, true]) {
      test('gives every tag once, when the sync comes ${syncsFirst ? "before" : "after"} the pass', () async {
        Device first = await install("first");
        await tidyLabelsIfPending(first.db);
        await first.sync(remote, clock: clock);
        await first.db.close();
        devices.clear();

        Device second = await install("second");
        if (syncsFirst) await second.sync(remote, clock: clock);
        await tidyLabelsIfPending(second.db);
        await second.sync(remote, clock: clock);
        expect(await labelNames(second), ["#kfc", "#once", "#trip", "@dan"]);
        expect(await notes(second), expected);
        await settle();
      });
    }

    test('also takes in the tags with random keys that 7.3.0 made', () async {
      Device old = open("old");
      global.database = old.db;
      for (var (String pk, String name, String note, DateTime modified) in rows) {
        await old.addTransaction(pk, modified.add(const Duration(days: 30)), name: name, note: note);
      }
      await insertLabel(old.db, LabelKind.tag, tagStore.draft("kfc", pk: "ffff-random"));
      await old.db.setTransactionTags("t1", ["ffff-random"]);
      await old.db.setTransactionTags("t2", ["ffff-random"]);
      await old.sync(remote, clock: clock);

      Device second = await install("second");
      await tidyLabelsIfPending(second.db);
      await settle();
      expect(await labelNames(second), containsAll(["#kfc", "#trip"]));
      expect((await labelNames(second)).where((name) => name == "#kfc"), hasLength(1));
      expect((await notes(second))["t2"]!.labels, {"#kfc"});
    });
  });

  group('two devices that change things while they are offline', () {
    late Device a;
    late Device b;
    setUp(() async {
      a = open("a");
      b = open("b");
      await write(a, "t1", "Trip #lisbon with @dan", at(1));
      await settle();
      now = now.add(const Duration(hours: 1));
    });

    test('make one tag of two with the same name', () async {
      await write(a, "t2", "#ski", now);
      global.database = a.db;
      await updateLabel(a.db, LabelKind.tag, await label(a, "#ski"), const LabelChanges(colour: "0xff0000ff"));
      now = now.add(const Duration(minutes: 1));
      // The tag of the second device is the newer one.
      await letTimePass([a.db, b.db], remote: remote);
      await write(b, "t3", "#Ski", now);
      await settle();
      expect(await labelNames(a), ["#Ski", "#lisbon", "@dan"]);
      expect((await label(a, "#ski")).colour, "0xff0000ff");
      expect((await notes(a))["t2"]!.labels, {"#Ski"});
      expect((await notes(a))["t3"]!.labels, {"#Ski"});
    });

    for (NotesChoice choice in NotesChoice.values) {
      test('a new name (${choice.name}) reaches a transaction that was added meanwhile', () async {
        global.database = a.db;
        await updateLabel(a.db, LabelKind.tag, await label(a, "#lisbon"), const LabelChanges(name: "portugal"),
            choice: choice);
        await write(b, "t2", "Taxi #lisbon", now);
        await settle();
        expect(await labelNames(a), ["#portugal", "@dan"]);
        expect((await notes(a))["t2"], NoteState("Taxi #portugal", {"#portugal"}, <String>{}));
        expect((await notes(a))["t1"], choice == NotesChoice.edit
            ? NoteState("Trip #portugal with @dan", {"#portugal", "@dan"}, <String>{})
            : NoteState("Trip #lisbon with @dan", {"@dan"}, {"#lisbon"}));
      });
    }

    for (NotesChoice choice in NotesChoice.values) {
      test('a deleted tag (${choice.name}) stays deleted, and its word in a new note is text', () async {
        global.database = a.db;
        await deleteLabel(a.db, LabelKind.tag, await label(a, "#lisbon"), choice: choice);
        await write(b, "t2", "Taxi #lisbon", now);
        await settle();
        expect(await labelNames(a), ["@dan"]);
        expect((await notes(a))["t2"], NoteState("Taxi #lisbon", <String>{}, {"#lisbon"}));
      });
    }

    test('the newer note wins with its words, also the ones that are off', () async {
      await write(a, "t1", "Trip #lisbon and #food", now);
      now = now.add(const Duration(minutes: 1));
      global.database = b.db;
      await b.addTransaction("t1", now, note: "Trip #lisbon #winning");
      await b.db.setDismissedHashtags("t1", HashtagKind.tag, ["winning"]);
      await linkNotes(b.db, ["t1"]);
      await settle();
      expect((await notes(a))["t1"], NoteState("Trip #lisbon #winning", {"#lisbon"}, {"#winning"}));
    });
  });

  group('a receipt that two devices change while they are offline', () {
    late Device a;
    late Device b;

    // Both devices have the receipt with the tag "lisbon", whose key is `tagPk`.
    Future<void> start(String tagPk) async {
      a = open("a");
      b = open("b");
      // Changes to tags take the real time.
      now = DateTime.now();
      global.database = a.db;
      await insertLabel(a.db, LabelKind.tag,
          tagStore.changed(tagStore.draft("lisbon", pk: tagPk), const LabelChanges(colour: "0xff0000ff")));
      await writeReceipt(a, "Tram #lisbon", {"i1": "", "i2": "Cake"}, now.subtract(const Duration(hours: 1)));
      await settle();
      now = now.add(const Duration(hours: 1));
      global.database = a.db;
    }

    test('a new name (unlink) also reaches the newer note of the receipt, and the tag keeps its colour', () async {
      // The key that the pass over old notes gives the tag. The renamed tag keeps it.
      await start(labelPkOfWord(LabelKind.tag, "lisbon"));
      await updateLabel(a.db, LabelKind.tag, await label(a, "#lisbon"), const LabelChanges(name: "portugal"),
          choice: NotesChoice.unlink);
      await attachFile(b);
      await settle();
      expect(await labelNames(a), ["#portugal"]);
      expect((await label(a, "#portugal")).colour, "0xff0000ff");
      expect(await receiptNote(a), NoteState("Tram #portugal https://files.example/a.pdf", {}));
      expect((await notes(a))["i2"], NoteState("Cake", {"#portugal"}));
    });

    for (bool deviceBFirst in [true, false]) {
      test('a deleted tag (unlink) stays deleted, with ${deviceBFirst ? "the new note" : "the deletion"} sent first', () async {
        // A key that doesn't follow from the word, so the word alone doesn't tell that the tag was deleted.
        await start("random");
        await deleteLabel(a.db, LabelKind.tag, await label(a, "#lisbon"), choice: NotesChoice.unlink);
        await attachFile(b);
        if (deviceBFirst) await b.sync(remote, clock: clock);
        await settle();
        expect(await labelNames(a), isEmpty);
        expect(await receiptNote(a), NoteState("Tram #lisbon https://files.example/a.pdf", {}, {"#lisbon"}));
      });
    }

    test('a tag that one takes off stays off an item that the other changes', () async {
      await start("random");
      await changeLabelsOf(a.db, ["i1", "i2"], remove: [(LabelKind.tag, await label(a, "#lisbon"))]);
      now = now.add(const Duration(minutes: 1));
      await b.db.customStatement(
          "UPDATE transactions SET amount = -5, date_time_modified = ? WHERE transaction_pk = 'i1'",
          [now.millisecondsSinceEpoch ~/ 1000]);
      await settle();
      expect((await receiptNote(a)).note, "Tram");
      expect(await notes(a), {"i1": NoteState("", {}), "i2": NoteState("Cake", {})});
      expect((await a.db.getTransactionFromPk("i1")).amount, -5);
    });

    for (bool deviceBFirst in [true, false]) {
      test('items keep the tag of a receipt that one made one payment of, with '
          '${deviceBFirst ? "the items" : "the payment"} sent first', () async {
        await start("random");
        await a.db.into(a.db.categories).insert(
            CategoriesCompanion.insert(categoryPk: const Value("food"), name: "Food", order: 1));
        await mergeComposite(a.db, "r", "food");
        now = now.add(const Duration(minutes: 1));
        await b.db.customStatement("UPDATE transactions SET amount = -5, date_time_modified = ?",
            [now.millisecondsSinceEpoch ~/ 1000]);
        if (deviceBFirst) await b.sync(remote, clock: clock);
        await settle();
        expect(await a.db.select(a.db.compositeTransactions).get(), isEmpty);
        expect(await notes(a), {
          "i1": NoteState("#lisbon", {"#lisbon"}),
          "i2": NoteState("Cake #lisbon", {"#lisbon"}),
        });
      });
    }
  });

  // Writes the database of a device that still has 7.3.0 (schema 1017).
  Future<Uint8List> fileOf730(void Function(dynamic raw) fill) async {
    final schema = await SchemaVerifier(GeneratedHelper()).schemaAt(1017);
    fill(schema.rawDatabase);
    schema.rawDatabase.execute('PRAGMA user_version = 1017');
    File file = File('${folder.path}/from-730.sqlite');
    if (file.existsSync()) file.deleteSync();
    schema.rawDatabase.execute('VACUUM INTO ?', [file.path]);
    schema.rawDatabase.close();
    return file.readAsBytesSync();
  }

  test('takes the changes of a device that still has 7.3.0, with their old rules', () async {
    Device a = open("a");
    await write(a, "t1", "Lunch #kfc", at(1));
    await a.sync(remote, clock: clock);
    String kfc = (await label(a, "#kfc")).pk;
    int seconds(DateTime time) => time.millisecondsSinceEpoch ~/ 1000;
    await remote.shared.upload(
      sharedDatabaseName,
      "application/x-sqlite3",
      await fileOf730((raw) {
        void transaction(String pk, String note, DateTime modified) => raw.execute(
          "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, date_created, "
          "date_time_modified) VALUES (?, ?, -1, ?, '0', ?, ?)",
          [pk, pk, note, seconds(modified), seconds(modified)],
        );
        void tag(String pk, String name) => raw.execute(
          "INSERT INTO tags (tag_pk, name, \"order\", date_created, date_time_modified) VALUES (?, ?, 0, 0, ?)",
          [pk, name, seconds(at(5))],
        );
        // A tag without its word, a name with a space, and the same name under another key.
        transaction("t2", "Hotel", at(5));
        transaction("t3", "#road trip, no #winning", at(5));
        transaction("t4", "#KFC", at(5));
        tag("trip", "road trip");
        tag("ffff", "KFC");
        for (var (String t, String l) in [("t2", "trip"), ("t3", "trip"), ("t4", "ffff")]) {
          raw.execute("INSERT INTO transaction_to_tag_links VALUES (?, ?)", [t, l]);
        }
        raw.execute("INSERT INTO transaction_dismissed_hashtags VALUES ('t3', 0, 'winning')");
      }),
    );
    now = now.add(const Duration(minutes: 1));
    await a.sync(remote, clock: clock);
    expect(await labelNames(a), hasLength(2));
    Map<String, NoteState> found = await notes(a);
    expect(found["t2"], NoteState("Hotel #road_trip", {"#road_trip"}, <String>{}));
    expect(found["t3"], NoteState("#road_trip, no #winning", {"#road_trip"}, {"#winning"}));
    expect(found["t4"]!.labels, found["t1"]!.labels);
    expect((await a.db.select(a.db.tags).get()).map((tag) => tag.tagPk),
        contains([kfc, "ffff"].reduce((x, y) => x.compareTo(y) < 0 ? x : y)));
    expect(labelsFromNotesPending, isFalse, reason: "a sync shows no card");
    await settle();
  });

  // Puts the data of a device that still has 7.3.0 into the folder that it shares. Every row has the time `modified`.
  Future<void> send730(
    DateTime modified, {
    Map<String, String> transactions = const {},
    Map<String, String> tags = const {},
    Map<String, String> people = const {},
    List<(String transaction, String tag)> tagLinks = const [],
    List<(String transaction, String person)> personLinks = const [],
  }) async {
    int time = modified.millisecondsSinceEpoch ~/ 1000;
    Uint8List file = await fileOf730((raw) {
      transactions.forEach((pk, note) => raw.execute(
            "INSERT INTO transactions (transaction_pk, name, amount, note, category_fk, date_created, "
            "date_time_modified) VALUES (?, ?, -1, ?, '0', ?, ?)",
            [pk, pk, note, time, time],
          ));
      for (var (String table, String key, Map<String, String> names) in [
        ("tags", "tag_pk", tags),
        ("people", "person_pk", people),
      ]) {
        // The names are older than the transactions.
        names.forEach((pk, name) => raw.execute(
              "INSERT INTO $table ($key, name, \"order\", date_created, date_time_modified) VALUES (?, ?, 0, 0, ?)",
              [pk, name, at(1).millisecondsSinceEpoch ~/ 1000],
            ));
      }
      for (var (String t, String tag) in tagLinks) {
        raw.execute("INSERT INTO transaction_to_tag_links VALUES (?, ?)", [t, tag]);
      }
      for (var (String t, String person) in personLinks) {
        raw.execute("INSERT INTO transaction_to_person_links VALUES (?, ?)", [t, person]);
      }
    });
    remote.shared.files.clear();
    await remote.shared.upload(sharedDatabaseName, "application/x-sqlite3", file);
    now = now.add(const Duration(minutes: 1));
  }

  group('a device that still has 7.3.0 and goes on with its old tags', () {
    test('keeps the tags of its new transactions after they were merged here', () async {
      Map<String, String> tags = {"k1": "kfc", "k2": "KFC"};
      Map<String, String> people = {"p1": "Ana", "p2": "ana"};
      Device a = open("a");
      await send730(at(2), transactions: {"t1": "Lunch"}, tags: tags, people: people, tagLinks: [("t1", "k2")]);
      await a.sync(remote, clock: clock);
      expect(await labelNames(a), hasLength(2));

      await send730(at(9),
          transactions: {"t1": "Lunch", "t2": "Late lunch"},
          tags: tags,
          people: people,
          tagLinks: [("t1", "k2"), ("t2", "k2")],
          personLinks: [("t2", "p2")]);
      await a.sync(remote, clock: clock);
      expect(await labelNames(a), hasLength(2));
      NoteState late = (await notes(a))["t2"]!;
      expect(late.note.toLowerCase(), "late lunch #kfc @ana");
      expect(late.labels, hasLength(2));
      await settle();
    });

    test('can name them with characters that a name no longer has', () async {
      Map<String, String> tags = {"m": "Mom & Dad", "r": "road trip"};
      Device a = open("a");
      await send730(at(2), transactions: {"t1": "Tea"}, tags: tags, tagLinks: [("t1", "m")]);
      await a.sync(remote, clock: clock);
      global.database = a.db;
      await updateLabel(a.db, LabelKind.tag, await label(a, "#road_trip"), const LabelChanges(name: "holiday"));

      await send730(DateTime.now().add(const Duration(hours: 1)),
          transactions: {"t2": "Gift #Mom & Dad", "t3": "Fuel #road trip"},
          tags: tags,
          tagLinks: [("t2", "m"), ("t3", "r")]);
      await a.sync(remote, clock: clock);
      expect(await labelNames(a), ["#Mom_Dad", "#holiday"]);
      expect((await notes(a))["t2"], NoteState("Gift #Mom_Dad", {"#Mom_Dad"}));
      expect((await notes(a))["t3"], NoteState("Fuel #holiday", {"#holiday"}));
      await settle();
    });

    test('and its notes are read with the names that it has, not with the new ones', () async {
      Map<String, String> tags = {"d": "Mom & Dad", "m": "mom"};
      Device a = open("a");
      await send730(at(2), transactions: {"t1": "Tea"}, tags: tags, tagLinks: [("t1", "d")]);
      await a.sync(remote, clock: clock);
      expect(await labelNames(a), ["#Mom_Dad", "#mom"]);
      // 7.3.0 read this as the tag "mom" and the word "dad".
      await send730(at(9), transactions: {"t2": "Gift #mom dad"}, tags: tags, tagLinks: [("t2", "m")]);
      await a.sync(remote, clock: clock);
      expect((await notes(a))["t2"], NoteState("Gift #mom dad", {"#mom"}));
      await settle();
    });
  });

  test('a merge whose notes could not be tidied leaves nothing behind, and the next one does both', () async {
    Device a = open("a");
    await send730(at(2), transactions: {"t1": "Hotel"}, tags: {"r": "road trip"}, tagLinks: [("t1", "r")]);
    await a.db.customStatement(
      "CREATE TEMP TRIGGER cut BEFORE UPDATE OF note ON main.transactions BEGIN SELECT RAISE(ABORT, 'cut'); END",
    );
    expect((await a.sync(remote, clock: clock)).failure!.step, "shared database");
    expect(await a.transactionNames(), isEmpty);

    await a.db.customStatement("DROP TRIGGER cut");
    expect((await a.sync(remote, clock: clock)).failure, isNull);
    expect(await notes(a), {"t1": NoteState("Hotel #road_trip", {"#road_trip"})});
    await settle();
  });

  test('a note that a user saves while a sync runs stays', () async {
    Device a = open("a");
    List<String> pks = [for (int i = 0; i < 1200; i++) "t${i.toString().padLeft(4, "0")}"];
    await send730(at(2),
        transactions: {for (String pk in pks) pk: "Taxi"}, tags: {"t": "trip"}, tagLinks: [for (String pk in pks) (pk, "t")]);
    // Saves as soon as the list shows the transaction.
    bool saved = false;
    Future<void> user() async {
      while (!saved) {
        await Future<void>.delayed(Duration.zero);
        if (await a.db.tryGetTransactionFromPk(pks.last) == null) continue;
        await a.db.customStatement(
            "UPDATE transactions SET note = 'My own words #trip' WHERE transaction_pk = ?", [pks.last]);
        saved = true;
      }
    }

    await Future.wait([a.sync(remote, clock: clock), user()]);
    expect((await notes(a))[pks.last], NoteState("My own words #trip", {"#trip"}));
    expect((await notes(a))[pks.first], NoteState("Taxi #trip", {"#trip"}));
  });

  test('a receipt that an older version changed keeps the words that are off', () async {
    SyncedReceipt receipt(String? off, int minute) => (off: off, modified: at(minute));
    Device a = open("a");
    Device b = open("b");
    Future<void> writeReceipt(Device device, SyncedReceipt receipt, String name) async {
      await device.db.into(device.db.compositeTransactions).insert(
        CompositeTransactionsCompanion.insert(
          compositePk: const Value("r"),
          name: name,
          note: const Value("We are #winning"),
          dismissedHashtags: Value(receipt.off),
          dateTimeModified: Value(receipt.modified),
        ),
        mode: InsertMode.insertOrReplace,
      );
      for (String pk in ["i1", "i2"]) {
        await device.addTransaction(pk, receipt.modified);
        await device.db.customStatement("UPDATE transactions SET composite_fk = 'r' WHERE transaction_pk = ?", [pk]);
      }
    }

    await writeReceipt(a, receipt('["#winning"]', 1), "Shop");
    await a.sync(remote, clock: clock);
    // A version without the column stores null.
    await writeReceipt(b, receipt(null, 5), "Market");
    await b.sync(remote, clock: clock);
    await settle();
    CompositeTransaction header = await a.db.select(a.db.compositeTransactions).getSingle();
    expect([header.name, decodeOffWords(header.dismissedHashtags)], ["Market", {"#winning"}]);
    expect(await labelNames(a), isEmpty);
  });

  test('deleting a transaction removes its people links and its words that are off', () async {
    Device a = open("a");
    await write(a, "t1", "@ana", at(1));
    await write(a, "t2", "@ana", at(1));
    await a.db.setDismissedHashtags("t1", HashtagKind.tag, ["trip"]);
    await a.deleteTransaction("t1");

    expect(await a.db.getPersonPksOfTransaction("t1"), isEmpty);
    expect(await a.db.getDismissedTokens("t1", HashtagKind.tag), isEmpty);
    expect(await a.db.getPersonPksOfTransaction("t2"), hasLength(1));
    expect(labelKey((await a.db.select(a.db.people).getSingle()).name), "ana");
  });
}

typedef SyncedReceipt = ({String? off, DateTime modified});

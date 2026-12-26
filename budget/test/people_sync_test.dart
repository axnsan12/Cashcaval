import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/sync/sharedDatabaseFolder.dart' show sharedDatabaseName;
import 'package:budget/struct/tagsFromNotes.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/old_database.dart';
import 'helpers/sync_harness.dart';

// People, their links to transactions and the hashtags a transaction hides, across devices and deletions.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;
  late DateTime now;
  late FakeRemote remote;
  DateTime clock() => now;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() {
    folder = Directory.systemTemp.createTempSync('cashcaval-people-sync');
    now = DateTime(2026, 12, 14, 10);
    remote = FakeRemote(clock);
  });
  tearDown(() {
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      print("Could not remove ${folder.path}: $e");
    }
  });

  DateTime at(int minute) => DateTime(2026, 1, 1, 9, minute);

  Future<void> addPerson(Device device, String pk, String name, DateTime modified) =>
      device.db.into(device.db.people).insert(
            PeopleCompanion.insert(
              personPk: Value(pk),
              name: name,
              order: 0,
              dateTimeModified: Value(modified),
            ),
            mode: InsertMode.insertOrReplace,
          );

  test('people, their links and the hidden hashtags of a transaction sync', () async {
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    await addPerson(a, "p1", "Ana", at(1));
    await a.addTransaction("t1", at(1));
    await a.db.setTransactionPeople("t1", ["p1"]);
    await a.db.setDismissedHashtags("t1", HashtagKind.tag, ["trip"]);
    await a.db.setDismissedHashtags("t1", HashtagKind.person, ["bob"]);
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);

    expect((await b.db.select(b.db.people).get()).single.name, "Ana");
    expect(await b.db.getPersonPksOfTransaction("t1"), ["p1"]);
    expect(await b.db.getDismissedTokens("t1", HashtagKind.tag), {"trip"});
    expect(await b.db.getDismissedTokens("t1", HashtagKind.person), {"bob"});
    await a.db.close();
    await b.db.close();
  });

  test('the newer version of a transaction replaces its people and hidden hashtags', () async {
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    await addPerson(a, "p1", "Ana", at(1));
    await addPerson(a, "p2", "Bob", at(1));
    await a.addTransaction("t1", at(1));
    await a.db.setTransactionPeople("t1", ["p1"]);
    await a.db.setDismissedHashtags("t1", HashtagKind.tag, ["trip"]);
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);

    await b.addTransaction("t1", at(5));
    await b.db.setTransactionPeople("t1", ["p2"]);
    await b.db.setDismissedHashtags("t1", HashtagKind.tag, []);
    await b.db.setDismissedHashtags("t1", HashtagKind.person, ["carl"]);
    await b.sync(remote, clock: clock);
    await a.sync(remote, clock: clock);

    expect(await a.db.getPersonPksOfTransaction("t1"), ["p2"]);
    expect(await a.db.getDismissedTokens("t1", HashtagKind.tag), isEmpty);
    expect(await a.db.getDismissedTokens("t1", HashtagKind.person), {"carl"});
    await a.db.close();
    await b.db.close();
  });

  test('a deleted person is gone from every device, with its links', () async {
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    await addPerson(a, "p1", "Ana", at(1));
    await a.addTransaction("t1", at(1));
    await a.db.setTransactionPeople("t1", ["p1"]);
    await a.sync(remote, clock: clock);
    await b.sync(remote, clock: clock);
    expect(await b.db.getPersonPksOfTransaction("t1"), ["p1"]);

    now = now.add(const Duration(hours: 1));
    global.database = a.db;
    await a.db.deletePerson("p1");
    await a.sync(remote, clock: clock);
    now = now.add(const Duration(hours: 1));
    await b.sync(remote, clock: clock);

    expect(await b.db.select(b.db.people).get(), isEmpty);
    expect(await b.db.getPersonPksOfTransaction("t1"), isEmpty);
    expect((await b.transactionNames()).keys, ["t1"]);
    await a.db.close();
    await b.db.close();
  });

  // The names of the people of each transaction on a device.
  Future<Map<String, Set<String>>> peopleOf(Device device) async {
    Map<String, String> names = {
      for (Person p in await device.db.select(device.db.people).get()) p.personPk: p.name,
    };
    Map<String, List<String>> links =
        await device.db.getPersonPksOfTransactions((await device.transactionNames()).keys);
    return {
      for (MapEntry<String, List<String>> e in links.entries)
        e.key: {for (String pk in e.value) names[pk]!},
    };
  }

  group('a shared file from before people', () {
    setUp(() async {
      await global.sharedPreferences.setBool(peopleFromNotesPendingKey, false);
      await global.sharedPreferences.setBool(tagsFromNotesOfferPendingKey, false);
    });

    Future<void> uploadOld(List<OldTransaction> rows) async => remote.shared.upload(
          sharedDatabaseName,
          "application/x-sqlite3",
          (await databaseBeforePeople('${folder.path}/old-shared.sqlite', rows)).readAsBytesSync(),
        );

    test('keeps the people and the hidden hashtags of the transactions it updates', () async {
      Device a = Device("a", folder);
      await addPerson(a, "p1", "Ana", at(1));
      await a.addTransaction("t1", at(1));
      await a.db.setTransactionPeople("t1", ["p1"]);
      await a.db.setDismissedHashtags("t1", HashtagKind.tag, ["trip"]);
      await uploadOld([("t1", "edited elsewhere", "", at(5))]);

      await a.sync(remote, clock: clock);
      expect((await a.transactionNames())["t1"], "edited elsewhere");
      expect(await peopleOf(a), {"t1": {"Ana"}});
      expect(await a.db.getDismissedTokens("t1", HashtagKind.tag), {"trip"});
      await a.db.close();
    });

    test('gives its new transactions the people that their notes name, on every device', () async {
      Device a = Device("a", folder);
      Device b = Device("b", folder);
      await uploadOld([("t1", "Lunch", "with @dan", at(1)), ("t2", "Tea", "plain", at(1))]);

      expect((await a.sync(remote, clock: clock)).uploaded, isTrue);
      expect(await peopleOf(a), {"t1": {"dan"}});
      await b.sync(remote, clock: clock);
      expect(await peopleOf(b), {"t1": {"dan"}});
      await a.db.close();
      await b.db.close();
    });

    test('reads only the transactions it brought, and brings no deleted person back', () async {
      Device a = Device("a", folder);
      global.database = a.db;
      await a.addTransaction("mine", at(1));
      await a.db.customStatement("UPDATE transactions SET note = '@maria'");
      await uploadOld([("t1", "Lunch", "with @dan", at(1))]);
      await a.sync(remote, clock: clock);
      expect(await peopleOf(a), {"t1": {"dan"}});

      await a.db.deletePerson((await a.db.select(a.db.people).get()).single.personPk);
      remote.shared.files.clear();
      await uploadOld([("t1", "Lunch", "with @dan", at(1)), ("t3", "Bus", "@dan", at(2))]);
      await a.sync(remote, clock: clock);
      expect((await a.transactionNames()).keys, contains("t3"));
      expect(await a.db.select(a.db.people).get(), isEmpty);
      await a.db.close();
    });

    test('does not ask for the pass over the notes again', () async {
      Device a = Device("a", folder);
      await uploadOld([("t1", "Lunch", "with @dan", at(1))]);
      await a.sync(remote, clock: clock);
      expect(peopleFromNotesPending, isFalse);
      expect(tagsFromNotesOfferPending, isFalse);
      await a.db.close();
    });
  });

  test('a device that upgrades later keeps the rename and the deletion made on the first', () async {
    List<OldTransaction> rows = [("t1", "Lunch", "@dan @maria", at(1)), ("t2", "Tea", "@dan", at(1))];
    await databaseBeforePeople('${folder.path}/a.sqlite', rows);
    await databaseBeforePeople('${folder.path}/b.sqlite', rows);

    Future<Device> upgrade(String name) async {
      Device device = Device(name, folder);
      global.database = device.db;
      await device.db.customSelect("SELECT 1").get();
      expect(peopleFromNotesPending, isTrue);
      await runPeopleFromNotesIfPending(device.db);
      expect(await peopleOf(device), {"t1": {"dan", "maria"}, "t2": {"dan"}});
      return device;
    }

    Device a = await upgrade("a");
    List<Label> people = await personStore.getAll();
    await personStore.update(
        people.singleWhere((p) => p.name == "dan"), const LabelChanges(name: "Daniel"));
    await personStore.delete(people.singleWhere((p) => p.name == "maria").pk);
    await a.sync(remote, clock: clock);

    Device b = await upgrade("b");
    await b.sync(remote, clock: clock);
    await a.sync(remote, clock: clock);
    for (Device device in [a, b]) {
      expect((await device.db.select(device.db.people).get()).map((p) => p.name), ["Daniel"]);
      expect(await peopleOf(device), {"t1": {"Daniel"}, "t2": {"Daniel"}});
      await device.db.close();
    }
  });

  test('deleting a transaction removes its people links and hidden hashtags', () async {
    Device a = Device("a", folder);
    await addPerson(a, "p1", "Ana", at(1));
    await a.addTransaction("t1", at(1));
    await a.addTransaction("t2", at(1));
    await a.db.setTransactionPeople("t1", ["p1"]);
    await a.db.setTransactionPeople("t2", ["p1"]);
    await a.db.setDismissedHashtags("t1", HashtagKind.tag, ["trip"]);
    await a.deleteTransaction("t1");

    expect(await a.db.getPersonPksOfTransaction("t1"), isEmpty);
    expect(await a.db.getDismissedTokens("t1", HashtagKind.tag), isEmpty);
    expect(await a.db.getPersonPksOfTransaction("t2"), ["p1"]);
    expect((await a.db.select(a.db.people).get()).length, 1);
    await a.db.close();
  });
}

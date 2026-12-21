import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

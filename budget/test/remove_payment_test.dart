import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/activityPage.dart' show recentlyDeletedTransactions;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/sync_harness.dart';
import 'helpers/widget_harness.dart';

// Removing the payment of a transaction with tags, people, a hidden hashtag and a refund, on two
// devices. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory folder;
  late DateTime now;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await loadTestSettings({"notificationsUpcomingTransactions": false});
    recentlyDeletedTransactions = [];
    folder = Directory.systemTemp.createTempSync('cashcaval-remove-payment');
    now = DateTime.now();
  });
  tearDown(() {
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      print("Could not remove ${folder.path}: $e");
    }
  });

  Future<void> expectUnpaidWithLabels(Device device) async {
    FinanceDatabase db = device.db;
    expect((await db.getTransactionFromPk("rent")).paid, isFalse, reason: device.name);
    expect(await db.getTagPksOfTransaction("rent"), ["home"], reason: device.name);
    expect(await db.getPersonPksOfTransaction("rent"), ["ana"], reason: device.name);
    expect(await db.getDismissedTokens("rent", HashtagKind.tag), {"trip"}, reason: device.name);
    Transaction refund = await db.getTransactionFromPk("refund");
    expect((refund.linkedTransactionFk, refund.linkType), ("rent", TransactionLinkType.refund),
        reason: device.name);
  }

  test('a removed payment keeps the labels and the refund on every device', () async {
    DateTime before = DateTime(2026, 1, 1, 9);
    Device a = Device("a", folder);
    Device b = Device("b", folder);
    FakeRemote remote = FakeRemote(() => now);
    FinanceDatabase db = a.db;
    await db.into(db.categories).insert(CategoriesCompanion.insert(
        categoryPk: Value("housing"), name: "Housing", order: 0, dateTimeModified: Value(before)));
    await db.into(db.tags).insert(TagsCompanion.insert(
        tagPk: Value("home"), name: "home", order: 0, dateTimeModified: Value(before)));
    await db.into(db.people).insert(PeopleCompanion.insert(
        personPk: Value("ana"), name: "Ana", order: 0, dateTimeModified: Value(before)));
    for (String pk in ["rent", "refund"]) {
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value(pk),
            name: pk,
            amount: pk == "rent" ? -100 : 20,
            note: pk == "rent" ? "#home @ana #trip" : "",
            categoryFk: "housing",
            income: Value(pk == "refund"),
            paid: Value(true),
            linkedTransactionFk: Value(pk == "refund" ? "rent" : null),
            linkType: Value(pk == "refund" ? TransactionLinkType.refund : null),
            dateTimeModified: Value(before),
          ));
    }
    await db.setTransactionTags("rent", ["home"]);
    await db.setTransactionPeople("rent", ["ana"]);
    await db.setDismissedHashtags("rent", HashtagKind.tag, ["trip"]);
    await a.sync(remote, clock: () => now);
    await b.sync(remote, clock: () => now);
    expect((await b.db.getTransactionFromPk("rent")).paid, isTrue);

    global.database = db;
    await removePayment(await db.getTransactionFromPk("rent"));
    await expectUnpaidWithLabels(a);
    // Nothing was deleted, so neither the activity log nor a synced device hears of a deletion.
    expect(recentlyDeletedTransactions, isEmpty);
    expect(await db.select(db.deleteLogs).get(), isEmpty);

    now = now.add(const Duration(hours: 1));
    await a.sync(remote, clock: () => now);
    await b.sync(remote, clock: () => now);
    await expectUnpaidWithLabels(b);
    now = now.add(const Duration(hours: 1));
    await b.sync(remote, clock: () => now);
    await a.sync(remote, clock: () => now);
    await expectUnpaidWithLabels(a);
    await a.db.close();
    await b.db.close();
  });
}

import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/postingDelay.dart' show PostingState;
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/typedRows.dart';
import 'package:budget/struct/renameRuleService.dart' show loadRenameRuleOffer;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/sync_harness.dart';

// External transactions that the user inserts by hand (docs/features/external-accounts.md §7.9.7): how
// they are stored, what joins them later, and what never does. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  DateTime day(int d, [int hour = 0, int minute = 0]) => DateTime(2026, 12, d, hour, minute);
  TypedTransaction credit({String name = "Phone credit", double amount = -25}) =>
      TypedTransaction(amount: amount, date: day(11, 18, 10), timeKnown: true, name: name);
  int kinds(List<ExternalSourceKind> of) => of.fold(0, (bits, k) => bits | 1 << k.index);

  group("on one device", () {
    late MatchingFixture f;
    setUp(() async {
      f = MatchingFixture();
      await f.setUp(matchFrom: DateTime(2026, 11, 1));
    });
    tearDown(() => f.db.close());

    // Inserts as if the user had typed `minutes` before (or, below 0, after) now, which is when the
    // fixture's sources report.
    Future<String> insert(TypedTransaction typed, {int minutes = 5}) =>
        insertTypedTransaction(f.db, f.account, typed,
            now: DateTime.now().subtract(Duration(minutes: minutes)));
    Future<List<ExternalTransaction>> all() => f.db.select(f.db.externalTransactions).get();
    Future<ExternalSourceRow> typedRow() async =>
        (await f.db.select(f.db.externalSourceRows).get()).firstWhere((r) => r.sourceRef.startsWith("m:"));

    test("a typed transaction is stored as typed, with a source of its own", () async {
      String pk = await insert(credit(name: "Lumen SRL"));
      ExternalTransaction x = (await all()).single;
      expect(x.externalTransactionPk, pk);
      expect([x.amount, x.eventDate, x.eventTimeKnown], [-25, day(11, 18, 10), true]);
      // The name stays as the user wrote it, without the company form being cut off.
      expect(x.displayName, "Lumen SRL");
      expect(x.sourceKinds, kinds([ExternalSourceKind.manual]));
      expect([typedOnly(x), statusUnknown(x), pendingAtBank(x)], [true, true, false]);
      ExternalSourceRow row = await typedRow();
      expect(row.externalSourceFk, "manual-" + f.accountPk);
      expect([row.externalImportFk, row.rawPayload], [null, null]);
      // A second one uses the same source.
      await insert(credit(name: "Parking"));
      expect((await f.db.externalAccountsDao.getSources(f.accountPk)).map((s) => s.kind),
          [ExternalSourceKind.notification, ExternalSourceKind.statement, ExternalSourceKind.manual]);
      expect(await all(), hasLength(2));
      // It is no source that the user set up, so the unlink sheet doesn't count it.
      expect((await f.db.externalAccountsDao.unlinkCounts(f.accountPk)).sources, 2);
    });

    test("it links to the Cashcaval transaction it matches, else nothing matches", () async {
      await f.cashcaval("credit", "Phone credit", -25, day(11, 18, 10));
      String linked = await insert(credit());
      String alone = await insert(credit(name: "Parking", amount: -7));
      expect(await nothingMatches(f.db, linked), isFalse);
      expect(await nothingMatches(f.db, alone), isTrue);
    });

    test("example 19: what a source reports later joins it, whatever the names say", () async {
      String pk = await insert(credit());
      await f.notify([MatchingFixture.row(day(11), -25, "LUMEN PREPAID")]);
      ExternalTransaction x = (await all()).single;
      expect(x.externalTransactionPk, pk);
      expect(x.displayName, "Lumen Prepaid");
      expect([x.eventDate, x.eventTimeKnown], [day(11, 18, 10), true]);
      expect(x.sourceKinds, kinds([ExternalSourceKind.notification, ExternalSourceKind.manual]));
      expect(typedOnly(x), isFalse);
    });

    test("example 19: what the list had before stays another transaction", () async {
      await f.notify([MatchingFixture.row(day(11), -25, "PHONE CREDIT")]);
      await insert(credit(), minutes: -5);
      expect(await all(), hasLength(2));
      await ExternalImporter(f.db).consolidateAccount(f.accountPk);
      expect(await all(), hasLength(2));
    });

    test("only equal amounts within a day join without a name", () async {
      await insert(credit());
      await f.notify([
        MatchingFixture.row(day(13), -25, "TWO DAYS LATER"),
        MatchingFixture.row(day(11), -25.01, "ANOTHER AMOUNT"),
        MatchingFixture.row(day(11), 25, "MONEY IN"),
      ]);
      expect(await all(), hasLength(4));
      // A booking date says nothing about the day of the payment, so the names have to agree.
      await f.statement([
        MatchingFixture.row(day(12), -25, "LUMEN PREPAID", booked: day(12))..eventDateFromBooking = true,
      ], day(10), day(12));
      expect(await all(), hasLength(5));
      await f.statement([
        MatchingFixture.row(day(12), -25, "PHONE CREDIT", booked: day(12))..eventDateFromBooking = true,
      ], day(10), day(12));
      ExternalTransaction x = (await all()).firstWhere((x) => x.sourceKinds & 1 << 5 != 0);
      expect(x.sourceKinds, kinds([ExternalSourceKind.statement, ExternalSourceKind.manual]));
      expect(x.status, ExternalRowStatus.booked);
    });

    test("once a source joined it, another source's row needs the same merchant", () async {
      await insert(credit());
      await f.notify([MatchingFixture.row(day(11), -25, "LUMEN PREPAID")]);
      await f.statement([MatchingFixture.row(day(11), -25, "GADGETHUB")], day(10), day(12));
      expect(await all(), hasLength(2));
    });

    test("an edit changes it, and it then joins what was reported since", () async {
      await insert(credit(amount: -52));
      await f.notify([MatchingFixture.row(day(11), -25, "LUMEN PREPAID")]);
      expect(await all(), hasLength(2));
      ExternalSourceRow row = await typedRow();
      expect(TypedTransaction.of(row).amount, -52);
      await updateTypedTransaction(f.db, f.account, row.externalSourceRowPk, credit());
      ExternalTransaction x = (await all()).single;
      expect(x.externalTransactionPk, row.externalTransactionFk);
      expect([x.amount, x.displayName], [-25, "Lumen Prepaid"]);
    });

    test("a complete statement without it makes it not confirmed", () async {
      String pk = await insert(credit());
      await f.statement([MatchingFixture.row(day(2), -5, "CAFE LUNA")], day(1), day(31));
      AccountLinkState state = await loadLinkState(f.db, f.account);
      expect(state.posting[pk]?.state, PostingState.notConfirmed);
    });

    test("no rename rule applies to it or is offered for it", () async {
      await f.db.externalAccountsDao.saveRule(MerchantRenameRulesCompanion.insert(
        merchantRenameRulePk: const Value("rule"),
        pattern: "PHONE CREDIT*",
        displayName: "Lumen",
        origin: RenameRuleOrigin.manual,
      ));
      String pk = await insert(credit());
      expect((await all()).single.displayName, "Phone credit");
      expect(
        await loadRenameRuleOffer(f.db,
            externalTransactionPk: pk, oldTitle: "Phone credit", newTitle: "Mobile"),
        isNull,
      );
    });

    test("the form names what the list has with the same amount within a day", () async {
      await f.notify([
        MatchingFixture.row(day(10), -25, "PHONE TOP-UP"),
        MatchingFixture.row(day(11, 12), -25, "BOOKNOOK"),
        MatchingFixture.row(day(13), -25, "LATER"),
        MatchingFixture.row(day(11), 25, "MONEY IN"),
      ]);
      List<ExternalTransaction> listed = await all();
      List<String?> found({String? except}) => [
            for (ExternalTransaction x in alreadyListed(listed, credit(), unit: 0.005, except: except))
              x.displayName,
          ];
      expect(found(), ["Booknook", "Phone Top-up"]);
      expect(found(except: listed.firstWhere((x) => x.displayName == "Booknook").externalTransactionPk),
          ["Phone Top-up"]);
    });

    test("what a line lacks closes its gap", () async {
      Future<void> read(double amount, DateTime at) => f.db.externalAccountsDao
          .saveReading(accountPk: f.accountPk, amount: amount, referenceDate: at);
      Future<List<BalanceLine>> lines() async =>
          (await loadBalanceCheck(f.db, f.account, now: day(20))).reconciler.lines.lines.skip(1).toList();
      await read(-100, day(2, 9));
      await read(-125, day(12, 8));
      await read(-134.50, day(12, 21));
      TypedTransaction first = missingFrom((await lines())[1]);
      expect([first.amount, first.date, first.timeKnown], [-25, day(11), false]);
      // No whole day lies between the two readings of Dec 12.
      TypedTransaction second = missingFrom((await lines())[2]);
      expect([second.amount, second.date, second.timeKnown], [-9.50, day(12, 14, 30), true]);
      await insert(first);
      await insert(second);
      expect([for (BalanceLine l in (await lines()).skip(1)) l.status],
          [BalanceLineStatus.matches, BalanceLineStatus.matches]);
    });
  });

  test("two devices that each insert a first transaction share one source and keep both", () async {
    Directory folder = Directory.systemTemp.createTempSync("cashcaval-typed");
    addTearDown(() {
      try {
        folder.deleteSync(recursive: true);
      } on FileSystemException catch (e) {
        print("Could not remove ${folder.path}: $e");
      }
    });
    DateTime now = DateTime(2026, 12, 14, 10);
    DateTime clock() => now;
    FakeRemote remote = FakeRemote(clock);
    Future<void> sync(Device device) async {
      global.database = device.db;
      await device.sync(remote, clock: clock);
      now = now.add(const Duration(minutes: 1));
    }

    Device a = Device("a", folder);
    Device b = Device("b", folder);
    global.database = a.db;
    ExternalAccount account = await a.db.externalAccountsDao.createAccount(
      walletPk: "0",
      currency: "ron",
      name: "Northbank card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 10, 1),
    );
    await sync(a);
    await sync(b);
    // Equal amounts on one day: two payments, because the user typed both.
    String onA = await insertTypedTransaction(a.db, account, credit());
    global.database = b.db;
    String onB = await insertTypedTransaction(b.db, account, credit());
    for (Device device in [a, b, a, b]) {
      await sync(device);
    }
    for (Device device in [a, b]) {
      expect((await device.db.select(device.db.externalSources).get()).map((s) => s.externalSourcePk),
          ["manual-" + account.externalAccountPk]);
      expect(
          (await device.db.select(device.db.externalTransactions).get())
              .map((x) => x.externalTransactionPk)
              .toSet(),
          {onA, onB});
    }
    await a.db.close();
    await b.db.close();
  });
}

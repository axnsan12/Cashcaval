import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/entryCallbacks.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/widgets/bankRowPicker.dart';
import 'package:budget/widgets/externalTransactionChip.dart';
import 'package:budget/widgets/transactionPicker.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';

// Linking from a Cashcaval entry (docs/features/external-accounts.md §5.5, EA-30): the picker offers
// the account's bank rows that no entry has, near the entry's date and the same amount first, and
// several picked rows link as a group. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  MatchingFixture f = MatchingFixture();
  DateTime nov(int day, [int hour = 12]) => DateTime(2026, 11, day, hour);
  DateTime dec(int day, [int hour = 12]) => DateTime(2026, 12, day, hour);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    registerExternalEntryCallbacks(() => f.db);
  });
  setUp(() => f.setUp(autoLink: true));
  tearDown(() => f.tearDown());

  test("offers unlinked rows near the entry, the same amount first", () async {
    await f.notify([
      MatchingFixture.row(nov(27), 139.66, "INTEREST CREDIT"),
      MatchingFixture.row(nov(27), -13.97, "INTEREST TAX"),
      MatchingFixture.row(nov(20), 125.69, "REFUND DESK"),
      MatchingFixture.row(nov(30), -30, "ZIPRIDE *TRIP"),
      MatchingFixture.row(dec(28), -8, "FAR AWAY SHOP"),
    ]);
    await f.cashcaval("zip", "Zipride", -30, nov(30));
    await f.run();

    ResolvedEntry entry = ResolvedEntry(
      date: nov(26),
      walletPk: "card",
      total: 125.69,
      name: "Interest",
    );
    List<BankRowChoice> all =
        await bankRowChoices(f.db, f.account, const CashcavalEntryRef(transactionPk: "int"), entry);
    List<String> namesOf(List<BankRowChoice> rows) => [for (BankRowChoice c in rows) c.row.x.counterparty ?? ""];
    List<String> names = namesOf(listedBankRows(all, entry));
    // Zipride is linked already, and the far shop is more than 31 days away.
    expect(names.first, "REFUND DESK");
    expect(names.skip(1), unorderedEquals(["INTEREST CREDIT", "INTEREST TAX"]));
  });

  test("offers rows in conflict too, with the transaction that has them", () async {
    await f.notify([
      MatchingFixture.row(nov(20), -30, "ZIPRIDE *TRIP"),
      MatchingFixture.row(nov(21), -12, "KIOSK"),
      MatchingFixture.row(nov(22), -44, "GROCER"),
    ]);
    await f.cashcaval("zip", "Zipride", -28, nov(20));
    await f.cashcaval("kiosk", "Kiosk", -12, nov(21));
    await f.cashcaval("kiosk2", "Kiosk", -12, nov(21));
    await f.cashcaval("dinner", "Dinner", -44, nov(24));
    ExternalTransaction ride = await f.external("ZIPRIDE");
    await linkExternal(f.db, ride.externalTransactionPk, const CashcavalEntryRef(transactionPk: "zip"));
    CashcavalEntryRef dinner = const CashcavalEntryRef(transactionPk: "dinner");
    await linkExternal(f.db, (await f.external("GROCER")).externalTransactionPk, dinner);

    ResolvedEntry entry = (await resolveEntry(f.db, dinner))!;
    List<BankRowChoice> rows = listedBankRows(await bankRowChoices(f.db, f.account, dinner, entry), entry);
    // Its own row comes first and is checked. The ride's amounts differ, and two kiosk payments fit one row.
    expect([for (BankRowChoice c in rows) (c.row.x.counterparty, c.linkedHere, c.inConflict, c.linkedTo?.name)], [
      ("GROCER", true, false, null),
      ("KIOSK", false, true, "Kiosk"),
      ("ZIPRIDE *TRIP", false, true, "Zipride"),
    ]);
  });

  test("sorts by the field the user picks, and a search finds rows of any day", () async {
    await f.notify([
      MatchingFixture.row(nov(10), -30, "ZIPRIDE"),
      MatchingFixture.row(nov(20), -12, "KIOSK"),
      MatchingFixture.row(nov(25), -44, "GROCER"),
      MatchingFixture.row(DateTime(2026, 10, 2), -7, "OLD PARKING"),
    ]);
    ResolvedEntry entry = ResolvedEntry(date: nov(21), walletPk: "card", total: -30, name: "Ride");
    List<BankRowChoice> all =
        await bankRowChoices(f.db, f.account, const CashcavalEntryRef(transactionPk: "ride"), entry);
    List<String?> listed(PickerSort sort, {String search = "", Set<String> picked = const {}}) => [
          for (BankRowChoice c in listedBankRows(all, entry, sort: sort, search: search, picked: picked))
            c.row.x.counterparty,
        ];
    PickerSort sort = PickerSort.defaultSort;
    expect(listed(sort), ["ZIPRIDE", "KIOSK", "GROCER"]);
    sort = sort.afterTap(PickerSortField.date);
    expect(listed(sort), ["GROCER", "KIOSK", "ZIPRIDE"]);
    sort = sort.afterTap(PickerSortField.date);
    expect(listed(sort), ["ZIPRIDE", "KIOSK", "GROCER"]);
    sort = sort.afterTap(PickerSortField.amount);
    expect(listed(sort), ["GROCER", "ZIPRIDE", "KIOSK"]);
    expect(PickerSort.decode(sort.encode()).encode(), "amount:desc");
    expect(PickerSort.decode("nonsense").field, PickerSortField.bestMatch);

    expect(listed(sort, search: "parking"), ["OLD PARKING"]);
    expect(listed(sort, search: "7.0"), ["OLD PARKING"]);
    // A row that the search found stays in the list once it is picked.
    expect(listed(sort, picked: {(await f.external("PARKING")).externalTransactionPk}), hasLength(4));
  });

  test("the linked entries follow a link while another query of the same kind is watched", () async {
    await f.notify([MatchingFixture.row(nov(27), -30, "PAYPOINT")]);
    await f.cashcaval("zip", "Zipride", -30, nov(27));
    // Drift gives queries with the same text one stream, which watches the tables of the first one.
    StreamSubscription<Object?> other =
        f.db.customSelect("SELECT 1", readsFrom: {f.db.wallets}).watch().listen((_) {});
    addTearDown(other.cancel);
    StreamIterator<LinkedEntries> linked = StreamIterator(watchLinkedEntries(f.db));
    addTearDown(linked.cancel);
    expect(await linked.moveNext(), isTrue);
    expect(linked.current.keys, isEmpty);
    await linkExternal(f.db, (await f.external("PAYPOINT")).externalTransactionPk,
        const CashcavalEntryRef(transactionPk: "zip"));
    expect(await linked.moveNext().timeout(const Duration(seconds: 5)), isTrue);
    expect(linked.current.keys, {"t:zip"});
  });

  test("several picked rows link to the entry as a group", () async {
    await f.notify([
      MatchingFixture.row(nov(27), 139.66, "INTEREST CREDIT"),
      MatchingFixture.row(nov(27), -13.97, "INTEREST TAX"),
    ]);
    await f.cashcaval("int", "Interest", 125.69, dec(10));
    await f.run();
    CashcavalEntryRef ref = const CashcavalEntryRef(transactionPk: "int");
    expect(await externalRowsOfEntry(f.db, ref), isEmpty);

    await linkGroup(f.db, [
      (await f.external("INTEREST CREDIT")).externalTransactionPk,
      (await f.external("INTEREST TAX")).externalTransactionPk,
    ], ref);
    List<ExternalRowOfEntry> linked = await externalRowsOfEntry(f.db, ref);
    expect([for (ExternalRowOfEntry r in linked) r.transaction.counterparty],
        unorderedEquals(["INTEREST CREDIT", "INTEREST TAX"]));
  });
}

import 'dart:async';

import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/entryCallbacks.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/widgets/externalTransactionChip.dart';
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
    List<ReviewRow> rows = await unlinkedRowsNear(f.db, f.account, entry);
    List<String> names = [for (ReviewRow r in rows) r.x.counterparty ?? ""];
    // Zipride is linked already, and the far shop is more than 31 days away.
    expect(names.first, "REFUND DESK");
    expect(names.skip(1), unorderedEquals(["INTEREST CREDIT", "INTEREST TAX"]));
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

import 'dart:async';

import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';

// The stream of an account's balance check next to the one of the linked entries, which the app keeps open.
// Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  test("the balance check follows transactions while the linked entries are watched", () async {
    MatchingFixture f = MatchingFixture();
    await f.setUp(matchFrom: DateTime(2026, 11, 1));
    addTearDown(f.tearDown);
    StreamSubscription<LinkedEntries> links = watchLinkedEntries(f.db).listen((_) {});
    addTearDown(links.cancel);
    StreamIterator<BalanceCheckData?> checks =
        StreamIterator(watchBalanceCheck(f.db, f.accountPk));
    addTearDown(checks.cancel);
    expect(await checks.moveNext(), true);
    expect(checks.current!.input.cashcaval, isEmpty);
    await f.cashcaval("shop", "Shop", -30, DateTime(2026, 12, 1));
    // The next check has the transaction, without any change of a link.
    expect(await checks.moveNext().timeout(const Duration(seconds: 5)), true);
    expect(checks.current!.input.cashcaval.single.key, "shop");
  });

  test("everything that watches an account shares one check", () async {
    MatchingFixture f = MatchingFixture();
    await f.setUp(matchFrom: DateTime(2026, 11, 1));
    addTearDown(f.tearDown);
    expect(lastBalanceCheck(f.db, f.accountPk), isNull);
    StreamIterator<BalanceCheckData?> first = StreamIterator(watchBalanceCheck(f.db, f.accountPk));
    expect(await first.moveNext(), true);
    BalanceCheckData check = first.current!;
    // A page that opens later has the check for its first frame, and doesn't load another one.
    expect(lastBalanceCheck(f.db, f.accountPk), same(check));
    StreamIterator<BalanceCheckData?> second = StreamIterator(watchBalanceCheck(f.db, f.accountPk));
    expect(await second.moveNext(), true);
    expect(second.current, same(check));

    await f.cashcaval("shop", "Shop", -30, DateTime(2026, 12, 1));
    expect(await first.moveNext(), true);
    expect(await second.moveNext(), true);
    expect(first.current!.input.cashcaval.single.key, "shop");
    expect(second.current, same(first.current));

    // The other one goes on when one stops, and the next page that opens still has the last check.
    BalanceCheckData last = first.current!;
    await first.cancel();
    expect(lastBalanceCheck(f.db, f.accountPk), same(last));
    await second.cancel();
    expect(lastBalanceCheck(f.db, f.accountPk), same(last));
  });
}

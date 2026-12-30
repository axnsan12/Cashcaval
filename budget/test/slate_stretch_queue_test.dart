import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/slateKeys.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';

// The review of the stretch before a clean slate in the database (docs/features/external-accounts.md §7.9.9):
// what it lists, that it writes nothing, and what its actions do to the balance correction. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  DateTime dec(int d, [int hour = 12, int minute = 0]) => DateTime(2026, 12, d, hour, minute);
  late MatchingFixture f;
  late String older;
  late String newest;

  Future<String> setSlate(double amount, DateTime at) => f.db.externalAccountsDao.saveSlate(
      accountPk: f.accountPk,
      type: ExternalBalanceType.reading,
      amount: amount,
      referenceDate: at);

  // Clean slates on Dec 1 and Dec 10. Between them, the bank has a payment that Cashcaval lacks and one that
  // both have. After them, both have a payment of the same amount.
  setUp(() async {
    f = MatchingFixture();
    await f.setUp(matchFrom: DateTime(2026, 11, 1));
    await f.db.externalAccountsDao
        .updateAccount(f.account.copyWith(shownBalanceMode: ExternalShownBalanceMode.balance));
    f.account = (await f.db.externalAccountsDao.getAccount(f.accountPk))!;
    await f.cashcaval("opening", "Opening", 500, dec(1, 8));
    older = await setSlate(500, dec(1, 9));
    newest = await setSlate(417.50, dec(10, 9));
    await f.notify([
      MatchingFixture.row(dec(3), -12.50, "MONTHLY FEE"),
      MatchingFixture.row(dec(5), -70, "FRESHMART"),
      MatchingFixture.row(dec(12), -70, "FRESHMART"),
    ]);
    await f.cashcaval("groceries", "Freshmart", -70, dec(5));
    await f.cashcaval("later", "Freshmart", -70, dec(12));
    await f.run(correcting: {older, newest});
  });
  tearDown(() => f.db.close());

  Future<ReviewQueue> stretch([String? slate]) async =>
      (await loadStretchQueue(f.db, f.account, slate ?? newest))!;
  Future<double> account() async => [
        for (Transaction t in await f.db.select(f.db.transactions).get())
          if (t.walletFk == "card" && t.paid) t.amount,
      ].fold<double>(0, (sum, a) => sum + a);
  Future<double?> correction() async =>
      (await f.db.tryGetTransactionFromPk(correctionKey(newest)))?.amount;

  test("lists what lies between the two clean slates, with the link that the match run made", () async {
    List<ExternalMatch> stored = await f.db.select(f.db.externalMatches).get();
    ReviewQueue queue = await stretch();
    expect([for (ReviewRow r in queue.unmatched) r.x.amount], [-12.50]);
    // The names, the days and the amounts agree, so nobody has to confirm this pair.
    expect(queue.suggested, isEmpty);
    expect([for (var (ReviewRow row, ReviewEntry entry) in queue.matched) (row.x.eventDate, entry.key)],
        [(dec(5), "t:groceries")]);
    expect(queue.stretch!.start!.row.key, older);
    expect(queue.balances.check.difference, closeTo(-12.50, 1e-9));
    // Loading the review writes nothing.
    expect(await f.db.select(f.db.externalMatches).get(), stored);
    // The queue of the account is about what comes after.
    ReviewQueue current = await loadReviewQueue(f.db, f.account);
    expect([current.badgeCount, current.matched.length], [0, 1]);
  });

  test("a link and an added transaction shrink the correction, and the balance today stays", () async {
    expect([await correction(), await account()], [-12.50, 347.50]);
    ReviewQueue queue = await stretch();
    // Links move nothing in either direction, by hand or not.
    String groceries = queue.matched.single.$1.pk;
    await unlinkExternal(f.db, groceries);
    expect([await correction(), await account()], [-12.50, 347.50]);
    await linkExternal(f.db, groceries, queue.matched.single.$2.ref);
    expect([await correction(), await account()], [-12.50, 347.50]);
    String? added =
        await quickAddExternal(f.db, queue.unmatched.single.pk, categoryPk: "fees");
    expect(added, isNotNull);
    await f.run();
    expect([await correction(), await account()], [null, 347.50]);
    queue = await stretch();
    expect([queue.badgeCount, queue.stretch!.explained], [0, true]);
    expect(queue.balances.check.kind, BalanceCheckKind.ok);
  });

  test("a due transaction that one of its payments paid counts in it once it is marked paid", () async {
    await f.cashcaval("fee", "Monthly fee", -12, dec(4),
        paid: false, type: TransactionSpecialType.subscription);
    ReviewQueue queue = await stretch();
    SuggestionCard card = queue.suggested.singleWhere((c) => c.entry!.key == "t:fee");
    expect([card.kind, card.row.x.amount], [ExternalMatchKind.markPaidSuggested, -12.50]);
    PaymentMisfit? misfit = await linkRowsToEntry(
      f.db,
      [card.row.pk],
      card.entry!.ref,
      markPaid: (due, amount, date) async => await f.db.createOrUpdateTransaction(
          due.copyWith(paid: true, amount: amount, dateCreated: date)),
    );
    expect(misfit, isNull);
    await f.run();
    // The payment is as old as the bank's, so the correction shrinks by it.
    expect([await correction(), await account()], [null, 347.50]);
    queue = await stretch();
    expect([queue.badgeCount, queue.matched.length], [0, 1]);
    expect(queue.stretch!.correction, 0);
  });

  test("lists every automatic link of the stretch, however old it is", () async {
    // The rows matched before the second clean slate was set.
    await f.db.externalAccountsDao.deleteSlate(newest);
    await f.run();
    newest = await setSlate(417.50, dec(10, 9));
    await f.run(correcting: {newest});
    await (f.db.update(f.db.externalMatches)
          ..where((m) => m.kind.equalsValue(ExternalMatchKind.autoLinked)))
        .write(ExternalMatchesCompanion(dateTimeModified: Value(DateTime(2026, 1, 1))));
    ReviewQueue queue = await stretch();
    expect([for ((ReviewRow, ReviewEntry) m in queue.matched) m.$2.key], ["t:groceries"]);
    expect(queue.suggested, isEmpty);
    expect((await loadReviewQueue(f.db, f.account)).matched, isEmpty);
  });

  for (int moved in [9, 14]) {
    test("a linked payment keeps its transaction when the user moves that to Dec $moved", () async {
      // Matched before the second clean slate was set. Another payment has the same amount.
      await f.db.externalAccountsDao.deleteSlate(newest);
      await f.notify([MatchingFixture.row(dec(7), -70, "FRESHMART OTHER")]);
      await f.run();
      newest = await setSlate(277.50, dec(18, 9));
      await f.run(correcting: {newest});
      Transaction t = (await f.db.tryGetTransactionFromPk("groceries"))!;
      await f.db.createOrUpdateTransaction(t.copyWith(dateCreated: dec(moved)), originalTransaction: t);
      await f.run();
      ReviewQueue queue = await stretch();
      expect([for ((ReviewRow, ReviewEntry) m in queue.matched) (m.$1.x.counterparty, m.$2.key)],
          unorderedEquals([("FRESHMART", "t:groceries"), ("FRESHMART", "t:later")]));
      expect(queue.suggested, isEmpty);
      expect([for (ReviewRow r in queue.unmatched) r.x.counterparty],
          unorderedEquals(["MONTHLY FEE", "FRESHMART OTHER"]));
    });
  }

  test("ends with its clean slate", () async {
    await f.db.externalAccountsDao.deleteSlate(newest);
    expect(await loadStretchQueue(f.db, f.account, newest), isNull);
    // A start without a balance ends no stretch.
    expect(await loadStretchQueue(f.db, f.account, firstSlateKey(f.accountPk)), isNull);
  });
}

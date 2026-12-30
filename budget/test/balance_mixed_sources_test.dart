import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/struct/external/typedRows.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';

// An account as people have it (docs/features/balance-checks.md §2): a year of transactions in Cashcaval, statements for
// the last six months that end three weeks ago, an app scan and notifications for a part of the time since, and payments
// that nothing reported yet. Then the next statement comes. The whole way goes through the importer and the matching.
// Data is invented.
//
// What the bank has: 2,000.00 on January 1, then each month the rent on the 2nd, the internet on the 10th, a market on
// the 5th, 12th, 19th and 26th, the salary on the 28th and a fee on the last day.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  DateTime on(int month, int day, [int hour = 0, int minute = 0]) => DateTime(2026, month, day, hour, minute);
  int lastDay(int month) => DateTime(2026, month + 1, 0).day;

  // The payments of a month: who, how much, the day.
  List<(String, double, DateTime)> bankOf(int month) => [
        ("RENT HARBOR ESTATES", -1200, on(month, 2)),
        for (int d in [5, 12, 19, 26]) ("FRESHMART", -(80.0 + month + d / 100), on(month, d)),
        ("LUMEN INTERNET", -50, on(month, 10)),
        if (month == 12) ("TUDOR SAVA", 100, on(12, 14)),
        ("NORTHWIND SALARY", 3000, on(month, 28)),
        ("ACCOUNT FEE", -5, on(month, lastDay(month))),
      ];
  double cents(double amount) => (amount * 100).round() / 100;
  double balanceUntil(DateTime until) => cents(bankOf(1)
      .followedBy([for (int m = 2; m <= 12; m++) ...bankOf(m)])
      .where((p) => !p.$3.isAfter(until))
      .fold<double>(2000, (sum, p) => sum + p.$2));

  final DateTime now = on(12, 20, 14);
  late MatchingFixture f;
  late ExternalAccount account;

  setUp(() async {
    f = MatchingFixture();
    await f.setUp(matchFrom: on(1, 1));
    ExternalAccountsDao dao = f.db.externalAccountsDao;
    await dao.deleteSlate(firstSlateKey(f.accountPk));
    await dao.updateAccount(f.account.copyWith(
      shownBalanceMode: ExternalShownBalanceMode.balance,
      kind: ExternalAccountKind.bankAccount,
      newRowAction: ExternalNewRowAction.review,
    ));
    account = f.account = (await dao.getAccount(f.accountPk))!;

    // Cashcaval, imported from an old backup: no fees at all, one market missing in March, and one of May with another
    // amount. The user also doesn't know of the 100.00 that Tudor sent on December 14.
    await f.cashcaval("open", "Opening", 2000, on(1, 1, 8));
    int n = 0;
    for (int m = 1; m <= 12; m++) {
      for (var (String who, double amount, DateTime day) in bankOf(m)) {
        if (day.isAfter(now) || who == "ACCOUNT FEE" || who == "TUDOR SAVA") continue;
        if (m == 3 && day.day == 12) continue;
        await f.cashcaval("c${n++}", who, m == 5 && day.day == 19 ? -60 : cents(amount),
            day.add(Duration(hours: 9 + n % 9)));
      }
    }
  });
  tearDown(() => f.tearDown());

  ParsedRow row((String, double, DateTime) p) => MatchingFixture.row(p.$3, cents(p.$2), p.$1, booked: p.$3);

  // A complete statement of one month, with its closing balance.
  Future<void> statement(int month) => ExternalImporter(f.db).apply(ExternalImportRequest(
        accountPk: f.accountPk,
        sourcePk: f.statements.externalSourcePk,
        rows: [for ((String, double, DateTime) p in bankOf(month)) row(p)],
        periodStart: on(month, 1),
        periodEnd: on(month, lastDay(month)),
        complete: true,
        totals: ImportTotals(
          closingBalance: balanceUntil(on(month, lastDay(month))),
          check: ExternalTotalsCheck.passed,
        ),
      ));

  // An app scan on December 9 at 10:00 that read December 3 to 8 in full, and the balance on top of the list.
  Future<void> scan() async {
    ExternalSource source =
        await f.db.externalAccountsDao.sourceOfKind(f.accountPk, ExternalSourceKind.scan, label: "App scan");
    await ExternalImporter(f.db).apply(ExternalImportRequest(
      accountPk: f.accountPk,
      sourcePk: source.externalSourcePk,
      rows: [for ((String, double, DateTime) p in bankOf(12)) if (p.$3 == on(12, 5)) row(p)],
      periodStart: on(12, 3),
      periodEnd: on(12, 9),
      fullDays: {for (int d = 3; d <= 8; d++) on(12, d)},
      shownUntil: on(12, 9, 10),
    ));
    await f.db.externalAccountsDao.saveSourceBalance(
      accountPk: f.accountPk,
      sourcePk: source.externalSourcePk,
      type: ExternalBalanceType.appScreen,
      amount: balanceUntil(on(12, 9)),
      referenceDate: on(12, 9, 10),
    );
  }

  // The card payments of December 12 and 19, as the bank's app notified them.
  Future<void> notifications() async {
    for ((String, double, DateTime) p in bankOf(12)) {
      if (p.$1 == "FRESHMART" && (p.$3.day == 12 || p.$3.day == 19)) {
        await f.notify([
          MatchingFixture.row(p.$3.add(const Duration(hours: 18)), cents(p.$2), p.$1,
              status: ExternalRowStatus.pending),
        ]);
      }
    }
  }

  Future<void> reading(DateTime at) => f.db.externalAccountsDao
      .saveReading(accountPk: f.accountPk, amount: balanceUntil(at), referenceDate: at);

  Future<BalanceCheckData> check([DateTime? at]) async {
    await f.run();
    return loadBalanceCheck(f.db, account, now: at ?? now);
  }

  // Each line: its day, its status, its gap, and whether Cashcaval's transactions decided it.
  List<(int, int, BalanceLineStatus, double, bool)> linesOf(BalanceCheckData data) => [
        for (BalanceLine line in data.reconciler.lines.lines)
          (line.time.month, line.time.day, line.status, line.gap, line.byCashcaval),
      ];
  Future<List<ExternalTransaction>> december() async => [
        for (ExternalTransaction x in await f.db.select(f.db.externalTransactions).get())
          if (x.eventDate.month == 12) x,
      ];

  const BalanceLineStatus matches = BalanceLineStatus.matches;
  const BalanceLineStatus differs = BalanceLineStatus.differs;

  // What Cashcaval is off by at the end of June: the market of March (83.12), 25.19 of the market of May, and six fees.
  final double june = cents(83.12 + (85.19 - 60) + 6 * 5);

  Future<void> untilNow() async {
    for (int m = 6; m <= 11; m++) {
      await statement(m);
    }
    await scan();
    await notifications();
    await reading(on(12, 15, 21));
  }

  test("until the next statement, only what is really missing is red, and in its own days", () async {
    await untilNow();
    BalanceCheckData data = await check();
    expect(linesOf(data), [
      // The statements reach back to June, and Cashcaval to January: this is what is wrong in the older months.
      (6, 30, differs, june, true),
      // The statements decide alone.
      for (int m = 7; m <= 11; m++) (m, lastDay(m), matches, 0.0, false),
      // Nobody listed the rent of December 2. Cashcaval has it.
      (12, 9, matches, 0.0, true),
      // Nothing told of the 100.00 of December 14: neither the bank's rows nor Cashcaval.
      (12, 15, differs, -100.0, true),
    ]);
    // The rent and the internet are in the balances. The market of December 19 came after them, and counts once although
    // the notification and Cashcaval both have it.
    expect(data.check.bank, closeTo(balanceUntil(on(12, 19)), 1e-6));
    // June, the fees of the five statements since, less Tudor's 100.00.
    expect(data.check.kind, BalanceCheckKind.difference);
    expect(data.check.difference, closeTo(-(june + 5 * 5 - 100), 1e-6));
  });

  test("older balances that the user still knows split what is wrong before the statements", () async {
    await untilNow();
    await reading(on(2, 27, 12));
    await reading(on(4, 29, 12));
    expect(linesOf(await check()).take(3), [
      // The fee of January.
      (2, 27, differs, 5.0, true),
      // The market of March, and the fees of February and March.
      (4, 29, differs, cents(83.12 + 10), true),
      // The closing balance of June, since April: the statement covers June alone, and May has the wrong amount.
      (6, 30, differs, cents(25.19 + 15), true),
    ]);
  });

  test("a bank transaction typed by hand joins the statement that lists it", () async {
    await untilNow();
    // The user finds out about Tudor's transfer, and also inserts the two payments that no source told of.
    for (var (String name, double amount, DateTime day) in [
      ("Tudor", 100.0, on(12, 14)),
      ("Rent", -1200.0, on(12, 2)),
      ("Internet", -50.0, on(12, 10)),
    ]) {
      await insertTypedTransaction(f.db, account, TypedTransaction(amount: amount, date: day, name: name),
          now: DateTime.now().subtract(const Duration(minutes: 5)));
    }
    BalanceCheckData data = await check();
    // The bank's transactions explain both balances now, so they are the ones that count.
    expect(linesOf(data).skip(6), [(12, 9, matches, 0.0, false), (12, 15, matches, 0.0, false)]);
    // Cashcaval still lacks the 100.00, which waits in the review.
    expect(data.check.difference, closeTo(-(june + 5 * 5 - 100), 1e-6));
    int before = (await december()).length;
    expect(before, 6);

    await statement(12);
    DateTime january = DateTime(2027, 1, 3, 12);
    data = await check(january);
    List<ExternalTransaction> rows = await december();
    // The salary, the market of December 26 and the fee are new. Everything else joined what was there.
    expect(rows, hasLength(before + 3));
    expect(rows.where(confirmedByCompleteSource), hasLength(9));
    ExternalTransaction tudor = rows.singleWhere((x) => x.amount == 100);
    expect(tudor.sourceKinds & 1 << ExternalSourceKind.manual.index, isNot(0));
    expect(linesOf(data).skip(6), [
      (12, 9, matches, 0.0, false),
      (12, 15, matches, 0.0, false),
      (12, 31, matches, 0.0, false),
    ]);
  });

  test("the next statement decides the days that only Cashcaval could check, and nothing turns red", () async {
    await untilNow();
    await f.cashcaval("tudor", "Tudor", 100, on(12, 14, 12));
    expect(linesOf(await check()).last, (12, 15, matches, 0.0, true));

    // The user goes on until the end of the month.
    for ((String, double, DateTime) p in bankOf(12)) {
      if (p.$3.day == 26 || p.$3.day == 28) await f.cashcaval("late${p.$3.day}", p.$1, cents(p.$2), p.$3);
    }
    await statement(12);
    BalanceCheckData data = await check(DateTime(2027, 1, 3, 12));
    expect(linesOf(data).skip(6), [
      (12, 9, matches, 0.0, false),
      (12, 15, matches, 0.0, false),
      (12, 31, matches, 0.0, false),
    ]);
    // Six fees since June are all that is missing since then.
    expect(data.check.difference, closeTo(-(june + 6 * 5), 1e-6));
    expect(data.check.transactionsMatch, isTrue);
  });

  test("a payment that the statement brings shows what was wrong all along", () async {
    await untilNow();
    // The user "fixes" the line of December 15 with a wrong guess: the right amount on a wrong day.
    await f.cashcaval("guess", "Something", 100, on(12, 11, 12));
    expect(linesOf(await check()).last, (12, 15, matches, 0.0, true));
    await statement(12);
    BalanceCheckData data = await check(DateTime(2027, 1, 3, 12));
    // The bank's transactions add up, whatever Cashcaval has.
    expect(linesOf(data).skip(6).map((l) => (l.$3, l.$5)), everyElement((matches, false)));
  });
}

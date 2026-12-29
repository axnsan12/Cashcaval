import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/struct/external/slateStretch.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';

// Fees and refunds of a purchase from before a clean slate (docs/features/external-accounts.md §7.9.5). The bank says
// when their money moved, whatever day they have in Cashcaval and whatever they are linked to. Data is invented.

DateTime dec(int d, [int hour = 12]) => DateTime(2026, 12, d, hour);

// A purchase of 100.00 on Dec 3, a clean slate on Dec 5 at 900.00, and the bank's balance on Dec 10 and Dec 29. Then a
// fee or a refund: the day it has in Cashcaval, or null when it goes into the purchase itself, and the day of its bank
// row.
class _Case {
  const _Case(this.name, {this.entry, this.row, required this.amount});
  final String name;
  final int? entry;
  final int? row;
  final double amount;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  late MatchingFixture f;
  late String slate;

  Future<BalanceCheckData> check(ExternalBalanceType type, _Case c, {required double bank}) async {
    f = MatchingFixture();
    await f.setUp(matchFrom: DateTime(2026, 11, 1), autoLink: false);
    addTearDown(f.tearDown);
    ExternalAccountsDao dao = f.db.externalAccountsDao;
    await dao.updateAccount(f.account.copyWith(shownBalanceMode: ExternalShownBalanceMode.balance));
    f.account = (await dao.getAccount(f.accountPk))!;
    await f.cashcaval("opening", "Opening", 1000, dec(1));
    await f.cashcaval("shop", "Shop", -100, dec(3));
    await f.notify([MatchingFixture.row(dec(3), -100, "Shop")]);
    await linkExternal(f.db, (await f.external("Shop")).externalTransactionPk, CashcavalEntryRef(transactionPk: "shop"));
    slate = await dao.saveSlate(accountPk: f.accountPk, type: type, amount: 900, referenceDate: dec(5, 9));
    await f.run();
    await dao.saveReading(accountPk: f.accountPk, amount: 900, referenceDate: dec(10));

    Transaction shop = await f.db.getTransactionFromPk("shop");
    if (c.entry == null) {
      await (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals("shop")))
          .write(TransactionsCompanion(amount: Value(-100 + c.amount)));
    } else {
      await f.db.into(f.db.transactions).insert(withLink(
            (await feeDraft(f.db, shop)).copyWith(
              transactionPk: "later",
              name: "Later",
              amount: c.amount,
              income: c.amount > 0,
              categoryFk: "fees",
              dateCreated: dec(c.entry!),
            ),
            shop,
            c.amount > 0 ? TransactionLinkType.refund : TransactionLinkType.fee,
          ));
    }
    if (c.row != null) {
      await f.notify([MatchingFixture.row(dec(c.row!, 13), c.amount, "Later")]);
      await linkExternal(f.db, (await f.external("Later")).externalTransactionPk,
          CashcavalEntryRef(transactionPk: c.entry == null ? "shop" : "later"));
    }
    await dao.saveReading(accountPk: f.accountPk, amount: bank, referenceDate: dec(29));
    await f.run();
    return loadBalanceCheck(f.db, f.account, now: dec(30));
  }

  Future<double?> correction() async => (await f.db.tryGetTransactionFromPk(correctionKey(slate)))?.amount;
  double account(BalanceCheckData data) => data.reconciler.cashcavalAt(data.now);
  List<BalanceLineStatus> lines(BalanceCheckData data) =>
      [for (BalanceLine line in data.reconciler.lines.lines) if (!line.row.cleanSlate) line.status];

  for (ExternalBalanceType type in [ExternalBalanceType.cashcaval, ExternalBalanceType.reading]) {
    group("with a clean slate of the type ${type.name}", () {
      for (_Case c in const [
        _Case("a refund of today", entry: 28, row: 28, amount: 30),
        _Case("a fee of today", entry: 28, row: 28, amount: -2),
        _Case("a refund of today that has the day of the purchase", entry: 3, row: 28, amount: 30),
        _Case("a fee of today that has the day of the purchase", entry: 3, row: 28, amount: -2),
        _Case("a purchase lowered by its refund and linked to both rows", row: 28, amount: 30),
      ]) {
        test("${c.name} leaves the clean slate as it was", () async {
          BalanceCheckData data = await check(type, c, bank: 900 + c.amount);
          expect(await correction(), isNull);
          expect(data.reconciler.lines.slate!.balance, 900);
          expect([account(data), data.reconciler.lines.transactions], [900 + c.amount, 900 + c.amount]);
          expect(lines(data), everyElement(BalanceLineStatus.matches));
          expect(data.check.allMatch, isTrue);
          // The review of what lies before it has nothing to explain either.
          SlateStretch stretch = stretchBefore(data, slate)!;
          expect([stretch.correction, stretch.explained], [0, true]);
        });
      }

      test("a refund that the bank hasn't listed yet waits", () async {
        BalanceCheckData data = await check(type, const _Case("", entry: 28, amount: 30), bank: 900);
        expect(await correction(), isNull);
        expect([account(data), data.reconciler.lines.transactions], [930, 900]);
        expect(data.reconciler.lines.slate!.balance, 900);
      });
    });
  }

  // The user entered the fee on the day of its purchase, and its bank row isn't linked yet.
  test("a clean slate that is off is no problem while the balance now is right", () async {
    BalanceCheckData data =
        await check(ExternalBalanceType.reading, const _Case("", entry: 3, amount: -2), bank: 900);
    expect(data.offFromSlate(slate), 2);
    expect(stretchBefore(data, slate)!.explained, isFalse);
    await f.notify([MatchingFixture.row(dec(28, 13), -2, "Later")]);
    await f.db.externalAccountsDao.saveReading(accountPk: f.accountPk, amount: 898, referenceDate: dec(29, 20));
    await f.run();
    data = await loadBalanceCheck(f.db, f.account, now: dec(30));
    expect(data.reconciler.slateDifferences()[slate], 2);
    expect(account(data), 898);
    expect(data.offFromSlate(slate), isNull);
    expect(stretchBefore(data, slate)!.explained, isTrue);
  });
}

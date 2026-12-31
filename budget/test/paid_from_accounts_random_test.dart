import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/links.dart' show entryKey, entryRefOfKey;
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/transactionItems.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';

// Random purchases with items, a friend's share, up to four paying accounts, fees and money back, against these rules:
// - Each account's balance changes by exactly what it paid or got.
// - The spending is what was bought less the friend's share, with the fees and what came back.
// - Each bank row gets the right suggestion, and the expected balance is right while it is only suggested and once it is
//   linked. A linked row raises no conflict.
// - Saving without a change, merging the items, and the repair move no amount.
// `--dart-define=seeds=500` runs more of them, and `first` starts at another one. Data is invented.
const int seeds = int.fromEnvironment("seeds", defaultValue: 60);
const int first = int.fromEnvironment("first", defaultValue: 0);

const List<String> wallets = ["card", "cash", "savings", "euro"];
final DateTime day = DateTime(2026, 11, 10, 10, 12), now = DateTime(2026, 11, 20, 12);

int cents(double amount) => (amount * 100).round();
double fromCents(int amount) => amount / 100;

typedef Extra = ({String pk, String wallet, double amount, bool sameDay, bool fee});

// One purchase in a database of its own, with the model that it is compared with.
class RandomPurchase {
  RandomPurchase(this.seed) : random = Random(seed);
  final int seed;
  final Random random;
  final MatchingFixture f = MatchingFixture();
  FinanceDatabase get db => f.db;
  final Map<String, ExternalAccount> banks = {};

  // The model: the price, what each other account paid of it and what left that account, and what every account's balance
  // changed by, in cents.
  late double price;
  final Map<String, double> parts = {};
  final Map<String, double> legs = {};
  late double share;
  late int bought;
  final Map<String, int> want = {};
  final List<Extra> extras = [];
  // The entry that each bank row belongs to, by its account, amount and day.
  final Map<String, String> entryOfRow = {};

  // The key of the purchase, and of its composite when it has one.
  late String mainKey;
  String? compositePk;
  Map<String, String> legPks = {};
  String what = "";

  String get trace => "seed $seed: $what";
  double money(int max, [int min = 5]) => fromCents(min * 100 + random.nextInt((max - min) * 100));
  double get paidByCard => price - parts.values.fold(0.0, (sum, part) => sum + part);

  void expectSame(Object? found, Object? wanted, String when) => expect(found, wanted, reason: "$when. $trace");

  Future<void> open() async {
    await f.setUp(matchFrom: DateTime(2026, 10, 1));
    banks["card"] = f.account;
    for (String wallet in wallets) {
      await f.cashcaval("start-$wallet", "Salary", 5000, DateTime(2026, 10, 3), wallet: wallet);
      banks[wallet] ??= await db.externalAccountsDao.createAccount(
          walletPk: wallet,
          currency: wallet == "euro" ? "eur" : "ron",
          name: "Bank of $wallet",
          kind: ExternalAccountKind.card,
          matchFrom: DateTime(2026, 10, 1));
      await db.externalAccountsDao.saveReading(
          accountPk: banks[wallet]!.externalAccountPk, amount: 5000, referenceDate: DateTime(2026, 11, 5));
    }
  }

  // Buys something on the page, and saves it. With `itemizesAll`, the items of some purchases come to the whole price.
  Future<void> buy({required bool itemizesAll}) async {
    price = money(500, 60);
    List<String> payers = [
      for (String wallet in wallets.skip(1))
        if (random.nextDouble() < 0.45) wallet,
    ];
    Transaction entered = Transaction(
        transactionPk: "-1", name: "Garden Depot", amount: -price, note: "", categoryFk: "food", walletFk: "card",
        dateCreated: day, income: false, paid: true, skipPaid: true);
    TransactionItems items = TransactionItems.split(entered)
      ..takePage(entered, category: (categoryPk: "food", subCategoryPk: null))
      ..setPayers(payers);
    for (CompositeItemDraft item in items.payments) pay(items, item, uneven: random.nextDouble() < 0.15);
    bought = random.nextInt(4);
    share = random.nextDouble() < 0.3 ? money(9, 1) : 0;
    bool all = itemizesAll && random.nextBool();
    if (bought > 0) items.boxOpened = true;
    double left = price - share;
    for (int i = 0; i < bought; i++) {
      double amount = all && i == bought - 1 ? fromCents(cents(left)) : money(12, 1);
      left -= amount;
      items.add(CompositeItemDraft(
          name: "Thing $i",
          amount: -amount,
          kind: CompositeItemKind.expense,
          categoryPk: i.isEven ? "food" : "transport"));
    }
    if (share > 0) {
      items.add(CompositeItemDraft(amount: -share, kind: CompositeItemKind.transfer, transferWalletPk: "pending"));
    }
    what = "price $price, parts $parts, left $legs, $bought items${all ? " for all of it" : ""}, share $share";
    if (items.draft.items.isEmpty) {
      mainKey = await f.cashcaval("plain", "Garden Depot", -price, day);
    } else {
      expectSame(items.blocker, null, "it can be saved");
      Transaction saved = await items.save(db);
      compositePk = saved.compositeFk;
      mainKey = compositePk == null ? saved.transactionPk : wholeCompositeKey(compositePk!);
    }
    want.addAll({
      "card": -cents(paidByCard),
      for (MapEntry<String, double> leg in legs.entries) leg.key: -cents(leg.value),
      "pending": cents(share),
    });
    await expectBalances("after the first save");
    await readLegs();
  }

  // Gives `item` a new amount on the page and in the model. The euro account pays at five lei.
  void pay(TransactionItems page, CompositeItemDraft item, {bool uneven = false}) {
    String wallet = item.transferWalletPk!;
    double part = money(18, 2);
    double left = wallet == "euro" ? (part * 20).round() / 100 : (uneven ? part + 1.5 : part);
    page.setPayment(item, part, legAmount: left == part ? null : left);
    parts[wallet] = part;
    legs[wallet] = left;
  }

  Future<void> readLegs() async {
    legPks = {
      for (Transaction item in compositePk == null ? const <Transaction>[] : await itemsOf(db, compositePk!))
        if (item.pairedTransactionFk != null)
          (await db.getTransactionFromPk(item.pairedTransactionFk!)).walletFk: item.pairedTransactionFk!,
    };
  }

  Future<Map<String, int>> balances() async {
    Map<String, int> sums = {};
    for (Transaction t in await db.select(db.transactions).get()) {
      if (t.transactionPk.startsWith("start-")) continue;
      sums[t.walletFk] = (sums[t.walletFk] ?? 0) + cents(t.amount);
    }
    return sums..removeWhere((_, sum) => sum == 0);
  }

  Future<void> expectBalances(String when) async {
    want.removeWhere((_, sum) => sum == 0);
    expectSame(await balances(), want, "balances $when");
  }

  // Adds up to two fees and refunds, of the purchase, of one item, or of what an account paid.
  Future<void> addExtras() async {
    List<Transaction> items = compositePk == null ? const [] : await itemsOf(db, compositePk!);
    for (int i = random.nextInt(3); i > 0; i--) {
      bool fee = random.nextBool(), sameDay = random.nextDouble() < 0.7;
      List<String> paying = ["card", ...parts.keys];
      String wallet = paying[random.nextInt(paying.length)];
      List<String> targets = [
        mainKey,
        ?legPks[wallet],
        for (Transaction item in items)
          if (item.categoryFk != "0" && item.name != "") item.transactionPk,
      ];
      String target = targets[random.nextInt(targets.length)];
      double amount = fromCents(cents(wallet == "euro" ? money(3, 1) / 10 : money(4, 1) / 2));
      DateTime date = sameDay ? day : day.add(const Duration(days: 2));
      String pk;
      if (fee) {
        Transaction main = (await mainTransaction(db, target))!;
        main = await purchaseOfPart(db, main) ?? main;
        Transaction draft = (await feeDraft(db, main, amount: amount)).copyWith(
            walletFk: wallet, dateCreated: date, categoryFk: "fees", amount: -amount, income: false, name: "Fee $i");
        await db.createOrUpdateTransaction(draft);
        pk = draft.transactionPk;
      } else {
        pk = (await addAsRefund(db, target, amount: amount, date: date, walletPk: wallet, income: true))!;
      }
      amount = fee ? -amount : amount;
      extras.add((pk: pk, wallet: wallet, amount: amount, sameDay: sameDay, fee: fee));
      want[wallet] = (want[wallet] ?? 0) + cents(amount);
      what += "; ${fee ? "fee" : "back"} $amount $wallet${sameDay ? "" : " later"} of $target";
    }
    await expectBalances("after fees and refunds");
    int spent = 0;
    for (Transaction t in await db.select(db.transactions).get()) {
      if (t.categoryFk != "0" && !t.transactionPk.startsWith("start-") && t.walletFk != "euro") spent += cents(t.amount);
    }
    expectSame(
        spent,
        cents(share) -
            cents(price) +
            extras.where((extra) => extra.wallet != "euro").fold<int>(0, (sum, extra) => sum + cents(extra.amount)),
        "spending");
  }

  // Imports what the bank of each account has, with the fees and what came back that day in one amount or apart.
  Future<void> addBankRows() async {
    bool together = random.nextBool();
    what += together ? "; one bank row" : "; bank rows apart";
    for (String wallet in wallets) {
      double own = wallet == "card" ? -paidByCard : -(legs[wallet] ?? 0);
      List<Extra> mine = [for (Extra extra in extras) if (extra.wallet == wallet) extra];
      bool inRow(Extra extra) => together && extra.sameDay && cents(own) != 0;
      double net = mine.where(inRow).fold(own, (sum, extra) => sum + extra.amount);
      List<(double, String, DateTime, String)> rows = [
        if (cents(own) != 0)
          (fromCents(cents(net)), "Garden Depot", day,
              wallet == "card" ? (compositePk == null ? "t:$mainKey" : "c:$compositePk") : "t:${legPks[wallet]}"),
        for (Extra extra in mine)
          if (!inRow(extra))
            (extra.amount, extra.fee ? "Bank fee" : "Garden Depot",
                extra.sameDay ? day : day.add(const Duration(days: 2)), "t:${extra.pk}"),
      ];
      if (rows.isEmpty) continue;
      ExternalSource source = await db.externalAccountsDao
          .sourceOfKind(banks[wallet]!.externalAccountPk, ExternalSourceKind.notification, label: "Notifications");
      await ExternalImporter(db).apply(ExternalImportRequest(
          accountPk: banks[wallet]!.externalAccountPk,
          sourcePk: source.externalSourcePk,
          rows: [for (var (amount, name, date, _) in rows) MatchingFixture.row(date, amount, name)]));
      for (var (amount, _, date, entry) in rows) entryOfRow["$wallet ${cents(amount)} ${date.day}"] = entry;
    }
    await match();
  }

  Future<void> match() async {
    for (int i = 0; i < 2; i++) {
      for (ExternalAccount bank in banks.values) await runMatchingForAccount(db, bank.externalAccountPk, now: now);
    }
  }

  Future<List<(ExternalTransaction, String?)>> bankRows() async {
    Map<String, String> walletOf = {for (var MapEntry(:key, :value) in banks.entries) value.externalAccountPk: key};
    return [
      for (ExternalTransaction x in await db.select(db.externalTransactions).get())
        (x, entryOfRow["${walletOf[x.externalAccountFk]} ${cents(x.amount!)} ${x.eventDate.day}"]),
    ];
  }

  Future<void> expectSuggestions() async {
    Map<String, ExternalMatch> matches = {
      for (ExternalMatch m in await db.select(db.externalMatches).get()) m.externalTransactionFk: m,
    };
    for (var (ExternalTransaction x, String? entry) in await bankRows()) {
      ExternalMatch? m = matches[x.externalTransactionPk];
      expectSame(m?.entryRef == null ? null : entryKey(m!.entryRef!), entry, "suggestion for ${x.amount}");
      expect(m!.kind, anyOf(ExternalMatchKind.autoLinked, ExternalMatchKind.suggested), reason: trace);
    }
  }

  Future<void> linkAll() async {
    for (var (ExternalTransaction x, String? entry) in await bankRows()) {
      if (entry != null) await linkExternal(db, x.externalTransactionPk, entryRefOfKey(entry));
    }
    await match();
  }

  Future<ExternalAccount> bankOf(String wallet) async =>
      (await db.externalAccountsDao.getAccount(banks[wallet]!.externalAccountPk))!;

  // The balance of each account as its bank says, or with `banks` off, as Cashcaval does.
  Future<void> expectBankBalances(String when, {bool bank = true}) async {
    for (String wallet in wallets) {
      BalanceCheck check = (await loadBalanceCheck(db, await bankOf(wallet), now: now)).check;
      int wanted = 500000 + (want[wallet] ?? 0);
      expectSame(cents(check.cashcaval!), wanted, "Cashcaval's balance of $wallet $when");
      if (!bank) continue;
      expectSame(cents(check.expected!), wanted, "expected balance of $wallet $when");
      expectSame(check.kind, BalanceCheckKind.ok, "balance check of $wallet $when");
    }
  }

  Future<void> expectNoConflicts(String when) async {
    for (String wallet in wallets) {
      ReviewQueue queue = await loadReviewQueue(db, await bankOf(wallet));
      expectSame([for (ConflictCard card in queue.conflicts) card.kind], isEmpty, "conflicts of $wallet $when");
    }
  }

  Future<TransactionItems> openPage() async =>
      TransactionItems.opened((await loadCompositeDraft(db, compositePk!))!)..chargeIsFixed = true;

  // Every row with all that a save could change, but for the times of the change.
  Future<Set<String>> rows() async => {
        for (Transaction t in await db.select(db.transactions).get())
          t.copyWith(dateTimeModified: const Value(null)).toString(),
      };

  Future<void> expectNothingMoves() async {
    Set<String> before = await rows();
    TransactionItems page = await openPage();
    expectSame(cents(page.total), -cents(price), "price on the page");
    await page.save(db);
    expectSame(await rows(), before, "saving without a change");
    expectSame(await repairComposites(db), false, "the repair changes something");
  }

  Future<void> mergeItems() async {
    TransactionItems page = await openPage();
    if (bought == 0 || page.payments.isEmpty) return;
    await page.folded().save(db);
    await expectBalances("after merging the items");
    await match();
    await expectNoConflicts("after merging the items");
    await expectBankBalances("after merging the items");
  }

  // Deletes what one of the other accounts paid from its own row, which leaves the card alone, and undoes it.
  Future<void> deleteAndRestorePart() async {
    await readLegs();
    List<String> paying = [for (String wallet in parts.keys) if (legPks.containsKey(wallet)) wallet];
    if (paying.isEmpty) return;
    String wallet = paying[random.nextInt(paying.length)];
    what += "; deletes the part of $wallet";
    Transaction leg = await db.getTransactionFromPk(legPks[wallet]!);
    await deleteItems(db, [leg.transactionPk]);
    int paid = cents(leg.amount);
    want[wallet] = want[wallet]! - paid;
    await expectBalances("after the deletion");
    await restoreDeletedTransaction(db, leg);
    want[wallet] = (want[wallet] ?? 0) + paid;
    await expectBalances("after undoing it");
    compositePk = (await itemOfLeg(db, leg.transactionPk))?.compositeFk;
    expectSame(purchasePrice(await itemsOf(db, compositePk!)), closeTo(-price, 0.001), "price after undoing it");
  }

  // Makes one random change on the page, with the bank rows linked, so the card's part is fixed. Returns the page, or null
  // when the change doesn't fit the purchase.
  TransactionItems? edit(TransactionItems page) {
    Iterable<String> others = page.payments.map((item) => item.transferWalletPk!);
    switch (random.nextInt(7)) {
      case 0 when page.payments.isNotEmpty:
        CompositeItemDraft item = page.payments[random.nextInt(page.payments.length)];
        String wallet = item.transferWalletPk!;
        double before = parts[wallet]!, left = legs[wallet]!;
        pay(page, item);
        price = fromCents(cents(price + parts[wallet]! - before));
        want[wallet] = (want[wallet] ?? 0) + cents(left) - cents(legs[wallet]!);
        what += "; $wallet pays ${parts[wallet]}";
      case 1:
        double to = fromCents(cents(price + money(20, 1)));
        page.setTotal(to);
        want["card"] = (want["card"] ?? 0) - cents(to) + cents(price);
        price = to;
        what += "; price $to";
      case 2 when page.payments.isNotEmpty:
        String wallet = page.payments.last.transferWalletPk!;
        page.setPayers([...others]..remove(wallet));
        price = fromCents(cents(price - parts.remove(wallet)!));
        want[wallet] = (want[wallet] ?? 0) + cents(legs.remove(wallet)!);
        what += "; $wallet leaves";
      case 3 when page.payments.length < 3:
        String wallet = wallets.skip(1).firstWhere((wallet) => !parts.containsKey(wallet));
        page.setPayers([...others, wallet]);
        pay(page, page.payments.last);
        price = fromCents(cents(price + parts[wallet]!));
        want[wallet] = (want[wallet] ?? 0) - cents(legs[wallet]!);
        what += "; $wallet joins with ${parts[wallet]}";
      case 4:
        page.add(CompositeItemDraft(name: "More", amount: -1, kind: CompositeItemKind.expense, categoryPk: "transport"));
        what += "; an item of 1";
      case 5 when page.payments.isNotEmpty && page.shownItems.any((item) => !item.isTransfer):
        what += "; items merged";
        return page.folded();
      case 6 when page.shownItems.isNotEmpty:
        CompositeItemDraft gone = page.shownItems.first;
        if (gone.isTransfer) want["pending"] = 0;
        page.removeAt(page.draft.items.indexOf(gone));
        what += "; without ${gone.name}";
      default:
        return null;
    }
    return page;
  }

  // Up to four changes, one after the other.
  Future<void> editFourTimes() async {
    for (int i = 0; i < 4 && compositePk != null; i++) {
      TransactionItems opened = await openPage();
      expectSame(cents(opened.total), -cents(price), "price before a change");
      TransactionItems? page = edit(opened);
      if (page == null) continue;
      expectSame(page.blocker, null, "it can be saved after a change");
      compositePk = (await page.save(db)).compositeFk;
      await expectBalances("after a change");
      await match();
      await expectBankBalances("after a change", bank: false);
      expectSame(await repairComposites(db), false, "the repair changes something");
    }
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  Future<void> forEachSeed(Future<void> Function(RandomPurchase purchase) check, {bool itemizesAll = false}) async {
    for (int seed = first; seed < first + seeds; seed++) {
      RandomPurchase purchase = RandomPurchase(seed);
      await purchase.open();
      try {
        await purchase.buy(itemizesAll: itemizesAll);
        await purchase.addExtras();
        await purchase.addBankRows();
        await purchase.expectSuggestions();
        await purchase.expectBankBalances("while suggested");
        await purchase.linkAll();
        await purchase.expectNoConflicts("once linked");
        await purchase.expectBankBalances("once linked");
        if (purchase.compositePk == null) continue;
        await purchase.expectNothingMoves();
        await check(purchase);
      } finally {
        await purchase.f.tearDown();
      }
    }
  }

  test("random purchases, some with merged items, whose parts are deleted and brought back",
      () => forEachSeed((purchase) async {
            // Merging leaves no item that a deleted part could come short of.
            if (purchase.random.nextBool()) await purchase.mergeItems();
            await purchase.deleteAndRestorePart();
          }, itemizesAll: true));

  test("random purchases with random changes", () => forEachSeed((purchase) => purchase.editFourTimes()));
}

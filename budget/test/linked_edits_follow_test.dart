import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/linkedEdits.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/scheduled_rows.dart' show billItem;
import 'helpers/widget_harness.dart';

// How the fees and refunds that a page holds follow the changes of their main transaction before it is saved
// (docs/features/repeating-receipts-and-fees.md §4.10). Data is invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await loadTestSettings({
      "cachedCurrencyExchange": {"eur": 1.0, "ron": 5.0},
    });
  });

  final DateTime day = DateTime(2026, 11, 4, 9);
  TransactionWallet account(String pk, String currency) => TransactionWallet(
      walletPk: pk, name: pk, dateCreated: day, order: 0, currency: currency, decimals: 2, archived: false);
  final Map<String, TransactionWallet> accounts = {
    for (TransactionWallet w in [account("card", "ron"), account("cash", "ron"), account("euro", "eur")]) w.walletPk: w,
  };

  Transaction row(String pk, double amount, {String name = "", String category = "games", DateTime? date}) =>
      Transaction(
        transactionPk: pk,
        name: name,
        amount: amount,
        note: "",
        categoryFk: category,
        walletFk: "card",
        dateCreated: date ?? day,
        income: amount > 0,
        paid: true,
        skipPaid: false,
      );

  final Transaction console = row("-1", -480, name: "Console");
  LinkedEdit edit(Transaction t, TransactionLinkType type, {Transaction? main}) =>
      LinkedEdit(row: withLink(t, main ?? console, type), main: main ?? console);
  Transaction follow(LinkedEdit edit, Transaction now) => edit.following(now, accounts).row;

  test('one of the same day goes to the new day, account and schedule, and keeps its time', () {
    Transaction fee = row("fee", -2, category: "fees", date: day.add(const Duration(hours: 3)));
    Transaction now = console.copyWith(
      dateCreated: DateTime(2026, 11, 7, 20),
      walletFk: "cash",
      type: const Value(TransactionSpecialType.upcoming),
      paid: false,
    );
    Transaction moved = follow(edit(fee, TransactionLinkType.fee), now);
    expect((moved.dateCreated, moved.walletFk, moved.type, moved.paid, moved.amount, moved.categoryFk),
        (DateTime(2026, 11, 7, 12), "cash", TransactionSpecialType.upcoming, false, -2, "fees"));

    Transaction later = row("later", -2, category: "fees", date: day.add(const Duration(days: 2)));
    expect(follow(edit(later, TransactionLinkType.fee), now), withLink(later, console, TransactionLinkType.fee));
  });

  test('an account in another currency changes the amount in the proportion of the main transaction', () {
    Transaction fee = row("fee", -5, category: "fees");
    Transaction now = console.copyWith(walletFk: "euro", amount: -96);
    expect(follow(edit(fee, TransactionLinkType.fee), now).amount, -1);
    // The amounts of an itemized refund change like that too.
    CompositeDraft items = CompositeDraft(
        name: "Return", walletPk: "card", date: day, items: [billItem("Case", 10, "games"), billItem("Cable", 5, "games")]);
    LinkedEdit refund = LinkedEdit(
        row: withLink(row("refund", 15, name: "Return"), console, TransactionLinkType.refund),
        main: console,
        items: items);
    CompositeDraft moved = refund.following(now, accounts).items!;
    expect(moved.walletPk, "euro");
    expect([for (CompositeItemDraft item in moved.items) item.amount], [2, 1]);
    expect([for (CompositeItemDraft item in items.items) item.amount], [10, 5], reason: "the edit itself stays");
  });

  test('money back takes the new title and category of its purchase, while it has the old ones', () {
    Transaction now = console.copyWith(name: "Game console", categoryFk: "tv");
    Transaction refund = follow(edit(row("back", 60, name: "Console"), TransactionLinkType.refund), now);
    expect((refund.name, refund.categoryFk), ("Game console", "tv"));
    Transaction own = follow(edit(row("back", 60, name: "Return", category: "phone"), TransactionLinkType.refund), now);
    expect((own.name, own.categoryFk), ("Return", "phone"));
    Transaction fee = follow(edit(row("fee", -2, name: "Console"), TransactionLinkType.fee), now);
    expect((fee.name, fee.categoryFk), ("Console", "games"));
  });

  test('a kept total adds up after a move to an account in another currency', () {
    // 0.11 lei are 0.02 euros, and 0.33 lei are 0.07.
    for (double notItemized in [0, -0.11]) {
      CompositeDraft items = CompositeDraft(
        name: "Return",
        walletPk: "card",
        date: day,
        total: -0.33 + notItemized,
        ownTotal: -0.33 + notItemized,
        restCategoryPk: "games",
        items: [
          for (String name in ["One", "Two", "Three"])
            billItem(name, -0.11, "games")..linkTo(console, TransactionLinkType.fee),
        ],
      );
      LinkedEdit edit = LinkedEdit(row: row("fees", items.total!), main: console, items: items);
      CompositeDraft moved =
          edit.following(console.copyWith(walletFk: "euro", amount: console.amount / 5), accounts).items!;
      double rest = notItemized == 0 ? 0 : -0.02;
      expect([for (CompositeItemDraft item in moved.items) item.amount], [-0.02, -0.02, -0.02]);
      expect((moved.notItemized, moved.total, moved.ownTotal), (rest, sumOf([-0.06, rest]), sumOf([-0.06, rest])));
    }
  });

  test('the page shows the stored rows and the edits together, by day', () {
    Transaction linked(String pk, double amount, int days) => withLink(
        row(pk, amount, date: day.add(Duration(days: days))),
        console,
        amount < 0 ? TransactionLinkType.fee : TransactionLinkType.refund);
    List<Transaction> stored = [linked("a", -1, 0), linked("b", 5, 2)];
    LinkedEdit added = LinkedEdit(row: linked("new", 2, 1), main: console);
    LinkedEdits edits = LinkedEdits()..put(added);
    LinkedEdits opened = LinkedEdits.from(edits);
    EditedMain page = EditedMain(console);
    expect([for (Transaction t in edits.applyTo(stored, page, accounts)) (t.transactionPk, t.amount)],
        [("a", -1), ("new", 2), ("b", 5)]);
    expect(edits.kinds(stored),
        unorderedEquals([TransactionLinkType.fee, TransactionLinkType.refund, TransactionLinkType.refund]));
    edits.put(LinkedEdit(row: linked("other", 1, 1), main: console));
    expect(edits.sameAs(opened), isFalse);
    // One that is taken out again leaves nothing behind.
    edits.put(LinkedEdit(row: linked("other", 1, 1), main: console, removed: true));
    expect((edits.sameAs(opened), edits.all.single), (true, added));
  });

  test('an itemized refund shows its items', () {
    CompositeDraft items = CompositeDraft(name: "Return", walletPk: "card", date: day, items: [
      billItem("Case", 10, "games")..linkTo(console, TransactionLinkType.refund),
      billItem("Shoes", 30, "games")..linkTo(console, TransactionLinkType.refund),
    ]);
    LinkedEdits edits = LinkedEdits()
      ..put(LinkedEdit(row: row("return", 40, name: "Return"), main: console, items: items));
    List<Transaction> shown = edits.applyTo(const [], EditedMain(console), accounts);
    expect({for (Transaction t in shown) (t.name, t.amount, t.linkedTransactionFk)}, {("Case", 10, "-1"), ("Shoes", 30, "-1")});
    expect({for (Transaction t in shown) edits.of(t)?.key}, {"return"});
  });

}

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/listGrouping.dart';
import 'package:flutter_test/flutter_test.dart';

Transaction row(
  String pk, {
  double amount = -1,
  String category = "food",
  String wallet = "card",
  String? composite,
  int? order,
  String? paired,
  String? linkedTo,
  String? linkedToWhole,
  TransactionLinkType type = TransactionLinkType.refund,
  int second = 0,
}) =>
    Transaction(
      transactionPk: pk,
      name: pk,
      amount: amount,
      note: "",
      categoryFk: category,
      walletFk: wallet,
      dateCreated: DateTime(2026, 3, 3, 18, 0, second),
      income: amount > 0,
      paid: true,
      skipPaid: false,
      compositeFk: composite,
      compositeOrder: order,
      pairedTransactionFk: paired,
      linkedTransactionFk: linkedTo,
      linkedCompositeFk: linkedToWhole,
      linkType: linkedTo == null && linkedToWhole == null ? null : type,
    );

void main() {
  // A receipt with three items, the last a transfer whose leg sits in another account.
  Transaction milk = row("milk", composite: "r", order: 0);
  Transaction soap = row("soap", composite: "r", order: 1);
  Transaction friends =
      row("friends", category: "0", composite: "r", order: 2, paired: "leg");
  Transaction leg =
      row("leg", amount: 1, category: "0", wallet: "pending");
  AllComposites composites = AllComposites(
    byPk: const {},
    totals: const {"r": -3},
    itemCounts: const {"r": 3},
    categoryByComposite: const {},
    itemByLegPk: {"leg": friends},
  );

  List<String> describe(List<ListGroupedEntry<Transaction>> grouped) => [
        for (ListGroupedEntry<Transaction> e in grouped)
          "${e.item.transactionPk}:${e.role.name}"
              "${e.lastItem ? '!' : ''}${e.showsReceiptChip ? '#' : ''}"
      ];

  test('items gather under a header at the first item, in their order, then the leg', () {
    List<ListGroupedEntry<Transaction>> grouped = groupListEntries(
        [row("before"), soap, row("between"), leg, milk, friends, row("after")],
        (t) => t,
        composites);
    expect(describe(grouped), [
      "before:single",
      "milk:compositeHeader",
      "soap:compositeItem",
      "friends:compositeItem!",
      "leg:compositeLeg#",
      "between:single",
      "after:single",
    ]);
    expect(grouped[1].listedItems.map((t) => t.transactionPk),
        ["milk", "soap", "friends"]);
  });

  test('two listed items still group; one listed item is a single row with a chip', () {
    expect(describe(groupListEntries([soap, milk], (t) => t, composites)),
        ["milk:compositeHeader", "soap:compositeItem!"]);
    expect(describe(groupListEntries([row("x"), soap], (t) => t, composites)),
        ["x:single", "soap:single#"]);
  });

  test('a leg alone in its account is a single row with a chip', () {
    expect(describe(groupListEntries([leg, row("y", wallet: "pending")], (t) => t, composites)),
        ["leg:single#", "y:single"]);
  });

  test('a transfer item and its leg never pair as a transfer; other transfers still do', () {
    Transaction out = row("out", category: "0", paired: "in", second: 30);
    Transaction inn = row("in", amount: 1, category: "0", wallet: "pending", second: 31);
    expect(
        describe(groupListEntries(
            [inn, friends, row("z"), leg, out], (t) => t, composites)),
        ["out:transferFirst", "in:transferSecond!", "friends:single#", "z:single", "leg:single#"]);
  });

  test('without transfer grouping, transfers stay single and composites still group', () {
    Transaction out = row("out", category: "0", paired: "in");
    Transaction inn = row("in", amount: 1, category: "0");
    expect(
        describe(groupListEntries([inn, milk, out, soap], (t) => t, composites,
            groupTransfers: false)),
        ["in:single", "milk:compositeHeader", "soap:compositeItem!", "out:single"]);
  });

  test('a refund moves right under its purchase in the same list, after any earlier refunds', () {
    Transaction back = row("back", amount: 40, linkedTo: "shoes");
    Transaction cash = row("cash", amount: 2, linkedTo: "shoes");
    expect(
        describe(groupListEntries(
            [cash, row("coffee"), back, row("shoes", amount: -120), row("tea")],
            (t) => t,
            composites)),
        ["coffee:single", "shoes:single", "cash:linkedChild", "back:linkedChild!", "tea:single"]);
  });

  test('a refund stays where it is without its purchase', () {
    Transaction back = row("back", amount: 40, linkedTo: "shoes");
    expect(describe(groupListEntries([back, row("tea")], (t) => t, composites)),
        ["back:single", "tea:single"]);
  });

  test('what is linked to a receipt or to its items hangs under the items, before the leg', () {
    Transaction soapBack = row("soap-back", amount: 1, linkedTo: "soap");
    Transaction fee = row("fee", linkedToWhole: "r", type: TransactionLinkType.fee);
    List<ListGroupedEntry<Transaction>> grouped = groupListEntries(
        [soapBack, leg, milk, row("tea"), fee, soap, friends], (t) => t, composites);
    expect(describe(grouped), [
      "milk:compositeHeader",
      "soap:compositeItem",
      "friends:compositeItem!",
      "soap-back:linkedChild",
      "fee:linkedChild!",
      "leg:compositeLeg#",
      "tea:single",
    ]);
    expect([for (var e in grouped) if (e.namesItem) e.item.transactionPk], ["soap-back"]);
    expect({for (var e in grouped) if (e.linkedBelow) e.item.transactionPk: e.linkedPks}, {
      for (String item in ["milk", "soap", "friends"]) item: ["soap-back", "fee"],
    });
    List<ListGroupedEntry<Transaction>> plain =
        groupListEntries([row("back", amount: 40, linkedTo: "shoes"), row("shoes"), row("tea")], (t) => t, composites);
    expect([for (var e in plain) if (e.linkedBelow) e.item.transactionPk], ["shoes"]);
  });

  test('what is linked to a whole receipt stays where it is when the list has only one item of it', () {
    Transaction fee = row("fee", linkedToWhole: "r", type: TransactionLinkType.fee);
    expect(describe(groupListEntries([fee, soap], (t) => t, composites)), ["fee:single", "soap:single#"]);
  });

  group('the fees of a transfer', () {
    Transaction out = row("out", category: "0", paired: "in", second: 30);
    Transaction inn = row("in", amount: 1, category: "0", wallet: "pending", second: 31);
    Transaction outFee = row("out-fee", category: "fees", linkedTo: "out", type: TransactionLinkType.fee);
    Transaction inFee = row("in-fee",
        category: "fees", wallet: "pending", linkedTo: "in", type: TransactionLinkType.fee);

    test('follow the amount of their side', () {
      expect(
          describe(groupListEntries(
              [inFee, row("a"), inn, outFee, out, row("b")], (t) => t, composites)),
          ["a:single", "out:transferFirst", "out-fee:transferLinked", "in:transferSecond", "in-fee:transferLinked!", "b:single"]);
      expect(describe(groupListEntries([outFee, inn, out], (t) => t, composites)),
          ["out:transferFirst", "out-fee:transferLinked", "in:transferSecond!"]);
    });

    test('stand with the money that came back', () {
      Transaction back = row("back", amount: 1, category: "fees", linkedTo: "out", type: TransactionLinkType.cashback);
      List<ListGroupedEntry<Transaction>> grouped = groupListEntries([back, outFee, inn, out], (t) => t, composites);
      expect(describe(grouped),
          ["out:transferFirst", "back:transferLinked", "out-fee:transferLinked", "in:transferSecond!"]);
      expect([for (var e in grouped) e.linkedPks], [["back", "out-fee"], [], [], []]);
    });

    test('hang under their side when it stands alone', () {
      expect(describe(groupListEntries([outFee, out], (t) => t, composites)),
          ["out:single", "out-fee:linkedChild!"]);
      expect(
          describe(groupListEntries([inn, outFee, out], (t) => t, composites, groupTransfers: false)),
          ["in:single", "out:single", "out-fee:linkedChild!"]);
    });

    test('stay where they are without their side', () {
      expect(describe(groupListEntries([outFee, inn], (t) => t, composites)),
          ["out-fee:single", "in:single"]);
    });
  });

  test('what was bought stands for a purchase without items, and not the money of an account that paid for it', () {
    Transaction paid = row("paid", amount: 40, category: "0", composite: "p", order: 0, paired: "cash");
    Transaction shop = row("shop", amount: -340, composite: "p", order: 1);
    Transaction cash = row("cash", amount: -40, category: "0", wallet: "cash");
    List<ListGroupedEntry<Transaction>> grouped = groupListEntries(
        [cash, paid, shop],
        (t) => t,
        AllComposites(
          byPk: const {},
          totals: const {"p": -300},
          itemCounts: const {"p": 2},
          categoryByComposite: const {},
          itemByLegPk: {"cash": paid},
          openItemOf: const {"p": "shop"},
          prices: const {"p": -340},
        ));
    expect(describe(grouped), ["shop:compositeHeader!"]);
    expect(grouped.single.shownItems, isEmpty);
    expect(grouped.single.payers, [cash]);
  });
}

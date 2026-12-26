import 'package:budget/database/tables.dart';
import 'package:budget/struct/transferPairs.dart';
import 'package:budget/widgets/transactionEntry/transferPairHeader.dart';
import 'package:flutter_test/flutter_test.dart';

Transaction tx(String pk,
    {String category = "0",
    bool income = false,
    String? paired,
    DateTime? date,
    String name = ""}) {
  return Transaction(
    transactionPk: pk,
    pairedTransactionFk: paired,
    name: name,
    amount: income ? 10 : -10,
    note: "",
    categoryFk: category,
    walletFk: "0",
    dateCreated: date ?? DateTime(2026, 12, 14, 10),
    income: income,
    paid: true,
    skipPaid: false,
  );
}

List<(String, TransferRole)> group(List<Transaction> day) =>
    groupTransferPairs<Transaction>(day, (t) => t)
        .map((e) => (e.item.transactionPk, e.role))
        .toList();

void main() {
  test('pairs legs linked by pairedTransactionFk, outgoing first', () {
    expect(
      group([
        tx("in", income: true, date: DateTime(2026, 12, 14, 10, 0, 1)),
        tx("food", category: "5"),
        tx("out", paired: "in"),
      ]),
      [
        ("out", TransferRole.first),
        ("in", TransferRole.second),
        ("food", TransferRole.single),
      ],
    );
  });

  test('keeps two corrections of the same time apart without a link', () {
    DateTime t = DateTime(2026, 12, 14, 9);
    expect(
      group([
        tx("a", date: t),
        tx("b", income: true, date: t.add(Duration(seconds: 1))),
      ]),
      [("a", TransferRole.single), ("b", TransferRole.single)],
    );
  });

  test('keeps a leg without its partner as a single row', () {
    expect(group([tx("out", paired: "missing")]),
        [("out", TransferRole.single)]);
  });

  test('does not pair two legs in the same direction', () {
    expect(
      group([tx("a", paired: "b"), tx("b")]),
      [("a", TransferRole.single), ("b", TransferRole.single)],
    );
  });

  test('pairs linked legs far apart in time', () {
    expect(
      group([
        tx("a", date: DateTime(2026, 12, 14, 9), paired: "b"),
        tx("b", income: true, date: DateTime(2026, 12, 14, 12)),
      ]),
      [("a", TransferRole.first), ("b", TransferRole.second)],
    );
  });

  test('shows one title when both legs share it', () {
    expect(transferPairTitles(tx("a", name: "Rent"), tx("b", name: "Rent")),
        ["Rent"]);
    expect(transferPairTitles(tx("a", name: "A out"), tx("b", name: "B in")),
        ["A out", "B in"]);
    expect(transferPairTitles(tx("a"), tx("b"), fallback: "Balance"),
        ["Balance"]);
  });
}

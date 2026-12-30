import 'package:budget/database/tables.dart';
import 'package:budget/struct/receiptMatch.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';

// Which saved transaction a scanned receipt is offered for.
void main() {
  Transaction purchase(
    String name, {
    double amount = -84.20,
    int day = 10,
    String wallet = "card",
    String category = "food",
    String note = "",
    bool paid = true,
    String? composite,
    TransactionSpecialType? type,
  }) =>
      Transaction(
        transactionPk: "$name-$day-$wallet",
        name: name,
        amount: amount,
        note: note,
        categoryFk: category,
        walletFk: wallet,
        dateCreated: DateTime(2026, 3, day, 23, 30),
        income: amount > 0,
        paid: paid,
        skipPaid: false,
        type: type,
        compositeFk: composite,
      );

  String? offered(List<Transaction> transactions, {double amount = 84.20, String currency = "USD"}) =>
      transactionOfReceipt(
        (amount: amount, currency: currency, date: DateTime(2026, 3, 10, 8), name: "FreshMart"),
        transactions,
        currencyOf: (t) => t.walletFk == "euro" ? "eur" : "usd",
      )?.name;

  test('one with the same amount on the same day, whatever its name', () {
    expect(offered([purchase("Party")]), "Party");
    expect(offered([purchase("Party", amount: -84.21)]), isNull);
    expect(offered([purchase("Party", wallet: "euro")]), isNull);
    expect(offered([purchase("Party", wallet: "euro")], currency: "eur"), "Party");
  });

  test('one that is a day off needs a similar name', () {
    expect(offered([purchase("Freshmart Lakeside", day: 11)]), "Freshmart Lakeside");
    expect(offered([purchase("Freshmart Lakeside", day: 9)]), "Freshmart Lakeside");
    expect(offered([purchase("Party", day: 11)]), isNull);
    expect(offered([purchase("Freshmart Lakeside", day: 12)]), isNull);
  });

  test('a similar name wins over the day, and then the day decides', () {
    expect(offered([purchase("Party"), purchase("FreshMart", day: 11)]), "FreshMart");
    expect(offered([purchase("FreshMart", day: 11), purchase("Freshmart Lakeside")]), "Freshmart Lakeside");
  });

  test('none when two fit equally well, unless a better one is there', () {
    expect(offered([purchase("Party"), purchase("Lunch")]), isNull);
    expect(offered([purchase("FreshMart", day: 9), purchase("FreshMart", day: 11)]), isNull);
    expect(offered([purchase("Party"), purchase("Lunch"), purchase("FreshMart")]), "FreshMart");
  });

  test('none that can not take a receipt', () {
    for (Transaction t in [
      purchase("FreshMart", amount: 84.20),
      purchase("FreshMart", paid: false),
      purchase("FreshMart", category: "0"),
      purchase("FreshMart", composite: "trip"),
      purchase("FreshMart", type: TransactionSpecialType.debt),
      purchase("FreshMart", note: "https://drive.google.com/open?id=1AbCdEfGhIjKlMnOpQrStUvWxYz012345"),
    ]) {
      expect(offered([t]), isNull, reason: "$t");
    }
    expect(offered([purchase("FreshMart", note: "with Ana")]), "FreshMart");
  });

  test('one that was paid in the currency of the receipt', () {
    Transaction abroad = purchase("Hotel shop", amount: -420).copyWith(
        originalAmount: const Value(-84.20), originalCurrency: const Value("eur"),
        amountSource: const Value(AccountAmountSource.userAmount));
    expect(offered([abroad], currency: "EUR"), "Hotel shop");
    expect(offered([abroad], amount: 420), isNull);
  });
}

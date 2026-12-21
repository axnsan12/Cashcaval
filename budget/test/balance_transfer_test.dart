import 'package:budget/pages/transferBalancePage.dart';
import 'package:budget/struct/balanceTransfer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Map<String, dynamic> settings = {
    'customCurrencyAmounts': {},
    'cachedCurrencyExchange': {'eur': 0.92, 'ron': 4.6},
  };

  group('defaultTransferRate', () {
    test('is 1 for the same currency, even without rates', () {
      expect(defaultTransferRate('xyz', 'xyz', settings: settings), 1);
    });
    test('is null when a currency has no known rate', () {
      expect(defaultTransferRate('ron', 'xyz', settings: settings), isNull);
    });
    test('knows USD as the reference currency', () {
      expect(hasKnownExchangeRate('usd', settings: settings), isTrue);
      expect(hasKnownExchangeRate('', settings: settings), isFalse);
    });
  });

  group('buildBalanceTransferLegs', () {
    test('sends from the source and rounds the destination amount', () {
      BalanceTransferLegs legs = buildBalanceTransferLegs(
        amount: 12,
        rate: 0.1872,
        destinationDecimals: 2,
      );
      expect(legs.sourceAmount, -12);
      expect(legs.destinationAmount, 2.25);
      expect(legs.sourceSends, isTrue);
    });
    test('flips the direction when the source receives', () {
      BalanceTransferLegs legs = buildBalanceTransferLegs(
        amount: 12,
        rate: 1,
        sourceReceives: true,
      );
      expect(legs.sourceAmount, 12);
      expect(legs.destinationAmount, -12);
      expect(legs.sourceSends, isFalse);
    });
    test('uses the absolute amount', () {
      expect(
          buildBalanceTransferLegs(amount: -5, rate: 2).destinationAmount, 10);
    });
  });

  test('formatTransferRate drops trailing zeros', () {
    expect(formatTransferRate(1), '1');
    expect(formatTransferRate(0.18720), '0.1872');
    expect(formatTransferRate(5.3456789), '5.3457');
  });
}

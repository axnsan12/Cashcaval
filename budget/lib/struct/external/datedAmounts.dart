import 'package:budget/struct/balanceTransfer.dart' show hasKnownExchangeRate;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/settingsTables.dart' show dayOf;

// Converts an amount in `currency` at the rate of `day`. Returns null without a known rate.
typedef AmountConverter = double? Function(double amount, String currency, DateTime day);

// Returns a converter of original amounts into `accountCurrency` (docs/features/external-accounts.md §7.2.1).
AmountConverter datedConverter(String accountCurrency) => (amount, currency, day) {
      String from = currency.trim().toLowerCase();
      String to = accountCurrency.toLowerCase();
      if (from == "") return null;
      bool known(String c) =>
          currentDatedRates.hasSnapshots(c) ||
          currentDatedRates.customChangesOf(c).isNotEmpty ||
          hasKnownExchangeRate(c);
      if (from != to && !(known(from) && known(to))) return null;
      return amount * currentDatedRates.rateOn(dayOf(day), from, to);
    };
